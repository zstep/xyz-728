// Bots tab of the lightweight shell: the main 鹏宝 Bot conversation by
// default, with a merged Bot/group drawer (memory, market), a local creation
// sheet, a right-side task panel and an approval capsule. Conversations use the
// phone Bot (cloud model + text skills + local history); the desktop Host
// protocol arrives in the next stage.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../pengbao/pengbao_chat_cache.dart';
import '../../pengbao/pengbao_relay.dart' show DesktopDevice;
import '../../pengbao/pengbao_service.dart';
import '../../state/settings_state.dart';
import '../chat/chat_chrome.dart';
import '../chat/composer.dart';
import '../chat/empty_actions.dart' show QuietChip, SuggestionTint;
import '../chat/empty_state.dart' show ChatEmptyState, ChatSuggestion;
import '../chat/model_sheet.dart' show ComposerFootPill, shortModelName;
import '../chat/voice/chat_voice.dart';
import '../chat/voice/voice_controller.dart';
import '../chat/widgets/read_only_bar.dart';
import '../common/app_sheet.dart';
import '../common/keyboard_inset.dart';
import '../common/sheet_title_bar.dart';
import '../pengbao/pengbao_session.dart';
import '../pengbao/pengbao_update_sheet.dart';
import '../shell/brand_mark.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'pengbao_widgets.dart';

class PengbaoBotsTab extends ConsumerStatefulWidget {
  const PengbaoBotsTab({
    super.key,
    required this.devices,
    required this.approvals,
    required this.onOpenAllFeatures,
    required this.onOpenSettings,
    required this.onSwitchToSessions,
    required this.onSwitchToDiscover,
  });

  final ValueNotifier<List<DesktopDevice>> devices;
  final PengbaoApprovals approvals;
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
  BotWorkspace? _workspace;
  late final VoiceInputController _botVoice;
  final _prompt = TextEditingController();
  final _scroll = ScrollController();
  final _edges = ChatScrollEdges();
  final _streamTick = ValueNotifier<int>(0);
  final _localBots = <({String id, String name})>[];
  final _groups = <({String id, String name})>[];
  List<PengbaoModel> _models = const [];
  String? _model;
  String? _running;
  String _answer = '';
  String? _action;
  String? _error;
  bool _ready = false;
  bool _busy = false;
  bool _drawerOpen = false;
  bool _tasksOpen = false;
  String? _activeLocalBot;
  String? _activeGroup;
  Completer<void>? _cancel;
  Timer? _draftTimer;
  Timer? _scrollTimer;
  bool _restoringDraft = false;
  bool _restoringScroll = false;

  PengbaoService get _service => _session.service;
  PengbaoCloud get _cloud => _session.cloud;
  PengbaoChatCache? get _cache => PengbaoChatCache.instance;
  String get _account => _cloud.account;
  bool get _isGroup => _activeGroup != null;
  bool get _isLocalBot => _activeLocalBot != null;
  bool get _isWorkspaceBot => !_isGroup && !_isLocalBot && _workspace != null;
  bool get _desktopOnline => widget.devices.value.any((d) => d.online);
  bool get _editable => !_busy && (_isWorkspaceBot && _cancel == null || _isGroup || _isLocalBot);
  String get _conversationKey {
    if (_activeGroup case final id?) return 'group:$id';
    if (_activeLocalBot case final id?) return 'localbot:$id';
    final ws = _workspace;
    return 'bot:${ws?.active ?? 'pengbao'}:${ws?.current ?? 'new'}';
  }

  String get _activeTitle {
    if (_activeGroup case final id?) {
      return _groups.where((g) => g.id == id).firstOrNull?.name ?? '群聊';
    }
    if (_activeLocalBot case final id?) {
      return _localBots.where((b) => b.id == id).firstOrNull?.name ?? '新 Bot';
    }
    final ws = _workspace;
    if (ws == null) return '鹏宝';
    return ws.choices.where((c) => c.id == ws.active).firstOrNull?.title ?? '鹏宝';
  }

