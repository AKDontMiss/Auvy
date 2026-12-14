import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';

import 'package:auvy/presentation/desktop/desktop_popup.dart';
import 'package:auvy/presentation/widgets/flow_motion.dart';
import 'package:auvy/presentation/widgets/snapshot_fade.dart';

/// Marks content presented inside an icon-anchored floating popover (see
/// [FlowPopoverRoute]) so [FlowSheetScaffold], [FlowMenuSheet] and custom
/// sheets round all four corners cleanly and omit bottom-sheet drag handles
/// and home-indicator padding.
class FlowPopoverScope extends InheritedWidget {
  const FlowPopoverScope({super.key, required super.child});

  static bool of(BuildContext context) =>
      context.getElementForInheritedWidgetOfExactType<FlowPopoverScope>() != null;

  @override
  bool updateShouldNotify(FlowPopoverScope oldWidget) => false;
}

/// Shows [builder] as a sheet with Flow's motion and drag (see
/// [FlowSheetRoute]), or as an icon-anchored expanding popover when [anchored]
/// (or legacy [fromTop]) is true.
Future<T?> showFlowSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool useRootNavigator = false,
  bool isScrollControlled = false,
  bool useSafeArea = false,
  bool halfOpen = false,
  bool anchored = false,
  bool fromTop = false,
  Offset? anchor,
  double? maxWidth,
  Color? backgroundColor,
  Color? barrierColor,
  ShapeBorder? shape,
}) {
  final theme = Theme.of(context).bottomSheetTheme;
  if (anchored || fromTop) {
    return showFlowPopover<T>(
      context: context,
      builder: builder,
      useRootNavigator: useRootNavigator,
      anchor: anchor,
      maxWidth: maxWidth ?? 376,
      backgroundColor: backgroundColor,
      barrierColor: barrierColor,
    );
  }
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

/// Shows [builder] inside a floating popover card that expands smoothly out of
/// the tapped icon ([anchor], or the most recent tap recorded by
/// [DesktopPointer.recentAnchor]), clamped cleanly inside safe screen bounds.
///
/// While animating in or out, the decorated card (including its border and soft
/// shadow) is captured once into a single GPU texture via [SnapshotWidget] and
/// scaled/faded directly inside a [SnapshotPainter] listener — zero per-frame
/// widget rebuilds, zero per-frame `saveLayer`, and zero per-frame shadow blur
/// recomputation on 120 Hz displays.
Future<T?> showFlowPopover<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool useRootNavigator = true,
  Offset? anchor,
  double maxWidth = 376,
  double cornerRadius = 20,
  Color? backgroundColor,
  Color? barrierColor,
}) {
  final resolvedAnchor = anchor ?? DesktopPointer.recentAnchor();
  return Navigator.of(context, rootNavigator: useRootNavigator).push(
    FlowPopoverRoute<T>(
      builder: builder,
      anchor: resolvedAnchor,
      maxWidth: maxWidth,
      cornerRadius: cornerRadius,
      backgroundColor: backgroundColor,
      scrim: barrierColor,
      barrierLabel: MaterialLocalizations.of(context).scrimLabel,
    ),
  );
}

/// Geometry shared synchronously between layout ([_AnchoredPopoverLayout]) and
/// paint ([_PopoverExpandPainter]) so the expansion pivot always targets the
/// exact tapped icon without extra frames or `setState` calls.
class PopoverAnchorGeometry {
  /// Expansion origin in the padded snapshot's local coordinate space.
  Offset pivot = Offset.zero;

  /// Subtle vector from the card's settled pivot toward the tapped icon center,
  /// eased down to zero during enter so the menu blooms directly out of the icon.
  Offset nudge = Offset.zero;

  /// Whether layout has populated [pivot] yet.
  bool ready = false;
}

