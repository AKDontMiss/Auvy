import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';

import 'package:auvy/core/app_navigation.dart';
import 'package:auvy/presentation/widgets/coach_marks.dart';
import 'package:auvy/presentation/widgets/flow_motion.dart';

/// Shows [builder] as a bottom sheet with Flow's motion and drag (see
/// [FlowSheetRoute]). Takes the arguments of `showModalBottomSheet` that the
/// app uses. [halfOpen]: a sheet taller than half the screen opens half way.
Future<T?> showFlowSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool useRootNavigator = false,
  bool isScrollControlled = false,
  bool useSafeArea = false,
  bool halfOpen = false,
  Color? backgroundColor,
  Color? barrierColor,
  ShapeBorder? shape,
}) {
  final theme = Theme.of(context).bottomSheetTheme;
  return Navigator.of(context, rootNavigator: useRootNavigator).push(FlowSheetRoute<T>(
    builder: builder,
    isScrollControlled: isScrollControlled,
    useSafeArea: useSafeArea,
    halfOpen: halfOpen,
    backgroundColor: backgroundColor ?? theme.modalBackgroundColor ?? theme.backgroundColor,
    shape: shape ?? theme.shape,
    scrim: barrierColor,
    barrierLabel: MaterialLocalizations.of(context).scrimLabel,
  ));
}

/// A bottom sheet that moves the way the app's tabs do (Flow's page motion,
/// on the vertical axis): it rises from the bottom edge on a no-bounce
/// spring while fading in over 250 ms, and closes by fading out over 200 ms
/// while it sinks.
///
/// With [halfOpen] it behaves as Material 3's sheet does in Flow: one taller
/// than half the screen first shows only its top, half the screen high, and
/// rests there, at full height, or closed. Pulling up, on the sheet or on a
/// list inside it, raises it to full height before the list scrolls; pulling
/// down past a list's top lowers it.
///
/// The sheet follows the finger exactly. On release, a flick (125 dp/s) moves
/// it to the next resting place in that direction; otherwise, pulled more than
/// 56 dp below where it rests it closes, and between the two open heights it
/// settles on the nearer.
class FlowSheetRoute<T> extends PopupRoute<T> {
  FlowSheetRoute({
    required this.builder,
    required this.isScrollControlled,
    required this.useSafeArea,
    this.halfOpen = false,
    this.backgroundColor,
    this.shape,
    Color? scrim,
    this.barrierLabel,
  }) : _scrim = scrim;

  final WidgetBuilder builder;
  final bool isScrollControlled;
  final bool useSafeArea;
  final bool halfOpen;
  final Color? backgroundColor;
  final ShapeBorder? shape;
  final Color? _scrim;

  @override
  final String? barrierLabel;

  /// Material 3's scrim: the scrim colour at 32 %.
  @override
  Color? get barrierColor => _scrim ?? Colors.black.withValues(alpha: 0.32);

  @override
  bool get barrierDismissible => true;

  @override
  Duration get transitionDuration => FlowMotion.duration;

  @override
  Duration get reverseTransitionDuration => FlowMotion.duration;

  /// For a sheet that sizes itself and handles its own drag (a
  /// DraggableScrollableSheet): no half-open cap and no held list. Called
  /// from the sheet's build.
  static void sheetOwnsDrag(BuildContext context) {
    context.getInheritedWidgetOfExactType<_SheetScope>()?.state._ownsDrag = true;
  }

  /// How far below fully open the sheet sits right now, for the close to
  /// carry on from there (a drag, or half open) instead of jumping.
  double Function()? currentOffset;

