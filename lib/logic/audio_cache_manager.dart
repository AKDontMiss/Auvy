// Local storage for audio, cover art and lyrics: the auto-cache, user
// downloads, and the index that describes them.
import 'dart:io';
import 'package:auvy/logic/song_details_completion.dart' show hasKnownLength;
import 'package:auvy/services/event_log.dart';
import 'dart:convert';
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:metadata_god/metadata_god.dart';
import 'package:path_provider/path_provider.dart';
// normalize/isWithin: string checks can't safely answer "is this path inside
// that folder?" once `..` is involved. See [_deleteCollectionDirIfNoAudio].
import 'package:path/path.dart' as p;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:auvy/services/http_pool.dart';
import 'package:auvy/core/native_audio_engine.dart';
import 'package:auvy/services/lyrics_service.dart';
import 'package:auvy/services/audio_service.dart';
import 'package:auvy/services/search_service.dart';
import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/logic/media_kind.dart';
import 'package:auvy/logic/podcast_ids.dart';
import 'package:auvy/core/utils/container_path_resolver.dart';
import 'package:auvy/core/desktop/computer_folders.dart';
import 'package:auvy/core/safe_file_stem.dart';
import 'package:auvy/core/utils/local_path.dart';
import 'package:auvy/core/utils/safe_network.dart';

/// Audio files on disk, and the index that describes them.
///
/// Two kinds of file live here, and most methods treat them differently:
///
///   auto-cached  kept automatically as you listen, evicted when space runs
///                short. `isExplicitDownload == false`.
///   downloaded   requested by the user. Never evicted, and written to a
///                folder the user can browse (Music/Auvy on Android).
///
/// The auto-cache is capped (500 MB by default) and trimmed least-recently-used
/// first, except the user's most-played tracks, which are pinned. Downloads
/// don't count against the cap.
///
/// This class also owns lyrics and cover files on disk, and the startup scan
/// that re-adopts files found in the downloads folder, which is how downloads
/// survive a reinstall.
///
/// Note: cacheTrack() with an empty url downloads nothing. It checks whether the
/// native player already holds the whole track (the file it fetched to play it,
/// or a stream's play cache) and, if so, copies those bytes. That is how a track
/// you just listened to becomes cached for free.
class AudioCacheManager {
  /// When a download last failed for lack of space. Downloads stop and skip
  /// their retries for a while after it: each attempt downloaded until the
  /// disk was full, deleted the part and tried again, up to ~12 times a track.
  static DateTime? storageFullAt;
  static bool get storageFullRecently {
    final at = storageFullAt;
    return at != null && DateTime.now().difference(at) < const Duration(minutes: 5);
  }

  /// ENOSPC (28 on Android/iOS/macOS) or ERROR_DISK_FULL / HANDLE_DISK_FULL
  /// (112 / 39 on Windows).
  static bool isNoSpaceError(Object e) {
    if (e is! FileSystemException) return false;
    final code = e.osError?.errorCode;
    if (code == 28 || code == 112 || code == 39) return true;
    final msg = '${e.osError?.message ?? ''} ${e.message}'.toLowerCase();
    return msg.contains('no space') || msg.contains('disk is full') || msg.contains('not enough space');
  }

  static final AudioCacheManager _instance = AudioCacheManager._internal();
  factory AudioCacheManager() => _instance;
  AudioCacheManager._internal();
  void Function()? onCacheUpdated;

  // Cache configuration.
  int maxCacheSizeMB = 500; 
  static const int maxCacheAgeDays = 30;   
  static const int maxCachedTracks = 500;

  Directory? _cacheDir;
  Directory? _downloadDir;

  /// Android: where downloads go, once decided ('public' = Music/Auvy,
  /// 'private' = the app's own folder). Unset until the first download.
  static const _downloadBaseKey = 'auvy_download_base_v1';

  /// Set by the app's UI: explains and asks for music access. Null when there
  /// was no screen to ask from, so nothing is decided yet.
  static Future<bool?> Function()? askMusicFolderAccess;

  Future<void>? _folderChoice;

  /// Android, before the first download: asks whether downloads may go in the
  /// Music folder, and keeps the answer. Later calls return at once.
  Future<void> ensureDownloadFolder() {
    if (!Platform.isAndroid) return Future.value();
    return _folderChoice ??= _chooseDownloadFolder().whenComplete(() => _folderChoice = null);
  }

