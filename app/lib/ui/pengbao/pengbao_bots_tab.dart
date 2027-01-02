// Bots tab of the lightweight shell: a conversation first. When the shared
// desktop relay reaches a DS Bot Host, it shows that Host's real Bots, group
// chats, tasks and approvals; otherwise (or while the desktop is offline) the
// phone Bot keeps working with cloud models, text skills and local history.

import 'dart:async';
import 'dart:convert';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../pengbao/pengbao_bot_host.dart';
import '../../pengbao/pengbao_chat_cache.dart';
import '../../pengbao/pengbao_computer.dart';
import '../../pengbao/pengbao_relay.dart' show DesktopDevice;
import '../../pengbao/pengbao_service.dart';
import '../../pengbao/pengbao_work.dart';
import '../../pengbao/pengbao_work_controller.dart';
import '../../state/settings_state.dart';
import '../chat/chat_chrome.dart';
import '../chat/composer.dart';
import '../chat/empty_actions.dart' show QuietChip, SuggestionTint;
import '../chat/empty_state.dart' show ChatEmptyState, ChatSuggestion;
import '../chat/model_sheet.dart' show ModelChip, shortModelName;
import '../chat/voice/chat_voice.dart';
import '../chat/voice/voice_controller.dart';
import '../chat/widgets/read_only_bar.dart';
import '../bots/bot_chat_kit.dart' show BotHistoryView;
import '../common/app_dialog.dart';
import '../common/app_sheet.dart';
import '../common/keyboard_inset.dart';
import '../common/sheet_title_bar.dart';
import '../pengbao/pengbao_session.dart';
import '../pengbao/pengbao_update_sheet.dart';
import '../shell/brand_mark.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'pengbao_bots_sheets.dart';
import 'pengbao_widgets.dart';
import 'pengbao_dispatch_sheet.dart';
import 'pengbao_knowledge_sheet.dart';
import 'pengbao_library_picker.dart';
import 'pengbao_market_sheet.dart';
import 'pengbao_studio_sheet.dart';
import 'pengbao_work_sheets.dart';

class PengbaoBotsTab extends ConsumerStatefulWidget {
  const PengbaoBotsTab({
    super.key,
    required this.devices,
    required this.computer,
    required this.onOpenAllFeatures,
    required this.onOpenSettings,
    required this.onSwitchToSessions,
    required this.onSwitchToDiscover,
  });

  final ValueNotifier<List<DesktopDevice>> devices;
  final PengbaoComputer computer;
  final VoidCallback onOpenAllFeatures;
  final VoidCallback onOpenSettings;
  final VoidCallback onSwitchToSessions;
  final VoidCallback onSwitchToDiscover;

  @override
  ConsumerState<PengbaoBotsTab> createState() => PengbaoBotsTabState();
}

class PengbaoBotsTabState extends ConsumerState<PengbaoBotsTab> {
  bool _inited = false;
  late PengbaoSession _session;
  late PengbaoBotHost _host;
  late PengbaoWorkController _work;
  BotWorkspace? _workspace;
  late final VoiceInputController _botVoice;
  final _prompt = TextEditingController();
  final _scroll = ScrollController();
  final _edges = ChatScrollEdges();
  final _streamTick = ValueNotifier<int>(0);
  final _tailTick = ValueNotifier<int>(0);
  List<PengbaoModel> _models = const [];
  String? _model;
  String? _running;
  String _answer = '';
  String? _action;
  String? _error;
  bool _ready = false;
  bool _busy = false;
  final _drawer = PengbaoDrawerController();
  final _tasks = PengbaoDrawerController(right: true);
  bool _showPhone = false;
  String? _cachedView;
  bool _wasHostReady = false;
  int _lastDesktopItems = 0;
  int _lastStreamLength = 0;
  Completer<void>? _cancel;
  Timer? _draftTimer;
  Timer? _scrollTimer;
  bool _restoringDraft = false;
  bool _restoringScroll = false;
  bool _visible = true;
  bool _followBottom = true;
  String _lastConversationKey = '';
  final _botSearch = TextEditingController();

  PengbaoService get _service => _session.service;
  PengbaoCloud get _cloud => _session.cloud;
  PengbaoChatCache? get _cache => PengbaoChatCache.instance;
  String get _account => _cloud.account;
  bool get _desktop => _host.ready && !_showPhone;
  bool get _cachedDesktop => !_host.ready && _cachedView != null;
  bool get _desktopSurface => _desktop || _cachedDesktop;
  bool get _desktopGenerating => _desktop && _host.streaming;
  bool get _phoneGenerating => !_desktopSurface && _cancel != null;
  bool get _generating => _desktopGenerating || _phoneGenerating;
  bool get _desktopOnline => widget.devices.value.any((d) => d.online);
  bool get _editable {
    if (_desktop) return _host.ready && !_host.readOnly && !_host.sending;
    if (_cachedDesktop) return false;
    return !_busy && _cancel == null;
  }

  String get _conversationKey {
    if (_desktopSurface) {
      return 'desktop:${_host.deviceId ?? 'none'}:${_host.activeConversation ?? 'none'}';
    }
    final ws = _workspace;
    return 'bot:${ws?.active ?? 'pengbao'}:${ws?.current ?? 'new'}';
  }

  String get _activeTitle {
    if (_desktopSurface) {
      if (_host.activeRoomId != null) return _host.activeRoom?.name ?? '群聊';
      final bot = _host.activeBot;
      if (bot != null && bot.name.isNotEmpty) return bot.name;
      return _cachedDesktop ? '桌面缓存' : '桌面 Host';
    }
    final ws = _workspace;
    if (ws == null) return '鹏宝';
    return ws.choices.where((c) => c.id == ws.active).firstOrNull?.title ?? '鹏宝';
  }

  bool get _activeIsMain => _desktopSurface && _host.activeRoomId == null && _host.activeBot != null && (_host.team?.isMain(_host.activeBot!.id) ?? false);

  /// 主理鹏宝 always stays first in the drawer list.
  List<DsBot> get _sortedBots {
    final bots = [..._host.bots];
    final team = _host.team;
    if (team == null) return bots;
    bots.sort((a, b) {
      final am = team.isMain(a.id), bm = team.isMain(b.id);
      if (am != bm) return am ? -1 : 1;
      return 0;
    });
    return bots;
  }

  DsBot? get _activeBot => _desktopSurface ? _host.activeBot : null;
  DsBotRoom? get _activeRoom => _desktopSurface ? _host.activeRoom : null;

  String get _statusLine {
    if (_desktop) {
      if (_host.activeRoomId != null) return '群聊 · 桌面 Host 在线';
      final bot = _host.activeBot;
      final role = bot != null && bot.role.isNotEmpty ? '${bot.role} · ' : '';
      return '${_activeIsMain ? '主理 Bot · ' : ''}$role桌面在线 · 桌面 ds-bot Host';
    }
    if (_cachedDesktop) {
      return _host.activeRoomId != null ? '群聊 · 桌面离线，仅可查看缓存' : '桌面 Bot · 桌面离线，仅可查看缓存';
    }
    if (_showPhone && _host.ready) return '手机 Bot · 市场 Bot（桌面在线）';
    if (widget.computer.ready && _host.phase == PengbaoBotHostPhase.unavailable) return '手机 Bot · 桌面端未启用 DS Bot';
    if (widget.computer.ready && _host.phase == PengbaoBotHostPhase.connecting) return '手机 Bot · 正在连接桌面 Host…';
    return '手机 Bot · 桌面离线';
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
    _host = PengbaoBotHost(_cloud, widget.computer)
      ..addListener(_hostChanged)
      ..streamingTextListenable.addListener(_streamChanged);
    _work = PengbaoWorkController(_host)..addListener(_rebuild);
    _botVoice = chatVoiceInput(ref, _prompt, () => mounted);
    _prompt.addListener(_draftChanged);
    _botSearch.addListener(_rebuild);
    _scroll.addListener(_scrollChanged);
    widget.devices.addListener(_devicesChanged);
    unawaited(_connectBots());
  }

  @override
  void dispose() {
    _draftTimer?.cancel();
    _scrollTimer?.cancel();
    _botVoice.dispose();
    _prompt.dispose();
    _botSearch.dispose();
    _scroll.dispose();
    _edges.dispose();
    _streamTick.dispose();
    _tailTick.dispose();
    _drawer.dispose();
    _tasks.dispose();
    widget.devices.removeListener(_devicesChanged);
    _host.removeListener(_hostChanged);
    _host.streamingTextListenable.removeListener(_streamChanged);
    _work.removeListener(_rebuild);
    _work.dispose();
    _host.dispose();
    if (_cancel case final c? when !c.isCompleted) c.complete();
    super.dispose();
  }

