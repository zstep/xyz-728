import 'dart:async';
import 'dart:convert';
import 'dart:io' show Directory;

import 'package:dsh_app/pengbao/pengbao_chat_cache.dart';
import 'package:dsh_app/pengbao/pengbao_service.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:dsh_app/secrets/secure_storage.dart';
import 'package:dsh_app/ui/chat/dsh_ui/dsh_ui_app_session.dart' show debugDshAppWebView;
import 'package:dsh_app/ui/pengbao/pengbao_library_reader.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webview_flutter/webview_flutter.dart' show WebViewWidget;
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import '../plugins/islands/support/fakes.dart';
import 'mobile_harness.dart';

http.Response _json(Object data, [int status = 200]) => http.Response.bytes(utf8.encode(jsonEncode(data)), status);

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);
final _png2 = Uint8List.fromList([..._png, 1]);

({Map<String, String> fields, String filename, String contentType, List<int> fileBytes}) _parseMultipart(
  http.Request req,
) {
  final header = req.headers['content-type'] ?? '';
  final boundary = RegExp(r'boundary=([^;\s]+)').firstMatch(header)?.group(1);
  if (boundary == null) return (fields: const {}, filename: '', contentType: '', fileBytes: const []);
  final body = req.bodyBytes;
  final delimiter = utf8.encode('--$boundary');
  final fields = <String, String>{};
  var filename = '';
  var contentType = '';
  var fileBytes = <int>[];
  int indexOf(List<int> hay, List<int> needle, int from) {
    for (var i = from; i <= hay.length - needle.length; i++) {
      var ok = true;
      for (var j = 0; j < needle.length; j++) {
        if (hay[i + j] != needle[j]) {
          ok = false;
          break;
        }
      }
      if (ok) return i;
    }
    return -1;
  }

  var cursor = indexOf(body, delimiter, 0);
  while (cursor >= 0) {
    cursor += delimiter.length;
    if (cursor + 2 > body.length) break;
    if (body[cursor] == 45 && body[cursor + 1] == 45) break;
    if (body[cursor] == 13 && body[cursor + 1] == 10) cursor += 2;
    final next = indexOf(body, delimiter, cursor);
    if (next < 0) break;
    var end = next;
    if (end >= 2 && body[end - 2] == 13 && body[end - 1] == 10) end -= 2;
    var split = -1;
    for (var i = cursor; i + 3 < end; i++) {
      if (body[i] == 13 && body[i + 1] == 10 && body[i + 2] == 13 && body[i + 3] == 10) {
        split = i;
        break;
      }
    }
    if (split >= 0) {
      final head = latin1.decode(body.sublist(cursor, split));
      final content = body.sublist(split + 4, end);
      final name = RegExp(r'name="([^"]+)"').firstMatch(head)?.group(1);
      final file = RegExp(r'filename="([^"]*)"').firstMatch(head)?.group(1);
      if (file != null) {
        filename = file;
        contentType =
            RegExp(r'content-type:\s*([^\r\n]+)', caseSensitive: false).firstMatch(head)?.group(1)?.trim() ?? '';
        fileBytes = content;
      } else if (name != null) {
        fields[name] = utf8.decode(content, allowMalformed: true);
      }
    }
    cursor = next;
  }
  return (fields: fields, filename: filename, contentType: contentType, fileBytes: fileBytes);
}

class _LibraryServer {
  String account = 'one';
  Completer<void>? gate;
  bool failLibrary = false;
  int artifactPostStatus = 201;
  bool legacy = false;
  bool revoked = false;
  bool passwordRequired = false;
  bool requireLogin = false;
  bool allowDownload = false;
  bool shareSet = false;
  final pins = <String>{};
  final viewed = <String>{};
  final created = <CloudJson>[];
  final seedLinks = <CloudJson>[];
  final linkPosts = <CloudJson>[];
  final sets = <CloudJson>[];
  final setPatches = <CloudJson>[];
  final chats = <CloudJson>[];
  final checks = <CloudJson>[];
  int shareCreates = 0;
  int ingestAttempts = 0;
  int itemCreates = 0;
  final ingests = <({Map<String, String> fields, String filename, String contentType, List<int> fileBytes})>[];
  final shares = <CloudJson>[];
  final requests = <String>[];
  final extraItems = <CloudJson>[];
  final contents = <String, String>{};

  _LibraryServer() {
    contents['task-html'] = '<h1>个人信息保护政策</h1><p>三星企业微信政策全文</p>';
    contents['team-web'] = '<html><body><h1>团队网页</h1></body></html>';
  }

  CloudJson item({
    required String id,
    required String title,
    String spaceId = 's1',
    String spaceName = '我的个人空间',
    String spaceKind = 'personal',
    String resourceType = 'document',
    String status = 'indexed',
    Map<String, dynamic> metadata = const {},
    String? sourceUrl,
    String? viewerUrl,
    String updated = '2026-12-30T04:00:00Z',
    String? content,
  }) {
    final row = <String, dynamic>{
      'id': id,
      'item_id': id,
      'resource_id': 'res_$id',
      'pinned': pins.contains(id),
      'can_download': allowDownload,
      'last_viewed_at': updated,
      'space_id': spaceId,
      'space_name': spaceName,
      'space_kind': spaceKind,
      'resource_type': resourceType,
      'source_ref': id,
      'title': title,
      'description': '',
      'source_url': sourceUrl ?? '',
      'viewer_url': viewerUrl ?? '',
      'status': status,
      'metadata': metadata,
      'access': spaceKind == 'personal' ? 'owner' : 'viewer',
      'can_manage': spaceKind == 'personal',
      'created_at': '2026-12-29T04:00:00Z',
      'updated_at': updated,
    };
    if (content != null) {
      contents[id] = content;
    }
    return row;
  }

  List<CloudJson> get baseItems => [
    item(
      id: 'task-html',
      title: '政策页.html',
      spaceKind: 'personal',
      resourceType: 'webpage',
      metadata: {
        'source': 'task_artifact',
        'artifact_id': 'ta_0123456789abcdef0123456789abcdef',
        'task_id': 'task-samsung',
        'task_title': '将三星企业微信个人信息保护政策word转为html',
        'session_id': 'task-samsung',
        'artifact_kind': 'html',
        'mime_type': 'text/html',
        'filename': '政策页.html',
        'visibility': 'private',
        'shares': <CloudJson>[],
        'storage_location': 'cloud',
      },
      updated: '2026-12-30T05:00:00Z',
    ),
    item(
      id: 'image-1',
      title: '趋势图.png',
      metadata: const {
        'filename': '趋势图.png',
        'content_type': 'image/png',
        'mime_type': 'image/png',
        'storage_location': 'cloud',
      },
      updated: '2026-12-30T04:30:00Z',
    ),
    item(
      id: 'doc-pdf',
      title: '产品手册.pdf',
      metadata: const {
        'filename': '产品手册.pdf',
        'content_type': 'application/pdf',
        'mime_type': 'application/pdf',
        'storage_location': 'cloud',
      },
      sourceUrl: 'https://data.ecombus.net/knowledge?item=doc-pdf',
      updated: '2026-12-30T04:00:00Z',
    ),
    item(
      id: 'restricted',
      title: '受限资料',
      metadata: const {'filename': '受限资料.pdf', 'content_type': 'application/pdf'},
      updated: '2026-12-30T03:30:00Z',
    ),
    item(
      id: 'team-web',
      title: '团队网页',
      spaceId: 's2',
      spaceName: '设计团队',
      spaceKind: 'team',
      resourceType: 'webpage',
      metadata: const {'content_type': 'text/html', 'mime_type': 'text/html', 'storage_location': 'cloud'},
      updated: '2026-12-30T03:00:00Z',
    ),
    item(
      id: 'semantic-1',
      title: '销售语义模型',
      resourceType: 'semantic_model',
      metadata: const {'asset_kind': 'semantic_model'},
      updated: '2026-12-30T02:00:00Z',
    ),
    item(
      id: 'voice-1',
      title: '语音模型',
      resourceType: 'voice_model',
      metadata: const {'asset_kind': 'voice_model'},
      updated: '2026-12-30T01:00:00Z',
    ),
  ];

  List<CloudJson> get allItems => [...baseItems, ...extraItems];

  Map<String, dynamic> _spaces() => {
    'spaces': [
      {
        'id': 's1',
        'name': '我的个人空间',
        'description': '默认仅自己可见',
        'kind': 'personal',
        'owner_id': account == 'one' ? 'one' : account,
        'access': 'owner',
        'can_manage': true,
        'visibility': 'private',
        'status': 'active',
        'item_count': 5,
        'indexed_count': 5,
        'updated_at': '2026-12-30T04:00:00Z',
      },
      {
        'id': 's2',
        'name': '设计团队',
        'description': '团队共享',
        'kind': 'team',
        'owner_id': 'other',
        'access': 'viewer',
        'can_manage': false,
        'visibility': 'shared',
        'status': 'active',
        'item_count': 1,
        'indexed_count': 1,
        'updated_at': '2026-12-29T04:00:00Z',
      },
    ],
    'total': 2,
  };

  CloudJson _withContent(CloudJson row) => {
    ...row,
    if (contents.containsKey(row['id'])) 'content': contents[row['id']],
  };

