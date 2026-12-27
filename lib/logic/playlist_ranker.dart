import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:shared_preferences/shared_preferences.dart';
import 'package:auvy/data/dummy_data.dart';

/// Persisted local curation activity for a single user playlist.
class PlaylistUsageEntry {
  final int lastTouchedMs;
  final int addCount;
  final int editCount;

  /// Counts across 4 day-parts: [0]=morning (5-11), [1]=afternoon (12-16),
  /// [2]=evening (17-21), [3]=night (22-4).
  final List<int> dayPartCounts;

  const PlaylistUsageEntry({
    this.lastTouchedMs = 0,
    this.addCount = 0,
    this.editCount = 0,
    this.dayPartCounts = const [0, 0, 0, 0],
  });

  factory PlaylistUsageEntry.fromJson(Map<String, dynamic> m) {
    final rawParts = (m['dp'] as List?)?.map((e) => (e as num?)?.toInt() ?? 0).toList();
    final parts = List<int>.generate(
      4,
      (i) => (rawParts != null && i < rawParts.length) ? rawParts[i] : 0,
    );
    return PlaylistUsageEntry(
      lastTouchedMs: (m['t'] as num?)?.toInt() ?? 0,
      addCount: (m['a'] as num?)?.toInt() ?? 0,
      editCount: (m['e'] as num?)?.toInt() ?? 0,
      dayPartCounts: parts,
    );
  }

  Map<String, dynamic> toJson() => {
        't': lastTouchedMs,
        'a': addCount,
        'e': editCount,
        'dp': dayPartCounts,
      };
}

/// Lightweight local store tracking when and how often playlists are curated,
/// so "Add to playlist" dynamically floats your most active, recently adjusted,
/// and time-of-day matching playlists to the top.
class PlaylistActivityStore {
  PlaylistActivityStore._();
  static final PlaylistActivityStore instance = PlaylistActivityStore._();

  static const String _prefsKey = 'auvy_playlist_activity_v1';
  final Map<String, PlaylistUsageEntry> _entries = {};
  bool _loaded = false;
  Future<void>? _loadFuture;
  Timer? _saveTimer;

  static int dayPartForHour(int hour) {
    if (hour >= 5 && hour <= 11) return 0; // Morning
    if (hour >= 12 && hour <= 16) return 1; // Afternoon
    if (hour >= 17 && hour <= 21) return 2; // Evening
    return 3; // Late night (22..4)
  }

  Future<void> ensureLoaded() {
    if (_loaded) return Future.value();
    return _loadFuture ??= _load();
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          for (final entry in decoded.entries) {
            if (entry.value is Map) {
              _entries[entry.key] = PlaylistUsageEntry.fromJson(
                Map<String, dynamic>.from(entry.value as Map),
              );
            }
          }
        }
      }
    } catch (_) {
      // Corrupt or unavailable prefs: start fresh silently.
    } finally {
      _loaded = true;
    }
  }

  Map<String, PlaylistUsageEntry> snapshot() => Map.unmodifiable(_entries);

  void recordAdd(String playlistTitle, {DateTime? now}) {
    _record(playlistTitle, isAdd: true, now: now);
  }

  void recordAdjust(String playlistTitle, {DateTime? now}) {
    _record(playlistTitle, isAdd: false, now: now);
  }

  void _record(String playlistTitle, {required bool isAdd, DateTime? now}) {
    final key = playlistTitle.trim();
    if (key.isEmpty) return;
    final ts = now ?? DateTime.now();
    final dp = dayPartForHour(ts.hour);
    final prev = _entries[key] ?? const PlaylistUsageEntry();
    final nextParts = List<int>.from(prev.dayPartCounts);
    nextParts[dp] = nextParts[dp] + 1;
    _entries[key] = PlaylistUsageEntry(
      lastTouchedMs: ts.millisecondsSinceEpoch,
      addCount: prev.addCount + (isAdd ? 1 : 0),
      editCount: prev.editCount + 1,
      dayPartCounts: nextParts,
    );
    _scheduleSave();
  }

  void rename(String oldTitle, String newTitle) {
    final existing = _entries.remove(oldTitle.trim());
    if (existing != null) {
      _entries[newTitle.trim()] = existing;
      _scheduleSave();
    }
  }

  void remove(String playlistTitle) {
    if (_entries.remove(playlistTitle.trim()) != null) {
      _scheduleSave();
    }
  }

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 500), () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final encoded = jsonEncode({
          for (final e in _entries.entries) e.key: e.value.toJson(),
        });
        await prefs.setString(_prefsKey, encoded);
      } catch (_) {}
    });
  }
}

