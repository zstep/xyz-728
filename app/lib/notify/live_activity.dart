// The live activity shown by the system (Android promoted notification / iOS
// ActivityKit): driven by the generic session state — conversations that run,
// requests waiting on the person and the conversation on screen.

import 'package:flutter/foundation.dart';

import '../l10n/l10n.dart';
import '../state/hosts_state.dart';
import '../state/run_activity.dart';
import 'chat_alerts.dart' show alertTitle;

enum LiveKind { running, waiting, done, failed }

@immutable
class LiveTarget {
  const LiveTarget(this.host, this.sessionId);
  final HostRef host;
  final String sessionId;

  Map<String, Object?> toMap() => {'host': host.encode(), 'sessionId': sessionId};

  @override
  bool operator ==(Object other) => other is LiveTarget && other.host == host && other.sessionId == sessionId;

  @override
  int get hashCode => Object.hash(host, sessionId);

  @override
  String toString() => 'LiveTarget(${host.kind.name}:${host.id}/$sessionId)';
}

@immutable
class LiveRun {
  const LiveRun(this.host, this.sessionId, {this.subagent = false, String? root, this.since, this.title})
    : root = root ?? sessionId;
  final HostRef host;
  final String sessionId;
  final bool subagent;
  final String root;
  final DateTime? since;
  final String? title;

  String get id => '${host.kind.name}:${host.id}|$sessionId|${subagent ? 'sub' : 'root'}';

  @override
  bool operator ==(Object other) =>
      other is LiveRun &&
      other.host == host &&
      other.sessionId == sessionId &&
      other.subagent == subagent &&
      other.root == root &&
      other.since == since &&
      other.title == title;

  @override
  int get hashCode => Object.hash(host, sessionId, subagent, root, since, title);
}

@immutable
class LivePending {
  const LivePending({
    required this.host,
    required this.sessionId,
    required this.key,
    this.question = false,
    this.approvable = true,
    this.syntheticKey = false,
    this.detail,
  });

  final HostRef host;
  final String sessionId;
  final String key;
  final bool question;
  final bool approvable;
  final bool syntheticKey;
  final String? detail;

  String? get realEventId => syntheticKey || key.isEmpty ? null : key;
  String get id => '${host.kind.name}:${host.id}|$sessionId|$key';
  LiveTarget get target => LiveTarget(host, sessionId);

  @override
  bool operator ==(Object other) =>
      other is LivePending &&
      other.host == host &&
      other.sessionId == sessionId &&
      other.key == key &&
      other.question == question &&
      other.approvable == approvable &&
      other.syntheticKey == syntheticKey &&
      other.detail == detail;

  @override
  int get hashCode => Object.hash(host, sessionId, key, question, approvable, syntheticKey, detail);
}

@immutable
class LiveFocus {
  const LiveFocus({
    required this.host,
    required this.sessionId,
    this.title,
    this.activity,
    this.compacting = false,
    this.waitingKey,
    this.waitingQuestion = false,
    this.waitingApprovable = true,
  });

  final HostRef host;
  final String sessionId;
  final String? title;
  final ActivityKind? activity;
  final bool compacting;
  final String? waitingKey;
  final bool waitingQuestion;
  final bool waitingApprovable;

  LiveTarget get target => LiveTarget(host, sessionId);

  @override
  bool operator ==(Object other) =>
      other is LiveFocus &&
      other.host == host &&
      other.sessionId == sessionId &&
      other.title == title &&
      other.activity == activity &&
      other.compacting == compacting &&
      other.waitingKey == waitingKey &&
      other.waitingQuestion == waitingQuestion &&
      other.waitingApprovable == waitingApprovable;

  @override
  int get hashCode =>
      Object.hash(host, sessionId, title, activity, compacting, waitingKey, waitingQuestion, waitingApprovable);
}

@immutable
class LiveSignals {
  const LiveSignals({this.focus, this.runs = const [], this.pending = const []});
  final LiveFocus? focus;
  final List<LiveRun> runs;
  final List<LivePending> pending;
}

