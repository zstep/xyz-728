import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io' show Platform, WebSocket, gzip;
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart' show TarDecoder;
import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:cryptography/dart.dart' show DartSha256;
import 'package:dsh_client/dsh_client.dart' show SessionSummary;
import 'package:flutter/services.dart' show MethodChannel, MissingPluginException, PlatformException;
import 'package:http/http.dart' as http;
import 'package:mime/mime.dart';
import 'package:uuid/uuid.dart';

import '../secrets/secure_storage.dart';
import 'pengbao_chat_cache.dart';
import 'pengbao_relay.dart';

part 'pengbao_audio.dart';
part 'pengbao_devices.dart';
part 'pengbao_library.dart';
part 'pengbao_library_api.dart';
part 'pengbao_sharing.dart';
part 'pengbao_platform.dart';
part 'pengbao_task_artifacts.dart';
part 'pengbao_chat_files.dart';
part 'pengbao_market.dart';
part 'pengbao_market_api.dart';
part 'pengbao_cloud_work_api.dart';
part 'pengbao_bots.dart';
part 'pengbao_bot_run.dart';
part 'pengbao_cloud.dart';
part 'pengbao_context.dart';
part 'pengbao_upload.dart';

const _server = 'https://pengbao.ecombus.net';
const _refreshKey = 'pengbao.refresh';
final _quota = RegExp(
  r'insufficient[_ -]?(?:user[_ -]?)?(?:quota|balance|credits?)|预扣费额度失败|额度不足|余额不足',
  caseSensitive: false,
);

class PengbaoFailure implements Exception {
  const PengbaoFailure(this.message, {this.statusCode,this.code});
  final String? code;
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

/// UTF-8 byte length of [value] without allocating an encoded copy.
int pengbaoUtf8Length(String value) {
  var bytes = 0;
  for (var i = 0; i < value.length; i++) {
    final unit = value.codeUnitAt(i);
    if (unit < 0x80) {
      bytes += 1;
    } else if (unit < 0x800) {
      bytes += 2;
    } else if (unit >= 0xD800 && unit <= 0xDBFF && i + 1 < value.length) {
      bytes += 4;
      i++;
    } else {
      bytes += 3;
    }
  }
  return bytes;
}

/// Approximate UTF-8 JSON size of [value]. Stops once [cap] is exceeded, so
/// large payloads can be routed to a background isolate without encoding them
/// on the UI isolate first.
int pengbaoJsonBytesEstimate(Object? value, {int cap = 1 << 30}) {
  var total = 0;
  final stack = <Object?>[value];
  while (stack.isNotEmpty) {
    final item = stack.removeLast();
    if (item == null) {
      total += 4;
    } else if (item is String) {
      total += pengbaoUtf8Length(item) + 2;
    } else if (item is num || item is bool) {
      total += 4;
    } else if (item is Uint8List) {
      total += item.length * 4;
    } else if (item is Map) {
      total += 2;
      item.forEach((key, entry) {
        total += pengbaoUtf8Length(key.toString()) + 4;
        stack.add(entry);
      });
    } else if (item is List) {
      total += 2;
      stack.addAll(item);
    } else {
      total += 8;
    }
    if (total >= cap) return total;
  }
  return total;
}

class PengbaoService {
  PengbaoService({http.Client? client, AppSecureStorage? storage, this.socket = openPengbaoSocket})
    : _client = client ?? http.Client(),
      _storage = storage ?? const AppSecureStorage();

  final Future<WebSocket> Function(String) socket;

  /// Told when a session is gone: 退出登录, a refresh the site refused, an
  /// account it does not admit. The one sign-in of the app follows it.
  void Function()? onSessionLost;
  PengbaoRelay? _relay;
  void disconnect() {
    unawaited(_relay?.close());
    _relay = null;
  }

  final http.Client _client;
  final AppSecureStorage _storage;
  String? _access;
  String? _refresh;
  int _session = 0;
  String? _account;
  Future<void>? _rotating;
  String? _rotationId;

  /// Per-storage-key message index kept in memory so saving a large history
  /// does not re-read and re-decode the index from secure storage.
  final Map<String, Set<String>> _deviceMessageIndex = {};

  void _check(int session) {
    if (session != _session) throw const PengbaoFailure('鹏宝账号已切换');
  }

  Future<void> restore() async {
    final session = _session;
    final saved = await _storage.read(key: _refreshKey);
    _check(session);
    _refresh = saved;
    if (_refresh != null) {
      try {
        await _rotate();
      } on PengbaoFailure catch (error) {
        if (error.needsSignIn && session == _session) await _clear();
        rethrow;
      }
    }
  }

