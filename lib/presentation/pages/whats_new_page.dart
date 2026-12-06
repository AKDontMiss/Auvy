import 'dart:async';

import 'package:flutter/material.dart';
import 'package:auvy/presentation/pages/section_page.dart';
import 'package:auvy/presentation/widgets/hub_kit.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:auvy/presentation/theme/auvy_tokens.dart';
import 'package:auvy/presentation/widgets/auvy_pill.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:auvy/core/app_navigation.dart';
import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/data/artist_model.dart';
import 'package:auvy/data/podcast_model.dart';
import 'package:auvy/logic/whats_new_logic.dart';
import 'package:auvy/presentation/pages/album_page.dart';
import 'package:auvy/presentation/pages/changelog_page.dart';
import 'package:auvy/presentation/pages/playlist_page.dart';
import 'package:auvy/presentation/pages/podcast_page.dart';
import 'package:auvy/presentation/widgets/animated_toast.dart';
import 'package:auvy/presentation/widgets/auvy_image.dart';
import 'package:auvy/presentation/widgets/content_menus.dart';
import 'package:auvy/presentation/widgets/dynamic_background.dart';
import 'package:auvy/providers/artist_provider.dart';
import 'package:auvy/providers/library_provider.dart';
import 'package:auvy/providers/search_provider.dart' show searchServiceProvider;
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/providers/whats_new_provider.dart';
import 'package:auvy/services/haptic_service.dart';
import 'package:auvy/services/updater_service.dart';

enum _Filter { all, music, podcasts, suggested, auvy }

/// The feed behind the bell on Home: new releases from followed artists, new
/// episodes of followed podcasts, Auvy updates and what was made for you.
/// Newest first, with what is new since the last visit on top (it stays marked
/// until the page is left), upcoming releases next, "You might like" (releases
/// from artists not followed that fit the listener's taste), then the rest.
/// Items stay 30 days; nothing is cleared by reading it.
class WhatsNewPage extends ConsumerStatefulWidget {
  const WhatsNewPage({super.key});

  @override
  ConsumerState<WhatsNewPage> createState() => _WhatsNewPageState();
}

class _WhatsNewPageState extends ConsumerState<WhatsNewPage> {
  late final WhatsNewNotifier _notifier;
  late final Set<String> _seenAtOpen;
  _Filter _filter = _Filter.all;
  String? _opening;
  Timer? _autoRefresh;

  @override
  void initState() {
    super.initState();
    _notifier = ref.read(whatsNewProvider.notifier);
    _seenAtOpen = {...ref.read(whatsNewProvider).seen};
    // Opening the page looks again unless it just did, and so does staying on it.
    // Never fire OS push alerts while the user is actively viewing What's New.
    _notifier.maybeCheck(
        minGap: const Duration(minutes: 15), force: true, allowNotify: false);
    _autoRefresh = Timer.periodic(
        const Duration(minutes: 15),
        (_) => _notifier.maybeCheck(
            minGap: const Duration(minutes: 15), force: true, allowNotify: false));
    _notifier.refreshPermission();
  }

  @override
  void dispose() {
    _autoRefresh?.cancel();
    _notifier.markAllSeen();
    super.dispose();
  }

  /// Pull to refresh and the refresh button: always looks, and says what it found.
  Future<void> _refresh() async {
    HapticService.selection();
    // Not more often than every 30 seconds: Apple's catalogue allows about 20
    // requests a minute, and a check is several.
    final added = await _notifier.maybeCheck(
        minGap: const Duration(seconds: 30), manual: true, allowNotify: false);
    if (!mounted) return;
    final s = ref.read(whatsNewProvider);
    final recent = DateTime.now().millisecondsSinceEpoch - s.lastCheckMs < 30000;
    AnimatedToast.message(added < 0
        ? (recent ? 'Already up to date' : "Couldn't check right now")
        : added == 0
            ? 'Nothing new yet'
            : '$added new');
  }

