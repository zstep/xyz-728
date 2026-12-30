part of 'pengbao_service.dart';

enum TaskArtifactStatus { pending, syncing, failed, synced, unsupported }

TaskArtifactStatus taskStatusOf(String name) => switch (name) {
  'syncing' => TaskArtifactStatus.syncing,
  'failed' => TaskArtifactStatus.failed,
  'synced' => TaskArtifactStatus.synced,
  'unsupported' => TaskArtifactStatus.unsupported,
  _ => TaskArtifactStatus.pending,
};

const _maxTaskArtifactBytes = 20 * 1024 * 1024;
const _maxTaskArtifactsPerTask = 12;
const _artifactEndpoint = '/api/v1/knowledge/task-artifacts';

class TaskArtifactInput {
  const TaskArtifactInput({
    required this.name,
    required this.mediaType,
    this.bytes,
    this.content,
    this.description,
    this.sourceUrl,
    this.storage = 'mobile',
  });

  final String name;
  final String mediaType;
  final Uint8List? bytes;
  final String? content;
  final String? description;
  final String? sourceUrl;
  final String storage;
}

class TaskArtifact {
  const TaskArtifact({
    required this.id,
    required this.taskId,
    required this.taskTitle,
    required this.name,
    required this.mediaType,
    this.bytes,
    this.content,
    this.description,
    this.sourceUrl,
    required this.createdAt,
    required this.updatedAt,
    this.status = TaskArtifactStatus.pending,
    this.remoteItemId,
    this.remoteSpaceId,
    this.remoteViewerUrl,
    this.error,
    this.attempts = 0,
    this.storage = 'phone',
    this.visibility = 'private',
    this.shares = const [],
    this.sharingDirty = false,
    this.eventSeq,
  });

  factory TaskArtifact.fromJson(Map<String, dynamic> map) {
    final id = map['id'];
    final name = map['name'];
    if (id is! String || id.isEmpty || name is! String || name.isEmpty) throw _invalid;
    final rawBytes = map['bytes'];
    Uint8List? bytes;
    if (rawBytes is String && rawBytes.isNotEmpty) {
      try {
        bytes = base64Decode(rawBytes);
      } on FormatException {
        bytes = null;
      }
    }
    final updated = libraryTime(map['updated_at']);
    final visibility = map['visibility'] is String ? map['visibility'] as String : 'private';
    return TaskArtifact(
      id: id,
      taskId: map['task_id'] is String ? map['task_id'] as String : '',
      taskTitle: map['task_title'] is String ? map['task_title'] as String : '未命名任务',
      name: name,
      mediaType: map['media_type'] is String ? map['media_type'] as String : 'application/octet-stream',
      bytes: bytes,
      content: map['content'] is String ? map['content'] as String : null,
      description: map['description'] is String ? map['description'] as String : null,
      sourceUrl: map['source_url'] is String ? map['source_url'] as String : null,
      createdAt: map['created_at'] == null ? updated : libraryTime(map['created_at']),
      updatedAt: updated,
      status: taskStatusOf(map['status'] is String ? map['status'] as String : ''),
      remoteItemId: map['remote_item_id'] is String ? map['remote_item_id'] as String : null,
      remoteSpaceId: map['remote_space_id'] is String ? map['remote_space_id'] as String : null,
      remoteViewerUrl: map['remote_viewer_url'] is String ? map['remote_viewer_url'] as String : null,
      error: map['error'] is String ? map['error'] as String : null,
      attempts: (map['attempts'] as num?)?.toInt() ?? 0,
      storage: map['storage'] is String ? map['storage'] as String : 'mobile',
      visibility: const {'private', 'shared', 'public'}.contains(visibility) ? visibility : 'private',
      shares: [for (final entry in map['shares'] is List ? map['shares'] as List : const []) if (entry is Map) Map<String, dynamic>.from(entry)],
      sharingDirty: map['sharing_dirty'] == true,
      eventSeq: (map['event_seq'] as num?)?.toInt(),
    );
  }

  /// Stable idempotency key (`ta_<32 hex>`), shared with the desktop contract.
  final String id;
  final String taskId;
  final String taskTitle;
  final String name;
  final String mediaType;
  final Uint8List? bytes;
  final String? content;
  final String? description;
  final String? sourceUrl;
  final DateTime createdAt;
  final DateTime updatedAt;
  final TaskArtifactStatus status;
  final String? remoteItemId;
  final String? remoteSpaceId;
  final String? remoteViewerUrl;
  final String? error;
  final int attempts;

