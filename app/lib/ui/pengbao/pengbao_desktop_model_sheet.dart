// Model picker for a same-account desktop session. The list comes from the
// desktop's `models/catalog`; picking sends `session/selectModel` through the
// account relay.

import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';

import '../../pengbao/pengbao_computer.dart';
import '../../state/models_state.dart' show effortForModel, findModel;
import '../chat/model_sheet.dart' show ModelCardGrid, effortLabel, shortModelName;
import '../common/app_sheet.dart';
import '../common/segmented_pill.dart';
import '../common/sheet_title_bar.dart';
import '../theme/theme.dart';

String? pengbaoDesktopModelLabel(PengbaoComputer computer) {
  final selection = computer.modelSelection;
  if (selection == null) return null;
  final model = findModel(computer.catalog, selection);
  final name = model != null && model.name.isNotEmpty ? model.name : selection.model;
  return shortModelName(name);
}

Future<void> showPengbaoDesktopModelSheet(BuildContext context, {required PengbaoComputer computer}) =>
    showAppSheet<void>(context, isScrollControlled: true, builder: (sheet) => _DesktopModelSheet(computer: computer));

class _DesktopModelSheet extends StatefulWidget {
  const _DesktopModelSheet({required this.computer});

  final PengbaoComputer computer;

  @override
  State<_DesktopModelSheet> createState() => _DesktopModelSheetState();
}

class _DesktopModelSheetState extends State<_DesktopModelSheet> {
  String? _channel;
  bool _applying = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final desk = widget.computer;
    if (desk.catalog == null && !desk.modelsLoading) unawaited(desk.refreshModels());
  }

  Future<void> _apply(ModelSelection next, {required bool close}) async {
    if (_applying) return;
    setState(() {
      _applying = true;
      _error = null;
    });
    final ok = await widget.computer.selectModel(next);
    if (!mounted) return;
    setState(() {
      _applying = false;
      _error = ok ? null : widget.computer.modelProblem ?? '切换模型失败，请稍后重试';
    });
    if (ok && close) Navigator.of(context).maybePop();
  }

  void _pickModel(ModelInfo model) {
    final current = widget.computer.modelSelection;
    final next = ModelSelection(
      provider: model.provider,
      model: model.id,
      reasoningEffort: effortForModel(model, current?.reasoningEffort),
    );
    setState(() => _channel = model.provider);
    unawaited(_apply(next, close: model.efforts.length <= 1));
  }

  void _pickEffort(String? effort) {
    final current = widget.computer.modelSelection;
    if (current == null) return;
    unawaited(
      _apply(ModelSelection(provider: current.provider, model: current.model, reasoningEffort: effort), close: true),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: ListenableBuilder(
        listenable: widget.computer,
        builder: (context, _) {
          final theme = Theme.of(context);
          final colors = theme.colorScheme;
          final dsh = DshColors.of(context);
          final desk = widget.computer;
          final catalog = desk.catalog;
          final current = desk.modelSelection;
          final selected = findModel(catalog, current);
          final groups = catalog == null
              ? const <ProviderGroup>[]
              : [
                  for (final group in catalog.groups)
                    if (group.models.isNotEmpty) group,
                ];

          final Widget body;
          if (catalog == null) {
            if (desk.modelsLoading) {
              body = const Padding(
                padding: EdgeInsets.symmetric(vertical: 36),
                child: Center(child: CircularProgressIndicator()),
              );
            } else {
              body = Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      desk.modelsError ?? '无法读取电脑端模型列表',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
                    ),
                    const SizedBox(height: 12),
                    FilledButton.tonal(
                      onPressed: () => unawaited(desk.refreshModels(force: true)),
                      child: const Text('重试'),
                    ),
                  ],
                ),
              );
            }
          } else if (groups.isEmpty) {
            final failure = catalog.failures.firstOrNull?.message;
            body = Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '电脑端没有可用的模型',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
                  ),
                  if (failure != null && failure.trim().isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      failure,
                      textAlign: TextAlign.center,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(color: dsh.textTertiary),
                    ),
                  ],
                  const SizedBox(height: 12),
                  FilledButton.tonal(
                    onPressed: () => unawaited(desk.refreshModels(force: true)),
                    child: const Text('重试'),
                  ),
                ],
              ),
            );
          } else {
            final shown = groups.firstWhere(
              (group) => group.id == _channel,
              orElse: () => groups.firstWhere((group) => group.id == current?.provider, orElse: () => groups.first),
            );
            final efforts = selected?.efforts ?? const <ReasoningEffort>[];
            body = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (groups.length > 1)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(SheetTitleBar.inset, 0, SheetTitleBar.inset, 12),
                    child: SegmentedPill<String>(
                      height: 40,
                      segments: [for (final group in groups) PillSegment(group.id, group.name)],
                      selected: shown.id,
                      onChanged: _applying ? null : (id) => setState(() => _channel = id),
                    ),
                  )
                else
                  SheetSectionLabel(shown.name),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: SheetTitleBar.inset),
                  child: ModelCardGrid<ModelInfo>(
                    key: ValueKey(shown.id),
                    entries: [
                      for (final model in shown.models)
                        (
                          value: model,
                          key: ValueKey('${model.provider}\u0000${model.id}'),
                          name: shortModelName(model.name.isEmpty ? model.id : model.name),
                          description: model.description?.trim(),
                        ),
                    ],
                    selected: selected == null ? null : ValueKey('${selected.provider}\u0000${selected.id}'),
                    onPick: _applying ? null : _pickModel,
                  ),
                ),
                if (efforts.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  const SheetSectionLabel('思考深度'),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: SheetTitleBar.inset),
                    child: SegmentedPill<String?>(
                      key: ObjectKey(current),
                      slider: true,
                      height: 40,
                      segments: [
                        const PillSegment<String?>(null, '默认'),
                        for (final effort in efforts)
                          PillSegment<String?>(effort.id, effortLabel(effort.id, effort.name)),
                      ],
                      selected: current?.reasoningEffort,
                      onChanged: _applying ? null : _pickEffort,
                    ),
                  ),
                ],
                if (_applying)
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: SheetTitleBar.inset, vertical: 12),
                    child: LinearProgressIndicator(minHeight: 2),
                  ),
                if (_error case final error?)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(SheetTitleBar.inset, 12, SheetTitleBar.inset, 0),
                    child: Text(error, style: TextStyle(color: colors.error)),
                  ),
              ],
            );
          }

          return SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [const SheetTitleBar('选择模型'), body],
            ),
          );
        },
      ),
    );
  }
}
