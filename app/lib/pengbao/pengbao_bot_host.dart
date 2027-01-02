// The desktop DS Bot Host behind the Bots tab: talks to the connected
// same-account desktop over its relay (`dsBot/call` + `dsBot/feed`), keeps the
// team, chats, tasks, memory and approvals cached per account and desktop
// device, and falls silent (keeping the last cache read-only) when it drops.

import 'dart:async';
import 'dart:io' show Platform;

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import 'pengbao_chat_cache.dart';
import 'pengbao_computer.dart';
import 'pengbao_relay.dart' show DesktopDevice;
import 'pengbao_service.dart'
    show CloudJson, PengbaoCloud;

enum PengbaoBotHostPhase { idle, connecting, ready, unavailable }

class PengbaoBotTask {
  const PengbaoBotTask({
    required this.id,
    required this.title,
    required this.status,
    required this.botId,
    required this.botName,
    this.sessionId,
    this.roomId,
    this.summary,
    this.error,
    required this.updatedAt,
  });

  final String id;
  final String title;
  final String status;
  final String botId;
  final String botName;
  final String? sessionId;
  final String? roomId;
  final String? summary;
  final String? error;
  final DateTime updatedAt;

  bool get running => const {'running', 'waiting_work', 'waiting_approval'}.contains(status);

  String get statusLabel => switch (status) {
    'running' => '进行中',
    'waiting_work' => '等待中',
    'waiting_approval' => '待审批',
    'completed' || 'done' => '已完成',
    'failed' => '失败',
    'interrupted' => '已中断',
    'stopped' || 'cancelled' => '已停止',
    _ => status.isEmpty ? '未知' : status,
  };

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'status': status,
    'botId': botId,
    'botName': botName,
    if (sessionId != null) 'sessionId': sessionId,
    if (roomId != null) 'roomId': roomId,
    if (summary != null) 'summary': summary,
    if (error != null) 'error': error,
    'updatedAt': updatedAt.millisecondsSinceEpoch,
  };

  factory PengbaoBotTask.fromJson(Map<String, dynamic> map) => PengbaoBotTask(
    id: map['id'] as String? ?? '',
    title: map['title'] as String? ?? '未命名任务',
    status: map['status'] as String? ?? '',
    botId: map['botId'] as String? ?? '',
    botName: map['botName'] as String? ?? '',
    sessionId: map['sessionId'] as String?,
    roomId: map['roomId'] as String?,
    summary: map['summary'] as String?,
    error: map['error'] as String?,
    updatedAt: DateTime.fromMillisecondsSinceEpoch((map['updatedAt'] as num?)?.toInt() ?? 0),
  );
}

class _HostFailure {
  const _HostFailure(this.message, {this.unavailable = false});
  final String message;
  final bool unavailable;
}

Map<String, dynamic>? _map(Object? value) => value is Map ? Map<String, dynamic>.from(value) : null;
List<Object?> _list(Object? value) => value is List ? value : const [];

int _ms(Object? value) {
  if (value is! num) return 0;
  final n = value.toInt();
  return n > 100000000000000 ? n ~/ 1000000 : n > 100000000000 ? n : n * 1000;
}

Map<String, Object?> _itemJson(DsBotItem item) => {
  'kind': item.kind.name,
  if (item.id != null) 'id': item.id,
  'text': item.text,
  if (item.time != null) 'time': item.time!.millisecondsSinceEpoch,
  if (item.botId != null) 'botId': item.botId,
  if (item.name != null) 'name': item.name,
  if (item.color != null) 'color': item.color,
  if (item.event != null) 'event': item.event,
  if (item.code != null) 'code': item.code,
  if (item.role != null) 'role': item.role,
  if (item.roomId != null) 'roomId': item.roomId,
  if (item.images != 0) 'images': item.images,
  if (item.duration != null) 'duration': item.duration!.inMilliseconds,
  if (item.live) 'live': true,
  if (item.whole != null) 'whole': {'length': item.whole!.length, 'file': item.whole!.file},
};

List<DsBotItem> _itemsFrom(Object? raw) => [
  for (final entry in _list(raw))
    if (entry is Map) DsBotItem.fromJson(Map<String, dynamic>.from(entry)),
];

List<PengbaoBotTask> _tasksFrom(CloudJson raw) {
  final out = <PengbaoBotTask>[];
  for (final entry in _list(raw['bots'])) {
    final bot = _map(entry);
    if (bot == null) continue;
    final botId = bot['id'] is String ? bot['id'] as String : '';
    final botName = bot['name'] is String ? bot['name'] as String : '';
    for (final entry in _list(bot['tasks'])) {
      final task = _map(entry);
      if (task == null) continue;
      final id = task['id'] is String ? task['id'] as String : '';
      if (id.isEmpty) continue;
      out.add(
        PengbaoBotTask(
          id: id,
          title: task['title'] is String ? task['title'] as String : '未命名任务',
          status: task['status'] is String ? task['status'] as String : '',
          botId: botId,
          botName: botName,
          sessionId: task['sessionId'] is String ? task['sessionId'] as String : null,
          roomId: task['roomId'] is String ? task['roomId'] as String : null,
          summary: task['summary'] is String ? task['summary'] as String : null,
          error: task['error'] is String ? task['error'] as String : null,
          updatedAt: DateTime.fromMillisecondsSinceEpoch(_ms(task['updatedAt'] ?? task['startedAt'] ?? task['createdAt'])),
        ),
      );
    }
  }
  out.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  return out;
}