  bool _matches(WhatsNewItem i) => switch (_filter) {
        _Filter.all => true,
        _Filter.music => i.kind == WhatsNewKind.release,
        _Filter.podcasts => i.kind == WhatsNewKind.episode,
        _Filter.suggested => i.kind == WhatsNewKind.suggested,
        _Filter.auvy => i.kind == WhatsNewKind.app || i.kind == WhatsNewKind.madeForYou,
      };

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(whatsNewProvider);
    final theme = ref.watch(themeProvider);
    final now = DateTime.now();
    final items = s.items.where(_matches).toList();
    bool suggestion(WhatsNewItem i) => i.kind == WhatsNewKind.suggested;
    final fresh = [
      for (final i in items)
        if (!suggestion(i) && !_seenAtOpen.contains(i.key) && !i.isUpcoming(now)) i
    ];
    final soon = [for (final i in items) if (!suggestion(i) && i.isUpcoming(now)) i]
      ..sort((a, b) => a.dateMs.compareTo(b.dateMs));
    final mightLike = [for (final i in items) if (suggestion(i)) i];
    final earlier = [
      for (final i in items)
        if (!suggestion(i) && _seenAtOpen.contains(i.key) && !i.isUpcoming(now)) i
    ];
    final kinds = {for (final i in s.items) i.kind};
    final follows = ref.watch(libraryProvider.select((l) =>
        l.subscribedArtists.length +
        l.likedAlbums.where((a) => a.recordType == 'podcast').length));