  void _devicesChanged() => _rebuild();

  void _streamChanged() {
    final length = _host.streamingText.length;
    final grew = _desktop && length > _lastStreamLength;
    _lastStreamLength = length;
    if (grew && _followBottom) _bottom();
  }

  void _hostChanged() {
    if (!mounted) return;
    final ready = _host.ready;
    if (ready != _wasHostReady) {
      _showPhone = false;
      _cachedView = null;
      _prompt.clear();
      _wasHostReady = ready;
    }
    final key = _conversationKey;
    final switched = key != _lastConversationKey;
    _lastConversationKey = key;
    final count = _host.items.length;
    final grew = _desktop && !switched && count > _lastDesktopItems;
    _lastDesktopItems = count;
    if (switched) _lastStreamLength = _host.streamingText.length;
    _rebuild();
    if (switched) {
      _restoreScrollForCurrent();
    } else if (grew) {
      _bottom();
    }
  }

  void _rebuild() {
    if (!mounted || !_visible) return;
    setState(() {});
  }

  void _draftChanged() {
    if (_restoringDraft) return;
    if (_cancel != null || _desktopGenerating) _rebuild();
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 300), _saveDraftNow);
  }

  void _saveDraftNow() {
    if (_desktopSurface) return;
    _cache?.saveDraft(_account, _conversationKey, _prompt.text);
  }

  void _restoreDraftForCurrent() {
    if (_desktopSurface) return;
    final text = _cache?.draft(_account, _conversationKey) ?? '';
    _restoringDraft = true;
    try {
      if (_prompt.text != text) _prompt.text = text;
      _prompt.selection = TextSelection.collapsed(offset: _prompt.text.length);
    } finally {
      _restoringDraft = false;
    }
  }

  void _scrollChanged() {
    if (_scroll.hasClients) {
      final position = _scroll.position;
      _followBottom = position.pixels >= position.maxScrollExtent - 80;
    }
    if (_restoringScroll) return;
    _scrollTimer?.cancel();
    _scrollTimer = Timer(const Duration(milliseconds: 250), _saveScrollNow);
  }

  void _saveScrollNow() {
    if (!_scroll.hasClients) return;
    _cache?.saveScrollOffset(_account, _conversationKey, _scroll.offset);
  }

  void _restoreScrollForCurrent() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_visible || !_scroll.hasClients) return;
      final offset = _cache?.scrollOffset(_account, _conversationKey);
      if (offset != null) {
        _restoringScroll = true;
        final max = _scroll.position.maxScrollExtent;
        _scroll.jumpTo(offset.clamp(0.0, max));
        _followBottom = offset >= max - 80;
        _restoringScroll = false;
      } else {
        _bottom(force: true);
      }
    });
  }

  Future<void> _connectBots() async {
    try {
      final models = await _service.models();
      final ws = BotWorkspace(_cloud);
      await ws.restore();
      if (!mounted) return;
      _workspace = ws;
      _models = models;
      _selectBotModel();
      _ready = true;
      _lastConversationKey = _conversationKey;
      _restoreDraftForCurrent();
      _rebuild();
      _restoreScrollForCurrent();
    } catch (error) {
      if (!mounted) return;
      _error = error is PengbaoFailure ? error.message : '暂时无法连接手机 Bot，请检查网络后重试';
      _rebuild();
    }
  }

  void _selectBotModel() {
    final ws = _workspace;
    final model = _model ?? ws?.model;
    _model = _models.any((m) => m.id == model) ? model : _models.firstOrNull?.id;
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      if (!mounted) return;
      _error = error is PengbaoFailure ? error.message : '操作未完成，请检查网络后重试';
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _cancel = null;
        });
      }
    }
  }

  Future<bool> _allowBotChange() async =>
      _prompt.text.isEmpty || await confirmPengbao(context, '切换并舍弃未发送的 Bot 草稿？');

  void _bottom({bool force = false}) {
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_visible || !_scroll.hasClients) return;
      if (!force && !_followBottom) return;
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  final _draftRefs = <String,List<LibraryReference>>{};
  List<LibraryReference> get _refs => _draftRefs[_conversationKey] ?? const [];

  Future<void> _pickLibrary() async {
    final key = _conversationKey;
    final picked = await pickLibrary(context,selected:_refs);
    if(mounted && picked!=null) setState(()=>_draftRefs[key]=picked);
  }

  Future<void> _openBotAddMenu() async {
    final action = await showAppSheet<String>(
      context,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        top: false,
        child: ListView(
          shrinkWrap: true,
          children: [
            const SheetTitleBar('添加内容'),
            ListTile(
              key: const ValueKey('bot-add-library'),
              leading: const Icon(AppIcons.files),
              title: const Text('资料库'),
              subtitle: const Text('引用资料库中的资料或知识集'),
              onTap: () => Navigator.pop(sheet, 'library'),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 4, 20, 16),
              child: Text('手机 Bot 当前仅支持文本消息与资料库引用。'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || action != 'library') return;
    await _pickLibrary();
  }

  Future<void> _sendBot() => _run(() async {
    final ws = _workspace;
    if (ws == null || _model == null || _cancel != null) return;
    final key = _conversationKey;
    final draft = _prompt.text.trim();
    final prompt = draft.isEmpty && _refs.isNotEmpty ? '请先阅读我引用的资料' : draft;
    if (prompt.isEmpty) return;
    final cancel = Completer<void>();
    setState(() {
      _cancel = cancel;
      _running = prompt;
      _answer = '';
      _action = null;
    });
    _bottom(force: true);
    try {
      await for (final text in ws.run(
        _model!,
        prompt,
        cancel,
        references:_refs,
        onAction: (action) {
          if (mounted) setState(() => _action = action);
        },
      )) {
        if (!mounted) return;
        _action = null;
        final first = _answer.isEmpty;
        _answer += text;
        if (first) {
          _streamTick.value++;
        } else {
          _tailTick.value++;
        }
        if (_followBottom) _bottom();
      }
      _draftRefs.remove(key);
      if (mounted && _prompt.text.trim() == draft) _prompt.clear();
      _saveDraftNow();
      _cache?.saveBot(_account, 'last', {
        'id': ws.active,
        'thread': ws.current,
        'messages': ws.messages,
      });
      unawaited(_work.recordPhoneDispatch(prompt, name: _activeTitle, id: ws.active));
    } catch (error) {
      if(error is PengbaoFailure && const {403,404,410}.contains(error.statusCode)) _draftRefs.remove(key);
      if (cancel.isCompleted) throw const PengbaoFailure('生成已停止');
      rethrow;
    } finally {
      _running = _action = null;
      _answer = '';
      if (mounted) _streamTick.value++;
      _bottom();
    }
  });

  Future<void> _sendDesktop() async {
    if (_busy || _host.sending || _desktopGenerating) return;
    final prompt = _prompt.text.trim();
    if (prompt.isEmpty || !_host.ready || _host.readOnly) return;
    setState(() => _error = null);
    final requestId = DsBotApi.newRequestId();
    final ok = await _host.send(prompt, requestId: requestId);
    if (!mounted) return;
    if (ok) {
      final target = _currentDesktopTarget();
      if (target != null) unawaited(_work.recordDesktopDispatch(target, prompt, requestId: requestId));
    }
    if (ok && _prompt.text.trim() == prompt) _prompt.clear();
    if (!ok) setState(() => _error = _host.actionError ?? '消息未发送');
    if (ok) _bottom(force: true);
  }

  DispatchTarget? _currentDesktopTarget() {
    final targets = _work.dispatchTargets();
    if (_host.activeRoomId != null) {
      return targets.where((item) => item.kind == DispatchTargetKind.desktopRoom && item.id == _host.activeRoomId).firstOrNull;
    }
    if (_host.activeBotId != null) {
      return targets.where((item) => item.kind == DispatchTargetKind.desktopBot && item.id == _host.activeBotId).firstOrNull;
    }
    return null;
  }

  DispatchTarget? _currentTarget() {
    if (_desktopSurface) {
      final desktop = _currentDesktopTarget();
      if (desktop != null) return desktop;
      return _work.defaultTarget();
    }
    final ws = _workspace;
    if (ws != null) {
      final id = ws.active;
      final name = ws.choices.where((item) => item.id == id).firstOrNull?.title ?? '鹏宝';
      return DispatchTarget(
        kind: DispatchTargetKind.phoneMain,
        id: id,
        name: name,
        source: WorkSource.phone,
        subtitle: '主理鹏宝 · 手机独立执行',
        isMain: id == 'pengbao',
      );
    }
    return _work.defaultTarget();
  }

  Future<void> _dispatchSheet() async {
    await showPengbaoDispatchSheet(
      context,
      work: _work,
      current: _currentTarget(),
      onPhoneSend: _dispatchToPhone,
      onDesktopSent: _focusDispatchTarget,
      onMessage: (message) {
        if (mounted) showPengbaoBrief(context, message);
      },
    );
  }

  Future<void> _dispatchToPhone(DispatchTarget target, String text) async {
    final ws = _workspace;
    if (ws == null) return;
    if (ws.active != target.id && ws.choices.any((item) => item.id == target.id)) {
      await _run(() async {
        await ws.select(target.id);
        if (!mounted) return;
        _showPhone = true;
        _cachedView = null;
        _selectBotModel();
        _restoreDraftForCurrent();
        _rebuild();
      });
    }
    if (!mounted) return;
    _showPhone = true;
    _cachedView = null;
    _prompt.text = text;
    await _sendBot();
  }

  Future<void> _focusDispatchTarget(DispatchTarget target) async {
    if (!mounted) return;
    if (target.kind == DispatchTargetKind.desktopRoom && _host.activeRoomId != target.id) {
      if (_prompt.text.isEmpty && !_desktopGenerating) await _pickDesktopRoom(target.id);
    } else if (target.kind == DispatchTargetKind.desktopBot && _host.activeBotId != target.id) {
      if (_prompt.text.isEmpty && !_desktopGenerating) await _pickDesktopBot(target.id);
    }
  }

  void _openApprovalConversation(WorkApproval approval) {
    if (approval.source != WorkSource.computer) return;
    if (approval.roomId != null) {
      unawaited(_pickDesktopRoom(approval.roomId!));
    } else if (approval.botId != null) {
      unawaited(_pickDesktopBot(approval.botId!));
    }
  }

  void _stop() {
    if (_desktop) {
      unawaited(_host.stopActive());
      return;
    }
    if (_cancel case final c? when !c.isCompleted) c.complete();
  }

  Future<void> _pickBot(String id) async {
    if (!_desktopSurface && id == _workspace?.active && !_showPhone) return;
    if (!await _allowBotChange()) return;
    if (!mounted) return;
    _saveDraftNow();
    _saveScrollNow();
    FocusManager.instance.primaryFocus?.unfocus();
    final ws = _workspace;
    if (ws == null) return;
    await _run(() async {
      if (ws.choices.any((c) => c.id == id) && ws.active != id) await ws.select(id);
      if (!mounted) return;
      _showPhone = true;
      _cachedView = null;
      _prompt.clear();
      _selectBotModel();
      _restoreDraftForCurrent();
      _rebuild();
      _restoreScrollForCurrent();
    });
    _closeDrawer();
  }

  Future<void> _pickDesktopBot(String id) async {
    if (!await _allowBotChange()) return;
    if (!mounted) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final wasReady = _host.ready;
    _prompt.clear();
    setState(() {
      _showPhone = false;
      _cachedView = wasReady ? null : 'bot:$id';
      _error = null;
    });
    _closeDrawer();
    await _host.selectBot(id);
    if (!mounted) return;
    _bottom(force: true);
  }

  Future<void> _pickDesktopRoom(String id) async {
    if (!await _allowBotChange()) return;
    if (!mounted) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final wasReady = _host.ready;
    _prompt.clear();
    setState(() {
      _showPhone = false;
      _cachedView = wasReady ? null : 'room:$id';
      _error = null;
    });
    _closeDrawer();
    await _host.selectRoom(id);
    if (!mounted) return;
    _bottom(force: true);
  }

  Future<void> _openThread(String id) async {
    final ws = _workspace;
    if (ws == null) return;
    if (!await _allowBotChange()) return;
    if (!mounted) return;
    _saveDraftNow();
    _saveScrollNow();
    await _run(() async {
      await ws.open(id);
      if (!mounted) return;
      _showPhone = true;
      _cachedView = null;
      _prompt.clear();
      _restoreDraftForCurrent();
      _rebuild();
      _restoreScrollForCurrent();
    });
    _closeDrawer();
  }

  Future<void> _newBotThread() async {
    final ws = _workspace;
    if (ws == null) return;
    if (_desktopSurface) return;
    if (!await _allowBotChange()) return;
    if (!mounted) return;
    _saveDraftNow();
    _saveScrollNow();
    await _run(() async {
      await ws.open(null);
      if (!mounted) return;
      _showPhone = true;
      _cachedView = null;
      _prompt.clear();
      _restoreDraftForCurrent();
      _rebuild();
      _bottom(force: true);
    });
  }

  Future<void> _chooseBot() async {
    final ws = _workspace;
    if (ws == null) return;
    final result = await showAppSheet<String>(
      context,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              const SheetTitleBar('我的 Bot'),
              const ListTile(dense: true, title: Text('默认是主理 Bot「鹏宝」，也可以切换市场里的其他 Bot')),
              ListTile(
                key: const ValueKey('bot-choice-pengbao'),
                leading: const Icon(AppIcons.bot),
                title: const Text('鹏宝'),
                subtitle: const Text('主理 Bot'),
                trailing: ws.active == 'pengbao' && !_desktopSurface
                    ? const Icon(AppIcons.selected)
                    : null,
                onTap: () => Navigator.pop(sheet, 'pengbao'),
              ),
              for (final item in ws.choices.where((c) => c.id != 'pengbao'))
                ListTile(
                  key: ValueKey('bot-choice-${item.id}'),
                  leading: const Icon(AppIcons.bot),
                  title: Text(item.title),
                  subtitle: Text(item.version),
                  trailing: item.id == ws.active && !_desktopSurface
                      ? const Icon(AppIcons.selected)
                      : IconButton(
                          tooltip: '移除 Bot',
                          icon: const Icon(AppIcons.close),
                          onPressed: () => Navigator.pop(sheet, 'remove:${item.id}'),
                        ),
                  onTap: () => Navigator.pop(sheet, item.id),
                ),
              const Divider(),
              ListTile(
                key: const ValueKey('bot-open-market'),
                leading: const Icon(AppIcons.allFeatures),
                title: const Text('Bot 市场'),
                subtitle: const Text('浏览并选用更多团队 Bot'),
                onTap: () => Navigator.pop(sheet, 'market'),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || result == null) return;
    if (result == 'market') {
      await _marketSheet();
      return;
    }
    if (result.startsWith('remove:')) {
      final id = result.substring('remove:'.length);
      await _run(() async {
        if (!await confirmPengbao(context, '从我的 Bot 移除？本机历史将保留。')) return;
        await ws.remove(id);
        if (!mounted) return;
        _selectBotModel();
        _rebuild();
      });
      return;
    }
    await _pickBot(result);
  }

  Future<void> _marketSheet() async {
    final ws = _workspace;
    if (ws == null) return;
    await showPengbaoMarketSheet(
      context,
      cloud: _cloud,
      workspace: ws,
      work: _work,
      models: _models,
      onUsePhone: _usePhoneMarketBot,
    );
  }

  Future<bool> _usePhoneMarketBot(MarketBot item) async {
    final ws = _workspace;
    if (ws == null) return false;
    var ok = false;
    await _run(() async {
      if (!await _allowBotChange()) return;
      await ws.use(item);
      if (!mounted) return;
      _showPhone = true;
      _cachedView = null;
      _selectBotModel();
      _prompt.clear();
      _rebuild();
      ok = true;
    });
    if (!ok && mounted && _error != null) showPengbaoBrief(context, _error!);
    return ok;
  }

  /// Opens the Bot market from outside (全部功能).
  void openMarket() {
    if (mounted) unawaited(_marketSheet());
  }

  Future<void> _memorySheet() async {
    final target = _desktopSurface ? (botId: _host.activeRoomId == null ? _host.activeBotId : null, roomId: _host.activeRoomId) : null;
    if (target == null) {
      await showAppSheet<void>(
        context,
        isScrollControlled: true,
        builder: (sheet) => SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                SheetTitleBar('$_activeTitle · 记忆'),
                const ListTile(
                  title: Text('手机 Bot 的本机记忆'),
                  subtitle: Text('手机 Bot 的记忆保存在本机对话历史中；完整记忆由桌面 Host 管理，桌面在线后可查看与管理。'),
                ),
              ],
            ),
          ),
        ),
      );
      return;
    }
    final botId = target.botId;
    final roomId = target.roomId;
    var view = _host.cachedMemory(botId: botId, roomId: roomId);
    final fetched = await _host.loadMemory(botId: botId, roomId: roomId);
    view = fetched ?? view;
    if (!mounted) return;
    if (view == null && !_host.ready) {
      showPengbaoBrief(context, '桌面离线且暂无缓存记忆');
      return;
    }
    final canEdit = _host.ready && !_host.readOnly;
    await showAppSheet<void>(
      context,
      isScrollControlled: true,
      builder: (sheet) => StatefulBuilder(
        builder: (context, setSheetState) {
          Future<void> mutate(Future<DsBotMemoryView?> Function() action, String fail) async {
            final next = await action();
            if (!sheet.mounted || !context.mounted) return;
            if (next == null) {
              showPengbaoBrief(context, _host.actionError ?? fail);
              return;
            }
            setSheetState(() => view = next);
          }

          Future<void> add() async {
            final text = await showAppDialog<String>(
              context: context,
              builder: (dialog) => const MemoryTextDialog(
                title: '新增记忆',
                fieldKey: ValueKey('memory-add-field'),
                hint: '输入要记住的内容',
              ),
            );
            if (text == null || text.isEmpty) return;
            await mutate(() => _host.addMemory(text, botId: botId, roomId: roomId), '新增记忆未完成');
          }

          Future<void> edit(DsBotMemoryEntry entry) async {
            final text = await showAppDialog<String>(
              context: context,
              builder: (dialog) => MemoryTextDialog(
                title: '编辑记忆',
                fieldKey: const ValueKey('memory-edit-field'),
                initial: entry.text,
              ),
            );
            if (text == null || text.isEmpty || text == entry.text) return;
            await mutate(() => _host.editMemory(entry, text, botId: botId, roomId: roomId), '修改记忆未完成');
          }

          final entries = view?.entries ?? const <DsBotMemoryEntry>[];
          return SafeArea(
            top: false,
            child: SingleChildScrollView(
              padding: const EdgeInsets.only(bottom: 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  SheetTitleBar('$_activeTitle · 记忆'),
                  ListTile(
                    dense: true,
                    title: Text(_host.ready ? '桌面 Host 记忆' : '桌面离线 · 仅显示缓存记忆'),
                  ),
                  if (view?.summary case final summary? when summary.isNotEmpty)
                    ListTile(dense: true, leading: const Icon(AppIcons.summary, size: 18), title: Text(summary)),
                  if (entries.isEmpty)
                    const Padding(padding: EdgeInsets.all(20), child: Text('暂无记忆条目')),
                  for (var i = 0; i < entries.length; i++)
                    ListTile(
                      key: ValueKey('memory-entry-$i'),
                      dense: true,
                      leading: const Icon(AppIcons.skill, size: 18),
                      title: Text(entries[i].text),
                      subtitle: Text(
                        [
                          if (entries[i].topic?.isNotEmpty == true) entries[i].topic!,
                          if (entries[i].by?.isNotEmpty == true) '来自 ${entries[i].by}',
                          if (entries[i].added?.isNotEmpty == true) entries[i].added!,
                        ].join(' · '),
                      ),
                      onTap: canEdit ? () => unawaited(edit(entries[i])) : null,
                      trailing: canEdit
                          ? IconButton(
                              key: ValueKey('memory-delete-$i'),
                              tooltip: '删除记忆',
                              icon: const Icon(AppIcons.delete, size: 18),
                              onPressed: () => unawaited(
                                mutate(() => _host.forgetMemory(entries[i], botId: botId, roomId: roomId), '删除记忆未完成'),
                              ),
                            )
                          : null,
                    ),
                  if (canEdit)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                      child: OutlinedButton.icon(
                        key: const ValueKey('memory-add'),
                        onPressed: () => unawaited(add()),
                        icon: const Icon(AppIcons.add, size: 18),
                        label: const Text('新增记忆'),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _createSheet() async {
    final choice = await showAppSheet<String>(
      context,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SheetTitleBar('新建'),
            const ListTile(dense: true, title: Text('创建 Bot 或群聊')),
            ListTile(
              key: const ValueKey('create-bot'),
              leading: const Icon(AppIcons.bot),
              title: const Text('创建 Bot'),
              subtitle: const Text('设定名字与身份，选择模型和技能'),
              onTap: () => Navigator.pop(sheet, 'bot'),
            ),
            ListTile(
              key: const ValueKey('create-group'),
              leading: const Icon(AppIcons.team),
              title: const Text('创建群聊'),
              subtitle: const Text('拉入多个 Bot 与成员，共同处理任务'),
              onTap: () => Navigator.pop(sheet, 'group'),
            ),
            ListTile(
              key: const ValueKey('create-market'),
              leading: const Icon(AppIcons.allFeatures),
              title: const Text('从 Bot 市场选用'),
              subtitle: const Text('挑一个现成的团队 Bot'),
              onTap: () => Navigator.pop(sheet, 'market'),
            ),
            ListTile(
              key: const ValueKey('create-studio'),
              leading: const Icon(AppIcons.tip),
              title: const Text('描述创建 Bot'),
              subtitle: const Text('用一句话生成草稿，选择资料并试跑'),
              onTap: () => Navigator.pop(sheet, 'studio'),
            ),
            ListTile(
              key: const ValueKey('create-extract'),
              leading: const Icon(AppIcons.summary),
              title: const Text('从对话提炼 Bot'),
              subtitle: const Text('只勾选需要提炼的片段'),
              onTap: () => Navigator.pop(sheet, 'extract'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || choice == null) return;
    switch (choice) {
      case 'bot':
        await _createBotSheet();
      case 'group':
        await _createGroupSheet();
      case 'market':
        await _marketSheet();
      case 'studio':
        await showPengbaoStudio(context, cloud: _cloud, work: _work, models: _models);
      case 'extract':
        await _extractSheet();
    }
  }

  Future<void> _createBotSheet() async {
    if (!_host.ready) {
      showPengbaoBrief(context, '桌面离线，创建 Bot 需要桌面在线');
      return;
    }
    if (_host.readOnly) {
      showPengbaoBrief(context, '桌面团队当前为只读');
      return;
    }
    final result = await showAppSheet<({String name, String role, String color, String? model})>(
      context,
      isScrollControlled: true,
      builder: (sheet) => CreateBotSheet(models: _host.team?.models ?? const [], initialModel: _host.team?.defaultModel),
    );
    if (!mounted || result == null) return;
    await _run(() async {
      final bot = await _host.createBot(
        name: result.name,
        role: result.role.isEmpty ? null : result.role,
        color: result.color,
        model: result.model,
      );
      if (bot == null) throw PengbaoFailure(_host.actionError ?? '创建 Bot 未完成');
      if (!mounted) return;
      setState(() {
        _showPhone = false;
        _cachedView = null;
      });
    });
  }

  Future<void> _createGroupSheet() async {
    if (!_host.ready) {
      showPengbaoBrief(context, '桌面离线，创建群聊需要桌面在线');
      return;
    }
    if (_host.readOnly) {
      showPengbaoBrief(context, '桌面团队当前为只读');
      return;
    }
    final bots = _host.bots;
    if (bots.length < 2) {
      showPengbaoBrief(context, '桌面端至少需要两个 Bot 才能创建群聊');
      return;
    }
    final picked = <String>{};
    final result = await showAppSheet<List<String>>(
      context,
      isScrollControlled: true,
      builder: (sheet) => StatefulBuilder(
        builder: (context, setSheetState) => SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                const SheetTitleBar('创建群聊'),
                const ListTile(dense: true, title: Text('至少选择两个 Bot，第一个成员担任管理员')),
                for (final bot in bots)
                  CheckboxListTile(
                    key: ValueKey('create-group-pick-${bot.id}'),
                    value: picked.contains(bot.id),
                    title: Text(bot.name),
                    subtitle: bot.role.isEmpty ? null : Text(bot.role),
                    onChanged: (on) => setSheetState(() {
                      if (on == true) {
                        picked.add(bot.id);
                      } else {
                        picked.remove(bot.id);
                      }
                    }),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
                  child: FilledButton(
                    key: const ValueKey('create-group-confirm'),
                    onPressed: picked.length < 2
                        ? null
                        : () => Navigator.pop(sheet, [
                            for (final bot in bots)
                              if (picked.contains(bot.id)) bot.id,
                          ]),
                    child: const Text('创建群聊'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (!mounted || result == null) return;
    await _run(() async {
      final room = await _host.createRoom(members: result, admin: result.first);
      if (room == null) throw PengbaoFailure(_host.actionError ?? '创建群聊未完成');
      if (!mounted) return;
      setState(() {
        _showPhone = false;
        _cachedView = null;
      });
    });
  }

  Future<void> _approvalsSheet() async {
    await showPengbaoWorkCenter(context, _work, onOpenConversation: _openApprovalConversation);
  }

  Future<void> _knowledgeSheet() async {
    await showPengbaoKnowledgeSheet(
      context,
      cloud: _cloud,
      host: _host,
      onAddReference: (ref) {
        if (!mounted) return;
        setState(() => _draftRefs[_conversationKey] = [..._refs.where((item) => item.key != ref.key), ref]);
        showPengbaoBrief(context, '已添加资料引用：${ref.name}');
      },
      onOpenMemory: () {
        if (mounted) unawaited(_memorySheet());
      },
    );
  }

  Future<void> _extractSheet() async {
    final messages = <({String? id, String? messageId, String role, String text, DateTime? time})>[];
    if (_desktopSurface) {
      for (final item in _host.items) {
        if (item.text.trim().isEmpty) continue;
        if (item.kind == DsBotItemKind.user ||
            item.kind == DsBotItemKind.bot ||
            item.kind == DsBotItemKind.answer ||
            item.kind == DsBotItemKind.unknown) {
          messages.add((
            id: item.id,
            messageId: item.id,
            role: item.kind == DsBotItemKind.user ? 'user' : 'assistant',
            text: item.text,
            time: item.time,
          ));
        }
      }
    } else {
      for (final message in _messages()) {
        final content = message['content'];
        final text = content is String ? content : '';
        if (text.trim().isEmpty) continue;
        messages.add((id: null, messageId: null, role: message['role'] == 'user' ? 'user' : 'assistant', text: text, time: null));
      }
    }
    if (!mounted) return;
    final selected = await showConversationPicker(context, messages, title: '从对话提炼工作方法');
    if (!mounted || selected == null || selected.isEmpty) return;
    try {
      final session = _desktopSurface ? _host.activeConversation : _conversationKey;
      final extracted = localExtractDraft(selected, sessionId: session);
      await showPengbaoStudio(
        context,
        cloud: _cloud,
        work: _work,
        seed: StudioSeed(source: 'conversation', excerpts: selected, extracted: extracted, sessionId: session),
        models: _models,
      );
    } on Object catch (error) {
      if (mounted) showPengbaoBrief(context, error is WorkFailure ? error.message : '$error');
    }
  }

  Future<void> _answerQuestion(DsBotQuestion question, List<String> selected) async {
    final ok = await _host.answerQuestion(question, selected: selected);
    if (!ok && mounted) showPengbaoBrief(context, _host.actionError ?? '回答未发送');
  }

  Future<void> _dismissQuestion() async {
    final ok = await _host.dismissQuestion();
    if (!ok && mounted) showPengbaoBrief(context, _host.actionError ?? '操作未完成');
  }

  Future<void> _modelsSheet() async {
    if (_desktopSurface) return;
    final picked = await showPengbaoModelSheet(context, _models, _model);
    if (mounted && picked != null) setState(() => _model = picked);
  }

  void _openDrawer() {
    FocusManager.instance.primaryFocus?.unfocus();
    _drawer.open();
  }

  void _closeDrawer() {
    FocusManager.instance.primaryFocus?.unfocus();
    _drawer.close();
  }

  void _openTasks() {
    FocusManager.instance.primaryFocus?.unfocus();
    _tasks.open();
  }

  void _closeTasks() => _tasks.close();

  bool closeOverlays() {
    if (_tasks.isOpen || _tasks.dragging) {
      _tasks.close();
      return true;
    }
    if (_drawer.isOpen || _drawer.dragging) {
      _drawer.close();
      return true;
    }
    return false;
  }

  String _desktopSubtitle(DsBot bot) {
    final parts = <String>[
      if (_host.team?.isMain(bot.id) ?? false) '主理',
      if (bot.role.isNotEmpty) bot.role else if (!(_host.team?.isMain(bot.id) ?? false)) 'Bot',
      if (bot.modelRef != null && bot.modelRef!.isNotEmpty) shortModelName(bot.modelRef!),
    ];
    return parts.join(' · ');
  }

  Widget _drawerContent() {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final ws = _workspace;
    final query = _botSearch.text.trim().toLowerCase();
    bool matches(String? text) => query.isEmpty || (text ?? '').toLowerCase().contains(query);
    final choices = (ws?.choices ?? const <BotChoice>[])
        .where((item) => matches(item.title) || matches(item.version))
        .toList();
    final history = (ws?.history ?? const <CloudTitle>[]).where((row) => matches(row.title)).toList();
    final bots = _sortedBots.where((bot) => matches(bot.name) || matches(bot.role)).toList();
    final rooms = _host.rooms.where((room) => matches(room.name)).toList();
    final desktop = _host.ready;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 12, 6),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Bots',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.headlineMedium?.copyWith(
                    fontSize: 24,
                    height: 1.28,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              PengbaoPrimaryKey(
                buttonKey: const ValueKey('bots-new-thread'),
                tooltip: '新对话',
                icon: AppIcons.add,
                onPressed: _busy || _desktopSurface
                    ? null
                    : () {
                        _closeDrawer();
                        unawaited(_newBotThread());
                      },
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          child: SizedBox(
            height: 44,
            child: TextField(
              key: const ValueKey('bots-search'),
              controller: _botSearch,
              decoration: InputDecoration(
                hintText: '搜索 Bots',
                prefixIcon: const Icon(AppIcons.search, size: 18),
                prefixIconConstraints: const BoxConstraints(minWidth: 38, minHeight: 44),
                isDense: true,
                filled: true,
                fillColor: theme.colorScheme.surfaceContainerLowest.withValues(alpha: 0.55),
                contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                constraints: const BoxConstraints(minHeight: 44, maxHeight: 44),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(999),
                  borderSide: BorderSide(
                    color: theme.colorScheme.outlineVariant.withValues(alpha: 0.7),
                    width: 0.75,
                  ),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(999),
                  borderSide: BorderSide(
                    color: theme.colorScheme.outlineVariant.withValues(alpha: 0.7),
                    width: 0.75,
                  ),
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
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
                child: Text('Bot 与群聊会话', style: AppType.eyebrow(color: colors.textTertiary)),
              ),
              if (desktop) ...[
                if (bots.isEmpty)
                  const Padding(padding: EdgeInsets.all(12), child: Text('桌面 Host 暂无 Bot')),
                for (final bot in bots)
                  PengbaoSideRow(
                    key: ValueKey('desk-bot-row-${bot.id}'),
                    icon: AppIcons.bot,
                    title: _host.team?.isMain(bot.id) ?? false ? '${bot.name} · 主理' : bot.name,
                    subtitle: _desktopSubtitle(bot),
                    selected: _desktop && _host.activeRoomId == null && _host.activeBotId == bot.id,
                    trailing: _desktop && _host.activeRoomId == null && _host.activeBotId == bot.id
                        ? Icon(AppIcons.selected, size: 17, color: theme.colorScheme.primary)
                        : null,
                    onTap: () => unawaited(_pickDesktopBot(bot.id)),
                  ),
                for (final room in rooms)
                  PengbaoSideRow(
                    key: ValueKey('desk-room-row-${room.id}'),
                    icon: AppIcons.team,
                    title: room.name.isEmpty ? '群聊' : room.name,
                    subtitle: '群聊 · ${room.members.length} 个 Bot',
                    selected: _desktop && _host.activeRoomId == room.id,
                    trailing: _desktop && _host.activeRoomId == room.id
                        ? Icon(AppIcons.selected, size: 17, color: theme.colorScheme.primary)
                        : null,
                    onTap: () => unawaited(_pickDesktopRoom(room.id)),
                  ),
                if (_showPhone) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 14, 12, 4),
                    child: Text('手机 Bot', style: AppType.eyebrow(color: colors.textTertiary)),
                  ),
                  for (final item in choices)
                    PengbaoSideRow(
                      key: ValueKey('bot-row-${item.id}'),
                      icon: AppIcons.bot,
                      title: item.title,
                      subtitle: item.version,
                      selected: _showPhone && ws?.active == item.id,
                      onTap: () => unawaited(_pickBot(item.id)),
                    ),
                ],
              ] else ...[
                for (final item in choices)
                  PengbaoSideRow(
                    key: ValueKey('bot-row-${item.id}'),
                    icon: AppIcons.bot,
                    title: item.title,
                    subtitle: item.version,
                    selected: !_cachedDesktop && ws?.active == item.id,
                    trailing: !_cachedDesktop && ws?.active == item.id
                        ? Icon(AppIcons.selected, size: 17, color: theme.colorScheme.primary)
                        : null,
                    onTap: () => unawaited(_pickBot(item.id)),
                  ),
                if (history.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 14, 12, 4),
                    child: Text('Bot 历史', style: AppType.eyebrow(color: colors.textTertiary)),
                  ),
                  for (final row in history)
                    PengbaoSideRow(
                      key: ValueKey('bot-thread-${row.id}'),
                      icon: AppIcons.history,
                      title: row.title,
                      selected: !_cachedDesktop && ws?.current == row.id,
                      onTap: () => unawaited(_openThread(row.id)),
                    ),
                ],
                if (_host.hasCachedData) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 14, 12, 4),
                    child: Text('桌面缓存 · 只读', style: AppType.eyebrow(color: colors.textTertiary)),
                  ),
                  for (final bot in bots)
                    PengbaoSideRow(
                      key: ValueKey('desk-bot-row-${bot.id}'),
                      icon: AppIcons.bot,
                      title: bot.name,
                      subtitle: '桌面 Bot · 离线缓存',
                      muted: true,
                      selected: _cachedDesktop && _host.activeRoomId == null && _host.activeBotId == bot.id,
                      trailing: _cachedDesktop && _host.activeRoomId == null && _host.activeBotId == bot.id
                          ? Icon(AppIcons.selected, size: 17, color: colors.textTertiary)
                          : null,
                      onTap: () => unawaited(_pickDesktopBot(bot.id)),
                    ),
                  if (rooms.isEmpty)
                    PengbaoSideRow(
                      key: const ValueKey('desk-room-empty'),
                      icon: AppIcons.team,
                      title: '群聊',
                      subtitle: '桌面离线，暂无缓存群聊',
                      muted: true,
                      onTap: () => showPengbaoBrief(context, '桌面离线，群聊需桌面在线后查看'),
                    )
                  else
                    for (final room in rooms)
                      PengbaoSideRow(
                        key: ValueKey('desk-room-row-${room.id}'),
                        icon: AppIcons.team,
                        title: room.name.isEmpty ? '群聊' : room.name,
                        subtitle: '群聊 · 桌面离线可看缓存',
                        muted: true,
                        selected: _cachedDesktop && _host.activeRoomId == room.id,
                        onTap: () => unawaited(_pickDesktopRoom(room.id)),
                      ),
                ] else
                  PengbaoSideRow(
                    key: const ValueKey('desk-room-empty'),
                    icon: AppIcons.team,
                    title: '群聊',
                    subtitle: '桌面离线，暂无缓存群聊',
                    muted: true,
                    onTap: () => showPengbaoBrief(context, '桌面离线，群聊需桌面在线后查看'),
                  ),
              ],
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 14, 12, 4),
                child: Text('更多', style: AppType.eyebrow(color: colors.textTertiary)),
              ),
              PengbaoSideRow(
                key: const ValueKey('bots-memory'),
                icon: AppIcons.skill,
                title: '记忆',
                subtitle: _desktopSurface ? '当前 Bot 的长期记忆与偏好' : '手机 Bot 本机保存的记忆',
                onTap: () {
                  _closeDrawer();
                  unawaited(_memorySheet());
                },
              ),
              PengbaoSideRow(
                key: const ValueKey('bots-knowledge'),
                icon: AppIcons.lock,
                title: '资料与记忆',
                subtitle: '个人、Bot、项目与团队范围',
                onTap: () {
                  _closeDrawer();
                  unawaited(_knowledgeSheet());
                },
              ),
              PengbaoSideRow(
                key: const ValueKey('bots-extract'),
                icon: AppIcons.summary,
                title: '从对话提炼 Bot',
                subtitle: '勾选片段提炼规则，不复制原对话',
                onTap: () {
                  _closeDrawer();
                  unawaited(_extractSheet());
                },
              ),
              PengbaoSideRow(
                key: const ValueKey('bots-market'),
                icon: AppIcons.allFeatures,
                title: 'Bot 市场',
                subtitle: '浏览并选用更多团队 Bot',
                onTap: () {
                  _closeDrawer();
                  unawaited(_marketSheet());
                },
              ),
            ],
          ),
        ),
        PengbaoDrawerFooter(
          icon: AppIcons.bot,
          title: _activeTitle,
          subtitle: _statusLine,
          online: _desktop || _desktopOnline,
          onAllFeatures: widget.onOpenAllFeatures,
          onSettings: widget.onOpenSettings,
        ),
      ],
    );
  }

  Widget _tasksPanel() => PengbaoWorkTasksPanel(
    work: _work,
    activeTitle: _activeTitle,
    onClose: _closeTasks,
    onOpenConversation: _openApprovalConversation,
  );

  Widget _dispatchBar(BuildContext context) {
    final target = _currentTarget();
    if (target == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final cached = target.source == WorkSource.computer && !_host.ready;
    final progress = _work.currentProgress(phoneGenerating: _phoneGenerating);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: const ValueKey('bots-dispatch-bar'),
          borderRadius: BorderRadius.circular(12),
          onTap: _busy ? null : () => unawaited(_dispatchSheet()),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: theme.colorScheme.onSurface.withValues(alpha: 0.04),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                Icon(AppIcons.botRole, size: 14, color: colors.textTertiary),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    '分派给 ${target.name}',
                    key: const ValueKey('bots-dispatch-target'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium,
                  ),
                ),
                const SizedBox(width: 6),
                WorkSourceChip(source: target.source, cached: cached),
                if (progress != null) ...[
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      progress,
                      key: const ValueKey('bots-dispatch-progress'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.primary),
                    ),
                  ),
                ],
                const SizedBox(width: 4),
                Icon(AppIcons.dropdown, size: 14, color: colors.textTertiary),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<CloudJson> _messages() {
    final ws = _workspace;
    if (ws == null) return const [];
    return [
      ...ws.messages,
      if (_running != null) {'role': 'user', 'content': _running},
      if (_answer.isNotEmpty) {'role': 'assistant', 'content': _answer},
    ];
  }

  Widget _botAvatar(BuildContext context, {double radius = 18}) {
    final bot = _activeBot;
    final room = _activeRoom;
    final theme = Theme.of(context);
    if (room != null) {
      return CircleAvatar(
        radius: radius,
        backgroundColor: theme.colorScheme.primaryContainer,
        child: Icon(AppIcons.team, size: radius + 1, color: theme.colorScheme.onPrimaryContainer),
      );
    }
    final image = _host.avatarFor(botId: bot?.id);
    if (image != null) {
      final bytes = image.startsWith('data:') && image.contains(',') ? base64Decode(image.split(',').last) : null;
      if (bytes != null) {
        return ClipOval(
          child: Image.memory(
            bytes,
            width: radius * 2,
            height: radius * 2,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => _monogramAvatar(context, bot, radius),
          ),
        );
      }
    }
    if (bot != null) return _monogramAvatar(context, bot, radius);
    return CircleAvatar(
      radius: radius,
      backgroundColor: theme.colorScheme.primaryContainer,
      child: const Padding(padding: EdgeInsets.all(5), child: BrandMark(size: 22)),
    );
  }

  Widget _monogramAvatar(BuildContext context, DsBot? bot, double radius) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final color = bot == null
        ? Theme.of(context).colorScheme.primary
        : Color(dsBotInkArgb(bot.ink, dark: dark));
    final letter = bot == null || bot.name.isEmpty ? 'B' : String.fromCharCode(bot.name.runes.first);
    return CircleAvatar(
      radius: radius,
      backgroundColor: color.withValues(alpha: 0.18),
      child: Text(
        letter,
        style: Theme.of(context).textTheme.titleSmall?.copyWith(color: color, fontWeight: FontWeight.w700),
      ),
    );
  }

  Widget _questionCard(BuildContext context, DsBotQuestion question) {
    final theme = Theme.of(context);
    return Card(
      key: const ValueKey('bots-question-card'),
      margin: const EdgeInsets.fromLTRB(0, 0, 0, 6),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(AppIcons.question, size: 17),
                const SizedBox(width: 6),
                Expanded(child: Text(question.question, style: theme.textTheme.titleSmall)),
              ],
            ),
            if (question.detail?.isNotEmpty == true) ...[
              const SizedBox(height: 4),
              Text(question.detail!, style: theme.textTheme.bodySmall),
            ],
            if (question.options.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (var i = 0; i < question.options.length; i++)
                    ActionChip(
                      key: ValueKey('question-option-$i'),
                      label: Text(question.options[i].label),
                      onPressed: () => unawaited(_answerQuestion(question, [question.options[i].label])),
                    ),
                ],
              ),
            ],
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton(
                key: const ValueKey('question-dismiss'),
                onPressed: () => unawaited(_dismissQuestion()),
                child: const Text('忽略'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _header(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final scheme = theme.colorScheme;
    final approvals = _work.pendingApprovals;
    final selectedModel = _models.where((m) => m.id == _model).firstOrNull;
    final modelLabel = selectedModel == null
        ? null
        : shortModelName(selectedModel.name.isEmpty ? selectedModel.id : selectedModel.name);
    final desktopModel = _desktop && _activeBot != null
        ? _host.team?.models.where((m) => m.ref == _activeBot!.modelRef).firstOrNull
        : null;
    final desktopModelLabel = desktopModel == null
        ? null
        : shortModelName(desktopModel.name.isEmpty ? desktopModel.ref : desktopModel.name);
    final chipLabel = _desktopSurface ? desktopModelLabel : modelLabel;
    final Widget? chip = chipLabel == null
        ? null
        : ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 132),
            child: ModelChip.custom(
              label: chipLabel,
              grouped: true,
              onTap: _desktopSurface
                  ? () => showPengbaoBrief(context, '模型由桌面 Host 决定')
                  : _modelsSheet,
            ),
          );
    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            BackdropGroup(
              child: SizedBox(
                height: 44,
                child: Row(
                  children: [
                    SizedBox.square(
                      key: const ValueKey('chat-menu'),
                      dimension: 44,
                      child: GlassSurface(
                        tier: GlassTier.chrome,
                        circle: true,
                        grouped: true,
                        onTap: _openDrawer,
                        child: Tooltip(
                          message: '打开 Bots 列表',
                          child: Center(child: Icon(AppIcons.menu, size: 22, color: scheme.onSurface)),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: GlassSurface(
                        tier: GlassTier.chrome,
                        stadium: true,
                        grouped: true,
                        onTap: _desktopSurface ? null : () => unawaited(_chooseBot()),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 44),
                          child: Padding(
                            padding: const EdgeInsets.only(left: 8, right: 14),
                            child: Row(
                              children: [
                                _botAvatar(context, radius: 16),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Flexible(
                                            child: Text(
                                              _activeTitle,
                                              key: const ValueKey('bots-title'),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: theme.textTheme.titleSmall?.copyWith(
                                                fontSize: 15,
                                                height: 1.3,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                          if (!_desktopSurface) ...[
                                            const SizedBox(width: 4),
                                            Icon(AppIcons.dropdown, size: 15, color: colors.textTertiary),
                                          ] else if (_activeIsMain) ...[
                                            const SizedBox(width: 4),
                                            Icon(AppIcons.favoriteActive, size: 14, color: scheme.primary),
                                          ],
                                        ],
                                      ),
                                      Text(
                                        _statusLine,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.labelSmall?.copyWith(
                                          fontSize: 11,
                                          height: 1.25,
                                          color: colors.textTertiary,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (chip != null) ...[const SizedBox(width: 8), chip],
                    const SizedBox(width: 8),
                    SizedBox.square(
                      key: const ValueKey('bots-create'),
                      dimension: 44,
                      child: GlassSurface(
                        tier: GlassTier.chrome,
                        circle: true,
                        grouped: true,
                        onTap: _busy ? null : () => unawaited(_createSheet()),
                        child: Tooltip(
                          message: '新建',
                          child: Center(child: Icon(AppIcons.add, size: 22, color: scheme.onSurface)),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (approvals.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 52),
                    child: GlassSurface(
                      key: const ValueKey('bots-approval-chip'),
                      tier: GlassTier.pill,
                      borderRadius: BorderRadius.circular(999),
                      onTap: () => unawaited(_approvalsSheet()),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(AppIcons.permissions, size: 16, color: scheme.primary),
                            const SizedBox(width: 6),
                            Text(
                              '审批 ${approvals.length}',
                              style: theme.textTheme.labelMedium?.copyWith(color: scheme.onSurface),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Map<String, dynamic> _desktopMessage(DsBotItem item, String role) => {
    'role': role,
    'content': item.text,
    if (item.fileNames.isNotEmpty)
      'files': [
        for (final name in item.fileNames) {'type': 'remote_file', 'name': name},
      ],
  };

  Widget _desktopItems(BuildContext context) {
    final children = <Widget>[];
    if (_host.loadingOlder) {
      children.add(const Padding(padding: EdgeInsets.symmetric(vertical: 8), child: Center(child: CircularProgressIndicator(strokeWidth: 2))));
    }
    if (_desktop && _host.hasOlder && !_host.loadingOlder) {
      children.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Center(
            child: TextButton(
              key: const ValueKey('bots-load-older'),
              onPressed: () => unawaited(_host.loadOlder()),
              child: const Text('加载更早消息'),
            ),
          ),
        ),
      );
    }
    final items = _host.items;
    for (final item in items) {
      switch (item.kind) {
        case DsBotItemKind.user:
          children.add(pengbaoMessageBubble(context, _desktopMessage(item, 'user')));
        case DsBotItemKind.view:
          children.add(BotHistoryView(item: item));
        case DsBotItemKind.bot:
        case DsBotItemKind.answer:
          final showName = _activeRoom != null && (item.name?.isNotEmpty ?? false);
          if (showName) {
            children.add(
              Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: Text(
                  item.name!,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(color: DshColors.of(context).textTertiary),
                ),
              ),
            );
          }
          children.add(pengbaoMessageBubble(context, _desktopMessage(item, 'assistant')));
        case DsBotItemKind.event:
          final label = item.text.isNotEmpty ? item.text : (item.event ?? '');
          if (label.isNotEmpty) {
            children.add(
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Center(
                  child: Text(
                    label,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(color: DshColors.of(context).textTertiary),
                  ),
                ),
              ),
            );
          }
        case DsBotItemKind.divider:
          children.add(const Divider(height: 20));
        case DsBotItemKind.unknown:
          if (item.text.isNotEmpty) {
            children.add(pengbaoMessageBubble(context, _desktopMessage(item, 'assistant')));
          }
      }
    }
    if (_desktop) {
      children.add(
        PengbaoLiveValueListenableBuilder<String>(
          valueListenable: _host.streamingTextListenable,
          builder: (context, text) => text.isEmpty
              ? const SizedBox.shrink()
              : pengbaoMessageBubble(context, {'role': 'assistant', 'content': text}, streaming: true),
        ),
      );
    }
    return ListView(
      controller: _scroll,
      padding: const EdgeInsets.all(16),
      children: children,
    );
  }

  Widget _emptyState(BuildContext context, bool settingsSuggestions) {
    final desktop = _desktopSurface;
    final subtitle = desktop
        ? '${_activeIsMain ? '主理 Bot · ' : ''}桌面在线 · 桌面 ds-bot Host'
        : '主理 Bot · 手机 Bot · 云端模型 + 文本技能';
    return Align(
      alignment: const Alignment(0, -0.25),
      child: SingleChildScrollView(
        child: ChatEmptyState(
          connected: desktop ? _host.ready : _ready,
          hero: const BrandMark(size: 60),
          title: _activeTitle,
          subtitle: subtitle,
          onSuggestion: (suggestion) => _prompt.text = suggestion.prompt,
          suggestions: !settingsSuggestions
              ? const []
              : const [
                  ChatSuggestion(AppIcons.tip, '整理思路', '帮我梳理下面的想法，提炼关键问题和下一步行动。'),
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
          options: Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              QuietChip(
                label: 'Bot 市场',
                icon: AppIcons.allFeatures,
                onTap: _busy ? null : () => unawaited(_marketSheet()),
              ),
              QuietChip(
                label: '历史对话',
                icon: AppIcons.history,
                onTap: _openDrawer,
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider.select((s) => (s.chatSuggestions, s.hardwareEnterSends)));
    final placeholder = _desktopSurface
        ? (_activeRoom != null ? '在「$_activeTitle」里说点什么…' : '给$_activeTitle发消息')
        : (_activeTitle == '鹏宝' ? '给鹏宝发消息' : '给 $_activeTitle 发消息');
    final generating = _generating;
    final desktopReady = _desktop && _host.ready && !_host.readOnly;
    final canSendDesktop = desktopReady && !_host.sending;
    final canSendPhone = _ready && _editable && _model != null && !_desktopSurface;
    final question = _desktop ? _host.activeQuestion : null;
    final errorText = _desktopSurface ? (_host.actionError ?? _error) : _error;
    final swipe = pengbaoContentSwipeEnabled(context);

    Widget page = KeyboardInsetScope(
          child: Scaffold(
            backgroundColor: Colors.transparent,
            resizeToAvoidBottomInset: true,
            body: Column(
              children: [
                _header(context),
                Expanded(
                  child: Builder(
                    builder: (context) {
                      final content = PengbaoLiveValueListenableBuilder<int>(
                        valueListenable: _streamTick,
                        builder: (context, _) {
                          if (_desktopSurface) {
                            final empty = _host.items.isEmpty && !_host.streaming;
                            if (empty) {
                              if (_desktop && _host.loadingChat) {
                                return Center(
                                  child: Text(
                                    '正在加载会话…',
                                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                                      color: DshColors.of(context).textTertiary,
                                    ),
                                  ),
                                );
                              }
                              return _emptyState(context, settings.$1);
                            }
                            return NotificationListener<ScrollNotification>(
                              onNotification: (event) {
                                _edges.reportTop(event.metrics);
                                _edges.reportBottom(event.metrics);
                                if (event.metrics.pixels <= event.metrics.minScrollExtent + 80) {
                                  if (_desktop && _host.hasOlder && !_host.loadingOlder && !_host.loadingChat) {
                                    unawaited(_host.loadOlder());
                                  }
                                }
                                return false;
                              },
                              child: KeyboardBottomFollower(controller: _scroll, child: _desktopItems(context)),
                            );
                          }
                          final messages = _messages();
                          if (messages.isEmpty) return _emptyState(context, settings.$1);
                          return NotificationListener<ScrollNotification>(
                            onNotification: (event) {
                              _edges.reportTop(event.metrics);
                              _edges.reportBottom(event.metrics);
                              return false;
                            },
                            child: KeyboardBottomFollower(
                              controller: _scroll,
                              child: ListView.builder(
                                controller: _scroll,
                                padding: const EdgeInsets.all(16),
                                itemCount: messages.length,
                                itemBuilder: (context, index) {
                                  final message = messages[index];
                                  final streaming = generating && index == messages.length - 1 && message['role'] != 'user';
                                  if (streaming) {
                                    return PengbaoLiveValueListenableBuilder<int>(
                                      valueListenable: _tailTick,
                                      builder: (context, _) => pengbaoMessageBubble(
                                        context,
                                        {'role': 'assistant', 'content': _answer},
                                        streaming: true,
                                      ),
                                    );
                                  }
                                  return pengbaoMessageBubble(context, message, streaming: streaming);
                                },
                              ),
                            ),
                          );
                        },
                      );
                      return content;
                    },
                  ),
                ),
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_ready) PengbaoUpdateBanner(updater: _session.updater),
                        _dispatchBar(context),
                        if (generating) PengbaoGeneratingHint(remote: _desktop),
                        if (_cachedDesktop) ...[
                          ReadOnlyBar(
                            text: _host.activeRoomId != null
                                ? '桌面离线，群聊暂不可发送 · 仅可查看缓存消息'
                                : '桌面离线，仅可查看缓存的 Bot 消息',
                          ),
                        ] else if (_desktop) ...[
                          if (_host.readOnly)
                            ReadOnlyBar(text: '桌面团队当前只读：${_host.readOnlyReason ?? '请先在桌面端结束占用'}')
                          else ...[
                            if (question != null) _questionCard(context, question),
                            if (errorText != null)
                              Text(
                                errorText,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: Theme.of(context).colorScheme.error),
                              ),
                            ComposerSlot(
                              builder: (context, keyboardInset, maxLines) => Composer(
                                key: ObjectKey(_prompt),
                                controller: _prompt,
                                connected: canSendDesktop || generating,
                                running: generating,
                                busy: _host.sending && !generating,
                                sessionReady: true,
                                hardwareEnterSends: settings.$2,
                                keyboardInset: keyboardInset,
                                maxLines: maxLines,
                                placeholder: placeholder,
                                runningHint: generating ? '电脑正在生成…' : null,
                                onSend: _sendDesktop,
                                onStop: _stop,
                                leading: IconButton(
                                  tooltip: '桌面 Bot 当前仅支持文本消息',
                                  onPressed: () => showPengbaoBrief(context, '桌面 Bot 当前仅支持文本消息'),
                                  icon: const Icon(AppIcons.add),
                                ),
                                voice: _botVoice,
                                accessory: generating && _prompt.text.isNotEmpty
                                    ? IconButton(
                                        key: const ValueKey('bots-stop'),
                                        onPressed: _stop,
                                        tooltip: '停止生成',
                                        icon: const Icon(AppIcons.stop),
                                      )
                                    : null,
                              ),
                            ),
                          ],
                        ] else ...[
                          if (_ready && !(_showPhone && _host.ready))
                            Padding(
                              padding: const EdgeInsets.fromLTRB(4, 4, 4, 6),
                              child: Text(
                                widget.computer.ready && _host.phase == PengbaoBotHostPhase.unavailable
                                    ? (_host.problem ?? '桌面端未安装或未启用 DS Bot，已使用手机 Bot')
                                    : widget.computer.ready && _host.phase == PengbaoBotHostPhase.connecting
                                    ? '正在连接桌面 Host'
                                    : _host.ready
                                    ? '桌面端在线，当前使用手机 Bot'
                                    : '桌面端离线，已切换到手机 Bot',
                                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                  color: DshColors.of(context).textTertiary,
                                ),
                              ),
                            ),
                          if (_action != null) Text(_action!),
                          if (_refs.isNotEmpty) LibraryChips(_refs,remove:_editable?(r)=>setState(()=>_refs.remove(r)):null),
                          if (errorText != null)
                            Text(
                              errorText,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: Theme.of(context).colorScheme.error),
                            ),
                          if (!_ready && !_busy && _error != null)
                            TextButton(onPressed: () => _run(_connectBots), child: const Text('重试连接')),
                          ComposerSlot(
                            builder: (context, keyboardInset, maxLines) => Composer(
                              key: ObjectKey(_prompt),
                              controller: _prompt,
                              connected: canSendPhone || generating,
                              running: generating,
                              busy: _busy && !generating,
                              sessionReady: true,
                              hardwareEnterSends: settings.$2,
                              keyboardInset: keyboardInset,
                              maxLines: maxLines,
                              placeholder: placeholder,
                              runningHint: generating ? '正在生成…' : null,
                              onSend: _sendBot,
                              hasAttachments:_refs.isNotEmpty,
                              onStop: _stop,
                              leading: IconButton(
                                tooltip: '手机 Bot 当前仅支持文本消息',
                                onPressed: _editable ? _openBotAddMenu : null,
                                icon: const Icon(AppIcons.add),
                              ),
                              voice: _botVoice,
                              accessory: generating && _prompt.text.isNotEmpty
                                  ? IconButton(
                                      key: const ValueKey('bots-stop'),
                                      onPressed: _stop,
                                      tooltip: '停止生成',
                                      icon: const Icon(AppIcons.stop),
                                    )
                                  : null,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
    if (swipe) {
      page = PengbaoContentSwipe(
        left: _drawer,
        right: _tasks,
        enabled: !_drawer.isOpen && !_tasks.isOpen,
        child: page,
      );
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        page,
        if (!_drawer.visible && !_tasks.visible) ...[
          PengbaoEdgeSwipe(onOpen: _openDrawer),
          PengbaoEdgeSwipe(right: true, onOpen: _openTasks),
        ],
        PengbaoDrawer(
          controller: _drawer,
          onClose: _closeDrawer,
          drawerKey: const ValueKey('bots-drawer'),
          builder: (context) => _drawerContent(),
        ),
        PengbaoDrawer(
          controller: _tasks,
          onClose: _closeTasks,
          drawerKey: const ValueKey('bots-tasks-panel'),
          builder: (context) => _tasksPanel(),
        ),
      ],
    );
  }
}
