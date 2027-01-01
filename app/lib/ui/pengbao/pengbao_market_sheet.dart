// Team market on the phone: catalog with source/recommendation/reviews and
// update hints, personal phone copy vs cloud personal copy vs team-shared
// instance, favorites, reviews, official templates (try/use), installed copies
// with update checks and published entries. Newer cloud endpoints are probed
// on demand; an older server reports its limit instead of faking success.

import 'dart:async';

import 'package:flutter/material.dart';

import '../../pengbao/pengbao_service.dart';
import '../../pengbao/pengbao_work.dart';
import '../../pengbao/pengbao_work_controller.dart';
import '../common/app_dialog.dart';
import '../common/app_sheet.dart';
import '../common/sheet_title_bar.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'pengbao_studio_sheet.dart';

Future<void> showPengbaoMarketSheet(
  BuildContext context, {
  required PengbaoCloud cloud,
  required BotWorkspace workspace,
  required PengbaoWorkController work,
  required List<PengbaoModel> models,
  required Future<bool> Function(MarketBot bot) onUsePhone,
  bool templatesFirst = false,
}) {
  return showAppSheet<void>(
    context,
    isScrollControlled: true,
    builder: (sheet) => _MarketCatalog(
      cloud: cloud,
      workspace: workspace,
      work: work,
      models: models,
      onUsePhone: onUsePhone,
      templatesFirst: templatesFirst,
    ),
  );
}

String _timeLabel(DateTime? time) => workTimeLabel(time);

class _MarketCatalog extends StatefulWidget {
  const _MarketCatalog({
    required this.cloud,
    required this.workspace,
    required this.work,
    required this.models,
    required this.onUsePhone,
    required this.templatesFirst,
  });
  final PengbaoCloud cloud;
  final BotWorkspace workspace;
  final PengbaoWorkController work;
  final List<PengbaoModel> models;
  final Future<bool> Function(MarketBot bot) onUsePhone;
  final bool templatesFirst;

  @override
  State<_MarketCatalog> createState() => _MarketCatalogState();
}

