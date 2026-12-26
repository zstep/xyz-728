import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;

import '../secrets/secure_storage.dart';

const _server = 'https://pengbao.ecombus.net';
const _accessKey = 'pengbao.access';
const _refreshKey = 'pengbao.refresh';

class PengbaoFailure implements Exception {
  const PengbaoFailure(this.message, {this.statusCode});
  final String message;
  final int? statusCode;

  bool get needsSignIn => statusCode == 401 || statusCode == 403;
  bool get quotaEmpty =>
      statusCode == 402 ||
      RegExp(
        r'insufficient[_ -]?(?:user[_ -]?)?(?:quota|balance|credits?)|额度不足|余额不足',
        caseSensitive: false,
      ).hasMatch(message);

  @override
  String toString() => message;
}

class PengbaoModel {
  const PengbaoModel(this.id, this.name);
  final String id;
  final String name;
}

class PengbaoService {
  PengbaoService({http.Client? client, AppSecureStorage? storage})
    : _client = client ?? http.Client(),
      _storage = storage ?? const AppSecureStorage();

  final http.Client _client;
  final AppSecureStorage _storage;
  String? _access;
  String? _refresh;

  Future<void> restore() async {
    _access = await _storage.read(key: _accessKey);
    _refresh = await _storage.read(key: _refreshKey);
    if (_refresh != null) {
      try {
        await _rotate();
      } on PengbaoFailure catch (error) {
        if (error.needsSignIn) await signOut();
        rethrow;
      }
    }
  }

  bool get signedIn => _access != null;

  Future<bool> signIn(String email, String password, {String? code, bool recovery = false}) async {
    final result = await _json(
      code == null ? '/api/v1/auths/signin' : '/api/v1/auths/mfa/verify',
      body: code == null
          ? {'email': email, 'password': password}
          : {'challenge_token': _challenge, 'code': code, 'recovery': recovery},
      authenticated: false,
    );
    if (code == null && result['challenge_token'] is String) {
      _challenge = result['challenge_token'] as String;
      return false;
    }
    final access = result['token'] ?? result['access_token'];
    if (access is! String) throw const PengbaoFailure('鹏宝登录响应无效');
    _access = access;
    final credential = await _json('/api/v1/auths/sessions', body: {'name': 'Pengbao AI'}, method: 'POST');
    _access = credential['token'] as String? ?? credential['access_token'] as String? ?? _access;
    _refresh = credential['refresh_token'] as String?;
    await _save();
    _challenge = null;
    return true;
  }

  String? _challenge;

  Future<void> signOut() async {
    try {
      if (_access != null) {
        await _json('/api/v1/auths/signout', body: const {}, method: 'POST');
      }
    } finally {
      _access = null;
      _refresh = null;
      _challenge = null;
      await _storage.delete(key: _accessKey);
      await _storage.delete(key: _refreshKey);
    }
  }