  Future<http.Response> _data(http.Request req) async {
    final path = req.url.path;
    requests.add('data$path');
    if (path.startsWith('/api/v1/shares/')) {
      if (revoked) return _json({'detail': {'code': 'link_revoked'}}, 410);
      if (path.endsWith('/access')) {
        if (requireLogin && req.headers['authorization'] == null) {
          return _json({'detail': {'code': 'login_required'}}, 401);
        }
        if (passwordRequired && jsonDecode(req.body)['password'] != 'pass') {
          return _json({
            'detail': {'code': 'password_required'},
          }, 401);
        }
        return _json({
          'share': {
            'role': 'view',
            'allow_download': allowDownload,
            'resource_type': shareSet ? 'knowledge_set' : 'webpage',
            'expires_at': null,
          },
          'resource': shareSet
              ? {
                  'item_id': 'set:space-1',
                  'resource_id': null,
                  'space_id': 'space-1',
                  'title': '共享知识集',
                  'name': '共享知识集',
                  'resource_type': 'knowledge_set',
                  'downloadable': allowDownload,
                }
              : baseItems.first,
          'access_token': 'test-grant',
        });
      }
      expect(req.headers['authorization'], 'Bearer test-grant');
      if (path.endsWith('/items')) {
        return _json({
          'set': {'id': 'space-1', 'name': '共享知识集'},
          'items': [
            {
              'item_id': 'shared-doc-1',
              'title': '共享文档一',
              'resource_type': 'document',
              'source_label': '文档',
              'status': 'indexed',
              'updated_at': '2026-12-30T05:00:00Z',
            },
            {
              'item_id': 'shared-doc-2',
              'title': '共享文档二',
              'resource_type': 'pdf',
              'source_label': 'PDF',
              'status': 'indexed',
              'updated_at': '2026-12-30T04:00:00Z',
            },
          ],
          'total': 2,
        });
      }
      if (path.contains('/items/') && path.endsWith('/raw')) {
        if (req.url.queryParameters['download'] == '1' && !allowDownload) {
          return _json({'detail': {'code': 'download_forbidden'}}, 403);
        }
        return http.Response.bytes(
          utf8.encode('<p>共享文档正文</p>'),
          200,
          headers: {'content-type': 'text/html'},
        );
      }
      if (req.url.queryParameters['download'] == '1' && !allowDownload) {
        return _json({'detail': {'code': 'download_forbidden'}}, 403);
      }
      return http.Response.bytes(utf8.encode('<p>已授权正文</p>'), 200, headers: {'content-type': 'text/html'});
    }
    expect(req.headers['authorization'], 'Bearer access');
    CloudJson? libraryRow(String ref) {
      final decoded = Uri.decodeComponent(ref);
      return allItems
          .where(
            (row) =>
                row['id'] == decoded ||
                row['item_id'] == decoded ||
                (row['resource_id'] != null &&
                    (row['resource_id'] == decoded || 'res:${row['resource_id']}' == decoded)),
          )
          .firstOrNull;
    }

    if (path == '/api/v1/library/principals') {
      final q = (req.url.queryParameters['q'] ?? '').trim().toLowerCase();
      final type = req.url.queryParameters['type'] ?? '';
      final rows = [
        {'type': 'user', 'id': 'u-colleague', 'pengbao_user_id': 'judge-colleague', 'label': '林悦', 'subtitle': 'lin@example.test'},
        {'type': 'user', 'id': 'u-han', 'pengbao_user_id': 'judge-han', 'label': '韩宁', 'subtitle': 'han@example.test'},
        {'type': 'team', 'id': 'ops', 'label': '运营团队', 'subtitle': '团队 / 组织'},
        {'type': 'group', 'id': 'finance', 'label': '财务组', 'subtitle': '用户组'},
        {'type': 'project_members', 'id': 'proj-1', 'label': '会员项目 项目成员', 'subtitle': 'member'},
      ]
          .where(
            (p) =>
                (type.isEmpty || p['type'] == type) &&
                (q.isEmpty || '${p['label']} ${p['id']} ${p['subtitle']}'.toLowerCase().contains(q)),
          )
          .toList();
      return _json({'items': rows, 'total': rows.length, 'limit': 50, 'offset': 0, 'has_more': false});
    }
    if (path.startsWith('/api/v1/library/items/')) {
      if (legacy) return _json({'detail': 'not found'}, 404);
      final rest = path.substring('/api/v1/library/items/'.length);
      if (rest.endsWith('/raw')) {
        final ref = rest.substring(0, rest.length - '/raw'.length);
        if (ref == 'restricted') return _json({'detail': {'code': 'forbidden'}}, 403);
        final row = libraryRow(ref);
        if (row == null) return _json({'detail': 'not found'}, 404);
        final id = row['id'];
        final metadata = row['metadata'] is Map ? row['metadata'] as Map : const {};
        final mime = metadata['mime_type'] ?? metadata['content_type'] ?? 'text/html';
        if (id == 'image-1') return http.Response.bytes(_png, 200, headers: {'content-type': 'image/png'});
        if (id == 'doc-pdf') {
          return http.Response.bytes(utf8.encode('%PDF-1.4 fake'), 200, headers: {'content-type': 'application/pdf'});
        }
        if (contents.containsKey(id)) {
          return http.Response.bytes(utf8.encode(contents[id]!), 200, headers: {'content-type': '$mime'});
        }
        return _json({'detail': 'raw content is not available'}, 404);
      }
      if (rest == 'restricted') return _json({'detail': {'code': 'forbidden'}}, 403);
      final row = libraryRow(rest);
      if (row == null) return _json({'detail': 'not found'}, 404);
      return _json(_withContent(row));
    }
    if (path == '/api/v1/pengbao/references') {
      checks.add(jsonDecode(req.body) as CloudJson);
      return revoked
          ? _json({'detail': {'code': 'library_access_denied'}}, 403)
          : _json({'ok': true, 'count': 1});
    }
    if (path.startsWith('/api/v1/library/sets/') && path != '/api/v1/library/sets/s2') {
      final id = path.substring('/api/v1/library/sets/'.length);
      final row = sets
          .where((s) => s['set_id'] == id || s['id'] == id || s['id'] == 'set:$id')
          .firstOrNull;
      if (row == null) return _json({'detail': {'code': 'not_found'}}, 404);
      if (req.method == 'PATCH') {
        final body = jsonDecode(req.body) as CloudJson;
        setPatches.add(body);
        final nextVisibility = body['visibility'] ?? row['visibility'];
        row.addAll({
          ...body,
          'visibility': nextVisibility == 'private' ? 'private' : 'shared',
        });
      }
      return _json({...row, 'items': revoked ? [] : [baseItems.first]});
    }
    if (path.startsWith('/api/v1/library/pins/')) {
      if (req.method == 'DELETE') pins.remove(req.url.pathSegments.last);
      return _json({});
    }
    if (path.startsWith('/api/v1/share-links/')) {
      final id = req.url.pathSegments[3];
      final link = [...seedLinks, ...created].firstWhere(
        (l) => l['link_id'] == id || l['id'] == id,
        orElse: () => <String, dynamic>{},
      );
      if (link.isEmpty) return _json({'detail': {'code': 'link_not_found'}}, 404);
      if (path.endsWith('/revoke') || path.endsWith('/retry')) {
        link['state'] = 'revoked';
        link['sync_state'] = 'synced';
        return _json({'revoked': true, 'state': 'revoked', 'link': link});
      }
      if (req.method == 'PATCH') link.addAll(jsonDecode(req.body) as CloudJson);
      return _json(link);
    }
    switch (path) {
      case '/api/v1/library/pins':
        pins.add(jsonDecode(req.body)['item_id']);
        return _json({});
      case '/api/v1/library/views':
        viewed.add(jsonDecode(req.body)['item_id']);
        return _json({});
      case '/api/v1/share-links':
        if (req.method == 'POST') {
          final fields = jsonDecode(req.body) as CloudJson;
          linkPosts.add(fields);
          final targetId = fields['resource_id'];
          final matched = allItems.where((row) => row['id'] == targetId || row['item_id'] == targetId).firstOrNull;
          final isSet = fields['resource_type'] == 'knowledge_set';
          final link = {
            ...fields,
            'id': 'link-${created.length}',
            'link_id': 'link-${created.length}',
            if (isSet) 'space_id': targetId,
            if (!isSet && matched != null) 'item_id': matched['item_id'] ?? matched['id'],
            if (!isSet && matched != null) 'resource_id': matched['resource_id'],
            'resource_name': matched?['title'] ?? (isSet ? '测试知识集' : '测试资料'),
            'url': 'https://data.ecombus.net/s/link-${created.length}',
            'url_masked': 'https://data.ecombus.net/s/****${created.length}',
            'url_available': true,
            'state': 'active',
            'sync_state': 'synced',
            'owner_name': '我',
            'source': 'platform',
            'source_label': '鹏宝数智',
            'can_edit': true,
            'can_revoke': true,
          };
          created.add(link);
          return _json(link, 201);
        }
        final visibility = req.url.queryParameters['visibility'];
        final state = req.url.queryParameters['state'];
        final resourceId = req.url.queryParameters['resource_id'];
        final q = (req.url.queryParameters['q'] ?? '').toLowerCase();
        final rows = [...seedLinks, ...created].where((l) {
          if (visibility != null && l['visibility'] != visibility) return false;
          if (state != null && l['state'] != state) return false;
          if (resourceId != null && l['resource_id'] != resourceId) return false;
          if (q.isNotEmpty && !'${l['resource_name'] ?? ''}'.toLowerCase().contains(q)) return false;
          return true;
        }).toList();
        return _json({'links': rows, 'has_more': false});
      case '/api/v1/library/sets':
        if (req.method == 'GET') return _json({'items': sets, 'sets': sets, 'has_more': false});
        final body = jsonDecode(req.body) as CloudJson;
        final sid = 'set-${sets.length + 1}';
        final setRow = <String, dynamic>{
          ...body,
          'id': 'set:$sid',
          'set_id': sid,
          'space_id': sid,
          'title': body['name'],
          'name': body['name'],
          'kind': 'knowledge_set',
          'resource_type': 'knowledge_set',
          'can_manage': true,
          'visibility': body['visibility'] ?? 'private',
          'principals': body['principals'] ?? <CloudJson>[],
          'items': <CloudJson>[],
        };
        sets.add(setRow);
        return _json(setRow, 201);
      case '/api/v1/library/sets/s2':
        return _json({
          'id': 'set:s2',
          'set_id': 's2',
          'space_id': 's2',
          'items': revoked ? [] : [baseItems.first],
          'visibility': 'private',
          'name': '测试知识集',
        });
      case '/api/v1/library/items':
        if (legacy) return _json({}, 404);
        await gate?.future;
        if (failLibrary) return _json({}, 503);
        final scope = req.url.queryParameters['scope'];
        final rows = allItems
            .where(
              (row) => switch (scope) {
                'mine' => row['access'] == 'owner',
                'pinned' => pins.contains(row['id']),
                'team' || 'shared' => row['space_kind'] == 'team',
                'task' => row['metadata']['task_id'] != null,
                _ => true,
              },
            )
            .toList();
        if (scope == 'team') {
          rows.add({
            'id': 'set:s2',
            'item_id': 'set:s2',
            'set_id': 's2',
            'space_id': 's2',
            'resource_type': 'knowledge_set',
            'can_manage': true,
            'title': '测试知识集',
            'name': '测试知识集',
            'visibility': 'private',
            'principals': <CloudJson>[],
            'children_count': 1,
            'owner_name': '我',
          });
          for (final setRow in sets) {
            rows.add({
              ...setRow,
              'children_count': 0,
              'owner_name': '我',
            });
          }
        }
        return _json({'items': revoked ? [] : rows, 'has_more': false});
      case '/api/v1/knowledge/spaces':
        await gate?.future;
        if (failLibrary) return _json({'detail': 'knowledge unavailable'}, 503);
        return _json(_spaces());
      case '/api/v1/knowledge/items':
        await gate?.future;
        if (failLibrary) return _json({'detail': 'knowledge unavailable'}, 503);
        final rows = allItems;
        return _json({'items': rows, 'total': rows.length, 'has_more': false, 'sort': 'recent', 'offset': 0});
      case '/api/v1/knowledge/items/restricted':
        return _json({'detail': 'forbidden'}, 403);
      case '/api/v1/knowledge/items/restricted/raw':
        return _json({'detail': 'forbidden'}, 403);
      case '/api/v1/knowledge/items/doc-pdf/raw':
        return http.Response.bytes(utf8.encode('%PDF-1.4 fake'), 200, headers: {'content-type': 'application/pdf'});
      case '/api/v1/knowledge/items/image-1/raw':
        return http.Response.bytes(_png, 200, headers: {'content-type': 'image/png'});
      case '/api/v1/knowledge/task-artifacts':
        if (req.method == 'POST') {
          ingestAttempts++;
          if (artifactPostStatus >= 300) {
            return _json({'detail': 'task artifact endpoint unavailable'}, artifactPostStatus);
          }
          final parsed = _parseMultipart(req);
          ingests.add(parsed);
          final fields = parsed.fields;
          final metadata = fields['metadata'] == null
              ? <String, dynamic>{}
              : Map<String, dynamic>.from(jsonDecode(fields['metadata']!) as Map);
          final id = 'item-${++itemCreates}';
          final row = item(
            id: id,
            title: fields['title'] ?? parsed.filename,
            resourceType: fields['resource_type'] ?? 'document',
            metadata: {
              ...metadata,
              'filename': fields['filename'] ?? parsed.filename,
              'mime_type': fields['mime_type'] ?? '',
              'storage_location': 'cloud',
            },
            content: fields['mime_type'] == 'text/html' ? utf8.decode(parsed.fileBytes, allowMalformed: true) : null,
            updated: '2026-12-30T06:00:00Z',
          );
          extraItems.add(row);
          return _json({
            'item': _withContent(row),
            'item_id': id,
            'space_id': 's1',
            'viewer_url': 'https://data.ecombus.net/knowledge?item=$id',
          }, 201);
        }
    }
    if (path.startsWith('/api/v1/knowledge/items/')) {
      final id = path.substring('/api/v1/knowledge/items/'.length);
      final row = allItems.where((entry) => entry['id'] == id).firstOrNull;
      if (row == null) return _json({'detail': 'not found'}, 404);
      return _json(_withContent(row));
    }
    if (path == '/api/v1/knowledge/spaces/s1/shares') {
      if (req.method == 'GET') return _json({'shares': shares, 'total': shares.length});
      if (req.method == 'POST') {
        shareCreates++;
        final body = jsonDecode(req.body) as CloudJson;
        final id = 'share-$shareCreates';
        final share = <String, dynamic>{
          'id': id,
          'space_id': 's1',
          'share_type': body['share_type'],
          if (body['target_id'] != null) 'target_id': body['target_id'],
          'label': body['label'] ?? '',
          'has_password': body['password'] != null,
          'enabled': true,
          'created_at': '2026-12-30T06:10:00Z',
          if (body['share_type'] == 'link') 'share_url': 'https://data.ecombus.net/knowledge/shared/tok-$shareCreates',
          if (body['share_type'] == 'link') 'share_token': 'tok-$shareCreates',
        };
        shares.add(share);
        return _json(share, 201);
      }
    }
    if (path.startsWith('/api/v1/knowledge/spaces/s1/shares/') && req.method == 'DELETE') {
      final id = path.substring('/api/v1/knowledge/spaces/s1/shares/'.length);
      shares.removeWhere((row) => row['id'] == id);
      return http.Response('', 204);
    }
    return _json({'detail': 'not found'}, 404);
  }

