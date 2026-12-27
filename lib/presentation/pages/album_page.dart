import 'package:auvy/services/listening_policy.dart';
import 'package:auvy/providers/keep_for.dart';
import 'package:auvy/presentation/widgets/flow_menu.dart';
import 'package:auvy/presentation/widgets/collection_menu_rows.dart';
import 'package:auvy/presentation/desktop/desktop_wide.dart';
import 'package:auvy/presentation/widgets/flow_motion.dart';
import 'package:auvy/providers/view_count_provider.dart';
import 'package:flutter/material.dart';
import 'package:auvy/logic/song_details_completion.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:auvy/presentation/widgets/flow_row_surface.dart';
import 'package:auvy/presentation/widgets/header_metrics.dart';
import 'package:auvy/services/search_service.dart';
import 'package:auvy/presentation/widgets/add_to_playlist_sheet.dart';
import 'package:auvy/presentation/widgets/dynamic_background.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/presentation/widgets/swipe_action_tile.dart';
import 'package:auvy/data/artist_model.dart';
import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/presentation/widgets/explicit_badge.dart';
import 'package:auvy/providers/library_provider.dart';
import 'package:auvy/providers/player_provider.dart';
import 'package:auvy/providers/listen_together_provider.dart';
import 'package:auvy/providers/search_provider.dart'; 
import 'package:auvy/core/app_navigation.dart';
// For smoothRoute — the app's standard page transition, used by every other
// page-to-page navigation (see AppNavigation.push).
import 'package:auvy/presentation/main_layout.dart';
import 'package:auvy/providers/theme_provider.dart'; 
import 'package:auvy/services/haptic_service.dart';
import 'package:auvy/core/app_colors.dart';
import 'package:auvy/presentation/widgets/share_postcard.dart';
import 'package:auvy/presentation/pages/artist_page.dart';
import 'package:auvy/services/page_cache_service.dart';
import 'package:auvy/presentation/widgets/now_playing_row.dart';
import 'package:auvy/logic/audio_cache_manager.dart';
import 'package:auvy/logic/download_folder_adoption.dart';
import 'package:auvy/presentation/widgets/auvy_image.dart';
import 'package:auvy/presentation/widgets/track_download_overlay.dart'; 
import 'package:auvy/presentation/widgets/animated_toast.dart';
import 'package:auvy/providers/connectivity_provider.dart';
import 'package:auvy/presentation/widgets/queue_fly_overlay.dart';
import 'package:auvy/providers/recent_playlists_provider.dart';
import 'package:auvy/providers/conform_provider.dart';
import 'package:auvy/presentation/widgets/content_menus.dart';
import 'package:auvy/providers/download_provider.dart';
import 'package:auvy/presentation/widgets/fullscreen_artwork.dart';
import 'package:auvy/presentation/widgets/page_skeletons.dart';
import 'package:auvy/providers/density_provider.dart';
import 'package:auvy/presentation/desktop/desktop_hover.dart';
import 'package:auvy/presentation/desktop/desktop_shell.dart';
import 'package:auvy/presentation/desktop/desktop_tokens.dart';

/// Identifies which album to load. Carries the title and artist so the album
/// can be resolved by name when the id isn't a real browse id, and an
/// isSingle flag so genuine singles just show their track.
class AlbumQuery {
  final String id;
  final String title;
  final String artist;
  final bool isSingle;
  // The track this album was opened FROM (when navigated via a song). Lets the
  // resolver verify the opened album actually contains that track and re-resolve
  // if it doesn't — fixes a collab track (e.g. "Real Nigga", Metro Boomin & 21
  // Savage) opening a DIFFERENT album the same two artists appear on.
  final String expectTrackTitle;
  const AlbumQuery(this.id, this.title, this.artist, this.isSingle,
      {this.expectTrackTitle = ''});

  // Cache key: a real browse id, otherwise a name-based key. The 'nm2' prefix
  // retires older name-keyed entries that could hold a wrongly resolved album.
  // When opened from a track, the expected title is appended so a re-resolved
  // tracklist can't overwrite the entry another track shares.
  String get cacheKey {
    return expectTrackTitle.isEmpty
        ? sharedCacheKey
        : '$sharedCacheKey|t:${expectTrackTitle.toLowerCase().trim()}';
  }

  /// The album-wide key, without the entry track appended.
  ///
  /// With only the per-track key, every track of an album produced its own
  /// cache entry and its own fetch. The tracklist is therefore also stored
  /// under this shared key, but a reader may only use that copy once it has
  /// confirmed it contains the track it came from (see [containsExpectedTrack]),
  /// because the resolver can re-resolve per track.
  String get sharedCacheKey => (id.length > 11 && id != 'null')
      ? id
      : 'nm2:${title.toLowerCase()}:${artist.toLowerCase()}';

  /// Does [tracks] actually contain the track this album was opened from?
  ///
  /// The proof that lets an album-wide cache entry be reused. Compared on the
  /// normalised title, because that is all the caller has at this point — the id
  /// of a row is not yet known to be the same edition.
  bool containsExpectedTrack(List<Song> tracks) {
    final want = expectTrackTitle.toLowerCase().trim();
    if (want.isEmpty) return true;
    return tracks.any((t) => t.title.toLowerCase().trim() == want);
  }

  @override
  bool operator ==(Object o) =>
      o is AlbumQuery && o.id == id && o.title == title && o.artist == artist &&
      o.isSingle == isSingle && o.expectTrackTitle == expectTrackTitle;
  @override
  int get hashCode => Object.hash(id, title, artist, isSingle, expectTrackTitle);
}

bool _albumTrackDownloadedOnDisk(Song song, AudioCacheManager cache) {
  if (cache.isExplicitlyDownloaded(song.id) &&
      cache.downloadedFileExists(song.id)) {
    return true;
  }
  for (final twinId in SearchService.knownTwinIds(song.id)) {
    if (cache.isExplicitlyDownloaded(twinId) &&
        cache.downloadedFileExists(twinId)) {
      return true;
    }
  }
  return false;
}

List<Song>? _savedLibraryAlbumTracks(Ref ref, String title) {
  final map = ref.read(libraryProvider).playlistSongs;
  final direct = map[title];
  if (direct != null && direct.isNotEmpty) return direct;
  final lower = title.trim().toLowerCase();
  for (final e in map.entries) {
    if (e.key.trim().toLowerCase() == lower && e.value.isNotEmpty) {
      return e.value;
    }
  }
  return null;
}

/// [_fetchAlbumTracks], with each track whose downloaded copy has another id
/// (a file copied in by hand) pointed at that copy. See [withDownloadedTwins].
final albumTracksProvider = FutureProvider.autoDispose.family<List<Song>, AlbumQuery>((ref, q) async {
  keepFor(ref, kPageKeepAlive);
  final tracks = await _fetchAlbumTracks(ref, q);
  final cache = AudioCacheManager();
  return withDownloadedTwins(tracks, _savedLibraryAlbumTracks(ref, q.title),
      onDisk: (id) =>
          cache.isExplicitlyDownloaded(id) && cache.downloadedFileExists(id));
});