class _MarketCatalogState extends State<_MarketCatalog> {
  List<MarketBot>? _bots;
  String? _problem;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _problem = null;
    });
    try {
      final rows = await widget.cloud.market();
      if (!mounted) return;
      setState(() {
        _bots = rows;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _problem = error is PengbaoFailure ? error.message : 'Bot 市场暂时不可用，请检查网络后重试';
        _loading = false;
      });
    }
  }

  String? _phoneVersion(String botId) {
    final match = widget.workspace.choices.where((item) => item.id == botId).firstOrNull;
    return match?.version;
  }

  Future<void> _open(MarketBot bot) async {
    final used = await showAppSheet<bool>(
      context,
      isScrollControlled: true,
      builder: (sheet) => _MarketDetail(
        cloud: widget.cloud,
        workspace: widget.workspace,
        work: widget.work,
        models: widget.models,
        bot: bot,
        installedVersion: _phoneVersion(bot.id),
        onUsePhone: widget.onUsePhone,
      ),
    );
    if (!mounted) return;
    if (used == true) {
      Navigator.pop(context);
      return;
    }
    unawaited(_load());
  }

  Future<void> _openTemplates() => showAppSheet<void>(
    context,
    isScrollControlled: true,
    builder: (sheet) => _TemplateSheet(cloud: widget.cloud, workspace: widget.workspace, work: widget.work, models: widget.models, onUsePhone: widget.onUsePhone),
  );

  Future<void> _openInstalls() => showAppSheet<void>(
    context,
    isScrollControlled: true,
    builder: (sheet) => _InstallsSheet(cloud: widget.cloud),
  );

  Future<void> _openManaged() => showAppSheet<void>(
    context,
    isScrollControlled: true,
    builder: (sheet) => _ManagedSheet(cloud: widget.cloud),
  );

  Future<void> _openPublish() => showPengbaoStudio(context, cloud: widget.cloud, work: widget.work, models: widget.models);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final rows = _bots;
    return SafeArea(
      top: false,
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.82,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(0, 4, 8, 0),
              child: Row(
                children: [
                  const Expanded(child: SheetTitleBar('Bot 市场')),
                  IconButton(
                    key: const ValueKey('market-refresh'),
                    tooltip: '刷新市场',
                    onPressed: _loading ? null : _load,
                    icon: const Icon(AppIcons.refresh, size: 19),
                  ),
                ],
              ),
            ),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Row(
                children: [
                  ActionChip(
                    key: const ValueKey('market-templates-open'),
                    avatar: const Icon(AppIcons.article, size: 16),
                    label: const Text('官方模板'),
                    onPressed: _openTemplates,
                  ),
                  const SizedBox(width: 6),
                  ActionChip(
                    key: const ValueKey('market-installs-open'),
                    avatar: const Icon(AppIcons.cloud, size: 16),
                    label: const Text('我的副本'),
                    onPressed: _openInstalls,
                  ),
                  const SizedBox(width: 6),
                  ActionChip(
                    key: const ValueKey('market-manage-open'),
                    avatar: const Icon(AppIcons.uploadToHost, size: 16),
                    label: const Text('我发布的'),
                    onPressed: _openManaged,
                  ),
                  const SizedBox(width: 6),
                  ActionChip(
                    key: const ValueKey('market-publish-open'),
                    avatar: const Icon(AppIcons.add, size: 16),
                    label: const Text('发布 Bot'),
                    onPressed: _openPublish,
                  ),
                ],
              ),
            ),
            if (_loading) const Expanded(child: Center(child: CircularProgressIndicator(strokeWidth: 2))),
            if (!_loading && _problem != null)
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
                child: rows == null || rows.isEmpty
                    ? Center(child: Text('暂无可见 Bot', style: theme.textTheme.bodyMedium?.copyWith(color: colors.textTertiary)))
                    : ListView.builder(
                        padding: const EdgeInsets.only(bottom: 20),
                        itemCount: rows.length,
                        itemBuilder: (context, index) {
                          final bot = rows[index];
                          final installed = _phoneVersion(bot.id);
                          final update = bot.updateAvailableFrom(installed);
                          return ListTile(
                            key: ValueKey('market-bot-${bot.id}'),
                            leading: Icon(bot.recommended ? AppIcons.favoriteActive : AppIcons.bot, size: 22),
                            title: Row(
                              children: [
                                Flexible(child: Text(bot.title, maxLines: 1, overflow: TextOverflow.ellipsis)),
                                if (bot.recommended) ...[
                                  const SizedBox(width: 6),
                                  _Tag(label: bot.recommendedNote ?? '推荐'),
                                ],
                              ],
                            ),
                            subtitle: Text(
                              '${bot.sourceLabel}${bot.teamSource ? ' · ${bot.source}' : ''} · v${bot.version} · ${bot.description}',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing: Text(
                              bot.desktopOnly
                                  ? '含桌面能力'
                                  : update
                                  ? '可更新'
                                  : installed != null
                                  ? '已选用'
                                  : '详情',
                              style: theme.textTheme.labelSmall?.copyWith(color: update ? theme.colorScheme.primary : colors.textTertiary),
                            ),
                            onTap: () => unawaited(_open(bot)),
                          );
                        },
                      ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag({required this.label, this.color});
  final String label;
  final Color? color;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tint = color ?? theme.colorScheme.primary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(color: tint.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(6)),
      child: Text(label, style: theme.textTheme.labelSmall?.copyWith(color: tint)),
    );
  }
}

class _MarketDetail extends StatefulWidget {
  const _MarketDetail({
    required this.cloud,
    required this.workspace,
    required this.work,
    required this.models,
    required this.bot,
    required this.installedVersion,
    required this.onUsePhone,
  });
  final PengbaoCloud cloud;
  final BotWorkspace workspace;
  final PengbaoWorkController work;
  final List<PengbaoModel> models;
  final MarketBot bot;
  final String? installedVersion;
  final Future<bool> Function(MarketBot bot) onUsePhone;

  @override
  State<_MarketDetail> createState() => _MarketDetailState();
}

class _MarketDetailState extends State<_MarketDetail> {
  bool _busy = false;
  bool _favorited = false;
  String? _note;

