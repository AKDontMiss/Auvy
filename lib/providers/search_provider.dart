// lib/providers/search_provider.dart

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/logic/audio_cache_manager.dart';
import 'package:auvy/services/search_service.dart';
import 'package:auvy/services/listening_policy.dart';
import 'package:auvy/data/dummy_data.dart';

/// Searches locally available tracks (downloads + auto-cached) for [query]
/// when offline. Matches case-insensitively across title, artist, and album,
/// requiring every whitespace-separated term to appear in the track metadata,
/// and ranks exact/prefix title hits first.
List<Song> searchLocalTracks(String query, Iterable<Song> pool) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return const [];
  final terms = q.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
  if (terms.isEmpty) return const [];

  final seen = <String>{};
  final scored = <({Song song, int score})>[];
  for (final song in pool) {
    if (song.id.isEmpty || !seen.add(song.id)) continue;
    final title = song.title.toLowerCase();
    final artist = song.artist.toLowerCase();
    final album = song.albumTitle.toLowerCase();
    final haystack = '$title $artist $album';
    if (!terms.every(haystack.contains)) continue;

    var score = 0;
    if (title == q) {
      score += 100;
    } else if (title.startsWith(q)) {
      score += 60;
    } else if (title.contains(q)) {
      score += 40;
    }
    if (artist == q || artist.startsWith(q)) {
      score += 30;
    } else if (artist.contains(q)) {
      score += 20;
    }
    if (album.contains(q)) score += 10;
    for (final term in terms) {
      if (title.contains(term)) score += 5;
    }
    scored.add((song: song, score: score));
  }

  scored.sort((a, b) {
    final cmp = b.score.compareTo(a.score);
    if (cmp != 0) return cmp;
    return a.song.title.toLowerCase().compareTo(b.song.title.toLowerCase());
  });
  return [for (final s in scored) s.song];
}

final searchServiceProvider = Provider<SearchService>((ref) => SearchService());

final activeSwipeIdProvider = StateProvider<String?>((ref) => null);
final activeOverlayIdProvider = StateProvider<String?>((ref) => null);

class SearchState {
  final String query;
  final List<Song> tracks;
  final List<Song> albums;
  final List<Song> artists;
  final List<Song> playlists;
  final List<String> suggestions;
  final List<String> history;
  final bool isLoading;

  /// Why the last search produced nothing, or null when it simply matched nothing,
  /// so offline, parse errors and throttling aren't all shown as "no results".
  final String? error;

  /// True when the current results were produced by searching locally
  /// downloaded and cached tracks while offline.
  final bool isOfflineResults;

  /// YouTube Music's own Top result for [query] (`{id, kind}`), a hint
  /// SearchRanker weighs; null when it gave none.
  final Map<String, String>? youtubeTop;

  /// YouTube Music's spelling correction of [query] (`{query, applied}`):
  /// applied, the results are already for it; otherwise only offered.
  final Map<String, String>? correction;

  /// The text the results were found for: the corrected query when YouTube
  /// applied one, else [query]. What the ranker scores against.
  String get effectiveQuery =>
      correction?['applied'] == 'true' ? (correction?['query'] ?? query) : query;

  SearchState({
    this.youtubeTop,
    this.correction,
    this.query = '',
    this.tracks = const [],
    this.albums = const [],
    this.artists = const [],
    this.playlists = const [],
    this.suggestions = const [],
    this.history = const [],
    this.isLoading = false,
    this.error,
    this.isOfflineResults = false,
  });

  List<Song> get results => tracks;
  List<Song> get songs => tracks;
  List<String> get recentQueries => history;

  SearchState copyWith({
    String? query,
    List<Song>? tracks,
    List<Song>? albums,
    List<Song>? artists,
    List<Song>? playlists,
    List<String>? suggestions,
    List<String>? history,
    bool? isLoading,
    String? error,
    // `error: null` cannot clear a field through `??`, so a successful search
    // needs a way to say "no error" explicitly.
    bool clearError = false,
    bool? isOfflineResults,
    Map<String, String>? youtubeTop,
    bool clearYoutubeTop = false,
    Map<String, String>? correction,
  }) {
    return SearchState(
      // Belongs to one search: kept only while the query is unchanged.
      correction: correction ??
          (clearYoutubeTop || (query != null && query != this.query) ? null : this.correction),
      // clearYoutubeTop: take [youtubeTop] as given, null included.
      youtubeTop: clearYoutubeTop ? youtubeTop : (youtubeTop ?? this.youtubeTop),
      query: query ?? this.query,
      tracks: tracks ?? this.tracks,
      albums: albums ?? this.albums,
      artists: artists ?? this.artists,
      playlists: playlists ?? this.playlists,
      suggestions: suggestions ?? this.suggestions,
      history: history ?? this.history,
      isLoading: isLoading ?? this.isLoading,
      error: clearError ? null : (error ?? this.error),
      isOfflineResults: isOfflineResults ?? this.isOfflineResults,
    );
  }
}

