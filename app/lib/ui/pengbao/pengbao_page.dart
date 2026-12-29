import 'dart:async';

import 'package:flutter/material.dart';
import 'package:dsh_client/dsh_client.dart' show SessionArchiveFilter, SessionSummary;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../pengbao/pengbao_computer.dart';
import '../../pengbao/pengbao_relay.dart';
import '../../pengbao/pengbao_service.dart';
import '../../pengbao/pengbao_update.dart';
import '../../pengbao/pengbao_voice.dart';
import '../../state/agent_backend_state.dart';
import '../../state/attachments.dart';
import '../../state/drawer_view_state.dart';
import '../../state/hosts_state.dart';
import '../../state/session_list_refresh.dart';
import '../../state/sessions_state.dart';
import '../../state/settings_state.dart';
import '../bots/bots_page.dart';
import '../chat/chat_chrome.dart';
import '../chat/chat_header.dart';
import '../chat/composer.dart';
import '../chat/empty_actions.dart';
import '../chat/empty_state.dart';
import '../chat/model_sheet.dart';
import '../chat/voice/chat_voice.dart';
import '../chat/voice/voice_controller.dart';
import '../chat/render/markdown_body.dart';
import '../chat/secret_mask.dart';
import '../chat/widgets/message_actions.dart';
import '../chat/widgets/read_only_bar.dart';
import '../chat/widgets/user_bubble.dart';
import '../common/list_page_row.dart';
import '../chat/widgets/attachments.dart';
import '../common/app_dialog.dart';
import '../common/app_sheet.dart';
import '../common/capsule_chip.dart';
import '../common/keyboard_inset.dart';
import '../common/sheet_title_bar.dart';
import '../common/status_dot.dart';
import '../shell/brand_mark.dart';
import '../shell/drawer/session_tile.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'pengbao_session.dart';
import 'pengbao_update_sheet.dart';

part 'pengbao_bot_views.dart';
part 'pengbao_device_views.dart';
part 'pengbao_drawer.dart';
part 'pengbao_views.dart';

/// A conversation backend inside the native shell. Keep the three drafts
/// alive when the user opens an engine session or changes devices.
class PengbaoWorkspace extends ConsumerStatefulWidget {
  const PengbaoWorkspace({super.key, required this.session, required this.child});
  final PengbaoSession session;
  final Widget child;

  @override
  ConsumerState<PengbaoWorkspace> createState() => _PengbaoWorkspaceState();
}

class _PengbaoWorkspaceState extends ConsumerState<PengbaoWorkspace> with WidgetsBindingObserver {
  final _edges = ChatScrollEdges();
  bool _engine = false;
  Future<List<CloudTitle>>? _titles;
  void _reloadHistory() => setState(() => _titles = null);
  void _useEngine() => setState(() => _engine = true);
  final _filter = TextEditingController();

  final _remotePrompt = TextEditingController();
  PengbaoComputer? _computer;
  PengbaoVoice? _voice;
  // Auto-connect must not change the destination of a draft or an upload.
  bool _stayLocal = false;
  bool _autoConnecting = false;
  bool get _remote => !_botMode && !_stayLocal && (_computer?.ready == true || _computer?.offline == true);
  void _rebuild() {
    if (mounted) setState(() {});
  }

