import 'package:dsh_app/pengbao/pengbao_service.dart';
import 'package:dsh_app/pengbao/pengbao_update.dart';
import 'package:dsh_app/state/attachments.dart';
import 'package:dsh_app/ui/chat/composer.dart';
import 'package:dsh_app/ui/common/capsule_chip.dart';
import 'package:dsh_app/ui/pengbao/pengbao_mobile.dart';
import 'package:dsh_app/ui/shell/home_shell.dart';
import 'package:dsh_app/ui/shell/sessions_drawer.dart';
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
}) async {
  SharedPreferences.setMockInitialValues({});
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
  expect(find.byType(SessionsDrawer), findsOneWidget);
}

Future<void> chooseBackend(WidgetTester tester, String name) async {
  await drawer(tester);
  await tapMobile(
    tester,
    find.descendant(of: find.byType(SessionsDrawer), matching: find.widgetWithText(CapsuleChoiceChip, name)),
  );
  await tester.tapAt(const Offset(382, 300));
  await settle(tester);
  expect(find.byType(HomeShell), findsOneWidget);
}