/// GPU-snapshotted icon-originated scale + fade transition.
///
/// Used by both mobile anchored popovers ([FlowPopoverRoute]) and desktop
/// popups ([showDesktopPopup]) so enter/exit motion stays locked to 120 Hz with
/// zero per-frame `saveLayer` or Gaussian shadow re-blurring.
class FlowPopoverMotion extends StatefulWidget {
  const FlowPopoverMotion({
    super.key,
    required this.animation,
    required this.geometry,
    required this.child,
    this.startScale = 0.28,
    this.exitScale = 0.70,
  });

  final Animation<double> animation;
  final PopoverAnchorGeometry geometry;
  final Widget child;
  final double startScale;
  final double exitScale;

  @override
  State<FlowPopoverMotion> createState() => _FlowPopoverMotionState();
}

class _FlowPopoverMotionState extends State<FlowPopoverMotion> {
  late final SnapshotController _snapshot =
      SnapshotController(allowSnapshotting: _isAnimating(widget.animation.status));
  late _PopoverExpandPainter _painter;

  static bool _isAnimating(AnimationStatus status) =>
      status == AnimationStatus.forward || status == AnimationStatus.reverse;

  @override
  void initState() {
    super.initState();
    _painter = _PopoverExpandPainter(
      animation: widget.animation,
      geometry: widget.geometry,
      startScale: widget.startScale,
      exitScale: widget.exitScale,
    );
    widget.animation.addStatusListener(_onStatus);
  }

  void _onStatus(AnimationStatus status) {
    final active = _isAnimating(status);
    if (_snapshot.allowSnapshotting != active) {
      _snapshot.allowSnapshotting = active;
    }
  }

  @override
  void didUpdateWidget(FlowPopoverMotion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      oldWidget.animation.removeStatusListener(_onStatus);
      widget.animation.addStatusListener(_onStatus);
      _painter.dispose();
      _painter = _PopoverExpandPainter(
        animation: widget.animation,
        geometry: widget.geometry,
        startScale: widget.startScale,
        exitScale: widget.exitScale,
      );
      _snapshot.allowSnapshotting = _isAnimating(widget.animation.status);
    }
  }

  @override
  void dispose() {
    widget.animation.removeStatusListener(_onStatus);
    _painter.dispose();
    _snapshot.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SnapshotWidget(
      controller: _snapshot,
      mode: SnapshotMode.permissive,
      painter: _painter,
      child: widget.child,
    );
  }
}

class _PopoverExpandPainter extends SnapshotPainter {
  _PopoverExpandPainter({
    required this.animation,
    required this.geometry,
    required this.startScale,
    required this.exitScale,
  }) {
    animation.addListener(_onTick);
  }

  final Animation<double> animation;
  final PopoverAnchorGeometry geometry;
  final double startScale;
  final double exitScale;

  // Snappy critically-damped popover bloom: instant response from the icon,
  // smooth deceleration to rest without a sluggish tail.
  static const Cubic _enterCurve = Cubic(0.18, 0.94, 0.24, 1.0);

  void _onTick() => notifyListeners();

  @override
  void dispose() {
    animation.removeListener(_onTick);
    super.dispose();
  }

  (double scale, double alpha, Offset shift) _frame() {
    final status = animation.status;
    final v = animation.value.clamp(0.0, 1.0);
    if (status == AnimationStatus.completed || v >= 1.0) {
      return (1.0, 1.0, Offset.zero);
    }
    if (status == AnimationStatus.dismissed || v <= 0.0) {
      return (startScale, 0.0, Offset.zero);
    }
    if (status == AnimationStatus.reverse) {
      final rev = Curves.easeInCubic.transform(1.0 - v);
      final alpha = (1.0 - rev).clamp(0.0, 1.0);
      if (FlowMotion.reduce) return (1.0, alpha, Offset.zero);
      final scale = 1.0 - (1.0 - exitScale) * rev;
      return (scale, alpha, geometry.nudge * rev);
    }
    // Forward (enter): bloom smoothly out of the tapped icon.
    final p = _enterCurve.transform(v);
    final alpha = Curves.easeOut.transform((v / 0.42).clamp(0.0, 1.0));
    if (FlowMotion.reduce) return (1.0, alpha, Offset.zero);
    final scale = startScale + (1.0 - startScale) * p;
    return (scale, alpha, geometry.nudge * (1.0 - p));
  }

