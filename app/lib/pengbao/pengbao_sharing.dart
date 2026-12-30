part of 'pengbao_service.dart';

const _shareLinks = '/api/v1/share-links';
const _shareHosts = {'data.ecombus.net', 'pengbao.ecombus.net', 'link.pengbao.ecombus.net'};
final _shareItemRefRe = RegExp(r'^[A-Za-z0-9_.:-]+$');

String? libraryLinkToken(Uri uri) {
  if (uri.userInfo.isNotEmpty || uri.hasPort || uri.fragment.isNotEmpty) return null;
  final path = uri.pathSegments;
  String? token;
  final scheme = uri.scheme.toLowerCase();
  final host = uri.host.toLowerCase();
  if (scheme == 'pengbao' && host == 's' && path.length == 1 && !uri.hasQuery) {
    token = path.single;
  } else if (scheme == 'https' && _shareHosts.contains(host)) {
    if (path.length == 2 && (path.first == 's' || path.first == 'p') && !uri.hasQuery) {
      token = path.last;
    } else if (path.length == 3 && path.first == 'knowledge' && path[1] == 'shared' && !uri.hasQuery) {
      token = path.last;
    } else if (path.length == 3 && path.first == 'embed' && path[1] == 'web') {
      token = uri.queryParameters['share_token'];
    }
  }
  return token != null && RegExp(r'^[A-Za-z0-9_.~-]+$').hasMatch(token) ? token : null;
}

class ReceivedLibraryItem {
  const ReceivedLibraryItem._(this.item, this._token, this._credential, this.expiresAt);
  final LibraryItem item;
  final String _token;
  final String _credential;
  final DateTime? expiresAt;
}

extension PengbaoShareAccess on PengbaoService {
  Future<ReceivedLibraryItem> receiveLibraryLink(Uri uri, {String? password}) async {
    final token = libraryLinkToken(uri);
    if (token == null) throw const PengbaoFailure('分享地址无效');
    final session = _session;
    final request = http.Request('POST', _platformUri('/api/v1/shares/$token/access', null))
      ..followRedirects = false
      ..headers['Content-Type'] = 'application/json'
      ..body = jsonEncode({'password': ?password});
    if (_access != null) request.headers['Authorization'] = 'Bearer $_access';
    final response = await _client.send(request);
    final text = await response.stream.bytesToString();
    _check(session);
    if (response.statusCode != 200) {
      final failure = _platformFailure(response.statusCode, text);
      throw PengbaoFailure(failure.message, statusCode: response.statusCode, code: failure.code);
    }
    final data = _object(jsonDecode(text));
    final share = _object(data['share']);
    final resource = _object(data['resource']);
    final item = LibraryItem.fromJson({
      ...resource,
      'id': resource['item_id'] ?? share['resource_id'],
      'access': share['role'],
      'can_download': share['allow_download'] == true && resource['downloadable'] != false,
      'can_manage': false,
    });
    if (isHiddenLibraryItem(item)) throw const PengbaoFailure('资料不可用');
    return ReceivedLibraryItem._(
      item,
      token,
      _stringOf(data['access_token']) ?? (throw _invalid),
      share['expires_at'] == null ? null : libraryTime(share['expires_at']),
    );
  }

  Future<LibraryRaw> _sharedRawRequest(
    ReceivedLibraryItem grant,
    String path, {
    bool download = false,
  }) async {
    if (download && !grant.item.canDownload) throw const PengbaoFailure('没有下载原件的权限', statusCode: 403);
    final session = _session;
    final request = http.Request(
      'GET',
      _platformUri(path, download ? {'download': '1'} : null),
    )
      ..followRedirects = false
      ..headers['Authorization'] = 'Bearer ${grant._credential}';
    final response = await _client.send(request);
    if (response.statusCode != 200) {
      final text = await response.stream.bytesToString();
      final failure = _platformFailure(response.statusCode, text);
      _check(session);
      throw PengbaoFailure(failure.message, statusCode: response.statusCode, code: failure.code);
    }
    final bytes = await _limited(response.stream, 64 * 1024 * 1024, const PengbaoFailure('文件过大'));
    _check(session);
    return LibraryRaw(
      contentType: response.headers['content-type']?.split(';').first ?? 'application/octet-stream',
      bytes: bytes,
    );
  }

  Future<LibraryRaw> sharedRaw(ReceivedLibraryItem grant, {bool download = false}) =>
      _sharedRawRequest(grant, '/api/v1/shares/${grant._token}/raw', download: download);

  Future<List<LibraryItem>> sharedSetItems(ReceivedLibraryItem grant) async {
    final session = _session;
    final request = http.Request('GET', _platformUri('/api/v1/shares/${grant._token}/items', null))
      ..followRedirects = false
      ..headers['Authorization'] = 'Bearer ${grant._credential}';
    final response = await _client.send(request);
    final text = await response.stream.bytesToString();
    _check(session);
    if (response.statusCode != 200) {
      final failure = _platformFailure(response.statusCode, text);
      throw PengbaoFailure(failure.message, statusCode: response.statusCode, code: failure.code);
    }
    final data = _object(jsonDecode(text));
    final rows = data['items'];
    if (rows is! List) throw _invalid;
    return [
      for (final row in rows)
        if (row is Map)
          LibraryItem.fromJson({
            ...Map<String, dynamic>.from(row),
            'id': row['item_id'] ?? row['id'],
            'item_id': row['item_id'] ?? row['id'],
            'can_download': grant.item.canDownload,
            'access': grant.item.access,
          }),
    ];
  }

  Future<LibraryRaw> sharedSetItemRaw(ReceivedLibraryItem grant, String itemId, {bool download = false}) {
    if (!_shareItemRefRe.hasMatch(itemId)) throw const PengbaoFailure('分享地址无效');
    return _sharedRawRequest(
      grant,
      '/api/v1/shares/${grant._token}/items/${Uri.encodeComponent(itemId)}/raw',
      download: download,
    );
  }
}

extension PengbaoSharing on PengbaoCloud {
  Future<List<CloudJson>> outgoingLinks({
    String? resourceId,
    String? visibility,
    String? state,
    String? source,
    String? query,
    bool mineOnly = false,
  }) => libraryPages(_shareLinks, 'links', {
    'resource_id': ?resourceId,
    'visibility': ?visibility,
    'state': ?state,
    'source': ?source,
    'q': ?query,
    if (mineOnly) 'mine_only': 'true',
  });

  Future<CloudJson> linkDetail(String id) async => _object(await libraryRequest('GET', '$_shareLinks/${_id(id)}'));

  Future<CloudJson> saveLink(CloudJson fields, {String? id}) async => _object(
    await libraryRequest(
      id == null ? 'POST' : 'PATCH',
      id == null ? _shareLinks : '$_shareLinks/${_id(id)}',
      body: fields,
    ),
  );

  Future<CloudJson> revokeLinkResult(String id, {bool retry = false}) async =>
      _object(await libraryRequest('POST', '$_shareLinks/${_id(id)}/${retry ? 'retry' : 'revoke'}'));

  Future<bool> revokeLink(String id, {bool retry = false}) async => (await revokeLinkResult(id, retry: retry))['revoked'] == true;
}
