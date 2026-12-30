// Optional live check against the loopback isolated Pengbao V3 platform
// (`deploy/scripts/v3_local_isolated.sh start` in pengbao-data). Set
// PENGBAO_V3_LOCAL_SESSIONS to the 0600 sessions JSON path to run it; without
// that env var the suite is skipped and never touches the network. The file
// holds synthetic local cookies only and nothing from it is printed.

import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/pengbao/pengbao_chat_cache.dart';
import 'package:dsh_app/pengbao/pengbao_service.dart';
import 'package:dsh_app/secrets/secure_storage.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

Map<String, String>? _session(Map<String, dynamic> sessions, String role) {
  final raw = sessions[role];
  if (raw is! Map || raw['cookie'] is! String || raw['user_id'] is! String) return null;
  return {
    'cookie': raw['cookie'] as String,
    'user_id': raw['user_id'] as String,
    'pengbao_user_id': '${raw['pengbao_user_id'] ?? ''}',
  };
}

class _LocalV3Client extends http.BaseClient {
  _LocalV3Client(this.accountId, this.cookie);
  final String accountId;
  final String? cookie;
  final http.Client _inner = http.Client();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final body = await request.finalize().toBytes();
    if (request.url.host == 'pengbao.ecombus.net') return _site(request, body);
    if (request.url.host != 'data.ecombus.net') {
      throw StateError('Unexpected host in local isolation test');
    }
    final uri = Uri(
      scheme: 'http',
      host: '127.0.0.1',
      port: 18080,
      path: request.url.path,
      query: request.url.hasQuery ? request.url.query : null,
    );
    final out = http.Request(request.method, uri)
      ..followRedirects = request.followRedirects
      ..headers.addAll(request.headers)
      ..bodyBytes = body;
    final auth = request.headers['authorization'] ?? request.headers['Authorization'];
    if (auth == null || auth == 'Bearer local-access') {
      out.headers.remove('authorization');
      out.headers.remove('Authorization');
      if (cookie != null) out.headers['cookie'] = cookie!;
    }
    return _inner.send(out);
  }

  Future<http.StreamedResponse> _site(http.BaseRequest request, List<int> body) async {
    Object? data;
    var status = 200;
    switch (request.url.path) {
      case '/api/v1/auths/sessions/refresh':
      case '/api/v1/auths/sessions':
        data = {'token': 'local-access', 'refresh_token': 'renew'};
      case '/api/v1/auths/':
        data = {'id': accountId, 'role': 'user'};
      case '/api/v1/auths/signout':
        data = true;
      case '/api/v1/chats/list':
        data = <Object?>[];
      case '/api/v1/desktop/devices':
        data = {'devices': <Object?>[]};
      default:
        status = 404;
        data = {
          'detail': 'not implemented in local test',
        };
    }
    final bytes = utf8.encode(jsonEncode(data));
    return http.StreamedResponse(
      Stream.value(bytes),
      status,
      headers: {'content-type': 'application/json'},
      request: request,
    );
  }

  @override
  void close() => _inner.close();
}

Future<(PengbaoService, PengbaoCloud)> _connect(String accountId, String? cookie) async {
  FlutterSecureStorage.setMockInitialValues({});
  final storage = const AppSecureStorage.forPlatform('android');
  await storage.write(key: 'pengbao.refresh', value: 'renew');
  final service = PengbaoService(client: _LocalV3Client(accountId, cookie), storage: storage);
  await service.restore();
  return (service, await service.cloud());
}

Uri _shareUri(String url) {
  final path = Uri.parse(url).pathSegments;
  return Uri(scheme: 'pengbao', host: 's', path: '/${path.last}');
}

Future<PendingLibraryPublicState> _linkState(PengbaoService service, Uri uri) async {
  try {
    await service.receiveLibraryLink(uri);
    return PendingLibraryPublicState.ok;
  } on PengbaoFailure catch (error) {
    return PendingLibraryPublicState(error.statusCode ?? 0, error.code);
  }
}

