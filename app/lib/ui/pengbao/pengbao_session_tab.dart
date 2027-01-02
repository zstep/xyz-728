// 会话 tab of the lightweight shell: a conversation first, with the session
// drawer pulled from the left edge (cloud, local cache, same-account
// computers). Cached chats render immediately; the server refreshes them in
// the background. Streaming updates only the message list via a notifier.

import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable, listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../pengbao/pengbao_chat_cache.dart';
import '../../pengbao/pengbao_computer.dart';
import '../../pengbao/pengbao_relay.dart' show DesktopDevice;
import '../../pengbao/pengbao_service.dart';
import '../../pengbao/pengbao_voice.dart';
import '../../pengbao/pengbao_work.dart';
import '../../state/attachments.dart';
import '../../state/settings_state.dart';
import '../chat/chat_chrome.dart';
import '../chat/chat_header.dart';
import '../chat/composer.dart';
import '../chat/empty_actions.dart' show QuietChip, SuggestionTint;
import '../chat/empty_state.dart' show ChatEmptyState, ChatSuggestion, defaultSuggestions;
import '../chat/model_sheet.dart' show ModelChip, shortModelName;
import '../chat/voice/chat_voice.dart';
import '../chat/voice/voice_controller.dart';
import '../chat/widgets/attachments.dart' show AttachButton;
import '../chat/secret_mask.dart';
import '../chat/widgets/read_only_bar.dart';
import '../common/app_sheet.dart';
import '../common/keyboard_inset.dart';
import '../common/status_dot.dart';
import '../pengbao/pengbao_session.dart';
import '../pengbao/pengbao_update_sheet.dart';
import '../shell/brand_mark.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'pengbao_widgets.dart';
import 'pengbao_desktop_model_sheet.dart';
import 'pengbao_file_preview.dart' show PengbaoMessageRemote;
import 'pengbao_library_picker.dart';
import 'pengbao_session_approval.dart';
import 'pengbao_studio_sheet.dart';

class PengbaoSessionTab extends ConsumerStatefulWidget {
  const PengbaoSessionTab({
    super.key,
    required this.devices,
    this.computer,
    required this.onOpenAllFeatures,
    required this.onOpenSettings,
    required this.onSwitchToBots,
  });

  final ValueNotifier<List<DesktopDevice>> devices;
  final PengbaoComputer? computer;
  final VoidCallback onOpenAllFeatures;
  final VoidCallback onOpenSettings;
  final VoidCallback onSwitchToBots;

  @override
  ConsumerState<PengbaoSessionTab> createState() => PengbaoSessionTabState();
}

class PengbaoSessionTabState extends ConsumerState<PengbaoSessionTab> with WidgetsBindingObserver {
  bool _inited = false;
  late PengbaoSession _session;
  late final PengbaoComputer _computer;
  bool _ownsComputer = false;
  late final VoiceInputController _cloudVoice;
  late final VoiceInputController _remoteVoice;
  final _prompt = TextEditingController();
  final _remotePrompt = TextEditingController();
  final _filter = TextEditingController();
  final _scroll = ScrollController(keepScrollOffset: false);
  final _edges = ChatScrollEdges();
  final _uploads = <PengbaoUpload>[];
  final _streamTick = ValueNotifier<int>(0);
  final _tailTick = ValueNotifier<int>(0);
  Object? _remoteUiSignature;
  PengbaoVoice? _voice;
  CloudChat? _chat;
  CloudTurn? _turn;
  final _references = <LibraryReference>[];
  List<PengbaoModel> _models = const [];
  List<CloudTitle> _titles = const [];
  List<CloudChat> _localChats = const [];
  String? _model;
  String? _error;
  String? _loadError;
  String? _lastChatId;
  bool _ready = false;
  bool _busy = false;
  bool _loading = false;
  bool _loadingChat = false;
  bool _conflict = false;
  final _drawer = PengbaoDrawerController();
  final _right = PengbaoDrawerController(right: true);
  bool _stayLocal = false;
  bool _autoConnecting = false;
  String _seenConversation = '';
  bool _seenRemote = false;
  Completer<void>? _cancel;
  int _openSeq = 0;
  int _conversationEpoch = 0;
  Timer? _draftTimer;
  bool _restoringDraft = false;
  bool _visible = true;

