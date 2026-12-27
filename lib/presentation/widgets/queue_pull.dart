import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import 'package:auvy/services/performance_monitor.dart';

/// Flow's queue pull-up (`QueuePullUpState` / `QueuePullUpSheet` in
/// Flow-Tube/Flow): the queue is a sheet inside the player, not a separate
/// modal. Its top rests [hiddenY] below the player's top while closed and at
/// 0 when open; an upward drag on the player pulls it up with the finger.
///
/// [offset] is the sheet's top as a share of [hiddenY]: 1 hidden, 0 open.
/// Unlike Flow's, it also rests half open ([half]): the queue button opens
/// it there, and pulling up takes it to full height. While it is below full
/// height its list is held ([locked]) and drags on it move the sheet.
class QueuePull {
  QueuePull(TickerProvider vsync)
      : offset = AnimationController.unbounded(vsync: vsync, value: 1.0);

  final AnimationController offset;

  /// Whether the sheet is on screen (mounted). False again once it has
  /// settled hidden.
  final ValueNotifier<bool> shown = ValueNotifier(false);

  /// Whether the queue list is held still (the sheet rests below full height).
  final ValueNotifier<bool> locked = ValueNotifier(true);

  /// The half-open resting place, as an [offset]. Leaves just over half of
  /// the player visible above the sheet so the artwork and controls stay clear.
  static const double half = 0.54;

  /// The travel in pixels: the player's height (set by the host each layout).
  double hiddenY = 800;

  /// How far open, 0..1 (Flow's fraction()).
  double get fraction => (1 - offset.value).clamp(0.0, 1.0);

  // Flow: spring(DampingRatioNoBouncy, StiffnessMediumLow).
  static final SpringDescription _spring =
      SpringDescription.withDampingRatio(mass: 1, stiffness: 400, ratio: 1.0);

  void open() => animateTo(half);
  void close() => animateTo(1);

  /// Flow's claim(): the finger has taken the sheet.
  void claim() {
    offset.stop();
    shown.value = true;
  }

  /// Moves the sheet by [dy] pixels (down positive).
  void dragBy(double dy) {
    if (!shown.value) shown.value = true;
    offset.stop();
    offset.value = (offset.value + dy / hiddenY).clamp(0.0, 1.0);
  }

  /// Springs to [target] (0 open, 1 hidden) carrying [velocityPx] (px/s, down
  /// positive).
  void animateTo(double target, [double velocityPx = 0]) {
    target = target.clamp(0.0, 1.0);
    if (target < 1) shown.value = true;
    // Diagnostics only (a no-op unless they're on): one frame summary per move.
    PerformanceMonitor.instance.markMotion(
        target >= 1 ? 'queue close' : (target > 0 ? 'queue half' : 'queue full'),
        const Duration(milliseconds: 450));
    offset.stop();
    final sim = SpringSimulation(_spring, offset.value, target, velocityPx / hiddenY,
        tolerance: const Tolerance(distance: 0.0005, velocity: 0.005));
    offset.animateWith(sim).whenCompleteOrCancel(() {
      if (target >= 1 && offset.value >= 0.999) {
        offset.value = 1.0;
        shown.value = false;
      }
      locked.value = offset.value > 0.001;
    });
  }

  /// Flow's settle(velocity, totalDrag), over three resting places (full,
  /// half, hidden): a fling past 520 px/s up or 450 px/s down, or a drag past
  /// 5 % of the travel (between 14 and 56 dp), goes to the next place that
  /// way; otherwise to the nearest.
  void settle(double velocity, [double totalDrag = 0]) {
    final threshold = (hiddenY * 0.05).clamp(14.0, 56.0);
    final o = offset.value;
    double above() => o > half + 0.01 ? half : 0;
    double below() => o < half - 0.01 ? half : 1;
    final double target;
    if (velocity < -520 || totalDrag < -threshold) {
      target = above();
    } else if (velocity > 450 || totalDrag > threshold) {
      target = below();
    } else {
      target = [0.0, half, 1.0].reduce((a, b) => (o - a).abs() <= (o - b).abs() ? a : b);
    }
    animateTo(target, velocity);
  }

  // A drag that starts on the player above a part-open sheet (the scrim):
  // down follows the finger and puts the queue away, up opens it further,
  // the reverse of the pull that opened it.
  double _scrimDrag = 0;
  bool _scrimDragging = false;

  void scrimDragStart() {
    _scrimDragging = true;
    _scrimDrag = 0;
    claim();
  }

  void scrimDragUpdate(double dy) {
    _scrimDrag += dy;
    dragBy(dy);
  }

  void scrimDragEnd(double velocity) {
    final d = _scrimDrag;
    _scrimDragging = false;
    _scrimDrag = 0;
    settle(velocity, d);
  }

  void scrimDragCancel() {
    if (!_scrimDragging) return;
    scrimDragEnd(0);
  }

  void dispose() {
    offset.dispose();
    shown.dispose();
    locked.dispose();
  }
}

/// Draws the queue sheet at the pull's offset (Flow's QueuePullUpSheet): its
/// top corners round from 28 dp to square as it opens, with a shadow growing
/// to 18 dp. Mounted only while it is on screen.
class QueuePullSheet extends StatelessWidget {
  const QueuePullSheet({super.key, required this.pull, required this.child});

  final QueuePull pull;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      pull.hiddenY = constraints.maxHeight;
      return ValueListenableBuilder<bool>(
        valueListenable: pull.shown,
        builder: (context, shown, _) {
          if (!shown) return const SizedBox.shrink();
          return AnimatedBuilder(
            animation: pull.offset,
            // Built once; only its position, corners and shadow change.
            // A Material of its own: outside a modal there is none above it,
            // and text without one draws with the debug underline.
            child: RepaintBoundary(child: Material(type: MaterialType.transparency, child: child)),
            builder: (context, child) {
              final f = pull.fraction;
              final radius = 28.0 * (1 - f);
              final sheetTop = pull.offset.value.clamp(0.0, 1.0) * pull.hiddenY;
              final showScrim = sheetTop > 1 && f > 0.02;
              return Stack(children: [
                // Always keep both Positioned slots in the Stack with stable
                // keys so toggling the scrim across f=0.02 or sheetTop<=1
                // NEVER shifts child indices or remounts QueueSheet mid-drag!
                Positioned(
                  key: const ValueKey('queue_pull_scrim'),
                  left: 0,
                  right: 0,
                  top: 0,
                  height: showScrim ? sheetTop : 0,
                  child: IgnorePointer(
                    ignoring: !showScrim,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: pull.close,
                      onVerticalDragStart: (_) => pull.scrimDragStart(),
                      onVerticalDragUpdate: (d) => pull.scrimDragUpdate(d.primaryDelta ?? 0),
                      onVerticalDragEnd: (d) => pull.scrimDragEnd(d.primaryVelocity ?? 0),
                      onVerticalDragCancel: pull.scrimDragCancel,
                      child: ColoredBox(
                        color: showScrim
                            ? Colors.black.withValues(alpha: (0.28 * f).clamp(0.0, 0.28))
                            : Colors.transparent,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  key: const ValueKey('queue_pull_sheet'),
                  left: 0,
                  right: 0,
                  top: sheetTop,
                  height: constraints.maxHeight,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.vertical(top: Radius.circular(radius)),
                      boxShadow: f <= 0.01
                          ? null
                          : [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.35),
                                blurRadius: 18 * f,
                              ),
                            ],
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.vertical(top: Radius.circular(radius)),
                      child: child,
                    ),
                  ),
                ),
              ]);
            },
          );
        },
      );
    });
  }
}
