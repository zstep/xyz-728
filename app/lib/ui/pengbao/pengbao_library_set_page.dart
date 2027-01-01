import 'dart:async';

import 'package:flutter/material.dart';

import '../../pengbao/pengbao_service.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'pengbao_library_preview.dart';

/// A knowledge set referenced from a chat history message: its permitted
/// documents, each opening in the same in-app preview as Discover.
class PengbaoLibrarySetPreviewPage extends StatefulWidget {
  const PengbaoLibrarySetPreviewPage({
    super.key,
    required this.cloud,
    required this.setId,
    required this.title,
  });

  final PengbaoCloud cloud;
  final String setId;
  final String title;

  @override
  State<PengbaoLibrarySetPreviewPage> createState() => _PengbaoLibrarySetPreviewPageState();
}

class _PengbaoLibrarySetPreviewPageState extends State<PengbaoLibrarySetPreviewPage> {
  List<LibraryItem>? _items;
  String? _error;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final generation = ++_generation;
    setState(() {
      _error = null;
      _items = null;
    });
    try {
      final items = await widget.cloud.setDocuments(widget.setId);
      if (!mounted || generation != _generation) return;
      setState(() => _items = items.where((item) => !isHiddenLibraryItem(item)).toList());
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() => _error = libraryError(error));
    }
  }

  Future<void> _open(LibraryItem item) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => PengbaoLibraryPreviewPage(cloud: widget.cloud, item: item)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = DshColors.of(context);
    final theme = Theme.of(context);
    final items = _items;
    return Scaffold(
      appBar: AppBar(
        leading: const BackButton(key: ValueKey('pengbao-set-back')),
        title: Text(widget.title, overflow: TextOverflow.ellipsis),
      ),
      body: SafeArea(
        child: switch ((items, _error)) {
          (_, final error?) => Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(error, key: const ValueKey('pengbao-set-error')),
                TextButton(onPressed: _load, child: const Text('重试')),
              ],
            ),
          ),
          (null, _) => const Center(child: CircularProgressIndicator()),
          (final list?, _) when list.isEmpty => const Center(
            child: Padding(padding: EdgeInsets.all(24), child: Text('知识集中还没有可访问的文档')),
          ),
          (final list?, _) => ListView.separated(
            padding: const EdgeInsets.symmetric(vertical: 8),
            itemCount: list.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (_, i) {
              final item = list[i];
              return ListTile(
                key: ValueKey('pengbao-set-item-${item.key}'),
                leading: Icon(
                  libraryTypeKey(item) == 'pdf' ? AppIcons.pdf : AppIcons.document,
                  color: theme.colorScheme.primary,
                ),
                title: Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(
                  '${librarySourceLabel(item)} · ${formatLibraryTime(item.updatedAt)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: colors.textTertiary),
                ),
                trailing: const Icon(AppIcons.disclosure, size: 16),
                onTap: () => _open(item),
              );
            },
          ),
        },
      ),
    );
  }
}