  void _onDevice() {
    if (!mounted) return;
    if (_autoConnecting && _computer!.ready) {
      _autoConnecting = false;
      _stayLocal = _draft || _turn != null || _busy;
    }
    if (!_computer!.ready) _remotePrompt.clear();
    _rebuild();
    if (_remote) _bottom();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) _voice?.cancel();
    if (state == AppLifecycleState.resumed) {
      final computer = _computer;
      if (computer != null && _service.signedIn) unawaited(computer.discover());
      final updater = widget.session.updater;
      if (updater.enabled && updater.phase == PengbaoUpdatePhase.idle) unawaited(updater.check());
    }
  }

  Future<void> _readAloud(String text) => _run(() async {
    final voice = _voice = PengbaoVoice(_cloud);
    _rebuild();
    try {
      await voice.read(text, _rebuild);
    } finally {
      _voice = null;
    }
  });
  PengbaoService get _service => widget.session.service;
  PengbaoCloud get _cloud => widget.session.cloud;
  final _prompt = TextEditingController();
  final _scroll = ScrollController();
  final _uploads = <PengbaoUpload>[];
  BotWorkspace? _workspace;
  BotWorkspace get _bots => _workspace!;
  bool get _botMode => _workspace?.botMode == true;
  final _botPrompt = TextEditingController();
  late final VoiceInputController _cloudVoice;
  late final VoiceInputController _botVoice;
  late final VoiceInputController _remoteVoice;

  VoiceInputController _voiceFor(TextEditingController prompt) => switch (prompt) {
    final p when identical(p, _botPrompt) => _botVoice,
    final p when identical(p, _remotePrompt) => _remoteVoice,
    _ => _cloudVoice,
  };
  String? _botModel;
  String? _running;
  String _answer = '';
  String? _action;
  CloudChat? _chat;
  CloudTurn? _turn;
  List<PengbaoModel> _models = const [];
  String? _model;
  String? _error;
  bool _busy = false;
  bool _conflict = false;
  Completer<void>? _cancel;

  Timer? _updateCheck;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _cloudVoice = chatVoiceInput(ref, _prompt, () => mounted);
    _botVoice = chatVoiceInput(ref, _botPrompt, () => mounted);
    _remoteVoice = chatVoiceInput(ref, _remotePrompt, () => mounted);
    unawaited(_run(_connect));
    final updater = widget.session.updater;
    if (updater.enabled) {
      _updateCheck = Timer(const Duration(seconds: 6), () {
        if (mounted) unawaited(updater.check());
      });
    }
  }

  bool get _draft => _prompt.text.isNotEmpty || _uploads.isNotEmpty;
  bool get _ready => _workspace != null;
  bool get _editable => !_busy && (_botMode || _remote || _turn == null);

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
    final cloud = _cloud;
    final models = await _service.models();
    final pending = await cloud.pending();
    final workspace = BotWorkspace(cloud);
    await workspace.restore();
    if (!mounted) return;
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
      if (mounted && _service.signedIn) unawaited(_discover(computer));
    }
    if (_turn == null) _selectModel(_chat?.model ?? _model);
    _bottom();
  }

  Future<void> _discover(PengbaoComputer computer) async {
    _autoConnecting = true;
    try {
      await computer.discover(auto: true);
    } catch (_) {
      if (mounted && _autoConnecting) setState(() => _error = '暂时无法获取电脑列表，可继续使用本机');
    }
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
      if (mounted && _botPrompt.text.trim() == prompt) _botPrompt.clear();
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
  Future<void> _switch([String? id]) async {
    if (_botMode) {
      if (!await _allowBotChange()) return;
      await _bots.open(id);
      if (mounted) _botPrompt.clear();
      _bottom();
      return;
    }
    if (_draft && !await _confirm('切换会话并舍弃未发送的草稿？')) return;
    final chat = id == null ? null : await _cloud.open(id);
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
      rows = _botMode ? _bots.history : await _cloud.list();
    });
    if (!mounted || rows == null) return;
    final selected = await showAppSheet<String>(context, builder: (context) => _history(context, rows!));
    if (selected != null && mounted) await _run(() => _switch(selected));
  }

  Future<void> _refresh() => _run(() async {
    if (!_botMode && _chat != null) _chat = await _cloud.open(_chat!.id);
    _models = await _service.models();
    _selectModel(_model);
    if (!_models.any((m) => m.id == _botModel)) _selectBotModel();
    _bottom();
  });

  Future<void> _pick() => _run(() async {
    final source = await showAttachMenu(context);
    if (!mounted || source == null) return;
    final picker = widget.session.picker ?? createAttachmentPicker();
    final limit = maxAttachments - _uploads.length;
    final selected = switch (source) {
      AttachSource.gallery => PickedAttachments(await picker.pickImages(limit: limit)),
      AttachSource.camera => PickedAttachments([?await picker.takePhoto()]),
      AttachSource.files => await picker.pickFiles(
        limit: limit,
        heldBytes: _uploads.fold(0, (n, item) => n + item.bytes.length),
      ),
    };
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
      await _cloud.upload(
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
    final cloud = _cloud;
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
    _chat = await _cloud.save(turn, branch: branch);
    _turn = null;
    _titles = null;
    await _bots.rememberCloud(_chat!.id);
    if (_chat!.tip != turn.assistant['id']) _error = '已保存到原分支，当前显示网页端最新分支';
    _bottom();
  }

  Future<void> _edit() => _run(() async {
    final turn = _turn!;
    if (!await _confirm(turn.complete ? '放弃待保存的回复？' : '返回编辑并放弃本次生成的内容？')) return;
    await _cloud.remember(null);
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
    _updateCheck?.cancel();
    _voice?.cancel();
    _cloudVoice.dispose();
    _botVoice.dispose();
    _remoteVoice.dispose();
    _computer?.dispose();
    _remotePrompt.dispose();
    _stop();
    _filter.dispose();
    _edges.dispose();
    _prompt.dispose();
    _botPrompt.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(settingsProvider.select((s) => (s.chatSuggestions, s.hardwareEnterSends)));
    final session = ref.watch(currentSessionProvider);
    final agent = ref.watch(activeAgentBackendProvider);
    final local = ref.watch(activeHostProvider).isLocal;
    return PengbaoPane._(
      state: this,
      active: !_engine && session == null && agent == null && local,
      child: widget.child,
    );
  }
}
