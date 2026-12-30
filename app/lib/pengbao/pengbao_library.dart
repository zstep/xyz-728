part of 'pengbao_service.dart';

/// The unified resource library, backed by the Pengbao platform knowledge
/// contract (`data.ecombus.net/api/v1/knowledge`) shared with Desktop.

enum LibrarySection { recent, tasks, mine, team, connect }

class LibrarySpace {
  const LibrarySpace({
    required this.id,
    required this.name,
    this.description = '',
    this.kind = '',
    this.ownerId = '',
    this.projectId,
    this.projectName = '',
    this.projectSlug = '',
    this.access = '',
    this.visibility = '',
    this.status = '',
    this.canManage = false,
    this.itemCount = 0,
    this.indexedCount = 0,
    this.createdAt,
    this.updatedAt,
  });

  factory LibrarySpace.fromJson(Map<String, dynamic> map) {
    final id = map['id'];
    if (id is! String || id.isEmpty) throw _invalid;
    return LibrarySpace(
      id: id,
      name: map['name'] is String ? map['name'] as String : '未命名知识空间',
      description: map['description'] is String ? map['description'] as String : '',
      kind: map['kind'] is String ? map['kind'] as String : '',
      ownerId: map['owner_id'] is String ? map['owner_id'] as String : '',
      projectId: map['project_id'] is String ? map['project_id'] as String : null,
      projectName: map['project_name'] is String ? map['project_name'] as String : '',
      projectSlug: map['project_slug'] is String ? map['project_slug'] as String : '',
      access: map['access'] is String ? map['access'] as String : '',
      visibility: map['visibility'] is String ? map['visibility'] as String : '',
      status: map['status'] is String ? map['status'] as String : '',
      canManage: map['can_manage'] == true,
      itemCount: (map['item_count'] as num?)?.toInt() ?? 0,
      indexedCount: (map['indexed_count'] as num?)?.toInt() ?? 0,
      createdAt: map['created_at'] == null ? null : libraryTime(map['created_at']),
      updatedAt: map['updated_at'] == null ? null : libraryTime(map['updated_at']),
    );
  }

  final String id;
  final String name;
  final String description;
  final String kind;
  final String ownerId;
  final String? projectId;
  final String projectName;
  final String projectSlug;
  final String access;
  final String visibility;
  final String status;
  final bool canManage;
  final int itemCount;
  final int indexedCount;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  bool get personal => kind == 'personal';
  bool get writable => canManage || access == 'owner';

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'description': description,
    'kind': kind,
    'owner_id': ownerId,
    if (projectId != null) 'project_id': projectId,
    'project_name': projectName,
    'project_slug': projectSlug,
    'access': access,
    'visibility': visibility,
    'status': status,
    'can_manage': canManage,
    'item_count': itemCount,
    'indexed_count': indexedCount,
    if (createdAt != null) 'created_at': createdAt!.toIso8601String(),
    if (updatedAt != null) 'updated_at': updatedAt!.toIso8601String(),
  };
}

/// One item of the platform knowledge library (or an unsynced task artifact
/// waiting in the phone's queue).
class LibraryItem {
  const LibraryItem({
    required this.id,
    this.itemId,
    this.spaceId = '',
    this.spaceName = '',
    this.spaceKind = '',
    this.resourceType = '',
    this.resourceId,
    this.sourceRef = '',
    required this.title,
    this.description = '',
    this.sourceUrl = '',
    this.viewerUrl = '',
    this.version,
    this.status = '',
    this.error,
    this.citationType = 'document',
    this.metadata = const {},
    this.access,
    this.canManage = false,
    this.lastViewedAt,
    this.createdAt,
    required this.updatedAt,
    this.content,
    this.local = false,
    this.localStatus,
  });

