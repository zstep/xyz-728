import 'dart:async';
import 'dart:math' show max;

import 'package:flutter/material.dart';

import '../../pengbao/pengbao_computer.dart';
import '../../pengbao/pengbao_relay.dart';
import '../../pengbao/pengbao_service.dart';
import '../../pengbao/pengbao_voice.dart';
import '../../state/app_info.dart';
import '../../state/attachments.dart';
import '../common/app_dialog.dart';
import '../common/app_sheet.dart';
import '../common/discard_guard.dart';
import '../theme/app_icons.dart';

part 'pengbao_views.dart';
part 'pengbao_device_views.dart';
part 'pengbao_bot_views.dart';

class PengbaoPage extends StatefulWidget {
  const PengbaoPage({super.key, this.service, this.picker});
  final PengbaoService? service;
  final AttachmentPicker? picker;

  @override
  State<PengbaoPage> createState() => _PengbaoPageState();
}

class _PengbaoPageState extends State<PengbaoPage> with WidgetsBindingObserver {
  final _remotePrompt = TextEditingController();
  PengbaoComputer? _computer;
  PengbaoVoice? _voice;
  bool get _remote => !_botMode && _computer?.ready == true;
  bool get _hasDraft => _draft || _botPrompt.text.isNotEmpty || _remotePrompt.text.isNotEmpty;

  void _rebuild() {
    if (mounted) setState(() {});
  }

