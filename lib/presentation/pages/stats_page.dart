import 'package:auvy/services/listening_policy.dart';
import 'package:flutter/material.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:auvy/presentation/theme/auvy_tokens.dart';
import 'package:auvy/presentation/widgets/spoken_word_nav.dart';
import 'package:auvy/presentation/widgets/now_playing_row.dart';
import 'package:auvy/services/search_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/data/artist_model.dart';
import 'package:auvy/core/app_navigation.dart';
import 'package:auvy/presentation/pages/album_page.dart';
import 'package:auvy/presentation/pages/artist_page.dart';
import 'package:auvy/presentation/pages/wrapped_page.dart';
import 'package:auvy/presentation/main_layout.dart';
import 'package:auvy/presentation/widgets/auvy_image.dart';
import 'package:auvy/presentation/widgets/content_menus.dart';
import 'package:auvy/presentation/widgets/dynamic_background.dart';
import 'package:auvy/providers/intelligence_provider.dart';
import 'package:auvy/providers/player_provider.dart';
import 'package:auvy/providers/artist_image_provider.dart';
import 'package:auvy/providers/search_provider.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/services/haptic_service.dart';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:auvy/core/utils/share_origin.dart';
import 'package:auvy/presentation/widgets/animated_toast.dart';
import 'package:auvy/presentation/widgets/expressive_shapes.dart';

part 'stats_story.dart';

// YOUR STATS — complete makeover.
// One clean scroll: time-range chips → overview cards → taste profile →
// listening clock → weekday activity → top tracks / artists / albums →
// podcasts & radio → fun facts. All computed from the intelligence ledger.

class _RankedItem {
  final String title;
  final String subtitle;
  final String image;
  final int plays;
  final int minutes;
  final Song source;
  _RankedItem({
    required this.title,
    required this.subtitle,
    required this.image,
    required this.plays,
    required this.minutes,
    required this.source,
  });
}

class _StatsData {
  int totalPlays = 0;
  int totalMinutes = 0;
  final List<int> hourly = List<int>.filled(24, 0);
  final List<int> weekday = List<int>.filled(7, 0); // Mon..Sun
  List<_RankedItem> topTracks = [];
  List<_RankedItem> topArtists = [];
  List<_RankedItem> topAlbums = [];
  List<_RankedItem> podcasts = [];
  List<_RankedItem> radio = [];
  int streakDays = 0;

  /// Days in the period with at least one play.
  int activeDays = 0;

  /// Songs and artists first heard in the period (none for all time).
  int newTracks = 0;
  int newArtists = 0;
  String busiestDay = '—';
  int busiestDayPlays = 0;
  int get uniqueTracks => topTracks.length;
  int get uniqueArtists => topArtists.length;
  bool get isEmpty => totalPlays == 0;
}

class StatsPage extends ConsumerStatefulWidget {
  const StatsPage({super.key});

  @override
  ConsumerState<StatsPage> createState() => _StatsPageState();
}

class _StatsPageState extends ConsumerState<StatsPage> {
  /// Flow's recap filters: the scope (0 a month, 1 a year, 2 all time), the
  /// month or year chosen (its first day), and the source (0 everything,
  /// 1 music, 2 podcasts and radio).
  int _scope = 0;
  DateTime? _period;
  int _source = 0;

  /// The period's bounds, from the filters; null for all time.
  (DateTime?, DateTime?) _window(DateTime? period) {
    final p = period;
    if (_scope == 2 || p == null) return (null, null);
    return _scope == 0
        ? (DateTime(p.year, p.month), DateTime(p.year, p.month + 1))
        : (DateTime(p.year), DateTime(p.year + 1));
  }

  /// The one before the chosen period, for "vs last month".
  DateTime? _previous(DateTime? period) {
    final p = period;
    if (_scope == 2 || p == null) return null;
    return _scope == 0 ? DateTime(p.year, p.month - 1) : DateTime(p.year - 1);
  }

  /// Months and years with plays, newest first. Cached per ledger.
  IntelligenceState? _periodsFrom;
  List<DateTime> _months = const [];
  List<DateTime> _years = const [];

  void _collectPeriods(IntelligenceState intel) {
    if (identical(_periodsFrom, intel)) return;
    final months = <DateTime>{};
    intel.playHistory.forEach((_, timestamps) {
      for (final raw in timestamps) {
        var ts = raw;
        if (ts <= 0) continue;
        if (ts < 10000000000) ts *= 1000;
        final d = DateTime.fromMillisecondsSinceEpoch(ts);
        months.add(DateTime(d.year, d.month));
      }
    });
    _months = months.toList()..sort((a, b) => b.compareTo(a));
    _years = {for (final m in _months) DateTime(m.year)}.toList()
      ..sort((a, b) => b.compareTo(a));
    _periodsFrom = intel;
  }
  /// The period on screen, for the story.
  DateTime? _storyPeriod, _storyFrom, _storyTo;

  /// Opens the story: on a phone, Flow's recap story of the period on screen;
  /// on the computer, Auvy Wrapped.
  void _openStory(_StatsData d) {
    HapticService.medium();
    final p = _storyPeriod;
    if (p == null) {
      Navigator.push(context, MainLayout.smoothRoute(const WrappedPage()));
      return;
    }
    const months = ['January', 'February', 'March', 'April', 'May', 'June', 'July',
        'August', 'September', 'October', 'November', 'December'];
    final label = _scope == 0 ? '${months[p.month - 1]} ${p.year}' : '${p.year}';
    AppNavigation.pushRoot(
        context,
        _RecapStory(
            data: d, periodLabel: label, from: _storyFrom, to: _storyTo, month: _scope == 0 ? p : null),
        opaque: true);
  }

  bool _tracksExpanded = false;
  bool _artistsExpanded = false;
  bool _albumsExpanded = false;
  /// The two "when do I listen" charts are collapsed by DEFAULT. Stacked open,
  /// they pushed the actual rankings (top tracks/artists/albums) below the fold
  /// behind four heavy blocks — the "too much going on" problem.


  // Data crunching

  /// The state the cached aggregate was built from, and the aggregate. `build` watches
  /// the whole intelligence state, which changes on every play, skip or timestamp, so
  /// without this the whole history was re-aggregated several times per song.
  /// [_compute] is pure, so an identical state gives an identical aggregate, and any
  /// real change invalidates it.
  IntelligenceState? _statsFrom;
  final Map<String, _StatsData> _statsMemo = {};

  /// Periods whose aggregate is being worked out, so each is asked for once.
  final Set<String> _statsPending = {};

