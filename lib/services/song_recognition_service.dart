// lib/services/song_recognition_service.dart
//
// Shazam-style song recognition, as in other YouTube Music clients. It
// captures a few seconds of microphone audio, resamples it to 16 kHz mono,
// builds a Shazam signature with the pure-Dart [generateAudioFingerprint] and
// POSTs it to the public amp.shazam.com discovery endpoint. No paid
// fingerprint service or API key is needed.
//
// Recording and fingerprinting run off the UI isolate (`compute`) so the
// listening animation stays smooth.

import 'dart:io' show Platform;
import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:record/record.dart';
import 'package:auvy/services/http_pool.dart';
import 'package:auvy/services/listening_policy.dart';

import 'package:auvy/logic/recognition/audio_fingerprint.dart';

/// Microphone capture parameters. 44.1 kHz mono is universally supported by
/// Android mics; it is resampled to 16 kHz, which is what the signature format wants.
const int _recordingSampleRate = 44100;

/// Listening window. 12 s gives the fingerprint enough peaks for a solid match.
const Duration _recordDuration = Duration(seconds: 12);

/// Progressive query checkpoints (seconds of captured audio). A fingerprint is
/// made and queried at each and stop on the first confident match — fast for clear audio,
/// with escalating attempts for harder cases.
const List<int> _checkpointsSec = [4, 7, 10, 12];

/// Phases surfaced to the UI while [SongRecognitionService.recognize] runs.
enum RecognitionPhase { requestingPermission, listening, processing, querying }

/// Result of a recognition attempt.
enum RecognitionState { success, noMatch, error }

class SongRecognitionResult {
  final String trackId;
  final String title;
  final String artist;
  final String? album;
  final String? coverArtUrl;
  final String? coverArtHqUrl;
  final String? genre;
  final String? releaseDate;
  final String? label;
  final String? shazamUrl;
  final String? appleMusicUrl;
  final String? spotifyUrl;
  final String? isrc;
  final String? youtubeVideoId;

  const SongRecognitionResult({
    required this.trackId,
    required this.title,
    required this.artist,
    this.album,
    this.coverArtUrl,
    this.coverArtHqUrl,
    this.genre,
    this.releaseDate,
    this.label,
    this.shazamUrl,
    this.appleMusicUrl,
    this.spotifyUrl,
    this.isrc,
    this.youtubeVideoId,
  });

  /// Best artwork available (HQ preferred).
  String? get bestCoverArt => coverArtHqUrl ?? coverArtUrl;

  /// A query string suitable for feeding Auvy's YouTube Music search.
  String get searchQuery => '$title $artist'.trim();
}

/// A recognition attempt outcome — a small tagged union so the UI can branch
/// cleanly without exceptions for the "expected" no-match path.
class RecognitionOutcome {
  final RecognitionState state;
  final SongRecognitionResult? result;
  final String? message;

  const RecognitionOutcome._(this.state, {this.result, this.message});

  factory RecognitionOutcome.success(SongRecognitionResult r) =>
      RecognitionOutcome._(RecognitionState.success, result: r);
  factory RecognitionOutcome.noMatch([String? message]) =>
      RecognitionOutcome._(RecognitionState.noMatch,
          message: message ?? 'No match found. Try again with clearer audio.');
  factory RecognitionOutcome.error(String message) =>
      RecognitionOutcome._(RecognitionState.error, message: message);

  bool get isSuccess => state == RecognitionState.success;

  /// A real failure, as opposed to a clean "nothing matched". The two deserve
  /// different words in front of the user.
  bool get isError => state == RecognitionState.error;
}

/// Runs on a background isolate: resample 44.1 kHz → 16 kHz then fingerprint.
String _fingerprintIsolate(Uint8List pcm44k) {
  final pcm16k = resamplePcm16(pcm44k, _recordingSampleRate, 16000);
  return generateAudioFingerprint(pcm16k);
}

class SongRecognitionService {
  static const String _tag = 'SongRecognition';

  // One consistent client string, not a rotation of spoofed ones. Rotating user
  // agents and sending random coordinates to look like many users would be
  // evading the service's rate limits, which Auvy doesn't do. A plausible
  // Android string is used because the endpoint rejects clients it doesn't
  // recognise. If the endpoint rate-limits Auvy, accept the limit. Don't
  // reintroduce rotation or fake coordinates.
  static const String _userAgent =
      'Dalvik/2.1.0 (Linux; U; Android 13; Pixel 7 Build/TQ3A.230805.001)';

