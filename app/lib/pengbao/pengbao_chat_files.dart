part of 'pengbao_service.dart';

/// Largest chat attachment / library file opened inside the phone app.
const maxPengbaoFileBytes = 64 * 1024 * 1024;

/// A file the phone cannot obtain, with a sentence a person can act on.
class PengbaoFileUnavailable implements Exception {
  const PengbaoFileUnavailable(this.message);

  final String message;

  @override
  String toString() => message;
}

({Uint8List bytes, String mediaType})? pengbaoDecodeDataUri(String value) {
  final data = _decodeArtifactDataUri(value.trim());
  return data == null ? null : (bytes: data.bytes, mediaType: data.mediaType);
}

String? _pengbaoFileString(Map file, String key) {
  final value = file[key];
  return value is String && value.trim().isNotEmpty ? value.trim() : null;
}

Map<String, dynamic>? _pengbaoMap(Object? value) => value is Map ? Map<String, dynamic>.from(value) : null;

List<Map<String, dynamic>> _pengbaoMapList(Object? value) => [
  for (final entry in value is List ? value : const [])
    if (entry is Map) Map<String, dynamic>.from(entry),
];

final _pengbaoFileIdRe = RegExp(r'^[a-zA-Z0-9_-]+$');

/// The file id behind `/api/v1/files/<id>/content` on the Pengbao site.
String? pengbaoFileIdFromUrl(String? raw) {
  if (raw == null) return null;
  final value = raw.trim();
  if (value.isEmpty || value.startsWith('data:')) return null;
  final target = value.startsWith('/')
      ? '$_server$value'
      : value.startsWith('api/')
      ? '$_server/$value'
      : value;
  final uri = Uri.tryParse(target);
  if (uri == null || uri.scheme != 'https' || !uri.hasAuthority || uri.origin != _server) return null;
  final segments = uri.pathSegments;
  if (segments.length < 4 || segments[0] != 'api' || segments[1] != 'v1' || segments[2] != 'files') return null;
  final id = segments[3];
  if (!_pengbaoFileIdRe.hasMatch(id)) return null;
  if (segments.length > 4 && segments[4] != 'content') return null;
  return id;
}

String? pengbaoFileIdOf(Map<String, dynamic> file) {
  for (final key in const ['id', 'file_id', 'fileId']) {
    final value = _pengbaoFileString(file, key);
    if (value != null && _pengbaoFileIdRe.hasMatch(value)) return value;
  }
  final nested = _pengbaoMap(file['file']);
  if (nested != null) {
    final value = _pengbaoFileString(nested, 'id');
    if (value != null && _pengbaoFileIdRe.hasMatch(value)) return value;
  }
  for (final key in const ['url', 'source_url', 'content_url']) {
    final value = _pengbaoFileString(file, key);
    if (value == null) continue;
    final id = pengbaoFileIdFromUrl(value);
    if (id != null) return id;
  }
  final imageUrl = file['image_url'];
  if (imageUrl is String) {
    final id = pengbaoFileIdFromUrl(imageUrl);
    if (id != null) return id;
  } else if (imageUrl is Map) {
    final id = pengbaoFileIdFromUrl(imageUrl['url'] is String ? imageUrl['url'] as String : null);
    if (id != null) return id;
  }
  // `pengbao_upload.dart` stores the id in `url` for files sent from the phone.
  final bare = _pengbaoFileString(file, 'url');
  if (bare != null && _pengbaoFileIdRe.hasMatch(bare)) return bare;
  return null;
}

String? pengbaoAttachmentContentType(Map<String, dynamic> file) {
  for (final key in const ['content_type', 'contentType', 'mime_type', 'media_type', 'mediaType', 'mime']) {
    final value = _pengbaoFileString(file, key);
    if (value != null) {
      final type = value.split(';').first.trim().toLowerCase();
      if (type.isNotEmpty) return type;
    }
  }
  final nested = _pengbaoMap(file['file']);
  if (nested != null) {
    for (final key in const ['content_type', 'contentType', 'mime_type', 'media_type', 'mime']) {
      final value = _pengbaoFileString(nested, key);
      if (value != null) return value.split(';').first.trim().toLowerCase();
    }
    final meta = _pengbaoMap(nested['meta']);
    if (meta != null) {
      for (final key in const ['content_type', 'mime_type', 'media_type', 'mime']) {
        final value = _pengbaoFileString(meta, key);
        if (value != null) return value.split(';').first.trim().toLowerCase();
      }
    }
  }
  final image = file['image_url'];
  if (image is Map) {
    final value = _pengbaoFileString(image, 'content_type') ?? _pengbaoFileString(image, 'mime_type');
    if (value != null) return value.split(';').first.trim().toLowerCase();
  }
  if (file['type'] == 'image_generation_call') return 'image/png';
  return null;
}

String? _pengbaoImportName(Map<String, dynamic> file) {
  for (final key in const ['name', 'filename', 'file_name', 'title']) {
    final value = _pengbaoFileString(file, key);
    if (value != null) return value;
  }
  final nested = _pengbaoMap(file['file']);
  if (nested != null) {
    for (final key in const ['filename', 'name']) {
      final value = _pengbaoFileString(nested, key);
      if (value != null) return value;
    }
  }
  return null;
}

