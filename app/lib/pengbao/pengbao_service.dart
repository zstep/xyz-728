import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;

import '../secrets/secure_storage.dart';

const _server = 'https://pengbao.ecombus.net';
const _refreshKey = 'pengbao.refresh';
final _quota = RegExp(
  r'insufficient[_ -]?(?:user[_ -]?)?(?:quota|balance|credits?)|预扣费额度失败|额度不足|余额不足',
  caseSensitive: false,
);

class PengbaoFailure implements Exception {
  const PengbaoFailure(this.message, {this.statusCode});
  final String message;
  final int? statusCode;

  bool get needsSignIn => statusCode == 401;
  bool get quotaEmpty => statusCode == 402;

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
      if (result['next_step'] == 'enroll') {
        throw const PengbaoFailure('请先在鹏宝网页完成 MFA 设置');
      }
      _challenge = result['challenge_token'] as String;
      return false;
    }
    if (result['next_step'] == 'pending') {
      throw const PengbaoFailure('鹏宝账号正在等待审核');
    }
    final access = result['token'] ?? result['access_token'];
    if (access is! String) throw const PengbaoFailure('鹏宝登录响应无效');
    try {
      _access = access;
      final credential = await _json('/api/v1/auths/sessions', body: {'name': 'Pengbao AI'}, method: 'POST');
      await _save(credential);
    } catch (_) {
      _access = null;
      _refresh = null;
      rethrow;
    }
    _challenge = null;
    return true;
  }

  String? _challenge;

  void close() => _client.close();

  Future<void> signOut() async {
    try {
      final credential = _refresh ?? _access;
      if (credential != null) {
        final request = http.Request('POST', Uri.parse('$_server/api/v1/auths/signout'))
          ..followRedirects = false
          ..headers['Authorization'] = 'Bearer $credential';
        final response = await _client.send(request);
        await response.stream.drain<void>();
      }
    } finally {
      _access = null;
      _refresh = null;
      _challenge = null;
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
    await _save(result);
  }

  Future<void> _save(Map<String, dynamic> result) async {
    final access = result['token'] ?? result['access_token'];
    final refresh = result['refresh_token'];
    if (access is! String || refresh is! String || access.isEmpty || refresh.isEmpty) {
      throw const PengbaoFailure('鹏宝续期凭据响应无效');
    }
    await _storage.write(key: _refreshKey, value: refresh);
    _refresh = refresh;
    _access = access;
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
      await response.stream.drain<void>();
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
    final quota = status == 402 || _quota.hasMatch(body);
    final code = quota ? 402 : status;
    var message = switch (code) {
      401 => '登录失败或已失效，请检查凭据后重试',
      403 => '鹏宝拒绝访问，请检查账号权限',
      402 => '鹏宝账户额度不足',
      429 => '请求频率受限，请稍后再试',
      _ => '鹏宝服务请求失败（$status）',
    };
    try {
      final value = jsonDecode(body);
      final detail = value is Map
          ? value['detail'] ?? value['message'] ?? (value['error'] is Map ? (value['error'] as Map)['message'] : null)
          : null;
      if (detail is String && detail.isNotEmpty && !quota) message = detail;
    } on FormatException {
      // Keep the stable status message when the server has no JSON error body.
    }
    return PengbaoFailure(message, statusCode: code);
  }
}
