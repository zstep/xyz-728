// The lightweight authenticated Pengbao shell: three persistent tabs (Bots /
// 会话 / 发现), a floating Liquid Glass bottom capsule, and lightweight
// settings/all-features sheets. It deliberately does not mount DshApp's
// upstream tree or HomeShell.

import 'dart:async';

import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../performance/performance_state.dart';
import '../../pengbao/pengbao_computer.dart';
import '../../pengbao/pengbao_relay.dart' show DesktopDevice;
import '../../pengbao/pengbao_service.dart' show PengbaoCloud;
import '../../pengbao/pengbao_update.dart';
import '../../state/app_info.dart';
import '../../state/appearance_state.dart';
import '../../state/locale_state.dart';
import '../../state/settings_state.dart';
import '../common/app_dialog.dart';
import '../common/app_sheet.dart';
import '../common/side_insets.dart';
import '../common/sheet_title_bar.dart';
import '../pengbao/pengbao_session.dart';
import '../pengbao/pengbao_update_sheet.dart';
import '../settings/appearance/appearance_page.dart' show CustomAccentPanel, PalettePicker;
import '../settings/appearance/theme_packs_section.dart' show ThemePacksSection;
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'pengbao_bots_tab.dart';
import 'pengbao_discover_tab.dart';
import 'pengbao_session_tab.dart';

/// The theme-carrying root: rebuilds its [ThemeData] only when the appearance
/// inputs change, never when the shell switches tabs.
class PengbaoHome extends ConsumerStatefulWidget {
  const PengbaoHome({super.key, this.navigatorKey});
  final GlobalKey<NavigatorState>? navigatorKey;

  @override
  ConsumerState<PengbaoHome> createState() => _PengbaoHomeState();
}

class _PengbaoHomeState extends ConsumerState<PengbaoHome> with WidgetsBindingObserver {
  late final _navigatorKey = widget.navigatorKey ?? GlobalKey<NavigatorState>();
  AppAccent? _themeAccent;
  ThemePack? _themePack;
  Map<String, String>? _themeFonts;
  bool? _themeBlur;
  Locale? _themeLocale;
  Locale? _themeGlyph;
  ThemeData? _lightTheme;
  ThemeData? _darkTheme;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeLocales(List<Locale>? locales) {
    if (mounted) setState(() {});
  }

  ThemeData _theme({
    required bool dark,
    required AppAccent accent,
    required ThemePack? themePack,
    required Map<String, String> loadedFonts,
    required bool glassBlur,
    required Locale? locale,
    required Locale? glyphLocale,
  }) {
    final stale =
        _lightTheme == null ||
        _darkTheme == null ||
        _themeAccent != accent ||
        !identical(_themePack, themePack) ||
        _themeBlur != glassBlur ||
        _themeLocale != locale ||
        _themeGlyph != glyphLocale ||
        !mapEquals(_themeFonts, loadedFonts);
    if (stale) {
      _themeAccent = accent;
      _themePack = themePack;
      _themeFonts = Map<String, String>.of(loadedFonts);
      _themeBlur = glassBlur;
      _themeLocale = locale;
      _themeGlyph = glyphLocale;
      _lightTheme = buildLightTheme(
        accent: accent,
        glassBlur: glassBlur,
        glyphLocale: glyphLocale,
        locale: locale,
        themePack: themePack,
        loadedFonts: loadedFonts,
      );
      _darkTheme = buildDarkTheme(
        accent: accent,
        glassBlur: glassBlur,
        glyphLocale: glyphLocale,
        locale: locale,
        themePack: themePack,
        loadedFonts: loadedFonts,
      );
    }
    return dark ? _darkTheme! : _lightTheme!;
  }

