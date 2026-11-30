import 'package:flutter/material.dart';

/// The tones of the accent, the way Material You (and Flow) derive a whole
/// dark palette from one colour: a dark page in the accent's colour, dark
/// "container" versions of it for tiles, chips and toggles, and a softer
/// primary for filled buttons. The raw accent is never painted as a
/// large surface; these are.
///
/// Built from [ColorScheme.fromSeed], cached per accent: the palette is pure
/// arithmetic on the colour, and the accent changes rarely.
class AccentTones {
  AccentTones._(this.scheme);

  final ColorScheme scheme;

  static final Map<int, AccentTones> _cache = {};

  static AccentTones of(Color accent) {
    final key = accent.toARGB32();
    final hit = _cache[key];
    if (hit != null) return hit;
    if (_cache.length > 32) _cache.clear();
    return _cache[key] = AccentTones._(
        ColorScheme.fromSeed(seedColor: accent, brightness: Brightness.dark));
  }

  /// The page: the accent diluted with black (a dark, clearly coloured
  /// surface, not black with a faint tint): the accent's dark container tone
  /// mixed into black.
  Color get page => Color.alphaBlend(scheme.primaryContainer.withValues(alpha: 0.22), Colors.black);

  /// A block one step above the page (cards, rows).
  Color get surfaceHigh => Color.alphaBlend(Colors.white.withValues(alpha: 0.07), page);

  /// The mini player's bar: clearly lighter than the page, so it reads as
  /// its own surface floating over it.
  Color get bar => Color.alphaBlend(scheme.primaryContainer.withValues(alpha: 0.55), const Color(0xFF1C1C1E));

  /// A filled button's colour and the colour on it.
  Color get primary => scheme.primary;
  Color get onPrimary => scheme.onPrimary;

  /// The accent's dark containers: toggles that are on, badges, the playing
  /// row. [onPrimaryContainer] reads on them.
  Color get primaryContainer => scheme.primaryContainer;
  Color get onPrimaryContainer => scheme.onPrimaryContainer;
  Color get secondaryContainer => scheme.secondaryContainer;
  Color get onSecondaryContainer => scheme.onSecondaryContainer;
  Color get tertiaryContainer => scheme.tertiaryContainer;
  Color get onTertiaryContainer => scheme.onTertiaryContainer;
}
