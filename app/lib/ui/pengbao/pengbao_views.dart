part of 'pengbao_page.dart';

extension _PengbaoViews on _PengbaoWorkspaceState {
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
    final files = messageFiles(message);
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final file in files)
            Text('📎 ${file["name"] ?? file["id"] ?? "附件"}', maxLines: 2, overflow: TextOverflow.ellipsis),
          if (message['role'] == 'user')
            UserBubble(text: text)
          else if (text.isNotEmpty) ...[
            MarkdownBody(text: text, streaming: message['done'] == false, replyTypography: true),
            ReplyActionRow(
              text: () => text,
              onReadAloud: _busy || (_remote && _computer!.running)
                  ? null
                  : () => _readAloud(maskSecrets(text, mark: '')),
            ),
          ],
        ],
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

  Widget _pending(CloudTurn turn) {
    final branch = _conflict;
    return Wrap(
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
    );
  }

  Future<void> _modelsSheet() async {
    if (!_editable) return;
    final selected = await showAppSheet<String>(
      context,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('选择模型')),
            for (final model in _models)
              ListTile(
                title: Text(model.name),
                selected: model.id == (_botMode ? _botModel : _model),
                onTap: () => Navigator.pop(context, model.id),
              ),
          ],
        ),
      ),
    );
    if (mounted && selected != null) _changeModel(selected);
  }

  Widget _chatView(BuildContext context, VoidCallback menu) {
    final desk = _computer;
    final remote = _remote;
    final bot = _botMode;

    final turn = bot || remote ? null : _turn;
    final prompt = bot
        ? _botPrompt
        : remote
        ? _remotePrompt
        : _prompt;
    final selected = bot ? _botModel : _model;
    final messages = remote
        ? [
            ...desk!.messages,
            if (desk.partial.isNotEmpty) {'role': 'assistant', 'content': desk.partial},
          ]
        : bot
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
    final typing = ChatChrome.typingOf(context);
    final header = ChatChrome.headerHeightOf(context, typing: typing);
    final enabled = remote
        ? !_busy && !desk!.loading && !desk.running
        : _editable && selected != null && (bot || _uploads.every((item) => item.file != null));
    final history = remote ? _remoteHistory : _list;
    final label = remote
        ? desk!.device!.name
        : bot
        ? 'Bot · 本机历史'
        : '本机 · 鹏宝云端';
    final settings = ref.read(settingsProvider);
    return ChatChrome(
      edges: _edges,
      aside: typing,
      veiled: messages.isNotEmpty,
      header: ChatHeader(
        dshSession: false,
        backend: 'pengbao',
        title: bot
            ? _bots.selected.title
            : remote
            ? desk!.sessions.where((s) => s.sessionId == desk.active).firstOrNull?.title ?? '电脑会话'
            : _chat?.title ?? '鹏宝 AI',
        status: HeaderStatus(_ready ? StatusTone.ok : StatusTone.idle, label),
        onOpenDrawer: menu,
        onTitleTap: !_ready || !_editable ? null : history,
        onNewChat: _editable && messages.isNotEmpty ? () => _open(null) : null,
        scrolledUnder: _edges.scrolledUnder,
        trailing: remote || selected == null
            ? null
            : ModelChip.custom(
                label: _models.firstWhere((m) => m.id == selected).name,
                onTap: _modelsSheet,
                grouped: true,
              ),
      ),
      palette: const SizedBox.shrink(),
      body: Padding(
        padding: EdgeInsets.only(top: header, bottom: ChatLayout.overlap),
        child: messages.isEmpty
            ? Align(
                alignment: const Alignment(0, -0.25),
                child: SingleChildScrollView(
                  child: ChatEmptyState(
                    connected: true,
                    hero: const BrandMark(size: 60),
                    subtitle: remote
                        ? '使用电脑默认模型，工具审批请在电脑上完成'
                        : bot
                        ? '对话保存在本机，消息发送给所选模型'
                        : '会话同步到鹏宝云端，选取文件后立即上传',
                    options: Wrap(
                      alignment: WrapAlignment.center,
                      children: [
                        if (bot) ...[
                          QuietChip(label: '我的 Bot', icon: AppIcons.bot, onTap: _busy ? null : _chooseBot),
                          QuietChip(label: 'Bot 市场', icon: AppIcons.allFeatures, onTap: _busy ? null : _marketSheet),
                        ] else ...[
                          QuietChip(
                            label: remote ? desk!.device!.name : '本机',
                            icon: remote ? AppIcons.computer : AppIcons.thisPhone,
                            trailing: AppIcons.expand,
                            onTap: !_ready || _busy ? null : _devices,
                          ),
                          QuietChip(
                            label: 'Bot',
                            icon: AppIcons.bot,
                            onTap: !_ready || _busy ? null : () => _activate(true),
                          ),
                        ],
                        QuietChip(label: '历史会话', icon: AppIcons.history, onTap: !_ready || !_editable ? null : history),
                      ],
                    ),
                    tips: const ['从侧栏切换会话、Bot 和本机引擎', '语音输入和朗读使用网页端配置'],
                    suggestions: !settings.chatSuggestions
                        ? const []
                        : remote
                        ? defaultSuggestions
                        : const [
                            ChatSuggestion(AppIcons.tip, '整理思路', '帮我梳理下面的想法，提炼关键问题和下一步行动。'),
                            ChatSuggestion(AppIcons.code, '检查代码', '帮我检查这段代码，解释问题并给出修改建议。', tint: SuggestionTint.violet),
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
                    onSuggestion: (suggestion) => prompt.text = suggestion.prompt,
                  ),
                ),
              )
            : NotificationListener<ScrollNotification>(
                onNotification: (event) {
                  _edges.reportTop(event.metrics);
                  _edges.reportBottom(event.metrics);
                  return false;
                },
                child: ListView.builder(
                  controller: _scroll,
                  padding: const EdgeInsets.all(16),
                  itemCount: messages.length,
                  itemBuilder: (context, index) => _bubble(messages[index]),
                ),
              ),
      ),
      composer: [
        if (_busy || desk?.loading == true) const LinearProgressIndicator(),
        if ((remote ? desk!.problem ?? _error : _error) case final error?)
          Text(
            error,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        if (_action != null) Text(_action!),
        if (!_ready && !_busy) TextButton(onPressed: () => _run(_connect), child: const Text('重试连接')),
        if (!bot && desk?.pending == true)
          TextButton(onPressed: _busy ? null : _local, child: Text('等待 ${desk!.device!.name} 确认 · 保持本机')),
        if (!bot && desk?.pending != true && desk?.notice != null && !desk!.local && !remote && !_stayLocal)
          TextButton(onPressed: _busy ? null : _devices, child: Text(desk.notice!)),
        if (_ready && !remote && selected == null) const Text('当前账号没有可用的文本模型'),
        if (!remote && !bot && _uploads.isNotEmpty) _tray(),
        if (turn != null)
          _pending(turn)
        else
          Composer(
            key: ObjectKey(prompt),
            controller: prompt,
            connected: enabled || (remote && desk!.running),
            running: remote && desk!.running,
            hardwareEnterSends: settings.hardwareEnterSends,
            maxLines: Composer.linesFor(context),
            placeholder: remote
                ? '发给 ${desk!.device!.name}'
                : bot
                ? '给 Bot 发消息'
                : '给鹏宝发消息',
            onSend: remote
                ? () {
                    if (!enabled) return;
                    final draft = prompt.text;
                    unawaited(
                      desk!.send(draft.trim(), () {
                        if (mounted && prompt.text == draft) prompt.clear();
                      }),
                    );
                  }
                : bot
                ? _sendBot
                : _send,
            onStop: remote ? desk!.cancel : _stop,
            hasAttachments: !remote && !bot && _uploads.isNotEmpty,
            leading: !bot && !remote
                ? AttachButton(onPressed: _ready && _editable && _uploads.length < maxAttachments ? _pick : null)
                : null,
            accessory: _cancel == null
                ? _microphone(prompt, _editable && (!remote || enabled))
                : IconButton(onPressed: _stop, tooltip: bot ? '停止生成' : '停止上传', icon: const Icon(AppIcons.stop)),
          ),
      ],
    );
  }
}
