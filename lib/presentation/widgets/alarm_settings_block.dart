import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:auvy/presentation/widgets/permission_guide.dart';
import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/logic/library_integrity.dart';
import 'package:auvy/presentation/desktop/desktop_popup.dart';
import 'package:auvy/presentation/pages/alarm_ringing_page.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:auvy/presentation/theme/auvy_tokens.dart';
import 'package:auvy/presentation/widgets/animated_toast.dart';
import 'package:auvy/presentation/widgets/auvy_image.dart';
import 'package:auvy/presentation/widgets/settings_kit.dart';
import 'package:auvy/presentation/widgets/wheel_time_picker.dart';
import 'package:auvy/providers/intelligence_provider.dart';
import 'package:auvy/providers/library_provider.dart';
import 'package:auvy/providers/player_provider.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/services/alarm_service.dart';
import 'package:auvy/services/haptic_service.dart';
import 'package:auvy/services/listening_policy.dart';

/// Bottom sheet for choosing the one track the alarm plays. A filter over songs
/// Auvy already has metadata for, not a live search: no network, instant, and
/// every entry is something the user listens to. The pick is downloaded right
/// away so it plays offline.
class _SongPickerSheet extends StatefulWidget {
  const _SongPickerSheet({required this.songs, required this.scheme});

  final List<Song> songs;
  final ColorScheme scheme;

  @override
  State<_SongPickerSheet> createState() => _SongPickerSheetState();
}

