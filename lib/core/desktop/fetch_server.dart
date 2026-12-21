import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:auvy/core/desktop/track_fetcher.dart';

/// Hands mpv a song while TrackFetcher is still fetching it, so the song
/// starts as soon as its first bytes are in instead of once all of it is. The
/// same idea as the Android player's GrowingFileDataSource, over a loopback
/// HTTP address because mpv reads a URL: one download, and the finished file
/// is the same whole file "keep what was heard" copies.
///
/// mpv asks for byte ranges (a seek is a new request). A range ahead of what
/// has arrived waits for the fetch to get there. Once the song is whole the
/// address goes on serving the file, so it stays good for a pause, a seek or
/// a reopen on another audio output.
///
/// Only 127.0.0.1 is listened on, and only songs this fetcher knows are
/// served: an address can't reach any other file. Every address carries a
/// secret made for this run, which only mpv is given: another program on the
/// computer, or a web page reaching 127.0.0.1 through the browser, can't ask
/// for a song or learn which songs are here.
class FetchServer {
  FetchServer(this.fetcher, {this.log});

  final TrackFetcher fetcher;
  final void Function(String line)? log;

  HttpServer? _server;
  Future<HttpServer>? _binding;

  static const Duration _waitTick = Duration(milliseconds: 250);
  static const Duration _stallTimeout = Duration(seconds: 20);
  static const int _piece = 64 * 1024;

  /// How long a fetch that stopped without a whole song is held open: the
  /// player switches the song to streaming in that time (WindowsPlayer
  /// ._playVideo), so mpv never sees the cut as an error of its own.
  static const Duration _handover = Duration(seconds: 2);

  /// The first part of every address (see the class note): 128 random bits.
  final String _secret = _randomSecret();

  static String _randomSecret() {
    final rnd = math.Random.secure();
    return [for (var i = 0; i < 16; i++) rnd.nextInt(256).toRadixString(16).padLeft(2, '0')].join();
  }

  /// The address mpv opens for [videoId].
  Future<String> urlFor(String videoId) async {
    final server = await (_binding ??= _bind());
    return 'http://127.0.0.1:${server.port}/$_secret/${Uri.encodeComponent(videoId)}';
  }

  Future<HttpServer> _bind() async {
    try {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      _server = server;
      server.listen(
        (req) => unawaited(_serve(req)),
        onError: (_) {},
        onDone: () {
          if (identical(_server, server)) {
            _server = null;
            _binding = null;
          }
        },
      );
      return server;
    } catch (_) {
      _binding = null;
      rethrow;
    }
  }

  Future<void> close() async {
    await _server?.close(force: true);
    _server = null;
    _binding = null;
  }

  static bool _constantTimeEquals(String a, String b) {
    final len = a.length;
    var diff = len ^ b.length;
    for (var i = 0; i < len; i++) {
      final bc = i < b.length ? b.codeUnitAt(i) : 0;
      diff |= a.codeUnitAt(i) ^ bc;
    }
    return diff == 0;
  }

