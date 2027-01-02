part of 'pengbao_service.dart';

String _deviceName(Object? value) => value is String && value.trim().isNotEmpty ? value : throw _invalid;

/// Session lists and message histories above this size are encoded/decoded on
/// a background isolate; the encrypted storage call stays on the platform
/// channel, so credentials and history keep the same storage and format.
const _deviceCacheLargeBytes = 24 * 1024;

Object? _decodeDeviceCacheJson(String raw) {
  try {
    return jsonDecode(raw);
  } on FormatException {
    return null;
  }
}

Future<Object?> _parseDeviceCacheJson(String raw) async {
  if (raw.length < _deviceCacheLargeBytes) return _decodeDeviceCacheJson(raw);
  return Isolate.run(() => _decodeDeviceCacheJson(raw));
}

Future<String> _encodeDeviceCacheJson(Object? value) async {
  if (pengbaoJsonBytesEstimate(value, cap: _deviceCacheLargeBytes) < _deviceCacheLargeBytes) {
    return jsonEncode(value);
  }
  return Isolate.run(() => jsonEncode(value));
}

extension PengbaoDevices on PengbaoCloud {
  String get _last => 'pengbao.device.${Uri.parse(_server).host}.$account';
  static const _thisPhone = 'this-phone';

  String get _knownKey => 'pengbao.desktop.$account.known';
  String _sessionsKey(String deviceId) => 'pengbao.desktop.$account.device.$deviceId.sessions';
  String _messageIndexKey(String deviceId) => 'pengbao.desktop.$account.device.$deviceId.messages';
  String _messageKey(String deviceId, String sessionId) =>
      'pengbao.desktop.$account.device.$deviceId.message.$sessionId';

  Future<List<DesktopDevice>> _knownDevices() async {
    final raw = await _service._storage.read(key: _knownKey);
    _check();
    if (raw == null) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return [
        for (final row in decoded)
          if (row is Map && row['id'] is String && row['name'] is String)
            DesktopDevice(id: row['id'] as String, name: row['name'] as String, online: false),
      ];
    } on FormatException {
      return const [];
    }
  }

  Future<void> _saveKnown(List<DesktopDevice> devices) async {
    _check();
    await _service._storage.write(
      key: _knownKey,
      value: jsonEncode([
        for (final device in devices) {'id': device.id, 'name': device.name},
      ]),
    );
    _check();
  }

  // [preferred] is the computer this account picked before, or the only one online.
  Future<({List<DesktopDevice> devices, DesktopDevice? preferred, bool local})> devices() async {
    _check();
    final data = await _service._json('/api/v1/desktop/devices');
    final rows = data['devices'];
    if (rows is! List) throw _invalid;
    final merged = <String, DesktopDevice>{};
    for (final row in rows) {
      if (row is! Map) throw _invalid;
      final id = _id(row['id']);
      final name = _deviceName(row['name']);
      final online = row['online'] is bool ? row['online'] as bool : true;
      merged[id] = DesktopDevice(id: id, name: name, online: online);
    }
    for (final old in await _knownDevices()) {
      merged.putIfAbsent(old.id, () => old.copyWith(online: false));
    }
    final all = merged.values.toList();
    final online = all.where((device) => device.online).toList();
    final last = await _service._storage.read(key: _last);
    _check();
    final preferred = last == null && online.length == 1 ? online.single : online.firstWhereOrNull((d) => d.id == last);
    await _saveKnown(all);
    return (devices: all, preferred: preferred, local: last == _thisPhone);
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

  Future<List<SessionSummary>> cachedSessions(String deviceId) async {
    _check();
    final raw = await _service._storage.read(key: _sessionsKey(deviceId));
    _check();
    if (raw == null) return const [];
    final decoded = await _parseDeviceCacheJson(raw);
    _check();
    if (decoded is! List) return const [];
    return [
      for (final row in decoded)
        if (row is Map) SessionSummary.fromJson(row),
    ];
  }

  Future<void> cacheSessions(String deviceId, List<SessionSummary> rows) async {
    _check();
    final encoded = await _encodeDeviceCacheJson([for (final row in rows) _sessionJson(row)]);
    _check();
    await _service._storage.write(key: _sessionsKey(deviceId), value: encoded);
    _check();
  }

  Future<List<CloudJson>> cachedMessages(String deviceId, String sessionId) async {
    _check();
    final raw = await _service._storage.read(key: _messageKey(deviceId, sessionId));
    _check();
    if (raw == null) return const [];
    final decoded = await _parseDeviceCacheJson(raw);
    _check();
    if (decoded is! List) return const [];
    return [
      for (final row in decoded)
        if (row is Map) Map<String, dynamic>.from(row),
    ];
  }

  Future<void> cacheMessages(String deviceId, String sessionId, List<CloudJson> messages) async {
    _check();
    final indexKey = _messageIndexKey(deviceId);
    var ids = _service._deviceMessageIndex[indexKey];
    if (ids == null) {
      ids = <String>{};
      final indexRaw = await _service._storage.read(key: indexKey);
      _check();
      if (indexRaw != null) {
        try {
          final decoded = jsonDecode(indexRaw);
          if (decoded is List) ids.addAll(decoded.whereType<String>());
        } on FormatException {
          // A damaged index only loses cache cleanup; the messages themselves stay readable.
        }
      }
      _service._deviceMessageIndex[indexKey] = ids;
    }
    final encoded = await _encodeDeviceCacheJson(messages);
    _check();
    final added = !ids.contains(sessionId);
    await _service._storage.write(key: _messageKey(deviceId, sessionId), value: encoded);
    if (added) {
      await _service._storage.write(key: indexKey, value: jsonEncode([...ids, sessionId]));
      ids.add(sessionId);
    }
    _check();
  }

  static bool _isDefault(Map<String, Object?> raw) => raw.isEmpty;

  static Map<String, Object?> _sessionJson(SessionSummary row) => _isDefault(row.raw)
      ? {
          'sessionId': row.sessionId,
          'updatedAt': row.updatedAt.millisecondsSinceEpoch,
          'running': row.running,
          'blank': row.blank,
          'agentAvailable': row.agentAvailable,
          if (row.cwd != null) 'cwd': row.cwd,
          if (row.parentSessionId != null) 'parentSessionId': row.parentSessionId,
          if (row.origin != null) 'origin': row.origin,
          'projections': {'asOfSeq': row.projections.asOfSeq, 'values': row.projections.values},
        }
      : row.raw;
}

