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

  Widget controls(VoidCallback close) => _state._controls(active, close);

  Widget search() => Padding(
    padding: const EdgeInsets.fromLTRB(10, 2, 10, 6),
    child: TextField(
      controller: _state._filter,
      decoration: InputDecoration(
        prefixIcon: const Icon(AppIcons.search, size: 20),
        hintText: '搜索会话',
        isDense: true,
        suffixIcon: IconButton(
          tooltip: '刷新',
          onPressed: _state._busy ? null : _state._reload,
          icon: const Icon(AppIcons.refresh, size: 18),
        ),
      ),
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

  Widget _controls(bool active, VoidCallback close) {
    Widget key(String label, IconData icon, VoidCallback? onTap, {bool selected = false}) => Expanded(
      child: TextButton(
        style: TextButton.styleFrom(
          padding: EdgeInsets.zero,
          backgroundColor: selected ? Theme.of(context).colorScheme.primaryContainer : null,
        ),
        onPressed: onTap,
        child: FittedBox(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16),
              const SizedBox(width: 4),
              Text(label, style: Theme.of(context).textTheme.labelMedium),
            ],
          ),
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      child: Row(
        children: [
          key('会话', AppIcons.cloud, _ready && !_busy ? () => _activate(false) : null, selected: active && !_botMode),
          key('Bot', AppIcons.bot, _ready && !_busy ? () => _activate(true) : null, selected: active && _botMode),
          key('引擎', AppIcons.terminal, _useEngine, selected: !active),
          IconButton(
            tooltip: '切换设备',
            icon: Icon(_remote ? AppIcons.computer : AppIcons.thisPhone, size: 19),
            onPressed: !_ready || _busy
                ? null
                : () async {
                    close();
                    await _activate(false);
                    if (mounted) await _devices();
                  },
          ),
        ],
      ),
    );
  }

  Future<void> _reload() async {
    if (_remote) return _computer!.refresh();
    if (!_ready) return _run(_connect);
    await _refresh();
    if (mounted && !_botMode) _reloadHistory();
  }

  Widget _historyList(VoidCallback close) {
    if (!_ready) return const SizedBox.shrink();
    final desk = _computer!;
    Widget rows(List<CloudTitle> items) => ValueListenableBuilder(
      valueListenable: _filter,
      builder: (context, value, _) {
        final query = value.text.trim().toLowerCase();
        final results = items.where((row) => row.title.toLowerCase().contains(query)).toList();
        final current = _botMode
            ? _bots.current
            : _remote
            ? desk.active
            : _chat?.id;
        return ListView(
          padding: const EdgeInsets.symmetric(horizontal: 10),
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
            Padding(
              padding: const EdgeInsets.all(10),
              child: Text(
                _botMode
                    ? 'Bot 历史'
                    : _remote
                    ? '电脑会话'
                    : '云端会话',
                style: Theme.of(context).textTheme.labelMedium,
              ),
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
