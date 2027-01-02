import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import 'accent.dart';
import 'palette.dart';

/// 玻璃层级。决定填充透明度、是否模糊、描边与阴影。
///
/// | 层级 | 用在哪 | 模糊 |
/// |---|---|---|
/// | [chrome] | 顶栏胶囊、圆钮 | 有 |
/// | [composer] | 输入条 —— 浮在滚动内容上的 | 有 |
/// | [sheet] | 底部弹层、弹出菜单 | 有 |
/// | [drawer] | 侧边栏全高面板(右侧投影) | 有 |
/// | [bar] | 底栏悬浮胶囊 —— 静态玻璃 | 无 |
/// | [popup] | 菜单、对话框 | 有 |
/// | [card] | 设置卡、审批卡、工具组 —— 躺在页面背景上的 | 无 |
/// | [pill] | 思考胶囊、模型胶囊、状态 chip —— 滚动列表里的小件 | 无 |
///
/// 只有 chrome / composer / sheet / drawer / popup 真模糊:它们背后是会滚动的内容,
/// 模糊才有意义;bar / card / pill 背后只是静态渐变,半透明白(或白光)就已经读作
/// "磨砂",再上 `BackdropFilter` 只是白白烧 GPU(列表里几十个就是几十次模糊)。
enum GlassTier { chrome, composer, drawer, sheet, bar, popup, card, pill }

/// 一种玻璃材质的全部参数。
@immutable
class GlassStyle {
  const GlassStyle({
    required this.fill,
    required this.fallbackFill,
    required this.hairline,
    required this.rim,
    this.rimBottom = const Color(0x00000000),
    this.blurSigma = 0,
    this.saturation = 1,
    this.hairlineWidth = 0.5,
    this.shadows = const [],
  });

  /// 开启模糊时的填充(带透明度)。
  final Color fill;

  /// 关闭模糊时的填充(低端机、省电、"减少透明度"、高对比度模式)。
  /// 必须接近不透明,否则没有模糊时背后的字会透出来干扰阅读。
  final Color fallbackFill;

  /// 发丝描边:界定玻璃边缘。浅色是冷墨 8%,深色是白 9%。
  final Color hairline;
  final double hairlineWidth;

  /// 顶边高光起始色,向下 45% 处渐隐到透明 —— 光从上方打在玻璃边上。
  final Color rim;

  /// 下缘反射高光起始色,从底边向上 35% 渐隐到透明 —— 玻璃下沿的一线反光。
  final Color rimBottom;

  /// 高斯模糊 σ(逻辑像素)。0 = 不模糊。
  final double blurSigma;

  /// 模糊后的饱和度增益(1 = 不变)。iOS 式"透色":背后的颜色透过来更鲜一点。
  final double saturation;

  /// 只画在形状**外部**的投影(玻璃内部不被阴影弄脏)。
  final List<BoxShadow> shadows;

  bool get blurs => blurSigma > 0;

  GlassStyle copyWith({
    Color? fill,
    Color? fallbackFill,
    Color? hairline,
    Color? rim,
    Color? rimBottom,
    double? blurSigma,
    double? saturation,
    double? hairlineWidth,
    List<BoxShadow>? shadows,
  }) {
    return GlassStyle(
      fill: fill ?? this.fill,
      fallbackFill: fallbackFill ?? this.fallbackFill,
      hairline: hairline ?? this.hairline,
      rim: rim ?? this.rim,
      rimBottom: rimBottom ?? this.rimBottom,
      blurSigma: blurSigma ?? this.blurSigma,
      saturation: saturation ?? this.saturation,
      hairlineWidth: hairlineWidth ?? this.hairlineWidth,
      shadows: shadows ?? this.shadows,
    );
  }

  static GlassStyle lerp(GlassStyle a, GlassStyle b, double t) {
    return GlassStyle(
      fill: Color.lerp(a.fill, b.fill, t)!,
      fallbackFill: Color.lerp(a.fallbackFill, b.fallbackFill, t)!,
      hairline: Color.lerp(a.hairline, b.hairline, t)!,
      rim: Color.lerp(a.rim, b.rim, t)!,
      rimBottom: Color.lerp(a.rimBottom, b.rimBottom, t)!,
      blurSigma: lerpDouble(a.blurSigma, b.blurSigma, t)!,
      saturation: lerpDouble(a.saturation, b.saturation, t)!,
      hairlineWidth: lerpDouble(a.hairlineWidth, b.hairlineWidth, t)!,
      shadows: BoxShadow.lerpList(a.shadows, b.shadows, t) ?? const [],
    );
  }

