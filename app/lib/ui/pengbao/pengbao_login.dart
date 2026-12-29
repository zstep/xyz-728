import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/l10n.dart';
import '../../state/app_info.dart';
import '../common/fade_in.dart';
import '../common/pressable.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';

/// Login for 鹏宝 AI, shared by Android, iOS and HarmonyOS.
///
/// The background and form glass come from the same themes as the authenticated
/// shell; the teal → azure accents come from the 青鸟 mark (`pengbao.png`).
class PengbaoLoginForm extends StatefulWidget {
  const PengbaoLoginForm({
    super.key,
    required this.email,
    required this.password,
    required this.code,
    required this.emailFocus,
    required this.passwordFocus,
    required this.codeFocus,
    required this.busy,
    required this.mfa,
    required this.recovery,
    required this.error,
    required this.onSubmit,
    required this.onToggleRecovery,
  });

  final TextEditingController email;
  final TextEditingController password;
  final TextEditingController code;
  final FocusNode emailFocus;
  final FocusNode passwordFocus;
  final FocusNode codeFocus;
  final bool busy;
  final bool mfa;
  final bool recovery;
  final String? error;
  final VoidCallback onSubmit;
  final VoidCallback onToggleRecovery;

  @override
  State<PengbaoLoginForm> createState() => _PengbaoLoginFormState();
}

class _PengbaoLoginFormState extends State<PengbaoLoginForm> {
  bool _obscure = true;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final colors = DshColors.of(context);
    final accent = _Brand.accent(context);
    final busy = widget.busy;

