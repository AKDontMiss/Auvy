import 'dart:async';

import 'package:auvy/core/native_audio_engine.dart';
import 'package:auvy/logic/playhead_estimator.dart';

/// Measures what a speed change does to the Android player's playhead: the
/// input Listen Together's drift loop corrects with.
///
/// Debug builds only (AUVY_DEBUG_LOG): offered in Settings beside the activity
/// log while a song plays, outside a Listen Together session (whose own speed
/// corrections would mix in). For about 35 s it steps the speed through 1.0,
/// 1.015, 1.0, 0.985, 1.0, 1.03, 1.0, reads the playhead 20 times a second
/// through [PlayheadEstimator] (raw readings move in ~270 ms stairs), and
/// compares the estimate with where the song should be given the speeds it
/// was told to play at. A step in that difference after a change is the
/// change moving the playhead; a ramp that settles is the change taking
/// effect late; a flat line is a player that does what it is told.
class SpeedProbe {
  SpeedProbe._();

  static const bool available = bool.fromEnvironment('AUVY_DEBUG_LOG');
  static bool _running = false;
  static bool get running => _running;

  static const List<(double, int)> _steps = [
    (1.0, 5000),
    (1.015, 5000),
    (1.0, 5000),
    (0.985, 5000),
    (1.0, 5000),
    (1.03, 5000),
    (1.0, 5000),
  ];

  /// Runs the probe with [setSpeed] (the player's own, so its state follows)
  /// and returns a one-line result. [restoreSpeed] is applied at the end.
  static Future<String> run(
      void Function(double) setSpeed, double restoreSpeed) async {
    if (_running) return 'already running';
    _running = true;
    try {
      final first = await NativeAudioEngine.positionNow();
      if (first == null) return 'no native player to probe';
      if (first['isPlaying'] != true) return 'play a song first';
      final songId = first['videoId'];
      print('probe: start — speed steps ${_steps.map((s) => s.$1).join(' → ')}, '
          '${_steps.first.$2} ms each, reading every 50 ms');

      final estimator = PlayheadEstimator();
      var lastAt = (first['atMs'] as num).toDouble();
      estimator.add(lastAt.round(), (first['positionMs'] as num).toInt(),
          (first['speed'] as num).toDouble());
      // Where the song should be, integrated from the commanded speeds.
      double? expected;
      var commanded = (first['speed'] as num).toDouble();
      String? abort;
      final perStep = <String>[];

      for (var i = 0; i < _steps.length && abort == null; i++) {
        final (speed, durationMs) = _steps[i];
        final before = await NativeAudioEngine.positionNow();
        if (before == null) {
          abort = 'player went away';
          break;
        }
        final changeAt = (before['atMs'] as num).toDouble();
        estimator.add(changeAt.round(), (before['positionMs'] as num).toInt(),
            (before['speed'] as num).toDouble());
        // Step 1 only warms the estimator up; the line starts from its estimate.
        if (expected != null) {
          expected += (changeAt - lastAt) * commanded;
        } else if (i > 0) {
          expected = estimator.estimateAt(changeAt.round());
        }
        lastAt = changeAt;
        setSpeed(speed);
        commanded = speed;

        final marks = <int>[100, 250, 500, 1000, 2000, 4000];
        final seen = <String>[];
        var low = double.infinity, high = double.negativeInfinity;
        while (true) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          final s = await NativeAudioEngine.positionNow();
          if (s == null) {
            abort = 'player went away';
            break;
          }
          if (s['isPlaying'] != true) {
            abort = 'playback stopped';
            break;
          }
          if (s['videoId'] != songId) {
            abort = 'the song changed';
            break;
          }
          final at = (s['atMs'] as num).toDouble();
          estimator.add(at.round(), (s['positionMs'] as num).toInt(),
              (s['speed'] as num).toDouble());
          final since = at - changeAt;
          if (expected == null) {
            // Warm-up step.
            lastAt = at;
            if (since >= durationMs) {
              print('probe: step 1 at ${speed}x: warm-up');
              break;
            }
            continue;
          }
          expected += (at - lastAt) * commanded;
          lastAt = at;
          final residual = estimator.estimateAt(at.round())! - expected;
          if (residual.abs() > 2000) {
            abort = 'the song was moved';
            break;
          }
          // The first second is the change landing; the rest is the steady line.
          if (since >= 1000) {
            if (residual < low) low = residual;
            if (residual > high) high = residual;
          }
          while (marks.isNotEmpty && since >= marks.first) {
            seen.add('+${marks.removeAt(0)}ms ${residual.toStringAsFixed(0)}');
          }
          if (since >= durationMs) {
            final line = 'step ${i + 1} at ${speed}x: residual ${seen.join(', ')}, '
                'end ${residual.toStringAsFixed(0)} ms; '
                'spread after the first second ${(high - low).toStringAsFixed(0)} ms';
            perStep.add(line);
            print('probe: $line');
            break;
          }
        }
      }

      final summary = abort != null ? 'stopped early: $abort' : 'done (${perStep.length} steps)';
      print('probe: $summary');
      return summary;
    } finally {
      try {
        setSpeed(restoreSpeed);
      } catch (_) {}
      _running = false;
    }
  }
}