    return DynamicBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: SafeArea(
          bottom: false,
          child: RefreshIndicator(
            color: theme,
            backgroundColor: const Color(0xFF2A2A2A),
            onRefresh: _refresh,
            child: CustomScrollView(
              physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
              slivers: [
                SliverToBoxAdapter(child: _header(s, theme)),
                if (kinds.length > 1)
                  SliverToBoxAdapter(child: _filters(kinds, theme)),
                if (s.checking && s.items.isEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.all(40),
                      child: Center(child: CircularProgressIndicator(color: theme)),
                    ),
                  )
                else if (items.isEmpty)
                  SliverToBoxAdapter(child: _empty(follows == 0))
                else ...[
                  if (fresh.isNotEmpty) ..._section('New', fresh, theme, now, isNew: true),
                  if (soon.isNotEmpty) ..._section('Coming soon', soon, theme, now),
                  if (mightLike.isNotEmpty) ..._section('You might like', mightLike, theme, now),
                  if (earlier.isNotEmpty)
                    for (final (title, group) in _byWhen(earlier, now))
                      ..._section(title, group, theme, now),
                ],
                // Clears the mini-player and nav bar.
                const SliverToBoxAdapter(child: SizedBox(height: 180)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _header(WhatsNewState s, Color theme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Back',
            icon: const Icon(Icons.arrow_back, color: Colors.white),
            onPressed: () => Navigator.of(context).pop(),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text("What's New", style: AuvyTokens.pageTitle),
                Text(_checkedLine(s),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Colors.white.withValues(alpha: 0.55), fontSize: 12)),
              ],
            ),
          ),
          s.checking
              ? Padding(
                  padding: const EdgeInsets.all(14),
                  child: SizedBox(
                      width: 20, height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2, color: theme)),
                )
              : IconButton(
                  tooltip: 'Refresh',
                  icon: Icon(Icons.refresh_rounded, color: Colors.white.withValues(alpha: 0.8)),
                  onPressed: _refresh,
                ),
        ],
      ),
    );
  }

  /// "Checked 5 min ago · 9 artists · 2 podcasts".
  String _checkedLine(WhatsNewState s) {
    if (s.checking) return 'Checking…';
    if (s.lastCheckMs == 0) return 'Not checked yet';
    final ago = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(s.lastCheckMs));
    final when = ago.inMinutes < 1
        ? 'just now'
        : ago.inMinutes < 60
            ? '${ago.inMinutes} min ago'
            : ago.inHours < 24
                ? '${ago.inHours} h ago'
                : '${ago.inDays} d ago';
    String n(int count, String one) => '$count $one${count == 1 ? '' : 's'}';
    return 'Checked $when · ${n(s.artists, 'artist')} · ${n(s.podcasts, 'podcast')}';
  }

  Widget _filters(Set<WhatsNewKind> kinds, Color theme) {
    final options = [
      (_Filter.all, 'All'),
      if (kinds.contains(WhatsNewKind.release)) (_Filter.music, 'Music'),
      if (kinds.contains(WhatsNewKind.episode)) (_Filter.podcasts, 'Podcasts'),
      if (kinds.contains(WhatsNewKind.suggested)) (_Filter.suggested, 'You might like'),
      if (kinds.contains(WhatsNewKind.app) || kinds.contains(WhatsNewKind.madeForYou))
        (_Filter.auvy, 'For you'),
    ];
    return SizedBox(
      height: 52,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        children: [
          for (final (f, label) in options)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: AuvyPill(
                label: label,
                selected: _filter == f,
                accent: theme,
                onTap: () => setState(() => _filter = f),
              ),
            ),
        ],
      ),
    );
  }

  Widget _empty(bool followsNobody) {
    {
      // Flow's empty state: the icon on a large rounded tile, then the line.
      final tones = AccentTones.of(ref.read(themeProvider));
      return Padding(
        padding: const EdgeInsets.fromLTRB(32, 60, 32, 0),
        child: Column(
          children: [
            Container(
              width: 96,
              height: 96,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: tones.surfaceHigh,
                borderRadius: BorderRadius.circular(28),
              ),
              child: Icon(Icons.notifications_none_rounded,
                  size: 44, color: Colors.white.withValues(alpha: 0.7)),
            ),
            const SizedBox(height: 12),
            Text(
              followsNobody
                  ? 'Follow artists and podcasts, and their new releases show up here.'
                  : 'Nothing new from the artists and podcasts you follow in the last few weeks.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white.withValues(alpha: 0.7), fontSize: 16, height: 1.4),
            ),
          ],
        ),
      );
    }
  }

  /// Seen items in Flow's inbox groups: Today, Yesterday, Last week, Earlier.
  List<(String, List<WhatsNewItem>)> _byWhen(List<WhatsNewItem> items, DateTime now) {
    final today = DateTime(now.year, now.month, now.day);
    final groups = <String, List<WhatsNewItem>>{};
    for (final i in items) {
      final d = DateTime.fromMillisecondsSinceEpoch(i.dateMs);
      final days = today.difference(DateTime(d.year, d.month, d.day)).inDays;
      final key = days <= 0
          ? 'Today'
          : days == 1
              ? 'Yesterday'
              : days <= 6
                  ? 'Last week'
                  : 'Earlier';
      groups.putIfAbsent(key, () => []).add(i);
    }
    return [
      for (final k in const ['Today', 'Yesterday', 'Last week', 'Earlier'])
        if (groups[k] != null) (k, groups[k]!),
    ];
  }

  List<Widget> _section(String title, List<WhatsNewItem> items, Color theme, DateTime now,
      {bool isNew = false}) {
    {
      // Flow's inbox: one segmented surface per group, 12 in from the sides.
      return [
        SliverToBoxAdapter(child: HubTitle(title)),
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          sliver: SliverList.builder(
            itemCount: items.length,
            itemBuilder: (_, i) => _flowRow(items[i], theme, now, isNew, i, items.length),
          ),
        ),
      ];
    }
  }


  /// Flow's inbox row: a segment of the group's surface (16 outside, 4 inside,
  /// 2 between), the artwork, the title (bolder while new), and who and when
  /// under it, after a badge while new.
  Widget _flowRow(WhatsNewItem item, Color theme, DateTime now, bool isNew, int index, int count) {
    final scheme = AccentTones.of(theme).scheme;
    const outer = Radius.circular(16), inner = Radius.circular(4);
    final radius = BorderRadius.vertical(
      top: index == 0 ? outer : inner,
      bottom: index == count - 1 ? outer : inner,
    );
    final upcoming = item.isUpcoming(now);
    final meta = [
      if (item.source.isNotEmpty && item.kind != WhatsNewKind.app) item.source,
      if (item.label.isNotEmpty) item.label,
      _when(item, now, upcoming),
    ].join(' • ');
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Material(
        color: scheme.surfaceContainerHigh,
        borderRadius: radius,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _open(item),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Row(
              children: [
                SizedBox.square(
                  dimension: 56,
                  child: item.image.isNotEmpty
                      ? AuvyImage(path: item.image, width: 56, height: 56, borderRadius: 8, decodeWidth: 168)
                      : DecoratedBox(
                          decoration: BoxDecoration(
                              color: scheme.secondaryContainer, borderRadius: BorderRadius.circular(8)),
                          child: Icon(
                              item.kind == WhatsNewKind.app
                                  ? Icons.system_update_alt_rounded
                                  : Icons.notifications_outlined,
                              color: scheme.onSecondaryContainer),
                        ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Semantics(
                    value: isNew ? 'New' : null,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(item.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                color: scheme.onSurface,
                                fontSize: 16,
                                height: 1.25,
                                fontWeight: isNew ? FontWeight.w600 : FontWeight.w400)),
                        const SizedBox(height: 2),
                        Row(
                          children: [
                            if (isNew) ...[
                              Container(
                                width: 6,
                                height: 6,
                                decoration: BoxDecoration(color: scheme.primary, shape: BoxShape.circle),
                              ),
                              const SizedBox(width: 6),
                            ],
                            Expanded(
                              child: Text(meta,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      color: upcoming ? scheme.primary : scheme.onSurfaceVariant,
                                      fontSize: 14)),
                            ),
                          ],
                        ),
                        if (item.note.isNotEmpty)
                          Text(item.note,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: scheme.primary, fontSize: 12, fontWeight: FontWeight.w500)),
                      ],
                    ),
                  ),
                ),
                if (_opening == item.key) ...[
                  const SizedBox(width: 12),
                  SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2, color: scheme.primary)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _when(WhatsNewItem item, DateTime now, bool upcoming) {
    final d = DateTime.fromMillisecondsSinceEpoch(item.dateMs);
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(d.year, d.month, d.day);
    final days = day.difference(today).inDays;
    final date = MaterialLocalizations.of(context).formatShortMonthDay(d);
    if (upcoming) return 'Out ${_outOn(item, now)}';
    if (days == 0) return 'Today';
    if (days == -1) return 'Yesterday';
    if (days > -7) return '${-days} days ago';
    return date;
  }

  /// "tomorrow" or "Oct 16", for an upcoming release.
  String _outOn(WhatsNewItem item, DateTime now) {
    final d = DateTime.fromMillisecondsSinceEpoch(item.dateMs);
    final days = DateTime(d.year, d.month, d.day)
        .difference(DateTime(now.year, now.month, now.day))
        .inDays;
    return days <= 1 ? 'tomorrow' : MaterialLocalizations.of(context).formatShortMonthDay(d);
  }

  Future<void> _open(WhatsNewItem item) async {
    if (_opening != null) return;
    HapticService.light();
    final now = DateTime.now();
    switch (item.kind) {
      case WhatsNewKind.release:
      case WhatsNewKind.suggested:
        if (item.isUpcoming(now)) {
          AnimatedToast.message('${item.title} comes out ${_outOn(item, now)}');
          return;
        }
        setState(() => _opening = item.key);
        try {
          await _openRelease(item);
        } finally {
          if (mounted) setState(() => _opening = null);
        }
      case WhatsNewKind.episode:
        final show = ref
            .read(libraryProvider)
            .likedAlbums
            .where((a) => a.recordType == 'podcast' && a.id == item.target)
            .firstOrNull;
        if (show == null) {
          AnimatedToast.message("You don't follow ${item.source} any more");
          return;
        }
        AppNavigation.push(
            context,
            PodcastShowPage(
              show: PodcastShow(
                  collectionName: show.title,
                  artistName: show.artist,
                  artworkUrl: show.image,
                  feedUrl: show.id),
              themeColor: ref.read(themeProvider),
            ));
      case WhatsNewKind.app:
        if (item.key.startsWith('app:installed:')) {
          AppNavigation.push(context, const ChangelogPage());
        } else {
          await UpdaterService.checkForUpdates(context, ref.read(themeProvider),
              manualCheck: true);
        }
      case WhatsNewKind.madeForYou:
        final row = ref
            .read(libraryProvider)
            .allItems
            .where((i) => i.title == item.target)
            .firstOrNull;
        if (row == null) {
          AnimatedToast.message('That playlist is gone');
          return;
        }
        AppNavigation.push(context, PlaylistPage(libraryPlaylist: row),
            name: AppNavigation.playlistTag(row.title));
    }
  }

  /// A release is opened on YouTube Music: from the followed artist's page when
  /// it is listed there (the page is cached), else by searching for it.
  Future<void> _openRelease(WhatsNewItem item) => openWhatsNewRelease(context, ref, item);
}

