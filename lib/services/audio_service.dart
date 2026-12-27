// lib/services/audio_service.dart
//
// Thin layer over [StreamResolver], which handles the client chain, caching,
// de-duplication and circuit breaking. Keeps the public surface callers use
// (`getStreamWithFallback`, `markVideoAsFailed`, `dispose`).

import 'package:auvy/core/utils/safe_network.dart';
import 'package:auvy/services/catalog_api_client.dart';
import 'package:auvy/services/listening_policy.dart';
import 'package:auvy/logic/podcast_ids.dart';
import 'package:auvy/services/stream_resolver.dart';
import 'package:auvy/services/search_service.dart';
import 'package:auvy/core/native_audio_engine.dart';

class AudioService {
  final StreamResolver _resolver = StreamResolver();
  final SearchService _search = SearchService();
  // Bounded cache of imported-track (Spotify/Deezer) → YouTube videoId matches
  // so replaying or healing an imported track doesn't re-search YouTube.
  static final Map<String, String> _matchedVideoIds = {};
  static const int _maxMatchedVideoIds = 256;

  bool _isVideoId(String id) =>
      id.length == 11 && !id.startsWith('http') && !id.contains('/');

  /// Resolves a track to a directly playable stream.
  ///
  ///   * If [id] is already a YouTube video id, resolve it directly.
  ///   * Otherwise (e.g. ids imported from Spotify or Deezer) find the closest
  ///     YouTube Music match by title and artist, then resolve that.
  ///
  /// Returns `{url, user_agent, userAgent, mimeType, bitrate, ...}` or null.
  Future<Map<String, String>?> getStreamWithFallback(
    String id,
    String title,
    String artist, {
    int maxRetries = 3,
    bool prioritizeExplicit = true,
    bool? knownExplicitStatus,
    bool lowQuality = false,
    int clientStartIndex = 0,
    /// Adaptive ceiling in bps (0 = uncapped). See adaptive_bitrate.dart.
    int maxBitrate = 0,
    /// Ask for AAC-in-MP4 rather than the better-sounding Opus, so the bytes can
    /// hold tags and cover art. For DOWNLOADS ONLY — playback leaves it false and
    /// keeps the higher-quality codec.
    bool preferMp4 = false,

    /// Asked between clients whether this resolve is still worth finishing.
    /// Playback passes "is this still the current track" so a skip abandons the
    /// chain instead of spending the remaining clients — and a signed-in retry —
    /// on a track already off screen, then drawing session-wide conclusions from
    /// its failure. Background work (cache warming, downloads) leaves it null:
    /// nothing there is waiting on the user's attention.
    bool Function()? isStillWanted,

    /// The song's known length ("3:45"). Only with it may a YouTube id whose
    /// own video is unavailable be played from another upload of the song.
    String knownLength = '',
  }) async {
    if (ListeningPolicy.offlineMode) return null;

    // DIRECT URLs: podcast episode audio (RSS enclosure .mp3) and live radio
    // streams already ARE the playable URL — their id IS an http(s) URL. They
    // must NOT go through YouTube resolution (which rejected them and then
    // searched YouTube for the title, failed, and returned null — the reason
    // podcasts and radio "didn't work"). Hand the URL straight to the player.
    if (id.startsWith('http://') || id.startsWith('https://')) {
      final directUrl = PodcastIds.streamUrl(id);
      if (!isPublicHttpUrl(directUrl)) return null;
      // A real UA, not '' — the native layer sets the header verbatim and some
      // icecast/podcast CDNs reject requests with a blank User-Agent.
      return {
        // A podcast episode keeps its first URL as its id; the feed may have
        // moved it since (see PodcastIds).
        'url': directUrl,
        'user_agent':
            'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36',
        'source': 'direct',
      };
    }

    if (_isVideoId(id)) {
      final res = await _resolver.resolve(id, lowQuality: lowQuality, clientStartIndex: clientStartIndex, maxBitrate: maxBitrate, preferMp4: preferMp4, isStillWanted: isStillWanted);
      if (res != null) return _withUa(res);
      // Another upload of the same song may stand in for a video that is
      // unavailable on its own (taken down, region-locked), but never for a
      // refused session, when every other video is refused too, and only an
      // exact match. The caller keys what it fetches by THIS id (the player's
      // fetched file, the cache), so a loose match stored a different recording
      // as the song: "rain" (2:23) came back as another, six-minute "rain".
      final refusal = CatalogApiClient.lastRefusal;
      final videoUnavailable =
          refusal != null && refusal.videoId == id && !refusal.sessionWide;
      final length = _seconds(knownLength);
      if (!videoUnavailable || length <= 0 || title.trim().isEmpty) return null;
      if (isStillWanted != null && !isStillWanted()) return null;
      final other = await _findSameSong(id, title, artist, length);
      if (other == null) return null;
      if (isStillWanted != null && !isStillWanted()) return null;
      final res2 = await _resolver.resolve(other, lowQuality: lowQuality, clientStartIndex: clientStartIndex, maxBitrate: maxBitrate, preferMp4: preferMp4, isStillWanted: isStillWanted);
      if (res2 == null) return null;
      CatalogApiClient.forgetRefusal(id);
      print('another upload of "$title" stands in for unavailable $id: $other');
      return _withUa({...res2, 'videoId': other});
    }

    // Imported ids (Spotify, Deezer) have no YouTube stream of their own: find
    // the closest YouTube Music match by title and artist.
    if (title.trim().isNotEmpty) {
      if (isStillWanted != null && !isStillWanted()) return null;
      final vid = await _findBestVideoId(title, artist);
      if (vid != null) {
        if (isStillWanted != null && !isStillWanted()) return null;
        final res = await _resolver.resolve(vid, lowQuality: lowQuality, clientStartIndex: clientStartIndex, maxBitrate: maxBitrate, preferMp4: preferMp4, isStillWanted: isStillWanted);
        if (res != null) return _withUa({...res, 'videoId': vid});
      }
    }
    return null;
  }