bool pengbaoAttachmentIsImage(Map<String, dynamic> file) {
  final type = file['type'];
  if (const {'image', 'image_url', 'input_image', 'image_generation_call', 'remote_image'}.contains(type)) return true;
  final mime = pengbaoAttachmentContentType(file);
  if (mime != null && mime.startsWith('image/')) return true;
  final name = _pengbaoImportName(file);
  final ext = name == null ? '' : libraryExtension(name);
  return _libraryImageExts.contains(ext);
}

String pengbaoAttachmentName(Map<String, dynamic> file, {int index = 1}) {
  final named = _pengbaoImportName(file);
  if (named != null) return named;
  final type = (file['type'] ?? '').toString();
  final id = pengbaoFileIdOf(file);
  final suffix = id == null ? '' : ' · $id';
  if (type == 'pengbao_item') return '引用资料$suffix';
  if (type == 'pengbao_set') return '知识集$suffix';
  if (type == 'collection') return '知识库集合$suffix';
  if (type == 'webpage') return '网页引用$suffix';
  if (type.startsWith('remote_') || pengbaoAttachmentIsImage(file)) {
    final ext = _artifactExtForMediaType(pengbaoAttachmentContentType(file) ?? '');
    if (type == 'remote_file') return '文件 $index';
    return '图片 $index${ext.isEmpty ? '' : '.$ext'}';
  }
  return '附件 $index';
}

int? pengbaoAttachmentSize(Map<String, dynamic> file) {
  final direct = [file['size'], file['bytes'], file['length']];
  for (final value in direct) {
    if (value is num && value >= 0) return value.toInt();
  }
  final nested = _pengbaoMap(file['file']);
  if (nested != null) {
    for (final value in [nested['size'], nested['bytes'], _pengbaoMap(nested['meta'])?['size']]) {
      if (value is num && value >= 0) return value.toInt();
    }
  }
  return null;
}

bool pengbaoAttachmentIsLibraryRef(Map<String, dynamic> file) {
  final type = file['type'];
  if (const {'pengbao_item', 'pengbao_set', 'collection'}.contains(type)) return true;
  // A generated webpage (`output`) carries its HTML inline; a reference-only
  // webpage names a library item.
  if (type == 'webpage') {
    return _pengbaoInlineText(file) == null && _pengbaoDataUrl(file) == null && _pengbaoRawBase64(file) == null;
  }
  return false;
}

bool pengbaoAttachmentIsRemote(Map<String, dynamic> file) => (file['type'] ?? '').toString().startsWith('remote_');

String? _pengbaoInlineText(Map<String, dynamic> file) {
  for (final key in const ['content', 'html', 'text']) {
    final value = file[key];
    if (value is String && value.trim().isNotEmpty) return value;
  }
  return null;
}

String? _pengbaoDataUrl(Map<String, dynamic> file) {
  for (final key in const ['url', 'result', 'data', 'base64', 'source_url']) {
    final value = file[key];
    if (value is String && value.trim().startsWith('data:')) return value.trim();
  }
  final image = file['image_url'];
  if (image is String && image.trim().startsWith('data:')) return image.trim();
  if (image is Map && image['url'] is String && (image['url'] as String).trim().startsWith('data:')) {
    return (image['url'] as String).trim();
  }
  return null;
}

String? _pengbaoRawBase64(Map<String, dynamic> file) {
  final type = file['type'];
  if (type == 'image_generation_call' || type == 'image') {
    final value = file['result'];
    if (value is String && value.trim().isNotEmpty && !value.trim().startsWith('data:')) return value.trim();
    if (type == 'image_generation_call') return null;
  }
  if (!const {'file', 'artifact', 'image'}.contains(type)) return null;
  for (final key in const ['data', 'base64']) {
    final value = file[key];
    if (value is String && value.trim().isNotEmpty && !value.trim().startsWith('data:')) return value.trim();
  }
  return null;
}

String pengbaoAttachmentMime(Map<String, dynamic> file, {String? name}) {
  final given = pengbaoAttachmentContentType(file);
  if (given != null && given != 'application/octet-stream' && given != 'binary/octet-stream') return given;
  final resolved = name ?? _pengbaoImportName(file);
  final guessed = resolved == null ? null : lookupMimeType(resolved);
  if (guessed != null && guessed != 'application/octet-stream') return guessed;
  if (pengbaoAttachmentIsImage(file)) return 'image/png';
  return given ?? 'application/octet-stream';
}

bool pengbaoAttachmentHasSource(Map<String, dynamic> file) {
  if (pengbaoAttachmentIsLibraryRef(file) || pengbaoAttachmentIsRemote(file)) return true;
  return _pengbaoInlineText(file) != null ||
      _pengbaoDataUrl(file) != null ||
      _pengbaoRawBase64(file) != null ||
      pengbaoFileIdOf(file) != null;
}