/// Device session caches are per account. Switching accounts or signing out
/// removes the previous account's cached devices, session lists and messages.
extension PengbaoDeviceCache on PengbaoService {
  static const _accountKey = 'pengbao.desktop.account';

  static List<String> _stringList(Object? raw) {
    if (raw is! String) return const [];
    try {
      final decoded = jsonDecode(raw);
      return decoded is List ? decoded.whereType<String>().toList() : const [];
    } on FormatException {
      return const [];
    }
  }

  Future<void> _deleteAccountCache(String account) async {
    _deviceMessageIndex.removeWhere((key, _) => key.startsWith('pengbao.desktop.$account.'));
    final devices = <String>{};
    final known = await _storage.read(key: 'pengbao.desktop.$account.known');
    if (known != null) {
      try {
        final decoded = jsonDecode(known);
        if (decoded is List) {
          for (final row in decoded) {
            if (row is Map && row['id'] is String) devices.add(row['id'] as String);
          }
        }
      } on FormatException {
        // A damaged known-device list cannot name its cached devices.
      }
    }
    final last = await _storage.read(key: 'pengbao.device.${Uri.parse(_server).host}.$account');
    if (last != null && last.isNotEmpty && last != 'this-phone') devices.add(last);
    for (final id in devices) {
      final index = await _storage.read(key: 'pengbao.desktop.$account.device.$id.messages');
      for (final sessionId in _stringList(index)) {
        await _storage.delete(key: 'pengbao.desktop.$account.device.$id.message.$sessionId');
      }
      await _storage.delete(key: 'pengbao.desktop.$account.device.$id.sessions');
      await _storage.delete(key: 'pengbao.desktop.$account.device.$id.messages');
    }
    await _storage.delete(key: 'pengbao.desktop.$account.known');
    await _storage.delete(key: 'pengbao.device.${Uri.parse(_server).host}.$account');
  }

  Future<void> rememberDeviceAccount(String account) async {
    final previous = await _storage.read(key: _accountKey);
    if (previous != null && previous != account) {
      PengbaoChatCache.instance?.clearAccount(previous);
      await _deleteAccountCache(previous);
    }
    if (previous != account) await _storage.write(key: _accountKey, value: account);
  }

  Future<void> clearDeviceCache() async {
    final account = await _storage.read(key: _accountKey);
    if (account == null) return;
    await _deleteAccountCache(account);
    await _storage.delete(key: _accountKey);
  }
}