/// One ranked row for the "Add to playlist" sheet, with an optional quiet cue
/// explaining why it was promoted (only set when a dynamic signal is strong).
class RankedPlaylistOption {
  final LibraryItem item;
  final double score;
  final String? cue;

  const RankedPlaylistOption({
    required this.item,
    required this.score,
    this.cue,
  });
}

/// Pure, deterministic ranker for the "Add to playlist" picker.
///
/// Combines:
///  • Recency of edits/adds (exponential decay).
///  • Curation frequency (most added & adjusted playlists).
///  • Time-of-day habits + gentle mood/day-part title prior.
///  • Track-to-playlist vibe fit (shared artist, shared genre/mood tags).
///  • Convenience boost for playlists that already contain the track (easy un-save).
class PlaylistRanker {
  PlaylistRanker._();

  static final RegExp _artistSplit = RegExp(
    r'\s*(?:,|;|&|\+|/|×)\s*|\s+(?:feat\.?|ft\.?|featuring|with|x)\s+',
    caseSensitive: false,
  );

  // Day-part mood/context keywords for cold-start time-of-day matching.
  static const List<List<String>> _dayPartKeywords = [
    // Morning (5-11)
    ['morning', 'coffee', 'wake', 'sunrise', 'focus', 'study', 'work', 'commute', 'fresh', 'acoustic', 'chill'],
    // Afternoon (12-16)
    ['afternoon', 'focus', 'study', 'work', 'drive', 'road', 'vibe', 'energy', 'workout', 'gym', 'run', 'pop'],
    // Evening (17-21)
    ['evening', 'sunset', 'dinner', 'gym', 'workout', 'party', 'pregame', 'hype', 'drive', 'groove', 'rnb', 'hip hop'],
    // Late night (22-4)
    ['night', 'late', 'midnight', 'sleep', 'chill', 'lofi', 'lo-fi', 'ambient', 'dream', 'sad', 'slow', 'after hours', 'drive', 'calm', 'relax'],
  ];

  static String _primaryArtist(String raw) {
    final first = raw
        .split(_artistSplit)
        .map((s) => s.trim().toLowerCase())
        .firstWhere((s) => s.isNotEmpty, orElse: () => raw.trim().toLowerCase());
    return first;
  }

  static Set<String> _genresForSongs(
    Iterable<Song> songs,
    Map<String, List<String>> artistGenres,
  ) {
    final out = <String>{};
    for (final s in songs) {
      final key = _primaryArtist(s.artist);
      if (key.isEmpty) continue;
      final tags = artistGenres[key];
      if (tags != null) {
        for (final t in tags) {
          final clean = t.trim().toLowerCase();
          if (clean.isNotEmpty) out.add(clean);
        }
      }
    }
    return out;
  }

