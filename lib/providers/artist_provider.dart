import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/providers/keep_for.dart';
import 'package:auvy/data/artist_model.dart';
import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/services/page_cache_service.dart';
import 'package:auvy/providers/search_provider.dart';
import 'package:auvy/providers/connectivity_provider.dart';
import 'package:auvy/providers/whats_new_provider.dart';
import 'package:auvy/logic/whats_new_logic.dart';

/// Family key with VALUE equality (records compare structurally). Keying the
/// family on a raw Song broke page caching twice over: Song compares by
/// identity, so every visit to an artist page minted a fresh family entry —
/// the previous fetch was never reused (spinner on every revisit), and since
/// non-autoDispose family entries live for the app's lifetime, each visit
/// leaked its entry permanently.
typedef ArtistPageKey = ({String id, String title, String artist, String image});

extension ArtistPageKeyX on Song {
  ArtistPageKey get artistPageKey =>
      (id: id, title: title, artist: artist, image: image);
}

// Provider that fetches and organizes all data related to a specific artist.
final artistProvider = FutureProvider.autoDispose.family<ArtistData?, ArtistPageKey>((ref, artistSong) async {
  keepFor(ref, kPageKeepAlive);
  final service = ref.read(searchServiceProvider);
  final cacheService = PageCacheService();
  
  // Identify the best name to use for fallbacks
  final String artistName = (artistSong.artist == 'Artist' || artistSong.artist == 'Unknown') 
      ? artistSong.title 
      : artistSong.artist;

  String idToUse = artistSong.id;

  // Watch offline so opening an artist offline doesn't permanently cache a
  // failure once back online.
  final offline = ref.watch(connectivityProvider.select((c) => c.isOffline));

  // Resolve plain-text / legacy ids to a real YouTube Music channel id (UC…).
  // A UC id is already resolvable, so skip the extra search in that case.
  if (!idToUse.startsWith('UC') && !offline) {
    print("Resolving artist name to channel id: $artistName");
    final searchResults = await service.search(artistName, 'artist');
    if (searchResults.isNotEmpty) {
      idToUse = searchResults.first.id;
      print("OK: Resolved $artistName to ID: $idToUse");
    } else {
      print("WARN: Could not resolve $artistName to a valid ID. Data may be incomplete.");
    }
  }

  //  CACHE: Try loading from cache first
  final cachedData = await cacheService.getCachedArtistData(idToUse, allowStale: offline);
  if (cachedData != null) {
    final cacheAge =
        await cacheService.getCacheAge(PageCacheService.artistCacheKey(idToUse));
    // A release that came out after this page was cached (What's New saw it, or
    // it was notified) isn't in the cached discography: fetch again instead of
    // hiding it for up to the cache's three days.
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final cachedAtMs = nowMs - (cacheAge?.inMilliseconds ?? 0);
    final items = ref.read(whatsNewProvider).items;
    final missesRelease = !offline &&
        cacheAge != null &&
        (hasReleaseSince(items, cachedData.name, cachedAtMs, nowMs) ||
            hasReleaseSince(items, artistName, cachedAtMs, nowMs));
    // Saved with no tracks at all (an uploader's page from before their
    // uploads were shown): fetched again rather than kept for three days.
    final trackless = !offline && cachedData.topTracks.isEmpty;
    if (!missesRelease && !trackless) {
      print("Using cached artist data for $idToUse (${cacheAge?.inDays ?? 0} days old)");
      // Shown at once, then checked against YouTube Music in the background;
      // a changed discography replaces it on screen (see _revalidateArtist).
      if (!offline &&
          cacheAge != null &&
          cacheAge > _artistRecheckAfter &&
          ref.read(connectivityProvider).shouldPreload) {
        _revalidateArtist(ref, idToUse, artistName, cachedData);
      }
      return cachedData;
    }
    print("Artist cache for $idToUse predates a new release — fetching again");
  }

  if (offline) {
    throw StateError('Offline — artist page not cached');
  }

  print("Fetching fresh artist data for $idToUse");

  final ArtistData artistData;
  try {
    // One browse request, split into discography sections (albums, singles & EPs,
    // live, featured on, playlists, fans-might-also-like) by SearchService.
    artistData = await service.getArtistData(
      idToUse,
      fallbackName: artistName,
      // Not artistSong.image, which is the track's artwork and could put an album or
      // film poster on the artist page. An empty string lets the page fall back to a
      // portrait lookup, then a placeholder.
      fallbackImage: '',
    );
  } catch (e) {
    // Fetch failed (offline / flaky network): serve anything already held, however
    // old, before surfacing the error page.
    final stale = await cacheService.getCachedArtistData(idToUse, allowStale: true);
    if (stale != null) {
      print("Artist fetch failed, serving stale cache for $idToUse");
      return stale;
    }
    rethrow;
  }

  _sortDiscography(artistData);

  //  CACHE: Save the fresh data
  await cacheService.cacheArtistData(idToUse, artistData);

  return artistData;
});

void _sortDiscography(ArtistData d) {
  int dateSort(Album a, Album b) => b.releaseDate.compareTo(a.releaseDate);
  d.albums.sort(dateSort);
  d.singles.sort(dateSort);
  d.liveAlbums.sort(dateSort);
}

/// How old a cached artist page gets before opening it also checks for changes.
const Duration _artistRecheckAfter = Duration(minutes: 30);

/// Artists checked this session, so reopening a page (or the rebuild a change
/// causes) doesn't check again straight away.
final Map<String, DateTime> _artistRecheckedAt = {};

/// What a listener would notice changing on an artist page: the releases, and
/// the top songs.
String artistPageSignature(ArtistData d) => [
      d.albums.map((a) => a.id).join(','),
      d.singles.map((a) => a.id).join(','),
      d.liveAlbums.map((a) => a.id).join(','),
      d.topTracks.map((s) => s.id).join(','),
    ].join('|');

/// Fetches the artist again behind the cached page. The fresh copy is always
/// saved; when the page would look different, the provider reloads, which reads
/// the copy just saved, so the page updates in place without a spinner.
void _revalidateArtist(Ref ref, String id, String artistName, ArtistData cached) {
  final last = _artistRecheckedAt[id];
  if (last != null && DateTime.now().difference(last) < _artistRecheckAfter) return;
  if (_artistRecheckedAt.length > 256) _artistRecheckedAt.clear();
  _artistRecheckedAt[id] = DateTime.now();
  final search = ref.read(searchServiceProvider);
  var disposed = false;
  ref.onDispose(() => disposed = true);
  Future<void>(() async {
    try {
      final fresh = await search.getArtistData(id,
          fallbackName: artistName, fallbackImage: '');
      // An empty answer is a failed fetch, not an artist with no music.
      if (fresh.albums.isEmpty && fresh.singles.isEmpty && fresh.topTracks.isEmpty) {
        return;
      }
      _sortDiscography(fresh);
      await PageCacheService().cacheArtistData(id, fresh);
      if (disposed) return;
      if (artistPageSignature(fresh) != artistPageSignature(cached)) {
        print("Artist $id changed since it was cached — refreshing the page");
        ref.invalidateSelf();
      }
    } catch (e) {
      print("Artist background check failed for $id: $e");
    }
  });
}