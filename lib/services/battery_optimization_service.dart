import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Asks Android to exempt Auvy from battery optimization. On some devices
/// (e.g. Samsung/One UI "put app to sleep") optimization cuts the network with
/// the screen off, even for a media foreground service, which stalls the next
/// track. Asked when music starts, not at launch; Settings can ask again.
class BatteryOptimizationService {
  static const _channel = MethodChannel('com.auvy.app/cookies');
  static const _askedKey = 'auvy_asked_battery_opt_v1';

  /// Whether Auvy is already exempt from battery optimization.
  static Future<bool> isExempt() async {
    try {
      return (await _channel
              .invokeMethod<bool>('isIgnoringBatteryOptimizations')) ??
          false;
    } catch (_) {
      return true; // unknown → don't nag
    }
  }

  static const _askedCountKey = 'auvy_battery_ask_count_v1';
  static const _askedAtKey = 'auvy_battery_asked_at_v1';

  /// Asked when music starts (the moment it matters), with Android's own
  /// prompt. Not "never again" after one refusal: a dismissed prompt is easy
  /// to miss, so it comes back after a few days, at most three times in all.
  /// The Settings row asks any time.
  static Future<void> maybePromptForPlayback() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final count = prefs.getInt(_askedCountKey) ??
          (prefs.getBool(_askedKey) == true ? 1 : 0);
      if (count >= 3) return;
      final last = DateTime.fromMillisecondsSinceEpoch(prefs.getInt(_askedAtKey) ?? 0);
      if (count > 0 && DateTime.now().difference(last) < const Duration(days: 3)) return;
      if (await isExempt()) return;
      await prefs.setInt(_askedCountKey, count + 1);
      await prefs.setInt(_askedAtKey, DateTime.now().millisecondsSinceEpoch);
      await _channel.invokeMethod('requestIgnoreBatteryOptimizations');
    } catch (_) {}
  }

  /// Explicit request (from a Settings row / retry banner).
  static Future<void> request() async {
    try {
      await _channel.invokeMethod('requestIgnoreBatteryOptimizations');
    } catch (_) {}
  }
}
