import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:auvy/providers/theme_provider.dart';

import 'package:auvy/presentation/widgets/dynamic_background.dart';
import 'package:auvy/presentation/widgets/snapshot_fade.dart';
import 'package:auvy/presentation/widgets/hydrv_transitions.dart' show HydrvMotion;

/// Flow's navigation motion (`FlowNavTransitions` in Flow-Tube/Flow), used
/// by every page and tab, ported from Flow's numbers.
///
///   enter     fadeIn  tween(250, FastOutSlowIn) + slideIn from +6 % width,
///             spring(DampingRatioNoBouncy, StiffnessMediumLow)
///   exit      fadeOut tween(200, FastOutLinearIn)
///   popEnter  fadeIn  tween(250, FastOutSlowIn)
///   popExit   fadeOut tween(200, FastOutLinearIn) + slideOut to +6 %, same spring
///
/// Flutter routes run on one clock per route, so each part is computed from
/// the elapsed time of that clock ([FlowMotion.duration] long, enough for the
/// spring to settle) rather than from separate animations.
///
/// The tabs use the same motion with a direction: the 6 % comes from the side
/// the new tab sits on in the bar (Flow's always comes from the right). The player and
/// the drag-to-close menus keep their own vertical motion.
class FlowMotion {
  const FlowMotion._();

  /// Settings → Appearance → "Reduce motion": fades only, no travel.
  static bool get reduce => HydrvMotion.reduceMotion;

  /// Long enough for the spring to settle (99.3 % at 350 ms).
  static const Duration duration = Duration(milliseconds: 350);
  static const double _ms = 350;

  static const double travel = 0.06;

  /// The colour pages fade to and from: the app's page colour, or black.
  static Color background(WidgetRef ref) => ref.watch(pureBlackProvider)
      ? Colors.black
      : AccentTones.of(ref.watch(themeProvider)).page;

  /// Whether a moving page is faded from a picture (see SnapshotFade).
  /// Off, each fading page is rendered offscreen every frame, which misses
  /// 120 Hz frames during a tab switch; on, a switch keeps to the budget.
  static const bool snapshotPages = true;
  static const double fadeInMs = 250;
  static const double fadeOutMs = 200;

  /// Compose's Spring.StiffnessMediumLow (400) at DampingRatioNoBouncy:
  /// critically damped, ω = √400 = 20 rad/s. Share of the way there after
  /// [ms] milliseconds.
  static double spring(double ms) {
    final t = ms / 1000 * 20;
    return 1 - (1 + t) * math.exp(-t);
  }

  static double fadeIn(double ms) =>
      Curves.fastOutSlowIn.transform((ms / fadeInMs).clamp(0.0, 1.0));

  static double fadeOut(double ms) =>
      1 - const Cubic(0.4, 0.0, 1.0, 1.0).transform((ms / fadeOutMs).clamp(0.0, 1.0));

  /// Milliseconds since a route's own move began, whichever way it runs.
  static double elapsed(Animation<double> a) =>
      a.status == AnimationStatus.reverse ? (1 - a.value) * _ms : a.value * _ms;
}

/// A page's part in a push or pop: [animation] is its own route's (enter /
/// popExit), [secondaryAnimation] the route above it (exit / popEnter).
///
/// [floor] paints the app's page colour under the page, as a Compose
/// destination draws its own surface: every Auvy page's scaffold is
/// transparent over the shared background, and without a floor the two pages
/// of a cross-fade would show through each other.
class FlowPageMotion extends ConsumerWidget {
  const FlowPageMotion({
    super.key,
    required this.animation,
    required this.secondaryAnimation,
    required this.child,
    this.floor = true,
  });