class PengbaoBotHost extends ChangeNotifier {
  PengbaoBotHost(this.cloud, this.computer, {DsBotApi Function(DshClient client)? apiFactory})
    : _apiFactory = apiFactory ?? ((client) => DsBotApi(DsBotRpcTransport(client))) {
    computer.addListener(_onComputer);
    _loadCache();
    _onComputer();
  }

  final PengbaoCloud cloud;
  final PengbaoComputer computer;
  final DsBotApi Function(DshClient client) _apiFactory;

  DsBotApi? _api;
  DshClient? _client;
  DsBotFeed? _feed;
  StreamSubscription<DsBotFeedEvent>? _feedSub;
  Timer? _stateDebounce;
  int _gen = 0;
  bool _disposed = false;
  bool _feedConnected = false;

  PengbaoBotHostPhase _phase = PengbaoBotHostPhase.idle;
  String? _problem;
  DsBotHello? _hello;
  DsBotTeam? _team;
  DsBotLive _live = const DsBotLive();
  CloudJson? _stateRaw;
  int _revision = 0;
  List<PengbaoBotTask> _tasks = const [];
  final Set<String> _deliveredRequests = {};

  String? _deviceId;
  String? _deviceName;
  final Map<String, String> _avatars = {};
  final Map<String, String> _avatarRefs = {};

  String? _activeBotId;
  String? _activeRoomId;
  String? _activeSessionId;
  List<DsBotItem> _items = const [];
  Object? _cursor;
  final Map<String, StringBuffer> _streamAttempts = {};
  final ValueNotifier<String> _streamingText = ValueNotifier('');

  /// Chunks are buffered and published at most once per frame (32 ms) so a
  /// fast Bot stream does not cascade a rebuild for every delta.
  static const streamBatch = Duration(milliseconds: 32);
  Timer? _streamTimer;
  int? _persistedRevision;
  bool _loadingChat = false;
  bool _loadingOlder = false;
  bool _sending = false;
  String? _actionError;

  PengbaoChatCache? get _cache => PengbaoChatCache.instance;
  String get _acct => cloud.account;
  bool get _alive => !_disposed;

  PengbaoBotHostPhase get phase => _phase;
  String? get problem => _problem;
  DsBotHello? get hello => _hello;
  DsBotTeam? get team => _team;
  DsBotLive get live => _live;
  List<DsBotApproval> get approvals => _live.approvals;
  List<PengbaoBotTask> get tasks => _tasks;
  int get revision => _revision;
  CloudJson? get stateRaw => _stateRaw;
  bool get feedConnected => _feedConnected;
  bool wasDelivered(String requestId) => _deliveredRequests.contains(requestId);

  /// Raw call on the desktop DS Bot channel (phone-allowed endpoints only).
  Future<Object?> call(String endpoint, [Map<String, Object?> payload = const {}, Duration? timeout]) {
    final api = _api;
    if (api == null || !ready) {
      throw const DshCarrierLostException('电脑未连接');
    }
    return api.call(endpoint, payload, timeout);
  }

  /// Polls the team state again on the current Host.
  Future<void> refreshState() => _refreshState();

  /// Shared to-do items of a group chat from the latest state snapshot.
  List<Map<String, dynamic>> roomTodos(String roomId) {
    for (final entry in _list(_stateRaw?['rooms'])) {
      final room = _map(entry);
      if (room == null || room['id'] != roomId) continue;
      return [for (final item in _list(room['todos'])) if (item is Map) Map<String, dynamic>.from(item)];
    }
    return const [];
  }
  String? get deviceId => _deviceId;
  String? get deviceName => _deviceName;
  bool get hasCachedData => _team != null && _deviceId != null;
  bool get ready => _phase == PengbaoBotHostPhase.ready && computer.ready;
  bool get readOnly => (_team?.readOnly ?? _hello?.readOnly) != null;
  String? get readOnlyReason => _team?.readOnly ?? _hello?.readOnly;
  List<DsBot> get bots => _team?.bots ?? const [];
  List<DsBotRoom> get rooms => _team?.rooms ?? const [];

  String? get activeBotId => _activeBotId;
  String? get activeRoomId => _activeRoomId;
  DsBot? get activeBot => _team?.bot(_activeBotId);
  DsBotRoom? get activeRoom => _team?.room(_activeRoomId);
  String? get activeConversation => _activeRoomId != null
      ? 'room:$_activeRoomId'
      : _activeBotId != null
      ? 'bot:$_activeBotId'
      : null;
  String? get activeSessionId => _activeSessionId;
  List<DsBotItem> get items => _items;
  bool get loadingChat => _loadingChat;
  bool get loadingOlder => _loadingOlder;
  bool get hasOlder => _cursor != null;
  bool get sending => _sending;
  String? get actionError => _actionError;
  String get streamingText => _streamingText.value;
  ValueListenable<String> get streamingTextListenable => _streamingText;
  bool get streaming => _streamAttempts.isNotEmpty;