  /// Created on first use: identifying captured PCM (the tile) never records,
  /// and each recorder registers a native instance until disposed.
  AudioRecorder? _rec;
  AudioRecorder get _recorder => _rec ??= AudioRecorder();
  final Random _random = Random.secure();
  bool _cancelled = false;

  /// How loud the microphone is right now, 0..1 (-55 to -15 dBFS), for
  /// the sheet's meter. Computed from the samples this service already
  /// receives, so the meter shows the real signal; null until the first chunk
  /// arrives, and again once the mic closes.
  final ValueNotifier<double?> level = ValueNotifier<double?>(null);
  bool _disposed = false;

  /// The mic can still deliver (or close) after the sheet disposed this
  /// service; a disposed notifier throws on write.
  void _setLevel(double? v) {
    if (!_disposed) level.value = v;
  }

  /// [level] of one chunk of 16-bit mono PCM: RMS of every 4th sample, as dBFS
  /// mapped linearly from -55 (quiet, 0) to -15 (loud, 1). Music reaching a
  /// phone across a room sits around -40 to -25 dBFS, which this puts in the
  /// meter's middle; on a 0 dBFS top it barely lifted the bars.
  @visibleForTesting
  static double levelOf(Uint8List chunk) {
    final samples = chunk.lengthInBytes ~/ 2;
    if (samples == 0) return 0;
    final view = ByteData.sublistView(chunk);
    var sum = 0.0;
    var n = 0;
    for (var i = 0; i < samples; i += 4) {
      final s = view.getInt16(i * 2, Endian.little) / 32768.0;
      sum += s * s;
      n++;
    }
    final rms = sqrt(sum / n);
    if (rms <= 0) return 0;
    final db = 20 * log(rms) / ln10;
    return ((db + 55) / 40).clamp(0.0, 1.0);
  }

  /// Whether microphone permission is (already) granted. `AudioRecorder`
  /// requests it if needed when [recognize] starts.
  Future<bool> hasPermission() => _recorder.hasPermission();

  /// Windows hands a blocked microphone over silently rather than refusing,
  /// so a failed capture there names the switch that blocks it.
  static String get _desktopMicHint => Platform.isWindows
      ? ' If it keeps happening, check that microphone access is on for apps in '
          'Settings → Privacy & security → Microphone.'
      : '';

  /// Identifies audio captured elsewhere (the "capture app audio" mode, which
  /// reads this device's playback instead of the microphone). Shares the query path
  /// with [recognize]; only the PCM source differs.
  ///
  /// [pcm] must be 16-bit mono little-endian at [_recordingSampleRate]. A capture
  /// arrives complete, so there's one fingerprint and one query, no progressive
  /// checkpoints.
  Future<RecognitionOutcome> recognizeFromPcm(
    Uint8List pcm, {
    void Function(RecognitionPhase)? onPhase,
  }) async {
    if (_disposed) return RecognitionOutcome.error('Cancelled.');
    _cancelled = false;
    try {
      if (pcm.length < _recordingSampleRate) {
        return RecognitionOutcome.error('Not enough audio was captured.');
      }
      onPhase?.call(RecognitionPhase.processing);
      final signature = await compute(_fingerprintIsolate, pcm);
      if (_cancelled) return RecognitionOutcome.error('Cancelled.');

      final sampleDurationMs =
          ((pcm.length ~/ 2) * 1000 / _recordingSampleRate).round();
      onPhase?.call(RecognitionPhase.querying);
      final outcome = await _queryFingerprintService(signature, sampleDurationMs);
      // Same reasoning as in [recognize]: a cancel during the network round-trip
      // must not surface a result afterwards.
      if (_cancelled) return RecognitionOutcome.error('Cancelled.');
      return outcome;
    } catch (e) {
      print('[$_tag] recognizeFromPcm failed: $e');
      return RecognitionOutcome.error('Recognition failed. Please try again.');
    }
  }

  void Function()? _activeWake;

  /// Cancels an in-flight recognition (stops recording early and wakes any
  /// pending buffer waiter immediately instead of blocking for the timeout).
  Future<void> cancel() async {
    _cancelled = true;
    _activeWake?.call();
    try {
      final rec = _rec;
      if (rec != null && await rec.isRecording()) await rec.stop();
    } catch (_) {}
  }