  bool get signedIn => _access != null;

  Future<bool> signIn(String email, String password, {String? code, bool recovery = false}) async {
    disconnect();
    final session = ++_session;
    // A new login must never renew a previous account's session.
    _rotating = null;
    _refresh = _access = _rotationId = null;
    final result = await _json(
      code == null ? '/api/v1/auths/signin' : '/api/v1/auths/mfa/verify',
      body: code == null
          ? {'email': email, 'password': password}
          : {'challenge_token': _challenge, 'code': code, 'recovery': recovery},
      authenticated: false,
    );
    _check(session);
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
      final credential = await _json('/api/v1/auths/sessions', body: {'name': 'Pengbao AI'});
      await _save(credential, session);
    } catch (_) {
      _check(session);
      _access = null;
      _refresh = null;
      rethrow;
    }
    _challenge = null;
    return true;
  }

  String? _challenge;

  void close() {
    disconnect();
    _session++;
    _client.close();
  }

  Future<void> _clear() async {
    disconnect();
    _session++;
    _rotating = null;
    final had = _access != null || _refresh != null;
    _refresh = _access = _challenge = _rotationId = null;
    if (had) onSessionLost?.call();
    PengbaoChatCache.instance?.clearAll();
    PengbaoAttachmentCache.shared.clear();
    await clearDeviceCache();
    await _storage.delete(key: _refreshKey);
  }

  Future<void> signOut() async {
    final credential = _refresh ?? _access;
    await _clear();
    if (credential == null) return;
    final request = http.Request('POST', Uri.parse('$_server/api/v1/auths/signout'))
      ..followRedirects = false
      ..headers['Authorization'] = 'Bearer $credential';
    final response = await _client.send(request);
    await response.stream.drain<void>();
    if (response.statusCode >= 300 && response.statusCode != 401) {
      throw const PengbaoFailure('已退出本机，鹏宝服务端注销失败');
    }
  }

  Future<void> _rotate() => _rotating ??= _rotateOnce(_session);

  Future<void> _rotateOnce(int session) async {
    try {
      final result = await _json(
        '/api/v1/auths/sessions/refresh',
        body: {'refresh_token': _refresh, 'request_id': _rotationId ??= const Uuid().v4()},
        authenticated: false,
      );
      await _save(result, session);
    } finally {
      if (session == _session) _rotating = null;
    }
  }

  Future<void> _save(Map<String, dynamic> result, int session) async {
    _check(session);
    final access = result['token'] ?? result['access_token'];
    final refresh = result['refresh_token'];
    if (access is! String || refresh is! String || access.isEmpty || refresh.isEmpty) {
      throw const PengbaoFailure('鹏宝续期凭据响应无效');
    }
    await _storage.write(key: _refreshKey, value: refresh);
    _check(session);
    _rotationId = null;
    _relay?.renew(access);
    _refresh = refresh;
    _access = access;
  }

