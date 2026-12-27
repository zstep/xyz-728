import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/foundation.dart';

import 'pengbao_relay.dart';
import 'pengbao_service.dart';

class PengbaoComputer extends ChangeNotifier {
  PengbaoComputer(this.cloud);
  final PengbaoCloud cloud;
  List<DesktopDevice> devices = [];
  PengbaoRelay? _relay;
  DshClient? _client;
  StreamSubscription<DshEvent>? _events;
  List<SessionSummary> sessions = [];
  String? active;
  final messages = <CloudJson>[];
  String partial = '';
  String? problem;
  String? notice;
  bool local = false;
  bool running = false;
  bool loading = false;
  bool _disposed = false;
  bool get ready => _client != null && _relay?.connected == true;
  DesktopDevice? get device => _relay?.device;
  bool get pending => device != null && !ready;

  Future<void> discover({bool auto = false}) async {
    final found = await cloud.devices();
    if (_disposed) return;
    devices = found.online;
    notice = devices.isEmpty ? '没有在线电脑' : '选择要连接的电脑';
    notifyListeners();
    // With nothing to connect to, this phone talks to Pengbao itself.
    if (found.local || devices.isEmpty) {
      local = true;
    } else if (auto && found.preferred != null) {
      unawaited(connect(found.preferred!));
    }
    notifyListeners();
  }

  void _reset() {
    final relay = _relay;
    _relay = null;
    unawaited(_events?.cancel());
    _events = null;
    unawaited(_client?.close());
    unawaited(relay?.close());
    _client = null;
    sessions = [];
    messages.clear();
    partial = '';
    problem = active = null;
    running = loading = false;
  }

  Future<void> switchToLocal() async {
    _reset();
    local = true;
    notifyListeners();
    await cloud.rememberDevice(null);
  }

  Future<void> connect(DesktopDevice target) async {
    _reset();
    local = false;
    final relay = _relay = PengbaoRelay(target);
    notifyListeners();
    unawaited(
      relay.disconnected.then((reason) {
        if (_relay != relay) return;
        _reset();
        notice = reason;
        notifyListeners();
      }),
    );
    try {
      await cloud.connect(relay);
      if (_relay != relay) return;
      final client = await DshClient.connectCarrier(relay);
      if (_relay != relay) {
        await client.close();
        return;
      }
      _client = client;
      await refresh();
    } catch (_) {
      if (_relay != relay) return;
      _reset();
      notice = '连接失败，请检查桌面授权后重试';
      notifyListeners();
    }
  }

  Future<void> _request(Future<void> Function(DshClient client) action) async {
    final client = _client;
    if (client == null || loading) return;
    loading = true;
    problem = null;
    notifyListeners();
    try {
      await action(client);
    } catch (error) {
      if (_client != client) return;
      problem = error is DshRemoteException && error.code == 'METHOD_NOT_ALLOWED' ? '电脑未授权此操作' : '未确认电脑端结果，请刷新会话后再试';
    } finally {
      if (_client == client) {
        loading = false;
        notifyListeners();
      }
    }
  }

  Future<void> refresh() => _request((client) async {
    final rows = await client.listSessions();
    if (_client != client) return;
    sessions = rows;
    if (active != null) open(active);
  });

  void open(String? id) {
    unawaited(_events?.cancel());
    active = id;
    messages.clear();
    partial = '';
    problem = null;
    running = id != null && sessions.any((s) => s.sessionId == id && s.running);
    if (id != null) {
      _events = _client!
          .watch(id)
          .listen(
            _event,
            onError: (Object _) {
              problem = '会话已不可用，请刷新';
              running = false;
              notifyListeners();
            },
          );
    }
    notifyListeners();
  }

  Future<void> send(String prompt, VoidCallback accepted) => _request((client) async {
    if (active == null) {
      final created = await client.createSession();
      if (_client != client) return;
      if (created.sessionId.isEmpty) throw const PengbaoFailure('电脑创建会话失败');
      open(created.sessionId);
    }
    running = true;
    try {
      await client.prompt(active!, prompt);
      if (_client == client) accepted();
    } catch (_) {
      if (_client == client) running = false;
      rethrow;
    }
  });

  Future<void> cancel() => _request((client) => client.cancel(active!));

  void _event(DshEvent event) {
    if (event is SessionSnapshotEvent) {
      messages.clear();
      partial = '';
      for (final record in event.events) {
        _apply(record);
      }
    } else {
      _apply(event);
    }
    notifyListeners();
  }

  void _apply(DshEvent event) {
    switch (event) {
      case UserMessageEvent(:final message):
        messages.add({'role': 'user', 'content': message.text});
      case AssistantMessageEvent(:final message):
        partial = '';
        if (message.text.isNotEmpty) messages.add({'role': 'assistant', 'content': message.text});
      case AssistantChunkEvent(chunk: TextDeltaChunk(:final text)):
        partial += text;
      case TurnStartedEvent():
        running = true;
      case TurnEndedEvent(:final reason):
        running = false;
        partial = '';
        if (!reason.isCompleted) problem = reason.isAborted ? '电脑端已停止' : '电脑端执行未完成，请在电脑上检查';
      default:
        break;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _reset();
    super.dispose();
  }
}
