import 'package:auvy/data/dummy_data.dart';

/// A collection name with case, spaces and punctuation set aside, so a
/// download folder matches its album or playlist whichever way its name was
/// made safe for the disk: older builds turned every unsafe character into
/// `_` ("My_Dear_Melancholy_"), newer ones drop it ("My Dear Melancholy,").
/// Empty for a name with no letters or digits, which then matches nothing.
String collectionKey(String name) => name
    .toLowerCase()
    .replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '');

/// One downloaded track and the download folder it sits in.
typedef DownloadedInFolder = ({Song song, String kind, String name, String path});

/// A library row to give back to a download folder that lost its own.
class AdoptedCollection {
  final String title;
  final bool isAlbum;
  final String artist;
  final List<Song> songs;
  const AdoptedCollection(this.title, this.isAlbum, this.artist, this.songs);
}

/// Which `Albums/<name>` and `Playlists/<name>` download folders have no library
/// row and should get one, so their tracks sit under that album or playlist
/// instead of loose in Downloads (after a reinstall, a restore, or a folder
/// copied in by hand).
///
/// - The folder decides album or playlist: Auvy writes album downloads under
///   `Albums/` and playlist downloads under `Playlists/`. Guessing from the
///   artists would call a single-artist playlist an album and a soundtrack or
///   compilation a playlist.
/// - [titled] holds the [collectionKey] of every library title: a folder
///   whose name has one is reachable, not orphaned.
/// - [listed] holds the ids in the user's albums and playlists. A folder whose
///   EVERY track is in one of them is what removing a collection leaves behind
///   (its shared tracks stay on disk), so it is never revived. A folder with
///   any track of its own is adopted whole, shared tracks included.
List<AdoptedCollection> planOrphanCollections(
  Iterable<DownloadedInFolder> downloads, {
  required Set<String> titled,
  required Set<String> listed,
}) {
  final groups = <String, List<DownloadedInFolder>>{};
  for (final d in downloads) {
    if (d.kind != 'Albums' && d.kind != 'Playlists') continue;
    final key = collectionKey(d.name);
    if (key.isEmpty || titled.contains(key)) continue;
    groups.putIfAbsent('${d.kind}/$key', () => []).add(d);
  }
  final taken = {...titled};
  final out = <AdoptedCollection>[];
  for (final g in groups.values) {
    if (g.every((d) => listed.contains(d.song.id))) continue;
    // Files are numbered by their place in the album or playlist.
    g.sort((a, b) => _byTrackNumber(a.path, b.path));
    final songs = [for (final d in g) d.song];
    final folder = g.first.name;
    final isAlbum = g.first.kind == 'Albums';
    var title = folder;
    var artist = '';
    if (isAlbum) {
      final tags = <String, int>{};
      final artists = <String, int>{};
      for (final s in songs) {
        // The album's own spelling when its tracks carry it: the folder name
        // has characters like ':' or '?' removed or turned into '_'.
        final a = s.albumTitle.trim();
        if (a.isNotEmpty && collectionKey(a) == collectionKey(folder)) {
          tags[a] = (tags[a] ?? 0) + 1;
        }
        // Featured credits off, but the name itself kept whole: ',' and '&'
        // belong to names like "Tyler, The Creator" or "Simon & Garfunkel".
        // The most common credit across the tracks is the album's artist.
        final main = s.artist
            .split(RegExp(r'\s*[(\[]?\b(?:feat\.?|ft\.?|featuring|with)\s', caseSensitive: false))
            .first
            .trim();
        if (main.isNotEmpty && main != 'Unknown Artist') {
          artists[main] = (artists[main] ?? 0) + 1;
        }
      }
      title = _most(tags) ?? folder;
      artist = _most(artists) ?? '';
    }
    if (!taken.add(collectionKey(title))) continue;
    out.add(AdoptedCollection(title, isAlbum, artist, songs));
  }
  return out;
}

/// A track title for matching a network track to a downloaded file: leading
/// track number ("1. ", "01 - "), case and punctuation set aside.
String trackMatchKey(String title) => collectionKey(
    title.replaceFirst(RegExp(r'^\s*\d{1,3}\s*[.\-_)]?\s+'), ''));

/// The album's [network] tracks, each one that is not downloaded itself but
/// has a downloaded twin in [saved] (the library row's own tracks, which for
/// files copied in by hand carry `local_` ids) taking that twin's id, so the
/// page shows it downloaded, plays the file, and never downloads it again.
/// Everything else about the network track is kept. A title that more than one
/// saved track shares is ambiguous and left alone, and a twin is used once.
List<Song> withDownloadedTwins(
  List<Song> network,
  List<Song>? saved, {
  required bool Function(String id) onDisk,
}) {
  if (saved == null || saved.isEmpty || network.isEmpty) return network;
  final byKey = <String, Song?>{};
  for (final s in saved) {
    if (!onDisk(s.id)) continue;
    final k = trackMatchKey(s.title);
    if (k.isEmpty) continue;
    byKey[k] = byKey.containsKey(k) ? null : s; // null marks a duplicate
  }
  if (byKey.isEmpty) return network;
  final networkIds = {for (final t in network) t.id};
  final used = <String>{};
  var changed = false;
  final out = [
    for (final t in network)
      () {
        if (onDisk(t.id)) return t;
        final twin = byKey[trackMatchKey(t.title)];
        if (twin == null || networkIds.contains(twin.id) || !used.add(twin.id)) {
          return t;
        }
        changed = true;
        return t.copyWith(id: twin.id);
      }(),
  ];
  return changed ? out : network;
}