  @override
  void initState() {
    super.initState();
    _favorited = widget.bot.favorited;
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _note = null;
    });
    try {
      await action();
    } on PengbaoFailure catch (error) {
      if (mounted) setState(() => _note = error.message);
    } on WorkFailure catch (error) {
      if (mounted) setState(() => _note = error.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _usePhone() async {
    if (_busy) return;
    final callback = widget.onUsePhone;
    final bot = widget.bot;
    // Close the sheets first so the tab shows the download/activation progress.
    Navigator.pop(context, true);
    await callback(bot);
  }

  Future<void> _favorite() async {
    await _run(() async {
      final result = await widget.cloud.setMarketFavorite(widget.bot.id, favorite: !_favorited);
      if (result == null) {
        setState(() => _note = '当前服务端尚未提供收藏能力');
        return;
      }
      setState(() => _favorited = result);
    });
  }

  Future<void> _useCloudCopy({required bool team}) async {
    await _run(() async {
      final permissions = widget.bot.requiredPermissions;
      String? teamId;
      if (team) {
        final audience = await widget.cloud.marketAudience();
        if (!mounted) return;
        if (audience.teams.isEmpty) {
          setState(() => _note = '当前账号未加入团队，无法创建团队共用实例');
          return;
        }
        final picked = await showAppSheet<String>(
          context,
          isScrollControlled: true,
          builder: (sheet) => _TeamPickSheet(teams: audience.teams, permissions: permissions),
        );
        if (!mounted || picked == null) return;
        teamId = picked;
      } else if (permissions.isNotEmpty) {
        final ok = await showAppDialog<bool>(
          context: context,
          builder: (dialog) => AlertDialog(
            title: const Text('确认所需权限'),
            content: Text('使用该 Bot 需要确认以下权限：\n${permissions.map((item) => '· $item').join('\n')}'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('取消')),
              FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('确认使用')),
            ],
          ),
        );
        if (!mounted || ok != true) return;
      }
      final result = await widget.cloud.useMarketBot(
        widget.bot.id,
        scope: team ? 'team' : 'personal',
        teamId: teamId,
        acceptPermissions: true,
      );
      if (!mounted) return;
      if (result == null) {
        setState(() => _note = '当前服务端尚未提供共用实例能力');
        return;
      }
      setState(() => _note = '已创建${result.install.kindLabel}「${result.install.displayName}」· v${result.install.sourceVersion}');
    });
  }

  Future<void> _openReviews() => showAppSheet<void>(
    context,
    isScrollControlled: true,
    builder: (sheet) => _ReviewsSheet(cloud: widget.cloud, bot: widget.bot),
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final bot = widget.bot;
    final installed = widget.installedVersion;
    final update = bot.updateAvailableFrom(installed);
    final details = bot.details;
    final responsibilities = [if (details['responsibilities'] is List) for (final item in details['responsibilities'] as List) if (item is String) item];
    final useCases = [if (details['useCases'] is List) for (final item in details['useCases'] as List) if (item is String) item];
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            SheetTitleBar(bot.title),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      _Tag(label: bot.recommended ? '企业推荐' : bot.sourceLabel, color: bot.teamSource ? theme.colorScheme.tertiary : null),
                      _Tag(label: bot.category, color: colors.textTertiary),
                      _Tag(label: 'v${bot.version}', color: colors.textTertiary),
                      if (installed != null) _Tag(label: update ? '本机 v$installed · 可更新' : '本机已选用 v$installed', color: update ? theme.colorScheme.primary : colors.textTertiary),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text('${bot.sourceLabel}${bot.teamSource ? ' · ${bot.source}' : ''} · 发布者 ${bot.owner}${bot.updatedAt == null ? '' : ' · 更新 ${_timeLabel(bot.updatedAt)}'}', style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
                  const SizedBox(height: 8),
                  Text(bot.description, style: theme.textTheme.bodyMedium),
                  if (bot.recommendedNote != null) ...[
                    const SizedBox(height: 6),
                    Text('推荐说明：${bot.recommendedNote}', style: theme.textTheme.bodySmall),
                  ],
                  const SizedBox(height: 6),
                  Text(
                    '评分 ${bot.reviewCount == 0 ? '暂无' : '${bot.reviewAverage.toStringAsFixed(1)}（${bot.reviewCount} 条）'} · 安装 ${bot.installCount} · 运行 ${bot.runCount}',
                    style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
                  ),
                  if (bot.skillNames.isNotEmpty || bot.taskTitles.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        [if (bot.skillNames.isNotEmpty) '技能 ${bot.skillNames.join('、')}', if (bot.taskTitles.isNotEmpty) '任务 ${bot.taskTitles.join('、')}'].join(' · '),
                        style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
                      ),
                    ),
                  if (bot.requiredPermissions.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text('所需权限：${bot.requiredPermissions.join('；')}', style: theme.textTheme.bodySmall),
                    ),
                  if (responsibilities.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text('职责', style: theme.textTheme.labelMedium),
                    for (final item in responsibilities.take(5)) Text('· $item', style: theme.textTheme.bodySmall),
                  ],
                  if (useCases.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text('适用场景', style: theme.textTheme.labelMedium),
                    for (final item in useCases.take(5)) Text('· $item', style: theme.textTheme.bodySmall),
                  ],
                  if (bot.desktopOnly) ...[
                    const SizedBox(height: 8),
                    Text('此 Bot 含${bot.desktopReasons.join('、')}：本机安装需桌面环境；个人/团队云端副本仅使用云端可用能力。', style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
                  ],
                  if (_note != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(_note!, key: const ValueKey('market-note'), style: theme.textTheme.bodySmall),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!bot.desktopOnly)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: FilledButton(
                        key: const ValueKey('market-use-phone'),
                        onPressed: _busy ? null : _usePhone,
                        child: Text(update ? '更新到 v${bot.version}（个人副本·本机）' : '选用并对话'),
                      ),
                    )
                  else
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: OutlinedButton(
                        key: const ValueKey('market-use-phone'),
                        onPressed: _busy ? null : _usePhone,
                        child: Text(update ? '更新到 v${bot.version}（个人副本·本机）' : '选用并对话'),
                      ),
                    ),
                  Text('个人副本（本机）保存在这台手机，使用云端模型与文本技能；云端个人副本与团队共用实例在云端执行。', style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          key: const ValueKey('market-use-personal'),
                          onPressed: _busy ? null : () => _useCloudCopy(team: false),
                          child: const Text('个人副本（云端）'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton(
                          key: const ValueKey('market-use-team'),
                          onPressed: _busy ? null : () => _useCloudCopy(team: true),
                          child: const Text('团队共用实例'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      TextButton.icon(
                        key: const ValueKey('market-favorite'),
                        onPressed: _busy ? null : _favorite,
                        icon: Icon(_favorited ? AppIcons.favoriteActive : AppIcons.favorite, size: 17),
                        label: Text(_favorited ? '已收藏' : '收藏'),
                      ),
                      TextButton.icon(
                        key: const ValueKey('market-reviews'),
                        onPressed: _busy ? null : _openReviews,
                        icon: const Icon(AppIcons.feedback, size: 17),
                        label: const Text('评价'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (_busy) const Padding(padding: EdgeInsets.all(8), child: Center(child: CircularProgressIndicator(strokeWidth: 2))),
          ],
        ),
      ),
    );
  }
}

