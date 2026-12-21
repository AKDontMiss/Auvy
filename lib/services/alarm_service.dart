import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:auvy/services/http_pool.dart';
import 'package:auvy/services/listening_policy.dart';
import 'package:auvy/core/image_cache_manager.dart';
import 'package:auvy/core/utils/safe_network.dart';
import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/logic/audio_cache_manager.dart';

/// Wake up to music instead of a ringtone.
///
/// The schedule is native (`AlarmScheduler.kt`), because AlarmManager is what
/// survives Doze and process death. The configuration stays in Dart, and the
/// alarm plays a file prepared in advance (see prepareAlarmTrack), so the
/// resolve/queue/audio-focus pipeline isn't duplicated natively.
class AlarmService {
  AlarmService._();

  static const MethodChannel _ch = MethodChannel('com.auvy.app/alarm');

  // These pref keys are ALSO read natively, by AlarmReceiver, to re-arm after
  // a reboot — where they appear with SharedPreferences' `flutter.` prefix
  // (`flutter.auvy_alarm_enabled`, …). Renaming one here means renaming it there.
  static const String kEnabled = 'auvy_alarm_enabled';
  static const String kHour = 'auvy_alarm_hour';
  static const String kMinute = 'auvy_alarm_minute';
  static const String kDays = 'auvy_alarm_days';
  static const String kSource = 'auvy_alarm_source';
  static const String kFadeIn = 'auvy_alarm_fade_in';
  /// Also read natively by AlarmAudioService (`PREF_VOLUME`). Stored as an int
  /// percent (5–100) because native code reads the raw SharedPreferences file: a
  /// Dart int arrives as a Java Long (already relied on for the alarm hour), while
  /// how the plugin encodes doubles is an implementation detail.
  static const String kVolumePct = 'auvy_alarm_volume_pct';
  /// Also read natively (AlarmAudioService.PREF_SNOOZE_MIN / PREF_FADE_SEC); ints
  /// for the same reason as the volume.
  static const String kSnoozeMin = 'auvy_alarm_snooze_min';
  static const String kFadeSec = 'auvy_alarm_fade_seconds';

  // The pre-cached alarm track. Also read natively by AlarmAudioService, which
  // plays the alarm; see AlarmAudioService.PREF_* (the two lists must match).
  //
  // The alarm plays a local file prepared in advance, not a stream resolved at
  // wake-up time, because the network may be unavailable when it fires.
  static const String kTrackPath = 'auvy_alarm_track_path';
  static const String kTrackId = 'auvy_alarm_track_id';
  static const String kTrackTitle = 'auvy_alarm_track_title';
  static const String kTrackArtist = 'auvy_alarm_track_artist';
  static const String kTrackImage = 'auvy_alarm_track_image';
  static const String kTrackAt = 'auvy_alarm_track_at';
  static const String kTrackSource = 'auvy_alarm_track_source';
  static const String kPickedSong = 'auvy_alarm_picked_song';
  static const String kPickedCollection = 'auvy_alarm_picked_collection';
  static const String kBackground = 'auvy_alarm_background';
  static const String kPulse = 'auvy_alarm_pulse';
  /// iOS: when a one-off alarm was set to ring, so a resume after it rang can
  /// switch it off, as the alarm itself is gone (see [syncRungOnce]).
  static const String kOnceAt = 'auvy_alarm_once_at';

  /// When a snoozed alarm rings again (written by the native alarm service,
  /// AlarmAudioService.PREF_SNOOZE_AT); absent with no snooze waiting.
  static const String kSnoozeAt = 'auvy_alarm_snooze_at';

  /// Re-pick the track once a day, so waking up is not Groundhog Day. Long
  /// enough that a normal morning always finds a file already there.
  static const Duration _trackFreshFor = Duration(hours: 20);

  static bool enabled = false;
  static int hour = 7;
  static int minute = 30;

  /// `DateTime.monday`..`DateTime.sunday`. EMPTY = fire once, at the next
  /// occurrence of [hour]:[minute].
  static Set<int> days = <int>{};

  /// What to play: 'liked' (a random liked song), 'top' (your most played),
  /// 'recent' (what you last listened to), or 'song' — one specific track the
  /// user chose, held in [pickedSong].
  static String source = 'liked';

  /// The exact track to wake up to when [source] is 'song'.
  ///
  /// Stored as JSON rather than an id: the alarm has to name the track on the
  /// notification while the app is not running, and re-looking-up a title from
  /// an id would mean a network call at 07:00 for the sake of a label.
  static Song? pickedSong;

  /// Title of the saved album or playlist to wake up to when [source] is
  /// 'collection'. A TITLE, because that is what playlistSongs is keyed by — the
  /// same key the rest of the library uses.
  static String? pickedCollection;