  @override
  Widget buildPage(BuildContext context, Animation<double> animation,
      Animation<double> secondaryAnimation) {
    final media = MediaQuery.of(context);
    Widget sheet = Builder(builder: builder);
    final bg = backgroundColor;
    if (bg != null && bg != Colors.transparent) {
      sheet = Material(
        color: bg,
        shape: shape,
        clipBehavior: shape == null ? Clip.none : Clip.antiAlias,
        child: sheet,
      );
    } else {
      // Text and ink need a Material above them even on a clear sheet.
      sheet = Material(type: MaterialType.transparency, child: sheet);
    }
    // Over the app's pages the sheet floats above the mini player and the
    // tab bar, as a card, and leaves them showing and usable.
    final reserve = bottomReserve(context);
    final floating = reserve > 0;
    // Always wrapped, the radius alone changing: adding or dropping the wrapper
    // when the keyboard opens (which ends floating) would rebuild the sheet
    // from scratch and lose its state, a name being typed in it included.
    sheet = ClipRRect(borderRadius: BorderRadius.circular(floating ? 28 : 0), child: sheet);
    final available = media.size.height - reserve;
    // A sheet that isn't scroll-controlled takes at most 9/16 of the screen,
    // as Material's does.
    final maxHeight = isScrollControlled ? available : available * 9 / 16;
    final half = math.min(media.size.height / 2, available * 0.6);
    return Padding(
      padding: EdgeInsets.only(bottom: reserve),
      // The card rises out from above the mini player, never over it.
      child: ClipRect(
        clipBehavior: floating ? Clip.hardEdge : Clip.none,
        child: MediaQuery.removePadding(
          context: context,
          removeTop: true,
          // Floating, the system inset below is the bar's, not the sheet's.
          removeBottom: floating,
          child: SafeArea(
            top: useSafeArea,
            bottom: false,
            left: false,
            right: false,
            child: Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: floating ? const EdgeInsets.fromLTRB(8, 0, 8, 6) : EdgeInsets.zero,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: maxHeight),
                  child: _FlowSheetBody(
                    route: this,
                    halfHeight: halfOpen ? half : null,
                    child: sheet,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The space at the bottom of the screen kept clear for the mini player
  /// (or, with nothing playing, the tab bar): from its top edge down. None
  /// when the player is open, when the keyboard is up, or with neither on
  /// screen; the sheet then sits on the bottom edge as usual.
  static double bottomReserve(BuildContext context) {
    if (AppNavigation.isPlayerOpen) return 0;
    if (MediaQuery.viewInsetsOf(context).bottom > 0) return 0;
    final h = MediaQuery.sizeOf(context).height;
    double? top;
    final bar = CoachAnchor.rectOf('miniplayer');
    if (bar != null && bar.height > 0 && bar.top < h - 1) top = bar.top;
    if (top == null) {
      final tab = CoachAnchor.rectOf('nav.0');
      if (tab != null && tab.height > 0 && tab.top < h - 1) top = tab.top - 6;
    }
    if (top == null) return 0;
    return (h - top).clamp(0.0, h * 0.4);
  }

  /// The scrim stops at the mini player, which stays bright, and taps there
  /// go to it (and the tab bar); a tap above closes the sheet.
  @override
  Widget buildModalBarrier() {
    final ctx = navigator?.context;
    final reserve = ctx == null ? 0.0 : bottomReserve(ctx);
    final anim = animation!;
    final color = barrierColor ?? Colors.black54;
    return Column(
      // Stretched across: a Column leaves its children their least width, and
      // the scrim, an empty box, would be no width at all, so it would neither
      // dim the page nor stop a tap reaching the button that opened the sheet
      // (which then opened it again on each tap).
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => navigator?.maybePop(),
            child: AnimatedBuilder(
              animation: anim,
              builder: (context, _) => ColoredBox(
                color: color.withValues(alpha: color.a * anim.value.clamp(0.0, 1.0)),
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
        // Nothing here: the mini player and tab bar below take these taps.
        SizedBox(height: reserve),
      ],
    );
  }

  @override
  Widget buildTransitions(BuildContext context, Animation<double> animation,
      Animation<double> secondaryAnimation, Widget child) =>
      child;
}

class _FlowSheetBody extends StatefulWidget {
  const _FlowSheetBody({required this.route, required this.child, this.halfHeight});
  final FlowSheetRoute<dynamic> route;
  final Widget child;

  /// How much of a tall sheet shows when half open; null: always fully open.
  final double? halfHeight;

  @override
  State<_FlowSheetBody> createState() => _FlowSheetBodyState();
}

class _FlowSheetBodyState extends State<_FlowSheetBody> with SingleTickerProviderStateMixin {
  /// How far below fully open the sheet sits, in pixels, once a drag or a
  /// settle has moved it ([_moved]); until then it rests where [_half] says.
  late final AnimationController _pos = AnimationController.unbounded(vsync: this);
  bool _moved = false;

  /// The sheet's measured height.
  double _height = 0;

  // Material 3's SheetDefaults thresholds, which Flow's sheets use.
  static const double _distance = 56;
  static const double _velocity = 125;

  // Flow's no-bounce spring (StiffnessMediumLow) for settling.
  static final SpringDescription _spring =
      SpringDescription.withDampingRatio(mass: 1, stiffness: 400, ratio: 1.0);

  bool _closing = false;

  /// Set by [FlowSheetRoute.sheetOwnsDrag] while the sheet first builds.
  bool _ownsDrag = false;

  /// The keyboard is up: a sheet being typed into is shown whole.
  bool _typing = false;

  double? _halfHeight() => _ownsDrag || _typing ? null : widget.halfHeight;

  /// Where a half-open sheet rests: its top half the screen high.
  double get _half {
    final h = _halfHeight();
    if (h == null) return 0;
    return (_height - h).clamp(0.0, double.infinity);
  }

  double get _now => _moved ? _pos.value : _half;

  /// Takes over from the resting place, so a drag starts where the sheet is.
  void _take() {
    if (_moved) return;
    _pos.value = _half;
    _moved = true;
  }

  @override
  void initState() {
    super.initState();
    widget.route.currentOffset = () => _now;
  }

  @override
  void dispose() {
    _pos.dispose();
    super.dispose();
  }

  void _measured(double height) {
    if (height == _height) return;
    _height = height;
    // A sheet that opens half way starts with its list held.
    if (_halfHeight() != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _settled());
    }
  }

  void _dragBy(double dy) {
    if (_closing) return;
    _take();
    _pos.stop();
    _pos.value = (_pos.value + dy).clamp(0.0, double.infinity);
  }

  void _release(double velocity) {
    if (_closing) return;
    final at = _now;
    final half = _half;
    final hasHalf = half > 0;
    double? target; // null: close
    if (velocity > _velocity) {
      // Down: to the next resting place below.
      target = hasHalf && at < half - 1 ? half : null;
    } else if (velocity < -_velocity) {
      // Up: to the next one above.
      target = hasHalf && at > half + 1 ? half : 0;
    } else if (at > (hasHalf ? half : 0) + _distance) {
      target = null;
    } else if (hasHalf && at < half) {
      target = at < half / 2 ? 0 : half;
    } else {
      target = hasHalf ? half : 0;
    }
    if (target == null) {
      _closing = true;
      Navigator.of(context).maybePop();
      return;
    }
    _take();
    _pos
        .animateWith(SpringSimulation(_spring, at, target, velocity,
            tolerance: const Tolerance(distance: 0.5, velocity: 5)))
        .whenCompleteOrCancel(_settled);
  }

  /// Whether a list inside the sheet is held still: while the sheet is below
  /// full height every drag moves the sheet, so pulling up raises it before
  /// the list scrolls. Changed only between gestures (from [_settled]), never
  /// under a finger, which would cancel its drag.
  bool _listLocked = false;

  void _settled() {
    final lock = !_closing && _now > 0.5;
    if (lock != _listLocked && mounted) setState(() => _listLocked = lock);
  }

  /// A list inside the sheet, once it is unlocked: past its top a pull down
  /// lowers the sheet, and the release settles it.
  bool _onScroll(ScrollNotification n) {
    if (n.metrics.axis != Axis.vertical || _closing) return false;
    if (n is OverscrollNotification && n.dragDetails != null && n.overscroll < 0) {
      _dragBy(-n.overscroll);
    } else if (n is ScrollEndNotification && _now > 0) {
      _release(n.dragDetails?.primaryVelocity ?? 0);
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final animation = widget.route.animation!;
    final typing = MediaQuery.viewInsetsOf(context).bottom > 0;
    if (typing != _typing) {
      _typing = typing;
      // Whole while typing: no half-open offset and a free list.
      if (typing) {
        _pos.stop();
        _moved = true;
        _pos.value = 0;
        _listLocked = false;
      }
    }
    return NotificationListener<ScrollNotification>(
      onNotification: _onScroll,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onVerticalDragUpdate: (d) => _dragBy(d.primaryDelta ?? 0),
        onVerticalDragEnd: (d) => _release(d.primaryVelocity ?? 0),
        onVerticalDragCancel: () => _release(0),
        child: AnimatedBuilder(
          animation: Listenable.merge([animation, _pos]),
          child: RepaintBoundary(
            child: _SheetScope(
              state: this,
              child: ScrollConfiguration(
              behavior: ScrollConfiguration.of(context).copyWith(
                  physics: _listLocked ? const NeverScrollableScrollPhysics() : null),
              child: widget.child,
            ),
            ),
          ),
          builder: (context, child) => _SheetMotion(
            animation: animation,
            offset: _moved ? _pos.value : null,
            halfHeight: _halfHeight,
            closeFrom: widget.route.currentOffset,
            onMeasured: _measured,
            child: child!,
          ),
        ),
      ),
    );
  }
}

/// Places the sheet for this frame: Flow's enter/exit on the vertical axis
/// from and to where it rests, plus the finger's pull. The travel is the
/// sheet's own height.
class _SheetMotion extends SingleChildRenderObjectWidget {
  const _SheetMotion({
    required this.animation,
    required this.offset,
    required this.halfHeight,
    required this.closeFrom,
    required this.onMeasured,
    required super.child,
  });

  final Animation<double> animation;
  final double? offset;
  final double? Function() halfHeight;
  final double Function()? closeFrom;
  final ValueChanged<double> onMeasured;

  @override
  _RenderSheetMotion createRenderObject(BuildContext context) =>
      _RenderSheetMotion(animation, offset, halfHeight, closeFrom, onMeasured);

  @override
  void updateRenderObject(BuildContext context, _RenderSheetMotion r) {
    r
      ..animation = animation
      ..offset = offset
      ..halfHeight = halfHeight
      ..closeFrom = closeFrom
      ..onMeasured = onMeasured
      ..markNeedsPaint();
  }
}

class _RenderSheetMotion extends RenderProxyBox {
  _RenderSheetMotion(
      this.animation, this.offset, this.halfHeight, this.closeFrom, this.onMeasured);

  Animation<double> animation;
  double? offset;
  double? Function() halfHeight;
  double Function()? closeFrom;
  ValueChanged<double> onMeasured;

  /// Where it sits: where a drag or settle left it, else half open or open.
  double get _rest {
    final o = offset;
    if (o != null) return o;
    final h = halfHeight();
    return h == null ? 0 : (size.height - h).clamp(0.0, double.infinity);
  }

  /// Offset below fully open, and opacity, for this frame.
  (double, double) _place() {
    final h = size.height;
    final status = animation.status;
    final e = FlowMotion.elapsed(animation);
    final rest = _rest;
    if (status == AnimationStatus.forward) {
      if (FlowMotion.reduce) return (rest, FlowMotion.fadeIn(e));
      return (rest + (h - rest) * (1 - FlowMotion.spring(e)), FlowMotion.fadeIn(e));
    }
    if (status == AnimationStatus.reverse || status == AnimationStatus.dismissed) {
      final from = (closeFrom?.call() ?? rest).clamp(0.0, h);
      if (FlowMotion.reduce) return (from, FlowMotion.fadeOut(e));
      return (from + (h - from) * FlowMotion.spring(e), FlowMotion.fadeOut(e));
    }
    return (rest, 1.0);
  }

  @override
  void performLayout() {
    super.performLayout();
    onMeasured(size.height);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null) return;
    final (dy, alpha) = _place();
    final o = offset + Offset(0, dy);
    if (alpha >= 1) {
      context.paintChild(child!, o);
    } else if (alpha > 0) {
      context.pushOpacity(o, (alpha * 255).round(), (c, p) => c.paintChild(child!, p));
    }
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    final (dy, _) = _place();
    return result.addWithPaintOffset(
      offset: Offset(0, dy),
      position: position,
      hitTest: (r, p) => super.hitTest(r, position: p),
    );
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    final (dy, _) = _place();
    transform.translate(0.0, dy);
  }
}

/// Lets a sheet's content reach its route (see [FlowSheetRoute.sheetOwnsDrag]).
class _SheetScope extends InheritedWidget {
  const _SheetScope({required this.state, required super.child});
  final _FlowSheetBodyState state;

  @override
  bool updateShouldNotify(_SheetScope old) => false;
}
