import 'dart:io';

import 'package:dsh_app/pengbao/pengbao_chat_cache.dart';
import 'package:dsh_app/pengbao/pengbao_service.dart';
import 'package:dsh_app/pengbao/pengbao_update.dart';
import 'package:dsh_app/state/attachments.dart';
import 'package:dsh_app/ui/chat/composer.dart';
import 'package:dsh_app/ui/pengbao/pengbao_mobile.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> pumpMobile(
  WidgetTester tester,
  PengbaoService service, {
  AttachmentPicker? picker,
  PengbaoUpdateController? updater,
  List<Override> overrides = const [],
  Future<void> Function(PengbaoChatCache cache)? seedCache,
  bool resetCache = true,
  Map<String, Object> prefs = const {},
}) async {
  SharedPreferences.setMockInitialValues(prefs);
  if (resetCache) {
    final dir = Directory.systemTemp.createTempSync('pengbao-cache-');
    addTearDown(() {
      PengbaoChatCache.closeInstance();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final cache = await PengbaoChatCache.openForTest(directory: dir.path);
    await seedCache?.call(cache);
  }
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    const MethodChannel('dsh/runtime'),
    (call) async => switch (call.method) {
      'getStatus' => {'phase': 'notInstalled', 'bundledVersion': 'r1'},
      'logs' => <String>[],
      _ => null,
    },
  );
  messenger.setMockMethodCallHandler(
    const MethodChannel('dev.fluttercommunity.plus/connectivity_status'),
    (_) async => null,
  );
  for (final events in ['dsh/runtime/events', 'dsh/notify/taps', 'dsh/notify/actions']) {
    messenger.setMockMethodCallHandler(MethodChannel(events), (_) async => null);
  }
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.reset);
  final update = updater ?? PengbaoUpdateController.disabled();
  if (updater == null) addTearDown(update.dispose);
  await tester.pumpWidget(PengbaoMobile(service: service, picker: picker, updater: update, overrides: overrides));
  await settle(tester);
}

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Finder get editor => find.descendant(of: find.byType(Composer), matching: find.byType(TextField));

Future<void> tapMobile(WidgetTester tester, Finder finder) async {
  await tester.pump();
  await tester.tap(finder);
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await settle(tester);
}

Future<void> drawer(WidgetTester tester) async {
  await tapMobile(tester, find.byKey(const ValueKey('chat-menu')));
  expect(find.byKey(const ValueKey('session-drawer')), findsOneWidget);
}

Future<void> botsDrawer(WidgetTester tester) async {
  await tapMobile(tester, find.byKey(const ValueKey('chat-menu')));
  expect(find.byKey(const ValueKey('bots-drawer')), findsOneWidget);
}

Future<void> closeDrawer(WidgetTester tester) async {
  final rightOpen =
      find.byKey(const ValueKey('session-tasks-panel')).evaluate().isNotEmpty ||
      find.byKey(const ValueKey('bots-tasks-panel')).evaluate().isNotEmpty;
  await tester.tapAt(rightOpen ? const Offset(8, 300) : const Offset(382, 300));
  await settle(tester);
}

/// Opens the drawer's 更多 menu and taps one of its actions (提炼 / 刷新 / 设备).
Future<void> tapDrawerMore(WidgetTester tester, String key) async {
  await tapMobile(tester, find.byKey(const ValueKey('session-more')));
  await tapMobile(tester, find.byKey(ValueKey(key)));
}

Future<void> switchTab(WidgetTester tester, String label) async {
  final key = switch (label) {
    'Bots' => 'pengbao-nav-bots',
    '会话' => 'pengbao-nav-sessions',
    '发现' => 'pengbao-nav-discover',
    _ => fail('unknown tab $label'),
  };
  await tapMobile(tester, find.byKey(ValueKey(key)));
  await settle(tester);
}

Future<void> openDevices(WidgetTester tester) async {
  await drawer(tester);
  await tapDrawerMore(tester, 'session-devices');
  await settle(tester);
  expect(find.text('选择设备'), findsOneWidget);
}