  /// Ramp the volume up over ~30s instead of starting at full blast. On by
  /// default — being jolted awake at full volume is nobody's idea of a good
  /// morning, and it's the whole reason to use music as an alarm.
  static bool fadeIn = true;

  /// Alarm volume, 0.05–1.0, as a fraction of the device's alarm stream volume.
  /// Separate from the player volume: the alarm plays on the alarm stream (so Do
  /// Not Disturb lets it through), where the system alarm slider sets the ceiling.
  /// Defaults to full, since a quiet alarm means oversleeping.
  static double volume = 1.0;

  /// How the ringing screen is painted: 'accent' (theme colour behind the
  /// artwork), 'art' (the blurred cover filling the screen) or 'plain'
  /// (near-black). A setting, because what feels calm in a dark room is personal.
  static String background = 'accent';

  /// Whether the artwork breathes while the alarm plays. Off is a real
  /// preference: movement is the first thing that grates when you have just woken
  /// up, and it is also the only animation on this screen.
  static bool pulse = true;

  /// Valid [background] values, in the order the settings chips show them.
  static const List<String> backgrounds = ['accent', 'art', 'plain'];

  /// Snooze length in minutes; a setting, defaulting to 10. Must match
  /// `AlarmAudioService.SNOOZE_MINUTES_DEFAULT`, which reads the same pref.
  static const int kSnoozeMinutesDefault = 10;
  static int snoozeMinutes = kSnoozeMinutesDefault;

  /// Seconds the fade-in takes to reach [volume]. Only used when [fadeIn] is on.
  static int fadeSeconds = 30;

