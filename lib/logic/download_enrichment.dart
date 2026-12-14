import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/logic/song_details_completion.dart';

// Albums and playlists Auvy finds on disk (folders copied in by hand, or
// downloads from before a reinstall) carry only what the files said: often a
// file name for a title ("03. Save_Your_Tears"), no length, no year, and no
// lyrics. The library fills these from the catalogue in the background, like
// "Refresh details", but gentler: the folder decides which album a track is on,
// so the catalogue's album and cover (often another edition) never replace it.

final RegExp _trackNumberPrefix = RegExp(r'^\s*\d{1,3}\s*[.\-_)]\s*');

/// Whether [title] is a file name rather than a song title: a leading track
/// number ("03. ", "3 - ") or underscores for spaces.
bool looksDiskNamed(String title) =>
    title.contains('_') || _trackNumberPrefix.hasMatch(title);

/// [title] without a file name's track number and underscores.
String cleanDiskTitle(String title) {
  final t = title
      .replaceFirst(_trackNumberPrefix, '')
      .replaceAll('_', ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return t.isEmpty ? title.trim() : t;
}

bool _unknownArtist(String a) {
  final l = a.trim().toLowerCase();
  return l.isEmpty || l == 'unknown artist' || l == 'unknown' || l == '<unknown>';
}

/// [saved] (a track found on disk) with its gaps filled from [found], the
/// catalogue's match, or just its file-name title cleaned when there is none.
/// What the files already say is kept, and so are the album, album link and a
/// cover: those belong to the folder the track is in.
Song enrichDetectedDownload(Song saved, Song? found) {
  final diskTitle = looksDiskNamed(saved.title);
  final title = diskTitle
      ? (found != null && found.title.trim().isNotEmpty
          ? found.title.trim()
          : cleanDiskTitle(saved.title))
      : saved.title;
  if (found == null) {
    return title == saved.title ? saved : saved.copyWith(title: title);
  }
  return saved.copyWith(
    title: title,
    artist: _unknownArtist(saved.artist) && !_unknownArtist(found.artist)
        ? found.artist
        : null,
    artists: saved.artists.isEmpty && found.artists.isNotEmpty ? found.artists : null,
    duration: !hasKnownLength(saved.duration) && hasKnownLength(found.duration)
        ? found.duration
        : null,
    releaseDate: saved.releaseDate.isEmpty && found.releaseDate.isNotEmpty
        ? found.releaseDate
        : null,
    isExplicit: saved.isExplicit ?? found.isExplicit,
    image: saved.image.isEmpty && found.image.isNotEmpty ? found.image : null,
    albumTitle: saved.albumTitle.trim().isEmpty && found.albumTitle.isNotEmpty
        ? found.albumTitle
        : null,
  );
}

/// Whether [enrichDetectedDownload] changed anything a listener would see.
bool enrichmentChanged(Song before, Song after) =>
    before.title != after.title ||
    before.artist != after.artist ||
    before.duration != after.duration ||
    before.releaseDate != after.releaseDate ||
    before.isExplicit != after.isExplicit ||
    before.image != after.image ||
    before.albumTitle != after.albumTitle;
