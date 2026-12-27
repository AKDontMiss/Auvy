import 'package:auvy/services/listening_policy.dart';
import 'package:auvy/presentation/widgets/search_back_scope.dart';
import 'package:auvy/presentation/desktop/desktop_wide.dart';
import 'package:flutter/material.dart';
import 'package:auvy/presentation/widgets/flow_motion.dart';
import 'package:auvy/presentation/widgets/now_playing_row.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/presentation/widgets/auvy_image.dart';
import 'package:auvy/presentation/widgets/dynamic_background.dart';
import 'package:auvy/providers/intelligence_provider.dart';
import 'package:auvy/providers/player_provider.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/services/haptic_service.dart';
import 'package:auvy/services/device_info_service.dart';
import 'package:auvy/services/play_devices.dart';
import 'package:auvy/presentation/widgets/content_menus.dart';
import 'package:auvy/presentation/widgets/add_to_playlist_sheet.dart';
import 'package:auvy/presentation/widgets/flow_row_surface.dart';
import 'package:auvy/presentation/widgets/swipe_action_tile.dart';
import 'package:auvy/presentation/widgets/animated_toast.dart';
import 'package:auvy/presentation/widgets/undo_toast.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:auvy/presentation/theme/auvy_tokens.dart';
import 'package:auvy/presentation/widgets/auvy_pill.dart';
import 'package:auvy/presentation/widgets/auvy_search_field.dart';
import 'package:auvy/presentation/widgets/settings_kit.dart';
import 'package:auvy/logic/media_kind.dart';
import 'package:auvy/logic/track_identity.dart';
import 'package:auvy/presentation/desktop/desktop_shell.dart';

// LISTENING HISTORY — makeover in the Stats-page design language.
// Overview cards (today / this week / total plays) → day-grouped timeline
// (Today, Yesterday, dated sections) with play-count badges and quick actions.

class _HistoryEntry {
  final Song song;
  final DateTime? playedAt;
  final int playCount;
  final String? deviceName;
  _HistoryEntry(this.song, this.playedAt, this.playCount, {this.deviceName});
}

typedef _Derived = ({
  List<_HistoryEntry> entries,
  List<_DayGroup> groups,
  List<int> years,
  Set<MediaKind> kinds,
  int today,
  int week,
  int total,
});

class _DayGroup {
  final String label;
  final List<_HistoryEntry> entries = [];
  _DayGroup(this.label);
}

class HistoryPage extends ConsumerStatefulWidget with DesktopWidePage {
  const HistoryPage({super.key});

  @override
  ConsumerState<HistoryPage> createState() => _HistoryPageState();

  static String _dayLabel(DateTime d, DateTime now, {bool full = false}) {
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(d.year, d.month, d.day);
    final diff = today.difference(day).inDays;
    if (diff == 0) return 'Today';
    if (diff == 1) return 'Yesterday';
    const week = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    if (diff < 7) return week[d.weekday - 1];
    if (full) {
      const longMonths = ['January', 'February', 'March', 'April', 'May', 'June', 'July',
          'August', 'September', 'October', 'November', 'December'];
      return '${longMonths[d.month - 1]} ${d.day}, ${d.year}';
    }
    final year = d.year != now.year ? ' ${d.year}' : '';
    return '${months[d.month - 1]} ${d.day}$year';
  }

  static String _timeLabel(DateTime d) {
    final h = d.hour == 0 ? 12 : (d.hour > 12 ? d.hour - 12 : d.hour);
    final m = d.minute.toString().padLeft(2, '0');
    return '$h:$m ${d.hour < 12 ? 'AM' : 'PM'}';
  }

}

class _HistoryPageState extends ConsumerState<HistoryPage> {
  /// What the listener is looking for. Kept in state rather than a provider —
  /// nothing outside this page needs it, and a provider would rebuild readers
  /// on every keystroke.
  String _query = '';
  final TextEditingController _searchController = TextEditingController();

  /// Flow's filter row: what kind of thing was played (null: everything),
  /// the order, and the year (null: every year).
  MediaKind? _kind;
  bool _oldestFirst = false;

