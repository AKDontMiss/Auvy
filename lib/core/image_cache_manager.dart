import 'dart:async';
import 'dart:io';

import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:auvy/core/utils/safe_network.dart';
import 'package:auvy/services/http_pool.dart';

/// Wraps a [FileServiceResponse] stream so an oversized image response can
/// never exhaust memory or disk space even when Content-Length is missing/lied.
class _BoundedFileServiceResponse implements FileServiceResponse {
  final FileServiceResponse _inner;
  final int _maxBytes;
  _BoundedFileServiceResponse(this._inner, this._maxBytes);

  @override
  Stream<List<int>> get content {
    var total = 0;
    return _inner.content.transform(
      StreamTransformer<List<int>, List<int>>.fromHandlers(
        handleData: (chunk, sink) {
          total += chunk.length;
          if (total > _maxBytes) {
            sink.addError(HttpException('Image exceeds ${_maxBytes ~/ (1024 * 1024)} MB cap'));
            sink.close();
            return;
          }
          sink.add(chunk);
        },
      ),
    );
  }

  @override
  int? get contentLength => _inner.contentLength;

  @override
  String? get eTag => _inner.eTag;

  @override
  String get fileExtension => _inner.fileExtension;

  @override
  int get statusCode => _inner.statusCode;

  @override
  DateTime get validTill => _inner.validTill;
}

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

  static const int _maxImageBytes = 12 * 1024 * 1024;

  @override
  Future<FileServiceResponse> get(String url,
      {Map<String, String>? headers}) async {
    if (!isPublicHttpUrl(url)) {
      throw const HttpException('Blocked non-public image URL');
    }
    final response = await _inner.get(url, headers: headers);
    final declared = response.contentLength ?? 0;
    if (declared > _maxImageBytes) {
      unawaited(response.content.listen((_) {}).cancel());
      throw const HttpException('Image exceeds 12 MB cap');
    }
    fetches++;
    if (_seen.length > 4000) _seen.clear();
    if (!_seen.add(url)) repeats++;
    if (declared <= 0) unsized++;
    // Logged every 25 fetches rather than per image. Byte totals come from the
    // data-usage tracker (these fetches go through the tracked client); this counter
    // reports fetch and repeat counts, which that tracker cannot see.
    if (fetches % 25 == 0) {
      print('images: $fetches fetched, $repeats REPEATS'
          '${unsized > 0 ? ', $unsized unsized' : ''}'
          ' — bytes are on Storage & data (artwork)');
    }
    return _BoundedFileServiceResponse(response, _maxImageBytes);
  }
}

class CustomImageCacheManager extends CacheManager {
  static const key = 'auvyImageCache';

  /// Shared SQLite repository so [dropUntrackedOnce] participates in the same
  /// open/close reference count as the live [CacheManager] instead of closing
  /// sqflite's singleInstance database connection underneath it.
  static final CacheObjectProvider _repo = CacheObjectProvider(databaseName: key);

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
      repo: _repo,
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
      await _repo.open();
      final Set<String> tracked;
      try {
        tracked = {for (final o in await _repo.getAllObjects()) o.relativePath};
      } finally {
        await _repo.close();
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
    if (!isPublicHttpUrl(url)) return;
    try {
      await downloadFile(url);
    } catch (e) {
      print('WARN: Image preload failed (${e.runtimeType})');
    }
  }

}