  Offset _pivotFor(Size size) =>
      geometry.ready ? geometry.pivot : Offset(size.width / 2, size.height / 2);

  @override
  void paintSnapshot(
    PaintingContext context,
    Offset offset,
    Size size,
    ui.Image image,
    Size sourceSize,
    double pixelRatio,
  ) {
    final (scale, alpha, shift) = _frame();
    if (alpha <= 0.002) return;
    final pivot = _pivotFor(size);
    final canvas = context.canvas;
    final src = Rect.fromLTWH(0, 0, sourceSize.width, sourceSize.height);
    final dst = Rect.fromLTWH(0, 0, size.width, size.height);
    final paint = Paint()
      ..filterQuality = FilterQuality.medium
      ..color = Color.fromRGBO(0, 0, 0, alpha);

    canvas.save();
    canvas.translate(offset.dx + pivot.dx + shift.dx, offset.dy + pivot.dy + shift.dy);
    if (scale != 1.0) canvas.scale(scale, scale);
    canvas.translate(-pivot.dx, -pivot.dy);
    canvas.drawImageRect(image, src, dst, paint);
    canvas.restore();
  }

  @override
  void paint(
    PaintingContext context,
    Offset offset,
    Size size,
    PaintingContextCallback painter,
  ) {
    final (scale, alpha, shift) = _frame();
    if (alpha <= 0.002) return;
    if (alpha >= 0.999 && (scale - 1.0).abs() < 0.0005 && shift == Offset.zero) {
      painter(context, offset);
      return;
    }
    final pivot = _pivotFor(size);
    final matrix = Matrix4.identity()
      ..translateByDouble(pivot.dx + shift.dx, pivot.dy + shift.dy, 0.0, 1.0)
      ..scaleByDouble(scale, scale, 1.0, 1.0)
      ..translateByDouble(-pivot.dx, -pivot.dy, 0.0, 1.0);
    context.pushTransform(true, offset, matrix, (ctx, innerOffset) {
      if (alpha >= 0.999) {
        painter(ctx, innerOffset);
      } else {
        ctx.pushOpacity(innerOffset, (alpha * 255).round(), painter);
      }
    });
  }

  @override
  bool shouldRepaint(covariant _PopoverExpandPainter oldPainter) =>
      oldPainter.animation != animation ||
      oldPainter.geometry != geometry ||
      oldPainter.startScale != startScale ||
      oldPainter.exitScale != exitScale;
}

/// Floating popover route that anchors beside the icon that opened it and
/// expands smoothly out of that icon using [FlowPopoverMotion].
class FlowPopoverRoute<T> extends PopupRoute<T> {
  FlowPopoverRoute({
    required this.builder,
    this.anchor,
    this.maxWidth = 376,
    this.cornerRadius = 20,
    this.backgroundColor,
    Color? scrim,
    this.barrierLabel,
  }) : _scrim = scrim;

  final WidgetBuilder builder;
  final Offset? anchor;
  final double maxWidth;
  final double cornerRadius;
  final Color? backgroundColor;
  final Color? _scrim;

  final PopoverAnchorGeometry _geometry = PopoverAnchorGeometry();
  CurvedAnimation? _barrierCurve;

  @override
  void dispose() {
    _barrierCurve?.dispose();
    _barrierCurve = null;
    super.dispose();
  }

  // Transparent shadow pad inside SnapshotWidget so the soft drop shadow is
  // baked into the single GPU texture during motion with zero clipping.
  static const EdgeInsets _shadowPad = EdgeInsets.fromLTRB(18, 12, 18, 24);

  @override
  final String? barrierLabel;

  @override
  Color? get barrierColor => _scrim ?? Colors.black.withValues(alpha: 0.30);