class _TeamPickSheet extends StatefulWidget {
  const _TeamPickSheet({required this.teams, required this.permissions});
  final List<MarketTeam> teams;
  final List<String> permissions;
  @override
  State<_TeamPickSheet> createState() => _TeamPickSheetState();
}

class _TeamPickSheetState extends State<_TeamPickSheet> {
  String? _team;
  bool _accepted = false;

  @override
  void initState() {
    super.initState();
    _team = widget.teams.firstOrNull?.id;
    _accepted = widget.permissions.isEmpty;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              const SheetTitleBar('创建团队共用实例'),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
                child: Text('团队共用实例由维护人身份执行，团队成员按授权使用；个人记忆与资料不会继承。', style: theme.textTheme.labelSmall?.copyWith(color: DshColors.of(context).textTertiary)),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 6, 20, 4),
                child: DropdownButtonFormField<String>(
                  key: const ValueKey('team-pick'),
                  initialValue: _team,
                  decoration: const InputDecoration(labelText: '团队'),
                  items: [for (final team in widget.teams) DropdownMenuItem(value: team.id, child: Text(team.name.isEmpty ? team.id : team.name))],
                  onChanged: (value) => setState(() => _team = value),
                ),
              ),
              if (widget.permissions.isNotEmpty)
                CheckboxListTile(
                  key: const ValueKey('team-pick-permissions'),
                  value: _accepted,
                  title: const Text('确认所需权限'),
                  subtitle: Text(widget.permissions.join('；')),
                  onChanged: (on) => setState(() => _accepted = on == true),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                child: FilledButton(
                  key: const ValueKey('team-pick-confirm'),
                  onPressed: _team == null || !_accepted ? null : () => Navigator.pop(context, _team),
                  child: const Text('创建共用实例'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ReviewsSheet extends StatefulWidget {
  const _ReviewsSheet({required this.cloud, required this.bot});
  final PengbaoCloud cloud;
  final MarketBot bot;
  @override
  State<_ReviewsSheet> createState() => _ReviewsSheetState();
}

class _ReviewsSheetState extends State<_ReviewsSheet> {
  final _content = TextEditingController();
  MarketReviews? _reviews;
  bool _loading = true;
  bool _busy = false;
  int _rating = 5;
  String? _problem;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _content.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _problem = null;
    });
    try {
      final result = await widget.cloud.marketReviews(widget.bot.id);
      if (!mounted) return;
      setState(() {
        _reviews = result;
        _loading = false;
        if (result == null) _problem = '当前服务端尚未提供评价能力';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _problem = error is PengbaoFailure ? error.message : '加载评价失败';
        _loading = false;
      });
    }
  }

  Future<void> _submit() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      final result = await widget.cloud.submitMarketReview(widget.bot.id, rating: _rating, content: _content.text);
      if (!mounted) return;
      if (result == null) {
        setState(() => _problem = '当前服务端尚未提供评价能力');
        return;
      }
      _content.clear();
      await _load();
    } catch (error) {
      if (mounted) setState(() => _problem = error is PengbaoFailure ? error.message : '提交评价失败');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final reviews = _reviews;
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom + 12),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              SheetTitleBar('${widget.bot.title} · 评价'),
              if (_loading) const Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator(strokeWidth: 2))),
              if (_problem != null) Padding(padding: const EdgeInsets.fromLTRB(20, 8, 20, 4), child: Text(_problem!, style: TextStyle(color: colors.danger))),
              if (reviews != null) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
                  child: Text('平均 ${reviews.average.toStringAsFixed(1)} · ${reviews.count} 条评价', style: theme.textTheme.bodySmall),
                ),
                if (reviews.reviews.isEmpty)
                  Padding(padding: const EdgeInsets.fromLTRB(20, 4, 20, 4), child: Text('暂无评价', style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary))),
                for (final review in reviews.reviews.take(20))
                  ListTile(
                    dense: true,
                    title: Text('${review.userName.isEmpty ? '用户' : review.userName}${review.mine ? '（我）' : ''} · ${'★' * review.rating}'),
                    subtitle: Text(review.content.isEmpty ? _timeLabel(review.updatedAt ?? review.createdAt) : review.content),
                  ),
                const Divider(height: 16),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
                  child: Row(
                    children: [
                      Text('评分', style: theme.textTheme.labelMedium),
                      const SizedBox(width: 8),
                      for (var i = 1; i <= 5; i++)
                        IconButton(
                          key: ValueKey('review-rating-$i'),
                          visualDensity: VisualDensity.compact,
                          onPressed: () => setState(() => _rating = i),
                          icon: Icon(i <= _rating ? AppIcons.favoriteActive : AppIcons.favorite, size: 20),
                        ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                  child: TextField(
                    key: const ValueKey('review-content'),
                    controller: _content,
                    maxLines: 2,
                    decoration: const InputDecoration(labelText: '评价内容（可选）'),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 6, 20, 0),
                  child: FilledButton(
                    key: const ValueKey('review-submit'),
                    onPressed: _busy ? null : _submit,
                    child: const Text('提交评价'),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _TemplateSheet extends StatefulWidget {
  const _TemplateSheet({required this.cloud, required this.workspace, required this.work, required this.models, required this.onUsePhone});
  final PengbaoCloud cloud;
  final BotWorkspace workspace;
  final PengbaoWorkController work;
  final List<PengbaoModel> models;
  final Future<bool> Function(MarketBot bot) onUsePhone;
  @override
  State<_TemplateSheet> createState() => _TemplateSheetState();
}

class _TemplateSheetState extends State<_TemplateSheet> {
  List<MarketTemplate>? _templates;
  bool _loading = true;
  String? _problem;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _problem = null;
    });
    try {
      var rows = await widget.cloud.marketTemplates();
      rows ??= await widget.cloud.cloudOfficialTemplates();
      if (!mounted) return;
      setState(() {
        _templates = rows;
        _loading = false;
        if (rows == null) _problem = '当前服务端尚未提供官方模板';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _problem = error is PengbaoFailure ? error.message : '加载模板失败';
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final rows = _templates;
    return SafeArea(
      top: false,
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.8,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SheetTitleBar('官方模板'),
            if (_loading) const Expanded(child: Center(child: CircularProgressIndicator(strokeWidth: 2))),
            if (!_loading && _problem != null)
              Expanded(
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [Text(_problem!, textAlign: TextAlign.center), const SizedBox(height: 8), TextButton(onPressed: _load, child: const Text('重试'))],
                    ),
                  ),
                ),
              ),
            if (!_loading && rows != null)
              Expanded(
                child: rows.isEmpty
                    ? Center(child: Text('暂无模板', style: theme.textTheme.bodyMedium?.copyWith(color: colors.textTertiary)))
                    : ListView.builder(
                        itemCount: rows.length,
                        itemBuilder: (context, index) {
                          final tpl = rows[index];
                          return ListTile(
                            key: ValueKey('market-template-${tpl.id}'),
                            leading: const Icon(AppIcons.article, size: 20),
                            title: Text(tpl.name.isEmpty ? tpl.role : tpl.name),
                            subtitle: Text('${tpl.role} · ${tpl.categoryLabel} · v${tpl.version} · ${tpl.stateLabel}\n${tpl.description}', maxLines: 3, overflow: TextOverflow.ellipsis),
                            isThreeLine: true,
                            trailing: const Icon(AppIcons.disclosure, size: 15),
                            onTap: () => showAppSheet<void>(
                              context,
                              isScrollControlled: true,
                              builder: (sheet) => _TemplateDetail(cloud: widget.cloud, template: tpl, models: widget.models),
                            ),
                          );
                        },
                      ),
              ),
          ],
        ),
      ),
    );
  }
}