  void _syncStreamingText() {
    final next = _streamAttempts.values
        .map((part) => part.toString())
        .where((part) => part.isNotEmpty)
        .join('\n\n');
    if (_streamingText.value != next) _streamingText.value = next;
  }

  void _scheduleStreamSync() {
    if (_disposed) return;
    _streamTimer ??= Timer(streamBatch, () {
      _streamTimer = null;
      if (!_disposed) _syncStreamingText();
    });
  }

  void _cancelStreamSync() {
    _streamTimer?.cancel();
    _streamTimer = null;
  }

  void _resetStreamAttempts() {
    _cancelStreamSync();
    _streamAttempts.clear();
    _syncStreamingText();
  }

  DsBotQuestion? get activeQuestion {
    final team = _team;
    if (team == null || _activeRoomId != null) return null;
    final bot = team.bot(_activeBotId);
    if (bot == null) return null;
    return team.questions[_activeSessionId] ?? team.questionOf(bot);
  }

  String? avatarFor({String? botId, String? roomId}) => _avatars[roomId != null ? 'room:$roomId' : 'bot:$botId'];

  // ── Cache ────────────────────────────────────────────────────────────────

  void _loadCache() {
    final cache = _cache;
    if (cache == null) return;
    final device = cache.desktopBot(_acct, 'device');
    if (device != null && device['id'] is String && (device['id'] as String).isNotEmpty) {
      _deviceId = device['id'] as String;
      _deviceName = device['name'] is String ? device['name'] as String : null;
      final state = cache.desktopBot(_acct, 'state:$_deviceId');
      if (state != null) {
        _persistedRevision = state['revision'] is num ? (state['revision'] as num).toInt() : null;
        _applyState(state);
        final tasks = cache.desktopBot(_acct, 'tasks:$_deviceId');
        final rows = tasks?['items'];
        if (rows is List) {
          _tasks = [
            for (final row in rows)
              if (row is Map) PengbaoBotTask.fromJson(Map<String, dynamic>.from(row)),
          ];
        }
      }
    }
  }

  void _persistDevice() {
    final id = _deviceId;
    if (id == null) return;
    _cache?.saveDesktopBot(_acct, 'device', {'id': id, 'name': _deviceName ?? ''});
  }

  void _persistState(CloudJson raw) {
    final id = _deviceId;
    if (id == null) return;
    final unchanged = raw['unchanged'] == true;
    final revision = raw['revision'];
    if (!unchanged && revision is num) {
      final value = revision.toInt();
      if (value == _persistedRevision) return;
      _persistedRevision = value;
    }
    final cache = _cache;
    cache?.saveDesktopBot(_acct, 'state:$id', raw);
    cache?.saveDesktopBot(_acct, 'tasks:$id', {
      'items': [for (final task in _tasks) task.toJson()],
    });
  }

  String? _conversationCacheKey(String conversation) {
    final id = _deviceId;
    return id == null ? null : 'chat:$id:$conversation';
  }

  void _persistActive() {
    final conversation = activeConversation;
    if (conversation == null) return;
    final key = _conversationCacheKey(conversation);
    if (key == null) return;
    try {
      _cache?.saveDesktopBot(_acct, key, {
        'items': [for (final item in _items) _itemJson(item)],
        if (_cursor != null) 'cursor': _cursor,
        if (_activeSessionId != null) 'sessionId': _activeSessionId,
      });
    } on Object {
      // A non-JSON cursor only loses the cached page; the live chat is intact.
    }
  }

  List<DsBotItem> _cachedItems(String conversation) {
    final key = _conversationCacheKey(conversation);
    final cached = key == null ? null : _cache?.desktopBot(_acct, key);
    return _itemsFrom(cached?['items']);
  }

  DsBotMemoryView? cachedMemory({String? botId, String? roomId}) {
    final id = _deviceId;
    if (id == null) return null;
    final raw = _cache?.desktopBot(_acct, 'memory:$id:${_memoryTarget(botId, roomId)}');
    if (raw == null) return null;
    try {
      return DsBotMemoryView.fromJson(raw);
    } on Object {
      return null;
    }
  }

  // ── Desktop connection ───────────────────────────────────────────────────

  void _onComputer() {
    if (_disposed) return;
    final client = computer.client;
    final device = computer.device;
    if (device == null) {
      if (computer.local && (_deviceId != null || _team != null || _items.isNotEmpty)) {
        _switchDevice(null);
      }
    } else if (device.id != _deviceId) {
      _switchDevice(device);
    }
    if (computer.ready && client != null) {
      if (identical(client, _client)) return;
      unawaited(_attach(client, device));
      return;
    }
    if (_client != null || _api != null || _phase != PengbaoBotHostPhase.idle) {
      _detach();
    }
  }

