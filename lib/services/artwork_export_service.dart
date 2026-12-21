import 'dart:io';

import 'package:flutter/services.dart';
import 'package:auvy/core/utils/safe_network.dart';
import 'package:auvy/services/http_pool.dart';
import 'package:auvy/services/listening_policy.dart';
import 'package:path_provider/path_provider.dart';

import 'package:auvy/data/dummy_data.dart';

/// Save a track's cover art as an image file.
///
/// Writes the original image rather than making the user screenshot the
/// player. On Android it goes to `/Pictures/Auvy`, so the gallery, wallpaper
/// pickers and chat apps can use it (covered by the same storage permission as
/// the download folder).
class ArtworkExportService {
  static const MethodChannel _folder = MethodChannel('com.auvy.app/folder');
  static const MethodChannel _backup = MethodChannel('com.auvy.app/backup');

  static const String _androidDir = '/storage/emulated/0/Pictures/Auvy';

  /// Human-readable save location toast matching the actual destination path
  /// written by [saveCover] / [savePng] across Android (incl. MediaStore
  /// Downloads fallback), iOS (`Files → Auvy → Covers`), macOS, and Windows.
  static String savedLocationLabel(String? savedPath) {
    if (Platform.isIOS) return 'Saved to Files → Auvy → Covers';
    final normalized = (savedPath ?? '').toLowerCase();
    if (Platform.isAndroid &&
        (normalized.startsWith('content://') || normalized.contains('download'))) {
      return 'Saved to Downloads/Auvy';
    }
    return 'Saved to Pictures/Auvy';
  }

  static Future<String> _resolveDir() async {
    if (Platform.isAndroid) return _androidDir;
    if (Platform.isMacOS || Platform.isWindows) {
      final home = Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
      if (home != null && home.isNotEmpty) {
        return '$home${Platform.pathSeparator}Pictures${Platform.pathSeparator}Auvy';
      }
    }
    final docs = await getApplicationDocumentsDirectory();
    return '${docs.path}/Covers';
  }

  /// Writes image bytes directly when permitted, falling back to Android's
  /// MediaStore Downloads channel on Android 10+ Scoped Storage where raw
  /// `/storage/emulated/0/Pictures/Auvy` writes fail with EACCES.
  static Future<String?> _writeImageBytes(Uint8List bytes, String base, String ext) async {
    try {
      final dirPath = await _resolveDir();
      final dir = Directory(dirPath);
      if (!dir.existsSync()) dir.createSync(recursive: true);
      var file = File('$dirPath${Platform.pathSeparator}$base$ext');
      var n = 2;
      while (file.existsSync()) {
        file = File('$dirPath${Platform.pathSeparator}$base ($n)$ext');
        n++;
      }
      await file.writeAsBytes(bytes);
      try {
        await _folder.invokeMethod('scanMedia', {'path': file.path});
      } catch (_) {}
      return file.path;
    } catch (_) {
      if (Platform.isAndroid) {
        try {
          final saved = await _backup.invokeMethod<String>(
            'saveToDownloads',
            {'name': '$base$ext', 'bytes': bytes},
          );
          if (saved != null && saved.isNotEmpty) return saved;
        } catch (_) {}
      }
      return null;
    }
  }

  static final RegExp _winReservedName =
      RegExp(r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])$', caseSensitive: false);

  /// Strip characters Android/Windows filesystems reject, trailing dots,
  /// Windows reserved device names, and cap the length (ext4 allows 255 bytes).
  static String _safeName(String raw) {
    var cleaned = raw
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (cleaned.length > 80) cleaned = cleaned.substring(0, 80).trim();
    cleaned = cleaned.replaceAll(RegExp(r'[.\s]+$'), '');
    if (cleaned.isEmpty) return 'cover';
    if (_winReservedName.hasMatch(cleaned)) return '${cleaned}_';
    return cleaned;
  }

  /// Saves a PNG made in the app (a share card) beside the covers, named
  /// [name]. Returns the saved path, or null with a reason the caller can show.
  static Future<({String? path, String? error})> savePng(Uint8List bytes, String name) async {
    final base = _safeName(name);
    final saved = await _writeImageBytes(bytes, base, '.png');
    if (saved == null) return (path: null, error: "Couldn't save the image");
    return (path: saved, error: null);
  }

  /// Returns the saved path, or null with a reason the caller can show.
  ///
  /// Requests the artwork at its largest size: the displayed URL usually carries
  /// a CDN size parameter (`=w544-h544`), which would save a thumbnail.
  static Future<({String? path, String? error})> saveCover(Song song) async {
    if (ListeningPolicy.offlineMode) {
      return (path: null, error: 'Offline mode is on');
    }
    final raw = song.image;
    if (!isPublicHttpUrl(raw)) {
      return (path: null, error: 'No cover art for this track');
    }

    // Upgrade the CDN size parameter in place. Everything before the first `=wN`
    // / `=sN` / `=hN` is the image identity; the rest is a rendering request.
    var url = raw;
    final size = RegExp(r'=[wsh]\d+').firstMatch(url);
    if (size != null) url = '${url.substring(0, size.start)}=s1200';

    try {
      var bytes = await readHttpBytesBounded(
        HttpPool().getClient(),
        Uri.parse(url),
        maxBytes: 15 * 1024 * 1024,
        timeout: const Duration(seconds: 20),
      );
      // A rejected size parameter is common on non-Google hosts (podcast and
      // radio artwork), so fall back to exactly what the app displays rather
      // than failing on a URL that was working a moment ago.
      if (bytes == null && url != raw) {
        bytes = await readHttpBytesBounded(
          HttpPool().getClient(),
          Uri.parse(raw),
          maxBytes: 15 * 1024 * 1024,
          timeout: const Duration(seconds: 20),
        );
      }
      if (bytes == null || bytes.isEmpty || !isValidImageMagic(bytes)) {
        return (path: null, error: "Couldn't download the cover");
      }

      // Pick the extension from the bytes, not the URL: these CDNs serve WebP from
      // paths ending in .jpg, and some galleries won't open a mislabelled file.
      final b = bytes;
      String ext = '.jpg';
      if (b.length >= 12) {
        if (b[0] == 0x89 && b[1] == 0x50) {
          ext = '.png';
        } else if (b[8] == 0x57 && b[9] == 0x45 && b[10] == 0x42 && b[11] == 0x50) {
          ext = '.webp';
        } else if (b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x38) {
          ext = '.gif';
        }
      }

      final artist = song.artist.isNotEmpty ? song.artist : song.displayArtist;
      final base = _safeName(
          artist.isEmpty ? song.title : '${song.title} - $artist');
      final saved = await _writeImageBytes(b, base, ext);
      if (saved == null) return (path: null, error: "Couldn't save the cover");
      return (path: saved, error: null);
    } catch (_) {
      return (path: null, error: "Couldn't save the cover");
    }
  }
}
