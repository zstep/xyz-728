// Reports what the conversation on the chat page is doing to the shared focus
// state that feeds the live activity and notification logic.

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../notify/live_activity.dart';
import '../../state/chat_state.dart';
import '../../state/hosts_state.dart';
import '../../state/live_signals.dart';
import 'run_info.dart';

/// What the page's conversation is doing, for [ChatFocusReporter] (null: a new chat).
final _pageFocusProvider = Provider.autoDispose.family<LiveFocus?, String?>((ref, id) {
  if (id == null) return null;
  final host = ref.watch(activeHostProvider);
  final compacting = ref.watch(liveCompactingProvider(id));
  final activity = ref.watch(runActivityProvider(id));
  return ref.watch(chatProvider(id).select((s) => liveFocusOf(host, id, s, activity, compacting: compacting)));
});

/// Tells shared state what the conversation on screen is doing (its activity,
/// compaction, waiting prompt), from the page's own chat state.
///
/// Through a subscription, not widget builds: with the app in the background
/// there are no frames, and the live activity / notifications still have to
/// see a turn end.
class ChatFocusReporter extends ConsumerStatefulWidget {
  const ChatFocusReporter({super.key, required this.sessionId, required this.child});

  final String? sessionId;
  final Widget child;

  @override
  ConsumerState<ChatFocusReporter> createState() => _ChatFocusReporterState();
}

class _ChatFocusReporterState extends ConsumerState<ChatFocusReporter> {
  late final LiveFocusController _focus;
  ProviderSubscription<LiveFocus?>? _sub;

  @override
  void initState() {
    super.initState();
    _focus = ref.read(liveFocusProvider.notifier);
    _follow();
  }

  @override
  void didUpdateWidget(ChatFocusReporter old) {
    super.didUpdateWidget(old);
    if (old.sessionId != widget.sessionId) _follow();
  }

  void _follow() {
    _sub?.close();
    _sub = ref.listenManual(_pageFocusProvider(widget.sessionId), (_, next) => _report(next), fireImmediately: true);
  }

  void _report(LiveFocus? focus) {
    // Not while building (the first report comes from initState): right after.
    scheduleMicrotask(() {
      if (mounted) _focus.report(focus);
    });
  }

  @override
  void dispose() {
    _sub?.close();
    final focus = _focus;
    // The page is gone: nothing on screen.
    scheduleMicrotask(() => focus.report(null));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
