// 伙伴悬浮窗 (Android): reuses the shared out-of-app overlay and the
// companion renderer, with the overlay permission requested only when the
// person turns it on.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../companion/companion_float.dart';
import '../../companion/companion_state.dart';
import '../../l10n/l10n.dart';
import '../../pets/overlay_channel.dart';
import '../../pets/pet_prefs.dart';
import '../common/risk_notice.dart';
import '../phone/restricted_settings_guide.dart';
import '../settings/settings_widgets.dart';
import '../theme/app_icons.dart';

/// 「悬浮窗显示她」 switch. Nothing without the native side (tests, desktop, iOS).
class CompanionOverlaySwitch extends ConsumerStatefulWidget {
  const CompanionOverlaySwitch({super.key});

  @override
  ConsumerState<CompanionOverlaySwitch> createState() => _CompanionOverlaySwitchState();
}

class _CompanionOverlaySwitchState extends ConsumerState<CompanionOverlaySwitch> {
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: () => unawaited(ref.read(petOverlayProvider.notifier).refresh()));
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  static String _why(L10n l10n, String reason) => switch (reason) {
    'companion_runtime_missing' => l10n.botsPetOverlayNoPack,
    'companion_runtime_incomplete' ||
    'companion_runtime_mismatch' ||
    'companion_missing_index' ||
    'companion_bad_index' ||
    'companion_no_model' ||
    'companion_missing_model' ||
    'companion_bad_model' ||
    'companion_bad_moc' ||
    'companion_moc_version' ||
    'companion_bad_reference' ||
    'companion_missing_reference' ||
    'companion_missing_texture' ||
    'companion_missing_file' ||
    'companion_bad_json' ||
    'companion_unsafe_path' ||
    'companion_too_large' ||
    'companion_changed' => l10n.botsPetOverlayPackBroken,
    _ => l10n.botsPetOverlayUnavailable,
  };

  Future<void> _toggle(PetOverlayStatus s, bool on) async {
    final overlay = ref.read(petOverlayProvider.notifier);
    if (!on) {
      await overlay.turnOff();
      return;
    }
    if (!s.permission.usable && !await confirmRisk(context, RiskNotices.petOverlay)) return;
    if (!mounted) return;
    await ref.read(petPrefsProvider.notifier).setOverlayRenderer(PetOverlayRenderer.companion);
    await overlay.turnOn();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final s = ref.watch(petOverlayProvider);
    if (!s.native || s.ios) return const SizedBox.shrink();
    final availability = ref.watch(companionFloatAvailabilityProvider);
    final running = ref.watch(companionFloatProvider);
    final name = ref.watch(companionNameProvider);
    final selected = ref.watch(petPrefsProvider.select((p) => p.overlayRenderer)) == PetOverlayRenderer.companion;
    final available = availability is AsyncData<String?> && availability.value == null;
    final reason = availability.hasError ? 'companion_storage' : availability.asData?.value ?? running.problem;
    final refused = s.refused || (s.enabled && !s.permission.usable);
    final on = selected && s.working;
    final failed = selected && reason == null && s.companionFallback && !running.loading;
    final String? subtitle;
    if (refused) {
      subtitle = l10n.botsPetNotAuthorized;
    } else if (availability.isLoading || running.loading) {
      subtitle = l10n.botsPetOverlayLoading;
    } else if (reason != null) {
      subtitle = _why(l10n, reason);
    } else if (failed) {
      subtitle = l10n.botsPetOverlayFallback;
    } else {
      subtitle = l10n.companionOverlayHint;
    }
    return SettingsSwitchTile(
      tinted: false,
      icon: AppIcons.companionRoom,
      title: name == null ? l10n.companionOverlayTitle : l10n.botsPetOverlayCompanionNamed(name),
      subtitle: subtitle,
      value: on,
      onChanged: available ? (v) => unawaited(_toggle(s, v)) : null,
    );
  }
}

/// 「一直显示」 while she is floating.
class CompanionOverlayAlwaysShow extends ConsumerWidget {
  const CompanionOverlayAlwaysShow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(petOverlayProvider);
    final prefs = ref.watch(petPrefsProvider);
    if (!s.native || s.ios || prefs.overlayRenderer != PetOverlayRenderer.companion || !s.working) {
      return const SizedBox.shrink();
    }
    final l10n = context.l10n;
    return SettingsSegmentTile<bool>(
      tinted: false,
      icon: AppIcons.pin,
      title: l10n.botsPetDisplayWhen,
      segments: [PillSegment(false, l10n.botsPetWhenActive), PillSegment(true, l10n.botsPetAlways)],
      selected: s.alwaysShow,
      onChanged: (v) => unawaited(ref.read(petOverlayProvider.notifier).setAlwaysShow(v)),
    );
  }
}

