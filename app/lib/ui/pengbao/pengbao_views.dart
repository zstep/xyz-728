part of 'pengbao_page.dart';

extension _PengbaoViews on _PengbaoPageState {
  Widget _loginView() => ListView(
    padding: const EdgeInsets.all(24),
    children: [
      const Text('使用鹏宝账号登录', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
      const SizedBox(height: 18),
      TextField(
        controller: _email,
        keyboardType: TextInputType.emailAddress,
        autofillHints: const [AutofillHints.username],
        decoration: const InputDecoration(labelText: '邮箱'),
      ),
      TextField(
        controller: _password,
        obscureText: true,
        autofillHints: const [AutofillHints.password],
        decoration: const InputDecoration(labelText: '密码'),
        onSubmitted: (_) => _signIn(),
      ),
      if (_mfa) ...[
        TextField(
          controller: _code,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(labelText: _recovery ? '恢复码' : 'MFA 验证码'),
        ),
        TextButton(onPressed: () => _toggleRecovery(), child: Text(_recovery ? '使用验证器验证码' : '使用恢复码')),
      ],
      if (_error != null)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ),
      const SizedBox(height: 16),
      FilledButton(
        onPressed: _busy ? null : _signIn,
        child: Text(
          _busy
              ? '正在登录…'
              : _mfa
              ? '验证并登录'
              : '登录',
        ),
      ),
    ],
  );

  Future<bool> _confirm(String title) async =>
      await showAppDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text(title),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('确认')),
          ],
        ),
      ) ??
      false;

  Widget _history(BuildContext context, List<CloudTitle> rows) => SafeArea(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const ListTile(leading: Icon(AppIcons.cloud), title: Text('云端会话')),
        if (rows.isEmpty) const Padding(padding: EdgeInsets.all(16), child: Text('暂无云端会话')),
        Flexible(
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: rows.length,
            itemBuilder: (context, index) {
              final row = rows[index];
              return ListTile(
                selected: row.id == _chat?.id,
                title: Text(row.title, maxLines: 2, overflow: TextOverflow.ellipsis),
                onTap: () => Navigator.pop(context, row.id),
              );
            },
          ),
        ),
      ],
    ),
  );

  Widget _bubble(CloudJson message) {
    final content = message['content'];
    final text = content is List
        ? content.whereType<Map>().map((part) => part['text'] ?? '').join('\n')
        : content as String? ?? '';
    final user = message['role'] == 'user';
    final colors = Theme.of(context).colorScheme;
    return Align(
      alignment: user ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(12),
        constraints: const BoxConstraints(maxWidth: 620),
        decoration: BoxDecoration(
          color: user ? colors.primaryContainer : colors.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final file in messageFiles(message))
              Text('📎 ${file["name"] ?? file["id"] ?? "附件"}', maxLines: 2, overflow: TextOverflow.ellipsis),
            if (text.isNotEmpty)
              SelectableText(text, style: TextStyle(color: user ? colors.onPrimaryContainer : colors.onSurface)),
          ],
        ),
      ),
    );
  }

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

  Widget _chatView() {
    final turn = _turn;
    final branch = _conflict;
    final messages = [
      for (final node in _chat?.path ?? const <CloudJson>[])
        if (turn == null || (node['id'] != turn.user['id'] && node['id'] != turn.assistant['id'])) node,
      if (turn != null) ...[turn.user, turn.assistant],
    ];
    final canSend = _editable && _model != null && _uploads.every((item) => item.file != null);
    return Column(
      children: [
        if (_busy) const LinearProgressIndicator(),
        if (_models.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
            child: DropdownButtonFormField<String>(
              key: ValueKey(_model),
              initialValue: _model,
              isExpanded: true,
              decoration: const InputDecoration(labelText: '模型', isDense: true),
              items: [
                for (final model in _models)
                  DropdownMenuItem(
                    value: model.id,
                    child: Text(model.name, overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: _editable ? _changeModel : null,
            ),
          )
        else
          const Text('当前账号没有可用的文本模型'),
        Expanded(
          child: messages.isEmpty
              ? const Center(child: Text('发送后同步到鹏宝云端\n选择文件后将立即上传', textAlign: TextAlign.center))
              : ListView.builder(
                  controller: _scroll,
                  padding: const EdgeInsets.all(16),
                  itemCount: messages.length,
                  itemBuilder: (context, index) => _bubble(messages[index]),
                ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              _error!,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        if (_uploads.isNotEmpty) _tray(),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: turn != null
                ? Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (_busy && _cancel != null)
                        TextButton(onPressed: _stop, child: const Text('停止生成'))
                      else if (_busy)
                        Text(turn.complete ? '正在保存…' : '准备生成…')
                      else ...[
                        Text(turn.complete ? '待同步' : '生成未完成'),
                        TextButton(onPressed: _edit, child: Text(turn.complete ? '放弃' : '返回编辑')),
                        FilledButton(
                          onPressed: turn.complete ? () => _run(() => _save(branch: branch)) : _send,
                          child: Text(turn.complete ? (_conflict ? '保存为分支' : '重试保存') : '重新生成'),
                        ),
                      ],
                    ],
                  )
                : Row(
                    children: [
                      IconButton(
                        tooltip: '选择并上传文件',
                        onPressed: _editable && _uploads.length < maxAttachments ? _pick : null,
                        icon: const Icon(AppIcons.files),
                      ),
                      Expanded(
                        child: TextField(
                          controller: _prompt,
                          minLines: 1,
                          maxLines: 5,
                          enabled: _editable,
                          decoration: const InputDecoration(hintText: '给鹏宝发消息', border: OutlineInputBorder()),
                          onSubmitted: canSend ? (_) => _send() : null,
                        ),
                      ),
                      if (_cancel != null)
                        IconButton(onPressed: _stop, tooltip: '停止上传', icon: const Icon(AppIcons.stopGenerating))
                      else
                        IconButton.filled(
                          onPressed: canSend ? _send : null,
                          tooltip: '发送',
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
