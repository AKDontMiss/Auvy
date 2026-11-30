import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:auvy/presentation/widgets/flow_sheet_route.dart';

import 'package:auvy/presentation/desktop/desktop_shell.dart';

/// Where the last click landed, so a menu opens beside it as a computer's
/// context menu does. Fed by a global pointer route (see [listen]).
class DesktopPointer {
  DesktopPointer._();
  static Offset? lastDown;
  static bool _listening = false;

  /// Starts following clicks; safe to call repeatedly.
  static void listen() {
    if (_listening) return;
    _listening = true;
    GestureBinding.instance.pointerRouter.addGlobalRoute((event) {
      if (event is PointerDownEvent) lastDown = event.position;
    });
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
/// wide and as tall as the window allows. Beside the click that opened it
/// when [atPointer] (a menu), else centred (a dialog). A click outside or Esc
/// closes it; the content closes it with Navigator.pop, as it closes a sheet.
Future<T?> showDesktopPopup<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  double width = 460,
  bool atPointer = false,
}) {
  final anchor = atPointer ? DesktopPointer.lastDown : null;
  final radius = BorderRadius.circular(atPointer ? 14 : 18);
  return showGeneralDialog<T>(
    context: context,
    useRootNavigator: true,
    barrierDismissible: true,
    barrierLabel: 'Close',
    barrierColor: Colors.black.withValues(alpha: anchor == null ? 0.48 : 0.08),
    transitionDuration: const Duration(milliseconds: 140),
    pageBuilder: (ctx, _, _) {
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
                  color: Colors.white.withValues(alpha: atPointer ? 0.13 : 0.10),
                  width: 1,
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: atPointer ? 0.56 : 0.48),
                    blurRadius: atPointer ? 28 : 36,
                    offset: Offset(0, atPointer ? 10 : 14),
                  ),
                ],
              ),
              child: ClipRRect(borderRadius: radius, child: builder(ctx)),
            ),
          ),
        ),
      );
      if (anchor == null) return Center(child: panel);
      return CustomSingleChildLayout(delegate: _PopupLayout(anchor), child: panel);
    },
    transitionBuilder: (ctx, anim, _, child) {
      final curved = CurvedAnimation(parent: anim, curve: Curves.easeOutCubic);
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween(begin: 0.96, end: 1.0).animate(curved),
          alignment: anchor == null ? Alignment.center : Alignment.topLeft,
          child: child,
        ),
      );
    },
  );
}

/// A sheet: Flow's bottom sheet on a phone; on a computer a centred popup
/// (see [showDesktopPopup]), not a panel rising from the window's bottom
/// edge. Takes `showModalBottomSheet`'s arguments; [width] is the popup's.
Future<T?> showAdaptiveSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool useRootNavigator = false,
  bool isScrollControlled = false,
  bool useSafeArea = false,
  Color? backgroundColor,
  Color? barrierColor,
  double? elevation,
  ShapeBorder? shape,
  double width = 460,
  bool atPointer = false,
}) {
  if (DesktopShell.computer(context)) {
    return showDesktopPopup<T>(
      context,
      width: width,
      atPointer: atPointer,
      builder: (ctx) => backgroundColor == null || backgroundColor == Colors.transparent
          ? builder(ctx)
          : ColoredBox(color: backgroundColor, child: builder(ctx)),
    );
  }
  // Flow's sheet motion and one drag-to-close for every sheet.
  return showFlowSheet<T>(
    context: context,
    useRootNavigator: useRootNavigator,
    isScrollControlled: isScrollControlled,
    useSafeArea: useSafeArea,
    // A tall sheet opens half way and grows as it is pulled up.
    halfOpen: true,
    backgroundColor: backgroundColor,
    barrierColor: barrierColor,
    shape: shape,
    builder: builder,
  );
}

class _PopupLayout extends SingleChildLayoutDelegate {
  _PopupLayout(this.anchor);
  final Offset anchor;
  static const double _margin = 8;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) => constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size child) {
    var x = anchor.dx;
    if (x + child.width > size.width - _margin) x = anchor.dx - child.width;
    var y = anchor.dy;
    if (y + child.height > size.height - _margin) y = anchor.dy - child.height;
    return Offset(
      x.clamp(_margin, (size.width - child.width - _margin).clamp(_margin, double.infinity)),
      y.clamp(_margin, (size.height - child.height - _margin).clamp(_margin, double.infinity)),
    );
  }

  @override
  bool shouldRelayout(_PopupLayout old) => old.anchor != anchor;
}