  @override
  bool operator ==(Object other) =>
      other is GlassStyle &&
      other.fill == fill &&
      other.fallbackFill == fallbackFill &&
      other.hairline == hairline &&
      other.hairlineWidth == hairlineWidth &&
      other.rim == rim &&
      other.rimBottom == rimBottom &&
      other.blurSigma == blurSigma &&
      other.saturation == saturation &&
      listEquals(other.shadows, shadows);

  @override
  int get hashCode => Object.hash(
    fill,
    fallbackFill,
    hairline,
    hairlineWidth,
    rim,
    rimBottom,
    blurSigma,
    saturation,
    Object.hashAll(shadows),
  );
}

/// 页面材质扩展:背景渐变、光晕、用户气泡、Liquid Glass 各层材质。
///
/// 与 `DshColors` 不同,这里**随 accent 变**(光晕与气泡带主色调),
/// 也随"是否允许模糊"变。
class DshSurfaces extends ThemeExtension<DshSurfaces> {
  const DshSurfaces({
    required this.backdropTop,
    required this.backdropBottom,
    required this.glowPrimary,
    required this.glowSecondary,
    required this.userBubble,
    required this.userBubbleBorder,
    required this.onUserBubble,
    required this.scrim,
    required this.chrome,
    required this.composer,
    required this.drawer,
    required this.sheet,
    required this.bar,
    required this.popup,
    required this.card,
    required this.pill,
    this.accent = AppAccent.mist,
    this.blurEnabled = true,
    this.hasWallpaper = false,
    this.wallpaperGuarded = false,
  });

  /// 页面竖向渐变的顶 / 底。
  final Color backdropTop;
  final Color backdropBottom;

  /// 右上角主色光晕(已含透明度)。
  final Color glowPrimary;

  /// 左下角光晕(已含透明度):配主色的邻近色,雾蓝配暮紫。
  final Color glowSecondary;

  /// 用户气泡:比页面深一档的主色调("按进去"的软气泡)。
  final Color userBubble;

  /// 用户气泡的细边:淡主色玻璃的高光边。
  final Color userBubbleBorder;
  final Color onUserBubble;

  /// 抽屉 / 模态遮罩(已含透明度)。
  final Color scrim;

  final GlassStyle chrome;
  final GlassStyle composer;
  final GlassStyle drawer;
  final GlassStyle sheet;
  final GlassStyle bar;
  final GlassStyle popup;
  final GlassStyle card;
  final GlassStyle pill;

  /// 这套材质出自哪套配色。主题之外另起主题的地方(分享卡、终端页)
  /// 用它照着当前配色重建,而不是退回默认。
  final AppAccent accent;

  /// 总开关。关掉后所有 [GlassTier] 都走 `fallbackFill`,不再创建
  /// `BackdropFilter`。由设置里的"减少透明效果"或性能探测决定。
  final bool blurEnabled;

  /// 当前页面是否铺着自定义壁纸(由 `WallpaperBackdrop` 向下注入)。
  /// 为真时卡片、代码块与卡内输入框改用更柔和的半透表面。
  final bool hasWallpaper;

  /// 自定义壁纸且启用了自动文字保护(`guard`)。仅在受保护壁纸下将行内代码与表格表头
  /// 切换为低透明微雾底，避免未保护极端明暗壁纸上文字对比度不足。
  final bool wallpaperGuarded;

  static DshSurfaces of(BuildContext context) => Theme.of(context).extension<DshSurfaces>()!;

  static DshSurfaces? maybeOf(BuildContext context) => Theme.of(context).extension<DshSurfaces>();

