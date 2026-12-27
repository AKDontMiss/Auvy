import 'dart:async';
import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:auvy/data/lyrics_model.dart';
import 'package:auvy/logic/media_kind.dart';
import 'package:auvy/services/lyrics_service.dart';
import 'package:auvy/services/lyrics_translation_service.dart';
import 'package:auvy/services/podcast_extras_service.dart';
import 'package:auvy/providers/podcast_extras_provider.dart';
import 'player_provider.dart';

// Per-song lyric offsets, so a song whose LRC timing is off stays corrected
// across plays. Stored per song id and restored when that song plays.
const String _lyricOffsetsKey = 'auvy_lyric_offsets';

Future<void> saveLyricOffsetForSong(String songId, Duration offset) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_lyricOffsetsKey);
    final Map<String, dynamic> map =
        raw != null ? Map<String, dynamic>.from(jsonDecode(raw)) : {};
    final legacyKey = songId.hashCode.toString();
    map.remove(legacyKey);
    if (offset == Duration.zero) {
      map.remove(songId); // back in sync → no entry needed
    } else {
      map[songId] = offset.inMilliseconds;
    }
    // Cap the ledger so years of nudging can't grow it unbounded.
    while (map.length > 300) {
      map.remove(map.keys.first);
    }
    await prefs.setString(_lyricOffsetsKey, jsonEncode(map));
  } catch (_) {}
}

Future<Duration> loadLyricOffsetForSong(String songId) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_lyricOffsetsKey);
    if (raw == null) return Duration.zero;
    final decoded = jsonDecode(raw) as Map;
    final ms = decoded[songId] ?? decoded[songId.hashCode.toString()];
    if (ms is int && ms != 0) return Duration(milliseconds: ms);
    return Duration.zero;
  } catch (_) {
    return Duration.zero;
  }
}

final currentLyricsLanguageProvider = StateProvider<String>((ref) => 'original');
final lyricsTranslationLoadingProvider = StateProvider<bool>((ref) => false);
final translatedLyricsProvider = StateProvider<Map<String, List<String>>>((ref) => {});

/// User-adjustable lyric/transcript shift, set by long-pressing the line that
/// is actually being heard. Podcasts need it because dynamically-inserted ads
/// shift the delivered audio against the feed transcript; music occasionally
/// needs it when an LRC's timing doesn't match the resolved stream version.
/// Positive = highlight lines later. Persisted PER SONG (restored on track
/// change; see saveLyricOffsetForSong/loadLyricOffsetForSong).
final podcastLyricsOffsetProvider = StateProvider<Duration>((ref) => Duration.zero);

final displayedLyricsProvider = Provider.autoDispose<List<LyricLine>?>((ref) {
  final lyricsAsync = ref.watch(lyricsProvider);
  final selectedLang = ref.watch(currentLyricsLanguageProvider);
  final translatedCache = ref.watch(translatedLyricsProvider);
  
  if (lyricsAsync.value == null) return null;

  // Show lyrics 200 ms early.
  const offset = Duration(milliseconds: 200);
  // Podcast transcript nudge (zero for music — the provider resets per track
  // and the nudge UI only exists on podcast transcripts).
  final podOffset = ref.watch(podcastLyricsOffsetProvider);

  final shift = podOffset - offset;
  final originalLines = lyricsAsync.value!.lines.map((line) {
    // Prevent negative durations for the very first line
    final newTime = line.startTime + shift;
    return LyricLine(
        startTime: newTime > Duration.zero ? newTime : Duration.zero,
        words: line.words,
        // The per-word times move with the line, so a word fill stays in step
        // with its line (they were dropped here, and every line fell back to
        // an estimate).
        timedWords: line.timedWords
            ?.map((w) => LyricWord(
                start: w.start + shift > Duration.zero ? w.start + shift : Duration.zero,
                text: w.text))
            .toList());
  }).toList();

  final translationSongId = ref.watch(lyricsStateSongIdProvider);
  final currentSongId = ref.watch(playerProvider.select((s) => s.currentSong?.id));

  if (selectedLang == 'original' || translationSongId != currentSongId) {
    return originalLines;
  }
  
  // If translated, zip the new words back with the newly shifted timestamps
  final translatedWords = translatedCache[selectedLang];
  if (translatedWords != null) {
    return List.generate(originalLines.length, (index) {
      return LyricLine(
        startTime: originalLines[index].startTime,
        words: index < translatedWords.length ? translatedWords[index] : originalLines[index].words,
      );
    });
  }

  return originalLines;
});

final activeLyricIndexProvider = StateProvider<int>((ref) => 0);
final lyricsRefreshTriggerProvider = StateProvider<int>((ref) => 0);

/// The refresh last acted on, per song. The trigger stays up until the song
/// changes, so without this every later rebuild (reopening the player) forced
/// another full scan: a different lyric each time and the network every time.
({String id, int count})? _forcedRefresh;

/// Tracks which song ID owns [translatedLyricsProvider],
/// [currentLyricsLanguageProvider], [podcastLyricsOffsetProvider], and
/// [lyricsRefreshTriggerProvider] so stale state never leaks across songs even
/// when [lyricsProvider] was autoDisposed between tracks.
final lyricsStateSongIdProvider = StateProvider<String?>((ref) => null);