  /// `phone`, `desktop` or `cloud` — shown as 这台电脑 / 云端.
  final String storage;

  /// `private` (default), `shared` or `public`.
  final String visibility;
  final List<Map<String, dynamic>> shares;
  final bool sharingDirty;
  final int? eventSeq;

  Uint8List get uploadBytes {
    final raw = bytes;
    if (raw != null && raw.isNotEmpty) return raw;
    final text = content;
    if (text != null && text.isNotEmpty) return Uint8List.fromList(utf8.encode(text));
    return Uint8List(0);
  }

  String get contractArtifactKind {
    final ext = libraryExtension(name);
    final type = mediaType.toLowerCase();
    if (ext == 'html' || ext == 'htm' || type.contains('html')) return 'html';
    if (_libraryImageExts.contains(ext) || type.startsWith('image/')) return 'image';
    if (ext == 'pdf' || type == 'application/pdf') return 'pdf';
    if (_artifactReportExts.contains(ext)) return 'report';
    if (ext == 'md' || ext == 'markdown' || ext == 'txt' || type.startsWith('text/')) return 'document';
    return 'file';
  }

  String get contractResourceType => switch (contractArtifactKind) {
    'html' => 'webpage',
    'image' => 'image',
    _ => 'document',
  };

  String get artifactKind => switch (contractArtifactKind) {
    'html' => 'webpage',
    _ => contractArtifactKind,
  };

  String get visibilityLabel => switch (visibility) {
    'shared' => '授权同事 / 团队',
    'public' => '公开链接',
    _ => '仅自己可见',
  };

  TaskArtifact copyWith({
    TaskArtifactStatus? status,
    String? remoteItemId,
    String? remoteSpaceId,
    String? remoteViewerUrl,
    String? error,
    bool clearError = false,
    int? attempts,
    String? storage,
    String? visibility,
    List<Map<String, dynamic>>? shares,
    bool? sharingDirty,
    bool dropPayload = false,
    DateTime? updatedAt,
  }) => TaskArtifact(
    id: id,
    taskId: taskId,
    taskTitle: taskTitle,
    name: name,
    mediaType: mediaType,
    bytes: dropPayload ? null : bytes,
    content: dropPayload ? null : content,
    description: description,
    sourceUrl: sourceUrl,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    status: status ?? this.status,
    remoteItemId: remoteItemId ?? this.remoteItemId,
    remoteSpaceId: remoteSpaceId ?? this.remoteSpaceId,
    remoteViewerUrl: remoteViewerUrl ?? this.remoteViewerUrl,
    error: clearError ? null : (error ?? this.error),
    attempts: attempts ?? this.attempts,
    storage: storage ?? this.storage,
    visibility: visibility ?? this.visibility,
    shares: shares ?? this.shares,
    sharingDirty: sharingDirty ?? this.sharingDirty,
    eventSeq: eventSeq,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'task_id': taskId,
    'task_title': taskTitle,
    'name': name,
    'media_type': mediaType,
    if (bytes != null && status != TaskArtifactStatus.synced) 'bytes': base64Encode(bytes!),
    if (content != null && status != TaskArtifactStatus.synced) 'content': content,
    if (description != null) 'description': description,
    if (sourceUrl != null) 'source_url': sourceUrl,
    'created_at': createdAt.toIso8601String(),
    'updated_at': updatedAt.toIso8601String(),
    'status': status.name,
    if (remoteItemId != null) 'remote_item_id': remoteItemId,
    if (remoteSpaceId != null) 'remote_space_id': remoteSpaceId,
    if (remoteViewerUrl != null) 'remote_viewer_url': remoteViewerUrl,
    if (error != null) 'error': error,
    'attempts': attempts,
    'storage': storage,
    'visibility': visibility,
    'shares': shares,
    'sharing_dirty': sharingDirty,
    if (eventSeq != null) 'event_seq': eventSeq,
  };
}

class TaskArtifactSyncResult {
  const TaskArtifactSyncResult({required this.synced, required this.failed, required this.pending});

  final int synced;
  final int failed;
  final int pending;
}

const _artifactReportExts = {
  'doc',
  'docx',
  'xls',
  'xlsx',
  'ppt',
  'pptx',
  'rtf',
  'odt',
  'ods',
  'odp',
  'csv',
  'tsv',
};

String _artifactExtForMediaType(String mediaType) => switch (mediaType.toLowerCase()) {
  'image/png' => 'png',
  'image/jpeg' || 'image/jpg' => 'jpg',
  'image/webp' => 'webp',
  'image/gif' => 'gif',
  'image/svg+xml' => 'svg',
  'application/pdf' => 'pdf',
  'text/html' => 'html',
  'text/markdown' => 'md',
  'text/plain' => 'txt',
  'application/json' => 'json',
  'text/csv' => 'csv',
  _ => '',
};