  /// Switching to another computer (or back to this phone) drops the previous
  /// device's Bots, chats, tasks and stream state and restores the target
  /// device's cache read-only until it connects.
  void _switchDevice(DesktopDevice? device) {
    _gen++;
    _stateDebounce?.cancel();
    unawaited(_closeFeed());
    _api = null;
    _client = null;
    _hello = null;
    _phase = PengbaoBotHostPhase.idle;
    _problem = null;
    _actionError = null;
    _feedConnected = false;
    _sending = false;
    _loadingChat = false;
    _loadingOlder = false;
    _resetStreamAttempts();
    _deliveredRequests.clear();
    _persistedRevision = null;
    _team = null;
    _live = const DsBotLive();
    _stateRaw = null;
    _tasks = const [];
    _avatars.clear();
    _avatarRefs.clear();
    _items = const [];
    _cursor = null;
    _activeBotId = null;
    _activeRoomId = null;
    _activeSessionId = null;
    _deviceId = device?.id;
    _deviceName = device?.name;
    if (device != null) {
      final cache = _cache;
      final state = cache?.desktopBot(_acct, 'state:${device.id}');
      if (state != null) {
        _persistedRevision = state['revision'] is num ? (state['revision'] as num).toInt() : null;
        _applyState(state);
        final tasks = cache?.desktopBot(_acct, 'tasks:${device.id}');
        final rows = tasks?['items'];
        if (rows is List) {
          _tasks = [
            for (final row in rows)
              if (row is Map) PengbaoBotTask.fromJson(Map<String, dynamic>.from(row)),
          ];
        }
        _ensureSelection();
      }
    }
    if (_alive) notifyListeners();
  }

  Future<void> _attach(DshClient client, DesktopDevice? device) async {
    final gen = ++_gen;
    _stateDebounce?.cancel();
    await _closeFeed();
    _client = client;
    _phase = PengbaoBotHostPhase.connecting;
    _problem = null;
    _actionError = null;
    _hello = null;
    _feedConnected = false;
    _deviceId = device?.id ?? _deviceId;
    _deviceName = device?.name ?? _deviceName;
    if (device != null) _persistDevice();
    if (!_alive) return;
    notifyListeners();
    final api = _api = _apiFactory(client);
    try {
      final hello = await api.hello(client: 'pengbao-go', platform: Platform.operatingSystem);
      if (gen != _gen || !_alive) return;
      if (!hello.compatible) {
        _unavailable(gen, '桌面端 DS Bot 版本过旧，请更新桌面端后使用手机 Bot');
        return;
      }
      _hello = hello;
      await _readState(gen, api);
      if (gen != _gen || !_alive) return;
      final feed = _feed = api.feed();
      _feedSub = feed.events.listen((event) {
        if (gen == _gen && !_disposed) _onFeed(event, gen);
      });
      feed.start();
      _phase = PengbaoBotHostPhase.ready;
      _problem = null;
      _ensureSelection();
      notifyListeners();
      unawaited(_refreshAvatars(gen));
      if (activeConversation != null) unawaited(_refreshChat(gen));
    } on Object catch (error) {
      if (gen != _gen || !_alive) return;
      final failure = _classify(error);
      if (failure.unavailable) {
        _unavailable(gen, failure.message);
      } else {
        _phase = PengbaoBotHostPhase.idle;
        _problem = failure.message;
        notifyListeners();
      }
    }
  }

  void _unavailable(int gen, String message) {
    if (gen != _gen || !_alive) return;
    _phase = PengbaoBotHostPhase.unavailable;
    _problem = message;
    _api = null;
    _feed = null;
    _feedSub = null;
    notifyListeners();
  }

  void _detach() {
    _gen++;
    _stateDebounce?.cancel();
    unawaited(_closeFeed());
    _api = null;
    _client = null;
    _hello = null;
    _phase = PengbaoBotHostPhase.idle;
    _problem = null;
    _actionError = null;
    _feedConnected = false;
    _resetStreamAttempts();
    _sending = false;
    _loadingChat = false;
    _loadingOlder = false;
    final device = computer.device;
    if (device != null) {
      _deviceId = device.id;
      _deviceName = device.name;
    }
    if (_alive) notifyListeners();
  }

  Future<void> _closeFeed() async {
    final sub = _feedSub;
    final feed = _feed;
    _feedSub = null;
    _feed = null;
    await sub?.cancel();
    await feed?.close();
  }

  void _ensureSelection() {
    final team = _team;
    if (team == null) return;
    if (_activeRoomId != null && team.room(_activeRoomId) == null) _activeRoomId = null;
    if (_activeBotId != null && team.bot(_activeBotId) == null) _activeBotId = null;
    if (_activeRoomId == null && _activeBotId == null) {
      final main = team.mainBotIds.firstOrNull ?? team.bots.firstOrNull?.id;
      if (main != null) _activeBotId = main;
    }
    if (_activeBotId != null) {
      _activeSessionId ??= team.bot(_activeBotId)?.sessionId ?? _activeBotId;
    }
  }