  PengbaoService get _service => _session.service;
  PengbaoCloud get _cloud => _session.cloud;
  PengbaoChatCache? get _cache => PengbaoChatCache.instance;
  String get _account => _cloud.account;
  bool get _remote => !_stayLocal && (_computer.ready || _computer.offline || _computer.pending);
  bool get _draft => _prompt.text.isNotEmpty || _uploads.isNotEmpty || _references.isNotEmpty;
  bool get _editable => !_busy && (_remote || _turn == null);
  String get _conversationKey {
    if (_remote) {
      final desk = _computer;
      return 'remote:${desk.device?.id ?? 'none'}:${desk.active ?? 'new'}';
    }
    return _chat?.id ?? _turn?.chatId ?? 'new';
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = TickerMode.valuesOf(context).enabled;
    if (_inited) return;
    final session = PengbaoSession.of(context);
    if (session == null) return;
    _inited = true;
    _session = session;
    _ownsComputer = widget.computer == null;
    _computer = (widget.computer ?? PengbaoComputer(_cloud))..addListener(_onDevice);
    _cloudVoice = chatVoiceInput(ref, _prompt, () => mounted);
    _remoteVoice = chatVoiceInput(ref, _remotePrompt, () => mounted);
    _prompt.addListener(_draftChanged);
    _remotePrompt.addListener(_draftChanged);
    _filter.addListener(_filterChanged);
    final cache = _cache;
    _lastChatId = cache?.lastChat(_account);
    final cachedTitles = _cloud.cachedTitles();
    if (cachedTitles != null) _titles = cachedTitles;
    if (_lastChatId != null) {
      final cached = _cloud.cachedChat(_lastChatId!);
      if (cached != null) {
        _chat = cached;
        _model = cached.model;
      }
    }
    _localChats = _cloud.cachedChats();
    _seenConversation = _conversationKey;
    _seenRemote = _remote;
    unawaited(_connect());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _draftTimer?.cancel();
    _voice?.cancel();
    _cloudVoice.dispose();
    _remoteVoice.dispose();
    _computer.removeListener(_onDevice);
    if (_ownsComputer) _computer.dispose();
    _prompt.dispose();
    _remotePrompt.dispose();
    _filter.dispose();
    _scroll.dispose();
    _edges.dispose();
    _streamTick.dispose();
    _tailTick.dispose();
    _drawer.dispose();
    _right.dispose();
    _stop();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _voice?.cancel();
      _computer.pause();
      return;
    }
    if (state == AppLifecycleState.resumed && _service.signedIn) {
      // The cache is already on screen; refresh devices quietly.
      unawaited(_computer.resume());
    }
  }

  void _rebuild() {
    if (!mounted || !_visible) return;
    setState(() {});
  }

  Object _computerUiSignature() {
    final desk = _computer;
    return (
      _remote,
      _conversationKey,
      _stayLocal,
      desk.ready,
      desk.offline,
      desk.pending,
      desk.syncing,
      desk.canSend,
      desk.running,
      desk.problem,
      desk.notice,
      desk.local,
      desk.device,
      desk.active,
      desk.sessions.map((s) => '${s.sessionId}:${s.title}:${s.running}').join(','),
      desk.devices.map((d) => '${d.id}:${d.name}:${d.online}').join(','),
      desk.approvals.map((a) => a.eventId).join(','),
    );
  }

  void _onDevice() {
    if (!mounted) return;
    final devices = _computer.devices;
    if (!listEquals(widget.devices.value, devices)) {
      widget.devices.value = List<DesktopDevice>.of(devices);
    }
    if (_autoConnecting && (_computer.pending || _computer.ready || _computer.offline)) {
      _stayLocal = _draft || _turn != null || _busy;
      if (!_computer.pending) _autoConnecting = false;
    }
    final remote = _remote;
    final key = _conversationKey;
    final changed = remote != _seenRemote || key != _seenConversation;
    final assigningSession = remote && _computer.loading && _seenConversation == 'remote:${_computer.device?.id}:new';
    _seenRemote = remote;
    _seenConversation = key;
    if (changed) {
      // A different device/conversation must not inherit the previous one's
      // notices or failure state.
      _error = null;
      _loadError = null;
      _conflict = false;
    }
    final signature = _computerUiSignature();
    final shellChanged = changed || signature != _remoteUiSignature;
    _remoteUiSignature = signature;
    if (shellChanged) {
      _rebuild();
    } else {
      // Streaming-only notifications rebuild just the conversation tail, not
      // the whole page (header, composer and drawers stay put).
      _streamTick.value++;
    }
    if (changed && !assigningSession) _restoreDraftForCurrent();
  }

  void _filterChanged() => _rebuild();

  void _draftChanged() {
    if (_restoringDraft) return;
    if (_cancel != null || (_remote && _computer.running)) _rebuild();
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 300), _saveDraftNow);
  }

  void _saveDraftNow() {
    final cache = _cache;
    if (cache == null) return;
    final key = _conversationKey;
    if (_remote) {
      cache.saveDraft(_account, key, _remotePrompt.text);
    } else {
      cache.saveDraft(_account, key, _prompt.text);
    }
  }

  void _restoreDraftForCurrent() {
    final cache = _cache;
    if (cache == null) return;
    final text = cache.draft(_account, _conversationKey) ?? '';
    _restoringDraft = true;
    try {
      final controller = _remote ? _remotePrompt : _prompt;
      if (controller.text != text) controller.text = text;
      controller.selection = TextSelection.collapsed(offset: controller.text.length);
    } finally {
      _restoringDraft = false;
    }
  }

  Future<void> _connect() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final models = await _service.models();
      final pending = await _cloud.pending();
      if (!mounted) return;
      _models = models;
      _turn ??= pending;
      if (_turn != null) {
        final id = _turn!.chatId;
        if (id != null) {
          _lastChatId = id;
          final cached = _cloud.cachedChat(id);
          if (cached != null) _chat = cached;
        }
        _model = _turn!.model;
      }
      _selectModel(_turn?.model ?? _chat?.model ?? _model);
      _ready = true;
      _loading = false;
      _restoreDraftForCurrent();
      _rebuild();
      if (_turn == null) {
        if (_chat != null) {
          _openSeq++;
          unawaited(_refreshChat(_chat!.id, _openSeq));
        } else if (_lastChatId != null) {
          unawaited(_open(_lastChatId, refresh: true));
        }
      }
      unawaited(_reloadHistory());
      unawaited(_discover(_computer));
    } catch (error) {
      if (!mounted) return;
      _loading = false;
      _error = error is PengbaoFailure ? error.message : '无法连接鹏宝服务，请检查网络后重试';
      _rebuild();
    }
  }

  Future<void> _discover(PengbaoComputer computer) async {
    _autoConnecting = true;
    try {
      await computer.discover(auto: true);
    } catch (_) {
      if (mounted && _autoConnecting) _error = '暂时无法获取电脑列表，可继续使用本机';
    }
    if (mounted && _autoConnecting) _rebuild();
  }

  Future<void> _reloadHistory() async {
    if (!_ready) return;
    try {
      final rows = await _cloud.list();
      if (!mounted) return;
      _titles = rows;
      _localChats = _cloud.cachedChats().where((c) => !rows.any((r) => r.id == c.id)).toList();
      _rebuild();
    } catch (_) {
      // Cached titles stay on screen.
    }
  }

  void _upsertTitle(CloudChat chat) {
    _titles = [(id: chat.id, title: chat.title), ..._titles.where((row) => row.id != chat.id)];
    _cache?.saveTitles(_account, _titles);
    _localChats = _cloud.cachedChats().where((c) => !_titles.any((r) => r.id == c.id)).toList();
  }

  void _selectModel(String? model) {
    _model = _models.any((item) => item.id == model) ? model : _models.firstOrNull?.id;
  }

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

  void _rememberChat(String? id) {
    _cache?.saveLastChat(_account, id);
    if (id != null) _lastChatId = id;
  }

  Future<void> _open(String? id, {bool refresh = false}) async {
    if (!_ready || !_editable) return;
    if (_remote) {
      await _openRemote(id);
      return;
    }
    if (_draft && id != (_chat?.id) && !await confirmPengbao(context, '切换会话并舍弃未发送的草稿？')) return;
    if (!mounted) return;
    _saveDraftNow();
    _resetDraft();
    _conversationEpoch++;
    final seq = ++_openSeq;
    final cached = id == null ? null : _cloud.cachedChat(id);
    if (cached != null) {
      _chat = cached;
      _selectModel(cached.model);
      _loadError = null;
      _loadingChat = false;
      _rememberChat(id);
      _restoreDraftForCurrent();
      _rebuild();
      unawaited(_refreshChat(id!, seq));
      return;
    }
    _chat = null;
    _selectModel(null);
    _loadingChat = id != null;
    _loadError = null;
    _rememberChat(id);
    _restoreDraftForCurrent();
    _rebuild();
    if (id == null) return;
    try {
      final fresh = await _cloud.open(id);
      if (!mounted || seq != _openSeq) return;
      _chat = fresh;
      _loadingChat = false;
      _selectModel(fresh.model);
      _restoreDraftForCurrent();
      _rebuild();
    } catch (error) {
      if (!mounted || seq != _openSeq) return;
      _loadingChat = false;
      _error = error is PengbaoFailure ? error.message : '会话加载失败';
      _rebuild();
    }
  }

  Future<void> _refreshChat(String id, int seq) async {
    try {
      final fresh = await _cloud.open(id);
      if (!mounted || seq != _openSeq || _chat?.id != id) return;
      _chat = fresh;
      _selectModel(fresh.model);
      _loadError = null;
      _rebuild();
    } catch (_) {
      if (!mounted || seq != _openSeq || _chat?.id != id) return;
      _loadError = '刷新失败，已显示缓存内容';
      _rebuild();
    }
  }

  void _resetDraft() {
    _restoringDraft = true;
    _prompt.clear();
    _remotePrompt.clear();
    _restoringDraft = false;
    _uploads.clear();
    _references.clear();
    _chat = null;
    _turn = null;
    _model = null;
    _error = null;
    _loadError = null;
    _conflict = false;
    _cancel = null;
  }

  void _remove(PengbaoUpload item) => setState(() => _uploads.remove(item));

  Future<void> _pick() => _run(() async {
    final source = await chooseMobileSource(context);
    if (!mounted || source == null) return;
    if(source==MobileSource.library) {
      final picked = await pickLibrary(context,selected:_references);
      if(mounted && picked!=null) useLibrary(picked,replace:true);
      return;
    }
    final picker = _session.picker ?? createAttachmentPicker();
    final limit = maxAttachments - _uploads.length;
    final selected = switch (source) {
      MobileSource.library => throw StateError("library"),
      MobileSource.gallery => PickedAttachments(await picker.pickImages(limit: limit)),
      MobileSource.camera => PickedAttachments([?await picker.takePhoto()]),
      MobileSource.files => await picker.pickFiles(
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
    if (_cancel != null) return;
    if (_turn == null) {
      final prompt = _prompt.text.trim();
      if (prompt.isEmpty && _uploads.isEmpty && _references.isEmpty) return;
      final List<CloudJson> files;
      try {
        files = await cloud.prepareLibrary(_references);
      } on PengbaoFailure catch(error) {
        if (const {403,404,410}.contains(error.statusCode)) _references.removeWhere((r)=>r.type.startsWith('pengbao_'));
        rethrow;
      }
      if(!mounted) return;
      _turn = cloud.start(
        _chat,
        _model!,
        prompt.isEmpty ? (_references.isNotEmpty ? '请先阅读我引用的资料' : '请查看附件') : prompt,
        _uploads,
        libraryFiles:files,
      );
      _prompt.clear();
      _uploads.clear();
      _references.clear();
      _saveDraftNow();
      _rebuild();
    }
    _scrollToLatest();
    final turn = _turn!;
    final cancel = _cancel = Completer<void>();
    if (mounted) setState(() {});
    await cloud.remember(turn);
    if (!mounted) return;
    final answer = StringBuffer();
    try {
      await for (final part in cloud.generate(turn, cancel.future)) {
        if (!mounted || cancel.isCompleted) break;
        answer.write(part);
        turn.assistant['content'] = answer.toString();
        _streamTick.value++;
      }
      if (cancel.isCompleted || answer.isEmpty) throw const PengbaoFailure('未完成生成，请重试');
    } catch (error) {
      if (mounted && _service.signedIn) await cloud.remember(turn);
      if (cancel.isCompleted) throw const PengbaoFailure('生成已停止');
      rethrow;
    }
    if (!mounted) return;
    turn.assistant['done'] = true;
    setState(() => _cancel = null);
    _streamTick.value++;
    await _save();
  });

  Future<void> _save({bool branch = false}) async {
    final turn = _turn!;
    final chat = await _cloud.save(turn, branch: branch);
    unawaited(_archiveTaskArtifacts(chat, turn));
    if (!mounted) return;
    _chat = chat;
    _turn = null;
    _upsertTitle(chat);
    _rememberChat(chat.id);
    if (chat.tip != turn.assistant['id']) _error = '已保存到原分支，当前显示网页端最新分支';
    _streamTick.value++;
    _rebuild();
  }

  Future<void> _archiveTaskArtifacts(CloudChat chat, CloudTurn turn) async {
    try {
      final node = chat.nodes[turn.assistant['id']];
      final message = node is Map ? Map<String, dynamic>.from(node) : turn.assistant;
      final artifacts = await _cloud.taskArtifactsFromMessage(message);
      if (artifacts.isEmpty) return;
      final title = chat.title.trim().isEmpty ? '云端任务' : chat.title.trim();
      await _cloud.enqueueTaskArtifacts(taskId: chat.id, taskTitle: title, artifacts: artifacts);
    } on Object {
      if (mounted) showPengbaoBrief(context, '会话已保存，本机归档失败');
    }
  }

  Future<void> _edit() => _run(() async {
    final turn = _turn!;
    if (!await confirmPengbao(context, turn.complete ? '放弃待保存的回复？' : '返回编辑并放弃本次生成的内容？')) return;
    await _cloud.remember(null);
    if (!mounted) return;
    if (!turn.complete) {
      _prompt.text = turn.user['content'] as String? ?? '';
      for (final file in messageFiles(turn.user)) {
        final type = file['type'];
        if (libraryReferenceTypes.contains(type) && file['id'] is String) {
          _references.add(LibraryReference(account:_account,id:file['id'] as String,type:type as String,name:file['name'] as String? ?? '引用资料'));
        } else {
          _uploads.add(PengbaoUpload.saved(turn, file));
        }
      }
    }
    _turn = null;
    _saveDraftNow();
    _rebuild();
  });

  Future<void> _readAloud(String text) => _run(() async {
    final voice = _voice = PengbaoVoice(_cloud);
    _rebuild();
    try {
      await voice.read(text, _rebuild);
    } finally {
      _voice = null;
      _rebuild();
    }
  });

  Future<void> _modelsSheet() async {
    if (!_editable) return;
    if (_remote) {
      if (!_computer.ready) return;
      await showPengbaoDesktopModelSheet(context, computer: _computer);
      return;
    }
    final picked = await showPengbaoModelSheet(context, _models, _model);
    if (mounted && picked != null) {
      setState(() {
        _model = picked;
        _error = null;
        _conflict = false;
      });
    }
  }

  Future<void> _devices() async {
    if (!_ready) return;
    final desk = _computer;
    await _run(() => desk.discover());
    if (!mounted || !_ready || _computer != desk) return;
    final target = await showAppSheet<DesktopDevice>(
      context,
      isScrollControlled: true,
      builder: (sheet) => ListenableBuilder(
        listenable: desk,
        builder: (context, _) {
          final theme = Theme.of(context);
          final muted = theme.colorScheme.onSurface.withValues(alpha: 0.38);
          return SafeArea(
            top: false,
            child: ListView(
              shrinkWrap: true,
              children: [
                const ListTile(
                  title: Text('选择设备'),
                  subtitle: Text('同账号在线电脑自动发现，无需电脑端确认；离线设备灰显，可查看已缓存会话。'),
                ),
                ListTile(
                  key: const ValueKey('device-local'),
                  leading: const Icon(AppIcons.thisPhone),
                  title: const Text('使用本机'),
                  selected: !_remote,
                  onTap: () => Navigator.pop(context, const DesktopDevice(id: '', name: '')),
                ),
                if (desk.devices.isEmpty)
                  const ListTile(title: Text('暂无同账号电脑'))
                else
                  for (final device in desk.devices)
                    ListTile(
                      key: ValueKey('device-${device.id}'),
                      leading: Icon(AppIcons.computer, color: device.online ? null : muted),
                      title: Text(device.name, style: device.online ? null : TextStyle(color: muted)),
                      subtitle: Text(
                        '设备尾号 ${device.suffix} · ${device.online ? '在线' : '离线'}',
                        style: device.online ? null : TextStyle(color: muted),
                      ),
                      selected: desk.device?.id == device.id,
                      onTap: () => Navigator.pop(context, device),
                    ),
              ],
            ),
          );
        },
      ),
    );
    if (!mounted || target == null || _computer != desk) return;
    if (_remotePrompt.text.isNotEmpty && target.id.isNotEmpty && !await confirmPengbao(context, '切换设备并舍弃电脑会话的草稿？')) return;
    if (!mounted || _computer != desk) return;
    _saveDraftNow();
    _remotePrompt.clear();
    _autoConnecting = false;
    _error = null;
    _loadError = null;
    if (target.id.isEmpty) {
      _stayLocal = true;
      unawaited(_local());
    } else {
      _stayLocal = false;
      final current = desk.devices.where((device) => device.id == target.id).firstOrNull ?? target;
      _rebuild();
      unawaited(desk.select(current));
    }
  }

  /// Switches to a same-account computer from the drawer rows without leaving
  /// the previous device's conversation on screen.
  Future<void> _selectDesktop(DesktopDevice device) async {
    if (!mounted || !_inited) return;
    final desk = _computer;
    _saveDraftNow();
    _remotePrompt.clear();
    _autoConnecting = false;
    _stayLocal = false;
    _error = null;
    _loadError = null;
    _rebuild();
    await desk.select(device);
  }

  /// Opens the device picker from outside (全部功能).
  void openDevices() {
    if (mounted) unawaited(_devices());
  }

  void useLibrary(List<LibraryReference> refs,{bool replace=false}) {
    if (_turn!=null || (!replace && _busy)) {
      showPengbaoBrief(context,'请先完成当前会话操作');
      return;
    }
    if(_remote) {
      _saveDraftNow();
      _stayLocal = true;
      _restoreDraftForCurrent();
      unawaited(_computer.switchToLocal().catchError((Object _) {}));
    }
    if(replace) _references.clear();
    for(final ref in refs) {
      if(!_references.any((r)=>r.key==ref.key)) _references.add(ref);
    }
    _rebuild();
  }

  Future<void> openLibraryChat(String id) async {
    await _openLocal(id);
  }

  Future<void> _local() => _run(() async {
    _remotePrompt.clear();
    await _computer.switchToLocal();
    if (!mounted) return;
    _stayLocal = true;
    _error = null;
    _loadError = null;
    _restoreDraftForCurrent();
    _rebuild();
    unawaited(_reloadHistory());
    if (_chat != null) {
      await _refreshChat(_chat!.id, ++_openSeq);
    } else if (_lastChatId != null) {
      unawaited(_open(_lastChatId, refresh: true));
    }
  });

  /// Opens a cloud/local conversation, switching back to this phone first when
  /// a desktop is connected. Cloud chat ids must never reach the desktop relay.
  Future<void> _openLocal(String? id) async {
    if (!_ready || !_editable) return;
    if (!_stayLocal || _remote) {
      if (_remotePrompt.text.isNotEmpty && !await confirmPengbao(context, '切换回本机并舍弃电脑会话的草稿？')) return;
      if (!mounted) return;
      _saveDraftNow();
      _remotePrompt.clear();
      _autoConnecting = false;
      _stayLocal = true;
      _error = null;
      _loadError = null;
      await _computer.switchToLocal();
      if (!mounted) return;
      _restoreDraftForCurrent();
      _rebuild();
      unawaited(_reloadHistory());
    }
    await _open(id);
  }

  Future<void> _openRemote(String? id) async {
    if (id == null && _computer.offline) return;
    if (_remotePrompt.text.isNotEmpty && !await confirmPengbao(context, '切换会话并舍弃电脑会话的草稿？')) return;
    if (!mounted || !_remote) return;
    _saveDraftNow();
    _remotePrompt.clear();
    _error = null;
    _loadError = null;
    _conversationEpoch++;
    _computer.open(id);
    _restoreDraftForCurrent();
    _rebuild();
  }

  void _openDrawer() {
    FocusManager.instance.primaryFocus?.unfocus();
    _drawer.open();
  }

  void _closeDrawer() {
    FocusManager.instance.primaryFocus?.unfocus();
    _drawer.close();
  }

  void _openRight() {
    FocusManager.instance.primaryFocus?.unfocus();
    _right.open();
  }

  void _closeRight() => _right.close();

  /// Android back closes an open panel first.
  bool closeOverlays() {
    if (_right.isOpen || _right.dragging) {
      _right.close();
      return true;
    }
    if (_drawer.isOpen || _drawer.dragging) {
      _drawer.close();
      return true;
    }
    return false;
  }

  /// The list is reversed: its leading edge (minimum scroll extent) is the
  /// newest message. Used when the person sends something from further up.
  void _scrollToLatest() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final position = _scroll.position;
      if (position.pixels != position.minScrollExtent) position.jumpTo(position.minScrollExtent);
    });
  }

  Future<void> _extractWork() async {
    final chat = _chat;
    if (chat == null) return;
    final messages = <({String? id, String? messageId, String role, String text, DateTime? time})>[];
    for (final node in chat.path) {
      final role = node['role'] == 'user' ? 'user' : 'assistant';
      final content = node['content'];
      final text = content is String
          ? content
          : (content is List
                ? content.whereType<Map>().map((part) => part['text'] ?? '').join('\n')
                : '');
      if (text.trim().isEmpty) continue;
      final id = node['id'] is String ? node['id'] as String : null;
      messages.add((id: id, messageId: id, role: role, text: text, time: null));
    }
    if (!mounted) return;
    final selected = await showConversationPicker(context, messages, title: '从对话提炼工作方法');
    if (!mounted || selected == null || selected.isEmpty) return;
    try {
      final extracted = localExtractDraft(selected, sessionId: chat.id);
      await showPengbaoStudio(
        context,
        cloud: _cloud,
        seed: StudioSeed(source: 'conversation', chatId: chat.id, excerpts: selected, extracted: extracted, sessionId: chat.id),
        models: _models,
      );
    } on Object catch (error) {
      if (mounted) showPengbaoBrief(context, error is WorkFailure ? error.message : '$error');
    }
  }

  Widget _drawerContent() {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final query = _filter.text.trim().toLowerCase();
    final cloudRows = _titles.where((row) => row.title.toLowerCase().contains(query)).toList();
    final localRows = _localChats
        .where((chat) => chat.title.toLowerCase().contains(query) && !_titles.any((r) => r.id == chat.id))
        .toList();
    final desk = _computer;
    final remote = _remote;
    final canExtract = _ready && _editable && !remote && _chat != null && _turn == null;
    final canRefresh = _ready && !_busy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 10, 6),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '会话',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.headlineMedium?.copyWith(fontSize: 24, height: 1.28, fontWeight: FontWeight.w600),
                ),
              ),
              PengbaoPrimaryKey(
                buttonKey: const ValueKey('session-new-chat'),
                tooltip: '新对话',
                icon: AppIcons.add,
                onPressed: _ready && _editable
                    ? () {
                        _closeDrawer();
                        unawaited(_open(null));
                      }
                    : null,
              ),
              const SizedBox(width: 4),
              PopupMenuButton<String>(
                key: const ValueKey('session-more'),
                tooltip: '更多',
                icon: const Icon(AppIcons.more, size: 22),
                onSelected: (value) {
                  switch (value) {
                    case 'extract':
                      _closeDrawer();
                      unawaited(_extractWork());
                    case 'refresh':
                      unawaited(_reloadHistory());
                      if (_remote) {
                        unawaited(_computer.refresh());
                      } else if (_chat != null) {
                        unawaited(_refreshChat(_chat!.id, ++_openSeq));
                      } else {
                        unawaited(_connect());
                      }
                    case 'devices':
                      _closeDrawer();
                      unawaited(_devices());
                  }
                },
                itemBuilder: (context) => [
                  PopupMenuItem(
                    key: const ValueKey('session-extract'),
                    value: 'extract',
                    enabled: canExtract,
                    child: const Row(
                      children: [
                        Icon(AppIcons.summary, size: 19),
                        SizedBox(width: 10),
                        Text('提炼为 Bot'),
                      ],
                    ),
                  ),
                  PopupMenuItem(
                    key: const ValueKey('session-refresh'),
                    value: 'refresh',
                    enabled: canRefresh,
                    child: const Row(
                      children: [
                        Icon(AppIcons.refresh, size: 19),
                        SizedBox(width: 10),
                        Text('刷新'),
                      ],
                    ),
                  ),
                  PopupMenuItem(
                    key: const ValueKey('session-devices'),
                    value: 'devices',
                    enabled: _ready,
                    child: Row(
                      children: [
                        Icon(remote ? AppIcons.computer : AppIcons.thisPhone, size: 20),
                        const SizedBox(width: 10),
                        const Text('切换设备'),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          child: SizedBox(
            height: 44,
            child: TextField(
              key: const ValueKey('session-search'),
              controller: _filter,
              decoration: InputDecoration(
                hintText: '搜索会话',
                prefixIcon: const Icon(AppIcons.search, size: 18),
                prefixIconConstraints: const BoxConstraints(minWidth: 38, minHeight: 44),
                isDense: true,
                filled: true,
                fillColor: theme.colorScheme.surfaceContainerLowest.withValues(alpha: 0.55),
                contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                constraints: const BoxConstraints(minHeight: 44, maxHeight: 44),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(999),
                  borderSide: BorderSide(color: theme.colorScheme.outlineVariant.withValues(alpha: 0.7), width: 0.75),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(999),
                  borderSide: BorderSide(color: theme.colorScheme.outlineVariant.withValues(alpha: 0.7), width: 0.75),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(999),
                  borderSide: BorderSide(color: theme.colorScheme.primary, width: 1),
                ),
              ),
            ),
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(0, 0, 0, 12),
            children: [
              if (!remote) ...[
                _eyebrow(context, '云端会话'),
                if (cloudRows.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                    child: Text('暂无会话', style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary)),
                  ),
                for (final row in cloudRows)
                  PengbaoSideRow(
                    key: ValueKey('cloud-session-${row.id}'),
                    icon: AppIcons.cloud,
                    title: row.title,
                    selected: _chat?.id == row.id,
                    onTap: () {
                      _closeDrawer();
                      unawaited(_openLocal(row.id));
                    },
                  ),
                _eyebrow(context, '本地会话'),
                if (localRows.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                    child: Text('暂无本地会话', style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary)),
                  ),
                for (final chat in localRows)
                  PengbaoSideRow(
                    key: ValueKey('local-session-${chat.id}'),
                    icon: AppIcons.thisPhone,
                    title: chat.title,
                    selected: _chat?.id == chat.id,
                    onTap: () {
                      _closeDrawer();
                      unawaited(_openLocal(chat.id));
                    },
                  ),
              ],
              _eyebrow(context, '同账号电脑'),
              if (desk.devices.isEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                  child: Text('暂无同账号电脑', style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary)),
                ),
              for (final device in desk.devices)
                PengbaoSideRow(
                  key: ValueKey('drawer-device-${device.id}'),
                  icon: AppIcons.computer,
                  title: device.online ? device.name : '${device.name} · 离线',
                  subtitle: device.online ? '在线 · 可查看电脑会话并对话' : '离线 · 仅可查看已缓存历史（只读）',
                  muted: !device.online,
                  selected: remote && desk.device?.id == device.id,
                  onTap: () {
                    _closeDrawer();
                    unawaited(_selectDesktop(device));
                  },
                ),
              if (remote) ...[
                _eyebrow(context, desk.offline ? '电脑会话 · 离线缓存' : '电脑会话'),
                if (desk.sessions.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                    child: Text(
                      desk.offline ? '该设备暂无已缓存会话' : '暂无电脑会话',
                      style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary),
                    ),
                  ),
                for (final s in desk.sessions)
                  PengbaoSideRow(
                    key: ValueKey('remote-session-${s.sessionId}'),
                    icon: AppIcons.chat,
                    title: s.title?.trim().isNotEmpty == true ? s.title! : '新会话',
                    subtitle: desk.offline ? '离线缓存 · 只读' : null,
                    muted: desk.offline,
                    selected: desk.active == s.sessionId,
                    onTap: () {
                      _closeDrawer();
                      unawaited(_openRemote(s.sessionId));
                    },
                  ),
              ],
            ],
          ),
        ),
        PengbaoDrawerFooter(
          icon: remote ? AppIcons.computer : AppIcons.thisPhone,
          title: remote ? (desk.device?.name ?? '电脑') : '本机',
          subtitle: remote
              ? (desk.offline ? '离线 · 只读' : desk.ready ? '在线 · 同账号电脑' : '连接中…')
              : _ready
              ? '直连鹏宝'
              : '连接中',
          online: remote ? desk.ready : _ready,
          onAllFeatures: widget.onOpenAllFeatures,
          onSettings: widget.onOpenSettings,
        ),
      ],
    );
  }

  Widget _rightPanel() {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final desk = _computer;
    final remote = _remote;
    final name = remote ? (desk.device?.name ?? '电脑') : '本机';
    final status = remote
        ? (desk.offline ? '离线 · 只读' : desk.ready ? '在线 · 同账号电脑' : '连接中…')
        : (_ready ? '直连鹏宝' : '连接中');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 6),
          child: Row(
            children: [
              Text(
                '任务',
                style: theme.textTheme.headlineMedium?.copyWith(fontSize: 24, height: 1.28, fontWeight: FontWeight.w600),
              ),
              const Spacer(),
              TextButton(onPressed: _closeRight, child: const Text('关闭')),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Text(
            '$name · $status',
            style: theme.textTheme.labelMedium?.copyWith(color: colors.textTertiary),
          ),
        ),
        Expanded(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(AppIcons.todo, size: 38, color: colors.textTertiary),
                  const SizedBox(height: 12),
                  Text('暂无任务', style: theme.textTheme.titleMedium),
                  const SizedBox(height: 6),
                  Text(
                    remote ? '电脑会话的任务由电脑端管理；连接电脑后可在此查看。' : '本机云端会话暂无任务。',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(color: colors.textTertiary, height: 1.5),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _eyebrow(BuildContext context, String text) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 14, 12, 4),
    child: Text(
      text,
      style: AppType.eyebrow(color: DshColors.of(context).textTertiary),
    ),
  );

  Widget _tray() => ConstrainedBox(
    constraints: const BoxConstraints(maxHeight: 110),
    child: ListView(
      shrinkWrap: true,
      children: [
        for (final item in _uploads)
          ListTile(
            dense: true,
            leading: Icon(item.file != null ? AppIcons.done : AppIcons.file),
            title: Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(
              item.error ??
                  (item.file != null
                      ? '已上传'
                      : item.processing
                      ? '处理中…'
                      : '上传中…'),
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (item.error != null)
                  IconButton(
                    tooltip: '重试上传',
                    onPressed: _busy ? null : () => _run(() => _upload(item)),
                    icon: const Icon(AppIcons.retry),
                  ),
                IconButton(
                  tooltip: '移除附件',
                  onPressed: _busy ? null : () => _remove(item),
                  icon: const Icon(AppIcons.close),
                ),
              ],
            ),
          ),
      ],
    ),
  );

  Widget _pending(CloudTurn turn) {
    final branch = _conflict;
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (_busy && _cancel != null)
          TextButton(onPressed: _stop, child: const Text('停止生成'))
        else if (_busy)
          Text(turn.complete ? '正在保存…' : '准备生成…')
        else ...[
          if (_voice != null) TextButton(onPressed: _voice!.cancel, child: const Text('停止朗读')),
          Text(turn.complete ? '待同步' : '生成未完成'),
          TextButton(onPressed: _edit, child: Text(turn.complete ? '放弃' : '返回编辑')),
          FilledButton(
            onPressed: turn.complete ? () => _run(() => _save(branch: branch)) : _send,
            child: Text(turn.complete ? (_conflict ? '保存为分支' : '重试保存') : '重新生成'),
          ),
        ],
      ],
    );
  }

  List<CloudJson> _messagesFor(List<CloudJson> deskMessages, String deskPartial) {
    final remote = _remote;
    final turn = remote ? null : _turn;
    if (remote) {
      return [
        ...deskMessages,
        if (deskPartial.isNotEmpty) {'role': 'assistant', 'content': deskPartial},
      ];
    }
    return [
      for (final node in _chat?.path ?? const <CloudJson>[])
        if (turn == null || (node['id'] != turn.user['id'] && node['id'] != turn.assistant['id'])) node,
      if (turn != null) ...[turn.user, turn.assistant],
    ];
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final settings = ref.watch(settingsProvider.select((s) => (s.chatSuggestions, s.hardwareEnterSends)));
    final desk = _computer;
    final remote = _remote;
    final offline = remote && desk.offline;
    final selectedModel = _models.where((m) => m.id == _model).firstOrNull;
    final modelLabel = selectedModel == null
        ? null
        : shortModelName(selectedModel.name.isEmpty ? selectedModel.id : selectedModel.name);
    final desktopModelLabel = remote ? pengbaoDesktopModelLabel(desk) : null;
    final shownModelLabel = remote ? (desk.ready ? desktopModelLabel ?? '选择模型' : null) : modelLabel;
    final deviceName = remote ? _shortDeviceName(desk.device) : (desk.device?.name ?? l10n.commonRemoteHost);
    final statusLabel = remote
        ? (offline
              ? '$deviceName · 离线'
              : desk.ready
              ? (desk.syncing ? '$deviceName · 同步中' : desk.canSend ? '$deviceName · 在线' : '$deviceName · 同步失败')
              : '$deviceName · 连接中')
        : (_ready ? '本机 · 直连鹏宝' : '连接中');
    final title = remote
        ? desk.sessions.where((s) => s.sessionId == desk.active).firstOrNull?.title ?? '电脑会话'
        : _chat?.title ?? l10n.commonNewChat;
    final header = ChatChrome.headerHeightOf(context, typing: false);
    final generating = !remote && _turn != null && _cancel != null;
    final canStop = remote ? (desk.ready && desk.running) : (_cancel != null);
    final remoteRunning = remote && canStop;
    final pendingTurn = !remote && !offline && _turn != null && _cancel == null ? _turn : null;
    final prompt = remote ? _remotePrompt : _prompt;
    final canSend =
        canStop ||
        (_ready &&
            _editable &&
            !offline &&
            (remote ? desk.canSend : (_model != null && _uploads.every((item) => item.file != null))));
    final hasAttachments = !remote && _uploads.isNotEmpty;
    final swipe = pengbaoContentSwipeEnabled(context);
    final errorText = remote ? desk.problem ?? _error : _error;

    Widget body = _SessionConversationBody(
      state: this,
      l10n: l10n,
      edges: _edges,
      scroll: _scroll,
      loadingChat: _loadingChat || (_loading && !_ready),
      ready: _ready,
      offline: offline,
      chatSuggestions: settings.$1,
    );
    Widget page = KeyboardInsetScope(
          child: Scaffold(
            backgroundColor: Colors.transparent,
            resizeToAvoidBottomInset: true,
            body: ChatChrome(
              edges: _edges,
              aside: false,
              veiled: true,
              header: ChatHeader(
                dshSession: false,
                backend: 'pengbao',
                title: title,
                status: HeaderStatus(
                  (remote ? desk.canSend && !desk.syncing : _ready) ? StatusTone.ok : StatusTone.idle,
                  statusLabel,
                ),
                onOpenDrawer: _openDrawer,
                onTitleTap: _openDrawer,
                onNewChat: _ready && _editable && !offline ? () => _open(null) : null,
                scrolledUnder: _edges.scrolledUnder,
                trailing: shownModelLabel == null
                    ? null
                    : ModelChip.custom(label: shownModelLabel, onTap: _modelsSheet, grouped: true),
              ),
              palette: const SizedBox.shrink(),
              body: Padding(
                padding: EdgeInsets.only(top: header, bottom: ChatLayout.overlap),
                child: body,
              ),
              composer: [
                if (_ready) PengbaoUpdateBanner(updater: _session.updater),
                if (_loadError case final notice?)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                    child: Text(notice, style: TextStyle(color: DshColors.of(context).warning)),
                  ),
                if (errorText case final error?)
                  Text(
                    error,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Theme.of(context).colorScheme.error),
                  ),
                if (!_ready && !_busy && _error != null)
                  TextButton(onPressed: () => _run(_connect), child: const Text('重试连接')),
                if (desk.pending && !_stayLocal)
                  TextButton(onPressed: _busy ? null : _local, child: const Text('已保留本机草稿 · 去电脑')),
                if (!remote && !desk.pending && desk.notice != null && !desk.local && !_stayLocal)
                  TextButton(onPressed: _busy ? null : _devices, child: Text(desk.notice!)),
                if (_ready && !remote && _model == null) const Text('当前账号没有可用的文本模型'),
                if (!remote && _references.isNotEmpty)
                  LibraryChips(_references,remove:_busy?null:(r)=>setState(()=>_references.remove(r))),
                if (hasAttachments) _tray(),
                if (offline)
                  ReadOnlyBar(text: '$deviceName 已离线，仅可查看已缓存的历史会话')
                else ...[
                  if (generating || remoteRunning) PengbaoGeneratingHint(remote: remote),
                  if (pendingTurn != null) _pending(pendingTurn),
                  if (remote && desk.ready)
                    for (final request in desk.approvals)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: PengbaoSessionApprovalCard(computer: desk, request: request),
                      ),
                  ComposerSlot(
                    builder: (context, keyboardInset, maxLines) => Composer(
                      key: ObjectKey(prompt),
                      controller: prompt,
                      connected: canSend,
                      running: canStop,
                      busy: !remote && _busy && !canStop,
                      sessionReady: true,
                      hardwareEnterSends: settings.$2,
                      keyboardInset: keyboardInset,
                      maxLines: maxLines,
                      placeholder: remote ? '发给 $deviceName' : '给鹏宝发消息',
                      runningHint: generating || remoteRunning ? (remote ? '电脑正在生成…' : '正在生成…') : null,
                      onSend: remote
                          ? () {
                              if (!canSend) return;
                              final draft = prompt.text;
                              unawaited(
                                desk.send(draft.trim(), () {
                                  if (!mounted) return;
                                  if (prompt.text == draft) prompt.clear();
                                  _scrollToLatest();
                                }),
                              );
                            }
                          : _send,
                      onStop: remote ? desk.cancel : _stop,
                      hasAttachments: hasAttachments || (!remote && _references.isNotEmpty),
                      leading: !remote
                          ? AttachButton(onPressed: _ready && _editable && _uploads.length < maxAttachments ? _pick : null)
                          : null,
                      voice: remote ? _remoteVoice : _cloudVoice,
                      accessory: (generating || remoteRunning) && (prompt.text.isNotEmpty || hasAttachments)
                          ? IconButton(
                              key: const ValueKey('session-stop'),
                              onPressed: remote ? desk.cancel : _stop,
                              tooltip: '停止生成',
                              icon: const Icon(AppIcons.stop),
                            )
                          : (!remote && _cancel != null && hasAttachments && _turn == null)
                          ? IconButton(
                              onPressed: _stop,
                              tooltip: '停止上传',
                              icon: const Icon(AppIcons.stop),
                            )
                          : null,
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
    if (swipe) {
      page = PengbaoContentSwipe(left: _drawer, right: _right, child: page);
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        page,
        // While a drawer is open its root-overlay scrim and panel sit above
        // these strips, so they stay mounted and work again after it closes
        // even if the tab rebuilt in the meantime.
        PengbaoEdgeSwipe(onOpen: _openDrawer),
        PengbaoEdgeSwipe(right: true, onOpen: _openRight),
        PengbaoDrawer(
          controller: _drawer,
          onClose: _closeDrawer,
          drawerKey: const ValueKey('session-drawer'),
          builder: (context) => _drawerContent(),
        ),
        PengbaoDrawer(
          controller: _right,
          onClose: _closeRight,
          drawerKey: const ValueKey('session-tasks-panel'),
          builder: (context) => _rightPanel(),
        ),
      ],
    );
  }

  static String _shortDeviceName(DesktopDevice? device) {
    if (device == null) return '';
    final name = device.name.trim();
    final parts = name.split('·').map((part) => part.trim()).where((part) => part.isNotEmpty).toList();
    if (parts.length <= 1) return name.isEmpty ? device.suffix : name;
    return '${parts.last} · ${device.suffix}';
  }
}

class _SessionConversationBody extends StatefulWidget {
  const _SessionConversationBody({
    required this.state,
    required this.l10n,
    required this.edges,
    required this.scroll,
    required this.loadingChat,
    required this.ready,
    required this.offline,
    required this.chatSuggestions,
  });

  final PengbaoSessionTabState state;
  final L10n l10n;
  final ChatScrollEdges edges;
  final ScrollController scroll;
  final bool loadingChat;
  final bool ready;
  final bool offline;
  final bool chatSuggestions;

  @override
  State<_SessionConversationBody> createState() => _SessionConversationBodyState();
}

class _SessionConversationBodyState extends State<_SessionConversationBody> {
  bool _live = false;
  bool _attached = false;
  String _signature = '';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final live = TickerMode.valuesOf(context).enabled;
    if (live == _live) return;
    _live = live;
    if (live) {
      if (!_attached) {
        widget.state._streamTick.addListener(_tick);
        _attached = true;
      }
    } else if (_attached) {
      widget.state._streamTick.removeListener(_tick);
      _attached = false;
    }
  }

  @override
  void didUpdateWidget(_SessionConversationBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state != widget.state && _attached) {
      oldWidget.state._streamTick.removeListener(_tick);
      widget.state._streamTick.addListener(_tick);
    }
  }

  @override
  void dispose() {
    if (_attached) widget.state._streamTick.removeListener(_tick);
    super.dispose();
  }

  String _signatureOf({
    required List<CloudJson> messages,
    required bool partialTail,
    required bool generating,
    required bool remote,
    required bool loading,
    required bool offline,
  }) {
    final b = StringBuffer('$partialTail|$generating|$remote|$loading|$offline|${messages.length}|');
    for (final message in messages) {
      final id = message['id'];
      b.write(id is String ? id : (message['role']?.toString() ?? ''));
      b.write(',');
    }
    return b.toString();
  }

  void _tick() {
    if (!mounted || !_live) return;
    final state = widget.state;
    final messages = state._messagesFor(state._computer.messages, state._computer.partial);
    final remote = state._remote;
    final partialTail = remote && state._computer.partial.isNotEmpty;
    final generating = !remote && state._cancel != null;
    final signature = _signatureOf(
      messages: messages,
      partialTail: partialTail,
      generating: generating,
      remote: remote,
      loading: widget.loadingChat,
      offline: widget.offline,
    );
    if (signature != _signature) {
      setState(() {});
    } else {
      state._tailTick.value++;
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final l10n = widget.l10n;
    final messages = state._messagesFor(state._computer.messages, state._computer.partial);
    final loadingChat = widget.loadingChat;
    final remote = state._remote;
    final desk = state._computer;
    final partialTail = remote && desk.partial.isNotEmpty;
    final generating = !remote && state._cancel != null;
    _signature = _signatureOf(
      messages: messages,
      partialTail: partialTail,
      generating: generating,
      remote: remote,
      loading: loadingChat,
      offline: widget.offline,
    );
    if (messages.isEmpty && loadingChat) {
      return const Center(child: CircularProgressIndicator());
    }
    if (messages.isEmpty) {
      return Align(
        alignment: const Alignment(0, -0.25),
        child: SingleChildScrollView(
          child: ChatEmptyState(
            connected: true,
            hero: const BrandMark(size: 60),
            workspace: remote ? PengbaoSessionTabState._shortDeviceName(desk.device) : l10n.commonThisPhone,
            onWorkspace: remote || !widget.ready ? null : state._devices,
            options: Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                QuietChip(
                  label: 'Bots',
                  icon: AppIcons.bot,
                  onTap: widget.ready ? state.widget.onSwitchToBots : null,
                ),
                QuietChip(
                  label: '历史会话',
                  icon: AppIcons.history,
                  onTap: widget.ready ? state._openDrawer : null,
                ),
              ],
            ),
            suggestions: !widget.chatSuggestions || widget.offline
                ? const []
                : remote
                ? defaultSuggestions
                : const [
                    ChatSuggestion(AppIcons.tip, '整理思路', '帮我梳理下面的想法，提炼关键问题和下一步行动。'),
                    ChatSuggestion(
                      AppIcons.code,
                      '检查代码',
                      '帮我检查这段代码，解释问题并给出修改建议。',
                      tint: SuggestionTint.violet,
                    ),
                    ChatSuggestion(
                      AppIcons.file,
                      '总结资料',
                      '请提炼这份资料的要点，并列出需要进一步确认的细节。',
                      tint: SuggestionTint.teal,
                    ),
                    ChatSuggestion(
                      AppIcons.bot,
                      '制定计划',
                      '请先了解我的目标和时间安排，再帮我制定一份可执行的计划。',
                      tint: SuggestionTint.amber,
                    ),
                  ],
            onSuggestion: (suggestion) => state._prompt.text = suggestion.prompt,
          ),
        ),
      );
    }
    final remoteInfo = remote ? PengbaoMessageRemote(computer: desk, sessionId: desk.active) : null;
    final tailTick = state._tailTick;
    return _ChatMessageList(
      // Another conversation starts at its newest message, never at the
      // previous conversation's reading position.
      key: ValueKey('${state._conversationKey}#${state._conversationEpoch}'),
      messages: messages,
      partialTail: partialTail,
      generating: generating,
      tailTick: tailTick,
      scroll: widget.scroll,
      edges: widget.edges,
      itemBuilder: (context, message, streaming, partial) {
        String contentOf(CloudJson msg) => msg['content'] is String ? msg['content'] as String : '';
        Widget bubble(CloudJson msg) => pengbaoMessageBubble(
          context,
          msg,
          streaming: streaming,
          remote: remoteInfo,
          onReadAloud: state._busy || (state._remote && state._computer.running)
              ? null
              : () => state._readAloud(maskSecrets(contentOf(msg), mark: '')),
        );
        if (!streaming && !partial) return bubble(message);
        // Streaming tail: only this bubble rebuilds for each coalesced chunk.
        return PengbaoLiveValueListenableBuilder<int>(
          valueListenable: tailTick,
          builder: (context, _) => partial
              ? bubble(<String, Object?>{'role': 'assistant', 'content': state._computer.partial})
              : bubble(message),
        );
      },
    );
  }
}

