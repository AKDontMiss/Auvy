import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The lyrics page's own display choices, set from its menu (after Flow's
/// lyrics sheet): alignment, blurring the lines around the sung one, and the
/// background. Held in notifiers so the page redraws the moment one changes,
/// and kept on the device.
class FlowLyricsPrefs {
  FlowLyricsPrefs._();

  /// 'left', 'center' or 'right'. Centred, as Flow starts.
  static final ValueNotifier<String> align = ValueNotifier('center');

  /// Blur the lines around the one being sung.
  static final ValueNotifier<bool> blurOthers = ValueNotifier(true);

  /// 'solid' (the song's colour, darkened) or 'cover' (the cover, blurred).
  static final ValueNotifier<String> background = ValueNotifier('solid');

  static bool _loaded = false;

  static const _kAlign = 'flow_lyrics_align';
  static const _kBlur = 'flow_lyrics_blur';
  static const _kBackground = 'flow_lyrics_background';

  static Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    final prefs = await SharedPreferences.getInstance();
    align.value = prefs.getString(_kAlign) ?? align.value;
    blurOthers.value = prefs.getBool(_kBlur) ?? blurOthers.value;
    background.value = prefs.getString(_kBackground) ?? background.value;
  }

  static Future<void> setAlign(String v) async {
    align.value = v;
    (await SharedPreferences.getInstance()).setString(_kAlign, v);
  }

  static Future<void> setBlurOthers(bool v) async {
    blurOthers.value = v;
    (await SharedPreferences.getInstance()).setBool(_kBlur, v);
  }

  static Future<void> setBackground(String v) async {
    background.value = v;
    (await SharedPreferences.getInstance()).setString(_kBackground, v);
  }

  static TextAlign get textAlign => switch (align.value) {
        'left' => TextAlign.left,
        'right' => TextAlign.right,
        _ => TextAlign.center,
      };

  static Alignment get alignment => switch (align.value) {
        'left' => Alignment.centerLeft,
        'right' => Alignment.centerRight,
        _ => Alignment.center,
      };
}

/// Flow's lyric size: a long line is set smaller so it doesn't wrap into a
/// wall of text.
double adaptiveLyricSize(double base, int length) {
  if (length > 92) return base * 0.66;
  if (length > 72) return base * 0.72;
  if (length > 54) return base * 0.8;
  if (length > 42) return base * 0.9;
  return base;
}