  _HostFailure _classify(Object error) {
    if (error is DshRemoteException) {
      switch (error.code) {
        case 'gateway/invocation-unavailable':
          return const _HostFailure('桌面端未安装或未启用 DS Bot，已使用手机 Bot', unavailable: true);
        case 'METHOD_NOT_ALLOWED':
          return const _HostFailure('桌面端版本过旧，暂不支持 Bot 协同，已使用手机 Bot', unavailable: true);
        case 'bot/read-only':
          return const _HostFailure('桌面团队当前为只读，请先在桌面端结束占用');
        case 'bot/refused':
          return _HostFailure(error.message.isEmpty ? '桌面端拒绝了此操作' : '桌面端拒绝了此操作：${error.message}');
        case 'bot/not-found':
          return const _HostFailure('桌面端未找到该 Bot 或会话');
        case 'bot/stale':
          return const _HostFailure('桌面端内容已更新，请重试');
        case 'bot/unsupported':
          return const _HostFailure('桌面端不支持此操作');
        case 'bot/invalid':
          return const _HostFailure('请求内容不符合桌面端要求');
        case 'bot/unavailable':
          return const _HostFailure('桌面端当前无法完成此操作');
      }
      return const _HostFailure('桌面端未完成此操作，请重试');
    }
    if (error is DshHttpException) {
      if (error.statusCode == 404) {
        return const _HostFailure('桌面端未安装或未启用 DS Bot，已使用手机 Bot', unavailable: true);
      }
      if (error.statusCode == 401 || error.statusCode == 403) {
        return const _HostFailure('桌面端拒绝了访问');
      }
      return _HostFailure('桌面端未完成此操作（${error.statusCode}）');
    }
    if (error is DshCarrierLostException || error is DshTransportException) {
      return const _HostFailure('与桌面的连接已断开');
    }
    if (error is DshProtocolException) {
      return const _HostFailure('桌面端返回了无法识别的数据');
    }
    return const _HostFailure('操作未完成，请重试');
  }

  // ── State and feed ───────────────────────────────────────────────────────

  Future<void> _readState(int gen, DsBotApi api) async {
    final raw = await api.call('state', {'locale': 'zh-CN', 'avatars': 'ref'});
    if (gen != _gen || !_alive) return;
    final map = _map(raw);
    if (map == null) throw const DshProtocolException('DS Bot state is not an object');
    _applyState(map);
    _persistState(map);
    _ensureSelection();
    notifyListeners();
  }

  void _applyState(CloudJson raw) {
    final state = DsBotState.fromJson(raw);
    if (state.team != null) _team = state.team;
    final unchanged = raw['unchanged'] == true;
    if (!unchanged || raw['revision'] is num) {
      _revision = state.revision;
    }
    _live = state.live;
    // A live-only answer must not erase the last full team snapshot.
    if (!unchanged && raw['bots'] is List) _stateRaw = raw;
    _tasks = _tasksFrom(_stateRaw ?? raw);
  }

  void _scheduleStateRefresh() {
    _stateDebounce?.cancel();
    _stateDebounce = Timer(const Duration(milliseconds: 150), () => unawaited(_refreshState()));
  }

  Future<void> _refreshState() async {
    final gen = _gen;
    final api = _api;
    if (api == null || !ready) return;
    try {
      await _readState(gen, api);
      unawaited(_refreshAvatars(gen));
    } on Object catch (error) {
      if (gen != _gen || !_alive) return;
      _actionError = _classify(error).message;
      notifyListeners();
    }
  }

  void _onFeed(DsBotFeedEvent event, int gen) {
    if (gen != _gen) return;
    switch (event) {
      case DsBotFeedHello():
        _feedConnected = true;
        _resetStreamAttempts();
        _scheduleStateRefresh();
      case DsBotFeedRevision():
        _scheduleStateRefresh();
      case DsBotFeedLive():
        _scheduleStateRefresh();
      case DsBotFeedMessage():
        _feedMessage(event);
      case DsBotFeedStream():
        _feedStream(event);
      case DsBotFeedRoom(:final roomId):
        if (_activeRoomId == roomId) unawaited(_refreshChat(gen, quiet: true));
        _scheduleStateRefresh();
      case DsBotFeedNotice():
        _scheduleStateRefresh();
      case DsBotFeedLost():
        _feedConnected = false;
        notifyListeners();
      case DsBotFeedOther():
        break;
    }
  }

  bool _matchesActive({String? botId, String? sessionId}) {
    if (_activeRoomId != null) {
      return (sessionId != null && (sessionId == _activeRoomId || sessionId == _activeSessionId)) ||
          (botId != null && botId.isNotEmpty && botId == _activeRoomId);
    }
    final activeBot = _activeBotId;
    if (activeBot == null) return false;
    return botId == activeBot ||
        (sessionId != null && (sessionId == _activeSessionId || sessionId == activeBot));
  }

  void _feedMessage(DsBotFeedMessage event) {
    final requestId = event.item.requestId;
    if (requestId != null && requestId.isNotEmpty && _deliveredRequests.add(requestId)) {
      notifyListeners();
    }
    if (!_matchesActive(botId: event.botId, sessionId: event.sessionId)) return;
    final item = event.item;
    if (_items.any((old) => item.sameAs(old))) return;
    if (item.kind == DsBotItemKind.user) {
      final local = _items.indexWhere(
        (old) => old.kind == DsBotItemKind.user && old.text == item.text && (old.id?.startsWith('local:') ?? false),
      );
      if (local >= 0) {
        _items = [..._items]..[local] = item;
        _persistActive();
        notifyListeners();
        return;
      }
    }
    if (item.kind == DsBotItemKind.bot) {
      final duplicate = _items.lastOrNull;
      if (duplicate != null &&
          duplicate.kind == DsBotItemKind.bot &&
          duplicate.text == item.text &&
          duplicate.time == item.time) {
        return;
      }
    }
    _items = [..._items, item];
    _persistActive();
    notifyListeners();
  }