  Future<void> dispose() async {
    _disposed = true;
    _cancelled = true;
    _activeWake?.call();
    _activeWake = null;
    level.dispose();
    final rec = _rec;
    _rec = null;
    try {
      await rec?.dispose();
    } catch (_) {}
  }

  /// Progressive recognition: it keeps ONE mic stream open and fingerprints +
  /// queries Shazam at growing checkpoints ([_checkpointsSec]), returning the
  /// instant Shazam is confident. Clear audio matches in ~4 s (fast); hard
  /// audio gets up to 4 escalating attempts on more data (accurate). [onPhase]
  /// reports progress. Never throws on the common paths — returns a
  /// [RecognitionOutcome] describing success / no-match / error.
  Future<RecognitionOutcome> recognize(
      {void Function(RecognitionPhase)? onPhase}) async {
    if (_disposed) return RecognitionOutcome.error('Cancelled.');
    _cancelled = false;
    StreamSubscription<Uint8List>? sub;

    try {
      onPhase?.call(RecognitionPhase.requestingPermission);
      if (!await _recorder.hasPermission()) {
        return RecognitionOutcome.error(
            'Auvy can\'t use the microphone. Turn it on for Auvy in Settings, then try again.');
      }
      if (_disposed || _cancelled) return RecognitionOutcome.error('Cancelled.');

      onPhase?.call(RecognitionPhase.listening);
      final stream = await _recorder.startStream(const RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: _recordingSampleRate,
        numChannels: 1,
        // Mic tuning off: the raw signal is wanted, not voice-optimised audio.
        autoGain: false,
        echoCancel: false,
        noiseSuppress: false,
        // Always the phone's own microphone. With Bluetooth headphones on, the
        // default opened their call link and recorded through the headset mic:
        // narrowband call audio from a mic meant for a voice, and the
        // headphones dropped into call mode. Music output stays on them (A2DP).
        androidConfig: AndroidRecordConfig(manageBluetooth: false),
        // Never take audio focus. record 7's default (`pause`) requests full
        // focus on Android, which PAUSES whatever is playing: the song to be
        // identified would go silent and the attempt hear nothing.
        audioInterruption: AudioInterruptionMode.none,
        iosConfig: IosRecordConfig(categoryOptions: [
          IosAudioCategoryOption.defaultToSpeaker,
          IosAudioCategoryOption.allowBluetoothA2DP,
        ]),
      ));

      final builder = BytesBuilder(copy: true);
      var streamDone = false;
      Object? streamError;
      Completer<void>? waiter;
      var waitTargetBytes = 0;

      void wake() {
        if (waiter != null && !waiter.isCompleted) waiter.complete();
      }
      _activeWake = wake;

      sub = stream.listen(
        (chunk) {
          builder.add(chunk);
          _setLevel(levelOf(chunk));
          if (builder.length >= waitTargetBytes) wake();
        },
        onError: (Object e) {
          streamError = e;
          streamDone = true;
          wake();
        },
        onDone: () {
          streamDone = true;
          wake();
        },
        cancelOnError: true,
      );

      var lastOutcome = RecognitionOutcome.noMatch();
      var lastQueryMs = 0;

      for (var i = 0; i < _checkpointsSec.length; i++) {
        if (_cancelled) return RecognitionOutcome.error('Cancelled.');
        final targetBytes =
            _recordingSampleRate * 2 * _checkpointsSec[i]; // 16-bit mono

        // Wait until enough audio has arrived (or the stream ends / stalls).
        var timedOut = false;
        if (builder.length < targetBytes && !streamDone) {
          waitTargetBytes = targetBytes;
          waiter = Completer<void>();
          await waiter.future.timeout(
              _recordDuration + const Duration(seconds: 3),
              // Log a microphone that delivered nothing, so it isn't mistaken for "song not
              // recognised".
              onTimeout: () => timedOut = true);
          if (timedOut) {
            print('WARN: waited for ${targetBytes ~/ 1024}KB of audio and got '
                '${builder.length ~/ 1024}KB — the mic stream stalled; '
                'continuing with a short sample');
          }
          waiter = null;
        }

        if (streamError != null) {
          // The user-facing string stays friendly; the real one is worth
          // recording, because "Microphone error" covers a denied permission,
          // a device already recording, and a codec refusal alike.
          print('WARN: mic stream failed: $streamError');
          return RecognitionOutcome.error('Microphone error. Try again.$_desktopMicHint');
        }
        if (_cancelled) return RecognitionOutcome.error('Cancelled.');

        final snapshot = builder.toBytes();
        if (snapshot.length < _recordingSampleRate * 2) {
          if (streamDone || timedOut) {
            return RecognitionOutcome.error('Not enough audio was captured.$_desktopMicHint');
          }
          continue; // keep listening
        }

        onPhase?.call(RecognitionPhase.processing);

        final signature = await compute(_fingerprintIsolate, snapshot);
        final sampleDurationMs =
            ((snapshot.length ~/ 2) * 1000 / _recordingSampleRate).round();

        // Space queries ≥1 s apart so escalating attempts don't trip Shazam's
        // rate limiter.
        final since = DateTime.now().millisecondsSinceEpoch - lastQueryMs;
        if (since < 1000) {
          await Future<void>.delayed(Duration(milliseconds: 1000 - since));
        }
        if (_cancelled) return RecognitionOutcome.error('Cancelled.');

        onPhase?.call(RecognitionPhase.querying);
        lastQueryMs = DateTime.now().millisecondsSinceEpoch;
        final outcome = await _queryFingerprintService(signature, sampleDurationMs);
        // Check again after the await: cancel() can't abort an HTTP request already in
        // flight, and a result for a recognition the user dismissed must not be shown.
        if (_cancelled) return RecognitionOutcome.error('Cancelled.');
        if (outcome.isSuccess) return outcome;
        lastOutcome = outcome;

        // Do not keep hammering Shazam after an explicit error (e.g. HTTP 429
        // rate-limit or 5xx/offline error), and do not keep retrying on a
        // stalled or ended mic stream.
        if (outcome.state == RecognitionState.error || streamDone || timedOut) {
          break;
        }
        onPhase?.call(RecognitionPhase.listening); // keep the animation alive
      }
      return lastOutcome;
    } catch (e) {
      print('[$_tag] recognize failed: $e');
      return RecognitionOutcome.error('Recognition failed. Please try again.');
    } finally {
      _activeWake = null;
      await sub?.cancel();
      // The mic is closing: no reading, so the meter goes away rather than
      // freezing on the last level.
      _setLevel(null);
      try {
        final rec = _rec;
        if (rec != null && await rec.isRecording()) await rec.stop();
      } catch (_) {}
    }
  }
  Future<RecognitionOutcome> _queryFingerprintService(
      String signature, int sampleDurationMs) async {
    if (ListeningPolicy.offlineMode) {
      return RecognitionOutcome.error(
          'Offline mode is on. Turn it off to identify songs.');
    }
    final uuid1 = _uuidV4().toUpperCase();
    final uuid2 = _uuidV4();
    final timestamp = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    // No location is sent: Auvy has no location permission and the endpoint doesn't
    // require one. The timezone is the device's real one, a coarse value the request
    // format expects.
    final body = jsonEncode({
      'signature': {
        'samplems': sampleDurationMs,
        'timestamp': timestamp,
        'uri': signature,
      },
      'timestamp': timestamp,
      'timezone': DateTime.now().timeZoneName,
    });

    final uri = Uri.parse(
      'https://amp.shazam.com/discovery/v5/en/US/android/-/tag/$uuid1/$uuid2',
    ).replace(queryParameters: {
      'sync': 'true',
      'webv3': 'true',
      'sampling': 'true',
      'connected': '',
      'shazamapiversion': 'v3',
      'sharehub': 'true',
      'video': 'v3',
    });

    try {
      final response = await HttpPool()
          .getClient()
          .post(
            uri,
            headers: {
              'User-Agent': _userAgent,
              'Content-Language': 'en_US',
              'Content-Type': 'application/json',
            },
            body: body,
          )
          .timeout(const Duration(seconds: 30));

      if (response.statusCode != 200) {
        print('[$_tag] Shazam HTTP ${response.statusCode}');
        switch (response.statusCode) {
          case 429:
            return RecognitionOutcome.error(
                'Too many requests — wait a moment and try again.');
          case 404:
            return RecognitionOutcome.noMatch();
          default:
            if (response.statusCode >= 500) {
              return RecognitionOutcome.error(
                  'Shazam service temporarily unavailable.');
            }
            return RecognitionOutcome.error(
                'Recognition failed (error ${response.statusCode}).');
        }
      }

      final json = jsonDecode(response.body) as Map<String, dynamic>;
      final result = _parseResult(json);
      return result == null
          ? RecognitionOutcome.noMatch()
          : RecognitionOutcome.success(result);
    } on TimeoutException {
      return RecognitionOutcome.error('Recognition timed out.');
    } catch (e) {
      print('[$_tag] Shazam query failed: $e');
      return RecognitionOutcome.error('Recognition failed. Please try again.');
    }
  }

  SongRecognitionResult? _parseResult(Map<String, dynamic> json) {
    final track = json['track'] as Map<String, dynamic>?;
    if (track == null) return null;

    final sections = (track['sections'] as List?) ?? const [];
    Map<String, dynamic>? sectionByType(String type) {
      for (final s in sections) {
        if (s is Map && s['type'] == type) return Map<String, dynamic>.from(s);
      }
      return null;
    }

    String? metaText(Map<String, dynamic>? section, String title) {
      final meta = (section?['metadata'] as List?) ?? const [];
      for (final m in meta) {
        if (m is Map && m['title'] == title) return m['text'] as String?;
      }
      return null;
    }

    final songSection = sectionByType('SONG');
    final album = metaText(songSection, 'Album');
    final label = metaText(songSection, 'Label');
    final releaseDate = metaText(songSection, 'Released');

    final hub = track['hub'] as Map<String, dynamic>?;
    final options = (hub?['options'] as List?) ?? const [];
    final providers = (hub?['providers'] as List?) ?? const [];

    String? firstActionUri(Map source) {
      final actions = (source['actions'] as List?) ?? const [];
      for (final a in actions) {
        if (a is Map && a['uri'] is String) return a['uri'] as String;
      }
      return null;
    }

    String? appleMusicUrl;
    String? youtubeUri;
    for (final o in options) {
      if (o is! Map) continue;
      final provider = (o['providername'] as String?)?.toLowerCase() ?? '';
      final type = (o['type'] as String?)?.toLowerCase() ?? '';
      if (appleMusicUrl == null && provider.contains('apple')) {
        appleMusicUrl = firstActionUri(o);
      }
      if (youtubeUri == null && type.contains('video')) {
        youtubeUri = firstActionUri(o);
      }
    }

    String? spotifyUrl;
    for (final p in providers) {
      if (p is! Map) continue;
      final caption = (p['caption'] as String?)?.toLowerCase() ?? '';
      if (caption.contains('spotify')) {
        spotifyUrl = firstActionUri(p);
        break;
      }
    }

    final images = track['images'] as Map<String, dynamic>?;
    final genres = track['genres'] as Map<String, dynamic>?;

    return SongRecognitionResult(
      trackId: (track['key'] as String?) ?? (json['tagid'] as String?) ?? '',
      title: (track['title'] as String?) ?? '',
      artist: (track['subtitle'] as String?) ?? '',
      album: album,
      coverArtUrl: images?['coverart'] as String?,
      coverArtHqUrl: images?['coverarthq'] as String?,
      genre: genres?['primary'] as String?,
      releaseDate: releaseDate,
      label: label,
      shazamUrl: track['url'] as String?,
      appleMusicUrl: appleMusicUrl,
      spotifyUrl: spotifyUrl,
      isrc: track['isrc'] as String?,
      youtubeVideoId: _extractVideoId(youtubeUri),
    );
  }

  static final RegExp _videoIdRe = RegExp(r'^[A-Za-z0-9_-]{11}$');

  String? _extractVideoId(String? uri) {
    if (uri == null || uri.isEmpty) return null;
    final parsed = Uri.tryParse(uri);
    if (parsed != null) {
      final v = parsed.queryParameters['v'];
      if (v != null && _videoIdRe.hasMatch(v)) return v;
      final host = parsed.host.toLowerCase();
      if ((host == 'youtu.be' || host == 'www.youtu.be') &&
          parsed.pathSegments.isNotEmpty) {
        final seg = parsed.pathSegments.first;
        if (_videoIdRe.hasMatch(seg)) return seg;
      }
      if (parsed.pathSegments.isNotEmpty) {
        final last = parsed.pathSegments.last;
        if (_videoIdRe.hasMatch(last)) return last;
      }
    }
    return null;
  }

  String _uuidV4() {
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40; // version 4
    bytes[8] = (bytes[8] & 0x3f) | 0x80; // variant
    String hex(int b) => b.toRadixString(16).padLeft(2, '0');
    final s = bytes.map(hex).join();
    return '${s.substring(0, 8)}-${s.substring(8, 12)}-${s.substring(12, 16)}'
        '-${s.substring(16, 20)}-${s.substring(20)}';
  }
}