String _artifactMediaTypeForName(String name, String? given) {
  if (given != null && given.trim().isNotEmpty && given != 'application/octet-stream') {
    return given.split(';').first.trim();
  }
  return switch (libraryExtension(name)) {
    'png' => 'image/png',
    'jpg' || 'jpeg' => 'image/jpeg',
    'gif' => 'image/gif',
    'webp' => 'image/webp',
    'svg' => 'image/svg+xml',
    'pdf' => 'application/pdf',
    'html' || 'htm' => 'text/html',
    'md' || 'markdown' => 'text/markdown',
    'txt' => 'text/plain',
    'json' => 'application/json',
    'csv' => 'text/csv',
    'tsv' => 'text/tab-separated-values',
    'doc' => 'application/msword',
    'docx' => 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'xls' => 'application/vnd.ms-excel',
    'xlsx' => 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    'ppt' => 'application/vnd.ms-powerpoint',
    'pptx' => 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
    _ => 'application/octet-stream',
  };
}

String _artifactMediaTypeForBytes(Uint8List bytes, String name, String? given) {
  final known = _artifactMediaTypeForName(name, given);
  if (known != 'application/octet-stream') return known;
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4e &&
      bytes[3] == 0x47) {
    return 'image/png';
  }
  if (bytes.length >= 3 && bytes[0] == 0xff && bytes[1] == 0xd8 && bytes[2] == 0xff) return 'image/jpeg';
  if (bytes.length >= 4 && bytes[0] == 0x25 && bytes[1] == 0x50 && bytes[2] == 0x44 && bytes[3] == 0x46) {
    return 'application/pdf';
  }
  if (bytes.length >= 4 && bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46) return 'image/gif';
  return 'application/octet-stream';
}

String _safeArtifactName(String? name, String mediaType, int index) {
  var cleaned = (name ?? '').trim();
  final slash = cleaned.lastIndexOf(RegExp(r'[/\\]'));
  if (slash >= 0) cleaned = cleaned.substring(slash + 1);
  cleaned = cleaned.replaceAll(RegExp(r'[\u0000-\u001f\u007f<>:"|?*]'), '').replaceAll(RegExp(r'^\.+'), '').trim();
  if (cleaned.isEmpty) {
    final ext = _artifactExtForMediaType(mediaType);
    cleaned = ext.isEmpty ? '产物-$index' : '产物-$index.$ext';
  }
  if (cleaned.length > 120) {
    final ext = libraryExtension(cleaned);
    final keep = ext.isEmpty ? 120 : 120 - ext.length - 1;
    cleaned = '${cleaned.substring(0, keep)}${ext.isEmpty ? '' : '.$ext'}';
  }
  return cleaned;
}

String _taskArtifactId(String taskId, TaskArtifactInput input) {
  final bytes = <int>[
    ...utf8.encode(taskId),
    0,
    ...utf8.encode(input.name),
    0,
    ...utf8.encode(input.mediaType),
    0,
    ...?input.bytes,
    0,
    ...utf8.encode(input.content ?? ''),
    0,
    ...utf8.encode(input.sourceUrl ?? ''),
  ];
  return 'ta_${sha256.convert(bytes).toString().substring(0, 32)}';
}

List<TaskArtifact> _trimTaskArtifacts(List<TaskArtifact> items) {
  final active = [
    for (final item in items)
      if (item.status != TaskArtifactStatus.synced || item.sharingDirty) item,
  ];
  final synced = [for (final item in items) if (item.status == TaskArtifactStatus.synced && !item.sharingDirty) item]
    ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  return [...active, ...synced.take(150)];
}

({Uint8List bytes, String mediaType})? _decodeArtifactDataUri(String value) {
  if (!value.startsWith('data:')) return null;
  final comma = value.indexOf(',');
  if (comma <= 5) return null;
  final header = value.substring(5, comma);
  final payload = value.substring(comma + 1);
  final mediaType = header.split(';').first.trim();
  if (mediaType.isEmpty) return null;
  try {
    final bytes = header.contains(';base64')
        ? base64Decode(payload.replaceAll(RegExp(r'\s+'), ''))
        : Uint8List.fromList(utf8.encode(Uri.decodeComponent(payload)));
    return (bytes: bytes, mediaType: mediaType);
  } on FormatException {
    return null;
  }
}