class _TemplateDetail extends StatefulWidget {
  const _TemplateDetail({required this.cloud, required this.template, required this.models});
  final PengbaoCloud cloud;
  final MarketTemplate template;
  final List<PengbaoModel> models;
  @override
  State<_TemplateDetail> createState() => _TemplateDetailState();
}

class _TemplateDetailState extends State<_TemplateDetail> {
  bool _busy = false;
  String? _note;
  CloudTemplateTry? _tryResult;
  String? _model;

  @override
  void initState() {
    super.initState();
    _model = widget.models.firstOrNull?.id;
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _note = null;
    });
    try {
      await action();
    } on PengbaoFailure catch (error) {
      if (mounted) setState(() => _note = error.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _use({required bool team}) async {
    await _run(() async {
      final permissions = widget.template.requiredPermissions;
      String? teamId;
      if (team) {
        final audience = await widget.cloud.marketAudience();
        if (!mounted) return;
        if (audience.teams.isEmpty) {
          setState(() => _note = '当前账号未加入团队，无法创建团队共用实例');
          return;
        }
        final picked = await showAppSheet<String>(
          context,
          isScrollControlled: true,
          builder: (sheet) => _TeamPickSheet(teams: audience.teams, permissions: permissions),
        );
        if (!mounted || picked == null) return;
        teamId = picked;
      } else if (permissions.isNotEmpty) {
        final ok = await showAppDialog<bool>(
          context: context,
          builder: (dialog) => AlertDialog(
            title: const Text('确认所需权限'),
            content: Text(permissions.map((item) => '· $item').join('\n')),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('取消')),
              FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('确认使用')),
            ],
          ),
        );
        if (!mounted || ok != true) return;
      }
      final result = await widget.cloud.useMarketTemplate(widget.template.id, scope: team ? 'team' : 'personal', teamId: teamId, acceptPermissions: true);
      if (!mounted) return;
      setState(() => _note = result == null ? '当前服务端尚未提供模板安装接口' : '已创建${result.install.kindLabel}「${result.install.displayName}」');
    });
  }

  Future<void> _try() async {
    await _run(() async {
      final result = await widget.cloud.tryCloudTemplate(widget.template.id, input: widget.template.examples.firstOrNull?.prompt, modelId: _model);
      if (!mounted) return;
      if (result == null) {
        setState(() => _note = '当前服务端尚未提供模板试跑接口');
        return;
      }
      setState(() => _tryResult = result);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final tpl = widget.template;
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            SheetTitleBar(tpl.name.isEmpty ? '官方模板' : tpl.name),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      _Tag(label: tpl.role.isEmpty ? '模板' : tpl.role),
                      _Tag(label: tpl.categoryLabel, color: colors.textTertiary),
                      _Tag(label: 'v${tpl.version}', color: colors.textTertiary),
                      _Tag(label: tpl.stateLabel, color: tpl.installed ? theme.colorScheme.primary : colors.textTertiary),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(tpl.description, style: theme.textTheme.bodyMedium),
                  if (tpl.scenario.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text('场景：${tpl.scenario}', style: theme.textTheme.bodySmall)),
                  if (tpl.responsibilities.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text('职责', style: theme.textTheme.labelMedium),
                    for (final item in tpl.responsibilities) Text('· $item', style: theme.textTheme.bodySmall),
                  ],
                  if (tpl.useCases.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text('适用场景', style: theme.textTheme.labelMedium),
                    for (final item in tpl.useCases) Text('· $item', style: theme.textTheme.bodySmall),
                  ],
                  if (tpl.requiredPermissions.isNotEmpty)
                    Padding(padding: const EdgeInsets.only(top: 8), child: Text('所需权限：${tpl.requiredPermissions.join('；')}', style: theme.textTheme.bodySmall)),
                  if (tpl.taskPresets.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text('内置任务：${tpl.taskPresets.map((item) => item['title'] ?? item['key'] ?? '').where((item) => '$item'.isNotEmpty).join('、')}', style: theme.textTheme.bodySmall),
                    ),
                  if (_note != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_note!, key: const ValueKey('template-note'), style: theme.textTheme.bodySmall)),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (widget.models.isNotEmpty)
                    DropdownButtonFormField<String>(
                      initialValue: _model,
                      decoration: const InputDecoration(labelText: '试跑模型'),
                      items: [for (final model in widget.models) DropdownMenuItem(value: model.id, child: Text(model.name.isEmpty ? model.id : model.name))],
                      onChanged: (value) => setState(() => _model = value),
                    ),
                  const SizedBox(height: 8),
                  OutlinedButton(
                    key: const ValueKey('template-try'),
                    onPressed: _busy ? null : _try,
                    child: const Text('云端试跑（只读）'),
                  ),
                  if (_tryResult != null)
                    Card(
                      key: const ValueKey('template-try-result'),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('模型 ${_tryResult!.modelId} · 未执行外部写入', style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
                            const SizedBox(height: 4),
                            Text(_tryResult!.output.isEmpty ? '模型未返回内容' : _tryResult!.output, style: theme.textTheme.bodySmall),
                          ],
                        ),
                      ),
                    ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton(
                          key: const ValueKey('template-use-personal'),
                          onPressed: _busy ? null : () => _use(team: false),
                          child: const Text('使用为个人副本'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton(
                          key: const ValueKey('template-use-team'),
                          onPressed: _busy ? null : () => _use(team: true),
                          child: const Text('创建团队共用实例'),
                        ),
                      ),
                    ],
                  ),
                  if (_busy) const Padding(padding: EdgeInsets.all(8), child: Center(child: CircularProgressIndicator(strokeWidth: 2))),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _InstallsSheet extends StatefulWidget {
  const _InstallsSheet({required this.cloud});
  final PengbaoCloud cloud;
  @override
  State<_InstallsSheet> createState() => _InstallsSheetState();
}