  Future<void> _chooseDownloadFolder() async {
    if (!_isInitialized) await initialize();
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getString(_downloadBaseKey) != null) return;
    final ask = askMusicFolderAccess;
    final ok = ask == null ? null : await ask();
    if (ok == null) return; // no screen to ask from; ask next time
    var base = 'private';
    if (ok) {
      final pub = Directory('/storage/emulated/0/Music/Auvy');
      try {
        await pub.create(recursive: true);
        _downloadDir = pub;
        base = 'public';
      } catch (e) {
        print('audio cache: could not use the Music folder ($e)');
      }
    }
    await prefs.setString(_downloadBaseKey, base);
    print('audio cache: downloads go to ${_downloadDir?.path} ($base)');
  }
  final Map<String, CachedTrackInfo> _cacheIndex = {};

  /// Auto-cached song ids that must not be evicted or expired: the user's "My
  /// Top 50" / most-played tracks, so they stay available offline. Explicit
  /// downloads are protected separately.
  Set<String> pinnedSongIds = {};

  /// Song ids involved in playback right now (playing, upcoming, or preloaded for
  /// gapless), protected from eviction.
  Set<String> protectedPlaybackIds = {};

  /// Tracks the "Cached" folder hides while an Undo toast is open. The folder
  /// lists disk state directly, so instead of deleting immediately the row is
  /// hidden here, and [removeFromCache] deletes the file once the undo window
  /// expires. Session-only: if the app dies meanwhile, the file survives.
  final Set<String> _pendingDeleteIds = {};

  void hidePendingDelete(String songId) {
    _pendingDeleteIds.add(songId);
    onCacheUpdated?.call();
    cacheEpoch.value++;
  }

  void restorePendingDelete(String songId) {
    _pendingDeleteIds.remove(songId);
    onCacheUpdated?.call();
    cacheEpoch.value++;
  }

  final StreamController<Map<String, double>> _downloadProgressController =
      StreamController<Map<String, double>>.broadcast();
  final Map<String, double> _activeDownloads = {};
  // Per-song in-flight cache/download deduplication lock so auto-cache + explicit
  // download (or repeated taps) cannot race on the same file path.
  final Map<String, Future<bool>> _inFlightCache = {};

  Stream<Map<String, double>> get downloadProgress => _downloadProgressController.stream;
  bool _isInitialized = false;
  Future<void>? _initFuture;

  Future<void> initialize() {
    // Library init, main() and the lyrics preload all call this at startup; a
    // single in-flight future stops MetadataGod from being initialised twice,
    // which throws.
    if (_isInitialized) return Future.value();
    return _initFuture ??= _doInitialize();
  }

  Future<void> _doInitialize() async {
    try {
      await MetadataGod.initialize();
    } catch (e) {
      // flutter_rust_bridge throws if already initialised; safe to ignore.
      print("MetadataGod init skipped: $e");
    }
    
    // Private cache directory.
    //
    // On iOS this uses Application Support, not Documents: with
    // `UIFileSharingEnabled`, Documents is visible in the Files app as "On My
    // iPhone → Auvy", which is where downloads and backup exports belong but not
    // internal cache files (id-named, untagged audio with loose cover and lyrics
    // files). Application Support is private, not shared, and not purged by the
    // system like Library/Caches. On Android Documents is already app-private.
    //
    // The downloads folder stays in Documents on iOS: those files are named
    // `Artist - Title.m4a`, carry embedded art, and are meant to be found.
    //
    // On a computer "Documents" is the user's own Documents folder, so
    // everything private goes under Application Support (Roaming on Windows)
    // there instead, and the cache itself under the local cache folder, which
    // doesn't roam (ComputerFolders.cache).
    final computer = Platform.isWindows || Platform.isMacOS;
    final appDir = computer
        ? await ComputerFolders.private()
        : await getApplicationDocumentsDirectory();
    final Directory cacheRoot = Platform.isIOS
        ? await getApplicationSupportDirectory()
        : computer
            ? await ComputerFolders.cache()
            : appDir;
    _cacheDir = Directory('${cacheRoot.path}/audio_cache');
    ContainerPathResolver.setDirectories(
      documentsDir: appDir.path,
      supportDir: cacheRoot.path,
    );
    
    if (!await _cacheDir!.exists()) {
      await _cacheDir!.create(recursive: true);
    }

    // Move any cache files still in the old visible location. The index stores
    // auto-cached entries as bare file names relative to _cacheDir, so changing the
    // directory without moving the files would orphan them and force re-downloads.
    // Moved per file, so one failure costs one re-download.
    if (Platform.isIOS) {
      await _moveCacheFrom(Directory('${appDir.path}/audio_cache'),
          from: 'the Files-visible Documents folder', to: 'Application Support');
    }
    // Windows kept the cache in Roaming AppData, next to the library.
    if (Platform.isWindows) {
      await _moveCacheFrom(Directory('${appDir.path}/audio_cache'),
          from: 'Roaming AppData', to: 'Local AppData');
    }

    // Android: the Music/Auvy folder when music access is already granted.
    // Nothing is asked here; the first download asks (ensureDownloadFolder),
    // and the choice is kept so the folder never moves under existing
    // downloads, whose paths are stored relative to it.
    bool hasPermission = true;
    String? chosenBase;
    if (Platform.isAndroid) {
      final prefs = await SharedPreferences.getInstance();
      chosenBase = prefs.getString(_downloadBaseKey);
      var granted = false;
      try {
        granted = (await Permission.storage.status).isGranted ||
            (await Permission.audio.status).isGranted;
      } catch (e) {
        print('audio cache: could not read music access ($e)');
      }
      hasPermission = granted && chosenBase != 'private';
      if (chosenBase == null && granted) {
        await prefs.setString(_downloadBaseKey, 'public');
        chosenBase = 'public';
      }
    }

    // Use the public folder on Android when permission was granted.
    if (Platform.isAndroid && hasPermission) {
      _downloadDir = Directory('/storage/emulated/0/Music/Auvy');
    } else if (computer) {
      // Music/Auvy, as Android's Music/Auvy: tagged files meant to be found.
      _downloadDir = await ComputerFolders.downloads();
    } else {
      // iOS, or permission denied: use the app's own folder.
      _downloadDir = Directory('${appDir.path}/Auvy_Downloads'); 
    }

    if (!await _downloadDir!.exists()) {
      try {
        await _downloadDir!.create(recursive: true);
      } catch (e) {
        print("WARN: Could not create public download folder (Storage permissions missing?): $e");
        _downloadDir = _cacheDir; // Ultimate fallback to internal cache
      }
    }
    
    await _loadCacheIndex();
    // An install from before the choice was kept, with downloads in the app's
    // own folder already: that folder is its choice.
    if (Platform.isAndroid &&
        chosenBase == null &&
        _cacheIndex.values.any((i) => i.isExplicitDownload)) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_downloadBaseKey, 'private');
    }
    _scanCollectionCovers();
    await _cleanupExpiredCache();
    // Remove cover files orphaned by older builds (which deleted audio but not its
    // cover). Unawaited; never worth delaying startup.
    unawaited(_sweepOrphanedSidecars());

    _isInitialized = true;
    // Log where both directories are and whether the cache is visible in Files.
    final cacheVisible = Platform.isIOS &&
        _cacheDir!.path.contains('/Documents/');
    print("Audio Cache Manager initialized: ${_cacheIndex.length} cached tracks");
    print("   cache    -> ${_cacheDir?.path} "
        "(${cacheVisible ? 'VISIBLE in Files — should not be' : 'private'})");
    print("   downloads-> ${_downloadDir?.path}");
  }

  /// One-time move of the private cache from where an earlier build kept it.
  /// Safe to repeat: files move one at a time, failures stay put (and re-download
  /// later), and the old directory is removed only once empty. A rename can't
  /// cross volumes (a redirected Windows profile), so a file is copied and the
  /// original deleted when the rename fails.
  Future<void> _moveCacheFrom(Directory old,
      {required String from, required String to}) async {
    try {
      if (!await old.exists()) return;
      if (old.path == _cacheDir!.path) return;
      var moved = 0, failed = 0;
      for (final entity in old.listSync(followLinks: false)) {
        if (entity is! File) continue;
        final target = '${_cacheDir!.path}/${entity.uri.pathSegments.last}';
        try {
          if (File(target).existsSync()) {
            // Already moved on an earlier launch; drop the leftover.
            await entity.delete();
            continue;
          }
          try {
            await entity.rename(target);
          } on FileSystemException {
            await entity.copy(target);
            await entity.delete();
          }
          moved++;
        } catch (_) {
          failed++;
        }
      }
      if (moved > 0 || failed > 0) {
        print('cache: moved $moved file(s) out of $from into $to'
            '${failed > 0 ? " ($failed could not be moved and will re-download)" : ""}');
      }
      try {
        if (old.listSync().isEmpty) await old.delete();
      } catch (_) {
        // An empty folder left behind is untidy, never harmful.
      }
    } catch (e) {
      print('WARN: cache migration skipped: $e');
    }
  }

  Future<void> _loadCacheIndex() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final indexJson = prefs.getString('audio_cache_index');
      
      if (indexJson != null) {
        final Map<String, dynamic> decoded = jsonDecode(indexJson);
        _cacheIndex.clear();
        _invalidateUrlIndex();
        final base = _downloadDir?.path;
        var rebased = 0;
        var seeded = 0;
        decoded.forEach((key, value) {
          final info = CachedTrackInfo.fromJson(value, _cacheDir!.path, base);
          // Only entries stored with an absolute path can have been re-based; legacy
          // bare file names always resolve against the cache dir.
          final stored = (value['fileName'] ?? '').toString();
          if (info.isExplicitDownload && isLocalAbsolutePath(stored)) {
            // The stored path didn't resolve and the relative one did (see
            // CachedTrackInfo.fromJson).
            if (info.filePath != stored) {
              rebased++;
            } else if ((value['relPath'] ?? '').isEmpty &&
                base != null &&
                info.filePath.startsWith('$base/')) {
              // Written by a build without relPath: add it now rather than on the next
              // save, or the entry would be lost on the next container move (on iOS, the
              // next reinstall).
              seeded++;
            }
          }
          _cacheIndex[key] = info;
          _invalidateUrlIndex();
        });
        if (rebased > 0) {
          print('cache index: re-based $rebased download path(s) onto the '
              'current app folder — the container moved, the files did not');
        }
        if (rebased > 0 || seeded > 0) await _saveCacheIndex();
        await _repairPlaceholderAlbums();
      }
    } catch (e) {
      print("WARN: Failed to load cache index: $e");
    }
  }

  /// Removes the phantom "Auvy Downloads" album from indexes that already have it.
  /// scanAndImportDownloads skips files already in the index, so tracks imported by
  /// an older build would otherwise keep the bad album name forever. Safe to run
  /// every launch: it does nothing once the index is clean, and
  /// [kDownloadsAlbumTag] is never a real album.
  Future<void> _repairPlaceholderAlbums() async {
    final hits = _cacheIndex.entries
        .where((e) => e.value.albumTitle.trim() == kDownloadsAlbumTag)
        .toList();
    if (hits.isEmpty) return;
    for (final e in hits) {
      _cacheIndex[e.key] = e.value.copyWith(albumTitle: '');
    }
    _invalidateUrlIndex();
    await _saveCacheIndex();
    print('downloads: cleared the placeholder album on ${hits.length} '
        'entr${hits.length == 1 ? "y" : "ies"} — they list flat again '
        'rather than under an "$kDownloadsAlbumTag" folder');
  }

  /// [silent] writes the index without notifying the UI. The epoch bump and
  /// `onCacheUpdated` exist so a finished download shows its badge immediately;
  /// an access-time update changes nothing visible.
  ///
  /// The UI hears at once (the in-memory index is already current), but the
  /// disk write is coalesced: an album download finished a track every second
  /// or two, and each save re-encoded the whole index and rewrote the whole
  /// preferences file. Writes now trail the last change by [_indexWriteDelay],
  /// never later than [_indexWriteMaxWait] after the first, and [flushIndex]
  /// writes at once when the app is put away. Returns at once: a download
  /// loop awaits this per track, and must not wait out the delay.
  Future<void> _saveCacheIndex({bool silent = false}) {
    if (!silent) {
      // After the current call stack, never inside it: [isCached] runs from
      // row builds and saves when it drops a missing file, and bumping the
      // epoch there would mark widgets dirty mid-build. (The old save had an
      // await before notifying, which deferred it the same way.)
      scheduleMicrotask(() {
        try {
          onCacheUpdated?.call();
        } catch (e) {
          print("WARN: cache update listener failed: $e");
        }
        cacheEpoch.value++; // wake reactive download/cached badges + buttons
      });
    }
    _indexWritePending = true;
    _indexWriteFirstAt ??= DateTime.now();
    final waited = DateTime.now().difference(_indexWriteFirstAt!);
    _indexWriteTimer?.cancel();
    _indexWriteTimer = Timer(
        waited >= _indexWriteMaxWait ? Duration.zero : _indexWriteDelay,
        flushIndex);
    return Future.value();
  }

  static const Duration _indexWriteDelay = Duration(milliseconds: 700);
  static const Duration _indexWriteMaxWait = Duration(seconds: 4);
  bool _indexWritePending = false;
  DateTime? _indexWriteFirstAt;
  Timer? _indexWriteTimer;
  Future<void>? _flushInFlight;

  /// Writes a pending index change now. Called when the app goes to the
  /// background, so a change is never left only in memory.
  /// Serialised so overlapping flushes cannot race and overwrite newer state.
  Future<void> flushIndex() async {
    _indexWriteTimer?.cancel();
    _indexWriteTimer = null;
    // A batched access-time write still waiting goes in this one.
    if (_accessSaveTimer != null) {
      _accessSaveTimer!.cancel();
      _accessSaveTimer = null;
      _indexWritePending = true;
    }
    if (_flushInFlight != null) {
      await _flushInFlight;
      if (!_indexWritePending) return;
    }
    if (!_indexWritePending) return;
    final run = _drainIndexFlush();
    _flushInFlight = run;
    try {
      await run;
    } finally {
      if (identical(_flushInFlight, run)) _flushInFlight = null;
    }
  }

  Future<void> _drainIndexFlush() async {
    while (_indexWritePending) {
      _indexWritePending = false;
      _indexWriteFirstAt = null;
      try {
        final prefs = await SharedPreferences.getInstance();
        final indexJson = jsonEncode(
          _cacheIndex.map((key, value) =>
              MapEntry(key, value.toJson(downloadBase: _downloadDir?.path)))
        );
        await prefs.setString('audio_cache_index', indexJson);
      } catch (e) {
        _indexWritePending = true;
        print("WARN: Failed to save cache index: $e");
        return;
      }
    }
  }

  /// Batches access-time writes. See [_updateAccessTime].
  Timer? _accessSaveTimer;

  void _scheduleSilentIndexSave() {
    _accessSaveTimer?.cancel();
    _accessSaveTimer = Timer(const Duration(seconds: 8), () {
      _accessSaveTimer = null;
      _saveCacheIndex(silent: true);
    });
  }

  /// Bumps whenever the cache index or pending-delete set changes (download done,
  /// track removed, undo). Badges and buttons that read
  /// isCached/isExplicitlyDownloaded rebuild on it so they update immediately.
  static final ValueNotifier<int> cacheEpoch = ValueNotifier(0);

  bool isCached(String songId) {
    if (!_cacheIndex.containsKey(songId)) return false;
    
    final info = _cacheIndex[songId]!;
    final file = File(info.filePath);
    
    try {
      if (!_fileOk(info.filePath)) {
        _forgetPath(info.filePath);
        try { if (file.existsSync()) file.deleteSync(); } catch (_) {}
        _cacheIndex.remove(songId);
        _invalidateUrlIndex();
        _saveCacheIndex();
        return false;
      }
    } catch (_) {
      return false;
    }
    
    final age = DateTime.now().difference(info.cachedAt);
    if (age.inDays > maxCacheAgeDays &&
        !info.isExplicitDownload &&
        !pinnedSongIds.contains(songId) &&
        !protectedPlaybackIds.contains(songId)) {
      // Only auto-remove if not explicitly downloaded, not pinned, and not
      // actively playing / queued / preloaded.
      removeFromCache(songId);
      return false;
    }
    
    return true;
  }

  /// Whether the audio for an explicit download is actually on disk. The index
  /// and filesystem can disagree (a file deleted outside the app, a failed
  /// write), so callers that skip work for "already downloaded" must check this,
  /// or a stale entry could never be retried.
  bool downloadedFileExists(String songId) {
    final info = _cacheIndex[songId];
    if (info == null) return false;
    try {
      return _fileOk(info.filePath);
    } catch (_) {
      return false;
    }
  }

  /// Files seen on disk with content, and when. Track rows ask [isCached] and
  /// [downloadedFileExists] on every rebuild, each a stat and a length read
  /// per row; a file confirmed a moment ago is taken as still there. Mutations
  /// inside Auvy (deletes, moves, wipes) forget only the affected paths, so
  /// caching one track does not force re-statting every other track on disk; a
  /// file removed outside Auvy drops out within [_fileOkTtlMs].
  final Map<String, int> _fileOkAt = {};
  static const int _fileOkTtlMs = 15000;
  static const int _maxDiskMemoEntries = 2000;

  void _forgetPath(String path) {
    if (path.isEmpty) return;
    _fileOkAt.remove(path);
    _seenOnDiskAt.remove(path);
  }

  void _clearDiskMemos() {
    _fileOkAt.clear();
    _seenOnDiskAt.clear();
  }

  void _markFileOk(String path) {
    if (path.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_fileOkAt.length >= _maxDiskMemoEntries && !_fileOkAt.containsKey(path)) {
      _fileOkAt.clear();
    }
    _fileOkAt[path] = now;
    _markOnDisk(path, now: now);
  }

  void _markOnDisk(String path, {int? now}) {
    if (path.isEmpty) return;
    final ts = now ?? DateTime.now().millisecondsSinceEpoch;
    if (_seenOnDiskAt.length >= _maxDiskMemoEntries && !_seenOnDiskAt.containsKey(path)) {
      _seenOnDiskAt.clear();
    }
    _seenOnDiskAt[path] = ts;
  }

  bool _fileOk(String path) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final seen = _fileOkAt[path];
    if (seen != null && now - seen < _fileOkTtlMs) return true;
    final f = File(path);
    final ok = f.existsSync() && f.lengthSync() > 0;
    if (ok) {
      _markFileOk(path);
    } else {
      _forgetPath(path);
    }
    return ok;
  }

  @visibleForTesting
  void seedCacheEntryForTest(CachedTrackInfo info) {
    _cacheIndex[info.songId] = info;
    _invalidateUrlIndex();
    _downloadedMemo = null;
    _autoCachedMemo = null;
  }

  @visibleForTesting
  void clearCacheIndexForTest() {
    _cacheIndex.clear();
    _invalidateUrlIndex();
    _clearDiskMemos();
    _downloadedMemo = null;
    _autoCachedMemo = null;
  }

  @visibleForTesting
  bool isPathMemoizedForTest(String path) =>
      _fileOkAt.containsKey(path) || _seenOnDiskAt.containsKey(path);

  @visibleForTesting
  Future<void> triggerIndexSaveForTest() => _saveCacheIndex();

  bool isExplicitlyDownloaded(String songId) {
    return _cacheIndex[songId]?.isExplicitDownload ?? false;
  }

  /// Read-only index entry for a track (size, path, cached-at), used by the Song
  /// Details sheet. Null when there is no local copy.
  CachedTrackInfo? getTrackInfo(String songId) => _cacheIndex[songId];

  String? getCachedPath(String songId) {
    if (!isCached(songId)) return null;
    
    // Mark as recently used whenever the file is requested for playback.
    _updateAccessTime(songId); 
    
    return _cacheIndex[songId]!.filePath;
  }


  /// Which collection a downloaded track belongs to, or null for a loose single.
  ///
  /// Derived from the file's folder (`Albums/<name>/…`, `Playlists/<name>/…`,
  /// `Podcasts/<show>/…`, or `Singles/`). The index never stored the collection,
  /// so the folder is the record, and it can't disagree with itself. Reading it
  /// back avoids an index format migration.
  ({String kind, String name})? downloadCollectionOf(String songId) {
    final info = _cacheIndex[songId];
    if (info == null || _downloadDir == null) return null;
    final normBase = _downloadDir!.path.replaceAll('\\', '/').replaceAll(RegExp(r'/+$'), '');
    final normFile = info.filePath.replaceAll('\\', '/');
    if (!normFile.startsWith('$normBase/')) return null;
    final rel = normFile.substring(normBase.length + 1);
    final segs = rel.split('/').where((s) => s.isNotEmpty).toList();
    if (segs.length < 3) return null; // <kind>/<name>/<file>
    if (segs[0] != 'Albums' && segs[0] != 'Playlists' && segs[0] != 'Podcasts') {
      return null;
    }
    return (kind: segs[0], name: segs[1]);
  }
  /// Memoised for a few seconds, because one library refresh asks several times
  /// and each call checks every download on disk (synchronously, on the UI
  /// thread), on app resume and every 15 minutes. The short TTL still re-checks
  /// on the next cycle, catching files deleted outside the app, and the cache
  /// epoch invalidates it immediately for changes made in the app.
  List<Song>? _downloadedMemo;
  int _downloadedMemoEpoch = -1;
  DateTime? _downloadedMemoAt;
  static const Duration _downloadedMemoTtl = Duration(seconds: 5);

  /// Returns the downloaded ID matching [songId] (checking [songId] first, then
  /// any learned audio/explicit twin IDs via [SearchService.knownTwinIds]), or
  /// null if neither [songId] nor any twin is explicitly downloaded.
  String? downloadedIdFor(String songId, {bool verifyFile = false}) {
    if (songId.isEmpty) return null;
    bool hit(String id) =>
        isExplicitlyDownloaded(id) && (!verifyFile || downloadedFileExists(id));
    if (hit(songId)) return songId;
    for (final twinId in SearchService.knownTwinIds(songId)) {
      if (hit(twinId)) return twinId;
    }
    return null;
  }

  /// True if [songId] or any learned audio/explicit twin is explicitly downloaded.
  bool isExplicitlyDownloadedOrTwin(String songId, {bool verifyFile = false}) =>
      downloadedIdFor(songId, verifyFile: verifyFile) != null;

  /// Returns the cached ID matching [songId] (checking [songId] first, then any
  /// learned audio/explicit twin IDs), or null if not cached.
  String? cachedIdFor(String songId) {
    if (songId.isEmpty) return null;
    if (isCached(songId)) return songId;
    for (final twinId in SearchService.knownTwinIds(songId)) {
      if (isCached(twinId)) return twinId;
    }
    return null;
  }

  /// True if [songId] or any learned audio/explicit twin is cached on disk.
  bool isCachedOrTwin(String songId) => cachedIdFor(songId) != null;

  /// Songs the user explicitly downloaded whose files are still on disk.
  List<Song> getDownloadedTracks() {
    final memo = _downloadedMemo;
    final at = _downloadedMemoAt;
    if (memo != null &&
        at != null &&
        _downloadedMemoEpoch == cacheEpoch.value &&
        DateTime.now().difference(at) < _downloadedMemoTtl) {
      return memo;
    }
    final fresh = _computeDownloadedTracks();
    _downloadedMemo = fresh;
    _downloadedMemoEpoch = cacheEpoch.value;
    _downloadedMemoAt = DateTime.now();
    return fresh;
  }

  List<Song> _computeDownloadedTracks() {
    return _cacheIndex.values
        .where((info) =>
            info.isExplicitDownload &&
            !_pendingDeleteIds.contains(info.songId) &&
            _onDisk(info.filePath))
        .map((info) => Song(
              id: info.songId, title: info.title, artist: info.artist,
              // Keep the network cover URL, not the local path: these Songs go into history,
              // recents and the Home mosaic, which are backed up to the cloud, and a local
              // path doesn't survive a reinstall. AuvyImage still finds the local cover from
              // the URL (getLocalPathFromUrl). The local path is used only for imported files
              // with no network URL.
              image: info.imageUrl.isNotEmpty ? info.imageUrl : info.localImagePath,
              albumTitle: info.albumTitle,
              albumId: info.albumId,
              releaseDate: info.releaseDate,
              episodeGuid: info.episodeGuid,
              // Song's own default when the record has no length.
              duration: info.duration.isNotEmpty ? info.duration : '0:00',
              isExplicit: info.isExplicit,
            )).toList();
  }

  /// Audio file extensions recognised when importing user-added files. `.webm` is
  /// included because YouTube's Opus audio comes in a WebM container, so some Auvy
  /// downloads use it and must be re-imported after a reinstall.
  static const Set<String> _audioExts = {
    '.mp3', '.m4a', '.aac', '.flac', '.wav', '.ogg', '.opus', '.mp4', '.weba',
    '.webm'
  };

  /// Scans the public Auvy folder for audio files and registers any not yet
  /// tracked, so a file the user copies in (e.g. from another player) becomes
  /// playable like a local library. Files under `Albums/<name>` or
  /// `Playlists/<name>` are grouped under that name; loose files are singles. Also
  /// prunes index entries whose download file was deleted.
  ///
  /// Returns the number of newly imported tracks. Needs no "All files access":
  /// MediaStore lists the folder's audio with READ_MEDIA_AUDIO, which the app
  /// already holds (the broad MANAGE_EXTERNAL_STORAGE is restricted by Play and a
  /// common malware signal).
  Future<int> scanAndImportDownloads() async {
    _folderArtMemo.clear();
    if (!_isInitialized) await initialize();
    if (_downloadDir == null) return 0;

    int imported = 0;
    try {
      final basePath = _downloadDir!.path;

      // Migrate old-format imported ids ('local:<relpath>', whose '/' broke the
      // derived lyrics_/cover_ file names). Only the index entry is dropped (the file
      // stays) so it re-imports below with a safe 'local_' id. One-time.
      final legacy = _cacheIndex.keys.where((k) => k.startsWith('local:')).toList();
      for (final k in legacy) {
        _cacheIndex.remove(k);
        _invalidateUrlIndex();
      }
      if (legacy.isNotEmpty) await _saveCacheIndex();

      final existingPaths = _cacheIndex.values.map((i) => i.filePath).toSet();

      // Enumerate via MediaStore rather than listSync: under scoped storage an app
      // can read media it has permission for but can't reliably list a shared folder.
      // MediaStore returns the audio in Music/Auvy whichever app wrote it. Falls back
      // to listSync when the channel is unavailable (headless engine, non-Android).
      final List<String> candidatePaths = [];
      if (Platform.isAndroid) {
        try {
          final rows = await const MethodChannel('com.auvy.app/folder')
              .invokeMethod<List<dynamic>>('listAudioIn', {
            'relativePath': 'Music/Auvy/',
          });
          for (final r in rows ?? const []) {
            final p = (r is Map ? r['path'] : null)?.toString() ?? '';
            if (p.isNotEmpty) candidatePaths.add(p);
          }
        } catch (e) {
          print("WARN: MediaStore listing unavailable, falling back: $e");
        }
      }
      if (candidatePaths.isEmpty) {
        try {
          for (final ent
              in _downloadDir!.listSync(recursive: true, followLinks: false)) {
            if (ent is File) candidatePaths.add(ent.path);
          }
        } catch (_) {/* unreadable folder → nothing to import */}

        // On iOS, files added through Files, AirDrop or other apps land in the
        // Documents root ("On My iPhone → Auvy"), not in `Auvy_Downloads`, so scan the
        // root too (same approach as LibraryExportService.findBackups).
        //
        // Not recursive: `Auvy_Backups` and `Inbox` are siblings here, and a recursive
        // walk could import things that aren't user music.
        if (Platform.isIOS) {
          try {
            final docs = await getApplicationDocumentsDirectory();
            for (final dir in [docs, Directory('${docs.path}/Inbox')]) {
              if (!dir.existsSync()) continue;
              for (final ent in dir.listSync(followLinks: false)) {
                if (ent is File) candidatePaths.add(ent.path);
              }
            }
          } catch (_) {/* unreadable folder → nothing to import */}
        }
      }
      print('scan: ${candidatePaths.length} candidate file(s) across '
          '${Platform.isIOS ? "Auvy_Downloads + Documents + Inbox" : "Music/Auvy"}');

      // Count why files were skipped, so "no new tracks found" can say whether the
      // folder was empty, held no audio, or held music already in the library.
      var skippedExt = 0, skippedKnown = 0;
      for (final path in candidatePaths) {
        final dot = path.lastIndexOf('.');
        final ext = dot >= 0 ? path.substring(dot).toLowerCase() : '';
        // A download cut off mid-way (Song.part.m4a) is not a track.
        if (!_audioExts.contains(ext) || path.toLowerCase().endsWith('.part$ext')) {
          skippedExt++;
          continue;
        }
        if (existingPaths.contains(path)) {
          skippedKnown++;
          continue; // already tracked
        }

        // Path relative to the Auvy folder → stable synthetic id and grouping.
        String rel = path.startsWith(basePath) ? path.substring(basePath.length) : path;
        rel = rel.replaceAll('\\', '/');
        if (rel.startsWith('/')) rel = rel.substring(1);

        // A `<file>.auvyid` sidecar (written at download time) carries the real video
        // id and network cover, so a reinstalled download gets its real id back (and
        // groups with its restored album) instead of a synthetic 'local_' id without
        // art.
        String scId = '', scImageUrl = '', scAlbum = '', scTitle = '', scArtist = '';
        try {
          // Check the hidden location first, then the legacy copy beside the audio, so
          // older downloads still get their ids back.
          final sc = sidecarCandidates(path).firstWhere(
              (f) => f.existsSync(),
              orElse: () => File('$path.auvyid'));
          if (sc.existsSync() && sc.lengthSync() <= 16 * 1024) {
            final m = jsonDecode(sc.readAsStringSync()) as Map;
            final rawScId = (m['id'] ?? '').toString().trim();
            if (RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(rawScId)) {
              scId = rawScId;
            }
            final rawScImg = (m['imageUrl'] ?? '').toString().trim();
            if (isPublicHttpUrl(rawScImg)) {
              scImageUrl = rawScImg;
            }
            scAlbum = (m['album'] ?? '').toString().trim();
            scTitle = (m['title'] ?? '').toString().trim();
            scArtist = (m['artist'] ?? '').toString().trim();
          }
        } catch (_) {}

        // Filesystem-safe id: it is embedded in derived file names (lyrics_<id>.json,
        // cover_<id>.jpg), so it must not contain path separators or ':'.
        final id = scId.isNotEmpty
            ? scId
            : 'local_${rel.replaceAll(RegExp(r'[\\/:]'), '_')}';
        if (_cacheIndex.containsKey(id)) continue;

        // Read embedded tags (best-effort).
        String title = '', artist = '', album = '', duration = '';
        String localImagePath = '';
        try {
          final meta = await MetadataGod.readMetadata(file: path);
          title = (meta.title ?? '').trim();
          artist = (meta.artist ?? '').trim();
          album = (meta.album ?? '').trim();
          duration = formatDurationMs(meta.durationMs);
          final picBytes = meta.picture?.data;
          if (picBytes != null &&
              picBytes.isNotEmpty &&
              picBytes.length <= 5 * 1024 * 1024 &&
              isValidImageMagic(picBytes)) {
            try {
              final cover = File('${_cacheDir!.path}/cover_local_${id.hashCode}.jpg');
              await cover.writeAsBytes(picBytes);
              localImagePath = cover.path;
            } catch (_) {}
          }
        } catch (_) {}

        // No cover in the file: the folder's own picture, as other players use
        // (cover.jpg, folder.jpg, front.jpg). Copied into the cache, so the
        // cover survives the folder being tidied and needs no media permission
        // to show later. Best-effort: a picture the app may not read is skipped.
        if (localImagePath.isEmpty && scImageUrl.isEmpty) {
          localImagePath = _folderArtFor(path, id) ?? '';
        }

        // Fall back to the file name ("Artist - Title.ext", Auvy's own convention).
        final fileName = rel.split('/').last;
        final baseName = fileName.replaceAll(RegExp(r'\.[^.]+$'), '');
        if (title.isEmpty) {
          final parts = baseName.split(' - ');
          if (parts.length >= 2) {
            if (artist.isEmpty) artist = parts.first.trim();
            title = parts.sublist(1).join(' - ').trim();
          } else {
            title = baseName.trim();
          }
        }
        if (title.isEmpty) continue;

        // Grouping from the folder (Albums/<name> or Playlists/<name>).
        if (album.isEmpty) {
          final segs = rel.split('/').where((s) => s.isNotEmpty).toList();
          if (segs.length >= 2 && (segs[0] == 'Albums' || segs[0] == 'Playlists')) {
            album = segs[1];
          }
        }

        int size = 0;
        try { size = File(path).lengthSync(); } catch (_) {}
        if (size <= 0) continue;

        // Sidecar metadata wins (exact title/artist/album and network cover).
        if (scTitle.isNotEmpty) title = scTitle;
        if (scArtist.isNotEmpty) artist = scArtist;
        if (scAlbum.isNotEmpty) album = scAlbum;

        // Auvy's own placeholder album tag is not a collection. Downloads without an
        // album are tagged [kDownloadsAlbumTag] so other players show something
        // sensible; reading it back as an album grouped every such track into an
        // "Auvy Downloads" folder after a reinstall. Cleared after the sidecar so it
        // catches the tag from either source.
        if (album.trim() == kDownloadsAlbumTag) album = '';

        _cacheIndex[id] = CachedTrackInfo(
          songId: id,
          title: title,
          artist: artist.isEmpty ? 'Unknown Artist' : artist,
          albumTitle: album,
          imageUrl: scImageUrl,
          localImagePath: localImagePath,
          filePath: path,
          fileSizeBytes: size,
          cachedAt: DateTime.now(),
          lastAccessedAt: DateTime.now(),
          isExplicitDownload: true, // treated as a download: offline + shown in Downloads
          duration: duration,
        );
        _invalidateUrlIndex();
        imported++;
        // Log each import with its id, so a track that keeps being re-imported and
        // pruned between launches can be traced (a real video id from a sidecar vs a
        // synthetic local_ id from the path).
        print('＋ imported "$title" as $id ← $rel');
      }

      // Prune index entries whose downloaded file was deleted (e.g. from a file
      // manager).
      final gone = _cacheIndex.entries
          .where((e) => e.value.isExplicitDownload && !File(e.value.filePath).existsSync())
          .map((e) => e.key)
          .toList();
      for (final id in gone) {
        // Log the path that was expected, to compare with the path just imported for
        // the same track.
        print('－ pruned $id — no file at ${_cacheIndex[id]?.filePath}');
        _cacheIndex.remove(id);
        _invalidateUrlIndex();
      }

      if (imported > 0 || gone.isNotEmpty) {
        await _saveCacheIndex();
        onCacheUpdated?.call();
      }
      print("Device scan: imported $imported new file(s), pruned ${gone.length} missing "
          "(skipped $skippedKnown already in the library, $skippedExt not audio, "
          "from ${candidatePaths.length} candidate(s)).");
    } catch (e) {
      // Usually a permission problem reading another app's files on Android 11+.
      print("WARN: Device scan failed (grant 'All files access'?): $e");
    }
    return imported;
  }

  /// Formats an embedded tag duration in milliseconds as `m:ss` (or `h:mm:ss`),
  /// returning `''` when absent, non-finite, or non-positive.
  static String formatDurationMs(num? durationMs) {
    if (durationMs == null || !durationMs.isFinite || durationMs <= 0) return '';
    final totalSecs = (durationMs / 1000).round();
    if (totalSecs <= 0) return '';
    final hours = totalSecs ~/ 3600;
    final mins = (totalSecs % 3600) ~/ 60;
    final secs = totalSecs % 60;
    final ss = secs.toString().padLeft(2, '0');
    if (hours > 0) return '$hours:${mins.toString().padLeft(2, '0')}:$ss';
    return '$mins:$ss';
  }

  /// Folder pictures already copied this scan, by folder, so an album's tracks
  /// share one copy.
  final Map<String, String?> _folderArtMemo = {};

  /// The picture beside [audioPath] that players treat as its album's cover,
  /// copied into the cache; null when there is none or it can't be read.
  String? _folderArtFor(String audioPath, String id) {
    final dir = p.dirname(audioPath);
    if (_folderArtMemo.containsKey(dir)) return _folderArtMemo[dir];
    String? found;
    try {
      final names = {
        for (final e in Directory(dir).listSync(followLinks: false))
          if (e is File) p.basename(e.path).toLowerCase(): e.path,
      };
      for (final want in const [
        'cover.jpg', 'cover.jpeg', 'cover.png', 'folder.jpg', 'folder.jpeg',
        'folder.png', 'front.jpg', 'front.jpeg', 'front.png', 'albumart.jpg',
      ]) {
        final src = names[want];
        if (src == null) continue;
        final f = File(src);
        final len = f.lengthSync();
        if (len <= 0 || len > 5 * 1024 * 1024) continue;
        final bytes = f.readAsBytesSync();
        if (!isValidImageMagic(bytes)) continue;
        final out = File('${_cacheDir!.path}/cover_folder_${dir.hashCode}.jpg');
        out.writeAsBytesSync(bytes, flush: true);
        found = out.path;
        break;
      }
    } catch (_) {}
    if (_folderArtMemo.length > 200) _folderArtMemo.clear();
    _folderArtMemo[dir] = found;
    return found;
  }

  bool shouldCacheTrack(String songId) {
    // Caching never stops when full: the size cap is enforced by evicting the
    // least recently used unprotected auto-cached track.
    return !isCached(songId);
  }
  

  /// Memoised like [getDownloadedTracks]: each call checked every cached file
  /// on disk, and the library and offline autoplay ask after every cache event.
  List<Song>? _autoCachedMemo;
  int _autoCachedMemoEpoch = -1;
  DateTime? _autoCachedMemoAt;

  List<Song> getAutoCachedTracks() {
    final memo = _autoCachedMemo;
    final at = _autoCachedMemoAt;
    if (memo != null &&
        at != null &&
        _autoCachedMemoEpoch == cacheEpoch.value &&
        DateTime.now().difference(at) < _downloadedMemoTtl) {
      return memo;
    }
    final fresh = List<Song>.unmodifiable(_computeAutoCachedTracks());
    _autoCachedMemo = fresh;
    _autoCachedMemoEpoch = cacheEpoch.value;
    _autoCachedMemoAt = DateTime.now();
    return fresh;
  }

  List<Song> _computeAutoCachedTracks() {
  return _cacheIndex.values
      .where((info) => !info.isExplicitDownload &&
          !_pendingDeleteIds.contains(info.songId) &&
          _onDisk(info.filePath))
      .map((info) => Song(
            id: info.songId,
            title: info.title,
            artist: info.artist,
              // Keep the network cover URL, not the local path (see getDownloadedTracks).
              image: info.imageUrl.isNotEmpty ? info.imageUrl : info.localImagePath,
            albumTitle: info.albumTitle,
            albumId: info.albumId,
            releaseDate: info.releaseDate,
            episodeGuid: info.episodeGuid,
            duration: info.duration.isNotEmpty ? info.duration : '0:00',
            isExplicit: info.isExplicit,
          ))
      .toList()
    ..sort((a, b) => _cacheIndex[b.id]!.lastAccessedAt.compareTo(_cacheIndex[a.id]!.lastAccessedAt));
  }

    
  Future<List<bool>> batchCacheTrack(
    List<({Song song, String streamUrl, String? userAgent})> batch,
    {int parallelDownloads = 3, 
     bool isExplicitDownload = false,
     String downloadType = 'Single',
     String? collectionName,
     /// Called after each chunk with the number of tracks finished so far, so a
     /// caller can show progress.
     void Function(int done, int total)? onProgress,
     /// Each song's place in the whole album or playlist (1-based), for the file
     /// number. The batch leaves out tracks already on disk, so its own order
     /// numbered a retried or resumed track 4 as "01".
     Map<String, int>? trackNumbers,
     /// Optional cancellation check (e.g. collection deleted mid-download).
     bool Function()? isCancelled,
    }
  ) async {
    if (!_isInitialized) await initialize();
    if (isExplicitDownload) await ensureDownloadFolder();
    
    final results = <bool>[];
    var savedCount = 0;
    final fullBefore = storageFullAt;
    
    for (int i = 0; i < batch.length; i += parallelDownloads) {
      if (isCancelled?.call() == true) {
        print('batch download cancelled for "${collectionName ?? downloadType}"');
        break;
      }
      if (storageFullAt != fullBefore) {
        print('batch download stopped for "${collectionName ?? downloadType}": storage full');
        break;
      }
      final chunk = batch.sublist(i, (i + parallelDownloads).clamp(0, batch.length));
      
      final chunkResults = await Future.wait(
        chunk.asMap().entries.map((entry) {
          final indexInChunk = entry.key;
          final item = entry.value;
          final trackNum = (downloadType == 'Album' || downloadType == 'Playlist')
              ? (trackNumbers?[item.song.id] ?? (i + indexInChunk + 1))
              : null;
          return cacheTrack(
            item.song,
            item.streamUrl,
            isExplicitDownload: isExplicitDownload,
            userAgent: item.userAgent,
            downloadType: downloadType,     // Pass it down
            collectionName: collectionName, // Pass it down
            trackNumber: trackNum,
          ).catchError((e) {
            print("WARN: Batch Item Failure for ${item.song.title}: $e");
            return false; 
          });
        })
      );
      if (isCancelled?.call() == true) {
        for (int j = 0; j < chunk.length; j++) {
          if (chunkResults[j]) removeFromCache(chunk[j].song.id);
        }
        print('batch download cancelled mid-chunk for "${collectionName ?? downloadType}"');
        break;
      }
      results.addAll(chunkResults);
      savedCount += chunkResults.where((r) => r).length;
      onProgress?.call(savedCount, batch.length);
      if (storageFullAt != fullBefore) {
        print('batch download stopped for "${collectionName ?? downloadType}": storage full');
        break;
      }
    }
    final ok = results.where((r) => r).length;
    print('batch download complete: $ok/${batch.length} saved'
        "${collectionName != null ? ' for \"$collectionName\"' : ''}");
    return results;
  }

  /// Caches the user's most-played tracks ("My Top 50") ahead of time and pins
  /// them so they aren't evicted. Limited per pass, and only run when allowed (the
  /// caller checks Wi-Fi / data saver). Skips anything already cached or
  /// downloaded.
  bool _isCachingTop = false;
  /// When a Top-50 track last failed to cache, so it isn't retried every pass.
  /// In memory only; a relaunch is a fair time to retry.
  static final Map<String, int> _topCacheFailedAt = {};
  static const int _topCacheRetryMs = 6 * 60 * 60 * 1000;

  Future<void> ensureTopTracksCached(List<Song> topTracks, {int maxPerPass = 6}) async {
    if (!_isInitialized) await initialize();
    if (_isCachingTop) return;
    _isCachingTop = true;
    try {
      // Pin every top track up front, including ones already cached.
      pinnedSongIds = {...pinnedSongIds, ...topTracks.map((s) => s.id)};

      int cachedThisPass = 0;
      // Attempts are capped, not just successes, so a track that can never resolve
      // (removed, region-locked) doesn't run the whole resolve chain every 5 minutes.
      int attemptsThisPass = 0;
      final now = DateTime.now().millisecondsSinceEpoch;
      _topCacheFailedAt.removeWhere((_, at) => now - at > _topCacheRetryMs);
      final audio = AudioService();
      for (final song in topTracks) {
        if (cachedThisPass >= maxPerPass) break;
        if (attemptsThisPass >= maxPerPass * 2) break;
        if (song.id.isEmpty || song.id.startsWith('http')) continue;
        if (isCached(song.id) || isExplicitlyDownloaded(song.id)) continue;
        if (!shouldCacheTrack(song.id)) continue;
        if (_topCacheFailedAt.containsKey(song.id)) continue;
        attemptsThisPass++;
        try {
          // A Top-50 track is played often, so its bytes may already be in the play
          // cache. Promotion is free; resolve a stream only if it finds nothing.
          if (await cacheTrack(song, '')) {
            cachedThisPass++;
            continue;
          }
          final stream = await audio.getStreamWithFallback(song.id, song.title, song.artist);
          final url = stream?['url'];
          var ok = false;
          if (url != null && url.isNotEmpty) {
            ok = await cacheTrack(song, url, userAgent: stream?['user_agent']);
          }
          if (ok) {
            cachedThisPass++;
          } else {
            _topCacheFailedAt[song.id] = now;
          }
        } catch (e) {
          _topCacheFailedAt[song.id] = now;
          print("WARN: Top-track cache failed for ${song.title}: $e");
        }
        // Space out downloads to leave bandwidth for playback.
        await Future.delayed(const Duration(milliseconds: 500));
      }
      if (cachedThisPass > 0) print("Cached $cachedThisPass top track(s)");
    } finally {
      _isCachingTop = false;
    }
  }

  /// Whether [path] is inside the public downloads folder. Checked by directory
  /// rather than by `isExplicitDownload`, because that flag is what might be
  /// wrong.
  bool _isInDownloadsDir(String path) {
    final dir = _downloadDir?.path;
    if (dir == null || dir.isEmpty) return false;
    return path.replaceAll('\\', '/').startsWith(dir.replaceAll('\\', '/'));
  }

  /// Where an explicit download belongs in the public folder (creates the
  /// subfolder). Shared by the "already cached, move it" and "fresh download"
  /// paths so both compute it the same way.
  Future<String> _publicDownloadPath(
    Song song, {
    String downloadType = 'Single',
    String? collectionName,
    int? trackNumber,
  }) async {
    final safeTitle = _sanitizeSegment(song.title);
    final safeArtist = _sanitizeSegment(song.artist);

    String subFolder = 'Singles';
    if (song.albumTitle == 'Podcast') {
      final safePodcastName =
          safeArtist.isNotEmpty ? safeArtist : 'Unknown Podcast';
      subFolder = 'Podcasts/$safePodcastName';
    } else if (downloadType == 'Playlist' && collectionName != null) {
      subFolder = 'Playlists/${_sanitizeSegment(collectionName)}';
    } else if (downloadType == 'Album' && collectionName != null) {
      subFolder = 'Albums/${_sanitizeSegment(collectionName)}';
    } else if (downloadType == 'Single') {
      subFolder = 'Singles';
    } else if (song.albumTitle.isNotEmpty && song.albumTitle != 'null') {
      subFolder = 'Albums/${_sanitizeSegment(song.albumTitle)}';
    }

    final targetDir = Directory(p.join(_downloadDir!.path, subFolder));
    if (!await targetDir.exists()) {
      await targetDir.create(recursive: true);
    }

    // File name convention. Album and playlist downloads start with a zero-padded
    // track number, so file managers and car stereos (which sort alphabetically)
    // keep playing order; singles are "Artist - Title" so a folder of unrelated
    // tracks groups by artist.
    //
    // The `.m4a` extension is provisional: the real container is only known once
    // bytes are on disk (it may be Opus/WebM), and [_retitleToRealContainer] fixes
    // the name afterwards.
    const ext = 'm4a';
    final bool numbered = subFolder.startsWith('Albums/') ||
        subFolder.startsWith('Playlists/');
    if (numbered && trackNumber != null && trackNumber > 0) {
      final n = trackNumber.toString().padLeft(2, '0');
      // Artist included even inside an album folder, since compilations and features
      // make "02 Title" ambiguous once the file is moved.
      return p.join(targetDir.path, '$n $safeArtist - $safeTitle.$ext');
    }
    return p.join(targetDir.path, '$safeArtist - $safeTitle.$ext');
  }

  /// Canonical containment check for cache files (prevents `..` escapes and
  /// sibling directory prefix collisions such as `audio_cache_other`).
  bool _isInsideCacheDir(String path) {
    final dir = _cacheDir;
    if (dir == null || path.isEmpty) return false;
    final root = p.normalize(dir.absolute.path);
    final target = p.normalize(File(path).absolute.path);
    return p.isWithin(root, target);
  }

  /// Whether a finished download contains the whole track.
  ///
  /// Compares the bytes on disk with the expected length, from the response's
  /// `content-length` or the `clen=` parameter in the stream URL. (A plain "more
  /// than 1 MB" check accepted truncated files, which then stopped early on every
  /// play from cache.) The size floor remains only as a fallback when no length is
  /// declared.
  @visibleForTesting
  static bool downloadLooksComplete(
      String title, int onDisk, int declaredLength, String? clenParam) {
    final fromUrl = int.tryParse(clenParam ?? '') ?? 0;
    final expected = declaredLength > 0 ? declaredLength : fromUrl;
    if (expected <= 0) {
      // No length to compare against: keep the old floor, and log it.
      final ok = onDisk > 1024 * 1024;
      if (!ok) {
        print('WARN: "$title": ${onDisk ~/ 1024}KB downloaded and no length was '
            'declared — too small to trust, treating as incomplete');
      }
      return ok;
    }
    if (onDisk >= expected) return true;

    // Allow a small shortfall. Some hosts declare slightly more than they send (a
    // few KB short of tens of MB), which is not a truncation. A dropped connection
    // leaves a large fraction missing, so:
    //
    //   • within 0.5% AND within 128 KB → accepted and logged
    //   • anything more                 → truncated, refused
    final short = expected - onDisk;
    final tolerated = short <= (expected * 0.005) && short <= 128 * 1024;
    if (tolerated) {
      print('"$title": ${short ~/ 1024}KB short of the declared '
          '${expected ~/ 1024}KB (${(short / expected * 100).toStringAsFixed(3)}%) '
          '— accepted as a short tail, not a truncation');
      return true;
    }
    print('WARN: "$title" TRUNCATED: ${onDisk ~/ 1024}KB of '
        '${expected ~/ 1024}KB — not registering it as cached, or every play '
        'from cache would stop early');
    return false;
  }

  /// The size the filesystem reports, or 0 if there is no readable file. Used
  /// instead of recorded sizes (index, promotion result, progress totals), which
  /// could claim bytes that weren't there.
  static Future<int> _actualSizeOf(String path) async {
    if (path.isEmpty) return 0;
    try {
      final f = File(path);
      if (!await f.exists()) return 0;
      return await f.length();
    } catch (_) {
      return 0;
    }
  }
  /// The folder name [raw] becomes on disk. Exposed so library titles can be
  /// compared with download folder names after both go through the same
  /// sanitiser.
  static String folderNameFor(String raw) => _sanitizeSegment(raw);

  /// Makes one path segment safe on Android, Windows and macOS at once: strips
  /// reserved characters, control characters, and trailing dots/spaces (which
  /// Windows rejects), collapses repeated whitespace, and never returns an empty
  /// segment.
  static String _sanitizeSegment(String raw) {
    var s = raw
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '')
        .replaceAll(RegExp(r'[\x00-\x1F\x7F]'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    // Windows rejects names ending in '.' or ' '.
    s = s.replaceAll(RegExp(r'[. ]+$'), '');
    // Stay well under the 255-byte segment limit once number, separator and
    // extension are added, then re-strip trailing dots/spaces that truncation
    // could expose (Windows rejects names ending in '.' or ' ').
    if (s.length > 80) s = s.substring(0, 80).trim();
    s = s.replaceAll(RegExp(r'[. ]+$'), '');
    if (s.isEmpty) return 'Unknown';
    // Windows keeps device names (CON, NUL, COM1…, with or without an
    // extension) for itself: an album called "Con" could not become a folder.
    // Only there, so the phones' existing folder names stay as they are.
    if (Platform.isWindows && _windowsDeviceName.hasMatch(s)) s = '${s}_';
    return s;
  }

  static final RegExp _windowsDeviceName =
      RegExp(r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\..*)?$', caseSensitive: false);

  /// Moves a file, falling back to copy and delete. `rename` fails across
  /// filesystems (app storage → public Music), so the fallback is the usual path
  /// here.
  Future<bool> _movePreservingBytes(String from, String to) async {
    try {
      final src = File(from);
      if (!src.existsSync()) return false;
      if (from == to) return true;
      try {
        await src.rename(to);
        _forgetPath(from);
        _markOnDisk(to);
        return true;
      } catch (_) {
        // Across mounts (Android's private cache → Music/Auvy) it is a copy.
        // Copied under a ".part." name and renamed once complete: a copy cut
        // short (disk full) left a truncated file under the real name, which
        // the next launch imported as a track that stops partway.
        final tmp = File('$to.part.copy');
        try {
          await src.copy(tmp.path);
          if (await tmp.length() != await src.length()) {
            throw const FileSystemException('incomplete copy');
          }
          await tmp.rename(to);
        } catch (e) {
          if (isNoSpaceError(e)) storageFullAt = DateTime.now();
          try {
            if (tmp.existsSync()) await tmp.delete();
          } catch (_) {}
          return false;
        }
        // Delete the source only once the copy is in place.
        try {
          await src.delete();
        } catch (_) {}
        _forgetPath(from);
        _markOnDisk(to);
        return true;
      }
    } catch (_) {
      return false;
    }
  }

  /// The file extension that matches what the bytes actually are, from the
  /// container's magic number, or null if unrecognised.
  ///
  /// Not every download is `.m4a`: YouTube's best audio is Opus in WebM. With the
  /// wrong extension, MP4 tags and cover art can't be written, and Android's media
  /// scanner refuses the file, so other apps can't see it.
  /// Sniffing the bytes also works for files promoted from the native player's
  /// copy, where no mime type was ever seen.
  static Future<String?> _sniffAudioExtension(File f) async {
    try {
      final raf = await f.open();
      List<int> head;
      try {
        head = await raf.read(64);
      } finally {
        await raf.close();
      }
      if (head.length < 12) return null;
      bool at(int off, List<int> sig) {
        if (off + sig.length > head.length) return false;
        for (var i = 0; i < sig.length; i++) {
          if (head[off + i] != sig[i]) return false;
        }
        return true;
      }

      // Matroska/WebM; YouTube's Opus arrives here.
      if (at(0, const [0x1A, 0x45, 0xDF, 0xA3])) return 'webm';
      // ISO-BMFF: the box length comes first, so 'ftyp' is at offset 4.
      if (at(4, const [0x66, 0x74, 0x79, 0x70])) return 'm4a';
      if (at(0, const [0x66, 0x4C, 0x61, 0x43])) return 'flac';
      if (at(0, const [0x52, 0x49, 0x46, 0x46]) &&
          at(8, const [0x57, 0x41, 0x56, 0x45])) return 'wav';
      // Ogg holds both Opus and Vorbis; the codec header says which. `.opus` is the
      // widely playable name, while `.ogg` implies Vorbis to some players.
      if (at(0, const [0x4F, 0x67, 0x67, 0x53])) {
        for (var i = 0; i + 8 <= head.length; i++) {
          if (at(i, const [0x4F, 0x70, 0x75, 0x73, 0x48, 0x65, 0x61, 0x64])) {
            return 'opus';
          }
        }
        return 'ogg';
      }
      // ID3v2, or a bare MPEG frame sync.
      if (at(0, const [0x49, 0x44, 0x33])) return 'mp3';
      if (head[0] == 0xFF && (head[1] & 0xE0) == 0xE0) return 'mp3';
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Renames [path] so its extension matches its real container and returns the
  /// new path (unchanged if already right or if the rename fails; a misnamed file
  /// still plays, so this must never lose a download).
  static Future<String> _retitleToRealContainer(String path) async {
    final f = File(path);
    if (!f.existsSync()) return path;
    final sniffed = await _sniffAudioExtension(f);
    if (sniffed == null) return path;
    // Audio in WebM is named `.weba` (audio/webm), not `.webm`: Android maps
    // `.webm` to video/webm, and the public Music folder only takes audio types,
    // so a rename to `.webm` is refused there and the Opus file would stay
    // `.m4a`, untaggable and mislabelled.
    final real = sniffed == 'webm' ? 'weba' : sniffed;
    final dot = path.lastIndexOf('.');
    final slash = path.lastIndexOf(RegExp(r'[/\\]'));
    final current = dot > slash ? path.substring(dot + 1).toLowerCase() : '';
    if (current == real) return path;
    final target = '${dot > slash ? path.substring(0, dot) : path}.$real';
    try {
      // A re-download of the same track replaces its own previous file.
      final existing = File(target);
      if (existing.existsSync() && target != path) await existing.delete();
      await f.rename(target);
      return target;
    } catch (e) {
      // Said, not swallowed: a refused rename leaves the file under the wrong
      // extension, and the tag writer then fails on it with no visible cause.
      print('WARN: could not rename ${path.split('/').last} to .$real ($e)');
      return path;
    }
  }

  /// Caches or downloads a track (audio, cover art and lyrics) and records it
  /// in the index. Returns true when a playable file ended up on disk.
  ///
  /// An empty [streamUrl] means "promote only": copy the native player's whole
  /// copy of the track if it has one, and download nothing.
  /// [isExplicitDownload] puts the file in the public downloads folder and
  /// protects it from eviction.
  Future<bool> cacheTrack(Song song, String streamUrl, {
    bool isExplicitDownload = false, 
    String? userAgent,
    String downloadType = 'Single',
    String? collectionName,
    /// 1-based position within an album/playlist download, used to prefix the file
    /// name so a file manager sorts the folder in playing order. Null for a single
    /// track.
    int? trackNumber,
  }) async {
    // The first download on Android decides its folder (see ensureDownloadFolder).
    if (isExplicitDownload) await ensureDownloadFolder();
    while (_inFlightCache[song.id] != null) {
      final inflight = _inFlightCache[song.id]!;
      if (!isExplicitDownload) return inflight;
      // Wait for any in-flight cache/download of the same track to finish
      // cleanly before promoting/upgrading it to an explicit download.
      try {
        await inflight;
      } catch (_) {}
    }
    final completer = Completer<bool>();
    _inFlightCache[song.id] = completer.future;
    var result = false;
    try {
      if (!_isInitialized) await initialize();
      if (!isExplicitDownload && isExplicitlyDownloaded(song.id)) {
        result = true;
        return true;
      }
      if (!isExplicitDownload && !shouldCacheTrack(song.id)) {
        result = false;
        return false;
      }

    try {
      String filePath;
      int fileSizeBytes = 0;
      String localImagePath = '';
      bool audioDownloadSuccess = false;

      // Should an explicit download reuse the cached bytes?
      //
      // Usually yes: the track you just played is already on disk, so downloading it
      // costs nothing. The exception is a cached Opus/WebM file, which can't hold
      // tags; reusing it would give the user a file with no title, artist or cover.
      // So a user download re-fetches as MP4 in that case, costing one track of data,
      // only when the user asked for a file. Auto-cache never takes this path.
      bool redownloadForTags = false;
      // The old copy, removed only once the replacement is safely on disk, so a
      // failed re-fetch never costs the user the track they had.
      String? supersededPath;
      if (isExplicitDownload && streamUrl.isNotEmpty && isCached(song.id)) {
        final cachedPath = _cacheIndex[song.id]!.filePath;
        final f = File(cachedPath);
        if (f.existsSync()) {
          final container = await _sniffAudioExtension(f);
          redownloadForTags = container != null && container != 'm4a';
          if (redownloadForTags) supersededPath = cachedPath;
        }
      }

      // 1. Prepare the file path.
      if (isCached(song.id) && !redownloadForTags) {
        final info = _cacheIndex[song.id]!;
        filePath = info.filePath;
        fileSizeBytes = info.fileSizeBytes;

        // Check the file on disk, not the size the index recorded: an entry claiming
        // zero bytes would otherwise be reported as cached and handed to the decoder as
        // an empty file.
        final onDisk = await _actualSizeOf(filePath);
        if (onDisk <= 0) {
          print('WARN: cache index claims ${song.title} is cached at $filePath '
              '(${info.fileSizeBytes} B) but the file is missing or EMPTY — '
              're-downloading and dropping the stale entry');
          _cacheIndex.remove(song.id);
          _invalidateUrlIndex();
          fileSizeBytes = 0;
          // Assign a fresh destination path rather than leaving filePath empty.
          if (isExplicitDownload) {
            filePath = await _publicDownloadPath(song,
                downloadType: downloadType,
                collectionName: collectionName,
                trackNumber: trackNumber);
          } else {
            final fileName =
                '${safeFileStem(song.id)}_${DateTime.now().millisecondsSinceEpoch}.m4a';
            filePath = '${_cacheDir!.path}/$fileName';
          }
        } else {
          audioDownloadSuccess = true;
          if (onDisk != info.fileSizeBytes) {
            // Correct the index size quietly and log it once; eviction does its arithmetic
            // with it.
            print('cache index size corrected for ${song.title}: '
                '${info.fileSizeBytes} B → $onDisk B');
            fileSizeBytes = onDisk;
          }
        }

        // The track is already auto-cached in the private folder: move the file into
        // the public downloads folder. Without this, downloading a cached track only
        // flipped `isExplicitDownload` and nothing ever reached /Music/Auvy. The bytes
        // are already local, so no network is used.
        if (isExplicitDownload && !_isInDownloadsDir(filePath)) {
          final target = await _publicDownloadPath(song,
              downloadType: downloadType,
              collectionName: collectionName,
              trackNumber: trackNumber);
          final moved = await _movePreservingBytes(filePath, target);
          if (moved) {
            filePath = target;
            try {
              fileSizeBytes = await File(target).length();
            } catch (_) {}
          } else {
            // Never mark a private _cacheDir file as an explicit download if
            // moving it into the public Downloads directory failed.
            print('WARN: failed to move cached track "${song.title}" into Downloads ($target)');
            result = false;
            return false;
          }
        }
      } else {
        // Make room first, except for a tag re-fetch (it replaces bytes already
        // counted) and a promote-only call (no url), which may produce nothing and
        // shouldn't evict a track for that. Promotions are trimmed by the periodic
        // enforceCacheLimit pass.
        if (!redownloadForTags && streamUrl.isNotEmpty) {
          await _ensureCacheSpace(currentPlayingId: song.id);
        }

        if (isExplicitDownload) {
          filePath = await _publicDownloadPath(song,
              downloadType: downloadType,
              collectionName: collectionName,
              trackNumber: trackNumber);
        } else {
          // Internal background cache.
          final fileName = '${safeFileStem(song.id)}_${DateTime.now().millisecondsSinceEpoch}.m4a';
          filePath = '${_cacheDir!.path}/$fileName';
        }
      }

      // Pooled connections; audio, cover and lyrics download in parallel.
      final pool = HttpPool();
      
      final tasks = <Future<void> Function()>[
        // Task A: audio.
        () async {
          if (!isCached(song.id) || redownloadForTags) {
            // Promotion first: if the native player holds the whole track (the file it
            // fetched to play it, or a stream's play cache), copy those bytes instead of
            // downloading again. No data cost; falls through to HTTP only when it
            // doesn't have it all.
            //
            // Skipped for a tag re-fetch, since the player's copy is the untaggable Opus
            // this download is replacing.
            try {
              final promo = redownloadForTags
                  ? null
                  : await NativeAudioEngine.promoteFromPlayCache(song.id, filePath);
              if (promo != null && promo['promoted'] == true) {
                fileSizeBytes = (promo['bytes'] as num?)?.toInt() ?? 0;
                if (fileSizeBytes <= 0) {
                  try { fileSizeBytes = await File(filePath).length(); } catch (_) {}
                }
                // A promotion that produced no bytes failed. Registering an empty file as
                // cached would make playback prefer it and die mid-track, so delete it and fall
                // through to a real download.
                if (fileSizeBytes <= 0) {
                  try { await File(filePath).delete(); } catch (_) {}
                  print("WARN: play-cache promotion for ${song.title} produced an "
                      "EMPTY file — discarding it and downloading properly");
                } else {
                  // Explicit downloads need taggable MP4/M4A when a stream URL
                  // is available; reject promoted Opus/WebM so we fetch MP4.
                  final promotedContainer = (isExplicitDownload && streamUrl.isNotEmpty)
                      ? await _sniffAudioExtension(File(filePath))
                      : null;
                  if (promotedContainer != null && promotedContainer != 'm4a') {
                    try { await File(filePath).delete(); } catch (_) {}
                    fileSizeBytes = 0;
                    print('play-cache promotion for "${song.title}" was $promotedContainer — '
                        're-fetching MP4 for explicit download tags');
                  } else {
                    audioDownloadSuccess = true;
                    _activeDownloads[song.id] = 1.0;
                    _downloadProgressController.add(Map.from(_activeDownloads));
                    return; // promoted from play-cache — skip the HTTP download
                  }
                }
              }
            } catch (_) {}
            // Promote-only callers (e.g. the track-end auto-cache) pass an empty url;
            // nothing to download, so stop here.
            if (streamUrl.isEmpty) return;
            int retryCount = 0;
            bool success = false;
            // User downloads retry up to 3 times. Auto-cache gets one attempt, so a flaky
            // connection never re-downloads a whole file from the start again and again.
            final int maxAttempts = isExplicitDownload ? 3 : 1;
            while (retryCount < maxAttempts && !success) {
              // Fresh retry clients must be closed or each failed attempt leaks a socket;
              // pool clients are shared and never closed.
              http.Client? freshClient;
              try {
                // Retries bypass the pool for a fresh connection.
                final client = retryCount == 0 ? pool.getClient() : (freshClient = http.Client());
                final request = http.Request('GET', Uri.parse(streamUrl));
                
                request.headers['User-Agent'] = userAgent ?? 'Mozilla/5.0';
                request.headers['Connection'] = 'keep-alive';
                // YouTube's CDN rejects open-ended ranges (bytes=0-), so bound the request to
                // the content length from the URL.
                final clen = RegExp(r'[?&]clen=(\d+)').firstMatch(streamUrl)?.group(1);
                if (clen != null) {
                  final parsedLen = int.tryParse(clen);
                  if (parsedLen != null && parsedLen > 0) {
                    request.headers['Range'] = 'bytes=0-${parsedLen - 1}';
                  }
                }

                final response = await client.send(request).timeout(const Duration(seconds: 45));

                if (response.statusCode != 200 && response.statusCode != 206) {
                  throw HttpException('Download HTTP ${response.statusCode}');
                }

                // Write to a sibling .part file and rename atomically on completion so
                // an interrupted download never leaves a corrupt audio file at filePath.
                // The temp name keeps the audio extension (Song.part.m4a, not
                // Song.m4a.part): Android lets an app create only audio-typed files in
                // Music/, so a .part name was refused (EPERM) and every download
                // there failed. It is opened up front, not through openWrite, because
                // an IOSink reports a failed open only on its done future, which
                // escaped as an unhandled error the retry never saw.
                final dot = filePath.lastIndexOf('.');
                final lastSep = filePath.lastIndexOf(RegExp(r'[/\\]'));
                final partFile = File(dot > lastSep
                    ? '${filePath.substring(0, dot)}.part${filePath.substring(dot)}'
                    : '$filePath.part');
                final raf = await partFile.open(mode: FileMode.write);

                _activeDownloads[song.id] = 0.0;
                _downloadProgressController.add(Map.from(_activeDownloads));
                
                final contentLength = response.contentLength ?? 0;
                int downloaded = 0;
                // The last fraction broadcast, which differs from the last one computed (see
                // below).
                double lastBroadcast = -1.0;
                
                var streamOk = false;
                try {
                  await for (var chunk
                      in response.stream.timeout(const Duration(seconds: 45))) {
                    await raf.writeFrom(chunk);
                    downloaded += chunk.length;
                    
                    if (contentLength > 0) {
                      final fraction = downloaded / contentLength;
                      // The map itself stays exact; the download sheet reads it directly.
                      _activeDownloads[song.id] = fraction;

                      // Broadcast at most once per 1% step. Each broadcast copies the downloads map
                      // and rebuilds every download bar on screen, and chunks are small, so per-chunk
                      // updates did hundreds of invisible rebuilds per track.
                      if (fraction - lastBroadcast >= 0.01 || fraction >= 1.0) {
                        lastBroadcast = fraction;
                        _downloadProgressController.add(Map.from(_activeDownloads));
                      }
                    }
                  }
                  streamOk = true;
                } finally {
                  _activeDownloads.remove(song.id);
                  _downloadProgressController.add(Map.from(_activeDownloads));
                  await raf.close(); // Closed even if the stream fails
                  if (!streamOk) {
                    try {
                      if (await partFile.exists()) await partFile.delete();
                    } catch (_) {}
                  }
                }

                fileSizeBytes = await partFile.length();
                success = downloadLooksComplete(
                    song.title, fileSizeBytes, contentLength, clen);
                if (!success) {
                  try {
                    if (await partFile.exists()) await partFile.delete();
                  } catch (_) {}
                  throw HttpException('Download incomplete: $fileSizeBytes bytes');
                }
                final destFile = File(filePath);
                if (await destFile.exists()) {
                  try {
                    await destFile.delete();
                  } catch (_) {}
                }
                await partFile.rename(filePath);
                audioDownloadSuccess = true;
              } catch (e) {
                retryCount++;
                print("WARN: Download Attempt $retryCount failed for ${song.title}: $e");
                // Out of space: another attempt only fills the disk again.
                if (isNoSpaceError(e)) {
                  storageFullAt = DateTime.now();
                  rethrow;
                }
                if (retryCount >= maxAttempts) rethrow;
                await Future.delayed(Duration(seconds: 2 * retryCount)); // Backoff delay
              } finally {
                freshClient?.close();
              }
            }
          }
        },

        // Task B: cover art.
        () async {
          // Each track caches its own cover, keyed by song id. Sharing covers by album
          // title gave every track with the same (or empty) album name the first track's
          // art. If this track's cover is already on disk, reuse it.
          final existingCover = File('${_cacheDir!.path}/cover_${safeFileStem(song.id)}.jpg');
          if (existingCover.existsSync() && existingCover.lengthSync() > 0) {
            localImagePath = existingCover.absolute.path;
            return;
          }
          if (isPublicHttpUrl(song.image)) {
            try {
              final client = pool.getClient();
              final bytes = await readHttpBytesBounded(
                client,
                Uri.parse(song.image),
                maxBytes: 10 * 1024 * 1024,
                timeout: const Duration(seconds: 8),
              );
              if (bytes != null && bytes.isNotEmpty) {
                final imgFile = File('${_cacheDir!.path}/cover_${safeFileStem(song.id)}.jpg');
                await imgFile.writeAsBytes(bytes);
                localImagePath = imgFile.absolute.path;
              }
            } catch (e) {
              // Keep localImagePath empty when cover caching fails instead of
              // writing a remote HTTP URL into a local-file path slot.
              localImagePath = '';
            }
          } else if (!song.image.startsWith('http')) {
            localImagePath = song.image;
          }
        },

        // Task C: lyrics.
        () async {
          // Not for spoken word (podcasts and audiobook chapters), which have no lyrics.
          // Their ids are URLs, which also can't be used in a file name.
          if (song.isSpokenWord) return;
          try {
            // Called for its effect: getLyrics saves its answer to disk itself, with its
            // verification stamp. The return value is unused on purpose (see below).
            await LyricsService().getLyrics(
              song.title,
              song.artist,
              album: song.albumTitle,
              songId: song.id,
              // Sent here too: this path may be the first to fetch lyrics for a track, and
              // the first answer is the one saved. Without the duration the version check
              // can't run.
              trackDurationMs: LyricsService.durationMsFromDisplay(song.duration),
            ).timeout(const Duration(seconds: 8));
            // No second save here. getLyrics already saved the answer along with
            // `auvyVerifiedAgainstMs`, the length it was checked against; saving
            // `lyrics.toJson()` again would drop that stamp and force a full re-scan on the
            // next play. One writer keeps the record intact
            // (test/lyrics_target_duration_test.dart guards this).
          } catch (e) {
            print("WARN: Lyrics skipped: $e");
          }
        },
      ];
      // A promote-only call (no url, not a download) often ends with nothing on disk,
      // so fetch cover and lyrics only after the audio succeeds; otherwise orphaned
      // cover files pile up. Real downloads keep all three in parallel.
      if (streamUrl.isEmpty && !isExplicitDownload) {
        await tasks[0]();
        if (fileSizeBytes > 0) {
          await Future.wait([tasks[1](), tasks[2]()]);
        }
      } else {
        await Future.wait(tasks.map((t) => t()));
      }

      // Stop here if the download produced nothing, before renaming, tagging and
      // indexing an empty file. This also clears the `_activeDownloads` entry for
      // promote-only calls that found nothing, so no progress entry is left stuck.
      // Playback is unaffected: nothing is indexed, so the track keeps streaming.
      if (fileSizeBytes <= 0 || (!audioDownloadSuccess && streamUrl.isNotEmpty)) {
        _forgetPath(filePath);
        try {
          final partial = File(filePath);
          if (filePath.isNotEmpty && await partial.exists()) await partial.delete();
        } catch (_) {}
        // An empty url means a promote-only call, where "nothing to promote" is a
        // normal answer (a track played from a local file or only partly streamed), so
        // it gets its own quieter message.
        if (streamUrl.isEmpty) {
          print('"${song.title}" not promoted — the player has no whole copy '
              'of it, and there is no url to fetch it from');
        } else {
          print('WARN: download incomplete or truncated for "${song.title}" ($fileSizeBytes B) — '
              'partial bytes discarded, nothing registered as cached');
        }
        _activeDownloads.remove(song.id);
        _downloadProgressController.add(Map.from(_activeDownloads));
        return false;
      }

      // Give the file the extension its bytes deserve before tagging, since the tag
      // writer picks its format from the name. Downloads only: the private cache is
      // addressed by the index and the player sniffs content anyway.
      if (fileSizeBytes > 0 && isExplicitDownload) {
        final retitled = await _retitleToRealContainer(filePath);
        if (retitled != filePath) {
          _forgetPath(filePath);
          print("Named by container: ${retitled.split(RegExp(r'[/\\]')).last}");
          filePath = retitled;
        }
      }

      // The replacement is on disk and non-empty, so the copy it replaces can go. If
      // the re-fetch produced nothing, the original stays and the download reports
      // failure.
      if (supersededPath != null &&
          fileSizeBytes > 0 &&
          supersededPath != filePath) {
        _forgetPath(supersededPath);
        try {
          final old = File(supersededPath);
          if (old.existsSync()) await old.delete();
        } catch (_) {}
      }

      if (fileSizeBytes > 0 && isExplicitDownload) {
        try {
          final parsedYear = int.tryParse(RegExp(r'(19|20)\d{2}').firstMatch(song.releaseDate)?.group(0) ?? '');
          Picture? picture;
          bool writeFolderCoverFallback = false;
          if (localImagePath.isNotEmpty && File(localImagePath).existsSync()) {
            final picBytes = await File(localImagePath).readAsBytes();
            final mime = sniffImageMime(picBytes);
            // MP4 covr atoms accept JPEG and PNG; embedding WebP/unknown fails
            // the whole metadata write, so keep tags and fall back to folder art.
            if (mime == 'image/jpeg' || mime == 'image/png') {
              picture = Picture(data: picBytes, mimeType: mime!);
            } else {
              writeFolderCoverFallback = true;
            }
          }
          await MetadataGod.writeMetadata(
            file: filePath,
            metadata: Metadata(
              title: song.title,
              artist: song.artist,
              albumArtist: song.artist.isNotEmpty ? song.artist : null,
              album: song.albumTitle.isNotEmpty && song.albumTitle != 'null' 
                  ? song.albumTitle 
                  : (collectionName ?? kDownloadsAlbumTag),
              trackNumber: trackNumber,
              year: parsedYear,
              picture: picture,
            ),
          );
          if (writeFolderCoverFallback) {
            await _writeFolderCover(filePath, localImagePath);
          }
          print("Tagged with cover art: ${song.title}");
        } catch (e) {
          // Log the extension and the error: a `.webm` here means the MP4 format request
          // didn't take; anything else means the tagger itself failed.
          final ext = filePath.contains('.')
              ? filePath.substring(filePath.lastIndexOf('.'))
              : '(none)';
          final hadArt =
              localImagePath.isNotEmpty && File(localImagePath).existsSync();
          print('WARN: ${song.title}: could not write tags to a $ext file '
              '(cover available: $hadArt) — $e. Falling back to a folder cover, '
              'so other players see art but the file itself stays bare.');
          await _writeFolderCover(filePath, localImagePath);
        }
      }

      // iOS: fix the duration stored in the file, once. YouTube's audio is
      // fragmented MP4, and AVFoundation adds the declared duration to the fragments'
      // own, so a 3:30 track plays as 7:00 with silence at the end. Streaming repairs
      // this in the native loader; files written here never pass through it. Done
      // after tagging, where every path that produces a file converges. No-op on
      // Android and for non-fragmented files. Awaited, because the index entry below
      // is what makes the file playable.
      if (fileSizeBytes > 0) {
        await NativeAudioEngine.repairAudioFile(filePath);
      }

      // Final check BEFORE indexing: never register a cache entry without verified
      // bytes on disk. Measuring first also avoids a double _saveCacheIndex() write
      // and ensures playback can never observe a 0-byte index entry.
      final verifiedBytes = await _actualSizeOf(filePath);
      if (verifiedBytes <= 0) {
        print('WARN: REFUSING to register ${song.title} as cached — $filePath is '
            'missing or empty after the write (index said $fileSizeBytes B). '
            'Nothing is indexed, so playback keeps streaming rather than being '
            'handed an empty file.');
        _activeDownloads.remove(song.id);
        _downloadProgressController.add(Map.from(_activeDownloads));
        return false;
      }
      if (verifiedBytes != fileSizeBytes) {
        print('cache size reconciled for ${song.title}: '
            '$fileSizeBytes B claimed → $verifiedBytes B on disk');
        fileSizeBytes = verifiedBytes;
      }

      // 3. Update the index once with the verified size.
      final existing = _cacheIndex[song.id];
      _cacheIndex[song.id] = CachedTrackInfo(
        songId: song.id,
        title: song.title,
        artist: song.artist, 
        albumTitle: song.albumTitle,
        albumId: song.albumId.isNotEmpty ? song.albumId : (existing?.albumId ?? ''),
        releaseDate: song.releaseDate.isNotEmpty ? song.releaseDate : (existing?.releaseDate ?? ''),
        episodeGuid: song.episodeGuid.isNotEmpty ? song.episodeGuid : (existing?.episodeGuid ?? ''),
        imageUrl: song.image,
        localImagePath: localImagePath,
        filePath: filePath,
        fileSizeBytes: fileSizeBytes,
        cachedAt: existing?.cachedAt ?? DateTime.now(),
        lastAccessedAt: DateTime.now(),
        isExplicitDownload: isExplicitDownload || (existing?.isExplicitDownload ?? false),
        duration: hasKnownLength(song.duration) ? song.duration : (existing?.duration ?? ''),
        isExplicit: song.isExplicit ?? existing?.isExplicit,
      );
      if (song.mediaKind == MediaKind.podcast) {
        PodcastIds.learn([song], downloaded: isExplicitDownload || (existing?.isExplicitDownload ?? false));
      }
      _markFileOk(filePath);
      if (localImagePath.isNotEmpty && !localImagePath.startsWith('http')) {
        _markOnDisk(localImagePath);
      }
      _invalidateUrlIndex();
      await _saveCacheIndex();
      // Downloads survive an uninstall but the index doesn't, so write the real video
      // id and network cover beside the file for a reinstall to re-key it (see
      // _writeDownloadSidecar).
      if (isExplicitDownload || (existing?.isExplicitDownload ?? false)) {
        await _writeDownloadSidecar(filePath, song);
        // After the sidecar, so the scan sees the final name.
        await _notifyMediaStore(filePath);
      }
      print("Cached: ${song.title} "
          "(${(fileSizeBytes / 1024 / 1024).toStringAsFixed(2)}MB"
          "${isExplicitDownload ? ', download' : ''})");
      // Enforce the cap again now that the real size is known, so a cache just under
      // its limit can't step over it and stay there. The new track is the most
      // recently used, so it can't be the one evicted.
      await enforceCacheLimit(currentPlayingId: song.id);
      onCacheUpdated?.call();
      if (_activeDownloads.containsKey(song.id)) {
        _activeDownloads.remove(song.id);
        _downloadProgressController.add(Map.from(_activeDownloads));
      }
      result = true;
      return true;
    } catch (e) { 
      print("WARN: Cache failed for ${song.title}: $e");
      if (_activeDownloads.containsKey(song.id)) {
        _activeDownloads.remove(song.id);
        _downloadProgressController.add(Map.from(_activeDownloads));
      }
      result = false;
      return false; 
    }
    } finally {
      if (identical(_inFlightCache[song.id], completer.future)) {
        _inFlightCache.remove(song.id);
      }
      if (!completer.isCompleted) completer.complete(result);
    }
  }

  /// Sniffs the real image MIME type from magic bytes instead of trusting the
  /// file extension (YouTube thumbnails can be WebP/PNG even when saved `.jpg`).
  static String? sniffImageMime(List<int> bytes) {
    if (bytes.length >= 4 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return 'image/png';
    }
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return 'image/jpeg';
    }
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return 'image/webp';
    }
    return null;
  }

  /// Removes every downloaded file belonging to one album or playlist.
  ///
  /// The folder name comes from [_sanitizeSegment], the same function the
  /// download side uses, so the right folder is found. When [isPlaylist] is
  /// supplied, deletion is strictly scoped to either `Playlists/<name>` or
  /// `Albums/<name>` so deleting a playlist never wipes a same-named album
  /// (or tracks inside unrelated playlists whose album title matches).
  ///
  /// Tracks in [keepSongIds] (still belonging to another downloaded collection)
  /// are relocated into `Singles/` instead of deleted so removing one album or
  /// playlist never destroys shared tracks.
  Future<void> deleteCollectionLocally(
    String collectionName, {
    bool? isPlaylist,
    Set<String> keepSongIds = const {},
  }) async {
    if (!_isInitialized) await initialize();

    final safeCollection = _sanitizeSegment(collectionName);
    final matchedIds = <String>[];
    final playlistMarker = '/Playlists/$safeCollection/';
    final albumMarker = '/Albums/$safeCollection/';

    _cacheIndex.forEach((id, info) {
      if (!info.isExplicitDownload) return;
      final normPath = info.filePath.replaceAll('\\', '/');
      final inPlaylist = normPath.contains(playlistMarker);
      final inAlbum = normPath.contains(albumMarker);
      if (isPlaylist == true) {
        if (inPlaylist) matchedIds.add(id);
      } else if (isPlaylist == false) {
        if (inAlbum ||
            (info.albumTitle == collectionName &&
                !normPath.contains('/Playlists/') &&
                !normPath.contains('/Singles/') &&
                !normPath.contains('/Podcasts/'))) {
          matchedIds.add(id);
        }
      } else {
        if (inAlbum ||
            inPlaylist ||
            (info.albumTitle == collectionName &&
                !normPath.contains('/Singles/') &&
                !normPath.contains('/Podcasts/'))) {
          matchedIds.add(id);
        }
      }
    });

    // 1. Relocate tracks still needed by another downloaded collection; delete
    // the rest with save:false so the index is written once.
    var anyRelocateFailed = false;
    var indexChanged = false;
    for (final id in matchedIds) {
      if (keepSongIds.contains(id)) {
        final info = _cacheIndex[id];
        if (info == null) continue;
        final relocated = await _relocateTrackToSingles(info);
        if (relocated) {
          indexChanged = true;
        } else {
          anyRelocateFailed = true;
        }
      } else {
        removeFromCache(id, save: false);
        indexChanged = true;
      }
    }
    if (indexChanged) {
      _invalidateUrlIndex();
      await _saveCacheIndex();
    }

    // 2. Remove the folder itself ONLY if no audio files remain inside (e.g.
    // another collection colliding on the same sanitised name, or a kept track
    // whose relocation failed).
    if (!anyRelocateFailed) {
      try {
        if (_downloadDir != null) {
          if (isPlaylist != true) {
            _deleteCollectionDirIfNoAudio('Albums/$safeCollection');
          }
          if (isPlaylist != false) {
            _deleteCollectionDirIfNoAudio('Playlists/$safeCollection');
          }
        }
      } catch (e) {
        print("WARN: Failed to delete collection folder: $e");
      }
    }

    print("Successfully wiped local files for: $collectionName");
    onCacheUpdated?.call();
  }

  /// Moves a shared downloaded track out of a collection folder being deleted
  /// and into `Singles/` so other collections can still play it offline.
  Future<bool> _relocateTrackToSingles(CachedTrackInfo info) async {
    if (_downloadDir == null) return false;
    try {
      final src = File(info.filePath);
      if (!src.existsSync()) return false;
      final singlesDir = Directory(p.join(_downloadDir!.path, 'Singles'));
      if (!await singlesDir.exists()) {
        await singlesDir.create(recursive: true);
      }
      final ext = p.extension(info.filePath).isNotEmpty
          ? p.extension(info.filePath)
          : '.m4a';
      final safeArtist = _sanitizeSegment(info.artist);
      final safeTitle = _sanitizeSegment(info.title);
      var targetPath = p.join(singlesDir.path, '$safeArtist - $safeTitle$ext');
      if (File(targetPath).existsSync() &&
          p.normalize(targetPath) != p.normalize(info.filePath)) {
        targetPath = p.join(
            singlesDir.path, '$safeArtist - $safeTitle (${safeFileStem(info.songId)})$ext');
      }
      final moved = await _movePreservingBytes(info.filePath, targetPath);
      if (!moved) return false;
      // Move or remove old sidecar and write fresh sidecar in Singles/.auvy
      for (final oldSidecar in sidecarCandidates(info.filePath)) {
        try {
          if (oldSidecar.existsSync()) oldSidecar.deleteSync();
        } catch (_) {}
      }
      _cacheIndex[info.songId] = info.copyWith(filePath: targetPath);
      await _writeDownloadSidecar(
        targetPath,
        Song(
          id: info.songId,
          title: info.title,
          artist: info.artist,
          image: info.imageUrl,
          albumTitle: info.albumTitle,
          albumId: info.albumId,
        ),
      );
      return true;
    } catch (e) {
      print('WARN: Failed to relocate shared track "${info.title}" to Singles: $e');
      return false;
    }
  }

  /// Deletes a collection directory only when no audio files remain inside it
  /// (ignoring `.auvy/` sidecars and `cover.jpg`), preventing sanitized-name
  /// collisions from wiping an unrelated collection's audio.
  void _deleteCollectionDirIfNoAudio(String relative) {
    final root = p.normalize(_downloadDir!.absolute.path);
    final target = p.normalize(p.join(root, relative));
    if (!p.isWithin(root, target)) {
      print("STOP: refused to delete outside the download folder: $target");
      return;
    }
    final dir = Directory(target);
    if (!dir.existsSync()) return;
    final hasRemainingAudio = dir
        .listSync(recursive: true, followLinks: false)
        .whereType<File>()
        // An unfinished download ("X.part.m4a") isn't audio to keep: counted,
        // it kept a deleted playlist's folder.
        .any((f) =>
            _audioExts.contains(p.extension(f.path).toLowerCase()) &&
            !p.basename(f.path).contains('.part.'));
    if (hasRemainingAudio) return;
    dir.deleteSync(recursive: true);
  }

  /// Renames a downloaded collection's on-disk folder and rewrites every index
  /// entry pointing inside it so tracks stay grouped under the new name.
  Future<void> renameCollectionLocally(
    String oldName,
    String newName, {
    required bool isPlaylist,
  }) async {
    if (!_isInitialized) await initialize();
    if (_downloadDir == null) return;
    final kind = isPlaylist ? 'Playlists' : 'Albums';
    final oldSafe = _sanitizeSegment(oldName);
    final newSafe = _sanitizeSegment(newName);
    if (oldSafe == newSafe) return;

    final marker = '/$kind/$oldSafe/';
    final matchingIds = <String>[];
    _cacheIndex.forEach((id, info) {
      if (!info.isExplicitDownload) return;
      final norm = info.filePath.replaceAll('\\', '/');
      if (norm.contains(marker)) matchingIds.add(id);
    });
    if (matchingIds.isEmpty) return;

    final newDir = Directory(p.join(_downloadDir!.path, kind, newSafe));
    if (!await newDir.exists()) {
      await newDir.create(recursive: true);
    }

    var changed = false;
    for (final id in matchingIds) {
      final info = _cacheIndex[id];
      if (info == null) continue;
      final fileName = localFileName(info.filePath);
      var targetPath = p.join(newDir.path, fileName);
      // Never over another file: two names can share a folder once sanitised
      // ("B?" and "B"), and a move over a file another index entry points at
      // would leave both entries on one file.
      if (File(targetPath).existsSync() &&
          p.normalize(targetPath).toLowerCase() !=
              p.normalize(info.filePath).toLowerCase()) {
        final ext = p.extension(fileName);
        final stem = fileName.substring(0, fileName.length - ext.length);
        targetPath =
            p.join(newDir.path, '$stem (${safeFileStem(info.songId)})$ext');
      }
      final moved = await _movePreservingBytes(info.filePath, targetPath);
      if (!moved) continue;
      for (final oldSidecar in sidecarCandidates(info.filePath)) {
        try {
          if (oldSidecar.existsSync()) oldSidecar.deleteSync();
        } catch (_) {}
      }
      _cacheIndex[id] = info.copyWith(filePath: targetPath);
      await _writeDownloadSidecar(
        targetPath,
        Song(
          id: info.songId,
          title: info.title,
          artist: info.artist,
          image: info.imageUrl,
          albumTitle: info.albumTitle,
          albumId: info.albumId,
        ),
      );
      changed = true;
    }

    if (changed) {
      _deleteCollectionDirIfNoAudio('$kind/$oldSafe');
      _invalidateUrlIndex();
      await _saveCacheIndex();
      onCacheUpdated?.call();
    }
  }

  /// When each file was last seen on disk, for [_onDisk].
  final Map<String, int> _seenOnDiskAt = {};
  static int get _onDiskTtlMs => Platform.isWindows ? 120000 : 30000;

  /// Whether [path] is on disk, for checks that run over cached tracks, album
  /// covers, and local artwork lookups on the UI thread.
  ///
  /// Memoised on every platform (longer on Windows where antivirus scans sit
  /// inside stat calls) so caching one track does not re-stat every untouched
  /// file on disk. Mutations inside Auvy call [_forgetPath] immediately; a file
  /// deleted outside the app drops out within [_onDiskTtlMs].
  bool _onDisk(String path) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final okAt = _fileOkAt[path];
    if (okAt != null && now - okAt < _fileOkTtlMs) return true;
    final seen = _seenOnDiskAt[path];
    if (seen != null && now - seen < _onDiskTtlMs) return true;
    final exists = File(path).existsSync();
    if (exists) {
      _markOnDisk(path, now: now);
    } else {
      _forgetPath(path);
    }
    return exists;
  }

  /// Lazy album-title → cover candidates index, rebuilt once per index change
  /// so [getAlbumCoverArt] stays O(1) instead of scanning every cached track on
  /// every Library album card build.
  Map<String, ({List<String> localPaths, String imageUrl})>? _albumCoverIndex;

  Map<String, ({List<String> localPaths, String imageUrl})> get _albumCovers {
    final cached = _albumCoverIndex;
    if (cached != null) return cached;
    final idx = <String, ({List<String> localPaths, String imageUrl})>{};
    for (final info in _cacheIndex.values) {
      final title = info.albumTitle;
      if (title.isEmpty || title == 'null') continue;
      final existing = idx[title];
      if (existing == null) {
        idx[title] = (
          localPaths: info.localImagePath.isNotEmpty ? [info.localImagePath] : <String>[],
          imageUrl: info.imageUrl,
        );
      } else {
        if (info.localImagePath.isNotEmpty &&
            !existing.localPaths.contains(info.localImagePath)) {
          existing.localPaths.add(info.localImagePath);
        }
        if (existing.imageUrl.isEmpty && info.imageUrl.isNotEmpty) {
          idx[title] = (localPaths: existing.localPaths, imageUrl: info.imageUrl);
        }
      }
    }
    _albumCoverIndex = idx;
    return idx;
  }

  /// Album cover art from any cached track of the album.
  String? getAlbumCoverArt(String albumTitle) {
    if (albumTitle.isEmpty || albumTitle == 'null') return null;
    final entry = _albumCovers[albumTitle];
    if (entry == null) return null;
    for (final local in entry.localPaths) {
      if (_onDisk(local)) return local;
    }
    if (entry.imageUrl.isNotEmpty) return entry.imageUrl;
    return null;
  }
 
  List<Song> getCachedTracksSorted() {
    final list = _cacheIndex.values
      .where((info) =>
        _onDisk(info.filePath) &&
        !info.isExplicitDownload && // Exclude downloads
        !_pendingDeleteIds.contains(info.songId)) // Hidden by a pending Undo
      .toList();

    list.sort((a, b) => b.cachedAt.compareTo(a.cachedAt)); 
    return list.map((info) => Song(
      id: info.songId,
      title: info.title,
      artist: info.artist,
              // Keep the network cover URL, not the local path (see getDownloadedTracks).
              image: info.imageUrl.isNotEmpty ? info.imageUrl : info.localImagePath,
      albumTitle: info.albumTitle,
      albumId: info.albumId,
    )).toList();
  }

  /// A filesystem-safe stand-in for a song id. Normal video ids pass through
  /// unchanged, so existing lyrics files keep their names; anything else (e.g. a
  /// URL id) is hashed, which also keeps long ids under the file name limit.
  static String _lyricsFileId(String songId) {
    // An ordinary video id is 11 safe characters and passes through unchanged.
    if (RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(songId)) return songId;
    // FNV-1a, 32-bit. Stable across runs, unlike Object.hash, which Dart seeds per
    // process and would rename every file on every launch.
    var h = 0x811c9dc5;
    for (final c in songId.codeUnits) {
      h ^= c;
      h = (h * 0x01000193) & 0xFFFFFFFF;
    }
    return 'u${h.toRadixString(16)}';
  }

  Future<void> saveLyrics(String songId, Map<String, dynamic> lyricsJson) async {
    if (!_isInitialized) await initialize();
    try {
      // Podcast and radio ids are URLs, which can't be file names, so the id goes
      // through `_lyricsFileId`. It is stable, so older files are still found by
      // readLyrics.
      final file = File('${_cacheDir!.path}/lyrics_${_lyricsFileId(songId)}.json');
      final encoded = jsonEncode(lyricsJson);
      // Skip the write if the file already has these exact contents. A track's
      // lyrics are often saved two or three times per play (auto-cache timer and
      // track-end promotion); reading a few KB is cheaper than rewriting them.
      try {
        if (await file.exists() && await file.readAsString() == encoded) return;
      } catch (_) {}
      await file.writeAsString(encoded);
      print("Lyrics saved to disk for $songId");
    } catch (e) {
      print("WARN: Failed to save lyrics: $e");
    }
  }

  /// The album tag written into a downloaded file that belongs to no album.
  ///
  /// A label for other players, not a collection: an empty album tag shows as
  /// "Unknown album" in most apps. Auvy's own importer must not read it back as an
  /// album (see [scanAndImportDownloads]); the constant is shared so writer and
  /// reader agree.
  static const String kDownloadsAlbumTag = 'Auvy Downloads';

  Future<Map<String, dynamic>?> getLyrics(String songId) async {
    if (!_isInitialized) await initialize();
    try {
      final file = File('${_cacheDir!.path}/lyrics_${_lyricsFileId(songId)}.json');
      if (await file.exists()) {
        final content = await file.readAsString();
        return jsonDecode(content);
      }
    } catch (e) {
      print("WARN: Failed to read lyrics from disk: $e");
    }
    return null;
  }

  Future<void> clearLyricsCache(String songId) async {
    if (!_isInitialized) await initialize();
    try {
      final file = File('${_cacheDir!.path}/lyrics_${_lyricsFileId(songId)}.json');
      if (await file.exists()) {
        await file.delete();
        print("Lyrics cache cleared for $songId");
      }
    } catch (e) {
      print("WARN: Failed to clear lyrics cache: $e");
    }
  }

  /// Updates a track's last-used time for LRU eviction.
  ///
  /// The in-memory map is updated immediately, which is what eviction reads.
  /// Saving it is deferred, batched and silent, because encoding the whole index
  /// on every play from cache was expensive and nothing on screen changes. If the
  /// process dies in the window, the track just keeps a slightly older timestamp.
  void _updateAccessTime(String songId) {
    if (_cacheIndex.containsKey(songId)) {
      _cacheIndex[songId] = _cacheIndex[songId]!.copyWith(
        lastAccessedAt: DateTime.now()
      );
      // No _invalidateUrlIndex() here: that index maps imageUrl → localImagePath,
      // which this copyWith can't change, so dropping it would only force a pointless
      // rebuild.
      _scheduleSilentIndexSave();
    }
  }

  void removeFromCache(String songId, {bool save = true}) {
    _pendingDeleteIds.remove(songId); // committed (or moot) either way
    if (!_cacheIndex.containsKey(songId)) return;
    try {
      final info = _cacheIndex[songId]!;
      _forgetPath(info.filePath);
      final audioFile = File(info.filePath);
      if (audioFile.existsSync()) {
        audioFile.deleteSync();
        storageFullAt = null;
      }

      // Also remove the lyrics file.
      final cacheDir = _cacheDir;
      if (cacheDir != null) {
        final lyricsFile = File('${cacheDir.path}/lyrics_${_lyricsFileId(songId)}.json');
        if (lyricsFile.existsSync()) lyricsFile.deleteSync();
      }

      // ...and the cover thumbnail, or evictions leave orphaned cover files behind.
      // localImagePath covers both naming schemes (cover_<id>.jpg from cacheTrack,
      // cover_local_<hash>.jpg from the disk scan); the guards skip it when it holds
      // a network URL because the cover download failed.
      final coverPath = info.localImagePath;
      // Unless another track still shows it: a folder's cover is one file for
      // all its tracks.
      final shared = coverPath.isNotEmpty &&
          _cacheIndex.values.any(
              (o) => o.songId != songId && o.localImagePath == coverPath);
      if (coverPath.isNotEmpty &&
          !shared &&
          !coverPath.startsWith('http') &&
          _isInsideCacheDir(coverPath)) {
        _forgetPath(coverPath);
        final coverFile = File(coverPath);
        if (coverFile.existsSync()) coverFile.deleteSync();
      }

      // Delete the download's sidecar with it, or a later scan would re-import a
      // deleted track. Both locations: the hidden `.auvy/` one and the legacy copy
      // beside the audio.
      for (final sidecar in sidecarCandidates(info.filePath)) {
        try {
          if (sidecar.existsSync()) sidecar.deleteSync();
        } catch (_) {}
      }

      _cacheIndex.remove(songId);
      _invalidateUrlIndex();
      if (save) {
        _saveCacheIndex();
        onCacheUpdated?.call();
      }
    } on PathNotFoundException catch (e) {
      // A file that's already gone is the outcome this method wants, not an error;
      // logged quietly so real failures stand out.
      print('cache entry was already gone: $e');
    } catch (e) {
      print("WARN: Failed to remove cache: $e");
    }
  }

  /// Deletes `cover_*.jpg` / `lyrics_*.json` files in the cache directory that no
  /// index entry references (left by older builds or a crash between writing a
  /// file and saving the index). Best-effort and silent.
  Future<void> _sweepOrphanedSidecars() async {
    try {
      if (_cacheDir == null || !await _cacheDir!.exists()) return;
      // Everything the index still points at, by file name.
      final live = <String>{};
      for (final info in _cacheIndex.values) {
        live.add('lyrics_${_lyricsFileId(info.songId)}.json');
        if (info.localImagePath.isNotEmpty &&
            !info.localImagePath.startsWith('http')) {
          live.add(localFileName(info.localImagePath));
        }
      }

      var freed = 0, count = 0;
      final now = DateTime.now();
      await for (final entity in _cacheDir!.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = localFileName(entity.path);
        final isPart = name.contains('.part.') || name.endsWith('.part');
        if (isPart) {
          // Sweep abandoned partial audio downloads left by a crash/kill.
          if (_activeDownloads.isNotEmpty) {
            try {
              final stat = await entity.stat();
              if (now.difference(stat.modified) < const Duration(minutes: 10)) {
                continue;
              }
            } catch (_) {
              continue;
            }
          }
          try {
            freed += await entity.length();
            await entity.delete();
            count++;
          } catch (_) {}
          continue;
        }
        final isSidecar = (name.startsWith('cover_') && name.endsWith('.jpg')) ||
            (name.startsWith('lyrics_') && name.endsWith('.json'));
        if (!isSidecar || live.contains(name)) continue;
        try {
          freed += await entity.length();
          await entity.delete();
          count++;
        } catch (_) {}
      }
      // Also sweep stale `.part.` files left inside Downloads subfolders.
      if (_downloadDir != null && await _downloadDir!.exists()) {
        try {
          await for (final entity
              in _downloadDir!.list(recursive: true, followLinks: false)) {
            if (entity is! File) continue;
            final name = localFileName(entity.path);
            if (!name.contains('.part.') && !name.endsWith('.part')) continue;
            if (_activeDownloads.isNotEmpty) {
              try {
                final stat = await entity.stat();
                if (now.difference(stat.modified) < const Duration(minutes: 10)) {
                  continue;
                }
              } catch (_) {
                continue;
              }
            }
            try {
              freed += await entity.length();
              await entity.delete();
              count++;
            } catch (_) {}
          }
        } catch (_) {}
      }
      if (count > 0) {
        print('Swept $count orphaned cover/lyrics files '
            '(${(freed / 1024).toStringAsFixed(0)} KB reclaimed)');
      }
    } catch (_) {}
  }

  /// Bytes and track count that the cache limit governs: auto-cached entries only.
  ///
  /// Downloads are exempt from eviction, so they must not count against the
  /// budget either. Counting them made the limit permanently exceeded once
  /// downloads grew large, so every play evicted the entire auto-cache and every
  /// track re-downloaded.
  int _autoCacheBytes() => _cacheIndex.values
      .where((i) => !i.isExplicitDownload)
      .fold(0, (sum, i) => sum + i.fileSizeBytes);

  int _autoCacheCount() =>
      _cacheIndex.values.where((i) => !i.isExplicitDownload).length;

  Future<void> _ensureCacheSpace({String? currentPlayingId, Set<String>? protectedIds}) async {
    // 1. Enforce the max track count.
    if (_autoCacheCount() >= maxCachedTracks) {
      await _evictLRU(
        targetTrackCount: maxCachedTracks - 1,
        currentPlayingId: currentPlayingId,
        protectedIds: protectedIds,
      );
    }

    // 2. Enforce the max size.
    final maxBytes = maxCacheSizeMB * 1024 * 1024;

    if (_autoCacheBytes() > maxBytes) {
      final targetBytes = (maxBytes * 0.85).toInt();
      await _evictLRU(
        targetBytes: targetBytes,
        currentPlayingId: currentPlayingId,
        protectedIds: protectedIds,
      );
    }
  }

  /// Brings the auto-cache back within both limits by evicting least recently used
  /// tracks. Returns the bytes freed.
  ///
  /// Runs after each cache write, against the real size on disk ([_ensureCacheSpace]
  /// runs before a download, when the new track's size is unknown), and from the
  /// 5-minute cleanup, so this is the single enforcement path.
  ///
  /// Evicts down to a low-water mark (95%) rather than exactly to the limit, so
  /// the next track doesn't immediately trigger another pass. 95% keeps the cache
  /// well used while leaving room for a few tracks between passes.
  static const double _evictLowWaterFraction = 0.95;

  Future<int> enforceCacheLimit({String? currentPlayingId, Set<String>? protectedIds}) async {
    if (!_isInitialized) return 0;
    final maxBytes = maxCacheSizeMB * 1024 * 1024;
    final before = _autoCacheBytes();
    if (before <= maxBytes && _autoCacheCount() <= maxCachedTracks) return 0;

    // The trigger stays the real limit; this only sets how far a pass goes.
    await _evictLRU(
      targetBytes: (maxBytes * _evictLowWaterFraction).round(),
      targetTrackCount:
          (maxCachedTracks * _evictLowWaterFraction).floor().clamp(1, maxCachedTracks),
      currentPlayingId: currentPlayingId,
      protectedIds: protectedIds,
    );
    final freed = before - _autoCacheBytes();
    if (freed > 0) {
      print('Cache trimmed: '
          '${(freed / 1024 / 1024).toStringAsFixed(1)} MB freed, now '
          '${(_autoCacheBytes() / 1024 / 1024).toStringAsFixed(1)}/'
          '$maxCacheSizeMB MB '
          '(evicts to ${(_evictLowWaterFraction * 100).round()}% so the next '
          'track does not trigger another pass)');
      await _saveCacheIndex();
    }
    return freed;
  }

  /// Re-measures every cached and downloaded file on disk and corrects the index.
  /// Returns how many entries were wrong.
  ///
  /// The index records sizes at write time and can't notice files removed outside
  /// the app, which would make "Storage used" count phantom space. Downloads are
  /// measured too, so the number on screen matches the disk.
  ///
  /// Sizes only: entries are never dropped here. A missing file becomes 0 bytes;
  /// deciding an entry is dead is left to code that can tell a transient read
  /// failure from a real deletion.
  Future<int> reconcileCacheSizes() async {
    if (!_isInitialized || _cacheDir == null) return 0;
    var corrected = 0;
    // Iterate a snapshot of the keys: the await inside the loop lets a finishing
    // download insert into the index, and inserting during iteration throws.
    for (final key in _cacheIndex.keys.toList()) {
      final info = _cacheIndex[key];
      // Evicted while an earlier entry was being measured.
      if (info == null) continue;
      try {
        final f = File(info.filePath);
        final real = f.existsSync() ? await f.length() : 0;
        if (real > 0) {
          _markFileOk(info.filePath);
        } else {
          _forgetPath(info.filePath);
        }
        // Re-read after the await: the entry may have been replaced meanwhile (e.g. a
        // promotion writing its real size), and writing the old value back would undo
        // that.
        final current = _cacheIndex[key];
        if (current == null) continue;
        if (real != current.fileSizeBytes) {
          _cacheIndex[key] = current.copyWith(fileSizeBytes: real);
          corrected++;
        }
      } catch (_) {
        // Unreadable is not the same as absent; leave the entry alone.
      }
    }
    if (corrected > 0) {
      _invalidateUrlIndex();
      await _saveCacheIndex();
      print('Re-measured $corrected cache entr'
          '${corrected == 1 ? 'y' : 'ies'} against disk');
    }
    return corrected;
  }

  /// The real container of a cached track, uppercased (`WEBM`, `M4A`, `OPUS`), or
  /// null when there is no readable file. Read from the bytes, since cache files
  /// are all named `.m4a`.
  Future<String?> containerOf(String songId) async {
    final info = _cacheIndex[songId];
    if (info == null) return null;
    final f = File(info.filePath);
    if (!f.existsSync()) return null;
    return (await _sniffAudioExtension(f))?.toUpperCase();
  }

  /// Megabytes the auto-cache uses, rounded up: the minimum for the limit slider,
  /// since a lower limit could only be met by deleting tracks. "Clear cache"
  /// frees space deliberately.
  int autoCacheFloorMB() => (_autoCacheBytes() / (1024 * 1024)).ceil();

  Future<void> _evictLRU({
    int? targetTrackCount,
    int? targetBytes,
    String? currentPlayingId,
    Set<String>? protectedIds,
  }) async {
    final allProtected = {
      if (currentPlayingId != null && currentPlayingId.isNotEmpty) currentPlayingId,
      ...?protectedIds,
      ...protectedPlaybackIds,
    };

    // Eviction candidates: not explicit downloads, not pinned top tracks, and not
    // playing, upcoming or preloaded tracks.
    final candidates = _cacheIndex.values
        .where((info) => 
            !info.isExplicitDownload && 
            !pinnedSongIds.contains(info.songId) &&
            !allProtected.contains(info.songId))
        .toList()
      ..sort((a, b) => a.lastAccessedAt.compareTo(b.lastAccessedAt)); // Oldest accessed first

    // Log once when the target can't be reached. Pinned top tracks count toward
    // the budget but can't be evicted, so a large Top 50 can leave almost nothing
    // reclaimable.
    if (targetBytes != null) {
      final evictable = candidates.fold<int>(0, (n, i) => n + i.fileSizeBytes);
      final excess = _autoCacheBytes() - targetBytes;
      if (excess > 0 && evictable < excess) {
        final pinnedBytes = _cacheIndex.values
            .where((i) => !i.isExplicitDownload && pinnedSongIds.contains(i.songId))
            .fold<int>(0, (n, i) => n + i.fileSizeBytes);
        final mb = (int b) => (b / 1024 / 1024).toStringAsFixed(1);
        print('WARN: cache cannot reach its target — needs ${mb(excess)} MB '
            'freed but only ${mb(evictable)} MB is evictable. '
            '${mb(pinnedBytes)} MB is pinned (Top 50, ${pinnedSongIds.length} '
            'id(s)) and exempt, so the play-cache is being squeezed.');
      }
    }

    var evictedAny = false;
    for (final info in candidates) {
      // Measured against the same auto-cache-only totals the targets came from;
      // including downloads would make the target unreachable. See [_autoCacheBytes].
      final currentSize = _autoCacheBytes();
      final currentCount = _autoCacheCount();

      bool sizeOk = targetBytes == null || currentSize <= targetBytes;
      bool countOk = targetTrackCount == null || currentCount <= targetTrackCount;

      if (sizeOk && countOk) break;

      removeFromCache(info.songId, save: false);
      evictedAny = true;
      print("Auto-evicted LRU cached track: ${info.title}");
    }
    if (evictedAny) {
      await _saveCacheIndex();
      onCacheUpdated?.call();
    }
  }

  Future<void> _cleanupExpiredCache() async {
    cleanup();
  }

  Map<String, dynamic> getCacheStats() {
    final autoCachedItems = _cacheIndex.values.where((info) => !info.isExplicitDownload).toList();
    final autoCacheSize = autoCachedItems.fold(0, (sum, info) => sum + info.fileSizeBytes);
    return {
      'cachedTracks': autoCachedItems.length, // Now shows 17 instead of 35
      'totalSizeMB': (autoCacheSize / 1024 / 1024).toStringAsFixed(2),
      'maxSizeMB': maxCacheSizeMB,
    };
  }

  /// Storage split by kind, for Settings → Storage & data. [getCacheStats] reports
  /// only the auto-cache (what the limit governs); this returns every category
  /// plus the true total, so it matches the system's app-info screen. Downloads
  /// are listed but never limited or auto-evicted.
  Map<String, dynamic> getStorageBreakdown() {
    int autoBytes = 0, autoCount = 0;
    int downloadBytes = 0, downloadCount = 0;
    int imageBytes = 0;
    // Saved lyrics: small, but counted so the total accounts for every byte.
    int lyricsBytes = 0;
    DateTime? oldest;

    for (final info in _cacheIndex.values) {
      if (info.isExplicitDownload) {
        downloadBytes += info.fileSizeBytes;
        downloadCount++;
      } else {
        autoBytes += info.fileSizeBytes;
        autoCount++;
        if (oldest == null || info.lastAccessedAt.isBefore(oldest)) {
          oldest = info.lastAccessedAt;
        }
      }
      // Cover art is counted separately because it is cheap to drop and quick to
      // re-fetch.
      if (info.localImagePath.isNotEmpty) {
        try {
          final f = File(info.localImagePath);
          if (f.existsSync()) imageBytes += f.lengthSync();
        } catch (_) {
          // A missing or unreadable thumbnail shouldn't break the breakdown.
        }
      }
    }

    // Listed from disk rather than from the index, so lyrics left behind by a
    // missed eviction are counted too.
    try {
      if (_cacheDir != null && _cacheDir!.existsSync()) {
        for (final e in _cacheDir!.listSync(followLinks: false)) {
          if (e is! File) continue;
          final name = localFileName(e.path);
          if (name.startsWith('lyrics_') && name.endsWith('.json')) {
            try {
              lyricsBytes += e.lengthSync();
            } catch (_) {}
          }
        }
      }
    } catch (_) {
      // An unreadable cache directory leaves lyrics at 0 rather than failing the
      // whole breakdown.
    }

    return {
      'autoBytes': autoBytes,
      'autoCount': autoCount,
      'downloadBytes': downloadBytes,
      'downloadCount': downloadCount,
      'imageBytes': imageBytes,
      'lyricsBytes': lyricsBytes,
      'totalBytes': autoBytes + downloadBytes + imageBytes + lyricsBytes,
      'maxSizeMB': maxCacheSizeMB,
      'oldestAccess': oldest?.millisecondsSinceEpoch,
    };
  }

  Future<void> clearAllCache() async {
    try {
      final List<String> idsToRemove = [];

      _cacheIndex.forEach((id, info) {
        if (!info.isExplicitDownload) {
          idsToRemove.add(id);
        }
      });

      for (var id in idsToRemove) {
        removeFromCache(id, save: false);
      }

      print("Cache cleared. Downloads preserved.");
      cacheEpoch.value++;
      await _saveCacheIndex();
      onCacheUpdated?.call();
    } catch (e) {
      print("ERROR: Failed to clear cache: $e");
    }
  }

  /// Full wipe used by "Delete account" and by an account change that asks for
  /// it (wipeAudio): removes the
  /// auto-cache, the downloads and their files, and the whole index. Returns true
  /// only when storage really is clean.
  ///
  /// The result matters: downloads are wiped on an account change so one person's
  /// files can't enter another's library. A wipe that failed but reported success
  /// let the startup scan re-import the old files into the new account.
  Future<bool> wipeEverything() async {
    if (!_isInitialized) await initialize();
    var clean = true;
    try {
      // Remove every indexed track (deletes each file and its lyrics).
      for (final id in _cacheIndex.keys.toList()) {
        removeFromCache(id, save: false);
      }
      _cacheIndex.clear();
      _clearDiskMemos();
      _invalidateUrlIndex();
      storageFullAt = null;
      await _saveCacheIndex();
      await flushIndex();

      // Delete the public download tree (Albums, Singles, etc.) so nothing is left
      // behind.
      if (_downloadDir != null && _downloadDir!.path != _cacheDir?.path) {
        try {
          if (_downloadDir!.existsSync()) _downloadDir!.deleteSync(recursive: true);
          await _downloadDir!.create(recursive: true);
        } on PathNotFoundException {
          // A folder that is already gone is the goal, not a failure. Treating "nothing
          // to delete" (errno 2) as failure withheld the owner stamp and made every
          // launch wipe again.
          try {
            await _downloadDir!.create(recursive: true);
          } catch (_) {}
          print('download folder was already absent — nothing to wipe');
        } catch (e) {
          clean = false;
          print("WARN: Could not wipe download folder: $e");
        }
        // Verify against the disk, not the delete result or the directory listing:
        // MediaStore can list files that no longer exist, so each entry is checked
        // with existsSync before it counts as a survivor.
        try {
          if (_downloadDir!.existsSync()) {
            final left = _downloadDir!
                .listSync(recursive: true)
                .whereType<File>()
                .where((f) => f.existsSync())
                .length;
            if (left > 0) {
              clean = false;
              logEvent('WARN: $left download file(s) survived the wipe at '
                  '${_downloadDir!.path} — they must NOT be imported into the '
                  'next account');
            }
          }
        } catch (e) {
          clean = false;
          print('WARN: could not verify the download folder is empty: $e');
        }
      }
      print(clean
          ? 'All audio (cache + downloads) wiped.'
          : 'WARN: audio wipe INCOMPLETE — files remain on disk');
      onCacheUpdated?.call();
      return clean;
    } catch (e) {
      print("ERROR: wipeEverything failed: $e");
      return false;
    }
  }

  /// Takes a "Refresh details" result into this track's cache entry: its
  /// title, artist, album and cover. Returns the cover file it replaced, for
  /// the caller to forget in the image caches ('' if none).
  ///
  /// The entry's saved cover file wins wherever art is shown (getDisplayImage),
  /// so left as it was when the track was cached, a refresh would show on the
  /// player and be gone again by the next play; a re-cache would not help
  /// either, since it reuses a cover file already on disk. The new cover goes in under a NEW file name (an image
  /// cache keyed by the old path could show the old pixels otherwise), and the
  /// old file is deleted; if the new one can't be fetched, the entry keeps no
  /// local file and the new URL shows.
  /// [silent] skips the cache-updated callback, for a batch that refreshes
  /// the library once at its end instead of after every track.
  Future<String> applyRefreshedMetadata(Song fresh, {bool silent = false}) async {
    if (!_isInitialized) await initialize();
    final info = _cacheIndex[fresh.id];
    if (info == null || _cacheDir == null) return '';
    var localImage = info.localImagePath;
    var replaced = '';
    // The track's own saved cover (a file copied in by hand has only a local
    // path) is not a new one: taking it as new deleted that very file.
    final newCover = fresh.image.isNotEmpty &&
        fresh.image != info.imageUrl &&
        fresh.image != info.localImagePath;
    if (newCover) {
      String saved = '';
      if (isPublicHttpUrl(fresh.image)) {
        try {
          final bytes = await readHttpBytesBounded(
            HttpPool().getClient(),
            Uri.parse(fresh.image),
            maxBytes: 10 * 1024 * 1024,
            timeout: const Duration(seconds: 8),
          );
          if (bytes != null && bytes.isNotEmpty) {
            final file = File('${_cacheDir!.path}/cover_${safeFileStem(fresh.id)}_r'
                '${DateTime.now().millisecondsSinceEpoch}.jpg');
            await file.writeAsBytes(bytes, flush: true);
            saved = file.absolute.path;
          }
        } catch (_) {}
      }
      final old = info.localImagePath;
      if (old.isNotEmpty && !old.startsWith('http') && _isInsideCacheDir(old)) {
        _forgetPath(old);
        try {
          final f = File(old);
          if (f.existsSync()) f.deleteSync();
        } catch (_) {}
        replaced = old;
      }
      if (saved.isNotEmpty) _markOnDisk(saved);
      localImage = saved;
    }
    _cacheIndex[fresh.id] = CachedTrackInfo(
      songId: info.songId,
      title: fresh.title.isNotEmpty ? fresh.title : info.title,
      artist: fresh.artist.isNotEmpty ? fresh.artist : info.artist,
      albumTitle: fresh.albumTitle.isNotEmpty ? fresh.albumTitle : info.albumTitle,
      albumId: fresh.albumId.isNotEmpty ? fresh.albumId : info.albumId,
      imageUrl: newCover ? fresh.image : info.imageUrl,
      localImagePath: localImage,
      filePath: info.filePath,
      fileSizeBytes: info.fileSizeBytes,
      cachedAt: info.cachedAt,
      lastAccessedAt: info.lastAccessedAt,
      isExplicitDownload: info.isExplicitDownload,
      duration: hasKnownLength(fresh.duration) ? fresh.duration : info.duration,
      isExplicit: fresh.isExplicit ?? info.isExplicit,
    );
    _invalidateUrlIndex();
    await _saveCacheIndex(silent: silent);
    print('cache: took refreshed details for "${fresh.title}"'
        '${newCover ? (localImage.isNotEmpty ? " and its new cover" : " (new cover by URL)") : ""}');
    return replaced;
  }

  /// Local cover path if cached, otherwise [fallbackUrl].
 String getDisplayImage(String songId, String fallbackUrl) {
    final info = _cacheIndex[songId];
    if (info != null && info.localImagePath.isNotEmpty) {
      if (_onDisk(info.localImagePath)) {
        return info.localImagePath;
      }
    }
    return fallbackUrl;
  }

  /// Writes `cover.jpg` beside a download whose container can't hold a picture.
  /// Most players (desktop, Android, Plex/Jellyfin) fall back to `cover.jpg` in the
  /// same folder, so the track still shows artwork. One file per folder.
  ///
  /// Album and playlist folders only: `Singles/` holds unrelated tracks, and one
  /// folder cover would show the first single's art for all of them. Skipped when
  /// a cover already exists.
  Future<void> _writeFolderCover(String audioPath, String localImagePath) async {
    if (localImagePath.isEmpty || !isLocalAbsolutePath(localImagePath)) return;
    try {
      final dir = File(audioPath).parent;
      final parent = localFileName(dir.parent.path);
      if (parent != 'Albums' && parent != 'Playlists') return;
      final src = File(localImagePath);
      if (!src.existsSync()) return;
      final dest = File('${dir.path}/cover.jpg');
      if (dest.existsSync()) return;
      await src.copy(dest.path);
    } catch (_) {
      // Cosmetic; a download must never fail because its artwork didn't copy.
    }
  }

  /// Tells Android a new file exists so it is added to the media store. Writing
  /// to /Music doesn't register anything by itself, so without this a download
  /// could stay invisible to other apps for hours. Fire-and-forget; Auvy plays the
  /// file from its own index either way.
  Future<void> _notifyMediaStore(String path) async {
    if (path.isEmpty || !_isInDownloadsDir(path)) return;
    try {
      await const MethodChannel('com.auvy.app/folder')
          .invokeMethod('scanMedia', {'path': path});
    } catch (_) {}
  }

  /// Writes a small `.auvyid` sidecar with a download's real video id, network
  /// cover and album/title/artist. [scanAndImportDownloads] reads it after a
  /// reinstall so the file gets its real id and cover back instead of a
  /// synthetic `local_` id. Skips synthetic and URL ids.
  Future<void> _writeDownloadSidecar(String audioPath, Song song) async {
    if (song.id.isEmpty ||
        song.id.startsWith('local_') ||
        song.id.startsWith('http')) return;
    try {
      final target = sidecarFileFor(audioPath);
      await target.parent.create(recursive: true);
      // Tells Android's media scanner to skip this directory, so sidecars never show
      // up in Gallery, music apps or recent files. (iOS has no such scanner.)
      final noMedia = File('${target.parent.path}/.nomedia');
      if (Platform.isAndroid && !noMedia.existsSync()) {
        try {
          await noMedia.create();
        } catch (_) {}
      }
      await target.writeAsString(jsonEncode({
        'id': song.id,
        'title': song.title,
        'artist': song.artist,
        'album': song.albumTitle,
        'imageUrl': song.image.startsWith('http') ? song.image : '',
      }));
      // Remove the legacy copy that used to sit beside the audio.
      try {
        final legacy = File('$audioPath.auvyid');
        if (legacy.existsSync()) await legacy.delete();
      } catch (_) {}
    } catch (_) {}
  }

  /// Where a download's metadata sidecar lives: a hidden `.auvy` subfolder of the
  /// downloads folder, so the folder the user browses contains only audio. The
  /// leading dot hides it from file managers, and a `.nomedia` marker keeps the
  /// media scanner out.
  static File sidecarFileFor(String audioPath) {
    final f = File(audioPath);
    final name = f.uri.pathSegments.isEmpty ? '' : f.uri.pathSegments.last;
    return File('${f.parent.path}/.auvy/$name.auvyid');
  }

  /// Both possible sidecar locations, new first. Older installs have sidecars
  /// beside the audio, and a reinstall scan must still find them.
  static List<File> sidecarCandidates(String audioPath) => [
        sidecarFileFor(audioPath),
        File('$audioPath.auvyid'),
      ];

  /// Reverse lookup: remote image URL → local cover path.
  ///
  /// [getLocalPathFromUrl] is called from `AuvyImage.build()` for every artwork on
  /// every rebuild, and scanning the whole index per call was expensive. Built
  /// lazily after the index changes, so the cost is paid once per change.
  /// Staleness is harmless: a miss means "use the network image", and callers
  /// verify the file before trusting a hit.
  Map<String, String>? _urlToLocalPath;

  /// Drops the reverse index. Called wherever [_cacheIndex] changes, including
  /// access-time updates, so a future field can't silently fall out of sync.
  void _invalidateUrlIndex() {
    _urlToLocalPath = null;
    _imageKeyToLocalPath = null;
    _albumCoverIndex = null;
  }

  Map<String, String> get _urlIndex {
    final cached = _urlToLocalPath;
    if (cached != null) return cached;
    final idx = <String, String>{};
    for (final i in _cacheIndex.values) {
      if (i.imageUrl.isNotEmpty && i.localImagePath.isNotEmpty) {
        idx[i.imageUrl] = i.localImagePath;
      }
    }
    _urlToLocalPath = idx;
    return idx;
  }

  /// [_urlIndex] keyed by [imageKey], so a cover saved from one size of a URL is
  /// found from another size of the same picture.
  Map<String, String>? _imageKeyToLocalPath;
  Map<String, String> get _imageKeyIndex {
    final cached = _imageKeyToLocalPath;
    if (cached != null) return cached;
    final idx = <String, String>{};
    _urlIndex.forEach((url, local) => idx.putIfAbsent(imageKey(url), () => local));
    _imageKeyToLocalPath = idx;
    return idx;
  }

  /// The picture a cover URL shows, without the size it was asked for.
  ///
  /// The same cover travels at several sizes: Google's CDN takes the size after
  /// '=' (`=w544-h544-l90-rj`, `=s1200`), and a YouTube thumbnail comes in
  /// variants (`hqdefault`, `maxresdefault`). The saved copy of a downloaded
  /// track's cover is filed under whichever size the download saw, so offline an
  /// album page asking for another size found nothing and showed a blank cover.
  static final RegExp _googleImage =
      RegExp(r'^https?://([^/]*(?:googleusercontent\.com|ggpht\.com))(/[^=?#]*)');
  static final RegExp _ytThumb = RegExp(r'ytimg\.com/vi(?:_webp)?/([^/]+)/');
  static String imageKey(String url) {
    final u = url.trim();
    final google = _googleImage.firstMatch(u);
    if (google != null) return 'g:${google.group(1)}${google.group(2)}';
    final yt = _ytThumb.firstMatch(u);
    if (yt != null) return 'yt:${yt.group(1)}';
    return u;
  }

  /// Cached collection cover filenames (`colcover_<hash>.jpg`) present in
  /// `_cacheDir`, scanned once on init so [getLocalPathFromUrl] stays O(1) with
  /// zero disk stat calls on misses.
  final Set<String> _collectionCoverFiles = {};

  void _scanCollectionCovers() {
    _collectionCoverFiles.clear();
    final dir = _cacheDir;
    if (dir == null || !dir.existsSync()) return;
    try {
      for (final e in dir.listSync(followLinks: false)) {
        if (e is! File) continue;
        final name = localFileName(e.path);
        if (name.startsWith('colcover_') && name.endsWith('.jpg')) {
          _collectionCoverFiles.add(name);
        }
      }
    } catch (_) {}
  }

  /// Caches an album or playlist cover URL locally so it renders offline even
  /// when the collection URL differs from individual track thumbnail URLs.
  Future<void> cacheCoverUrl(String url) async {
    if (!isPublicHttpUrl(url)) return;
    if (!_isInitialized) await initialize();
    final dir = _cacheDir;
    if (dir == null) return;
    final name = 'colcover_${_lyricsFileId(url)}.jpg';
    final file = File(p.join(dir.path, name));
    // Also filed under the size-less key, so another size of this cover finds it.
    final keyName = 'colcover_${_lyricsFileId(imageKey(url))}.jpg';
    final keyFile = File(p.join(dir.path, keyName));
    if (file.existsSync() && file.lengthSync() > 0) {
      _collectionCoverFiles.add(name);
      _markOnDisk(file.path);
      if (keyName != name && !keyFile.existsSync()) {
        try {
          await file.copy(keyFile.path);
          _collectionCoverFiles.add(keyName);
          _markOnDisk(keyFile.path);
        } catch (_) {}
      }
      return;
    }
    try {
      final bytes = await readHttpBytesBounded(
        HttpPool().getClient(),
        Uri.parse(url),
        maxBytes: 10 * 1024 * 1024,
        timeout: const Duration(seconds: 8),
      );
      if (bytes != null && bytes.isNotEmpty) {
        await file.writeAsBytes(bytes, flush: true);
        _collectionCoverFiles.add(name);
        _markOnDisk(file.path);
        if (keyName != name) {
          await keyFile.writeAsBytes(bytes, flush: true);
          _collectionCoverFiles.add(keyName);
          _markOnDisk(keyFile.path);
        }
      }
    } catch (_) {}
  }

  /// Resolves a remote URL to a previously cached local file path.
  ///
  /// [verifyExists] false skips the existence check, for callers that check
  /// themselves (AuvyImage does, through its memoised `_FileExistsCache`). The
  /// default is true, for callers that only test for null.
  String? getLocalPathFromUrl(String url, {bool verifyExists = true}) {
    if (url.isEmpty || !url.startsWith('http')) return null;
    final local = _urlIndex[url];
    if (local != null) {
      if (!verifyExists) return local;
      return _onDisk(local) ? local : null;
    }
    final dir = _cacheDir;
    if (dir != null && _collectionCoverFiles.isNotEmpty) {
      final colName = 'colcover_${_lyricsFileId(url)}.jpg';
      if (_collectionCoverFiles.contains(colName)) {
        final colPath = p.join(dir.path, colName);
        if (!verifyExists) return colPath;
        return _onDisk(colPath) ? colPath : null;
      }
    }
    // The same picture at another size (see [imageKey]).
    final key = imageKey(url);
    final byKey = _imageKeyIndex[key];
    if (byKey != null) {
      if (!verifyExists) return byKey;
      if (_onDisk(byKey)) return byKey;
    }
    if (dir != null && _collectionCoverFiles.isNotEmpty) {
      final keyName = 'colcover_${_lyricsFileId(key)}.jpg';
      if (_collectionCoverFiles.contains(keyName)) {
        final keyPath = p.join(dir.path, keyName);
        if (!verifyExists) return keyPath;
        return _onDisk(keyPath) ? keyPath : null;
      }
    }
    return null;
  }

  void cleanup() {
    final now = DateTime.now();
    final expired = <String>[];
    
    _cacheIndex.forEach((id, info) {
      // Don't expire explicit downloads, pinned top tracks or tracks in playback.
      if (!info.isExplicitDownload && !pinnedSongIds.contains(id) && !protectedPlaybackIds.contains(id)) {
        final age = now.difference(info.cachedAt);
        if (age.inDays > maxCacheAgeDays) {
          expired.add(id);
        }
      }
    });
    
    for (var id in expired) {
      removeFromCache(id);
    }
    
    // Log only when something expired.
    if (expired.isNotEmpty) {
      print('AudioCacheManager cleanup: removed ${expired.length} '
          'expired track${expired.length == 1 ? '' : 's'}');
    }
  }
}