  /// The aggregate for [from]..[to], or null until it is worked out. A long
  /// history takes tens of milliseconds, so it waits for the page to finish
  /// sliding in (a pause on a still page is unseen; during the slide it is a
  /// dropped frame) and then takes one frame per period. A background isolate
  /// doesn't help: sending it the history costs more than the work.
  _StatsData? _compute(IntelligenceState intel, DateTime? from, DateTime? to) {
    if (!identical(_statsFrom, intel)) {
      _statsMemo.clear();
      _statsPending.clear();
      _statsFrom = intel;
    }
    final memoKey = '${from?.millisecondsSinceEpoch}-${to?.millisecondsSinceEpoch}';
    final memo = _statsMemo[memoKey];
    if (memo != null) return memo;
    if (_statsPending.add(memoKey)) {
      final history = intel.playHistory;
      final counts = intel.playCounts;
      final meta = intel.trackMetadata;
      void done(_StatsData data) {
        if (!mounted || !identical(_statsFrom, intel)) return;
        setState(() => _statsMemo[memoKey] = data);
      }
      _whenStill(() => done(_aggregate(history, counts, meta, from, to)));
    }
    return null;
  }

  /// Runs [work] after the page's opening transition has finished, each call
  /// in a frame of its own.
  void _whenStill(VoidCallback work) {
    final anim = ModalRoute.of(context)?.animation;
    // One piece per event-loop turn, in order, so two periods never share
    // a frame.
    void enqueue() => _stillQueue = _stillQueue.then((_) => Future<void>(() {
          if (mounted) work();
        }));
    if (anim == null || anim.isCompleted) {
      enqueue();
      return;
    }
    late final AnimationStatusListener listener;
    listener = (status) {
      if (status == AnimationStatus.completed || status == AnimationStatus.dismissed) {
        anim.removeStatusListener(listener);
        enqueue();
      }
    };
    anim.addStatusListener(listener);
  }

  /// Work waiting for the page to be still, one piece per event-loop turn.
  Future<void> _stillQueue = Future<void>.value();

  /// The aggregate itself: pure, so it runs on any isolate.
  static _StatsData _aggregate(
    Map<String, List<int>> playHistory,
    Map<String, int> playCounts,
    Map<String, Song> trackMetadata,
    DateTime? from,
    DateTime? to,
  ) {
    final data = _StatsData();
    final now = DateTime.now();
    final Set<String> firstHeardIn = {};

    final Map<String, int> windowPlays = {};
    final Map<String, int> playsPerDay = {}; // dayKey → plays (in range)
    final Set<String> allDays = {}; // every day ever played (for streak)

    playHistory.forEach((id, timestamps) {
      int plays = 0;
      int earliest = 1 << 62;
      for (final raw in timestamps) {
        var e = raw;
        if (e > 0 && e < 10000000000) e *= 1000;
        if (e > 0 && e < earliest) earliest = e;
      }
      if (from != null && earliest != 1 << 62) {
        final first = DateTime.fromMillisecondsSinceEpoch(earliest);
        if (!first.isBefore(from) && (to == null || first.isBefore(to))) firstHeardIn.add(id);
      }
      for (final raw in timestamps) {
        int ts = raw;
        if (ts <= 0) continue;
        if (ts < 10000000000) ts *= 1000; // seconds → ms
        final date = DateTime.fromMillisecondsSinceEpoch(ts);
        final dayKey = '${date.year}-${date.month}-${date.day}';
        allDays.add(dayKey);
        if (from != null && date.isBefore(from)) continue;
        if (to != null && !date.isBefore(to)) continue;
        plays++;
        data.hourly[date.hour]++;
        data.weekday[date.weekday - 1]++;
        playsPerDay[dayKey] = (playsPerDay[dayKey] ?? 0) + 1;
      }
      if (plays > 0) windowPlays[id] = plays;
    });

    // All-time: lifetime playCounts is authoritative (the timestamp ledger
    // lags/under-counts legacy plays) — take the larger of the two.
    if (from == null) {
      playCounts.forEach((id, count) {
        if (count > (windowPlays[id] ?? 0)) windowPlays[id] = count;
      });
    }

    // Streak: consecutive days with ≥1 play, ending today (or yesterday).
    DateTime cursor = DateTime(now.year, now.month, now.day);
    String key(DateTime d) => '${d.year}-${d.month}-${d.day}';
    if (!allDays.contains(key(cursor))) {
      cursor = cursor.subtract(const Duration(days: 1)); // allow "yesterday"
    }
    while (allDays.contains(key(cursor))) {
      data.streakDays++;
      cursor = cursor.subtract(const Duration(days: 1));
    }

    data.activeDays = playsPerDay.length;

    // Busiest day in range.
    playsPerDay.forEach((day, plays) {
      if (plays > data.busiestDayPlays) {
        data.busiestDayPlays = plays;
        final parts = day.split('-').map(int.parse).toList();
        data.busiestDay = _formatDay(DateTime(parts[0], parts[1], parts[2]));
      }
    });

    // Aggregate per track / artist / album, splitting podcasts + radio out.
    // Tracks are a MAP, keyed by recording rather than by id. See _trackSig.
    final Map<String, _RankedItem> trackMap = {};
    final Map<String, _RankedItem> artists = {};
    final Map<String, _RankedItem> albums = {};
    final Map<String, _RankedItem> podcasts = {};
    final Map<String, _RankedItem> radio = {};

    windowPlays.forEach((id, plays) {
      final song = trackMetadata[id];
      if (song == null || song.title.isEmpty) return;
      if (song.id.startsWith('onb_') || song.id.startsWith('dummy')) return;

      final bool isPodcast = song.albumTitle == 'Podcast';
      final bool isRadio = song.id.startsWith('http') && !isPodcast;
      final minutes = _songMinutes(song) * plays;

      if (isPodcast) {
        // Group episodes by show (artist = show name).
        final show = podcasts[song.artist];
        if (show == null) {
          podcasts[song.artist] = _RankedItem(
              title: song.artist, subtitle: 'Podcast', image: song.image,
              plays: plays, minutes: minutes, source: song);
        } else {
          podcasts[song.artist] = _RankedItem(
              title: show.title, subtitle: show.subtitle,
              image: show.image.isNotEmpty ? show.image : song.image,
              plays: show.plays + plays, minutes: show.minutes + minutes,
              source: show.source);
        }
        return;
      }
      if (isRadio) {
        final st = radio[song.title];
        if (st == null) {
          radio[song.title] = _RankedItem(
              title: song.title, subtitle: 'Radio', image: song.image,
              plays: plays, minutes: minutes, source: song);
        } else {
          radio[song.title] = _RankedItem(
              title: st.title, subtitle: st.subtitle, image: st.image,
              plays: st.plays + plays, minutes: st.minutes + minutes,
              source: st.source);
        }
        return;
      }

      data.totalPlays += plays;
      data.totalMinutes += minutes;
      if (firstHeardIn.contains(id)) data.newTracks++;

      // One row per recording, not per id. A song doesn't have one stable id (audio-only
      // mode swaps a music video for its audio version, and different rows can carry
      // different ids), so counting by id split a track's plays across two rows. Merging
      // on a normalised title+artist signature, as the artist and album maps do, puts
      // them back together.
      final tsig = _trackSig(song);
      final existing = trackMap[tsig];
      if (existing == null) {
        trackMap[tsig] = _RankedItem(
            title: song.title, subtitle: song.artist, image: song.image,
            plays: plays, minutes: minutes, source: song);
      } else {
        trackMap[tsig] = _RankedItem(
            // Keep the title/artist of whichever variant came first, but prefer
            // a SQUARE cover: the video-id variant carries a 16:9 still.
            title: existing.title, subtitle: existing.subtitle,
            image: _preferSquare(existing.image, song.image),
            plays: existing.plays + plays,
            minutes: existing.minutes + minutes,
            source: existing.source);
      }

      // Multi-artist credits ("A, B & C") are split so each artist gets the play,
      // rather than ranking the combined string as one artist.
      for (final name in ContentMenus.splitArtists(song.artist)) {
        final a = artists[name];
        if (a == null) {
          // image is EMPTY on purpose. This row is an ARTIST; song.image is
          // the cover of whichever of their tracks happened to be seen first,
          // so a soundtrack single would label the artist with a film poster.
          // The tile falls back to an initial, which is not wrong.
          artists[name] = _RankedItem(
              title: name, subtitle: 'Artist', image: '',
              plays: plays, minutes: minutes, source: song);
        } else {
          artists[name] = _RankedItem(
              // Keep the artist image empty; don't fall back to song.image (a track cover). The
              // row widget resolves the real artist picture via artistImageProvider.
              title: a.title, subtitle: a.subtitle, image: '',
              plays: a.plays + plays, minutes: a.minutes + minutes,
              source: a.source);
        }
      }

      // Albums only: tracks without an album aren't counted toward the album chart
      // (pooling them under "Singles" would top the chart with missing metadata). They
      // still count everywhere else.
      final rawAlbum = song.albumTitle.trim();
      if (rawAlbum.isEmpty ||
          rawAlbum == 'null' ||
          rawAlbum.toLowerCase() == 'singles' ||
          rawAlbum.toLowerCase() == 'single') {
        return;
      }
      final albumName = rawAlbum;
      final al = albums[albumName];
      if (al == null) {
        albums[albumName] = _RankedItem(
            title: albumName, subtitle: song.artist, image: song.image,
            plays: plays, minutes: minutes, source: song);
      } else {
        albums[albumName] = _RankedItem(
            title: al.title, subtitle: al.subtitle,
            image: al.image.isNotEmpty ? al.image : song.image,
            plays: al.plays + plays, minutes: al.minutes + minutes,
            source: al.source);
      }
    });

    int byPlays(_RankedItem a, _RankedItem b) => b.plays.compareTo(a.plays);
    data.topTracks = trackMap.values.toList()..sort(byPlays);
    data.topArtists = artists.values.toList()..sort(byPlays);
    data.topAlbums = albums.values.toList()..sort(byPlays);
    data.podcasts = podcasts.values.toList()..sort(byPlays);
    data.radio = radio.values.toList()..sort(byPlays);
    // An artist is new when every song of theirs heard in the period was a
    // first hearing.
    if (from != null) {
      final seenBefore = <String>{};
      windowPlays.forEach((id, _) {
        if (firstHeardIn.contains(id)) return;
        final song = trackMetadata[id];
        if (song == null) return;
        seenBefore.addAll(ContentMenus.splitArtists(song.artist));
      });
      data.newArtists =
          data.topArtists.where((a) => !seenBefore.contains(a.title)).length;
    }
    // Logs how much work a recompute is; its absence shows the page isn't
    // re-aggregating on every track event.
    print('stats aggregated: ${data.topTracks.length} track(s), '
        '${data.topArtists.length} artist(s), ${data.topAlbums.length} album(s), '
        '${data.podcasts.length} podcast(s), ${data.radio.length} station(s)');
    return data;
  }

