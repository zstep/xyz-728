part of 'pengbao_service.dart';

const _library = '/api/v1/library';
final _libraryRefRe = RegExp(r'^(?:(?:set|res|item):)?[A-Za-z0-9_.-]+$');

List<CloudJson> _rows(dynamic values) {
  if (values is! List) throw _invalid;
  return values.map(_object).toList();
}

String _libraryRef(String ref) {
  if (!_libraryRefRe.hasMatch(ref)) throw _invalid;
  return Uri.encodeComponent(ref);
}

bool _missingLibraryRoute(PengbaoFailure error) => error.statusCode == 404 || error.statusCode == 405;

extension PengbaoLibraryApi on PengbaoCloud {
  Future<dynamic> libraryRequest(String method, String path, {CloudJson? body, Map<String, String>? query}) async {
    _check();
    final result = await _service.platformJson(method, path, body: body, query: query);
    _check();
    return result;
  }

  Future<List<CloudJson>> libraryPages(String path, String field, Map<String, String> query) async {
    final result = <CloudJson>[];
    while (true) {
      final page = _object(
        await libraryRequest('GET', path, query: {...query, 'limit': '200', 'offset': '${result.length}'}),
      );
      final rows = _rows(page[field]);
      result.addAll(rows);
      if (rows.isEmpty || page['has_more'] != true) return result;
    }
  }

  List<LibraryItem> localItems({LibrarySection? section}) {
    _check();
    final local = PengbaoChatCache.instance?.localLibrary(account) ?? {};
    final pins = (local['pins'] as List?) ?? [];
    final items = <LibraryItem>[];
    for (final artifact in taskArtifacts().where((a) => a.onPhone)) {
      final index = pins.indexOf(artifact.id);
      final time = local[artifact.id];
      final item = libraryItemFromArtifact(
        artifact,
        viewed: time == null ? null : libraryTime(time),
        pinned: index < 0 ? null : index,
      );
      if (!isHiddenLibraryItem(item) && (section == null || _sectionMatches(item, section))) items.add(item);
    }
    return items;
  }

  Future<List<LibraryItem>> fetchLibrary({LibrarySection? section}) async {
    _check();
    PengbaoChatCache.instance?.clearLibraryViews(account);
    final scope = section == LibrarySection.tasks ? 'task' : section?.name ?? 'all';
    List<CloudJson> rows;
    var legacy = false;
    try {
      rows = await libraryPages('$_library/items', 'items', {'scope': scope});
    } on PengbaoFailure catch (error) {
      if (!_missingLibraryRoute(error)) rethrow;
      legacy = true;
      rows = await libraryPages('/api/v1/knowledge/items', 'items', {'sort': 'recent'});
    }
    final items = <String, LibraryItem>{};
    for (final row in rows) {
      if (row['local_only'] == true || row['upload_state'] == 'local_only') continue;
      final item = LibraryItem.fromJson(row);
      if (!isHiddenLibraryItem(item) && (!legacy || section == null || _sectionMatches(item, section))) {
        items[item.resourceId ?? item.key] = item;
      }
    }
    final linked = items.values.map((i) => i.key).toSet();
    final archived = taskArtifacts().where((a) => linked.contains(a.remoteItemId)).map((a) => a.id).toSet();
    return [
      ...items.values,
      for (final item in localItems(section: section))
        if (!archived.contains(item.artifactId)) item,
    ];
  }

  Future<LibraryItem> libraryDetail(String id) async {
    final encoded = _libraryRef(id);
    dynamic data;
    try {
      data = await libraryRequest('GET', '$_library/items/$encoded');
    } on PengbaoFailure catch (error) {
      if (!_missingLibraryRoute(error) || id.contains(':')) rethrow;
      data = await libraryRequest('GET', '/api/v1/knowledge/items/$encoded');
    }
    final item = LibraryItem.fromJson(_object(data));
    if (isHiddenLibraryItem(item)) throw const PengbaoFailure('资料不可用');
    return item;
  }

  Future<LibraryRaw> libraryRaw(String id, {bool download = false}) async {
    _check();
    final encoded = _libraryRef(id);
    final query = download ? {'download': '1'} : null;
    PlatformRaw raw;
    try {
      raw = await _service.platformRaw('$_library/items/$encoded/raw', query: query);
    } on PengbaoFailure catch (error) {
      if (!_missingLibraryRoute(error) || id.contains(':')) rethrow;
      raw = await _service.platformRaw('/api/v1/knowledge/items/$encoded/raw', query: query);
    }
    _check();
    return LibraryRaw(contentType: raw.contentType, bytes: raw.bytes);
  }