  factory LibraryItem.fromJson(Map<String, dynamic> map) {
    final id = map['id'];
    if (id is! String || id.isEmpty) throw _invalid;
    final metadata = map['metadata'] is Map ? Map<String, dynamic>.from(map['metadata'] as Map) : <String, dynamic>{};
    // The platform contract also promotes label/preview fields to the top
    // level; keep them in metadata so labels and previews work on both shapes.
    for (final key in const [
      'source',
      'source_kind',
      'source_label',
      'storage_location',
      'storage_label',
      'task_id',
      'task_title',
      'session_id',
      'artifact_id',
      'artifact_name',
      'artifact_kind',
      'mime_type',
      'content_type',
      'filename',
      'visibility',
      'shares',
      'preview_kind',
      'client',
    ]) {
      final value = map[key];
      if (value != null && !metadata.containsKey(key)) metadata[key] = value;
    }
    final content = map['content'];
    final viewerUrl = map['viewer_url'] is String && (map['viewer_url'] as String).isNotEmpty
        ? map['viewer_url'] as String
        : map['preview_url'] is String
        ? map['preview_url'] as String
        : '';
    return LibraryItem(
      id: id,
      itemId: map['item_id'] is String ? map['item_id'] as String : null,
      spaceId: map['space_id'] is String ? map['space_id'] as String : '',
      spaceName: map['space_name'] is String ? map['space_name'] as String : '',
      spaceKind: map['space_kind'] is String ? map['space_kind'] as String : '',
      resourceType: map['resource_type'] is String ? map['resource_type'] as String : '',
      resourceId: map['resource_id'] is String ? map['resource_id'] as String : null,
      sourceRef: map['source_ref'] is String ? map['source_ref'] as String : '',
      title: map['title'] is String && (map['title'] as String).isNotEmpty
          ? map['title'] as String
          : map['name'] is String && (map['name'] as String).isNotEmpty
          ? map['name'] as String
          : '未命名资料',
      description: map['description'] is String ? map['description'] as String : '',
      sourceUrl: map['source_url'] is String ? map['source_url'] as String : '',
      viewerUrl: viewerUrl,
      version: map['version'] is String ? map['version'] as String : null,
      status: map['status'] is String ? map['status'] as String : '',
      error: map['error'] is String ? map['error'] as String : null,
      citationType: map['citation_type'] is String ? map['citation_type'] as String : 'document',
      metadata: metadata,
      access: map['access'] is String ? map['access'] as String : null,
      canManage: map['can_manage'] == true,
      lastViewedAt: map['last_viewed_at'] == null ? null : libraryTime(map['last_viewed_at']),
      createdAt: map['created_at'] == null ? null : libraryTime(map['created_at']),
      updatedAt: libraryTime(map['updated_at'] ?? map['updatedAt']),
      content: content is String ? content : null,
      local: map['local'] == true,
      localStatus: map['local_status'] is String ? taskStatusOf(map['local_status'] as String) : null,
    );
  }

  final String id;
  final String? itemId;
  final String spaceId;
  final String spaceName;
  final String spaceKind;
  final String resourceType;
  final String? resourceId;
  final String sourceRef;
  final String title;
  final String description;
  final String sourceUrl;
  final String viewerUrl;
  final String? version;
  final String status;
  final String? error;
  final String citationType;
  final Map<String, dynamic> metadata;
  final String? access;
  final bool canManage;
  final DateTime? lastViewedAt;
  final DateTime? createdAt;
  final DateTime updatedAt;
  final String? content;

  /// True for a task artifact still waiting in the local sync queue.
  final bool local;
  final TaskArtifactStatus? localStatus;

  bool get mine => spaceKind == 'personal';
  bool get teamSpace => spaceKind == 'team' || spaceKind == 'project';
  bool get isTaskArtifact => !isHiddenLibraryItem(this) && _isTaskArtifactItem(this);

  String? get taskId {
    final meta = metadata;
    for (final key in const ['task_id', 'session_id']) {
      final value = meta[key];
      if (value is String && value.trim().isNotEmpty) return value.trim();
    }
    if (RegExp(r'^(?:task_artifact|artifact):', caseSensitive: false).hasMatch(sourceRef)) return sourceRef;
    final title = meta['task_title'];
    if (title is String && title.trim().isNotEmpty) return 'title:${title.trim()}';
    if (_isTaskArtifactItem(this)) return 'item:$id';
    return null;
  }

  String? get taskTitle {
    final value = metadata['task_title'] ?? metadata['taskTitle'];
    if (value is String && value.trim().isNotEmpty) return value.trim();
    if (isTaskArtifact) return title;
    return null;
  }

  String? get filename {
    final value = metadata['filename'] ?? metadata['artifact_name'];
    return value is String && value.isNotEmpty ? value : null;
  }