/// Opens a release from What's New (also used by Home's New releases): the
/// artist's own entry for it when their page has it, else the best search hit.
Future<void> openWhatsNewRelease(BuildContext context, WidgetRef ref, WhatsNewItem item) async {
  final album = await _releaseOnArtistPage(ref, item);
  if (!context.mounted) return;
  if (album != null) {
    await AppNavigation.push(context, AlbumPage(album: album, artistName: item.source),
        name: AppNavigation.albumTag(album));
    return;
  }
  try {
    final search = ref.read(searchServiceProvider);
    final want = normalizeArtistName(item.title);
    final query = '${item.source} ${item.title}';
    // The release by its own title: a search's first hit can be another
    // record with a similar name (another soundtrack from the same composer).
    final albums = await search.search(query, 'album');
    if (!context.mounted) return;
    final match = albums.where((a) => normalizeArtistName(a.title) == want).firstOrNull;
    if (match != null) {
      final album = Album(
        id: match.id,
        title: match.title,
        image: match.image,
        releaseDate: match.releaseDate,
        recordType: 'album',
        subtitle: match.artist,
      );
      await AppNavigation.push(context, AlbumPage(album: album, artistName: item.source),
          name: AppNavigation.albumTag(album));
      return;
    }
    // A single: a track of that name, or one from a record of that name.
    final songs = await search.search(query, 'track');
    if (!context.mounted) return;
    final song = songs
        .where((s) =>
            normalizeArtistName(s.albumTitle) == want || normalizeArtistName(s.title) == want)
        .firstOrNull;
    if (song == null) {
      AnimatedToast.message("Couldn't find ${item.title} on YouTube Music");
      return;
    }
    final found = ContentMenus.buildAlbumForSong(song);
    await AppNavigation.push(
        context, AlbumPage(album: found, artistName: song.artist, fallbackTrack: song),
        name: AppNavigation.albumTag(found));
  } catch (_) {
    AnimatedToast.message("Couldn't open ${item.title}");
  }
}

