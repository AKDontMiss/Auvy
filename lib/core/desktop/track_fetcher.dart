import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data' show BytesBuilder, Uint8List;

import 'package:auvy/core/safe_file_stem.dart';
import 'package:auvy/core/utils/safe_network.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

/// One resolved stream: where the bytes are, and what the CDN needs to serve
/// them (googlevideo refuses a request whose User-Agent doesn't match the
/// client that produced the URL).
class StreamSource {
  const StreamSource(this.url, {this.userAgent, this.contentLength = 0});

  final String url;
  final String? userAgent;
  final int contentLength;
}

/// Asks the app for a fresh URL for [videoId]. A non-zero [expect] is the
/// length of the format already being read: the answer should be that same
/// format, or the bytes written so far don't continue in it.
typedef StreamResolve = Future<StreamSource?> Function(String videoId, int expect);

/// Fetches a YouTube song whole to a file, as both phones do (TrackFetcher.kt,
/// AuvyStreamLoader.downloadToFile). The player starts on the song as soon as
/// its first bytes are in, reading them through [FetchServer] while the fetch
/// runs ([progressOf]); the whole file is what a song heard for a while is
/// kept by copying.
///
/// googlevideo refuses large and open-ended ranges, so the song comes in
/// bounded 512 KB requests. A refused URL (403/410) is replaced through
/// [StreamResolve]; a dropped connection resumes where it stopped, unless the
/// new URL is another format, whose bytes would not continue the ones written,
/// and the song starts over. A song is written to `<id>.part` and renamed
/// `<id>.audio` only when whole, so a file under that name is always complete.
/// The newest [keep] files are kept.
///
/// Each caller says whether it still wants the song. Once none has for a
/// second (the song was skipped, or is no longer next), the fetch stops, so a
/// skip costs only what had arrived.
/// A fetch under way, as [FetchServer] reads it: the bytes in so far (also
/// held here until the song is whole, so nothing reads a file still being
/// written and renamed), the length of the format being fetched (0 until
/// known), a count that changes whenever the song starts over in another
/// format, and whether it is whole or has stopped without being whole.
class FetchProgress {
  int written = 0;
  int length = 0;
  int generation = 0;
  bool whole = false;
  bool ended = false;
  final List<Uint8List> _chunks = [];
  // Cumulative start byte offset of each chunk in [_chunks], for O(log N) reads.
  final List<int> _offsets = [];
  Completer<void>? _signal;

  void _notify() {
    final s = _signal;
    if (s != null && !s.isCompleted) {
      _signal = null;
      s.complete();
    }
  }

  /// Waits until new bytes arrive, length is learned, format restarts, or the
  /// fetch completes/ends (bounded by [timeout]).
  Future<void> waitForChange(Duration timeout) {
    final s = _signal ??= Completer<void>();
    return s.future.timeout(timeout, onTimeout: () {});
  }

  void _add(List<int> bytes) {
    if (bytes.isEmpty) return;
    _offsets.add(written);
    _chunks.add(bytes is Uint8List ? bytes : Uint8List.fromList(bytes));
    written += bytes.length;
    _notify();
  }

  void _setLength(int total) {
    length = total;
    _notify();
  }

  void _markWhole() {
    whole = true;
    _chunks.clear();
    _offsets.clear();
    _notify();
  }

  void _markEnded() {
    ended = true;
    _chunks.clear();
    _offsets.clear();
    _notify();
  }

  void _restart() {
    generation++;
    _chunks.clear();
    _offsets.clear();
    written = 0;
    _notify();
  }

  /// [count] bytes at [at], all of them already in ([at] + [count] <= written).
  /// Uses binary search over [_offsets] for O(log N) chunk lookup.
  Uint8List read(int at, int count) {
    final out = Uint8List(count);
    if (_chunks.isEmpty || count <= 0) return out;
    var lo = 0, hi = _offsets.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (_offsets[mid] <= at) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    var filled = 0;
    for (var i = lo; i < _chunks.length && filled < count; i++) {
      final c = _chunks[i];
      final base = _offsets[i];
      final end = base + c.length;
      if (end > at + filled) {
        final from = at + filled - base;
        final n = (c.length - from).clamp(0, count - filled);
        out.setRange(filled, filled + n, c, from);
        filled += n;
      }
    }
    return out;
  }
}

class TrackFetcher {
  TrackFetcher(
    this.dir,
    this.resolve, {
    this.log,
    this.protectedPath,
    this.isVideoRefused,
    @visibleForTesting this.allowLoopbackForTest = false,
  });

