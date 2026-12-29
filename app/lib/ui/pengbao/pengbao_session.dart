import 'package:flutter/widgets.dart';

import '../../pengbao/pengbao_service.dart';
import '../../pengbao/pengbao_update.dart';
import '../../state/attachments.dart';

/// The authenticated mobile tree, including routes pushed over the shell.
class PengbaoSession extends InheritedWidget {
  const PengbaoSession({
    super.key,
    required this.service,
    required this.cloud,
    required this.updater,
    required this.signOut,
    this.picker,
    required super.child,
  });

  final PengbaoService service;
  final PengbaoCloud cloud;
  final PengbaoUpdateController updater;
  final AttachmentPicker? picker;
  final VoidCallback signOut;

  static PengbaoSession? of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<PengbaoSession>();

  @override
  bool updateShouldNotify(PengbaoSession oldWidget) => cloud != oldWidget.cloud;
}
