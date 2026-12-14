import 'package:shared_preferences/shared_preferences.dart';

/// Saved state for the updater, ported from HYDRV's `ReleaseUpdateState` and
/// `UpdatePreferences`.
///
/// Main purpose: never announce the same release twice. Remembering the last
/// announced tag (`lastNotifiedTag`) and staying quiet until it changes keeps the
/// banner helpful rather than nagging.
///
/// Plain pref reads and writes with no in-memory state, so values survive the
/// process dying mid-download.
class UpdateState {
  const UpdateState._();

  /// The newest tag the app has ever SEEN (whether or not it told the user).
  static const _kLastSeenTag = 'auvy_update_last_seen_tag';

  /// The tag the app has already ANNOUNCED. Gates the banner.
  static const _kLastNotifiedTag = 'auvy_update_last_notified_tag';

  /// A tag the user explicitly dismissed — never announce it again.
  static const _kSkippedTag = 'auvy_update_skipped_tag';

  /// Epoch ms of the last completed check, shown in Settings.
  static const _kLastCheckedAt = 'auvy_update_last_checked_at';

  /// User toggle: check automatically on launch.
  static const _kCheckOnLaunch = 'auvy_update_check_on_launch';

  /// Version stamped right before a desktop auto-update restarts Auvy, so the
  /// fresh process shows "Auvy updated!" once on startup.
  static const _kJustUpdatedVersion = 'auvy_update_just_updated_version';

  static Future<void> markJustUpdated(String version) async =>
      (await SharedPreferences.getInstance())
          .setString(_kJustUpdatedVersion, version.trim());

  /// Returns and clears the version that just finished auto-updating, or null.
  static Future<String?> consumeJustUpdated() async {
    final prefs = await SharedPreferences.getInstance();
    final v = prefs.getString(_kJustUpdatedVersion)?.trim() ?? '';
    if (v.isEmpty) return null;
    await prefs.remove(_kJustUpdatedVersion);
    return v;
  }

  /// User toggle: show the in-app banner when a check finds something.

  static Future<String> lastNotifiedTag() async =>
      (await SharedPreferences.getInstance()).getString(_kLastNotifiedTag) ?? '';

  static Future<void> setLastNotifiedTag(String tag) async =>
      (await SharedPreferences.getInstance())
          .setString(_kLastNotifiedTag, tag.trim());

  /// Allows a release dismissed via "Later" to remind again on a future launch
  /// (unlike "Skip", which silences the tag permanently).
  static Future<void> clearLastNotifiedTag() async =>
      (await SharedPreferences.getInstance()).remove(_kLastNotifiedTag);

  static Future<String> lastSeenTag() async =>
      (await SharedPreferences.getInstance()).getString(_kLastSeenTag) ?? '';

  static Future<void> setLastSeenTag(String tag) async =>
      (await SharedPreferences.getInstance())
          .setString(_kLastSeenTag, tag.trim());

  static Future<String> skippedTag() async =>
      (await SharedPreferences.getInstance()).getString(_kSkippedTag) ?? '';

  static Future<void> setSkippedTag(String tag) async =>
      (await SharedPreferences.getInstance())
          .setString(_kSkippedTag, tag.trim());

  static Future<DateTime?> lastCheckedAt() async {
    final ms = (await SharedPreferences.getInstance()).getInt(_kLastCheckedAt);
    if (ms == null || ms <= 0) return null;
    return DateTime.fromMillisecondsSinceEpoch(ms);
  }

  static Future<void> markChecked() async =>
      (await SharedPreferences.getInstance())
          .setInt(_kLastCheckedAt, DateTime.now().millisecondsSinceEpoch);

  static Future<bool> checkOnLaunch() async =>
      (await SharedPreferences.getInstance()).getBool(_kCheckOnLaunch) ?? true;

  static Future<void> setCheckOnLaunch(bool v) async =>
      (await SharedPreferences.getInstance()).setBool(_kCheckOnLaunch, v);

  /// New versions are always announced (once each; see [shouldAnnounce]).
  /// There is no switch for it: an old "off" saved by an earlier version is
  /// no longer read.
  static Future<bool> announceUpdates() async => true;

  /// Should the banner be shown for [tag]?
  ///
  /// False when it's already been announced OR the user skipped it. A manual
  /// "Check for updates" bypasses this deliberately — asking is consent.
  static Future<bool> shouldAnnounce(String tag) async {
    final clean = tag.trim();
    if (clean.isEmpty) return false;
    if (!await announceUpdates()) return false;
    if (clean == await skippedTag()) return false;
    if (clean == await lastNotifiedTag()) return false;
    return true;
  }

  /// "5 minutes ago" / "2 days ago" / "Never".
  static String formatLastChecked(DateTime? at) {
    if (at == null) return 'Never checked';
    final d = DateTime.now().difference(at);
    if (d.inSeconds < 60) return 'Checked just now';
    if (d.inMinutes < 60) {
      return 'Checked ${d.inMinutes} minute${d.inMinutes == 1 ? '' : 's'} ago';
    }
    if (d.inHours < 24) {
      return 'Checked ${d.inHours} hour${d.inHours == 1 ? '' : 's'} ago';
    }
    return 'Checked ${d.inDays} day${d.inDays == 1 ? '' : 's'} ago';
  }
}
