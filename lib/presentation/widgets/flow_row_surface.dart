import 'package:flutter/material.dart';

import 'package:auvy/presentation/desktop/desktop_hover.dart';
import 'package:auvy/presentation/desktop/desktop_shell.dart';

/// Whether the mouse is over the row this sits in (a computer's
/// FlowRowSurface), for a row that shows more under the pointer: the track
/// number turns into a play button, say. False on a phone.
class RowHover extends InheritedWidget {
  const RowHover({super.key, required this.hovered, required super.child});
  final bool hovered;

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<RowHover>()?.hovered ?? false;

  @override
  bool updateShouldNotify(RowHover old) => old.hovered != hovered;
}

/// A list row's rounded block that answers a press the way Flow's rows do
/// (Material 3 Expressive): while a finger is down its corners round out and it
/// sinks a little, and on release it springs back.
///
/// Watches the pointer itself rather than taking the tap, so whatever handles
/// the row (tap, hold, swipe) still gets every gesture.
class FlowRowSurface extends StatefulWidget {
  const FlowRowSurface({
    super.key,
    required this.child,
    this.radius = 10,
    this.pressedRadius = 24,
    this.enabled = true,
  });

  final Widget child;
  final double radius;
  final double pressedRadius;

  /// Off (the computer's table rows): the child as it is.
  final bool enabled;

  @override
  State<FlowRowSurface> createState() => _FlowRowSurfaceState();
}

class _FlowRowSurfaceState extends State<FlowRowSurface> {
  bool _pressed = false;
  bool _hovered = false;

  void _set(bool v) {
    if (_pressed != v) setState(() => _pressed = v);
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    // A computer: StreameX's subtle specular row hover + quiet rim glow +
    // tactile press dip, while telling the row's own parts (see RowHover)
    // without washing out text or artwork.
    if (DesktopShell.computer(context)) {
      return StreamexRowHover(
        borderRadius: BorderRadius.circular(widget.radius),
        onHoverChanged: (v) {
          if (_hovered != v && mounted) setState(() => _hovered = v);
        },
        child: RowHover(
          hovered: _hovered,
          child: widget.child,
        ),
      );
    }
    return Listener(
      onPointerDown: (_) => _set(true),
      onPointerUp: (_) => _set(false),
      onPointerCancel: (_) => _set(false),
      child: AnimatedScale(
        scale: _pressed ? 0.97 : 1.0,
        duration: Duration(milliseconds: _pressed ? 120 : 380),
        curve: _pressed ? Curves.easeOut : Curves.elasticOut,
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: _pressed ? widget.pressedRadius : widget.radius),
          duration: Duration(milliseconds: _pressed ? 140 : 420),
          curve: _pressed ? Curves.easeOut : Curves.easeOutBack,
          builder: (context, r, child) => ClipRRect(
            borderRadius: BorderRadius.circular(r.clamp(0.0, 40.0)),
            child: child,
          ),
          child: widget.child,
        ),
      ),
    );
  }
}