String? _openWebuiFileId(String url) {
  final uri = Uri.tryParse(url.startsWith('/') ? '$_server$url' : url);
  if (uri == null || uri.origin != _server) return null;
  final segments = uri.pathSegments;
  if (segments.length < 4 || segments[0] != 'api' || segments[1] != 'v1' || segments[2] != 'files') return null;
  final id = segments[3];
  if (id.isEmpty || !RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(id)) return null;
  if (segments.length > 4 && segments[4] != 'content') return null;
  return id;
}

/// Task artifacts waiting to reach the platform knowledge service, plus
/// extraction from cloud replies and desktop Bot task records.
extension PengbaoTaskArtifacts on PengbaoCloud {
  Future<({Uint8List bytes, String? contentType})?> _openWebuiFile(String id) async {
    try {
      final response = await _service._authorized(
        () => http.AbortableRequest('GET', Uri.parse('$_server/api/v1/files/${_id(id)}/content')),
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        await response.stream.drain<void>();
        return null;
      }
      final bytes = await _limited(response.stream, _maxTaskArtifactBytes, const PengbaoFailure('任务产物过大，无法同步'));
      if (bytes.isEmpty) return null;
      final type = response.headers['content-type']?.split(';').first.trim();
      return (bytes: bytes, contentType: type);
    } on Object {
      return null;
    }
  }

  /// Pull deliverables (images, files, generated images) out of one assistant
  /// message from the cloud chat API. Never throws for a malformed message.
  Future<List<TaskArtifactInput>> taskArtifactsFromMessage(CloudJson message) async {
    final out = <TaskArtifactInput>[];
    final seen = <String>{};

    void addBytes(Uint8List? bytes, {String? name, String? contentType}) {
      if (bytes == null || bytes.isEmpty || bytes.length > _maxTaskArtifactBytes) return;
      if (out.length >= _maxTaskArtifactsPerTask) return;
      final digest = sha256.convert(bytes).toString();
      if (!seen.add('bytes:$digest')) return;
      final mediaType = _artifactMediaTypeForBytes(bytes, name ?? '', contentType);
      final safe = _safeArtifactName(name, mediaType, out.length + 1);
      out.add(TaskArtifactInput(name: safe, mediaType: mediaType, bytes: bytes));
    }

    void addContent(String? content, {String? name, String? contentType}) {
      if (content == null || content.trim().isEmpty) return;
      if (out.length >= _maxTaskArtifactsPerTask) return;
      final mediaType = _artifactMediaTypeForName(name ?? '', contentType ?? 'text/plain');
      final safe = _safeArtifactName(name, mediaType, out.length + 1);
      final digest = sha256.convert(utf8.encode('$safe\u0000$mediaType\u0000$content')).toString();
      if (!seen.add('content:$digest')) return;
      out.add(TaskArtifactInput(name: safe, mediaType: mediaType, content: content));
    }

    Future<void> addUrl(String? url, {String? name, String? contentType}) async {
      if (url == null || url.trim().isEmpty) return;
      final value = url.trim();
      final data = _decodeArtifactDataUri(value);
      if (data != null) {
        final type = data.mediaType;
        final guessed = _artifactMediaTypeForBytes(data.bytes, name ?? '', type);
        addBytes(data.bytes, name: name ?? '产物-${out.length + 1}.${_artifactExtForMediaType(guessed)}', contentType: type);
        return;
      }
      final id = _openWebuiFileId(value);
      if (id == null) return;
      final fetched = await _openWebuiFile(id);
      if (fetched == null) return;
      final type = _artifactMediaTypeForBytes(fetched.bytes, name ?? '', contentType ?? fetched.contentType);
      final safeName = name ?? '产物-${out.length + 1}${_artifactExtForMediaType(type).isEmpty ? '' : '.${_artifactExtForMediaType(type)}'}';
      addBytes(fetched.bytes, name: safeName, contentType: type);
    }

    Future<void> handle(Map<dynamic, dynamic> entry) async {
      final type = entry['type'];
      final contentType = entry['content_type'] ?? entry['mediaType'] ?? entry['mime'];
      String? name;
      for (final key in const ['name', 'filename', 'title']) {
        if (entry[key] is String && (entry[key] as String).trim().isNotEmpty) name = entry[key] as String;
      }
      final file = entry['file'];
      if (name == null && file is Map && file['filename'] is String) name = file['filename'] as String;
      if (type == 'image_generation_call' && entry['result'] is String) {
        final raw = entry['result'] as String;
        final data = _decodeArtifactDataUri(raw) ?? _decodeRawBase64(raw, 'image/png');
        if (data != null) {
          addBytes(
            data.bytes,
            name: name ?? '图片-${out.length + 1}.${_artifactExtForMediaType(data.mediaType)}',
            contentType: data.mediaType,
          );
        }
        return;
      }
      if (entry['content'] is List) {
        for (final part in entry['content'] as List) {
          if (part is Map) await handle(part);
        }
        return;
      }
      if (type == 'image_url' || type == 'input_image' || type == 'image') {
        final imageUrl = entry['image_url'];
        final url = imageUrl is Map ? imageUrl['url'] : (imageUrl ?? entry['url']);
        await addUrl(url is String ? url : null, name: name, contentType: contentType is String ? contentType : null);
        return;
      }
      final content = entry['content'] ?? entry['html'] ?? entry['text'];
      if (content is String && content.trim().isNotEmpty && (type == 'file' || type == 'artifact' || type == 'webpage' || type == 'document')) {
        addContent(content, name: name, contentType: contentType is String ? contentType : null);
        return;
      }
      final data = entry['data'] ?? entry['base64'];
      if (data is String && data.isNotEmpty && (type == 'file' || type == 'artifact' || type == 'image')) {
        final decoded = _decodeArtifactDataUri(data) ?? _decodeRawBase64(data, _artifactMediaTypeForName(name ?? '', contentType is String ? contentType : null));
        if (decoded != null) {
          addBytes(decoded.bytes, name: name, contentType: decoded.mediaType);
        }
        return;
      }
      final url = entry['url'] ?? entry['source_url'];
      if (url is String) await addUrl(url, name: name, contentType: contentType is String ? contentType : null);
    }

    final files = message['files'];
    if (files is List) {
      for (final entry in files) {
        if (entry is! Map) continue;
        final type = entry['type'];
        if (type == 'collection' || type == 'webpage') continue;
        await handle(entry);
      }
    }
    final output = message['output'];
    if (output is List) {
      for (final entry in output) {
        if (entry is Map) await handle(entry);
      }
    }
    final content = message['content'];
    if (content is String && content.isNotEmpty) {
      final dataImages = RegExp(
        r'data:image/[a-zA-Z0-9.+-]+;base64,[A-Za-z0-9+/]+={0,2}',
        caseSensitive: false,
      ).allMatches(content);
      for (final match in dataImages) {
        final decoded = _decodeArtifactDataUri(match.group(0)!);
        if (decoded != null) {
          addBytes(
            decoded.bytes,
            name: '图片-${out.length + 1}.${_artifactExtForMediaType(decoded.mediaType)}',
            contentType: decoded.mediaType,
          );
        }
      }
      final links = RegExp(r'!?\[([^\]]*)\]\(([^)\s]+)\)').allMatches(content);
      for (final match in links) {
        final alt = (match.group(1) ?? '').trim();
        final target = match.group(2) ?? '';
        if (_openWebuiFileId(target) != null) {
          await addUrl(target, name: alt.isEmpty ? null : alt);
        }
      }
    }
    return out;
  }

