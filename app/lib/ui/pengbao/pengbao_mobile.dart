import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;

import '../../l10n/l10n.dart';
import '../../links/link_router.dart' show AppLinks;
import '../../launch/launch_state.dart';
import '../../launch/startup_trace.dart';
import '../../pengbao/pengbao_chat_cache.dart';
import '../../pengbao/pengbao_service.dart';
import '../../pengbao/pengbao_update.dart';
import '../../pengbao/pengbao_voice.dart';
import '../../performance/performance_state.dart';
import '../../speech/read_aloud.dart';
import '../../state/app_info.dart';
import '../../state/appearance_state.dart';
import '../../state/hive_state.dart' show hiveEnabledProvider;
import '../../state/attachments.dart';
import '../../state/locale_state.dart';
import '../../state/settings_state.dart';
import '../common/side_insets.dart';
import '../launch/launch_overlay.dart';
import '../theme/theme.dart';
import 'pengbao_home.dart';
import 'pengbao_login.dart';
import 'pengbao_library_preview.dart';
import 'pengbao_session.dart';

/// Keep the whole navigator behind sign-in. Losing the session also removes
/// routes pushed over home and disposes the account's drafts and relay.
class PengbaoMobile extends StatefulWidget {
  const PengbaoMobile({super.key, this.service, this.picker, this.updater, this.overrides = const []});
  final PengbaoService? service;
  final AttachmentPicker? picker;

  /// Android in-app updater; tests inject a disabled/scripted one.
  final PengbaoUpdateController? updater;

  /// Extra provider overrides for widget tests of the authenticated shell.
  final List<Override> overrides;

  @override
  State<PengbaoMobile> createState() => _PengbaoMobileState();
}

class _PengbaoMobileState extends State<PengbaoMobile> with WidgetsBindingObserver {
  late final _service = widget.service ?? PengbaoService();
  late final _updater = widget.updater ?? PengbaoUpdateController(enabled: Platform.isAndroid);
  bool get _ownsUpdater => widget.updater == null;
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _code = TextEditingController();
  final _emailFocus = FocusNode();
  final _passwordFocus = FocusNode();
  final _codeFocus = FocusNode();
  PengbaoCloud? _cloud;
  String? _error;
  bool _busy = false;
  bool _restoring = true;
  bool _mfa = false;
  bool _recovery = false;
  int _loginEpoch = 0;
  final _links=AppLinks();
  final _loginNavigator=GlobalKey<NavigatorState>();
  final _homeNavigator=GlobalKey<NavigatorState>();
  Uri? _pending;
  late final StreamSubscription<Uri> _subscription;