  @override
  Widget build(BuildContext context) {
    final themeMode = ref.watch(settingsProvider.select((s) => s.themeMode));
    final accent = ref.watch(accentProvider);
    final themePack = ref.watch(activeThemePackProvider);
    final loadedFonts = themePack == null ? const <String, String>{} : ref.watch(activeThemeFontsProvider);
    final glassBlur = ref.watch(performanceDefaultsProvider.select((p) => p.blur));
    final locale = AppLocale.resolve(
      AppLanguageController.initial.locale,
      WidgetsBinding.instance.platformDispatcher.locales,
    );
    AppLocale.use(locale);
    final glyphLocale = AppLocale.glyphLocaleFor(locale);
    ThemeData themeFor(bool dark) => _theme(
      dark: dark,
      accent: accent,
      themePack: themePack,
      loadedFonts: loadedFonts,
      glassBlur: glassBlur,
      locale: locale,
      glyphLocale: glyphLocale,
    );
    return MaterialApp(
      title: AppInfo.name,
      debugShowCheckedModeBanner: false,
      navigatorKey: _navigatorKey,
      theme: themeFor(false),
      darkTheme: themeFor(true),
      themeMode: themeMode,
      // Theme switches are instant: the shell's animated theme interpolation
      // would repaint and relayout the whole tree on every theme change.
      themeAnimationDuration: Duration.zero,
      locale: AppLocale.delegateLocale(locale),
      supportedLocales: AppLocale.supported,
      localizationsDelegates: const [L10n.delegate, ...GlobalMaterialLocalizations.delegates],
      builder: (context, child) => MirroredSideInsets(child: child!),
      home: const _PengbaoShell(),
    );
  }
}

class _PengbaoShell extends ConsumerStatefulWidget {
  const _PengbaoShell();

  @override
  ConsumerState<_PengbaoShell> createState() => _PengbaoShellState();
}

