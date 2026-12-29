// Dictation into a chat page's composer, as DSH's own chat sets it up; an
// external agent's chat uses the same.

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../pengbao/pengbao_voice.dart';
import '../../../speech/voice_cloud.dart';
import '../../../state/account_state.dart';
import '../../../state/android_features.dart';
import '../../../state/connection_state.dart';
import '../../../state/hosts_state.dart' show HostKind, activeHostProvider;
import '../../../state/voice_model_state.dart';
import '../../../state/voice_settings.dart';
import '../../../state/voice_state.dart';
import '../../../usage/usage_stats.dart';
import '../../pengbao/pengbao_session.dart';
import 'voice_controller.dart';

/// Dictation into [input]: the voice settings' recognizer and the voice model
/// of the on-device engine on 本机.
/// It follows a model download or deletion and the Remote recognizer opt-in
/// for as long as the page's [ref] lives. Make it in initState, not on first
/// use: [mounted] is the page's own.
VoiceInputController chatVoiceInput(WidgetRef ref, TextEditingController input, bool Function() mounted) {
  final session = ref.context.getInheritedWidgetOfExactType<PengbaoSession>();
  if (session != null) {
    return VoiceInputController(
      input: input,
      bridge: ref.read(voiceBridgeProvider),
      client: () => null,
      inputOwner: () => mounted() ? ref.read(activeHostProvider) : null,
      mode: () async => VoiceMode.cloud,
      cloud: (_) async => PengbaoRecognizer(session.cloud),
      cloudLikely: () => true,
    );
  }
  final voice = VoiceInputController(
    input: input,
    bridge: ref.read(voiceBridgeProvider),
    allowRemote: ref.read(voiceSettingsProvider.notifier).allowsRemote,
    mode: () async {
      final mode = await ref.read(voiceSettingsProvider.notifier).ready();
      return mounted() && ref.read(harmonyLocalVoiceProvider) ? voiceModeOnHarmonyLocal(mode) : mode;
    },
    harmony: () => ref.read(operatingSystemProvider) == 'ohos',
    cloud: (mode) => ref.read(voiceCloudProvider)(mode),
    cloudLikely: () => ref.read(voiceCloudLikelyProvider)(),
    signedIn: () => ref.read(accountProvider).signedIn,
    // The voice model lives in the on-device engine: it counts for that host only.
    modelReady: () =>
        mounted() &&
        (ref.read(passiveActiveConnectionProvider)?.isLocal ?? false) &&
        ref.read(voiceModelProvider).status == VoiceModelStatus.ready,
    // The capability probe is async and can finish after this page is gone.
    client: () => mounted() ? ref.read(passiveActiveConnectionProvider)?.client : null,
    inputOwner: () => mounted() ? ref.read(activeHostProvider) : null,
    onRecognized: () {
      if (mounted()) ref.read(usageStatsProvider.notifier).count(UsageCount.voice);
    },
  );
  // A download or deletion changes capabilities without replacing the host.
  ref.listenManual(voiceModelProvider.select((s) => s.status == VoiceModelStatus.ready), (_, _) {
    if (mounted() && (ref.read(passiveActiveConnectionProvider)?.isLocal ?? false)) {
      unawaited(voice.refreshAfterModelChange());
    }
  });
  // Opting into a Remote recognizer can make the microphone available.
  ref.listenManual(voiceSettingsProvider, (_, _) {
    if (mounted() && ref.read(passiveActiveConnectionProvider)?.kind == HostKind.relay) {
      unawaited(voice.refreshAfterModelChange());
    }
  });
  return voice;
}