  /// Identity of a recording, independent of which id it was played under.
  /// Normalised so video and audio variants collapse: case-folded, bracketed
  /// qualifiers dropped ("(Official Video)", "[Remastered]"), punctuation stripped,
  /// primary artist only. Exact match after normalising, never fuzzy, so different
  /// songs never merge.
  static String _trackSig(Song song) {
    String norm(String s) => s
        .toLowerCase()
        .replaceAll(RegExp(r'\(.*?\)'), ' ')
        .replaceAll(RegExp(r'\[.*?\]'), ' ')
        .replaceAll(RegExp(r'[^a-z0-9 ]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final t = norm(song.title);
    final a = norm(song.artist
        .split(RegExp(r'\s*(?:,|&|feat\.?|ft\.?)\s+', caseSensitive: false))
        .first);
    // A track with no usable title falls back to its id, so unrelated
    // metadata-less entries cannot all merge into one row.
    return t.isEmpty ? 'id:${song.id}' : '$t|$a';
  }

  /// Prefer a square sleeve over a 16:9 video still when merging variants.
  static String _preferSquare(String a, String b) {
    bool isStill(String u) => u.contains('ytimg.com') || u.contains('/vi/');
    if (a.isEmpty) return b;
    if (b.isEmpty) return a;
    if (isStill(a) && !isStill(b)) return b;
    return a;
  }

  static int _songMinutes(Song song) {
    final str = song.duration;
    if (str.contains(':')) {
      final parts = str.split(':');
      final m = int.tryParse(parts[0]) ?? 3;
      return m.clamp(1, 90);
    }
    final v = int.tryParse(str);
    if (v != null && v > 0) {
      if (v > 10000) return (v / 60000).round().clamp(1, 90); // ms
      return (v / 60).round().clamp(1, 90); // seconds
    }
    return 3; // sensible fallback
  }

  static String _formatDay(DateTime d) {
    const week = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${week[d.weekday - 1]}, ${months[d.month - 1]} ${d.day}';
  }

  static String _formatListeningTime(int minutes) {
    if (minutes < 60) return '${minutes}m';
    final h = minutes ~/ 60;
    if (h < 100) return '${h}h ${minutes % 60}m';
    return '${h}h';
  }

  static String _hourLabel(int h) {
    if (h == 0) return '12 AM';
    if (h < 12) return '$h AM';
    if (h == 12) return '12 PM';
    return '${h - 12} PM';
  }

  // Navigation

  void _openTrack(Song song) {
    HapticService.light();
    ref.read(playerProvider.notifier).playSong(song, newQueue: [song], source: 'Stats');
  }

  Future<void> _openArtist(String name, String image) async {
    HapticService.light();
    final service = ref.read(searchServiceProvider);
    final results = await service.search(name, 'artist');
    if (!mounted) return;
    // A name-only Song is a perfectly good fallback here — ArtistPage resolves
    // it properly, so an unmatched search costs nothing, while the wrong first
    // hit would open a stranger's page.
    final match = SearchService.pickArtistMatch(results, name, (s) => s.title);
    final artist = match ??
        Song(id: name, title: name, artist: 'Artist', image: image);
    AppNavigation.push(context, ArtistPage(artist: artist),
        name: AppNavigation.artistTag(artist));
  }

  Future<void> _openAlbum(_RankedItem item) async {
    HapticService.light();
    if (item.title == 'Singles') {
      _openTrack(item.source);
      return;
    }
    final song = item.source;
    // A show or a book, not an album.
    if (await openSpokenWordSource(ref, song)) return;
    final bool hasRealAlbum =
        song.albumId.isNotEmpty && song.albumId != 'null' && song.albumId != song.id;
    final album = Album(
      id: hasRealAlbum ? song.albumId : song.id,
      title: item.title,
      image: item.image,
      releaseDate: 'Unknown',
      recordType: 'album',
    );
    AppNavigation.push(
        context, AlbumPage(album: album, artistName: item.subtitle, fallbackTrack: song),
        name: AppNavigation.albumTag(album));
  }

  // Build

  @override
  Widget build(BuildContext context) {
    final theme = ref.watch(themeProvider);
    final intel = ref.watch(intelligenceProvider);
    _collectPeriods(intel);
    // The chosen month or year, or the newest one with plays.
    final periods = _scope == 0 ? _months : (_scope == 1 ? _years : const <DateTime>[]);
    final period = _scope == 2
        ? null
        : (periods.contains(_period) ? _period : (periods.isEmpty ? null : periods.first));
    final (from, to) = _window(period);
    final data = _compute(intel, from, to);
    _storyPeriod = period;
    _storyFrom = from;
    _storyTo = to;
    final prevPeriod = _previous(period);
    final (pFrom, pTo) = _window(prevPeriod);
    final previous = prevPeriod == null ? null : _compute(intel, pFrom, pTo);
    final music = _source != 2;
    final spoken = _source != 1;

    // Still being worked out: the header and filters, and a spinner below.
    if (data == null) {
      return DynamicBackground(
        child: Scaffold(
          backgroundColor: Colors.transparent,
          body: SafeArea(
            child: Column(
              children: [
                _header(theme),
                _controls(theme, periods, period),
                Expanded(
                  child: Center(
                    child: SizedBox(
                      width: 26,
                      height: 26,
                      child: CircularProgressIndicator(strokeWidth: 2.4, color: theme),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return DynamicBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: SafeArea(
          child: CustomScrollView(
            physics: const BouncingScrollPhysics(),
            slivers: [
              SliverToBoxAdapter(child: _header(theme)),
              SliverToBoxAdapter(child: _controls(theme, periods, period)),
              if (data.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: _emptyState(),
                )
              else
                // Flow's recap, card by card, then Auvy's own (the taste it has
                // learnt, a few facts, the day-part map). One lazy list: a card
                // is built only as it scrolls into view, so the page doesn't
                // lay out every card when the numbers arrive.
                SliverList(
                  delegate: SliverChildListDelegate.fixed([
                    for (final card in <Widget Function()>[
                      () => _overviewStrip(data, theme, previous),
                      () => _insightsCard(data, theme),
                      () => _clockCard(data, theme),
                      if (_scope == 0 && period != null)
                        () => _calendarCard(intel, period, theme),
                      () => _weekdayCard(data, theme),
                      if (music) ...[
                        () => _topSection(
                              'Top artists', data.topArtists, _artistsExpanded,
                              () => setState(() => _artistsExpanded = !_artistsExpanded),
                              theme, _TopKind.artist,
                            ),
                        () => _topSection(
                              'Top tracks', data.topTracks, _tracksExpanded,
                              () => setState(() => _tracksExpanded = !_tracksExpanded),
                              theme, _TopKind.track,
                            ),
                        () => _topSection(
                              'Top albums', data.topAlbums, _albumsExpanded,
                              () => setState(() => _albumsExpanded = !_albumsExpanded),
                              theme, _TopKind.album,
                            ),
                      ],
                      if (spoken && data.podcasts.isNotEmpty)
                        () => _compactSection('Top podcasts', data.podcasts, theme, 'episodes'),
                      if (spoken && data.radio.isNotEmpty)
                        () => _compactSection('Top stations', data.radio, theme, 'sessions'),
                      if (_scope != 2) () => _discoveriesCard(data, theme),
                      () => const _TasteProfileCard(),
                      () => _funFacts(data, intel, theme),
                      () => const _DayPartHeatmap(),
                      () => const SizedBox(height: 140),
                    ])
                      Builder(builder: (_) => card()),
                  ]),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(Color theme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 16, 4),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Back',
            icon: const Icon(Icons.arrow_back, color: Colors.white),
            onPressed: () => Navigator.of(context).pop(),
          ),
          const SizedBox(width: 4),
          const Text('Your stats',
              style: TextStyle(
                  color: AuvyTokens.textPrimary, fontSize: 22, fontWeight: FontWeight.w400)),
        ],
      ),
    );
  }

  Widget _emptyState() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.equalizer_rounded, size: 56, color: Colors.white.withOpacity(0.2)),
          const SizedBox(height: 16),
          const Text('Nothing played in this period', style: AuvyTokens.message),
          const SizedBox(height: 8),
          const Text('Your stats fill in as you listen', style: AuvyTokens.rowMeta),
        ],
      ),
    );
  }

  // Overview

  /// The opening card (Flow's recap overview): the time listened as the large
  /// figure, plays, tracks and artists beneath it, and Auvy Wrapped as its
  /// button.
  Widget _overviewStrip(_StatsData d, Color theme, _StatsData? previous) {
    final tones = AccentTones.of(theme);
    Widget figure(String value, String label) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(value,
                style: const TextStyle(
                    color: Colors.white,
                    fontSize: 28,
                    fontWeight: FontWeight.w400,
                    fontFeatures: [FontFeature.tabularFigures()])),
            Text(label,
                style: const TextStyle(
                    color: AuvyTokens.textSecondary, fontSize: AuvyTokens.fontMd, fontWeight: FontWeight.w500)),
          ],
        );
    // Flow's line under the figure: up, down or about the same as before.
    String delta() {
      final p = previous?.totalMinutes ?? 0;
      if (previous == null || p <= 0) return 'Time listened';
      final diff = d.totalMinutes - p;
      if (diff.abs() <= p * 0.05) return 'About the same as the period before';
      return diff > 0
          ? '${_formatListeningTime(diff)} more than the period before'
          : '${_formatListeningTime(-diff)} less than the period before';
    }
    return _sectionCard(
      title: 'Total time',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(_formatListeningTime(d.totalMinutes),
              style: TextStyle(
                  color: tones.primary,
                  fontSize: 36,
                  fontWeight: FontWeight.w400,
                  fontFeatures: const [FontFeature.tabularFigures()])),
          Text(delta(),
              style: const TextStyle(
                  color: AuvyTokens.textSecondary, fontSize: AuvyTokens.fontMd, fontWeight: FontWeight.w500)),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(child: figure('${d.totalPlays}', 'Plays')),
              Expanded(child: figure('${d.activeDays}', 'Active days')),
              Expanded(child: figure('${d.streakDays} ${d.streakDays == 1 ? 'day' : 'days'}', 'Streak')),
            ],
          ),
          if (_scope != 2) ...[
          const SizedBox(height: 18),
          // Wrapped, as Flow's "Play story" button.
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: tones.primary,
              foregroundColor: tones.onPrimary,
              minimumSize: const Size(0, 44),
            ),
            onPressed: () => _openStory(d),
            icon: const Icon(Icons.auto_stories_outlined, size: 20),
            label: const Text('Play your story',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: AuvyTokens.fontMd)),
          ),
          ],
        ],
      ),
    );
  }

  // Flow's controls: scope, period, source.

  Widget _toggleGroup(List<String> labels, int selected, Color theme, ValueChanged<int> onTap) {
    final tones = AccentTones.of(theme);
    const full = Radius.circular(20);
    const edge = Radius.circular(6);
    return Row(
      children: [
        for (var i = 0; i < labels.length; i++) ...[
          if (i > 0) const SizedBox(width: 3),
          Expanded(
            child: GestureDetector(
              onTap: () {
                HapticService.selection();
                onTap(i);
              },
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                height: 44,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: i == selected ? tones.secondaryContainer : Colors.white.withValues(alpha: 0.08),
                  borderRadius: i == selected
                      ? const BorderRadius.all(full)
                      : BorderRadius.horizontal(
                          left: i == 0 ? full : edge, right: i == labels.length - 1 ? full : edge),
                ),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (i == selected) ...[
                        Icon(Icons.check_rounded, size: 15, color: tones.onSecondaryContainer),
                        const SizedBox(width: 4),
                      ],
                      Text(labels[i],
                          maxLines: 1,
                          style: TextStyle(
                              color: i == selected ? tones.onSecondaryContainer : Colors.white70,
                              fontSize: AuvyTokens.fontSm,
                              fontWeight: FontWeight.w500)),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _controls(Color theme, List<DateTime> periods, DateTime? period) {
    const months = ['January', 'February', 'March', 'April', 'May', 'June', 'July',
      'August', 'September', 'October', 'November', 'December'];
    String label(DateTime p) => _scope == 0 ? '${months[p.month - 1]} ${p.year}' : '${p.year}';
    final tones = AccentTones.of(theme);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _toggleGroup(const ['Month', 'Year', 'All time'], _scope, theme,
              (i) => setState(() {
                    _scope = i;
                    _period = null;
                  })),
          if (_scope != 2 && periods.isNotEmpty) ...[
            const SizedBox(height: 12),
            SizedBox(
              height: 36,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: periods.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (context, i) {
                  final on = periods[i] == period;
                  return GestureDetector(
                    onTap: () {
                      HapticService.selection();
                      setState(() => _period = periods[i]);
                    },
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: on ? tones.secondaryContainer : Colors.transparent,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                            color: on ? Colors.transparent : Colors.white.withValues(alpha: 0.22)),
                      ),
                      child: Text(label(periods[i]),
                          style: TextStyle(
                              color: on ? tones.onSecondaryContainer : Colors.white70,
                              fontSize: AuvyTokens.fontSm,
                              fontWeight: FontWeight.w500)),
                    ),
                  );
                },
              ),
            ),
          ],
          const SizedBox(height: 12),
          _toggleGroup(const ['Everything', 'Music', 'Podcasts & radio'], _source, theme,
              (i) => setState(() => _source = i)),
        ],
      ),
    );
  }

  // Flow's cards.

  Widget _insightsCard(_StatsData d, Color theme) {
    final tones = AccentTones.of(theme);
    final insights = <(String, String)>[];
    if (d.topArtists.isNotEmpty) {
      final a = d.topArtists.first;
      insights.add(('${a.title} led the way', '${a.plays} plays, more than anyone else'));
    }
    var peak = 0;
    for (var h = 1; h < 24; h++) {
      if (d.hourly[h] > d.hourly[peak]) peak = h;
    }
    if (d.totalPlays > 0) {
      insights.add(('Most at ${_hourLabel(peak)}', 'The hour you listened to the most'));
    }
    if (d.busiestDayPlays > 0) {
      insights.add(('Busiest day: ${d.busiestDay}', '${d.busiestDayPlays} plays in one day'));
    }
    if (insights.isEmpty) return const SizedBox.shrink();
    return _sectionCard(
      title: 'Insights',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final (title, body) in insights)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: TextStyle(
                          color: tones.primary, fontSize: AuvyTokens.fontLg, fontWeight: FontWeight.w500)),
                  const SizedBox(height: 2),
                  Text(body,
                      style: const TextStyle(color: AuvyTokens.textSecondary, fontSize: AuvyTokens.fontMd)),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// Bars for a list of counts, the largest full height, in the primary tone.
  Widget _bars(List<int> values, Color theme, {List<String>? labels, double height = 110}) {
    final tones = AccentTones.of(theme);
    final peak = values.fold<int>(1, (m, v) => v > m ? v : m);
    return Column(
      children: [
        SizedBox(
          height: height,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (final v in values)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 1.5),
                    child: Container(
                      height: v == 0 ? 3 : (height * v / peak).clamp(3, height).toDouble(),
                      decoration: BoxDecoration(
                        color: v == 0 ? Colors.white.withValues(alpha: 0.08) : tones.primary,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (labels != null) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              for (final l in labels)
                Expanded(
                  child: Text(l,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: AuvyTokens.textSecondary, fontSize: AuvyTokens.fontXs)),
                ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _clockCard(_StatsData d, Color theme) => _sectionCard(
        title: 'When you listen',
        child: Column(
          children: [
            _bars(d.hourly, theme),
            const SizedBox(height: 8),
            const Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('12 AM', style: TextStyle(color: AuvyTokens.textSecondary, fontSize: AuvyTokens.fontXs)),
                Text('6 AM', style: TextStyle(color: AuvyTokens.textSecondary, fontSize: AuvyTokens.fontXs)),
                Text('12 PM', style: TextStyle(color: AuvyTokens.textSecondary, fontSize: AuvyTokens.fontXs)),
                Text('6 PM', style: TextStyle(color: AuvyTokens.textSecondary, fontSize: AuvyTokens.fontXs)),
              ],
            ),
          ],
        ),
      );

  Widget _weekdayCard(_StatsData d, Color theme) => _sectionCard(
        title: 'Days of the week',
        child: _bars(d.weekday, theme,
            labels: const ['M', 'T', 'W', 'T', 'F', 'S', 'S'], height: 90),
      );

  /// The month's days, each tinted by how much was played that day.
  Widget _calendarCard(IntelligenceState intel, DateTime month, Color theme) {
    final tones = AccentTones.of(theme);
    final perDay = <int, int>{};
    intel.playHistory.forEach((_, timestamps) {
      for (final raw in timestamps) {
        var ts = raw;
        if (ts <= 0) continue;
        if (ts < 10000000000) ts *= 1000;
        final d = DateTime.fromMillisecondsSinceEpoch(ts);
        if (d.year == month.year && d.month == month.month) {
          perDay[d.day] = (perDay[d.day] ?? 0) + 1;
        }
      }
    });
    final days = DateTime(month.year, month.month + 1, 0).day;
    final lead = DateTime(month.year, month.month, 1).weekday - 1;
    final peak = perDay.values.fold<int>(1, (m, v) => v > m ? v : m);
    return _sectionCard(
      title: 'Calendar',
      child: Column(
        children: [
          Row(
            children: [
              for (final l in const ['M', 'T', 'W', 'T', 'F', 'S', 'S'])
                Expanded(
                  child: Center(
                    child: Text(l,
                        style: TextStyle(color: AuvyTokens.textSecondary, fontSize: AuvyTokens.fontXs)),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          GridView.count(
            crossAxisCount: 7,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            mainAxisSpacing: 4,
            crossAxisSpacing: 4,
            children: [
              for (var i = 0; i < lead; i++) const SizedBox.shrink(),
              for (var day = 1; day <= days; day++)
                Container(
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: (perDay[day] ?? 0) == 0
                        ? Colors.white.withValues(alpha: 0.05)
                        : Color.lerp(tones.primaryContainer, tones.primary,
                            ((perDay[day] ?? 0) / peak).clamp(0.0, 1.0)),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text('$day',
                      style: TextStyle(
                          color: (perDay[day] ?? 0) == 0 ? AuvyTokens.textSecondary : tones.onPrimary,
                          fontSize: AuvyTokens.fontXs,
                          fontWeight: FontWeight.w500)),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _discoveriesCard(_StatsData d, Color theme) {
    final tones = AccentTones.of(theme);
    Widget figure(String value, String label) => Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(value,
                  style: TextStyle(color: tones.primary, fontSize: 28, fontWeight: FontWeight.w400)),
              Text(label,
                  style: const TextStyle(color: AuvyTokens.textSecondary, fontSize: AuvyTokens.fontMd)),
            ],
          ),
        );
    return _sectionCard(
      title: 'Discoveries',
      child: Row(children: [
        figure('${d.newTracks}', d.newTracks == 1 ? 'New song' : 'New songs'),
        figure('${d.newArtists}', d.newArtists == 1 ? 'New artist' : 'New artists'),
      ]),
    );
  }

  Widget _topSection(String title, List<_RankedItem> items, bool expanded,
      VoidCallback onToggle, Color theme, _TopKind kind) {
    if (items.isEmpty) return const SizedBox.shrink();
    final visible = items.take(expanded ? 15 : 5).toList();
    final maxPlays = items.first.plays;

    return _sectionCard(
      title: title,
      trailing: items.length > 5
          ? GestureDetector(
              onTap: () {
                HapticService.selection();
                onToggle();
              },
              child: Text(expanded ? 'Show less' : 'Show all',
                  style: TextStyle(color: theme, fontSize: 12, fontWeight: FontWeight.w600)),
            )
          : null,
      // Flow's ranked rows: one group, each row its own block with a thin gap.
      child: ClipRRect(
        borderRadius: BorderRadius.circular(18),
        child: Column(
          children: [
            for (int i = 0; i < visible.length; i++) ...[
              if (i > 0) const SizedBox(height: 2),
              ColoredBox(
                color: Colors.white.withValues(alpha: 0.06),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: _rankedRow(i + 1, visible[i], maxPlays, theme, kind),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _rankedRow(int rank, _RankedItem item, int maxPlays, Color theme, _TopKind kind) {
    final isArtist = kind == _TopKind.artist;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () {
        switch (kind) {
          case _TopKind.track:
            _openTrack(item.source);
            break;
          case _TopKind.artist:
            _openArtist(item.title, item.image);
            break;
          case _TopKind.album:
            _openAlbum(item);
            break;
        }
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            SizedBox(
              width: 26,
              child: Text('$rank',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      color: AccentTones.of(theme).primary,
                      fontSize: 16,
                      fontWeight: FontWeight.w500)),
            ),
            Stack(children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(ListeningPolicy.roundArtwork(isArtist ? 24 : 9)),
              // The artist's own picture (YouTube Music channel header) via artistImageProvider,
              // the same source as the artist page and "Your Artists". Resolved per visible row
              // (it's a network lookup), and cached for the session and on disk.
              child: isArtist
                  ? _ArtistAvatar(name: item.title, fallback: item.image)
                  : (item.image.isNotEmpty
                      ? AuvyImage(path: item.image, width: 46, height: 46, fit: BoxFit.cover)
                      : Container(
                          width: 46, height: 46,
                          color: Colors.white.withOpacity(0.08),
                          child: const Icon(Icons.music_note,
                              color: Colors.white38, size: 22),
                        )),
            ),
              if (kind == _TopKind.track)
                NowPlayingArtOverlay(
                    rowId: item.source.id,
                    title: item.title,
                    artist: item.subtitle,
                    size: 46,
                    borderRadius: 9),
            ]),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  kind == _TopKind.track
                      ? NowPlayingTitle(
                          title: item.title,
                          rowId: item.source.id,
                          artist: item.subtitle,
                          style: const TextStyle(
                              color: Colors.white,
                              fontSize: 14.5,
                              fontWeight: FontWeight.w600))
                      : Text(item.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              color: Colors.white,
                              fontSize: 14.5,
                              fontWeight: FontWeight.w600)),
                  const SizedBox(height: 5),
                  // Relative-share bar — makes rankings readable at a glance.
                  ClipRRect(
                    borderRadius: BorderRadius.circular(2),
                    child: SizedBox(
                      height: 3,
                      child: Row(
                        children: [
                          Flexible(
                            flex: (100 * item.plays / maxPlays).round().clamp(1, 100),
                            child: Container(color: theme.withOpacity(0.85)),
                          ),
                          Flexible(
                            flex: (100 - 100 * item.plays / maxPlays).round().clamp(0, 99),
                            child: Container(color: Colors.white.withOpacity(0.06)),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text('${item.plays}',
                    style: const TextStyle(
                        color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600)),
                Text('plays',
                    style: TextStyle(color: Colors.white.withOpacity(0.66), fontSize: 10)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _compactSection(String title, List<_RankedItem> items, Color theme, String unit) {
    return _sectionCard(
      title: title,
      child: Column(
        children: items.take(5).map((item) {
          return InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => _openTrack(item.source),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 7),
              child: Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(ListeningPolicy.roundArtwork(9)),
                    child: item.image.isNotEmpty
                        ? AuvyImage(path: item.image, width: 42, height: 42, fit: BoxFit.cover)
                        : Container(
                            width: 42, height: 42,
                            color: Colors.white.withOpacity(0.08),
                            child: const Icon(Icons.podcasts_rounded,
                                color: Colors.white38, size: 20),
                          ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(item.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600)),
                  ),
                  Text('${item.plays} $unit',
                      style: TextStyle(
                          color: theme, fontSize: 12, fontWeight: FontWeight.w600)),
                ],
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  // Fun facts

  Widget _funFacts(_StatsData d, IntelligenceState intel, Color theme) {
    final profile = ref.read(intelligenceProvider.notifier).getTasteProfile();
    final discovery = (profile['discoveryScore'] as int?) ?? 0;

    Widget fact(IconData icon, String value, String label) {
      return Expanded(
        child: Column(
          children: [
            Icon(icon, color: theme, size: 22),
            const SizedBox(height: 8),
            Text(value,
                textAlign: TextAlign.center,
                style: const TextStyle(
                    color: Colors.white, fontSize: 15, fontWeight: FontWeight.w600)),
            const SizedBox(height: 3),
            Text(label,
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white.withOpacity(0.66), fontSize: 10.5)),
          ],
        ),
      );
    }

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 8),
      decoration: BoxDecoration(
        color: AccentTones.of(theme).surfaceHigh,
        borderRadius: BorderRadius.circular(28),
      ),
      child: Row(
        children: [
          fact(Icons.local_fire_department_rounded,
              d.streakDays > 0 ? '${d.streakDays} day${d.streakDays == 1 ? '' : 's'}' : '—',
              'Streak'),
          fact(Icons.event_available_rounded, d.busiestDay, 'Busiest day'),
          fact(Icons.explore_rounded, '$discovery%', 'Explorer'),
        ],
      ),
    );
  }

  // Shared section card

  Widget _sectionCard({required String title, Widget? trailing, required Widget child}) {
    // Flow's stat card: one surface step above the page in the accent's tone,
    // large corners, the title at 16.
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: AccentTones.of(ref.read(themeProvider)).surfaceHigh,
        borderRadius: BorderRadius.circular(28),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(title,
                    style: const TextStyle(
                        color: Colors.white, fontSize: 16, fontWeight: FontWeight.w500)),
              ),
              if (trailing != null) trailing,
            ],
          ),
          const SizedBox(height: 16),
          child,
        ],
      ),
    );
  }
}

enum _TopKind { track, artist, album }

// "Your Taste" card — kept from the previous page (driven by the intelligence
// layer's derived profile), restyled to match the new section cards.

class _TasteProfileCard extends ConsumerWidget {
  const _TasteProfileCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = ref.watch(themeProvider);
    ref.watch(intelligenceProvider); // rebuild as the profile grows
    final p = ref.read(intelligenceProvider.notifier).getTasteProfile();

    final personality = (p['personality'] as String?) ?? 'Listener';
    final discovery = (p['discoveryScore'] as int?) ?? 0;
    final days = (p['daysListening'] as int?) ?? 0;
    final totalArtists = (p['totalArtists'] as int?) ?? 0;
    final mood = (p['currentMood'] as String?) ?? 'neutral';
    final peakHour = (p['peakHour'] as int?) ?? -1;
    final topGenres = (p['topGenres'] as List?)?.cast<String>() ?? const [];
    final rising = (p['risingArtists'] as List?)?.cast<String>() ?? const [];
    final next = (p['predictedNext'] as List?)?.cast<String>() ?? const [];

    if (totalArtists == 0 && topGenres.isEmpty) return const SizedBox.shrink();

    String hourLabel(int h) => h < 0
        ? '—'
        : h == 0
            ? '12 AM'
            : h < 12
                ? '$h AM'
                : h == 12
                    ? '12 PM'
                    : '${h - 12} PM';

    final chips = <Widget>[
      if (next.isNotEmpty) _chip(Icons.auto_awesome_rounded, 'Up next: ${next.first}', theme),
      if (rising.isNotEmpty) _chip(Icons.trending_up_rounded, 'Rising: ${rising.take(2).join(", ")}', theme),
      _chip(Icons.explore_rounded, '$discovery% explorer', theme),
      if (peakHour >= 0) _chip(Icons.schedule_rounded, 'Peak ${hourLabel(peakHour)}', theme),
      _chip(Icons.mood_rounded, mood, theme),
    ];

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      padding: const EdgeInsets.all(16),
      decoration: AuvyTokens.card(radius: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(Icons.psychology_alt_rounded, color: theme, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text('Your Taste · $personality',
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 15),
                  overflow: TextOverflow.ellipsis),
            ),
          ]),
          const SizedBox(height: 3),
          Text(
            '$days days · $totalArtists artists'
            '${topGenres.isNotEmpty ? " · ${topGenres.take(3).join(" / ")}" : ""}',
            style: TextStyle(color: Colors.white.withOpacity(0.78), fontSize: 11),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 10),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              for (final c in chips) Padding(padding: const EdgeInsets.only(right: 8), child: c),
            ]),
          ),
        ],
      ),
    );
  }

  Widget _chip(IconData icon, String label, Color theme) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(0.08),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Colors.white.withOpacity(0.08)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 13, color: theme),
          const SizedBox(width: 5),
          Text(label, style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600)),
        ]),
      );
}

