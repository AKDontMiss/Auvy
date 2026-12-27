import 'package:flutter/material.dart';
import 'package:auvy/presentation/desktop/desktop_wide.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/data/mood_shelf.dart';
import 'package:auvy/presentation/pages/playlist_page.dart';
import 'package:auvy/presentation/main_layout.dart';
import 'package:auvy/presentation/widgets/browse_hub_scaffold.dart';
import 'package:auvy/presentation/widgets/hub_kit.dart';
import 'package:auvy/providers/connectivity_provider.dart';
import 'package:auvy/providers/intelligence_provider.dart';
import 'package:auvy/presentation/widgets/flow_track_lanes.dart';
import 'package:auvy/providers/player_provider.dart';
import 'package:auvy/providers/search_provider.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/services/haptic_service.dart';

/// YouTube Music's mood and genre categories (`FEmusic_moods_and_genres`),
/// fetched once and kept for the session. Empty when they could not be
/// loaded; invalidating it tries again.
final moodCategoriesProvider = FutureProvider<List<Map<String, dynamic>>>((ref) async {
  if (ref.watch(connectivityProvider.select((c) => c.isOffline))) {
    return const [];
  }
  return ref.read(searchServiceProvider).getMoodCategories();
});

/// YouTube Music's own mood & genre browser, shown where the Search page has
/// nothing typed: its real categories, in its colours, each opening its curated
/// playlists. Two picks for right now (the time of day and the day of the
/// week), the genres the listener actually plays, then YouTube's own sections
/// ("Moods & moments", "Genres", …) as tiles.
///
/// Slivers, for the Search page's scroll view.
class MoodsBrowse extends ConsumerWidget with DesktopWidePage {
  const MoodsBrowse({super.key});

  /// YouTube ships an ARGB int; darkened a little so white text stays readable.
  static Color? _color(Map<String, dynamic> cat) {
    final raw = cat['color'];
    if (raw is! int) return null;
    return Color.alphaBlend(Colors.black.withValues(alpha: 0.2), Color(raw));
  }

  /// [withPreview]: show covers from inside it. Only for the highlighted tiles
  /// at the top: the preview is the category's own page (which opening it then
  /// reuses), and fetching all ~70 would cost megabytes.
  static HubTile _tile(BuildContext context, WidgetRef ref, Map<String, dynamic> cat,
      {bool withPreview = false}) {
    final title = cat['title'].toString();
    final browseId = cat['browseId'].toString();
    final params = (cat['params'] ?? '').toString();
    return HubTile(
      title,
      () => Navigator.push(
        context,
        MainLayout.smoothRoute(_MoodCategoryPage(title: title, browseId: browseId, params: params)),
      ),
      color: _color(cat),
      preview: !withPreview
          ? null
          : () async {
              final shelves =
                  await ref.read(searchServiceProvider).getMoodCategoryShelves(browseId, params);
              return [
                for (final shelf in shelves)
                  for (final item in shelf.items.take(2)) item.image
              ].take(2).toList();
            },
      previewKey: 'mood:$browseId:$params',
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(moodCategoriesProvider);
    final cats = async.asData?.value;
    if (async.isLoading && cats == null) {
      return const SliverToBoxAdapter(child: HubRowsSkeleton(rows: 4));
    }
    if (cats == null || cats.isEmpty) {
      return SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.only(top: 40),
          child: BrowseHubStatus(
            icon: Icons.cloud_off_rounded,
            title: "Couldn't load moods and genres",
            subtitle: 'Check your connection and try again.',
            actionLabel: 'Retry',
            onAction: () => ref.invalidate(moodCategoriesProvider),
          ),
        ),
      );
    }

    final intel = ref.read(intelligenceProvider.notifier);
    final state = ref.read(intelligenceProvider);
    String norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    // The categories named like [names] (genres, loosely compared), best first.
    List<Map<String, dynamic>> matching(Iterable<String> names, int limit,
        {Set<Map<String, dynamic>> skip = const {}}) {
      final out = <Map<String, dynamic>>[];
      for (final name in names) {
        final key = norm(name);
        if (key.length < 3) continue;
        final hit = cats.where((c) {
          final t = norm(c['title'].toString());
          return (t == key || t.contains(key) || key.contains(t)) &&
              !out.contains(c) && !skip.contains(c);
        }).firstOrNull;
        if (hit != null) out.add(hit);
        if (out.length == limit) break;
      }
      return out;
    }

    // Right now: what the listener plays more than usual in this part of the
    // week (artists and genres, from the day-part signature), as genres.
    final signature = [for (final e in intel.dayPartSignature(limit: 30)) e['name'] as String];
    final nowGenres = <String>[
      for (final name in signature) ...[
        name,
        ...(state.artistGenres[name] ?? state.artistGenres[name.toLowerCase()] ?? const <String>[]),
      ]
    ];
    var picks = matching(nowGenres, 2);
    final caption = 'For ${intel.dayPartLabel()}';
    // Not enough history yet: YouTube's own first moods.
    if (picks.length < 2) {
      final moods = cats.where((c) =>
          (c['section'] ?? '').toString().toLowerCase().contains('mood') && !picks.contains(c));
      picks = [...picks, ...moods].take(2).toList();
    }

    // Your genres: the genres the listener plays most, overall.
    final affinities = state.genreAffinities.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final yours = matching([for (final g in affinities.take(12)) g.key], 6, skip: picks.toSet());

    // YouTube's sections, in its order.
    final sections = <String, List<Map<String, dynamic>>>{};
    for (final c in cats) {
      sections.putIfAbsent((c['section'] ?? 'More').toString(), () => []).add(c);
    }