  /// 壁纸背景上的柔化材质:保持前景对比度达标,同时让壁纸色温自然透出。
  /// 主题包显式覆写了 `cardFill` 时保留其卡片材质,仅置位 [hasWallpaper]。
  DshSurfaces forWallpaper(Brightness brightness, {bool preserveCardFill = false, bool guarded = true}) {
    if (preserveCardFill) return copyWith(hasWallpaper: true, wallpaperGuarded: guarded);
    const white = Color(0xFFFFFFFF);
    if (brightness == Brightness.dark) {
      return copyWith(
        hasWallpaper: true,
        wallpaperGuarded: guarded,
        card: card.copyWith(
          fill: white.withValues(alpha: 0.06),
          fallbackFill: white.withValues(alpha: 0.07),
          hairline: white.withValues(alpha: 0.10),
        ),
      );
    }
    final ink = NeutralTones.forAccent(accent).shadowInk;
    return copyWith(
      hasWallpaper: true,
      wallpaperGuarded: guarded,
      card: card.copyWith(
        fill: white.withValues(alpha: 0.36),
        fallbackFill: white.withValues(alpha: 0.44),
        hairline: ink.withValues(alpha: 0.09),
        rim: white.withValues(alpha: 0.55),
      ),
      pill: pill.copyWith(
        fill: white.withValues(alpha: 0.34),
        fallbackFill: white.withValues(alpha: 0.42),
        hairline: ink.withValues(alpha: 0.09),
        rim: white.withValues(alpha: 0.55),
      ),
    );
  }

  GlassStyle glass(GlassTier tier) => switch (tier) {
    GlassTier.chrome => chrome,
    GlassTier.composer => composer,
    GlassTier.drawer => drawer,
    GlassTier.sheet => sheet,
    GlassTier.bar => bar,
    GlassTier.popup => popup,
    GlassTier.card => card,
    GlassTier.pill => pill,
  };