  /// Queue artifacts as pending for one task; duplicates are ignored.
  Future<int> enqueueTaskArtifacts({
    required String taskId,
    required String taskTitle,
    required List<TaskArtifactInput> artifacts,
  }) async {
    _check();
    if (artifacts.isEmpty || taskId.isEmpty) return 0;
    final existing = taskArtifacts();
    final ids = {for (final item in existing) item.id};
    final next = [...existing];
    final now = DateTime.now().toUtc();
    var added = 0;
    for (final input in artifacts) {
      if (input.bytes != null && input.bytes!.length > _maxTaskArtifactBytes) continue;
      if ((input.content == null || input.content!.trim().isEmpty) && (input.bytes == null || input.bytes!.isEmpty)) {
        continue;
      }
      final id = _taskArtifactId(taskId, input);
      if (!ids.add(id)) continue;
      next.add(
        TaskArtifact(
          id: id,
          taskId: taskId,
          taskTitle: taskTitle,
          name: input.name,
          mediaType: input.mediaType,
          bytes: input.bytes,
          content: input.content,
          description: input.description ?? '任务产物 · $taskTitle',
          sourceUrl: input.sourceUrl,
          createdAt: now,
          updatedAt: now,
          storage: input.storage,
        ),
      );
      added++;
    }
    if (added > 0) saveTaskArtifacts(_trimTaskArtifacts(next));
    return added;
  }

