part of 'pengbao_page.dart';

class _Bird extends StatelessWidget {
  const _Bird(this.size);
  final double size;
  @override
  Widget build(BuildContext context) => Image.asset(
    'assets/brand/pengbao.png',
    width: size,
    height: size,
    fit: BoxFit.contain,
    filterQuality: FilterQuality.high,
    excludeFromSemantics: true,
  );
}

extension _DeviceViews on _PengbaoPageState {
  Widget _sidebar() => Drawer(
    child: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const ListTile(leading: _Bird(40), title: Text('鹏宝 AI'), subtitle: Text('账号与设置')),
          const Divider(),
          ListTile(
            leading: const Icon(AppIcons.computer),
            title: const Text('切换设备'),
            onTap: _busy
                ? null
                : () {
                    Navigator.pop(context);
                    _devices();
                  },
          ),
          const ListTile(
            leading: Icon(AppIcons.voice),
            title: Text('语音输入与朗读'),
            subtitle: Text('使用鹏宝网页端配置。录音完成后发送给语音识别服务，识别结果先填入草稿。'),
          ),
          ListTile(
            leading: const Icon(AppIcons.info),
            title: const Text('关于鹏宝 AI'),
            onTap: () {
              Navigator.pop(context);
              showAboutDialog(
                context: context,
                applicationName: AppInfo.name,
                applicationVersion: AppInfo.displayVersion,
                applicationIcon: const _Bird(48),
                children: [Text(AppInfo.disclaimer)],
              );
            },
          ),
          ListTile(
            leading: const Icon(AppIcons.logout),
            title: const Text('退出登录'),
            onTap: _busy
                ? null
                : () {
                    Navigator.pop(context);
                    _signOut();
                  },
          ),
        ],
      ),
    ),
  );

  Widget _connectionBar() {
    final desk = _computer!;
    final label = desk.local
        ? '本机 · 直连鹏宝'
        : desk.ready
        ? '已连接 · ${desk.device!.name}'
        : desk.pending
        ? '请在 ${desk.device!.name} 确认连接'
        : desk.notice ?? '正在发现电脑';
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      child: Row(
        children: [
          const SizedBox(width: 14),
          Icon(desk.local ? AppIcons.thisPhone : AppIcons.computer, size: 19),
          const SizedBox(width: 8),
          Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis)),
          if (!desk.local && !desk.ready) TextButton(onPressed: _busy ? null : () => unawaited(_local()), child: const Text('使用本机')),
          TextButton(onPressed: _busy ? null : _devices, child: const Text('切换设备')),
        ],
      ),
    );
  }

  Future<void> _local() => _run(() {
    _remotePrompt.clear();
    return _computer!.switchToLocal();
  });

  Future<void> _devices() async {
    final desk = _computer!;
    await _run(() => desk.discover());
    if (!mounted || !_ready || _computer != desk) return;
    final target = await showAppSheet<DesktopDevice>(
      context,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('选择设备'), subtitle: Text('仅显示同账号在线电脑。工具审批请在电脑上完成。')),
            ListTile(
              leading: const Icon(AppIcons.thisPhone),
              title: const Text('使用本机'),
              selected: desk.local,
              onTap: () => Navigator.pop(context, (id: '', name: '')),
            ),
            if (desk.devices.isEmpty) const ListTile(title: Text('没有在线电脑')),
            for (final device in desk.devices)
              ListTile(
                leading: const Icon(AppIcons.computer),
                title: Text(device.name),
                subtitle: Text('设备尾号 ${device.id.substring(max(0, device.id.length - 6))}'),
                selected: device.id == desk.device?.id,
                onTap: () => Navigator.pop(context, device),
              ),
          ],
        ),
      ),
    );
    if (!mounted || target == null || _computer != desk) return;
    if (_remotePrompt.text.isNotEmpty && !await _confirm('切换设备并舍弃电脑会话的草稿？')) return;
    if (!mounted || _computer != desk) return;
    _remotePrompt.clear();
    if (target.id.isEmpty) {
      unawaited(_local());
    } else {
      unawaited(desk.connect(target));
    }
  }

  Widget _deviceGate() => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const _Bird(68),
          const SizedBox(height: 18),
          Text(
            _computer!.pending ? '等待电脑确认' : _computer!.notice ?? '正在发现电脑',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 8),
          Text(_computer!.pending ? '请在目标电脑上允许本次连接' : '请在电脑登录同一鹏宝账号，或使用本机直连鹏宝', textAlign: TextAlign.center),
          if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          const SizedBox(height: 16),
          if (_busy || _computer!.pending)
            const CircularProgressIndicator()
          else
            FilledButton.icon(
              onPressed: () => _run(() => _computer!.discover(auto: true)),
              icon: const Icon(AppIcons.retry),
              label: const Text('重试'),
            ),
        ],
      ),
    ),
  );

  Future<void> _remoteHistory() async {
    final desk = _computer!;
    await desk.refresh();
    if (!mounted || !desk.ready || desk.problem != null) return;
    final id = await showAppSheet<String>(
      context,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('电脑会话'), subtitle: Text('只显示通过鹏宝移动端创建的会话')),
            for (final row in desk.sessions)
              ListTile(
                selected: row.sessionId == desk.active,
                title: Text(row.title ?? '新会话'),
                onTap: () => Navigator.pop(context, row.sessionId),
              ),
          ],
        ),
      ),
    );
    if (id != null && mounted && desk.ready) await _openRemote(id);
  }

  Future<void> _openRemote(String? id) async {
    if (_remotePrompt.text.isNotEmpty && !await _confirm('切换会话并舍弃电脑会话的草稿？')) return;
    if (!mounted || !_remote) return;
    _remotePrompt.clear();
    _computer!.open(id);
    _bottom();
  }

  Widget _computerView() {
    final desk = _computer!;
    final enabled = !_busy && !desk.loading && !desk.running;
    void send() {
      final text = _remotePrompt.text.trim();
      if (text.isNotEmpty) unawaited(desk.send(text, _remotePrompt.clear));
    }

    return Column(
      children: [
        if (desk.loading || desk.running || _busy) const LinearProgressIndicator(),
        const Text('电脑默认模型 · 工具操作需在电脑上确认'),
        Expanded(
          child: desk.messages.isEmpty && desk.partial.isEmpty
              ? const Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [_Bird(60), SizedBox(height: 16), Text('开始电脑会话')],
                  ),
                )
              : ListView(
                  controller: _scroll,
                  padding: const EdgeInsets.all(16),
                  children: [
                    for (final message in desk.messages) _bubble(message),
                    if (desk.partial.isNotEmpty) _bubble({'role': 'assistant', 'content': desk.partial}),
                  ],
                ),
        ),
        if ((desk.problem ?? _error) case final error?)
          Text(error, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Row(
              children: [
                _microphone(_remotePrompt, enabled),
                Expanded(
                  child: TextField(
                    controller: _remotePrompt,
                    enabled: enabled,
                    decoration: InputDecoration(
                      hintText: '发给 ${desk.device!.name}',
                      border: const OutlineInputBorder(),
                    ),
                    onSubmitted: enabled ? (_) => send() : null,
                  ),
                ),
                if (desk.running)
                  IconButton(
                    tooltip: '停止电脑任务',
                    onPressed: desk.loading ? null : desk.cancel,
                    icon: const Icon(AppIcons.stop),
                  )
                else
                  IconButton.filled(
                    tooltip: '发送到电脑',
                    onPressed: enabled ? send : null,
                    icon: const Icon(AppIcons.send),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