/// Interactive day-part heatmap: when you listen, and to whom. Reads
/// `dayPartAffinities`, the same profile behind Home's "Right now" rail. The grid is
/// 4 day parts × weekday/weekend because that's the granularity the data has.
/// Tapping a cell shows who defines it, ranked by lift (how much more you play them
/// then versus your own average) rather than raw plays.
class _DayPartHeatmap extends ConsumerStatefulWidget {
  const _DayPartHeatmap();

  @override
  ConsumerState<_DayPartHeatmap> createState() => _DayPartHeatmapState();
}

class _DayPartHeatmapState extends ConsumerState<_DayPartHeatmap> {
  static const _parts = ['morning', 'afternoon', 'evening', 'night'];
  static const _partLabels = ['Morning', 'Afternoon', 'Evening', 'Night'];
  static const _cols = ['weekday', 'weekend'];
  static const _colLabels = ['Weekdays', 'Weekends'];

  String? _selected;

  /// Live day-part key, so "now" can be outlined in the grid.
  String _currentKey() {
    final now = DateTime.now();
    final h = now.hour;
    final part = h >= 5 && h < 12
        ? 'morning'
        : h >= 12 && h < 17
            ? 'afternoon'
            : h >= 17 && h < 22
                ? 'evening'
                : 'night';
    final weekend =
        now.weekday == DateTime.saturday || now.weekday == DateTime.sunday;
    return '${weekend ? 'weekend' : 'weekday'}-$part';
  }

