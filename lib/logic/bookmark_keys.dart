import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/logic/media_kind.dart';
import 'package:auvy/services/podcast_service.dart' show PodcastService;

/// Which keys a spoken-word bookmark may be filed under, best first.
///
/// WHY THIS EXISTS: a podcast episode's identity is its enclosure URL, and that
/// URL is not stable. Feeds rotate the measurement prefixes in front of it
/// (podtrac, chartable, op3...), and hosts re-sign it with a fresh expiry query
/// on every refresh. The resume ledger used to be keyed on
/// `episode.id.hashCode` alone, so the same episode came back from a refresh
/// under a new URL and the listener's place in it ("Continue listening", the
/// resume second, the progress bar) simply vanished. Audiobook chapters had the
/// same flaw: their URL names whichever Internet Archive replica served the
/// file list, and the next fetch may name a different one.
///
/// So the ledger now prefers a key that survives those rotations:
///
///  1. `g:<show>|<guid>`: the feed's own `<guid>` for the item, which is what
///     RSS defines as the episode's permanent identity. Scoped by show name
///     because plenty of feeds use bare episode numbers as guids, and two
///     shows' "42" must not share a bookmark.
///  2. `a:<archive item>/<file>`: an audiobook chapter, minus the replica host.
///  3. `u:<host><path>`: the enclosure with tracking prefixes peeled, the
///     scheme dropped and, for a path that names an audio file, the query (a
///     signature or a tracking token, never the episode) dropped.
///  4. the LEGACY key, `id.hashCode`, which every bookmark written before this
///     change is filed under. It is always last in the list and always read, so
///     upgrading loses no one's place; the first save after the upgrade moves
///     the bookmark to the better key.
///
/// The episode's `Song.id` deliberately does NOT change: downloads, history and
/// likes are keyed on it, and changing it would orphan all of them.
List<String> spokenWordBookmarkKeys({
  required String id,
  String guid = '',
  String show = '',
  bool audiobook = false,
}) {
  final keys = <String>[];
  final g = normalizeEpisodeGuid(guid);
  if (g.isNotEmpty && !audiobook) {
    keys.add('g:${show.trim().toLowerCase()}|$g');
  }
  if (audiobook) {
    final a = _archiveFileKey(id);
    if (a != null) keys.add(a);
  } else {
    final u = _enclosureKey(id);
    if (u != null) keys.add(u);
  }
  final legacy = id.hashCode.toString();
  if (!keys.contains(legacy)) keys.add(legacy);
  return keys;
}

/// [spokenWordBookmarkKeys] for something already in the player.
List<String> bookmarkKeysForSong(Song song) => spokenWordBookmarkKeys(
      id: song.id,
      guid: song.episodeGuid,
      show: song.artist,
      audiobook: song.mediaKind == MediaKind.audiobook,
    );

/// The bookmark for [keys] in [ledger], or null.
///
/// THE FRESHEST ENTRY WINS, not the first key that hits. An episode can briefly
/// be filed twice: a queue restored from before the upgrade carries no guid and
/// saves under the URL key while the feed's copy of the same episode already
/// has a guid-keyed entry. Whichever was listened to last is the true place.
/// Entries without a timestamp (bare ints from before lengths were stored)
/// count as oldest; ties go to the better key.
T? findBookmark<T>(Map<dynamic, T> ledger, List<String> keys,
    {int Function(T entry)? stampOf}) {
  final stamp = stampOf ?? _rawStamp;
  T? best;
  var bestT = -1;
  for (final k in keys) {
    final e = ledger[k];
    if (e == null) continue;
    final t = stamp(e);
    if (t > bestT) {
      best = e;
      bestT = t;
    }
  }
  return best;
}

// The raw ledger's shape: `{'p', 'd', 't'}` maps, or a bare int (no time).
int _rawStamp(Object? e) => (e is Map && e['t'] is int) ? e['t'] as int : 0;

/// A guid as both feed paths spell it.
///
/// The Worker unescapes entities and collapses whitespace; the on-device RSS
/// parse hands over the raw text. Either path can serve a given refresh, so the
/// key must not depend on which one did.
String normalizeEpisodeGuid(String raw) => raw
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&#039;', "'")
    .replaceAll('&apos;', "'")
    .replaceAll('&amp;', '&')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

final RegExp _audioPath = RegExp(
    r'\.(?:mp3|m4a|m4b|aac|mp4|ogg|oga|opus|wav|flac)$',
    caseSensitive: false);

String? _enclosureKey(String url) {
  final uri = Uri.tryParse(PodcastService.unwrapTracking(url));
  if (uri == null || uri.host.isEmpty) return null;
  // Only a path that NAMES the file can lose its query safely. A feed served as
  // `download.php?id=123` identifies the episode in the query, and dropping it
  // would file every episode of that show under one bookmark.
  final keepQuery = uri.hasQuery && !_audioPath.hasMatch(uri.path);
  return 'u:${uri.host.toLowerCase()}${uri.path}'
      '${keepQuery ? '?${uri.query}' : ''}';
}

// `https://ia800300.us.archive.org/12/items/<item>/<file>`: the replica host
// and the numbered prefix both vary between fetches; the item and file do not.
final RegExp _archiveItemFile =
    RegExp(r'archive\.org/(?:[^/]+/)*items/([^/?#]+)/([^?#]+)', caseSensitive: false);

String? _archiveFileKey(String url) {
  final m = _archiveItemFile.firstMatch(url);
  if (m == null) return null;
  return 'a:${m.group(1)}/${m.group(2)}';
}