/// What the live activity says. Equal values are not pushed again.
@immutable
class LiveActivity {
  const LiveActivity({
    required this.kind,
    required this.title,
    required this.text,
    required this.chip,
    required this.publicText,
    required this.mood,
    this.since,
    this.target,
    this.focusChip,
    this.eventId,
    this.requestId,
    this.approveLabel,
    this.declineLabel,
    this.hasActiveRuns,
    this.badgeCount,
  });

  final LiveKind kind;
  final String title;
  final String text;
  final String chip;
  final String? focusChip;
  final String publicText;

  /// Kept in the wire shape the native activity reads; a generic state name.
  final String mood;
  final DateTime? since;
  final LiveTarget? target;
  final String? eventId;
  final String? requestId;
  final String? approveLabel;
  final String? declineLabel;
  final bool? hasActiveRuns;
  final int? badgeCount;

  Map<String, Object?> toMap() => {
    'kind': kind.name,
    'title': title,
    'text': text,
    'chip': chip,
    'publicText': publicText,
    'mood': mood,
    'sinceMs': ?since?.millisecondsSinceEpoch,
    if (target case final target?) ...target.toMap(),
    'eventId': ?eventId,
    'focusChip': ?focusChip,
    'requestId': ?requestId,
    'approveLabel': ?approveLabel,
    'declineLabel': ?declineLabel,
    'hasActiveRuns': ?hasActiveRuns,
    'badgeCount': ?badgeCount,
  };

  @override
  bool operator ==(Object other) =>
      other is LiveActivity &&
      other.kind == kind &&
      other.title == title &&
      other.text == text &&
      other.chip == chip &&
      other.focusChip == focusChip &&
      other.publicText == publicText &&
      other.mood == mood &&
      other.since == since &&
      other.target == target &&
      other.eventId == eventId &&
      other.requestId == requestId &&
      other.approveLabel == approveLabel &&
      other.declineLabel == declineLabel &&
      other.hasActiveRuns == hasActiveRuns &&
      other.badgeCount == badgeCount;

  @override
  int get hashCode => Object.hash(
    kind,
    title,
    text,
    chip,
    focusChip,
    publicText,
    mood,
    since,
    target,
    eventId,
    requestId,
    approveLabel,
    declineLabel,
    hasActiveRuns,
    badgeCount,
  );

  @override
  String toString() => 'LiveActivity(${kind.name} "$title" · $text)';
}