Future<List<Song>> _fetchAlbumTracks(Ref ref, AlbumQuery q) async {
  final service = ref.read(searchServiceProvider);
  final cacheService = PageCacheService();
  // Watch connectivity so opening an album offline doesn't permanently cache
  // an empty/stale result once the user goes back online.
  final offline = ref.watch(connectivityProvider.select((c) => c.isOffline));

  //  CACHE: Try loading from cache first (keyed so resolved-by-name albums stick).
  //  Offline, a stale entry beats the guaranteed network failure.
  final cachedTracks = await cacheService.getCachedAlbumTracks(q.cacheKey, allowStale: offline);
  if (cachedTracks != null && cachedTracks.isNotEmpty) {
    return cachedTracks;
  }

  // Nothing under this track's own key → try the ALBUM-WIDE copy another track
  // already fetched, and use it only if it proves it holds this track. That is
  // what stops the same album being downloaded once per song you enter it from,
  // without ever serving a re-resolved album to a track it does not contain.
  // See AlbumQuery.sharedCacheKey.
  if (q.sharedCacheKey != q.cacheKey) {
    final shared = await cacheService.getCachedAlbumTracks(q.sharedCacheKey,
        allowStale: offline);
    if (shared != null && shared.isNotEmpty && q.containsExpectedTrack(shared)) {
      return shared;
    }
  }

  // Offline: serve saved/downloaded album tracks from the library (never hit
  // network in Manual Offline Mode or when disconnected).
  if (offline) {
    final saved = _savedLibraryAlbumTracks(ref, q.title);
    if (saved != null && saved.isNotEmpty) return saved;
    return const [];
  }

  print("Fetching fresh album tracks for ${q.title} (id=${q.id}, single=${q.isSingle})");
  final List<Song> tracks;
  try {
    tracks = await service.getAlbumTracksSmart(q.id, q.title, q.artist,
        isSingle: q.isSingle, expectTrackTitle: q.expectTrackTitle);
  } catch (e) {
    // Failed fetch (offline / flaky network): any cached copy or saved library
    // snapshot beats the error page.
    final stale = await cacheService.getCachedAlbumTracks(q.cacheKey, allowStale: true);
    if (stale != null && stale.isNotEmpty) {
      print("Album fetch failed, serving stale cache for ${q.title}");
      return stale;
    }
    final saved = _savedLibraryAlbumTracks(ref, q.title);
    if (saved != null && saved.isNotEmpty) {
      print("Album fetch failed, serving saved library tracks for ${q.title}");
      return saved;
    }
    rethrow;
  }

  if (tracks.isEmpty) {
    final saved = _savedLibraryAlbumTracks(ref, q.title);
    if (saved != null && saved.isNotEmpty) return saved;
  }

  if (tracks.isNotEmpty) {
    await cacheService.cacheAlbumTracks(q.cacheKey, tracks);
    // Also store it album-wide so the NEXT track of this album finds it instead
    // of refetching the identical list. Written second and read with a
    // containment check, so a re-resolved album cannot be handed to a track it
    // does not contain. See AlbumQuery.sharedCacheKey.
    if (q.sharedCacheKey != q.cacheKey) {
      await cacheService.cacheAlbumTracks(q.sharedCacheKey, tracks);
    }
  }
  return tracks;
}

/// Other editions of the album being viewed (e.g. the deluxe beside the
/// standard).
///
/// [SearchService.getAlbumOtherVersions] re-reads the same cached browse
/// response the tracklist came from, so this costs no extra request. It shares
/// the tracklist's persistent cache and TTL, so both parts of the page load
/// together.
final albumOtherVersionsProvider =
    FutureProvider.autoDispose.family<List<Album>, String>((ref, albumId) async {
  keepFor(ref, kPageKeepAlive);
  if (albumId.isEmpty) return const [];
  final cacheService = PageCacheService();
  final offline = ref.watch(connectivityProvider.select((c) => c.isOffline));
  final key = 'album_versions:$albumId';

  final cached = await cacheService.getCachedSection(key, allowStale: offline);
  if (cached is List) {
    return cached
        .whereType<Map>()
        .map((m) => Album.fromMap(Map<String, dynamic>.from(m)))
        .toList();
  }
  if (offline) return const [];

  try {
    final versions =
        await ref.read(searchServiceProvider).getAlbumOtherVersions(albumId);
    // Cached even when EMPTY — "this album has no other editions" is a real
    // answer, and not storing it meant re-asking on every single open.
    await cacheService.cacheSection(
        key, versions.map((a) => a.toMap()).toList());
    return versions;
  } catch (_) {
    final stale = await cacheService.getCachedSection(key, allowStale: true);
    if (stale is List) {
      return stale
          .whereType<Map>()
          .map((m) => Album.fromMap(Map<String, dynamic>.from(m)))
          .toList();
    }
    // A missing extras section must never break the page it sits on.
    return const [];
  }
});

class AlbumPage extends ConsumerStatefulWidget with DesktopWidePage {
  final Album album;
  final String artistName;
  // When this "album" is actually a single (no real album browse id, so the
  // track list comes back empty), fall back to showing this originating track
  // instead of a broken "0 songs" page.
  final Song? fallbackTrack;

  /// Start this track as soon as the album resolves.
  ///
  /// Set when arriving from a "song found" notification. It waits for the
  /// album's tracks so the track plays with the rest of the album queued,
  /// exactly as if its row had been tapped.
  final Song? autoplayTrack;

  const AlbumPage(
      {super.key,
      required this.album,
      required this.artistName,
      this.fallbackTrack,
      this.autoplayTrack});

  @override
  ConsumerState<AlbumPage> createState() => _AlbumPageState();
}

class _AlbumPageState extends ConsumerState<AlbumPage> {
  /// Makes the autoplay one-shot: build() runs on every provider tick, and
  /// without this the track would restart on each rebuild.
  bool _autoplayDone = false;

  @override
  void initState() {
    super.initState();
    // Opening an album doesn't mark it "recently played"; only playing a track
    // from it does (see _recordPlayFromAlbum). This keeps merely-browsed albums
    // out of the Home mosaic.
  }

