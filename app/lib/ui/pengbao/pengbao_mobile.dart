import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;

import '../../app.dart';
import '../../l10n/l10n.dart';
import '../../launch/launch_state.dart';
import '../../launch/startup_trace.dart';
import '../../pengbao/pengbao_service.dart';
import '../../pengbao/pengbao_voice.dart';
import '../../speech/read_aloud.dart';
import '../../state/app_info.dart';
import '../../state/hive_state.dart' show hiveEnabledProvider;
import '../../state/attachments.dart';
import '../launch/launch_overlay.dart';
import '../theme/theme.dart';
import 'pengbao_session.dart';

/// Keep the whole navigator behind sign-in. Losing the session also removes
/// routes pushed over home and disposes the account's drafts and relay.
class PengbaoMobile extends StatefulWidget {
  const PengbaoMobile({super.key, this.service, this.picker, this.overrides = const []});
  final PengbaoService? service;
  final AttachmentPicker? picker;

  /// Extra provider overrides for widget tests of the authenticated shell.
  final List<Override> overrides;

  @override
  State<PengbaoMobile> createState() => _PengbaoMobileState();
}

class _PengbaoMobileState extends State<PengbaoMobile> with WidgetsBindingObserver {
  late final _service = widget.service ?? PengbaoService();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _code = TextEditingController();
  PengbaoCloud? _cloud;
  String? _error;
  bool _busy = false;
  bool _mfa = false;
  bool _recovery = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _service.onSessionLost = _lost;
    unawaited(
      _run(() async {
        await _service.restore();
        if (_service.signedIn) _cloud = await _service.cloud();
      }),
    );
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
    _service.onSessionLost = null;
    _service.close();
    _email.dispose();
    _password.dispose();
    _code.dispose();
    super.dispose();
  }

  void _lost() {
    _code.clear();
    _password.clear();
    _email.clear();
    setState(() {
      _mfa = _recovery = false;
      _cloud = null;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final current = _cloud;
    if (state != AppLifecycleState.resumed || current == null) return;
    unawaited(
      _run(() async {
        final next = await _service.cloud();
        if (current.account != next.account) {
          await _service.signOut();
          throw const PengbaoFailure('账号已变更，请重新登录');
        }
      }),
    );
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
      _error = error is PengbaoFailure ? error.message : '操作未完成，请检查网络或设备存储后重试';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _toggleRecovery() => setState(() => _recovery = !_recovery);

  Future<void> _signIn() => _run(() async {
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
    }
  });

  @override
  Widget build(BuildContext context) {
    if (_cloud case final cloud?) {
      return PengbaoSession(
        service: _service,
        cloud: cloud,
        picker: widget.picker,
        signOut: () => _run(_service.signOut),
        child: ProviderScope(
          overrides: [
            hiveEnabledProvider.overrideWithValue(false),
            readAloudProvider.overrideWith(() => PengbaoReadAloud(cloud)),
            ...widget.overrides,
          ],
          child: const DshApp(),
        ),
      );
    }
    return MaterialApp(
      title: AppInfo.name,
      debugShowCheckedModeBanner: false,
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      supportedLocales: AppLocale.supported,
      localizationsDelegates: const [L10n.delegate, ...GlobalMaterialLocalizations.delegates],
      initialRoute: '/',
      builder: (context, child) => Stack(
        fit: StackFit.expand,
        children: [
          LaunchUnder(child: child!),
          ValueListenableBuilder(
            valueListenable: LaunchController.active,
            builder: (context, launch, _) =>
                launch == null ? const SizedBox.shrink() : LaunchOverlay(controller: launch),
          ),
        ],
      ),
      home: Scaffold(
        appBar: AppBar(
          title: const Text(AppInfo.name),
          actions: [
            if (_service.signedIn)
              TextButton(onPressed: _busy ? null : () => _run(_service.signOut), child: const Text('退出登录')),
          ],
        ),
        body: _busy && _email.text.isEmpty
            ? const Center(child: CircularProgressIndicator())
            : _service.signedIn
            ? Center(
                child: TextButton(
                  onPressed: () => _run(() async {
                    _cloud = await _service.cloud();
                  }),
                  child: Text('${_error ?? ""} · 重试'),
                ),
              )
            : _loginView(),
      ),
    );
  }

  Widget _loginView() => ListView(
    padding: const EdgeInsets.all(24),
    children: [
      Center(child: Image.asset('assets/brand/pengbao.png', width: 82, height: 82)),
      const SizedBox(height: 24),
      const Text('使用鹏宝账号登录', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
      const SizedBox(height: 18),
      TextField(
        controller: _email,
        keyboardType: TextInputType.emailAddress,
        autofillHints: const [AutofillHints.username],
        decoration: const InputDecoration(labelText: '邮箱'),
      ),
      TextField(
        controller: _password,
        obscureText: true,
        autofillHints: const [AutofillHints.password],
        decoration: const InputDecoration(labelText: '密码'),
        onSubmitted: (_) => _signIn(),
      ),
      if (_mfa) ...[
        TextField(
          controller: _code,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(labelText: _recovery ? '恢复码' : 'MFA 验证码'),
        ),
        TextButton(onPressed: () => _toggleRecovery(), child: Text(_recovery ? '使用验证器验证码' : '使用恢复码')),
      ],
      if (_error != null)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ),
      const SizedBox(height: 16),
      FilledButton(
        onPressed: _busy ? null : _signIn,
        child: Text(
          _busy
              ? '正在登录…'
              : _mfa
              ? '验证并登录'
              : '登录',
        ),
      ),
    ],
  );
}
