// lib/services/lyrics_service.dart

import 'dart:async';
import 'package:auvy/core/utils/html_entities.dart';
import 'package:auvy/core/utils/safe_network.dart';
import 'dart:convert';
import 'package:auvy/services/event_log.dart';
import 'package:auvy/logic/track_identity.dart'
    show kDifferentRecordingMs, durationMsFromDisplayString;
import 'package:auvy/data/lyrics_model.dart';
import 'package:auvy/logic/audio_cache_manager.dart';
import 'package:auvy/services/updater_service.dart' show UpdaterService;
import 'package:auvy/services/http_pool.dart';
import 'package:auvy/services/listening_policy.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// One lyrics source (lrclib, NetEase, …). [fetchLyrics] returns null when the
/// source has nothing for the track.
abstract class LyricsProvider {
  String get providerId;
  Future<LyricsData?> fetchLyrics(String title, String artist, {String? durationMs});
}

/// Edge cache in front of the lyrics providers. The scan below asks every
/// provider (lrclib, NetEase, KuGou, lyrics.ovh) for every track, so the same
/// popular song was fetched from these community services once per listener.
/// Through the Worker, repeat requests are answered by Cloudflare's cache, and a
/// manual refetch (which rotates to a different source) is fast too.
///
/// The direct path is kept: if the Worker can't answer, the provider is asked
/// directly, so one broken route can't take lyrics down for everyone.
class _LyricsEdge {
  /// Only the FIRST failure pays the timeout. Without this, a Worker outage would
  /// add the edge timeout to every one of the five sources, on every track, for
  /// the whole session — turning a fast-enough scan into a visible stall.
  static bool _down = false;
  static DateTime? _downAt;
  static const Duration _retryAfter = Duration(minutes: 5);
  static const Duration _timeout = Duration(seconds: 3);
  /// Count of genuine HTTP responses (200/404) received from edge or direct
  /// providers — lets LyricsService distinguish "every source answered 404/empty"
  /// from an offline or timed-out scan so outages never poison the 30-day cache.
  static int httpResponses = 0;

  static bool get _usable {
    if (!_down) return true;
    if (_downAt != null && DateTime.now().difference(_downAt!) > _retryAfter) {
      _down = false; // give the edge another chance later in a long session
      return true;
    }
    return false;
  }

  static void _markDown() {
    _down = true;
    _downAt = DateTime.now();
  }

  /// GET one lyric-catalogue call: the Worker's cached mirror first, then [direct].
  /// Returns the response body, or null when neither could answer.
  static Future<String?> get({
    required String source,
    required Map<String, String> params,
    required Uri direct,
    Map<String, String> directHeaders = const {},
    Duration directTimeout = const Duration(seconds: 6),
  }) async {
    if (ListeningPolicy.offlineMode) return null;
    if (_usable) {
      try {
        final uri = Uri.parse('https://${UpdaterService.updateHost}/lyrics')
            .replace(queryParameters: {'source': source, ...params});
        final res = await HttpPool().getClient().get(uri, headers: const {
          'Accept': 'application/json',
        }).timeout(_timeout);
        // 404 is a real "no lyrics here" answer from lrclib/lyrics.ovh — the
        // caller's own parse handles it. Only reaching for the upstream on a
        // TRANSPORT failure keeps a negative answer cached instead of doubling
        // every miss into two requests.
        if (res.statusCode == 200 && res.body.isNotEmpty) {
          httpResponses++;
          return res.body;
        }
        if (res.statusCode == 404) {
          httpResponses++;
          return null;
        }
      } catch (_) {
        _markDown();
      }
    }
    try {
      final res = await HttpPool().getClient().get(direct, headers: directHeaders).timeout(directTimeout);
      if (res.statusCode == 200) {
        httpResponses++;
        return res.body;
      }
      if (res.statusCode == 404) {
        httpResponses++;
      }
    } catch (_) {}
    return null;
  }
}

class LrcLibProvider implements LyricsProvider {
  @override
  String get providerId => "lrclib";

  @override
  Future<LyricsData?> fetchLyrics(String title, String artist, {String? durationMs}) async {
    try {
      final queryParams = {'track_name': title, 'artist_name': artist};
      final body = await _LyricsEdge.get(
        source: 'lrclib',
        params: queryParams,
        direct: Uri.parse("https://lrclib.net/api/get")
            .replace(queryParameters: queryParams),
        directHeaders: const {
          'User-Agent': 'AuvyMusicPlayer/1.0 (Mobile; Android)',
          'Accept': 'application/json',
        },
      );
      if (body != null) return LyricsData.fromJson(jsonDecode(body));
    } catch (_) {}
    return null;
  }
}

class KuGouProvider implements LyricsProvider {
  @override
  String get providerId => "kugou";

  @override
  Future<LyricsData?> fetchLyrics(String title, String artist, {String? durationMs}) async {
    try {
      // KuGou's search is case-sensitive, and the scan hands it a lowercased query
      // ("queen - bohemian rhapsody" finds nothing, "Queen - Bohemian Rhapsody" finds
      // 10). Both spellings are tried because neither always wins ("ac/dc -
      // thunderstruck" works as is, while title case turns it into "Ac/dc"); the
      // second request only happens when the first finds nothing.
      Future<String?> search(String keyword) => _LyricsEdge.get(
            source: 'kugou-search',
            params: {'keyword': keyword},
            direct: Uri.parse(
                'https://lyrics.kugou.com/search?ver=1&man=yes&client=pc'
                '&keyword=${Uri.encodeComponent(keyword)}'),
            directTimeout: const Duration(seconds: 5),
          );

      List? candidatesOf(String? body) {
        if (body == null) return null;
        try {
          final list = (jsonDecode(body) as Map)['candidates'] as List?;
          return (list == null || list.isEmpty) ? null : list;
        } catch (_) {
          return null;
        }
      }

      final asGiven = "$artist - $title";
      var candidates = candidatesOf(await search(asGiven));
      if (candidates == null) {
        final titled = _titleCase(asGiven);
        if (titled != asGiven) candidates = candidatesOf(await search(titled));
      }

      if (candidates != null && candidates.isNotEmpty) {
        final targetMs = int.tryParse(durationMs ?? '');
        LyricsData? fallback;
        final limit = candidates.length < 3 ? candidates.length : 3;
        for (var i = 0; i < limit; i++) {
          final cand = candidates[i];
          final id = cand['id'];
          // `accesskey` in lowercase, in both places: /search returns the field under
          // that name, and /download only accepts that spelling (camelCase gets an HTTP
          // 200 with a "Bad Request" body).
          final accessKey = cand['accesskey'] ?? cand['accessKey'];
          if (accessKey == null) continue;
          // KuGou reports the matched song's duration (ms) — keep it so the
          // scorer can duration-match this candidate too.
          final durMs = cand['duration'];

          final contentBody = await _LyricsEdge.get(
            source: 'kugou-download',
            params: {'id': '$id', 'accesskey': '$accessKey'},
            direct: Uri.https('lyrics.kugou.com', '/download', {
              'ver': '1',
              'client': 'pc',
              'id': '$id',
              'accesskey': '$accessKey',
              'fmt': 'lrc',
              'charset': 'utf8',
            }),
            directTimeout: const Duration(seconds: 5),
          );
          if (contentBody == null) continue;
          final contentData = jsonDecode(contentBody);
          final base64Content = contentData['content'] as String?;
          if (base64Content == null) continue;
          final rawLrc = utf8.decode(base64.decode(base64Content));
          final parsed = LyricsData.fromJson({
            // KuGou's candidate id is a string; LyricsData.fromJson wants an int, so coerce
            // it.
            'id': id is int ? id : (int.tryParse('$id') ?? '$id'.hashCode.abs()),
            'trackName': title,
            'artistName': artist,
            'albumName': 'KuGou Matrix',
            'duration': (durMs is num ? durMs / 1000.0 : 0),
            'instrumental': false,
            'plainLyrics': rawLrc
                .replaceAll(RegExp(r'\[\d+:\d+(?:[.:]\d+)?\]'), '')
                .replaceAll(RegExp(r'^\[[a-zA-Z]+:[^\]]*\]\s*$', multiLine: true), '')
                .replaceAll(RegExp(r'\n{3,}'), '\n\n')
                .trim(),
            'syncedLyrics': rawLrc,
          });
          final clean = LyricsService.censoredWords(parsed) == 0;
          final fullTiming = targetMs == null ||
              !LyricsService.isSyncedTimelineTruncated(parsed, targetMs);
          if (clean && fullTiming) return parsed;
          fallback ??= parsed;
        }
        return fallback;
      }
    } catch (e) {
      // Logged, not swallowed, so a broken provider can be told apart from one that
      // found nothing.
      print('ERROR: kugou provider failed: $e');
    }
    return null;
  }

