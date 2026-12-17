import 'dart:async';

import 'package:flutter/material.dart';
import 'package:auvy/presentation/desktop/desktop_hover.dart';
import 'package:auvy/presentation/desktop/desktop_shell.dart';
import 'package:auvy/presentation/desktop/desktop_wide.dart';
import 'package:auvy/presentation/widgets/hub_kit.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:auvy/presentation/theme/auvy_tokens.dart';
import 'package:auvy/presentation/widgets/auvy_pill.dart';
import 'package:auvy/presentation/widgets/interactive_pressable.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:auvy/core/app_navigation.dart';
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
import 'package:auvy/services/listening_policy.dart';
import 'package:auvy/services/updater_service.dart';

enum _Filter { all, music, podcasts, suggested, auvy }

/// The feed behind the bell on Home: new releases from followed artists, new
/// episodes of followed podcasts, Auvy updates and what was made for you.
/// Newest first, with what is new since the last visit on top (it stays marked
/// until the page is left), upcoming releases next, "You might like" (releases
/// from artists not followed that fit the listener's taste), then the rest.
/// Items stay 30 days; nothing is cleared by reading it.
class WhatsNewPage extends ConsumerStatefulWidget with DesktopWidePage {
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
    // The alerts are this page's feature: the first visit asks the system
    // (its own prompt), never the app's launch.
    if (ref.read(whatsNewProvider).notify == null) {
      _notifier.enableNotifications(openSettingsIfDenied: false);
    } else {
      _notifier.refreshPermission();
    }
  }

  @override
  void dispose() {
    _autoRefresh?.cancel();
    // Defer provider mutation out of dispose()/finalizeTree() so watching
    // widgets (like Home's bell badge) are never marked dirty while tree-locked.
    Future.microtask(_notifier.markAllSeen);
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
    final computer = DesktopShell.computer(context);
    if (computer) {
      return [
        SliverToBoxAdapter(child: HubTitle(title)),
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          sliver: DesktopShell.rowsSliver(
            context,
            itemCount: items.length,
            itemBuilder: (_, i) => _flowRow(
              items[i],
              theme,
              now,
              isNew,
              i,
              items.length,
              standaloneCard: true,
            ),
          ),
        ),
      ];
    }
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


  /// Flow's inbox row: a segment of the group's surface (16 outside, 4 inside,
  /// 2 between), the artwork, the title (bolder while new), and who and when
  /// under it, after a badge while new. On a computer each item is its own
  /// rounded card so rows lay out side by side across the window.
  Widget _flowRow(WhatsNewItem item, Color theme, DateTime now, bool isNew, int index, int count,
      {bool standaloneCard = false}) {
    final scheme = AccentTones.of(theme).scheme;
    const outer = Radius.circular(16), inner = Radius.circular(4);
    final radius = standaloneCard
        ? BorderRadius.circular(16)
        : BorderRadius.vertical(
            top: index == 0 ? outer : inner,
            bottom: index == count - 1 ? outer : inner,
          );
    final upcoming = item.isUpcoming(now);
    final meta = [
      if (item.source.isNotEmpty && item.kind != WhatsNewKind.app) item.source,
      if (item.label.isNotEmpty) item.label,
      _when(item, now, upcoming),
    ].join(' • ');
    final card = Material(
      color: scheme.surfaceContainerHigh,
      borderRadius: radius,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        hoverColor: standaloneCard ? Colors.transparent : null,
        highlightColor: standaloneCard ? Colors.transparent : null,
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
    );
    return Padding(
      padding: EdgeInsets.only(bottom: standaloneCard ? 8 : 2),
      child: standaloneCard
          ? StreamexRowHover(borderRadius: BorderRadius.circular(16), child: card)
          : card,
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
    // Exact first; then the title without its bracketed parts, by an entry that
    // credits the artist. Apple and YouTube decorate titles differently: Apple's
    // "My Only Vice [From GTAVI: Original Score]" is YouTube's "My Only Vice
    // (feat. The Weeknd)", so an exact comparison never found it.
    final loose = releaseTitleKey(item.title);
    bool credits(String artists) =>
        normalizeArtistName(artists).contains(normalizeArtistName(leadArtist(item.source)));
    final match = albums.where((a) => normalizeArtistName(a.title) == want).firstOrNull ??
        albums
            .where((a) => releaseTitleKey(a.title) == loose && credits(a.artist))
            .firstOrNull;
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
            .firstOrNull ??
        songs
            .where((s) =>
                (releaseTitleKey(s.title) == loose || releaseTitleKey(s.albumTitle) == loose) &&
                credits(s.artist))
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
    final releases = [...?data?.singles, ...?data?.albums, ...?data?.liveAlbums];
    // Exact, else without bracketed decorations (see releaseTitleKey); safe
    // loosely here, as these are this artist's own releases.
    final loose = releaseTitleKey(item.title);
    return releases.where((a) => normalizeArtistName(a.title) == want).firstOrNull ??
        releases.where((a) => releaseTitleKey(a.title) == loose).firstOrNull;
  } catch (_) {
    return null;
  }
}