  String? get artifactId {
    final value = metadata['artifact_id'] ?? metadata['artifactId'];
    return value is String && value.isNotEmpty ? value : null;
  }

  String get visibility {
    final value = metadata['visibility'];
    return value is String && const {'private', 'shared', 'public'}.contains(value) ? value : 'private';
  }

  List<Map<String, dynamic>> get shares => [
    for (final entry in metadata['shares'] is List ? metadata['shares'] as List : const [])
      if (entry is Map) Map<String, dynamic>.from(entry),
  ];

  LibraryItem withMetadata(Map<String, dynamic> extra) {
    final merged = {...metadata};
    for (final entry in extra.entries) {
      merged.putIfAbsent(entry.key, () => entry.value);
    }
    return LibraryItem(
      id: id,
      itemId: itemId,
      spaceId: spaceId,
      spaceName: spaceName,
      spaceKind: spaceKind,
      resourceType: resourceType,
      resourceId: resourceId,
      sourceRef: sourceRef,
      title: title,
      description: description,
      sourceUrl: sourceUrl,
      viewerUrl: viewerUrl,
      version: version,
      status: status,
      error: error,
      citationType: citationType,
      metadata: merged,
      access: access,
      canManage: canManage,
      lastViewedAt: lastViewedAt,
      createdAt: createdAt,
      updatedAt: updatedAt,
      content: content,
      local: local,
      localStatus: localStatus,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    if (itemId != null) 'item_id': itemId,
    'space_id': spaceId,
    'space_name': spaceName,
    'space_kind': spaceKind,
    'resource_type': resourceType,
    if (resourceId != null) 'resource_id': resourceId,
    'source_ref': sourceRef,
    'title': title,
    'description': description,
    'source_url': sourceUrl,
    'viewer_url': viewerUrl,
    if (version != null) 'version': version,
    'status': status,
    if (error != null) 'error': error,
    'citation_type': citationType,
    'metadata': metadata,
    if (access != null) 'access': access,
    'can_manage': canManage,
    if (lastViewedAt != null) 'last_viewed_at': lastViewedAt!.toIso8601String(),
    if (createdAt != null) 'created_at': createdAt!.toIso8601String(),
    'updated_at': updatedAt.toIso8601String(),
    if (content != null) 'content': content,
    if (local) 'local': true,
    if (localStatus != null) 'local_status': localStatus!.name,
  };
}

class LibraryRaw {
  const LibraryRaw({required this.contentType, required this.bytes});

  final String contentType;
  final Uint8List bytes;
}

class LibraryShare {
  const LibraryShare({
    required this.id,
    required this.spaceId,
    required this.shareType,
    this.targetId,
    this.label = '',
    this.hasPassword = false,
    this.expiresAt,
    this.enabled = true,
    this.createdAt,
    this.shareUrl,
    this.shareToken,
  });

  factory LibraryShare.fromJson(Map<String, dynamic> map) => LibraryShare(
    id: map['id'] is String ? map['id'] as String : '',
    spaceId: map['space_id'] is String ? map['space_id'] as String : '',
    shareType: map['share_type'] is String ? map['share_type'] as String : '',
    targetId: map['target_id'] is String ? map['target_id'] as String : null,
    label: map['label'] is String ? map['label'] as String : '',
    hasPassword: map['has_password'] == true,
    expiresAt: map['expires_at'] == null ? null : libraryTime(map['expires_at']),
    enabled: map['enabled'] != false,
    createdAt: map['created_at'] == null ? null : libraryTime(map['created_at']),
    shareUrl: map['share_url'] is String ? map['share_url'] as String : null,
    shareToken: map['share_token'] is String ? map['share_token'] as String : null,
  );

  final String id;
  final String spaceId;
  final String shareType;
  final String? targetId;
  final String label;
  final bool hasPassword;
  final DateTime? expiresAt;
  final bool enabled;
  final DateTime? createdAt;
  final String? shareUrl;
  final String? shareToken;

  String get typeLabel => switch (shareType) {
    'user' => '指定用户',
    'organization' || 'team' => '团队 / 组织',
    'project_members' => '项目成员',
    'link' => '链接分享',
    _ => shareType,
  };
}

/// What a cloud turn carries to `/api/v1/chat/completions`: open-webui's
/// retrieval layer reads `collection` (knowledge base) and `webpage` entries
/// from the request's top-level `files`.
class LibraryReference {
  const LibraryReference({required this.id, required this.type, required this.name});