final lyricsProvider = FutureProvider.autoDispose<LyricsData?>((ref) async {
  var disposed = false;
  ref.onDispose(() => disposed = true);

  void resetLyricsStateForSong(String? nextId) {
    if (disposed) return;
    try {
      ref.read(lyricsStateSongIdProvider.notifier).state = nextId;
      ref.read(translatedLyricsProvider.notifier).state = {};
      ref.read(currentLyricsLanguageProvider.notifier).state = 'original';
      ref.read(lyricsTranslationLoadingProvider.notifier).state = false;
      ref.read(podcastLyricsOffsetProvider.notifier).state = Duration.zero;
      if (ref.read(lyricsRefreshTriggerProvider) != 0) {
        ref.read(lyricsRefreshTriggerProvider.notifier).state = 0;
      }
      _forcedRefresh = null;
      LyricsTranslationService().clearCache();
    } catch (_) {}
  }

  // LISTEN for song changes while lyricsProvider is alive.
  ref.listen<String?>(playerProvider.select((s) => s.currentSong?.id), (prev, next) {
    if (prev != next) {
      resetLyricsStateForSong(next);
      if (next != null) {
        loadLyricOffsetForSong(next).then((d) {
          if (disposed || d == Duration.zero) return;
          try {
            if (ref.read(playerProvider).currentSong?.id == next) {
              ref.read(podcastLyricsOffsetProvider.notifier).state = d;
            }
          } catch (_) {/* provider disposed */}
        });
      }
    }
  });

  final currentSong = ref.watch(playerProvider.select((state) => state.currentSong));
  final refreshCount = ref.watch(lyricsRefreshTriggerProvider);

  if (currentSong == null) return null;

  // If the song changed while lyricsProvider was autoDisposed (e.g. lyrics view
  // closed), reset stale translation/language/offset/refresh state before use.
  final lastSongId = ref.read(lyricsStateSongIdProvider);
  if (lastSongId != currentSong.id) {
    final savedOffset = await loadLyricOffsetForSong(currentSong.id);
    if (disposed) return null;
    try {
      if (ref.read(playerProvider).currentSong?.id != currentSong.id) return null;
      resetLyricsStateForSong(currentSong.id);
      if (savedOffset != Duration.zero) {
        ref.read(podcastLyricsOffsetProvider.notifier).state = savedOffset;
      }
    } catch (_) {
      return null;
    }
  } else if (ref.read(podcastLyricsOffsetProvider) == Duration.zero) {
    // Restore a persisted per-song sync nudge on initial open too (e.g. cold
    // launch onto a restored track), not only when ref.listen sees a change.
    final savedOffset = await loadLyricOffsetForSong(currentSong.id);
    if (disposed) return null;
    try {
      if (savedOffset != Duration.zero &&
          ref.read(playerProvider).currentSong?.id == currentSong.id &&
          ref.read(podcastLyricsOffsetProvider) == Duration.zero) {
        ref.read(podcastLyricsOffsetProvider.notifier).state = savedOffset;
      }
    } catch (_) {
      return null;
    }
  }

  // Live radio and audiobooks: no LRC song lyrics exist for a radio stream or
  // spoken-word chapter — searching LRC only matches unrelated songs.
  final kind = currentSong.mediaKind;
  if (kind == MediaKind.liveStream || kind == MediaKind.audiobook) {
    return null;
  }

  // Podcasts: the "lyrics" are the episode transcript, when the feed ships one
  // (Podcasting 2.0 <podcast:transcript>). Skip the LRC search entirely.
  if (kind == MediaKind.podcast) {
    final ep = await ref.watch(currentPodcastEpisodeProvider.future);
    final url = ep?.transcriptUrl ?? '';
    if (url.isEmpty) return null;
    final lines = await PodcastExtrasService().fetchTranscript(url);
    if (lines.isEmpty) return null;
    return LyricsData(
      id: 0,
      trackName: currentSong.title,
      artistName: currentSong.artist,
      albumName: 'Podcast',
      duration: 0,
      instrumental: false,
      plainLyrics: lines.map((l) => l.words).join('\n'),
      syncedLyrics: '',
      lines: lines,
    );
  }

  // Track duration, the strongest signal for picking the right version of a
  // title. Watched rather than read, because at track start it's still 0; this
  // refetches once when the real length arrives. Watched in whole seconds, so a
  // small millisecond correction doesn't trigger a second fetch.
  final durationSec =
      ref.watch(playerProvider.select((s) => s.duration.inSeconds));
  final durationMs = durationSec * 1000;

  // Fall back to the catalogue length while the engine hasn't reported one, so
  // the first fetch (the one that gets cached) is already version-checked. Uses
  // LyricsService.durationMsFromDisplay, the shared parser.
  final targetMs = durationMs > 0
      ? durationMs
      : LyricsService.durationMsFromDisplay(currentSong.duration);

  final force = refreshCount > 0 &&
      (_forcedRefresh?.id != currentSong.id ||
          _forcedRefresh!.count < refreshCount);
  if (force) _forcedRefresh = (id: currentSong.id, count: refreshCount);

  final service = LyricsService();
  final lyricsData = await service.getLyrics(
    currentSong.title,
    currentSong.artist,
    album: currentSong.albumTitle,
    songId: currentSong.id,
    forceRefresh: force,
    trackDurationMs: targetMs > 0 ? targetMs : null,
  );

  return lyricsData;
});
