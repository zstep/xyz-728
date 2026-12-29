part of 'pengbao_service.dart';

/// A knowledge base or shared web page in the unified resource library.
enum LibraryKind { knowledge, web }

enum LibraryTab { recent, mine, team }

class LibraryItem {
  const LibraryItem({
    required this.id,
    required this.kind,
    required this.title,
    this.description = '',
    this.ownerId = '',
    this.ownerName = '',
    required this.mine,
    required this.updatedAt,
    this.url,
    this.token,
    this.fileCount,
    this.writeAccess = false,
  });

  factory LibraryItem.fromJson(Map<String, dynamic> map) => LibraryItem(
    id: map['id'] as String,
    kind: map['kind'] == 'web' ? LibraryKind.web : LibraryKind.knowledge,
    title: map['title'] as String? ?? '',
    description: map['description'] as String? ?? '',
    ownerId: map['ownerId'] as String? ?? '',
    ownerName: map['ownerName'] as String? ?? '',
    mine: map['mine'] == true,
    updatedAt: DateTime.fromMillisecondsSinceEpoch((map['updatedAt'] as num?)?.toInt() ?? 0),
    url: map['url'] as String?,
    token: map['token'] as String?,
    fileCount: (map['fileCount'] as num?)?.toInt(),
    writeAccess: map['writeAccess'] == true,
  );

  final String id;
  final LibraryKind kind;
  final String title;
  final String description;
  final String ownerId;
  final String ownerName;

  /// The account's own items; anything else visible to it (shared grants,
  /// team items, or an admin's view of other owners) is team space.
  final bool mine;
  final DateTime updatedAt;
  final String? url;
  final String? token;
  final int? fileCount;
  final bool writeAccess;

  String get type => kind == LibraryKind.knowledge ? 'collection' : 'webpage';
  String get subtitle => '${kind == LibraryKind.knowledge ? '知识库' : '共享网页'} · ${mine ? '我的资料' : '团队空间'}';

  Map<String, dynamic> toJson() => {
    'id': id,
    'kind': kind.name,
    'title': title,
    'description': description,
    'ownerId': ownerId,
    'ownerName': ownerName,
    'mine': mine,
    'updatedAt': updatedAt.millisecondsSinceEpoch,
    if (url != null) 'url': url,
    if (token != null) 'token': token,
    if (fileCount != null) 'fileCount': fileCount,
    'writeAccess': writeAccess,
  };
}

class LibraryFile {
  const LibraryFile({required this.id, required this.name, this.size, this.contentType});

  final String id;
  final String name;
  final int? size;
  final String? contentType;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    if (size != null) 'size': size,
    if (contentType != null) 'contentType': contentType,
  };

  factory LibraryFile.fromJson(Map<String, dynamic> map) => LibraryFile(
    id: map['id'] as String? ?? '',
    name: map['name'] as String? ?? '',
    size: (map['size'] as num?)?.toInt(),
    contentType: map['contentType'] as String?,
  );
}

class LibraryKnowledgeDetail {
  const LibraryKnowledgeDetail({required this.item, required this.files});

  final LibraryItem item;
  final List<LibraryFile> files;

  Map<String, dynamic> toJson() => {
    'item': item.toJson(),
    'files': [for (final file in files) file.toJson()],
  };

  factory LibraryKnowledgeDetail.fromJson(Map<String, dynamic> map) {
    final item = map['item'];
    final files = map['files'];
    return LibraryKnowledgeDetail(
      item: item is Map ? LibraryItem.fromJson(Map<String, dynamic>.from(item)) : throw _invalid,
      files: [
        for (final file in files is List ? files : const [])
          if (file is Map) LibraryFile.fromJson(Map<String, dynamic>.from(file)),
      ],
    );
  }
}

/// What a cloud turn carries to `/api/v1/chat/completions`: open-webui's
/// retrieval layer reads `collection` (knowledge base) and `webpage` entries
/// from the request's top-level `files`.
class LibraryReference {
  const LibraryReference({required this.id, required this.type, required this.name});

  factory LibraryReference.of(LibraryItem item) => LibraryReference(id: item.id, type: item.type, name: item.title);

  final String id;
  final String type;
  final String name;

  Map<String, dynamic> toFile() => {'id': id, 'type': type, 'name': name};
}