  factory LibraryReference.of(LibraryItem item) => LibraryReference(id: item.id, type: item.resourceType, name: item.title);

  final String id;
  final String type;
  final String name;

  Map<String, dynamic> toFile() => {'id': id, 'type': type, 'name': name};
}

class LibraryTaskGroup {
  const LibraryTaskGroup({required this.id, required this.title, required this.updatedAt, required this.items});

  final String id;
  final String title;
  final DateTime updatedAt;
  final List<LibraryItem> items;
}

DateTime libraryTime(Object? value) {
  if (value is num && value > 0) {
    final n = value.toInt();
    // Knowledge rows may use seconds, milliseconds or epoch nanoseconds.
    final ms = n > 100000000000000 ? n ~/ 1000000 : n > 100000000000 ? n : n * 1000;
    return DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
  }
  if (value is String && value.trim().isNotEmpty) {
    final parsed = DateTime.tryParse(value.trim());
    if (parsed != null) return parsed.toUtc();
  }
  return DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
}

const _libraryImageExts = {'png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'svg', 'heic', 'avif'};

String libraryExtension(String name) {
  final lower = name.toLowerCase();
  final slash = lower.lastIndexOf('/');
  final base = slash < 0 ? lower : lower.substring(slash + 1);
  final dot = base.lastIndexOf('.');
  return dot <= 0 ? '' : base.substring(dot + 1);
}

final _libraryModelRe = RegExp(
  r'(?:^|[^a-z0-9])(?:semantic|voice|audio)[ _.-]?models?(?:$|[^a-z0-9])|semanticModel|voiceModel|audioModel',
  caseSensitive: false,
);

bool isHiddenLibraryType(String raw) => _libraryModelRe.hasMatch(raw);

bool _isTaskArtifactItem(LibraryItem item) {
  final meta = item.metadata;
  final source = (meta['source'] ?? '').toString().toLowerCase();
  if (const {'task_artifact', 'task-artifact', 'artifact', 'task', '产物'}.contains(source)) return true;
  for (final key in const ['task_id', 'session_id', 'task_title', 'artifact_id']) {
    final value = meta[key];
    if (value is String && value.trim().isNotEmpty) return true;
  }
  if (RegExp(r'^(?:task_artifact|artifact):', caseSensitive: false).hasMatch(item.sourceRef)) return true;
  return item.resourceType == 'image';
}

bool isHiddenLibraryItem(LibraryItem item) {
  final meta = item.metadata;
  for (final value in [
    item.resourceType,
    item.citationType,
    item.sourceRef,
    meta['asset_kind'],
    meta['kind'],
    meta['type'],
    meta['model_type'],
    meta['source_type'],
  ]) {
    if (value is String && isHiddenLibraryType(value)) return true;
  }
  final title = item.title.trim();
  return RegExp(r'^(?:语义模型|语音模型|音频模型)').hasMatch(title) ||
      RegExp(r'^(?:semantic|voice|audio) model\b', caseSensitive: false).hasMatch(title);
}

const _libraryOfficeExts = {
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
const _libraryTextExts = {'md', 'markdown', 'txt'};

String _normalizeLibraryType(String raw) {
  final t = raw.toLowerCase();
  if (isHiddenLibraryType(t)) return 'model';
  if (t == 'image' || _libraryImageExts.contains(t)) return 'image';
  if (t == 'pdf') return 'pdf';
  if (t == 'html' || t == 'htm' || t == 'webpage' || t == 'web_page' || t == 'web') return 'webpage';
  if (t == 'report' || t == 'html_report') return 'report';
  if (t == 'analysis') return 'analysis';
  if (t.startsWith('dashboard')) return 'dashboard';
  if (t == 'note') return 'note';
  if (t == 'document' || t == 'doc' || t == 'docx') return 'document';
  if (t == 'file') return 'file';
  return t;
}

String libraryTypeKey(LibraryItem item) {
  final meta = item.metadata;
  final rt = item.resourceType.toLowerCase();
  final artifactKind = (meta['artifact_kind'] ?? meta['asset_kind'] ?? '').toString().toLowerCase();
  final filename = item.filename ?? item.title;
  final ext = libraryExtension(filename);
  final mime = (meta['mime_type'] ?? meta['content_type'] ?? '').toString().toLowerCase();
  if (rt == 'image' || artifactKind == 'image' || _libraryImageExts.contains(ext) || mime.startsWith('image/')) return 'image';
  if (rt == 'webpage' ||
      artifactKind == 'html' ||
      artifactKind == 'webpage' ||
      ext == 'html' ||
      ext == 'htm' ||
      mime.startsWith('text/html')) {
    return 'webpage';
  }
  if (artifactKind == 'pdf' || ext == 'pdf' || mime == 'application/pdf') return 'pdf';
  if (artifactKind == 'report' || _libraryOfficeExts.contains(ext)) return 'report';
  if (rt == 'note') return 'note';
  if (rt == 'analysis') return 'analysis';
  if (rt == 'document' || _libraryTextExts.contains(ext)) return 'document';
  if (rt.startsWith('dashboard')) return 'dashboard';
  if (artifactKind == 'file' || artifactKind == 'document') return artifactKind == 'file' ? 'file' : 'document';
  if (rt.isNotEmpty) return _normalizeLibraryType(rt);
  return _normalizeLibraryType(filename);
}

const libraryTypeLabels = <String, String>{
  'image': '图片',
  'webpage': '网页',
  'pdf': 'PDF',
  'report': '报表',
  'document': '文档',
  'note': '笔记',
  'analysis': '分析 / 报告',
  'dashboard': '看板',
  'file': '文件',
  'spreadsheet': '表格',
  'other': '其他',
};

String libraryTypeLabel(String key) => key.isEmpty ? '全部类型' : (libraryTypeLabels[key] ?? key);

String librarySourceLabel(LibraryItem item) {
  final label = item.metadata['source_label'];
  if (label is String && label.trim().isNotEmpty) return label.trim();
  if (item.isTaskArtifact) return '产物';
  final source = (item.metadata['source'] ?? '').toString().toLowerCase();
  if (const {'upload', 'uploaded', 'manual', 'file_upload'}.contains(source)) return '手动上传';
  if (const {'image', 'analysis', 'webpage'}.contains(item.resourceType)) return '生成内容';
  return '平台资料';
}

String libraryStorageLabel(LibraryItem item) {
  final meta = item.metadata;
  final label = meta['storage_label'];
  if (label is String && label.trim().isNotEmpty) return label.trim();
  final raw = (meta['storage_location'] ?? meta['storage'] ?? meta['host'] ?? meta['location'] ?? '')
      .toString()
      .toLowerCase();
  if (const {'desktop', 'computer', 'this_computer', 'host', 'local'}.contains(raw)) return '这台电脑';
  if (const {'phone', 'this_phone', 'device', 'mobile'}.contains(raw)) return '手机端';
  if (item.local) return artifactStorageLabel(artifactStorageKey(meta['storage_location'] ?? meta['storage']));
  return '云端';
}

/// Maps artifact queue storage keys to the platform contract storage keys.
String artifactStorageKey(Object? raw) {
  final value = (raw ?? '').toString().toLowerCase();
  if (value == 'desktop' || value == 'local' || value == 'computer') return 'local';
  if (value == 'phone' || value == 'mobile' || value == 'device') return 'mobile';
  return 'cloud';
}

String artifactStorageLabel(String key) => switch (key) {
  'local' => '这台电脑',
  'mobile' => '手机端',
  _ => '云端',
};

String libraryStatusLabel(LibraryItem item) {
  if (item.local) {
    return switch (item.localStatus) {
      TaskArtifactStatus.pending => '待同步',
      TaskArtifactStatus.syncing => '同步中',
      TaskArtifactStatus.failed => '同步失败',
      TaskArtifactStatus.unsupported => '暂不支持同步',
      TaskArtifactStatus.synced || null => '已同步',
    };
  }
  return switch (item.status) {
    'indexed' => '已索引',
    'indexing' => '索引中',
    'pending' => '待处理',
    'failed' => '失败',
    'deleted' => '已删除',
    '' => '',
    _ => item.status,
  };
}

bool _sectionMatches(LibraryItem item, LibrarySection section) => switch (section) {
  LibrarySection.recent => true,
  LibrarySection.tasks => item.taskId != null,
  LibrarySection.mine => item.mine,
  LibrarySection.team => item.teamSpace,
  LibrarySection.connect => false,
};

bool _queryMatches(LibraryItem item, String q) =>
    item.title.toLowerCase().contains(q) ||
    item.description.toLowerCase().contains(q) ||
    item.spaceName.toLowerCase().contains(q) ||
    (item.taskTitle?.toLowerCase().contains(q) ?? false) ||
    librarySourceLabel(item).toLowerCase().contains(q) ||
    libraryStorageLabel(item).toLowerCase().contains(q) ||
    libraryTypeLabel(libraryTypeKey(item)).toLowerCase().contains(q);

DateTime _sortTime(LibraryItem item) => item.lastViewedAt ?? item.updatedAt;

List<LibraryItem> filterLibraryItems(
  List<LibraryItem> items, {
  required LibrarySection section,
  String query = '',
  String type = '',
}) {
  final q = query.trim().toLowerCase();
  final out = [
    for (final item in items)
      if (!isHiddenLibraryItem(item) &&
          _sectionMatches(item, section) &&
          (type.isEmpty || libraryTypeKey(item) == type) &&
          (q.isEmpty || _queryMatches(item, q)))
        item,
  ]..sort((a, b) => _sortTime(b).compareTo(_sortTime(a)));
  return out;
}

List<({String key, String label})> libraryTypeOptions(List<LibraryItem> items) {
  final keys = <String>{};
  for (final item in items) {
    if (isHiddenLibraryItem(item)) continue;
    keys.add(libraryTypeKey(item));
  }
  const order = ['image', 'webpage', 'pdf', 'report', 'document', 'note', 'analysis', 'dashboard', 'file', 'other'];
  final sorted = keys.toList()
    ..sort((a, b) {
      final ai = order.indexOf(a);
      final bi = order.indexOf(b);
      if (ai >= 0 && bi >= 0) return ai.compareTo(bi);
      if (ai >= 0) return -1;
      if (bi >= 0) return 1;
      return a.compareTo(b);
    });
  return [for (final key in sorted) (key: key, label: libraryTypeLabel(key))];
}

List<LibraryTaskGroup> groupLibraryTasks(List<LibraryItem> items) {
  final grouped = <String, List<LibraryItem>>{};
  final titles = <String, String>{};
  for (final item in items) {
    final id = item.taskId;
    if (id == null) continue;
    grouped.putIfAbsent(id, () => []).add(item);
    final title = item.taskTitle;
    if (title != null && title.isNotEmpty) titles[id] = title;
  }
  final out = <LibraryTaskGroup>[];
  for (final entry in grouped.entries) {
    entry.value.sort((a, b) => _sortTime(b).compareTo(_sortTime(a)));
    final updated = entry.value.map(_sortTime).fold<DateTime>(entry.value.first.updatedAt, (a, b) => b.isAfter(a) ? b : a);
    out.add(LibraryTaskGroup(id: entry.key, title: titles[entry.key] ?? '未命名任务', updatedAt: updated, items: entry.value));
  }
  out.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  return out;
}

String formatLibraryTime(DateTime date) {
  if (date.millisecondsSinceEpoch <= 0) return '—';
  final local = date.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)} ${two(local.hour)}:${two(local.minute)}';
}

LibraryItem libraryItemFromArtifact(TaskArtifact artifact) {
  final kind = artifact.contractArtifactKind;
  final resourceType = artifact.contractResourceType;
  return LibraryItem(
    id: 'local:${artifact.id}',
    spaceName: '待同步',
    spaceKind: 'personal',
    resourceType: resourceType,
    resourceId: artifact.id,
    sourceRef: 'task_artifact:${artifact.id}',
    title: artifact.name,
    description: artifact.description ?? '任务产物 · ${artifact.taskTitle}',
    sourceUrl: artifact.sourceUrl ?? artifact.remoteViewerUrl ?? '',
    status: artifact.status.name,
    error: artifact.error,
    metadata: {
      'source': 'task_artifact',
      'artifact_id': artifact.id,
      'task_id': artifact.taskId,
      'task_title': artifact.taskTitle,
      'session_id': artifact.taskId,
      'artifact_kind': kind,
      'artifact_name': artifact.name,
      'filename': artifact.name,
      'mime_type': artifact.mediaType,
      'content_type': artifact.mediaType,
      'visibility': artifact.visibility,
      'shares': artifact.shares,
      'storage_location': artifact.storage,
      if (artifact.sourceUrl != null) 'source_url': artifact.sourceUrl,
      if (artifact.eventSeq != null) 'event_seq': artifact.eventSeq,
    },
    updatedAt: artifact.updatedAt,
    content: artifact.content,
    local: true,
    localStatus: artifact.status,
  );
}

LibraryItem _attachArtifactMetadata(LibraryItem item, TaskArtifact artifact) {
  final extra = <String, dynamic>{
    'source': 'task_artifact',
    'artifact_id': artifact.id,
    'task_id': artifact.taskId,
    'task_title': artifact.taskTitle,
    'session_id': artifact.taskId,
    'filename': item.filename ?? artifact.name,
    'artifact_kind': artifact.contractArtifactKind,
    'mime_type': item.metadata['mime_type'] ?? artifact.mediaType,
    'visibility': artifact.visibility,
    'shares': artifact.shares,
    'storage_location': 'cloud',
  };
  return item.withMetadata(extra);
}

List<LibraryItem> mergeTaskArtifacts(List<LibraryItem> items, List<TaskArtifact> queue) {
  final byRemote = {
    for (final artifact in queue)
      if (artifact.remoteItemId != null && artifact.remoteItemId!.isNotEmpty) artifact.remoteItemId!: artifact,
  };
  final byArtifact = {for (final artifact in queue) artifact.id: artifact};
  final out = <LibraryItem>[];
  final seen = <String>{};
  final linkedRemote = <String>{};
  for (final item in items) {
    seen.add(item.id);
    final artifactId = item.artifactId;
    final linked =
        byRemote[item.id] ?? (artifactId != null && artifactId.isNotEmpty ? byArtifact[artifactId] : null);
    if (linked == null) {
      out.add(item);
    } else {
      linkedRemote.add(linked.id);
      out.add(_attachArtifactMetadata(item, linked));
    }
  }
  for (final artifact in queue) {
    if (artifact.status == TaskArtifactStatus.synced) continue;
    if (artifact.remoteItemId != null && seen.contains(artifact.remoteItemId)) continue;
    if (linkedRemote.contains(artifact.id)) continue;
    final local = libraryItemFromArtifact(artifact);
    if (seen.add(local.id)) out.add(local);
  }
  return out;
}

extension PengbaoLibrary on PengbaoCloud {
  Future<List<LibrarySpace>> fetchSpaces({Future<void>? abort}) async {
    _check();
    final data = _object(await _service.platformJson('GET', '/api/v1/knowledge/spaces', abort: abort));
    final rows = data['spaces'];
    if (rows is! List) throw _invalid;
    final spaces = [
      for (final row in rows)
        if (row is Map) LibrarySpace.fromJson(Map<String, dynamic>.from(row)),
    ];
    _check();
    PengbaoChatCache.instance?.saveLibrarySpaces(account, {
      'spaces': [for (final space in spaces) space.toJson()],
    });
    return spaces;
  }