  @override
  void initState() {
    super.initState();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_inited) return;
    final session = PengbaoSession.of(context);
    if (session == null) return;
    _inited = true;
    _session = session;
    _botVoice = chatVoiceInput(ref, _prompt, () => mounted);
    _prompt.addListener(_draftChanged);
    _scroll.addListener(_scrollChanged);
    widget.devices.addListener(_devicesChanged);
    widget.approvals.addListener(_approvalsChanged);
    unawaited(_connectBots());
  }

  @override
  void dispose() {
    _draftTimer?.cancel();
    _scrollTimer?.cancel();
    _botVoice.dispose();
    _prompt.dispose();
    _scroll.dispose();
    _edges.dispose();
    _streamTick.dispose();
    widget.devices.removeListener(_devicesChanged);
    widget.approvals.removeListener(_approvalsChanged);
    if (_cancel case final c? when !c.isCompleted) c.complete();
    super.dispose();
  }

  void _devicesChanged() => _rebuild();
  void _approvalsChanged() => _rebuild();

  void _rebuild() {
    if (mounted) setState(() {});
  }

  void _draftChanged() {
    if (_restoringDraft) return;
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 300), _saveDraftNow);
  }

  void _saveDraftNow() {
    _cache?.saveDraft(_account, _conversationKey, _prompt.text);
  }

  void _restoreDraftForCurrent() {
    if (_isGroup || _isLocalBot) return;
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
      if (!mounted || !_scroll.hasClients) return;
      final offset = _cache?.scrollOffset(_account, _conversationKey);
      if (offset != null) {
        _restoringScroll = true;
        _scroll.jumpTo(offset.clamp(0.0, _scroll.position.maxScrollExtent));
        _restoringScroll = false;
      } else {
        _bottom();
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

  void _bottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  Future<void> _sendBot() => _run(() async {
    final ws = _workspace;
    if (ws == null || _model == null) return;
    final prompt = _prompt.text.trim();
    if (prompt.isEmpty) return;
    final cancel = Completer<void>();
    setState(() {
      _cancel = cancel;
      _running = prompt;
      _answer = '';
      _action = null;
    });
    try {
      await for (final text in ws.run(
        _model!,
        prompt,
        cancel,
        onAction: (action) {
          if (mounted) setState(() => _action = action);
        },
      )) {
        if (!mounted) return;
        _action = null;
        _answer += text;
        _streamTick.value++;
        _bottom();
      }
      if (mounted && _prompt.text.trim() == prompt) _prompt.clear();
      _saveDraftNow();
      _cache?.saveBot(_account, 'last', {
        'id': ws.active,
        'thread': ws.current,
        'messages': ws.messages,
      });
    } catch (_) {
      if (cancel.isCompleted) throw const PengbaoFailure('生成已停止');
      rethrow;
    } finally {
      _running = _action = null;
      _answer = '';
      if (mounted) _streamTick.value++;
      _bottom();
    }
  });

  void _stop() {
    if (_cancel case final c? when !c.isCompleted) c.complete();
  }

  Future<void> _pickBot(String id) async {
    if (id == _activeLocalBot && !_isGroup) return;
    if (!await _allowBotChange()) return;
    if (!mounted) return;
    _saveDraftNow();
    _saveScrollNow();
    FocusManager.instance.primaryFocus?.unfocus();
    if (_groups.any((g) => g.id == id)) {
      setState(() {
        _activeGroup = id;
        _activeLocalBot = null;
        _error = null;
        _prompt.clear();
      });
      _closeDrawer();
      _draftChanged();
      return;
    }
    if (_localBots.any((b) => b.id == id)) {
      setState(() {
        _activeLocalBot = id;
        _activeGroup = null;
        _error = null;
        _prompt.clear();
      });
      _closeDrawer();
      return;
    }
    final ws = _workspace;
    if (ws == null) return;
    await _run(() async {
      if (ws.choices.any((c) => c.id == id)) {
        if (ws.active != id) await ws.select(id);
      }
      if (!mounted) return;
      _activeGroup = null;
      _activeLocalBot = null;
      _prompt.clear();
      _selectBotModel();
      _restoreDraftForCurrent();
      _rebuild();
      _restoreScrollForCurrent();
    });
    _closeDrawer();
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
      _activeGroup = null;
      _activeLocalBot = null;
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
    if (!await _allowBotChange()) return;
    if (!mounted) return;
    _saveDraftNow();
    _saveScrollNow();
    await _run(() async {
      await ws.open(null);
      if (!mounted) return;
      _activeGroup = null;
      _activeLocalBot = null;
      _prompt.clear();
      _restoreDraftForCurrent();
      _rebuild();
      _bottom();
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
              const ListTile(
                dense: true,
                title: Text('默认是主理 Bot「鹏宝」，也可以切换市场里的其他 Bot'),
              ),
              ListTile(
                key: const ValueKey('bot-choice-pengbao'),
                leading: const Icon(AppIcons.bot),
                title: const Text('鹏宝'),
                subtitle: const Text('主理 Bot'),
                trailing: ws.active == 'pengbao' && !_isGroup && !_isLocalBot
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
                  trailing: item.id == ws.active && !_isGroup && !_isLocalBot
                      ? const Icon(AppIcons.selected)
                      : IconButton(
                          tooltip: '移除 Bot',
                          icon: const Icon(AppIcons.close),
                          onPressed: () => Navigator.pop(sheet, 'remove:${item.id}'),
                        ),
                  onTap: () => Navigator.pop(sheet, item.id),
                ),
              for (final bot in _localBots)
                ListTile(
                  key: ValueKey('bot-choice-${bot.id}'),
                  leading: const Icon(AppIcons.bot),
                  title: Text(bot.name),
                  subtitle: const Text('本机创建 · 待配置'),
                  trailing: _activeLocalBot == bot.id ? const Icon(AppIcons.selected) : null,
                  onTap: () => Navigator.pop(sheet, bot.id),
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
    List<MarketBot>? entries;
    await _run(() async => entries = await _cloud.market());
    if (entries == null || !mounted) return;
    final ws = _workspace;
    if (ws == null) return;
    final item = await showAppSheet<MarketBot>(
      context,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        top: false,
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('Bot 市场'), subtitle: Text('浏览并选用更多团队 Bot')),
            if (entries!.isEmpty) const ListTile(title: Text('暂无可见 Bot')),
            for (final bot in entries!)
              ListTile(
                key: ValueKey('market-bot-${bot.id}'),
                leading: const Icon(AppIcons.bot),
                title: Text(bot.title),
                subtitle: Text('${bot.source} · ${bot.description}', maxLines: 2, overflow: TextOverflow.ellipsis),
                trailing: Text(
                  bot.desktopOnly
                      ? '需桌面端'
                      : ws.choices.any((b) => b.id == bot.id && b.version == bot.version)
                      ? '已选用'
                      : '详情',
                ),
                onTap: () => Navigator.pop(sheet, bot),
              ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    if (item == null) {
      if (entries!.isEmpty) {
        // Empty market still leaves a closed sheet with no selection.
      }
      return;
    }
    final use = await showAppSheet<bool>(
      context,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        top: false,
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.all(20),
          children: [
            Text(item.title, style: Theme.of(context).textTheme.titleLarge),
            Text('${item.source} · ${item.owner} · ${item.category} · v${item.version}'),
            const SizedBox(height: 12),
            Text(item.description),
            const Divider(height: 24),
            Text(
              '技能 ${item.summary["skills"]} · 连接器 ${item.summary["connectors"]} · 任务 ${item.summary["tasks"]} · 工作文件 ${item.summary["workdirInit"]}',
            ),
            const SizedBox(height: 12),
            if (item.desktopOnly)
              const Text('此 Bot 依赖桌面环境，请在鹏宝桌面端使用。')
            else ...[
              const Text('选用后校验安装包，仅使用身份说明和文本技能。不运行脚本或桌面代理。请确认来源可信。'),
              FilledButton(onPressed: () => Navigator.pop(sheet, true), child: const Text('选用并对话')),
            ],
          ],
        ),
      ),
    );
    if (!mounted || use != true) return;
    await _run(() async {
      if (!await _allowBotChange()) return;
      await ws.use(item);
      if (!mounted) return;
      _activeGroup = null;
      _activeLocalBot = null;
      _selectBotModel();
      _prompt.clear();
      _rebuild();
    });
  }

  /// Opens the Bot market from outside (全部功能).
  void openMarket() {
    if (mounted) unawaited(_marketSheet());
  }

  Future<void> _memorySheet() async {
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
                title: Text('当前 Bot 的长期记忆与偏好'),
                subtitle: Text('记忆将在后续版本提供；手机 Bot 的对话历史保存在本机。'),
              ),
            ],
          ),
        ),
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
          ],
        ),
      ),
    );
    if (!mounted || choice == null) return;
    switch (choice) {
      case 'bot':
        _createLocalBot();
      case 'group':
        _createGroup();
      case 'market':
        await _marketSheet();
    }
  }

  void _createLocalBot() {
    final n = _localBots.length + 1;
    final id = 'local-bot-$n';
    setState(() {
      _localBots.add((id: id, name: '新 Bot $n'));
      _activeLocalBot = id;
      _activeGroup = null;
      _prompt.clear();
      _error = null;
    });
    _closeDrawer();
    showPengbaoBrief(context, '已创建 Bot「新 Bot $n」');
  }

  void _createGroup() {
    final n = _groups.length + 1;
    final id = 'group-$n';
    setState(() {
      _groups.add((id: id, name: '新群聊 $n'));
      _activeGroup = id;
      _activeLocalBot = null;
      _prompt.clear();
      _error = null;
    });
    _closeDrawer();
    showPengbaoBrief(context, '已创建群聊「新群聊 $n」');
  }

  Future<void> _approvalsSheet() async {
    await showAppSheet<void>(
      context,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        top: false,
        child: ListenableBuilder(
          listenable: widget.approvals,
          builder: (context, _) {
            final items = widget.approvals.items;
            return SingleChildScrollView(
              padding: const EdgeInsets.only(bottom: 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SheetTitleBar('审批'),
                  const ListTile(dense: true, title: Text('需要你确认的操作会出现在这里')),
                  if (items.isEmpty)
                    const Padding(padding: EdgeInsets.all(20), child: Text('暂无待审批操作')),
                  for (final item in items)
                    Card(
                      margin: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(item.title, style: Theme.of(context).textTheme.titleSmall),
                            const SizedBox(height: 6),
                            Text(item.detail),
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                FilledButton(
                                  key: ValueKey('approval-allow-${item.id}'),
                                  onPressed: () => unawaited(widget.approvals.decide(item.id, true)),
                                  child: const Text('允许'),
                                ),
                                const SizedBox(width: 8),
                                OutlinedButton(
                                  key: ValueKey('approval-deny-${item.id}'),
                                  onPressed: () => unawaited(widget.approvals.decide(item.id, false)),
                                  child: const Text('拒绝'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Future<void> _modelsSheet() async {
    final picked = await showPengbaoModelSheet(context, _models, _model);
    if (mounted && picked != null) setState(() => _model = picked);
  }

  void _openDrawer() {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _drawerOpen = true);
  }

  void _closeDrawer() {
    if (_drawerOpen) setState(() => _drawerOpen = false);
  }

  void _openTasks() {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _tasksOpen = true);
  }

  void _closeTasks() {
    if (_tasksOpen) setState(() => _tasksOpen = false);
  }

  bool closeOverlays() {
    if (_tasksOpen) {
      _closeTasks();
      return true;
    }
    if (_drawerOpen) {
      _closeDrawer();
      return true;
    }
    return false;
  }

  Widget _drawerContent() {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final ws = _workspace;
    final choices = ws?.choices ?? const <BotChoice>[];
    final history = ws?.history ?? const <CloudTitle>[];
    final status = _desktopOnline ? '桌面电脑在线 · 手机 Bot' : '手机 Bot · 桌面电脑离线';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 8, 6),
          child: Row(
            children: [
              Text('Bots', style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
              const Spacer(),
              IconButton(
                key: const ValueKey('bots-new-thread'),
                tooltip: '新对话',
                onPressed: _busy || !_isWorkspaceBot ? null : () {
                  _closeDrawer();
                  unawaited(_newBotThread());
                },
                icon: const Icon(AppIcons.newChat, size: 19),
              ),
              TextButton.icon(
                key: const ValueKey('bots-drawer-new'),
                onPressed: _busy ? null : () {
                  _closeDrawer();
                  unawaited(_createSheet());
                },
                icon: const Icon(AppIcons.add, size: 18),
                label: const Text('新建'),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
                child: Text('Bot 与群聊会话', style: AppType.eyebrow(color: colors.textTertiary)),
              ),
              for (final item in choices)
                PengbaoSideRow(
                  key: ValueKey('bot-row-${item.id}'),
                  icon: AppIcons.bot,
                  title: item.title,
                  subtitle: item.version,
                  selected: !_isGroup && !_isLocalBot && ws?.active == item.id,
                  trailing: !_isGroup && !_isLocalBot && ws?.active == item.id
                      ? Icon(AppIcons.selected, size: 17, color: theme.colorScheme.primary)
                      : null,
                  onTap: () => unawaited(_pickBot(item.id)),
                ),
              for (final bot in _localBots)
                PengbaoSideRow(
                  key: ValueKey('bot-row-${bot.id}'),
                  icon: AppIcons.bot,
                  title: bot.name,
                  subtitle: '本机创建 · 待配置',
                  selected: _activeLocalBot == bot.id,
                  trailing: _activeLocalBot == bot.id
                      ? Icon(AppIcons.selected, size: 17, color: theme.colorScheme.primary)
                      : null,
                  onTap: () => unawaited(_pickBot(bot.id)),
                ),
              for (final group in _groups)
                PengbaoSideRow(
                  key: ValueKey('group-row-${group.id}'),
                  icon: AppIcons.team,
                  title: group.name,
                  subtitle: '群聊 · 桌面 Host 待接入',
                  selected: _activeGroup == group.id,
                  trailing: _activeGroup == group.id
                      ? Icon(AppIcons.selected, size: 17, color: theme.colorScheme.primary)
                      : null,
                  onTap: () => unawaited(_pickBot(group.id)),
                ),
              if (!_isGroup && !_isLocalBot && history.isNotEmpty) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 14, 12, 4),
                  child: Text('Bot 历史', style: AppType.eyebrow(color: colors.textTertiary)),
                ),
                for (final row in history)
                  PengbaoSideRow(
                    key: ValueKey('bot-thread-${row.id}'),
                    icon: AppIcons.history,
                    title: row.title,
                    selected: ws?.current == row.id,
                    onTap: () => unawaited(_openThread(row.id)),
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
                subtitle: '当前 Bot 的长期记忆与偏好',
                onTap: () {
                  _closeDrawer();
                  unawaited(_memorySheet());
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
          subtitle: status,
          online: _desktopOnline,
          onAllFeatures: widget.onOpenAllFeatures,
          onSettings: widget.onOpenSettings,
        ),
      ],
    );
  }

  Widget _tasksPanel() {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 6),
          child: Row(
            children: [
              Text('任务', style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
              const Spacer(),
              TextButton(onPressed: _closeTasks, child: const Text('关闭')),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Text(
            '$_activeTitle · ${_desktopOnline ? '桌面电脑在线' : '手机 Bot'}',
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
                    '桌面任务列表将在桌面 Host 接入后显示。',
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

  List<CloudJson> _messages() {
    if (_isGroup) {
      final name = _activeTitle;
      return [
        {'role': 'assistant', 'content': '群聊「$name」已创建。群聊由桌面 Host 统一编排，接入后可在此与多个 Bot 协作。'},
      ];
    }
    if (_isLocalBot) {
      return [
        {'role': 'assistant', 'content': '已创建手机 Bot「$_activeTitle」。身份与技能配置将在后续版本提供。'},
      ];
    }
    final ws = _workspace;
    if (ws == null) return const [];
    return [
      ...ws.messages,
      if (_running != null) {'role': 'user', 'content': _running},
      if (_answer.isNotEmpty) {'role': 'assistant', 'content': _answer},
    ];
  }

  Widget _header() {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final status = _isGroup
        ? (_desktopOnline ? '群聊 · 桌面电脑在线' : '群聊 · 桌面电脑离线')
        : (_desktopOnline ? '手机 Bot · 桌面电脑在线' : '手机 Bot · 桌面电脑离线');
    final approvals = widget.approvals.items;
    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                IconButton(
                  key: const ValueKey('chat-menu'),
                  tooltip: '打开 Bots 列表',
                  onPressed: _openDrawer,
                  icon: const Icon(AppIcons.menu),
                ),
                CircleAvatar(
                  radius: 18,
                  backgroundColor: theme.colorScheme.primaryContainer,
                  child: _isGroup
                      ? Icon(AppIcons.team, size: 19, color: theme.colorScheme.onPrimaryContainer)
                      : _isLocalBot
                      ? Icon(AppIcons.bot, size: 19, color: theme.colorScheme.onPrimaryContainer)
                      : const Padding(
                          padding: EdgeInsets.all(5),
                          child: BrandMark(size: 22),
                        ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: InkWell(
                    key: const ValueKey('bots-title'),
                    borderRadius: BorderRadius.circular(10),
                    onTap: _isGroup || _isLocalBot ? null : () => unawaited(_chooseBot()),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  _activeTitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                                ),
                              ),
                              if (_isWorkspaceBot) ...[
                                const SizedBox(width: 4),
                                Icon(AppIcons.dropdown, size: 15, color: colors.textTertiary),
                              ],
                            ],
                          ),
                          Text(
                            status,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                IconButton(
                  key: const ValueKey('bots-create'),
                  tooltip: '新建',
                  onPressed: _busy ? null : () => unawaited(_createSheet()),
                  icon: const Icon(AppIcons.add),
                ),
              ],
            ),
            if (approvals.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2, bottom: 2),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 54),
                    child: ActionChip(
                      key: const ValueKey('bots-approval-chip'),
                      avatar: const Icon(AppIcons.permissions, size: 16),
                      label: Text('审批 ${approvals.length}'),
                      onPressed: () => unawaited(_approvalsSheet()),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final settings = ref.watch(settingsProvider.select((s) => (s.chatSuggestions, s.hardwareEnterSends)));
    final selectedModel = _models.where((m) => m.id == _model).firstOrNull;
    final modelLabel = selectedModel == null
        ? null
        : shortModelName(selectedModel.name.isEmpty ? selectedModel.id : selectedModel.name);
    final placeholder = _isGroup || _isLocalBot
        ? ''
        : _activeTitle == '鹏宝'
        ? '给鹏宝发消息'
        : '给 $_activeTitle 发消息';
    final generating = _cancel != null;
    final canSend = _ready && _editable && _model != null && !_isGroup && !_isLocalBot;
    final l10nContext = context;

    return Stack(
      fit: StackFit.expand,
      children: [
        KeyboardInsetScope(
          child: Scaffold(
            backgroundColor: Colors.transparent,
            resizeToAvoidBottomInset: true,
            body: Column(
              children: [
                _header(),
                Expanded(
                  child: ValueListenableBuilder<int>(
                    valueListenable: _streamTick,
                    builder: (context, _, _) {
                      final messages = _messages();
                      if (messages.isEmpty) {
                        return Align(
                          alignment: const Alignment(0, -0.25),
                          child: SingleChildScrollView(
                            child: ChatEmptyState(
                              connected: _ready,
                              hero: const BrandMark(size: 60),
                              title: _activeTitle,
                              subtitle: _isWorkspaceBot
                                  ? '主理 Bot · 手机 Bot · 云端模型 + 文本技能'
                                  : '手机 Bot · 云端模型 + 文本技能',
                              onSuggestion: (suggestion) => _prompt.text = suggestion.prompt,
                              suggestions: !settings.$1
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
                              final streaming =
                                  generating && index == messages.length - 1 && message['role'] != 'user';
                              return pengbaoMessageBubble(context, message, streaming: streaming);
                            },
                          ),
                        ),
                      );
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
                        if (_busy && !generating) const LinearProgressIndicator(),
                        if (!_desktopOnline && _ready && !_isGroup && !_isLocalBot)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(4, 4, 4, 6),
                            child: Text(
                              '桌面电脑离线 · 当前使用手机 Bot（云端模型 + 文本技能）',
                              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                color: DshColors.of(context).textTertiary,
                              ),
                            ),
                          ),
                        if (_action != null) Text(_action!),
                        if (_error case final error?)
                          Text(
                            error,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: Theme.of(context).colorScheme.error),
                          ),
                        if (!_ready && !_busy && _error != null)
                          TextButton(onPressed: () => _run(_connectBots), child: const Text('重试连接')),
                        if (_isGroup)
                          const ReadOnlyBar(text: '群聊由桌面 Host 统一编排，接入后可在此协作')
                        else if (_isLocalBot)
                          const ReadOnlyBar(text: '新 Bot 已创建，身份与技能配置将在下一阶段提供')
                        else
                          ComposerSlot(
                            builder: (context, keyboardInset, maxLines) => Composer(
                              key: ObjectKey(_prompt),
                              controller: _prompt,
                              connected: canSend,
                              running: generating,
                              busy: _busy && !generating,
                              sessionReady: true,
                              hardwareEnterSends: settings.$2,
                              keyboardInset: keyboardInset,
                              maxLines: maxLines,
                              placeholder: placeholder,
                              onSend: _sendBot,
                              onStop: _stop,
                              leading: IconButton(
                                tooltip: '手机 Bot 当前仅支持文本消息',
                                onPressed: () => showPengbaoBrief(l10nContext, '手机 Bot 当前仅支持文本消息'),
                                icon: const Icon(AppIcons.add),
                              ),
                              voice: _botVoice,
                              footer: ChatViewport.of(context).composerOpens && modelLabel != null
                                  ? ComposerFootPill(
                                      label: modelLabel,
                                      semanticsLabel: l10n.viewModelLabel(modelLabel),
                                      onTap: _modelsSheet,
                                    )
                                  : null,
                              accessory: generating && _prompt.text.isNotEmpty
                                  ? IconButton(
                                      onPressed: _stop,
                                      tooltip: '停止生成',
                                      icon: const Icon(AppIcons.stop),
                                    )
                                  : null,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (!_drawerOpen && !_tasksOpen) ...[
          PengbaoEdgeSwipe(onOpen: _openDrawer),
          PengbaoEdgeSwipe(right: true, onOpen: _openTasks),
        ],
        PengbaoDrawer(
          open: _drawerOpen,
          onClose: _closeDrawer,
          drawerKey: const ValueKey('bots-drawer'),
          child: _drawerContent(),
        ),
        PengbaoDrawer(
          open: _tasksOpen,
          onClose: _closeTasks,
          right: true,
          width: 320,
          drawerKey: const ValueKey('bots-tasks-panel'),
          child: _tasksPanel(),
        ),
      ],
    );
  }
}