/// One row of the cache index: where a file is, how big, and when last used.
/// Old entries may lack newer fields. `fileSizeBytes` is measured from disk,
/// because eviction budgets against it.
class CachedTrackInfo {
  final String songId;
  final String title;
  final String artist;
  final String imageUrl;
  final String albumTitle; 
  final String albumId;
  final String releaseDate;
  final String episodeGuid;
  final String localImagePath; 
  final String filePath;
  final int fileSizeBytes;
  final DateTime cachedAt;
  final DateTime lastAccessedAt;
  final bool isExplicitDownload;
  /// The song's length as shown ("3:20"), '' when unknown. Kept so Downloads
  /// can show lengths and a total without a network lookup.
  final String duration;
  /// Whether this track is an explicit studio edition (null when unknown).
  final bool? isExplicit;

  CachedTrackInfo({
    required this.songId,
    required this.title,
    required this.albumTitle, 
    this.albumId = '',
    this.releaseDate = '',
    this.episodeGuid = '',
    required this.artist,
    required this.imageUrl,
    required this.localImagePath, 
    required this.filePath,
    required this.fileSizeBytes,
    required this.cachedAt,
    required this.lastAccessedAt,
    this.isExplicitDownload = false,
    this.duration = '',
    this.isExplicit,
  });

