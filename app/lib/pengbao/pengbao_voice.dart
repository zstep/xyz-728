import 'dart:async';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../plugins/native/native_platform.dart';
import '../voice/voice_bridge.dart';
import 'pengbao_service.dart';

class PengbaoVoice {
  PengbaoVoice(this.cloud, {VoiceBridge? recorder, NativeMediaPlatform? player})
    : _recorder = recorder ?? MethodChannelVoiceBridge(),
      _player = player ?? MethodNativeMediaPlatform();

  final PengbaoCloud cloud;
  final VoiceBridge _recorder;
  final NativeMediaPlatform _player;
  final _cancel = Completer<void>();
  final _finish = Completer<bool>();
  bool recording = false;
  bool playing = false;

  void finish() {
    if (!_finish.isCompleted) _finish.complete(true);
  }

  void cancel() {
    if (!_finish.isCompleted) _finish.complete(false);
    if (!_cancel.isCompleted) _cancel.complete();
  }

  Future<String?> dictate(void Function() changed) async {
    if (await _recorder.requestPermission() != VoicePermission.granted) throw const PengbaoFailure('请允许麦克风权限');
    if (_cancel.isCompleted) return null;
    final subscription = _recorder.events.listen(
      (event) {
        if (event is VoiceLimit) finish();
        if (event is VoiceError && !_finish.isCompleted) _finish.complete(false);
      },
      onError: (Object _) {
        if (!_finish.isCompleted) _finish.complete(false);
      },
    );
    try {
      await _recorder.startRecorder(maxSeconds: 60);
      recording = true;
      changed();
      if (!await _finish.future) {
        await _recorder.cancel();
        if (!_cancel.isCompleted) throw const PengbaoFailure('录音失败，请检查麦克风权限');
        return null;
      }
      final bytes = await _recorder.stop();
      recording = false;
      changed();
      if (_cancel.isCompleted) return null;
      if (bytes == null || bytes.isEmpty) throw const PengbaoFailure('未录到语音');
      return await cloud.transcribe(bytes, abort: _cancel.future);
    } finally {
      await subscription.cancel();
    }
  }

  Future<void> read(String text, void Function() changed) async {
    final clip = await cloud.speak(text, abort: _cancel.future);
    if (_cancel.isCompleted) return;
    final id = const Uuid().v4().replaceAll('-', '');
    final args = {'owner': id, 'lease': id, 'generation': 1, 'pluginTitle': '鹏宝 AI'};
    final directory = Directory('${(await getTemporaryDirectory()).path}/native-media/$id');
    final subscription = _player.events.listen(
      (value) {
        if (value is! Map || value['owner'] != id || _finish.isCompleted) return;
        switch (value['kind']) {
          case 'audio.error':
            _finish.complete(false);
          case 'owner.revoked':
          case 'audio.stopped':
          case 'audio.ended':
            finish();
        }
      },
      onError: (Object _) {
        if (!_finish.isCompleted) _finish.complete(false);
      },
    );
    try {
      await directory.create(recursive: true);
      final file = await File('${directory.path}/clip').writeAsBytes(clip.bytes, flush: true);
      if (_cancel.isCompleted) return;
      await _player.call('activate', args);
      if (_cancel.isCompleted) return;
      await _player.call('play', {...args, 'privatePath': file.path, 'contentType': clip.mime});
      playing = true;
      changed();
      if (!await _finish.future && !_cancel.isCompleted) throw const PengbaoFailure('设备无法播放朗读音频');
    } finally {
      try {
        await _player.call('disposeOwner', args);
        if (await directory.exists()) await directory.delete(recursive: true);
      } finally {
        await subscription.cancel();
      }
    }
  }
}