  /// How many day sections are built. Every section is a pinned header and a
  /// list, and the scroll view lays out each one to know its length, so a long
  /// history is built in pages of [_groupPage] days as the list nears its end.
  int _shownGroups = _groupPage;
  static const int _groupPage = 20;

  /// One page at a time: a fling sends many notifications near the end, and
  /// each one queuing a page built several pages in one frame.
  bool _groupsQueued = false;

  bool _onHistoryScroll(ScrollNotification n, int total) {
    if (n.metrics.axis == Axis.vertical &&
        n.metrics.extentAfter < 1500 &&
        _shownGroups < total &&
        !_groupsQueued) {
      _groupsQueued = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _groupsQueued = false;
        if (mounted) setState(() => _shownGroups += _groupPage);
      });
    }
    return false;
  }
  int? _year;

  /// How many rows are built so far. The page opens on its header alone and
  /// adds [_revealStep] rows a frame until the window is full, then larger
  /// steps until every loaded day is in: a wide window shows dozens of rows,
  /// and each day section lays out its header and first row even off screen,
  /// so building them all in one frame stalls the opening motion.
  int _rowsAllowed = 0;
  static const int _revealStep = 12;
  static const int _revealLater = 24;
  bool _revealQueued = false;

  /// One more step next frame while fewer than [total] rows are built.
  void _revealMore(int total) {
    if (_rowsAllowed >= total || _revealQueued) return;
    _revealQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _revealQueued = false;
      if (!mounted) return;
      setState(() => _rowsAllowed +=
          _rowsAllowed < _revealStep * 8 ? _revealStep : _revealLater);
    });
  }

  /// The rows and groups worked out from every play, and what they were
  /// worked out from: rebuilt only when one of those changes, not on each
  /// build (a page of days scrolled in, a device name arriving).
  List<Object?>? _derivedFrom;
  _Derived? _derived;

  static bool _sameInputs(List<Object?>? a, List<Object?> b) {
    if (a == null || a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!identical(a[i], b[i]) && a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  void initState() {
    super.initState();
    // Which device each play was on arrives with the shards; redraw when it does.
    PlayDevices.instance.version.addListener(_onDevicesChanged);
    PlayDevices.instance.ensureLoaded();
  }

  void _onDevicesChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    PlayDevices.instance.version.removeListener(_onDevicesChanged);
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = ref.watch(themeProvider);
    final intel = ref.watch(intelligenceProvider);
    final rawHistory = ref.watch(playerProvider.select((ps) => ps.history));
    final historyPlayedAt = ref.watch(playerProvider.select((ps) => ps.historyPlayedAt));
    final historyPlayedDevice = ref.watch(playerProvider.select((ps) => ps.historyPlayedDevice));
    final ledger = ref.watch(playLedgerProvider);
    final currentDevice = DeviceInfoService.currentDeviceName;

    final now = DateTime.now();
    final q = _query.trim().toLowerCase();

    final inputs = <Object?>[
      intel,
      rawHistory,
      historyPlayedAt,
      historyPlayedDevice,
      ledger,
      PlayDevices.instance.version.value,
      currentDevice,
      q,
      _kind,
      _year,
      _oldestFirst,
      DateTime(now.year, now.month, now.day),
    ];
    final known = _derived;
    if (known != null && _sameInputs(_derivedFrom, inputs)) {
      return _flowPage(context, theme, known.entries, known.groups, known.years, known.kinds,
          playsToday: known.today, playsWeek: known.week, playsTotal: known.total);
    }

    // Built from the play ledger (`lastPlayTimestamps` and the per-play stamps), not
    // just the player's in-memory session list, so it includes imported plays and
    // agrees with the overview cards above. The session list is merged in for tracks
    // played moments ago. No per-track dedupe: repeats are the information.
    // Onboarding and placeholder ids are filtered where the ledger is built.
    final entries = <_HistoryEntry>[];

    // One row per play, not one per track, so the history shows every time something
    // was played (which is what searching for a track is for). Not deduplicated.
    bool matchesQuery(Song s, [String? device]) =>
        q.isEmpty ||
        s.title.toLowerCase().contains(q) ||
        s.artist.toLowerCase().contains(q) ||
        s.albumTitle.toLowerCase().contains(q) ||
        (device != null && device.toLowerCase().contains(q));

    // The device of each PLAY, not of the song's latest play: from the
    // per-play record (see PlayDevices); failing that, the song's history entry
    // names the device of its latest play, so that one play gets it when the
    // times agree. Otherwise nothing: an unknown device is left blank, never
    // guessed.
    final seenSong = <String>{};
    String? deviceOf(PlayEvent play) {
      final known = PlayDevices.instance.deviceFor(
          play.song.id, play.playedAt.millisecondsSinceEpoch, currentDevice);
      final isLatest = seenSong.add(play.song.id); // the ledger is newest first
      if (known != null) return known;
      if (!isLatest) return null;
      final at = historyPlayedAt[play.song.id];
      if (at == null || at <= 0) return null;
      final gap = (play.playedAt.millisecondsSinceEpoch - at).abs();
      return gap <= const Duration(minutes: 15).inMilliseconds
          ? historyPlayedDevice[play.song.id]
          : null;
    }

    for (final play in ledger) {
      final songDevice = deviceOf(play);
      if (!matchesQuery(play.song, songDevice)) continue;
      entries.add(_HistoryEntry(
        play.song,
        play.playedAt,
        intel.playCounts[play.song.id] ?? 0,
        deviceName: songDevice,
      ));
    }

    // This session's plays not yet written to the ledger (a track only gets a stamp
    // once it crosses the listen threshold). Added only when the ledger has no stamp
    // for it, so a playing track doesn't appear twice.
    final sessionSeen = <String>{};
    for (final s in rawHistory) {
      if (!sessionSeen.add(s.id)) continue;
      if (intel.playHistory[s.id]?.isNotEmpty ?? false) continue;
      final songDevice = historyPlayedDevice[s.id] ?? currentDevice;
      if (!matchesQuery(s, songDevice)) continue;

      final rawTs = historyPlayedAt[s.id] ??
          (intel.lastPlayTimestamps[s.id] != null
              ? (intel.lastPlayTimestamps[s.id]! < 10000000000
                  ? intel.lastPlayTimestamps[s.id]! * 1000
                  : intel.lastPlayTimestamps[s.id]!)
              : 0);

      entries.add(_HistoryEntry(
        s,
        rawTs > 0 ? DateTime.fromMillisecondsSinceEpoch(rawTs) : null,
        intel.playCounts[s.id] ?? 0,
        deviceName: songDevice,
      ));
    }

    // The calendar day of a play. A local date costs a time-zone lookup, slow
    // on some systems, so the last day found is kept with its bounds: plays
    // come newest first, and most share the day of the play before them.
    DateTime? lastDay;
    var dayFrom = 0, dayTo = 0;
    DateTime dayOf(DateTime at) {
      final ms = at.millisecondsSinceEpoch;
      if (lastDay != null && ms >= dayFrom && ms < dayTo) return lastDay!;
      final day = DateTime(at.year, at.month, at.day);
      lastDay = day;
      dayFrom = day.millisecondsSinceEpoch;
      dayTo = DateTime(day.year, day.month, day.day + 1).millisecondsSinceEpoch;
      return day;
    }

    // The years and kinds there are plays of, for the filter chips; worked out
    // before the chips narrow the list, so a chip never hides its own options.
    final years = <int>{
      for (final e in entries)
        if (e.playedAt != null) dayOf(e.playedAt!).year
    }.toList()
      ..sort((a, b) => b.compareTo(a));
    final kinds = <MediaKind>{for (final e in entries) e.song.mediaKind};
    if (_kind != null || _year != null) {
      entries.retainWhere((e) =>
          (_kind == null || e.song.mediaKind == _kind) &&
          (_year == null || (e.playedAt != null && dayOf(e.playedAt!).year == _year)));
    }

    // Overview numbers from the exact play ledger.
    int playsToday = 0, playsWeek = 0, playsTotal = 0;
    final todayStart = DateTime(now.year, now.month, now.day);
    final weekStart = DateTime(now.year, now.month, now.day - 6);
    // Compared as milliseconds: no date is made for each play.
    final todayMs = todayStart.millisecondsSinceEpoch;
    final weekMs = weekStart.millisecondsSinceEpoch;
    intel.playHistory.forEach((id, stamps) {
      if (id.startsWith('onb_') || id.startsWith('dummy')) return;
      if (!intel.trackMetadata.containsKey(id)) return;
      for (final raw in stamps) {
        int ts = raw;
        if (ts <= 0) continue;
        if (ts < 10000000000) ts *= 1000;
        playsTotal++;
        if (ts >= todayMs) playsToday++;
        if (ts >= weekMs) playsWeek++;
      }
    });

    // Group into day sections: bucket by calendar day, newest day first and newest
    // entry first within each day, with all entries lacking a timestamp in a single
    // "Earlier" group at the bottom (shown only if non-empty).
    final byDay = <DateTime, List<_HistoryEntry>>{};
    final undated = <_HistoryEntry>[];
    for (final e in entries) {
      final at = e.playedAt;
      if (at == null) {
        undated.add(e);
        continue;
      }
      final day = dayOf(at);
      byDay.putIfAbsent(day, () => []).add(e);
    }

    final orderedDays = byDay.keys.toList()
      ..sort((a, b) => _oldestFirst ? a.compareTo(b) : b.compareTo(a));
    final groups = <_DayGroup>[];
    for (final day in orderedDays) {
      final g = _DayGroup(
          HistoryPage._dayLabel(day, now, full: true));
      final sorted = byDay[day]!
        ..sort((a, b) => _oldestFirst
            ? a.playedAt!.compareTo(b.playedAt!)
            : b.playedAt!.compareTo(a.playedAt!));

      // One listen recorded twice is shown once: the same recording (by id,
      // or by title and artist when it was saved under another id, a video
      // and its audio, say) twice within less than the song's own length.
      // Two real plays of a song are at least its length apart.
      final deduped = <_HistoryEntry>[];
      for (final e in sorted) {
        if (deduped.isNotEmpty) {
          final prev = deduped.last;
          final lenMs = durationMsFromDisplayString(e.song.duration);
          final window = Duration(milliseconds: lenMs > 0 ? (lenMs * 0.9).round() : 90000);
          if (prev.playedAt != null &&
              e.playedAt != null &&
              prev.playedAt!.difference(e.playedAt!).abs() <
                  (window < const Duration(seconds: 90) ? const Duration(seconds: 90) : window) &&
              isSameTrack(
                playingId: prev.song.id,
                playingTitle: prev.song.title,
                playingArtist: prev.song.artist,
                rowId: e.song.id,
                rowTitle: e.song.title,
                rowArtist: e.song.artist,
                requireArtist: true,
              )) {
            continue;
          }
        }
        deduped.add(e);
      }
      g.entries.addAll(deduped);
      groups.add(g);
    }
    if (undated.isNotEmpty) {
      final seenUndated = <String>{};
      final dedupedUndated = <_HistoryEntry>[];
      for (final e in undated) {
        if (seenUndated.add(e.song.id)) {
          dedupedUndated.add(e);
        }
      }
      groups.add(_DayGroup('Earlier')..entries.addAll(dedupedUndated));
    }

    _derivedFrom = inputs;
    _derived = (
      entries: entries,
      groups: groups,
      years: years,
      kinds: kinds,
      today: playsToday,
      week: playsWeek,
      total: playsTotal,
    );
    return _flowPage(context, theme, entries, groups, years, kinds,
        playsToday: playsToday, playsWeek: playsWeek, playsTotal: playsTotal);
  }

  // ── Flow's history ─────────────────────────────────────────────
  //
  // The top bar with an overflow menu (Clear all), the search field, a row of
  // filter chips (what was played, newest or oldest first, the year), then the
  // plays under sticky day headers: Today, Yesterday, the weekday for the rest
  // of the week, then the full date. Auvy's own extras keep their place: the
  // play counts sit in a card above the list, and each row says when and on
  // which device it was played.

  static String _kindLabel(MediaKind? k) => switch (k) {
        null => 'All',
        MediaKind.music => 'Songs',
        MediaKind.podcast => 'Podcasts',
        MediaKind.audiobook => 'Audiobooks',
        MediaKind.liveStream => 'Radio',
      };

  Widget _flowPage(
    BuildContext context,
    Color theme,
    List<_HistoryEntry> entries,
    List<_DayGroup> groups,
    List<int> years,
    Set<MediaKind> kinds, {
    required int playsToday,
    required int playsWeek,
    required int playsTotal,
  }) {
    final tones = AccentTones.of(theme);
    // The order the rows are shown in, which is the order a tapped row's
    // queue continues in.
    final shown = [for (final g in groups) ...g.entries];
    final filtered = _query.trim().isNotEmpty || _kind != null || _year != null;
    final wide = DesktopShell.computer(context);
    // The day sections shown, each with how many of its rows are built yet
    // (see _rowsAllowed); a section with none yet is left out.
    final shownDays = <(_DayGroup, int)>[];
    var left = _rowsAllowed;
    var loaded = 0;
    for (final g in groups.take(_shownGroups)) {
      loaded += g.entries.length;
      if (left <= 0) continue;
      final n = g.entries.length < left ? g.entries.length : left;
      shownDays.add((g, n));
      left -= n;
    }
    _revealMore(loaded);

    void deleteEntry(_HistoryEntry entry) {
      final song = entry.song;
      // Capture notifiers synchronously so UndoToast (which lives in the root
      // Overlay for 4s) never touches a disposed `ref` if the user navigates back.
      final intelNotifier = ref.read(intelligenceProvider.notifier);
      final playerNotifier = ref.read(playerProvider.notifier);
      final removedRaw =
          intelNotifier.removePlayEvent(song.id, playedAt: entry.playedAt);
      final wasInSession =
          ref.read(playerProvider).history.any((s) => s.id == song.id);
      // If removing this play event left zero ledger events for this song, also
      // remove it from session history so the session-fallback loop doesn't
      // immediately resurrect it on the next build.
      final noLedgerLeft =
          ref.read(intelligenceProvider).playHistory[song.id]?.isEmpty ?? true;
      final removedFromSession =
          wasInSession && (removedRaw == null || noLedgerLeft);
      if (removedFromSession) {
        playerNotifier.removeFromSessionHistory(song.id);
      }
      if (!mounted) return;
      UndoToast.show(
        context,
        text: 'Removed "${song.title}" from history',
        onUndo: () {
          if (removedRaw != null) {
            intelNotifier.restorePlayEvent(song, removedRaw);
          }
          if (removedFromSession) {
            playerNotifier.restoreSessionHistory(
              song,
              playedAtMs: entry.playedAt?.millisecondsSinceEpoch,
              device: entry.deviceName,
            );
          }
        },
      );
    }

    Widget row(_HistoryEntry entry, BorderRadius radius) => _FlowHistoryRow(
          entry: entry,
          tones: tones,
          themeColor: theme,
          radius: radius,
          onTap: () {
            HapticService.light();
            final song = entry.song;
            if (song.mediaKind == MediaKind.liveStream) {
              final seen = <String>{};
              final dial = <Song>[
                for (final e in shown)
                  if (e.song.mediaKind == MediaKind.liveStream && seen.add(e.song.id))
                    e.song,
              ];
              ref.read(playerProvider.notifier).playStation(song, dial);
              return;
            }
            if (song.isSpokenWord) {
              ref.read(playerProvider.notifier).playSong(
                    song,
                    newQueue: [song],
                    isManual: true,
                    source: 'History',
                  );
              return;
            }
            final at = shown.indexOf(entry);
            final seenIds = <String>{};
            final queue = <Song>[];
            for (final e in shown.sublist(at < 0 ? 0 : at)) {
              if (e.song.mediaKind != MediaKind.music) continue;
              if (seenIds.add(e.song.id)) {
                queue.add(e.song);
                if (queue.length >= 100) break;
              }
            }
            ref.read(playerProvider.notifier).playSong(
                  song,
                  newQueue: queue.isEmpty ? [song] : queue,
                  isManual: true,
                  source: 'History',
                );
          },
          onAddToPlaylist: () => showAddToPlaylistSheet(context, ref, entry.song, theme),
          onQueue: () {
            HapticService.medium();
            final added = ref.read(playerProvider.notifier).toggleQueue(entry.song);
            AnimatedToast.message(added ? 'Added to queue' : 'Removed from queue');
          },
          onDelete: () => deleteEntry(entry),
          onMenu: () => ContentMenus.showSongMenu(context, entry.song, ref),
        );

    return DynamicBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        resizeToAvoidBottomInset: false,
        body: SafeArea(
          bottom: false,
          child: Column(
            children: [
              const AuvyPageHeader(title: 'History'),
              // Flow's search field: 16 at the sides, 8 above and below.
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                // Back with text typed clears it first.
                child: SearchBackScope(
                  active: _query.isNotEmpty,
                  onClear: () {
                    _searchController.clear();
                    setState(() => _query = '');
                  },
                  child: AuvySearchField(
                  controller: _searchController,
                  hint: 'Search history',
                  onChanged: (v) => setState(() => _query = v),
                  onSubmitted: (_) => FocusScope.of(context).unfocus(),
                  trailing: _query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'Clear search',
                          icon: const Icon(Icons.close_rounded, color: Colors.white70, size: 20),
                          onPressed: () {
                            _searchController.clear();
                            setState(() => _query = '');
                          },
                        ),
                ),
                ),
              ),
              _filterRow(theme, years, kinds),
              Expanded(
                child: entries.isEmpty
                    ? _flowEmpty(tones, filtered)
                    : NotificationListener<ScrollNotification>(
                        onNotification: (n) => _onHistoryScroll(n, groups.length),
                        child: Scrollbar(
                        interactive: true,
                        child: CustomScrollView(
                          physics: const BouncingScrollPhysics(),
                          slivers: [
                            // How often: what the list itself can't say at a
                            // glance. A search adds how many plays it found.
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                                child: _countsCard(tones, playsToday, playsWeek, playsTotal,
                                    found: filtered ? entries.length : null),
                              ),
                            ),
                            for (final (group, built) in shownDays)
                              SliverMainAxisGroup(slivers: [
                                SliverPersistentHeader(
                                  pinned: true,
                                  delegate: _DayHeader(
                                    group.label,
                                    group.entries.length,
                                    FlowMotion.background(ref),
                                    theme,
                                  ),
                                ),
                                // A phone's single column; on a computer the
                                // day's plays across as many columns as fit.
                                DesktopShell.rowsSliver(
                                  context,
                                  itemCount: built,
                                  itemBuilder: (context, i) => wide
                                      ? Padding(
                                          padding: const EdgeInsets.only(bottom: 4),
                                          child: row(group.entries[i], BorderRadius.circular(14)),
                                        )
                                      : Padding(
                                          padding: const EdgeInsets.fromLTRB(14, 2, 14, 2),
                                          child: row(group.entries[i], BorderRadius.circular(14)),
                                        ),
                                ),
                              ]),
                            const SliverToBoxAdapter(child: SizedBox(height: 180)),
                          ],
                        ),
                      ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Flow's chip row: the kinds, then the order and the year, each a chip
  /// that opens a short menu.
  Widget _filterRow(Color theme, List<int> years, Set<MediaKind> kinds) {
    // Only when more than one kind was played: with music alone, "All" and
    // "Songs" would be the same list, and a lone "Songs" chip reads as if some
    // rows weren't songs. Kept while a kind is picked (a search can narrow the
    // list to one kind, or its last podcast play be deleted), so "All" is
    // always there to undo it.
    final kindOptions = kinds.length < 2 && _kind == null
        ? const <MediaKind?>[]
        : <MediaKind?>[
            null,
            // The picked kind keeps its chip, shown selected, even when the
            // search has no row of it.
            for (final k in MediaKind.values)
              if (kinds.contains(k) || k == _kind) k,
          ];
    return SizedBox(
      height: 52,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        children: [
          for (final k in kindOptions) ...[
            AuvyPill(
              label: _kindLabel(k),
              selected: _kind == k,
              onTap: () => setState(() => _kind = k),
            ),
            const SizedBox(width: 8),
          ],
          Builder(builder: (chip) {
            return AuvyPill(
              label: _oldestFirst ? 'Oldest first' : 'Newest first',
              selected: _oldestFirst,
              dropdown: true,
              onTap: () async {
                final v = await _chipMenu<bool>(
                    chip, theme, const [(false, 'Newest first'), (true, 'Oldest first')], _oldestFirst);
                if (v != null && mounted) setState(() => _oldestFirst = v);
              },
            );
          }),
          const SizedBox(width: 8),
          Builder(builder: (chip) {
            return AuvyPill(
              label: _year?.toString() ?? 'All years',
              selected: _year != null,
              dropdown: true,
              onTap: () async {
                // -1 stands for every year (a dismissed menu returns null).
                final v = await _chipMenu<int>(chip, theme,
                    [(-1, 'All years'), for (final y in years) (y, '$y')], _year ?? -1);
                if (v != null && mounted) setState(() => _year = v < 0 ? null : v);
              },
            );
          }),
        ],
      ),
    );
  }

  /// A chip's menu, opened under the chip.
  Future<T?> _chipMenu<T>(
      BuildContext chip, Color theme, List<(T, String)> options, T current) {
    final tones = AccentTones.of(theme);
    final box = chip.findRenderObject() as RenderBox?;
    final overlay = Overlay.of(chip).context.findRenderObject() as RenderBox?;
    if (box == null || overlay == null || !box.hasSize) return Future<T?>.value(null);
    final at = box.localToGlobal(Offset(0, box.size.height + 4), ancestor: overlay);
    return showMenu<T>(
      context: chip,
      position: RelativeRect.fromLTRB(at.dx, at.dy, overlay.size.width - at.dx, 0),
      color: tones.surfaceHigh,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      items: [
        for (final (value, label) in options)
          PopupMenuItem<T>(
            value: value,
            height: 48,
            child: Text(label,
                style: TextStyle(
                    color: value == current ? tones.primary : Colors.white,
                    fontSize: 15,
                    fontWeight: value == current ? FontWeight.w600 : FontWeight.w400)),
          ),
      ],
    );
  }

  /// The plays today, this week and in all, as one on-theme glass summary strip.
  Widget _countsCard(AccentTones tones, int today, int week, int total, {int? found}) {
    Widget cell(String value, String label, {bool highlight = false}) => Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  value,
                  style: TextStyle(
                    color: highlight ? tones.primary : Colors.white,
                    fontSize: 21,
                    fontWeight: FontWeight.w700,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              const SizedBox(height: 2),
              Text(
                label,
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.58),
                  fontSize: 11.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      decoration: BoxDecoration(
        color: AuvyTokens.raised,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: tones.primary.withValues(alpha: 0.16),
          width: 1,
        ),
      ),
      child: Row(
        children: [
          if (found != null) cell('$found', 'Found', highlight: true),
          cell('$today', 'Today', highlight: found == null && today > 0),
          cell('$week', 'This week'),
          cell('$total', 'All plays'),
        ],
      ),
    );
  }

  /// Flow's empty state: the icon on a large rounded tile, then what is empty
  /// and why.
  Widget _flowEmpty(AccentTones tones, bool filtered) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 96,
              height: 96,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: tones.surfaceHigh,
                borderRadius: BorderRadius.circular(28),
              ),
              child: Icon(filtered ? Icons.search_off_rounded : Icons.history_rounded,
                  size: 44, color: Colors.white.withValues(alpha: 0.7)),
            ),
            const SizedBox(height: 12),
            Text(filtered ? 'No results' : 'No listening history yet',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white.withValues(alpha: 0.7), fontSize: 16)),
            const SizedBox(height: 12),
            Text(
                filtered
                    ? 'Nothing played matches that. Try another word or filter.'
                    : 'Tracks you play will show up here',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white.withValues(alpha: 0.7), fontSize: 14)),
          ],
        ),
      ),
    );
  }


}