  static Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      reloadFrom(prefs);
    } catch (_) {
      // Keep defaults — never block startup on a prefs hiccup.
    }
  }

  static void reloadFrom(SharedPreferences prefs) {
    enabled = prefs.getBool(kEnabled) ?? false;
    hour = (prefs.getInt(kHour) ?? 7).clamp(0, 23);
    minute = (prefs.getInt(kMinute) ?? 30).clamp(0, 59);
    source = prefs.getString(kSource) ?? 'liked';
    fadeIn = prefs.getBool(kFadeIn) ?? true;
    // Floored at 0.05, never 0: a slider dragged to the bottom would otherwise
    // produce an alarm that runs, holds a wake lock and makes no sound.
    volume = ((prefs.getInt(kVolumePct) ?? 100) / 100).clamp(0.05, 1.0);
    snoozeMinutes =
        (prefs.getInt(kSnoozeMin) ?? kSnoozeMinutesDefault).clamp(1, 60);
    fadeSeconds = (prefs.getInt(kFadeSec) ?? 30).clamp(0, 300);
    pickedSong = _decodeSong(prefs.getString(kPickedSong));
    pickedCollection = prefs.getString(kPickedCollection);
    background = prefs.getString(kBackground) ?? 'accent';
    // Validated, not trusted: a value from an older build or a hand-edited pref
    // would otherwise render nothing at all on the one screen that must render.
    if (!backgrounds.contains(background)) background = 'accent';
    pulse = prefs.getBool(kPulse) ?? true;
    // A collection alarm with nothing chosen would wake the user to silence.
    if (source == 'collection' && (pickedCollection ?? '').isEmpty) source = 'liked';
    // A 'song' alarm with nothing chosen would wake the user to silence, so it
    // degrades to their liked songs rather than trusting the pair to be in sync.
    if (source == 'song' && pickedSong == null) source = 'liked';
    final csv = prefs.getString(kDays) ?? '';
    days = csv
        .split(',')
        .map((e) => int.tryParse(e.trim()))
        .whereType<int>()
        .where((d) => d >= 1 && d <= 7)
        .toSet();
  }

  /// Persist the config AND (re)arm or cancel the native alarm.
  ///
  /// Native `schedule` cancels everything before re-arming, so this is safe to
  /// call repeatedly — it can't leave a stale alarm at an old time behind.
  static Future<void> save({
    bool? isEnabled,
    int? atHour,
    int? atMinute,
    Set<int>? onDays,
    String? playSource,
    bool? withFadeIn,
    double? atVolume,
    int? atSnoozeMinutes,
    int? atFadeSeconds,
    String? atBackground,
    bool? withPulse,
    Song? pickSong,
    String? pickCollection,
    bool clearPick = false,
  }) async {
    enabled = isEnabled ?? enabled;
    hour = (atHour ?? hour).clamp(0, 23);
    minute = (atMinute ?? minute).clamp(0, 59);
    if (onDays != null) {
      days = onDays.where((d) => d >= 1 && d <= 7).toSet();
    }
    source = playSource ?? source;
    fadeIn = withFadeIn ?? fadeIn;
    if (atVolume != null) volume = atVolume.clamp(0.05, 1.0);
    if (atSnoozeMinutes != null) snoozeMinutes = atSnoozeMinutes.clamp(1, 60);
    if (atFadeSeconds != null) fadeSeconds = atFadeSeconds.clamp(0, 300);
    if (atBackground != null && backgrounds.contains(atBackground)) {
      background = atBackground;
    }
    if (withPulse != null) pulse = withPulse;
    if (clearPick) {
      pickedSong = null;
      // Keep source consistent with reloadFrom(): a 'song' alarm without a
      // picked track would wake the user to silence, so degrade to 'liked'.
      if (source == 'song') source = 'liked';
    } else if (pickSong != null) {
      pickedSong = pickSong;
      // Choosing a track IS choosing the source. Making the user also flip a
      // separate radio button is the kind of two-step that ends with an alarm
      // playing something they did not pick.
      source = 'song';
    } else if (pickCollection != null) {
      pickedCollection = pickCollection;
      // Choosing a collection IS choosing the source, same as a single song.
      source = 'collection';
    }

    final prefs = await SharedPreferences.getInstance();
    if (pickedSong == null) {
      await prefs.remove(kPickedSong);
    } else {
      await prefs.setString(kPickedSong, jsonEncode(pickedSong!.toMap()));
    }
    await prefs.setBool(kEnabled, enabled);
    await prefs.setInt(kHour, hour);
    await prefs.setInt(kMinute, minute);
    await prefs.setString(kDays, days.join(','));
    await prefs.setString(kSource, source);
    if (pickedCollection == null) {
      await prefs.remove(kPickedCollection);
    } else {
      await prefs.setString(kPickedCollection, pickedCollection!);
    }
    await prefs.setBool(kFadeIn, fadeIn);
    await prefs.setInt(kVolumePct, (volume * 100).round().clamp(5, 100));
    await prefs.setInt(kSnoozeMin, snoozeMinutes);
    await prefs.setInt(kFadeSec, fadeSeconds);
    await prefs.setString(kBackground, background);
    await prefs.setBool(kPulse, pulse);

    await _apply();
  }

  static Future<void> _apply() async {
    try {
      if (!enabled) {
        await _ch.invokeMethod('cancel');
        return;
      }
      final args = <String, Object?>{
        'hour': hour,
        'minute': minute,
        // Dart's Monday..Sunday is 1..7; Calendar's Sunday..Saturday is 1..7.
        // Convert here so the native side can use Calendar constants directly.
        'days': days.map(_toCalendarDay).toList(),
      };
      // When a one-off alarm rings, so it can be switched off once it has
      // (see [syncRungOnce]); a repeating one keeps no such time.
      {
        final prefs = await SharedPreferences.getInstance();
        if (days.isEmpty) {
          await prefs.setInt(kOnceAt, _nextOccurrence(DateTime.now()).millisecondsSinceEpoch);
        } else {
          await prefs.remove(kOnceAt);
        }
      }
      if (Platform.isIOS) {
        // iOS rings through the system (AlarmKit), which plays a clip of the
        // prepared track made natively, with the volume and fade-in baked in.
        final prefs = await SharedPreferences.getInstance();
        // The file's current place, not the stored path: iOS moves the app's
        // folder on every update or SideStore refresh, and a stale path made
        // the alarm fall back to the system tone.
        final file = await _alarmFile();
        final ready = prefs.getString(kTrackId) != null && file.existsSync();
        args['trackPath'] = ready ? file.path : null;
        args['title'] = prefs.getString(kTrackTitle) ?? pickedSong?.title;
        args['fadeSeconds'] = fadeIn ? fadeSeconds : 0;
        args['volume'] = volume;
      }
      await _ch.invokeMethod('schedule', args);
    } on PlatformException catch (_) {
      // A refused alarm must not break the settings screen.
    } on MissingPluginException catch (_) {
      // Non-Android platform / channel absent.
    }
  }

  /// Dart `DateTime.monday`(1)…`sunday`(7) → java `Calendar.SUNDAY`(1)…`SATURDAY`(7).
  static int _toCalendarDay(int dartWeekday) =>
      dartWeekday == DateTime.sunday ? 1 : dartWeekday + 1;

  /// The next time the clock reads [hour]:[minute], today or tomorrow.
  /// Uses calendar-day arithmetic rather than `+ Duration(days: 1)` so DST
  /// spring-forward / fall-back days still land at exact wall-clock [hour]:[minute].
  static DateTime _nextOccurrence(DateTime now) {
    final today = DateTime(now.year, now.month, now.day, hour, minute);
    return today.isAfter(now)
        ? today
        : DateTime(now.year, now.month, now.day + 1, hour, minute);
  }

  /// True while [AlarmRingingPage] is already on the root navigator so
  /// [SplashScreen] and [MainLayout] never double-push a second alarm screen.
  static bool ringingScreenOpen = false;

  /// The next [DateTime] this alarm will ring (accounting for selected repeat
  /// weekdays), or null when the alarm is off.
  static DateTime? nextScheduledRing(DateTime now) {
    if (!enabled) return null;
    if (days.isEmpty) return _nextOccurrence(now);
    DateTime? best;
    for (final d in days) {
      var delta = (d - now.weekday + 7) % 7;
      var candidate = DateTime(now.year, now.month, now.day + delta, hour, minute);
      if (!candidate.isAfter(now)) {
        candidate = DateTime(now.year, now.month, now.day + delta + 7, hour, minute);
      }
      if (best == null || candidate.isBefore(best)) best = candidate;
    }
    return best;
  }

  /// Human-readable countdown until the next ring ("Rings in 7h 18m"), matching
  /// Samsung One UI Clock. Empty string when the alarm is off.
  static String nextRingCountdown(DateTime now) {
    final target = nextScheduledRing(now);
    if (target == null) return '';
    final diff = target.difference(now);
    final totalMin = (diff.inSeconds + 59) ~/ 60;
    if (totalMin <= 1) return 'Rings in less than a minute';
    final d = totalMin ~/ (24 * 60);
    final h = (totalMin % (24 * 60)) ~/ 60;
    final m = totalMin % 60;
    final parts = <String>[];
    if (d > 0) parts.add('$d ${d == 1 ? 'day' : 'days'}');
    if (h > 0) parts.add('$h ${h == 1 ? 'hr' : 'hrs'}');
    if (m > 0 && d == 0) parts.add('$m min');
    return 'Rings in ${parts.join(' ')}';
  }

  /// Builds a lightweight display [Song] straight from [AlarmAudioService.snapshot]
  /// so cold-start [AlarmRingingPage] can show the cover, title, and artist
  /// instantaneously before the library provider finishes booting.
  static Song? songFromSnapshot(Map<String, dynamic> state) {
    if (state['fallback'] == true) return null;
    final id = (state['videoId'] as String?) ?? '';
    final title = (state['title'] as String?) ?? '';
    final artist = (state['artist'] as String?) ?? '';
    final image = (state['image'] as String?) ?? '';
    if (id.isNotEmpty && pickedSong?.id == id) return pickedSong;
    if (title.isEmpty) return null;
    return Song(
      id: id.isNotEmpty ? id : 'alarm_track',
      title: title,
      artist: artist.isNotEmpty ? artist : 'Auvy alarm',
      image: image,
    );
  }

  /// True when an offline audio file is currently prepared on disk.
  static Future<bool> isPreparedOffline() async {
    try {
      final f = await _alarmFile();
      if (!f.existsSync() || f.lengthSync() <= 0) return false;
      final prefs = await SharedPreferences.getInstance();
      return (prefs.getString(kTrackId) ?? '').isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  static const MethodChannel _batteryCh = MethodChannel('com.auvy.app/cookies');

  /// True when Android allows Auvy to run unrestricted in the background
  /// (critical on Samsung One UI so Sleeping Apps never blocks wake-up alarms).
  static Future<bool> isBatteryUnrestricted() async {
    if (!Platform.isAndroid) return true;
    try {
      return await _batteryCh.invokeMethod<bool>('isIgnoringBatteryOptimizations') ?? true;
    } catch (_) {
      return true;
    }
  }

  static Future<void> requestBatteryUnrestricted() async {
    if (!Platform.isAndroid) return;
    try {
      await _batteryCh.invokeMethod('requestIgnoreBatteryOptimizations');
    } catch (_) {}
  }

  /// False on iPhones before iOS 26, which can't ring an alarm from an app,
  /// and on computers; the alarm is hidden there. Always true on Android.
  static Future<bool> isSupported() async {
    if (Platform.isAndroid) return true;
    try {
      return await _ch.invokeMethod<bool>('isSupported') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// A one-off alarm that has rung is switched off, as a phone's own alarm
  /// clock does: the system has dropped it, and leaving it on meant the next
  /// save or the daily new track set it again for the following day, so
  /// "Once" rang every day.
  static Future<void> syncRungOnce() async {
    if (!enabled || days.isNotEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      // The snooze time is written natively; read what is on disk now.
      await prefs.reload();
      final at = prefs.getInt(kOnceAt);
      final now = DateTime.now().millisecondsSinceEpoch;
      if (at == null) return;
      if (Platform.isIOS) {
        if (now < at + 60000) return;
        if (await _ch.invokeMethod<bool>('isArmed') == true) return;
      } else {
        // Well past its time (it may still be ringing just after), and no
        // snooze waiting: switching off cancels a pending snooze too.
        if (now < at + 10 * 60000) return;
        if ((prefs.getInt(kSnoozeAt) ?? 0) > now) return;
      }
      enabled = false;
      await prefs.setBool(kEnabled, false);
      await prefs.remove(kOnceAt);
      print('alarm: the one-off alarm has rung, so it is off now');
    } catch (_) {}
  }

  /// True when the OS will honour an exact alarm. False on Android 12+ until the
  /// user allows it — the alarm still fires, just possibly minutes late.
  static Future<bool> canScheduleExact() async {
    try {
      return await _ch.invokeMethod<bool>('canScheduleExact') ?? true;
    } catch (_) {
      return true;
    }
  }

  /// True when the OS will let the alarm SCREEN appear over the lockscreen.
  ///
  /// False (Android 14+, permission not granted) means the alarm still rings, but
  /// the user has to unlock the phone to see the stop button — worth saying out
  /// loud in settings rather than discovering at 07:00.
  static Future<bool> canUseFullScreen() async {
    try {
      return await _ch.invokeMethod<bool>('canUseFullScreenIntent') ?? true;
    } catch (_) {
      return true;
    }
  }

  /// Opens the OS toggle behind [canUseFullScreen].
  static Future<void> requestFullScreen() async {
    try {
      await _ch.invokeMethod('requestFullScreenIntent');
    } catch (_) {}
  }

  /// Opens the OS "Alarms & reminders" toggle (Android 12+).
  static Future<void> requestExactPermission() async {
    try {
      await _ch.invokeMethod('requestExactPermission');
    } catch (_) {}
  }

  /// Was this launch triggered BY the alarm? Read-and-clear on the native side,
  /// so it answers true exactly once per firing.
  static Future<bool> consumePendingAlarm() async {
    try {
      return await _ch.invokeMethod<bool>('consumePendingAlarm') ?? false;
    } catch (_) {
      return false;
    }
  }

  static Song? _decodeSong(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) return Song.fromMap(Map<String, dynamic>.from(decoded));
    } catch (_) {
      // A malformed entry must not brick the alarm screen — treat as "none".
    }
    return null;
  }

  // Pre-caching the alarm track

  /// Where the alarm's audio lives: its own file, outside the play cache (which
  /// evicts) and outside Downloads (which would show in the library). One track,
  /// overwritten in place, so it never grows.
  static Future<File> _alarmFile() async {
    final dir = await getApplicationSupportDirectory();
    final sub = Directory('${dir.path}/alarm');
    if (!sub.existsSync()) sub.createSync(recursive: true);
    return File('${sub.path}/alarm_track.m4a');
  }

  /// Offline cover image for the staged alarm track so standalone
  /// `AlarmActivity` and Wake-up Settings always show crisp artwork even in
  /// Airplane Mode or with no internet.
  static Future<File> _alarmCoverFile() async {
    final dir = await getApplicationSupportDirectory();
    final sub = Directory('${dir.path}/alarm');
    if (!sub.existsSync()) sub.createSync(recursive: true);
    return File('${sub.path}/alarm_cover.jpg');
  }

  static final RegExp _ytVideoIdRe = RegExp(r'^[A-Za-z0-9_-]{11}$');

  /// Best image source for [song]: prefers a local cached cover from
  /// [AudioCacheManager], then [song.image], and finally the standard YouTube
  /// thumbnail when a YouTube track's stored metadata lacks a URL.
  static String bestImageForSong(Song song) {
    final resolved = AudioCacheManager().getDisplayImage(song.id, song.image);
    if (resolved.isNotEmpty) return resolved;
    if (_ytVideoIdRe.hasMatch(song.id)) {
      return 'https://i.ytimg.com/vi/${song.id}/hqdefault.jpg';
    }
    return '';
  }

  static const int _maxAlarmCoverBytes = 4 * 1024 * 1024;

  /// Copies or downloads [song]'s cover into `<appSupport>/alarm/alarm_cover.jpg`
  /// and returns that local path (falling back to [bestImageForSong] if offline
  /// and not yet cached).
  static Future<String> cacheCoverForSong(Song song) async {
    final source = bestImageForSong(song);
    if (source.isEmpty) return '';
    try {
      final dst = await _alarmCoverFile();
      final tmp = File('${dst.path}.part');

      // 1. Already a local file (downloaded / cached cover).
      if (!source.startsWith('http://') &&
          !source.startsWith('https://') &&
          !source.startsWith('assets/')) {
        final local = File(source);
        if (local.existsSync() && local.lengthSync() > 0) {
          if (local.path != dst.path) {
            await local.copy(tmp.path);
            await tmp.rename(dst.path);
          }
          return dst.path;
        }
        return '';
      }

      if (source.startsWith('assets/')) return source;

      // 2. Already in Flutter's image cache on disk — zero network needed.
      try {
        final cached = await CustomImageCacheManager().getFileFromCache(source);
        if (cached != null &&
            cached.file.existsSync() &&
            cached.file.lengthSync() > 0) {
          await cached.file.copy(tmp.path);
          await tmp.rename(dst.path);
          return dst.path;
        }
      } catch (_) {}

      // 3. Fetch over the network with SSRF + magic-byte validation.
      if (ListeningPolicy.offlineMode) return source;
      final resolvedUrl = await resolvePublicStreamUrl(source);
      if (resolvedUrl == null) return source;
      final req = http.Request('GET', Uri.parse(resolvedUrl))
        ..followRedirects = false;
      final res = await HttpPool()
          .getClient()
          .send(req)
          .timeout(const Duration(seconds: 12));
      if (res.statusCode != 200 || (res.contentLength ?? 0) > _maxAlarmCoverBytes) {
        await res.stream.drain<void>().catchError((_) {});
        return source;
      }
      final bytes = await readStreamedBytesBounded(
        res,
        maxBytes: _maxAlarmCoverBytes,
        timeout: const Duration(seconds: 12),
      );
      if (bytes == null || bytes.isEmpty || !isValidImageMagic(bytes)) return source;
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(dst.path);
      return dst.path;
    } catch (_) {
      try {
        final dst = await _alarmCoverFile();
        final tmp = File('${dst.path}.part');
        if (tmp.existsSync()) tmp.deleteSync();
      } catch (_) {}
      return source;
    }
  }

  /// True when the prepared file is missing, stale, or for the wrong track.
  ///
  /// [wantId] is the track the caller intends to prepare. When [source] is
  /// 'song' that is the user's explicit pick and it must match exactly;
  /// otherwise any track from the pool will do and only freshness matters, so a
  /// re-pick happens about once a day instead of on every app resume.
  static Future<bool> needsPreparation({String? wantId}) async {
    try {
      final f = await _alarmFile();
      if (!f.existsSync() || f.lengthSync() <= 0) return true;
      final prefs = await SharedPreferences.getInstance();
      final haveId = prefs.getString(kTrackId);
      if (wantId != null && haveId != wantId) return true;
      // Switching sources (e.g. 'liked' → 'top' or 'recent' or 'collection')
      // invalidates the prepared track even within the 20-hour freshness window.
      final expectedSource = source == 'collection'
          ? 'collection:${pickedCollection ?? ''}'
          : source;
      final haveSource = prefs.getString(kTrackSource);
      if (haveSource != expectedSource) return true;
      final at = prefs.getInt(kTrackAt) ?? 0;
      return DateTime.now().millisecondsSinceEpoch - at > _trackFreshFor.inMilliseconds;
    } catch (_) {
      return true;
    }
  }

  /// The title of the track currently sitting in the alarm slot, for logging and
  /// for telling the user what will actually play.
  static Future<String> preparedTitle() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString(kTrackTitle) ?? '(none)';
    } catch (_) {
      return '(none)';
    }
  }

  /// Copy an already-downloaded track into the alarm slot. Free — no network.
  static Future<bool> storeFromFile(Song song, String sourcePath) async {
    try {
      final src = File(sourcePath);
      if (!src.existsSync() || src.lengthSync() <= 0) return false;
      final dst = await _alarmFile();
      final tmp = File('${dst.path}.part');
      await src.copy(tmp.path);
      await tmp.rename(dst.path);
      await _recordPrepared(song, dst.path);
      // Logged like the download path. Without this the copy — the FAST, common
      // case for an already-cached track — completed silently, which made a
      // working prepare indistinguishable from one that never ran.
      print('alarm track ready (copied from cache): ${song.title}');
      return true;
    } catch (e) {
      print('WARN: alarm track copy failed: $e');
      try {
        final dst = await _alarmFile();
        final tmp = File('${dst.path}.part');
        if (tmp.existsSync()) tmp.deleteSync();
      } catch (_) {}
      return false;
    }
  }

  /// Cancels any armed OS alarms/snoozes, removes cached alarm audio and iOS
  /// `Library/Sounds/auvy_alarm_*.caf` clips, wipes `auvy_alarm_*` preferences,
  /// and resets in-memory statics. Called on logout, device revocation, account
  /// switch, and account deletion so alarms never ring or leak across accounts.
  static Future<void> resetForAccountWipe() async {
    enabled = false;
    hour = 7;
    minute = 30;
    days = <int>{};
    source = 'liked';
    pickedSong = null;
    pickedCollection = null;
    fadeIn = true;
    volume = 1.0;
    background = 'accent';
    pulse = true;
    snoozeMinutes = kSnoozeMinutesDefault;
    fadeSeconds = 30;
    try {
      await _ch.invokeMethod('cancel', {'includeSnooze': true, 'clearClip': true});
    } catch (_) {}
    try {
      await _ch.invokeMethod('stopAlarmAudio');
    } catch (_) {}
    try {
      final f = await _alarmFile();
      if (f.existsSync()) await f.delete();
      final part = File('${f.path}.part');
      if (part.existsSync()) await part.delete();
      final cover = await _alarmCoverFile();
      if (cover.existsSync()) await cover.delete();
      final coverPart = File('${cover.path}.part');
      if (coverPart.existsSync()) await coverPart.delete();
    } catch (_) {}
    try {
      final prefs = await SharedPreferences.getInstance();
      final alarmKeys = prefs.getKeys().where((k) => k.startsWith('auvy_alarm_')).toList();
      for (final k in alarmKeys) {
        await prefs.remove(k);
      }
    } catch (_) {}
  }

  /// Download a track into the alarm slot.
  ///
  /// Writes to a temp file and renames on success, so an interrupted download
  /// can never leave a truncated file where the alarm expects a playable one —
  /// which would trade "wrong song" for "no alarm".
  static const int _maxAlarmAudioBytes = 32 * 1024 * 1024;

  static Future<bool> storeFromUrl(Song song, String url, String? userAgent) async {
    if (ListeningPolicy.offlineMode) return false;
    final resolvedUrl = await resolvePublicStreamUrl(url, userAgent: userAgent);
    if (resolvedUrl == null) {
      print('WARN: alarm track download refused (non-public URL)');
      return false;
    }
    try {
      final dst = await _alarmFile();
      final tmp = File('${dst.path}.part');
      final request = http.Request('GET', Uri.parse(resolvedUrl))
        ..followRedirects = false;
      if (userAgent != null && userAgent.isNotEmpty) {
        request.headers['User-Agent'] = userAgent;
      }
      // A bounded range, as the play cache asks (audio_cache_manager): without
      // one YouTube sends at about playback speed, so a 4 MB track took over a
      // minute and died whenever the phone was locked meanwhile (on iOS, as
      // "File closed" on the next resume).
      final clen = int.tryParse(
          RegExp(r'[?&]clen=(\d+)').firstMatch(resolvedUrl)?.group(1) ??
              RegExp(r'[?&]clen=(\d+)').firstMatch(url)?.group(1) ??
              '');
      if (clen != null && clen > _maxAlarmAudioBytes) {
        print('WARN: alarm track too large ($clen bytes)');
        return false;
      }
      if (clen != null && clen > 0) request.headers['Range'] = 'bytes=0-${clen - 1}';
      final response = await HttpPool()
          .getClient()
          .send(request)
          .timeout(const Duration(seconds: 30));
      if (response.statusCode != 200 && response.statusCode != 206) {
        await response.stream.drain<void>().catchError((_) {});
        print('WARN: alarm track download refused (${response.statusCode})');
        return false;
      }
      if ((response.contentLength ?? 0) > _maxAlarmAudioBytes) {
        await response.stream.drain<void>().catchError((_) {});
        print('WARN: alarm track exceeds size limit');
        return false;
      }
      final sink = tmp.openWrite();
      var written = 0;
      try {
        await for (final chunk in response.stream.timeout(const Duration(seconds: 45))) {
          written += chunk.length;
          if (written > _maxAlarmAudioBytes) {
            throw StateError('Alarm audio exceeded $_maxAlarmAudioBytes bytes');
          }
          sink.add(chunk);
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      if (!tmp.existsSync() || tmp.lengthSync() <= 0) return false;
      if (clen != null && clen > 0 && tmp.lengthSync() != clen) {
        print('WARN: alarm track download incomplete (${tmp.lengthSync()} of $clen bytes)');
        tmp.deleteSync();
        return false;
      }
      await tmp.rename(dst.path);
      await _recordPrepared(song, dst.path);
      print('alarm track ready: ${song.title}');
      return true;
    } catch (e) {
      print('WARN: alarm track download failed: $e');
      try {
        final dst = await _alarmFile();
        final tmp = File('${dst.path}.part');
        if (tmp.existsSync()) tmp.deleteSync();
      } catch (_) {}
      return false;
    }
  }

  static Future<void> _recordPrepared(Song song, String path) async {
    final coverPath = await cacheCoverForSong(song);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(kTrackPath, path);
    await prefs.setString(kTrackId, song.id);
    await prefs.setString(kTrackTitle, song.title);
    await prefs.setString(kTrackArtist, song.artist);
    await prefs.setString(kTrackImage, coverPath.isNotEmpty ? coverPath : song.image);
    await prefs.setInt(kTrackAt, DateTime.now().millisecondsSinceEpoch);
    await prefs.setString(
      kTrackSource,
      source == 'collection' ? 'collection:${pickedCollection ?? ''}' : source,
    );
    // iOS: the system plays the alarm, from a clip of this file, so the alarm
    // is set again to pick up the new track.
    if (Platform.isIOS && enabled) await _apply();
  }

  /// Forget the prepared track (alarm turned off). Leaves the file: re-arming
  /// soon after is common, and one track is not worth re-downloading.
  static Future<void> clearPreparedTrack() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(kTrackPath);
      await prefs.remove(kTrackId);
    } catch (_) {}
  }

  // Handover from the native alarm

  /// What the native alarm service is currently playing, if anything:
  /// `{active, videoId, positionMs, fallback}`.
  static Future<Map<String, dynamic>> audioState() async {
    try {
      final res = await _ch.invokeMapMethod<String, dynamic>('alarmAudioState');
      return res ?? const {};
    } catch (_) {
      return const {};
    }
  }

  /// Stop the native alarm audio, so Dart can own the audio output instead.
  static Future<void> stopAudio() async {
    try {
      await _ch.invokeMethod('stopAlarmAudio');
    } catch (_) {}
  }

  /// Called when the alarm was stopped by something OTHER than the on-screen
  /// buttons — e.g. hardware volume key snooze, notification Stop, or the 15m cap.
  static void Function()? onStoppedExternally;

  /// Called when [AlarmAudioService] begins ringing while Auvy is already open
  /// in the foreground (where no `resumed` lifecycle event fires).
  static void Function()? onStartedExternally;

  /// Wire the native -> Dart direction of the alarm channel. Idempotent.
  static void listenForExternalStop() {
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'alarmStoppedExternally') {
        onStoppedExternally?.call();
      } else if (call.method == 'alarmStarted') {
        onStartedExternally?.call();
      }
      return null;
    });
  }

  /// Close the alarm screen: drop the lockscreen flags and, when the alarm is
  /// what opened Auvy, leave the app so the phone returns to where it was.
  static Future<void> exitAlarmScreen() async {
    try {
      await _ch.invokeMethod('exitAlarmScreen');
    } catch (_) {}
  }


  /// Stop the audio and re-arm this alarm in [snoozeMinutes] minutes.
  ///
  /// The re-arm happens natively via AlarmManager, so it survives the app being
  /// killed while the user goes back to sleep, which is the whole point of a
  /// snooze and something a Dart timer could not promise.
  static Future<void> snooze() async {
    try {
      await _ch.invokeMethod('snoozeAlarm');
    } catch (_) {}
  }

  /// When a pending snooze will fire, or null if none. Always asked natively,
  /// never cached: snooze is usually tapped from the alarm's notification, when
  /// this Dart isolate may not exist, so only the native side knows.
  static Future<DateTime?> snoozeTarget() async {
    try {
      final at = await _ch.invokeMethod<int>('snoozeAt');
      if (at == null || at <= 0) return null;
      return DateTime.fromMillisecondsSinceEpoch(at);
    } catch (_) {
      return null;
    }
  }

  /// Cancels a pending snooze without turning off the whole alarm (and losing
  /// tomorrow's schedule). True when there was one to cancel.
  static Future<bool> cancelSnooze() async {
    try {
      return await _ch.invokeMethod<bool>('cancelSnooze') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// "07:30" for display.
  static String get timeLabel =>
      '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';

  /// "Every day" / "Weekdays" / "Mon, Wed, Fri" / "Once".
  static String get daysLabel {
    if (days.isEmpty) return 'Once';
    if (days.length == 7) return 'Every day';
    const weekdays = {1, 2, 3, 4, 5};
    if (days.length == 5 && days.containsAll(weekdays)) return 'Weekdays';
    if (days.length == 2 && days.contains(6) && days.contains(7)) return 'Weekends';
    const names = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    final sorted = days.toList()..sort();
    return sorted.map((d) => names[d - 1]).join(', ');
  }
}
