part of 'pengbao_page.dart';

extension _PengbaoViews on _PengbaoPageState {
  Widget _loginView() => ListView(
    padding: const EdgeInsets.all(24),
    children: [
      const Center(child: _Bird(82)),
      const SizedBox(height: 24),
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
        ListTile(
          leading: Icon(_botMode ? AppIcons.bot : AppIcons.cloud),
          title: Text(_botMode ? 'Bot 历史 · ${_bots.selected.title}' : '云端会话'),
        ),
        if (rows.isEmpty) Padding(padding: const EdgeInsets.all(16), child: Text(_botMode ? '暂无本机对话' : '暂无云端会话')),
        Flexible(
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: rows.length,
            itemBuilder: (context, index) {
              final row = rows[index];
              return ListTile(
                selected: row.id == (_botMode ? _bots.current : _chat?.id),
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
            if (!user) const Padding(padding: EdgeInsets.only(bottom: 6), child: _Bird(22)),
            if (text.isNotEmpty)
              SelectableText(text, style: TextStyle(color: user ? colors.onPrimaryContainer : colors.onSurface)),
            if (!user && text.isNotEmpty)
              IconButton(
                tooltip: '朗读',
                onPressed: _busy || (_remote && _computer!.running) ? null : () => _readAloud(text),
                icon: const Icon(AppIcons.readAloud, size: 18),
              ),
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
    final turn = _botMode ? null : _turn;
    final selected = _botMode ? _botModel : _model;
    final send = _botMode ? _sendBot : _send;
    final branch = _conflict;
    final messages = _botMode
        ? [
            ..._bots.messages,
            if (_running != null) {'role': 'user', 'content': _running},
            if (_answer.isNotEmpty) {'role': 'assistant', 'content': _answer},
          ]
        : [
            for (final node in _chat?.path ?? const <CloudJson>[])
              if (turn == null || (node['id'] != turn.user['id'] && node['id'] != turn.assistant['id'])) node,
            if (turn != null) ...[turn.user, turn.assistant],
          ];
    final canSend = _editable && selected != null && (_botMode || _uploads.every((item) => item.file != null));
    return Column(
      children: [
        if (_busy) const LinearProgressIndicator(),
        if (_models.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
            child: DropdownButtonFormField<String>(
              key: ValueKey(selected),
              initialValue: selected,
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
              ? Center(
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const _Bird(58),
                        const SizedBox(height: 16),
                        Text(
                          _botMode
                              ? (_bots.main
                                    ? '鹏宝 · 主理 Bot\n可以帮你制定计划或查询 Bot 市场\n对话仅保存在本机，消息发送给所选模型'
                                    : '使用 Bot 的身份说明和只读文本技能\n对话仅保存在本机，消息发送给所选模型')
                              : '发送后同步到鹏宝云端\n选择文件后将立即上传',
                          textAlign: TextAlign.center,
                        ),
                      ],
                    ),
                  ),
                )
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
        if (_action != null) Text(_action!),
        if (!_botMode && _uploads.isNotEmpty) _tray(),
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
                        if (_voice != null) TextButton(onPressed: _voice!.cancel, child: const Text('停止朗读')),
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
                      _microphone(_botMode ? _botPrompt : _prompt, _editable),
                      if (!_botMode)
                        IconButton(
                          tooltip: '选择并上传文件',
                          onPressed: _editable && _uploads.length < maxAttachments ? _pick : null,
                          icon: const Icon(AppIcons.files),
                        ),
                      Expanded(
                        child: TextField(
                          controller: _botMode ? _botPrompt : _prompt,
                          minLines: 1,
                          maxLines: 5,
                          enabled: _editable,
                          decoration: InputDecoration(
                            hintText: _botMode ? '给 Bot 发消息' : '给鹏宝发消息',
                            border: const OutlineInputBorder(),
                          ),
                          onSubmitted: canSend ? (_) => send() : null,
                        ),
                      ),
                      if (_cancel != null)
                        IconButton(
                          onPressed: _stop,
                          tooltip: _botMode ? '停止生成' : '停止上传',
                          icon: const Icon(AppIcons.stopGenerating),
                        )
                      else
                        IconButton.filled(
                          onPressed: canSend ? send : null,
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