  /// 浅色 Liquid Mist:雾白渐变 + 通透白玻璃。渐变、阴影、实色兜底跟配色的
  /// 中性色走;玻璃本身是白的,高光也是白的 —— 换了配色,玻璃还是玻璃。
  factory DshSurfaces.light(AppAccent accent, {bool blurEnabled = true, bool hasWallpaper = false}) {
    final n = NeutralTones.forAccent(accent);
    final ink = n.shadowInk;
    const white = Color(0xFFFFFFFF);
    return DshSurfaces(
      backdropTop: n.mistTop,
      backdropBottom: n.mistBottom,
      glowPrimary: accent.glow.withValues(alpha: 0.46),
      glowSecondary: accent.haze.withValues(alpha: 0.36),
      userBubble: accent.bubble,
      userBubbleBorder: accent.bubbleBorder,
      onUserBubble: n.ink,
      scrim: n.scrim.withValues(alpha: 0.32),
      accent: accent,
      blurEnabled: blurEnabled,
      hasWallpaper: hasWallpaper,
      chrome: GlassStyle(
        fill: white.withValues(alpha: 0.54),
        fallbackFill: const Color(0xFFF3F5FB).withValues(alpha: 0.96),
        hairline: ink.withValues(alpha: 0.10),
        hairlineWidth: 0.75,
        rim: white.withValues(alpha: 0.92),
        rimBottom: white.withValues(alpha: 0.22),
        blurSigma: 20,
        saturation: 1.5,
        shadows: [
          BoxShadow(color: ink.withValues(alpha: 0.08), blurRadius: 22, offset: const Offset(0, 6)),
          BoxShadow(color: ink.withValues(alpha: 0.04), blurRadius: 2, offset: const Offset(0, 1)),
        ],
      ),
      composer: GlassStyle(
        fill: white.withValues(alpha: 0.58),
        fallbackFill: const Color(0xFFF3F5FB).withValues(alpha: 0.97),
        hairline: ink.withValues(alpha: 0.10),
        hairlineWidth: 0.75,
        rim: white.withValues(alpha: 0.95),
        rimBottom: white.withValues(alpha: 0.25),
        blurSigma: 24,
        saturation: 1.5,
        shadows: [
          BoxShadow(color: ink.withValues(alpha: 0.09), blurRadius: 26, offset: const Offset(0, 8)),
          BoxShadow(color: ink.withValues(alpha: 0.04), blurRadius: 2, offset: const Offset(0, 1)),
        ],
      ),
      drawer: GlassStyle(
        fill: const Color(0xFFF7F9FF).withValues(alpha: 0.68),
        fallbackFill: const Color(0xFFF4F6FD).withValues(alpha: 0.97),
        hairline: ink.withValues(alpha: 0.10),
        hairlineWidth: 0.75,
        rim: white.withValues(alpha: 0.95),
        rimBottom: white.withValues(alpha: 0.18),
        blurSigma: 28,
        saturation: 1.4,
        shadows: [BoxShadow(color: ink.withValues(alpha: 0.16), blurRadius: 40, offset: const Offset(10, 0))],
      ),
      sheet: GlassStyle(
        fill: const Color(0xFFF7F9FF).withValues(alpha: 0.72),
        fallbackFill: const Color(0xFFF4F6FD).withValues(alpha: 0.97),
        hairline: ink.withValues(alpha: 0.10),
        hairlineWidth: 0.75,
        rim: white.withValues(alpha: 0.95),
        rimBottom: white.withValues(alpha: 0.18),
        blurSigma: 28,
        saturation: 1.4,
        shadows: [BoxShadow(color: ink.withValues(alpha: 0.12), blurRadius: 32, offset: const Offset(0, 8))],
      ),
      bar: GlassStyle(
        fill: white.withValues(alpha: 0.58),
        fallbackFill: const Color(0xFFF5F7FC).withValues(alpha: 0.97),
        hairline: ink.withValues(alpha: 0.09),
        hairlineWidth: 0.75,
        rim: white.withValues(alpha: 0.90),
        rimBottom: white.withValues(alpha: 0.20),
        shadows: [
          BoxShadow(color: ink.withValues(alpha: 0.10), blurRadius: 26, offset: const Offset(0, 8)),
          BoxShadow(color: ink.withValues(alpha: 0.04), blurRadius: 2, offset: const Offset(0, 1)),
        ],
      ),
      popup: GlassStyle(
        fill: const Color(0xFFFAFBFF).withValues(alpha: 0.90),
        fallbackFill: const Color(0xFFFAFBFF),
        hairline: ink.withValues(alpha: 0.12),
        hairlineWidth: 0.75,
        rim: white.withValues(alpha: 0.95),
        rimBottom: white.withValues(alpha: 0.20),
        blurSigma: 24,
        saturation: 1.2,
        shadows: [BoxShadow(color: ink.withValues(alpha: 0.14), blurRadius: 30, offset: const Offset(0, 10))],
      ),
      card: GlassStyle(
        fill: white.withValues(alpha: 0.62),
        fallbackFill: white.withValues(alpha: 0.78),
        hairline: ink.withValues(alpha: 0.08),
        rim: white.withValues(alpha: 0.72),
        rimBottom: white.withValues(alpha: 0.12),
      ),
      pill: GlassStyle(
        fill: white.withValues(alpha: 0.56),
        fallbackFill: white.withValues(alpha: 0.72),
        hairline: ink.withValues(alpha: 0.08),
        rim: white.withValues(alpha: 0.78),
        rimBottom: white.withValues(alpha: 0.10),
      ),
    );
  }