class _InstallsSheetState extends State<_InstallsSheet> {
  List<MarketInstall>? _installs;
  bool _loading = true;
  String? _problem;
  final Map<String, MarketUpdateCheck> _updates = {};
  final Set<String> _busy = {};

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _problem = null;
    });
    try {
      final rows = await widget.cloud.marketInstalls();
      if (!mounted) return;
      setState(() {
        _installs = rows;
        _loading = false;
        if (rows == null) _problem = '当前服务端尚未提供云端 Bot 副本接口';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _problem = error is PengbaoFailure ? error.message : '加载副本失败';
        _loading = false;
      });
    }
  }

  Future<void> _check(MarketInstall install) async {
    if (!_busy.add(install.id)) return;
    setState(() {});
    try {
      final result = await widget.cloud.checkMarketInstallUpdate(install.id);
      if (!mounted) return;
      setState(() {
        if (result == null) {
          _problem = '当前服务端尚未提供更新检查';
        } else {
          _updates[install.id] = result;
        }
      });
    } catch (error) {
      if (mounted) setState(() => _problem = error is PengbaoFailure ? error.message : '检查更新失败');
    } finally {
      _busy.remove(install.id);
      if (mounted) setState(() {});
    }
  }

  Future<void> _upgrade(MarketInstall install, MarketUpdateCheck update) async {
    if (!_busy.add(install.id)) return;
    setState(() {});
    try {
      var accept = false;
      if (update.requiresReauthorization) {
        final ok = await showAppDialog<bool>(
          context: context,
          builder: (dialog) => AlertDialog(
            title: const Text('更新需要新增权限'),
            content: Text('新版本新增权限：\n${update.newPermissions.map((item) => '· ${item['label'] ?? item['id'] ?? ''}').join('\n')}'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('取消')),
              FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('确认更新')),
            ],
          ),
        );
        if (!mounted || ok != true) return;
        accept = true;
      }
      final result = await widget.cloud.upgradeMarketInstall(install.id, acceptNewPermissions: accept);
      if (!mounted) return;
      if (result == null) {
        setState(() => _problem = '当前服务端尚未提供更新接口');
        return;
      }
      await _load();
    } catch (error) {
      if (mounted) setState(() => _problem = error is PengbaoFailure ? error.message : '更新失败');
    } finally {
      _busy.remove(install.id);
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final rows = _installs;
    return SafeArea(
      top: false,
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.8,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SheetTitleBar('我的 Bot 副本'),
            if (_loading) const Expanded(child: Center(child: CircularProgressIndicator(strokeWidth: 2))),
            if (_problem != null) Padding(padding: const EdgeInsets.fromLTRB(20, 4, 20, 4), child: Text(_problem!, style: TextStyle(color: colors.danger))),
            if (!_loading && rows != null)
              Expanded(
                child: rows.isEmpty
                    ? Center(child: Text('暂无云端副本', style: theme.textTheme.bodyMedium?.copyWith(color: colors.textTertiary)))
                    : ListView(
                        padding: const EdgeInsets.only(bottom: 20),
                        children: [
                          for (final install in rows)
                            Card(
                              key: ValueKey('install-row-${install.id}'),
                              margin: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(12, 10, 8, 8),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        _Tag(label: install.kindLabel, color: install.teamShared ? theme.colorScheme.tertiary : null),
                                        const SizedBox(width: 6),
                                        Expanded(child: Text(install.displayName, style: theme.textTheme.titleSmall)),
                                        Text('v${install.sourceVersion.isEmpty ? '—' : install.sourceVersion}', style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary)),
                                      ],
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      [
                                        '来源 ${install.sourceKind.isEmpty ? '—' : install.sourceKind}',
                                        if (install.teamShared) '团队 ${install.teamId ?? ''} · 维护人 ${install.maintainerName.isEmpty ? install.maintainerId : install.maintainerName}',
                                        '执行者 ${install.executionUserId.isEmpty ? install.ownerName : install.executionUserId}',
                                        install.statusLabel ?? install.status,
                                      ].join(' · '),
                                      style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
                                    ),
                                    if (_updates[install.id] case final update?)
                                      Padding(
                                        padding: const EdgeInsets.only(top: 4),
                                        child: Text(
                                          update.available
                                              ? '可更新到 v${update.latestVersion ?? '—'}：${update.summary}${update.requiresReauthorization ? ' · 需重新确认权限' : ''}'
                                              : '已是最新版本${update.sourceStatus == 'missing' ? '（来源已下架）' : ''}',
                                          style: theme.textTheme.bodySmall,
                                        ),
                                      ),
                                    Row(
                                      children: [
                                        TextButton(
                                          key: ValueKey('install-update-check-${install.id}'),
                                          onPressed: _busy.contains(install.id) ? null : () => _check(install),
                                          child: const Text('检查更新'),
                                        ),
                                        if (_updates[install.id]?.available == true)
                                          FilledButton(
                                            key: ValueKey('install-upgrade-${install.id}'),
                                            onPressed: _busy.contains(install.id) ? null : () => _upgrade(install, _updates[install.id]!),
                                            child: const Text('更新'),
                                          ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
              ),
          ],
        ),
      ),
    );
  }
}