  List<LibrarySpace>? cachedSpaces() {
    final raw = PengbaoChatCache.instance?.librarySpaces(account);
    final rows = raw?['spaces'];
    if (rows is! List) return null;
    try {
      return [
        for (final row in rows)
          if (row is Map) LibrarySpace.fromJson(Map<String, dynamic>.from(row)),
      ];
    } on Object {
      return null;
    }
  }

  Future<List<LibraryItem>> _fetchItems({Future<void>? abort}) async {
    final out = <LibraryItem>[];
    final seen = <String>{};
    for (var offset = 0; offset < 500; offset += 200) {
      final data = _object(
        await _service.platformJson(
          'GET',
          '/api/v1/knowledge/items',
          query: {'sort': 'recent', 'limit': '200', 'offset': '$offset'},
          abort: abort,
        ),
      );
      final rows = data['items'];
      if (rows is! List) throw _invalid;
      for (final row in rows) {
        if (row is! Map) continue;
        final item = LibraryItem.fromJson(Map<String, dynamic>.from(row));
        if (seen.add(item.id)) out.add(item);
      }
      if (rows.isEmpty || data['has_more'] != true) break;
    }
    return out;
  }

  List<TaskArtifact> taskArtifacts() {
    final raw = PengbaoChatCache.instance?.libraryQueue(account);
    final rows = raw?['items'];
    if (rows is! List) return const [];
    final out = <TaskArtifact>[];
    for (final row in rows) {
      if (row is! Map) continue;
      try {
        out.add(TaskArtifact.fromJson(Map<String, dynamic>.from(row)));
      } on Object {
        // A damaged queue row is skipped.
      }
    }
    return out;
  }

