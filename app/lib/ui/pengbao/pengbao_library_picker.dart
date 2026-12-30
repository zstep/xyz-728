import 'package:flutter/material.dart';

import '../../pengbao/pengbao_service.dart';
import '../common/app_sheet.dart';
import '../common/sheet_title_bar.dart';
import '../theme/app_icons.dart';
import 'pengbao_discover_tab.dart';

enum MobileSource { library, gallery, camera, files }

Future<MobileSource?> chooseMobileSource(BuildContext context) => showAppSheet<MobileSource>(
  context,
  isScrollControlled: true,
  builder: (sheet) => SafeArea(
    top: false,
    child: ListView(
      shrinkWrap: true,
      children: [
        const SheetTitleBar('添加附件'),
        for (final (source, label, icon) in const [
          (MobileSource.library, '从资料库选择', AppIcons.files),
          (MobileSource.gallery, '相册', AppIcons.gallery),
          (MobileSource.camera, '拍照', AppIcons.camera),
          (MobileSource.files, '文件', AppIcons.file),
        ])
          ListTile(leading: Icon(icon), title: Text(label), onTap: () => Navigator.pop(sheet, source)),
      ],
    ),
  ),
);

Future<List<LibraryReference>?> pickLibrary(BuildContext context, {List<LibraryReference> selected = const []}) =>
    showAppSheet<List<LibraryReference>>(
      context,
      heightFactor: .86,
      isScrollControlled: true,
      builder: (_) => PengbaoDiscoverTab(selection: selected),
    );

class LibraryChips extends StatelessWidget {
  const LibraryChips(this.refs, {super.key, required this.remove});
  final List<LibraryReference> refs;
  final ValueChanged<LibraryReference>? remove;
  @override
  Widget build(BuildContext context) => SizedBox(
    height: 50,
    child: ListView.separated(
      scrollDirection: Axis.horizontal,
      itemCount: refs.length,
      separatorBuilder: (_, _) => const SizedBox(width: 6),
      itemBuilder: (_, i) {
        final ref = refs[i];
        return InputChip(
          key: ValueKey('ref-${ref.key}'),
          avatar: Icon(
            ref.type == 'local'
                ? AppIcons.phoneStorage
                : ref.type == 'pengbao_set'
                ? AppIcons.files
                : AppIcons.article,
            size: 16,
          ),
          label: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .5),
            child: Text(ref.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
          onDeleted: remove == null ? null : () => remove!(ref),
        );
      },
    ),
  );
}