  /// "queen - bohemian rhapsody" → "Queen - Bohemian Rhapsody".
  ///
  /// Only the first letter of each whitespace-separated word, deliberately: this
  /// is undoing the scan's lowercasing for a case-sensitive upstream, not trying
  /// to guess an artist's real typography.
  static String _titleCase(String s) => s.replaceAllMapped(
        RegExp(r'(^|\s)(\S)'),
        (m) => '${m[1]}${m[2]!.toUpperCase()}',
      );
}

/// NetEase Cloud Music — a very strong SYNCED-lyrics catalogue (free, no key).
/// Search → resolve the song id → pull its LRC. Adds a distinct, independent
/// source so a refetch has a real alternative to rotate to, and so the scorer
/// has more synced candidates to choose the most reliable from.
class NetEaseProvider implements LyricsProvider {
  @override
  String get providerId => "netease";

  static const Map<String, String> _headers = {
    'User-Agent': 'Mozilla/5.0 (Linux; Android 12; Mobile) AppleWebKit/537.36',
    'Referer': 'https://music.163.com',
    'Accept': 'application/json',
  };

  @override
  Future<LyricsData?> fetchLyrics(String title, String artist, {String? durationMs}) async {
    try {
      final s = "$title $artist";
      final searchBody = await _LyricsEdge.get(
        source: 'netease-search',
        params: {'s': s},
        // Not `/api/search/get/web`: outside China that endpoint returns an encrypted
        // blob instead of the song list. `/api/search/get` returns plain JSON
        // everywhere.
        direct: Uri.parse("https://music.163.com/api/search/get"
            "?s=${Uri.encodeQueryComponent(s)}&type=1&offset=0&limit=5"),
        directHeaders: _headers,
        directTimeout: const Duration(seconds: 5),
      );
      if (searchBody == null) return null;

      final sd = jsonDecode(searchBody);
      // Defensive: `result` is an OBJECT here, but the region-encrypted variant of
      // this API returns it as a hex STRING. Checking the type means a future
      // upstream change degrades to "no NetEase candidate" instead of throwing
      // into the catch-all and looking identical to "this song has no lyrics".
      final result = sd is Map ? sd['result'] : null;
      final songs = result is Map ? result['songs'] as List? : null;
      if (songs == null || songs.isEmpty) return null;

      // Check up to the top 3 matching NetEase entries if #0 is censored or has
      // a truncated timeline (NetEase frequently lists a censored/cut upload at
      // #0 right above a full uncensored synced upload at #1/#2). Zero extra
      // calls when #0 is already clean and full-length.
      final targetMs = int.tryParse(durationMs ?? '');
      LyricsData? fallback;
      final limit = songs.length < 3 ? songs.length : 3;
      final creditLineRx = RegExp(
        r'^\[\d+:\d+(?:[.:]\d+)?\]\s*(?:作词|作曲|编曲|制作人|混音|母带|监制|录音|和声)\s*[:：].*$',
        multiLine: true,
      );
      for (var i = 0; i < limit; i++) {
        final song = songs[i];
        if (song is! Map) continue;
        final id = song['id'];
        if (id == null) continue;
        final name = (song['name'] ?? title).toString();
        final artists = (song['artists'] as List?)
                ?.map((a) => (a['name'] ?? '').toString())
                .where((s) => s.isNotEmpty)
                .join(', ') ??
            artist;
        final durMs = song['duration'];

        final lyricBody = await _LyricsEdge.get(
          source: 'netease-lyric',
          params: {'id': '$id'},
          direct: Uri.https('music.163.com', '/api/song/lyric', {
            'id': '$id',
            'lv': '1',
            'kv': '1',
            'tv': '-1',
          }),
          directHeaders: _headers,
          directTimeout: const Duration(seconds: 5),
        );
        if (lyricBody == null) continue;

        final ld = jsonDecode(lyricBody);
        final rawSynced = (ld['lrc']?['lyric'] as String?) ?? '';
        final synced = rawSynced
            .replaceAll(creditLineRx, '')
            .replaceAll(RegExp(r'\n{2,}'), '\n')
            .trim();
        final plainFallback = (ld['klyric']?['lyric'] as String?) ?? '';
        final hasSynced = synced.isNotEmpty;
        if (!hasSynced && plainFallback.trim().isEmpty) continue;

        final parsed = LyricsData.fromJson({
          'id': id is int ? id : (id.hashCode),
          'trackName': name,
          'artistName': artists,
          'albumName': 'NetEase',
          'duration': (durMs is num ? durMs / 1000.0 : 0),
          'instrumental': false,
          'plainLyrics': hasSynced
              ? synced.replaceAll(RegExp(r'\[\d+:\d+(?:[.:]\d+)?\]'), '').trim()
              : plainFallback.trim(),
          'syncedLyrics': hasSynced ? synced : '',
        });
        final clean = LyricsService.censoredWords(parsed) == 0;
        final fullTiming = targetMs == null ||
            !LyricsService.isSyncedTimelineTruncated(parsed, targetMs);
        if (clean && fullTiming) return parsed;
        fallback ??= parsed;
      }
      return fallback;
    } catch (_) {}
    return null;
  }
}

/// Plain-lyrics last resort (api.lyrics.ovh). No synced timing, but a wide
/// catalogue, so when the synced providers miss, a refetch can still surface
/// SOMETHING rather than depending on a single source.
class LyricsOvhProvider implements LyricsProvider {
  @override
  String get providerId => "lyrics.ovh";

  @override
  Future<LyricsData?> fetchLyrics(String title, String artist, {String? durationMs}) async {
    try {
      final body = await _LyricsEdge.get(
        source: 'ovh',
        params: {'artist': artist, 'title': title},
        direct: Uri.parse(
            "https://api.lyrics.ovh/v1/${Uri.encodeComponent(artist)}/${Uri.encodeComponent(title)}"),
      );
      if (body != null) {
        final data = jsonDecode(body);
        final plain = (data['lyrics'] as String?)?.trim();
        if (plain != null && plain.isNotEmpty) {
          return LyricsData.fromJson({
            'id': '$title-$artist'.hashCode.abs(),
            'trackName': title,
            'artistName': artist,
            'albumName': '',
            'duration': 0,
            'instrumental': false,
            'plainLyrics': plain,
            'syncedLyrics': '',
          });
        }
      }
    } catch (_) {}
    return null;
  }
}

/// A scored lyrics candidate: the fetched data, which source produced it, and
/// how good a match it is. The scan keeps the highest-scoring one.
class _ScoredLyrics {
  final LyricsData data;
  final String source;
  final double score;
  _ScoredLyrics(this.data, this.source, this.score);
}

class LyricsService {
  // Singleton Pattern
  static final LyricsService _instance = LyricsService._internal();
  factory LyricsService() => _instance;
  LyricsService._internal();