class SearchNotifier extends StateNotifier<SearchState> {
  final SearchService _searchService;

  SearchNotifier(this._searchService) : super(SearchState()) {
    loadHistory();
  }

  Future<void> loadHistory() async {
    final historyList = await _searchService.fetchSearchHistory();
    // Started unawaited by the constructor, so the notifier may be disposed by now
    // (a rebuild on sign-in or restore); writing state would throw.
    if (!mounted) return;
    state = state.copyWith(history: historyList);
  }

  int _searchId = 0;

  void clearSearch() {
    _searchId++;
    state = state.copyWith(
      query: '',
      tracks: const [],
      albums: const [],
      artists: const [],
      playlists: const [],
      isLoading: false,
      isOfflineResults: false,
      clearError: true,
    );
    print('Search: cleared search results');
  }

  List<Song> _offlinePool() {
    final cache = AudioCacheManager();
    return <Song>[
      ...cache.getDownloadedTracks(),
      ...cache.getAutoCachedTracks(),
    ];
  }

  void _applyOfflineSearch(String trimmed) {
    final matched = searchLocalTracks(trimmed, _offlinePool());
    state = state.copyWith(
      query: trimmed,
      tracks: matched,
      albums: const [],
      artists: const [],
      playlists: const [],
      isLoading: false,
      isOfflineResults: true,
      clearYoutubeTop: true,
      clearError: matched.isNotEmpty,
      error: matched.isEmpty
          ? 'No downloaded or cached tracks match "$trimmed"'
          : null,
    );
  }

  Future<void> executeGlobalSearch(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      clearSearch();
      return;
    }
    if (ListeningPolicy.offlineMode) {
      ++_searchId;
      _applyOfflineSearch(trimmed);
      return;
    }
    final currentId = ++_searchId;
    final logQuery = ListeningPolicy.searchPaused ? '<redacted>' : '"$trimmed"';
    print('Search: starting global search #$currentId for $logQuery');
    state = state.copyWith(isLoading: true, isOfflineResults: false, clearError: true);

    try {
      Object? firstError;
      var failedScopes = 0;
      Future<SearchCategoricalResult> runScope(SearchContextScope scope) async {
        try {
          return await _searchService.executeScopedSearch(
            trimmed,
            scope: scope,
            rethrowErrors: true,
            // The search box: listener uploads (mashups, edits) that match
            // closely come with the songs.
            includeCommunity: true,
          );
        } catch (e) {
          failedScopes++;
          firstError ??= e;
          return SearchCategoricalResult(items: const [], continuationToken: null);
        }
      }

      // YouTube Music's own pick, beside the four searches.
      final hintsFuture = _searchService.youtubeHints(trimmed);
      final results = await Future.wait([
        runScope(SearchContextScope.tracks),
        runScope(SearchContextScope.albums),
        runScope(SearchContextScope.artists),
        runScope(SearchContextScope.playlists),
      ]);
      final hints = await hintsFuture;
      if (failedScopes == results.length && firstError != null) {
        throw firstError!;
      }

      if (currentId != _searchId) {
        print('Search: dropping obsolete results for search #$currentId (current #$_searchId)');
        return;
      }
      if (!mounted) return;
      state = state.copyWith(
        query: trimmed,
        tracks: SearchService.withHintUploads(trimmed, results[0].items, hints.uploads,
            topId: hints.top?['kind'] == 'track' ? hints.top!['id'] : null),
        albums: results[1].items,
        artists: results[2].items,
        playlists: results[3].items,
        isLoading: false,
        isOfflineResults: false,
        youtubeTop: hints.top,
        correction: hints.correction,
        clearYoutubeTop: true,
      );
      print('Search: search #$currentId for $logQuery completed (${results[0].items.length} tracks, ${results[1].items.length} albums)');
      await loadHistory();
    } catch (e) {
      if (!mounted || currentId != _searchId) return;
      print('Search: search #$currentId error: $e');
      // Name the reason. A throttle is temporary and worth retrying; being
      // offline is not the same thing; and neither is "no matches".
      final msg = e.toString();
      final isNetworkError = msg.contains('SocketException') ||
          msg.contains('Failed host lookup') ||
          msg.contains('TimeoutException');
      if (isNetworkError) {
        final localMatches = searchLocalTracks(trimmed, _offlinePool());
        if (localMatches.isNotEmpty) {
          state = state.copyWith(
            query: trimmed,
            tracks: localMatches,
            albums: const [],
            artists: const [],
            playlists: const [],
            isLoading: false,
            isOfflineResults: true,
            clearYoutubeTop: true,
            clearError: true,
          );
          return;
        }
      }
      state = state.copyWith(
        tracks: const [],
        albums: const [],
        artists: const [],
        playlists: const [],
        isLoading: false,
        isOfflineResults: false,
        error: msg.contains('Throttled')
            ? 'YouTube is rate-limiting right now — try again in a moment'
            : isNetworkError
                ? "Couldn't reach YouTube — check your connection"
                : "Search failed — try again",
      );
    }
  }

  Future<void> performSearch(String query, {String? type}) async {
    await executeGlobalSearch(query);
  }

  Future<void> saveSearch(String query) async {
    await addQueryToHistory(query);
  }

  Future<void> addQueryToHistory(String query) async {
    if (query.trim().isEmpty) return;
    // Privacy: "Pause search history" stops queries being persisted. Live
    // suggestions still work — they're network results, not stored history.
    if (ListeningPolicy.searchPaused) return;
    await _searchService.addQueryToHistory(query);
    if (!mounted) return;
    await loadHistory();
  }

  // updateSuggestions() lived here and had no callers. It wrote into
  // SearchState.suggestions, which no widget read, from an endpoint that
  // completed toward YouTube VIDEOS rather than music. Live completions now come
  // from searchSuggestionsProvider at the bottom of this file, which is debounced,
  // cached and backed by YouTube Music's own get_search_suggestions.

  Future<void> clearHistory() async {
    await _searchService.clearAllSearchHistory();
    if (!mounted) return;
    state = state.copyWith(history: []);
  }

  Future<void> removeHistoryItem(String query) async {
    await _searchService.deleteHistoryItem(query);
    if (!mounted) return;
    await loadHistory();
  }

}

