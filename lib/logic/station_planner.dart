import 'package:auvy/data/dummy_data.dart';

/// How autoplay's station picks and orders its songs, after Flow's
/// MusicRadioPlanner and its radio ranking (MusicBrainRanker). Pure, so it can
/// be tested without a player; PlayerNotifier holds the station's state and
/// fetches the radios.
///
/// A station starts from the song the listener chose. Its anchors are that
/// song and the songs YouTube's radio placed closest to it; refills draw from
/// them in turn, never from autoplay's latest pick, which chained each radio
/// off the last and wandered off the seed within a few refills.
class StationPlanner {
  StationPlanner._();

  /// Anchors besides the seed (Flow: MAX_RADIO_ANCHORS, the seed and seven).
  static const int anchorCount = 7;

  /// Songs one artist may have among those queued (Flow: MAX_TRACKS_PER_ARTIST).
  static const int perArtist = 2;

  /// The share of artists new to the listener a station aims for (Flow's
  /// novelty target for radio).
  static const double novelty = 0.35;

  /// The seed, then the first [anchorCount] playable songs of its radio.
  static List<String> anchors(String seedId, List<Song> firstPage) => [
        seedId,
        ...firstPage.map((s) => s.id).where(playable),
      ].toSet().take(anchorCount + 1).toList();

  /// A YouTube video id, which has a radio (not a stream URL or a local file).
  static bool playable(String id) => !id.startsWith('http') && id.length == 11;

  /// A video someone other than the artist uploaded (YouTube's UGC type):
  /// fan re-uploads, DJ edits, covers. A station ranks them below the
  /// official releases.
  static bool isUserUpload(Song s) => s.musicVideoType.contains('UGC');

  /// The next anchor whose radio hasn't been used.
  static String? nextAnchor(List<String> anchors, Set<String> used) =>
      anchors.where((id) => !used.contains(id)).firstOrNull;

  /// The key songs are grouped by artist with.
  static String artistKey(Song s) => s.artist.trim().toLowerCase();

  /// Orders [scored] suggestions as a station and returns up to [limit]:
  ///  * best score first;
  ///  * at most [perArtist] songs per artist, counting [upcoming] (what is
  ///    already queued);
  ///  * artists the listener knows ([isKnown]) by default, with new ones mixed
  ///    in toward [novelty];
  ///  * never one artist twice in a row, counting the end of [upcoming], or
  ///    [playing] when nothing is queued.
  static List<Song> compose(
    List<({Song song, double score})> scored, {
    required int limit,
    required List<Song> upcoming,
    required bool Function(Song) isKnown,
    Song? playing,
  }) {
    if (limit <= 0 || scored.isEmpty) return const [];

    final held = <String, int>{};
    for (final q in upcoming) {
      final k = artistKey(q);
      if (k.isNotEmpty) held[k] = (held[k] ?? 0) + 1;
    }
    final ordered = [...scored]..sort((a, b) => b.score.compareTo(a.score));
    final capped = <Song>[];
    for (final r in ordered) {
      final k = artistKey(r.song);
      final n = held[k] ?? 0;
      if (k.isNotEmpty && n >= perArtist) continue;
      if (k.isNotEmpty) held[k] = n + 1;
      capped.add(r.song);
    }

    // Familiar and new interleaved toward the target, each in score order.
    final familiar = [for (final s in capped) if (isKnown(s)) s];
    final fresh = [for (final s in capped) if (!isKnown(s)) s];
    final composed = <Song>[];
    var freshCount = 0, fi = 0, ni = 0;
    while (fi < familiar.length || ni < fresh.length) {
      final wantFresh = ni < fresh.length &&
          (fi >= familiar.length ||
              (freshCount + 0.5) / (composed.length + 1) < novelty);
      if (wantFresh) {
        composed.add(fresh[ni++]);
        freshCount++;
      } else {
        composed.add(familiar[fi++]);
      }
    }

    // A song that would follow its own artist waits for the next one that
    // doesn't; what can't be separated goes last.
    final spread = <Song>[];
    final waiting = <Song>[];
    var last = upcoming.isNotEmpty
        ? artistKey(upcoming.last)
        : (playing != null ? artistKey(playing) : '');
    for (final s in composed) {
      final k = artistKey(s);
      if (k.isNotEmpty && k == last) {
        waiting.add(s);
        continue;
      }
      spread.add(s);
      last = k;
      final i = waiting.indexWhere((w) => artistKey(w) != last);
      if (i >= 0) {
        final w = waiting.removeAt(i);
        spread.add(w);
        last = artistKey(w);
      }
    }
    spread.addAll(waiting);
    return spread.take(limit).toList();
  }
}