class _PengbaoShellState extends ConsumerState<_PengbaoShell> {
  int _tab = 1;
  int _epoch = 0;
  PengbaoCloud? _cloud;
  final _botsKey = GlobalKey<PengbaoBotsTabState>();
  final _sessionKey = GlobalKey<PengbaoSessionTabState>();
  final _discoverKey = GlobalKey<PengbaoDiscoverTabState>();
  final _devices = ValueNotifier<List<DesktopDevice>>(const []);
  PengbaoComputer? _computer;
  Timer? _updateCheck;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final session = PengbaoSession.of(context);
    if (session == null) return;
    if (identical(_cloud, session.cloud) && _computer != null) return;
    final changed = _cloud != null;
    _cloud = session.cloud;
    _computer?.dispose();
    _computer = PengbaoComputer(session.cloud);
    _devices.value = const [];
    if (changed) {
      _tab = 1;
      _epoch++;
    }
  }

  @override
  void initState() {
    super.initState();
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
    _updateCheck?.cancel();
    _devices.dispose();
    _computer?.dispose();
    super.dispose();
  }

  void _switchTab(int index) {
    _closeDrawers();
    if (_tab == index) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _tab = index);
  }

  void _closeDrawers() {
    _botsKey.currentState?.closeOverlays();
    _sessionKey.currentState?.closeOverlays();
  }

  Future<void> _showAllFeatures() async {
    _closeDrawers();
    final context = this.context;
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
                key: const ValueKey('all-features-appearance'),
                leading: const Icon(AppIcons.theme),
                title: const Text('外观与主题'),
                subtitle: const Text('明暗、配色、主题包与玻璃效果'),
                onTap: () {
                  Navigator.pop(sheet);
                  unawaited(_showAppearance());
                },
              ),
              ListTile(
                key: const ValueKey('all-features-update'),
                leading: const Icon(AppIcons.download),
                title: const Text('检查更新'),
                onTap: () {
                  Navigator.pop(sheet);
                  final updater = PengbaoSession.of(sheet)?.updater;
                  if (updater != null) unawaited(checkPengbaoUpdate(context, updater));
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
    await showAppSheet<void>(
      context,
      isScrollControlled: true,
      builder: (sheet) => const _PengbaoSettingsSheet(),
    );
  }

  Future<void> _showAppearance() async {
    _closeDrawers();
    await showAppSheet<void>(
      context,
      isScrollControlled: true,
      builder: (sheet) => const _PengbaoAppearanceSheet(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final computer = _computer!;
    final brightness = Theme.of(context).brightness;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: dshSystemOverlay(brightness),
      child: AppBackdrop(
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
                  // The bottom bar owns the device's bottom safe area. Tabs sit
                  // above it (or above the keyboard), so they must not pad it
                  // again or the composer drifts far from the bar.
                  child: _PengbaoRemoveBottomPadding(
                    child: KeyedSubtree(
                      key: ValueKey('pengbao-tabs-$_epoch'),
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
                                computer: computer,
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
                                computer: computer,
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
                              child: PengbaoDiscoverTab(
                                key: _discoverKey,
                                add: (refs) {
                                  _switchTab(1);
                                  _sessionKey.currentState?.useLibrary(refs);
                                },
                                openChat: (id) {
                                  _switchTab(1);
                                  unawaited(_sessionKey.currentState?.openLibraryChat(id));
                                },
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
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
    final colors = DshColors.of(context);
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
              key: const ValueKey('pengbao-settings-account'),
              leading: const Icon(AppIcons.account),
              title: const Text('账号'),
              subtitle: Text('鹏宝账号 · ${session.cloud.account}'),
            ),
            const Divider(height: 1),
            const _PengbaoThemeModeRows(),
            ListTile(
              key: const ValueKey('pengbao-appearance'),
              leading: const Icon(AppIcons.theme),
              title: const Text('外观与主题'),
              subtitle: const Text('配色、主题包与玻璃效果'),
              trailing: const Icon(AppIcons.disclosure, size: 16),
              onTap: () {
                Navigator.pop(context);
                final target = _sheetContextOf(context);
                if (target != null) {
                  unawaited(
                    showAppSheet<void>(
                      target,
                      isScrollControlled: true,
                      builder: (sheet) => const _PengbaoAppearanceSheet(),
                    ),
                  );
                }
              },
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

  static BuildContext? _sheetContextOf(BuildContext context) {
    final navigator = Navigator.maybeOf(context);
    return navigator?.context;
  }
}

class _PengbaoAppearanceSheet extends StatelessWidget {
  const _PengbaoAppearanceSheet();

  @override
  Widget build(BuildContext context) => const SafeArea(
    top: false,
    child: SingleChildScrollView(
      padding: EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          SheetTitleBar('外观与主题'),
          _PengbaoAppearanceSections(),
        ],
      ),
    ),
  );
}

class _PengbaoThemeModeRows extends ConsumerWidget {
  const _PengbaoThemeModeRows();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final mode = ref.watch(settingsProvider.select((s) => s.themeMode));
    final notifier = ref.read(settingsProvider.notifier);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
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
            leading: Icon(_themeModeIcon(value)),
            title: Text(label),
            trailing: Icon(
              mode == value ? AppIcons.radioOn : AppIcons.radioOff,
              color: mode == value ? theme.colorScheme.primary : colors.textTertiary,
            ),
            onTap: () => unawaited(notifier.setThemeMode(value)),
          ),
      ],
    );
  }
}

/// Lightweight appearance controls sharing the app's existing settings,
/// appearance and theme-pack providers.
class _PengbaoAppearanceSections extends ConsumerWidget {
  const _PengbaoAppearanceSections();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final appearance = ref.watch(appearanceProvider);
    final blur = ref.watch(performanceDefaultsProvider.select((p) => p.blur));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        const _PengbaoThemeModeRows(),
        const Divider(height: 1),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 14, 16, 4),
          child: Text('配色'),
        ),
        const PalettePicker(),
        if (appearance.source == AccentSource.custom) const CustomAccentPanel(),
        const Divider(height: 1),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 14, 16, 4),
          child: Text('主题包'),
        ),
        const ThemePacksSection(),
        const Divider(height: 1),
        SwitchListTile(
          key: const ValueKey('pengbao-glass-blur'),
          secondary: const Icon(AppIcons.previewBackdrop),
          title: const Text('玻璃模糊'),
          subtitle: const Text('使用半透明毛玻璃效果；关闭后改为近乎不透明的表面'),
          value: blur,
          onChanged: (value) => unawaited(ref.read(performancePrefsProvider.notifier).setBlur(value)),
        ),
      ],
    );
  }
}