  void saveTaskArtifacts(List<TaskArtifact> items) {
    PengbaoChatCache.instance?.saveLibraryQueue(account, {
      'items': [for (final item in items) item.toJson()],
    });
  }

  /// Every visible library item, merged with task metadata and unsynced
  /// artifacts, newest first, cached per account.
  Future<List<LibraryItem>> fetchLibrary({Future<void>? abort}) async {
    _check();
    await fetchSpaces(abort: abort);
    _check();
    final items = await _fetchItems(abort: abort);
    _check();
    final visible = [for (final item in items) if (!isHiddenLibraryItem(item)) item];
    final merged = mergeTaskArtifacts(visible, taskArtifacts());
    PengbaoChatCache.instance?.saveLibrary(account, {
      'items': [for (final item in merged) item.toJson()],
    });
    return merged;
  }

  List<LibraryItem>? cachedLibrary() {
    final raw = PengbaoChatCache.instance?.library(account);
    final rows = raw?['items'];
    if (rows is! List) return null;
    try {
      return [
        for (final row in rows)
          if (row is Map) LibraryItem.fromJson(Map<String, dynamic>.from(row)),
      ];
    } on Object {
      return null;
    }
  }

  Future<LibraryItem> libraryDetail(String id) async {
    _check();
    final kid = _id(id);
    final data = _object(await _service.platformJson('GET', '/api/v1/knowledge/items/$kid'));
    final item = LibraryItem.fromJson(data);
    PengbaoChatCache.instance?.saveLibraryDetail(account, kid, data);
    return item;
  }