List<LibraryItem> filterLibraryItems(List<LibraryItem> items, {required LibraryTab tab, String query = ''}) {
  final q = query.trim().toLowerCase();
  final out = [
    for (final item in items)
      if (switch (tab) {
            LibraryTab.recent => true,
            LibraryTab.mine => item.mine,
            LibraryTab.team => !item.mine,
          } &&
          (q.isEmpty ||
              item.title.toLowerCase().contains(q) ||
              item.description.toLowerCase().contains(q) ||
              item.ownerName.toLowerCase().contains(q) ||
              item.subtitle.toLowerCase().contains(q)))
        item,
  ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  return out;
}

DateTime _libraryTime(Object? value) {
  if (value is! num || value <= 0) return DateTime.fromMillisecondsSinceEpoch(0);
  final n = value.toInt();
  // Knowledge timestamps are seconds; web pages store epoch nanoseconds.
  final ms = n > 100000000000000 ? n ~/ 1000000 : n > 100000000000 ? n : n * 1000;
  return DateTime.fromMillisecondsSinceEpoch(ms);
}

extension PengbaoLibrary on PengbaoCloud {
  LibraryItem _knowledgeItem(Map<String, dynamic> row) {
    if (row['id'] is! String) throw _invalid;
    final ownerId = row['user_id'] is String ? row['user_id'] as String : '';
    final user = row['user'];
    final ownerName = user is Map && user['name'] is String ? user['name'] as String : '';
    return LibraryItem(
      id: row['id'] as String,
      kind: LibraryKind.knowledge,
      title: row['name'] is String ? row['name'] as String : '未命名知识库',
      description: row['description'] is String ? row['description'] as String : '',
      ownerId: ownerId,
      ownerName: ownerName,
      mine: ownerId == account,
      updatedAt: _libraryTime(row['updated_at'] ?? row['created_at']),
      fileCount: row['file_count'] is num ? (row['file_count'] as num).toInt() : null,
      writeAccess: row['write_access'] == true,
    );
  }

  LibraryItem _webpageItem(Map<String, dynamic> row) {
    if (row['id'] is! String) throw _invalid;
    final resource = row['resource'] is Map ? Map<String, dynamic>.from(row['resource'] as Map) : const <String, dynamic>{};
    final public = row['public'] is Map ? Map<String, dynamic>.from(row['public'] as Map) : const <String, dynamic>{};
    final ownerId = (row['user_id'] ?? row['owner_id']) is String ? (row['user_id'] ?? row['owner_id']) as String : '';
    final user = row['user'];
    final resourceOwner = resource['owner'];
    final ownerName = user is Map && user['name'] is String
        ? user['name'] as String
        : resourceOwner is Map && resourceOwner['name'] is String
        ? resourceOwner['name'] as String
        : '';
    final token = (row['token'] ?? public['token'] ?? resource['token']) is String
        ? (row['token'] ?? public['token'] ?? resource['token']) as String
        : null;
    final url = (row['url'] is String && (row['url'] as String).isNotEmpty)
        ? row['url'] as String
        : public['url'] is String && (public['url'] as String).isNotEmpty
        ? public['url'] as String
        : token != null
        ? 'https://link.pengbao.ecombus.net/p/$token'
        : null;
    final description = row['description'] is String
        ? row['description'] as String
        : resource['description'] is String
        ? resource['description'] as String
        : '';
    return LibraryItem(
      id: row['id'] as String,
      kind: LibraryKind.web,
      title: row['title'] is String ? row['title'] as String : '未命名网页',
      description: description,
      ownerId: ownerId,
      ownerName: ownerName,
      mine: ownerId == account,
      updatedAt: _libraryTime(row['updated_at'] ?? row['created_at']),
      url: url,
      token: token,
      writeAccess: row['write_access'] == true,
    );
  }

  Future<List<LibraryItem>> _fetchKnowledge(Future<void>? abort) async {
    final out = <LibraryItem>[];
    final seen = <String>{};
    for (var page = 1; page <= 50; page++) {
      final data = _object(await _service._request('/api/v1/knowledge/?page=$page', abort: abort));
      if (data['items'] is! List) throw _invalid;
      final rows = data['items'] as List;
      for (final row in rows) {
        if (row is! Map) continue;
        final item = _knowledgeItem(Map<String, dynamic>.from(row));
        if (seen.add(item.id)) out.add(item);
      }
      final total = data['total'];
      if (rows.isEmpty || (total is num && out.length >= total.toInt())) break;
    }
    return out;
  }

  Future<List<LibraryItem>> _fetchWebpages(Future<void>? abort) async {
    final out = <LibraryItem>[];
    final seen = <String>{};
    for (var page = 1; page <= 50; page++) {
      final data = _object(await _service._request('/api/v1/webpages/search?page=$page', abort: abort));
      if (data['items'] is! List) throw _invalid;
      final rows = data['items'] as List;
      for (final row in rows) {
        if (row is! Map) continue;
        final item = _webpageItem(Map<String, dynamic>.from(row));
        if (seen.add(item.id)) out.add(item);
      }
      final total = data['total'];
      if (rows.isEmpty || (total is num && out.length >= total.toInt())) break;
    }
    return out;
  }

  /// Knowledge bases and shared web pages in one list, newest first, cached
  /// per account.
  Future<List<LibraryItem>> fetchLibrary({Future<void>? abort}) async {
    _check();
    final knowledge = await _fetchKnowledge(abort);
    _check();
    final web = await _fetchWebpages(abort);
    _check();
    final merged = [...knowledge, ...web]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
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

  Future<LibraryKnowledgeDetail> knowledgeDetail(String id) async {
    _check();
    final kid = _id(id);
    final meta = _object(await _service._request('/api/v1/knowledge/$kid'));
    final item = _knowledgeItem(meta);
    final filesData = _object(await _service._request('/api/v1/knowledge/$kid/files'));
    final rows = filesData['items'];
    final files = <LibraryFile>[];
    if (rows is List) {
      for (final row in rows) {
        if (row is! Map) continue;
        final map = Map<String, dynamic>.from(row);
        final meta = map['meta'];
        final metaMap = meta is Map ? meta : const <String, dynamic>{};
        final name = map['filename'] is String
            ? map['filename'] as String
            : metaMap['name'] is String
            ? metaMap['name'] as String
            : '未命名文件';
        files.add(
          LibraryFile(
            id: map['id'] is String ? map['id'] as String : name,
            name: name,
            size: metaMap['size'] is num ? (metaMap['size'] as num).toInt() : null,
            contentType: metaMap['content_type'] is String ? metaMap['content_type'] as String : null,
          ),
        );
      }
    }
    final detail = LibraryKnowledgeDetail(item: item, files: files);
    PengbaoChatCache.instance?.saveLibraryDetail(account, kid, detail.toJson());
    return detail;
  }

  LibraryKnowledgeDetail? cachedKnowledgeDetail(String id) {
    final raw = PengbaoChatCache.instance?.libraryDetail(account, id);
    if (raw == null) return null;
    try {
      return LibraryKnowledgeDetail.fromJson(raw);
    } on Object {
      return null;
    }
  }
}