  void _feedStream(DsBotFeedStream event) {
    final session = event.sessionId;
    final matches = _matchesActive(botId: event.botId, sessionId: session) ||
        (session.isNotEmpty && session == _activeSessionId);
    if (!matches) return;
    final attempt = event.attemptId.isEmpty ? 'default' : event.attemptId;
    final wasStreaming = streaming;
    if (event.phase == 'start') {
      _streamAttempts[attempt] = StringBuffer();
    } else if (event.phase == 'end') {
      _streamAttempts.remove(attempt);
    } else if (event.text != null) {
      (_streamAttempts[attempt] ??= StringBuffer()).write(event.text!);
    } else {
      return;
    }
    if (wasStreaming != streaming || event.phase == 'end' || event.phase == 'start') {
      // Start/end are rare boundaries: publish them at once so the stop
      // control and the settled bubble do not wait a frame.
      _cancelStreamSync();
      _syncStreamingText();
      if (wasStreaming != streaming) notifyListeners();
      return;
    }
    _scheduleStreamSync();
  }

  Future<void> _refreshAvatars(int gen) async {
    final api = _api;
    final team = _team;
    if (api == null || team == null) return;
    final wanted = <String, Map<String, Object?>>{};
    for (final bot in team.bots) {
      if (bot.imageRef != null && _avatarRefs['bot:${bot.id}'] != bot.imageRef) {
        wanted['bot:${bot.id}'] = {'botId': bot.id};
      }
    }
    for (final entry in _list(_stateRaw?['rooms'])) {
      final room = _map(entry);
      if (room == null) continue;
      final avatar = _map(room['avatar']);
      final ref = avatar?['imageRef'];
      final id = room['id'];
      if (id is String && ref is String && _avatarRefs['room:$id'] != ref) {
        wanted['room:$id'] = {'roomId': id};
      }
    }
    if (wanted.isEmpty) return;
    var changed = false;
    for (final entry in wanted.entries) {
      try {
        final raw = await api.call('avatar', entry.value);
        if (gen != _gen || !_alive) return;
        final map = _map(raw);
        final image = map?['image'];
        if (image is String && image.isNotEmpty) {
          _avatars[entry.key] = image;
          final ref = map?['ref'];
          _avatarRefs[entry.key] = ref is String ? ref : 'inline';
          changed = true;
        }
      } on Object {
        // A missing profile photo never blocks the Bot list.
      }
    }
    if (changed && _alive) notifyListeners();
  }

  // ── Conversations ────────────────────────────────────────────────────────

  Future<void> selectBot(String botId) async {
    _activeBotId = botId;
    _activeRoomId = null;
    _activeSessionId = _team?.bot(botId)?.sessionId ?? botId;
    _actionError = null;
    _resetStreamAttempts();
    _loadCachedActive();
    notifyListeners();
    if (ready) await _refreshChat(_gen);
  }

  Future<void> selectRoom(String roomId) async {
    _activeRoomId = roomId;
    _activeBotId = null;
    _activeSessionId = roomId;
    _actionError = null;
    _resetStreamAttempts();
    _loadCachedActive();
    notifyListeners();
    if (ready) await _refreshChat(_gen);
  }

  void _loadCachedActive() {
    final conversation = activeConversation;
    if (conversation == null) {
      _items = const [];
      _cursor = null;
      return;
    }
    final key = _conversationCacheKey(conversation);
    final cached = key == null ? null : _cache?.desktopBot(_acct, key);
    _items = _itemsFrom(cached?['items']);
    _cursor = cached?['cursor'];
    final session = cached?['sessionId'];
    if (session is String && session.isNotEmpty) _activeSessionId = session;
    _loadingChat = false;
    _loadingOlder = false;
  }

  Future<void> _refreshChat(int gen, {bool quiet = false}) async {
    final api = _api;
    final conversation = activeConversation;
    if (api == null || conversation == null) return;
    if (!quiet) {
      _loadingChat = true;
      notifyListeners();
    }
    try {
      final raw = _activeRoomId != null
          ? await api.call('room-chat', {'roomId': _activeRoomId})
          : await api.call('chat', {'botId': _activeBotId});
      if (gen != _gen || !_alive || activeConversation != conversation) return;
      final map = _map(raw);
      if (map == null) throw const DshProtocolException('DS Bot chat page is not an object');
      _items = _itemsFrom(map['items']);
      _cursor = map['cursor'];
      final session = map['sessionId'];
      if (session is String && session.isNotEmpty) {
        _activeSessionId = session;
      } else {
        _activeSessionId ??= _activeRoomId ?? _team?.bot(_activeBotId)?.sessionId ?? _activeBotId;
      }
      _loadingChat = false;
      _actionError = null;
      _persistActive();
      notifyListeners();
    } on Object catch (error) {
      if (gen != _gen || !_alive || activeConversation != conversation) return;
      _loadingChat = false;
      _actionError = _classify(error).message;
      notifyListeners();
    }
  }