  Future<LibraryRaw> original(LibraryItem item, {bool download = false}) async {
    if (item.local) {
      final artifact = localArtifact(item.artifactId!);
      return LibraryRaw(contentType: artifact.mediaType, bytes: artifact.uploadBytes);
    }
    if (download && !item.canDownload) throw const PengbaoFailure('没有下载原件的权限', statusCode: 403);
    // Always re-check the current ACL and version on the platform; a library
    // list row may be stale after revocation or a new version.
    return libraryRaw(item.key, download: download);
  }

  Future<void> markViewed(LibraryItem item) async {
    _check();
    if (item.local) {
      final cache = PengbaoChatCache.instance!;
      cache.saveLocalLibrary(account, {
        ...cache.localLibrary(account),
        item.artifactId!: DateTime.now().toUtc().toIso8601String(),
      });
    } else {
      await libraryRequest('POST', '$_library/views', body: item.identity);
    }
  }

  Future<void> pinLibraryItem(LibraryItem item, {bool moveFirst = false}) async {
    _check();
    if (item.local) {
      final cache = PengbaoChatCache.instance!;
      final local = cache.localLibrary(account);
      final pins = List<String>.from(local['pins'] ?? [])..remove(item.artifactId);
      if (!item.pinned || moveFirst) pins.insert(0, item.artifactId!);
      cache.saveLocalLibrary(account, {...local, 'pins': pins});
      return;
    }
    final path = '$_library/pins/${Uri.encodeComponent(item.key)}';
    if (moveFirst) {
      await libraryRequest('PATCH', path, body: {'sort_order': 0});
    } else if (item.pinned) {
      await libraryRequest('DELETE', path);
    } else {
      await libraryRequest('POST', '$_library/pins', body: {...item.identity, 'sort_order': 0});
    }
  }

  Future<CloudJson> librarySet(String id) async =>
      _object(await libraryRequest('GET', '$_library/sets/${_libraryRef(id)}'));

  Future<List<LibraryItem>> setDocuments(String id) async {
    final data = await librarySet(id);
    return _rows(data['items']).map(LibraryItem.fromJson).whereNot(isHiddenLibraryItem).toList();
  }

  Future<void> saveSet(CloudJson fields, {String? id}) async {
    await libraryRequest(
      id == null ? 'POST' : 'PATCH',
      id == null ? '$_library/sets' : '$_library/sets/${_libraryRef(id)}',
      body: fields,
    );
  }

  Future<List<CloudJson>> searchPrincipals({String query = '', String type = ''}) async {
    final data = _object(
      await libraryRequest(
        'GET',
        '$_library/principals',
        query: {
          if (query.trim().isNotEmpty) 'q': query.trim(),
          if (type.isNotEmpty) 'type': type,
          'limit': '50',
        },
      ),
    );
    return _rows(data['items']);
  }

  Future<List<CloudJson>> validateReferences(List<LibraryReference> refs) async {
    _check();
    if (refs.any((r) => r.account != account)) throw const PengbaoFailure('资料属于其他账号');
    final files = [
      for (final ref in refs)
        if (ref.type.startsWith('pengbao_')) ref.toFile(),
    ];
    if (files.isNotEmpty) {
      CloudJson checked;
      try {
        checked = _object(await libraryRequest('POST', '/api/v1/pengbao/references', body: {'files': files}));
      } on PengbaoFailure catch (error) {
        if (error.statusCode == 403 || error.code == 'library_access_denied') {
          throw PengbaoFailure('引用资料已失效或没有权限', statusCode: 403, code: error.code ?? 'library_access_denied');
        }
        rethrow;
      }
      if (checked['ok'] != true) throw const PengbaoFailure('引用资料已失效或没有权限', statusCode: 403);
    }
    return files;
  }

  Future<List<CloudJson>> prepareLibrary(List<LibraryReference> refs, {Future<void>? abort}) async {
    final files = await validateReferences(refs);
    for (final ref in refs) {
      if (ref.type == 'local') {
        final artifact = localArtifact(ref.id);
        final attachment = PengbaoUpload(artifact.name, artifact.uploadBytes);
        await upload(attachment, abort: abort);
        files.add(attachment.file!);
      } else if (!ref.type.startsWith('pengbao_')) {
        files.add(ref.toFile());
      }
    }
    return files;
  }
}
