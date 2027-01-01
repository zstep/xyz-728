// Creation studio on the phone: natural-language draft (local template rules),
// explicit conversation excerpt extraction, scoped library knowledge selection,
// read-only dry run and confirmed save (desktop create-bot, cloud market publish
// or cloud conversation distillation). Only user-confirmed rules and titles of
// selected allowed materials leave the phone; raw conversations, credentials and
// local paths never do.

import 'dart:async';

import 'package:flutter/material.dart';

import '../../pengbao/pengbao_bot_package.dart';
import '../../pengbao/pengbao_service.dart';
import '../../pengbao/pengbao_work.dart';
import '../../pengbao/pengbao_work_controller.dart';
import '../common/app_sheet.dart';
import '../common/sheet_title_bar.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'pengbao_library_preview.dart';
import 'pengbao_widgets.dart';

class StudioSeed {
  const StudioSeed({
    this.source = 'blank',
    this.sentence = '',
    this.excerpts = const [],
    this.extracted,
    this.chatId,
    this.sessionId,
    this.initialName,
  });

  final String source;
  final String sentence;
  final List<ConversationExcerpt> excerpts;
  final ExtractedWorkDraft? extracted;
  final String? chatId;
  final String? sessionId;
  final String? initialName;

  bool get cloudConversation => chatId != null && chatId!.isNotEmpty;
  bool get conversation => source == 'conversation' || cloudConversation;
}

class StudioKnowledge {
  const StudioKnowledge({
    required this.key,
    required this.title,
    required this.scope,
    required this.manageable,
    this.metadata = const {},
  });

  final String key;
  final String title;
  final KnowledgeScope scope;
  final bool manageable;
  final Map<String, dynamic> metadata;

  String get permissionLabel => manageable ? '可管理' : '可引用';

  DraftKnowledge toDraft() => DraftKnowledge(
    scope: scope == KnowledgeScope.team || scope == KnowledgeScope.project ? KnowledgeScope.team : KnowledgeScope.personal,
    kind: 'note',
    title: title,
  );

  Map<String, List<String>> get materialIds {
    final out = <String, List<String>>{};
    void add(String bucket, Object? value) {
      if (value is String && value.trim().isNotEmpty) {
        out.putIfAbsent(bucket, () => []).add(value.trim());
      }
    }
    add('knowledgeIds', metadata['knowledge_id'] ?? metadata['openwebui_knowledge_id']);
    add('fileIds', metadata['file_id'] ?? metadata['openwebui_file_id']);
    add('webpageIds', metadata['webpage_id'] ?? metadata['openwebui_webpage_id']);
    add('folderIds', metadata['folder_id'] ?? metadata['openwebui_folder_id']);
    return out;
  }
}

class _PickedKnowledge {
  const _PickedKnowledge({required this.item, required this.scope});
  final LibraryItem item;
  final KnowledgeScope scope;
}

KnowledgeScope _scopeOfLibraryItem(LibraryItem item) {
  final kind = item.spaceKind.toLowerCase();
  if (kind.contains('project') || (item.metadata['project_id'] is String && (item.metadata['project_id'] as String).isNotEmpty)) return KnowledgeScope.project;
  if (kind.contains('team')) return KnowledgeScope.team;
  return KnowledgeScope.personal;
}

Future<List<StudioKnowledge>?> showStudioKnowledgePicker(
  BuildContext context,
  PengbaoCloud cloud, {
  List<StudioKnowledge> selected = const [],
}) {
  return showAppSheet<List<StudioKnowledge>>(
    context,
    isScrollControlled: true,
    builder: (sheet) => _KnowledgePickerSheet(cloud: cloud, initial: selected),
  );
}

class _KnowledgePickerSheet extends StatefulWidget {
  const _KnowledgePickerSheet({required this.cloud, required this.initial});
  final PengbaoCloud cloud;
  final List<StudioKnowledge> initial;
  @override
  State<_KnowledgePickerSheet> createState() => _KnowledgePickerSheetState();
}