  Future<({String itemId, String? spaceId, String? viewerUrl})> _ingestTaskArtifact(TaskArtifact artifact) async {
    final bytes = artifact.uploadBytes;
    if (bytes.isEmpty) throw const PengbaoFailure('缺少产物内容，无法同步到知识库');
    if (bytes.length > _maxTaskArtifactBytes) {
      throw const PengbaoFailure('文件超过 20 MiB 上传限制', statusCode: 413);
    }
    final sha = sha256.convert(bytes).toString();
    final kind = artifact.contractArtifactKind;
    final resourceType = artifact.contractResourceType;
    final storageLocation = artifact.storage == 'desktop' ? 'local' : 'cloud';
    final metadata = <String, dynamic>{
      'source': 'task_artifact',
      'artifact_id': artifact.id,
      'task_id': artifact.taskId,
      'task_title': artifact.taskTitle,
      'session_id': artifact.taskId,
      'filename': artifact.name,
      'artifact_kind': kind,
      'mime_type': artifact.mediaType,
      'visibility': artifact.visibility,
      'shares': artifact.shares,
      'storage_location': storageLocation,
      'client': 'mobile',
      if (artifact.sourceUrl != null && artifact.sourceUrl!.isNotEmpty) 'source_url': artifact.sourceUrl,
      if (artifact.eventSeq != null) 'event_seq': artifact.eventSeq,
      if (artifact.description != null && artifact.description!.isNotEmpty) 'description': artifact.description,
    };
    final response = await _service.platformUpload(
      _artifactEndpoint,
      filename: artifact.name,
      bytes: bytes,
      contentType: artifact.mediaType,
      fields: {
        'artifact_id': artifact.id,
        'task_id': artifact.taskId,
        'task_title': artifact.taskTitle,
        'artifact_name': artifact.name,
        'filename': artifact.name,
        'title': artifact.name,
        if (artifact.description != null && artifact.description!.isNotEmpty) 'description': artifact.description!,
        'resource_type': resourceType,
        'artifact_kind': kind,
        'mime_type': artifact.mediaType,
        'content_type': artifact.mediaType,
        'source': 'artifact',
        'visibility': artifact.visibility,
        'shares': jsonEncode(artifact.shares),
        'sha256': sha,
        'size': '${bytes.length}',
        'created_at': artifact.createdAt.toIso8601String(),
        'updated_at': artifact.updatedAt.toIso8601String(),
        'session_id': artifact.taskId,
        'client': 'mobile',
        'storage_location': storageLocation,
        if (artifact.eventSeq != null) 'event_seq': '${artifact.eventSeq}',
        'metadata': jsonEncode(metadata),
      },
    );
    return _parseTaskArtifactResponse(response);
  }