  Future<void> _rotate() async {
    final refresh = _refresh;
    if (refresh == null) return;
    final random = Random.secure();
    final requestId = List.generate(16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
    final result = await _json(
      '/api/v1/auths/sessions/refresh',
      method: 'POST',
      body: {'refresh_token': refresh, 'request_id': requestId},
      authenticated: false,
    );
    _access = result['token'] as String? ?? result['access_token'] as String?;
    _refresh = result['refresh_token'] as String? ?? refresh;
    if (_access == null) throw const PengbaoFailure('鹏宝刷新登录凭据失败');
    await _save();
  }

  Future<void> _save() async {
    await _storage.write(key: _accessKey, value: _access);
    await _storage.write(key: _refreshKey, value: _refresh);
  }

  Future<List<PengbaoModel>> models() async {
    final data = await _json('/api/v1/models');
    final rows = data['data'];
    if (rows is! List) throw const PengbaoFailure('鹏宝模型列表响应无效');
    final configured = rows.any(
      (row) =>
          row is Map &&
          row['info'] is Map &&
          (row['info'] as Map)['meta'] is Map &&
          ((row['info'] as Map)['meta'] as Map).containsKey('client'),
    );
    return [
      for (final row in rows)
        if (row is Map && row['id'] is String && (!configured || _clientTextModel(row)))
          PengbaoModel(row['id'] as String, row['name'] is String ? row['name'] as String : row['id'] as String),
    ];
  }

  static bool _clientTextModel(Map row) {
    final info = row['info'];
    final meta = info is Map ? info['meta'] : null;
    final access = meta is Map ? meta['client'] : null;
    return access is Map &&
        access['enabled'] == true &&
        access['types'] is List &&
        (access['types'] as List).contains('text');
  }

  Stream<String> chat(String model, List<Map<String, String>> messages, {Future<void>? abortTrigger}) async* {
    final body = jsonEncode({'model': model, 'messages': messages, 'stream': true});
    http.StreamedResponse response = await _sendChat(body, abortTrigger);
    if (response.statusCode == 401 && _refresh != null) {
      await _rotate();
      response = await _sendChat(body, abortTrigger);
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final body = await response.stream.bytesToString();
      throw _failure(response.statusCode, body);
    }
    await for (final line in response.stream.transform(utf8.decoder).transform(const LineSplitter())) {
      if (!line.startsWith('data:')) continue;
      final value = line.substring(5).trim();
      if (value == '[DONE]') return;
      try {
        final decoded = jsonDecode(value);
        final choices = decoded is Map ? decoded['choices'] : null;
        final delta = choices is List && choices.isNotEmpty && choices.first is Map ? choices.first['delta'] : null;
        final text = delta is Map ? delta['content'] : null;
        if (text is String) yield text;
        final error = decoded is Map ? decoded['error'] : null;
        if (error is Map) {
          throw _failure(response.statusCode, jsonEncode(error));
        }
      } on FormatException {
        throw const PengbaoFailure('鹏宝返回了无法读取的流式响应');
      }
    }
  }

  Future<http.StreamedResponse> _sendChat(String body, Future<void>? abortTrigger) {
    final request =
        http.AbortableRequest('POST', Uri.parse('$_server/api/v1/chat/completions'), abortTrigger: abortTrigger)
          ..followRedirects = false
          ..headers.addAll({
            'Authorization': 'Bearer $_access',
            'Content-Type': 'application/json',
            'Accept': 'text/event-stream',
          })
          ..body = body;
    return _client.send(request);
  }

  Future<Map<String, dynamic>> _json(
    String path, {
    Map<String, Object?>? body,
    String method = 'GET',
    bool authenticated = true,
  }) async {
    final response = await _sendJson(path, method, body, authenticated);
    if (response.statusCode == 401 && authenticated && _refresh != null) {
      await _rotate();
      return _decodeJson(await _sendJson(path, method, body, authenticated));
    }
    return _decodeJson(response);
  }

  Future<http.StreamedResponse> _sendJson(String path, String method, Map<String, Object?>? body, bool authenticated) {
    final request = http.Request(method, Uri.parse('$_server$path'))..followRedirects = false;
    request.headers['Accept'] = 'application/json';
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(body);
    }
    if (authenticated && _access != null) {
      request.headers['Authorization'] = 'Bearer $_access';
    }
    return _client.send(request);
  }

  Future<Map<String, dynamic>> _decodeJson(http.StreamedResponse response) async {
    final text = await response.stream.bytesToString();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _failure(response.statusCode, text);
    }
    final value = jsonDecode(text);
    if (value is! Map<String, dynamic>) throw const PengbaoFailure('鹏宝响应格式无效');
    return value;
  }

  static PengbaoFailure _failure(int status, String body) {
    var message = switch (status) {
      401 || 403 => '登录已失效，请重新登录',
      402 => '鹏宝账户额度不足',
      429 => '请求频率受限，请稍后再试',
      _ => '鹏宝服务请求失败（$status）',
    };
    try {
      final value = jsonDecode(body);
      final detail = value is Map
          ? value['detail'] ?? value['message'] ?? (value['error'] is Map ? (value['error'] as Map)['message'] : null)
          : null;
      if (detail is String && detail.isNotEmpty) message = detail;
    } on FormatException {
      // Keep the stable status message when the server has no JSON error body.
    }
    return PengbaoFailure(message, statusCode: status);
  }
}