  @override
  Widget build(BuildContext context) {
    final theme = ref.watch(themeProvider);
    final buckets = ref.watch(intelligenceProvider.select((i) => i.dayPartAffinities));
    if (buckets.isEmpty) return const SizedBox.shrink();

    // Cell weight = total affinity accumulated in that bucket.
    double total(String key) =>
        (buckets[key]?.values.fold<double>(0, (s, v) => s + v)) ?? 0;

    var maxWeight = 0.0;
    for (final c in _cols) {
      for (final p in _parts) {
        final t = total('$c-$p');
        if (t > maxWeight) maxWeight = t;
      }
    }
    if (maxWeight <= 0) return const SizedBox.shrink();

    final nowKey = _currentKey();
    final selKey = _selected ?? nowKey;

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(0.04),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Colors.white.withOpacity(0.06)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Text('Your listening week',
                  style: TextStyle(
                      color: Colors.white.withOpacity(0.9),
                      fontSize: 15,
                      fontWeight: FontWeight.w600)),
              const Spacer(),
              Text('tap a slot',
                  style: TextStyle(
                      color: Colors.white.withOpacity(0.55),
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600)),
            ]),
            const SizedBox(height: 14),

            // Column headers.
            Row(children: [
              const SizedBox(width: 74),
              for (final label in _colLabels)
                Expanded(
                  child: Text(label,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          color: Colors.white.withOpacity(0.66),
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 0.4)),
                ),
            ]),
            const SizedBox(height: 6),

            for (int r = 0; r < _parts.length; r++)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(children: [
                  SizedBox(
                    width: 74,
                    child: Text(_partLabels[r],
                        style: TextStyle(
                            color: Colors.white.withOpacity(0.66),
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600)),
                  ),
                  for (final c in _cols)
                    Expanded(
                      child: _cell(
                        key: '$c-${_parts[r]}',
                        intensity: (total('$c-${_parts[r]}') / maxWeight)
                            .clamp(0.0, 1.0),
                        theme: theme,
                        isNow: '$c-${_parts[r]}' == nowKey,
                        isSelected: '$c-${_parts[r]}' == selKey,
                      ),
                    ),
                ]),
              ),

            const SizedBox(height: 12),
            _detail(selKey, buckets, theme, isNow: selKey == nowKey),
          ],
        ),
      ),
    );
  }

  Widget _cell({
    required String key,
    required double intensity,
    required Color theme,
    required bool isNow,
    required bool isSelected,
  }) {
    return GestureDetector(
      onTap: () {
        HapticService.selection();
        setState(() => _selected = key);
      },
      child: Container(
        height: 34,
        margin: const EdgeInsets.symmetric(horizontal: 3),
        decoration: BoxDecoration(
          // A floor of 0.06 keeps an empty slot visible as an empty slot rather
          // than a hole in the grid.
          color: theme.withOpacity(0.06 + intensity * 0.62),
          borderRadius: BorderRadius.circular(9),
          border: Border.all(
            color: isSelected
                ? Colors.white.withOpacity(0.85)
                : (isNow ? theme.withOpacity(0.9) : Colors.transparent),
            width: isSelected ? 1.6 : 1.2,
          ),
        ),
        child: isNow
            ? Center(
                child: Text('Now',
                    style: TextStyle(
                        color: Colors.white.withOpacity(0.85),
                        fontSize: 8.5,
                        fontWeight: FontWeight.w600)),
              )
            : null,
      ),
    );
  }

  /// Who defines the selected slot, by LIFT against that name's own average
  /// across every slot — the same measure the "Right Now" rail ranks by.
  Widget _detail(
    String key,
    Map<String, Map<String, double>> buckets,
    Color theme, {
    required bool isNow,
  }) {
    final here = buckets[key];
    final label = key.split('-');
    final pretty =
        '${label.first == 'weekend' ? 'Weekend' : 'Weekday'} ${label.last}';

    if (here == null || here.isEmpty) {
      return Text('Nothing recorded for $pretty yet.',
          style: TextStyle(
              color: Colors.white.withOpacity(0.66),
              fontSize: 12,
              fontStyle: FontStyle.italic));
    }

    final totals = <String, double>{};
    final counts = <String, int>{};
    for (final b in buckets.values) {
      b.forEach((n, w) {
        totals[n] = (totals[n] ?? 0) + w;
        counts[n] = (counts[n] ?? 0) + 1;
      });
    }
    final ranked = here.entries.map((e) {
      final n = counts[e.key] ?? 1;
      final mean = (totals[e.key] ?? e.value) / n;
      final lift = n <= 1 ? 1.6 : (mean > 0 ? e.value / mean : 1.0);
      return (name: e.key, lift: lift);
    }).toList()
      ..sort((a, b) => b.lift.compareTo(a.lift));

    final top = ranked.take(3).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(isNow ? '$pretty · right now' : pretty,
            style: TextStyle(
                color: theme, fontSize: 12, fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final t in top)
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.06),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Text(t.name,
                    style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600)),
              ),
          ],
        ),
      ],
    );
  }
}

/// The artist's own picture for a Top Artists row, via [artistImageProvider]
/// (YouTube Music channel header, cached), so it matches the artist page and "Your
/// Artists". [fallback] is used while loading or on failure; for artist rows it's
/// normally empty, so the row shows a neutral initial rather than a wrong picture.
class _ArtistAvatar extends ConsumerWidget {
  const _ArtistAvatar({required this.name, this.fallback = ''});

  final String name;
  final String fallback;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final resolved = ref.watch(artistImageProvider(name));
    final url = resolved.asData?.value ?? '';
    final path = url.isNotEmpty ? url : fallback;
    if (path.isEmpty) {
      // An initial reads as "this is an artist" far better than a generic person
      // glyph, and never claims to be a photograph.
      final initial = name.trim().isEmpty ? '?' : name.trim()[0].toUpperCase();
      return Container(
        width: 46,
        height: 46,
        alignment: Alignment.center,
        color: Colors.white.withOpacity(0.08),
        child: Text(initial,
            style: const TextStyle(
                color: Colors.white54, fontSize: 18, fontWeight: FontWeight.w600)),
      );
    }
    return AuvyImage(path: path, width: 46, height: 46, fit: BoxFit.cover);
  }
}
