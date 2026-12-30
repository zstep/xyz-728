import 'dart:async';

import 'package:flutter/material.dart';

import '../../pengbao/pengbao_update.dart';
import '../common/app_sheet.dart';
import '../common/brief_notice.dart';
import '../common/sheet_title_bar.dart';
import '../theme/app_icons.dart';

/// Manual check from 鹏宝 AI › 检查更新: opens the sheet when a newer build is
/// available, otherwise reports the result without blocking the chat.
Future<void> checkPengbaoUpdate(BuildContext context, PengbaoUpdateController updater) async {
  if (!updater.enabled) {
    showBriefNotice(context, '当前平台不支持应用内更新');
    return;
  }
  if (updater.busy) {
    await showPengbaoUpdateSheet(context, updater);
    return;
  }
  final available = await updater.check(manual: true);
  if (!context.mounted) return;
  if (available) {
    await showPengbaoUpdateSheet(context, updater);
  } else {
    showBriefNotice(context, updater.message ?? '已是最新版本');
  }
}

Future<void> showPengbaoUpdateSheet(BuildContext context, PengbaoUpdateController updater) =>
    showAppSheet<void>(context, isScrollControlled: true, builder: (_) => PengbaoUpdateSheet(updater: updater));

class PengbaoUpdateSheet extends StatelessWidget {
  const PengbaoUpdateSheet({super.key, required this.updater});

  final PengbaoUpdateController updater;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: updater,
    builder: (context, _) {
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      final artifact = updater.artifact;
      final release = updater.release;
      final message = updater.message;
      final current = [
        if (updater.installedVersionName != null) updater.installedVersionName!,
        if (updater.installedVersionCode != null) '(${updater.installedVersionCode})',
      ].join(' ');
      if (artifact == null || release == null) {
        return SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SheetTitleBar('检查更新'),
              Padding(
                padding: const EdgeInsets.fromLTRB(SheetTitleBar.inset, 8, SheetTitleBar.inset, 28),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      current.isEmpty ? '当前版本' : '当前版本 $current',
                      style: theme.textTheme.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
                    ),
                    const SizedBox(height: 8),
                    Text(message ?? '已是最新版本', style: theme.textTheme.bodyLarge),
                    if (updater.phase == PengbaoUpdatePhase.checking) ...[
                      const SizedBox(height: 16),
                      const Center(child: CircularProgressIndicator()),
                    ],
                  ],
                ),
              ),
            ],
          ),
        );
      }
      final size = '${(artifact.size / 1024 / 1024).toStringAsFixed(1)} MB';
      final downloading = updater.phase == PengbaoUpdatePhase.downloading || updater.phase == PengbaoUpdatePhase.verifying;
      return SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SheetTitleBar('发现新版本 ${release.version}'),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(SheetTitleBar.inset, 0, SheetTitleBar.inset, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      [if (current.isNotEmpty) '当前版本 $current', size].join(' · '),
                      style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
                    ),
                    if (release.note case final note?) ...[
                      const SizedBox(height: 14),
                      Text(note, style: theme.textTheme.bodyMedium),
                    ],
                    if (downloading) ...[
                      const SizedBox(height: 18),
                      LinearProgressIndicator(value: updater.phase == PengbaoUpdatePhase.verifying ? null : updater.progress),
                      const SizedBox(height: 8),
                      Text(
                        updater.phase == PengbaoUpdatePhase.verifying
                            ? '正在校验安装包…'
                            : updater.progress == null
                            ? '正在下载…'
                            : '正在下载 ${(updater.progress! * 100).floor()}%',
                        style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
                      ),
                    ] else if (message != null) ...[
                      const SizedBox(height: 14),
                      Text(
                        message,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: updater.phase == PengbaoUpdatePhase.failed || updater.phase == PengbaoUpdatePhase.needsPermission
                              ? colors.error
                              : colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(SheetTitleBar.inset, 16, SheetTitleBar.inset, 12),
              child: _actions(context),
            ),
          ],
        ),
      );
    },
  );

  Widget _actions(BuildContext context) {
    switch (updater.phase) {
      case PengbaoUpdatePhase.downloading:
        return FilledButton(onPressed: updater.cancelDownload, child: const Text('取消下载'));
      case PengbaoUpdatePhase.verifying:
      case PengbaoUpdatePhase.installing:
        return const FilledButton(onPressed: null, child: Text('请稍候…'));
      case PengbaoUpdatePhase.needsPermission:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            FilledButton(
              onPressed: () => unawaited(updater.openInstallPermission()),
              child: const Text('去允许安装'),
            ),
            const SizedBox(height: 8),
            TextButton(onPressed: updater.install, child: const Text('我已允许，继续安装')),
          ],
        );
      case PengbaoUpdatePhase.ready:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            FilledButton(onPressed: updater.install, child: const Text('重新安装')),
            const SizedBox(height: 8),
            TextButton(onPressed: () => Navigator.of(context).maybePop(), child: const Text('完成')),
          ],
        );
      case PengbaoUpdatePhase.installed:
        return FilledButton(
          onPressed: () => Navigator.of(context).maybePop(),
          child: const Text('完成'),
        );
      default:
        return FilledButton(
          onPressed: updater.busy ? null : () => unawaited(updater.install()),
          child: const Text('下载并安装'),
        );
    }
  }
}

/// Non-blocking new-version line above the composer. Chat stays usable; the
/// update can be started now or dismissed until the next launch/check.
class PengbaoUpdateBanner extends StatelessWidget {
  const PengbaoUpdateBanner({super.key, required this.updater});

  final PengbaoUpdateController updater;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: updater,
    builder: (context, _) {
      if (!updater.bannerVisible) return const SizedBox.shrink();
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: colors.primaryContainer,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
            child: Row(
              children: [
                Icon(AppIcons.download, size: 18, color: colors.onPrimaryContainer),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '发现新版本 ${updater.release!.version}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(color: colors.onPrimaryContainer),
                  ),
                ),
                TextButton(onPressed: updater.dismiss, child: const Text('稍后')),
                FilledButton(
                  onPressed: () => unawaited(showPengbaoUpdateSheet(context, updater)),
                  child: const Text('更新'),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}