  void _openLink(){
    if(!mounted || _pending==null || _restoring || _busy)return;
    final signedIn=_cloud!=null;
    final nav=(signedIn?_homeNavigator:_loginNavigator).currentState;
    if(nav==null)return;
    final uri=_pending!;
    _pending=null;
    nav.popUntil((route)=>route.isFirst);
    unawaited(nav.push(MaterialPageRoute<void>(builder:(_)=>PengbaoLibraryPreviewPage.shared(
      service:_service,link:uri,login:signedIn?null:(){
        _pending=uri;
        nav.pop();
      },
    ))));
  }


  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _subscription=_links.links.listen((uri){
      if(libraryLinkToken(uri)==null)return;
      _pending=uri;
      _openLink();
    });
    _service.onSessionLost = _lost;
    unawaited(_restore());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _cloud != null) return;
      final launch = LaunchController.active.value;
      if (launch == null) return StartupTrace.finished();
      if (launch.custom == null) launch.skip();
      launch.ready();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _subscription.cancel();
    _links.dispose();
    _service.onSessionLost = null;
    _service.close();
    if (_ownsUpdater) _updater.dispose();
    _email.dispose();
    _password.dispose();
    _code.dispose();
    _emailFocus.dispose();
    _passwordFocus.dispose();
    _codeFocus.dispose();
    super.dispose();
  }

  Future<void> _restore() async {
    await _run(() async {
      await PengbaoChatCache.open();
      await _service.restore();
      if (_service.signedIn) _cloud = await _service.cloud();
    });
    if (mounted) setState(() => _restoring = false);
    WidgetsBinding.instance.addPostFrameCallback((_)=>_openLink());
  }

  void _lost() {
    _code.clear();
    _password.clear();
    _email.clear();
    _loginEpoch++;
    _pending=null;
    setState(() {
      _mfa = _recovery = false;
      _cloud = null;
    });
  }

  @override
  void didChangeLocales(List<Locale>? locales) {
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final current = _cloud;
    if (state != AppLifecycleState.resumed || current == null) return;
    // Verify the account silently: no busy state, no rebuild of the shell.
    unawaited(() async {
      try {
        final next = await _service.cloud();
        if (current.account != next.account) {
          await _service.signOut();
        }
      } catch (_) {
        // Keep the cached signed-in shell on a transient network error.
      }
    }());
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      _error = error is PengbaoFailure ? error.message : appL10n.pengbaoLoginGenericError;
    } finally {
      if (mounted) setState(() => _busy = false);
      if(_cloud!=null) WidgetsBinding.instance.addPostFrameCallback((_)=>_openLink());
    }
  }

  void _toggleRecovery() {
    if (_busy) return;
    setState(() {
      _recovery = !_recovery;
      _code.clear();
    });
    _codeFocus.requestFocus();
  }

  Future<void> _signIn() => _run(() async {
    await PengbaoChatCache.open();
    final complete = await _service.signIn(
      _email.text.trim(),
      _password.text,
      code: _mfa ? _code.text.trim() : null,
      recovery: _recovery,
    );
    if (!mounted) return;
    _mfa = !complete;
    if (complete) {
      _code.clear();
      _password.clear();
      _cloud = await _service.cloud();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _mfa) _codeFocus.requestFocus();
      });
    }
  });

  @override
  Widget build(BuildContext context) {
    if (_cloud case final cloud?) {
      return PengbaoSession(
        service: _service,
        cloud: cloud,
        updater: _updater,
        picker: widget.picker,
        signOut: () => _run(_service.signOut),
        child: ProviderScope(
          key: ObjectKey(cloud),
          overrides: [
            hiveEnabledProvider.overrideWithValue(false),
            readAloudProvider.overrideWith(() => PengbaoReadAloud(cloud)),
            ...widget.overrides,
          ],
          child: PengbaoHome(key: ObjectKey(cloud),navigatorKey:_homeNavigator),
        ),
      );
    }
    return ProviderScope(
      key: ValueKey('pengbao-login-$_loginEpoch'),
      overrides: [hiveEnabledProvider.overrideWithValue(false), ...widget.overrides],
      child: Consumer(
        builder: (context, ref, _) {
          final locale = AppLocale.resolve(
            AppLanguageController.initial.locale,
            WidgetsBinding.instance.platformDispatcher.locales,
          );
          AppLocale.use(locale);
          final glyphLocale = AppLocale.glyphLocaleFor(locale);
          final themeMode = ref.watch(settingsProvider.select((s) => s.themeMode));
          final accent = ref.watch(accentProvider);
          final themePack = ref.watch(activeThemePackProvider);
          final loadedFonts = themePack == null ? const <String, String>{} : ref.watch(activeThemeFontsProvider);
          final glassBlur = ref.watch(performanceDefaultsProvider.select((p) => p.blur));
          return MaterialApp(
            title: AppInfo.name,
            debugShowCheckedModeBanner: false,
            theme: buildLightTheme(
              accent: accent,
              glassBlur: glassBlur,
              glyphLocale: glyphLocale,
              locale: locale,
              themePack: themePack,
              loadedFonts: loadedFonts,
            ),
            darkTheme: buildDarkTheme(
              accent: accent,
              glassBlur: glassBlur,
              glyphLocale: glyphLocale,
              locale: locale,
              themePack: themePack,
              loadedFonts: loadedFonts,
            ),
            themeMode: themeMode,
            locale: AppLocale.delegateLocale(locale),
            supportedLocales: AppLocale.supported,
            localizationsDelegates: const [L10n.delegate, ...GlobalMaterialLocalizations.delegates],
            initialRoute: '/', navigatorKey:_loginNavigator,
            builder: (context, child) => Stack(
              fit: StackFit.expand,
              children: [
                LaunchUnder(child: MirroredSideInsets(child: child!)),
                ValueListenableBuilder(
                  valueListenable: LaunchController.active,
                  builder: (context, launch, _) =>
                      launch == null ? const SizedBox.shrink() : LaunchOverlay(controller: launch),
                ),
              ],
            ),
            home: _home(),
          );
        },
      ),
    );
  }

  Widget _home() {
    if (_restoring) return const PengbaoLoginLoadingView();
    if (_service.signedIn) {
      return PengbaoLoginRetryView(
        error: _error,
        busy: _busy,
        onRetry: () => _run(() async {
          _cloud = await _service.cloud();
        }),
        onSignOut: () => _run(_service.signOut),
      );
    }
    return PengbaoLoginForm(
      email: _email,
      password: _password,
      code: _code,
      emailFocus: _emailFocus,
      passwordFocus: _passwordFocus,
      codeFocus: _codeFocus,
      busy: _busy,
      mfa: _mfa,
      recovery: _recovery,
      error: _error,
      onSubmit: _signIn,
      onToggleRecovery: _toggleRecovery,
    );
  }
}
