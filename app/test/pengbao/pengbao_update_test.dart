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
import 'package:flutter/services.dart';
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
  InstallResult installResult = const InstallResult(InstallStatus.success);
  Object? installError;
  Completer<InstallResult>? installGate;
  bool systemResult = true;
  final calls = <String>[];
  final installed = <String>[];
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
  Future<InstallResult> install(String path) async {
    calls.add('install');
    installed.add(path);
    if (installGate case final gate?) return gate.future;
    if (installError case final error?) throw error;
    return installResult;
  }

  @override
  Future<bool> openWithSystemInstaller(String path) async {
    calls.add('open');
    opened.add(path);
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

    test('downloads into cache, verifies sha256/size, inspects and installs through the session API', () async {
      final http = _catalogHttp();
      final installer = _FakeInstaller();
      final controller = _controller(temp, http: http, installer: installer);
      addTearDown(controller.dispose);

      expect(await controller.check(manual: true), isTrue);
      expect(controller.hasUpdate, isTrue);
      expect(controller.installedVersionCode, 100);

      await controller.install();
      expect(controller.phase, PengbaoUpdatePhase.installed);
      expect(controller.problem, isNull);
      expect(controller.message, '安装完成，请重新打开应用');
      expect(controller.installedVersionCode, 101);
      expect(controller.bannerVisible, isFalse);
      expect(installer.calls, ['inspect', 'install']);
      expect(installer.installed.single, endsWith('/updates/$_filename'));
      expect(installer.opened, isEmpty);
      expect(File('${temp.path}/updates/$_filename').existsSync(), isFalse);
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
      expect(controller.phase, PengbaoUpdatePhase.installed);
      expect(installer.calls, ['inspect', 'permission', 'inspect', 'install']);
      expect(http.calls.map((u) => u.path), [_catalogPath, '$_catalogPath/$_filename']);
    });

    test('a cancelled session keeps the verified package so retry needs no download', () async {
      final http = _catalogHttp();
      final installer = _FakeInstaller()..installResult = const InstallResult(InstallStatus.aborted);
      final controller = _controller(temp, http: http, installer: installer);
      addTearDown(controller.dispose);

      await controller.check(manual: true);
      await controller.install();
      expect(controller.phase, PengbaoUpdatePhase.ready);
      expect(controller.message, '已取消安装，可重试');
      expect(installer.calls, ['inspect', 'install']);
      expect(installer.opened, isEmpty);
      expect(File('${temp.path}/updates/$_filename').readAsBytesSync(), _apk);

      installer.installResult = const InstallResult(InstallStatus.success);
      await controller.install();
      expect(controller.phase, PengbaoUpdatePhase.installed);
      expect(installer.calls, ['inspect', 'install', 'inspect', 'install']);
      expect(http.calls.map((u) => u.path), [_catalogPath, '$_catalogPath/$_filename']);
    });

    test('definitive session failures report a retryable error and skip the system installer', () async {
      final cases = <(InstallStatus, PengbaoUpdateProblem, String, bool)>[
        (InstallStatus.signature, PengbaoUpdateProblem.invalid, '安装包签名不一致，无法安装', false),
        (InstallStatus.downgrade, PengbaoUpdateProblem.invalid, '安装包版本低于当前版本，无法安装', false),
        (InstallStatus.incompatible, PengbaoUpdateProblem.installer, '安装包与当前设备不兼容', false),
        (InstallStatus.invalid, PengbaoUpdateProblem.invalid, '安装包无效，请重试', false),
        (InstallStatus.storage, PengbaoUpdateProblem.storage, '存储空间不足或无法写入缓存', true),
        (InstallStatus.blocked, PengbaoUpdateProblem.installer, '系统安全策略阻止了安装，请检查后重试', true),
        (InstallStatus.conflict, PengbaoUpdateProblem.installer, '安装发生冲突，请稍后重试', true),
      ];
      for (final (status, problem, message, keepsFile) in cases) {
        final installer = _FakeInstaller()..installResult = InstallResult(status, 'from session');
        final controller = _controller(temp, http: _catalogHttp(), installer: installer);
        await controller.check(manual: true);
        await controller.install();
        expect(controller.phase, PengbaoUpdatePhase.failed, reason: '$status');
        expect(controller.problem, problem, reason: '$status');
        expect(controller.message, message, reason: '$status');
        expect(installer.calls, ['inspect', 'install'], reason: '$status');
        expect(installer.opened, isEmpty, reason: '$status');
        expect(File('${temp.path}/updates/$_filename').existsSync(), keepsFile, reason: '$status');
        controller.dispose();
        if (!keepsFile) {
          // The next case starts from a fresh cache directory.
          await Directory('${temp.path}/updates').delete(recursive: true);
        } else {
          await File('${temp.path}/updates/$_filename').delete();
        }
      }
    });

    test('a generic session failure falls back to the system installer and keeps the package', () async {
      final installer = _FakeInstaller()..installResult = const InstallResult(InstallStatus.failure, 'session stopped');
      final controller = _controller(temp, http: _catalogHttp(), installer: installer);
      addTearDown(controller.dispose);

      await controller.check(manual: true);
      await controller.install();
      expect(controller.phase, PengbaoUpdatePhase.ready);
      expect(controller.message, '已打开系统安装器，请按提示完成安装');
      expect(installer.calls, ['inspect', 'install', 'open']);
      expect(installer.opened.single, endsWith('/updates/$_filename'));
      expect(File('${temp.path}/updates/$_filename').existsSync(), isTrue);
    });

    test('a missing session channel falls back to the system installer', () async {
      final installer = _FakeInstaller()..installError = MissingPluginException('no install method');
      final controller = _controller(temp, http: _catalogHttp(), installer: installer);
      addTearDown(controller.dispose);

      await controller.check(manual: true);
      await controller.install();
      expect(controller.phase, PengbaoUpdatePhase.ready);
      expect(installer.calls, ['inspect', 'install', 'open']);
      expect(installer.opened, hasLength(1));
    });

    test('a failed system-installer fallback reports an installer failure', () async {
      final installer = _FakeInstaller()
        ..installResult = const InstallResult(InstallStatus.failure)
        ..systemResult = false;
      final controller = _controller(temp, http: _catalogHttp(), installer: installer);
      addTearDown(controller.dispose);

      await controller.check(manual: true);
      await controller.install();
      expect(controller.phase, PengbaoUpdatePhase.failed);
      expect(controller.problem, PengbaoUpdateProblem.installer);
      expect(controller.message, '无法打开系统安装器');
      expect(installer.calls, ['inspect', 'install', 'open']);
    });

    test('a pending session confirmation blocks duplicate installs and reports progress', () async {
      final gate = Completer<InstallResult>();
      final installer = _FakeInstaller()..installGate = gate;
      final http = _catalogHttp();
      final controller = _controller(temp, http: http, installer: installer);
      addTearDown(controller.dispose);

      await controller.check(manual: true);
      final first = controller.install();
      while (controller.phase != PengbaoUpdatePhase.installing) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(controller.busy, isTrue);
      expect(controller.message, '请在系统弹窗中确认安装');

      await controller.install();
      expect(await controller.check(manual: true), isTrue);
      expect(installer.installed, hasLength(1));
      expect(http.calls.map((u) => u.path), [_catalogPath, '$_catalogPath/$_filename']);

      gate.complete(const InstallResult(InstallStatus.success));
      await first;
      expect(controller.phase, PengbaoUpdatePhase.installed);
      expect(installer.calls.where((call) => call == 'install'), hasLength(1));
    });

    test('a package left from a process-replaced install is cleared on the next launch', () async {
      final updates = Directory('${temp.path}/updates')..createSync(recursive: true);
      final stale = File('${updates.path}/$_filename')..writeAsBytesSync(_apk);
      final installer = _FakeInstaller()..app = const InstalledApp(versionName: '2.3.4', versionCode: 101, abi: 'arm64');
      final controller = _controller(temp, http: _catalogHttp(), installer: installer);
      addTearDown(controller.dispose);

      expect(await controller.check(manual: true), isFalse);
      expect(controller.phase, PengbaoUpdatePhase.upToDate);
      expect(stale.existsSync(), isFalse);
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
      for (var i = 0; i < 200 && installer.installed.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      for (var i = 0; i < 200 && controller.phase != PengbaoUpdatePhase.installed; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pumpAndSettle();
    expect(installer.installed, hasLength(1));
    expect(installer.opened, isEmpty);
    expect(find.text('安装完成，请重新打开应用'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '完成'), findsOneWidget);
  });
}
