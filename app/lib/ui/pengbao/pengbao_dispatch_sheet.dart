// Dispatch sheet: describe work and send it to 主理鹏宝 (default), a specialist
// Bot or a project group. Targets show their execution source; a desktop
// target while the computer is offline is saved as a waiting dispatch and is
// never silently executed on the phone.

import 'dart:async';

import 'package:flutter/material.dart';

import '../../pengbao/pengbao_work.dart';
import '../../pengbao/pengbao_work_controller.dart';
import '../common/app_sheet.dart';
import '../common/sheet_title_bar.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'pengbao_work_sheets.dart';

Future<void> showPengbaoDispatchSheet(
  BuildContext context, {
  required PengbaoWorkController work,
  required DispatchTarget? current,
  required Future<void> Function(DispatchTarget target, String text) onPhoneSend,
  required Future<void> Function(DispatchTarget target) onDesktopSent,
  required void Function(String message) onMessage,
}) {
  return showAppSheet<void>(
    context,
    isScrollControlled: true,
    builder: (sheet) => _DispatchSheet(
      work: work,
      current: current,
      onPhoneSend: onPhoneSend,
      onDesktopSent: onDesktopSent,
      onMessage: onMessage,
    ),
  );
}

class _DispatchSheet extends StatefulWidget {
  const _DispatchSheet({
    required this.work,
    required this.current,
    required this.onPhoneSend,
    required this.onDesktopSent,
    required this.onMessage,
  });
  final PengbaoWorkController work;
  final DispatchTarget? current;
  final Future<void> Function(DispatchTarget target, String text) onPhoneSend;
  final Future<void> Function(DispatchTarget target) onDesktopSent;
  final void Function(String message) onMessage;

  @override
  State<_DispatchSheet> createState() => _DispatchSheetState();
}

class _DispatchSheetState extends State<_DispatchSheet> {
  final _text = TextEditingController();
  DispatchTarget? _target;
  bool _sending = false;
  String? _note;

  @override
  void initState() {
    super.initState();
    _target = widget.current ?? widget.work.defaultTarget();
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final target = _target;
    final text = _text.text.trim();
    if (target == null) {
      setState(() => _note = '请选择分派对象');
      return;
    }
    if (text.isEmpty) {
      setState(() => _note = '请描述要做的工作');
      return;
    }
    if (_sending) return;
    setState(() {
      _sending = true;
      _note = null;
    });
    if (target.source == WorkSource.phone) {
      Navigator.pop(context);
      await widget.onPhoneSend(target, text);
      return;
    }
    final result = await widget.work.dispatchTo(target, text);
    if (!mounted) return;
    setState(() => _sending = false);
    final outcome = result.outcome;
    final message = outcome.message ?? (outcome.ok ? '已分派' : '发送未完成');
    widget.onMessage(message);
    if (outcome.ok) {
      final sent = result.dispatch != null && result.dispatch!.status != WorkDispatchStatus.waiting;
      Navigator.pop(context);
      if (sent) await widget.onDesktopSent(target);
    } else {
      setState(() => _note = message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final targets = widget.work.dispatchTargets();
    final selected = _target;
    final offlineDesktop = selected != null && selected.source == WorkSource.computer && !widget.work.host.ready;
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              const SheetTitleBar('派工'),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 6),
                child: TextField(
                  key: const ValueKey('dispatch-text'),
                  controller: _text,
                  autofocus: true,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: '描述要做的工作',
                    hintText: '例如：检查今天的退款情况并汇总异常',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (_) => setState(() => _note = null),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 2),
                child: Text('分派对象', style: theme.textTheme.titleSmall),
              ),
              for (final target in targets)
                ListTile(
                  key: ValueKey('dispatch-target-${target.key}'),
                  dense: true,
                  leading: Icon(
                    selected?.key == target.key ? AppIcons.radioOn : AppIcons.radioOff,
                    size: 20,
                    color: selected?.key == target.key ? theme.colorScheme.primary : colors.textTertiary,
                  ),
                  title: Row(
                    children: [
                      Flexible(child: Text(target.name, maxLines: 1, overflow: TextOverflow.ellipsis)),
                      if (target.isMain) ...[
                        const SizedBox(width: 6),
                        Text('主理', style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.primary)),
                      ],
                    ],
                  ),
                  subtitle: Text(
                    [
                      target.kindLabel,
                      target.subtitle,
                      if (target.source == WorkSource.computer && !target.available) '电脑离线 · 可保存为等待派工',
                    ].join(' · '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
                  ),
                  trailing: WorkSourceChip(source: target.source, cached: target.source == WorkSource.computer && !widget.work.host.ready),
                  onTap: _sending ? null : () => setState(() => _target = target),
                ),
              if (offlineDesktop)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
                  child: Text(
                    '电脑离线：发送后保存为等待派工，电脑上线后由你确认发送；不会切换到手机或云端执行。',
                    style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
                  ),
                ),
              if (_note != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                  child: Text(_note!, style: theme.textTheme.bodySmall?.copyWith(color: colors.danger)),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
                child: FilledButton.icon(
                  key: const ValueKey('dispatch-send'),
                  onPressed: _sending ? null : _send,
                  icon: const Icon(AppIcons.steer, size: 17),
                  label: Text(
                    _sending
                        ? '发送中…'
                        : offlineDesktop
                        ? '保存为等待派工'
                        : '分派给${selected == null ? '' : ' ${selected.name}'}',
                  ),
                ),
              ),
              if (_sending) const Padding(padding: EdgeInsets.all(8), child: Center(child: CircularProgressIndicator(strokeWidth: 2))),
            ],
          ),
        ),
      ),
    );
  }
}