  Future<void> loadOlder() async {
    final api = _api;
    final conversation = activeConversation;
    if (api == null || conversation == null || _cursor == null || _loadingOlder || !ready) return;
    _loadingOlder = true;
    notifyListeners();
    final gen = _gen;
    try {
      final raw = _activeRoomId != null
          ? await api.call('room-chat', {'roomId': _activeRoomId, 'cursor': _cursor})
          : await api.call('chat', {'botId': _activeBotId, 'cursor': _cursor});
      if (gen != _gen || !_alive || activeConversation != conversation) return;
      final map = _map(raw);
      if (map == null) throw const DshProtocolException('DS Bot chat page is not an object');
      final older = _itemsFrom(map['items']);
      final merged = [...older, ..._items];
      _items = merged;
      _cursor = map['cursor'];
      _loadingOlder = false;
      _persistActive();
      notifyListeners();
    } on Object catch (error) {
      if (gen != _gen || !_alive) return;
      _loadingOlder = false;
      _actionError = _classify(error).message;
      notifyListeners();
    }
  }

  Future<bool> send(String text, {String? requestId}) async {
    final api = _api;
    final conversation = activeConversation;
    final trimmed = text.trim();
    if (api == null || conversation == null || !ready || trimmed.isEmpty || _sending) return false;
    final target = _activeSessionId ?? _activeRoomId ?? _activeBotId;
    if (target == null) return false;
    requestId ??= const Uuid().v4();
    final local = DsBotItem(
      kind: DsBotItemKind.user,
      id: 'local:$requestId',
      text: trimmed,
      time: DateTime.now(),
    );
    _items = [..._items, local];
    _sending = true;
    _actionError = null;
    notifyListeners();
    final gen = _gen;
    try {
      final result = await api.call(
        'send',
        {'sessionId': target, 'text': trimmed, 'requestId': requestId},
        const Duration(seconds: 40),
      );
      if (gen != _gen || !_alive) return false;
      if (result != true) throw const DshProtocolException('DS Bot send was not confirmed');
      _sending = false;
      _persistActive();
      notifyListeners();
      return true;
    } on Object catch (error) {
      if (gen != _gen || !_alive) return false;
      _sending = false;
      _items = [
        for (final item in _items)
          if (item.id != local.id) item,
      ];
      _actionError = _classify(error).message;
      notifyListeners();
      return false;
    }
  }

  Future<void> stopActive() async {
    final api = _api;
    if (api == null || !ready) return;
    try {
      if (_activeRoomId != null) {
        await api.call('stop-room-work', {'roomId': _activeRoomId});
      } else if (_activeBotId != null) {
        await api.call('stop-chat', {'botId': _activeBotId});
      }
    } on Object catch (error) {
      if (!_alive) return;
      _actionError = _classify(error).message;
      notifyListeners();
    }
  }

  Future<void> stopMemberWork(String roomId, String botId) async {
    final api = _api;
    if (api == null || !ready) return;
    try {
      await api.call('stop-member-work', {'roomId': roomId, 'botId': botId});
    } on Object catch (error) {
      if (!_alive) return;
      _actionError = _classify(error).message;
      notifyListeners();
    }
  }

  // ── Approvals, questions, memory ─────────────────────────────────────────

  Future<bool> answerApproval(String id, {required bool allow}) async {
    final api = _api;
    if (api == null || !ready) return false;
    try {
      await api.call('approval-answer', {'id': id, 'choice': allow ? 'allow' : 'reject'});
      _actionError = null;
      _scheduleStateRefresh();
      return true;
    } on Object catch (error) {
      if (!_alive) return false;
      _actionError = _classify(error).message;
      notifyListeners();
      return false;
    }
  }

  Future<bool> answerQuestion(DsBotQuestion question, {List<String> selected = const [], String? custom}) async {
    final api = _api;
    final sessionId = _activeSessionId ?? _activeBotId;
    if (api == null || !ready || sessionId == null) return false;
    try {
      await api.call('answer-question', {
        'sessionId': sessionId,
        'questionId': question.id,
        'answer': {'selected': selected, 'custom': ?custom},
      });
      _actionError = null;
      _scheduleStateRefresh();
      return true;
    } on Object catch (error) {
      if (!_alive) return false;
      _actionError = _classify(error).message;
      notifyListeners();
      return false;
    }
  }

  Future<bool> dismissQuestion() async {
    final api = _api;
    final sessionId = _activeSessionId ?? _activeBotId;
    if (api == null || !ready || sessionId == null) return false;
    try {
      await api.call('dismiss-question', {'sessionId': sessionId});
      _actionError = null;
      _scheduleStateRefresh();
      return true;
    } on Object catch (error) {
      if (!_alive) return false;
      _actionError = _classify(error).message;
      notifyListeners();
      return false;
    }
  }