  /// Start [AlbumPage.autoplayTrack] once, as soon as the album has tracks.
  ///
  /// Matched by id, then by title: the notification looks the song up by text,
  /// so it may be a different upload of the same recording than the album's.
  ///
  /// Deferred to after the frame, because this is called from build.
  void _maybeAutoplay(List<Song>? tracks) {
    if (_autoplayDone) return;
    final want = widget.autoplayTrack;
    if (want == null) {
      _autoplayDone = true;
      return;
    }
    if (tracks == null || tracks.isEmpty) return; // still resolving
    _autoplayDone = true;

    final wantTitle = want.title.trim().toLowerCase();
    var index = tracks.indexWhere((t) => t.id == want.id);
    if (index < 0) {
      index = tracks.indexWhere((t) => t.title.trim().toLowerCase() == wantTitle);
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final title = (tracks.first.albumTitle.trim().isNotEmpty)
          ? tracks.first.albumTitle.trim()
          : widget.album.title;
      if (index >= 0) {
        // The row-tap path, exactly: the rest of the album queues behind it.
        _recordPlayFromAlbum(tracks[index]);
        ref.read(playerProvider.notifier).playSong(
              tracks[index],
              newQueue: tracks,
              index: index,
              source: "Album",
              locationName: title,
              contextId: widget.album.id.isNotEmpty ? widget.album.id : title,
              contextType: 'album',
              contextTitle: title,
            );
      } else {
        // The album resolved but does not contain the match — a compilation, a
        // live version, a single that resolved to the wrong record. Play what
        // the user actually asked for rather than nothing.
        ref.read(playerProvider.notifier).playSong(want, source: "Recognised");
      }
    });
  }

  /// A track was PLAYED from this album → record the album in the recents store
  /// (so the Home mosaic can reopen it) AND remember that [playedSong] came from
  /// it, so the mosaic shows only the album tile, not the album AND the song.
  /// Only albums with a REAL browse id are recorded — name-resolved ones have no
  /// stable identity to dedupe/reopen by.
  void _recordPlayFromAlbum(Song playedSong) {
    if (!mounted) return;
    final a = widget.album;
    if (a.title.trim().isEmpty || a.image.isEmpty) return;
    if (a.id.length <= 11 || a.id == 'null') return;
    if (a.recordType == 'podcast') return;
    final sig =
        '${playedSong.title.toLowerCase()}|${playedSong.artist.toLowerCase()}';
    ref.read(recentPlaylistsProvider.notifier).recordPlayedFrom(
          RecentPlaylist(
            kind: 'album',
            externalId: a.id,
            title: a.title,
            image: a.image,
            subtitle: widget.artistName,
            playedAt: DateTime.now().millisecondsSinceEpoch,
          ),
          songId: playedSong.id,
          songSig: sig,
        );
  }

  /// The tracks to actually display: the browsed album tracks, or — when the
  /// album browse yields nothing — saved library tracks (e.g. offline downloaded
  /// album) or the originating single track, so the page never shows "0 songs".
  List<Song> _effective(List<Song> tracks) {
    if (tracks.isNotEmpty) return tracks;
    final saved = ref.read(libraryProvider).playlistSongs[widget.album.title];
    if (saved != null && saved.isNotEmpty) return saved;
    if (widget.fallbackTrack != null) {
      return [widget.fallbackTrack!];
    }
    return tracks;
  }

  /// Offline: a cover for this album that is on this device, from its
  /// collection cover or any saved track of it. Null when there is none.
  String? _offlineAlbumArt(String resolvedTitle) {
    final cache = AudioCacheManager();
    final img = widget.album.image;
    if (img.isNotEmpty && !img.startsWith('http')) return img;
    final byUrl = img.isEmpty ? null : cache.getLocalPathFromUrl(img);
    if (byUrl != null) return byUrl;
    for (final t in [resolvedTitle, widget.album.title]) {
      final a = cache.getAlbumCoverArt(t);
      if (a != null && !a.startsWith('http')) return a;
    }
    return null;
  }

  /// The header cover offline: the album's own, else one saved on this device.
  String _headerArtOffline(String resolvedTitle) =>
      _offlineAlbumArt(resolvedTitle) ?? widget.album.image;

  /// Normalises tracks with fallback album cover, real album title, and albumId
  /// so display, likes, downloads, and playback queue all see identical metadata.
  List<Song> _toFullTracks(List<Song> tracks, String resolvedTitle) {
    return tracks.map((song) {
      final bool songHasArt = song.image.isNotEmpty &&
          !song.image.contains('avatar_ambient_background');
      // A copy, not a new Song: rebuilding one field by field dropped the rest,
      // musicVideoType among them, so a music-video row played (and downloaded)
      // as the video instead of being swapped for its audio version.
      return song.copyWith(
        image: songHasArt
            ? song.image
            : (widget.album.image.isNotEmpty ? widget.album.image : ''),
        albumTitle: song.albumTitle.trim().isNotEmpty
            ? song.albumTitle
            : resolvedTitle,
        albumId: song.albumId.isNotEmpty ? song.albumId : widget.album.id,
      );
    }).toList();
  }

  Future<void> _confirmRemoveDownloads(String albumTitle) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove downloads?',
            style: TextStyle(color: Colors.white)),
        content: Text(
          'Remove downloaded tracks for "$albumTitle" from this device? Tracks also in other downloaded collections will be kept.',
          style: const TextStyle(color: Colors.white70),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Remove',
                style: TextStyle(color: Colors.redAccent)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await ref
        .read(libraryProvider.notifier)
        .removeCollectionDownloads(albumTitle, isPlaylist: false);
    if (!mounted) return;
    AnimatedToast.message('Downloads removed');
  }

  /// "1 hr 12 min" / "43 min" summed from the tracks' duration strings
  /// ("m:ss", "h:mm:ss" or raw seconds). Empty when nothing parses.
  String _totalDurationLabel(List<Song> tracks) {
    int total = 0;
    for (final t in tracks) {
      final d = t.duration.trim();
      if (d.isEmpty) continue;
      if (d.contains(':')) {
        final parts = d.split(':').map((p) => int.tryParse(p.trim()) ?? 0).toList();
        if (parts.length == 3) {
          total += parts[0] * 3600 + parts[1] * 60 + parts[2];
        } else if (parts.length == 2) {
          total += parts[0] * 60 + parts[1];
        }
      } else {
        total += int.tryParse(d) ?? 0;
      }
    }
    if (total <= 0) return '';
    if (total < 60) return '$total sec';
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    if (h > 0) return '$h hr $m min';
    return '$m min';
  }

  /// Quiet circular secondary action — the page's counterpart to the Play pill.
  /// When [disabled] the tap is suppressed and the chip dims, so an already-
  /// completed action (e.g. an album that's fully downloaded) reads as inert.
  /// One action under the header. The computer draws it in a circle; a phone
  /// draws a plain glyph, or with [label] a wide pill (Shuffle, beside Play),
  /// after Flow's album page.
  Widget _circleAction({
    required IconData icon,
    Color? color,
    required VoidCallback onTap,
    bool disabled = false,
    String? label,
  }) {
    final tint = color ?? Colors.white.withOpacity(0.85);
    final Widget face;
    if (label != null) {
      face = Container(
        height: 52,
        decoration: const BoxDecoration(
          color: AuvyTokens.raised,
          borderRadius:
              BorderRadius.horizontal(left: Radius.circular(8), right: Radius.circular(26)),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: tint, size: 22),
            const SizedBox(width: 8),
            Text(label,
                style: TextStyle(
                    color: tint, fontWeight: FontWeight.w600, fontSize: AuvyTokens.fontMd)),
          ],
        ),
      );
    } else {
      // Flow's tonal button in the accent's tones, filled with the primary
      // tone while on (liked, downloaded).
      final tones = AccentTones.of(ref.read(themeProvider));
      final on = color != null && color.toARGB32() != Colors.white.withOpacity(0.85).toARGB32();
      face = Container(
        width: 52,
        height: 52,
        decoration: BoxDecoration(
          color: on ? tones.primary : tones.secondaryContainer,
          shape: BoxShape.circle,
        ),
        child: Icon(icon, color: on ? tones.onPrimary : tones.onSecondaryContainer, size: 24),
      );
    }
    final gesture = GestureDetector(
      onTap: disabled ? null : onTap,
      behavior: HitTestBehavior.opaque,
      child: face,
    );
    return Opacity(
      opacity: disabled ? 0.45 : 1.0,
      child: disabled
          ? gesture
          : StreamexTiltCard(
              borderRadius: label != null
                  ? const BorderRadius.horizontal(
                      left: Radius.circular(8), right: Radius.circular(26))
                  : BorderRadius.circular(26),
              maxTiltDeg: label != null ? 5 : 6,
              hoverScale: label != null ? 1.025 : 1.06,
              restBorderAlpha: 0.0,
              hoverBorderAlpha: 0.24,
              showRestShadow: false,
              child: gesture,
            ),
    );
  }

  /// Lays out the action row's [items] (Play, a gap, Shuffle, then the
  /// rest): Play and Shuffle as a joined pair, the other actions on a row
  /// beneath, centred under the pair on a computer (see
  /// [DesktopShell.capActions]).
  Widget _layoutActions(List<Widget> items) =>
      DesktopShell.capActions(context, _layoutActionsRow(items));

  Widget _layoutActionsRow(List<Widget> items) {
    final rest = [
      for (final w in items.skip(3))
        if (w is! SizedBox) w,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(children: [items[0], const SizedBox(width: 4), Expanded(child: items[2])]),
        if (rest.isNotEmpty) ...[
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: DesktopShell.computer(context)
                ? MainAxisAlignment.center
                : MainAxisAlignment.start,
            children: [
              for (final (i, w) in rest.indexed)
                Padding(padding: EdgeInsets.only(left: i == 0 ? 0 : 8), child: w),
            ],
          ),
        ],
      ],
    );
  }

  void _shareAlbum(BuildContext context, String albumTitle) {
    final themeColor = ref.read(themeProvider);
    // Convert Album info into a Song object for the postcard
    final albumSong = Song(
      id: widget.album.id,
      title: albumTitle,
      artist: widget.artistName,
      image: widget.album.image,
    );
    showSharePostcardDialog(context, albumSong, themeColor,
        kind: PostcardKind.album);
  }


  bool _openingArtist = false;

  /// Open the artist this album is credited to.
  ///
  /// Delegates to [ContentMenus], which handles joined credits ("A & B") with a
  /// picker, resolves the channel, and falls back to opening the artist page by
  /// name when no channel id is found.
  Future<void> _goToArtistPage(BuildContext context) async {
    if (_openingArtist) return;
    _openingArtist = true;
    try {
      final track = widget.fallbackTrack;
      if (track != null) {
        final chosen = await ContentMenus.pickArtist(context, track);
        if (chosen == null || !context.mounted) return;
        final targetId = await ContentMenus.resolveArtistTarget(ref, track, chosen);
        if (!context.mounted) return;
        final target = Song(
          id: targetId,
          title: chosen,
          artist: chosen,
          image: '',
          duration: '',
        );
        AppNavigation.push(context, ArtistPage(artist: target),
            name: AppNavigation.artistTag(target));
        return;
      }

      // No entry track (opened from the library): resolve by name. Still never a
      // dead end — an unresolved name opens the page, which searches for itself.
      final service = ref.read(searchServiceProvider);
      List<Song> results = const [];
      try {
        results = await service.search(widget.artistName, 'artist');
      } catch (_) {}
      // Not results.first. Search ranks by popularity, not identity, so the top
      // hit for a name can be a tribute act or a bigger artist with a similar one.
      final match =
          SearchService.pickArtistMatch(results, widget.artistName, (s) => s.title);
      if (!context.mounted) return;
      if (match == null) {
        print('WARN: album artist "${widget.artistName}" matched none of '
            '${results.length} result(s) — opening the page by name: '
            '${results.take(4).map((s) => s.title).join(" | ")}');
      }
      final target = match ??
          Song(
            id: widget.artistName,
            title: widget.artistName,
            artist: widget.artistName,
            image: '',
            duration: '',
          );
      AppNavigation.push(context, ArtistPage(artist: target),
          name: AppNavigation.artistTag(target));
    } finally {
      _openingArtist = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    // Treat as a single (don't try to resolve an album) when recordType says so,
    // OR when the "album" title is really just the track title (the nav fell back
    // to the song title because no album name was known).
    final isSingle = widget.album.recordType == 'single' ||
        (widget.fallbackTrack != null &&
            widget.album.title.trim().toLowerCase() ==
                widget.fallbackTrack!.title.trim().toLowerCase());
    // When opened from a track (not a genuine single), tell the resolver which
    // track it was opened from so it can reject a wrong same-artists album.
    final expectTitle = (!isSingle && widget.fallbackTrack != null)
        ? widget.fallbackTrack!.title
        : '';
    final query = AlbumQuery(widget.album.id, widget.album.title,
        widget.artistName, isSingle, expectTrackTitle: expectTitle);
    final tracksAsync = ref.watch(albumTracksProvider(query));
    // Keep the library's stored copy of a LIKED album's tracks in sync — this
    // is what makes a liked album opened from the Library actually show its
    // content (and lets the library compute downloaded/cached badges).
    ref.listen(albumTracksProvider(query), (prev, next) {
      final tracks = next.value;
      if (tracks == null || tracks.isEmpty) return;
      final lib = ref.read(libraryProvider);
      final titleToMatch = tracks.first.albumTitle.trim().isNotEmpty
          ? tracks.first.albumTitle.trim()
          : widget.album.title;
      final likedTitle = lib.likedAlbums.any((a) => a.title == titleToMatch)
          ? titleToMatch
          : (lib.likedAlbums.any((a) => a.title == widget.album.title)
              ? widget.album.title
              : null);
      if (likedTitle == null) return;
      if ((lib.playlistSongs[likedTitle]?.length ?? -1) == tracks.length) return;
      ref.read(libraryProvider.notifier).updateAlbumTracks(
          likedTitle, _toFullTracks(tracks, likedTitle));
    });
    final themeColor = ref.watch(themeProvider);
    final offline = ref.watch(connectivityProvider.select((c) => c.isOffline));

    // The album name to DISPLAY. widget.album.title is often just the track name
    // the page was navigated with (used only to resolve the album by name), so
    // prefer the real album name carried by the resolved tracks. Falls back to
    // the passed-in title while loading / for genuine singles.
    final resolvedTracks = tracksAsync.value;
    _maybeAutoplay(resolvedTracks);
    final resolvedTitle = (resolvedTracks != null &&
            resolvedTracks.isNotEmpty &&
            resolvedTracks.first.albumTitle.trim().isNotEmpty)
        ? resolvedTracks.first.albumTitle.trim()
        : widget.album.title;
    final isLiked = ref.watch(libraryProvider.select((s) => s.likedAlbums
        .any((a) => a.title == resolvedTitle || a.title == widget.album.title)));

    // The title is unconfirmed until the tracklist loads: [resolvedTitle]
    // prefers the album name from the resolved tracks, and before that it may be
    // the track name the page was opened with. Show a skeleton until then.
    final titleIsGuess = resolvedTracks == null;

    // The tracks that decide whether the album is fully downloaded (which
    // disables the Download action). The check itself runs in a
    // ValueListenableBuilder on AudioCacheManager.cacheEpoch below, so the button
    // updates the moment the last track finishes.
    final _dlTracks = _effective(resolvedTracks ?? []);

    // A larger cover and title in the computer layout, as Sonara's and Cider's
    // album pages have.
    // On a phone the cover is centred above the words, after Flow's album
    // page; the computer keeps the cover beside them.
    final double coverSize = 224;
    // A phone's header is sized to its words (type, title, artist, facts),
    // measured, so a short title leaves no empty band above the cover.
    final double textWidth = MediaQuery.sizeOf(context).width - 40;
    // Under the status bar (the bar adds that itself): the toolbar row,
    // the cover, the words, the bottom padding.
    final double phoneHeader = 56 + // the toolbar row the SafeArea padding sits under
        coverSize +
        16 +
        measuredTextHeight(context, 'Album', AuvyTokens.sectionLabel, width: textWidth) +
        6 +
        measuredTextHeight(
            context,
            resolvedTitle,
            const TextStyle(fontSize: AuvyTokens.font3xl, fontWeight: FontWeight.w600, height: 1.15),
            width: textWidth,
            maxLines: 2) +
        8 +
        measuredTextHeight(context, widget.artistName,
            const TextStyle(fontSize: AuvyTokens.fontMd, fontWeight: FontWeight.w600),
            width: textWidth) +
        4 +
        // As _AlbumMetaLine draws it (up to 2 lines once exact date resolves).
        measuredTextHeight(context, '17 September 2019 · 14 songs · 50 min',
            const TextStyle(fontSize: AuvyTokens.fontXs, height: 1.35),
            width: textWidth, maxLines: 2) +
        8 +
        // Slack for font metrics, as the playlist header has: measured lines
        // and drawn ones differ by a few pixels with the platform's font (the
        // Mac's came out 5 short), and the last line was clipped.
        16;

    return DynamicBackground(child: Scaffold(
      backgroundColor: Colors.transparent, 
      body: Stack(
        children: [
            // The header and Play row, then the tracks, scrolled as one.
            Builder(builder: (context) {
              final headerSlivers = <Widget>[
                // Header: artwork on the left beside the metadata column, with a small-caps
                // type label (ALBUM / SINGLE / PODCAST).
                SliverAppBar(
                  // The page's own colour: the rows scrolling under the pinned bar
                  // never show through it.
                  backgroundColor: FlowMotion.background(ref),
                  surfaceTintColor: Colors.transparent,
                  scrolledUnderElevation: 0,
                  pinned: true,
                  // In the computer layout, tall enough for the larger cover, the
                  // toolbar above it and the header's padding, and no taller.
                  expandedHeight: phoneHeader,
                  title: LayoutBuilder(
                    builder: (context, _) {
                      final settings = context.dependOnInheritedWidgetOfExactType<FlexibleSpaceBarSettings>();
                      final collapsed = settings != null &&
                          settings.currentExtent <= settings.minExtent + 24;
                      return AnimatedOpacity(
                        duration: const Duration(milliseconds: 180),
                        opacity: collapsed ? 1.0 : 0.0,
                        child: Text(
                          resolvedTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 18,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      );
                    },
                  ),
                  leading: IconButton(
                    tooltip: 'Back',
                    icon: const Icon(Icons.arrow_back_ios_new_rounded, color: Colors.white, size: 20),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  actions: [
                    IconButton(
                      tooltip: 'Share album',
                      icon: const Icon(Icons.ios_share_rounded, color: Colors.white, size: 20),
                      onPressed: () => _shareAlbum(context, resolvedTitle),
                    ),
                    // The album's menu: a radio from it, all its songs to a
                    // playlist, its link.
                    IconButton(
                      tooltip: 'More',
                      icon: const Icon(Icons.more_vert_rounded, color: Colors.white, size: 22),
                      onPressed: () {
                        final tracks = _toFullTracks(
                            _effective(tracksAsync.value ?? []), resolvedTitle);
                        final cache = AudioCacheManager();
                        final hasAnyDownloaded = tracks
                            .any((s) => _albumTrackDownloadedOnDisk(s, cache));
                        showFlowMenu<void>(context, builder: (sheet) => Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                FlowMenuHeader(
                                  title: resolvedTitle,
                                  subtitle: widget.artistName,
                                  artwork: AuvyImage(
                                      path: widget.album.image, width: 56, height: 56, fit: BoxFit.cover),
                                ),
                                collectionPlayGroup(context, ref,
                                    songs: tracks,
                                    source: 'Album',
                                    name: resolvedTitle,
                                    close: () => Navigator.pop(sheet),
                                    artistName: widget.artistName,
                                    link: () {
                                      final id = widget.album.id.replaceFirst('album_', '');
                                      return RegExp(r'^(OLAK5uy|MPREb)[A-Za-z0-9_-]+$').hasMatch(id)
                                          ? 'https://music.youtube.com/browse/$id'
                                          : null;
                                    }()),
                                if (hasAnyDownloaded)
                                  FlowMenuGroup(title: 'Downloads', rows: [
                                    FlowMenuRow(
                                      icon: Icons.delete_outline_rounded,
                                      title: 'Remove downloads',
                                      supporting: 'Delete downloaded audio from device',
                                      destructive: true,
                                      onTap: () {
                                        Navigator.pop(sheet);
                                        _confirmRemoveDownloads(resolvedTitle);
                                      },
                                    ),
                                  ]),
                              ],
                            ));
                      },
                    ),
                  ],
                flexibleSpace: FlexibleSpaceBar(
                  background: Container(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [themeColor.withValues(alpha: AuvyTokens.headerWash), Colors.transparent],
                      ),
                    ),
                    child: SafeArea(
                      bottom: false,
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(20, 56, 20, 8),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            Flex(
                              direction: Axis.vertical,
                              crossAxisAlignment:
                                  CrossAxisAlignment.center,
                              children: [
                                Container(
                                  width: coverSize,
                                  height: coverSize,
                                  decoration: BoxDecoration(
                                    // The same radius as the clip below: a fixed one left the
                                    // outline and shadow on the old corner when the artwork
                                    // roundness setting was changed.
                                    borderRadius: BorderRadius.circular(
                                        ListeningPolicy.roundArtwork(20)),
                                    border: Border.all(color: Colors.white.withOpacity(0.08)),
                                    boxShadow: [
                                      BoxShadow(
                                          color: Colors.black.withOpacity(0.5),
                                          blurRadius: 24,
                                          offset: const Offset(0, 10)),
                                    ],
                                  ),
                                  // Tap the cover to view it full screen. The viewer requests a larger image
                                  // URL, since the tile only loads a 148px version (see showFullScreenArtwork).
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () {
                                      HapticService.light();
                                      showFullScreenArtwork(
                                        context,
                                        path: widget.album.image,
                                        caption: widget.album.title,
                                      );
                                    },
                                    child: ClipRRect(
                                      // Inset by the 1px frame border so the clipped artwork sits
                                      // concentric with the outer outline instead of leaving a
                                      // corner gap.
                                      borderRadius: BorderRadius.circular(
                                          (ListeningPolicy.roundArtwork(20) - 1)
                                              .clamp(0.0, double.infinity)),
                                      child: AuvyImage(
                                          path: offline
                                              ? _headerArtOffline(resolvedTitle)
                                              : widget.album.image,
                                          width: coverSize,
                                          height: coverSize,
                                          fit: BoxFit.cover),
                                    ),
                                  ),
                                ),
                                SizedBox(width: 0, height: 16),
                                // A plain child, not a Flexible: the header's column gives
                                // this Flex no height bound, where a flex child asserts
                                // in a debug build (a release build lays it out as this).
                                SizedBox(
                                  child: MaybeShimmer(
                                    active: titleIsGuess || tracksAsync.isLoading,
                                    child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.center,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      // While the title is unconfirmed, show shimmer bars instead of a guessed
                                      // title and type (see [resolvedTitle]).
                                      if (titleIsGuess) ...const [
                                        ShimmerBox(width: 58, height: 9, radius: 4),
                                        SizedBox(height: 8),
                                        ShimmerBox(width: 210, height: 19, radius: 6),
                                        SizedBox(height: 8),
                                        ShimmerBox(width: 130, height: 19, radius: 6),
                                      ] else ...[
                                      Text(widget.album.typeLabel,
                                          style: AuvyTokens.sectionLabel
                                              .copyWith(color: AuvyTokens.textSecondary)),
                                      const SizedBox(height: 6),
                                      Text(
                                        resolvedTitle,
                                        style: const TextStyle(
                                                color: Colors.white,
                                                fontSize: AuvyTokens.font3xl,
                                                fontWeight: FontWeight.w600,
                                                height: 1.15),
                                        textAlign: TextAlign.center,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      ],
                                      const SizedBox(height: 8),
                                      GestureDetector(
                                        onTap: () => _goToArtistPage(context),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Flexible(
                                              child: Text(
                                                widget.artistName,
                                                style: TextStyle(color: themeColor, fontSize: AuvyTokens.fontMd, fontWeight: FontWeight.w600),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                            Icon(Icons.chevron_right_rounded, size: 16, color: themeColor),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      tracksAsync.when(
                                        data: (tracks) {
                                          final eff = _effective(tracks);
                                          // Date: prefer a real passed-in value; else the album
                                          // year the browse header stamped onto the fetched
                                          // tracks (fixes "Unknown" when opened from the player
                                          // title tap, which has no year to hand). _AlbumMetaLine
                                          // then upgrades whatever is known to the EXACT release
                                          // day via the first track's player microformat.
                                          final passed = widget.album.releaseDate;
                                          final valid = passed.isNotEmpty && passed != 'Unknown Date' && passed != 'Unknown';
                                          final raw = valid ? passed : (eff.isNotEmpty ? eff.first.releaseDate : '');
                                          return _AlbumMetaLine(
                                            key: ValueKey('meta_${widget.album.id}_${eff.length}'),
                                            rawDate: raw,
                                            trackCount: eff.length,
                                            totalDuration: _totalDurationLabel(eff),
                                            firstTrackId: eff.isNotEmpty ? eff.first.id : null,
                                          );
                                        },
                                        error: (err, stack) => Text("Couldn't load tracks",
                                            style: TextStyle(color: Colors.white.withOpacity(0.66), fontSize: AuvyTokens.fontXs)),
                                        loading: () => const ShimmerBox(
                                            width: 132, height: 11, radius: 4),
                                      ),
                                    ],
                                  ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),

              // Action row: Play first, everything else as small circle buttons.
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
                  child: _layoutActions(
                    [
                      Expanded(
                        child: Consumer(
                          builder: (context, ref, _) {
                            final albumCtxId = widget.album.id.isNotEmpty
                                ? widget.album.id
                                : resolvedTitle;
                            final isThisAlbumActive = ref.watch(
                              playerProvider.select((s) =>
                                  s.contextType == 'album' &&
                                  (s.contextId == albumCtxId ||
                                      s.contextTitle == resolvedTitle ||
                                      s.locationName == resolvedTitle)),
                            );
                            final isPlaying = ref.watch(
                                    playerProvider.select((s) => s.isPlaying)) &&
                                isThisAlbumActive;
                            return StreamexTiltCard(
                              borderRadius: const BorderRadius.horizontal(
                                  left: Radius.circular(26), right: Radius.circular(8)),
                              maxTiltDeg: 5,
                              hoverScale: 1.025,
                              restBorderAlpha: 0.0,
                              hoverBorderAlpha: 0.24,
                              showRestShadow: false,
                              child: GestureDetector(
                                onTap: () {
                                  final tracks = _effective(tracksAsync.value ?? []);
                                  if (tracks.isEmpty) return;
                                  final player = ref.read(playerProvider.notifier);
                                  if (isThisAlbumActive) {
                                    HapticService.light();
                                    if (!ref
                                        .read(listenTogetherProvider.notifier)
                                        .scheduleToggle()) {
                                      player.togglePlay();
                                    }
                                    return;
                                  }
                                  HapticService.medium();
                                  _recordPlayFromAlbum(tracks.first);
                                  // Play the whole album from track 1 in order, replacing
                                  // whatever context was active before.
                                  player.playSong(
                                    tracks.first,
                                    newQueue: tracks,
                                    unshuffledQueue: tracks,
                                    replaceContext: true,
                                    shuffleOverride: false,
                                    source: "Album",
                                    locationName: resolvedTitle,
                                    contextId: albumCtxId,
                                    contextType: 'album',
                                    contextTitle: resolvedTitle,
                                  );
                                },
                                child: Container(
                                  height: 52,
                                  alignment: Alignment.center,
                                  decoration: BoxDecoration(
                                      color: themeColor,
                                      borderRadius: const BorderRadius.horizontal(
                                              left: Radius.circular(26), right: Radius.circular(8))),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                                        color: AppColors.matteBlack,
                                        size: 22,
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        isPlaying ? "Pause" : "Play",
                                        style: const TextStyle(
                                            color: AppColors.matteBlack,
                                            fontWeight: FontWeight.w600,
                                            fontSize: AuvyTokens.fontMd),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                      const SizedBox(width: 10),
                      _circleAction(
                        icon: Icons.shuffle_rounded,
                        label: 'Shuffle',
                        onTap: () {
                          final tracks = _effective(tracksAsync.value ?? []);
                          if (tracks.isNotEmpty) {
                            HapticService.medium();
                            final shuffled = tracks.toList()..shuffle();
                            final curId = ref.read(playerProvider).currentSong?.id;
                            if (shuffled.length > 1 && shuffled.first.id == curId) {
                              final tmp = shuffled[0];
                              shuffled[0] = shuffled[1];
                              shuffled[1] = tmp;
                            }
                            _recordPlayFromAlbum(shuffled.first);
                            // Play shuffled immediately, turning Shuffle ON while
                            // preserving the album's true track order for un-shuffle.
                            ref.read(playerProvider.notifier).playSong(
                              shuffled.first,
                              newQueue: shuffled,
                              unshuffledQueue: tracks,
                              replaceContext: true,
                              shuffleOverride: true,
                              source: "Album",
                              locationName: resolvedTitle,
                              contextId: widget.album.id.isNotEmpty
                                  ? widget.album.id
                                  : resolvedTitle,
                              contextType: 'album',
                              contextTitle: resolvedTitle,
                            );
                          }
                        },
                      ),
                      const SizedBox(width: 10),
                      _circleAction(
                        icon: Icons.queue_music_rounded,
                        onTap: () {
                          // Adds the whole album to the queue with normalized
                          // cover art, album title, and album id.
                          final tracks = _toFullTracks(
                              _effective(tracksAsync.value ?? []), resolvedTitle);
                          if (tracks.isNotEmpty) {
                            HapticService.medium();
                            ref.read(playerProvider.notifier).addListToQueue(tracks);
                            // Fly the album art into the mini-player (toast
                            // only when there's nothing to fly to).
                            if (!QueueFlyOverlay.flyFrom(context, imageUrl: widget.album.image)) {
                              AnimatedToast.show(context,
                                  text: "Album queued", icon: Icons.queue_music_rounded, color: themeColor);
                            }
                          }
                        },
                      ),
                      const SizedBox(width: 10),
                      _circleAction(
                        icon: isLiked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                        color: isLiked ? themeColor : null,
                        onTap: () {
                          HapticService.selection();
                          final lib = ref.read(libraryProvider.notifier);
                          final likeTitle = resolvedTitle;
                          // Store WITH the artist so the library can
                          // resolve/open this album later.
                          final stamped = Album(
                            id: widget.album.id,
                            title: likeTitle,
                            image: widget.album.image,
                            releaseDate: widget.album.releaseDate,
                            recordType: widget.album.recordType,
                            subtitle: widget.album.subtitle,
                            artist: widget.artistName,
                          );
                          final nowLiked = lib.toggleAlbumLike(stamped, widget.artistName);
                          final tracks = _toFullTracks(
                              _effective(tracksAsync.value ?? []), likeTitle);
                          if (nowLiked && tracks.isNotEmpty) {
                            lib.updateAlbumTracks(likeTitle, tracks);
                          }
                        },
                      ),
                      const SizedBox(width: 10),
                      ValueListenableBuilder<int>(
                        valueListenable: AudioCacheManager.cacheEpoch,
                        builder: (context, _, __) {
                        final cache = AudioCacheManager();
                        final albumFullyDownloaded = _dlTracks.isNotEmpty &&
                            _dlTracks.every((s) =>
                                _albumTrackDownloadedOnDisk(s, cache));
                        return _circleAction(
                        icon: albumFullyDownloaded
                            ? Icons.download_done_rounded
                            : Icons.download_rounded,
                        color: albumFullyDownloaded ? themeColor : null,
                        onTap: () async {
                          if (albumFullyDownloaded) {
                            await _confirmRemoveDownloads(resolvedTitle);
                            return;
                          }
                          // Download must NOT start playback (this stray
                          // playSong of the first track was a copy-paste from
                          // the Play button).
                          final tracks = _toFullTracks(
                              _effective(tracksAsync.value ?? []), resolvedTitle);
                          if (tracks.isEmpty) return;
                          final widgetRef = ref;
                          if (!mounted) return;

                          // One bulk download at a time.
                          //
                          // Nothing stopped a second tap. Two runs then drove
                          // the same progress banner, each resetting the other's
                          // counts, and whichever finished first dismissed it
                          // while the other was still going.
                          final running = widgetRef.read(downloadProvider);
                          if (running.isDownloading) {
                            AnimatedToast.show(context,
                                text: 'Already downloading '
                                    '${running.currentItemName}',
                                icon: Icons.downloading_rounded,
                                color: themeColor);
                            return;
                          }

                          // Uses the State's own `context` (checked by `mounted`) rather than a context
                          // captured before the download, which may be gone by the time it finishes.
                          if (ListeningPolicy.offlineMode) {
                            AnimatedToast.show(context,
                                text: "Offline Mode is enabled",
                                icon: Icons.cloud_off_rounded,
                                color: themeColor);
                            return;
                          }
                          AnimatedToast.show(context,
                              text: "Downloading album…", icon: Icons.downloading_rounded, color: themeColor);

                          // File the download under the REAL album name, not the
                          // track-name fallback the page may have been opened with.
                          final album = Album(
                            id: widget.album.id,
                            title: resolvedTitle,
                            image: widget.album.image,
                            releaseDate: widget.album.releaseDate,
                            recordType: widget.album.recordType,
                            artist: widget.artistName,
                          );
                          await widgetRef.read(libraryProvider.notifier).downloadAlbumAsPlaylist(
                            album,
                            widget.artistName,
                            tracks,
                          );

                          if (!mounted) return;
                          // Uses message() rather than show() because this runs after an await (see
                          // AnimatedToast.show). Reports a partial download as partial, using the
                          // failure count from the download state.
                          final failed =
                              widgetRef.read(downloadProvider).failedTracks;
                          AnimatedToast.message(failed == 0
                              ? 'Downloaded to Library'
                              : '${tracks.length - failed} of ${tracks.length} '
                                  'saved — retrying the rest');
                        },
                        );
                        },
                      ),
                    ],
                  ),
                ),
              ),

              ];
              final bodySlivers = <Widget>[
              // The column titles over the table rows (computer layout only).

              tracksAsync.when(
                data: (rawTracks) {
                  final tracks = _effective(rawTracks);
                  final fullTracks = _toFullTracks(tracks, resolvedTitle);
                  final rowOfflineArt = offline ? _offlineAlbumArt(resolvedTitle) : null;
                  return SliverList(
                  delegate: SliverChildBuilderDelegate(
                    (context, index) {
                      // Conform a few rows ahead. See [warmAhead].
                      warmAhead(ref, fullTracks, index);
                      final fullSong = fullTracks[index];

                      // No per-tile entry animation: the route transition is the only motion when
                      // the page opens, and inside a sliver builder the animation would replay
                      // every time a row scrolled back into view.
                      return _SwipeableAlbumTrackTile(
                          index: index,
                          song: fullSong,
                          duration: tracks[index].duration,
                          offlineArt: rowOfflineArt,
                          // Tapping a row plays only that track; the queue then fills the normal way.
                          // The Play button is what queues the whole album.
                          //
                          // The collection metadata is still passed. It isn't the queue; it records
                          // where playback started, which the player's "Playing from" line, the
                          // recommendation engine and the audio-only check all read.
                          //
                          // If this album is already the playing context, playSong finds the track in
                          // the context queue and continues the album from there.
                          onTap: () {
                            _recordPlayFromAlbum(fullSong);
                            ref.read(playerProvider.notifier).playSong(
                              fullSong,
                              source: "Album",
                              locationName: resolvedTitle,
                              contextId: widget.album.id.isNotEmpty ? widget.album.id : resolvedTitle,
                              contextType: 'album',
                              contextTitle: resolvedTitle,
                            );
                          },
                            onQueue: (pos) {
                            bool added = ref.read(playerProvider.notifier).toggleQueue(fullSong);
                            AnimatedToast.show(context, text: added ? "Added to Queue" : "Removed from Queue", icon: added ? Icons.queue_music : Icons.remove_circle_outline, color: themeColor, startOffset: pos);
                          },
                          onPlaylist: (pos) => _handleAddToPlaylist(context, ref, fullSong, pos),
                      );
                    },
                    childCount: tracks.length,
                  ),
                );
                },
                // A skeleton shaped like the track list, so the layout doesn't jump when the
                // tracks load.
                loading: () => const AlbumTracksSkeleton(),
                error: (e, s) => SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(40, 50, 40, 20),
                    child: Column(
                      children: [
                        const Icon(Icons.cloud_off_rounded, color: Colors.white24, size: 42),
                        const SizedBox(height: 14),
                        const Text("Couldn't load this album",
                            style: TextStyle(color: Colors.white70, fontSize: AuvyTokens.fontLg, fontWeight: FontWeight.w600)),
                        const SizedBox(height: 16),
                        OutlinedButton(
                          onPressed: () => ref.invalidate(albumTracksProvider(query)),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.white,
                            side: BorderSide(color: Colors.white.withOpacity(0.25)),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                          ),
                          child: const Text("Retry", style: TextStyle(fontSize: AuvyTokens.fontSm, fontWeight: FontWeight.w600)),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
             // Other editions of THIS album (deluxe ↔ standard). Absent for most
             // albums, so it renders nothing rather than an empty heading.
             _buildOtherVersions(context, themeColor),
             SliverToBoxAdapter(
                 child: SizedBox(height: DesktopShell.computer(context) ? 40 : 160)),
              ];
              return CustomScrollView(slivers: [...headerSlivers, ...bodySlivers]);
            }),
      ],
    ),
    ),
    );
  }
  /// "Other versions": links to the album's other editions (deluxe, standard).
  ///
  /// An artist page lists only one edition and search doesn't reliably find the
  /// other, so this uses the editions named in the album's own browse response
  /// (see [SearchService.getAlbumOtherVersions]). Renders nothing when there are
  /// none.
  Widget _buildOtherVersions(BuildContext context, Color themeColor) {
    final versions =
        ref.watch(albumOtherVersionsProvider(widget.album.id)).valueOrNull;
    if (versions == null || versions.isEmpty) {
      return const SliverToBoxAdapter(child: SizedBox.shrink());
    }
    return SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 26, 20, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Other versions', style: AuvyTokens.sectionLabel),
            const SizedBox(height: 12),
            for (final v in versions)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Material(
                  color: Colors.white.withOpacity(0.04),
                  borderRadius: BorderRadius.circular(14),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(14),
                    onTap: () {
                      HapticService.light();
                      // Uses MainLayout.smoothRoute like every other page push, so the shared
                      // background stays continuous. pushReplacement so hopping between editions
                      // doesn't pile up album pages on the back stack.
                      Navigator.of(context).pushReplacement(
                        MainLayout.smoothRoute(
                          AlbumPage(album: v, artistName: widget.artistName),
                          name: AppNavigation.albumTag(v),
                        ),
                      );
                    },
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Row(
                        children: [
                          AuvyImage(
                            path: v.image,
                            width: 46,
                            height: 46,
                            borderRadius: 9,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  v.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: AuvyTokens.fontMd,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                if (v.releaseDate.isNotEmpty) ...[
                                  const SizedBox(height: 2),
                                  Text(
                                    v.releaseDate,
                                    style: TextStyle(
                                      color: Colors.white.withOpacity(0.66),
                                      fontSize: AuvyTokens.fontXs,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          Icon(Icons.arrow_forward_ios_rounded,
                              color: themeColor.withOpacity(0.7), size: 14),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Delegates to the shared sheet. See [showAddToPlaylistSheet].
  void _handleAddToPlaylist(BuildContext context, WidgetRef ref, Song song, Offset tapPos) {
    showAddToPlaylistSheet(context, ref, song, ref.read(themeProvider),
        toastOrigin: tapPos);
  }

}

class _SwipeableAlbumTrackTile extends ConsumerWidget {
  final int index;
  final Song song;
  final VoidCallback onTap;
  final Function(Offset) onQueue;
  final Function(Offset) onPlaylist;

  /// The track's length, for the computer layout's row.
  final String duration;

  /// Offline only: the album's saved cover, for a row whose own cover was never
  /// saved to this device (it would draw a blank otherwise).
  final String? offlineArt;

  const _SwipeableAlbumTrackTile({required this.index, required this.song, required this.onTap, required this.onQueue, required this.onPlaylist, this.duration = '', this.offlineArt});

  String _rowArt(Song display) {
    // While a video row waits for its audio match its cover is blanked (see
    // conformedForDisplay); on an album page the album's own cover is already
    // right, so it shows that.
    var path = display.image.isEmpty &&
            song.image.isNotEmpty &&
            !song.image.contains('ytimg.com/vi')
        ? song.image
        : display.image;
    final fallback = offlineArt;
    if (fallback != null &&
        fallback.isNotEmpty &&
        (path.isEmpty ||
            (path.startsWith('http') &&
                AudioCacheManager().getLocalPathFromUrl(path) == null))) {
      path = fallback;
    }
    return path;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeColor = ref.watch(themeProvider);
    final cacheManager = AudioCacheManager();
    // Show the audio track's square cover + clean title once resolved; playback
    // still targets the original row (onTap) so queue logic is unchanged.
    final display = conformedForDisplay(ref, song);
    // On a phone each row is a rounded card, one step above the page, with a
    // hairline gap to the next (after Flow's track lists).

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 1, 14, 1),
      // Flow's press: the corners round out and the row sinks while held.
      child: FlowRowSurface(
      enabled: true,
      child: Material(
      // The current song's row is lit, the same as everywhere.
      color: watchIsCurrentRow(ref,
              rowId: song.id,
              altId: display.id,
              title: display.title,
              artist: song.displayArtist,
              duration: song.duration)
          ? nowPlayingRowFill(ref)
          : AuvyTokens.raised,
      child: SwipeActionTile(
      swipeId: song.id,
      onTap: onTap,
      // Press-and-hold opens the song options menu (same ContentMenu as search
      // and home). Passes the ORIGINAL row song, not `display` — every action in
      // the menu (queue, download, playlist) must target the same track playback
      // does, and `display` is a conformed stand-in for artwork/title only.
      // No haptic here: HoldToOpen fires one when the charge completes, and two
      // buzzes for one gesture reads as a stutter.
      onLongPress: () => ContentMenus.showSongMenu(context, song, ref),
      enableTapShrink: true,
      flyImageUrl: song.image,
      // Queue is on the left pill on every page, so adding to the queue is always
      // the same swipe.
      leftAction: SwipeAction(
        icon: Icons.queue_music_rounded,
        label: "Queue",
        color: const Color(0xFFFFD740),
        flyToMiniPlayer: true,
        flyRemoves: () =>
            ref.read(playerProvider.notifier).isPendingInQueue(song),
        onTap: (pos) => onQueue(pos),
      ),
      rightAction: SwipeAction(
        icon: Icons.playlist_add_rounded,
        label: "Playlist",
        color: themeColor,
        onTap: (pos) => onPlaylist(pos),
      ),
      child: Container(
        color: Colors.transparent,
        child: ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 0),
          leading: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 24,
                // A computer: the number under the mouse becomes a play
                // button (a click on the row plays it).
                child: Builder(
                  builder: (context) => RowHover.of(context)
                      ? const Icon(Icons.play_arrow_rounded, size: 20, color: Colors.white)
                      : Text(
                          "${index + 1}",
                          style: TextStyle(
                            color: Colors.white.withOpacity(0.72),
                            fontSize: AuvyTokens.fontSm,
                            fontWeight: FontWeight.w400,
                          ),
                        ),
                ),
              ),
              const SizedBox(width: 4),
              Stack(
                children: [
                  AuvyImage(
                      path: _rowArt(display),
                      width: densityNow.artwork(48),
                      height: densityNow.artwork(48),
                      borderRadius: 8),
                  // Both ids, because an album row is a video entry until its
                  // conform lands while playback swaps to audio at once — see
                  // [NowPlayingArtOverlay].
                  NowPlayingArtOverlay(
                      rowId: song.id,
                      altId: display.id,
                      title: display.title,
                      artist: song.displayArtist,
                      duration: song.duration,
                      // The cover's own size and corners: a fixed box
                      // stuck out past a density-scaled cover like a shadow.
                      size: densityNow.artwork(48),
                      borderRadius: ListeningPolicy.roundArtwork(8)),
                ],
              ),
            ],
          ),
          title: Row(
            children: [
              ValueListenableBuilder<int>(
                valueListenable: AudioCacheManager.cacheEpoch,
                builder: (_, __, ___) => (_albumTrackDownloadedOnDisk(song, cacheManager) ||
                        (display.id != song.id &&
                            cacheManager.isExplicitlyDownloaded(display.id) &&
                            cacheManager.downloadedFileExists(display.id)))
                    ? const Padding(
                        padding: EdgeInsets.only(right: 4),
                        child: Icon(Icons.download_done, color: Colors.grey, size: 16))
                    : const SizedBox.shrink(),
              ),
              Expanded(
                child: NowPlayingTitle(
                  title: display.title,
                  rowId: song.id,
                  altId: display.id,
                  artist: song.displayArtist,
                  duration: song.duration,
                ),
              ),
            ],
          ),
          // While THIS track is downloading, the artist line becomes a slim
          // horizontal progress bar (to the right of the cover art); it reverts
          // to the artist the moment the download completes.
          subtitle: TrackDownloadBar(
            songId: song.id,
            fallback: ExplicitArtistLine(
              isExplicit: song.isExplicit == true,
              text: song.displayArtist,
              style: const TextStyle(color: Colors.grey, fontSize: AuvyTokens.fontXs),
              badgeSize: 12,
            ),
          ),
          // Play count, the same field on every page. See [watchTrackViews].
          trailing: withSwipeHover(() {
            final v = watchTrackViews(ref, song.id, song.viewCount);
            final views = v == null
                ? null
                : Text(v,
                    style: TextStyle(
                        color: Colors.white.withOpacity(0.72), fontSize: AuvyTokens.fontXs));
            // A computer's wide window: the length in a column of its own.
            final wide = DesktopShell.computer(context) && MediaQuery.sizeOf(context).width >= 820;
            if (!wide) return views;
            final style = TextStyle(color: Colors.white.withValues(alpha: 0.6), fontSize: AuvyTokens.fontSm);
            return Row(mainAxisSize: MainAxisSize.min, children: [
              ?views,
              const SizedBox(width: 16),
              SizedBox(
                  width: 48,
                  child: Text(hasKnownLength(song.duration) ? song.duration : '',
                      textAlign: TextAlign.right, style: style)),
            ]);
          }()),
        ),
      ),
    ))));
  }

}

const List<String> _monthNames = [
  'January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December',
];

/// The album header's `<date> • N songs • duration` line.
///
/// The browse header only gives a year, so this shows the year first and
/// upgrades to the full release date once the tracklist is loaded (read from
/// the first track's details; all tracks of a release share the date).
class _AlbumMetaLine extends ConsumerStatefulWidget {
  final String rawDate;
  final int trackCount;
  final String totalDuration;
  final String? firstTrackId;

  const _AlbumMetaLine({
    super.key,
    required this.rawDate,
    required this.trackCount,
    required this.totalDuration,
    required this.firstTrackId,
  });

  @override
  ConsumerState<_AlbumMetaLine> createState() => _AlbumMetaLineState();
}

class _AlbumMetaLineState extends ConsumerState<_AlbumMetaLine> {
  /// "2019-05-17" → "17 May 2019"; a bare year stays a year; anything else → ''.
  static String _label(String raw) {
    final r = raw.trim();
    if (r.isEmpty || r.toLowerCase() == 'unknown' || r.toLowerCase() == 'unknown date') {
      return '';
    }
    final parsed = DateTime.tryParse(r);
    if (parsed != null) {
      return '${parsed.day} ${_monthNames[parsed.month - 1]} ${parsed.year}';
    }
    // Not a full date — keep whatever leading year it carries.
    final year = r.split('-').first.trim();
    return year.length == 4 && int.tryParse(year) != null ? year : '';
  }

  String _date = '';

  @override
  void initState() {
    super.initState();
    _date = _label(widget.rawDate);
    _resolveExactDate();
  }

  @override
  void didUpdateWidget(_AlbumMetaLine old) {
    super.didUpdateWidget(old);
    if (old.rawDate != widget.rawDate && _date.length <= 4) {
      _date = _label(widget.rawDate);
    }
    if (old.firstTrackId != widget.firstTrackId) _resolveExactDate();
  }

  /// Best-effort upgrade year → exact day. Silent on failure: the year (or an
  /// empty date) simply stays. Free for anything already played — stream
  /// resolution seeds the same week-long cache.
  Future<void> _resolveExactDate() async {
    final id = widget.firstTrackId;
    // Already showing a full date, or nothing resolvable to work with.
    if (_date.length > 4 || id == null || id.length != 11) return;
    try {
      final exact = await ref
          .read(searchServiceProvider)
          .getTrackReleaseDate(id)
          .timeout(const Duration(seconds: 8));
      if (exact == null || !mounted) return;
      final label = _label(exact);
      if (label.isNotEmpty) setState(() => _date = label);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final count = widget.trackCount;
    final parts = [
      if (_date.isNotEmpty) _date,
      "$count ${count == 1 ? 'song' : 'songs'}",
      if (widget.totalDuration.isNotEmpty) widget.totalDuration,
    ].join(' • ');
    // WRAPS instead of truncating. A full release date ("17 September 2019") plus
    // song count plus total duration does not fit the header column on one line,
    // and eliding it hid the very information this line exists to show. Two
    // lines is the natural ceiling — the separators give it a clean break point.
    return Text(
      parts,
      maxLines: 2,
      softWrap: true,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
          color: Colors.white.withOpacity(0.66), fontSize: AuvyTokens.fontXs, height: 1.35),
    );
  }
}