  Future<http.Response> handle(http.Request req) async {
    final path = req.url.path;
    if (req.url.host == 'data.ecombus.net') return _data(req);
    requests.add('site$path');
    switch (path) {
      case '/api/v1/pengbao/references':
        checks.add(jsonDecode(req.body) as CloudJson);
        return revoked ? _json({}, 403) : _json({'ok': true, 'count': 1});
      case '/api/v1/auths/signin':
      case '/api/v1/auths/sessions':
      case '/api/v1/auths/sessions/refresh':
        return _json({'token': 'access', 'refresh_token': 'renew'});
      case '/api/v1/auths/signout':
        return _json(true);
      case '/api/v1/auths/':
        return _json({'id': account, 'role': 'user'});
      case '/api/v1/models':
        return _json({
          'data': [
            {'id': 'm', 'name': 'Model'},
          ],
        });
      case '/api/v1/desktop/devices':
        return _json({'devices': []});
      case '/api/v1/chats/list':
        return _json(<Object?>[]);
      case '/api/v1/chat/completions':
        chats.add(jsonDecode(req.body) as CloudJson);
        return http.Response.bytes(
          utf8.encode(
            'data: ${jsonEncode({
              'type': 'chat:message:files',
              'data': {
                'files': [
                  {'type': 'image', 'url': '/api/v1/files/f-img/content', 'name': '生成图.png'},
                ],
              },
            })}\n\n'
            'data: ${jsonEncode({
              'choices': [
                {
                  'delta': {'content': 'reply'},
                },
              ],
            })}\n\ndata: [DONE]\n\n',
          ),
          200,
        );
      case '/api/v1/files/f-img/content':
        return http.Response.bytes(_png, 200, headers: {'content-type': 'image/png'});
      default:
        return _json({'detail': 'not found'}, 404);
    }
  }

  PengbaoService service(AppSecureStorage storage) => PengbaoService(client: MockClient(handle), storage: storage);
}

CloudJson _cachedItem(String id, String title) => {
  'id': id,
  'space_id': 's1',
  'space_name': '我的个人空间',
  'space_kind': 'personal',
  'resource_type': 'document',
  'title': title,
  'description': '',
  'status': 'indexed',
  'metadata': <String, dynamic>{},
  'can_manage': true,
  'updated_at': '2026-12-30T00:00:00Z',
};

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tapMobile(tester, finder);
}

Future<void> _scrollTap(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(finder, 120, scrollable: find.byType(Scrollable).last);
  await tester.pump();
  await tapMobile(tester, finder);
}

class _RecordingWebPlatform extends FakeWebViewPlatform {
  @override
  PlatformWebViewController createPlatformWebViewController(PlatformWebViewControllerCreationParams params) {
    final controller = _RecordingWebController(params);
    controllers.add(controller);
    return controller;
  }
}

class _RecordingWebController extends FakeWebViewController {
  _RecordingWebController(super.params);
  final html = <String>[];

