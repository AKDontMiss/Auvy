import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// Shows, on a computer, that the pointer is over a seek bar and not over
/// what surrounds it (the desktop player bar opens the full player on a
/// click): a ↔ pointer, a soft band behind the bar, a mark where a click
/// would land and the time it would jump to. Wraps any seek slider; a touch
/// screen never hovers, so on a phone nothing changes.
class SeekHover extends StatefulWidget {
  const SeekHover({
    super.key,
    required this.child,
    required Duration this.total,
    required this.color,
    this.inset = 0,
    this.onHoverChanged,
  }) : level = null;

  /// The same for a level slider (volume): the level a click there sets.
  const SeekHover.level({
    super.key,
    required this.child,
    required String Function(double fraction) this.level,
    required this.color,
    this.inset = 0,
    this.onHoverChanged,
  }) : total = null;

  final Widget child;

  /// The length of what is playing; nothing is shown when it is unknown.
  final Duration? total;

  /// For a level slider: the text for a fraction across it.
  final String Function(double fraction)? level;
  final Color color;

  /// How far in from each side the slider's track starts, so the time shown
  /// is the one a click there seeks to.
  final double inset;
  final ValueChanged<bool>? onHoverChanged;

  /// The time a click at [x] across a bar [width] wide seeks to.
  static Duration timeAt(double x, double width, double inset, Duration total) {
    final span = width - 2 * inset;
    if (span <= 0 || total <= Duration.zero) return Duration.zero;
    final f = ((x - inset) / span).clamp(0.0, 1.0);
    return Duration(milliseconds: (total.inMilliseconds * f).round());
  }

  /// The fraction across the track a click at [x] lands on.
  static double fractionAt(double x, double width, double inset) {
    final span = width - 2 * inset;
    return span <= 0 ? 0 : ((x - inset) / span).clamp(0.0, 1.0);
  }

  static String label(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes % 60;
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return h > 0 ? '$h:${m.toString().padLeft(2, '0')}:$s' : '${d.inMinutes}:$s';
  }

  @override
  State<SeekHover> createState() => _SeekHoverState();
}

class _SeekHoverState extends State<SeekHover> {
  double? _x;

  void _set(double? x) {
    final was = _x != null;
    setState(() => _x = x);
    if (was != (x != null)) widget.onHoverChanged?.call(x != null);
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.total;
    final seekable = widget.level != null || (total != null && total > Duration.zero);
    return LayoutBuilder(builder: (context, c) {
      final w = c.maxWidth;
      final x = _x;
      final on = x != null && seekable && w.isFinite;
      return MouseRegion(
        cursor: seekable ? SystemMouseCursors.resizeLeftRight : MouseCursor.defer,
        onHover: (e) => _set(e.localPosition.dx),
        onExit: (_) => _set(null),
        // A held button sends no hover events: without this the time stayed
        // where a drag began. Mouse only; a touch never shows it.
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (e) {
            if (e.kind == PointerDeviceKind.mouse) _set(e.localPosition.dx);
          },
          onPointerMove: (e) {
            if (e.kind == PointerDeviceKind.mouse) _set(e.localPosition.dx);
          },
          child: Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.center,
          children: [
            // A slim strip along the track, not a block around the widget.
            Positioned.fill(
              child: IgnorePointer(
                child: Center(
                  child: AnimatedOpacity(
                    opacity: on ? 1 : 0,
                    duration: const Duration(milliseconds: 160),
                    child: Container(
                      height: 12,
                      decoration: BoxDecoration(
                        color: widget.color.withValues(alpha: 0.07),
                        borderRadius: BorderRadius.circular(6),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            widget.child,
            if (on) ...[
              // Where a click lands.
              Positioned(
                left: x.clamp(widget.inset, w - widget.inset) - 1,
                top: 0,
                bottom: 0,
                child: IgnorePointer(
                  child: Center(
                    child: Container(
                      width: 2,
                      height: 10,
                      decoration: BoxDecoration(
                        color: widget.color.withValues(alpha: 0.75),
                        borderRadius: BorderRadius.circular(1),
                      ),
                    ),
                  ),
                ),
              ),
              // The time it jumps to, above the bar.
              Positioned(
                left: (x - 24).clamp(0.0, (w - 48).clamp(0.0, double.infinity)),
                top: -24,
                width: 48,
                child: IgnorePointer(
                  child: Center(
                    child: Container(
                      key: const ValueKey('seek_hover_time'),
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: const Color(0xE6202020),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        widget.level != null
                            ? widget.level!(SeekHover.fractionAt(x, w, widget.inset))
                            : SeekHover.label(SeekHover.timeAt(x, w, widget.inset, total!)),
                        maxLines: 1,
                        softWrap: false,
                        style: const TextStyle(
                            color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
        ),
      );
    });
  }
}