  /// 深色 Liquid Mist:深海石板渐变 + 烟灰玻璃(石板与烟灰跟配色的中性色走)。
  factory DshSurfaces.dark(AppAccent accent, {bool blurEnabled = true, bool hasWallpaper = false}) {
    final n = NeutralTones.forAccent(accent);
    const white = Color(0xFFFFFFFF);
    const black = Color(0xFF000000);
    final smoke = n.smoke;
    return DshSurfaces(
      backdropTop: n.nightTop,
      backdropBottom: n.nightBottom,
      glowPrimary: accent.glowDark.withValues(alpha: 0.32),
      glowSecondary: accent.hazeDark.withValues(alpha: 0.24),
      userBubble: accent.bubbleDark,
      userBubbleBorder: accent.bubbleBorderDark,
      onUserBubble: n.paper,
      scrim: black.withValues(alpha: 0.48),
      accent: accent,
      blurEnabled: blurEnabled,
      hasWallpaper: hasWallpaper,
      chrome: GlassStyle(
        fill: smoke.withValues(alpha: 0.58),
        fallbackFill: const Color(0xFF1E222B).withValues(alpha: 0.97),
        hairline: white.withValues(alpha: 0.11),
        hairlineWidth: 0.75,
        rim: white.withValues(alpha: 0.18),
        rimBottom: white.withValues(alpha: 0.08),
        blurSigma: 20,
        saturation: 1.25,
        shadows: [
          BoxShadow(color: black.withValues(alpha: 0.38), blurRadius: 22, offset: const Offset(0, 6)),
          BoxShadow(color: black.withValues(alpha: 0.25), blurRadius: 2, offset: const Offset(0, 1)),
        ],
      ),
      composer: GlassStyle(
        fill: smoke.withValues(alpha: 0.60),
        fallbackFill: const Color(0xFF1E222B).withValues(alpha: 0.97),
        hairline: white.withValues(alpha: 0.12),
        hairlineWidth: 0.75,
        rim: white.withValues(alpha: 0.20),
        rimBottom: white.withValues(alpha: 0.08),
        blurSigma: 24,
        saturation: 1.25,
        shadows: [
          BoxShadow(color: black.withValues(alpha: 0.42), blurRadius: 26, offset: const Offset(0, 8)),
          BoxShadow(color: black.withValues(alpha: 0.25), blurRadius: 2, offset: const Offset(0, 1)),
        ],
      ),
      drawer: GlassStyle(
        fill: const Color(0xFF1C2029).withValues(alpha: 0.72),
        fallbackFill: const Color(0xFF191C23).withValues(alpha: 0.97),
        hairline: white.withValues(alpha: 0.11),
        hairlineWidth: 0.75,
        rim: white.withValues(alpha: 0.15),
        rimBottom: white.withValues(alpha: 0.07),
        blurSigma: 28,
        saturation: 1.2,
        shadows: [BoxShadow(color: black.withValues(alpha: 0.50), blurRadius: 40, offset: const Offset(10, 0))],
      ),
      sheet: GlassStyle(
        fill: const Color(0xFF1C2029).withValues(alpha: 0.74),
        fallbackFill: const Color(0xFF191C23).withValues(alpha: 0.97),
        hairline: white.withValues(alpha: 0.11),
        hairlineWidth: 0.75,
        rim: white.withValues(alpha: 0.15),
        rimBottom: white.withValues(alpha: 0.07),
        blurSigma: 28,
        saturation: 1.2,
        shadows: [BoxShadow(color: black.withValues(alpha: 0.45), blurRadius: 32, offset: const Offset(0, 8))],
      ),
      bar: GlassStyle(
        fill: smoke.withValues(alpha: 0.58),
        fallbackFill: const Color(0xFF1E222B).withValues(alpha: 0.97),
        hairline: white.withValues(alpha: 0.11),
        hairlineWidth: 0.75,
        rim: white.withValues(alpha: 0.18),
        rimBottom: white.withValues(alpha: 0.08),
        shadows: [BoxShadow(color: black.withValues(alpha: 0.45), blurRadius: 26, offset: const Offset(0, 8))],
      ),
      popup: GlassStyle(
        fill: smoke.withValues(alpha: 0.90),
        fallbackFill: smoke,
        hairline: white.withValues(alpha: 0.12),
        hairlineWidth: 0.75,
        rim: white.withValues(alpha: 0.18),
        rimBottom: white.withValues(alpha: 0.08),
        blurSigma: 24,
        saturation: 1.15,
        shadows: [BoxShadow(color: black.withValues(alpha: 0.50), blurRadius: 30, offset: const Offset(0, 10))],
      ),
      card: GlassStyle(
        fill: white.withValues(alpha: 0.06),
        fallbackFill: white.withValues(alpha: 0.08),
        hairline: white.withValues(alpha: 0.10),
        rim: white.withValues(alpha: 0.12),
        rimBottom: white.withValues(alpha: 0.05),
      ),
      pill: GlassStyle(
        fill: white.withValues(alpha: 0.07),
        fallbackFill: white.withValues(alpha: 0.09),
        hairline: white.withValues(alpha: 0.10),
        rim: white.withValues(alpha: 0.12),
        rimBottom: white.withValues(alpha: 0.05),
      ),
    );
  }

