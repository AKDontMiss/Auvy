/// Where the playhead is now, from readings that can be late but never early.
///
/// Android's player (media3, dynamic scheduling on by default) sleeps between
/// audio buffer refills and refreshes the position it reports only then: in
/// one measurement the reading stood still for about 270 ms and then leapt
/// about 220 ms, at any speed. A single reading is therefore up to that much
/// behind, by a different amount each time, and never ahead. The freshest of
/// several recent readings, each projected forward at the playback speed, is
/// the best estimate; with readings 10 times a second it is typically within
/// about 10 ms of the truth.
///
/// Times are any one monotonic millisecond clock, the caller's choice.
class PlayheadEstimator {
  PlayheadEstimator({this.windowMs = 3000, this.resetBelowMs = 600});

  /// How long a reading counts. Long enough to hold several refreshes,
  /// short enough that a small move backwards ages out quickly.
  final int windowMs;

  /// A reading this far below the estimate is a real move backwards (a seek),
  /// not a late reading: comfortably more than any refresh gap measured.
  final int resetBelowMs;

  final List<(int, double)> _readings = [];
  double _speed = 1.0;

  bool get hasEstimate => _readings.isNotEmpty;

  /// Forgets every reading: a pause, a resume, a track change or a seek, where
  /// projecting older readings forward would be wrong.
  void clear() => _readings.clear();

  /// A reading of [positionMs] taken at [atMs] while playing at [speed].
  void add(int atMs, int positionMs, double speed) {
    if ((speed - _speed).abs() > 1e-6) _rebase(atMs, speed);
    final estimate = estimateAt(atMs);
    if (estimate != null && estimate - positionMs > resetBelowMs) {
      _readings.clear();
    }
    _readings.add((atMs, positionMs.toDouble()));
    _readings.removeWhere((r) => atMs - r.$1 > windowMs);
  }

  /// The best estimate of the playhead at [atMs], or null without readings.
  double? estimateAt(int atMs) {
    if (_readings.isEmpty) return null;
    var best = double.negativeInfinity;
    for (final (at, position) in _readings) {
      final projected = position + (atMs - at) * _speed;
      if (projected > best) best = projected;
    }
    return best;
  }

  /// The speed changed (seen at [atMs]): everything so far is folded into one
  /// reading at that instant, projected at the old speed, so it continues at
  /// the new one instead of being re-projected across the change.
  void _rebase(int atMs, double newSpeed) {
    final estimate = estimateAt(atMs);
    _readings.clear();
    if (estimate != null) _readings.add((atMs, estimate));
    _speed = newSpeed;
  }
}