  final Directory dir;
  final StreamResolve resolve;
  final void Function(String line)? log;
  final String Function()? protectedPath;
  /// Returns true when every InnerTube client already refused [videoId] so
  /// [_download] stops immediately instead of spinning 4 full client sweeps
  /// on an unavailable upload.
  final bool Function(String videoId)? isVideoRefused;
  final bool allowLoopbackForTest;

  static const int keep = 4;
  static const int _attempts = 4;
  static const int _chunk = 512 * 1024;
  static const Duration _dropAfter = Duration(seconds: 1);
  static const Duration _requestTimeout = Duration(seconds: 20);

  /// About 20 minutes at the highest audio bitrate offered (~160 kbps). A
  /// longer track (a mix, a long video) streams instead of keeping the
  /// listener waiting for all of it.
  static const int longBytes = 24 * 1024 * 1024;

  static HttpClient _buildHttpClient() => HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..idleTimeout = const Duration(seconds: 30);

  HttpClient _http = _buildHttpClient();
  DateTime _lastHttpAt = DateTime.now();
  static const Duration _idleRecycleGap = Duration(minutes: 2);

  /// Replaces the underlying [HttpClient] so dead keep-alive sockets left over
  /// from system sleep/wake or a network switch are discarded cleanly.
  void resetHttpClient() {
    _lastHttpAt = DateTime.now();
    final old = _http;
    _http = _buildHttpClient();
    try {
      old.close();
    } catch (_) {}
  }

  final Map<String, List<_Waiter>> _inFlight = {};

  /// The fetches under way, for a player that starts on a song before it is whole.
  final Map<String, FetchProgress> _live = {};

  /// The fetch of [videoId] under way, or null.
  FetchProgress? progressOf(String videoId) => _live[videoId];
  final Set<String> _long = {};

  int _measuredBytes = 0;
  int _measuredMicros = 0;
  int _audioBytes = 0;

  /// Removes `.part` files a closed process left behind; a fetch always starts
  /// its file anew, so they would never be finished.
  void sweepPartials() {
    try {
      dir.createSync(recursive: true);
      for (final f in dir.listSync()) {
        if (f is File && f.path.endsWith('.part')) f.deleteSync();
      }
    } catch (_) {}
  }

  File _whole(String videoId) =>
      File('${dir.path}${Platform.pathSeparator}${safeFileStem(videoId)}.audio');

  /// The whole fetched file for [videoId], or null.
  File? fileFor(String videoId) {
    final f = _whole(videoId);
    try {
      return f.existsSync() && f.lengthSync() > 0 ? f : null;
    } catch (_) {
      return null;
    }
  }

  /// [videoId]'s fetched file, marked as just used so it is kept, or null.
  File? take(String videoId) {
    final f = fileFor(videoId);
    try {
      f?.setLastModifiedSync(DateTime.now());
    } catch (_) {}
    return f;
  }

  /// Deletes a fetched file the player couldn't read, so the next play fetches
  /// it again instead of failing the same way.
  bool discard(String path) {
    final f = File(path);
    if (f.parent.absolute.path != dir.absolute.path || !path.endsWith('.audio')) return false;
    try {
      f.deleteSync();
      return true;
    } catch (_) {
      return false;
    }
  }

  bool isLong(String videoId) => _long.contains(videoId);
  bool isFetching(String videoId) => _inFlight.containsKey(videoId);

  /// The whole file, or null if it couldn't be fetched, is too long to fetch
  /// first, or nobody wanted it any more. A song already fetched answers at
  /// once; one being fetched gets this caller added to its waiters.
  Future<File?> fetch(String videoId,
      {StreamSource? seed, required bool Function() wanted}) {
    final ready = take(videoId);
    if (ready != null) return Future.value(ready);
    if (isLong(videoId)) return Future.value(null);
    final waiter = _Waiter(wanted);
    final waiting = _inFlight[videoId];
    if (waiting != null) {
      waiting.add(waiter);
      return waiter.done.future;
    }
    _inFlight[videoId] = [waiter];
    _start(videoId, seed);
    return waiter.done.future;
  }

