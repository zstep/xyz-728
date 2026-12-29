// Colours of the engine log's dark terminal card, dark in both app themes and
// tinted by the current palette.

import 'package:flutter/material.dart';

import '../theme/theme.dart';

@immutable
class TerminalPalette {
  TerminalPalette._(AppAccent accent) : this._from(accent, NeutralTones.forAccent(accent));

  TerminalPalette._from(AppAccent accent, NeutralTones n)
    : background = n.terminal,
      key = n.terminalKey,
      foreground = n.paper,
      muted = n.paperFaint,
      accent = _softAccent(accent);

  static TerminalPalette of(BuildContext context) => forAccent(DshSurfaces.of(context).accent);

  static TerminalPalette forAccent(AppAccent accent) {
    final hit = _cache[accent];
    if (hit != null) return hit;
    if (_cache.length > 8) _cache.clear();
    return _cache[accent] = TerminalPalette._(accent);
  }

  static final _cache = <AppAccent, TerminalPalette>{};

  final Color background;
  final Color key;
  final Color foreground;
  final Color muted;
  final Color accent;

  Color get hairline => Colors.white.withValues(alpha: 0.06);

  static const _mistSoft = Color(0xFF9DB4FF);

  static Color _softAccent(AppAccent accent) {
    if (accent == AppAccent.mist) return _mistSoft;
    final base = Oklch.fromColor(AppAccent.mist.seedDark);
    final own = Oklch.fromColor(accent.seedDark);
    return retint(_mistSoft, hueShift: own.h - base.h, chromaScale: own.c / base.c);
  }
}
