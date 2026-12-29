// 设置 › 语音: the 朗读 voice and the cloud recognizer for 语音输入 when it
// isn't DeepSeek's.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../secrets/secure_storage.dart';

/// The 朗读 voice: 海星 (stella, the default) or 暗潮 (tide).
@immutable
class SpeechVoiceSettings {
  const SpeechVoiceSettings({this.voice = 'stella'});
  final String voice;

  SpeechVoiceSettings copyWith({String? voice}) => SpeechVoiceSettings(voice: voice ?? this.voice);
}

class SpeechVoiceSettingsController extends Notifier<SpeechVoiceSettings?> {
  static const _key = 'speech_voice_v1';
  late Future<void> _loaded;

  @override
  SpeechVoiceSettings? build() {
    _loaded = _load();
    return null;
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      final json = raw == null ? null : jsonDecode(raw);
      final voice = json is Map && json['voice'] is String ? json['voice'] as String : 'stella';
      if (ref.mounted) state = SpeechVoiceSettings(voice: voice);
    } on Object {
      if (ref.mounted) state = const SpeechVoiceSettings();
    }
  }

  Future<SpeechVoiceSettings> ready() async {
    await _loaded;
    return state ?? const SpeechVoiceSettings();
  }

  Future<void> setVoice(String voice) async {
    await _loaded;
    if (!ref.mounted) return;
    state = SpeechVoiceSettings(voice: voice);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode({'voice': voice}));
  }
}

final speechVoiceSettingsProvider = NotifierProvider<SpeechVoiceSettingsController, SpeechVoiceSettings?>(
  SpeechVoiceSettingsController.new,
);

// ── Cloud recognizer ───────────────────────────────────────────────────────

/// An OpenAI-compatible `/audio/transcriptions` service (OpenAI's Whisper,
/// SiliconFlow's SenseVoice, Groq, most self-hosted Whisper servers).
class CloudAsrSettings {
  const CloudAsrSettings({this.base = '', this.key = '', this.model = ''});

  final String base;
  final String key;
  final String model;

  bool get configured => base.trim().isNotEmpty && model.trim().isNotEmpty;

  CloudAsrSettings copyWith({String? base, String? key, String? model}) =>
      CloudAsrSettings(base: base ?? this.base, key: key ?? this.key, model: model ?? this.model);
}

class CloudAsrController extends Notifier<CloudAsrSettings> {
  static const _plainKey = 'speech_asr_cloud_v1';
  static const _secretKey = 'speech_asr_cloud_key';
  static const _secure = AppSecureStorage();
  late Future<void> _loaded;

  @override
  CloudAsrSettings build() {
    _loaded = _load();
    return const CloudAsrSettings();
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_plainKey);
      final json = raw == null ? null : jsonDecode(raw);
      var next = CloudAsrSettings(
        base: json is Map && json['base'] is String ? json['base'] as String : '',
        model: json is Map && json['model'] is String ? json['model'] as String : '',
      );
      try {
        next = next.copyWith(key: await _secure.read(key: _secretKey) ?? '');
      } on Object {
        // No keystore here: no key, nothing else lost.
      }
      if (ref.mounted) state = next;
    } on Object {
      // Unreadable: empty for this run.
    }
  }

  Future<CloudAsrSettings> ready() async {
    await _loaded;
    return state;
  }

  Future<void> update(CloudAsrSettings next) async {
    await _loaded;
    if (!ref.mounted) return;
    final before = state;
    state = next;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_plainKey, jsonEncode({'base': next.base.trim(), 'model': next.model.trim()}));
    if (before.key != next.key) {
      try {
        await _secure.write(key: _secretKey, value: next.key.trim());
      } on Object {
        // Kept for this run only.
      }
    }
  }
}

final cloudAsrProvider = NotifierProvider<CloudAsrController, CloudAsrSettings>(CloudAsrController.new);