    return _LoginFrame(
      builder: (context, compact) {
        final medallion = compact ? 72.0 : 96.0;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: _MedallionArrival(child: _BrandMedallion(size: medallion)),
            ),
            SizedBox(height: compact ? 10 : 14),
            FadeSlideIn(
              index: 0,
              child: Text(
                AppInfo.wordmark,
                textAlign: TextAlign.center,
                style: AppType.wordmark(size: compact ? 17 : 20, color: scheme.onSurface).copyWith(letterSpacing: 2.4),
              ),
            ),
            SizedBox(height: compact ? 12 : 20),
            FadeSlideIn(
              index: 1,
              child: Text(
                l10n.pengbaoLoginWelcome,
                textAlign: TextAlign.center,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: accent,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 1.8,
                ),
              ),
            ),
            const SizedBox(height: 6),
            FadeSlideIn(
              index: 2,
              child: Text(
                l10n.pengbaoLoginTitle,
                textAlign: TextAlign.center,
                style: theme.textTheme.headlineMedium?.copyWith(
                  fontSize: compact ? 21 : 24,
                  height: 1.3,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
              ),
            ),
            const SizedBox(height: 8),
            FadeSlideIn(
              index: 3,
              child: Text(
                l10n.pengbaoLoginSubtitle,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant, height: 1.5),
              ),
            ),
            SizedBox(height: compact ? 14 : 24),
            FadeSlideIn(
              index: 4,
              child: GlassSurface(
                tier: GlassTier.chrome,
                borderRadius: AppShape.radiusXl,
                padding: const EdgeInsets.fromLTRB(20, 22, 20, 20),
                child: AutofillGroup(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _LoginField(
                        controller: widget.email,
                        focusNode: widget.emailFocus,
                        label: l10n.pengbaoLoginEmailLabel,
                        hint: l10n.pengbaoLoginEmailHint,
                        icon: AppIcons.mail,
                        enabled: !busy,
                        keyboardType: TextInputType.emailAddress,
                        autofillHints: const [AutofillHints.username, AutofillHints.email],
                        textInputAction: TextInputAction.next,
                        autocorrect: false,
                        enableSuggestions: false,
                        onSubmitted: (_) {
                          if (!busy) widget.passwordFocus.requestFocus();
                        },
                      ),
                      const SizedBox(height: 14),
                      _LoginField(
                        controller: widget.password,
                        focusNode: widget.passwordFocus,
                        label: l10n.pengbaoLoginPasswordLabel,
                        hint: l10n.pengbaoLoginPasswordHint,
                        icon: AppIcons.lock,
                        enabled: !busy,
                        obscureText: _obscure,
                        autocorrect: false,
                        enableSuggestions: false,
                        enableIMEPersonalizedLearning: false,
                        keyboardType: TextInputType.visiblePassword,
                        autofillHints: const [AutofillHints.password],
                        textInputAction: widget.mfa ? TextInputAction.next : TextInputAction.done,
                        onSubmitted: (_) {
                          if (busy) return;
                          if (widget.mfa) {
                            widget.codeFocus.requestFocus();
                          } else {
                            widget.onSubmit();
                          }
                        },
                        suffixIcon: IconButton(
                          tooltip: _obscure ? l10n.pengbaoLoginShowPassword : l10n.pengbaoLoginHidePassword,
                          onPressed: busy ? null : () => setState(() => _obscure = !_obscure),
                          icon: AnimatedSwitcher(
                            duration: AppMotion.of(context, AppMotion.quick),
                            transitionBuilder: (child, animation) => FadeTransition(opacity: animation, child: child),
                            child: Icon(
                              _obscure ? AppIcons.showSecret : AppIcons.hideSecret,
                              key: ValueKey(_obscure),
                              size: 20,
                            ),
                          ),
                        ),
                      ),
                      AnimatedSize(
                        duration: AppMotion.of(context, AppMotion.standard),
                        curve: AppMotion.enter,
                        alignment: Alignment.topCenter,
                        child: widget.mfa ? _mfaSection(context, l10n, busy) : const SizedBox(width: double.infinity),
                      ),
                      AnimatedSize(
                        duration: AppMotion.of(context, AppMotion.standard),
                        curve: AppMotion.enter,
                        alignment: Alignment.topCenter,
                        child: widget.error == null
                            ? const SizedBox(width: double.infinity)
                            : Padding(
                                padding: const EdgeInsets.only(top: 14),
                                child: _ErrorBanner(message: widget.error!),
                              ),
                      ),
                      const SizedBox(height: 16),
                      _PrimaryButton(
                        label: busy
                            ? l10n.pengbaoLoginBusy
                            : widget.mfa
                            ? l10n.pengbaoLoginMfaButton
                            : l10n.commonSignIn,
                        busy: busy,
                        onPressed: busy ? null : widget.onSubmit,
                      ),
                      const SizedBox(height: 14),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(AppIcons.lock, size: 14, color: colors.textTertiary),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              l10n.pengbaoLoginStorageHint,
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary, height: 1.4),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (!widget.mfa) ...[
              SizedBox(height: compact ? 14 : 18),
              FadeSlideIn(
                index: 5,
                child: Text(
                  l10n.appSlogan,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary, letterSpacing: 0.4),
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _mfaSection(BuildContext context, L10n l10n, bool busy) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final accent = _Brand.accent(context);
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(AppIcons.verified, size: 16, color: accent),
              const SizedBox(width: 6),
              Text(
                l10n.pengbaoLoginMfaBadge,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: accent,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.3,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            widget.recovery ? l10n.pengbaoLoginRecoveryHint : l10n.pengbaoLoginMfaHint,
            style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary, height: 1.4),
          ),
          const SizedBox(height: 12),
          _LoginField(
            controller: widget.code,
            focusNode: widget.codeFocus,
            label: widget.recovery ? l10n.pengbaoLoginRecoveryLabel : l10n.pengbaoLoginMfaLabel,
            hint: widget.recovery ? l10n.pengbaoLoginRecoveryFieldHint : l10n.pengbaoLoginMfaFieldHint,
            icon: widget.recovery ? AppIcons.apiKey : AppIcons.verified,
            enabled: !busy,
            keyboardType: widget.recovery ? TextInputType.text : TextInputType.number,
            autofillHints: widget.recovery ? null : const [AutofillHints.oneTimeCode],
            textInputAction: TextInputAction.done,
            autocorrect: false,
            enableSuggestions: false,
            onSubmitted: (_) {
              if (!busy) widget.onSubmit();
            },
          ),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton(
              onPressed: busy ? null : widget.onToggleRecovery,
              style: TextButton.styleFrom(
                foregroundColor: accent,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                minimumSize: const Size(0, 36),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                textStyle: theme.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w600),
              ),
              child: Text(widget.recovery ? l10n.pengbaoLoginUseAuthenticator : l10n.pengbaoLoginUseRecovery),
            ),
          ),
        ],
      ),
    );
  }
}