/// 「闲着时变淡」 while she is floating.
class CompanionOverlayFade extends ConsumerWidget {
  const CompanionOverlayFade({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(petOverlayProvider);
    final prefs = ref.watch(petPrefsProvider);
    if (!s.native || s.ios || prefs.overlayRenderer != PetOverlayRenderer.companion || !s.working) {
      return const SizedBox.shrink();
    }
    final l10n = context.l10n;
    return SettingsSwitchTile(
      tinted: false,
      icon: AppIcons.preview,
      title: l10n.botsPetFadeIdle,
      subtitle: l10n.botsPetFadeIdleHint,
      value: prefs.fade,
      onChanged: (v) => unawaited(ref.read(petPrefsProvider.notifier).setFade(v)),
    );
  }
}

/// 「取景」: full body or half body while floating.
class CompanionOverlayFraming extends ConsumerWidget {
  const CompanionOverlayFraming({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(petOverlayProvider);
    if (!s.native || s.ios) return const SizedBox.shrink();
    final prefs = ref.watch(petPrefsProvider);
    if (prefs.overlayRenderer != PetOverlayRenderer.companion || !s.working) return const SizedBox.shrink();
    final l10n = context.l10n;
    return SettingsSegmentTile<PetOverlayFraming>(
      tinted: false,
      icon: AppIcons.fullscreen,
      title: l10n.botsPetOverlayFraming,
      subtitle: l10n.botsPetOverlayFramingHint,
      segments: [
        PillSegment(PetOverlayFraming.full, l10n.botsPetOverlayFramingFull),
        PillSegment(PetOverlayFraming.half, l10n.botsPetOverlayFramingHalf),
      ],
      selected: PetOverlayFraming.of(prefs),
      onChanged: (framing) =>
          unawaited(ref.read(petPrefsProvider.notifier).setOverlayFraming(zoom: framing.zoom, y: framing.y)),
    );
  }
}

/// Android 13+ restricted-settings help when the overlay switch was refused.
class CompanionOverlayRestricted extends ConsumerWidget {
  const CompanionOverlayRestricted({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(petOverlayProvider);
    final prefs = ref.watch(petPrefsProvider);
    if (!s.native || s.ios || prefs.overlayRenderer != PetOverlayRenderer.companion) {
      return const SizedBox.shrink();
    }
    final restricted = s.refused && s.sdk >= 33 && s.permission != PetOverlayPermission.blocked;
    if (!restricted) return const SizedBox.shrink();
    final l10n = context.l10n;
    return SettingsTile(
      tinted: false,
      icon: AppIcons.warning,
      title: l10n.botsPetSwitchDisabled,
      value: Text(l10n.botsPetRestrictedSettings),
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => const RestrictedSettingsGuidePage(target: RestrictedTarget.overlay)),
      ),
    );
  }
}

/// 「今天不再显示」 while snoozed.
class CompanionOverlaySnooze extends ConsumerWidget {
  const CompanionOverlaySnooze({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(petOverlayProvider);
    final prefs = ref.watch(petPrefsProvider);
    if (!s.native || s.ios || prefs.overlayRenderer != PetOverlayRenderer.companion || !s.working || !s.snoozed) {
      return const SizedBox.shrink();
    }
    final l10n = context.l10n;
    return SettingsTile(
      tinted: false,
      icon: AppIcons.expired,
      title: l10n.botsPetHiddenToday,
      value: Text(l10n.botsPetRestore),
      chevron: false,
      onTap: () => unawaited(ref.read(petOverlayProvider.notifier).unsnooze()),
    );
  }
}

/// Retry after the native companion renderer fell back and reported a problem.
class CompanionOverlayRetry extends ConsumerWidget {
  const CompanionOverlayRetry({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(petOverlayProvider);
    final prefs = ref.watch(petPrefsProvider);
    final running = ref.watch(companionFloatProvider);
    if (!s.native ||
        s.ios ||
        prefs.overlayRenderer != PetOverlayRenderer.companion ||
        !s.companionFallback ||
        running.loading) {
      return const SizedBox.shrink();
    }
    final l10n = context.l10n;
    return SettingsTile(
      tinted: false,
      icon: AppIcons.refresh,
      title: l10n.commonRetry,
      chevron: false,
      onTap: () => unawaited(ref.read(companionFloatProvider.notifier).retry()),
    );
  }
}
