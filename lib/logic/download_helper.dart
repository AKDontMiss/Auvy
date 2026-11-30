import 'dart:convert';

import 'package:auvy/services/audio_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:auvy/logic/audio_cache_manager.dart';
import 'package:auvy/data/dummy_data.dart'; // Song model

/// Outcome of a download batch, so the UI can report what actually happened
/// instead of assuming success.
class DownloadResult {
  final int requested;
  final int downloaded;
  final int skipped; // already downloaded
  final List<String> failures; // "Title — reason"

  const DownloadResult({
    required this.requested,
    required this.downloaded,
    required this.skipped,
    required this.failures,
  });

  bool get allFailed => downloaded == 0 && failures.isNotEmpty;
  bool get anyFailed => failures.isNotEmpty;

  /// One line fit for a toast, describing what actually happened.
  String get summary {
    if (requested == 0) return 'Nothing to download';
    if (failures.isEmpty) {
      if (downloaded == 0 && skipped > 0) return 'Already downloaded';
      return downloaded == 1 ? 'Downloaded' : 'Downloaded $downloaded tracks';
    }
    if (allFailed) {
      // Name the reason when a single track fails.
      return requested == 1
          ? "Couldn't download: ${failures.first}"
          : "Couldn't download ${failures.length} tracks";
    }
    return 'Downloaded $downloaded · ${failures.length} failed';
  }
}

/// Downloads a whole album or playlist and reports the result.
///
/// Every "download this" action shares this: tracks are fetched one at a time,
/// one failure does not stop the rest, and the result counts successes and
/// failures. Messages are built here so the wording is consistent.
class DownloadHelper {
  /// Caches a set of tracks to disk.
  ///
  /// [isExplicit] marks a user download (true: Downloads folder, never evicted)
  /// versus a background auto-cache (false: Cached folder, evicted when space is
  /// needed). Background caching must pass false, or cached tracks would be
  /// listed as downloads.
  ///
  /// [downloadType] / [collectionName] place files under `Albums/<name>` or
  /// `Playlists/<name>` with numbered filenames; the defaults put tracks in
  /// `Singles/` unnumbered.
  static Future<DownloadResult> downloadCollection(
    List<Song> songs, {
    bool isExplicit = true,
    String downloadType = 'Single',
    String? collectionName,
    /// Called after each track with how many of [songs] are finished, so a long
    /// download shows progress.
    void Function(int done, int total)? onProgress,
  }) async {
    final cache = AudioCacheManager();
    final audio = AudioService();
    int downloaded = 0, skipped = 0;
    final failures = <String>[];
    // A user download is remembered until each track is done, so one the app
    // was closed in the middle of carries on at the next launch (resumePending)
    // instead of quietly never happening.
    final jobKey = 'helper|$downloadType|${collectionName ?? songs.map((s) => s.id).join(',')}';
    if (isExplicit && songs.isNotEmpty) {
      await rememberJob(jobKey, {
        'kind': 'helper',
        'type': downloadType,
        'collection': collectionName,
        'songs': [for (final s in songs) s.toMap()],
      });
    }

    // Position in the batch, prefixed to filenames so a file manager sorts them in
    // playing order. Only for albums and playlists.
    final bool numbered =
        collectionName != null && songs.length > 1 && downloadType != 'Single';

    for (var i = 0; i < songs.length; i++) {
      final song = songs[i];
      // Check the file, not just the index: an index entry whose file is gone must
      // be downloaded again.
      if (cache.isExplicitlyDownloaded(song.id) &&
          cache.downloadedFileExists(song.id)) {
        skipped++;
        onProgress?.call(i + 1, songs.length);
        continue;
      }
      // Auto-cache: skip anything already cached.
      if (!isExplicit && cache.isCached(song.id)) {
        skipped++;
        onProgress?.call(i + 1, songs.length);
        continue;
      }
      try {
        // Resolve a playable URL plus the user agent the download must send.
        //
        // User downloads request AAC-in-MP4, which can carry title, artist and cover
        // tags and plays in other apps. Auto-cache keeps YouTube's Opus/WebM, which is
        // only played inside the app.
        final stream = await audio.getStreamWithFallback(
            song.id, song.title, song.artist,
            preferMp4: isExplicit);
        final url = stream?['url'];
        if (url == null || url.isEmpty) {
          failures.add('${song.title} — no playable stream');
          continue;
        }
        final ok = await cache.cacheTrack(
          song,
          url,
          isExplicitDownload: isExplicit,
          userAgent: stream?['user_agent'],
          downloadType: downloadType,
          collectionName: collectionName,
          trackNumber: numbered ? i + 1 : null,
        );
        if (ok) {
          downloaded++;
        } else {
          failures.add('${song.title} — could not be saved');
        }
      } catch (e) {
        // Keep the exception type, not its message: messages can contain file paths,
        // and these strings may be shown on screen.
        failures.add('${song.title} — ${e.runtimeType}');
      } finally {
        // In a finally so progress is reported on every exit path, including skips and
        // errors.
        onProgress?.call(i + 1, songs.length);
      }
    }

    // Done, failures included: a failure is reported, not retried at every launch.
    if (isExplicit) await forgetJob(jobKey);
    return DownloadResult(
      requested: songs.length,
      downloaded: downloaded,
      skipped: skipped,
      failures: failures,
    );
  }