const _partialMessageKey = ValueKey<String>('pengbao:partial');

/// Reversed message list anchored at the newest message (scroll offset zero).
///
/// Following the bottom is therefore free: growing or appended content at the
/// bottom keeps the newest line in view without post-frame jumps. When the
/// person scrolls back into history the list stays where it is: layout changes
/// keep the bottom-most visible message at the same spot (older pages above
/// never move it, new bottom content is compensated, and composer/viewport
/// height changes are offset as well). Scrolling back to the bottom resumes
/// following.
class _ChatMessageList extends StatefulWidget {
  const _ChatMessageList({
    super.key,
    required this.messages,
    required this.partialTail,
    required this.generating,
    this.tailTick,
    required this.scroll,
    required this.edges,
    required this.itemBuilder,
  });

  final List<CloudJson> messages;
  final bool partialTail;
  final bool generating;

  /// Fires when only the streaming tail's text grew (no list rebuild). The
  /// list listens to keep its history anchor fresh.
  final ValueListenable<int>? tailTick;
  final ScrollController scroll;
  final ChatScrollEdges edges;
  final Widget Function(BuildContext context, CloudJson message, bool streaming, bool partial) itemBuilder;

  @override
  State<_ChatMessageList> createState() => _ChatMessageListState();
}


class _ChatMessageListState extends State<_ChatMessageList> {
  static const _nearBottom = 24.0;

