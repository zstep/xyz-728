part of 'pengbao_page.dart';

/// The drawer and the chat always refer to the same backend. Engine session
/// ids never enter a Pengbao request, even when restored from preferences.
class PengbaoPane extends InheritedWidget {
  const PengbaoPane._({required this._state, required this.active, required super.child});

  final _PengbaoWorkspaceState _state;
  final bool active;

  static PengbaoPane? of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<PengbaoPane>();

  @override
  bool updateShouldNotify(PengbaoPane oldWidget) => true;

  Widget? chat(BuildContext context, VoidCallback menu) => active ? _state._chatView(context, menu) : null;

  void newChat() => _state._open(null);

  Widget controls(VoidCallback close) => _state._controls(active);

  ({String name, StatusTone tone, String label, bool remote}) get hostInfo => _state._hostInfo;

  void openDevices() => unawaited(_state._devices());

  Widget search() => Padding(
    padding: const EdgeInsets.fromLTRB(10, 2, 10, 6),
    child: Builder(
      builder: (context) {
        final theme = Theme.of(context);
        final tertiary = DshColors.of(context).textTertiary;
        return GlassSurface(
          tier: GlassTier.pill,
          stadium: true,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 40),
            child: Row(
              children: [
                Icon(AppIcons.search, size: 20, color: tertiary),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _state._filter,
                    style: theme.textTheme.bodyMedium,
                    decoration: InputDecoration(
                      hintText: appL10n.shellSearchChats,
                      hintStyle: theme.textTheme.bodyMedium?.copyWith(color: tertiary),
                      isDense: true,
                      filled: false,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      disabledBorder: InputBorder.none,
                      errorBorder: InputBorder.none,
                      focusedErrorBorder: InputBorder.none,
                      contentPadding: EdgeInsets.zero,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '刷新',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(width: 32, height: 32),
                  onPressed: _state._busy ? null : _state._reload,
                  icon: const Icon(AppIcons.refresh, size: 18),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );

  Widget history(VoidCallback close) => _state._historyList(close);
}

extension _PengbaoDrawer on _PengbaoWorkspaceState {
  void _open(String? id) {
    if (!_ready || !_editable) return;
    if (_remote) {
      unawaited(_openRemote(id));
    } else {
      unawaited(_run(() => _switch(id)));
    }
  }

  Future<void> _activate(bool bot) => _run(() async {
    if (_botMode != bot) await _bots.mode(bot);
    if (!mounted) return;
    _filter.clear();
    _engine = false;
    if (!ref.read(activeHostProvider).isLocal) ref.read(activeHostProvider.notifier).select(HostRef.local);
    if (ref.read(activeAgentBackendProvider) != null) await ref.read(agentBackendChoiceProvider.notifier).select(null);
    if (!mounted) return;
    ref.read(currentSessionProvider.notifier).select(null);
    _bottom();
  });

  ({String name, StatusTone tone, String label, bool remote}) get _hostInfo {
    final desk = _computer;
    if (_remote && desk?.device != null) {
      if (desk!.offline) {
        return (name: desk.device!.name, tone: StatusTone.idle, label: '离线', remote: true);
      }
      return (name: desk.device!.name, tone: StatusTone.ok, label: '已连接', remote: true);
    }
    if (desk?.pending == true && desk?.device != null) {
      return (name: desk!.device!.name, tone: StatusTone.busy, label: '连接中', remote: true);
    }
    return (
      name: appL10n.commonThisPhone,
      tone: _ready ? StatusTone.ok : StatusTone.busy,
      label: _ready ? '直连鹏宝' : '连接中',
      remote: false,
    );
  }

  Widget _controls(bool active) => Padding(
    padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
    child: SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        spacing: 6,
        children: [
          CapsuleChoiceChip(
            label: '会话',
            icon: AppIcons.cloud,
            selected: active && !_botMode,
            onSelected: _ready && !_busy ? () => _activate(false) : () {},
          ),
          CapsuleChoiceChip(
            label: 'Bot',
            icon: AppIcons.bot,
            selected: active && _botMode,
            onSelected: _ready && !_busy ? () => _activate(true) : () {},
          ),
          CapsuleChoiceChip(label: '引擎', icon: AppIcons.terminal, selected: !active, onSelected: _useEngine),
        ],
      ),
    ),
  );

  Future<void> _reload() async {
    if (_remote) {
      if (_computer!.offline) return _computer!.discover();
      return _computer!.refresh();
    }
    if (!_ready) return _run(_connect);
    await _refresh();
    if (mounted && !_botMode) _reloadHistory();
  }

  String _localTitle(SessionSummary s) {
    final title = s.title?.trim();
    return title == null || title.isEmpty ? '新会话' : title;
  }

  Widget _historyList(VoidCallback close) {
    if (!_ready) return const SizedBox.shrink();
    final desk = _computer!;
    final showLocal = !_botMode && !_remote;
    if (showLocal) ref.watch(sessionListRefreshProvider(SessionArchiveFilter.active));
    final localSessions = showLocal
        ? (ref.watch(drawerScopeProvider)?.sessions ?? ref.watch(sessionsProvider).value ?? const <SessionSummary>[])
        : const <SessionSummary>[];
    Widget rows(List<CloudTitle> items) => ValueListenableBuilder(
      valueListenable: _filter,
      builder: (context, value, _) {
        final query = value.text.trim().toLowerCase();
        final results = items.where((row) => row.title.toLowerCase().contains(query)).toList();
        final locals = localSessions
            .where((s) => !s.isSubagent && _localTitle(s).toLowerCase().contains(query))
            .toList();
        final current = _botMode
            ? _bots.current
            : _remote
            ? desk.active
            : _chat?.id;
        return ListView(
          padding: const EdgeInsets.fromLTRB(10, 4, 10, 16),
          children: [
            if (_botMode) ...[
              ListTile(
                leading: const Icon(AppIcons.bot),
                title: const Text('我的 Bot'),
                subtitle: Text(_bots.selected.title),
                onTap: _busy
                    ? null
                    : () {
                        close();
                        _chooseBot();
                      },
              ),
              ListTile(
                leading: const Icon(AppIcons.allFeatures),
                title: const Text('Bot 市场'),
                onTap: _busy
                    ? null
                    : () {
                        close();
                        _marketSheet();
                      },
              ),
              ListTile(
                leading: const Icon(AppIcons.terminal),
                title: const Text('DS Bot'),
                onTap: () {
                  close();
                  Navigator.of(context).push(BotsPage.route());
                },
              ),
            ],
            DrawerEyebrow(
              _botMode
                  ? 'Bot 历史'
                  : _remote
                  ? '电脑会话'
                  : '云端会话',
            ),
            if (results.isEmpty) const Padding(padding: EdgeInsets.all(10), child: Text('暂无会话')),
            for (final row in results)
              SessionTile(
                title: row.title,
                current: row.id == current,
                running: _remote && row.id == current && desk.running,
                onLongPress: null,
                onTap: () {
                  if (!_editable || (_remote && desk.loading)) return;
                  close();
                  _open(row.id);
                },
              ),
            if (showLocal) ...[
              const DrawerEyebrow('本地会话'),
              if (locals.isEmpty) const Padding(padding: EdgeInsets.all(10), child: Text('暂无本地会话')),
              for (final s in locals)
                SessionTile(
                  key: ValueKey('local-${s.sessionId}'),
                  title: _localTitle(s),
                  current: false,
                  running: s.running,
                  onLongPress: null,
                  onTap: () {
                    ref.read(currentSessionProvider.notifier).select(s.sessionId);
                    close();
                  },
                ),
            ],
          ],
        );
      },
    );
    if (_botMode) return rows(_bots.history);
    if (_remote) return rows([for (final row in desk.sessions) (id: row.sessionId, title: row.title ?? '新会话')]);
    return Builder(
      builder: (context) {
        if (!TickerMode.valuesOf(context).enabled) return const SizedBox.shrink();
        return FutureBuilder<List<CloudTitle>>(
          future: _titles ??= _cloud.list(),
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Center(
                child: TextButton(onPressed: _reloadHistory, child: const Text('加载会话失败，重试')),
              );
            }
            if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
            return rows(snapshot.requireData);
          },
        );
      },
    );
  }
}