  final Animation<double> animation;
  final Animation<double> secondaryAnimation;
  final Widget child;
  final bool floor;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final page = RepaintBoundary(
        child: floor ? DynamicBackground(force: true, child: child) : child);
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final background = FlowMotion.background(ref);
    return AnimatedBuilder(
      animation: Listenable.merge([animation, secondaryAnimation]),
      child: page,
      builder: (context, child) {
        // This page's own route: it arrives (enter) or leaves (popExit) on
        // top of the page under it, so it fades from a picture.
        double alpha = 1;
        double dx = 0;
        final own = animation.status;
        if (own == AnimationStatus.forward) {
          final e = FlowMotion.elapsed(animation);
          alpha = FlowMotion.fadeIn(e);
          dx = FlowMotion.travel * (1 - FlowMotion.spring(e));
        } else if (own == AnimationStatus.reverse) {
          final e = FlowMotion.elapsed(animation);
          alpha = FlowMotion.fadeOut(e);
          dx = FlowMotion.travel * FlowMotion.spring(e);
        }
        // The route above it: this page is underneath, so its fade (exit /
        // popEnter) is the background colour laid over it, the same picture
        // as the page fading out over the background, without a capture.
        double shown = 1;
        final above = secondaryAnimation.status;
        if (above == AnimationStatus.forward) {
          shown = FlowMotion.fadeOut(FlowMotion.elapsed(secondaryAnimation));
        } else if (above == AnimationStatus.reverse) {
          shown = FlowMotion.fadeIn(FlowMotion.elapsed(secondaryAnimation));
        } else if (above == AnimationStatus.completed) {
          alpha = 0;
        }
        if (FlowMotion.reduce) dx = 0;
        final ownMoving = own == AnimationStatus.forward || own == AnimationStatus.reverse;
        // One shape at rest and in motion, so the page is never rebuilt at
        // either end.
        return FractionalTranslation(
          translation: Offset(rtl ? -dx : dx, 0),
          child: SnapshotFade(
            opacity: alpha,
            snapshot: FlowMotion.snapshotPages && ownMoving,
            child: BackgroundVeil(opacity: 1 - shown, color: background, child: child!),
          ),
        );
      },
    );
  }
}

/// [FlowPageMotion] for routes that take a [PageTransitionsBuilder] (every
/// MaterialPageRoute, through the theme).
class FlowPageTransitionsBuilder extends PageTransitionsBuilder {
  const FlowPageTransitionsBuilder();

  @override
  Duration get transitionDuration => FlowMotion.duration;

  @override
  Duration get reverseTransitionDuration => FlowMotion.duration;

  @override
  Widget buildTransitions<T>(PageRoute<T> route, BuildContext context,
      Animation<double> animation, Animation<double> secondaryAnimation, Widget child) {
    return FlowPageMotion(
        animation: animation, secondaryAnimation: secondaryAnimation, child: child);
  }
}

/// The tabs, with Flow's enter/exit between them: the new tab fades in and
/// travels the last 6 % from the side it sits on (left of the old tab in the
/// bar → from the left), while the old one fades out where it is.
///
/// Replaces an IndexedStack and keeps what it kept: every tab stays mounted
/// (its navigator stack and scroll position), and a tab not on screen is
/// offstage with its tickers off. Only the two tabs of a switch are painted,
/// only while it runs.
class TabMotionStack extends StatefulWidget {
  const TabMotionStack({
    super.key,
    required this.index,
    required this.children,
    required this.background,
    this.axis = Axis.horizontal,
  });

  final int index;
  final List<Widget> children;

  /// The colour the leaving tab fades to (see [BackgroundVeil]).
  final Color background;

  /// [Axis.vertical] for the computer, whose tabs are a column in the sidebar.
  final Axis axis;

  @override
  State<TabMotionStack> createState() => _TabMotionStackState();
}

class _TabMotionStackState extends State<TabMotionStack> with SingleTickerProviderStateMixin {
  // Starts settled: the launch tab must not animate in over the splash.
  late final AnimationController _c =
      AnimationController(vsync: this, duration: FlowMotion.duration, value: 1.0);

  late int _to = widget.index;
  int? _from;

  /// +1 when the new tab lies after the old one (it comes from the end side).
  double _dir = 1;

  /// How visible the leaving tab was when the switch began (a tap mid-switch
  /// fades out the tab that was arriving from where it had got to).
  double _fromAlpha = 1;