  final _listKey = GlobalKey();
  late final _physics = _FollowBottomPhysics(adjust: _adjust);
  bool _follow = true;
  bool _userScrolling = false;
  List<Key> _keys = const [];
  List<Key> _renderedKeys = const [];
  Map<Key, int> _indexByKey = const {};
  ({Key key, double offset})? _anchor;
  bool _renderedSync = false;
  double? _viewport;

  @override
  void initState() {
    super.initState();
    widget.tailTick?.addListener(_onTailTick);
  }

  @override
  void didUpdateWidget(_ChatMessageList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tailTick != widget.tailTick) {
      oldWidget.tailTick?.removeListener(_onTailTick);
      widget.tailTick?.addListener(_onTailTick);
    }
  }

  @override
  void dispose() {
    widget.tailTick?.removeListener(_onTailTick);
    super.dispose();
  }

  /// A tail-only chunk skips this list's build, so [build] would not recapture
  /// the anchor before the growing bubble relayouts; capture it here, while
  /// the previous layout is still current.
  void _onTailTick() {
    if (!_follow) _anchor = _visibleAnchor();
  }

  double? _adjust(ScrollMetrics oldPosition, ScrollMetrics newPosition, bool isScrolling, double velocity) {
    // The viewport can change while the composer grows (approval card, error
    // line). Track it here rather than through oldPosition: a layout retry
    // after a correction sees the same old metrics, which would apply the
    // viewport delta twice.
    final previousViewport = _viewport ?? oldPosition.viewportDimension;
    _viewport = newPosition.viewportDimension;
    if (_follow) {
      if (isScrolling || velocity != 0) return null;
      return newPosition.pixels == newPosition.minScrollExtent ? null : newPosition.minScrollExtent;
    }
    final shift = _takeAnchor() ?? 0;
    final correction = shift - (newPosition.viewportDimension - previousViewport);
    if (correction == 0) return null;
    final next = (newPosition.pixels + correction).clamp(newPosition.minScrollExtent, newPosition.maxScrollExtent);
    return next == newPosition.pixels ? null : next;
  }

  double? _takeAnchor() {
    final anchor = _anchor;
    _anchor = null;
    if (anchor == null) return null;
    final sliver = _listKey.currentContext?.findRenderObject();
    if (sliver is! RenderSliverMultiBoxAdaptor) return null;
    for (RenderBox? child = sliver.firstChild; child != null; child = sliver.childAfter(child)) {
      final data = child.parentData;
      if (data is! SliverMultiBoxAdaptorParentData) continue;
      final index = data.index;
      final offset = data.layoutOffset;
      if (index == null || offset == null || index < 0 || index >= _keys.length) continue;
      if (_keys[index] == anchor.key) return offset - anchor.offset;
    }
    return null;
  }

  ({Key key, double offset})? _visibleAnchor() {
    final sliver = _listKey.currentContext?.findRenderObject();
    if (sliver is! RenderSliverMultiBoxAdaptor) return null;
    final position = widget.scroll.hasClients ? widget.scroll.position : null;
    final start = position?.pixels ?? 0.0;
    final end = start + (position?.viewportDimension ?? double.infinity);
    ({Key key, double offset})? best;
    for (RenderBox? child = sliver.firstChild; child != null; child = sliver.childAfter(child)) {
      final data = child.parentData;
      if (data is! SliverMultiBoxAdaptorParentData) continue;
      final index = data.index;
      final offset = data.layoutOffset;
      if (index == null || offset == null || index < 0 || index >= _renderedKeys.length) continue;
      if (offset < start || offset >= end) continue;
      if (best == null || offset < best.offset) best = (key: _renderedKeys[index], offset: offset);
    }
    return best;
  }

  void _syncRenderedKeys() {
    if (_renderedSync) return;
    _renderedSync = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _renderedSync = false;
      if (mounted) _renderedKeys = _keys;
    });
  }

  void _reportEdges(ScrollMetrics metrics) {
    widget.edges.reportTop(metrics);
    widget.edges.reportBottom(metrics);
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    final metrics = notification.metrics;
    _reportEdges(metrics);
    final atBottom = metrics.pixels <= _nearBottom;
    if (notification is UserScrollNotification) {
      _userScrolling = notification.direction != ScrollDirection.idle;
    } else if (notification is ScrollUpdateNotification) {
      if (notification.dragDetails != null || _userScrolling) _setFollow(atBottom);
    } else if (notification is ScrollEndNotification) {
      _userScrolling = false;
      _setFollow(atBottom);
    } else if (notification is ScrollStartNotification && notification.dragDetails != null && !atBottom) {
      _setFollow(false);
    }
    return false;
  }

  void _setFollow(bool value) {
    if (_follow == value) return;
    _follow = value;
    if (value) _anchor = null;
  }

  @override
  Widget build(BuildContext context) {
    final messages = widget.messages;
    final count = messages.length;
    final keys = List<Key>.generate(count, (index) {
      if (index == 0 && widget.partialTail) return _partialMessageKey;
      final message = messages[count - 1 - index];
      final id = message['id'];
      return id is String ? ValueKey('id:$id') : ObjectKey(message);
    });
    _anchor = _follow ? null : _visibleAnchor();
    _keys = keys;
    _indexByKey = {for (var i = 0; i < count; i++) keys[i]: i};
    _syncRenderedKeys();
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (notification) {
        if (notification.depth == 0) _reportEdges(notification.metrics);
        return false;
      },
      child: NotificationListener<ScrollNotification>(
        onNotification: _onScroll,
        child: CustomScrollView(
          key: const ValueKey('pengbao-message-list'),
          controller: widget.scroll,
          physics: _physics,
          reverse: true,
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.all(16),
              sliver: SliverList(
                key: _listKey,
                delegate: SliverChildBuilderDelegate(
                  (context, index) {
                    final message = messages[count - 1 - index];
                    final partial = index == 0 && widget.partialTail;
                    final streaming = index == 0 && ((widget.generating && message['role'] == 'assistant') || partial);
                    return KeyedSubtree(
                      key: keys[index],
                      child: widget.itemBuilder(context, message, streaming, partial),
                    );
                  },
                  childCount: count,
                  findChildIndexCallback: (key) => _indexByKey[key],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FollowBottomPhysics extends ScrollPhysics {
  const _FollowBottomPhysics({required this.adjust, super.parent});

  final double? Function(ScrollMetrics oldPosition, ScrollMetrics newPosition, bool isScrolling, double velocity)
  adjust;

  @override
  _FollowBottomPhysics applyTo(ScrollPhysics? ancestor) =>
      _FollowBottomPhysics(adjust: adjust, parent: buildParent(ancestor));

  @override
  double adjustPositionForNewDimensions({
    required ScrollMetrics oldPosition,
    required ScrollMetrics newPosition,
    required bool isScrolling,
    required double velocity,
  }) {
    final next = adjust(oldPosition, newPosition, isScrolling, velocity);
    if (next == null) {
      return super.adjustPositionForNewDimensions(
        oldPosition: oldPosition,
        newPosition: newPosition,
        isScrolling: isScrolling,
        velocity: velocity,
      );
    }
    return next.clamp(newPosition.minScrollExtent, newPosition.maxScrollExtent).toDouble();
  }
}
