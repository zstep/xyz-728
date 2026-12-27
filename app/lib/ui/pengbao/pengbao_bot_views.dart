part of 'pengbao_page.dart';

extension _BotViews on _PengbaoPageState {
  Widget _modeBar() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12),
    child: Row(
      children: [
        SegmentedButton<bool>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: false, label: Text('会话')),
            ButtonSegment(value: true, label: Text('Bot')),
          ],
          selected: {_botMode},
          onSelectionChanged: _busy
              ? null
              : (value) => _run(() async {
                  await _bots.mode(value.single);
                  _bottom();
                }),
        ),
        if (_botMode) ...[
          Expanded(
            child: TextButton.icon(
              icon: const Icon(AppIcons.bot),
              label: const Text('切换', overflow: TextOverflow.ellipsis),
              onPressed: _busy ? null : _chooseBot,
            ),
          ),
          TextButton(onPressed: _busy ? null : _marketSheet, child: const Text('Bot 市场')),
        ],
      ],
    ),
  );

  Future<bool> _allowBotChange() async => _botPrompt.text.isEmpty || await _confirm('切换并舍弃未发送的 Bot 草稿？');

  Future<void> _chooseBot() async {
    final result = await showAppSheet<({String id, bool remove})>(
      context,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('我的 Bot'), subtitle: Text('对话分别保存在本机')),
            for (final item in _bots.choices)
              ListTile(
                selected: item.id == _bots.active,
                leading: const Icon(AppIcons.bot),
                title: Text(item.title),
                subtitle: Text(item.version),
                trailing: item == _bots.choices.first
                    ? null
                    : IconButton(
                        icon: const Icon(AppIcons.close),
                        tooltip: '移除 Bot',
                        onPressed: () => Navigator.pop(context, (id: item.id, remove: true)),
                      ),
                onTap: () => Navigator.pop(context, (id: item.id, remove: false)),
              ),
          ],
        ),
      ),
    );
    if (!mounted || result == null) return;
    await _run(() async {
      final changing = !result.remove || result.id == _bots.active;
      if (result.remove && !await _confirm('从我的 Bot 移除？本机历史将保留。')) return;
      if (!mounted || (changing && !await _allowBotChange())) return;
      if (result.remove) {
        await _bots.remove(result.id);
      } else {
        await _bots.select(result.id);
      }
      if (mounted && changing) _changedBot();
    });
  }

  void _changedBot() {
    _botPrompt.clear();
    _selectBotModel();
    _bottom();
  }

  Future<void> _marketSheet() async {
    List<MarketBot>? entries;
    await _run(() async => entries = await _cloud!.market());
    if (entries == null || !mounted) return;
    final item = await showAppSheet<MarketBot>(
      context,
      builder: (context) => SafeArea(
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: entries!.length + 1,
          itemBuilder: (context, index) {
            if (index == 0) {
              return ListTile(
                title: const Text('Bot 市场'),
                subtitle: Text(entries!.isEmpty ? '暂无可见 Bot' : '选择 Bot 查看详情和设备要求'),
              );
            }
            final bot = entries![index - 1];
            return ListTile(
              title: Text(bot.title),
              subtitle: Text('${bot.source} · ${bot.description}', maxLines: 2, overflow: TextOverflow.ellipsis),
              trailing: Text(
                bot.desktopOnly
                    ? '需桌面端'
                    : _bots.choices.any((b) => b.id == bot.id && b.version == bot.version)
                    ? '已选用'
                    : '详情',
              ),
              onTap: () => Navigator.pop(context, bot),
            );
          },
        ),
      ),
    );
    if (!mounted || item == null) return;
    final use = await showAppSheet<bool>(
      context,
      builder: (context) => SafeArea(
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
              FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('选用并对话')),
            ],
          ],
        ),
      ),
    );
    if (!mounted || use != true) return;
    await _run(() async {
      if (!await _allowBotChange()) return;
      await _bots.use(item);
      if (mounted) _changedBot();
    });
  }
}