  /// Push pending/failed task artifacts through the platform contract
  /// (`POST /task-artifacts`) and replay sharing updates. When the endpoint is
  /// not live yet (404/405/501) rows stay in the local pending queue.
  Future<TaskArtifactSyncResult> syncTaskArtifacts({Future<void>? abort}) async {
    _check();
    final items = taskArtifacts();
    final todo = [
      for (final item in items)
        if (item.status != TaskArtifactStatus.synced || item.sharingDirty) item,
    ];
    if (todo.isEmpty) return const TaskArtifactSyncResult(synced: 0, failed: 0, pending: 0);
    final updated = [...items];
    var synced = 0;
    var failed = 0;
    for (final artifact in todo) {
      _check();
      if (artifact.status == TaskArtifactStatus.unsupported) continue;
      if (artifact.status == TaskArtifactStatus.synced && artifact.sharingDirty) {
        try {
          await _updateTaskArtifactSharingRemote(artifact);
          _replaceTaskArtifact(updated, artifact.copyWith(sharingDirty: false, clearError: true, updatedAt: DateTime.now().toUtc()));
        } on PengbaoFailure catch (error) {
          if (error.statusCode == 401) {
            saveTaskArtifacts(updated);
            rethrow;
          }
          final unavailable = const {404, 405, 501}.contains(error.statusCode);
          _replaceTaskArtifact(
            updated,
            artifact.copyWith(
              sharingDirty: true,
              error: unavailable ? '平台任务产物授权接口尚未上线，已保存在本机，稍后自动重试。' : '权限同步失败：${error.message}',
            ),
          );
        } on Object {
          _replaceTaskArtifact(updated, artifact.copyWith(sharingDirty: true, error: '权限同步失败，请稍后重试'));
        }
        saveTaskArtifacts(updated);
        continue;
      }
      try {
        final result = await _ingestTaskArtifact(artifact);
        _replaceTaskArtifact(
          updated,
          artifact.copyWith(
            status: TaskArtifactStatus.synced,
            remoteItemId: result.itemId,
            remoteSpaceId: result.spaceId,
            remoteViewerUrl: result.viewerUrl,
            sharingDirty: false,
            clearError: true,
            attempts: artifact.attempts + 1,
            storage: 'cloud',
            dropPayload: true,
            updatedAt: DateTime.now().toUtc(),
          ),
        );
        synced++;
      } on PengbaoFailure catch (error) {
        if (error.statusCode == 401) {
          saveTaskArtifacts(updated);
          rethrow;
        }
        if (error.statusCode == 413) {
          _replaceTaskArtifact(
            updated,
            artifact.copyWith(
              status: TaskArtifactStatus.unsupported,
              error: error.message,
              attempts: artifact.attempts + 1,
            ),
          );
        } else if (const {404, 405, 501}.contains(error.statusCode)) {
          _replaceTaskArtifact(
            updated,
            artifact.copyWith(
              status: TaskArtifactStatus.pending,
              error: '平台任务产物入库接口尚未上线，已加入本地待同步队列，稍后自动重试。',
              attempts: artifact.attempts + 1,
            ),
          );
        } else {
          _replaceTaskArtifact(
            updated,
            artifact.copyWith(
              status: TaskArtifactStatus.failed,
              error: error.message,
              attempts: artifact.attempts + 1,
              updatedAt: DateTime.now().toUtc(),
            ),
          );
          failed++;
        }
      } on Object {
        _replaceTaskArtifact(
          updated,
          artifact.copyWith(
            status: TaskArtifactStatus.failed,
            error: '同步失败，请稍后重试',
            attempts: artifact.attempts + 1,
            updatedAt: DateTime.now().toUtc(),
          ),
        );
        failed++;
      }
      saveTaskArtifacts(updated);
    }
    saveTaskArtifacts(updated);
    final pending = updated
        .where((item) => item.status == TaskArtifactStatus.pending || item.status == TaskArtifactStatus.syncing)
        .length;
    return TaskArtifactSyncResult(synced: synced, failed: failed, pending: pending);
  }

  Future<void> _updateTaskArtifactSharingRemote(TaskArtifact artifact, {String? itemId}) async {
    final remoteItemId = itemId ?? artifact.remoteItemId;
    await _service.platformJson(
      'PATCH',
      '$_artifactEndpoint/${Uri.encodeComponent(artifact.id)}',
      body: {
        'visibility': artifact.visibility,
        'shares': artifact.shares,
        if (remoteItemId != null && remoteItemId.isNotEmpty) 'item_id': remoteItemId,
      },
    );
  }

  /// Persist sharing for a queued artifact; synced ones also PATCH the
  /// platform immediately, others replay on the next ingest. Returns the
  /// updated queue row, or null when the artifact only exists remotely.
  Future<TaskArtifact?> updateTaskArtifactSharing(
    String artifactId, {
    required String visibility,
    required List<Map<String, dynamic>> shares,
    String? itemId,
  }) async {
    _check();
    final items = taskArtifacts();
    final index = items.indexWhere((item) => item.id == artifactId);
    if (index >= 0) {
      var artifact = items[index].copyWith(visibility: visibility, shares: shares, updatedAt: DateTime.now().toUtc());
      if (artifact.status == TaskArtifactStatus.synced) {
        try {
          await _updateTaskArtifactSharingRemote(artifact, itemId: itemId);
          artifact = artifact.copyWith(sharingDirty: false, clearError: true);
        } on PengbaoFailure catch (error) {
          if (error.statusCode == 401) rethrow;
          final unavailable = const {404, 405, 501}.contains(error.statusCode);
          artifact = artifact.copyWith(
            sharingDirty: true,
            error: unavailable ? '平台任务产物授权接口尚未上线，已保存在本机，稍后自动重试。' : '权限同步失败：${error.message}',
          );
        } on Object {
          artifact = artifact.copyWith(sharingDirty: true, error: '权限同步失败，请稍后重试');
        }
      } else {
        artifact = artifact.copyWith(sharingDirty: true, clearError: true);
      }
      items[index] = artifact;
      saveTaskArtifacts(items);
      return artifact;
    }
    await _service.platformJson(
      'PATCH',
      '$_artifactEndpoint/${Uri.encodeComponent(artifactId)}',
      body: {
        'visibility': visibility,
        'shares': shares,
        if (itemId != null && itemId.isNotEmpty) 'item_id': itemId,
      },
    );
    _check();
    return null;
  }