  void _onDevice() {
    if (!mounted) return;
    if (!_computer!.ready) _remotePrompt.clear();
    _rebuild();
    if (_remote) _bottom();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) _voice?.cancel();
    if (state == AppLifecycleState.resumed && _ready && !_busy) {
      unawaited(
        _run(() async {
          final account = await _service.cloud();
          if (account.account != _cloud!.account) {
            await _service.signOut();
            throw const PengbaoFailure('账号已变更，请重新登录');
          }
        }),
      );
    }
  }

  Widget _microphone(TextEditingController prompt, bool enabled) {
    final voice = _voice;
    if (voice != null) {
      return IconButton(
        tooltip: voice.recording
            ? '完成录音'
            : voice.playing
            ? '停止朗读'
            : '取消语音',
        onPressed: voice.recording ? voice.finish : voice.cancel,
        icon: const Icon(AppIcons.stop),
      );
    }
    return IconButton(
      tooltip: '语音输入',
      onPressed: !enabled
          ? null
          : () => _run(() async {
              final voice = _voice = PengbaoVoice(_cloud!);
              final remote = _remote ? _computer?.device : null;
              try {
                final text = await voice.dictate(_rebuild);
                if (mounted && text != null && (remote == null || remote == _computer?.device)) {
                  prompt.text += text;
                }
              } finally {
                _voice = null;
              }
            }),
      icon: const Icon(AppIcons.voice),
    );
  }

  Future<void> _readAloud(String text) => _run(() async {
    final voice = _voice = PengbaoVoice(_cloud!);
    _rebuild();
    try {
      await voice.read(text, _rebuild);
    } finally {
      _voice = null;
    }
  });
  late final _service = widget.service ?? PengbaoService();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _code = TextEditingController();
  final _prompt = TextEditingController();
  final _scroll = ScrollController();
  final _uploads = <PengbaoUpload>[];
  PengbaoCloud? _cloud;
  BotWorkspace? _workspace;
  BotWorkspace get _bots => _workspace!;
  bool get _botMode => _workspace?.botMode == true;
  final _botPrompt = TextEditingController();
  String? _botModel;
  String? _running;
  String _answer = '';
  String? _action;
  String? _draftOwner;
  CloudChat? _chat;
  CloudTurn? _turn;
  List<PengbaoModel> _models = const [];
  String? _model;
  String? _error;
  bool _mfa = false;
  bool _recovery = false;
  bool _busy = false;
  bool _conflict = false;
  Completer<void>? _cancel;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(
      _run(() async {
        await _service.restore();
        if (_service.signedIn) await _connect();
      }),
    );
  }

  bool get _draft => _prompt.text.isNotEmpty || _uploads.isNotEmpty;
  bool get _ready => _service.signedIn && _cloud != null;
  bool get _editable => !_busy && (_botMode || _turn == null);

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _conflict = false;
    });
    try {
      await action();
    } catch (error) {
      if (!mounted) return;
      _error = error is PengbaoFailure ? error.message : '操作未完成，请检查网络或设备存储后重试';
      _conflict = error is PengbaoFailure && error.statusCode == 409;
      if (!_service.signedIn && _cloud != null) {
        _cloud = null;
        _clearBots();
        _mfa = _recovery = false;
        _password.clear();
        _code.clear();
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _cancel = null;
        });
      }
    }
  }

  Future<void> _connect() async {
    final cloud = await _service.cloud();
    final models = await _service.models();
    final pending = await cloud.pending();
    final workspace = BotWorkspace(cloud);
    await workspace.restore();
    if (!mounted) return;
    if (_draftOwner != cloud.account) _reset();
    _draftOwner = cloud.account;
    _cloud = cloud;
    _workspace = workspace;
    final computer = _computer = PengbaoComputer(cloud)..addListener(_onDevice);
    _models = models;
    _selectBotModel();
    _turn ??= pending;
    _selectModel(_turn?.model ?? _model);
    final id = _turn == null ? workspace.cloudId : _turn!.chatId;
    try {
      if (id != null) _chat = await cloud.open(id);
    } finally {
      if (mounted && _service.signedIn) await computer.discover(auto: true);
    }
    if (_turn == null) _selectModel(_chat?.model ?? _model);
    _bottom();
  }

  void _selectModel(String? model) {
    _model = _models.any((item) => item.id == model) ? model : _models.firstOrNull?.id;
  }

  void _reset() {
    _prompt.clear();
    _uploads.clear();
    _chat = null;
    _turn = null;
    _model = null;
  }

  void _changeModel(String? model) => setState(() {
    if (_botMode) {
      _botModel = model;
    } else {
      _model = model;
    }
  });

  void _clearBots() {
    _computer?.dispose();
    _computer = null;
    _remotePrompt.clear();
    _workspace = null;
    _botPrompt.clear();
    _botModel = _running = _action = null;
    _answer = '';
  }

  void _selectBotModel() {
    final model = _bots.model ?? _model;
    _botModel = _models.any((item) => item.id == model) ? model : _models.firstOrNull?.id;
  }

  Future<void> _sendBot() => _run(() async {
    final prompt = _botPrompt.text.trim();
    if (prompt.isEmpty) return;
    final cancel = Completer<void>();
    setState(() {
      _cancel = cancel;
      _running = prompt;
      _answer = '';
    });
    try {
      await for (final text in _bots.run(
        _botModel!,
        prompt,
        cancel,
        onAction: (action) {
          if (mounted) setState(() => _action = action);
        },
      )) {
        if (!mounted) return;
        setState(() {
          _action = null;
          _answer += text;
        });
        _bottom();
      }
      if (mounted) _botPrompt.clear();
    } catch (_) {
      if (cancel.isCompleted) throw const PengbaoFailure('生成已停止');
      rethrow;
    } finally {
      _running = _action = null;
      _answer = '';
      _bottom();
    }
  });

  void _remove(PengbaoUpload item) => setState(() => _uploads.remove(item));
  void _toggleRecovery() => setState(() => _recovery = !_recovery);

  Future<void> _signIn() => _run(() async {
    final complete = await _service.signIn(
      _email.text.trim(),
      _password.text,
      code: _mfa ? _code.text.trim() : null,
      recovery: _recovery,
    );
    if (!mounted) return;
    _mfa = !complete;
    if (complete) {
      _code.clear();
      _password.clear();
      _cloud = null;
      await _connect();
    }
  });

  Future<void> _signOut() => _run(() async {
    if (_hasDraft && !await _confirm('退出并舍弃未发送的草稿？')) return;
    if (!mounted) return;
    _reset();
    _clearBots();
    _cloud = null;
    _models = const [];
    _email.clear();
    _password.clear();
    _code.clear();
    _mfa = _recovery = false;
    setState(() {});
    await _service.signOut();
  });

  Future<void> _switch([String? id]) async {
    if (_botMode) {
      if (!await _allowBotChange()) return;
      await _bots.open(id);
      if (mounted) _botPrompt.clear();
      _bottom();
      return;
    }
    if (_draft && !await _confirm('切换会话并舍弃未发送的草稿？')) return;
    final chat = id == null ? null : await _cloud!.open(id);
    await _bots.rememberCloud(id);
    if (!mounted) return;
    _reset();
    _chat = chat;
    _selectModel(chat?.model);
    _bottom();
  }

  Future<void> _list() async {
    List<CloudTitle>? rows;
    await _run(() async {
      rows = _botMode ? _bots.history : await _cloud!.list();
    });
    if (!mounted || rows == null) return;
    final selected = await showAppSheet<String>(context, builder: (context) => _history(context, rows!));
    if (selected != null && mounted) await _run(() => _switch(selected));
  }

  Future<void> _refresh() => _run(() async {
    if (!_botMode && _chat != null) _chat = await _cloud!.open(_chat!.id);
    _models = await _service.models();
    _selectModel(_model);
    if (!_models.any((m) => m.id == _botModel)) _selectBotModel();
    _bottom();
  });

  Future<void> _pick() => _run(() async {
    final selected = await (widget.picker ?? createAttachmentPicker()).pickFiles(
      limit: maxAttachments - _uploads.length,
      heldBytes: _uploads.fold(0, (n, item) => n + item.bytes.length),
    );
    if (!mounted) return;
    _error = selected.problem;
    for (final item in selected.attachments) {
      final upload = PengbaoUpload(item.name, item.bytes);
      _uploads.add(upload);
      await _upload(upload);
      if (!mounted) return;
    }
  });

  Future<void> _upload(PengbaoUpload item) async {
    final cancel = Completer<void>();
    setState(() {
      _cancel = cancel;
      item.error = null;
    });
    try {
      await _cloud!.upload(
        item,
        abort: cancel.future,
        onProcessing: () {
          if (mounted) setState(() {});
        },
      );
    } catch (error) {
      item.error = cancel.isCompleted
          ? '上传已停止'
          : error is PengbaoFailure
          ? error.message
          : '上传中断';
      if (!_service.signedIn) rethrow;
    } finally {
      if (mounted) setState(() => _cancel = null);
    }
  }

  void _stop() {
    if (_cancel case final cancel?) {
      if (!cancel.isCompleted) cancel.complete();
    }
  }

  Future<void> _send() => _run(() async {
    final cloud = _cloud!;
    if (_turn == null) {
      final prompt = _prompt.text.trim();
      if (prompt.isEmpty && _uploads.isEmpty) return;
      _turn = cloud.start(_chat, _model!, prompt.isEmpty ? '请查看附件' : prompt, _uploads);
      _prompt.clear();
      _uploads.clear();
    }
    final turn = _turn!;
    await cloud.remember(turn);
    if (!mounted) return;
    final cancel = Completer<void>();
    setState(() => _cancel = cancel);
    final answer = StringBuffer();
    try {
      await for (final part in cloud.generate(turn, cancel.future)) {
        if (!mounted || cancel.isCompleted) break;
        answer.write(part);
        setState(() => turn.assistant['content'] = answer.toString());
        _bottom();
      }
      if (cancel.isCompleted || answer.isEmpty) throw const PengbaoFailure('未完成生成，请重试');
    } catch (error) {
      if (mounted && _service.signedIn) await cloud.remember(turn);
      if (cancel.isCompleted) throw const PengbaoFailure('生成已停止');
      rethrow;
    }
    if (!mounted) return;
    setState(() {
      turn.assistant['done'] = true;
      _cancel = null;
    });
    await _save();
  });

  Future<void> _save({bool branch = false}) async {
    final turn = _turn!;
    _chat = await _cloud!.save(turn, branch: branch);
    _turn = null;
    await _bots.rememberCloud(_chat!.id);
    if (_chat!.tip != turn.assistant['id']) _error = '已保存到原分支，当前显示网页端最新分支';
    _bottom();
  }

  Future<void> _edit() => _run(() async {
    final turn = _turn!;
    if (!await _confirm(turn.complete ? '放弃待保存的回复？' : '返回编辑并放弃本次生成的内容？')) return;
    await _cloud!.remember(null);
    if (!mounted) return;
    if (!turn.complete) {
      _prompt.text = turn.user['content'];
      _uploads.addAll(messageFiles(turn.user).map((file) => PengbaoUpload.saved(turn, file)));
    }
    _turn = null;
  });

  void _bottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _voice?.cancel();
    _computer?.dispose();
    _remotePrompt.dispose();
    _stop();
    _service.close();
    _email.dispose();
    _password.dispose();
    _code.dispose();
    _prompt.dispose();
    _botPrompt.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => DiscardGuard(
    listenable: Listenable.merge([_prompt, _botPrompt, _remotePrompt]),
    isDirty: () => _ready && _hasDraft,
    child: Scaffold(
      drawer: _ready ? _sidebar() : null,
      appBar: AppBar(
        title: Text(
          _botMode
              ? _bots.selected.title
              : _remote
              ? '电脑会话'
              : (_computer?.local == true ? _chat?.title : null) ?? '鹏宝 AI',
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          if (_remote) ...[
            IconButton(
              tooltip: '电脑会话',
              onPressed: _busy || _computer!.loading ? null : _remoteHistory,
              icon: const Icon(AppIcons.history),
            ),
            IconButton(
              tooltip: '新建电脑会话',
              onPressed: _busy || _computer!.loading ? null : () => _openRemote(null),
              icon: const Icon(AppIcons.add),
            ),
          ] else if (_ready && (_botMode || _computer!.local)) ...[
            IconButton(
              tooltip: _botMode ? 'Bot 历史' : '云端会话',
              onPressed: _editable ? _list : null,
              icon: const Icon(AppIcons.history),
            ),
            IconButton(
              tooltip: '新建会话',
              onPressed: _editable ? () => _run(() => _switch()) : null,
              icon: const Icon(AppIcons.add),
            ),
            IconButton(tooltip: '刷新', onPressed: _editable ? _refresh : null, icon: const Icon(AppIcons.refresh)),
          ],
          if (_service.signedIn)
            IconButton(tooltip: '退出登录', onPressed: _busy ? null : _signOut, icon: const Icon(AppIcons.logout)),
        ],
      ),
      body: _ready
          ? Column(
              children: [
                _connectionBar(),
                _modeBar(),
                Expanded(
                  child: _remote
                      ? _computerView()
                      : _botMode || _computer!.local
                      ? _chatView()
                      : _deviceGate(),
                ),
              ],
            )
          : !_service.signedIn
          ? _busy && !_mfa && _email.text.isEmpty
                ? const Center(child: _Bird(88))
                : _loginView()
          : Center(
              child: _busy
                  ? const CircularProgressIndicator()
                  : TextButton(onPressed: () => _run(_connect), child: Text('${_error ?? ""} · 重试')),
            ),
    ),
  );
}
