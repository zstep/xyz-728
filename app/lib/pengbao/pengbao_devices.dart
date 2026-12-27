part of 'pengbao_service.dart';

extension PengbaoDevices on PengbaoCloud {
  String get _last => 'pengbao.device.${Uri.parse(_server).host}.$account';
  static const _thisPhone = 'this-phone';

  // [preferred] is the computer this account picked before, or the only one online.
  Future<({List<DesktopDevice> online, DesktopDevice? preferred, bool local})> devices() async {
    _check();
    final data = await _service._json('/api/v1/desktop/devices');
    final rows = data['devices'];
    if (rows is! List) throw _invalid;
    final online = [for (final row in rows) (id: _id(row['id']), name: _text(row['name']))];
    final last = await _service._storage.read(key: _last);
    _check();
    final preferred = last == null && online.length == 1 ? online.single : online.firstWhereOrNull((d) => d.id == last);
    return (online: online, preferred: preferred, local: last == _thisPhone);
  }

  Future<void> rememberDevice(String? id) => _service._storage.write(key: _last, value: id ?? _thisPhone);

  Future<void> connect(PengbaoRelay relay) async {
    _check();
    _service.disconnect();
    _service._relay = relay;
    final uri = Uri.parse(_server).replace(scheme: 'wss', path: '/api/v1/desktop/relay');
    final socket = await _service.socket(uri.toString());
    if (_service._relay != relay) {
      unawaited(socket.close());
      throw const PengbaoFailure('连接已取消');
    }
    await relay.attach(socket, _service._access!);
    _check();
    if (relay.connected) await rememberDevice(relay.device.id);
  }
}