class _KnowledgePickerSheetState extends State<_KnowledgePickerSheet> {
  final _picked = <String, StudioKnowledge>{};
  List<_PickedKnowledge> _items = const [];
  bool _loading = true;
  String? _problem;

  @override
  void initState() {
    super.initState();
    for (final item in widget.initial) {
      _picked[item.key] = item;
    }
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _problem = null;
    });
    try {
      final results = await Future.wait([
        widget.cloud.fetchLibrary(section: LibrarySection.mine),
        widget.cloud.fetchLibrary(section: LibrarySection.team),
      ]);
      if (!mounted) return;
      final seen = <String>{};
      final rows = <_PickedKnowledge>[];
      for (final list in results) {
        for (final item in list) {
          if (item.isSet || item.local) continue;
          final key = '${item.key}:${item.spaceId}';
          if (!seen.add(key)) continue;
          rows.add(_PickedKnowledge(item: item, scope: _scopeOfLibraryItem(item)));
        }
      }
      setState(() {
        _items = rows;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _problem = libraryError(error);
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return SafeArea(
      top: false,
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.78,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SheetTitleBar('选择资料'),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
              child: Text('只显示你有权引用的个人、项目和团队资料；引用仅用于当前草稿，不等同于桌面访问授权。本机原件与个人记忆不会随 Bot 发布或上云。', style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
            ),
            if (_loading) const Expanded(child: Center(child: CircularProgressIndicator(strokeWidth: 2))),
            if (_problem != null)
              Expanded(
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_problem!, textAlign: TextAlign.center),
                        const SizedBox(height: 8),
                        TextButton(onPressed: _load, child: const Text('重试')),
                      ],
                    ),
                  ),
                ),
              ),
            if (!_loading && _problem == null)
              Expanded(
                child: _items.isEmpty
                    ? Center(child: Text('暂无可引用的资料', style: theme.textTheme.bodyMedium?.copyWith(color: colors.textTertiary)))
                    : ListView(
                        children: [
                          for (final row in _items)
                            CheckboxListTile(
                              key: ValueKey('studio-knowledge-${row.item.key}'),
                              value: _picked.containsKey('${row.item.key}:${row.item.spaceId}'),
                              title: Text(row.item.title, maxLines: 2, overflow: TextOverflow.ellipsis),
                              subtitle: Text(
                                '${row.scope.label} · ${row.item.manageable ? '可管理' : '可引用'} · ${row.item.spaceName.isEmpty ? '资料库' : row.item.spaceName}',
                                style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
                              ),
                              onChanged: (on) => setState(() {
                                final key = '${row.item.key}:${row.item.spaceId}';
                                if (on == true) {
                                  _picked[key] = StudioKnowledge(
                                    key: key,
                                    title: row.item.title,
                                    scope: row.scope,
                                    manageable: row.item.manageable,
                                    metadata: row.item.metadata,
                                  );
                                } else {
                                  _picked.remove(key);
                                }
                              }),
                            ),
                        ],
                      ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 10),
              child: FilledButton(
                key: const ValueKey('studio-knowledge-confirm'),
                onPressed: () => Navigator.pop(context, _picked.values.toList()),
                child: Text('使用所选资料（${_picked.length}）'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Future<List<ConversationExcerpt>?> showConversationPicker(
  BuildContext context,
  List<({String? id, String? messageId, String role, String text, DateTime? time})> messages, {
  String title = '选择要提炼的片段',
}) {
  return showAppSheet<List<ConversationExcerpt>>(
    context,
    isScrollControlled: true,
    builder: (sheet) => _ConversationPicker(messages: messages, title: title),
  );
}

class _ConversationPicker extends StatefulWidget {
  const _ConversationPicker({required this.messages, required this.title});
  final List<({String? id, String? messageId, String role, String text, DateTime? time})> messages;
  final String title;
  @override
  State<_ConversationPicker> createState() => _ConversationPickerState();
}

class _ConversationPickerState extends State<_ConversationPicker> {
  final _picked = <int>{};

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return SafeArea(
      top: false,
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.78,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SheetTitleBar(widget.title),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
              child: Text('只有勾选的片段会用于提炼规则，不会上传或复制整段对话、凭据。', style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
            ),
            Expanded(
              child: widget.messages.isEmpty
                  ? Center(child: Text('当前对话暂无可提炼的消息', style: theme.textTheme.bodyMedium?.copyWith(color: colors.textTertiary)))
                  : ListView.builder(
                      itemCount: widget.messages.length,
                      itemBuilder: (context, index) {
                        final item = widget.messages[index];
                        return CheckboxListTile(
                          key: ValueKey('excerpt-$index'),
                          value: _picked.contains(index),
                          title: Text(item.role == 'user' ? '我' : '助手', style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
                          subtitle: Text(item.text, maxLines: 4, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall),
                          onChanged: (on) => setState(() {
                            if (on == true) {
                              _picked.add(index);
                            } else {
                              _picked.remove(index);
                            }
                          }),
                        );
                      },
                    ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 10),
              child: FilledButton(
                key: const ValueKey('excerpt-confirm'),
                onPressed: _picked.isEmpty
                    ? null
                    : () => Navigator.pop(context, [
                        for (final index in _picked.toList()..sort())
                          ConversationExcerpt(
                            id: widget.messages[index].id,
                            messageId: widget.messages[index].messageId,
                            role: widget.messages[index].role,
                            text: widget.messages[index].text,
                          ),
                      ]),
                child: Text('用所选片段提炼（${_picked.length}）'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> showPengbaoStudio(
  BuildContext context, {
  required PengbaoCloud cloud,
  PengbaoWorkController? work,
  StudioSeed seed = const StudioSeed(),
  List<PengbaoModel> models = const [],
}) {
  return showAppSheet<void>(
    context,
    isScrollControlled: true,
    builder: (sheet) => _StudioSheet(cloud: cloud, work: work, seed: seed, models: models),
  );
}

class _StudioSheet extends StatefulWidget {
  const _StudioSheet({required this.cloud, this.work, required this.seed, required this.models});
  final PengbaoCloud cloud;
  final PengbaoWorkController? work;
  final StudioSeed seed;
  final List<PengbaoModel> models;
  @override
  State<_StudioSheet> createState() => _StudioSheetState();
}

class _StudioSheetState extends State<_StudioSheet> {
  final _sentence = TextEditingController();
  final _name = TextEditingController();
  final _role = TextEditingController();
  final _rules = TextEditingController();
  final _sample = TextEditingController();
  BotDraft? _draft;
  DraftDryRun? _dryRun;
  List<StudioKnowledge> _knowledge = const [];
  String? _notice;
  String? _problem;
  bool _busy = false;
  String? _model;
  bool _editing = false;

  @override
  void initState() {
    super.initState();
    final seed = widget.seed;
    if (seed.extracted != null) {
      _applyDraft(seed.extracted!.draft, notice: seed.extracted!.notices.join(' '));
      _rules.text = seed.extracted!.rules.join('\n');
    } else if (seed.sentence.trim().isNotEmpty) {
      _sentence.text = seed.sentence;
      _generate();
    } else if (seed.initialName != null) {
      _name.text = seed.initialName!;
    }
  }

  @override
  void dispose() {
    _sentence.dispose();
    _name.dispose();
    _role.dispose();
    _rules.dispose();
    _sample.dispose();
    super.dispose();
  }

  void _applyDraft(BotDraft draft, {String? notice}) {
    _draft = draft;
    _name.text = draft.name;
    _role.text = draft.role;
    if (_model == null && widget.models.isNotEmpty) _model = widget.models.first.id;
    _notice = notice;
    _dryRun = null;
    _problem = null;
  }

  void _generate() {
    final sentence = _sentence.text.trim();
    if (sentence.isEmpty) {
      setState(() => _problem = '请先用一句话描述要做的工作');
      return;
    }
    try {
      final draft = localBotDraft(sentence);
      setState(() => _applyDraft(draft, notice: '已按本机模板生成草稿，可编辑后试跑'));
    } on Object catch (error) {
      setState(() => _problem = error is WorkFailure ? error.message : '$error');
    }
  }

  BotDraft? _currentDraft() {
    final base = _draft;
    if (base == null) return null;
    final name = _name.text.trim();
    final role = _role.text.trim();
    if (name.isEmpty || role.isEmpty) {
      setState(() => _problem = '请填写名称和角色');
      return null;
    }
    final rules = _rules.text.split(RegExp(r'\r?\n')).map((line) => line.trim()).where((line) => line.isNotEmpty).take(20).toList();
    final next = base.copyWith(
      name: name,
      role: role,
      rules: rules,
      knowledge: [for (final item in _knowledge) item.toDraft()],
    );
    return next.copyWith(instructions: buildDraftInstructions(next));
  }

  Future<void> _pickKnowledge() async {
    final picked = await showStudioKnowledgePicker(context, widget.cloud, selected: _knowledge);
    if (!mounted || picked == null) return;
    setState(() {
      _knowledge = picked;
      _dryRun = null;
    });
  }

  void _dryRunNow() {
    final draft = _currentDraft();
    if (draft == null) return;
    try {
      final result = localDryRunDraft(draft, sampleInput: _sample.text);
      setState(() {
        _dryRun = result;
        _problem = null;
      });
    } on Object catch (error) {
      setState(() => _problem = error is WorkFailure ? error.message : '$error');
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      await action();
    } on WorkFailure catch (error) {
      if (mounted) setState(() => _problem = error.message);
    } on PengbaoFailure catch (error) {
      if (mounted) setState(() => _problem = error.message);
    } on Object catch (error) {
      if (mounted) setState(() => _problem = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveDesktop() async {
    final draft = _currentDraft();
    if (draft == null) return;
    await _run(() async {
      final work = widget.work;
      if (work == null) throw const WorkFailure('请从 Bots 页保存到电脑');
      final outcome = await work.createBotViaHost(draft, model: work.host.team?.defaultModel);
      if (!outcome.ok) throw WorkFailure(outcome.message ?? '保存失败');
      if (!mounted) return;
      showPengbaoBrief(
        context,
        _knowledge.isEmpty ? (outcome.message ?? '已在电脑端创建 Bot') : '${outcome.message ?? '已在电脑端创建 Bot'}；所选资料仅写入说明，未授予桌面访问权限',
      );
      Navigator.pop(context);
    });
  }

  Future<void> _distillCloud() async {
    final draft = _currentDraft();
    final chatId = widget.seed.chatId;
    if (draft == null || chatId == null) return;
    final rules = _rules.text.split(RegExp(r'\r?\n')).map((line) => line.trim()).where((line) => line.isNotEmpty).toList();
    if (rules.isEmpty) {
      setState(() => _problem = '请至少保留一条确认的规则');
      return;
    }
    final messageIds = [for (final item in widget.seed.excerpts) if (item.messageId != null) item.messageId!];
    if (messageIds.length > 10) {
      setState(() => _problem = '云端提炼最多选择 10 条对话片段，请返回重新选择');
      return;
    }
    await _run(() async {
      final materials = <String, List<String>>{};
      for (final item in _knowledge) {
        for (final entry in item.materialIds.entries) {
          materials.putIfAbsent(entry.key, () => []).addAll(entry.value);
        }
      }
      final unmapped = _knowledge.where((item) => item.materialIds.isEmpty).length;
      final result = await widget.cloud.distillCloudChat(
        chatId: chatId,
        rules: rules,
        confirm: true,
        messageIds: messageIds,
        materials: materials,
        name: draft.name,
        description: draft.sentence,
        modelId: _model,
      );
      if (!mounted) return;
      if (result == null) {
        setState(() => _problem = '当前服务端尚未提供云端提炼接口，可改用电脑端保存或发布到团队市场');
        return;
      }
      showPengbaoBrief(
        context,
        unmapped > 0
            ? '已创建云端 Bot（$unmapped 项所选资料未映射为云端资源，仅发送了已映射资料与规则）'
            : '已创建云端 Bot，原会话未被复制',
      );
      Navigator.pop(context);
    });
  }

  Future<void> _publish() async {
    final draft = _currentDraft();
    if (draft == null) return;
    await _run(() async {
      final audience = await widget.cloud.marketAudience();
      if (!mounted) return;
      final spec = await showAppSheet<({String scope, String? teamId, String version, String title, String description})>(
        context,
        isScrollControlled: true,
        builder: (sheet) => _PublishSheet(audience: audience, draft: draft),
      );
      if (!mounted || spec == null) return;
      final clean = draft.publishable();
      final built = buildBotPackage(clean, version: spec.version, title: spec.title, description: spec.description);
      final outcome = await widget.cloud.publishMarketBot(
        packageBase64: built.base64,
        packageSha256: built.sha256Hex,
        packageId: built.packageId,
        version: built.version,
        scope: spec.scope,
        teamId: spec.teamId,
        title: spec.title.trim(),
        descriptionZh: spec.description.trim(),
        descriptionEn: spec.description.trim(),
        category: built.manifest['category'] as String?,
      );
      if (!mounted) return;
      showPengbaoBrief(context, '已发布到团队市场 v${outcome.version}${outcome.status.isEmpty ? '' : ' · ${outcome.status}'}');
      Navigator.pop(context);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final draft = _draft;
    final seed = widget.seed;
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              SheetTitleBar(seed.conversation ? '从对话提炼 Bot' : '创建 Bot'),
              if (!seed.conversation)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          key: const ValueKey('studio-sentence'),
                          controller: _sentence,
                          decoration: const InputDecoration(labelText: '用一句话描述要做的工作', hintText: '例如：每天帮我巡检退款，异常时提醒'),
                          onSubmitted: (_) => _generate(),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        key: const ValueKey('studio-generate'),
                        onPressed: _busy ? null : _generate,
                        child: const Text('生成草稿'),
                      ),
                    ],
                  ),
                ),
              if (draft != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (_notice != null)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Text(_notice!, style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
                        ),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              key: const ValueKey('studio-name'),
                              controller: _name,
                              decoration: const InputDecoration(labelText: '名称'),
                              onChanged: (_) => setState(() => _dryRun = null),
                            ),
                          ),
                          const SizedBox(width: 8),
                          SizedBox(
                            width: 120,
                            child: TextField(
                              key: const ValueKey('studio-role'),
                              controller: _role,
                              decoration: const InputDecoration(labelText: '角色'),
                              onChanged: (_) => setState(() => _dryRun = null),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text('职责', style: theme.textTheme.labelMedium),
                      for (final item in draft.responsibilities) Text('· $item', style: theme.textTheme.bodySmall),
                      const SizedBox(height: 6),
                      Text('工作步骤', style: theme.textTheme.labelMedium),
                      for (var i = 0; i < draft.steps.length; i++)
                        Text('${i + 1}. ${draft.steps[i]}', style: theme.textTheme.bodySmall),
                      const SizedBox(height: 6),
                      Text('交付与边界', style: theme.textTheme.labelMedium),
                      Text(
                        '交付：${draft.deliverables.join('、')}\n权限：${draft.permissionNotes.join('；')}',
                        style: theme.textTheme.bodySmall,
                      ),
                      if (seed.conversation) ...[
                        const SizedBox(height: 8),
                        Text('确认的规则（每行一条，仅来自你勾选的片段）', style: theme.textTheme.labelMedium),
                        const SizedBox(height: 4),
                        TextField(
                          key: const ValueKey('studio-rules'),
                          controller: _rules,
                          maxLines: 4,
                          decoration: const InputDecoration(border: OutlineInputBorder(), isDense: true),
                          onChanged: (_) => setState(() => _dryRun = null),
                        ),
                      ],
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Text('引用资料', style: theme.textTheme.labelMedium),
                          const SizedBox(width: 8),
                          TextButton.icon(
                            key: const ValueKey('studio-pick-knowledge'),
                            onPressed: _busy ? null : _pickKnowledge,
                            icon: const Icon(AppIcons.files, size: 16),
                            label: const Text('选择资料'),
                          ),
                        ],
                      ),
                      if (_knowledge.isEmpty)
                        Text('未引用资料（可引用个人/项目/团队资料，本机原件不会上传）', style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary))
                      else
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final item in _knowledge)
                              InputChip(
                                key: ValueKey('studio-knowledge-chip-${item.key}'),
                                label: Text('${item.scope.label} · ${item.title} · ${item.permissionLabel}'),
                                onDeleted: _busy ? null : () => setState(() {
                                  _knowledge = _knowledge.where((row) => row.key != item.key).toList();
                                  _dryRun = null;
                                }),
                              ),
                          ],
                        ),
                      if (_knowledge.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            '所选资料仅作为创建草稿的引用说明；保存到电脑走 create-bot，不会自动在桌面端授予这些资料的访问权限。',
                            key: const ValueKey('studio-knowledge-note'),
                            style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
                          ),
                        ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              key: const ValueKey('studio-sample'),
                              controller: _sample,
                              decoration: const InputDecoration(labelText: '试跑样例（可选）', isDense: true),
                            ),
                          ),
                          const SizedBox(width: 8),
                          OutlinedButton(
                            key: const ValueKey('studio-dry-run'),
                            onPressed: _busy ? null : _dryRunNow,
                            child: const Text('试跑'),
                          ),
                        ],
                      ),
                      if (_dryRun != null) _DryRunCard(result: _dryRun!),
                      if (_busy) const Padding(padding: EdgeInsets.symmetric(vertical: 8), child: Center(child: CircularProgressIndicator(strokeWidth: 2))),
                      if (_problem != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(_problem!, style: TextStyle(color: colors.danger)),
                        ),
                      if (seed.cloudConversation && widget.models.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: DropdownButtonFormField<String>(
                            initialValue: _model,
                            decoration: const InputDecoration(labelText: '云端试跑模型'),
                            items: [
                              for (final model in widget.models)
                                DropdownMenuItem(value: model.id, child: Text(model.name.isEmpty ? model.id : model.name)),
                            ],
                            onChanged: (value) => setState(() => _model = value),
                          ),
                        ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          if (seed.cloudConversation)
                            FilledButton(
                              key: const ValueKey('studio-save-cloud'),
                              onPressed: _busy ? null : _distillCloud,
                              child: const Text('确认并提炼为云端 Bot'),
                            ),
                          if (widget.work != null && widget.work!.host.ready && !widget.work!.host.readOnly)
                            FilledButton(
                              key: const ValueKey('studio-save-desktop'),
                              onPressed: _busy ? null : _saveDesktop,
                              child: const Text('确认保存到电脑'),
                            ),
                          OutlinedButton(
                            key: const ValueKey('studio-publish'),
                            onPressed: _busy ? null : _publish,
                            child: const Text('发布到团队市场'),
                          ),
                          TextButton(
                            key: const ValueKey('studio-edit-toggle'),
                            onPressed: () => setState(() => _editing = !_editing),
                            child: Text(_editing ? '收起' : '高级'),
                          ),
                        ],
                      ),
                      if (_editing)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(
                            '高级设置：桌面端模型/思考等级由电脑端决定；云端试跑模型可在提炼时选择。不包含个人记忆、凭据或本机路径。',
                            style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
                          ),
                        ),
                    ],
                  ),
                ),
              if (draft == null && seed.conversation && widget.seed.excerpts.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text('未生成草稿：请返回重新选择片段', textAlign: TextAlign.center, style: theme.textTheme.bodyMedium),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DryRunCard extends StatelessWidget {
  const _DryRunCard({required this.result});
  final DraftDryRun result;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return Card(
      key: const ValueKey('studio-dry-run-result'),
      margin: const EdgeInsets.only(top: 10),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(AppIcons.play, size: 16),
                const SizedBox(width: 6),
                Text('只读试跑', style: theme.textTheme.titleSmall),
                const Spacer(),
                Text('未创建 · 未保存', style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
              ],
            ),
            if (result.preview.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(result.preview, style: theme.textTheme.bodySmall),
            ],
            for (var i = 0; i < result.plan.length; i++)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('${i + 1}. ${result.plan[i].title}', style: theme.textTheme.bodySmall),
              ),
            if (result.knowledgeRefs.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text('草稿引用（仅说明，不授予访问）：${result.knowledgeRefs.join('、')}', style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
              ),
            for (final check in result.checks)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text('${check.ok ? '✓' : '✗'} ${check.note}', style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
              ),
            for (final notice in result.notices)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(notice, style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
              ),
          ],
        ),
      ),
    );
  }
}