/// Tracks for album rows that list none, from their download folders.
///
/// A saved album row can have an empty track list (the album page fetches its
/// tracks from the network), and then it shows as not downloaded even with its
/// whole folder on disk; the folder's tracks are hidden from Downloads too,
/// because the row makes them reachable, so they are listed nowhere. This
/// gives each such row (in [emptyAlbumRows], by title) the tracks of the
/// `Albums/` folder with the same [collectionKey], in file order. Only albums:
/// an empty playlist may have been emptied on purpose.
Map<String, List<Song>> planEmptyAlbumFills(
  Iterable<DownloadedInFolder> downloads, {
  required Iterable<String> emptyAlbumRows,
}) {
  final byKey = <String, String>{};
  for (final t in emptyAlbumRows) {
    final k = collectionKey(t);
    if (k.isNotEmpty) byKey.putIfAbsent(k, () => t);
  }
  if (byKey.isEmpty) return {};
  final groups = <String, List<DownloadedInFolder>>{};
  for (final d in downloads) {
    if (d.kind != 'Albums') continue;
    final row = byKey[collectionKey(d.name)];
    if (row != null) groups.putIfAbsent(row, () => []).add(d);
  }
  return {
    for (final e in groups.entries)
      e.key: [
        for (final d in e.value..sort((a, b) => _byTrackNumber(a.path, b.path)))
          d.song,
      ],
  };
}

/// The album's own name for a row that has a disk-safe one ("Heaven___Hell"
/// for "Heaven & Hell"): the tag most of its [tracks] carry that is the same
/// name once punctuation is set aside. Null when there is none, or it is
/// already [title].
String? albumTitleFromTags(String title, List<Song> tracks) {
  final want = collectionKey(title);
  if (want.isEmpty) return null;
  final tags = <String, int>{};
  for (final s in tracks) {
    final a = s.albumTitle.trim();
    if (a.isNotEmpty && a != title && collectionKey(a) == want) {
      tags[a] = (tags[a] ?? 0) + 1;
    }
  }
  return _most(tags);
}

/// File order by the leading track number when both names have one ("2 …"
/// before "10 …", and "100 …" after "99 …"; downloads pad only to two
/// digits), otherwise by name.
int _byTrackNumber(String a, String b) {
  final fa = a.split(RegExp(r'[\\/]')).last, fb = b.split(RegExp(r'[\\/]')).last;
  final lead = RegExp(r'^(\d+)');
  final na = lead.firstMatch(fa), nb = lead.firstMatch(fb);
  if (na != null && nb != null) {
    final c = BigInt.parse(na.group(1)!).compareTo(BigInt.parse(nb.group(1)!));
    if (c != 0) return c;
  }
  return fa.toLowerCase().compareTo(fb.toLowerCase());
}

String? _most(Map<String, int> counts) {
  if (counts.isEmpty) return null;
  final e = counts.entries.toList()
    ..sort((a, b) => b.value != a.value ? b.value.compareTo(a.value) : a.key.compareTo(b.key));
  return e.first.key;
}

/// A cover for an album row from its [tracks]: a picture on this phone that
/// still exists ([localExists]) first, then a web link (a square cover before
/// a video's 16:9 still). Null when no track has one. A file path that goes
/// stale after a reinstall is noticed by [rowCoverMissing] and chosen again.
String? coverFromTracks(List<Song> tracks,
    {required bool Function(String path) localExists}) {
  bool still(String u) => u.contains('ytimg.com/vi') || u.contains('youtube.com/vi');
  String? web, webStill;
  for (final t in tracks) {
    final img = t.image.trim();
    if (img.isEmpty || img.startsWith('assets/')) continue;
    if (img.startsWith('http')) {
      if (still(img)) {
        webStill ??= img;
      } else {
        web ??= img;
      }
    } else if (localExists(img)) {
      return img;
    }
  }
  return web ?? webStill;
}

/// Whether a row's stored cover shows nothing: empty, or a file on this phone
/// that is gone (a path saved before a reinstall).
bool rowCoverMissing(String image, {required bool Function(String path) localExists}) {
  final img = image.trim();
  if (img.isEmpty) return true;
  if (img.startsWith('http') || img.startsWith('assets/')) return false;
  return !localExists(img);
}