    return SliverMainAxisGroup(
      slivers: [
        if (picks.isNotEmpty) ...[
          SliverToBoxAdapter(child: HubTitle(caption)),
          HubCategoryGrid(
              aspectRatio: 1.45,
              tiles: [for (final c in picks) _tile(context, ref, c, withPreview: true)]),
        ],
        if (yours.isNotEmpty) ...[
          const SliverToBoxAdapter(child: HubTitle('Your genres')),
          HubCategoryGrid(tiles: [for (final c in yours) _tile(context, ref, c, withPreview: true)]),
        ],
        for (final e in sections.entries) ...[
          SliverToBoxAdapter(child: HubTitle(e.key)),
          HubCategoryGrid(tiles: [for (final c in e.value) _tile(context, ref, c)]),
        ],
      ],
    );
  }
}

/// The playlists inside one mood/genre category.
class _MoodCategoryPage extends ConsumerStatefulWidget with DesktopWidePage {
  final String title;
  final String browseId;
  final String params;
  const _MoodCategoryPage(
      {required this.title, required this.browseId, required this.params});

  @override
  ConsumerState<_MoodCategoryPage> createState() => _MoodCategoryPageState();
}


class _MoodCategoryPageState extends ConsumerState<_MoodCategoryPage> {
  List<MoodShelf>? _shelves;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (_failed) setState(() => _failed = false);
    if (ref.read(connectivityProvider).isOffline) {
      if (mounted) setState(() => _failed = true);
      return;
    }
    try {
      final s = await ref.read(searchServiceProvider).getMoodCategoryShelves(
          widget.browseId, widget.params,
          rethrowErrors: true);
      if (!mounted) return;
      setState(() => _shelves = s);
    } catch (_) {
      if (!mounted) return;
      setState(() => _failed = true);
    }
  }

  /// Flow's browse page (YouTubeBrowseScreen): the small top bar, then each
  /// shelf of only songs as track lanes and any other shelf as a row of
  /// cards; a shimmer while loading, Retry when it could not load.
  @override
  Widget build(BuildContext context) {
    final theme = ref.watch(themeProvider);
    final shelves = _shelves;

    final Widget body;
    if (_failed && shelves == null) {
      body = Center(
        child: BrowseHubStatus(
          icon: Icons.cloud_off_rounded,
          title: "Couldn't load ${widget.title}",
          subtitle: 'Check your connection and try again.',
          actionLabel: 'Retry',
          onAction: _load,
        ),
      );
    } else if (shelves == null) {
      body = ListView(
        padding: const EdgeInsets.only(bottom: 140),
        children: const [
          HubRailSkeleton(title: '', size: 140),
          HubRailSkeleton(title: '', size: 140),
          HubRailSkeleton(title: '', size: 140),
        ],
      );
    } else if (shelves.isEmpty) {
      body = const Center(
        child: BrowseHubStatus(icon: Icons.queue_music_rounded, title: 'Nothing here right now'),
      );
    } else {
      body = ListView.builder(
        padding: const EdgeInsets.only(bottom: 140),
        itemCount: shelves.length,
        itemBuilder: (context, i) {
          final shelf = shelves[i];
          if (shelf.items.isEmpty) return const SizedBox.shrink();
          if (shelf.items.every((e) => e.isTrack)) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                HubTitle(shelf.title, accent: theme),
                FlowTrackLanes(
                  key: PageStorageKey('mood-lane-$i'),
                  songs: [for (final e in shelf.items) e.song!],
                  onTap: (song, _) {
                    final hit = shelf.items
                        .where((e) => e.song?.id == song.id)
                        .firstOrNull;
                    if (hit != null) _openItem(shelf, hit);
                  },
                ),
              ],
            );
          }
          return HubRail(
            title: shelf.title,
            accent: theme,
            size: 140,
            items: [
              for (final item in shelf.items)
                HubRailItem(
                  art: hubArt(item.image, size: 140),
                  title: item.title,
                  subtitle: item.subtitle.isNotEmpty
                      ? item.subtitle
                      : (item.isTrack ? 'Track' : item.isAlbum ? 'Album' : 'Playlist'),
                  onTap: () => _openItem(shelf, item),
                ),
            ],
          );
        },
      );
    }

    return HubListPage(title: widget.title, body: body);
  }

  /// What a tap on an entry does.
  ///
  /// One place, so the behaviour cannot differ between the layouts that draw
  /// an entry — duplicating it is how one of them ends up queueing the wrong
  /// thing.
  void _openItem(MoodShelf shelf, MoodItem item) {
    HapticService.selection();
    if (item.isTrack) {
      // Queue the shelf's OTHER TRACKS behind it — tracks only, so a mixed
      // shelf can never put a playlist entry into the play queue.
      final queue =
          shelf.items.where((e) => e.isTrack).map((e) => e.song!).toList();
      final tapped = item.song!;
      final idx = queue.indexWhere((s) => s.id == tapped.id);
      ref.read(playerProvider.notifier).playSong(
            tapped,
            newQueue: queue,
            index: idx >= 0 ? idx : 0,
            source: 'Moods & genres',
            locationName: shelf.title,
          );
      return;
    }
    // A playlist or album OPENS rather than playing, so the listener can see
    // what is in it before committing to it.
    Navigator.push(
      context,
      MainLayout.smoothRoute(PlaylistPage(
        externalId: item.id,
        externalTitle: item.title,
        externalImage: item.image,
        externalSubtitle: item.subtitle,
        isAlbumView: item.isAlbum,
      )),
    );
  }
}