  // Copy with changes; JSON (de)serialisation below.
  CachedTrackInfo copyWith({
    DateTime? lastAccessedAt,
    bool? isExplicitDownload,
    /// Corrected after re-measuring the file (see
    /// [AudioCacheManager.reconcileCacheSizes]).
    int? fileSizeBytes,
    /// Cleared by [AudioCacheManager._repairPlaceholderAlbums] when it holds the
    /// placeholder tag instead of a real album.
    String? albumTitle,
    String? albumId,
    String? releaseDate,
    String? episodeGuid,
    String? filePath,
    String? duration,
    bool? isExplicit,
  }) {
    return CachedTrackInfo(
      songId: songId, title: title, artist: artist,
      albumTitle: albumTitle ?? this.albumTitle,
      albumId: albumId ?? this.albumId,
      releaseDate: releaseDate ?? this.releaseDate,
      episodeGuid: episodeGuid ?? this.episodeGuid,
      imageUrl: imageUrl, localImagePath: localImagePath,
      filePath: filePath ?? this.filePath,
      fileSizeBytes: fileSizeBytes ?? this.fileSizeBytes, cachedAt: cachedAt,
      lastAccessedAt: lastAccessedAt ?? this.lastAccessedAt,
      isExplicitDownload: isExplicitDownload ?? this.isExplicitDownload,
      duration: duration ?? this.duration,
      isExplicit: isExplicit ?? this.isExplicit,
    );
  }