  // User downloads not yet finished, by job: the whole track list and where it
  // goes. A job is re-run from the top, and tracks already on disk are skipped,
  // so the files keep their numbers and nothing is fetched twice.
  static const String _kPending = 'auvy_pending_downloads_v2';
  static Future<void> _store = Future.value();

  static Future<Map<String, dynamic>> _readPending(SharedPreferences prefs) async {
    try {
      final raw = prefs.getString(_kPending);
      if (raw == null || raw.isEmpty) return {};
      final m = jsonDecode(raw);
      return m is Map<String, dynamic> ? m : {};
    } catch (_) {
      return {};
    }
  }

  // Changes are chained, so two downloads finishing together cannot each read
  // the store, change it and write back over the other's change.
  static Future<void> _change(void Function(Map<String, dynamic> pending) edit) {
    return _store = _store.then((_) async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final pending = await _readPending(prefs);
        edit(pending);
        if (pending.isEmpty) {
          await prefs.remove(_kPending);
        } else {
          await prefs.setString(_kPending, jsonEncode(pending));
        }
      } catch (_) {}
    });
  }

  /// Records a user download until [forgetJob], so closing the app in the middle
  /// of it does not lose it: [resumePending] carries on at the next launch.
  static Future<void> rememberJob(String key, Map<String, dynamic> job) =>
      _change((p) => p[key] = job);

  static Future<void> forgetJob(String key) => _change((p) => p.remove(key));

  /// Drops every unfinished download (an account change: they were the last
  /// account's).
  static Future<void> forgetAllJobs() => _change((p) => p.clear());

  static List<Song> songsOf(Map job) {
    final out = <Song>[];
    for (final m in (job['songs'] as List? ?? const [])) {
      try {
        out.add(Song.fromMap(Map<String, dynamic>.from(m as Map)));
      } catch (_) {}
    }
    return out;
  }

  /// Finishes the user downloads the app was closed in the middle of, one at a
  /// time. Albums and playlists go back through [onCollection] (the library,
  /// which owns their banner and retries); the rest are re-run here.
  static Future<void> resumePending(
      {required Future<void> Function(Map<String, dynamic> job) onCollection}) async {
    await _store;
    final prefs = await SharedPreferences.getInstance();
    final pending = await _readPending(prefs);
    for (final e in pending.entries) {
      final job = e.value;
      if (job is! Map) {
        await forgetJob(e.key);
        continue;
      }
      final map = Map<String, dynamic>.from(job);
      print('downloads: resuming an unfinished ${map['kind']} download');
      try {
        if (map['kind'] == 'helper') {
          await downloadCollection(
            songsOf(map),
            downloadType: (map['type'] ?? 'Single').toString(),
            collectionName: map['collection'] as String?,
          );
        } else {
          await onCollection(map);
        }
      } catch (err) {
        print('WARN: resuming a download failed: ${err.runtimeType}');
        await forgetJob(e.key);
      }
    }
  }
}