class _PublishSheet extends StatefulWidget {
  const _PublishSheet({required this.audience, required this.draft});
  final MarketAudience audience;
  final BotDraft draft;
  @override
  State<_PublishSheet> createState() => _PublishSheetState();
}

class _PublishSheetState extends State<_PublishSheet> {
  late final _title = TextEditingController(text: widget.draft.name);
  late final _description = TextEditingController(text: widget.draft.sentence.isEmpty ? '${widget.draft.name}：${widget.draft.role}' : widget.draft.sentence);
  final _version = TextEditingController(text: '1.0.0');
  String _scope = 'team';
  String? _teamId;

  @override
  void initState() {
    super.initState();
    _teamId = widget.audience.teams.firstOrNull?.id;
    if (!widget.audience.canPublishTeam && widget.audience.canPublishEnterprise) _scope = 'enterprise';
  }

  @override
  void dispose() {
    _title.dispose();
    _description.dispose();
    _version.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final teams = widget.audience.teams;
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom + 16),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              const SheetTitleBar('发布到团队市场'),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (widget.audience.canPublishEnterprise)
                      SegmentedButton<String>(
                        segments: const [
                          ButtonSegment(value: 'team', label: Text('团队')),
                          ButtonSegment(value: 'enterprise', label: Text('企业')),
                        ],
                        selected: {_scope},
                        onSelectionChanged: (value) => setState(() => _scope = value.first),
                      )
                    else if (!widget.audience.canPublishTeam)
                      Text('当前账号没有发布范围', style: TextStyle(color: colors.danger)),
                    if (_scope == 'team') ...[
                      const SizedBox(height: 8),
                      if (teams.isEmpty)
                        Text('当前账号未加入任何团队，无法发布到团队', style: TextStyle(color: colors.danger))
                      else
                        DropdownButtonFormField<String>(
                          key: const ValueKey('publish-team'),
                          initialValue: _teamId,
                          decoration: const InputDecoration(labelText: '发布团队'),
                          items: [for (final team in teams) DropdownMenuItem(value: team.id, child: Text(team.name.isEmpty ? team.id : team.name))],
                          onChanged: (value) => setState(() => _teamId = value),
                        ),
                    ],
                    const SizedBox(height: 8),
                    TextField(key: const ValueKey('publish-title'), controller: _title, decoration: const InputDecoration(labelText: '展示名称')),
                    const SizedBox(height: 8),
                    TextField(key: const ValueKey('publish-version'), controller: _version, decoration: const InputDecoration(labelText: '版本（SemVer）')),
                    const SizedBox(height: 8),
                    TextField(key: const ValueKey('publish-description'), controller: _description, maxLines: 2, decoration: const InputDecoration(labelText: '简介')),
                    const SizedBox(height: 8),
                    Text('只发布确认的规则与团队资料标题；个人记忆、本机路径、凭据和源会话不会进入市场包。', style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 6, 20, 6),
                child: FilledButton(
                  key: const ValueKey('publish-confirm'),
                  onPressed: () {
                    final title = _title.text.trim();
                    final description = _description.text.trim();
                    final version = _version.text.trim();
                    if (title.isEmpty || description.isEmpty) return;
                    if (_scope == 'team' && (_teamId == null || _teamId!.isEmpty)) return;
                    Navigator.pop(context, (
                      scope: _scope,
                      teamId: _scope == 'team' ? _teamId : null,
                      version: version.isEmpty ? '1.0.0' : version,
                      title: title,
                      description: description,
                    ));
                  },
                  child: const Text('确认发布'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Error helper shared with library screens.
String studioError(Object error) => error is PengbaoFailure ? error.message : (error is WorkFailure ? error.message : '操作未完成，请重试');