  @override
  bool get barrierDismissible => true;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 240);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 165);

  @override
  Widget buildModalBarrier() {
    final color = barrierColor ?? Colors.black38;
    final parent = animation!;
    if (_barrierCurve == null || _barrierCurve!.parent != parent) {
      _barrierCurve?.dispose();
      _barrierCurve = CurvedAnimation(
        parent: parent,
        curve: Curves.easeOut,
        reverseCurve: Curves.easeIn,
      );
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => navigator?.maybePop(),
      child: FadeTransition(
        opacity: _barrierCurve!,
        child: ColoredBox(
          color: color,
          child: const SizedBox.expand(),
        ),
      ),
    );
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final media = MediaQuery.of(context);
    final screen = media.size;
    final safeTop = media.padding.top + 8;
    final safeBottom = media.viewInsets.bottom + media.padding.bottom + 12;
    final cardMaxWidth = math.min(screen.width - 24, maxWidth).clamp(240.0, screen.width - 16);
    final cardMaxHeight =
        (screen.height - safeTop - safeBottom).clamp(180.0, screen.height * 0.80);

    Widget content = Builder(builder: builder);
    final bg = backgroundColor;
    if (bg != null && bg != Colors.transparent) {
      content = Material(color: bg, child: content);
    } else {
      content = Material(type: MaterialType.transparency, child: content);
    }

    final radius = BorderRadius.circular(cornerRadius);
    final card = FlowPopoverScope(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: cardMaxWidth,
          maxHeight: cardMaxHeight,
        ),
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: radius,
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.12),
              width: 1,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.44),
                blurRadius: 20,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: radius,
            child: content,
          ),
        ),
      ),
    );

    return MediaQuery.removePadding(
      context: context,
      removeTop: true,
      removeBottom: true,
      child: CustomSingleChildLayout(
        delegate: _AnchoredPopoverLayout(
          anchor: anchor,
          safeTop: safeTop,
          safeBottom: safeBottom,
          shadowPad: _shadowPad,
          geometry: _geometry,
        ),
        child: FlowPopoverMotion(
          animation: animation,
          geometry: _geometry,
          startScale: anchor != null ? 0.26 : 0.88,
          exitScale: anchor != null ? 0.68 : 0.92,
          child: Padding(
            padding: _shadowPad,
            child: card,
          ),
        ),
      ),
    );
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) =>
      child;
}

class _AnchoredPopoverLayout extends SingleChildLayoutDelegate {
  _AnchoredPopoverLayout({
    required this.anchor,
    required this.safeTop,
    required this.safeBottom,
    required this.shadowPad,
    required this.geometry,
  });

  final Offset? anchor;
  final double safeTop;
  final double safeBottom;
  final EdgeInsets shadowPad;
  final PopoverAnchorGeometry geometry;

