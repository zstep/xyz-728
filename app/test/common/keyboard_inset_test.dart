import 'package:dsh_app/ui/common/keyboard_inset.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('keyboard opens pin the list bottom to the latest item', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: KeyboardInsetScope(
          child: Scaffold(
            resizeToAvoidBottomInset: true,
            body: KeyboardBottomFollower(
              controller: controller,
              child: ListView.builder(
                controller: controller,
                itemCount: 100,
                itemBuilder: (context, index) => SizedBox(height: 50, child: Text('item $index')),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump();
    expect(controller.position.extentAfter, 0);

    for (final inset in [100.0, 200.0, 300.0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: inset);
      await tester.pump();
      expect(controller.position.extentAfter, lessThan(1), reason: 'inset $inset');
    }
    expect(tester.getBottomLeft(find.text('item 99')).dy, lessThanOrEqualTo(844 - 300 + 0.5));

    controller.jumpTo(controller.position.pixels - 800);
    await tester.pump();
    final before = controller.position.pixels;
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump();
    expect(controller.position.pixels, closeTo(before, 1));
  });
}