  static const String _baseUrl = "https://lrclib.net/api";

  // All sources scanned CONCURRENTLY (not first-hit-wins). The scorer decides
  // the winner, so order here is irrelevant — it only affects tie-break trust.
  final List<LyricsProvider> _externalProviders = [
    LrcLibProvider(),
    NetEaseProvider(),
    KuGouProvider(),
    LyricsOvhProvider(),
  ];

  // Pseudo-source id for the lrclib /search candidate (kept distinct so refetch
  // can rotate past it too).
  static const String _searchSourceId = 'lrclib-search';

  // RAM Cache
  final Map<String, _CachedLyrics> _cache = {};

  // Track failed lookups to avoid retrying immediately
  final Set<String> _failedLookups = {};

  /// Remembers songs no source has lyrics for. `_failedLookups` above lasts only
  /// 45 seconds so network failures retry, but a song with no lyrics anywhere
  /// returns the same nothing every time, and a full scan costs several requests.
  /// A definitive miss (every source reachable, none had it) is kept on disk with
  /// a TTL, since lyrics do get added later.
  static const String _kNoLyricsKey = 'auvy_lyrics_absent_v1';
  static const Duration _absentTtl = Duration(days: 30);
  static const int _absentCap = 600;
  Map<String, int> _absent = {};
  bool _absentLoaded = false;
  Timer? _absentSave;

