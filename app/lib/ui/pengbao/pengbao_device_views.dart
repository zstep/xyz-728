part of 'pengbao_page.dart';

extension _DeviceViews on _PengbaoWorkspaceState {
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
      builder: (sheet) => ListenableBuilder(
        listenable: desk,
        builder: (context, _) {
          final theme = Theme.of(context);
          final muted = theme.colorScheme.onSurface.withValues(alpha: 0.38);
          return SafeArea(
            child: ListView(
              shrinkWrap: true,
              children: [
                const ListTile(title: Text('选择设备'), subtitle: Text('同账号设备均可查看，离线设备仅显示已缓存会话。工具审批请在电脑上完成。')),
                ListTile(
                  leading: const Icon(AppIcons.thisPhone),
                  title: const Text('使用本机'),
                  selected: !_remote,
                  onTap: () => Navigator.pop(context, const DesktopDevice(id: '', name: '')),
                ),
                if (desk.devices.isEmpty) const ListTile(title: Text('暂无同账号电脑')),
                for (final device in desk.devices)
                  ListTile(
                    leading: Icon(AppIcons.computer, color: device.online ? null : muted),
                    title: Text(device.name, style: device.online ? null : TextStyle(color: muted)),
                    subtitle: Text(
                      '设备尾号 ${device.suffix} · ${device.online ? '在线' : '离线'}',
                      style: device.online ? null : TextStyle(color: muted),
                    ),
                    selected: _remote && device.id == desk.device?.id,
                    onTap: () => Navigator.pop(context, device),
                  ),
              ],
            ),
          );
        },
      ),
    );
    if (!mounted || target == null || _computer != desk) return;
    if (_remotePrompt.text.isNotEmpty && !await _confirm('切换设备并舍弃电脑会话的草稿？')) return;
    if (!mounted || _computer != desk) return;
    _remotePrompt.clear();
    _autoConnecting = false;
    _stayLocal = target.id.isEmpty;
    if (target.id.isEmpty) {
      unawaited(_local());
    } else {
      final current = desk.devices.where((device) => device.id == target.id).firstOrNull ?? target;
      unawaited(desk.select(current));
    }
  }

  Future<void> _remoteHistory() async {
    final desk = _computer!;
    if (desk.ready) await desk.refresh();
    if (!mounted || !_remote || (!desk.ready && !desk.offline) || desk.problem != null) return;
    final id = await showAppSheet<String>(
      context,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(
              title: Text(desk.offline ? '电脑会话 · 离线缓存' : '电脑会话'),
              subtitle: Text(desk.offline ? '设备离线，仅可查看已缓存的历史会话' : '只显示通过鹏宝移动端创建的会话'),
            ),
            if (desk.sessions.isEmpty)
              Padding(padding: const EdgeInsets.all(16), child: Text(desk.offline ? '该设备暂无已缓存会话' : '暂无电脑会话')),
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
    if (id != null && mounted && _remote) await _openRemote(id);
  }

  Future<void> _openRemote(String? id) async {
    if (id == null && _computer!.offline) return;
    if (_remotePrompt.text.isNotEmpty && !await _confirm('切换会话并舍弃电脑会话的草稿？')) return;
    if (!mounted || !_remote) return;
    _remotePrompt.clear();
    _computer!.open(id);
    _bottom();
  }
}
