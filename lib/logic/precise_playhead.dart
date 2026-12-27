import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;

import 'package:auvy/core/native_audio_engine.dart';
import 'package:auvy/logic/playhead_estimator.dart';

/// Where the song really is, to within a couple of milliseconds, for what has
/// to keep time with the music (the lyrics' fill and the line that is lit).
///
/// Android's reported position moves in steps of about 270 ms (media3 1.11
/// refreshes it only when the player wakes to fill its buffer), and the app
/// samples it twice a second, so anything drawn from those samples runs
/// behind the music by a varying amount. Here the playhead is read on demand
/// ten times a second (NativeAudioEngine.positionNow) into a PlayheadEstimator
/// (the freshest reading of the last three seconds, projected), as Listen
/// Together does. Measured there: 1-2 ms mean error.
///
/// Read only while something holds it ([acquire]/[release]), so it costs
/// nothing with the lyrics closed. Other platforms report a smooth position
/// and get null from [nowMs], which tells callers to use their own.
class PrecisePlayhead {
  PrecisePlayhead._();
  static final PrecisePlayhead instance = PrecisePlayhead._();

  final PlayheadEstimator _estimator = PlayheadEstimator();
  Timer? _poll;
  int _holders = 0;
  bool _reading = false;
  int _resetGen = 0;
  String? _songId;

  void acquire() {
    if (!Platform.isAndroid) return;
    _holders++;
    _poll ??= Timer.periodic(const Duration(milliseconds: 100), (_) => _read());
    _read();
  }

  void release() {
    if (!Platform.isAndroid || _holders == 0) return;
    _holders--;
    if (_holders == 0) {
      _poll?.cancel();
      _poll = null;
      _estimator.clear();
    }
  }

  /// The playhead now, in ms of the song, or null when there is no fresh
  /// estimate (paused, loading, another platform).
  int? nowMs() {
    if (!_estimator.hasEstimate) return null;
    return _estimator.estimateAt(DateTime.now().millisecondsSinceEpoch)?.round();
  }

  /// Feed a player position tick on non-Android platforms (macOS, Windows, iOS)
  /// so lyrics widgets mounting mid-track inherit an accurate, continuous
  /// playhead instead of anchoring a stale position at DateTime.now().
  void notePosition(
    Duration position, {
    required bool isPlaying,
    required double speed,
    String? songId,
  }) {
    if (Platform.isAndroid) return;
    if (!isPlaying) {
      _estimator.clear();
      return;
    }
    if (songId != null && songId != _songId) {
      _estimator.clear();
      _songId = songId;
    }
    _estimator.add(
      DateTime.now().millisecondsSinceEpoch,
      position.inMilliseconds,
      speed <= 0 ? 1.0 : speed,
    );
  }

  /// A seek or a song change made here: the estimate starts over, read at once.
  void reset() {
    _resetGen++;
    _estimator.clear();
    _idleSkip = 0;
  }

  /// Ticks still to skip: paused, it is asked once a second rather than ten
  /// times (a reading of "playing" again resumes the full rate).
  int _idleSkip = 0;

  Future<void> _read() async {
    if (_reading) return;
    // Not in front (screen off, another app): nothing is drawn from this, so
    // the native call and the wake-up are saved; a resume starts afresh.
    final life = WidgetsBinding.instance.lifecycleState;
    if (life != null && life != AppLifecycleState.resumed) {
      _estimator.clear();
      return;
    }
    if (_idleSkip > 0) {
      _idleSkip--;
      return;
    }
    _reading = true;
    final gen = _resetGen;
    try {
      final before = DateTime.now().millisecondsSinceEpoch;
      final r = await NativeAudioEngine.positionNow();
      if (_holders == 0) return;
      if (gen != _resetGen) return;
      final after = DateTime.now().millisecondsSinceEpoch;
      // Projected across a pause or a load, older readings would overshoot.
      if (r == null || r['isPlaying'] != true) {
        _estimator.clear();
        _idleSkip = 9;
        return;
      }
      final song = r['videoId'] as String?;
      if (song != _songId) {
        _estimator.clear();
        _songId = song;
      }
      _estimator.add((before + after) ~/ 2, (r['positionMs'] as num).toInt(),
          (r['speed'] as num?)?.toDouble() ?? 1.0);
    } finally {
      _reading = false;
    }
  }
}