  @override
  Future<void> loadHtmlString(String html, {String? baseUrl}) async => this.html.add(html);
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dsh/secrets');
  late _LibraryServer server;
  late AppSecureStorage storage;
  late PengbaoService service;
  late Directory cacheDir;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    final vault = <String, String>{};
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      final key = call.arguments['key'] as String;
      switch (call.method) {
        case 'read':
          return vault[key];
        case 'write':
          vault[key] = call.arguments['value'];
          return null;
        case 'delete':
          vault.remove(key);
          return null;
        default:
          fail('Unexpected method');
      }
    });
    binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('dsh/diagnostics'), (call) async {
      return {
        'device': {'platform': 'android', 'model': 'Test'},
        'app': {'versionName': '2.3.3'},
      };
    });
    binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('dsh/app'), (call) async {
      return call.method == 'getTimeZoneId' ? 'Asia/Shanghai' : null;
    });
    server = _LibraryServer();
    storage = AppSecureStorage.forPlatform('android');
    await storage.write(key: 'pengbao.refresh', value: 'renew');
    cacheDir = Directory.systemTemp.createTempSync('pengbao-library-');
    await PengbaoChatCache.openForTest(directory: cacheDir.path);
  });

  tearDown(() async {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('dsh/diagnostics'), null);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('dsh/app'), null);
    service.close();
    PengbaoChatCache.closeInstance();
    if (cacheDir.existsSync()) cacheDir.deleteSync(recursive: true);
  });

  Future<(PengbaoService, PengbaoCloud)> connect() async {
    service = server.service(storage);
    await service.restore();
    return (service, await service.cloud());
  }

  test('legacy library remains readable without storing cloud content', () async {
    final (_, cloud) = await connect();
    server.legacy = true;
    final items = await cloud.fetchLibrary();
    final titles = items.map((item) => item.title).toList();
    expect(titles, containsAll(['政策页.html', '产品手册.pdf', '趋势图.png', '团队网页', '受限资料']));
    expect(titles, isNot(contains('销售语义模型')));
    expect(titles, isNot(contains('语音模型')));

    final task = items.firstWhere((item) => item.id == 'task-html');
    expect(task.taskId, 'task-samsung');
    expect(task.taskTitle, '将三星企业微信个人信息保护政策word转为html');
    expect(libraryTypeKey(task), 'webpage');
    expect(librarySourceLabel(task), '任务产物');
    expect(libraryStorageLabel(task), '云端');
    expect(libraryStatusLabel(task), '已索引');
    final doc = items.firstWhere((item) => item.id == 'doc-pdf');
    expect(libraryTypeKey(doc), 'pdf');
    expect(librarySourceLabel(doc), '平台资料');
    expect(libraryStorageLabel(doc), '云端');
    final web = items.firstWhere((item) => item.id == 'team-web');
    expect(libraryTypeKey(web), 'webpage');
    expect(librarySourceLabel(web), '生成内容');

    final topLevel = LibraryItem.fromJson({
      'id': 'item-top',
      'space_id': 's1',
      'space_kind': 'personal',
      'resource_type': 'webpage',
      'title': '顶层字段.html',
      'status': 'indexed',
      'updated_at': '2026-12-30T07:00:00Z',
      'source': 'artifact',
      'source_label': '产物',
      'storage_location': 'mobile',
      'storage_label': '手机端',
      'task_id': 't-top',
      'task_title': '顶层任务',
      'artifact_id': 'ta_22222222222222222222222222222222',
      'artifact_kind': 'html',
      'mime_type': 'text/html',
      'filename': '顶层字段.html',
      'visibility': 'private',
      'shares': <CloudJson>[],
      'preview_url': 'https://data.ecombus.net/knowledge/preview/item-top',
    });
    expect(librarySourceLabel(topLevel), '产物');
    expect(libraryStorageLabel(topLevel), '手机端');
    expect(topLevel.viewerUrl, 'https://data.ecombus.net/knowledge/preview/item-top');
    expect(topLevel.taskId, 't-top');
    expect(libraryTypeKey(topLevel), 'webpage');
    expect(topLevel.visibility, 'private');

    expect(isHiddenLibraryType('semantic_model'), isTrue);
    expect(isHiddenLibraryType('voice_model'), isTrue);
    expect(libraryTypeOptions(items).map((option) => option.key), isNot(contains('semantic_model')));

    expect(filterLibraryItems(items, section: LibrarySection.tasks).map((item) => item.id), ['task-html']);
    expect(filterLibraryItems(items, section: LibrarySection.mine).map((item) => item.id).toSet(), {
      'task-html',
      'image-1',
      'doc-pdf',
      'restricted',
    });
    expect(filterLibraryItems(items, section: LibrarySection.team).map((item) => item.id), ['team-web']);
    expect(filterLibraryItems(items, section: LibrarySection.recent, query: '三星').map((item) => item.id), [
      'task-html',
    ]);
    expect(filterLibraryItems(items, section: LibrarySection.recent, query: '产物').map((item) => item.id), [
      'task-html',
    ]);
    expect(filterLibraryItems(items, section: LibrarySection.recent, type: 'image').map((item) => item.id), [
      'image-1',
    ]);

    final groups = groupLibraryTasks(items);
    expect(groups.single.title, '将三星企业微信个人信息保护政策word转为html');
    expect(groups.single.items.single.id, 'task-html');

    final detail = await cloud.libraryDetail('task-html');
    expect(detail.content, contains('个人信息保护政策'));
    expect(PengbaoChatCache.instance!.libraryDetail('one', 'task-html'), isNull);
    final raw = await cloud.libraryRaw('image-1');
    expect(raw.contentType, 'image/png');
    expect(raw.bytes, _png);

    // The site token is reused for the platform API and denied raw reads
    // surface as a permission failure.
    await expectLater(
      cloud.libraryDetail('restricted'),
      throwsA(isA<PengbaoFailure>().having((e) => e.statusCode, 'status', 403)),
    );
    expect(server.requests, contains('data/api/v1/knowledge/items'));

    server.account = 'two';
    final next = await service.cloud();
    expect(next.account, 'two');
    expect(() => cloud.localItems(), throwsA(isA<PengbaoFailure>()));
    expect(PengbaoChatCache.instance!.library('one'), isNull);
  });

  test('only the explicitly confirmed original uploads and a replacement keeps its artifact ID', () async {
    final (_, cloud) = await connect();
    final inputs = await cloud.taskArtifactsFromMessage({
      'files': [
        {'type': 'image', 'url': '/api/v1/files/f-img/content', 'name': '生成图.png', 'content_type': 'image/png'},
        {'type': 'file', 'name': '报告.html', 'content': '<h1>季度报告</h1>', 'content_type': 'text/html'},
      ],
      'output': [
        {'type': 'image_generation_call', 'result': base64Encode(_png2)},
      ],
      'content': '![图表](/api/v1/files/f-img/content)',
    });
    expect(inputs.map((input) => input.name), containsAll(['生成图.png', '报告.html']));
    expect(inputs.where((input) => input.mediaType == 'text/html').single.content, '<h1>季度报告</h1>');

    expect(await cloud.enqueueTaskArtifacts(taskId: 'task-1', taskTitle: '整理季度报告', artifacts: inputs), 3);
    expect(await cloud.enqueueTaskArtifacts(taskId: 'task-1', taskTitle: '整理季度报告', artifacts: inputs), 0);
    final queued = cloud.taskArtifacts();
    expect(queued.every((artifact) => RegExp(r'^ta_[0-9a-f]{32}$').hasMatch(artifact.id)), isTrue);

    final pending = await cloud.fetchLibrary();
    final localRows = pending.where((item) => item.local && item.taskId == 'task-1').toList();
    expect(localRows, hasLength(3));
    expect(localRows.every((item) => librarySourceLabel(item) == '任务产物'), isTrue);
    expect(localRows.every((item) => libraryStorageLabel(item) == '这台手机'), isTrue);
    expect(localRows.every((item) => item.localStatus == TaskArtifactStatus.pending), isTrue);
    expect(localRows.every((item) => item.visibility == 'private'), isTrue);

    final report = cloud.taskArtifacts().firstWhere((a) => a.name == '报告.html');
    expect(server.ingestAttempts, 0);
    server.artifactPostStatus = 503;
    await expectLater(cloud.uploadArtifact(report.id), throwsA(isA<PengbaoFailure>()));
    await cloud.fetchLibrary();
    expect(server.ingestAttempts, 1);
    expect(server.ingests, isEmpty);
    server.artifactPostStatus = 201;
    await cloud.uploadArtifact(report.id);
    expect(server.ingests, hasLength(1));
    expect(cloud.localArtifact(report.id).content, report.content);

    final reportIngest = server.ingests.firstWhere((entry) => entry.fields['filename'] == '报告.html');
    final fields = reportIngest.fields;
    expect(fields['artifact_id'], matches(RegExp(r'^ta_[0-9a-f]{32}$')));
    expect(fields['task_id'], 'task-1');
    expect(fields['task_title'], '整理季度报告');
    expect(fields['artifact_name'], '报告.html');
    expect(fields['title'], '报告.html');
    expect(fields['resource_type'], 'webpage');
    expect(fields['artifact_kind'], 'html');
    expect(fields['mime_type'], 'text/html');
    expect(fields['content_type'], 'text/html');
    expect(fields['source'], 'artifact');
    expect(fields['client'], 'mobile');
    expect(fields['session_id'], 'task-1');
    expect(fields['storage_location'], 'cloud');
    expect(fields['upload_confirmed'], 'true');
    expect(fields['visibility'], 'private');
    expect(jsonDecode(fields['shares']!), isEmpty);
    final reportBytes = utf8.encode('<h1>季度报告</h1>');
    expect(reportIngest.fileBytes, reportBytes);
    expect(fields['sha256'], crypto.sha256.convert(reportBytes).toString());
    expect(fields['size'], '${reportBytes.length}');
    final metadata = jsonDecode(fields['metadata']!) as CloudJson;
    expect(metadata['source'], 'task_artifact');
    expect(metadata['artifact_id'], fields['artifact_id']);
    expect(metadata['task_id'], 'task-1');
    expect(metadata['task_title'], '整理季度报告');
    expect(metadata['session_id'], 'task-1');
    expect(metadata['filename'], '报告.html');
    expect(metadata['artifact_kind'], 'html');
    expect(metadata['mime_type'], 'text/html');
    expect(metadata['visibility'], 'private');
    expect(metadata['storage_location'], 'cloud');
    expect(metadata['client'], 'mobile');

    final updated = Uint8List.fromList(utf8.encode('<p>新版</p>'));
    await cloud.uploadArtifact(report.id, replacement: updated);
    expect(server.ingests.last.fields['artifact_id'], fields['artifact_id']);
    expect(server.ingests.last.fields.containsKey('visibility'), isFalse);
    expect(server.ingests.last.fileBytes, updated);
    expect(cloud.localArtifact(report.id).uploadBytes, updated);
    expect(cloud.taskArtifacts().where((a) => a.remoteItemId != null), hasLength(1));
  });

  test('stream image files attach to the cloud turn and become task artifacts', () async {
    final (_, cloud) = await connect();
    final turn = cloud.start(null, 'm', '画一张图', []);
    final text = await cloud.generate(turn, Completer<void>().future).join();
    expect(text, 'reply');
    expect(messageFiles(turn.assistant).single['url'], '/api/v1/files/f-img/content');
    final artifacts = await cloud.taskArtifactsFromMessage(turn.assistant);
    expect(artifacts.single.name, '生成图.png');
    expect(artifacts.single.mediaType, 'image/png');
    expect(artifacts.single.bytes, _png);
  });

  test('desktop deliverables are never archived or uploaded by the phone', () async {
    final (_, cloud) = await connect();
    expect(
      await cloud.enqueueTaskArtifacts(
        taskId: 'remote',
        taskTitle: '电脑',
        artifacts: const [
          TaskArtifactInput(name: 'report.txt', mediaType: 'text/plain', storage: 'desktop', content: 'desktop only'),
        ],
      ),
      0,
    );
    expect(cloud.taskArtifacts(), isEmpty);
    expect(server.ingestAttempts, 0);
  });

  test('space sharing contract lists, creates and revokes grants', () async {
    final (_, cloud) = await connect();
    expect(await cloud.listLibraryShares('s1'), isEmpty);
    final share = await cloud.createLibraryShare('s1', shareType: 'user', targetId: 'user-2', label: '同事');
    expect(share?.id, 'share-1');
    expect(share?.typeLabel, '指定用户');
    final link = await cloud.createLibraryShare('s1', shareType: 'link', password: 'secret');
    expect(link?.shareUrl, contains('/knowledge/shared/'));
    expect(server.shareCreates, 2);
    var shares = await cloud.listLibraryShares('s1');
    expect(shares, hasLength(2));
    await cloud.revokeLibraryShare('s1', 'share-1');
    shares = await cloud.listLibraryShares('s1');
    expect(shares.map((entry) => entry.id), ['share-2']);
  });

  test('linked grants are independent and old links cannot deliver data after revocation', () async {
    final (_, cloud) = await connect();
    for (final scope in ['internal', 'public']) {
      await cloud.saveLink({'visibility': scope, 'resource_id': 'r', 'resource_type': 'document'});
    }
    await cloud.saveLink({'role': 'view'}, id: 'link-0');
    expect(await cloud.revokeLink('link-0'), isTrue);
    final links = await cloud.outgoingLinks();
    expect(links.map((l) => l['state']), ['revoked', 'active']);
    expect(links.first['role'], 'view');
    final link = Uri.parse('pengbao://s/synthetic');
    final grant = await service.receiveLibraryLink(link);
    expect(grant.item.canDownload, isFalse);
    expect(utf8.decode((await service.sharedRaw(grant)).bytes), contains('已授权正文'));
    await expectLater(service.sharedRaw(grant, download: true), throwsA(isA<PengbaoFailure>()));
    server.revoked = true;
    await expectLater(
      service.sharedRaw(grant),
      throwsA(isA<PengbaoFailure>().having((e) => e.statusCode, 'status', 410)),
    );
    await expectLater(
      service.receiveLibraryLink(link),
      throwsA(isA<PengbaoFailure>().having((e) => e.code, 'code', 'link_revoked')),
    );
    for (final bad in [
      'https://data.ecombus.net.invalid/s/a',
      'https://data.ecombus.net/s/%2F',
      'pengbao://s/a?redirect=https://example.org',
      'pengbao://other/a',
      'http://data.ecombus.net/s/a',
    ]) {
      expect(libraryLinkToken(Uri.parse(bad)), isNull);
    }
    expect(libraryLinkToken(Uri.parse('https://data.ecombus.net/knowledge/shared/old')), 'old');
  });

  test('local originals and pins survive logout only in the originating account and installation', () async {
    final (_, cloud) = await connect();
    await cloud.enqueueTaskArtifacts(
      taskId: 'c',
      taskTitle: '归档',
      artifacts: const [TaskArtifactInput(name: 'a.txt', mediaType: 'text/plain', content: 'local')],
    );
    final item = cloud.localItems().single;
    await cloud.pinLibraryItem(item);
    await cloud.markViewed(item);
    expect(cloud.localItems(section: LibrarySection.recent), hasLength(1));
    final ref = LibraryReference.of(cloud.account, item);
    await service.signOut();
    server.account = 'two';
    await service.signIn('synthetic', 'synthetic');
    final other = await service.cloud();
    expect(other.localItems(), isEmpty);
    await expectLater(other.prepareLibrary([ref]), throwsA(isA<PengbaoFailure>()));
    server.account = 'one';
    final again = await service.cloud();
    expect(again.localItems(section: LibrarySection.pinned).single.title, 'a.txt');
    await PengbaoChatCache.openForTest(directory: '${cacheDir.path}/other');
    expect(again.localItems(), isEmpty);
    expect(server.ingestAttempts, 0);
  });

  test('single and set references send only identifiers and a revoked reference stops the next send', () async {
    final (_, cloud) = await connect();
    final items = await cloud.fetchLibrary(section: LibrarySection.team);
    final refs = [for (final i in items) LibraryReference.of(cloud.account, i)];
    final files = await cloud.prepareLibrary(refs);
    expect(files, [
      {'type': 'pengbao_item', 'id': 'team-web'},
      {'type': 'pengbao_set', 'id': 's2'},
    ]);
    final turn = cloud.start(null, 'm', '查阅', [], libraryFiles: files);
    await cloud.generate(turn, Completer<void>().future).join();
    expect(server.chats.single['files'], files);
    server.revoked = true;
    await expectLater(
      cloud.prepareLibrary(refs),
      throwsA(isA<PengbaoFailure>().having((e) => e.statusCode, 'status', 403)),
    );
    expect(await cloud.fetchLibrary(section: LibrarySection.pinned), isEmpty);
    expect(await cloud.fetchLibrary(section: LibrarySection.shared), isEmpty);
    expect(await cloud.setDocuments('s2'), isEmpty);
    expect(server.chats, hasLength(1));
  });

  test('HTML classification handles indexed rows, empty top-level labels and MIME parameters', () async {
    final (_, _) = await connect();
    final indexed = LibraryItem.fromJson({
      'id': 'web-indexed',
      'resource_type': 'document',
      'title': '会员活动网页',
      'artifact_kind': '',
      'filename': '',
      'content_type': 'application/octet-stream',
      'metadata': {
        'source': 'web_artifact',
        'preview_kind': 'html',
        'artifact_kind': 'html',
        'mime_type': 'text/html; charset=UTF-8',
        'filename': '会员活动网页',
        'content_type': 'text/html; charset=UTF-8',
      },
      'updated_at': '2026-12-30T00:00:00Z',
    });
    expect(indexed.metadata['artifact_kind'], 'html');
    expect(indexed.metadata['filename'], '会员活动网页');
    expect(libraryTypeKey(indexed), 'webpage');
    final byPreview = LibraryItem.fromJson({
      'id': 'web-preview',
      'resource_type': 'document',
      'title': '会话网页',
      'metadata': const {'source': 'web_artifact', 'preview_kind': 'html'},
      'updated_at': '2026-12-30T00:00:00Z',
    });
    expect(libraryTypeKey(byPreview), 'webpage');
    final byMime = LibraryItem.fromJson({
      'id': 'web-mime',
      'resource_type': 'document',
      'title': '无扩展网页',
      'metadata': const {'mime_type': 'TEXT/HTML; charset=utf-8'},
      'updated_at': '2026-12-30T00:00:00Z',
    });
    expect(libraryTypeKey(byMime), 'webpage');
    final byAlias = LibraryItem.fromJson({
      'id': 'web-alias',
      'resource_type': 'web-page',
      'title': '别名网页',
      'updated_at': '2026-12-30T00:00:00Z',
    });
    expect(libraryTypeKey(byAlias), 'webpage');
    final pdf = LibraryItem.fromJson({
      'id': 'web-pdf',
      'resource_type': 'webpage',
      'title': '导出.pdf',
      'metadata': const {'artifact_kind': 'pdf', 'mime_type': 'application/pdf'},
      'updated_at': '2026-12-30T00:00:00Z',
    });
    expect(libraryTypeKey(pdf), 'pdf');
  });

  test('library detail and raw use the unified endpoint including resource-only web artifacts', () async {
    final (_, cloud) = await connect();
    server.contents['res:web-res'] = '<h1>活动页正文</h1>';
    server.extraItems.add({
      'id': 'res:web-res',
      'item_id': null,
      'resource_id': 'web-res',
      'space_id': 's1',
      'space_name': '我的个人空间',
      'space_kind': 'personal',
      'resource_type': 'webpage',
      'title': '活动页.html',
      'name': '活动页.html',
      'source': 'web_artifact',
      'source_label': '网页版产物',
      'location': 'cloud',
      'location_label': '云端',
      'origin_session': {'chat_id': 'chat-web-1', 'message_id': 'm1', 'client': 'web'},
      'preview_kind': 'html',
      'status': 'reference_only',
      'index_status': 'reference_only',
      'access': 'owner',
      'can_manage': true,
      'can_download': true,
      'metadata': const {
        'source': 'web_artifact',
        'artifact_kind': 'html',
        'mime_type': 'text/html',
        'filename': '活动页.html',
        'content': '<h1>活动页正文</h1>',
      },
      'updated_at': '2026-12-30T05:30:00Z',
    });
    final items = await cloud.fetchLibrary(section: LibrarySection.mine);
    final artifact = items.firstWhere((i) => i.id == 'res:web-res');
    expect(artifact.web, isTrue);
    expect(librarySourceLabel(artifact), '网页版产物');
    expect(artifact.originChat, 'chat-web-1');
    expect(libraryShareResourceId(artifact), 'web-res');
    expect(libraryShareResourceType(artifact), 'webpage');
    expect(artifact.canDownload, isTrue);

    final detail = await cloud.libraryDetail('res:web-res');
    expect(detail.title, '活动页.html');
    expect(detail.originChat, 'chat-web-1');
    final raw = await cloud.original(detail);
    expect(raw.contentType, 'text/html');
    expect(utf8.decode(raw.bytes), '<h1>活动页正文</h1>');
    expect(server.requests.any((r) => r.contains('/api/v1/library/items/')), isTrue);
    await expectLater(
      cloud.libraryDetail('restricted'),
      throwsA(isA<PengbaoFailure>().having((e) => e.statusCode, 'status', 403)),
    );
    await expectLater(
      cloud.libraryRaw('restricted'),
      throwsA(isA<PengbaoFailure>().having((e) => e.statusCode, 'status', 403)),
    );

    // Older deployments without /library/items/{ref} fall back to knowledge.
    server.legacy = true;
    final legacy = await cloud.libraryDetail('task-html');
    expect(legacy.title, '政策页.html');
    final image = await cloud.libraryRaw('image-1');
    expect(image.bytes, _png);
  });

  test('principals search and link create/update/revoke cover item-only resources', () async {
    final (_, cloud) = await connect();
    server.extraItems.add({
      'id': 'note-local',
      'item_id': 'note-local',
      'resource_id': null,
      'space_id': 's1',
      'space_name': '我的个人空间',
      'space_kind': 'personal',
      'resource_type': 'note',
      'title': '会议纪要',
      'name': '会议纪要',
      'source': 'note',
      'source_label': '笔记',
      'location': 'cloud',
      'location_label': '云端',
      'status': 'indexed',
      'access': 'owner',
      'can_manage': true,
      'can_download': true,
      'metadata': const {'source': 'note'},
      'updated_at': '2026-12-30T05:10:00Z',
    });
    final people = await cloud.searchPrincipals(query: '林');
    expect(people.single['id'], 'u-colleague');
    expect((await cloud.searchPrincipals(type: 'team')).single['id'], 'ops');
    expect((await cloud.searchPrincipals(type: 'group')).single['id'], 'finance');

    final items = await cloud.fetchLibrary(section: LibrarySection.mine);
    final note = items.firstWhere((i) => i.id == 'note-local');
    expect(note.resourceId, isNull);
    expect(libraryShareResourceId(note), 'note-local');
    expect(libraryShareResourceType(note), 'note');

    final link = await cloud.saveLink({
      'resource_type': libraryShareResourceType(note),
      'resource_id': libraryShareResourceId(note),
      'visibility': 'internal',
      'scope_type': 'selected',
      'principals': [
        {'type': 'user', 'id': 'u-colleague', 'label': '林悦'},
        {'type': 'team', 'id': 'ops', 'label': '运营团队'},
      ],
      'role': 'edit',
      'allow_download': false,
      'expires_at': DateTime.now().toUtc().add(const Duration(days: 7)).toIso8601String(),
    });
    expect(server.linkPosts.single['resource_id'], 'note-local');
    expect(server.linkPosts.single['resource_type'], 'note');
    expect(server.created.single['item_id'], 'note-local');
    expect(server.created.single['principals'], hasLength(2));
    expect(server.created.single['role'], 'edit');
    expect(link['scope_type'], 'selected');
    expect(libraryLinkMatchesItem(link, note), isTrue);
    final others = await cloud.outgoingLinks();
    expect(others.single['link_id'], link['link_id']);

    final updated = await cloud.saveLink({
      'visibility': 'public',
      'role': 'view',
      'allow_download': true,
      'principals': <CloudJson>[],
    }, id: link['link_id']);
    expect(updated['visibility'], 'public');
    expect(updated['allow_download'], true);

    final revoked = await cloud.revokeLinkResult(link['link_id']);
    expect(revoked['revoked'], isTrue);
    expect(revoked['link']['state'], 'revoked');

    server.seedLinks.add({
      'id': 'legacy-x',
      'link_id': 'legacy-x',
      'resource_id': 'res-note',
      'item_id': 'note-local',
      'resource_name': '会议纪要',
      'visibility': 'internal',
      'state': 'active',
      'sync_state': 'revoke_failed',
      'can_edit': true,
      'can_revoke': true,
      'source': 'open-webui_webpage',
      'source_label': 'AI 网页版',
    });
    expect(await cloud.revokeLink('legacy-x', retry: true), isTrue);
    expect(server.seedLinks.single['state'], 'revoked');
  });

  test('shared knowledge set lists permitted documents and revalidates each item raw', () async {
    final (_, _) = await connect();
    server.shareSet = true;
    final grant = await service.receiveLibraryLink(Uri.parse('https://link.pengbao.ecombus.net/p/set-token'));
    expect(grant.item.isSet, isTrue);
    expect(grant.item.title, '共享知识集');
    final docs = await service.sharedSetItems(grant);
    expect(docs.map((d) => d.title), ['共享文档一', '共享文档二']);
    final raw = await service.sharedSetItemRaw(grant, 'shared-doc-1');
    expect(utf8.decode(raw.bytes), contains('共享文档正文'));
    await expectLater(
      service.sharedSetItemRaw(grant, 'shared-doc-1', download: true),
      throwsA(isA<PengbaoFailure>().having((e) => e.statusCode, 'status', 403)),
    );
    server.allowDownload = true;
    final granted = await service.receiveLibraryLink(Uri.parse('pengbao://s/set-token'));
    final download = await service.sharedSetItemRaw(granted, 'shared-doc-1', download: true);
    expect(utf8.decode(download.bytes), contains('共享文档正文'));
    server.revoked = true;
    await expectLater(
      service.sharedSetItemRaw(granted, 'shared-doc-1'),
      throwsA(isA<PengbaoFailure>().having((e) => e.statusCode, 'status', 410)),
    );
    await expectLater(
      service.sharedSetItems(granted),
      throwsA(isA<PengbaoFailure>().having((e) => e.statusCode, 'status', 410)),
    );
  });

  test('legacy share hosts and routes resolve to the same token rules', () async {
    final (_, _) = await connect();
    expect(libraryLinkToken(Uri.parse('https://link.pengbao.ecombus.net/p/AbC-1')), 'AbC-1');
    expect(libraryLinkToken(Uri.parse('https://link.pengbao.ecombus.net/s/AbC-1')), 'AbC-1');
    expect(libraryLinkToken(Uri.parse('https://pengbao.ecombus.net/s/AbC-1')), 'AbC-1');
    expect(libraryLinkToken(Uri.parse('https://data.ecombus.net/embed/web/1?share_token=AbC-1')), 'AbC-1');
    expect(libraryLinkToken(Uri.parse('pengbao://s/AbC-1')), 'AbC-1');
    expect(libraryLinkToken(Uri.parse('https://data.ecombus.net/s/AbC-1?x=1')), isNull);
    expect(libraryLinkToken(Uri.parse('https://data.ecombus.net/s/A%2FB')), isNull);
    expect(libraryLinkToken(Uri.parse('https://data.ecombus.net:8443/s/AbC-1')), isNull);
    expect(libraryLinkToken(Uri.parse('https://evil.example/s/AbC-1')), isNull);
    expect(libraryLinkToken(Uri.parse('https://user@data.ecombus.net/s/AbC-1')), isNull);
  });

  Future<void> mobile(WidgetTester tester) async {
    service = server.service(storage);
    await pumpMobile(tester, service, resetCache: false);
  }

  Future<void> link(WidgetTester tester) async {
    await binding.defaultBinaryMessenger.handlePlatformMessage(
      'dsh/links',
      const StandardMethodCodec().encodeMethodCall(const MethodCall('link', {'uri': 'pengbao://s/synthetic'})),
      (_) {},
    );
    await settle(tester);
  }

  testWidgets('deep links resume after Pengbao login and do not expose a password protected title', (tester) async {
    server.requireLogin = true;
    server.passwordRequired = true;
    await storage.delete(key: 'pengbao.refresh');
    await mobile(tester);
    await link(tester);
    expect(find.text('政策页.html'), findsNothing);
    await tester.enterText(find.byType(TextField).first, 'reader@example.org');
    await tester.enterText(find.byType(TextField).last, 'synthetic');
    await tapMobile(tester, find.text('登录'));
    expect(find.text('请输入分享密码'), findsOneWidget);
    expect(find.text('政策页.html'), findsNothing);
    await tester.enterText(find.byType(TextField).last, 'pass');
    await tapMobile(tester, find.text('打开资料'));
    expect(find.textContaining('已授权正文'), findsOneWidget);
    expect(find.byTooltip('用系统默认程序打开'), findsNothing);
    await tapMobile(tester, find.byKey(const ValueKey('library-detail-back')));
    server.revoked = true;
    await link(tester);
    expect(find.text('分享已取消或已过期'), findsOneWidget);
    expect(find.textContaining('已授权正文'), findsNothing);
    expect(find.text('政策页.html'), findsNothing);
  });

  testWidgets('anonymous public link opens without requiring login', (tester) async {
    await storage.delete(key: 'pengbao.refresh');
    await mobile(tester);
    await link(tester);
    expect(find.textContaining('已授权正文'), findsOneWidget);
    expect(find.text('登录'), findsNothing);
  });

  testWidgets('offline refresh cannot restore a revoked library or replay old pending uploads', (tester) async {
    final cache = PengbaoChatCache.instance!;
    cache.saveLibrary('one', {
      'items': [_cachedItem('hidden', '已撤权资料')],
    });
    cache.saveLibraryDetail('one', 'hidden', {'content': 'hidden'});
    cache.saveLibraryQueue('one', {
      'items': [
        for (final storage in ['mobile', 'desktop'])
          {
            'id': 'a-$storage',
            'task_id': 't',
            'task_title': '归档任务',
            'name': '$storage.html',
            'content': '<p>本机文件</p>',
            'media_type': 'text/html',
            'visibility': 'public',
            'storage': storage,
            'status': 'failed',
            'sharing_dirty': true,
          },
      ],
    });
    server.failLibrary = true;
    await mobile(tester);
    await switchTab(tester, '发现');
    expect(find.text('已撤权资料'), findsNothing);
    expect(cache.libraryDetail('one', 'hidden'), isNull);
    await _tapVisible(tester, find.text('我的资料'));
    expect(find.text('mobile.html'), findsOneWidget);
    expect(find.text('desktop.html'), findsNothing);
    server.failLibrary = false;
    await tapMobile(tester, find.text('重试'));
    expect(find.text('政策页.html'), findsOneWidget);
    expect(server.ingestAttempts, 0);
    await tapMobile(tester, find.byTooltip('mobile.html 的更多操作'));
    await tapMobile(tester, find.text('上传到鹏宝数智'));
    expect(server.ingestAttempts, 0);
    await tapMobile(tester, find.text('取消'));
    expect(server.ingestAttempts, 0);
    await tapMobile(tester, find.byTooltip('mobile.html 的更多操作'));
    await tapMobile(tester, find.text('上传到鹏宝数智'));
    await tapMobile(tester, find.text('确认上传'));
    expect(server.ingestAttempts, 1);
    expect(server.ingests.single.fields['visibility'], 'private');
    expect(server.ingests.single.fields['shares'], '[]');
  });

  testWidgets('share link manager filters, checks records and revokes one link at mobile width', (tester) async {
    server.seedLinks.addAll([
      {
        'id': 'l-pub',
        'link_id': 'l-pub',
        'resource_name': '政策页.html',
        'item_id': 'task-html',
        'resource_id': 'res_task-html',
        'visibility': 'public',
        'scope_type': 'public',
        'principals': <CloudJson>[],
        'role': 'view',
        'allow_download': true,
        'has_password': true,
        'state': 'active',
        'sync_state': 'synced',
        'enabled': true,
        'owner_name': '我',
        'source': 'platform',
        'source_label': '鹏宝数智',
        'url_masked': 'https://data.ecombus.net/s/****pub',
        'url_available': true,
        'url': 'https://data.ecombus.net/s/pub-token',
        'created_at': '2026-12-30T05:00:00Z',
        'access_count': 2,
        'events': [
          {
            'action': 'created',
            'detail': '创建公开分享链接',
            'subject_label': '我',
            'created_at': '2026-12-30T05:00:00Z',
          },
        ],
        'can_edit': true,
        'can_revoke': true,
      },
      {
        'id': 'l-rev',
        'link_id': 'l-rev',
        'resource_name': '政策页.html',
        'item_id': 'task-html',
        'resource_id': 'res_task-html',
        'visibility': 'internal',
        'scope_type': 'selected',
        'principals': [
          {'type': 'user', 'id': 'u-colleague', 'name': '林悦', 'label': '林悦'},
        ],
        'role': 'edit',
        'allow_download': false,
        'has_password': false,
        'state': 'revoked',
        'sync_state': 'synced',
        'enabled': false,
        'owner_name': '我',
        'source': 'platform',
        'source_label': '鹏宝数智',
        'url_masked': 'https://data.ecombus.net/s/****rev',
        'url_available': true,
        'created_at': '2026-12-29T05:00:00Z',
        'revoked_at': '2026-12-30T05:00:00Z',
        'can_edit': false,
        'can_revoke': false,
      },
      {
        'id': 'l-fail',
        'link_id': 'l-fail',
        'resource_name': '团队网页',
        'item_id': 'team-web',
        'resource_id': 'res_team-web',
        'visibility': 'internal',
        'scope_type': 'organization',
        'principals': <CloudJson>[],
        'role': 'view',
        'allow_download': true,
        'has_password': false,
        'state': 'active',
        'sync_state': 'revoke_failed',
        'enabled': true,
        'owner_name': '我',
        'source': 'open-webui_webpage',
        'source_label': 'AI 网页版',
        'url_masked': 'https://link.pengbao.ecombus.net/p/****fail',
        'url_available': false,
        'created_at': '2026-12-28T05:00:00Z',
        'can_edit': true,
        'can_revoke': true,
      },
    ]);
    await mobile(tester);
    tester.view.physicalSize = const Size(360, 800);
    await switchTab(tester, '发现');
    await tapMobile(tester, find.byTooltip('分享与权限'));
    expect(find.text('分享与权限'), findsOneWidget);
    for (final id in ['l-pub', 'l-rev', 'l-fail']) {
      expect(find.byKey(ValueKey('share-link-$id')), findsOneWidget);
    }
    expect(find.textContaining('3 条链接 · 2 条生效中'), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('share-link-visibility-public')));
    expect(find.byKey(const ValueKey('share-link-l-pub')), findsOneWidget);
    expect(find.byKey(const ValueKey('share-link-l-rev')), findsNothing);
    await tapMobile(tester, find.byKey(const ValueKey('share-link-clear-filters')));
    expect(find.byKey(const ValueKey('share-link-l-fail')), findsOneWidget);

    await tapMobile(tester, find.byKey(const ValueKey('share-link-l-pub')));
    expect(find.text('公开链接'), findsOneWidget);
    expect(find.text('已设置'), findsOneWidget);
    await _scrollTap(tester, find.byKey(const ValueKey('share-link-events')));
    expect(find.textContaining('创建分享'), findsOneWidget);
    await _scrollTap(tester, find.byKey(const ValueKey('share-link-revoke')));
    await tapMobile(tester, find.text('确认'));
    expect(server.seedLinks.firstWhere((l) => l['link_id'] == 'l-pub')['state'], 'revoked');

    await _tapVisible(tester, find.byKey(const ValueKey('share-link-l-fail')));
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('share-link-retry')),
      120,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('share-link-retry')), findsOneWidget);
    expect(find.text('旧链接无法回显'), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('share-link-retry')));
    expect(server.seedLinks.firstWhere((l) => l['link_id'] == 'l-fail')['state'], 'revoked');
    await settle(tester);
    await tapMobile(tester, find.byTooltip('关闭'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('share creation picks principals and keeps public explicit at mobile width', (tester) async {
    await mobile(tester);
    tester.view.physicalSize = const Size(360, 800);
    await switchTab(tester, '发现');
    await tapMobile(tester, find.byTooltip('政策页.html 的更多操作'));
    await tapMobile(tester, find.text('分享'));
    expect(find.text('政策页.html'), findsWidgets);
    await tapMobile(tester, find.byKey(const ValueKey('share-link-create')));
    expect(find.text('创建分享链接'), findsOneWidget);
    await _tapVisible(tester, find.byKey(const ValueKey('library-add-principals')));
    await tester.enterText(find.byKey(const ValueKey('library-principal-search')), '林');
    await settle(tester);
    expect(find.byKey(const ValueKey('library-principal-option-user-u-colleague')), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('library-principal-option-user-u-colleague')));
    await tester.enterText(find.byKey(const ValueKey('library-principal-search')), '');
    await tapMobile(tester, find.byKey(const ValueKey('library-principal-type-team')));
    expect(find.byKey(const ValueKey('library-principal-option-team-ops')), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('library-principal-option-team-ops')));
    await tapMobile(tester, find.byKey(const ValueKey('library-principal-done')));
    expect(find.byKey(const ValueKey('library-principal-chip-user-u-colleague')), findsOneWidget);
    expect(find.byKey(const ValueKey('library-principal-chip-team-ops')), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('library-editor-save')));
    final internal = server.linkPosts.single;
    expect(internal['resource_type'], 'webpage');
    expect(internal['resource_id'], 'task-html');
    expect(internal['visibility'], 'internal');
    expect(internal['scope_type'], 'selected');
    expect(internal['principals'], hasLength(2));
    expect(internal['role'], 'view');
    expect(internal['allow_download'], false);

    await tapMobile(tester, find.byKey(const ValueKey('share-link-create')));
    await tapMobile(tester, find.byKey(const ValueKey('library-scope-public')));
    await tapMobile(tester, find.byKey(const ValueKey('library-editor-save')));
    expect(server.linkPosts.last['visibility'], 'public');
    expect(server.linkPosts.last['scope_type'], 'public');
    expect(server.linkPosts.last['role'], 'view');
    expect(server.linkPosts.last['principals'], isEmpty);
    await tapMobile(tester, find.byTooltip('关闭'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('team set creation is private and permissions can target selected or team', (tester) async {
    await mobile(tester);
    tester.view.physicalSize = const Size(360, 800);
    await switchTab(tester, '发现');
    await _tapVisible(tester, find.text('团队资料'));
    await _tapVisible(tester, find.text('新建知识集'));
    expect(find.byKey(const ValueKey('library-set-name')), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('library-set-name')), '私有资料集');
    await tapMobile(tester, find.byKey(const ValueKey('library-editor-save')));
    expect(server.sets.single['name'], '私有资料集');
    expect(server.sets.single['visibility'], 'private');
    await settle(tester);
    expect(find.text('私有资料集'), findsOneWidget);

    await tapMobile(tester, find.byKey(const ValueKey('library-set-action-set:set-1')));
    await tapMobile(tester, find.byKey(const ValueKey('library-scope-selected')));
    await tapMobile(tester, find.byKey(const ValueKey('library-add-principals')));
    await tapMobile(tester, find.byKey(const ValueKey('library-principal-option-user-u-colleague')));
    await tapMobile(tester, find.byKey(const ValueKey('library-principal-done')));
    await tapMobile(tester, find.byKey(const ValueKey('library-editor-save')));
    final selected = server.setPatches.last;
    expect(selected['visibility'], 'selected');
    expect(selected['principals'], [
      {'type': 'user', 'id': 'u-colleague', 'label': '林悦'},
    ]);

    await tapMobile(tester, find.byKey(const ValueKey('library-set-action-set:set-1')));
    await tapMobile(tester, find.byKey(const ValueKey('library-scope-team')));
    await tapMobile(tester, find.byKey(const ValueKey('library-editor-save')));
    final team = server.setPatches.last;
    expect(team['visibility'], 'team');
    expect(team['principals'], [
      {'type': 'organization', 'id': '*', 'label': '团队共享'},
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('shared knowledge set deep link lists documents and opens each in app', (tester) async {
    server.shareSet = true;
    await mobile(tester);
    await link(tester);
    expect(find.text('共享知识集'), findsOneWidget);
    expect(find.text('共享文档一'), findsOneWidget);
    await tapMobile(tester, find.text('共享文档一'));
    expect(find.textContaining('共享文档正文'), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('library-detail-back')));
    expect(find.text('共享文档一'), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('library-detail-back')));
    server.revoked = true;
    await link(tester);
    expect(find.text('分享已取消或已过期'), findsOneWidget);
    expect(find.text('共享文档一'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('phone Bot plus menu offers only library and keeps selected refs at mobile width', (tester) async {
    await mobile(tester);
    tester.view.physicalSize = const Size(390, 800);
    await switchTab(tester, 'Bots');
    expect(find.byTooltip('手机 Bot 当前仅支持文本消息'), findsOneWidget);
    expect(find.byTooltip('从资料库选择'), findsNothing);
    await tapMobile(tester, find.byTooltip('手机 Bot 当前仅支持文本消息'));
    expect(find.byKey(const ValueKey('bot-add-library')), findsOneWidget);
    expect(find.text('资料库'), findsOneWidget);
    for (final label in ['相册', '拍照', '文件']) {
      expect(find.text(label), findsNothing);
    }
    await tapMobile(tester, find.byKey(const ValueKey('bot-add-library')));
    expect(find.text('从资料库选择'), findsOneWidget);
    await tapMobile(tester, find.text('政策页.html').last);
    await tapMobile(tester, find.text('趋势图.png').last);
    expect(find.text('已选 2 项'), findsOneWidget);
    await tapMobile(tester, find.text('添加到会话'));
    expect(server.checks.single['files'], hasLength(2));
    expect(find.byKey(const ValueKey('ref-pengbao_item:task-html')), findsOneWidget);
    expect(find.byKey(const ValueKey('ref-pengbao_item:image-1')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('discover keeps cached sections and refreshes silently on return', (tester) async {
    await mobile(tester);
    tester.view.physicalSize = const Size(390, 800);
    await switchTab(tester, '发现');
    expect(find.text('政策页.html'), findsOneWidget);
    await _tapVisible(tester, find.text('团队资料'));
    await settle(tester);
    expect(find.text('测试知识集'), findsOneWidget);

    // Returning to a cached section shows it immediately while its refresh is pending.
    server.gate = Completer<void>();
    await tapMobile(tester, find.text('最近'));
    expect(find.text('政策页.html'), findsOneWidget);
    expect(find.text('测试知识集'), findsNothing);
    expect(find.text('正在加载…'), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    server.gate!.complete();
    server.gate = null;
    await settle(tester);
    expect(find.text('政策页.html'), findsOneWidget);

    // Opening and returning from the preview page also keeps the list and does not flash.
    await tapMobile(tester, find.text('政策页.html'));
    expect(find.textContaining('个人信息保护政策'), findsWidgets);
    server.gate = Completer<void>();
    await tapMobile(tester, find.byKey(const ValueKey('library-detail-back')));
    expect(find.text('政策页.html'), findsOneWidget);
    expect(find.text('正在加载…'), findsNothing);
    server.gate!.complete();
    server.gate = null;
    await settle(tester);

    // A failed silent refresh keeps the old rows and only shows the retry notice.
    server.failLibrary = true;
    await switchTab(tester, '会话');
    await switchTab(tester, '发现');
    expect(find.text('政策页.html'), findsOneWidget);
    await settle(tester);
    expect(find.text('政策页.html'), findsOneWidget);
    expect(find.byKey(const ValueKey('library-notice')), findsOneWidget);
    expect(find.text('正在加载…'), findsNothing);
    server.failLibrary = false;
    await tapMobile(tester, find.text('重试'));
    expect(find.text('政策页.html'), findsOneWidget);
    expect(find.byKey(const ValueKey('library-notice')), findsNothing);

    // Pull-to-refresh remains wired to the same silent reload.
    await tester.fling(
      find.byKey(const PageStorageKey<String>('library-list-section:recent')),
      const Offset(0, 300),
      1000,
    );
    await settle(tester);
    expect(find.text('政策页.html'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final width in [320.0, 390.0, 600.0, 768.0]) {
    testWidgets('mobile library navigation, preview, pin, picker and chat at $width', (tester) async {
      await mobile(tester);
      tester.view.physicalSize = Size(width, 740);
      await switchTab(tester, '发现');
      expect(find.text('资料库'), findsOneWidget);
      expect(find.text('政策页.html'), findsOneWidget);
      for (final title in ['最近', '来自任务', '我的资料', '团队资料', '分享给我', '已固定']) {
        expect(find.text(title), findsOneWidget);
      }
      await tapMobile(tester, find.byTooltip('搜索与筛选'));
      await tester.enterText(find.byKey(const ValueKey('library-search-field')), '产品');
      await settle(tester);
      expect(find.text('产品手册.pdf'), findsOneWidget);
      expect(find.text('政策页.html'), findsNothing);
      await tapMobile(tester, find.byTooltip('搜索与筛选'));
      await _tapVisible(tester, find.text('来自任务'));
      await tapMobile(tester, find.text('政策页.html'));
      expect(find.textContaining('个人信息保护政策'), findsWidgets);
      expect(server.viewed, contains('task-html'));
      await tapMobile(tester, find.byKey(const ValueKey('library-detail-back')));
      await tapMobile(tester, find.byTooltip('政策页.html 的更多操作'));
      await tapMobile(tester, find.text('固定资料'));
      await _tapVisible(tester, find.text('已固定'));
      expect(find.text('政策页.html'), findsOneWidget);
      await _tapVisible(tester, find.text('团队资料'));
      await tapMobile(tester, find.text('测试知识集'));
      expect(find.text('引用整集'), findsOneWidget);
      await tapMobile(tester, find.text('引用整集'));
      expect(find.byKey(const ValueKey('ref-pengbao_set:s2')), findsOneWidget);
      await switchTab(tester, 'Bots');
      expect(find.byKey(const ValueKey('ref-pengbao_set:s2')), findsNothing);
      await switchTab(tester, '会话');
      expect(find.byKey(const ValueKey('ref-pengbao_set:s2')), findsOneWidget);
      await switchTab(tester, '发现');
      await tapMobile(tester, find.byTooltip('从资料库添加到会话'));
      await tapMobile(tester, find.text('政策页.html').last);
      await tapMobile(tester, find.text('趋势图.png').last);
      expect(find.text('已选 2 项'), findsOneWidget);
      await tapMobile(tester, find.text('添加到会话'));
      expect(server.checks.single['files'], hasLength(2));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('HTML library documents use sanitized WebView and safe text fallback', (tester) async {
    final (_, _) = await connect();
    final web = _RecordingWebPlatform();
    WebViewPlatform.instance = web;
    debugDshAppWebView = true;
    try {
      final item = LibraryItem.fromJson({
        'id': 'web-html',
        'resource_type': 'document',
        'title': '会员活动网页',
        'artifact_kind': '',
        'filename': '',
        'metadata': const {
          'source': 'web_artifact',
          'preview_kind': 'html',
          'mime_type': 'text/html',
          'filename': '会员活动网页',
        },
        'updated_at': '2026-12-30T00:00:00Z',
      });
      final source =
          '<!doctype html><html><head><style>.hero{color:red}</style></head><body><h1>会员专享礼遇</h1><script>alert(1)</script></body></html>';
      final widget = await tester.runAsync(
        () => readLibraryFile(
          item,
          LibraryRaw(contentType: 'application/octet-stream; charset=binary', bytes: utf8.encode(source)),
        ),
      );
      expect(widget, isA<WebViewWidget>());
      final controller = web.controllers.last as _RecordingWebController;
      final html = controller.html.single;
      expect(html, contains('Content-Security-Policy'));
      expect(html, contains('会员专享礼遇'));
      expect(html, isNot(contains('<script')));
      expect(html, isNot(contains('alert(1)')));

      // Unlabelled HTML from a legacy document row still routes to the HTML reader.
      final legacy = LibraryItem.fromJson({
        'id': 'web-legacy',
        'resource_type': 'document',
        'title': '网页',
        'updated_at': '2026-12-30T00:00:00Z',
      });
      final legacyWidget = await tester.runAsync(
        () => readLibraryFile(
          legacy,
          LibraryRaw(contentType: 'text/plain; charset=utf-8', bytes: utf8.encode(source)),
        ),
      );
      expect(legacyWidget, isA<WebViewWidget>());

      // Without a WebView the fallback shows rendered text, never HTML source.
      debugDshAppWebView = false;
      final fallback = await tester.runAsync(
        () => readLibraryFile(
          item,
          LibraryRaw(contentType: 'text/html; charset=utf-8', bytes: utf8.encode(source)),
        ),
      );
      expect(fallback, isNotNull);
      expect(fallback, isNot(isA<WebViewWidget>()));
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: fallback)));
      expect(find.text('会员专享礼遇'), findsOneWidget);
      expect(find.textContaining('<h1>'), findsNothing);
      expect(find.textContaining('alert(1)'), findsNothing);
    } finally {
      debugDshAppWebView = false;
    }
  });
}