  Future<String?> _findBestVideoId(String title, String artist) async {
    final cacheKey = '${title.trim().toLowerCase()}|${artist.trim().toLowerCase()}';
    final cached = _matchedVideoIds[cacheKey];
    if (cached != null) return cached;
    try {
      final query = artist.trim().isNotEmpty ? '$title $artist' : title;
      final songs = await _search.search(query, 'track');
      if (songs.isEmpty) return null;

      // Prefer explicit masters when multiple matching uploads exist; fall back
      // to the first matching hit if the track has no explicit upload.
      final needle = title.toLowerCase().split('(').first.trim();
      String? picked;
      String? fallback;
      for (final s in songs) {
        if (s.id.length == 11 && s.title.toLowerCase().contains(needle)) {
          if (s.isExplicit == true) {
            picked = s.id;
            break;
          }
          fallback ??= s.id;
        }
      }
      picked ??= fallback;
      if (picked == null) {
        final firstYt = songs.firstWhere((s) => s.id.length == 11, orElse: () => songs.first);
        picked = firstYt.id.length == 11 ? firstYt.id : null;
      }
      if (picked != null) {
        if (_matchedVideoIds.length >= _maxMatchedVideoIds) {
          _matchedVideoIds.remove(_matchedVideoIds.keys.first);
        }
        _matchedVideoIds[cacheKey] = picked;
      }
      return picked;
    } catch (_) {
      return null;
    }
  }

  /// Another upload of exactly this song: the same title (tags like "Official
  /// Audio" aside), the same primary artist, and a length within 3 seconds.
  Future<String?> _findSameSong(String id, String title, String artist, int lengthS) async {
    try {
      final query = artist.trim().isNotEmpty ? '$title $artist' : title;
      final songs = await _search.search(query, 'track');
      final wantTitle = _plainTitle(title);
      final wantArtist = _primaryArtist(artist);
      String? fallback;
      for (final s in songs) {
        if (s.id == id || s.id.length != 11) continue;
        if (_plainTitle(s.title) != wantTitle) continue;
        if (wantArtist.isNotEmpty && !s.artist.toLowerCase().contains(wantArtist)) continue;
        final len = _seconds(s.duration);
        if (len <= 0 || (len - lengthS).abs() > 3) continue;
        if (s.isExplicit == true) return s.id;
        fallback ??= s.id;
      }
      return fallback;
    } catch (_) {}
    return null;
  }

  static String _plainTitle(String t) => t
      .toLowerCase()
      .replaceAll(
          RegExp(r'\s*[(\[][^)\]]*(official|lyric|audio|video|visuali[sz]er|hd|hq)[^)\]]*[)\]]'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  static String _primaryArtist(String a) =>
      a.toLowerCase().split(RegExp(r',|&| x | feat\.?| ft\.?')).first.trim();

  /// "3:45" or "1:02:03" in seconds; 0 when it isn't a length.
  static int _seconds(String text) {
    final parts = text.trim().split(':');
    if (parts.length < 2 || parts.length > 3) return 0;
    var total = 0;
    for (final p in parts) {
      final n = int.tryParse(p);
      if (n == null) return 0;
      total = total * 60 + n;
    }
    return total;
  }

  Map<String, String> _withUa(Map<String, String> res) => {
        ...res,
        'user_agent': res['userAgent'] ?? res['user_agent'] ?? '',
      };

  /// Drop a cached URL after a playback failure so the next attempt re-resolves.
  void markVideoAsFailed(String videoId) => _resolver.invalidate(videoId);
  void invalidateMemoryCache(String videoId) => _resolver.invalidate(videoId);
  void resetCircuit() => _resolver.resetCircuit();

  /// Drop EVERY cached stream URL. googlevideo URLs are bound to the IP they
  /// were resolved from, so after a WiFi<->mobile switch all of them 403 —
  /// re-resolving fresh beats burning heal attempts on dead URLs.
  void invalidateAllStreams() {
    _resolver.clear();
    // The URLs that drive playback live in the native URL cache, so clear it too;
    // clearing only the Dart resolver would leave the native side serving a dead
    // IP-bound URL after a network switch.
    NativeAudioEngine.clearUrlCache();
  }

  void dispose() {}
}