  void _start(String videoId, StreamSource? seed) {
    // Published before the first await, so a player starting on this song
    // right after fetch() finds it.
    final progress = FetchProgress();
    _live[videoId] = progress;
    _download(videoId, seed, progress).then((outcome) {
      if (!progress.whole) progress._markEnded();
      if (identical(_live[videoId], progress)) _live.remove(videoId);
      final waiters = _inFlight.remove(videoId) ?? const <_Waiter>[];
      if (outcome.dropped) {
        // Wanted again after the fetch decided to stop: fetched afresh for
        // those who want it now.
        final still = waiters.where((w) => w.wanted()).toList();
        if (still.isNotEmpty) {
          _inFlight[videoId] = still;
          _start(videoId, null);
          for (final w in waiters) {
            if (!still.contains(w)) w.done.complete(null);
          }
          return;
        }
      }
      for (final w in waiters) {
        w.done.complete(outcome.file);
      }
    }, onError: (_) {
      if (!progress.whole) progress._markEnded();
      if (identical(_live[videoId], progress)) _live.remove(videoId);
      final waiters = _inFlight.remove(videoId) ?? const <_Waiter>[];
      for (final w in waiters) {
        if (!w.done.isCompleted) w.done.complete(null);
      }
    });
  }

  Future<_Outcome> _download(String videoId, StreamSource? seed, FetchProgress progress) async {
    final part = File('${dir.path}${Platform.pathSeparator}${safeFileStem(videoId)}.part');
    final whole = _whole(videoId);
    try {
      dir.createSync(recursive: true);
      if (part.existsSync()) part.deleteSync();
    } catch (_) {}

    DateTime? unwantedSince;
    bool stillWanted() {
      final waiters = _inFlight[videoId] ?? const <_Waiter>[];
      if (waiters.any((w) => w.wanted())) {
        unwantedSince = null;
        return true;
      }
      unwantedSince ??= DateTime.now();
      return DateTime.now().difference(unwantedSince!) < _dropAfter;
    }

    var src = seed;
    var written = 0;
    var length = 0;
    var dropped = false;
    final started = DateTime.now();

    for (var attempt = 1; attempt <= _attempts && !dropped; attempt++) {
      if (!stillWanted()) {
        dropped = true;
        break;
      }
      try {
        if (src == null || src.url.isEmpty) {
          src = await resolve(videoId, length);
          if (src == null) {
            log?.call('fetch: $videoId could not be resolved (try $attempt)');
            // Each fresh resolve already sweeps every InnerTube client (and
            // tries an alternate upload when eligible). If YouTube just refused
            // the video with zero bytes fetched, stop instead of spinning 3
            // more doomed sweeps.
            if (written == 0 && (isVideoRefused?.call(videoId) ?? false)) {
              break;
            }
            continue;
          }
        }
        var total = src.contentLength > 0 ? src.contentLength : await _probeLength(src);
        if (written > 0 && length > 0 && total > 0 && total != length) {
          log?.call('fetch: $videoId is another format after a new URL '
              '($length -> $total bytes); starting over');
          if (part.existsSync()) part.deleteSync();
          written = 0;
          // A reader of the old bytes must not read on into the new format's.
          progress._restart();
        }
        if (total <= 0) {
          log?.call('fetch: $videoId has no length (try $attempt)');
          src = null;
          continue;
        }
        if (total > longBytes) {
          if (_long.length > 64) _long.clear();
          _long.add(videoId);
          log?.call('fetch: $videoId is ${total ~/ (1024 * 1024)} MB, too long to fetch first; it streams');
          if (part.existsSync()) part.deleteSync();
          return const _Outcome(null);
        }
        length = total;
        progress._setLength(length);

        final sink = part.openWrite(mode: FileMode.append);
        var refused = false;
        try {
          var empty = 0;
          while (written < length) {
            if (!stillWanted()) {
              dropped = true;
              break;
            }
            final end = math.min(written + _chunk, length) - 1;
            final r = await _range(src, written, end);
            if (r.refused) {
              refused = true;
              break;
            }
            if (r.bytes.isEmpty) {
              // A range can answer with an empty body while the CDN throttles.
              if (++empty > 3) {
                refused = true;
                break;
              }
              await Future<void>.delayed(const Duration(milliseconds: 500));
              continue;
            }
            empty = 0;
            sink.add(r.bytes);
            written += r.bytes.length;
            progress._add(r.bytes);
          }
        } finally {
          await sink.flush();
          await sink.close();
        }
        if (dropped) break;
        if (refused) {
          log?.call('fetch: $videoId refused at $written bytes (try $attempt); new URL');
          src = await resolve(videoId, length);
          continue;
        }
        if (written < length) continue;
        try {
          if (whole.existsSync()) whole.deleteSync();
        } catch (_) {}
        try {
          part.renameSync(whole.path);
        } catch (_) {
          // On Windows an open handle on [whole] can reject delete/rename; copy over as fallback.
          part.copySync(whole.path);
          try {
            part.deleteSync();
          } catch (_) {}
        }
        progress._markWhole();
        _prune(videoId);
        final secs = DateTime.now().difference(started).inMilliseconds / 1000;
        log?.call('fetch: $videoId ${written}B in ${secs.toStringAsFixed(1)}s');
        return _Outcome(whole);
      } on SocketException catch (e) {
        log?.call('fetch: $videoId interrupted at $written bytes (try $attempt): ${e.message}');
        resetHttpClient();
        if (src != null && _isUrlExpired(src.url)) src = null;
        await Future<void>.delayed(Duration(seconds: attempt));
      } on HttpException catch (e) {
        log?.call('fetch: $videoId interrupted at $written bytes (try $attempt): ${e.message}');
        resetHttpClient();
        // Refresh the URL on HTTP errors (dead CDN edge / ignored Range) so
        // retries don't hammer the same broken host 4 times in a row.
        src = null;
        await Future<void>.delayed(Duration(seconds: attempt));
      } on TimeoutException {
        log?.call('fetch: $videoId timed out at $written bytes (try $attempt)');
        resetHttpClient();
        if (attempt >= 2 || (src != null && _isUrlExpired(src.url))) src = null;
      } catch (e) {
        log?.call('fetch: $videoId failed at $written bytes (try $attempt): $e');
        break;
      }
    }
    try {
      if (part.existsSync()) part.deleteSync();
    } catch (_) {}
    if (dropped) {
      log?.call('fetch: $videoId no longer wanted; stopped at ${written ~/ 1024} KB');
      return const _Outcome(null, dropped: true);
    }
    log?.call('fetch: $videoId could not be fetched whole');
    return const _Outcome(null);
  }