enum _ReleaseFilter { all, albums, singles }

/// Home's New releases opened: every recent release shown as its own album,
/// EP or single card (newest first) rather than flattened into individual
/// tracks. Tapping a release opens its AlbumPage.
class NewReleasesPage extends ConsumerStatefulWidget with DesktopWidePage {
  const NewReleasesPage({super.key, required this.releases});
  final List<WhatsNewItem> releases;

  @override
  ConsumerState<NewReleasesPage> createState() => _NewReleasesPageState();
}

class _NewReleasesPageState extends ConsumerState<NewReleasesPage> {
  _ReleaseFilter _filter = _ReleaseFilter.all;
  String? _opening;

  static bool _isAlbum(WhatsNewItem r) => r.label.toLowerCase() == 'album';

  String _dateLabel(BuildContext context, WhatsNewItem item, DateTime now) {
    if (item.dateMs <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(item.dateMs);
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(d.year, d.month, d.day);
    final days = day.difference(today).inDays;
    if (days == 0) return 'Today';
    if (days == -1) return 'Yesterday';
    if (days < 0 && days > -7) return '${-days} days ago';
    return MaterialLocalizations.of(context).formatShortMonthDay(d);
  }

  Future<void> _open(WhatsNewItem release) async {
    if (_opening != null) return;
    HapticService.light();
    setState(() => _opening = release.key);
    try {
      await openWhatsNewRelease(context, ref, release);
    } finally {
      if (mounted) setState(() => _opening = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final accent = ref.watch(themeProvider);
    final seen = ref.watch(whatsNewProvider.select((s) => s.seen));
    final computer = DesktopShell.computer(context);
    final now = DateTime.now();

    final hasAlbums = widget.releases.any(_isAlbum);
    final hasSingles = widget.releases.any((r) => !_isAlbum(r));
    final showFilters = hasAlbums && hasSingles;
    final activeFilter = showFilters ? _filter : _ReleaseFilter.all;

    final visible = switch (activeFilter) {
      _ReleaseFilter.all => widget.releases,
      _ReleaseFilter.albums => widget.releases.where(_isAlbum).toList(),
      _ReleaseFilter.singles => widget.releases.where((r) => !_isAlbum(r)).toList(),
    };

    final count = visible.length;
    final subtitle = switch (activeFilter) {
      _ReleaseFilter.all => '$count ${count == 1 ? 'release' : 'releases'}',
      _ReleaseFilter.albums => '$count ${count == 1 ? 'album' : 'albums'}',
      _ReleaseFilter.singles => '$count ${count == 1 ? 'single or EP' : 'singles & EPs'}',
    };

    final textScale = MediaQuery.textScalerOf(context).scale(1.0).clamp(1.0, 1.5);
    final horizontalPad = computer ? 24.0 : 16.0;
    final crossSpacing = computer ? 18.0 : 14.0;
    final mainSpacing = computer ? 22.0 : 18.0;

    return DynamicBackground(
      child: HubListPage(
        title: 'New releases',
        subtitle: subtitle,
        body: visible.isEmpty
            ? const Center(
                child: Padding(
                  padding: EdgeInsets.all(32),
                  child: Text(
                    'No new releases yet',
                    style: TextStyle(color: AuvyTokens.textSecondary, fontSize: AuvyTokens.fontMd),
                  ),
                ),
              )
            : LayoutBuilder(
                builder: (context, constraints) {
                  final width = constraints.maxWidth;
                  final cols = computer
                      ? (width / 184).floor().clamp(3, 7)
                      : (width / 172).floor().clamp(2, 4);
                  final tileWidth =
                      ((width - horizontalPad * 2 - crossSpacing * (cols - 1)) / cols)
                          .clamp(96.0, 280.0);
                  final textAllowance = 74.0 * textScale;

                  return CustomScrollView(
                    physics: const BouncingScrollPhysics(
                      parent: AlwaysScrollableScrollPhysics(),
                    ),
                    slivers: [
                      if (showFilters)
                        SliverToBoxAdapter(
                          child: SizedBox(
                            height: 52,
                            child: ListView(
                              scrollDirection: Axis.horizontal,
                              padding: EdgeInsets.symmetric(
                                horizontal: horizontalPad,
                                vertical: 8,
                              ),
                              children: [
                                for (final (f, label) in const [
                                  (_ReleaseFilter.all, 'All'),
                                  (_ReleaseFilter.albums, 'Albums'),
                                  (_ReleaseFilter.singles, 'Singles & EPs'),
                                ])
                                  Padding(
                                    padding: const EdgeInsets.only(right: 8),
                                    child: AuvyPill(
                                      label: label,
                                      selected: activeFilter == f,
                                      accent: accent,
                                      onTap: () => setState(() => _filter = f),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          horizontalPad,
                          showFilters ? 10 : 14,
                          horizontalPad,
                          computer ? 120 : 180,
                        ),
                        sliver: SliverGrid(
                          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: cols,
                            crossAxisSpacing: crossSpacing,
                            mainAxisSpacing: mainSpacing,
                            mainAxisExtent: tileWidth + textAllowance,
                          ),
                          delegate: SliverChildBuilderDelegate(
                            (context, index) {
                              final r = visible[index];
                              final date = _dateLabel(context, r, now);
                              final meta = [
                                if (r.source.isNotEmpty) r.source,
                                if (r.label.isNotEmpty) r.label,
                              ].join(' • ');
                              return _NewReleaseGridTile(
                                release: r,
                                meta: meta,
                                date: date,
                                size: tileWidth,
                                accent: accent,
                                unseen: !seen.contains(r.key),
                                loading: _opening == r.key,
                                onTap: () => _open(r),
                              );
                            },
                            childCount: visible.length,
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
      ),
    );
  }
}

class _NewReleaseGridTile extends StatelessWidget {
  const _NewReleaseGridTile({
    required this.release,
    required this.meta,
    required this.date,
    required this.size,
    required this.accent,
    required this.unseen,
    required this.loading,
    required this.onTap,
  });

  final WhatsNewItem release;
  final String meta;
  final String date;
  final double size;
  final Color accent;
  final bool unseen;
  final bool loading;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final art = AuvyImage(
      path: release.image,
      width: size,
      height: size,
      borderRadius: 16,
      decodeWidth: (size * 2.2).round(),
    );
    return DesktopHover(
      builder: (context, hovered) => InteractivePressable(
        scaleDown: 0.96,
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                SizedBox(
                  width: size,
                  height: size,
                  child: StreamexArtworkHover(
                    hovered: hovered,
                    artwork: art,
                    borderRadius: 16,
                    width: size,
                    height: size,
                  ),
                ),
                if (loading)
                  Positioned.fill(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(
                        ListeningPolicy.roundArtwork(16),
                      ),
                      child: ColoredBox(
                        color: Colors.black54,
                        child: Center(
                          child: SizedBox(
                            width: 24,
                            height: 24,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.2,
                              color: accent,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                if (unseen)
                  Positioned(
                    right: -3,
                    top: -3,
                    child: Container(
                      width: 14,
                      height: 14,
                      decoration: BoxDecoration(
                        color: accent,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.black, width: 2),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              release.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: AuvyTokens.fontLg,
                fontWeight: FontWeight.w500,
              ),
            ),
            if (meta.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(
                meta,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: AuvyTokens.textSecondary,
                  fontSize: AuvyTokens.fontMd,
                ),
              ),
            ],
            if (date.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(
                date,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: AuvyTokens.textMuted,
                  fontSize: AuvyTokens.fontXs,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