/// The activity for [signals]; null when nothing runs or waits.
LiveActivity? liveActivityOf({
  required LiveSignals signals,
  required bool foreground,
  Map<LiveTarget, String> titles = const {},
  bool showDone = true,
  bool showFailed = true,
}) {
  final l10n = appL10n;
  final runs = signals.runs;
  final pending = signals.pending;
  final focus = signals.focus;
  final roots = {for (final r in runs) LiveTarget(r.host, r.root)};
  LiveTarget? targetOf(LiveRun r) => LiveTarget(r.host, r.root);

  String titleFor(LiveTarget target) {
    var title = titles[target];
    for (final r in runs) {
      final candidate = r.title;
      if (r.host == target.host && r.root == target.sessionId && candidate != null && candidate.trim().isNotEmpty) {
        title = candidate;
        break;
      }
    }
    final focusedTitle = focus?.title;
    if (focus?.target == target && focusedTitle != null && focusedTitle.trim().isNotEmpty) title = focusedTitle;
    return alertTitle(title);
  }

  DateTime? started(LiveTarget t) {
    DateTime? first;
    for (final r in runs) {
      final since = r.since;
      if (r.host != t.host || r.root != t.sessionId || since == null) continue;
      if (first == null || since.isBefore(first)) first = since;
    }
    return first;
  }

  int badgeFor(LiveKind kind) => switch (kind) {
    LiveKind.done || LiveKind.failed => roots.length.clamp(0, 99),
    LiveKind.waiting => (pending.length - 1).clamp(0, 99),
    LiveKind.running => (roots.length - 1).clamp(0, 99),
  };

  String counted(String line) => roots.length > 1 ? '$line · ${l10n.liveRunsCount(roots.length)}' : line;

  LiveTarget fallbackTarget() {
    if (focus != null) return focus.target;
    if (roots.isNotEmpty) return roots.first;
    return pending.first.target;
  }

  LiveTarget? runningTarget() {
    if (roots.isEmpty) return null;
    if (focus != null && roots.contains(focus.target)) return focus.target;
    LiveRun? recent;
    for (final r in runs) {
      if (r.subagent) continue;
      if (recent == null || (r.since != null && (recent.since == null || r.since!.isAfter(recent.since!)))) {
        recent = r;
      }
    }
    return recent != null ? targetOf(recent) : roots.first;
  }

  LiveActivity make(
    LiveKind kind,
    LiveTarget target,
    String text,
    String chip,
    String focusChip,
    String publicText, {
    String? eventId,
    String? requestId,
  }) => LiveActivity(
    kind: kind,
    title: titleFor(target),
    text: text,
    chip: chip,
    focusChip: focusChip,
    publicText: publicText,
    mood: switch (kind) {
      LiveKind.running => 'working',
      LiveKind.waiting => 'notification',
      LiveKind.done => 'attention',
      LiveKind.failed => 'error',
    },
    since: kind == LiveKind.running || kind == LiveKind.waiting ? started(target) : null,
    target: target,
    eventId: eventId,
    requestId: requestId,
    approveLabel: requestId != null ? l10n.liveApprove : null,
    declineLabel: requestId != null ? l10n.liveDecline : null,
    hasActiveRuns: roots.isNotEmpty,
    badgeCount: badgeFor(kind),
  );

  if (pending.isNotEmpty) {
    final request = pending.firstWhere((p) => p.target == fallbackTarget(), orElse: () => pending.first);
    final question = request.question;
    final realEventId = request.realEventId;
    final requestId = !question && request.approvable ? realEventId : null;
    final detail = request.detail;
    final line = detail != null && detail.isNotEmpty
        ? detail
        : (question ? l10n.commonWaitingAnswer : l10n.commonWaitingApproval);
    return make(
      LiveKind.waiting,
      request.target,
      counted(line),
      question ? l10n.liveChipQuestion : l10n.liveChipApproval,
      question ? l10n.liveFocusChipQuestion : l10n.liveFocusChipApproval,
      l10n.livePublicWaiting,
      eventId: realEventId,
      requestId: requestId,
    );
  }

  if (runs.isNotEmpty) {
    final target = runningTarget()!;
    final waitingFocus = focus != null && focus.target == target && focus.waitingKey != null;
    final focusActivity = focus?.activity;
    final (text, chip, focusChip) = focusActivity == ActivityKind.writing || focusActivity == ActivityKind.tool
        ? (l10n.liveWorking, l10n.liveChipWorking, l10n.liveFocusChipWorking)
        : focusActivity == ActivityKind.compaction || (focus?.compacting ?? false)
        ? (l10n.liveSweeping, l10n.liveChipSweeping, l10n.liveFocusChipSweeping)
        : (l10n.liveThinking, l10n.liveChipThinking, l10n.liveFocusChipThinking);
    if (waitingFocus && foreground) return null;
    return make(LiveKind.running, target, counted(text), chip, focusChip, l10n.livePublicRunning);
  }
  return null;
}

/// Remembers titles from [runs] and then the current [focus], newest last,
/// keeping at most [max].
void learnLiveTitles(Map<LiveTarget, String> titles, List<LiveRun> runs, {LiveFocus? focus, int max = 32}) {
  for (final r in runs) {
    final title = r.title;
    if (title == null || title.trim().isEmpty) continue;
    final key = LiveTarget(r.host, r.root);
    titles.remove(key);
    titles[key] = title;
  }
  final focusedTitle = focus?.title;
  if (focus != null && focusedTitle != null && focusedTitle.trim().isNotEmpty) {
    titles.remove(focus.target);
    titles[focus.target] = focusedTitle;
  }
  while (titles.length > max) {
    titles.remove(titles.keys.first);
  }
}
