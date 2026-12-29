// The lightweight authenticated Pengbao shell: three persistent tabs (Bots /
// 会话 / 发现), a bottom navigation bar, and lightweight settings/all-features
// sheets. It deliberately does not mount DshApp's upstream tree or HomeShell.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../pengbao/pengbao_computer.dart';
import '../../pengbao/pengbao_relay.dart' show DesktopDevice;
import '../../pengbao/pengbao_service.dart' show LibraryReference;
import '../../pengbao/pengbao_update.dart';
import '../../state/app_info.dart';
import '../../state/locale_state.dart';
import '../../state/settings_state.dart';
import '../common/app_dialog.dart';
import '../common/app_sheet.dart';
import '../common/side_insets.dart';
import '../common/sheet_title_bar.dart';
import '../pengbao/pengbao_session.dart';
import '../pengbao/pengbao_update_sheet.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'pengbao_bots_tab.dart';
import 'pengbao_discover_tab.dart';
import 'pengbao_session_tab.dart';

class PengbaoHome extends ConsumerStatefulWidget {
  const PengbaoHome({super.key});

  @override
  ConsumerState<PengbaoHome> createState() => _PengbaoHomeState();
}

class _PengbaoHomeState extends ConsumerState<PengbaoHome> with WidgetsBindingObserver {
  int _tab = 1;
  final _navigatorKey = GlobalKey<NavigatorState>();
  final _botsKey = GlobalKey<PengbaoBotsTabState>();
  final _sessionKey = GlobalKey<PengbaoSessionTabState>();
  final _devices = ValueNotifier<List<DesktopDevice>>(const []);
  PengbaoComputer? _computer;
  Timer? _updateCheck;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_computer != null) return;
    final session = PengbaoSession.of(context);
    if (session != null) _computer = PengbaoComputer(session.cloud);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // The in-app update check runs once per launch (never on every resume).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final updater = PengbaoSession.of(context)?.updater;
      if (updater == null || !updater.enabled) return;
      _updateCheck = Timer(const Duration(seconds: 6), () {
        if (mounted && updater.phase == PengbaoUpdatePhase.idle) unawaited(updater.check());
      });
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _updateCheck?.cancel();
    _devices.dispose();
    _computer?.dispose();
    super.dispose();
  }

  @override
  void didChangeLocales(List<Locale>? locales) {
    if (mounted) setState(() {});
  }

  @override
  void didChangePlatformBrightness() {
    if (mounted) setState(() {});
  }

  BuildContext? get _sheetContext => _navigatorKey.currentContext;

  void _switchTab(int index) {
    if (_tab == index) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _tab = index);
  }

  void _closeDrawers() {
    _botsKey.currentState?.closeOverlays();
    _sessionKey.currentState?.closeOverlays();
  }

  void _useReference(LibraryReference reference) {
    _sessionKey.currentState?.useLibrary(reference);
    _switchTab(1);
  }

  Future<void> _showAllFeatures() async {
    _closeDrawers();
    final context = _sheetContext;
    if (context == null) return;
    await showAppSheet<void>(
      context,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              const SheetTitleBar('全部功能'),
              ListTile(
                key: const ValueKey('all-features-library'),
                leading: const Icon(AppIcons.files),
                title: const Text('资料库'),
                subtitle: const Text('知识库与共享网页'),
                onTap: () {
                  Navigator.pop(sheet);
                  _switchTab(2);
                },
              ),
              ListTile(
                key: const ValueKey('all-features-bots'),
                leading: const Icon(AppIcons.bot),
                title: const Text('Bots'),
                subtitle: const Text('主理 Bot、群聊与 Bot 市场'),
                onTap: () {
                  Navigator.pop(sheet);
                  _switchTab(0);
                },
              ),
              ListTile(
                key: const ValueKey('all-features-sessions'),
                leading: const Icon(AppIcons.chat),
                title: const Text('会话'),
                subtitle: const Text('云端会话与同账号电脑'),
                onTap: () {
                  Navigator.pop(sheet);
                  _switchTab(1);
                },
              ),
              ListTile(
                key: const ValueKey('all-features-bot-market'),
                leading: const Icon(AppIcons.allFeatures),
                title: const Text('Bot 市场'),
                subtitle: const Text('浏览并选用团队 Bot'),
                onTap: () {
                  Navigator.pop(sheet);
                  _switchTab(0);
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    _botsKey.currentState?.openMarket();
                  });
                },
              ),
              ListTile(
                key: const ValueKey('all-features-devices'),
                leading: const Icon(AppIcons.computer),
                title: const Text('设备'),
                subtitle: const Text('同账号电脑'),
                onTap: () {
                  Navigator.pop(sheet);
                  _switchTab(1);
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    _sessionKey.currentState?.openDevices();
                  });
                },
              ),
              ListTile(
                key: const ValueKey('all-features-update'),
                leading: const Icon(AppIcons.download),
                title: const Text('检查更新'),
                onTap: () {
                  Navigator.pop(sheet);
                  final updater = PengbaoSession.of(sheet)?.updater;
                  final target = _sheetContext;
                  if (updater != null && target != null) {
                    unawaited(checkPengbaoUpdate(target, updater));
                  }
                },
              ),
              ListTile(
                key: const ValueKey('all-features-settings'),
                leading: const Icon(AppIcons.settings),
                title: const Text('设置'),
                onTap: () {
                  Navigator.pop(sheet);
                  unawaited(_showSettings());
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showSettings() async {
    _closeDrawers();
    final context = _sheetContext;
    if (context == null) return;
    await showAppSheet<void>(
      context,
      isScrollControlled: true,
      builder: (sheet) => const _PengbaoSettingsSheet(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final themeMode = ref.watch(settingsProvider.select((s) => s.themeMode));
    final locale = AppLocale.resolve(
      AppLanguageController.initial.locale,
      WidgetsBinding.instance.platformDispatcher.locales,
    );
    AppLocale.use(locale);
    final glyphLocale = AppLocale.glyphLocaleFor(locale);
    return MaterialApp(
      title: AppInfo.name,
      debugShowCheckedModeBanner: false,
      navigatorKey: _navigatorKey,
      theme: buildLightTheme(glyphLocale: glyphLocale, locale: locale),
      darkTheme: buildDarkTheme(glyphLocale: glyphLocale, locale: locale),
      themeMode: themeMode,
      locale: AppLocale.delegateLocale(locale),
      supportedLocales: AppLocale.supported,
      localizationsDelegates: const [L10n.delegate, ...GlobalMaterialLocalizations.delegates],
      builder: (context, child) => MirroredSideInsets(child: child!),
      home: AppBackdrop(
        child: PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            if (_sessionKey.currentState?.closeOverlays() == true) return;
            if (_botsKey.currentState?.closeOverlays() == true) return;
            if (_tab != 1) {
              _switchTab(1);
              return;
            }
            SystemNavigator.pop();
          },
          child: Scaffold(
            backgroundColor: Colors.transparent,
            resizeToAvoidBottomInset: false,
            body: Column(
              children: [
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Offstage(
                        offstage: _tab != 0,
                        child: TickerMode(
                          enabled: _tab == 0,
                          child: PengbaoBotsTab(
                            key: _botsKey,
                            devices: _devices,
                            computer: _computer!,
                            onOpenAllFeatures: _showAllFeatures,
                            onOpenSettings: _showSettings,
                            onSwitchToSessions: () => _switchTab(1),
                            onSwitchToDiscover: () => _switchTab(2),
                          ),
                        ),
                      ),
                      Offstage(
                        offstage: _tab != 1,
                        child: TickerMode(
                          enabled: _tab == 1,
                          child: PengbaoSessionTab(
                            key: _sessionKey,
                            devices: _devices,
                            computer: _computer!,
                            onOpenAllFeatures: _showAllFeatures,
                            onOpenSettings: _showSettings,
                            onSwitchToBots: () => _switchTab(0),
                          ),
                        ),
                      ),
                      Offstage(
                        offstage: _tab != 2,
                        child: TickerMode(
                          enabled: _tab == 2,
                          child: PengbaoDiscoverTab(onUseReference: _useReference),
                        ),
                      ),
                    ],
                  ),
                ),
                _PengbaoBottomNav(index: _tab, onSelected: _switchTab),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PengbaoSettingsSheet extends ConsumerWidget {
  const _PengbaoSettingsSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = PengbaoSession.of(context)!;
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final mode = ref.watch(settingsProvider.select((s) => s.themeMode));
    final notifier = ref.read(settingsProvider.notifier);
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            const SheetTitleBar('账号与设置'),
            ListTile(
              leading: const Icon(AppIcons.account),
              title: const Text('账号'),
              subtitle: Text('鹏宝账号 · ${session.cloud.account}'),
            ),
            const Divider(height: 1),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 14, 16, 4),
              child: Text('主题'),
            ),
            for (final (value, label) in const [
              (ThemeMode.system, '跟随系统'),
              (ThemeMode.light, '浅色'),
              (ThemeMode.dark, '深色'),
            ])
              ListTile(
                key: ValueKey('pengbao-theme-${value.name}'),
                leading: Icon(themeModeIcon(value)),
                title: Text(label),
                trailing: Icon(
                  mode == value ? AppIcons.radioOn : AppIcons.radioOff,
                  color: mode == value ? theme.colorScheme.primary : colors.textTertiary,
                ),
                onTap: () => unawaited(notifier.setThemeMode(value)),
              ),
            const Divider(height: 1),
            ListTile(
              key: const ValueKey('pengbao-settings-update'),
              leading: const Icon(AppIcons.download),
              title: const Text('检查更新'),
              subtitle: Text('当前版本 ${AppInfo.version}'),
              onTap: () {
                Navigator.pop(context);
                final target = _sheetContextOf(context);
                if (target != null) unawaited(checkPengbaoUpdate(target, session.updater));
              },
            ),
            ListTile(
              key: const ValueKey('pengbao-sign-out'),
              leading: Icon(AppIcons.logout, color: colors.danger),
              title: Text('退出登录', style: TextStyle(color: colors.danger)),
              subtitle: const Text('清除本机登录凭据与缓存账号数据'),
              onTap: () async {
                final ok = await showAppDialog<bool>(
                  context: context,
                  builder: (dialog) => AlertDialog(
                    title: const Text('退出登录？'),
                    content: const Text('退出后将返回登录页，本机缓存的当前账号会话会被清除。'),
                    actions: [
                      TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('取消')),
                      FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('退出登录')),
                    ],
                  ),
                );
                if (ok != true || !context.mounted) return;
                Navigator.pop(context);
                session.signOut();
              },
            ),
          ],
        ),
      ),
    );
  }

  static IconData themeModeIcon(ThemeMode mode) => switch (mode) {
    ThemeMode.system => AppIcons.configure,
    ThemeMode.light => AppIcons.showSecret,
    ThemeMode.dark => AppIcons.previewBackdrop,
  };

  static BuildContext? _sheetContextOf(BuildContext context) {
    final navigator = Navigator.maybeOf(context);
    return navigator?.context;
  }
}


/// Bottom navigation that hides itself while the keyboard is up. Kept in its
/// own widget so the keyboard animation never rebuilds the tab subtree.
class _PengbaoBottomNav extends StatelessWidget {
  const _PengbaoBottomNav({required this.index, required this.onSelected});

  final int index;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.viewInsetsOf(context).bottom > 0) return const SizedBox.shrink();
    return NavigationBar(
      height: 64,
      selectedIndex: index,
      onDestinationSelected: onSelected,
      destinations: const [
        NavigationDestination(
          key: ValueKey('pengbao-nav-bots'),
          icon: Icon(AppIcons.bot, size: 22),
          label: 'Bots',
        ),
        NavigationDestination(
          key: ValueKey('pengbao-nav-sessions'),
          icon: Icon(AppIcons.chat, size: 22),
          label: '会话',
        ),
        NavigationDestination(
          key: ValueKey('pengbao-nav-discover'),
          icon: Icon(AppIcons.allFeatures, size: 22),
          label: '发现',
        ),
      ],
    );
  }
}
