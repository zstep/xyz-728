part of 'pengbao_service.dart';

/// The platform knowledge service shares the account access token with the
/// main site (same contract as the desktop knowledge client), but a denial
/// there must not sign the account out of the site.
const _platformServer = 'https://data.ecombus.net';

class PlatformRaw {
  const PlatformRaw({required this.contentType, required this.bytes});

  final String contentType;
  final Uint8List bytes;
}

PengbaoFailure _platformFailure(int status, String body) {
  String? detail;
  String? code;
  try {
    final parsed = jsonDecode(body);
    if (parsed is Map) {
      final value = parsed['detail'];
      code = _stringOf(parsed['code'] ?? (value is Map ? value['code'] : null));
      if (value is String && value.trim().isNotEmpty) detail = value;
      if (value is Map && value['message'] is String && (value['message'] as String).trim().isNotEmpty) {
        detail = value['message'] as String;
      }
      if (detail == null && parsed['message'] is String && (parsed['message'] as String).trim().isNotEmpty) {
        detail = parsed['message'] as String;
      }
    }
  } on FormatException {
    detail = null;
  }
  if (detail != null) {
    detail = detail
        .replaceAll(RegExp(r'[\u0000-\u001f\u007f]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceAll(RegExp(r'''(?:Bearer\s+[A-Za-z0-9._~+/=-]+|pbk_[A-Za-z0-9_-]+|eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+)''', caseSensitive: false), '[redacted]')
        .trim();
    if (detail.length > 240) detail = '${detail.substring(0, 240)}...';
    if (detail.isEmpty) detail = null;
  }
  final fallback = switch (status) {
    401 => '知识库登录凭据已失效，请重新登录后再试',
    403 => '没有权限访问该资料或知识空间',
    404 => '资料不存在或已被删除',
    410 => '分享已取消或已过期',
    428 => '请确认本次上传',
    409 => '操作冲突，请刷新后重试',
    413 => '文件过大，超出上传限制（单个文件最大 20 MiB）',
    422 => '请求参数不正确，请检查后重试',
    429 => '请求过于频繁，请稍后重试',
    502 || 503 => '知识库服务暂时不可用，请稍后重试',
    _ => '知识库请求失败（$status）',
  };
  final message = detail == null
      ? fallback
      : status == 401 || status == 403 || status == 404 || status == 413
      ? detail
      : detail == fallback
      ? fallback
      : '$fallback（$detail）';
  return PengbaoFailure(message, statusCode: status, code:code);
}

extension PengbaoPlatformService on PengbaoService {
  Future<http.StreamedResponse> _platformAuthorized(http.BaseRequest Function() build) async {
    final session = _session;
    Future<http.StreamedResponse> send() async {
      _check(session);
      final request = build()..followRedirects = false;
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
      await _rotate();
    } on PengbaoFailure catch (error) {
      if (error.needsSignIn && session == _session) await _clear();
      rethrow;
    }
    return send();
  }

  Uri _platformUri(String path, Map<String, String>? query) {
    final uri = Uri.parse('$_platformServer$path');
    return query == null || query.isEmpty ? uri : uri.replace(queryParameters: query);
  }

  /// JSON request to the Pengbao platform knowledge API.
  Future<dynamic> platformJson(
    String method,
    String path, {
    Map<String, String>? query,
    Object? body,
    Future<void>? abort,
  }) async {
    final uri = _platformUri(path, query);
    final response = await _platformAuthorized(() {
      final request = http.AbortableRequest(method, uri, abortTrigger: abort)
        ..headers['Accept'] = 'application/json';
      if (body != null) {
        request.headers['Content-Type'] = 'application/json';
        request.body = jsonEncode(body);
      }
      return request;
    });
    final text = await response.stream.bytesToString();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _platformFailure(response.statusCode, text);
    }
    if (text.trim().isEmpty) return null;
    try {
      return jsonDecode(text);
    } on FormatException {
      throw const PengbaoFailure('知识库响应格式无效');
    }
  }

  /// Raw item bytes or file content from the platform knowledge API.
  Future<PlatformRaw> platformRaw(String path, {Map<String, String>? query, Future<void>? abort}) async {
    final uri = _platformUri(path, query);
    final response = await _platformAuthorized(
      () => http.AbortableRequest('GET', uri, abortTrigger: abort)..headers['Accept'] = '*/*',
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final text = await response.stream.bytesToString();
      throw _platformFailure(response.statusCode, text);
    }
    final bytes = await _limited(response.stream, 64 * 1024 * 1024, const PengbaoFailure('资料文件过大，无法在手机内打开'));
    return PlatformRaw(
      contentType: response.headers['content-type']?.split(';').first.trim() ?? 'application/octet-stream',
      bytes: bytes,
    );
  }

  /// Multipart upload to a knowledge space (`/spaces/{id}/upload`).
  Future<Map<String, dynamic>> platformUpload(
    String path, {
    required String filename,
    required Uint8List bytes,
    required String contentType,
    Map<String, String> fields = const {},
    Future<void>? abort,
  }) async {
    final uri = _platformUri(path, null);
    final response = await _platformAuthorized(() {
      final request = http.AbortableMultipartRequest('POST', uri, abortTrigger: abort)
        ..headers['Accept'] = 'application/json'
        ..fields.addAll(fields)
        ..files.add(http.MultipartFile.fromBytes('file', bytes, filename: filename, contentType: http.MediaType.parse(contentType)));
      return request;
    });
    final text = await response.stream.bytesToString();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _platformFailure(response.statusCode, text);
    }
    try {
      return _object(jsonDecode(text));
    } on FormatException {
      throw const PengbaoFailure('知识库响应格式无效');
    }
  }
}