  Future<void> _serve(HttpRequest req) async {
    final res = req.response;
    var clientDisconnected = false;
    unawaited(res.done.then(
      (_) => clientDisconnected = true,
      onError: (_) => clientDisconnected = true,
    ));
    try {
      if (req.method != 'GET' && req.method != 'HEAD') {
        res.statusCode = HttpStatus.methodNotAllowed;
        await res.close();
        return;
      }
      // Without this run's secret, nothing is served, not even a "no".
      final segments = req.uri.pathSegments;
      if (segments.length != 2 || !_constantTimeEquals(segments.first, _secret)) {
        res.statusCode = HttpStatus.notFound;
        await res.close();
        return;
      }
      final videoId = segments[1];
      final progress = fetcher.progressOf(videoId);
      // The length of the song: the format being fetched, or the whole file.
      var total = 0;
      if (progress != null && !progress.whole) {
        total = await _awaitLength(progress, () => clientDisconnected);
      }
      final file = total > 0 ? null : fetcher.fileFor(videoId);
      if (total <= 0) total = file?.lengthSync() ?? 0;
      if (total <= 0) {
        res.statusCode = HttpStatus.notFound;
        await res.close();
        return;
      }

      // "bytes=START-", "bytes=START-END", or suffix "bytes=-LEN".
      var start = 0, end = total - 1;
      final range = req.headers.value(HttpHeaders.rangeHeader);
      final m = range == null ? null : RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(range.trim());
      var validRange = false;
      if (m != null) {
        final sStr = m.group(1)!;
        final eStr = m.group(2)!;
        if (sStr.isEmpty && eStr.isNotEmpty) {
          final suffix = int.tryParse(eStr);
          if (suffix != null && suffix > 0) {
            start = math.max(0, total - suffix);
            end = total - 1;
            validRange = true;
          } else {
            start = total; // force 416
          }
        } else if (sStr.isNotEmpty) {
          final parsedStart = int.tryParse(sStr);
          final parsedEnd = eStr.isEmpty ? total - 1 : int.tryParse(eStr);
          if (parsedStart != null && parsedEnd != null && parsedStart >= 0) {
            start = parsedStart;
            end = math.min(parsedEnd, total - 1);
            validRange = true;
          } else {
            start = total; // force 416
          }
        }
      }
      if (start >= total || start > end) {
        res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        res.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$total');
        await res.close();
        return;
      }
      res.statusCode = validRange ? HttpStatus.partialContent : HttpStatus.ok;
      res.headers
        ..set(HttpHeaders.acceptRangesHeader, 'bytes')
        ..set(HttpHeaders.contentTypeHeader, 'application/octet-stream')
        ..contentLength = end - start + 1;
      if (validRange) res.headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-$end/$total');
      if (req.method == 'HEAD') {
        await res.close();
        return;
      }

      final generation = progress?.generation ?? 0;
      RandomAccessFile? reader;
      try {
        var at = start;
        while (at <= end) {
          // If TrackFetcher restarted in a different format AND already
          // finished (`progress.whole == true`) while we were yielded, abort
          // instead of splicing Format B's bytes into Format A's HTTP stream.
          if (progress != null && progress.generation != generation) {
            throw const FileSystemException('the fetch started over in another format');
          }
          final want = math.min(_piece, end - at + 1);
          Uint8List? bytes;
          if (progress != null && !progress.whole) {
            bytes = await _fromFetch(
                videoId, progress, generation, at, want, () => clientDisconnected);
          }
          if (bytes == null) {
            // Whole now (or was all along): from the file.
            final whole = fetcher.fileFor(videoId);
            if (whole == null) throw const FileSystemException('the song is no longer on disk');
            reader ??= await whole.open();
            await reader.setPosition(at);
            bytes = await reader.read(want);
            if (bytes.isEmpty) throw const FileSystemException('the file ended early');
          }
          res.add(bytes);
          at += bytes.length;
          await res.flush();
        }
      } finally {
        await reader?.close();
      }
      await res.close();
    } catch (e) {
      // The player let go (a seek, a skip) or the fetch stopped: the connection
      // just ends. A short answer is never passed off as the whole song: the
      // declared length is not met, so mpv sees a cut, not an ending.
      // Closing a response shorter than its declared length makes dart:io
      // drop the connection (and report the shortfall, which is expected).
      try {
        await res.close();
      } catch (_) {}
    }
  }

  /// The length of the format being fetched, once the fetch knows it.
  Future<int> _awaitLength(FetchProgress p, bool Function() disconnected) async {
    final started = DateTime.now();
    while (p.length <= 0 && !p.whole && !p.ended) {
      if (disconnected() || DateTime.now().difference(started) > _stallTimeout) {
        return 0;
      }
      await p.waitForChange(_waitTick);
    }
    if (p.ended && !p.whole && !disconnected()) {
      await Future<void>.delayed(_handover);
    }
    return p.whole || p.ended ? 0 : p.length;
  }

  /// Up to [want] bytes at [at] from what the fetch has written, waiting for
  /// them while it runs; null once the song is whole (read the file then).
  Future<Uint8List?> _fromFetch(String videoId, FetchProgress p, int generation,
      int at, int want, bool Function() disconnected) async {
    var lastWritten = p.written;
    var lastProgressAt = DateTime.now();
    while (true) {
      if (disconnected()) {
        throw const FileSystemException('client disconnected');
      }
      if (p.generation != generation) {
        throw const FileSystemException('the fetch started over in another format');
      }
      if (p.whole) return null;
      if (p.written > at) return p.read(at, math.min(want, p.written - at));
      if (p.ended) {
        await Future<void>.delayed(_handover);
        throw const FileSystemException('the fetch stopped');
      }
      if (p.written != lastWritten) {
        lastWritten = p.written;
        lastProgressAt = DateTime.now();
      } else if (DateTime.now().difference(lastProgressAt) > _stallTimeout) {
        throw const FileSystemException('the fetch stalled');
      }
      await p.waitForChange(_waitTick);
    }
  }
}
