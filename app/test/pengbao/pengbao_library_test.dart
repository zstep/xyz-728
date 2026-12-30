import 'dart:async';
import 'dart:convert';
import 'dart:io' show Directory;

import 'package:dsh_app/pengbao/pengbao_chat_cache.dart';
import 'package:dsh_app/pengbao/pengbao_service.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:dsh_app/secrets/secure_storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'mobile_harness.dart';

http.Response _json(Object data, [int status = 200]) => http.Response.bytes(utf8.encode(jsonEncode(data)), status);

final _png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=');
final _png2 = Uint8List.fromList([..._png, 1]);

({Map<String, String> fields, String filename, String contentType, List<int> fileBytes}) _parseMultipart(http.Request req) {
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
        contentType = RegExp(r'content-type:\s*([^\r\n]+)', caseSensitive: false).firstMatch(head)?.group(1)?.trim() ?? '';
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
  int artifactPatchStatus = 200;
  int shareCreates = 0;
  int ingestAttempts = 0;
  int patchAttempts = 0;
  int itemCreates = 0;
  final ingests = <({Map<String, String> fields, String filename, String contentType, List<int> fileBytes})>[];
  final sharingPatches = <({String artifactId, CloudJson body})>[];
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
      metadata: const {'filename': '趋势图.png', 'content_type': 'image/png', 'mime_type': 'image/png', 'storage_location': 'cloud'},
      updated: '2026-12-30T04:30:00Z',
    ),
    item(
      id: 'doc-pdf',
      title: '产品手册.pdf',
      metadata: const {'filename': '产品手册.pdf', 'content_type': 'application/pdf', 'mime_type': 'application/pdf', 'storage_location': 'cloud'},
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
    expect(req.headers['authorization'], 'Bearer access');
    switch (path) {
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
          if (artifactPostStatus >= 300) return _json({'detail': 'task artifact endpoint unavailable'}, artifactPostStatus);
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
    if (path.startsWith('/api/v1/knowledge/task-artifacts/') && req.method == 'PATCH') {
      patchAttempts++;
      final artifactId = path.substring('/api/v1/knowledge/task-artifacts/'.length);
      final body = req.body.isEmpty ? <String, dynamic>{} : Map<String, dynamic>.from(jsonDecode(req.body) as Map);
      sharingPatches.add((artifactId: artifactId, body: body));
      if (artifactPatchStatus >= 300) return _json({'detail': 'sharing endpoint unavailable'}, artifactPatchStatus);
      final itemId = body['item_id'];
      for (final row in extraItems) {
        final meta = row['metadata'] is Map ? Map<String, dynamic>.from(row['metadata'] as Map) : <String, dynamic>{};
        if (row['id'] == itemId || meta['artifact_id'] == artifactId) {
          meta['visibility'] = body['visibility'];
          meta['shares'] = body['shares'];
          row['metadata'] = meta;
        }
      }
      for (final row in baseItems) {
        final meta = row['metadata'] is Map ? Map<String, dynamic>.from(row['metadata'] as Map) : <String, dynamic>{};
        if (meta['artifact_id'] == artifactId) {
          meta['visibility'] = body['visibility'];
          meta['shares'] = body['shares'];
          row['metadata'] = meta;
        }
      }
      return _json({'item_id': itemId, 'space_id': 's1', 'viewer_url': 'https://data.ecombus.net/knowledge?item=$itemId'});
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

  test('platform library maps fields, hides models, filters sections and caches per account', () async {
    final (_, cloud) = await connect();
    final items = await cloud.fetchLibrary();
    final titles = items.map((item) => item.title).toList();
    expect(titles, containsAll(['政策页.html', '产品手册.pdf', '趋势图.png', '团队网页', '受限资料']));
    expect(titles, isNot(contains('销售语义模型')));
    expect(titles, isNot(contains('语音模型')));

    final task = items.firstWhere((item) => item.id == 'task-html');
    expect(task.taskId, 'task-samsung');
    expect(task.taskTitle, '将三星企业微信个人信息保护政策word转为html');
    expect(libraryTypeKey(task), 'webpage');
    expect(librarySourceLabel(task), '产物');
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
    expect(
      filterLibraryItems(items, section: LibrarySection.mine).map((item) => item.id).toSet(),
      {'task-html', 'image-1', 'doc-pdf', 'restricted'},
    );
    expect(filterLibraryItems(items, section: LibrarySection.team).map((item) => item.id), ['team-web']);
    expect(filterLibraryItems(items, section: LibrarySection.recent, query: '三星').map((item) => item.id), ['task-html']);
    expect(filterLibraryItems(items, section: LibrarySection.recent, query: '产物').map((item) => item.id), ['task-html']);
    expect(filterLibraryItems(items, section: LibrarySection.recent, type: 'image').map((item) => item.id), ['image-1']);

    final groups = groupLibraryTasks(items);
    expect(groups.single.title, '将三星企业微信个人信息保护政策word转为html');
    expect(groups.single.items.single.id, 'task-html');

    expect(cloud.cachedLibrary()?.map((item) => item.id), containsAll(['task-html', 'doc-pdf', 'team-web']));
    expect(cloud.cachedSpaces()?.map((space) => space.kind).toList(), ['personal', 'team']);

    final detail = await cloud.libraryDetail('task-html');
    expect(detail.content, contains('个人信息保护政策'));
    expect(cloud.cachedLibraryDetail('task-html')?.title, '政策页.html');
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

    // Cached rows survive for the same account, and an account switch drops them.
    server.account = 'two';
    final next = await service.cloud();
    expect(next.account, 'two');
    expect(next.cachedLibrary(), isNull);
    expect(PengbaoChatCache.instance!.library('one'), isNull);
  });

  test('task artifacts extract, queue, sync with the platform contract, retry and share', () async {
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
    expect(localRows.every((item) => librarySourceLabel(item) == '产物'), isTrue);
    expect(localRows.every((item) => libraryStorageLabel(item) == '手机端'), isTrue);
    expect(localRows.every((item) => item.localStatus == TaskArtifactStatus.pending), isTrue);
    expect(localRows.every((item) => item.visibility == 'private'), isTrue);

    // The contract endpoint is not live yet: rows stay queued, never lost.
    server.artifactPostStatus = 404;
    final unavailable = await cloud.syncTaskArtifacts();
    expect(unavailable.synced, 0);
    expect(unavailable.failed, 0);
    expect(unavailable.pending, 3);
    expect(cloud.taskArtifacts().every((artifact) => artifact.status == TaskArtifactStatus.pending), isTrue);
    expect(cloud.taskArtifacts().every((artifact) => artifact.error?.contains('尚未上线') ?? false), isTrue);

    server.artifactPostStatus = 503;
    final failed = await cloud.syncTaskArtifacts();
    expect(failed.synced, 0);
    expect(failed.failed, 3);
    expect(failed.pending, 0);
    expect(cloud.taskArtifacts().every((artifact) => artifact.status == TaskArtifactStatus.failed), isTrue);

    // Sharing saved while unsynced replays with the ingest fields.
    final reportArtifact = cloud.taskArtifacts().firstWhere((artifact) => artifact.name == '报告.html');
    final shared = await cloud.updateTaskArtifactSharing(
      reportArtifact.id,
      visibility: 'shared',
      shares: const [
        {'share_type': 'user', 'target_id': 'colleague', 'label': '同事'},
      ],
    );
    expect(shared?.visibility, 'shared');
    expect(shared?.shares, hasLength(1));
    expect(shared?.sharingDirty, isTrue);
    expect(shared?.status, TaskArtifactStatus.failed);

    server.artifactPostStatus = 201;
    final synced = await cloud.syncTaskArtifacts();
    expect(synced.synced, 3);
    expect(synced.failed, 0);
    expect(synced.pending, 0);
    expect(cloud.taskArtifacts().every((artifact) => artifact.status == TaskArtifactStatus.synced), isTrue);
    expect(cloud.taskArtifacts().every((artifact) => artifact.remoteItemId != null), isTrue);
    expect(cloud.taskArtifacts().every((artifact) => !artifact.sharingDirty), isTrue);
    expect(server.ingests, hasLength(3));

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
    expect(fields['visibility'], 'shared');
    expect(jsonDecode(fields['shares']!), [
      {'share_type': 'user', 'target_id': 'colleague', 'label': '同事'},
    ]);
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
    expect(metadata['visibility'], 'shared');
    expect(metadata['storage_location'], 'cloud');
    expect(metadata['client'], 'mobile');

    final imageIngest = server.ingests.firstWhere((entry) => entry.fields['filename'] == '生成图.png');
    expect(imageIngest.fields['resource_type'], 'image');
    expect(imageIngest.fields['artifact_kind'], 'image');
    expect(imageIngest.fields['mime_type'], 'image/png');
    expect(imageIngest.fileBytes, _png);
    expect(imageIngest.fields['size'], '${_png.length}');
    expect(imageIngest.fields['sha256'], crypto.sha256.convert(_png).toString());

    // Sharing a synced artifact PATCHes by artifact_id and clears dirty.
    final syncedReport = cloud.taskArtifacts().firstWhere((artifact) => artifact.name == '报告.html');
    final patched = await cloud.updateTaskArtifactSharing(
      syncedReport.id,
      visibility: 'shared',
      shares: const [
        {'share_type': 'team', 'target_id': 'sales-team', 'label': '销售团队'},
      ],
    );
    expect(patched?.sharingDirty, isFalse);
    expect(server.sharingPatches, hasLength(1));
    expect(server.sharingPatches.single.artifactId, syncedReport.id);
    expect(server.sharingPatches.single.body['visibility'], 'shared');
    expect(server.sharingPatches.single.body['item_id'], syncedReport.remoteItemId);
    expect(server.sharingPatches.single.body['shares'], [
      {'share_type': 'team', 'target_id': 'sales-team', 'label': '销售团队'},
    ]);

    // Unavailable PATCH stays dirty and replays on the next sync.
    server.artifactPatchStatus = 404;
    final dirty = await cloud.updateTaskArtifactSharing(syncedReport.id, visibility: 'public', shares: const []);
    expect(dirty?.sharingDirty, isTrue);
    expect(dirty?.error, contains('尚未上线'));
    server.artifactPatchStatus = 200;
    final replayed = await cloud.syncTaskArtifacts();
    expect(replayed.synced, 0);
    expect(cloud.taskArtifacts().firstWhere((artifact) => artifact.id == syncedReport.id).sharingDirty, isFalse);
    expect(server.sharingPatches.last.body['visibility'], 'public');

    // Remote-only artifact (e.g. from Desktop) updates sharing by id.
    expect(
      await cloud.updateTaskArtifactSharing(
        'ta_11111111111111111111111111111111',
        visibility: 'shared',
        shares: const [
          {'share_type': 'link', 'label': ''},
        ],
        itemId: 'item-remote',
      ),
      isNull,
    );
    expect(server.sharingPatches.last.artifactId, 'ta_11111111111111111111111111111111');
    expect(server.sharingPatches.last.body['item_id'], 'item-remote');

    // Synced items merge back into the library under the same task.
    final merged = await cloud.fetchLibrary();
    final syncedRows = merged.where((item) => item.taskId == 'task-1' && !item.local).toList();
    expect(syncedRows, hasLength(3));
    expect(syncedRows.every((item) => librarySourceLabel(item) == '产物'), isTrue);
    expect(syncedRows.every((item) => libraryStorageLabel(item) == '云端'), isTrue);
    expect(groupLibraryTasks(syncedRows).single.title, '整理季度报告');

    final again = await cloud.syncTaskArtifacts();
    expect(again.synced, 0);
    expect(again.pending, 0);
    expect(again.failed, 0);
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

  test('desktop bot task records with inline deliverables queue as desktop artifacts', () async {
    final (_, cloud) = await connect();
    final groups = taskArtifactsFromHostState({
      'bots': [
        {
          'id': 'b1',
          'tasks': [
            {
              'id': 't1',
              'title': '整理周报',
              'artifacts': [
                {'name': '周报.html', 'content': '<h1>周报</h1>', 'content_type': 'text/html'},
                {'name': '截图.png', 'data': base64Encode(_png), 'content_type': 'image/png'},
              ],
            },
          ],
        },
      ],
    });
    expect(groups, hasLength(1));
    expect(groups.single.taskTitle, '整理周报');
    expect(groups.single.artifacts, hasLength(2));
    expect(await cloud.enqueueTaskArtifacts(taskId: 't1', taskTitle: '整理周报', artifacts: groups.single.artifacts), 2);
    final rows = (await cloud.fetchLibrary()).where((item) => item.taskId == 't1' && item.local).toList();
    expect(rows, hasLength(2));
    expect(rows.every((item) => libraryStorageLabel(item) == '这台电脑'), isTrue);
    final synced = await cloud.syncTaskArtifacts();
    expect(synced.synced, 2);
    expect(server.ingests, hasLength(2));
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

  testWidgets('library page shows cache first, refreshes, groups task artifacts, filters, previews and shares', (tester) async {
    server.gate = Completer<void>();
    late PengbaoChatCache cache;
    await pumpMobile(
      tester,
      () {
        service = server.service(storage);
        return service;
      }(),
      seedCache: (c) async {
        cache = c;
        c.saveLibrary('one', {
          'items': [_cachedItem('cached', '缓存知识库')],
        });
      },
    );
    expect(cache.library('one'), isNotNull);

    await switchTab(tester, '发现');
    expect(find.text('资料库'), findsOneWidget);
    expect(find.text('缓存知识库'), findsOneWidget);
    for (final label in ['最近', '来自任务', '我的资料', '团队资料', '连接更多']) {
      expect(find.text(label), findsOneWidget);
    }

    server.gate!.complete();
    server.gate = null;
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await settle(tester);
    expect(find.text('缓存知识库'), findsNothing);
    expect(find.text('政策页.html'), findsOneWidget);
    expect(find.text('产品手册.pdf'), findsOneWidget);
    expect(find.text('将三星企业微信个人信息保护政策word转为html'), findsOneWidget);
    expect(find.textContaining('来源：产物'), findsOneWidget);
    expect(find.textContaining('存储位置：云端'), findsWidgets);
    expect(find.textContaining('更新时间：'), findsWidgets);
    expect(find.text('销售语义模型'), findsNothing);
    expect(find.text('语音模型'), findsNothing);

    // Search.
    final searchField = find.byKey(const ValueKey('library-search-field'));
    await tester.enterText(searchField, '产品手册');
    await settle(tester);
    expect(find.text('产品手册.pdf'), findsOneWidget);
    expect(find.text('政策页.html'), findsNothing);
    await tester.enterText(searchField, '');
    await settle(tester);

    // Type filter.
    await tapMobile(tester, find.byKey(const ValueKey('library-type-filter')));
    expect(find.text('资料类型'), findsOneWidget);
    expect(find.byKey(const ValueKey('library-type-option-all')), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('library-type-option-image')));
    expect(find.text('趋势图.png'), findsOneWidget);
    expect(find.text('产品手册.pdf'), findsNothing);
    await tapMobile(tester, find.byKey(const ValueKey('library-type-filter')));
    await tapMobile(tester, find.byKey(const ValueKey('library-type-option-all')));
    expect(find.text('产品手册.pdf'), findsOneWidget);

    // Sections.
    await _tapVisible(tester, find.byKey(const ValueKey('library-tab-tasks')));
    expect(find.text('政策页.html'), findsOneWidget);
    expect(find.text('产品手册.pdf'), findsNothing);
    await _tapVisible(tester, find.byKey(const ValueKey('library-tab-mine')));
    expect(find.text('产品手册.pdf'), findsOneWidget);
    expect(find.text('团队网页'), findsNothing);
    await _tapVisible(tester, find.byKey(const ValueKey('library-tab-team')));
    expect(find.text('团队网页'), findsOneWidget);
    expect(find.text('产品手册.pdf'), findsNothing);
    await _tapVisible(tester, find.byKey(const ValueKey('library-tab-connect')));
    expect(find.text('连接更多资料源'), findsOneWidget);
    expect(find.text('腾讯文档'), findsOneWidget);
    expect(find.text('飞书文档'), findsOneWidget);
    expect(find.text('企业网盘'), findsOneWidget);
    await _tapVisible(tester, find.byKey(const ValueKey('library-tab-recent')));

    // HTML task artifact preview.
    await _tapVisible(tester, find.byKey(const ValueKey('library-item-task-html')));
    expect(find.byKey(const ValueKey('library-detail-back')), findsOneWidget);
    expect(find.textContaining('个人信息保护政策'), findsWidgets);
    await tapMobile(tester, find.byKey(const ValueKey('library-share')));
    expect(find.text('授权与可见范围'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('library-share-target')), 'user-2');
    await tapMobile(tester, find.byKey(const ValueKey('library-share-create')));
    expect(server.patchAttempts, 1);
    expect(server.sharingPatches.single.artifactId, 'ta_0123456789abcdef0123456789abcdef');
    expect(server.sharingPatches.single.body['visibility'], 'shared');
    expect(find.byKey(const ValueKey('library-share-row-0')), findsOneWidget);
    await tester.tapAt(const Offset(200, 80));
    await settle(tester);
    await tapMobile(tester, find.byKey(const ValueKey('library-detail-back')));
    await settle(tester);

    // PDF preview page with external viewer action.
    await _tapVisible(tester, find.byKey(const ValueKey('library-item-doc-pdf')));
    expect(find.byKey(const ValueKey('library-preview-pdf')), findsOneWidget);
    expect(find.byKey(const ValueKey('library-open-external')), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('library-detail-back')));
    await settle(tester);

    // Denied detail shows a permission state.
    await _tapVisible(tester, find.byKey(const ValueKey('library-item-restricted')));
    expect(find.byKey(const ValueKey('library-preview-error')), findsOneWidget);
    expect(find.text('没有权限访问这条资料'), findsOneWidget);
    await tapMobile(tester, find.byKey(const ValueKey('library-detail-back')));
    await settle(tester);
  });

  testWidgets('a failed library refresh keeps the cached list with a notice and permission state is clear', (tester) async {
    server.failLibrary = true;
    await pumpMobile(
      tester,
      () {
        service = server.service(storage);
        return service;
      }(),
      seedCache: (c) async {
        c.saveLibrary('one', {
          'items': [_cachedItem('cached', '缓存知识库')],
        });
      },
    );
    await switchTab(tester, '发现');
    expect(find.text('缓存知识库'), findsOneWidget);
    expect(find.text('刷新失败，已显示缓存内容'), findsOneWidget);
  });

  testWidgets('a failed queued task artifact appears in 来自任务 with retry in its preview', (tester) async {
    server.artifactPostStatus = 503;
    await pumpMobile(
      tester,
      () {
        service = server.service(storage);
        return service;
      }(),
      seedCache: (c) async {
        c.saveLibraryQueue('one', {
          'items': [
            {
              'id': 'ta_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
              'task_id': 'task-1',
              'task_title': '生成政策网页',
              'name': '待同步报告.html',
              'media_type': 'text/html',
              'content': '<h1>政策</h1>',
              'updated_at': '2026-12-30T05:00:00Z',
              'status': 'failed',
              'error': '知识库服务暂时不可用，请稍后重试',
              'attempts': 1,
              'storage': 'mobile',
              'visibility': 'private',
              'shares': <CloudJson>[],
              'sharing_dirty': false,
              'created_at': '2026-12-30T05:00:00Z',
            },
          ],
        });
      },
    );
    await switchTab(tester, '发现');
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await settle(tester);
    await _tapVisible(tester, find.byKey(const ValueKey('library-tab-tasks')));
    expect(find.text('生成政策网页'), findsOneWidget);
    expect(find.text('待同步报告.html'), findsOneWidget);
    expect(find.textContaining('同步失败'), findsWidgets);
    await _tapVisible(tester, find.byKey(const ValueKey('library-item-local:ta_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa')));
    expect(find.byKey(const ValueKey('library-sync-retry')), findsOneWidget);
    expect(find.text('重试同步'), findsOneWidget);
  });
}