  /// [downloadBase] is the current downloads folder, used to store a relative path
  /// so the entry survives the folder moving (see [fromJson]).
  Map<String, dynamic> toJson({String? downloadBase}) {
    final normBase = downloadBase?.replaceAll('\\', '/').replaceAll(RegExp(r'/+$'), '');
    final normFile = filePath.replaceAll('\\', '/');
    return {
      'songId': songId,
      'title': title,
      'artist': artist,
      'albumTitle': albumTitle,
      if (albumId.isNotEmpty) 'albumId': albumId,
      if (releaseDate.isNotEmpty) 'releaseDate': releaseDate,
      if (episodeGuid.isNotEmpty) 'episodeGuid': episodeGuid,
      'imageUrl': imageUrl,
      'imageName': localImagePath.isNotEmpty ? localFileName(localImagePath) : '',
      'fileName': isExplicitDownload ? filePath : localFileName(filePath),
      if (isExplicitDownload &&
          normBase != null &&
          normBase.isNotEmpty &&
          normFile.startsWith('$normBase/'))
        'relPath': normFile.substring(normBase.length + 1),
      'fileSizeBytes': fileSizeBytes,
      'cachedAt': cachedAt.toIso8601String(),
      'lastAccessedAt': lastAccessedAt.toIso8601String(),
      'isExplicitDownload': isExplicitDownload,
      if (duration.isNotEmpty) 'duration': duration,
      if (isExplicit != null) 'isExplicit': isExplicit,
    };
  }