  void _replaceTaskArtifact(List<TaskArtifact> items, TaskArtifact next) {
    final index = items.indexWhere((item) => item.id == next.id);
    if (index >= 0) {
      items[index] = next;
    } else {
      items.add(next);
    }
  }
}

({String itemId, String? spaceId, String? viewerUrl}) _parseTaskArtifactResponse(Map<String, dynamic> response) {
  String? itemId;
  String? spaceId;
  String? viewerUrl;
  final item = response['item'];
  if (item is Map) {
    itemId = _stringOf(item['item_id'] ?? item['id']);
    spaceId = _stringOf(item['space_id']);
    viewerUrl = _stringOf(item['viewer_url']);
    final metadata = item['metadata'];
    if (viewerUrl == null && metadata is Map) viewerUrl = _stringOf(metadata['viewer_url']);
  }
  final artifact = response['artifact'];
  if (artifact is Map) {
    itemId ??= _stringOf(artifact['item_id'] ?? artifact['id']);
    spaceId ??= _stringOf(artifact['space_id']);
    viewerUrl ??= _stringOf(artifact['viewer_url']);
  }
  itemId ??= _stringOf(response['item_id'] ?? response['id']);
  spaceId ??= _stringOf(response['space_id']);
  viewerUrl ??= _stringOf(response['viewer_url']);
  if (itemId == null || itemId.isEmpty) throw _invalid;
  return (itemId: itemId, spaceId: spaceId, viewerUrl: viewerUrl);
}

String? _stringOf(Object? value) => value is String && value.isNotEmpty ? value : null;

({Uint8List bytes, String mediaType})? _decodeRawBase64(String value, String mediaType) {
  try {
    final bytes = base64Decode(value.replaceAll(RegExp(r'\s+'), ''));
    if (bytes.isEmpty) return null;
    return (bytes: bytes, mediaType: mediaType);
  } on FormatException {
    return null;
  }
}

/// Inputs carried by desktop DS Bot task records when they declare made
/// files inline (future host contract); records without inline data are
/// skipped so the phone never invents bytes.
List<({String taskId, String taskTitle, List<TaskArtifactInput> artifacts})> taskArtifactsFromHostState(CloudJson raw) {
  final out = <({String taskId, String taskTitle, List<TaskArtifactInput> artifacts})>[];
  final bots = raw['bots'];
  if (bots is! List) return out;
  for (final botEntry in bots) {
    if (botEntry is! Map) continue;
    final tasks = botEntry['tasks'];
    if (tasks is! List) continue;
    for (final taskEntry in tasks) {
      if (taskEntry is! Map) continue;
      final taskId = taskEntry['id'] is String ? taskEntry['id'] as String : '';
      if (taskId.isEmpty) continue;
      final title = taskEntry['title'] is String && (taskEntry['title'] as String).trim().isNotEmpty
          ? taskEntry['title'] as String
          : '未命名任务';
      final artifacts = <TaskArtifactInput>[];
      for (final key in const ['artifacts', 'made', 'outputs', 'files']) {
        final rows = taskEntry[key];
        if (rows is! List) continue;
        for (final row in rows) {
          if (row is! Map) continue;
          final path = row['path'] is String ? row['path'] as String : '';
          final rawName = row['name'] ?? row['filename'] ?? row['title'] ?? path;
          final contentType = row['mediaType'] ?? row['content_type'] ?? row['mime'];
          final mediaType = _artifactMediaTypeForName(rawName is String ? rawName : '', contentType is String ? contentType : null);
          final name = _safeArtifactName(rawName is String ? rawName : null, mediaType, artifacts.length + 1);
          final text = row['content'] ?? row['html'] ?? row['text'] ?? row['markdown'];
          if (text is String && text.trim().isNotEmpty) {
            artifacts.add(TaskArtifactInput(name: name, mediaType: mediaType, content: text, storage: 'desktop'));
            continue;
          }
          final data = row['data'] ?? row['base64'];
          if (data is String && data.isNotEmpty) {
            final decoded = _decodeArtifactDataUri(data) ?? _decodeRawBase64(data, mediaType);
            if (decoded != null && decoded.bytes.length <= _maxTaskArtifactBytes) {
              artifacts.add(
                TaskArtifactInput(
                  name: name,
                  mediaType: _artifactMediaTypeForBytes(decoded.bytes, name, contentType is String ? contentType : decoded.mediaType),
                  bytes: decoded.bytes,
                  storage: 'desktop',
                ),
              );
            }
          }
        }
      }
      if (artifacts.isNotEmpty) out.add((taskId: taskId, taskTitle: title, artifacts: artifacts));
    }
  }
  return out;
}