/// Sticky day header with clean section count pill on the page background.
class _DayHeader extends SliverPersistentHeaderDelegate {
  _DayHeader(this.label, this.count, this.background, this.accent);
  final String label;
  final int count;
  final Color background;
  final Color accent;

  static const double _height = 44;

  @override
  double get minExtent => _height;
  @override
  double get maxExtent => _height;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    return Container(
      color: background,
      alignment: Alignment.centerLeft,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 15,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.2,
              ),
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              '$count',
              style: TextStyle(
                color: accent,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  bool shouldRebuild(_DayHeader old) =>
      old.label != label ||
      old.count != count ||
      old.background != background ||
      old.accent != accent;
}

/// On-theme history row wrapped in [FlowRowSurface] + [SwipeActionTile]:
/// single swipe right adds to a playlist, single swipe left deletes from
/// history (with Undo), and desktop gets hover quick actions + right-click.
class _FlowHistoryRow extends ConsumerWidget {
  const _FlowHistoryRow({
    required this.entry,
    required this.tones,
    required this.themeColor,
    required this.onTap,
    required this.onAddToPlaylist,
    required this.onQueue,
    required this.onDelete,
    required this.onMenu,
    required this.radius,
  });
  final _HistoryEntry entry;
  final AccentTones tones;
  final Color themeColor;
  final BorderRadius radius;
  final VoidCallback onTap;
  final VoidCallback onAddToPlaylist;
  final VoidCallback onQueue;
  final VoidCallback onDelete;
  final VoidCallback onMenu;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final song = entry.song;
    final playing = ref.watch(playerProvider.select((p) {
      final cur = p.currentSong;
      if (cur == null) return false;
      return isSameTrack(
        playingId: cur.id,
        playingTitle: cur.title,
        playingArtist: cur.artist,
        rowId: song.id,
        rowTitle: song.title,
        rowArtist: song.displayArtist,
        requireArtist: true,
      );
    }));
    final time = entry.playedAt != null ? HistoryPage._timeLabel(entry.playedAt!) : '';
    final name = entry.deviceName?.trim() ?? '';
    final device = name.isEmpty || name == 'Unknown device' ? null : name;
    final fg = playing ? tones.primary : Colors.white;
    final sub = Colors.white.withValues(alpha: playing ? 0.72 : 0.56);
    final details = [
      if (song.displayArtist.isNotEmpty) song.displayArtist,
      if (time.isNotEmpty) time,
      if (device != null) device,
    ].join(' • ');
    final swipeId =
        'hist_${song.id}_${entry.playedAt?.millisecondsSinceEpoch ?? 0}';

