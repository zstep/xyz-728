// The phone app's Pengbao sign-in page: success, failure, loading, MFA,
// keyboard insets and both themes. The full authenticated flows live in
// pengbao_cloud_test.dart.

import 'dart:async';
import 'dart:convert';

import 'package:dsh_app/app.dart';
import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/pengbao/pengbao_service.dart';
import 'package:dsh_app/state/locale_state.dart';
import 'package:dsh_app/ui/pengbao/pengbao_home.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'mobile_harness.dart';

class _LoginServer {
  final requests = <http.Request>[];
  Completer<void>? signInGate;
  bool mfa = false;
  bool cloudReady = true;

  Future<http.Response> handle(http.Request request) async {
    requests.add(request);
    switch (request.url.path) {
      case '/api/v1/auths/signin':
        await signInGate?.future;
        return _json(mfa ? {'challenge_token': 'challenge-1'} : {'token': 'temporary'});
      case '/api/v1/auths/mfa/verify':
        return _json({'detail': 'bad'}, 401);
      case '/api/v1/auths/sessions':
      case '/api/v1/auths/sessions/refresh':
        return _json({'token': 'access-1', 'refresh_token': 'refresh-1'});
      case '/api/v1/auths/':
        if (!cloudReady) return _json({'detail': 'unavailable'}, 503);
        return _json({'id': 'account-1', 'role': 'user'});
      case '/api/v1/models':
        return _json({
          'data': [
            {'id': 'm', 'name': 'Model'},
          ],
        });
      case '/api/v1/desktop/devices':
        return _json({'devices': []});
      case '/api/v1/chats/list':
        return _json([]);
      default:
        return _json({'detail': 'not found'}, 404);
    }
  }