/// Files a chat message carries: its `files` list plus deliverable entries in
/// an assistant message's `output` list. Inline content and generated images
/// stay in the returned maps so previewers can read them without a network call.
List<Map<String, dynamic>> pengbaoMessageAttachments(Map<String, dynamic> message) {
  final out = <Map<String, dynamic>>[];
  final seen = <String>{};

  void add(Map<String, dynamic> entry) {
    final type = (entry['type'] ?? '').toString();
    if (const {'text', 'reasoning', 'tool-call', 'tool_call'}.contains(type)) return;
    if (!pengbaoAttachmentHasSource(entry)) return;
    final key = pengbaoFileIdOf(entry) ??
        _pengbaoFileString(entry, 'url') ??
        _pengbaoFileString(entry, 'source_url');
    if (key != null && !seen.add(key)) return;
    out.add(entry);
  }

  for (final entry in _pengbaoMapList(message['files'])) {
    add(entry);
  }
  for (final entry in _pengbaoMapList(message['output'])) {
    final type = (entry['type'] ?? '').toString();
    if (type == 'image_generation_call') {
      final result = entry['result'];
      if (result is String && result.isNotEmpty) {
        add({
          'type': 'image',
          'name': '图片 ${out.length + 1}.png',
          'content_type': 'image/png',
          'result': result,
        });
      }
      continue;
    }
    if (type == 'webpage' && _pengbaoInlineText(entry) != null) {
      add({
        ...entry,
        'type': 'file',
        'name': _pengbaoImportName(entry) ?? '网页 ${out.length + 1}.html',
        'content_type': pengbaoAttachmentContentType(entry) ?? 'text/html',
      });
      continue;
    }
    if (const {'file', 'artifact', 'document', 'webpage', 'image', 'image_url', 'input_image', 'remote_file', 'remote_image'}
        .contains(type)) {
      add(entry);
    }
  }
  return out;
}

extension PengbaoChatFileFetch on PengbaoCloud {
  /// Raw bytes of one chat attachment, wherever the message kept them:
  /// inline text, a data URL, base64, or `/api/v1/files/<id>/content`.
  Future<({Uint8List bytes, String? contentType})> attachmentContent(
    Map<String, dynamic> file, {
    int maxBytes = maxPengbaoFileBytes,
  }) async {
    _check();
    final text = _pengbaoInlineText(file);
    if (text != null) {
      return (
        bytes: Uint8List.fromList(utf8.encode(text)),
        contentType: pengbaoAttachmentContentType(file) ?? pengbaoAttachmentMime(file),
      );
    }
    final dataUrl = _pengbaoDataUrl(file);
    if (dataUrl != null) {
      final decoded = pengbaoDecodeDataUri(dataUrl);
      if (decoded == null) throw const PengbaoFailure('附件内容无法解析');
      return (bytes: decoded.bytes, contentType: decoded.mediaType);
    }
    final rawBase64 = _pengbaoRawBase64(file);
    if (rawBase64 != null) {
      final decoded = _decodeArtifactDataUri(rawBase64) ?? _decodeRawBase64(rawBase64, pengbaoAttachmentMime(file));
      if (decoded == null || decoded.bytes.isEmpty) throw const PengbaoFailure('附件内容无法解析');
      return (bytes: decoded.bytes, contentType: pengbaoAttachmentContentType(file) ?? decoded.mediaType);
    }
    final id = pengbaoFileIdOf(file);
    if (id == null) throw const PengbaoFailure('该附件缺少文件地址，无法打开');
    return fileContent(id, maxBytes: maxBytes);
  }

  /// Content of one Pengbao upload (`/api/v1/files/<id>/content`).
  Future<({Uint8List bytes, String? contentType})> fileContent(
    String id, {
    int maxBytes = maxPengbaoFileBytes,
  }) async {
    _check();
    final safe = _id(id);
    final response = await _service._authorized(
      () => http.AbortableRequest('GET', Uri.parse('$_server/api/v1/files/$safe/content')),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final status = response.statusCode;
      await response.stream.drain<void>();
      // A 401 already signed the account out through `_authorized`; its own
      // session check would otherwise mask the login error.
      if (status != 401) _check();
      throw switch (status) {
        401 => const PengbaoFailure('登录已失效，请重新登录', statusCode: 401),
        403 => const PengbaoFailure('没有权限访问该文件', statusCode: 403),
        404 || 410 => const PengbaoFailure('文件不存在或已被删除', statusCode: 404),
        413 => const PengbaoFailure('文件过大，无法在手机内打开', statusCode: 413),
        >= 500 => PengbaoFailure('文件服务暂时不可用，请稍后重试', statusCode: status),
        _ => PengbaoFailure('文件下载失败（$status）', statusCode: status),
      };
    }
    final bytes = await _limited(
      response.stream,
      maxBytes,
      const PengbaoFailure('文件过大，无法在手机内打开'),
    );
    _check();
    if (bytes.isEmpty) throw const PengbaoFailure('文件内容为空');
    final type = response.headers['content-type']?.split(';').first.trim();
    return (bytes: bytes, contentType: type == null || type.isEmpty ? null : type);
  }
}
