import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/pengbao/pengbao_update.dart';
import 'package:dsh_app/ui/pengbao/pengbao_update_sheet.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:dsh_app/update/installer.dart';
import 'package:dsh_app/update/update_http.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

const _origin = 'https://pengbao.ecombus.net';
const _catalogPath = '/api/mobile/android/downloads';
const _filename = 'pengbao-ai-android-2.3.4.apk';
final _apk = List<int>.generate(4096, (i) => i % 251);
final _digest = sha256.convert(_apk).toString();

Map<String, dynamic> _catalog({
  Object? versionCode = 101,
  Object? sha256,
  Object? size,
  String? downloadUrl,
  String id = 'android-arm64',
  int platformCode = 101,
}) => {
  'version': '2.3.4',
  'versionCode': versionCode,
  'releasedAt': '2026-12-29T00:00:00Z',
  'note': '修复已知问题',
  'available': true,
  'platforms': [
    {
      'id': id,
      'filename': _filename,
      'size': size ?? _apk.length,
      'sha256': sha256 ?? _digest,
      'versionCode': platformCode,
      'downloadUrl': downloadUrl ?? '$_catalogPath/$_filename',
    },
  ],
};

class _FakeHttp implements UpdateHttp {
  _FakeHttp(this.handler);
  final Future<UpdateHttpResponse> Function(Uri url, Map<String, String> headers) handler;
  final calls = <Uri>[];

  @override
  Future<UpdateHttpResponse> get(
    Uri url, {
    Map<String, String> headers = const {},
    Duration timeout = const Duration(seconds: 15),
  }) {
    calls.add(url);
    return handler(url, headers);
  }
}

UpdateHttpResponse _jsonResponse(Object body, [int status = 200]) {
  final bytes = utf8.encode(jsonEncode(body));
  return UpdateHttpResponse(
    status: status,
    headers: const {'content-type': 'application/json'},
    contentLength: bytes.length,
    body: Stream.value(bytes),
  );
}

UpdateHttpResponse _apkResponse(List<int> bytes, {Map<String, String> headers = const {}, int status = 200}) {
  final chunks = <List<int>>[];
  for (var i = 0; i < bytes.length; i += 1024) {
    chunks.add(bytes.sublist(i, i + 1024 > bytes.length ? bytes.length : i + 1024));
  }
  return UpdateHttpResponse(
    status: status,
    headers: headers,
    contentLength: bytes.length,
    body: Stream.fromIterable(chunks),
  );
}

_FakeHttp _catalogHttp({Map<String, dynamic>? catalog, List<int>? apk}) => _FakeHttp((url, headers) async {
  if (url.path == _catalogPath) return _jsonResponse(catalog ?? _catalog());
  if (url.path == '$_catalogPath/$_filename') {
    final bytes = apk ?? _apk;
    final range = headers['range'];
    if (range != null && range.startsWith('bytes=')) {
      final start = int.parse(range.substring('bytes='.length).split('-').first);
      final slice = bytes.sublist(start);
      return _apkResponse(slice, status: 206, headers: {'content-range': 'bytes $start-${bytes.length - 1}/${bytes.length}'});
    }
    return _apkResponse(bytes);
  }
  return _jsonResponse({'detail': 'not found'}, 404);
});

class _FakeInstaller implements UpdateInstaller {
  _FakeInstaller({this.canInstall = true});
  InstalledApp app = const InstalledApp(versionName: '2.3.3', versionCode: 100, abi: 'arm64');
  bool canInstall;
  ApkInspection inspection = const ApkInspection(
    valid: true,
    packageName: 'net.ecombus.pengbao',
    versionName: '2.3.4',
    versionCode: 101,
    samePackage: true,
    signatureMatches: true,
  );
  bool systemOpened = false;
  bool systemResult = true;
  final calls = <String>[];
  final opened = <String>[];

  @override
  Future<InstalledApp> installedApp() async => app;

  @override
  Future<bool> canRequestInstalls() async => canInstall;

  @override
  Future<bool> openInstallPermission() async {
    calls.add('permission');
    return true;
  }

  @override
  Future<ApkInspection> inspect(String path) async {
    calls.add('inspect');
    return inspection;
  }

  @override
  Future<InstallResult> install(String path) async => const InstallResult(InstallStatus.success);

  @override
  Future<bool> openWithSystemInstaller(String path) async {
    calls.add('open');
    opened.add(path);
    systemOpened = systemResult;
    return systemResult;
  }
}

Future<String> _hash(File file) async => sha256.convert(await file.readAsBytes()).toString();

