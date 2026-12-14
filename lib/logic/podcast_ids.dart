import 'package:auvy/data/dummy_data.dart' show Song;
import 'package:auvy/logic/media_kind.dart';

/// Which id a podcast episode goes by.
///
/// An episode's id is its enclosure URL, and downloads, history, likes and
/// playlists all match on the id. Many feeds re-sign or re-route that URL
/// (tracking prefixes, expiring CDN tokens), so the same episode came back
/// from the feed under a new id: shown as not downloaded, a second entry in
/// history, not liked.
///
/// Here, the songs already saved are learned at start-up (downloads first),
/// keyed by the episode's guid within its show, or for ones saved before the
/// guid was kept, its title and publish date within its show. An episode
/// from the feed that matches one keeps the saved id, and the address it now
/// has is remembered so playing and downloading use it
/// ([AudioService.getStreamWithFallback] asks [streamUrl]).
class PodcastIds {
  PodcastIds._();

  static final Map<String, String> _idByKey = {};
  static final Set<String> _fromDownloads = {};
  static final Map<String, String> _urlById = {};

  static String _show(String s) => s.trim().toLowerCase();

  static String? _guidKey(String show, String guid) =>
      guid.trim().isEmpty ? null : 'g:${_show(show)}|${guid.trim()}';

  // The publish date keeps two same-titled episodes ("Bonus episode") apart.
  static String? _titleKey(String show, String title, String date) =>
      (title.trim().isEmpty || date.trim().isEmpty)
          ? null
          : 't:${_show(show)}|${title.trim().toLowerCase()}|${date.trim()}';

  /// Learns saved songs. A downloaded copy's id wins over one only in
  /// history or a playlist: the file is what must keep matching.
  static void learn(Iterable<Song> songs, {bool downloaded = false}) {
    for (final s in songs) {
      if (s.mediaKind != MediaKind.podcast || !s.id.startsWith('http')) continue;
      for (final k in [
        _guidKey(s.artist, s.episodeGuid),
        _titleKey(s.artist, s.title, s.releaseDate),
      ]) {
        if (k == null) continue;
        if (downloaded) {
          if (_fromDownloads.add(k)) _idByKey[k] = s.id;
        } else {
          _idByKey.putIfAbsent(k, () => s.id);
        }
      }
    }
  }

  /// The id for an episode read from the feed: a saved one's when it is the
  /// same episode, else its own URL.
  static String idFor({
    required String show,
    required String guid,
    required String title,
    required String date,
    required String url,
  }) {
    final gk = _guidKey(show, guid);
    final tk = _titleKey(show, title, date);
    final known = (gk == null ? null : _idByKey[gk]) ?? (tk == null ? null : _idByKey[tk]);
    if (known == null || known == url) return url;
    _urlById[known] = url;
    return known;
  }

  /// Where to fetch [id] from: the newest address the feed gave it.
  static String streamUrl(String id) => _urlById[id] ?? id;

  /// For tests.
  static void reset() {
    _idByKey.clear();
    _fromDownloads.clear();
    _urlById.clear();
  }
}