  Future<void> _loadAbsent() async {
    if (_absentLoaded) return;
    _absentLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kNoLyricsKey);
      if (raw == null || raw.isEmpty) return;
      final now = DateTime.now().millisecondsSinceEpoch;
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      var kept = 0, dropped = 0;
      decoded.forEach((k, v) {
        final ts = (v as num?)?.toInt() ?? 0;
        if (now - ts > _absentTtl.inMilliseconds) {
          dropped++;
          return;
        }
        _absent[k] = ts;
        kept++;
      });
      print('lyrics: $kept song(s) known to have none '
          '(${dropped} expired and will be re-checked) — that many multi-source '
          'scans this session will not happen');
    } catch (_) {}
  }

  void _persistAbsent() {
    _absentSave?.cancel();
    _absentSave = Timer(const Duration(seconds: 5), () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_kNoLyricsKey, jsonEncode(_absent));
      } catch (_) {}
    });
  }

  void _rememberAbsent(String cacheKey) {
    _absent[cacheKey] = DateTime.now().millisecondsSinceEpoch;
    while (_absent.length > _absentCap) {
      _absent.remove(_absent.keys.first);
    }
    _persistAbsent();
  }

  void _forgetAbsent(String cacheKey) {
    if (_absent.remove(cacheKey) != null) {
      _persistAbsent();
    }
  }

  bool _knownAbsent(String cacheKey) {
    final ts = _absent[cacheKey];
    if (ts == null) return false;
    if (DateTime.now().millisecondsSinceEpoch - ts > _absentTtl.inMilliseconds) {
      _absent.remove(cacheKey);
      return false;
    }
    return true;
  }

  // Track pending requests to avoid duplicate network calls
  final Map<String, Future<LyricsData?>> _pendingRequests = {};

  // Per-song memory of which sources have already been chosen, so a REFETCH
  // deliberately rotates to a DIFFERENT source instead of returning the same
  // pick again. Reset when it has cycled through everything or on cache clear.
  final Map<String, Set<String>> _rejectedSources = {};

  /// [keepSourceRotation] keeps the per-song record of which sources were already
  /// chosen. A manual refetch clears the cached answer but must keep that record,
  /// or it would pick the same top source again and return identical lyrics while
  /// claiming to rotate. Other callers clear it, so a song reopened much later
  /// starts from the best source again.
  Future<void> clearCacheForSong(String songId,
      {String? title, String? artist, bool keepSourceRotation = false}) async {
    print("Clearing lyrics cache for song: $songId"
        "${keepSourceRotation ? ' (keeping source rotation)' : ''}");
    await _loadAbsent();
    // Prefer the exact normalized cache key when title + artist are known so
    // "(feat. …)" suffixes match and short titles like "Go" never evict other songs.
    final String? exactKey = (title != null && artist != null)
        ? _cacheKeyFor(title, artist).toLowerCase()
        : null;
    final String? cleanTitle = title != null
        ? title
            .toLowerCase()
            .replaceAll(RegExp(r'\s*[(\[]\s*(feat|ft|with)\b[^)\]]*[)\]]'), '')
            .trim()
        : null;
    final idLower = songId.toLowerCase();
    bool matches(String key) {
      final k = key.toLowerCase();
      if (exactKey != null && k == exactKey) return true;
      if (idLower.isNotEmpty && k.contains(idLower)) return true;
      if (exactKey == null && cleanTitle != null && cleanTitle.isNotEmpty) {
        return k.startsWith('$cleanTitle:');
      }
      return false;
    }
    _cache.removeWhere((key, value) => matches(key));
    _failedLookups.removeWhere(matches);
    // Also drop the remembered miss and persist the removal so a restart does
    // not resurrect the old 30-day absence entry.
    final absentBefore = _absent.length;
    _absent.removeWhere((k, _) => matches(k));
    if (_absent.length != absentBefore) _persistAbsent();
    _pendingRequests.removeWhere((key, value) => matches(key)); // drop this song's in-flight/settled miss so refetch truly re-hits the network
    // Kept for a refetch, cleared for a re-open — see keepSourceRotation.
    if (!keepSourceRotation) {
      _rejectedSources.removeWhere((key, value) => matches(key));
    }

    // The saved copy stays on disk until a replacement is found: deleted
    // here, a refetch offline or on a bad network lost the lyrics for good.
    // The next fetch skips it and falls back to it if nothing turns up.
    _diskStale.add(songId);
    if (_diskStale.length > 200) _diskStale.remove(_diskStale.first);
  }

  /// Songs whose saved lyrics a refetch asked to replace (see clearCacheForSong).
  final Set<String> _diskStale = {};

  /// Bumped by a forced fetch, so a scan it superseded doesn't save its pick
  /// over the refetch's when it finishes later.
  final Map<String, int> _fetchGen = {};

  void clearAllCache() {
    _cache.clear();
    _failedLookups.clear();
    _absent.clear();
    _persistAbsent();
    _rejectedSources.clear();
    print("Cleared all lyrics cache");
  }

  String _cleanTitle(String title) {
    return title
      .toLowerCase()
      .replaceAll(RegExp(r'\(.*?\)\s*'), '')
      .replaceAll(RegExp(r'\[.*?\]\s*'), '')
      .replaceAll(RegExp(r'\s*-\s*topic\s*$', caseSensitive: false), '')
      .replaceAll(RegExp(r'\s*-\s*official.*$', caseSensitive: false), '')
      .replaceAll(RegExp(r'\s*explicit\s*', caseSensitive: false), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  }

  String _cleanArtist(String artist) {
    return artist
      .toLowerCase()
      .split(RegExp(
          r'\s*(?:,|;|&|\+|/|×)\s*|\s+(?:feat\.?|ft\.?|featuring|with|x)\s+',
          caseSensitive: false))
      .first
      .replaceAll(RegExp(r'\s*-\s*topic\s*$', caseSensitive: false), '')
      .trim();
  }

  // ---------------------------------------------------------------------------
  // MULTI-SOURCE SCAN + SCORING
  // ---------------------------------------------------------------------------

  /// Query EVERY (non-excluded) source concurrently, score each returned
  /// candidate, and return the single best. This is what makes lyrics reliable:
  /// instead of trusting whichever source answers first, all of them are compared
  /// and it keeps the most trustworthy synced/duration-matched result.
  Future<_ScoredLyrics?> _scanAllSources(
    String title,
    String artist, {
    String? durationMs,
    Set<String> exclude = const {},
  }) async {
    final cleanTitle = _cleanTitle(title);
    final cleanArtist = _cleanArtist(artist);
    final targetMs = int.tryParse(durationMs ?? '');

    final tasks = <Future<_ScoredLyrics?>>[];

    for (final p in _externalProviders) {
      if (exclude.contains(p.providerId)) continue;
      tasks.add(_fetchScored(p, cleanTitle, cleanArtist, title, artist, durationMs, targetMs));
    }
    if (!exclude.contains(_searchSourceId)) {
      tasks.add(_searchScored(cleanTitle, cleanArtist, title, artist, targetMs));
    }

    if (tasks.isEmpty) return null;

    // Settle early when a clearly correct candidate arrives (synced, right title,
    // matching duration ⇒ score ≥ 95); otherwise wait for all sources and pick the
    // best. Future.wait always resolves, so a problem in the early-exit race can
    // never lose a result.
    const double confident = 95.0;
    final gathered = <_ScoredLyrics>[];
    final fast = Completer<void>();
    for (final t in tasks) {
      // ignore: unawaited_futures
      t.then((r) {
        if (r != null && r.score > 0) {
          gathered.add(r);
          if (r.score >= confident && !fast.isCompleted) fast.complete();
        }
      }).catchError((_) {});
    }
    // Whichever comes first: a confident hit, or every source finishing.
    final allDone = Future.wait(tasks).then((_) {});
    await Future.any([fast.future, allDone]);

    final results = List<_ScoredLyrics>.from(gathered)
      ..sort((a, b) => b.score.compareTo(a.score));
    if (results.isEmpty) return null;
    final best = results.first;
    if (best.score <= 0) return null;

    // Refuse a candidate for a different recording. The scorer only penalises a
    // large duration gap, which lets such a candidate win when nothing better
    // exists, but its timings can't line up at any offset. "No lyrics found" beats
    // lyrics that drift further off with every line.
    //
    // Only refused when both durations are known; a missing duration proves
    // nothing. The threshold matches the scorer's "likely a different version"
    // bucket, so the two agree.
    if (targetMs != null && targetMs > 0) {
      final candMs = _durationMsOf(best.data);
      if (candMs > 0 && (candMs - targetMs).abs() > _versionMismatchMs) {
        // logEvent, not print: a refusal is the reason NOTHING appeared on
        // screen, which is the harder half of "why are the lyrics wrong" and
        // belongs in the event log beside the choice it replaces.
        logEvent('Lyrics REFUSED for \'$title\': best candidate is '
            '${(candMs / 1000).toStringAsFixed(0)}s against a '
            '${(targetMs / 1000).toStringAsFixed(0)}s track — a different '
            'recording, so its timings cannot fit');
        return null;
      }
    }
    // Log whether the version check ran. A score with no duration bonus looks the
    // same as a verified one otherwise.
    final vs = targetMs == null || targetMs <= 0
        ? 'no target length — VERSION CHECK SKIPPED'
        : 'vs ${(targetMs / 1000).toStringAsFixed(0)}s target';
    logEvent("Lyrics chose '${best.source}' "
        "(${best.score.toStringAsFixed(0)}, $vs) for '$title'");
    return best;
  }

  Future<_ScoredLyrics?> _fetchScored(
    LyricsProvider provider,
    String cleanTitle,
    String cleanArtist,
    String rawTitle,
    String rawArtist,
    String? durationMs,
    int? targetMs,
  ) async {
    try {
      // Try the cleaned query first, then the raw query within the same source, each
      // bounded by a timeout.
      //
      // 10 s because a source tries the Worker cache before the provider, so the
      // first request that finds the edge unreachable pays both timeouts. After that
      // `_LyricsEdge` remembers the outage and goes direct. The 12 s whole-scan cap
      // still bounds the wait, and a confident hit short-circuits both.
      var data = await provider
          .fetchLyrics(cleanTitle, cleanArtist, durationMs: durationMs)
          .timeout(const Duration(seconds: 10), onTimeout: () => null);
      if (data == null && (cleanTitle != rawTitle.toLowerCase() || cleanArtist != rawArtist.toLowerCase())) {
        data = await provider
            .fetchLyrics(rawTitle, rawArtist, durationMs: durationMs)
            .timeout(const Duration(seconds: 7), onTimeout: () => null);
      }
      if (data == null) return null;

      final score = _score(data, rawTitle, rawArtist, provider.providerId, targetMs: targetMs);
      if (score <= 0) return null;
      return _ScoredLyrics(data, provider.providerId, score);
    } catch (_) {
      return null;
    }
  }

  /// lrclib's free-text `/search`, through the edge cache. Shared by the normal
  /// scan and the relaxed refetch pass so both hit the SAME cache key for the
  /// same query.
  Future<String?> _lrcLibSearch(String q) => _LyricsEdge.get(
        source: 'lrclib-search',
        params: {'q': q},
        direct: Uri.parse('$_baseUrl/search').replace(queryParameters: {'q': q}),
        directHeaders: const {'User-Agent': 'AuvyMusicPlayer/1.0 (Mobile; Android)'},
        directTimeout: const Duration(seconds: 7),
      );

  /// lrclib /search returns MANY matches — score them all and keep the best,
  /// as an extra recall source (catches tracks /get misses).
  Future<_ScoredLyrics?> _searchScored(
    String cleanTitle,
    String cleanArtist,
    String rawTitle,
    String rawArtist,
    int? targetMs,
  ) async {
    try {
      final body = await _lrcLibSearch('$cleanTitle $cleanArtist');
      if (body == null) return null;

      final List<dynamic> results = jsonDecode(body);
      _ScoredLyrics? best;
      for (final r in results.take(15)) {
        final rawName = (r['trackName'] ?? '').toString().toLowerCase();
        final rawAlbum = (r['albumName'] ?? '').toString().toLowerCase();
        // Skip obviously-wrong censored variants.
        if (rawName.contains('clean') ||
            rawName.contains('censored') ||
            rawName.contains('radio edit') ||
            rawAlbum.contains('(clean)') ||
            rawAlbum.contains('clean version')) {
          continue;
        }
        final data = LyricsData.fromJson(r as Map<String, dynamic>);
        final score = _score(data, rawTitle, rawArtist, _searchSourceId, targetMs: targetMs);
        if (score > 0 && (best == null || score > best.score)) {
          best = _ScoredLyrics(data, _searchSourceId, score);
        }
      }
      return best;
    } catch (_) {}
    return null;
  }

  /// LAST-RESORT pass for a manual refetch that found nothing: rotate the QUERY
  /// shape, not just the source. Tries title-only, dash-stripped title, and
  /// "artist title" against the widest source (lrclib /search) with a relaxed
  /// match threshold — a real user pressed Refetch, so a fuzzy hit beats none.
  Future<_ScoredLyrics?> _relaxedScan(String title, String artist, {int? targetMs}) async {
    final cleanTitle = _cleanTitle(title);
    final cleanArtist = _cleanArtist(artist);
    final dashless = cleanTitle.split(RegExp(r'\s+-\s+')).first.trim();
    final queries = <String>{
      cleanTitle,
      if (dashless.isNotEmpty && dashless != cleanTitle) '$dashless $cleanArtist',
      if (cleanArtist.isNotEmpty) '$cleanArtist $cleanTitle',
    };

    Future<_ScoredLyrics?> one(String q) async {
      try {
        final body = await _lrcLibSearch(q);
        if (body == null) return null;
        final List<dynamic> results = jsonDecode(body);
        _ScoredLyrics? best;
        for (final r in results.take(10)) {
          final data = LyricsData.fromJson(r as Map<String, dynamic>);
          final score = _score(data, title, artist, _searchSourceId,
              targetMs: targetMs, relaxed: true);
          if (score > 0 && (best == null || score > best.score)) {
            best = _ScoredLyrics(data, _searchSourceId, score);
          }
        }
        return best;
      } catch (_) {
        return null;
      }
    }

    final candidates =
        (await Future.wait(queries.map(one))).whereType<_ScoredLyrics>().toList();
    if (candidates.isEmpty) return null;
    candidates.sort((a, b) => b.score.compareTo(a.score));
    return candidates.first;
  }

  /// Reliability/popularity score for a candidate. Higher = better:
  /// synced timing, matching duration, matching title/artist, completeness, and
  /// a small per-source trust weight break ties. Returns <=0 to reject.
  /// [relaxed] (manual-refetch last resort) lowers the title-match rejection bar.
  /// Words masked by a lyrics site:
  ///  • star/bullet/underscore masks ("f*ck", "sh*t", "n***a", "motherf***er", "f__k", "****")
  ///  • double/multi-hyphen redactions ("Met the --in the club", "Keep the --Jump", "f--k")
  ///  • single-hyphen word redactions ("Rich -,", "My bougie - be actin'", "my - gon' bleed")
  ///  • truncated-swear hyphens ("Walk that ni- down", "Talk yo' sh-")
  ///  • single-hyphen profanity masks ("f-ck", "sh-t", "b-tch", "n-gga")
  ///  • explicit censor tags ("[censored]", "(bleep)", "[expletive]")
  /// The owner wants the words as sung, never censored.
  static final RegExp _censored = RegExp(
      r"\b[a-z]{1,8}[*•_]{1,6}[a-z']{1,6}\b"
      r"|(?<![*•_])\b[a-z]{1,8}[*•_]{2,6}(?![a-z*•_])"
      r"|(?<![a-z*•_])(?:[*•]{2,}|_{3,})(?![a-z*•_])"
      r"|(?:(?<=\s)|^)--+(?=[a-z]|\s+[a-z])"
      r"|(?<=[a-z])--+(?=[a-z]|\s|$)"
      r"|(?<=\s)-(?=\s|[.,!?;:\)\]]|$)"
      r"|^-(?=\s+[a-z]|[.,!?;:])"
      r"|\b(?:ni|nig|fu|fuc|sh|shi|bi|bit|pu|pus|mf|muthaf|motherf)-(?=\s|[.,!?;:\)\]]|$)"
      r"|\b(?:f-ck\w*|sh-t\w*|b-tch\w*|n-gg\w*|p-ssy|c-nt\w*|d-ck\w*|a-shole\w*|m-therf\w*)\b"
      r"|[\[(](?:censored|explicit|bleep|expletive)[\])]",
      caseSensitive: false);

  /// Bumped whenever [_censored] or provider uncensored fallback expands so
  /// previously cached censored lyrics on disk auto-heal once.
  static const int _kCensorCheckVersion = 3;

  /// Bumped when synced-timeline coverage checks are added so cached truncated
  /// LRCs (e.g. a 2:49 cut saved under a 5:10 duration) auto-heal once.
  static const int _kTimingCheckVersion = 1;

  /// Start timestamp (ms) of the last non-empty synced line, or 0 if unsynced.
  static int lastSyncedLineMs(LyricsData d) {
    for (var i = d.lines.length - 1; i >= 0; i--) {
      if (d.lines[i].words.trim().isNotEmpty) {
        return d.lines[i].startTime.inMilliseconds;
      }
    }
    return d.lines.isNotEmpty ? d.lines.last.startTime.inMilliseconds : 0;
  }

  /// True when synced lyrics stop far short of [targetMs] (< 65% of a track
  /// longer than 60s) or run > 15s past it — a strong sign the LRC was timed to
  /// a shortened/video/extended cut despite carrying matching duration metadata.
  static bool isSyncedTimelineTruncated(LyricsData d, int targetMs) {
    if (d.lines.isEmpty || targetMs <= 60000) return false;
    final lastMs = lastSyncedLineMs(d);
    if (lastMs <= 0) return false;
    return lastMs < (targetMs * 0.65).round() || lastMs > targetMs + 15000;
  }

  /// How many masked words [d] has (in its synced lines, or its plain text).
  static int censoredWords(LyricsData d) {
    final text = d.lines.isNotEmpty ? d.lines.map((l) => l.words).join('\n') : d.plainLyrics;
    return _censored.allMatches(text).length;
  }

  double _score(LyricsData d, String targetTitle, String targetArtist, String source, {int? targetMs, bool relaxed = false}) {
    final hasSynced = d.lines.isNotEmpty;
    final plain = d.plainLyrics.trim();
    if (!hasSynced && plain.isEmpty) return -1; // nothing usable
    if (d.instrumental && !hasSynced && plain.isEmpty) return -1;

    final tSim = _similarity(_cleanTitle(d.trackName), _cleanTitle(targetTitle));
    final aSim = _similarity(_cleanArtist(d.artistName), _cleanArtist(targetArtist));
    // Reject a clearly-wrong song when the source returns real metadata.
    if (d.trackName.trim().isNotEmpty && tSim < (relaxed ? 0.25 : 0.4)) return -1;

    // In relaxed mode, a loose title match must be backed by a matching artist (and
    // vice versa). A shared opening phrase alone ("Touch and Kiss" vs "Touch and
    // Go") must not win; wrong lyrics are worse than none. Either signal alone still
    // passes, which covers what relaxed mode is for:
    //
    //   • same artist, renamed version (live/remix/remaster) → low tSim, high aSim
    //   • right song, messy artist metadata (compilations)   → high tSim, low aSim
    if (relaxed && tSim < 0.4 && aSim < 0.6) return -1;

    double s = 0;
    s += hasSynced ? 50.0 : 12.0; // synced lyrics are what users actually want
    s += tSim * 25.0;
    s += aSim * 12.0;

    if (targetMs != null && targetMs > 0) {
      final candMs = _durationMsOf(d);
      if (candMs > 0) {
        final diff = (candMs - targetMs).abs();
        if (diff <= 3000) {
          s += 30.0; // almost certainly the right version
        } else if (diff <= _versionMismatchMs) {
          s += 10.0;
        } else {
          // Scored down here AND refused outright by the caller. The penalty
          // alone let a mismatch win whenever nothing better existed, which is
          // how words from another recording reached the screen.
          s -= 10.0; // likely a different (live/extended/short) version
        }
      }
    }

    final lineCount = hasSynced
        ? d.lines.length
        : plain.split('\n').where((l) => l.trim().isNotEmpty).length;
    s += (lineCount > 40 ? 40 : lineCount) / 40.0 * 10.0;

    s += _sourceTrust(source);
    // Synced timeline coverage: catch LRCs that lie about `duration` metadata
    // while their timestamps stop halfway through the song (e.g. 2:49 on a 5:11
    // track, or +7s video-intro cuts). Truncated/overlong timelines stay below
    // the 95.0 early-exit threshold so full-length synced lyrics always win.
    if (hasSynced && targetMs != null && targetMs > 60000) {
      final lastMs = lastSyncedLineMs(d);
      if (isSyncedTimelineTruncated(d, targetMs)) {
        s -= 45.0;
        if (s > 85) s = 85;
      } else if (lastMs >= (targetMs * 0.80).round() && lastMs <= targetMs + 5000) {
        s += 8.0;
      }
    }
    // Censored text (masked words) ALWAYS loses to ANY uncensored candidate
    // (even plain vs synced) and never triggers the 95.0 early-exit threshold,
    // so every source is heard before settling for censored lyrics. Still stays
    // > 0 so lyrics still appear if genuinely every source is censored.
    final masked = censoredWords(d);
    if (masked > 0) {
      s = (s * 0.1).clamp(1.0, 15.0);
    }
    return s;
  }

  int _durationMsOf(LyricsData d) {
    if (d.duration > 0) return (d.duration * 1000).round();
    if (d.lines.isNotEmpty) return d.lines.last.startTime.inMilliseconds + 3000;
    return 0;
  }

  double _sourceTrust(String source) {
    switch (source) {
      case 'lrclib':
      case _searchSourceId:
        return 8.0;
      case 'netease':
        return 6.0;
      case 'kugou':
        return 5.0;
      case 'lyrics.ovh':
        return 2.0;
      default:
        return 3.0;
    }
  }

  // --- Podcast show-notes (unchanged) ---

  /// One episode's show notes from the Worker, which walks the feed at the edge
  /// and stops at the matching episode, instead of the phone downloading a
  /// possibly multi-MB feed to read one paragraph.
  ///
  /// Returns null when the Worker can't answer, so the direct parse still runs.
  ///
  /// The show is looked up here on the device and its feed URL passed in: Apple
  /// throttles by source IP, and all users share the Worker's address, so the cheap
  /// iTunes search stays local and only the feed walk is offloaded.
  Future<LyricsData?> _podcastNotesViaWorker(
      String track, String artist, String feedUrl) async {
    if (feedUrl.isEmpty) return null;
    try {
      final uri = Uri.parse('https://${UpdaterService.updateHost}/podcast/notes')
          .replace(queryParameters: {'url': feedUrl, 'episode': track});
      final res = await HttpPool().getClient().get(uri).timeout(const Duration(seconds: 12));
      if (res.statusCode != 200) return null;
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      final ep = body['episode'];
      if (ep is! Map) return null;
      final notes = (ep['notes'] ?? '').toString().trim();
      if (notes.isEmpty) return null;
      // The Worker already stripped tags and decoded entities.
      final fakeSynced = notes
          .split('\n')
          .map((l) => l.trim().isEmpty ? '[00:00.00] ' : '[00:00.00] $l')
          .join('\n');
      return LyricsData.fromJson({
        'id': track.hashCode.abs(),
        'trackName': track,
        'artistName': artist,
        'albumName': 'Podcast',
        'duration': 0,
        'instrumental': false,
        'plainLyrics': notes,
        'syncedLyrics':
            '[00:00.00] EPISODE SHOW NOTES:\n[00:00.00] \n$fakeSynced',
      });
    } catch (_) {
      return null;
    }
  }

  Future<LyricsData?> _getPodcastDescription(String track, String artist) async {
    if (ListeningPolicy.offlineMode) return null;
    try {
      final uri = Uri.parse('https://itunes.apple.com/search?term=${Uri.encodeComponent(artist)}&media=podcast&limit=5');
      final response = await HttpPool().getClient().get(uri).timeout(const Duration(seconds: 8));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        if (data['results'] != null) {
          for (var result in data['results']) {
            final showName = result['collectionName'] ?? '';
            final showArtist = result['artistName'] ?? '';

            if (_similarEnough(showName, artist, threshold: 0.7) ||
                _similarEnough(showArtist, artist, threshold: 0.7)) {

              final feedUrl = result['feedUrl']?.toString();
              if (feedUrl != null && isPublicHttpUrl(feedUrl)) {
                // Hand the resolved feed URL to the Worker to fetch just this episode's notes.
                // Everything below is the fallback, which downloads the whole feed.
                final viaWorker = await _podcastNotesViaWorker(
                    track, artist, feedUrl);
                if (viaWorker != null) return viaWorker;

                final cacheBuster = DateTime.now().millisecondsSinceEpoch;
                final separator = feedUrl.contains('?') ? '&' : '?';
                final rssBytes = await readHttpBytesBounded(
                  HttpPool().getClient(),
                  Uri.parse('$feedUrl${separator}_t=$cacheBuster'),
                  maxBytes: 8 * 1024 * 1024,
                  timeout: const Duration(seconds: 10),
                );

                if (rssBytes != null) {
                  final xmlString = utf8.decode(rssBytes, allowMalformed: true);

                  final itemRegex = RegExp(r'''<item(?:\s[^>]*)?>([\s\S]*?)<\/item>''', caseSensitive: false);
                  final titleRegex = RegExp(r'''<title>(?:<!\[CDATA\[)?([\s\S]*?)(?:\]\]>)?<\/title>''', caseSensitive: false);
                  final descRegex = RegExp(r'''<description>(?:<!\[CDATA\[)?([\s\S]*?)(?:\]\]>)?<\/description>''', caseSensitive: false);
                  final contentRegex = RegExp(r'''<content:encoded>(?:<!\[CDATA\[)?([\s\S]*?)(?:\]\]>)?<\/content:encoded>''', caseSensitive: false);

                  final matches = itemRegex.allMatches(xmlString);

                  for (final match in matches) {
                    final itemXml = match.group(1) ?? '';
                    final titleMatch = titleRegex.firstMatch(itemXml);

                    if (titleMatch != null) {
                      final epTitle = _cleanPodcastHtml(titleMatch.group(1) ?? '');

                      bool isExactMatch = _similarEnough(epTitle, track, threshold: 0.8) ||
                                          (epTitle.length > 5 && track.length > 5 &&
                                          (epTitle.toLowerCase().contains(track.toLowerCase()) ||
                                           track.toLowerCase().contains(epTitle.toLowerCase())));

                      if (isExactMatch) {
                        final descMatch = contentRegex.firstMatch(itemXml) ?? descRegex.firstMatch(itemXml);
                        if (descMatch != null) {
                          final desc = descMatch.group(1) ?? "No description available.";
                          final cleanDesc = _cleanPodcastHtml(desc);

                          final fakeSyncedLyrics = cleanDesc.split('\n').map((line) {
                            return line.trim().isEmpty ? '[00:00.00] ' : '[00:00.00] $line';
                          }).join('\n');

                          return LyricsData.fromJson({
                            'id': track.hashCode.abs(),
                            'trackName': track,
                            'artistName': artist,
                            'albumName': 'Podcast',
                            'duration': 0,
                            'instrumental': false,
                            'plainLyrics': cleanDesc,
                            'syncedLyrics': '[00:00.00] EPISODE SHOW NOTES:\n[00:00.00] \n$fakeSyncedLyrics'
                          });
                        }
                      }
                    }
                  }
                }
                break;
              }
            }
          }
        }
      }
    } catch (e) {
      print("Podcast description fetch error: $e");
    }

    return LyricsData.fromJson({
      'id': track.hashCode.abs(),
      'trackName': track,
      'artistName': artist,
      'albumName': 'Podcast',
      'duration': 0,
      'instrumental': false,
      'plainLyrics': "No show notes available for this episode.",
      'syncedLyrics': '[00:00.00] No show notes available for this episode.'
    });
  }

  String _cleanPodcastHtml(String text) {
    return text
      .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
      .replaceAll(RegExp(r'<\/p>', caseSensitive: false), '\n\n')
      .replaceAll(RegExp(r'<[^>]*>'), '')
      .replaceAllMapped(RegExp(r'[^\n]+'), (m) => decodeHtmlEntities(m[0]!))
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .trim();
  }

  // --- Public entry point ---

  /// Beyond this difference, two recordings of a song aren't the same take (a live
  /// cut, extended mix, radio edit), and lyric timings from one can't fit the
  /// other. Shared by the scorer, the refusal and the playing-row identity rule, so
  /// they agree on what "a different version" means (see [kDifferentRecordingMs]).
  static const int _versionMismatchMs = kDifferentRecordingMs;

  /// `"3:47"` / `"1:02:11"` → milliseconds, or 0 when it isn't a duration.
  ///
  /// Both the player page provider and the next-track preload need a target length
  /// for the version check, and `Song.duration` is a display string, so there is
  /// one parser for every caller. Returns 0 on anything unexpected: a wrong target
  /// would penalise the correct lyrics.
  ///
  /// Delegates to track_identity.dart, which has no dependencies so widgets can use
  /// it too.
  static int durationMsFromDisplay(String? display) =>
      durationMsFromDisplayString(display);

  /// The cache key for a lyrics lookup, normalised so one song under several
  /// spellings ("ordinary things (feat. Nonna)" by "Ariana Grande, Nonna" vs
  /// "ordinary things" by "Ariana Grande") shares one entry. Only the key is
  /// normalised; the lookup still sends the full title and artist, so this
  /// only decides whether an answer already in hand is reused.
  static String _cacheKeyFor(String track, String artist) {
    final t = track
        .toLowerCase()
        .replaceAll(RegExp(r'\s*[(\[]\s*(feat|ft|with)\b[^)\]]*[)\]]'), '')
        .trim();
    final primary = artist
        .toLowerCase()
        .split(RegExp(r'\s*(,|&|\bfeat\.|\bft\.|/)\s*'))
        .first
        .trim();
    // ":v2" retired every lyric chosen before the version check existed. Bump it
    // again when the selection rules change; it costs one re-fetch per track played.
    return '$t:$primary:v2';
  }

  /// Fetches lyrics for [track]/[artist]. [forceRefresh] (the manual refetch)
  /// bypasses all caches and rotates to a different source than last time.
  /// [trackDurationMs] (optional) lets the scorer pick the right version.
  Future<LyricsData?> getLyrics(String track, String artist,
      {String? album, String? songId, bool forceRefresh = false, int? trackDurationMs}) async {
    if (album == 'Podcast') {
       return await _getPodcastDescription(track, artist);
    }

    final cacheKey = _cacheKeyFor(track, artist);

    if (forceRefresh) {
      // A manual refetch bypasses every shortcut (failure memo, RAM cache, disk cache,
      // absent memo, pending request) so it really hits the network. _rejectedSources
      // is kept on purpose so a different source is chosen.
      await _loadAbsent();
      _failedLookups.remove(cacheKey);
      _forgetAbsent(cacheKey);
      _cache.remove(cacheKey);
      _pendingRequests.remove(cacheKey);
      _fetchGen[cacheKey] = (_fetchGen[cacheKey] ?? 0) + 1;
      if (_fetchGen.length > 200) _fetchGen.remove(_fetchGen.keys.first);
      // The saved copy is kept: it is overwritten only by what this finds.
      if (songId != null) _diskStale.add(songId);
    } else {
      if (_cache.containsKey(cacheKey)) {
        final cached = _cache[cacheKey]!;
        // A choice made without a track length (usually the preload's) isn't served
        // to a caller that has one: it goes on to the disk entry below, which
        // re-scores it once. Served from here, it would last the whole session.
        final canVerify = trackDurationMs != null && trackDurationMs > 0;
        // Keyed by title and artist, so it can hold another recording of
        // the same name (a video with a long intro, another album's "Intro"):
        // served only when it was checked against a length close to this one.
        final sameLength = !canVerify ||
            !cached.verified ||
            (cached.verifiedMs - trackDurationMs).abs() <= _versionMismatchMs;
        if (!cached.isExpired && (cached.verified || !canVerify) && sameLength) {
          return cached.data;
        }
        if (cached.isExpired) _cache.remove(cacheKey);
      }

      if (songId != null &&
          !songId.startsWith('http') &&
          !_diskStale.contains(songId)) {
        try {
          final diskLyricsJson = await AudioCacheManager().getLyrics(songId);
          if (diskLyricsJson != null) {
            // A cached choice that was never version-checked is re-scored once a real
            // length exists. The preload can pick lyrics before any duration is known, and
            // without this that unverified choice would be served forever. Only once, so a
            // track with no length anywhere doesn't re-fetch every time.
            final verifiedAgainst =
                (diskLyricsJson['auvyVerifiedAgainstMs'] as num?)?.toInt() ?? 0;
            final canVerifyNow = trackDurationMs != null && trackDurationMs > 0;
            // Lyrics saved before censored-detection upgrades, with masked
            // words in them: looked for again, once (the new choice is stamped
            // with _kCensorCheckVersion).
            final censorVer =
                (diskLyricsJson['auvyCensorCheckVersion'] as num?)?.toInt() ?? 0;
            final timingVer =
                (diskLyricsJson['auvyTimingCheckVersion'] as num?)?.toInt() ?? 0;
            final lyricsData = LyricsData.fromJson(diskLyricsJson);
            final censoredSaved = censorVer < _kCensorCheckVersion &&
                censoredWords(lyricsData) > 0;
            final truncatedSaved = canVerifyNow &&
                timingVer < _kTimingCheckVersion &&
                isSyncedTimelineTruncated(lyricsData, trackDurationMs);
            if (censoredSaved) {
              logEvent('cached lyrics for $songId are censored — looking for the '
                  'uncensored words');
            } else if (truncatedSaved) {
              logEvent('cached lyrics for $songId end far early '
                  '(${(lastSyncedLineMs(lyricsData) / 1000).toStringAsFixed(0)}s '
                  'vs ${(trackDurationMs / 1000).toStringAsFixed(0)}s) — '
                  'looking for full-length synced lyrics');
            } else if (verifiedAgainst <= 0 && canVerifyNow) {
              // logEvent so this repair shows up in an exported log.
              logEvent('cached lyrics for $songId were chosen with no target '
                  'length — re-scoring now that the track measures '
                  '${(trackDurationMs / 1000).toStringAsFixed(0)}s');
            } else {
              _cacheResult(cacheKey, lyricsData, verifiedMs: verifiedAgainst);
              return lyricsData;
            }
          }
        } catch (e) {
          print("WARN: Disk lyrics read error: $e");
        }
      }

      if (_failedLookups.contains(cacheKey)) return null;
      // Checked AFTER RAM/disk cache so previously fetched lyrics are never
      // hidden by a stale negative entry.
      await _loadAbsent();
      if (_knownAbsent(cacheKey)) return null;
    }

    LyricsData? found;
    // Offline mode: nothing goes out (up to ten sources, 12 s of waiting).
    if (!ListeningPolicy.offlineMode) {
      final pending = _pendingRequests[cacheKey];
      if (pending != null) return await pending;

      final fetchFuture = _fetchLyricsInternal(track, artist, album, cacheKey, songId,
          rotate: forceRefresh, trackDurationMs: trackDurationMs);
      _pendingRequests[cacheKey] = fetchFuture;
      try {
        found = await fetchFuture;
      } finally {
        // Only its own entry: a forced fetch may have replaced it meanwhile.
        if (identical(_pendingRequests[cacheKey], fetchFuture)) {
          _pendingRequests.remove(cacheKey);
        }
      }
    }
    if (songId != null && _diskStale.remove(songId) && found == null &&
        !songId.startsWith('http')) {
      // A refetch that found nothing keeps what was there.
      try {
        final saved = await AudioCacheManager().getLyrics(songId);
        if (saved != null) {
          final data = LyricsData.fromJson(saved);
          _cacheResult(cacheKey, data,
              verifiedMs:
                  (saved['auvyVerifiedAgainstMs'] as num?)?.toInt() ?? 0);
          return data;
        }
      } catch (e) {
        print("WARN: Disk lyrics read error: $e");
      }
    }
    return found;
  }

  Future<LyricsData?> _fetchLyricsInternal(
      String track, String artist, String? album, String cacheKey, String? songId,
      {bool rotate = false, int? trackDurationMs}) async {
    final gen = _fetchGen[cacheKey] ?? 0;
    bool superseded() => (_fetchGen[cacheKey] ?? 0) != gen;
    try {
      final durStr = (trackDurationMs != null && trackDurationMs > 0) ? trackDurationMs.toString() : null;
      print("Scanning all lyric sources for: $track by $artist${rotate ? ' (refetch → rotating source)' : ''}");

      // On a refetch, exclude sources already chosen so a DIFFERENT one surfaces.
      final excluded = rotate ? (_rejectedSources[cacheKey] ?? <String>{}) : <String>{};
      final responsesBefore = _LyricsEdge.httpResponses;
      var scanTimedOut = false;

      _ScoredLyrics? best = await _scanAllSources(track, artist, durationMs: durStr, exclude: excluded)
          .timeout(const Duration(seconds: 12), onTimeout: () {
        scanTimedOut = true;
        return null;
      });

      // Rotation exhausted (every source already tried, or the remaining ones
      // returned nothing) → reset and take the best available overall so the
      // refetch never comes back empty just because it ran out of alternatives.
      if (best == null && excluded.isNotEmpty) {
        _rejectedSources.remove(cacheKey);
        best = await _scanAllSources(track, artist, durationMs: durStr)
            .timeout(const Duration(seconds: 12), onTimeout: () {
          scanTimedOut = true;
          return null;
        });
      }

      // Manual refetch still empty-handed → rotate the QUERY, not just the
      // source: relaxed title-focused variants against the widest catalogue.
      // (Kept manual-only: running this on the automatic first fetch added up to
      // 10 s to every no-result song and made the lyrics view look stuck.)
      if (best == null && rotate) {
        best = await _relaxedScan(track, artist, targetMs: trackDurationMs)
            .timeout(const Duration(seconds: 10), onTimeout: () {
          scanTimedOut = true;
          return null;
        });
        if (best != null) {
          print("Relaxed refetch matched '${best.data.trackName}' for '$track'");
        }
      }

      if (best != null && superseded()) return best.data;
      if (best == null && superseded()) return null;
      if (best != null) {
        _forgetAbsent(cacheKey);
        // Remember the winner so the NEXT refetch rotates to a different source.
        final rejected = _rejectedSources.putIfAbsent(cacheKey, () => <String>{});
        rejected.add(best.source);
        // Once everything has been cycled through, start the rotation over.
        if (rejected.length >= _externalProviders.length + 1) rejected.clear();
        // Bound the map so it can't grow unbounded across a long session.
        if (_rejectedSources.length > 60) {
          _rejectedSources.remove(_rejectedSources.keys.first);
        }

        _cacheResult(cacheKey, best.data, verifiedMs: trackDurationMs ?? 0);
        if (songId != null && !songId.startsWith('http')) {
          // Record whether this choice was version-checked, so a later request with a
          // real length can re-score an unverified one.
          final json = best.data.toJson();
          json['auvyVerifiedAgainstMs'] =
              (trackDurationMs != null && trackDurationMs > 0)
                  ? trackDurationMs
                  : 0;
          // Chosen with censored text losing to uncensored: not re-checked again
          // until _kCensorCheckVersion bumps, even if every source was censored.
          json['auvyCensorChecked'] = true;
          json['auvyCensorCheckVersion'] = _kCensorCheckVersion;
          json['auvyTimingCheckVersion'] = _kTimingCheckVersion;
          final masked = censoredWords(best.data);
          if (masked > 0) {
            logEvent('lyrics for "$track" are censored at every source '
                '($masked masked word(s)) — showing them as found');
          }
          await AudioCacheManager().saveLyrics(songId, json);
        }
        print("OK: Lyrics: chose '${best.source}' (score ${best.score.toStringAsFixed(1)}) for $track");
        return best.data;
      }

      // Short "recently failed" memo ONLY to avoid re-scanning on every position
      // tick — cleared after 45 s so a later attempt (re-open, refetch, or a
      // transient network miss) tries again and rotates sources, rather than
      // being stuck "not found" for minutes.
      _failedLookups.add(cacheKey);
      Future.delayed(const Duration(seconds: 45), () => _failedLookups.remove(cacheKey));
      // Only persist the 30-day "no lyrics" memo when online, the scan did not
      // time out, and at least one lyrics provider actually answered over HTTP
      // — never poison the 30-day cache during offline/network outages.
      final gotRealHttpAnswer = _LyricsEdge.httpResponses > responsesBefore;
      if (!ListeningPolicy.offlineMode && !scanTimedOut && gotRealHttpAnswer) {
        _rememberAbsent(cacheKey);
        print('no lyrics for "$track" from any source — remembered, so it is not '
            'rescanned on its own until the memo expires (a refresh still '
            'retries, and rotates sources)');
      } else {
        print('no lyrics for "$track" (offline/timeout/unreachable) — retrying later');
      }
      return null;
    } catch (e) {
      print("ERROR: Lyrics scan exception: $e");
      return null;
    }
  }

  void _cacheResult(String key, LyricsData data, {required int verifiedMs}) {
    _cache[key] = _CachedLyrics(data, DateTime.now(),
        verifiedMs: verifiedMs > 0 ? verifiedMs : 0);
    if (_cache.length > 50) {
      final sortedKeys = _cache.entries
          .map((e) => MapEntry(e.key, e.value.timestamp))
          .toList()
        ..sort((a, b) => a.value.compareTo(b.value));
      for (var i = 0; i < 10; i++) {
        _cache.remove(sortedKeys[i].key);
      }
    }
  }

  int _levenshteinDistance(String s1, String s2) {
    if (s1 == s2) return 0;
    if (s1.isEmpty) return s2.length;
    if (s2.isEmpty) return s1.length;

    List<int> prev = List.generate(s2.length + 1, (i) => i);
    List<int> curr = List.filled(s2.length + 1, 0);

    for (int i = 1; i <= s1.length; i++) {
      curr[0] = i;
      for (int j = 1; j <= s2.length; j++) {
        int cost = s1[i - 1] == s2[j - 1] ? 0 : 1;
        curr[j] = [curr[j - 1] + 1, prev[j] + 1, prev[j - 1] + cost].reduce((a, b) => a < b ? a : b);
      }
      prev = List.from(curr);
    }
    return prev[s2.length];
  }

  /// Numeric similarity (0..1) between two strings — max of Jaccard word overlap
  /// and Levenshtein fuzzy ratio, with a containment boost.
  double _similarity(String a, String b) {
    final cleanA = a
        .toLowerCase()
        .replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), '')
        .trim();
    final cleanB = b
        .toLowerCase()
        .replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), '')
        .trim();

    if (cleanA.isEmpty || cleanB.isEmpty) return 0.0;
    if (cleanA == cleanB) return 1.0;

    final wordsA = cleanA.split(' ').where((w) => w.length > 1).toSet();
    final wordsB = cleanB.split(' ').where((w) => w.length > 1).toSet();

    double jaccard = 0.0;
    if (wordsA.isNotEmpty && wordsB.isNotEmpty) {
      final intersection = wordsA.intersection(wordsB);
      final union = wordsA.union(wordsB);
      jaccard = intersection.length / union.length;
    }

    final maxLen = a.length > b.length ? a.length : b.length;
    final fuzzy = maxLen == 0 ? 0.0 : 1.0 - (_levenshteinDistance(cleanA, cleanB) / maxLen);

    var score = jaccard > fuzzy ? jaccard : fuzzy;
    if (cleanA.contains(cleanB) || cleanB.contains(cleanA)) {
      if (score < 0.85) score = 0.85;
    }
    return score;
  }

  bool _similarEnough(String a, String b, {double threshold = 0.75}) {
    return _similarity(a, b) >= threshold;
  }
}

class _CachedLyrics {
  final LyricsData data;
  final DateTime timestamp;

  /// The track length this choice was checked against; 0 when it wasn't.
  final int verifiedMs;
  bool get verified => verifiedMs > 0;
  _CachedLyrics(this.data, this.timestamp, {required this.verifiedMs});
  bool get isExpired => DateTime.now().difference(timestamp) > const Duration(hours: 24);
}
