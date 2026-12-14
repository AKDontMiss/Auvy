import 'dart:math';

import 'package:auvy/data/dummy_data.dart';

/// Autoplay without a network: the next songs come from what is on this
/// device (downloads and the playback cache), since every catalogue source
/// (radio, search, artist top tracks) needs a connection.
///
/// [pool] is every playable local song. [exclude] is what is already queued
/// or blocked. [recentHistory] is the play history, newest first: songs played
/// lately are held back while enough others remain, then come back oldest
/// first, so a small library keeps playing instead of going silent.
///
/// The order is taste-ranked with jitter ([score] plus a random term), so it
/// varies like a shuffle but leans toward what the listener likes, and the
/// playing artist gets a small lift. At most two songs per artist while there
/// is enough choice.
List<Song> pickOfflineAutoplay({
  required List<Song> pool,
  required Set<String> exclude,
  required List<String> recentHistory,
  required int needed,
  required double Function(Song) score,
  bool Function(Song)? allowed,
  String? currentArtist,
  Random? random,
}) {
  if (needed <= 0) return const [];
  final rng = random ?? Random();
  String sig(Song s) =>
      '${s.title.trim().toLowerCase()}|${s.artist.trim().toLowerCase()}';

  // One entry per song: the same recording can be both downloaded and cached,
  // or downloaded under two ids (a file copied in by hand).
  final excludedSigs = <String>{};
  final seenIds = <String>{};
  final seenSigs = <String>{};
  final candidates = <Song>[];
  for (final s in pool) {
    if (s.id.isEmpty || s.id.startsWith('http')) continue;
    if (exclude.contains(s.id)) {
      excludedSigs.add(sig(s));
      continue;
    }
    if (allowed != null && !allowed(s)) continue;
    if (!seenIds.add(s.id) || !seenSigs.add(sig(s))) continue;
    candidates.add(s);
  }
  // A twin of something already queued (same title and artist, another id).
  candidates.removeWhere((s) => excludedSigs.contains(sig(s)));
  if (candidates.isEmpty) return const [];

  final recentRank = <String, int>{};
  for (var i = 0; i < recentHistory.length; i++) {
    recentRank.putIfAbsent(recentHistory[i], () => i);
  }
  final fresh = candidates.where((s) => !recentRank.containsKey(s.id)).toList();
  // Played lately, oldest first: the first to come back when fresh runs short.
  final recent = candidates.where((s) => recentRank.containsKey(s.id)).toList()
    ..sort((a, b) => recentRank[b.id]!.compareTo(recentRank[a.id]!));

  final artistNow = currentArtist?.trim().toLowerCase() ?? '';
  final ranked = [
    for (final s in fresh)
      (
        song: s,
        rank: score(s) +
            rng.nextDouble() * 0.6 +
            (artistNow.isNotEmpty && s.artist.trim().toLowerCase() == artistNow
                ? 0.15
                : 0.0),
      ),
  ]..sort((a, b) => b.rank.compareTo(a.rank));

  final picks = <Song>[];
  final perArtist = <String, int>{};
  for (final r in ranked) {
    if (picks.length >= needed) break;
    final a = r.song.artist.trim().toLowerCase();
    if ((perArtist[a] ?? 0) >= 2) continue;
    perArtist[a] = (perArtist[a] ?? 0) + 1;
    picks.add(r.song);
  }
  // Not enough variety for the artist cap: take the rest in ranked order.
  for (final r in ranked) {
    if (picks.length >= needed) break;
    if (!picks.contains(r.song)) picks.add(r.song);
  }
  for (final s in recent) {
    if (picks.length >= needed) break;
    picks.add(s);
  }
  return picks;
}