  /// [basePath] is the cache folder; [downloadBase] the downloads folder.
  ///
  /// Auto-cached tracks store a bare file name and downloads a full path. On iOS
  /// downloads live inside the app container, whose path contains a UUID that can
  /// change on update or reinstall; the files survive but absolute paths stop
  /// resolving. So downloads also store `relPath`, used only when the absolute
  /// path no longer exists. Android keeps resolving by the absolute path as
  /// before.
  factory CachedTrackInfo.fromJson(Map<String, dynamic> json, String basePath,
      [String? downloadBase]) {
    final String fileName = json['fileName'] ?? '';
    final String imageName = json['imageName'] ?? '';
    final bool isExplicit = json['isExplicitDownload'] ?? false;

    String resolvedPath;
    if (isExplicit && isLocalAbsolutePath(fileName)) {
      resolvedPath = fileName; 
      final String rel = json['relPath'] ?? '';
      if (rel.isNotEmpty &&
          downloadBase != null &&
          downloadBase.isNotEmpty &&
          !File(resolvedPath).existsSync()) {
        // Only when the recorded path is really gone. Always preferring the re-based
        // path could redirect an Android entry that points outside the downloads
        // folder (an imported file, a restored backup) to a different file.
        final rebased = p.join(downloadBase, rel);
        if (File(rebased).existsSync()) resolvedPath = rebased;
      }
    } else {
      resolvedPath = '$basePath/$fileName'; 
    }

    return CachedTrackInfo(
      songId: json['songId'], 
      title: json['title'], 
      artist: json['artist'],
      albumTitle: json['albumTitle'] ?? '', 
      albumId: json['albumId'] ?? '',
      releaseDate: json['releaseDate'] ?? '',
      episodeGuid: json['episodeGuid'] ?? '',
      imageUrl: json['imageUrl'] ?? '',
      localImagePath: imageName.isNotEmpty ? '$basePath/$imageName' : '', 
      filePath: resolvedPath,
      fileSizeBytes: json['fileSizeBytes'] ?? 0, 
      cachedAt: DateTime.parse(json['cachedAt']),
      lastAccessedAt: DateTime.parse(json['lastAccessedAt']),
      isExplicitDownload: isExplicit,
      duration: (json['duration'] ?? '').toString(),
      isExplicit: json['isExplicit'] is bool ? json['isExplicit'] as bool : null,
    );
  }
}