  Future<List<PengbaoModel>> models({Future<void>? abort}) async {
    final data = _object(await _request('/api/v1/models', abort: abort));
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

  Stream<String> chat(
    String model,
    List<Map<String, dynamic>> messages, {
    List<Map<String, dynamic>> files = const [],
    Future<void>? abortTrigger,
    List<CloudJson>? tools,
    void Function(List<dynamic>)? onToolCalls,
    void Function(List<Map<String, dynamic>> files)? onFiles,
  }) async* {
    final session = _session;
    final body = jsonEncode({
      'model': model,
      'messages': messages,
      if (files.isNotEmpty) 'files': files,
      'stream': true,
      'tools': ?tools,
    });
    final response = await _authorized(
      () => http.AbortableRequest('POST', Uri.parse('$_server/api/v1/chat/completions'), abortTrigger: abortTrigger)
        ..headers.addAll({'Content-Type': 'application/json', 'Accept': 'text/event-stream'})
        ..body = body,
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final body = await response.stream.bytesToString();
      throw _failure(response.statusCode, body);
    }
    await for (final line in response.stream.transform(utf8.decoder).transform(const LineSplitter())) {
      _check(session);
      if (!line.startsWith('data:')) continue;
      final value = line.substring(5).trim();
      if (value == '[DONE]') return;
      try {
        final decoded = jsonDecode(value);
        if (decoded is Map) {
          if (decoded['type'] == 'chat:message:files') {
            final data = decoded['data'];
            final list = data is Map ? data['files'] : null;
            if (list is List) {
              final files = [for (final entry in list) if (entry is Map) Map<String, dynamic>.from(entry)];
              if (files.isNotEmpty) onFiles?.call(files);
            }
          }
        }
        final choices = decoded is Map ? decoded['choices'] : null;
        final delta = choices is List && choices.isNotEmpty && choices.first is Map ? choices.first['delta'] : null;
        final text = delta is Map ? delta['content'] : null;
        if (text is String) yield text;
        if (delta is Map && delta['tool_calls'] is List) onToolCalls?.call(delta['tool_calls']);
        if (delta is Map && delta['images'] is List) {
          final images = [
            for (final image in delta['images'] as List)
              if (image is String && image.isNotEmpty) {'type': 'image', 'url': image},
          ];
          if (images.isNotEmpty) onFiles?.call(images);
        }
        final error = decoded is Map ? decoded['error'] : null;
        if (error != null) {
          throw _failure(response.statusCode, jsonEncode(error));
        }
      } on FormatException {
        throw const PengbaoFailure('鹏宝返回了无法读取的流式响应');
      }
    }
    throw const PengbaoFailure('生成中断，请重试');
  }

  Future<http.StreamedResponse> _authorized(http.BaseRequest Function() build) async {
    final session = _session;
    final access = _access;
    late String path;
    Future<http.StreamedResponse> send() async {
      _check(session);
      final request = build()..followRedirects = false;
      path = request.url.path;
      if (_access != null) request.headers['Authorization'] = 'Bearer $_access';
      final response = await _client.send(request);
      _check(session);
      return response;
    }

    var response = await send();
    if (response.statusCode != 401 || _refresh == null) return response;
    await response.stream.drain<void>();
    _check(session);
    try {
      if (access == _access) await _rotate();
    } on PengbaoFailure catch (error) {
      if (error.needsSignIn && session == _session) await _clear();
      rethrow;
    }
    response = await send();
    // A missing chat also returns 401. Only revoke when the session itself is invalid.
    if (response.statusCode == 401 && !path.startsWith('/api/v1/chats/')) await _clear();
    return response;
  }

  Future<dynamic> _request(
    String path, {
    Map<String, Object?>? body,
    bool authenticated = true,
    Future<void>? abort,
  }) async {
    final session = _session;
    http.Request build() {
      final request =
          http.AbortableRequest(body == null ? 'GET' : 'POST', Uri.parse('$_server$path'), abortTrigger: abort)
            ..followRedirects = false
            ..headers['Accept'] = 'application/json';
      if (body != null) {
        request.headers['Content-Type'] = 'application/json';
        request.body = jsonEncode(body);
      }
      return request;
    }

    final response = authenticated ? await _authorized(build) : await _client.send(build());
    final decoded = await _decode(response);
    _check(session);
    return decoded;
  }

  Future<Map<String, dynamic>> _json(String path, {Map<String, Object?>? body, bool authenticated = true}) async =>
      _object(await _request(path, body: body, authenticated: authenticated));

  Future<dynamic> _decode(http.StreamedResponse response) async {
    final text = await response.stream.bytesToString();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _failure(response.statusCode, text);
    }
    try {
      return jsonDecode(text);
    } on FormatException {
      throw const PengbaoFailure('鹏宝响应格式无效');
    }
  }

  Future<PengbaoCloud> cloud() async {
    final session = _session;
    final account = await _json('/api/v1/auths/');
    _check(session);
    if (!const {'user', 'admin'}.contains(account['role'])) {
      await _clear();
      throw const PengbaoFailure('鹏宝账号尚未获准使用', statusCode: 403);
    }
    final id = _id(account['id']);
    if (_account != null && _account != id) {
      _session++;
      PengbaoAttachmentCache.shared.clear();
    }
    _account = id;
    final cloud = PengbaoCloud._(this, _session, id);
    await rememberDeviceAccount(cloud.account);
    cloud._check();
    return cloud;
  }

  static PengbaoFailure _failure(int status, String body) {
    final quota = status == 402 || _quota.hasMatch(body);
    final code = quota ? 402 : status;
    final message = switch (code) {
      401 => '登录失败或已失效，请检查凭据后重试',
      403 => '鹏宝拒绝访问，请检查账号权限',
      402 => '鹏宝账户额度不足',
      413 => '文件过大',
      409 => '云端会话已更改，请刷新后再试',
      429 => '请求频率受限，请稍后再试',
      _ => '鹏宝服务请求失败（$status）',
    };
    return PengbaoFailure(message, statusCode: code);
  }
}