class _ManagedSheet extends StatefulWidget {
  const _ManagedSheet({required this.cloud});
  final PengbaoCloud cloud;
  @override
  State<_ManagedSheet> createState() => _ManagedSheetState();
}

class _ManagedSheetState extends State<_ManagedSheet> {
  List<MarketBot>? _bots;
  bool _loading = true;
  String? _problem;
  final Set<String> _busy = {};

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _problem = null;
    });
    try {
      final rows = await widget.cloud.marketManaged();
      if (!mounted) return;
      setState(() {
        _bots = rows;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _problem = error is PengbaoFailure ? error.message : '加载已发布 Bot 失败';
        _loading = false;
      });
    }
  }

  Future<void> _withdraw(MarketBot bot) async {
    if (!_busy.add(bot.id)) return;
    setState(() {});
    try {
      await widget.cloud.withdrawMarketBot(bot.id);
      await _load();
    } catch (error) {
      if (mounted) setState(() => _problem = error is PengbaoFailure ? error.message : '撤回失败');
    } finally {
      _busy.remove(bot.id);
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final rows = _bots;
    return SafeArea(
      top: false,
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.78,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SheetTitleBar('我发布的 Bot'),
            if (_loading) const Expanded(child: Center(child: CircularProgressIndicator(strokeWidth: 2))),
            if (_problem != null) Padding(padding: const EdgeInsets.fromLTRB(20, 4, 20, 4), child: Text(_problem!, style: TextStyle(color: colors.danger))),
            if (!_loading && rows != null)
              Expanded(
                child: rows.isEmpty
                    ? Center(child: Text('还没有发布过 Bot', style: theme.textTheme.bodyMedium?.copyWith(color: colors.textTertiary)))
                    : ListView(
                        padding: const EdgeInsets.only(bottom: 20),
                        children: [
                          for (final bot in rows)
                            ListTile(
                              key: ValueKey('managed-bot-${bot.id}'),
                              leading: const Icon(AppIcons.bot, size: 20),
                              title: Text(bot.title),
                              subtitle: Text('${bot.scopeLabel} · v${bot.version} · ${bot.statusLabel}${bot.statusReason == null ? '' : '（${bot.statusReason}）'} · 更新 ${_timeLabel(bot.updatedAt)}'),
                              trailing: bot.status == 'active'
                                  ? TextButton(
                                      key: ValueKey('managed-withdraw-${bot.id}'),
                                      onPressed: _busy.contains(bot.id) ? null : () => _withdraw(bot),
                                      child: const Text('撤回'),
                                    )
                                  : null,
                            ),
                        ],
                      ),
              ),
          ],
        ),
      ),
    );
  }
}