  @override
  void didUpdateWidget(TabMotionStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.index == _to) return;
    _fromAlpha = _c.isAnimating ? FlowMotion.fadeIn(_c.value * 350) : 1;
    _from = _to;
    _dir = widget.index > _to ? 1 : -1;
    if (widget.axis == Axis.horizontal && Directionality.of(context) == TextDirection.rtl) {
      _dir = -_dir;
    }
    _to = widget.index;
    _c.forward(from: 0);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (context, _) {
        final running = _c.isAnimating && _from != null;
        final e = _c.value * 350;
        // The arriving tab paints last, over the leaving one. Keyed, so the
        // reordering keeps every tab's state.
        final order = [
          for (int i = 0; i < widget.children.length; i++)
            if (i != _to) i,
          _to,
        ];
        return Stack(
          fit: StackFit.expand,
          children: [for (final i in order) _slot(i, e, running)],
        );
      },
    );
  }

  Widget _slot(int i, double e, bool running) {
    final leaving = running && i == _from;
    final visible = i == _to || leaving;
    // The arriving tab fades in from a picture; the leaving one stays as it
    // is under a veil of the background colour (see BackgroundVeil).
    double alpha = 1;
    double shown = 1;
    double d = 0;
    if (running && i == _to) {
      alpha = FlowMotion.fadeIn(e);
      d = FlowMotion.reduce ? 0 : _dir * FlowMotion.travel * (1 - FlowMotion.spring(e));
    } else if (leaving) {
      shown = _fromAlpha * FlowMotion.fadeOut(e);
    }
    return Offstage(
      key: ValueKey(i),
      offstage: !visible,
      child: TickerMode(
        enabled: visible,
        child: IgnorePointer(
          ignoring: i != _to,
          child: FractionalTranslation(
            translation: widget.axis == Axis.horizontal ? Offset(d, 0) : Offset(0, d),
            // Faded from a picture while the switch runs (see SnapshotFade).
            child: SnapshotFade(
              opacity: alpha,
              snapshot: FlowMotion.snapshotPages && running && i == _to,
              child: BackgroundVeil(
                opacity: 1 - shown,
                color: widget.background,
                child: RepaintBoundary(child: widget.children[i]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// [child] with a sheet of [color] over it at [opacity]: a page fading out
/// over the background, drawn as one rectangle instead of an offscreen layer.
class BackgroundVeil extends StatelessWidget {
  const BackgroundVeil({super.key, required this.opacity, required this.color, required this.child});
  final double opacity;
  final Color color;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.passthrough,
      children: [
        child,
        Positioned.fill(
          child: IgnorePointer(
            child: opacity <= 0
                ? const SizedBox.shrink()
                : ColoredBox(color: color.withValues(alpha: opacity.clamp(0.0, 1.0))),
          ),
        ),
      ],
    );
  }
}

/// Flow's page motion for content that changes in place: a page's search
/// results over its own home (Podcasts, Live Radio, Audiobooks). [top] arrives as
/// a pushed page does (fades in, travels the last 6 % from the side) and
/// leaves as a popped one (fades out, travels away), while [base] fades under
/// it: going back to a hub's home from its results looks like Back anywhere
/// else in the app, not a cut.
class FlowContentSwitch extends StatelessWidget {
  const FlowContentSwitch({
    super.key,
    required this.showTop,
    required this.base,
    required this.top,
  });

  final bool showTop;
  final Widget base;
  final Widget top;

  static const _topKey = ValueKey('flow-content-top');
  static const _baseKey = ValueKey('flow-content-base');

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: FlowMotion.duration,
      layoutBuilder: (current, previous) => Stack(
        fit: StackFit.expand,
        children: [...previous, if (current != null) current],
      ),
      transitionBuilder: (child, animation) {
        final isTop = child.key == _topKey;
        final rtl = Directionality.of(context) == TextDirection.rtl;
        return AnimatedBuilder(
          animation: animation,
          child: RepaintBoundary(child: child),
          builder: (context, child) {
            double alpha = 1;
            double dx = 0;
            final e = FlowMotion.elapsed(animation);
            if (animation.status == AnimationStatus.forward) {
              alpha = FlowMotion.fadeIn(e);
              if (isTop) dx = FlowMotion.travel * (1 - FlowMotion.spring(e));
            } else if (animation.status == AnimationStatus.reverse) {
              alpha = FlowMotion.fadeOut(e);
              if (isTop) dx = FlowMotion.travel * FlowMotion.spring(e);
            }
            if (FlowMotion.reduce) dx = 0;
            return FractionalTranslation(
              translation: Offset(rtl ? -dx : dx, 0),
              child: Opacity(opacity: alpha, child: child),
            );
          },
        );
      },
      child: showTop
          ? KeyedSubtree(key: _topKey, child: top)
          : KeyedSubtree(key: _baseKey, child: base),
    );
  }
}