    return FlowRowSurface(
      enabled: true,
      radius: 14,
      child: Material(
        color: playing ? nowPlayingRowFill(ref) : AuvyTokens.raised,
        child: SwipeActionTile(
          swipeId: swipeId,
          onTap: onTap,
          onLongPress: onMenu,
          enableTapShrink: true,
          flyImageUrl: song.image,
          leftAction: SwipeAction(
            icon: Icons.playlist_add_rounded,
            label: 'Playlist',
            color: themeColor,
            onTap: (_) => onAddToPlaylist(),
          ),
          extraDesktopActions: [
            SwipeAction(
              icon: Icons.queue_music_rounded,
              label: 'Queue',
              color: const Color(0xFFFFD740),
              flyToMiniPlayer: true,
              flyRemoves: () =>
                  ref.read(playerProvider.notifier).isPendingInQueue(song),
              onTap: (_) => onQueue(),
            ),
          ],
          rightAction: SwipeAction(
            icon: Icons.delete_outline_rounded,
            label: 'Remove',
            color: Colors.redAccent,
            onTap: (_) => onDelete(),
          ),
          child: SizedBox(
            height: 68,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(ListeningPolicy.roundArtwork(10)),
                    child: Stack(children: [
                      AuvyImage(path: song.image, width: 50, height: 50, fit: BoxFit.cover),
                      NowPlayingArtOverlay(
                          rowId: song.id,
                          title: song.title,
                          artist: song.displayArtist,
                          duration: song.duration,
                          size: 50,
                          borderRadius: 0),
                    ]),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          song.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: fg,
                            fontSize: 15,
                            fontWeight: playing ? FontWeight.w700 : FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          details,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: sub, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                  if (entry.playCount > 1) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.07),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '${entry.playCount}×',
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.62),
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ],
                  const SwipeHoverSlot(),
                  IconButton(
                    tooltip: 'More options',
                    icon: Icon(
                      Icons.more_vert_rounded,
                      color: Colors.white.withValues(alpha: 0.65),
                      size: 20,
                    ),
                    onPressed: onMenu,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