  bool _isAllowedUrl(String rawUrl) {
    if (allowLoopbackForTest) {
      final u = Uri.tryParse(rawUrl);
      if (u != null && (u.scheme == 'http' || u.scheme == 'https') &&
          (u.host == '127.0.0.1' || u.host == 'localhost')) {
        return true;
      }
    }
    return isPublicHttpUrl(rawUrl);
  }

  /// Opens [startUrl] with manual SSRF-validated redirects (up to 5 hops).
  Future<HttpClientResponse> _openAllowed(
    String startUrl, {
    required String range,
    String? userAgent,
  }) async {
    var current = Uri.parse(startUrl);
    final startedHttps = current.scheme.toLowerCase() == 'https';
    for (var hop = 0; hop <= 5; hop++) {
      if (!_isAllowedUrl(current.toString())) {
        throw const HttpException('Blocked non-public stream URL');
      }
      if (!allowLoopbackForTest && !await hostResolvesPublic(current.host)) {
        throw const HttpException('Blocked non-public stream host');
      }
      final now = DateTime.now();
      if (now.difference(_lastHttpAt) >= _idleRecycleGap) {
        resetHttpClient();
      } else {
        _lastHttpAt = now;
      }
      final req = await _http.getUrl(current).timeout(_requestTimeout);
      req.followRedirects = false;
      req.headers.set(HttpHeaders.rangeHeader, range);
      if (userAgent != null && userAgent.isNotEmpty) {
        req.headers.set(HttpHeaders.userAgentHeader, userAgent);
      }
      final res = await req.close().timeout(_requestTimeout);
      if (res.isRedirect) {
        final loc = res.headers.value(HttpHeaders.locationHeader);
        final sub = res.listen((_) {});
        await sub.cancel();
        if (loc == null || loc.isEmpty) {
          throw const HttpException('Redirect without Location');
        }
        final next = current.resolve(loc);
        if (startedHttps && next.scheme.toLowerCase() != 'https') {
          throw const HttpException('Blocked HTTPS downgrade');
        }
        current = next;
        continue;
      }
      return res;
    }
    throw const HttpException('Too many redirects');
  }

  static final RegExp _expireRe = RegExp(r'[?&]expire=(\d+)');

  static bool _isUrlExpired(String url) {
    final m = _expireRe.firstMatch(url);
    if (m == null) return false;
    final expSec = int.tryParse(m.group(1)!);
    if (expSec == null || expSec <= 0) return false;
    return expSec * 1000 <= DateTime.now().millisecondsSinceEpoch + 10000;
  }

  static Future<void> _abortBody(HttpClientResponse res) async {
    try {
      final sub = res.listen((_) {});
      await sub.cancel();
    } catch (_) {}
  }

