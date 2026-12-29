// 发现: the lightweight shell's third tab. The resource library (knowledge
// bases and shared pages) arrives in the next stage; this keeps the tab honest
// with an empty placeholder and no sample data.

import 'package:flutter/material.dart';

import '../theme/app_icons.dart';
import '../theme/theme.dart';

class PengbaoDiscoverTab extends StatelessWidget {
  const PengbaoDiscoverTab({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return SafeArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
            child: Row(
              children: [
                Text('资料库', style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
                const Spacer(),
                IconButton(
                  tooltip: '搜索资料库',
                  onPressed: null,
                  icon: const Icon(AppIcons.search),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                for (final label in ['最近', '我的资料', '团队空间'])
                  Padding(
                    padding: const EdgeInsets.only(right: 18, bottom: 10),
                    child: Text(
                      label,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: label == '最近' ? theme.colorScheme.primary : colors.textTertiary,
                        fontWeight: label == '最近' ? FontWeight.w600 : FontWeight.w400,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(AppIcons.files, size: 42, color: colors.textTertiary),
                    const SizedBox(height: 14),
                    Text('资料库即将上线', style: theme.textTheme.titleMedium),
                    const SizedBox(height: 8),
                    Text(
                      '知识库与共享网页的统一入口将在后续版本提供。',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium?.copyWith(color: colors.textTertiary, height: 1.5),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