  static List<RankedPlaylistOption> rank({
    required List<LibraryItem> playlists,
    required Map<String, List<Song>> playlistSongs,
    required List<Song> addingSongs,
    required Map<String, PlaylistUsageEntry> activity,
    Map<String, List<String>> artistGenres = const {},
    String currentContext = '',
    DateTime? now,
    bool Function(List<Song> songs, Song target)? containsCheck,
  }) {
    if (playlists.isEmpty) return const [];
    final ts = now ?? DateTime.now();
    final nowMs = ts.millisecondsSinceEpoch;
    final dayPart = PlaylistActivityStore.dayPartForHour(ts.hour);
    final dpKeywords = _dayPartKeywords[dayPart];
    final contextLower = currentContext.trim().toLowerCase();

    final addingArtists = {
      for (final s in addingSongs)
        if (_primaryArtist(s.artist).isNotEmpty) _primaryArtist(s.artist),
    };
    final addingGenres = _genresForSongs(addingSongs, artistGenres);

    bool defaultContains(List<Song> songs, Song song) {
      final sig =
          '${song.title.toLowerCase().trim()}|${song.artist.toLowerCase().trim()}';
      return songs.any((s) =>
          s.id == song.id ||
          '${s.title.toLowerCase().trim()}|${s.artist.toLowerCase().trim()}' ==
              sig);
    }

    final hasSong = containsCheck ?? defaultContains;
    final scored = <({RankedPlaylistOption opt, int originalIndex})>[];

    for (var i = 0; i < playlists.length; i++) {
      final p = playlists[i];
      final songs = playlistSongs[p.title] ?? const <Song>[];
      final usage = activity[p.title];
      final titleLower = p.title.toLowerCase();

      // 1. Recency of last edit/add (or creation if newly made).
      final touchedMs = (usage != null && usage.lastTouchedMs > 0)
          ? usage.lastTouchedMs
          : p.dateAdded.millisecondsSinceEpoch;
      final ageHours = math.max(0.0, (nowMs - touchedMs) / 3600000.0);
      double recencyScore = 0.0;
      if (usage != null && usage.lastTouchedMs > 0) {
        // Half-life ~24h for explicit curation recency, max +30.
        recencyScore = 30.0 * math.pow(0.5, ageHours / 24.0);
      } else if (ageHours < 48.0) {
        // Freshly created playlist without adds yet still floats up briefly.
        recencyScore = 16.0 * math.pow(0.5, ageHours / 18.0);
      }

      // 2. Frequency: most added & adjusted playlists (log-scaled, max ~20).
      double freqScore = 0.0;
      if (usage != null && (usage.addCount > 0 || usage.editCount > 0)) {
        final weighted = usage.addCount * 1.4 + usage.editCount * 0.8;
        freqScore = (math.log(1 + weighted) * 6.5).clamp(0.0, 20.0);
      }

      // 3. Time-of-day habit + gentle day-part mood title prior.
      double timeScore = 0.0;
      if (usage != null) {
        final totalDp =
            usage.dayPartCounts.fold<int>(0, (sum, n) => sum + n);
        if (totalDp >= 2) {
          final partHits = usage.dayPartCounts[dayPart];
          final share = partHits / totalDp;
          // Reward playlists genuinely favored at this time of day.
          if (partHits > 0 && share >= 0.35) {
            timeScore += (share * 14.0 + math.min(partHits, 6) * 0.8)
                .clamp(0.0, 16.0);
          }
        }
      }
      if (dpKeywords.any((kw) => titleLower.contains(kw))) {
        timeScore += 6.0;
      }

      // 4. Vibe / artist / genre fit for the track(s) being added.
      double fitScore = 0.0;
      if (songs.isNotEmpty && addingArtists.isNotEmpty) {
        var artistHits = 0;
        for (final s in songs) {
          if (addingArtists.contains(_primaryArtist(s.artist))) {
            artistHits++;
          }
        }
        if (artistHits > 0) {
          // Strong signal: playlist already features this artist.
          fitScore += (12.0 + math.log(1 + artistHits) * 7.5).clamp(0.0, 26.0);
        }
      }
      if (addingGenres.isNotEmpty) {
        final plGenres = _genresForSongs(songs, artistGenres);
        final overlap = addingGenres.intersection(plGenres).length;
        if (overlap > 0) {
          fitScore += (overlap * 5.0).clamp(0.0, 14.0);
        }
        if (addingGenres.any((g) => g.length >= 3 && titleLower.contains(g))) {
          fitScore += 9.0;
        }
      }
      if (contextLower.length >= 3 && titleLower.contains(contextLower)) {
        fitScore += 6.0;
      }

      // 5. Already contains the track(s) — keep easy to find for quick removal.
      final already =
          addingSongs.isNotEmpty && addingSongs.every((s) => hasSong(songs, s));
      final alreadyScore = already ? 14.0 : 0.0;

      // 6. Pinned playlist gentle tie-breaker.
      final pinnedScore = p.isPinned ? 4.0 : 0.0;

      final total = recencyScore +
          freqScore +
          timeScore +
          fitScore +
          alreadyScore +
          pinnedScore;

      // Quiet, honest cue — only when a single dynamic factor stands out.
      String? cue;
      if (fitScore >= 14.0) {
        cue = 'Good match';
      } else if (recencyScore >= 18.0 && ageHours <= 12.0) {
        cue = 'Recently updated';
      } else if (timeScore >= 10.0) {
        cue = switch (dayPart) {
          0 => 'Morning pick',
          1 => 'Afternoon pick',
          2 => 'Evening pick',
          _ => 'Late-night pick',
        };
      } else if (freqScore >= 13.0) {
        cue = 'Most updated';
      }

      scored.add((
        opt: RankedPlaylistOption(item: p, score: total, cue: cue),
        originalIndex: i,
      ));
    }

    scored.sort((a, b) {
      final cmp = b.opt.score.compareTo(a.opt.score);
      return cmp != 0 ? cmp : a.originalIndex.compareTo(b.originalIndex);
    });
    return scored.map((e) => e.opt).toList();
  }
}