  /// One bounded range. A 403/410/400/416 is a refusal: the URL has run out or
  /// the range is too large; anything else that isn't 2xx is an error.
  Future<_RangeResult> _range(StreamSource src, int from, int to) async {
    final watch = Stopwatch()..start();
    final res = await _openAllowed(
      src.url,
      range: 'bytes=$from-$to',
      userAgent: src.userAgent,
    );
    final status = res.statusCode;
    if (status == 403 || status == 410 || status == 400 || status == 416) {
      await _abortBody(res);
      return const _RangeResult.refused();
    }
    // If the server ignored Range and returned 200 OK when we asked for a
    // non-zero offset, writing bytes 0..want at offset `from` would silently
    // corrupt the file — abort the body stream immediately and treat as error.
    if (status == 200 && from > 0) {
      await _abortBody(res);
      throw const HttpException('Server ignored Range header (HTTP 200 for non-zero offset)');
    }
    if (status < 200 || status >= 300) {
      await _abortBody(res);
      throw HttpException('HTTP $status');
    }
    final want = to - from + 1;
    final hardCap = want + 64 * 1024;
    final builder = BytesBuilder(copy: false);
    await for (final chunk in res.timeout(_requestTimeout)) {
      builder.add(chunk);
      if (builder.length > hardCap) {
        throw const HttpException('Range response exceeded requested length');
      }
    }
    final bytes = builder.takeBytes();
    watch.stop();
    if (bytes.isNotEmpty) {
      _audioBytes += bytes.length;
      _measuredBytes += bytes.length;
      _measuredMicros += math.max(1, watch.elapsedMicroseconds);
    }
    return _RangeResult(bytes.length > want ? bytes.sublist(0, want) : bytes);
  }

  /// The real size of what [src] serves, from the Content-Range of a two-byte
  /// probe (`bytes 0-1/5440259`), or 0.
  Future<int> _probeLength(StreamSource src) async {
    try {
      final res = await _openAllowed(
        src.url,
        range: 'bytes=0-1',
        userAgent: src.userAgent,
      );
      final status = res.statusCode;
      final range = res.headers.value(HttpHeaders.contentRangeHeader) ?? '';
      final contentLen = res.headers.contentLength;
      // Abort the body stream instead of draining unboundedly in case a server
      // ignores Range: bytes=0-1 and sends an HTTP 200 full body.
      await _abortBody(res);
      final slash = range.lastIndexOf('/');
      if (slash >= 0) {
        final parsed = int.tryParse(range.substring(slash + 1).trim()) ?? 0;
        if (parsed > 0) return parsed;
      }
      if (status == 200 && contentLen > 0) return contentLen;
      return 0;
    } catch (_) {
      return 0;
    }
  }

  /// Keeps the newest [keep] fetched songs, always [keepId], never any live
  /// fetch, and never the currently playing/paused item's file.
  void _prune(String keepId) {
    try {
      final files = dir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.audio'))
          .toList()
        ..sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
      final active = protectedPath?.call() ?? '';
      // The whole name, not its end: "xabc.audio" also ends in "abc.audio".
      final protected = <String>{
        _whole(keepId).absolute.path,
        for (final id in _live.keys) _whole(id).absolute.path,
        if (active.isNotEmpty && !active.startsWith('http')) File(active).absolute.path,
      };
      for (final f in files.skip(keep)) {
        if (protected.contains(f.absolute.path)) continue;
        try {
          f.deleteSync();
        } catch (_) {}
      }
    } catch (_) {}
  }

  /// Releases the underlying HTTP connection pool on app exit.
  void close() {
    _http.close(force: true);
  }

  /// Measured throughput in bits per second, or -1 before anything was read.
  /// Read-and-decay, so the figure follows the link as it changes.
  int bandwidthEstimateBps() {
    if (_measuredMicros < 50000 || _measuredBytes <= 0) return -1;
    final bps = _measuredBytes * 8 * 1000000 ~/ _measuredMicros;
    _measuredBytes ~/= 2;
    _measuredMicros ~/= 2;
    return bps;
  }

  /// Audio bytes downloaded since the last call (for Storage & data).
  int drainAudioBytes() {
    final n = _audioBytes;
    _audioBytes = 0;
    return n;
  }
}

class _Waiter {
  _Waiter(this.wanted);
  final bool Function() wanted;
  final Completer<File?> done = Completer<File?>();
}

class _Outcome {
  const _Outcome(this.file, {this.dropped = false});
  final File? file;
  final bool dropped;
}

class _RangeResult {
  const _RangeResult(this.bytes) : refused = false;
  const _RangeResult.refused()
      : bytes = const [],
        refused = true;
  final List<int> bytes;
  final bool refused;
}