  String _memoryTarget(String? botId, String? roomId) => roomId != null ? 'room:$roomId' : 'bot:${botId ?? ''}';

  Map<String, Object?> _memoryPayload(String? botId, String? roomId) =>
      roomId != null ? {'roomId': roomId} : {'botId': botId ?? ''};

  Future<DsBotMemoryView?> loadMemory({String? botId, String? roomId}) async {
    final target = _memoryTarget(botId, roomId);
    final api = _api;
    if (api == null || !ready) return cachedMemory(botId: botId, roomId: roomId);
    try {
      final raw = await api.call('memory-view', _memoryPayload(botId, roomId));
      if (!_alive) return null;
      final map = _map(raw);
      if (map == null) throw const DshProtocolException('memory-view is not an object');
      final view = DsBotMemoryView.fromJson(map);
      final id = _deviceId;
      if (id != null) _cache?.saveDesktopBot(_acct, 'memory:$id:$target', map);
      notifyListeners();
      return view;
    } on Object catch (error) {
      if (!_alive) return null;
      _actionError = _classify(error).message;
      notifyListeners();
      return cachedMemory(botId: botId, roomId: roomId);
    }
  }

  Future<DsBotMemoryView?> addMemory(String text, {String? botId, String? roomId}) =>
      _memoryWrite('memory-add', {..._memoryPayload(botId, roomId), 'text': text}, botId, roomId);

  Future<DsBotMemoryView?> editMemory(
    DsBotMemoryEntry entry,
    String next, {
    String? botId,
    String? roomId,
  }) => _memoryWrite('memory-edit', {
    ..._memoryPayload(botId, roomId),
    'scope': entry.scope,
    'topic': entry.topic,
    'text': entry.text,
    'next': next,
  }, botId, roomId);

  Future<DsBotMemoryView?> forgetMemory(DsBotMemoryEntry entry, {String? botId, String? roomId}) =>
      _memoryWrite('memory-forget', {
        ..._memoryPayload(botId, roomId),
        'scope': entry.scope,
        'topic': entry.topic,
        'text': entry.text,
      }, botId, roomId);

  Future<DsBotMemoryView?> _memoryWrite(
    String endpoint,
    Map<String, Object?> payload,
    String? botId,
    String? roomId,
  ) async {
    final api = _api;
    if (api == null || !ready) return null;
    try {
      final raw = await api.call(endpoint, payload);
      if (!_alive) return null;
      final map = _map(raw);
      if (map == null) throw DshProtocolException('$endpoint is not an object');
      final view = DsBotMemoryView.fromJson(map);
      final id = _deviceId;
      if (id != null) {
        _cache?.saveDesktopBot(_acct, 'memory:$id:${_memoryTarget(botId, roomId)}', map);
      }
      _actionError = null;
      notifyListeners();
      return view;
    } on Object catch (error) {
      if (!_alive) return null;
      _actionError = _classify(error).message;
      notifyListeners();
      return null;
    }
  }

  // ── Creating Bots and groups ─────────────────────────────────────────────

  Future<DsBot?> createBot({required String name, String? role, String? color, String? model}) async {
    final api = _api;
    if (api == null || !ready) return null;
    try {
      final raw = await api.call('create-bot', {
        'name': name,
        'role': ?role,
        'color': ?color,
        'model': ?model,
      });
      if (!_alive) return null;
      final map = _map(raw);
      if (map == null) throw const DshProtocolException('create-bot is not an object');
      final bot = DsBot.fromJson(map);
      await _refreshState();
      if (!_alive) return bot;
      if (bot.id.isNotEmpty) await selectBot(bot.id);
      return bot;
    } on Object catch (error) {
      if (!_alive) return null;
      _actionError = _classify(error).message;
      notifyListeners();
      return null;
    }
  }

  Future<DsBotRoom?> createRoom({required List<String> members, String? name, String? admin}) async {
    final api = _api;
    if (api == null || !ready) return null;
    if (members.length < 2) {
      _actionError = '群聊至少需要两个 Bot';
      notifyListeners();
      return null;
    }
    try {
      final raw = await api.call('create-room', {
        'members': members,
        'name': ?name,
        'admin': admin ?? members.first,
        'greet': true,
      });
      if (!_alive) return null;
      final map = _map(raw);
      if (map == null) throw const DshProtocolException('create-room is not an object');
      final room = DsBotRoom.fromJson(map);
      await _refreshState();
      if (!_alive) return room;
      if (room.id.isNotEmpty) await selectRoom(room.id);
      return room;
    } on Object catch (error) {
      if (!_alive) return null;
      _actionError = _classify(error).message;
      notifyListeners();
      return null;
    }
  }

  /// Cached items for an offline read-only view of a desktop conversation.
  List<DsBotItem> cachedItems(String conversation) => _cachedItems(conversation);

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _gen++;
    computer.removeListener(_onComputer);
    _stateDebounce?.cancel();
    _stateDebounce = null;
    _cancelStreamSync();
    unawaited(_closeFeed());
    _api = null;
    _client = null;
    _streamingText.dispose();
    super.dispose();
  }
}
