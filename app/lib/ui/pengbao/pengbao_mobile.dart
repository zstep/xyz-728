import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import '../../l10n/l10n.dart';
import '../../pengbao/pengbao_service.dart';
import '../../state/app_info.dart';
import '../theme/theme.dart';
import 'pengbao_page.dart';

class PengbaoMobile extends StatelessWidget {
  const PengbaoMobile({super.key, this.service});
  final PengbaoService? service;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: AppInfo.name,
    debugShowCheckedModeBanner: false,
    theme: buildLightTheme(),
    darkTheme: buildDarkTheme(),
    supportedLocales: AppLocale.supported,
    localizationsDelegates: const [L10n.delegate, ...GlobalMaterialLocalizations.delegates],
    initialRoute: '/',
    home: PengbaoPage(service: service),
  );
}
