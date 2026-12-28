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
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('选择设备'), subtitle: Text('仅显示同账号在线电脑。工具审批请在电脑上完成。')),
            ListTile(
              leading: const Icon(AppIcons.thisPhone),
              title: const Text('使用本机'),
              selected: !_remote,
              onTap: () => Navigator.pop(context, (id: '', name: '')),
            ),
            if (desk.devices.isEmpty) const ListTile(title: Text('没有在线电脑')),
            for (final device in desk.devices)
              ListTile(
                leading: const Icon(AppIcons.computer),
                title: Text(device.name),
                subtitle: Text('设备尾号 ${device.id.substring(max(0, device.id.length - 6))}'),
                selected: _remote && device.id == desk.device?.id,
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
    _autoConnecting = false;
    _stayLocal = target.id.isEmpty;
    if (target.id.isEmpty) {
      unawaited(_local());
    } else {
      unawaited(desk.connect(target));
    }
  }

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
}