/// The followed artist's own entry for a release, from their (cached) page,
/// or null when the page doesn't list it.
Future<Album?> _releaseOnArtistPage(WidgetRef ref, WhatsNewItem item) async {
  final want = normalizeArtistName(item.title);
  final artist = ref
      .read(libraryProvider)
      .subscribedArtists
      .where((a) => a.id == item.target || a.title == item.target)
      .firstOrNull;
  if (artist == null) return null;
  try {
    final data = await ref.read(artistProvider(artist.artistPageKey).future);
    return [...?data?.singles, ...?data?.albums]
        .where((a) => normalizeArtistName(a.title) == want)
        .firstOrNull;
  } catch (_) {
    return null;
  }
}

/// A release's tracks: its tracklist when the artist's page lists it, else
/// the best search match for it as a single track. Empty when neither is found.
Future<List<Song>> whatsNewReleaseTracks(WidgetRef ref, WhatsNewItem item) async {
  final search = ref.read(searchServiceProvider);
  try {
    final album = await _releaseOnArtistPage(ref, item);
    if (album != null) {
      final tracks = await search.getAlbumTracksSmart(album.id, album.title, item.source);
      if (tracks.isNotEmpty) return tracks;
    }
    final songs = await search.search('${item.source} ${item.title}', 'track');
    return songs.isEmpty ? const [] : [songs.first];
  } catch (_) {
    return const [];
  }
}

/// Home's New releases opened: every recent release's tracks in one list,
/// newest release first, as a mix opens (see SectionPage).
class NewReleasesPage extends ConsumerStatefulWidget {
  const NewReleasesPage({super.key, required this.releases});
  final List<WhatsNewItem> releases;

  @override
  ConsumerState<NewReleasesPage> createState() => _NewReleasesPageState();
}

class _NewReleasesPageState extends ConsumerState<NewReleasesPage> {
  late final Future<List<Song>> _songs = _load();

  Future<List<Song>> _load() async {
    final lists = await Future.wait([
      for (final r in widget.releases) whatsNewReleaseTracks(ref, r),
    ]);
    final seen = <String>{};
    return [
      for (final l in lists)
        for (final s in l)
          if (seen.add(s.id)) s
    ];
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Song>>(
      future: _songs,
      builder: (context, snap) {
        if (snap.connectionState == ConnectionState.done) {
          final songs = snap.data ?? const <Song>[];
          if (songs.isNotEmpty) return SectionPage(title: 'New releases', songs: songs);
        }
        final done = snap.connectionState == ConnectionState.done;
        return Scaffold(
          backgroundColor: AccentTones.of(ref.watch(themeProvider)).page,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            title: const Text('New releases'),
          ),
          body: Center(
            child: done
                ? const Text("Couldn't load the new releases",
                    style: TextStyle(color: Colors.white70))
                : const CircularProgressIndicator(),
          ),
        );
      },
    );
  }
}