PengbaoUpdateController _controller(
  Directory temp, {
  required _FakeHttp http,
  required _FakeInstaller installer,
}) => PengbaoUpdateController(
  http: http,
  installer: installer,
  origin: Uri.parse(_origin),
  directory: () async => Directory('${temp.path}/updates'),
  hasher: _hash,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('catalog parsing and versionCode comparison', () {
    test('selects the arm64 artifact and only reports a strictly newer versionCode', () async {
      final http = _catalogHttp();
      final feed = PengbaoAndroidUpdateFeed(http: http, origin: Uri.parse(_origin));
      final result = await feed.check(abi: 'arm64-v8a', installedVersionCode: 100);
      final available = result as PengbaoUpdateAvailable;
      expect(available.release.version, '2.3.4');
      expect(available.release.note, '修复已知问题');
      expect(available.artifact.filename, _filename);
      expect(available.artifact.size, _apk.length);
      expect(available.artifact.sha256, _digest);
      expect(available.artifact.url.toString(), '$_origin$_catalogPath/$_filename');

      expect(await feed.check(abi: 'arm64-v8a', installedVersionCode: 101), isA<PengbaoUpdateLatest>());
      expect(await feed.check(abi: 'x86_64', installedVersionCode: 100), isA<PengbaoUpdateLatest>());
      expect(http.calls, hasLength(3));
      expect(http.calls.every((uri) => uri.toString() == '$_origin$_catalogPath'), isTrue);
    });

    test('empty, unavailable or malformed catalogs never produce an install offer', () async {
      final empty = PengbaoAndroidUpdateFeed(
        http: _FakeHttp((_, _) async => _jsonResponse({'available': false, 'platforms': []})),
        origin: Uri.parse(_origin),
      );
      expect(await empty.check(abi: 'arm64-v8a', installedVersionCode: 100), isA<PengbaoUpdateLatest>());

      for (final bad in [
        _catalog(downloadUrl: 'https://evil.example/$_filename'),
        _catalog(downloadUrl: '/api/mobile/android/downloads/../secret.apk'),
        _catalog(sha256: 'not-a-digest'),
        _catalog(size: 0),
        _catalog(id: 'bad', versionCode: 0),
      ]) {
        final feed = PengbaoAndroidUpdateFeed(
          http: _FakeHttp((_, _) async => _jsonResponse(bad)),
          origin: Uri.parse(_origin),
        );
        expect(await feed.check(abi: 'arm64-v8a', installedVersionCode: 100), isA<PengbaoUpdateFailed>());
      }

      final failed = PengbaoAndroidUpdateFeed(
        http: _FakeHttp((_, _) async => throw const SocketException('offline')),
        origin: Uri.parse(_origin),
      );
      final result = await failed.check(abi: 'arm64-v8a', installedVersionCode: 100);
      expect((result as PengbaoUpdateFailed).problem, PengbaoUpdateProblem.network);
    });
  });

  group('download, verify and install', () {
    late Directory temp;
    setUp(() async => temp = await Directory.systemTemp.createTemp('pengbao-update-'));
    tearDown(() async => temp.delete(recursive: true));

    test('downloads into cache, verifies sha256/size, inspects and opens the system installer', () async {
      final http = _catalogHttp();
      final installer = _FakeInstaller();
      final controller = _controller(temp, http: http, installer: installer);
      addTearDown(controller.dispose);

      expect(await controller.check(manual: true), isTrue);
      expect(controller.hasUpdate, isTrue);
      expect(controller.installedVersionCode, 100);

      await controller.install();
      expect(controller.phase, PengbaoUpdatePhase.ready);
      expect(controller.problem, isNull);
      expect(installer.calls, ['inspect', 'open']);
      expect(installer.opened.single, endsWith('/updates/$_filename'));
      expect(await File(installer.opened.single).readAsBytes(), _apk);
      expect(http.calls.map((u) => u.path), [_catalogPath, '$_catalogPath/$_filename']);
    });

    test('a checksum mismatch fails, deletes the download and never opens the installer', () async {
      final http = _catalogHttp(apk: List<int>.filled(_apk.length, 7));
      final installer = _FakeInstaller();
      final controller = _controller(temp, http: http, installer: installer);
      addTearDown(controller.dispose);

      await controller.check(manual: true);
      await controller.install();
      expect(controller.phase, PengbaoUpdatePhase.failed);
      expect(controller.problem, PengbaoUpdateProblem.checksum);
      expect(installer.calls, isEmpty);
      expect(File('${temp.path}/updates/$_filename').existsSync(), isFalse);
    });

    test('a package with a wrong signer or version is rejected and removed', () async {
      for (final inspection in [
        const ApkInspection(valid: true, packageName: 'net.ecombus.pengbao', versionCode: 101, samePackage: true, signatureMatches: false),
        const ApkInspection(valid: true, packageName: 'other.app', versionCode: 101, samePackage: false, signatureMatches: true),
        const ApkInspection(valid: true, packageName: 'net.ecombus.pengbao', versionCode: 100, samePackage: true, signatureMatches: true),
      ]) {
        final installer = _FakeInstaller()..inspection = inspection;
        final controller = _controller(temp, http: _catalogHttp(), installer: installer);
        await controller.check(manual: true);
        await controller.install();
        expect(controller.phase, PengbaoUpdatePhase.failed);
        expect(controller.problem, PengbaoUpdateProblem.invalid);
        expect(installer.calls, ['inspect']);
        expect(File('${temp.path}/updates/$_filename').existsSync(), isFalse);
        controller.dispose();
      }
    });

    test('missing install permission opens settings and resumes from the verified cache', () async {
      final http = _catalogHttp();
      final installer = _FakeInstaller(canInstall: false);
      final controller = _controller(temp, http: http, installer: installer);
      addTearDown(controller.dispose);

      await controller.check(manual: true);
      await controller.install();
      expect(controller.phase, PengbaoUpdatePhase.needsPermission);
      expect(controller.problem, PengbaoUpdateProblem.permission);
      expect(installer.calls, ['inspect', 'permission']);
      expect(File('${temp.path}/updates/$_filename').readAsBytesSync(), _apk);

      installer.canInstall = true;
      await controller.install();
      expect(controller.phase, PengbaoUpdatePhase.ready);
      expect(installer.calls, ['inspect', 'permission', 'inspect', 'open']);
      expect(http.calls.map((u) => u.path), [_catalogPath, '$_catalogPath/$_filename']);
    });

    test('cancelling a download returns to the available state without installing', () async {
      final gate = StreamController<List<int>>();
      final http = _FakeHttp((url, headers) async {
        if (url.path == _catalogPath) return _jsonResponse(_catalog());
        return UpdateHttpResponse(
          status: 200,
          contentLength: _apk.length,
          body: gate.stream,
        );
      });
      final installer = _FakeInstaller();
      final controller = _controller(temp, http: http, installer: installer);
      addTearDown(controller.dispose);

      await controller.check(manual: true);
      final install = controller.install();
      expect(controller.phase, PengbaoUpdatePhase.downloading);
      gate.add(_apk.sublist(0, 1024));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      controller.cancelDownload();
      await install;
      await gate.close();
      expect(controller.phase, PengbaoUpdatePhase.available);
      expect(controller.message, '已取消下载');
      expect(installer.calls, isEmpty);
    });

    test('disabled controller never requests the network', () async {
      final http = _FakeHttp((_, _) async => fail('no request expected'));
      final controller = PengbaoUpdateController(http: http, installer: _FakeInstaller(), enabled: false);
      addTearDown(controller.dispose);
      expect(await controller.check(manual: true), isFalse);
      expect(http.calls, isEmpty);
    });
  });

  testWidgets('banner opens the update sheet and exposes download/install actions', (tester) async {
    late Directory temp;
    await tester.runAsync(() async {
      temp = await Directory.systemTemp.createTemp('pengbao-update-widget-');
    });
    addTearDown(() async => temp.delete(recursive: true));
    final installer = _FakeInstaller();
    final controller = _controller(temp, http: _catalogHttp(), installer: installer);
    addTearDown(controller.dispose);
    await tester.runAsync(() => controller.check(manual: true));

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
        localizationsDelegates: const [L10n.delegate, ...GlobalMaterialLocalizations.delegates],
        theme: buildLightTheme(glyphLocale: AppLocale.glyphLocaleFor(AppLocale.zhCN), locale: AppLocale.zhCN),
        home: Scaffold(body: PengbaoUpdateBanner(updater: controller)),
      ),
    );
    expect(find.text('发现新版本 2.3.4'), findsOneWidget);
    await tester.tap(find.text('更新'));
    await tester.pumpAndSettle();
    expect(find.text('发现新版本 2.3.4'), findsWidgets);
    expect(find.text('修复已知问题'), findsOneWidget);
    expect(find.text('下载并安装'), findsOneWidget);
    expect(find.textContaining('0.0 MB'), findsOneWidget);

    await tester.runAsync(() async {
      tester.widget<FilledButton>(find.widgetWithText(FilledButton, '下载并安装')).onPressed!();
      for (var i = 0; i < 200 && installer.opened.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pumpAndSettle();
    expect(installer.opened, hasLength(1));
    expect(find.text('重新打开系统安装器'), findsOneWidget);
  });
}