final searchProvider = StateNotifierProvider<SearchNotifier, SearchState>((ref) {
  final service = ref.watch(searchServiceProvider);
  return SearchNotifier(service);
});

/// Debounced YouTube Music query completions for the search box. The debounce is
/// in the provider, not the widget: this `family` provider is keyed on the query,
/// and `autoDispose` drops it when the query changes, so the request only goes
/// out for text the user stopped on. Returns [] instead of throwing; no
/// suggestions is a normal state.
final searchSuggestionsProvider =
    FutureProvider.family.autoDispose<List<String>, String>((ref, query) async {
  if (ListeningPolicy.offlineMode) return const [];
  final q = query.trim();
  // Below three characters the completions are mostly noise and every keystroke
  // is a fresh query, which is the worst ratio of requests to usefulness.
  if (q.length < 3) return const [];

  // Check for disposal after the delay: autoDispose doesn't cancel the async body,
  // so without this every keystroke would still send its request after 250 ms.
  var superseded = false;
  ref.onDispose(() => superseded = true);
  final service = ref.watch(searchServiceProvider);
  await Future<void>.delayed(const Duration(milliseconds: 250));
  if (superseded) return const [];

  return service.getSearchSuggestions(q);
});

/// Songs, artists and albums for what is being typed, from the same request
/// as its completions (so it waits for them, debounce included).
final searchSuggestionItemsProvider =
    FutureProvider.family.autoDispose<List<({String kind, Song song})>, String>((ref, query) async {
  await ref.watch(searchSuggestionsProvider(query).future);
  return ref.read(searchServiceProvider).suggestionItems(query.trim());
});


/// Recent queries for one search surface. Scope '' is music, and the podcast and
/// radio pages pass their own so the three lists stay separate.
///
/// A plain FutureProvider rather than state on a notifier: these lists are read
/// in one place each and change only when a search is submitted, so `invalidate`
/// after a write is simpler than threading another field through SearchState —
/// and it cannot drift out of sync with the database the way a cached copy can.
final scopedSearchHistoryProvider =
    FutureProvider.family<List<String>, String>((ref, scope) async {
  return ref.watch(searchServiceProvider).fetchSearchHistory(scope: scope);
});

/// Record a query for [scope] and refresh its list.
///
/// Honours "Pause search history" exactly like the music path — a privacy switch
/// that only covered one of three search boxes would be worse than none.
Future<void> recordScopedSearch(
    WidgetRef ref, String scope, String query) async {
  if (query.trim().isEmpty) return;
  if (ListeningPolicy.searchPaused) return;
  await ref.read(searchServiceProvider).addQueryToHistory(query, scope: scope);
  ref.invalidate(scopedSearchHistoryProvider(scope));
}

/// Forget one query in [scope].
Future<void> removeScopedSearch(
    WidgetRef ref, String scope, String query) async {
  await ref.read(searchServiceProvider).deleteHistoryItem(query, scope: scope);
  ref.invalidate(scopedSearchHistoryProvider(scope));
}
