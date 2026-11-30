import 'dart:io';

import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:auvy/services/http_pool.dart';

/// Counts image downloads for the diagnostics log.
///
/// Images load through the cache manager's own file service, so they need their
/// own counter. [repeats] counts URLs downloaded more than once this session; a
/// high number means the disk cache is evicting art that is still in use.
class _CountingFileService extends FileService {
  final FileService _inner;
  _CountingFileService(this._inner);

  static int fetches = 0;
  static int repeats = 0;

  /// Fetches whose response did not declare a size.
  static int unsized = 0;
  // Bounded, so the diagnostic cannot grow without limit.
  static final Set<String> _seen = {};

  @override
  Future<FileServiceResponse> get(String url,
      {Map<String, String>? headers}) async {
    final response = await _inner.get(url, headers: headers);
    fetches++;
    if (_seen.length > 4000) _seen.clear();
    if (!_seen.add(url)) repeats++;
    if ((response.contentLength ?? 0) <= 0) unsized++;
    // Logged every 25 fetches rather than per image. Byte totals come from the
    // data-usage tracker (these fetches go through the tracked client); this counter
    // reports fetch and repeat counts, which that tracker cannot see.
    if (fetches % 25 == 0) {
      print('images: $fetches fetched, $repeats REPEATS'
          '${unsized > 0 ? ', $unsized unsized' : ''}'
          ' — bytes are on Storage & data (artwork)');
    }
    return response;
  }
}

class CustomImageCacheManager extends CacheManager {
  static const key = 'auvyImageCache';
  
  static final CustomImageCacheManager _instance = CustomImageCacheManager._();
  factory CustomImageCacheManager() => _instance;
  
  CustomImageCacheManager._() : super(
    Config(
      key,
      stalePeriod: const Duration(days: 30),
      // Sized for a whole browsing session. The cache evicts by object count and one
      // cover can be stored at several sizes, so a small limit evicts art that is
      // still on screen and re-downloads it on scroll-back. 2500 covers is a couple of
      // hundred MB at most, and old entries are still pruned by `stalePeriod`.
      maxNrOfCacheObjects: 2500,
      // The index is kept in SQLite, a row per cover. The JSON index rewrites
      // the whole list (thousands of entries) on the UI thread each time covers
      // arrive, a dropped frame on any screen loading new art. On the computer
      // the same API runs on SQLite through FFI, on its own isolate (see
      // DesktopPlatform.install).
      repo: CacheObjectProvider(databaseName: key),
      // Uses the app's shared, tracked HTTP client, so image bytes show up in the
      // Storage & data screen and reuse pooled connections.
      fileService: _CountingFileService(
          HttpFileService(httpClient: HttpPool().getClient())),
    ),
  );
  
  /// Once, a while after launch: removes the covers the old JSON index knew
  /// about, which the SQLite index doesn't (they would otherwise stay in the
  /// cache folder untracked), and the old index file. Only files the current
  /// index doesn't list are touched.
  static Future<void> dropUntrackedOnce() async {
    const flag = 'auvy_image_cache_sqlite_migrated';
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(flag) == true) return;
      final repo = CacheObjectProvider(databaseName: key);
      await repo.open();
      final Set<String> tracked;
      try {
        tracked = {for (final o in await repo.getAllObjects()) o.relativePath};
      } finally {
        await repo.close();
      }
      final dir = Directory(p.join((await getTemporaryDirectory()).path, key));
      var removed = 0;
      if (await dir.exists()) {
        await for (final e in dir.list()) {
          if (e is File && !tracked.contains(p.basename(e.path))) {
            try {
              await e.delete();
              removed++;
            } catch (_) {}
          }
        }
      }
      await JsonCacheInfoRepository(databaseName: key).deleteDataFile();
      await prefs.setBool(flag, true);
      print('images: moved the cover index to SQLite, removed $removed untracked file(s)');
    } catch (e) {
      // Tried again next launch; the files are in a cache folder either way.
      print('images: cover index clean-up failed ($e)');
    }
  }

  Future<void> preloadImage(String url) async {
    if (url.isEmpty || !url.startsWith('http')) return;
    try {
      await downloadFile(url);
    } catch (e) {
      print('WARN: Image preload failed: $url');
    }
  }

}