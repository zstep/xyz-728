import 'package:flutter/material.dart';

/// Carries the page's keyboard inset past a resizing [Scaffold] (whose body
/// strips bottom view insets) without making the page subscribe to
/// [MediaQuery.viewInsets]. Only widgets reading this scope rebuild on each
/// frame of the keyboard animation.
class KeyboardInsetScope extends StatelessWidget {
  const KeyboardInsetScope({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => _KeyboardInsets(
    inset: MediaQuery.viewInsetsOf(context).bottom,
    size: MediaQuery.sizeOf(context),
    scaler: MediaQuery.textScalerOf(context),
    child: child,
  );

  /// The inset passed down from the page above its [Scaffold].
  static ({double inset, Size size, TextScaler scaler})? maybeOf(BuildContext context) {
    final data = context.dependOnInheritedWidgetOfExactType<_KeyboardInsets>();
    return data == null ? null : (inset: data.inset, size: data.size, scaler: data.scaler);
  }
}

class _KeyboardInsets extends InheritedWidget {
  const _KeyboardInsets({required this.inset, required this.size, required this.scaler, required super.child});

  final double inset;
  final Size size;
  final TextScaler scaler;

  @override
  bool updateShouldNotify(_KeyboardInsets oldWidget) =>
      oldWidget.inset != inset || oldWidget.size != size || oldWidget.scaler != scaler;
}

/// Keeps a bottom-anchored list pinned to its latest item while the keyboard
/// moves the viewport. A list the user scrolled away from stays put.
class KeyboardBottomFollower extends StatefulWidget {
  const KeyboardBottomFollower({super.key, required this.controller, required this.child});

  final ScrollController controller;
  final Widget child;

  @override
  State<KeyboardBottomFollower> createState() => _KeyboardBottomFollowerState();
}

class _KeyboardBottomFollowerState extends State<KeyboardBottomFollower> {
  static const _nearBottom = 24.0;
  double? _inset;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final data = KeyboardInsetScope.maybeOf(context);
    final inset = data?.inset ?? MediaQuery.viewInsetsOf(context).bottom;
    final previous = _inset;
    _inset = inset;
    if (previous == null || previous == inset) return;
    final controller = widget.controller;
    if (controller.positions.length != 1) return;
    final position = controller.position;
    if (!position.hasContentDimensions || position.extentAfter > _nearBottom) return;
    // The viewport shrinks by the inset delta, so the content extent grows by
    // the same amount before the next layout. A growing composer can shrink it
    // further in the same layout; the post-frame pass follows that growth too.
    final next = position.maxScrollExtent + (inset - previous);
    controller.jumpTo(next < 0 ? 0 : next);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !controller.hasClients) return;
      final position = controller.position;
      final after = position.extentAfter;
      if (after > 0.5 && after < 160) controller.jumpTo(position.maxScrollExtent);
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