  static const double _margin = 12;
  static const double _anchorGap = 12;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) => constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final cardW = (childSize.width - shadowPad.horizontal).clamp(1.0, size.width);
    final cardH = (childSize.height - shadowPad.vertical).clamp(1.0, size.height);
    final minX = _margin;
    final maxX = math.max(_margin, size.width - cardW - _margin);
    final minY = safeTop;
    final maxY = math.max(safeTop, size.height - safeBottom - cardH);

    final a = anchor;
    double cardX;
    double cardY;

    if (a == null) {
      cardX = ((size.width - cardW) / 2).clamp(minX, maxX);
      cardY = (minY + (maxY - minY) * 0.45).clamp(minY, maxY);
      geometry
        ..pivot = Offset(shadowPad.left + cardW / 2, shadowPad.top + cardH / 2)
        ..nudge = Offset.zero
        ..ready = true;
    } else {
      // Align near edge with the tapped icon when it sits in the left or right
      // third (e.g. top-right avatar or corner toolbar button), or centre on it.
      if (a.dx > size.width * 0.60) {
        cardX = a.dx + 22 - cardW;
      } else if (a.dx < size.width * 0.40) {
        cardX = a.dx - 22;
      } else {
        cardX = a.dx - cardW / 2;
      }
      cardX = cardX.clamp(minX, maxX);

      final availBelow = (size.height - safeBottom) - (a.dy + _anchorGap);
      final availAbove = (a.dy - _anchorGap) - safeTop;
      if (cardH <= availBelow) {
        cardY = a.dy + _anchorGap;
      } else if (cardH <= availAbove) {
        cardY = a.dy - _anchorGap - cardH;
      } else if (availBelow >= availAbove) {
        cardY = (a.dy + _anchorGap).clamp(minY, maxY);
      } else {
        cardY = (a.dy - _anchorGap - cardH).clamp(minY, maxY);
      }
      cardY = cardY.clamp(minY, maxY);

      // Pivot lies right on the edge/corner of the card facing the tapped icon.
      final localX = (a.dx - cardX).clamp(10.0, math.max(10.0, cardW - 10.0));
      final localY = (a.dy - cardY).clamp(0.0, cardH);
      final pivot = Offset(shadowPad.left + localX, shadowPad.top + localY);

      // Subtle nudge toward the exact icon center (capped to 14px so tall
      // clamped popovers still feel tethered without jumping across screen).
      final rawNudge = Offset(a.dx - (cardX + localX), a.dy - (cardY + localY));
      final dist = rawNudge.distance;
      final nudge = dist > 14.0 ? rawNudge * (14.0 / dist) : rawNudge;

      geometry
        ..pivot = pivot
        ..nudge = nudge
        ..ready = true;
    }

    return Offset(cardX - shadowPad.left, cardY - shadowPad.top);
  }

  @override
  bool shouldRelayout(_AnchoredPopoverLayout old) =>
      old.anchor != anchor ||
      old.safeTop != safeTop ||
      old.safeBottom != safeBottom;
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

    // Bottom sheets dock cleanly to the bottom edge.
    final available = media.size.height;
    final maxHeight = isScrollControlled ? available : available * 9 / 16;
    final half = math.min(media.size.height / 2, available * 0.6);
    return MediaQuery.removePadding(
      context: context,
      removeTop: true,
      child: SafeArea(
        top: useSafeArea,
        bottom: false,
        left: false,
        right: false,
        child: Align(
          alignment: Alignment.bottomCenter,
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
    );
  }

  @override
  Widget buildModalBarrier() {
    final color = barrierColor ?? Colors.black54;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => navigator?.maybePop(),
      child: FadeTransition(
        opacity: animation!,
        child: ColoredBox(
          color: color,
          child: const SizedBox.expand(),
        ),
      ),
    );
  }

  @override
  Widget buildTransitions(BuildContext context, Animation<double> animation,
      Animation<double> secondaryAnimation, Widget child) =>
      child;
}

class _FlowSheetBody extends StatefulWidget {
  const _FlowSheetBody({
    required this.route,
    required this.child,
    this.halfHeight,
  });
  final FlowSheetRoute<dynamic> route;
  final Widget child;

  /// How much of a tall sheet shows when half open; null: always fully open.
  final double? halfHeight;

  @override
  State<_FlowSheetBody> createState() => _FlowSheetBodyState();
}

class _FlowSheetBodyState extends State<_FlowSheetBody> with SingleTickerProviderStateMixin {
  late final AnimationController _pos = AnimationController.unbounded(vsync: this);
  bool _moved = false;
  double _height = 0;

  // Material 3's SheetDefaults thresholds, which Flow's sheets use.
  static const double _distance = 56;
  static const double _velocity = 125;

  // Flow's no-bounce spring (StiffnessMediumLow) for settling.
  static final SpringDescription _spring =
      SpringDescription.withDampingRatio(mass: 1, stiffness: 400, ratio: 1.0);

  bool _closing = false;
  bool _ownsDrag = false;
  bool _typing = false;

  double? _halfHeight() => _ownsDrag || _typing ? null : widget.halfHeight;

  double get _half {
    final h = _halfHeight();
    if (h == null) return 0;
    return (_height - h).clamp(0.0, double.infinity);
  }