  LibraryItem? cachedLibraryDetail(String id) {
    final raw = PengbaoChatCache.instance?.libraryDetail(account, id);
    if (raw == null) return null;
    try {
      return LibraryItem.fromJson(raw);
    } on Object {
      return null;
    }
  }

  Future<LibraryRaw> libraryRaw(String id) async {
    _check();
    final kid = _id(id);
    final raw = await _service.platformRaw('/api/v1/knowledge/items/$kid/raw');
    _check();
    return LibraryRaw(contentType: raw.contentType, bytes: raw.bytes);
  }

  Future<List<LibraryShare>> listLibraryShares(String spaceId) async {
    _check();
    final sid = _id(spaceId);
    final data = _object(await _service.platformJson('GET', '/api/v1/knowledge/spaces/$sid/shares'));
    final rows = data['shares'];
    return [for (final row in rows is List ? rows : const []) if (row is Map) LibraryShare.fromJson(Map<String, dynamic>.from(row))];
  }

  Future<LibraryShare?> createLibraryShare(
    String spaceId, {
    required String shareType,
    String? targetId,
    String label = '',
    String? password,
    DateTime? expiresAt,
  }) async {
    _check();
    final sid = _id(spaceId);
    final data = await _service.platformJson(
      'POST',
      '/api/v1/knowledge/spaces/$sid/shares',
      body: {
        'share_type': shareType,
        if (targetId != null && targetId.isNotEmpty) 'target_id': targetId,
        'label': label,
        if (password != null && password.isNotEmpty) 'password': password,
        if (expiresAt != null) 'expires_at': expiresAt.toUtc().toIso8601String(),
      },
    );
    _check();
    return data is Map ? LibraryShare.fromJson(Map<String, dynamic>.from(data)) : null;
  }

  Future<void> revokeLibraryShare(String spaceId, String shareId) async {
    _check();
    final sid = _id(spaceId);
    final share = _id(shareId);
    await _service.platformJson('DELETE', '/api/v1/knowledge/spaces/$sid/shares/$share');
    _check();
  }
}