/// Shown while the saved session is checked at launch.
class PengbaoLoginLoadingView extends StatelessWidget {
  const PengbaoLoginLoadingView({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return _LoginFrame(
      builder: (context, compact) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: _MedallionArrival(child: _BrandMedallion(size: compact ? 72 : 88)),
          ),
          const SizedBox(height: 14),
          Text(
            AppInfo.wordmark,
            textAlign: TextAlign.center,
            style: AppType.wordmark(size: 20, color: scheme.onSurface).copyWith(letterSpacing: 2.4),
          ),
          const SizedBox(height: 40),
          Center(
            child: SizedBox.square(
              dimension: 24,
              child: CircularProgressIndicator(strokeWidth: 2.4, color: _Brand.accent(context)),
            ),
          ),
          const SizedBox(height: 14),
          Text(
            l10n.pengbaoLoginRestoring,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

/// The account is signed in but its cloud session could not be opened yet.
class PengbaoLoginRetryView extends StatelessWidget {
  const PengbaoLoginRetryView({
    super.key,
    required this.error,
    required this.busy,
    required this.onRetry,
    required this.onSignOut,
  });

  final String? error;
  final bool busy;
  final VoidCallback onRetry;
  final VoidCallback onSignOut;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final colors = DshColors.of(context);
    return _LoginFrame(
      builder: (context, compact) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton.icon(
              onPressed: busy ? null : onSignOut,
              icon: const Icon(AppIcons.logout, size: 18),
              label: Text(l10n.commonSignOut),
              style: TextButton.styleFrom(foregroundColor: scheme.onSurfaceVariant),
            ),
          ),
          SizedBox(height: compact ? 12 : 24),
          Center(
            child: _MedallionArrival(child: _BrandMedallion(size: compact ? 72 : 88)),
          ),
          const SizedBox(height: 16),
          Text(
            l10n.pengbaoLoginRetryTitle,
            textAlign: TextAlign.center,
            style: theme.textTheme.headlineSmall?.copyWith(fontSize: 22, height: 1.3, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          Text(
            error ?? l10n.pengbaoLoginRetrySubtitle,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: error == null ? scheme.onSurfaceVariant : colors.danger,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 24),
          _PrimaryButton(label: l10n.commonRetry, busy: busy, onPressed: busy ? null : onRetry),
        ],
      ),
    );
  }
}

class _LoginFrame extends StatelessWidget {
  const _LoginFrame({required this.builder});

  final Widget Function(BuildContext context, bool compact) builder;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: dshSystemOverlay(theme.brightness),
      child: AppBackdrop(
        glow: false,
        child: Scaffold(
          backgroundColor: Colors.transparent,
          body: Stack(
            fit: StackFit.expand,
            children: [
              Positioned.fill(
                child: IgnorePointer(
                  child: RepaintBoundary(
                    child: CustomPaint(painter: _AtmospherePainter(dark: dark)),
                  ),
                ),
              ),
              SafeArea(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
                    final compact = keyboard || constraints.maxHeight < 660;
                    final top = compact ? 12.0 : 28.0;
                    final bottom = compact ? 16.0 : 24.0;
                    return SingleChildScrollView(
                      padding: EdgeInsets.fromLTRB(20, top, 20, bottom),
                      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                      physics: const ClampingScrollPhysics(),
                      child: ConstrainedBox(
                        constraints: BoxConstraints(minHeight: math.max(0, constraints.maxHeight - top - bottom)),
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 420),
                            child: builder(context, compact),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Teal and azure light behind the page, echoing the 青鸟 mark.
class _AtmospherePainter extends CustomPainter {
  const _AtmospherePainter({required this.dark});

  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final span = math.max(size.width, size.height);
    void glow(Offset center, double radius, Color color) {
      final paint = Paint()
        ..shader = RadialGradient(colors: [color, color.withValues(alpha: 0)])
            .createShader(Rect.fromCircle(center: center, radius: radius));
      canvas.drawCircle(center, radius, paint);
    }

    glow(Offset(size.width * 0.5, size.height * 0.12), span * 0.62, _Brand.teal.withValues(alpha: dark ? 0.20 : 0.16));
    glow(
      Offset(size.width * 0.92, size.height * 0.72),
      span * 0.55,
      _Brand.azure.withValues(alpha: dark ? 0.14 : 0.12),
    );
    glow(Offset(size.width * 0.06, size.height * 0.88), span * 0.45, _Brand.teal.withValues(alpha: dark ? 0.09 : 0.09));
  }

  @override
  bool shouldRepaint(_AtmospherePainter oldDelegate) => oldDelegate.dark != dark;
}

class _Brand {
  static const teal = Color(0xFF22B8B4);
  static const azure = Color(0xFF2F7DE1);
  static const deepTeal = Color(0xFF0B7F7F);
  static const deepAzure = Color(0xFF1D5FD0);
  static const _nightInk = Color(0xFF5BE0D4);
  static const _dayInk = Color(0xFF0A6F6F);

  static Color accent(BuildContext context) => Theme.of(context).brightness == Brightness.dark ? _nightInk : _dayInk;

  static Color glow(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark ? teal : const Color(0xFF0F9D96);

  // Dark enough for white button text (contrast > 4.5:1 across the gradient).
  static const buttonGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [deepTeal, deepAzure],
  );
}

class _BrandMedallion extends StatelessWidget {
  const _BrandMedallion({required this.size});

  final double size;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final halo = size * 2.2;
    final logo = size * 0.62;
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: OverflowBox(
              maxWidth: halo,
              maxHeight: halo,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: RadialGradient(
                      colors: [
                        _Brand.teal.withValues(alpha: dark ? 0.26 : 0.18),
                        _Brand.azure.withValues(alpha: dark ? 0.10 : 0.08),
                        _Brand.teal.withValues(alpha: 0),
                      ],
                      stops: const [0, 0.55, 1],
                    ),
                  ),
                ),
              ),
            ),
          ),
          Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: dark
                    ? const [Color(0xFF24343F), Color(0xFF151F29)]
                    : const [Color(0xFFFFFFFF), Color(0xFFE3F4F8)],
              ),
              border: Border.all(color: _Brand.teal.withValues(alpha: dark ? 0.42 : 0.28), width: 1.2),
              boxShadow: [
                BoxShadow(
                  color: _Brand.teal.withValues(alpha: dark ? 0.20 : 0.16),
                  blurRadius: size * 0.42,
                  spreadRadius: -size * 0.10,
                  offset: Offset(0, size * 0.12),
                ),
                BoxShadow(
                  color: Theme.of(context).colorScheme.shadow.withValues(alpha: dark ? 0.35 : 0.10),
                  blurRadius: size * 0.18,
                  offset: Offset(0, size * 0.06),
                ),
              ],
            ),
            child: Stack(
              alignment: Alignment.center,
              children: [
                Positioned.fill(
                  child: Padding(
                    padding: EdgeInsets.all(size * 0.085),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white.withValues(alpha: dark ? 0.12 : 0.75)),
                      ),
                    ),
                  ),
                ),
                Image.asset(
                  'assets/brand/pengbao.png',
                  // The 青鸟 source is 542 × 568.
                  width: logo * 0.954,
                  height: logo,
                  filterQuality: FilterQuality.high,
                  semanticLabel: AppInfo.wordmark,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MedallionArrival extends StatefulWidget {
  const _MedallionArrival({required this.child});

  final Widget child;

  @override
  State<_MedallionArrival> createState() => _MedallionArrivalState();
}

class _MedallionArrivalState extends State<_MedallionArrival> with SingleTickerProviderStateMixin {
  late final AnimationController _arrive = AnimationController(vsync: this, duration: AppMotion.slow);
  late final Animation<double> _curve = CurvedAnimation(parent: _arrive, curve: AppMotion.enter);
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (AppMotion.reduced(context)) {
      _arrive.value = 1;
    } else {
      _arrive.forward();
    }
  }

  @override
  void dispose() {
    _arrive.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _curve,
    builder: (context, child) => Opacity(
      opacity: _curve.value,
      child: Transform.scale(scale: 0.92 + 0.08 * _curve.value, child: child),
    ),
    child: widget.child,
  );
}

class _LoginField extends StatelessWidget {
  const _LoginField({
    required this.controller,
    required this.focusNode,
    required this.label,
    required this.hint,
    required this.icon,
    required this.enabled,
    this.obscureText = false,
    this.keyboardType,
    this.autofillHints,
    this.textInputAction,
    this.autocorrect = true,
    this.enableSuggestions = true,
    this.enableIMEPersonalizedLearning = true,
    this.onSubmitted,
    this.suffixIcon,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String label;
  final String hint;
  final IconData icon;
  final bool enabled;
  final bool obscureText;
  final TextInputType? keyboardType;
  final Iterable<String>? autofillHints;
  final TextInputAction? textInputAction;
  final bool autocorrect;
  final bool enableSuggestions;
  final bool enableIMEPersonalizedLearning;
  final ValueChanged<String>? onSubmitted;
  final Widget? suffixIcon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final colors = DshColors.of(context);
    final dark = scheme.brightness == Brightness.dark;
    final accent = _Brand.accent(context);
    return ListenableBuilder(
      listenable: focusNode,
      builder: (context, _) {
        final focused = focusNode.hasFocus && enabled;
        final borderColor = focused ? accent : scheme.outline;
        final borderWidth = focused ? 1.6 : 1.0;
        final radius = AppShape.radiusMd;
        final outline = OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide(color: borderColor, width: borderWidth),
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              label,
              style: theme.textTheme.labelMedium?.copyWith(
                color: focused ? accent : scheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.2,
                height: 1.3,
              ),
            ),
            const SizedBox(height: 6),
            AnimatedContainer(
              duration: AppMotion.of(context, AppMotion.quick),
              curve: AppMotion.std,
              decoration: BoxDecoration(
                borderRadius: radius,
                boxShadow: focused
                    ? [
                        BoxShadow(
                          color: _Brand.glow(context).withValues(alpha: dark ? 0.24 : 0.16),
                          blurRadius: 18,
                          spreadRadius: -2,
                          offset: const Offset(0, 4),
                        ),
                      ]
                    : const [],
              ),
              child: TextField(
                controller: controller,
                focusNode: focusNode,
                enabled: enabled,
                obscureText: obscureText,
                obscuringCharacter: '•',
                autocorrect: autocorrect,
                enableSuggestions: enableSuggestions,
                enableIMEPersonalizedLearning: enableIMEPersonalizedLearning,
                keyboardType: keyboardType,
                autofillHints: autofillHints,
                textInputAction: textInputAction,
                onSubmitted: onSubmitted,
                style: theme.textTheme.bodyLarge?.copyWith(
                  fontSize: 15,
                  height: 1.3,
                  color: enabled ? scheme.onSurface : colors.textTertiary,
                ),
                decoration: InputDecoration(
                  hintText: hint,
                  hintStyle: theme.textTheme.bodyMedium?.copyWith(color: colors.textTertiary),
                  prefixIcon: Padding(
                    padding: const EdgeInsetsDirectional.only(start: 14, end: 10),
                    child: Icon(
                      icon,
                      size: 20,
                      color: enabled ? (focused ? accent : scheme.onSurfaceVariant) : colors.textDisabled,
                    ),
                  ),
                  prefixIconConstraints: const BoxConstraints(minWidth: 44, minHeight: 20),
                  suffixIcon: suffixIcon,
                  suffixIconConstraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 15),
                  border: outline,
                  enabledBorder: outline,
                  focusedBorder: outline,
                  disabledBorder: OutlineInputBorder(
                    borderRadius: radius,
                    borderSide: BorderSide(color: scheme.outlineVariant),
                  ),
                  errorBorder: outline,
                  focusedErrorBorder: outline,
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return Semantics(
      liveRegion: true,
      container: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.dangerContainer,
          borderRadius: AppShape.radiusMd,
          border: Border.all(color: colors.danger.withValues(alpha: 0.28)),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 11, 12, 11),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(AppIcons.error, size: 18, color: colors.danger),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.l10n.pengbaoLoginErrorTitle,
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: colors.onDangerContainer,
                        fontWeight: FontWeight.w600,
                        height: 1.3,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      message,
                      style: theme.textTheme.bodySmall?.copyWith(color: colors.onDangerContainer, height: 1.45),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PrimaryButton extends StatelessWidget {
  const _PrimaryButton({required this.label, required this.onPressed, this.busy = false});

  final String label;
  final VoidCallback? onPressed;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    final enabled = onPressed != null;
    final active = enabled || busy;
    final foreground = active ? Colors.white : scheme.onSurface.withValues(alpha: 0.38);
    return Pressable(
      enabled: enabled,
      onTap: onPressed,
      semanticLabel: label,
      child: AnimatedContainer(
        duration: AppMotion.of(context, AppMotion.quick),
        curve: AppMotion.std,
        height: 52,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(AppShape.md),
          gradient: active
              ? _Brand.buttonGradient
              : LinearGradient(
                  colors: [scheme.onSurface.withValues(alpha: 0.12), scheme.onSurface.withValues(alpha: 0.12)],
                ),
          boxShadow: active
              ? [
                  BoxShadow(
                    color: _Brand.teal.withValues(alpha: dark ? 0.26 : 0.22),
                    blurRadius: 22,
                    spreadRadius: -4,
                    offset: const Offset(0, 10),
                  ),
                  BoxShadow(
                    color: scheme.shadow.withValues(alpha: dark ? 0.30 : 0.12),
                    blurRadius: 10,
                    offset: const Offset(0, 3),
                  ),
                ]
              : const [],
        ),
        child: Center(
          child: AnimatedSwitcher(
            duration: AppMotion.of(context, AppMotion.quick),
            switchInCurve: AppMotion.enter,
            switchOutCurve: AppMotion.exit,
            transitionBuilder: (child, animation) => FadeTransition(opacity: animation, child: child),
            child: busy
                ? Row(
                    key: const ValueKey('pengbao-login-busy'),
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2.2, color: Colors.white),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        label,
                        style: theme.textTheme.labelLarge?.copyWith(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: foreground,
                        ),
                      ),
                    ],
                  )
                : Text(
                    label,
                    key: ValueKey(label),
                    style: theme.textTheme.labelLarge?.copyWith(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: foreground,
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}