  static http.Response _json(Object body, [int status = 200]) =>
      http.Response.bytes(utf8.encode(jsonEncode(body)), status);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    AppLanguageController.initial = AppLanguage.zh;
    AppLocale.use(AppLocale.zhCN);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('dsh/diagnostics'), (call) async {
      if (call.method != 'info') return null;
      return {
        'app': {'versionName': '2.3.3', 'versionCode': 1, 'abi': 'arm64-v8a'},
        'device': {'platform': 'android'},
      };
    });
    messenger.setMockMethodCallHandler(
      const MethodChannel('dsh/app'),
      (call) async => call.method == 'getTimeZoneId' ? 'Asia/Shanghai' : null,
    );
  });

  tearDown(() {
    AppLanguageController.initial = AppLanguage.zh;
    AppLocale.use(AppLocale.zhCN);
  });

  PengbaoService serviceFor(_LoginServer server) => PengbaoService(client: MockClient(server.handle));

  testWidgets('sign-in shows the busy state, then enters the authenticated shell', (tester) async {
    final server = _LoginServer()..signInGate = Completer<void>();
    final service = serviceFor(server);
    await pumpMobile(tester, service);

    expect(find.text('使用鹏宝账号登录'), findsOneWidget);
    expect(find.text('欢迎回来'), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(2));
    expect(
      find.byWidgetPredicate((w) => w is Image && w.image == const AssetImage('assets/brand/pengbao.png')),
      findsOneWidget,
    );
    await tester.enterText(find.byType(TextField).first, '  phone@example.com  ');
    await tester.enterText(find.byType(TextField).last, 'secret');
    await tester.tap(find.text('登录'));
    await tester.pump();

    expect(find.text('正在登录…'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsWidgets);
    expect(tester.widgetList<TextField>(find.byType(TextField)).every((field) => field.enabled == false), isTrue);
    expect(find.byType(DshApp), findsNothing);

    server.signInGate!.complete();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await settle(tester);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await settle(tester);

    expect(jsonDecode(server.requests.first.body), {'email': 'phone@example.com', 'password': 'secret'});
    expect(find.byType(DshApp), findsNothing);
    expect(find.byType(PengbaoHome), findsOneWidget);
  });

  testWidgets('failed sign-in shows the error banner and leaves the form usable', (tester) async {
    final service = PengbaoService(
      client: MockClient((request) async {
        expect(request.url.path, '/api/v1/auths/signin');
        return http.Response.bytes(utf8.encode(jsonEncode({'detail': 'invalid'})), 401);
      }),
    );
    await pumpMobile(tester, service);
    await tester.enterText(find.byType(TextField).first, 'bird@example.com');
    await tester.enterText(find.byType(TextField).last, 'wrong');
    await tester.tap(find.text('登录'));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await settle(tester);

    expect(find.text('登录未完成'), findsOneWidget);
    expect(find.text('登录失败或已失效，请检查凭据后重试'), findsOneWidget);
    expect(find.text('登录'), findsOneWidget);
    expect(find.text('正在登录…'), findsNothing);
    expect(tester.widgetList<TextField>(find.byType(TextField)).every((field) => field.enabled == true), isTrue);
    expect(find.byType(DshApp), findsNothing);
  });

  testWidgets('MFA challenge expands the code field and sends the recovery choice', (tester) async {
    final server = _LoginServer()..mfa = true;
    final service = serviceFor(server);
    await pumpMobile(tester, service);
    await tester.enterText(find.byType(TextField).first, 'bird@example.com');
    await tester.enterText(find.byType(TextField).last, 'secret');
    await tester.tap(find.text('登录'));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await settle(tester);

    expect(find.text('两步验证'), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(3));
    expect(find.text('验证并登录'), findsOneWidget);
    await tapMobile(tester, find.text('使用恢复码'));
    expect(find.text('恢复码'), findsOneWidget);
    expect(find.text('使用验证器验证码'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'recovery-code');
    await tester.tap(find.text('验证并登录'));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await settle(tester);

    final verify = server.requests.last;
    expect(verify.url.path, '/api/v1/auths/mfa/verify');
    expect(jsonDecode(verify.body), {'challenge_token': 'challenge-1', 'code': 'recovery-code', 'recovery': true});
    expect(find.text('登录未完成'), findsOneWidget);
  });

  testWidgets('a restored session whose cloud open fails offers retry and sign-out', (tester) async {
    FlutterSecureStorage.setMockInitialValues({'pengbao.refresh': 'saved-refresh'});
    final server = _LoginServer()..cloudReady = false;
    final service = serviceFor(server);
    await pumpMobile(tester, service);

    expect(find.text('暂时无法进入鹏宝 AI'), findsOneWidget);
    expect(find.text('退出登录'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(find.byType(DshApp), findsNothing);

    server.cloudReady = true;
    await tester.tap(find.text('重试'));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await settle(tester);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await settle(tester);
    expect(find.byType(PengbaoHome), findsOneWidget);
  });

  testWidgets('keyboard insets keep the form scrollable and clear of the notch', (tester) async {
    final service = PengbaoService(client: MockClient((_) async => http.Response('{}', 401)));
    await pumpMobile(tester, service);
    tester.view.padding = const FakeViewPadding(top: 44, bottom: 34);
    tester.view.viewPadding = const FakeViewPadding(top: 44, bottom: 34);
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(tester.getRect(find.text('欢迎回来')).top, greaterThanOrEqualTo(44));

    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    expect(find.byType(SingleChildScrollView), findsWidgets);
    final hint = find.text('凭据仅加密保存在本机安全存储');
    await tester.ensureVisible(hint);
    await tester.pumpAndSettle();
    expect(tester.getRect(hint).bottom, lessThanOrEqualTo(844 - 300 + 0.5));
    expect(tester.getRect(find.text('登录')).bottom, lessThanOrEqualTo(844 - 300 + 0.5));

    tester.view.physicalSize = const Size(320, 568);
    tester.view.viewInsets = FakeViewPadding.zero;
    tester.view.padding = FakeViewPadding.zero;
    tester.view.viewPadding = FakeViewPadding.zero;
    await tester.pump();
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('登录'));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.text('登录')).bottom, lessThanOrEqualTo(568 + 0.5));
  });

  testWidgets('the login page uses the persisted theme mode, accent and theme pack', (tester) async {
    final service = PengbaoService(client: MockClient((_) async => http.Response('{}', 401)));
    await pumpMobile(
      tester,
      service,
      prefs: {
        'theme_mode': 'dark',
        'appearance.accent_source': 'preset',
        'appearance.preset': 'amber',
        'appearance.theme_pack': 'paper',
      },
    );
    final context = tester.element(find.text('使用鹏宝账号登录'));
    expect(Theme.of(context).brightness, Brightness.dark);
    expect(Theme.of(context).extension<DshThemeStyle>()?.packId, 'paper');
    final pack = ThemePack.builtInById('paper');
    final expected = buildDarkTheme(accent: AppAccent.fromThemePack(pack!), themePack: pack);
    expect(Theme.of(context).colorScheme.primary, expected.colorScheme.primary);
    expect(DshSurfaces.of(context).blurEnabled, isTrue);
  });

  testWidgets('light and dark themes, and English copy, render from the shared theme', (tester) async {
    for (final brightness in Brightness.values) {
      tester.platformDispatcher.platformBrightnessTestValue = brightness;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      final service = PengbaoService(client: MockClient((_) async => http.Response('{}', 401)));
      await pumpMobile(tester, service);
      final context = tester.element(find.text('使用鹏宝账号登录'));
      expect(Theme.of(context).brightness, brightness);
      expect(Theme.of(context).extension<DshSurfaces>(), isNotNull);
      expect(find.byType(AppBackdrop), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    }

    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    AppLanguageController.initial = AppLanguage.en;
    AppLocale.use(AppLocale.en);
    final english = PengbaoService(client: MockClient((_) async => http.Response('{}', 401)));
    await pumpMobile(tester, english);
    expect(find.text('Sign in with your Pengbao account'), findsOneWidget);
    expect(find.text('Email'), findsOneWidget);
    expect(find.text('Password'), findsOneWidget);
    expect(find.text('Sign in'), findsOneWidget);
  });
}