  double get _now => _moved ? _pos.value : _half;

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
      target = hasHalf && at < half - 1 ? half : null;
    } else if (velocity < -_velocity) {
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

  bool _listLocked = false;

  void _settled() {
    final lock = !_closing && _now > 0.5;
    if (lock != _listLocked && mounted) setState(() => _listLocked = lock);
  }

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
      if (typing) {
        _pos.stop();
        _moved = true;
        _pos.value = 0;
        _listLocked = false;
      }
    }
    final content = RepaintBoundary(
      child: _SheetScope(
        state: this,
        child: ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(
              physics: _listLocked ? const NeverScrollableScrollPhysics() : null),
          child: widget.child,
        ),
      ),
    );
    return NotificationListener<ScrollNotification>(
      onNotification: _onScroll,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onVerticalDragUpdate: (d) => _dragBy(d.primaryDelta ?? 0),
        onVerticalDragEnd: (d) => _release(d.primaryVelocity ?? 0),
        onVerticalDragCancel: () => _release(0),
        child: AnimatedBuilder(
          animation: Listenable.merge([animation, _pos]),
          child: content,
          builder: (context, child) {
            final status = animation.status;
            final e = FlowMotion.elapsed(animation);
            final moving = status == AnimationStatus.forward || status == AnimationStatus.reverse;
            final alpha = status == AnimationStatus.forward
                ? FlowMotion.fadeIn(e)
                : (status == AnimationStatus.reverse || status == AnimationStatus.dismissed)
                    ? FlowMotion.fadeOut(e)
                    : 1.0;
            return _SheetMotion(
              animation: animation,
              offset: _moved ? _pos.value : null,
              halfHeight: _halfHeight,
              closeFrom: widget.route.currentOffset,
              onMeasured: _measured,
              // Snapshot during fade so Impeller draws one GPU quad instead of
              // an offscreen saveLayer on every 120 Hz frame.
              child: SnapshotFade(
                opacity: alpha,
                snapshot: FlowMotion.snapshotPages && moving,
                child: child!,
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Places the bottom sheet for this frame on the vertical axis from and to
/// where it rests, plus the finger's pull.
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
    this.animation,
    this.offset,
    this.halfHeight,
    this.closeFrom,
    this.onMeasured,
  );

  Animation<double> animation;
  double? offset;
  double? Function() halfHeight;
  double Function()? closeFrom;
  ValueChanged<double> onMeasured;

  double get _rest {
    final o = offset;
    if (o != null) return o;
    final h = halfHeight();
    return h == null ? 0 : (size.height - h).clamp(0.0, double.infinity);
  }

  double _dy() {
    final h = size.height;
    final status = animation.status;
    final e = FlowMotion.elapsed(animation);
    final rest = _rest;
    if (status == AnimationStatus.forward) {
      if (FlowMotion.reduce) return rest;
      return rest + (h - rest) * (1 - FlowMotion.spring(e));
    }
    if (status == AnimationStatus.reverse || status == AnimationStatus.dismissed) {
      final from = (closeFrom?.call() ?? rest).clamp(0.0, h);
      if (FlowMotion.reduce) return from;
      return from + (h - from) * FlowMotion.spring(e);
    }
    return rest;
  }

  @override
  void performLayout() {
    super.performLayout();
    onMeasured(size.height);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null) return;
    context.paintChild(child!, offset + Offset(0, _dy()));
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    final dy = _dy();
    return result.addWithPaintOffset(
      offset: Offset(0, dy),
      position: position,
      hitTest: (r, p) => super.hitTest(r, position: p),
    );
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    transform.translateByDouble(0.0, _dy(), 0.0, 1.0);
  }
}

/// Lets a sheet's content reach its route (see [FlowSheetRoute.sheetOwnsDrag]).
class _SheetScope extends InheritedWidget {
  const _SheetScope({required this.state, required super.child});
  final _FlowSheetBodyState state;

  @override
  bool updateShouldNotify(_SheetScope old) => false;
}