class _SongPickerSheetState extends State<_SongPickerSheet> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final s = widget.scheme;
    final q = _query.trim().toLowerCase();
    final shown = q.isEmpty
        ? widget.songs
        : widget.songs
            .where((track) =>
                track.title.toLowerCase().contains(q) ||
                track.artist.toLowerCase().contains(q))
            .toList();

    return SafeArea(
      child: Padding(
        // Keeps the field above the keyboard instead of behind it.
        padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
        child: SizedBox(
          height: MediaQuery.of(context).size.height * 0.72,
          child: Column(
            children: [
              Container(
                width: 38,
                height: 4,
                margin: const EdgeInsets.symmetric(vertical: 10),
                decoration: BoxDecoration(
                  color: s.onSurfaceVariant.withOpacity(0.35),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 2, 18, 10),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Wake up to this song',
                    style: AuvyTokens.sheetTitle.copyWith(color: s.onSurface),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: TextField(
                  autofocus: false,
                  style: AuvyTokens.field(TextStyle(color: s.onSurface, fontSize: 14)),
                  onChanged: (v) => setState(() => _query = v),
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => FocusScope.of(context).unfocus(),
                  decoration: InputDecoration(
                    hintText: 'Search your music',
                    hintStyle: AuvyTokens.field(
                      TextStyle(color: s.onSurfaceVariant, fontSize: 14),
                    ),
                    prefixIcon: Icon(
                      Icons.search_rounded,
                      color: s.onSurfaceVariant,
                      size: 20,
                    ),
                    filled: true,
                    fillColor: s.surfaceContainerHighest,
                    contentPadding: const EdgeInsets.symmetric(vertical: 6),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
              Expanded(
                child: shown.isEmpty
                    ? Center(
                        child: Text(
                          'Nothing matches',
                          style: TextStyle(color: s.onSurfaceVariant, fontSize: 13),
                        ),
                      )
                    : ListView.builder(
                        itemCount: shown.length,
                        itemBuilder: (ctx, i) {
                          final track = shown[i];
                          return ListTile(
                            onTap: () {
                              HapticService.selection();
                              Navigator.of(ctx).pop(track);
                            },
                            leading: AuvyImage(
                              path: track.image,
                              width: 44,
                              height: 44,
                              borderRadius: ListeningPolicy.roundArtwork(8),
                            ),
                            title: Text(
                              track.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: s.onSurface,
                                fontSize: 14,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            subtitle: Text(
                              track.artist,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: s.onSurfaceVariant,
                                fontSize: 12,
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

const List<(String, String)> kRegionOptions = [
  ('', 'Auto (device)'),
  ('US', 'United States'),
  ('GB', 'United Kingdom'),
  ('SE', 'Sweden'),
  ('NO', 'Norway'),
  ('DK', 'Denmark'),
  ('DE', 'Germany'),
  ('FR', 'France'),
  ('ES', 'Spain'),
  ('IT', 'Italy'),
  ('NL', 'Netherlands'),
  ('CA', 'Canada'),
  ('AU', 'Australia'),
  ('BR', 'Brazil'),
  ('MX', 'Mexico'),
  ('IN', 'India'),
  ('JP', 'Japan'),
  ('KR', 'South Korea'),
  ('NG', 'Nigeria'),
  ('ZA', 'South Africa'),
  ('TR', 'Türkiye'),
  ('PL', 'Poland'),
];

/// Wake-up alarm settings in Auvy's Flow design standard.
///
/// The alarm is scheduled NATIVELY (`AlarmScheduler.kt` / iOS AlarmKit) so it
/// survives Doze and process death. This block presents:
///  • A Samsung One UI / Flow hero time card with live next-ring countdown,
///    tappable clock, inline weekday pills, and offline audio status.
///  • Live device readiness checks (full-screen lockscreen permission, exact
///    alarms, unrestricted battery) that auto-refresh when returning from
///    system Settings.
///  • Grouped Flow [SettingsCard]s for wake-up sound, volume/fade, ringing
///    appearance, snooze, and a live interactive alarm preview.
class AlarmSettingsBlock extends ConsumerStatefulWidget {
  const AlarmSettingsBlock({super.key});

  @override
  ConsumerState<AlarmSettingsBlock> createState() => _AlarmSettingsBlockState();
}

class _AlarmSettingsBlockState extends ConsumerState<AlarmSettingsBlock>
    with WidgetsBindingObserver {
  /// null while unknown; false means Android will batch the alarm (or, on
  /// iOS, that Auvy isn't allowed to ring alarms).
  bool? _canExact;
  bool? _canFullScreen;
  bool? _batteryUnrestricted;

  /// Android only: the alarm's notification carries the full-screen ringing
  /// page, so without notifications the phone stays dark.
  bool? _canNotify;

  /// Offline readiness state of the staged alarm audio file.
  bool _preparedOffline = false;
  String? _preparedTitle;
  String? _preparedTrackId;
  String? _preparedCoverPath;

  /// False on an iPhone before iOS 26, which can't ring an alarm from an app.
  bool _supported = true;

  /// When a pending snooze fires, or null when none is armed.
  DateTime? _snoozeAt;
  Timer? _snoozeTick;

  /// Keeps the "Rings in X hrs Y min" countdown accurate while the page is open.
  Timer? _countdownTick;

  ColorScheme _s = AccentTones.of(Colors.blue).scheme;
  AccentTones _tones = AccentTones.of(Colors.blue);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _checkReadiness();
    _checkSnooze();
    AlarmService.isSupported().then((ok) {
      if (mounted && !ok) setState(() => _supported = false);
    });
    _countdownTick = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted && AlarmService.enabled) setState(() {});
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Returning from Samsung/Android Settings after granting Full-Screen
      // Notifications, Exact Alarms, or Unrestricted Battery: refresh right away.
      _checkReadiness();
      _checkSnooze();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _snoozeTick?.cancel();
    _countdownTick?.cancel();
    super.dispose();
  }

  static String _clock(DateTime t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  static String _inMinutes(DateTime t) {
    final mins = t.difference(DateTime.now()).inMinutes;
    return mins < 1 ? '' : ' · in $mins min';
  }

  Future<void> _checkReadiness() async {
    await Future.wait([
      _checkExact(),
      _checkFullScreen(),
      _checkBattery(),
      _checkPrepared(),
      _checkNotify(),
    ]);
  }

  Future<void> _checkNotify() async {
    if (!Platform.isAndroid) return;
    final ok = await PermissionGuide.granted(AuvyPermission.notifications);
    if (mounted) setState(() => _canNotify = ok);
  }

  Future<bool> _askNotify() async {
    if (!Platform.isAndroid) return true;
    final ok = await PermissionGuide.ensure(
      context,
      AuvyPermission.notifications,
      why: 'wake the screen and show the alarm when it rings',
      accent: ref.read(themeProvider),
    );
    _checkNotify();
    return ok;
  }

  Future<void> _checkSnooze() async {
    final at = await AlarmService.snoozeTarget();
    if (!mounted) return;
    setState(() => _snoozeAt = at);
    _snoozeTick?.cancel();
    if (at != null) {
      _snoozeTick = Timer.periodic(const Duration(seconds: 15), (_) => _checkSnooze());
    }
  }

  Future<void> _checkFullScreen() async {
    final ok = await AlarmService.canUseFullScreen();
    if (mounted) setState(() => _canFullScreen = ok);
  }

  Future<void> _checkExact() async {
    final ok = await AlarmService.canScheduleExact();
    if (mounted) setState(() => _canExact = ok);
  }

  Future<void> _checkBattery() async {
    final ok = await AlarmService.isBatteryUnrestricted();
    if (mounted) setState(() => _batteryUnrestricted = ok);
  }

  Future<void> _checkPrepared() async {
    final ready = await AlarmService.isPreparedOffline();
    String? title;
    String? trackId;
    String? coverPath;
    if (ready) {
      try {
        final prefs = await SharedPreferences.getInstance();
        title = prefs.getString(AlarmService.kTrackTitle);
        trackId = prefs.getString(AlarmService.kTrackId);
        coverPath = prefs.getString(AlarmService.kTrackImage);
      } catch (_) {}
    }
    if (mounted) {
      setState(() {
        _preparedOffline = ready;
        _preparedTitle = (title != null && title.isNotEmpty) ? title : null;
        _preparedTrackId = (trackId != null && trackId.isNotEmpty) ? trackId : null;
        _preparedCoverPath = (coverPath != null && coverPath.isNotEmpty) ? coverPath : null;
      });
    }
  }

  /// Best available cover image for [song], preferring the offline-cached
  /// alarm cover or local audio cache cover before remote URLs.
  String _displayCoverFor(Song song) {
    if (_preparedTrackId == song.id && (_preparedCoverPath ?? '').isNotEmpty) {
      return _preparedCoverPath!;
    }
    return AlarmService.bestImageForSong(song);
  }

  Future<void> _pickTime() async {
    HapticService.selection();
    final picked = await showWheelTimePicker(
      context,
      theme: ref.read(themeProvider),
      title: 'Wake me at',
      initialHour: AlarmService.hour,
      initialMinute: AlarmService.minute,
      hourCount: 24,
    );
    if (picked == null) return;
    await AlarmService.save(atHour: picked.hour, atMinute: picked.minute);
    if (mounted) setState(() {});
  }

  void _refreshPreparedTrack() {
    if (!mounted || !AlarmService.enabled) return;
    final picked = AlarmService.pickedSong;
    final lib = ref.read(libraryProvider);
    final coll = AlarmService.pickedCollection;
    final pool = AlarmService.source == 'song' && picked != null
        ? <Song>[picked]
        : (AlarmService.source == 'collection' && coll != null
            ? (lib.playlistSongs[coll] ?? const <Song>[])
            : <Song>[
                ...lib.likedSongs,
                ...ref.read(playerProvider).history,
              ]);
    if (pool.isEmpty) return;
    Future(() async {
      await ref.read(playerProvider.notifier).prepareAlarmTrack(pool);
      if (mounted) await _checkPrepared();
    });
  }

  /// Resolves a representative song for the live alarm screen preview.
  Song? _resolvePreviewSong() {
    Song? chosen;
    if (AlarmService.source == 'song' && AlarmService.pickedSong != null) {
      chosen = AlarmService.pickedSong;
    } else {
      final lib = ref.read(libraryProvider);
      if (AlarmService.source == 'collection' && AlarmService.pickedCollection != null) {
        final list = lib.playlistSongs[AlarmService.pickedCollection!];
        if (list != null && list.isNotEmpty) chosen = list.first;
      }
      if (chosen == null) {
        final player = ref.read(playerProvider);
        if (player.currentSong != null) {
          chosen = player.currentSong;
        } else if (lib.likedSongs.isNotEmpty) {
          chosen = lib.likedSongs.first;
        } else if (player.history.isNotEmpty) {
          chosen = player.history.first;
        }
      }
    }
    if (chosen == null) {
      return Song(
        id: 'alarm_preview',
        title: 'Morning Light',
        artist: 'Auvy Wake-Up Preview',
        image: '',
      );
    }
    final cover = _displayCoverFor(chosen);
    return cover == chosen.image ? chosen : chosen.copyWith(image: cover);
  }

  Future<void> _openPreview(Color theme) async {
    final previewSong = _resolvePreviewSong();
    final action = await Navigator.of(context, rootNavigator: true).push<AlarmAction>(
      PageRouteBuilder<AlarmAction>(
        opaque: true,
        transitionDuration: AuvyTokens.menu,
        reverseTransitionDuration: AuvyTokens.quick,
        pageBuilder: (_, __, ___) => AlarmRingingPage(
          song: previewSong,
          accent: theme,
          preview: true,
        ),
        transitionsBuilder: (_, anim, __, child) => FadeTransition(
          opacity: CurvedAnimation(parent: anim, curve: AuvyTokens.ease),
          child: child,
        ),
      ),
    );
    if (!mounted || action == null) return;
    AnimatedToast.message(
      action == AlarmAction.snooze
          ? 'Preview: Snoozed for ${AlarmService.snoozeMinutes} min'
          : 'Preview: Alarm stopped',
    );
  }

  Future<void> _pickCollection() async {
    final lib = ref.read(libraryProvider);
    final names = lib.playlistSongs.entries
        .where((e) => e.value.isNotEmpty && !isFreshReserveKey(e.key))
        .map((e) => e.key)
        .toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

    if (names.isEmpty) {
      AnimatedToast.message('Save or download an album or playlist first.');
      return;
    }

    final s = _s;
    final chosen = await showAdaptiveSheet<String>(
      context: context,
      useRootNavigator: true,
      backgroundColor: _tones.surfaceHigh,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: SizedBox(
          height: MediaQuery.of(ctx).size.height * 0.62,
          child: Column(
            children: [
              Container(
                width: 38,
                height: 4,
                margin: const EdgeInsets.symmetric(vertical: 10),
                decoration: BoxDecoration(
                  color: s.onSurfaceVariant.withOpacity(0.35),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 2, 18, 10),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Wake up to this album or playlist',
                    style: AuvyTokens.sheetTitle.copyWith(color: s.onSurface),
                  ),
                ),
              ),
              Expanded(
                child: ListView.builder(
                  itemCount: names.length,
                  itemBuilder: (c, i) {
                    final name = names[i];
                    final tracks = lib.playlistSongs[name] ?? const <Song>[];
                    return ListTile(
                      onTap: () {
                        HapticService.selection();
                        Navigator.of(c).pop(name);
                      },
                      leading: AuvyImage(
                        path: tracks.isEmpty ? '' : tracks.first.image,
                        width: 44,
                        height: 44,
                        borderRadius: ListeningPolicy.roundArtwork(8),
                      ),
                      title: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: s.onSurface,
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      subtitle: Text(
                        '${tracks.length} ${tracks.length == 1 ? 'song' : 'songs'}',
                        style: TextStyle(
                          color: s.onSurfaceVariant,
                          fontSize: 12,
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

    if (chosen == null) return;
    await AlarmService.save(pickCollection: chosen);
    if (mounted) setState(() {});
    _refreshPreparedTrack();
  }

  Future<void> _pickSong() async {
    final lib = ref.read(libraryProvider);
    final byId = <String, Song>{};
    void consider(Iterable<Song> list) {
      for (final s in list) {
        if (s.id.isEmpty) continue;
        final resolved = AlarmService.bestImageForSong(s);
        final candidate = resolved == s.image ? s : s.copyWith(image: resolved);
        final existing = byId[s.id];
        if (existing == null) {
          byId[s.id] = candidate;
        } else if (existing.image.isEmpty && candidate.image.isNotEmpty) {
          byId[s.id] = candidate;
        }
      }
    }

    consider(lib.likedSongs);
    for (final e in lib.playlistSongs.entries) {
      if (!isFreshReserveKey(e.key)) consider(e.value);
    }
    consider(ref.read(playerProvider).history);
    consider(ref.read(intelligenceProvider).trackMetadata.values);
    final all = byId.values.toList();

    if (all.isEmpty) {
      AnimatedToast.message('Play or like a few songs first, then pick one here.');
      return;
    }

    final chosen = await showAdaptiveSheet<Song>(
      context: context,
      useRootNavigator: true,
      backgroundColor: _tones.surfaceHigh,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => _SongPickerSheet(songs: all, scheme: _s),
    );

    if (chosen == null) return;
    await AlarmService.save(pickSong: chosen);
    if (mounted) setState(() {});
    // Cache the cover right away so it stays crisp offline even before audio finishes.
    unawaited(AlarmService.cacheCoverForSong(chosen).then((cover) {
      if (mounted && cover.isNotEmpty) {
        setState(() {
          _preparedTrackId = chosen.id;
          _preparedCoverPath = cover;
        });
      }
    }));
    _refreshPreparedTrack();
  }

  Widget _flowSwitch({
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return Switch(
      value: value,
      onChanged: onChanged,
      activeThumbColor: _s.onPrimary,
      activeTrackColor: _s.primary,
      inactiveThumbColor: _s.outline,
      inactiveTrackColor: _s.surfaceContainerHighest,
      trackOutlineColor: WidgetStateProperty.resolveWith(
        (st) => st.contains(WidgetState.selected) ? Colors.transparent : _s.outline,
      ),
    );
  }

  Widget _chipPill({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: () {
        HapticService.selection();
        onTap();
      },
      child: AnimatedContainer(
        duration: AuvyTokens.quick,
        curve: AuvyTokens.ease,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? _s.secondaryContainer : _s.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? _s.onSecondaryContainer : _s.onSurfaceVariant,
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }

  Widget _chipRowStr({
    required IconData icon,
    required String label,
    String? subtitle,
    required List<(String, String)> options,
    required String current,
    required Future<void> Function(String) onPick,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SettingsIconChip(icon: icon, tint: _s.primary),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label, style: settingsTitleStyle(context)),
                    if (subtitle != null) ...[
                      const SizedBox(height: 2),
                      Text(subtitle, style: settingsSubtitleStyle(context)),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final o in options)
                _chipPill(
                  label: o.$2,
                  selected: current == o.$1,
                  onTap: () => onPick(o.$1),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _chipRowInt({
    required IconData icon,
    required String label,
    String? subtitle,
    required List<(int, String)> options,
    required int current,
    required Future<void> Function(int) onPick,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SettingsIconChip(icon: icon, tint: _s.primary),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label, style: settingsTitleStyle(context)),
                    if (subtitle != null) ...[
                      const SizedBox(height: 2),
                      Text(subtitle, style: settingsSubtitleStyle(context)),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final o in options)
                _chipPill(
                  label: o.$2,
                  selected: current == o.$1,
                  onTap: () => onPick(o.$1),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _heroTimeCard(BuildContext context, {required bool ios}) {
    const dayNames = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];
    final enabled = AlarmService.enabled;
    final countdown = enabled
        ? AlarmService.nextRingCountdown(DateTime.now())
        : 'Start your morning with music instead of a ringtone';

    return SettingsCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 16, 18),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: InkWell(
                    onTap: _pickTime,
                    borderRadius: BorderRadius.circular(14),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.baseline,
                            textBaseline: TextBaseline.alphabetic,
                            children: [
                              Text(
                                AlarmService.timeLabel,
                                style: TextStyle(
                                  color: enabled
                                      ? _s.onSurface
                                      : _s.onSurfaceVariant.withOpacity(0.55),
                                  fontSize: 54,
                                  fontWeight: FontWeight.w200,
                                  letterSpacing: -2.0,
                                  height: 1.0,
                                  fontFeatures: const [FontFeature.tabularFigures()],
                                ),
                              ),
                              const SizedBox(width: 8),
                              Icon(
                                Icons.edit_rounded,
                                size: 16,
                                color: _s.onSurfaceVariant.withOpacity(0.55),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Text(
                            countdown,
                            style: TextStyle(
                              color: enabled ? _s.primary : _s.onSurfaceVariant,
                              fontSize: 13,
                              fontWeight: enabled ? FontWeight.w600 : FontWeight.w400,
                              height: 1.3,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                _flowSwitch(
                  value: enabled,
                  onChanged: (v) async {
                    HapticService.selection();
                    // Asked as the alarm is turned on; the alarm is still set
                    // either way, and the readiness list keeps the row.
                    if (v) await _askNotify();
                    await AlarmService.save(isEnabled: v);
                    if (mounted) setState(() {});
                    if (v) {
                      _checkReadiness();
                      _refreshPreparedTrack();
                    }
                  },
                ),
              ],
            ),
          ),
          if (enabled) ...[
            const SettingsDivider(),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 18, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        'Repeat',
                        style: settingsTitleStyle(context),
                      ),
                      const Spacer(),
                      Text(
                        AlarmService.daysLabel,
                        style: TextStyle(
                          color: _s.primary,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      for (int d = 1; d <= 7; d++)
                        GestureDetector(
                          onTap: () async {
                            HapticService.selection();
                            final next = Set<int>.of(AlarmService.days);
                            if (!next.remove(d)) next.add(d);
                            await AlarmService.save(onDays: next);
                            if (mounted) setState(() {});
                          },
                          child: AnimatedContainer(
                            duration: AuvyTokens.quick,
                            curve: AuvyTokens.ease,
                            width: 38,
                            height: 38,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: AlarmService.days.contains(d)
                                  ? _s.primary
                                  : _s.surfaceContainerHighest,
                              shape: BoxShape.circle,
                            ),
                            child: Text(
                              dayNames[d - 1],
                              style: TextStyle(
                                color: AlarmService.days.contains(d)
                                    ? _s.onPrimary
                                    : _s.onSurfaceVariant,
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  // Offline readiness status pill so you know before bed that
                  // your song is cached on disk and needs zero internet at 07:00.
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: _preparedOffline
                          ? _s.secondaryContainer.withOpacity(0.55)
                          : _s.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          _preparedOffline
                              ? Icons.offline_pin_rounded
                              : Icons.downloading_rounded,
                          size: 16,
                          color: _preparedOffline
                              ? _s.onSecondaryContainer
                              : _s.onSurfaceVariant,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _preparedOffline
                                ? (_preparedTitle != null
                                    ? 'Ready offline · $_preparedTitle'
                                    : 'Song cached for offline wake-up')
                                : 'Caching your wake-up song for offline play…',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: _preparedOffline
                                  ? _s.onSecondaryContainer
                                  : _s.onSurfaceVariant,
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (_snoozeAt != null && !ios) ...[
              const SettingsDivider(),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 14, 12),
                child: Row(
                  children: [
                    Icon(Icons.snooze_rounded, size: 20, color: _s.primary),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'Snoozed · rings again at ${_clock(_snoozeAt!)}'
                        '${_inMinutes(_snoozeAt!)}',
                        style: TextStyle(
                          color: _s.onSurface,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    GestureDetector(
                      onTap: () async {
                        HapticService.selection();
                        await AlarmService.cancelSnooze();
                        await _checkSnooze();
                        if (mounted) {
                          AnimatedToast.message('Snooze cancelled');
                        }
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                        decoration: BoxDecoration(
                          color: _s.secondaryContainer,
                          borderRadius: BorderRadius.circular(18),
                        ),
                        child: Text(
                          'Cancel',
                          style: TextStyle(
                            color: _s.onSecondaryContainer,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _readinessRow({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onFix,
  }) {
    return InkWell(
      onTap: () {
        HapticService.selection();
        onFix();
      },
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 14, 14, 14),
        child: Row(
          children: [
            SettingsIconChip(icon: icon, tint: _s.primary),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: settingsTitleStyle(context)),
                  const SizedBox(height: 2),
                  Text(subtitle, style: settingsSubtitleStyle(context)),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
              decoration: BoxDecoration(
                color: _s.primaryContainer,
                borderRadius: BorderRadius.circular(18),
              ),
              child: Text(
                'Allow',
                style: TextStyle(
                  color: _s.onPrimaryContainer,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _selectionPreviewCard({
    required String imagePath,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 14),
      child: GestureDetector(
        onTap: () {
          HapticService.selection();
          onTap();
        },
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: _s.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            children: [
              AuvyImage(
                path: imagePath,
                width: 44,
                height: 44,
                borderRadius: ListeningPolicy.roundArtwork(10),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: _s.onSurface,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: _s.onSurfaceVariant,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: _s.secondaryContainer,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Text(
                  'Change',
                  style: TextStyle(
                    color: _s.onSecondaryContainer,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = ref.watch(themeProvider);
    _tones = AccentTones.of(theme);
    _s = _tones.scheme;

    const sources = [
      ('liked', 'Liked'),
      ('top', 'Top'),
      ('recent', 'Recent'),
      ('song', 'Song'),
      ('collection', 'Album / Playlist'),
    ];

    if (!_supported) {
      return SettingsCard(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Text(
            Platform.isIOS
                ? 'The wake-up alarm needs iOS 26 or newer. Earlier versions of iOS '
                    "don't let an app ring an alarm."
                : 'The wake-up alarm is available on phones (Android and iOS 26+).',
            style: settingsSubtitleStyle(context).copyWith(height: 1.45),
          ),
        ),
      );
    }

    final ios = Platform.isIOS;
    final needsFullScreen = _canFullScreen == false;
    final needsExact = _canExact == false;
    final needsBattery = !ios && _batteryUnrestricted == false;
    final needsNotify = !ios && _canNotify == false;
    final showReadiness = AlarmService.enabled &&
        (needsNotify || needsFullScreen || needsExact || needsBattery);

    final lib = ref.watch(libraryProvider);
    final collName = AlarmService.pickedCollection;
    final collTracks = collName == null
        ? const <Song>[]
        : (lib.playlistSongs[collName] ?? const <Song>[]);

    final readinessRows = <Widget>[
      if (needsNotify)
        _readinessRow(
          icon: Icons.notifications_active_outlined,
          title: 'Allow notifications',
          subtitle: 'The alarm shows through a notification; without it the screen stays dark',
          onFix: _askNotify,
        ),
      if (needsFullScreen)
        _readinessRow(
          icon: Icons.lock_open_rounded,
          title: 'Show over lock screen',
          subtitle: 'Required so Auvy wakes your sleeping phone like the system clock',
          onFix: () async {
            await AlarmService.requestFullScreen();
            _checkFullScreen();
          },
        ),
      if (needsExact)
        _readinessRow(
          icon: Icons.alarm_on_rounded,
          title: ios ? 'Allow alarm permission' : 'Exact alarm timing',
          subtitle: ios
              ? "Auvy isn't allowed to ring alarms yet, so this one is not set"
              : 'Prevents Android from batching or delaying your alarm',
          onFix: () async {
            await AlarmService.requestExactPermission();
            if (ios && await AlarmService.canScheduleExact()) {
              await AlarmService.save();
            }
            _checkExact();
          },
        ),
      if (needsBattery)
        _readinessRow(
          icon: Icons.battery_saver_rounded,
          title: 'Unrestricted battery',
          subtitle: 'Keeps Samsung / Android from sleeping Auvy overnight',
          onFix: () async {
            await AlarmService.requestBatteryUnrestricted();
            _checkBattery();
          },
        ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heroTimeCard(context, ios: ios),
        if (showReadiness) ...[
          const SettingsGroupLabel('Device readiness'),
          SettingsCard(
            child: Column(
              children: [
                for (int i = 0; i < readinessRows.length; i++) ...[
                  if (i > 0) const SettingsDivider(),
                  readinessRows[i],
                ],
              ],
            ),
          ),
        ],
        if (AlarmService.enabled) ...[
          const SettingsGroupLabel('Wake-up sound'),
          SettingsCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _chipRowStr(
                  icon: Icons.queue_music_rounded,
                  label: 'Play from',
                  options: sources,
                  current: AlarmService.source,
                  onPick: (value) async {
                    if (value == 'song') {
                      await _pickSong();
                      return;
                    }
                    if (value == 'collection') {
                      await _pickCollection();
                      return;
                    }
                    await AlarmService.save(playSource: value);
                    if (mounted) setState(() {});
                    _refreshPreparedTrack();
                  },
                ),
                if (AlarmService.source == 'song' &&
                    AlarmService.pickedSong != null)
                  _selectionPreviewCard(
                    imagePath: _displayCoverFor(AlarmService.pickedSong!),
                    title: AlarmService.pickedSong!.title,
                    subtitle: AlarmService.pickedSong!.artist,
                    onTap: _pickSong,
                  ),
                if (AlarmService.source == 'collection' &&
                    collName != null &&
                    collName.isNotEmpty)
                  _selectionPreviewCard(
                    imagePath: collTracks.isEmpty ? '' : _displayCoverFor(collTracks.first),
                    title: collName,
                    subtitle:
                        '${collTracks.length} ${collTracks.length == 1 ? 'song' : 'songs'}',
                    onTap: _pickCollection,
                  ),
                const SettingsDivider(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 14, 18, 2),
                  child: Row(
                    children: [
                      SettingsIconChip(icon: Icons.campaign_rounded, tint: _s.primary),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Text('Alarm volume', style: settingsTitleStyle(context)),
                      ),
                      Text(
                        '${(AlarmService.volume * 100).round()}%',
                        style: TextStyle(
                          color: _s.primary,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(54, 0, 14, 10),
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      activeTrackColor: _s.primary,
                      inactiveTrackColor: _s.surfaceContainerHighest,
                      thumbColor: _s.primary,
                      overlayColor: _s.primary.withOpacity(0.16),
                      trackHeight: 4,
                    ),
                    child: Slider(
                      value: AlarmService.volume.clamp(0.05, 1.0),
                      min: 0.05,
                      max: 1.0,
                      label: '${(AlarmService.volume * 100).round()}%',
                      onChanged: (v) => setState(() => AlarmService.volume = v),
                      onChangeEnd: (v) async {
                        await AlarmService.save(atVolume: v);
                        if (mounted) setState(() {});
                      },
                    ),
                  ),
                ),
                const SettingsDivider(),
                SettingsToggleRow(
                  icon: Icons.volume_up_rounded,
                  tint: _s.primary,
                  title: 'Gentle fade-in',
                  subtitle: AlarmService.fadeIn
                      ? 'Ramp volume up over ${AlarmService.fadeSeconds}s'
                      : 'Start at your chosen volume straight away',
                  value: AlarmService.fadeIn,
                  onChanged: (v) async {
                    await AlarmService.save(withFadeIn: v);
                    if (mounted) setState(() {});
                  },
                ),
                if (AlarmService.fadeIn) ...[
                  const SettingsDivider(),
                  _chipRowInt(
                    icon: Icons.timelapse_rounded,
                    label: 'Ramp over',
                    options: const [
                      (2, '2s'),
                      (5, '5s'),
                      (10, '10s'),
                      (15, '15s'),
                      (30, '30s'),
                    ],
                    current: AlarmService.fadeSeconds,
                    onPick: (v) async {
                      await AlarmService.save(atFadeSeconds: v);
                      if (mounted) setState(() {});
                    },
                  ),
                ],
              ],
            ),
          ),
          if (!ios) ...[
            const SettingsGroupLabel('Ringing & snooze'),
            SettingsCard(
              child: Column(
                children: [
                  _chipRowInt(
                    icon: Icons.snooze_rounded,
                    label: 'Snooze duration',
                    subtitle: 'Volume or power button also snoozes',
                    options: const [
                      (5, '5m'),
                      (10, '10m'),
                      (15, '15m'),
                      (20, '20m'),
                    ],
                    current: AlarmService.snoozeMinutes,
                    onPick: (v) async {
                      await AlarmService.save(atSnoozeMinutes: v);
                      if (mounted) setState(() {});
                    },
                  ),
                  const SettingsDivider(),
                  _chipRowStr(
                    icon: Icons.wallpaper_rounded,
                    label: 'Alarm screen',
                    options: const [
                      ('accent', 'Accent'),
                      ('art', 'Cover art'),
                      ('plain', 'Plain'),
                    ],
                    current: AlarmService.background,
                    onPick: (v) async {
                      await AlarmService.save(atBackground: v);
                      if (mounted) setState(() {});
                    },
                  ),
                  const SettingsDivider(),
                  SettingsToggleRow(
                    icon: Icons.blur_on_rounded,
                    tint: _s.primary,
                    title: 'Pulse while playing',
                    subtitle: 'The artwork breathes gently with the music',
                    value: AlarmService.pulse,
                    onChanged: (v) async {
                      await AlarmService.save(withPulse: v);
                      if (mounted) setState(() {});
                    },
                  ),
                  const SettingsDivider(),
                  SettingsNavRow(
                    icon: Icons.visibility_rounded,
                    tint: _s.primary,
                    title: 'Preview alarm screen',
                    subtitle: 'See how your wake-up screen looks',
                    onTap: () => _openPreview(theme),
                  ),
                ],
              ),
            ),
          ] else ...[
            const SettingsGroupLabel('iOS AlarmKit'),
            SettingsCard(
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SettingsIconChip(icon: Icons.phone_iphone_rounded, tint: _s.primary),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Text(
                        'iOS rings the alarm natively over the lock screen and '
                        'through Silent Mode using the first 30 seconds of your song.',
                        style: settingsSubtitleStyle(context).copyWith(height: 1.45),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ],
    );
  }
}
