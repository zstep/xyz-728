part of 'pengbao_service.dart';

typedef PengbaoClip = ({String mime, Uint8List bytes});

extension PengbaoAudio on PengbaoCloud {
  Future<CloudJson> _audioConfig(String kind, Future<void>? abort) async {
    _check();
    final config = _object(await _service._request('/api/config', abort: abort));
    _check();
    final audio = config['audio'];
    if (audio is! Map || audio[kind] is! CloudJson) throw const PengbaoFailure('网页端未提供语音配置');
    return audio[kind];
  }

  Future<String> transcribe(Uint8List wav, {Future<void>? abort}) async {
    final config = await _audioConfig('stt', abort);
    // An empty engine selects the server's own recognizer.
    if (!config.containsKey('engine')) throw const PengbaoFailure('请先在网页端配置语音识别');
    _check();
    final response = await _service._authorized(
      () =>
          http.AbortableMultipartRequest('POST', Uri.parse('$_server/api/v1/audio/transcriptions'), abortTrigger: abort)
            ..files.add(
              http.MultipartFile.fromBytes(
                'file',
                wav,
                filename: 'speech.wav',
                contentType: http.MediaType('audio', 'wav'),
              ),
            ),
    );
    final result = _object(await _service._decode(response));
    _check();
    final text = result['text'];
    if (text is! String || text.trim().isEmpty) throw const PengbaoFailure('未识别到语音');
    return text.trim();
  }

  Future<PengbaoClip> speak(String text, {Future<void>? abort}) async {
    final config = await _audioConfig('tts', abort);
    if (config['engine'] is! String || (config['engine'] as String).isEmpty) throw const PengbaoFailure('请先在网页端配置朗读模型');
    _check();
    final response = await _service._authorized(
      () => http.AbortableRequest('POST', Uri.parse('$_server/api/v1/audio/speech'), abortTrigger: abort)
        ..headers['Content-Type'] = 'application/json'
        ..body = jsonEncode({'input': text, 'voice': ?config['voice']}),
    );
    if (response.statusCode != 200) {
      throw PengbaoService._failure(response.statusCode, await response.stream.bytesToString());
    }
    final mime = response.headers['content-type']?.split(';').first;
    if (mime != 'audio/wav' && mime != 'audio/mpeg') throw const PengbaoFailure('不支持网页端返回的音频格式');
    final bytes = await _limited(response.stream, 16 * 1024 * 1024, const PengbaoFailure('朗读内容过长，请分段朗读'));
    _check();
    if (bytes.isEmpty) throw const PengbaoFailure('未收到朗读音频');
    return (mime: mime!, bytes: bytes);
  }
}