IconData _themeModeIcon(ThemeMode mode) => switch (mode) {
  ThemeMode.system => AppIcons.configure,
  ThemeMode.light => AppIcons.showSecret,
  ThemeMode.dark => AppIcons.previewBackdrop,
};


/// Removes the outer safe-area bottom padding for the tab subtree without
/// subscribing the whole shell to keyboard inset changes.
class _PengbaoRemoveBottomPadding extends StatelessWidget {
  const _PengbaoRemoveBottomPadding({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      MediaQuery.removePadding(context: context, removeBottom: true, child: child);
}

/// Compact icon-only bottom navigation: a floating static-glass capsule
/// (208×48 in a 52dp slot) that hides itself while the keyboard is up. Kept in
/// its own widget so the keyboard animation never rebuilds the tab subtree.
/// Labels remain as semantics labels for accessibility.
class _PengbaoBottomNav extends StatelessWidget {
  const _PengbaoBottomNav({required this.index, required this.onSelected});

  final int index;
  final ValueChanged<int> onSelected;

  static const _items = [
    (key: 'pengbao-nav-bots', icon: AppIcons.bot, active: AppIcons.bot, label: 'Bots'),
    (key: 'pengbao-nav-sessions', icon: AppIcons.chat, active: AppIcons.chatActive, label: '会话'),
    (key: 'pengbao-nav-discover', icon: AppIcons.allFeatures, active: AppIcons.allFeatures, label: '发现'),
  ];

  static const double _slot = 52;
  static const double _itemWidth = 64;
  static const double _capsuleHeight = 48;
  static const double _inset = 8;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.viewInsetsOf(context).bottom > 0) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    final capsuleWidth = _itemWidth * _items.length + _inset * 2;
    return SafeArea(
      top: false,
      child: SizedBox(
        height: _slot,
        child: Center(
          child: SizedBox(
            height: _slot,
            width: capsuleWidth,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Positioned(
                  left: 0,
                  right: 0,
                  top: (_slot - _capsuleHeight) / 2,
                  bottom: (_slot - _capsuleHeight) / 2,
                  child: GlassSurface(
                    tier: GlassTier.bar,
                    borderRadius: const BorderRadius.all(Radius.circular(_capsuleHeight / 2)),
                    child: const SizedBox.expand(),
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < _items.length; i++)
                      SizedBox(
                        width: _itemWidth,
                        height: _slot,
                        child: Semantics(
                          button: true,
                          selected: i == index,
                          label: _items[i].label,
                          child: InkWell(
                            key: ValueKey(_items[i].key),
                            borderRadius: BorderRadius.circular(18),
                            onTap: () => onSelected(i),
                            child: SizedBox.expand(
                              child: Center(
                                child: AnimatedContainer(
                                  duration: AppMotion.of(context, AppMotion.quick),
                                  curve: AppMotion.std,
                                  width: 48,
                                  height: 32,
                                  decoration: BoxDecoration(
                                    color: i == index ? primary.withValues(alpha: 0.14) : Colors.transparent,
                                    borderRadius: BorderRadius.circular(16),
                                    border: i == index
                                        ? Border.all(color: primary.withValues(alpha: 0.22), width: 0.75)
                                        : null,
                                  ),
                                  child: Icon(
                                    i == index ? _items[i].active : _items[i].icon,
                                    size: 24,
                                    color: i == index ? primary : theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
