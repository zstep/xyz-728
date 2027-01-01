// Permission approval card for the desktop session viewed over the account
// relay. It renders the DSH approval request (displayReason) and, when the
// matching tool call is in the viewed window, its full command/description.

import 'dart:async';
import 'dart:convert';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';

import '../../l10n/host_text.dart';
import '../../l10n/l10n.dart';
import '../../pengbao/pengbao_computer.dart';
import '../chat/widgets/chat_card.dart';
import '../common/scroll_edge_fade.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';

class PengbaoSessionApprovalCard extends StatelessWidget {
  const PengbaoSessionApprovalCard({super.key, required this.computer, required this.request});

  final PengbaoComputer computer;
  final ApprovalRequest request;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dsh = DshColors.of(context);
    final call = computer.toolCallFor(request.callId);
    final args = call?.decodedArguments;
    final command = _command(call);
    final description = _text(args?['description']);
    final reason =
        localizedHostText(request.displayReason, locale: l10n.localeName, fallback: request.reason) ??
        _text(args?['justification']);
    final answering = computer.approvalDecision(request.eventId);
    final busy = answering != null;
    final enabled = computer.ready && !busy;
    const button = Size(0, 44);

    return ChatCard(
      key: ValueKey('desktop-approval-${request.eventId}'),
      icon: AppIcons.approval,
      title: '等待审批',
      tone: ChatCardTone.attention,
      titleMaxLines: null,
      trailing: request.toolName.isEmpty
          ? null
          : ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 132),
              child: Text(
                request.toolName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppType.monoSmall(color: colors.onSurfaceVariant),
              ),
            ),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(ChatCard.inset, 0, ChatCard.inset, ChatCard.inset),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (description != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(description, style: theme.textTheme.bodyMedium?.copyWith(color: colors.onSurfaceVariant)),
                ),
              if (command != null) ...[
                const SizedBox(height: 4),
                _CommandWell(text: command, isCommand: _hasCommand(args)),
              ],
              if (reason != null) ...[
                const SizedBox(height: 8),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 148),
                  child: ScrollEdgeFade(
                    child: SingleChildScrollView(
                      key: ValueKey('desktop-approval-reason-${request.eventId}'),
                      primary: false,
                      child: Text(reason, style: theme.textTheme.bodySmall?.copyWith(color: dsh.textTertiary)),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      key: ValueKey('desktop-approval-reject-${request.eventId}'),
                      onPressed: enabled
                          ? () => unawaited(computer.respondApproval(request, ApprovalDecision.reject))
                          : null,
                      style: OutlinedButton.styleFrom(
                        minimumSize: button,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        side: BorderSide(color: colors.outline.withValues(alpha: 0.5)),
                      ),
                      child: _busySwap(theme, busy: answering == ApprovalDecision.reject, child: const Text('拒绝')),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton(
                      key: ValueKey('desktop-approval-allow-${request.eventId}'),
                      onPressed: enabled
                          ? () => unawaited(computer.respondApproval(request, ApprovalDecision.allowOnce))
                          : null,
                      style: FilledButton.styleFrom(
                        minimumSize: button,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: _busySwap(
                        theme,
                        busy: answering == ApprovalDecision.allowOnce,
                        color: colors.onPrimary,
                        child: const Text('允许一次'),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  static bool _hasCommand(Map<String, Object?>? args) {
    final command = args?['command'] ?? args?['cmd'];
    return command is String && command.trim().isNotEmpty;
  }

  static String? _command(ToolCallPart? call) {
    if (call == null) return null;
    final args = call.decodedArguments;
    final command = args?['command'] ?? args?['cmd'];
    if (command is String && command.trim().isNotEmpty) return command.trim();
    final path = args?['path'] ?? args?['file_path'];
    if (path is String && path.trim().isNotEmpty) return path.trim();
    final raw = call.arguments.trim();
    if (raw.isEmpty) return null;
    return args == null ? raw : const JsonEncoder.withIndent('  ').convert(args);
  }

  static String? _text(Object? value) {
    if (value is! String) return null;
    final text = value.trim();
    return text.isEmpty ? null : text;
  }

  static Widget _busySwap(ThemeData theme, {required bool busy, required Widget child, Color? color}) => busy
      ? SizedBox.square(
          dimension: 16,
          child: CircularProgressIndicator(strokeWidth: 2, color: color ?? theme.colorScheme.primary),
        )
      : child;
}

class _CommandWell extends StatelessWidget {
  const _CommandWell({required this.text, required this.isCommand});

  final String text;
  final bool isCommand;

  @override
  Widget build(BuildContext context) {
    final dsh = DshColors.of(context);
    final style = AppType.mono(color: dsh.codeWellFg);
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: dsh.codeWellBg,
        shape: RoundedSuperellipseBorder(
          borderRadius: AppShape.radiusSm,
          side: BorderSide(color: dsh.codeWellBorder, width: 0.5),
        ),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 148),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: SizedBox(
            width: double.infinity,
            child: SelectableText.rich(
              TextSpan(
                children: [
                  if (isCommand)
                    TextSpan(
                      text: r'$ ',
                      style: style.copyWith(color: dsh.lineNumberFg),
                    ),
                  TextSpan(text: text),
                ],
              ),
              style: style,
            ),
          ),
        ),
      ),
    );
  }
}
