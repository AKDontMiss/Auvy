import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:auvy/presentation/widgets/flow_sheet_route.dart';

import 'package:auvy/presentation/desktop/desktop_shell.dart';

/// Where the last tap or click landed, so popovers and context menus expand
/// cleanly out of the icon or row that opened them. Fed by a global pointer
/// route (see [listen]).
class DesktopPointer {
  DesktopPointer._();
  static Offset? lastDown;
  static DateTime? lastDownAt;
  static bool _listening = false;

  /// Starts following taps/clicks; safe to call repeatedly.
  static void listen() {
    if (_listening) return;
    _listening = true;
    GestureBinding.instance.pointerRouter.addGlobalRoute((event) {
      if (event is PointerDownEvent) {
        lastDown = event.position;
        lastDownAt = DateTime.now();
      }
    });
  }

  /// Returns [lastDown] only when the tap happened recently (so keyboard
  /// shortcuts or programmatic popups don't anchor to a stale tap from minutes
  /// ago).
  static Offset? recentAnchor({Duration maxAge = const Duration(milliseconds: 900)}) {
    final pos = lastDown;
    final at = lastDownAt;
    if (pos == null || at == null) return null;
    if (DateTime.now().difference(at) > maxAge) return null;
    return pos;
  }
}

/// Marks content shown in a computer's popup rather than a phone's bottom
/// sheet, so Flow's sheet frames drop their drag handle and round all four
/// corners (see FlowMenuSheet, FlowDraggableSheet).
class DesktopPopupScope extends InheritedWidget {
  const DesktopPopupScope({super.key, required super.child});

  static bool of(BuildContext context) =>
      context.getElementForInheritedWidgetOfExactType<DesktopPopupScope>() != null;

  @override
  bool updateShouldNotify(DesktopPopupScope oldWidget) => false;
}

/// A computer's popup: [builder]'s content in a floating card at most [width]
/// wide and as tall as the window allows. Expands smoothly out of the click
/// that opened it when [atPointer] (a menu), else zooms gently in the center
/// (a dialog), using [FlowPopoverMotion] for zero-jank GPU-snapshotted frames.
Future<T?> showDesktopPopup<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  double width = 460,
  bool atPointer = false,
  Offset? anchor,
}) {
  final resolvedAnchor = anchor ?? (atPointer ? DesktopPointer.recentAnchor() : null);
  final radius = BorderRadius.circular(atPointer ? 16 : 18);
  final geometry = PopoverAnchorGeometry();
  const shadowPad = EdgeInsets.fromLTRB(22, 16, 22, 28);

  return showGeneralDialog<T>(
    context: context,
    useRootNavigator: true,
    barrierDismissible: true,
    barrierLabel: 'Close',
    barrierColor: Colors.black.withValues(alpha: resolvedAnchor == null ? 0.48 : 0.10),
    transitionDuration: const Duration(milliseconds: 170),
    pageBuilder: (ctx, anim, _) {
      final size = MediaQuery.sizeOf(ctx);
      final panel = DesktopPopupScope(
        child: Material(
          type: MaterialType.transparency,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: width, maxHeight: size.height - 48),
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: radius,
                border: Border.all(
                  color: Colors.white.withValues(alpha: atPointer ? 0.14 : 0.11),
                  width: 1,
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: atPointer ? 0.56 : 0.46),
                    blurRadius: atPointer ? 32 : 28,
                    spreadRadius: atPointer ? -2 : 0,
                    offset: Offset(0, atPointer ? 12 : 10),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: radius,
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
                  child: builder(ctx),
                ),
              ),
            ),
          ),
        ),
      );

      final motion = FlowPopoverMotion(
        animation: anim,
        geometry: geometry,
        startScale: resolvedAnchor != null ? 0.84 : 0.94,
        exitScale: resolvedAnchor != null ? 0.88 : 0.95,
        child: Padding(padding: shadowPad, child: panel),
      );

      if (resolvedAnchor == null) {
        return Center(child: motion);
      }
      return CustomSingleChildLayout(
        delegate: _PopupLayout(resolvedAnchor, shadowPad, geometry),
        child: motion,
      );
    },
    transitionBuilder: (_, _, _, child) => child,
  );
}

/// A sheet: Flow's bottom sheet on a phone (or an icon-anchored expanding
/// popover when [anchored] / [fromTop] is true); on a computer a floating
/// popup (see [showDesktopPopup]).
Future<T?> showAdaptiveSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool useRootNavigator = false,
  bool isScrollControlled = false,
  bool useSafeArea = false,
  bool anchored = false,
  bool fromTop = false,
  Offset? anchor,
  Color? backgroundColor,
  Color? barrierColor,
  double? elevation,
  ShapeBorder? shape,
  double width = 460,
  bool atPointer = false,
}) {
  final isAnchored = anchored || fromTop;
  if (DesktopShell.computer(context)) {
    return showDesktopPopup<T>(
      context,
      width: width,
      atPointer: atPointer || isAnchored,
      anchor: anchor,
      builder: (ctx) => backgroundColor == null || backgroundColor == Colors.transparent
          ? builder(ctx)
          : ColoredBox(color: backgroundColor, child: builder(ctx)),
    );
  }
  return showFlowSheet<T>(
    context: context,
    useRootNavigator: useRootNavigator,
    isScrollControlled: isScrollControlled,
    useSafeArea: useSafeArea,
    halfOpen: !isAnchored,
    anchored: isAnchored,
    anchor: anchor,
    backgroundColor: backgroundColor,
    barrierColor: barrierColor,
    shape: shape,
    builder: builder,
  );
}

class _PopupLayout extends SingleChildLayoutDelegate {
  _PopupLayout(this.anchor, this.shadowPad, this.geometry);
  final Offset anchor;
  final EdgeInsets shadowPad;
  final PopoverAnchorGeometry geometry;
  static const double _margin = 8;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) => constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size child) {
    final cardW = (child.width - shadowPad.horizontal).clamp(1.0, size.width);
    final cardH = (child.height - shadowPad.vertical).clamp(1.0, size.height);
    var x = anchor.dx;
    if (x + cardW > size.width - _margin) x = anchor.dx - cardW;
    var y = anchor.dy;
    if (y + cardH > size.height - _margin) y = anchor.dy - cardH;
    final cardX = x.clamp(_margin, math.max(_margin, size.width - cardW - _margin));
    final cardY = y.clamp(_margin, math.max(_margin, size.height - cardH - _margin));

    final localX = (anchor.dx - cardX).clamp(0.0, cardW);
    final localY = (anchor.dy - cardY).clamp(0.0, cardH);
    geometry
      ..pivot = Offset(shadowPad.left + localX, shadowPad.top + localY)
      ..nudge = Offset.zero
      ..ready = true;

    return Offset(cardX - shadowPad.left, cardY - shadowPad.top);
  }

  @override
  bool shouldRelayout(_PopupLayout old) => old.anchor != anchor;
}