  @override
  DshSurfaces copyWith({
    Color? backdropTop,
    Color? backdropBottom,
    Color? glowPrimary,
    Color? glowSecondary,
    Color? userBubble,
    Color? userBubbleBorder,
    Color? onUserBubble,
    Color? scrim,
    GlassStyle? chrome,
    GlassStyle? composer,
    GlassStyle? drawer,
    GlassStyle? sheet,
    GlassStyle? bar,
    GlassStyle? popup,
    GlassStyle? card,
    GlassStyle? pill,
    AppAccent? accent,
    bool? blurEnabled,
    bool? hasWallpaper,
    bool? wallpaperGuarded,
  }) {
    return DshSurfaces(
      backdropTop: backdropTop ?? this.backdropTop,
      backdropBottom: backdropBottom ?? this.backdropBottom,
      glowPrimary: glowPrimary ?? this.glowPrimary,
      glowSecondary: glowSecondary ?? this.glowSecondary,
      userBubble: userBubble ?? this.userBubble,
      userBubbleBorder: userBubbleBorder ?? this.userBubbleBorder,
      onUserBubble: onUserBubble ?? this.onUserBubble,
      scrim: scrim ?? this.scrim,
      chrome: chrome ?? this.chrome,
      composer: composer ?? this.composer,
      drawer: drawer ?? this.drawer,
      sheet: sheet ?? this.sheet,
      bar: bar ?? this.bar,
      popup: popup ?? this.popup,
      card: card ?? this.card,
      pill: pill ?? this.pill,
      accent: accent ?? this.accent,
      blurEnabled: blurEnabled ?? this.blurEnabled,
      hasWallpaper: hasWallpaper ?? this.hasWallpaper,
      wallpaperGuarded: wallpaperGuarded ?? this.wallpaperGuarded,
    );
  }

  @override
  DshSurfaces lerp(DshSurfaces? other, double t) {
    if (other is! DshSurfaces) return this;
    Color mix(Color a, Color b) => Color.lerp(a, b, t)!;
    return DshSurfaces(
      backdropTop: mix(backdropTop, other.backdropTop),
      backdropBottom: mix(backdropBottom, other.backdropBottom),
      glowPrimary: mix(glowPrimary, other.glowPrimary),
      glowSecondary: mix(glowSecondary, other.glowSecondary),
      userBubble: mix(userBubble, other.userBubble),
      userBubbleBorder: mix(userBubbleBorder, other.userBubbleBorder),
      onUserBubble: mix(onUserBubble, other.onUserBubble),
      scrim: mix(scrim, other.scrim),
      chrome: GlassStyle.lerp(chrome, other.chrome, t),
      composer: GlassStyle.lerp(composer, other.composer, t),
      drawer: GlassStyle.lerp(drawer, other.drawer, t),
      sheet: GlassStyle.lerp(sheet, other.sheet, t),
      bar: GlassStyle.lerp(bar, other.bar, t),
      popup: GlassStyle.lerp(popup, other.popup, t),
      card: GlassStyle.lerp(card, other.card, t),
      pill: GlassStyle.lerp(pill, other.pill, t),
      accent: t < 0.5 ? accent : other.accent,
      blurEnabled: t < 0.5 ? blurEnabled : other.blurEnabled,
      hasWallpaper: t < 0.5 ? hasWallpaper : other.hasWallpaper,
      wallpaperGuarded: t < 0.5 ? wallpaperGuarded : other.wallpaperGuarded,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is DshSurfaces &&
      other.backdropTop == backdropTop &&
      other.backdropBottom == backdropBottom &&
      other.glowPrimary == glowPrimary &&
      other.glowSecondary == glowSecondary &&
      other.userBubble == userBubble &&
      other.userBubbleBorder == userBubbleBorder &&
      other.onUserBubble == onUserBubble &&
      other.scrim == scrim &&
      other.chrome == chrome &&
      other.composer == composer &&
      other.drawer == drawer &&
      other.sheet == sheet &&
      other.bar == bar &&
      other.popup == popup &&
      other.card == card &&
      other.pill == pill &&
      other.accent == accent &&
      other.blurEnabled == blurEnabled &&
      other.hasWallpaper == hasWallpaper &&
      other.wallpaperGuarded == wallpaperGuarded;

  @override
  int get hashCode => Object.hash(
    backdropTop,
    backdropBottom,
    glowPrimary,
    glowSecondary,
    userBubble,
    userBubbleBorder,
    onUserBubble,
    scrim,
    chrome,
    composer,
    drawer,
    sheet,
    bar,
    popup,
    card,
    pill,
    accent,
    blurEnabled,
    hasWallpaper,
    wallpaperGuarded,
  );
}