class PendingLibraryPublicState {
  const PendingLibraryPublicState(this.status, [this.code]);
  static const ok = PendingLibraryPublicState(200);
  final int status;
  final String? code;
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final sessionsPath = Platform.environment['PENGBAO_V3_LOCAL_SESSIONS'];
  final skipReason = sessionsPath == null ? 'PENGBAO_V3_LOCAL_SESSIONS not set' : null;
  Map<String, dynamic>? sessions;
  Directory? cacheDir;
  final services = <PengbaoService>[];
  HttpOverrides? previousOverrides;

  setUpAll(() async {
    if (sessionsPath == null) return;
    previousOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    sessions = Map<String, dynamic>.from(jsonDecode(File(sessionsPath).readAsStringSync()) as Map);
    cacheDir = Directory.systemTemp.createTempSync('pengbao-v3-local-');
    await PengbaoChatCache.openForTest(directory: cacheDir!.path);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('dsh/diagnostics'),
      (_) async => {
        'device': {'platform': 'android', 'model': 'LocalV3'},
        'app': {'versionName': '2.3.3'},
      },
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('dsh/app'),
      (call) async => call.method == 'getTimeZoneId' ? 'Asia/Shanghai' : null,
    );
  });

  tearDownAll(() async {
    for (final service in services) {
      service.close();
    }
    PengbaoChatCache.closeInstance();
    if (previousOverrides != null) HttpOverrides.global = previousOverrides;
    if (cacheDir?.existsSync() ?? false) cacheDir!.deleteSync(recursive: true);
  });

  tearDown(() {
    while (services.isNotEmpty) {
      services.removeLast().close();
    }
  });

  Future<(PengbaoService, PengbaoCloud)> connect(String role) async {
    final session = _session(sessions!, role)!;
    final result = await _connect(session['user_id']!, session['cookie']);
    services.add(result.$1);
    return result;
  }

  test(
    'mobile service contract against the isolated V3 platform',
    () async {
      final (ownerService, owner) = await connect('owner');
      final (colleagueService, colleague) = await connect('colleague');
      final (outsiderService, _) = await connect('outsider');
      final (_, ownerSecondDevice) = await connect('owner');
      // Anonymous service: drop its site credential so only share credentials
      // are presented to the platform.
      final anonymous = PengbaoService(client: _LocalV3Client('anonymous', null));
      services.add(anonymous);

      // Phone task artifacts stay local until the user confirms one upload.
      final html = '<html><body><h1>手机归档联调</h1><p>只属于合成账号</p></body></html>';
      expect(
        await owner.enqueueTaskArtifacts(
          taskId: 'local-v3-task',
          taskTitle: '手机任务联调',
          artifacts: [
            TaskArtifactInput(
              name: '联调页面.html',
              mediaType: 'text/html',
              bytes: utf8.encode(html),
            ),
          ],
        ),
        1,
      );
      final local = owner.localItems().single;
      expect(local.local, isTrue);
      final uploadedId = await owner.uploadArtifact(local.artifactId!);
      expect(uploadedId, isNotEmpty);
      expect(owner.localArtifact(local.artifactId!).remoteItemId, uploadedId);

      final mine = await owner.fetchLibrary(section: LibrarySection.mine);
      final uploaded = mine.firstWhere((item) => item.key == uploadedId);
      expect(uploaded.title, '联调页面.html');
      expect(uploaded.web, isFalse);
      final detail = await owner.libraryDetail(uploaded.key);
      expect(detail.title, '联调页面.html');
      final raw = await owner.original(detail);
      expect(utf8.decode(raw.bytes, allowMalformed: true), contains('手机归档联调'));

      // Private upload is absent for another account.
      final colleagueMine = await colleague.fetchLibrary(section: LibrarySection.mine);
      expect(colleagueMine.where((item) => item.key == uploaded.key), isEmpty);

      // Pins and recent views are account-wide and returned on another device.
      await owner.pinLibraryItem(uploaded);
      final pinned = await ownerSecondDevice.fetchLibrary(section: LibrarySection.pinned);
      expect(pinned.map((item) => item.key), contains(uploaded.key));
      await ownerSecondDevice.pinLibraryItem(pinned.firstWhere((i) => i.key == uploaded.key));
      expect(
        (await owner.fetchLibrary(section: LibrarySection.pinned)).where((i) => i.key == uploaded.key),
        isEmpty,
      );
      await owner.markViewed(uploaded);
      final recent = await ownerSecondDevice.fetchLibrary(section: LibrarySection.recent);
      expect(recent.map((item) => item.key), contains(uploaded.key));

      // Public link: anonymous access and raw, then per-link revoke leaves a
      // second link on the same resource intact.
      final publicA = await owner.saveLink({
        'resource_type': uploaded.resourceType,
        'resource_id': libraryShareResourceId(uploaded),
        'visibility': 'public',
        'scope_type': 'public',
        'role': 'view',
        'allow_download': true,
      });
      final publicB = await owner.saveLink({
        'resource_type': uploaded.resourceType,
        'resource_id': libraryShareResourceId(uploaded),
        'visibility': 'public',
        'scope_type': 'public',
        'role': 'view',
        'allow_download': false,
      });
      final urlA = _shareUri(publicA['url'] as String);
      final urlB = _shareUri(publicB['url'] as String);
      final grantA = await anonymous.receiveLibraryLink(urlA);
      expect(utf8.decode((await anonymous.sharedRaw(grantA)).bytes, allowMalformed: true), contains('手机归档联调'));
      final grantB = await anonymous.receiveLibraryLink(urlB);
      expect(utf8.decode((await anonymous.sharedRaw(grantB)).bytes, allowMalformed: true), contains('手机归档联调'));
      // A confirmed version update keeps the active share URL and serves the new original.
      await owner.uploadArtifact(
        local.artifactId!,
        replacement: utf8.encode('<html><body><h1>手机归档联调新版</h1></body></html>'),
      );
      expect(
        utf8.decode((await anonymous.sharedRaw(grantA)).bytes, allowMalformed: true),
        contains('手机归档联调新版'),
      );
      expect((await _linkState(anonymous, urlA)).status, 200);
      await expectLater(
        anonymous.sharedRaw(grantB, download: true),
        throwsA(isA<PengbaoFailure>()),
      );
      expect((await owner.revokeLinkResult(publicA['link_id'] as String))['revoked'], isTrue);
      expect((await _linkState(anonymous, urlA)).status, 410);
      expect((await _linkState(anonymous, urlB)).status, 200);
      await owner.revokeLink(publicB['link_id'] as String);
      expect((await _linkState(anonymous, urlB)).status, 410);

      // Internal link: anonymous 401, outsider 403, colleague 200, and revoking
      // removes the colleague's recent entry when no independent ACL remains.
      final internal = await owner.saveLink({
        'resource_type': uploaded.resourceType,
        'resource_id': libraryShareResourceId(uploaded),
        'visibility': 'internal',
        'scope_type': 'selected',
        'principals': [
          {'type': 'user', 'id': _session(sessions!, 'colleague')!['user_id']},
        ],
        'role': 'view',
        'allow_download': true,
      });
      final internalUrl = _shareUri(internal['url'] as String);
      expect((await _linkState(anonymous, internalUrl)).status, 401);
      expect((await _linkState(outsiderService, internalUrl)).status, 403);
      final colleagueGrant = await colleagueService.receiveLibraryLink(internalUrl);
      expect(utf8.decode((await colleagueService.sharedRaw(colleagueGrant)).bytes, allowMalformed: true), contains('手机归档联调'));
      expect(
        (await colleague.fetchLibrary(section: LibrarySection.recent)).map((i) => i.key),
        contains(uploaded.key),
      );
      expect(await colleague.outgoingLinks(), isEmpty);
      await owner.revokeLink(internal['link_id'] as String);
      expect((await _linkState(colleagueService, internalUrl)).status, 410);
      expect(
        (await colleague.fetchLibrary(section: LibrarySection.recent)).where((i) => i.key == uploaded.key),
        isEmpty,
      );

      // Password-protected public link.
      final guarded = await owner.saveLink({
        'resource_type': uploaded.resourceType,
        'resource_id': libraryShareResourceId(uploaded),
        'visibility': 'public',
        'scope_type': 'public',
        'role': 'view',
        'allow_download': true,
        'password': 'local-pass-1',
      });
      final guardedUrl = _shareUri(guarded['url'] as String);
      expect((await _linkState(anonymous, guardedUrl)).code, 'password_required');
      expect((await _linkState(anonymous, guardedUrl)).status, 401);
      final guardedGrant = await anonymous.receiveLibraryLink(guardedUrl, password: 'local-pass-1');
      expect(guardedGrant.item.title, '联调页面.html');
      await owner.revokeLink(guarded['link_id'] as String);

      // Knowledge set visibility and set-level internal share.
      await owner.saveSet({'name': '联调知识集', 'visibility': 'private', 'principals': <CloudJson>[]});
      final sets = (await owner.fetchLibrary(section: LibrarySection.team)).where((i) => i.isSet).toList();
      final set = sets.firstWhere((i) => i.title == '联调知识集');
      await owner.libraryRequest(
        'POST',
        '/api/v1/library/sets/${set.setId}/references',
        body: {
          'item_ids': [uploaded.key],
        },
      );
      expect(
        (await owner.setDocuments(set.setId)).map((d) => d.title),
        contains('联调页面.html'),
      );
      await ownerService.platformUpload(
        '/api/v1/knowledge/spaces/${set.setId}/upload',
        filename: 'set-doc.html',
        bytes: utf8.encode('<h1>集合正文</h1>'),
        contentType: 'text/html',
        fields: {'title': 'set-doc.html', 'resource_type': 'webpage'},
      );
      final setLink = await owner.saveLink({
        'resource_type': 'knowledge_set',
        'resource_id': set.setId,
        'visibility': 'internal',
        'scope_type': 'selected',
        'principals': [
          {'type': 'user', 'id': _session(sessions!, 'owner')!['user_id']},
        ],
        'role': 'view',
        'allow_download': true,
      });
      final setGrant = await ownerService.receiveLibraryLink(_shareUri(setLink['url'] as String));
      expect(setGrant.item.isSet, isTrue);
      final setDocs = await ownerService.sharedSetItems(setGrant);
      expect(setDocs.map((d) => d.title), containsAll(['联调页面.html', 'set-doc.html']));
      final setRaw = await ownerService.sharedSetItemRaw(setGrant, setDocs.firstWhere((d) => d.title == 'set-doc.html').key);
      expect(utf8.decode(setRaw.bytes, allowMalformed: true), contains('集合正文'));
      final refRaw = await ownerService.sharedSetItemRaw(setGrant, setDocs.firstWhere((d) => d.title == '联调页面.html').key);
      expect(utf8.decode(refRaw.bytes, allowMalformed: true), contains('手机归档联调新版'));
      expect((await _linkState(outsiderService, _shareUri(setLink['url'] as String))).status, 403);
      await owner.revokeLink(setLink['link_id'] as String);

      // References validate real IDs without returning content.
      final refs = [
        LibraryReference.of(owner.account, uploaded),
        LibraryReference.of(owner.account, set),
      ];
      final files = await owner.prepareLibrary(refs);
      expect(files.map((f) => f['type']), containsAll(['pengbao_item', 'pengbao_set']));
      expect(files.every((f) => !f.containsKey('content')), isTrue);
    },
    skip: skipReason,
  );
}
