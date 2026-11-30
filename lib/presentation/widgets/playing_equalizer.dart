import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/presentation/widgets/visible_clock_hold.dart';
import 'package:auvy/providers/theme_provider.dart';

/// The three bars marking the song that's playing: the app's signature, the
/// same on the phones and the computer (DesktopLiveBars wraps this).
///
/// Paint-only by design; don't turn it back into animated widgets. Animating the
/// height of three Containers is a layout change every tick (which a
/// RepaintBoundary can't isolate), and it kept the app at ~125 fps and near 100%
/// CPU with a track loaded. A `CustomPaint` driven by `repaint:` skips rebuild and
/// layout and just draws three rounded rects.
class PlayingEqualizer extends ConsumerStatefulWidget {
  final double size;
  final Color? color;

  /// Whether the song is playing now (callers pass the player's state):
  /// paused, the bars rest at fixed heights and hold no clock.
  final bool playing;

  /// The box the bars fill: by default 15 wide and [size] + 4 tall, as the
  /// phones' rows lay out for.
  final Size? box;

  const PlayingEqualizer({
    super.key,
    this.size = 12,
    this.color,
    this.playing = true,
    this.box,
  });

  @override
  ConsumerState<PlayingEqualizer> createState() => _PlayingEqualizerState();
}

/// A Timer, not an AnimationController: a Ticker requests a frame every vsync (120
/// a second on a 120 Hz screen) for as long as a track is loaded. Stepping five
/// times a second reads as live and produces frames only when the value
/// changes. The timer is shared; see [_EqualizerClock].
class _PlayingEqualizerState extends ConsumerState<PlayingEqualizer>
    with VisibleClockHold {
  @override
  void acquireClock() => _EqualizerClock.instance.acquire();
  @override
  void releaseClock() => _EqualizerClock.instance.release();

  @override
  void initState() {
    super.initState();
    wantClock(widget.playing);
  }

  @override
  void didUpdateWidget(PlayingEqualizer oldWidget) {
    super.didUpdateWidget(oldWidget);
    wantClock(widget.playing);
  }

  @override
  Widget build(BuildContext context) {
    final Color themeColor = widget.color ?? ref.watch(themeProvider);
    // A fixed box, the tallest the bars can ever be: nothing inside can change
    // these bounds, so nothing above ever relayouts.
    return RepaintBoundary(
      child: CustomPaint(
        size: widget.box ?? Size(15, 4 + widget.size),
        painter: _EqualizerPainter(
          step: _EqualizerClock.instance.step,
          color: themeColor,
          playing: widget.playing,
        ),
      ),
    );
  }
}

class _EqualizerPainter extends CustomPainter {
  final ValueListenable<int> step;
  final Color color;
  final bool playing;

  _EqualizerPainter({
    required this.step,
    required this.color,
    required this.playing,
  }) : super(repaint: step); // repaint ONLY — no rebuild, no layout

  // Each bar's height at rest, and its own pace while moving: unequal paces
  // keep the three from moving as one.
  static const _rest = [0.55, 0.9, 0.7];
  static const _pace = [0.9, 1.27, 1.64];

  @override
  void paint(Canvas canvas, Size box) {
    final paint = Paint()..color = color;
    final gap = box.width * 0.18;
    final bar = (box.width - gap * 2) / 3;
    final s = step.value;
    for (var i = 0; i < 3; i++) {
      final h = playing ? 0.3 + 0.7 * math.sin(s * _pace[i] + i).abs() : _rest[i];
      final height = box.height * h;
      // Standing on the box's floor, as a level meter's bars do.
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(i * (bar + gap), box.height - height, bar, height),
          Radius.circular(bar / 2),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_EqualizerPainter old) =>
      old.color != color || old.playing != playing || old.step != step;
}

/// One clock for every equalizer on screen.
///
/// The playing song often shows in several places at once (a home shelf,
/// Quick Picks, the mosaic, rows kept loaded just off screen); a timer each
/// would mean a frame for each, about 25 a second on the home page, each a
/// whole-screen render. Shared, they all step in the same frame. Five steps a
/// second: a 60 fps animation takes a merely visible window from about 3% to
/// 11% of a core.
///
/// It also stops while the app isn't in the foreground, where nobody can see
/// it: the timers kept waking the app ~16 times a second each with the screen
/// off. It picks up again on return, from where it stopped.
class _EqualizerClock with WidgetsBindingObserver {
  _EqualizerClock._();
  static final _EqualizerClock instance = _EqualizerClock._();

  static const Duration _step = Duration(milliseconds: 200);

  /// Counts up while the clock runs; the painters turn it into heights.
  final ValueNotifier<int> step = ValueNotifier<int>(0);
  Timer? _timer;
  int _tick = 0;
  int _users = 0;
  bool _observing = false;
  bool _foreground = true;

  /// Whether the timer is running (for tests).
  @visibleForTesting
  static bool get running => instance._timer != null;

  void acquire() {
    _users++;
    if (!_observing) {
      _observing = true;
      WidgetsBinding.instance.addObserver(this);
      final s = WidgetsBinding.instance.lifecycleState;
      _foreground = s == null || s == AppLifecycleState.resumed;
    }
    _sync();
  }

  void release() {
    if (_users > 0) _users--;
    _sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _sync();
  }

  void _sync() {
    final want = _users > 0 && _foreground;
    if (want && _timer == null) {
      _timer = Timer.periodic(_step, (_) => step.value = ++_tick);
    } else if (!want && _timer != null) {
      _timer!.cancel();
      _timer = null;
    }
  }
}

/// Test access to the shared equalizer clock.
@visibleForTesting
bool get equalizerClockRunning => _EqualizerClock.running;
