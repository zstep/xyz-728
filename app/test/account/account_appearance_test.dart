import 'dart:io';

import 'package:dsh_app/state/account_appearance_state.dart';
import 'package:dsh_app/state/agent_avatar_state.dart' show avatarThumbnail;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import '../support/raw_png.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('#1226 local appearance survives a restart, stays with one account and can be cleared', () async {
    final directory = await Directory.systemTemp.createTemp('account-appearance-');
    addTearDown(() => directory.delete(recursive: true));
    final first = accountAppearanceProvider('account/one');
    final other = accountAppearanceProvider('account/two');
    ProviderContainer open() => ProviderContainer.test(
      overrides: [accountAppearanceDirectoryProvider.overrideWithValue(Future.value(directory))],
    )..listen(first, (_, _) {});

    final app = open();
    expect((await app.read(first.future)).nickname, isNull);
    final avatar = await avatarThumbnail(testPng(400, 220));
    final data = AccountAppearance(nickname: '星星', avatar: avatar);
    await app.read(first.notifier).save(data);
    expect(app.read(first).requireValue, same(data));
    expect(directory.listSync().single.uri.pathSegments.last, isNot(contains('account')));

    final reopened = open();
    final restored = await reopened.read(first.future);
    expect(restored.nickname, '星星');
    expect(restored.avatar, orderedEquals(avatar));
    expect(decodeTestPng(restored.avatar!).width, 192);
    final second = await reopened.read(other.future);
    expect(second.nickname, isNull);
    expect(second.avatar, isNull);

    await reopened.read(first.notifier).save(const AccountAppearance());
    expect(directory.listSync(), isEmpty);
    expect((await open().read(first.future)).nickname, isNull);
  });
}
