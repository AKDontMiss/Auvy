import 'package:auvy/data/dummy_data.dart';

// Saved songs keep what the screen they were saved from knew about them. A
// Home shelf card or a recommendation carries no length, album or artist
// links, so a song liked or added from one was stored without them: its row
// showed no length and its playlist no total. And songs imported from a
// YouTube playlist were stored with the playlist's own name as their album
// and its year as theirs (the collection loader stamped a playlist's header
// as an album's). The library fills and corrects these from the catalogue
// (SearchService.songDetails) shortly after a save; these decide which songs
// to ask about and how an answer is merged.

/// Whether [duration] is a real length: not empty and not the '0:00' that
/// Song.fromMap defaults a missing one to.
bool hasKnownLength(String duration) {
  final t = duration.trim();
  return t.isNotEmpty && t != '0:00' && t != '00:00';
}

/// Whether [song]'s album is the name of one of the library's playlists
/// ([listTitles]) with no album link: a playlist's name stamped on at import.
bool hasStampedAlbum(Song song, Set<String> listTitles) =>
    song.albumId.isEmpty && song.albumTitle.isNotEmpty && listTitles.contains(song.albumTitle);

/// Whether [song] is a YouTube song saved without its length or with a
/// playlist's name for its album (see [hasStampedAlbum]).
bool needsDetails(Song song, {Set<String> listTitles = const {}}) =>
    song.id.length == 11 &&
    (!hasKnownLength(song.duration) || hasStampedAlbum(song, listTitles));

/// [saved] with what it lacks taken from [found], the catalogue's copy of the
/// same song. What [saved] already has is kept: its title, artwork and artist
/// line may be the listener's or a refetch's, and the play count isn't in
/// [found] at all. A stamped album (see [hasStampedAlbum]) is not kept: it and
/// the playlist's year that came with it are replaced by the catalogue's, or
/// cleared when the catalogue has none (a video has no album).
Song fillMissingDetails(Song saved, Song found, {Set<String> listTitles = const {}}) {
  final stamped = hasStampedAlbum(saved, listTitles);
  final takeAlbum = saved.albumId.isEmpty && found.albumId.isNotEmpty;
  final String? albumTitle = takeAlbum && found.albumTitle.isNotEmpty
      ? found.albumTitle
      : (stamped ? '' : null);
  final String? releaseDate = (saved.releaseDate.isEmpty || stamped)
      ? (found.releaseDate.isNotEmpty ? found.releaseDate : (stamped ? '' : null))
      : null;
  return saved.copyWith(
    duration: hasKnownLength(saved.duration) || !hasKnownLength(found.duration)
        ? null
        : found.duration,
    albumId: takeAlbum ? found.albumId : null,
    albumTitle: albumTitle,
    artists: saved.artists.isEmpty && found.artists.isNotEmpty ? found.artists : null,
    releaseDate: releaseDate,
    musicVideoType: saved.musicVideoType.isEmpty && found.musicVideoType.isNotEmpty
        ? found.musicVideoType
        : null,
  );
}

/// Whether [fillMissingDetails] would change anything.
bool detailsDiffer(Song a, Song b) =>
    a.duration != b.duration ||
    a.albumId != b.albumId ||
    a.albumTitle != b.albumTitle ||
    a.artists.length != b.artists.length ||
    a.releaseDate != b.releaseDate ||
    a.musicVideoType != b.musicVideoType;
