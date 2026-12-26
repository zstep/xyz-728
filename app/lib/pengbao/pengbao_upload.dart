part of 'pengbao_service.dart';

class PengbaoUpload {
  PengbaoUpload(this.name, this.bytes);
  final String name;
  final Uint8List bytes;
  String? _id;
  String? _account;
  PengbaoUpload.saved(CloudTurn turn, Map<String, dynamic> saved)
    : name = saved['name'],
      bytes = Uint8List(0),
      _id = saved['id'],
      file = saved,
      _account = turn._owner;
  Map<String, dynamic>? file;
  String? error;
  bool get processing => _id != null && file == null;
  late final String mime = lookupMimeType(name, headerBytes: bytes) ?? 'application/octet-stream';
}

extension PengbaoUploads on PengbaoCloud {
  Future<void> upload(PengbaoUpload item, {void Function()? onProcessing, Future<void>? abort}) async {
    _check();
    if (item._account != null && item._account != account) throw const PengbaoFailure('附件属于其他账号');
    item._account = account;
    item.error = null;
    final image = _images.contains(item.mime);
    if (item._id == null) {
      final response = await _service._authorized(
        () =>
            http.AbortableMultipartRequest(
                'POST',
                Uri.parse('$_server/api/v1/files/?process=${!image}'),
                abortTrigger: abort,
              )
              ..files.add(
                http.MultipartFile.fromBytes(
                  'file',
                  item.bytes,
                  filename: item.name,
                  contentType: http.MediaType.parse(item.mime),
                ),
              ),
      );
      final result = _object(await _service._decode(response));
      _check();
      if (result['error'] != null || result['status'] == false) throw const PengbaoFailure('上传失败');
      item._id = _id(result['id']);
    }
    final id = item._id!;
    if (!image) {
      onProcessing?.call();
      // A lost status response can be retried without uploading a second copy.
      final response = await _service._authorized(
        () => http.AbortableRequest(
          'GET',
          Uri.parse('$_server/api/v1/files/$id/process/status?stream=true'),
          abortTrigger: abort,
        ),
      );
      if (response.statusCode != 200) {
        if (response.statusCode == 404) item._id = null;
        throw PengbaoService._failure(response.statusCode, await response.stream.bytesToString());
      }
      var completed = false;
      await for (final line in response.stream.transform(utf8.decoder).transform(const LineSplitter())) {
        _check();
        if (!line.startsWith('data:')) continue;
        final status = _object(jsonDecode(line.substring(5)))['status'];
        if (status == 'completed') {
          completed = true;
          break;
        }
        if (status == 'failed' || status == 'not_found') {
          item._id = null;
          throw const PengbaoFailure('文件处理失败');
        }
      }
      if (!completed) throw const PengbaoFailure('未确认处理结果');
    }
    _check();
    item.file = {
      'id': id,
      'type': image ? 'image' : 'file',
      'url': id,
      'status': 'uploaded',
      'name': item.name,
      'content_type': item.mime,
      'size': item.bytes.length,
      'file': {
        'id': id,
        'filename': item.name,
        'meta': {'content_type': item.mime, 'size': item.bytes.length},
      },
    };
  }
}

const _images = {'image/png', 'image/jpeg', 'image/gif', 'image/webp', 'image/bmp', 'image/avif'};

List<Map<String, dynamic>> messageFiles(Map<String, dynamic> node) =>
    (node['files'] as List? ?? const []).whereType<Map<String, dynamic>>().toList();

bool _image(Map file) => file['type'] == 'image' || _images.contains(file['content_type']);

Map<String, dynamic> _contextMessage(Map<String, dynamic> node) {
  final images = messageFiles(node).where(_image).where((file) => file['id'] != null);
  final content = node['content'];
  return {
    'role': node['role'],
    if (node['role'] == 'assistant' && node['output'] is List) 'output': node['output'],
    'content': images.isEmpty
        ? content
        : [
            if (content is List) ...content else {'type': 'text', 'text': content},
            for (final image in images)
              {
                'type': 'image_url',
                'image_url': {'url': '/api/v1/files/${_id(image['id'])}/content'},
              },
          ],
  };
}
