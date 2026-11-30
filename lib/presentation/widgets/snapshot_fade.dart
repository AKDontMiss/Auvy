import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Fades [child] the cheap way while it moves.
///
/// An Opacity between 0 and 1 renders its whole subtree into an offscreen
/// layer, and Impeller keeps no raster cache, so a fading page is drawn
/// twice from scratch on every frame; for a full-screen page that is most of
/// a frame's raster time. While
/// [snapshot] is on, the child is captured once as an image and each frame
/// draws that image with the opacity on its paint: one textured quad. The
/// image is taken again only if the child itself repaints. Off, the child is
/// drawn live, with an ordinary opacity layer only below full opacity.
///
/// Turn [snapshot] on only while the child moves (Flutter's own zoom page
/// transition does the same).
class SnapshotFade extends StatefulWidget {
  const SnapshotFade({
    super.key,
    required this.opacity,
    required this.snapshot,
    required this.child,
  });

  final double opacity;
  final bool snapshot;
  final Widget child;

  @override
  State<SnapshotFade> createState() => _SnapshotFadeState();
}

class _SnapshotFadeState extends State<SnapshotFade> {
  late final SnapshotController _controller =
      SnapshotController(allowSnapshotting: widget.snapshot);

  @override
  void didUpdateWidget(SnapshotFade oldWidget) {
    super.didUpdateWidget(oldWidget);
    _controller.allowSnapshotting = widget.snapshot;
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SnapshotWidget(
      controller: _controller,
      // A child that can't be captured is drawn live rather than throwing.
      mode: SnapshotMode.permissive,
      painter: _AlphaPainter(widget.opacity.clamp(0.0, 1.0)),
      child: widget.child,
    );
  }
}

class _AlphaPainter extends SnapshotPainter {
  _AlphaPainter(this.opacity);
  final double opacity;

  @override
  void paintSnapshot(PaintingContext context, Offset offset, Size size, ui.Image image,
      Size sourceSize, double pixelRatio) {
    if (opacity <= 0) return;
    final src = Rect.fromLTWH(0, 0, sourceSize.width, sourceSize.height);
    final dst = Rect.fromLTWH(offset.dx, offset.dy, size.width, size.height);
    final paint = Paint()
      ..filterQuality = FilterQuality.medium
      ..color = Color.fromRGBO(0, 0, 0, opacity);
    context.canvas.drawImageRect(image, src, dst, paint);
  }

  @override
  void paint(PaintingContext context, Offset offset, Size size, PaintingContextCallback painter) {
    if (opacity <= 0) return;
    if (opacity >= 1) {
      painter(context, offset);
    } else {
      context.pushOpacity(offset, (opacity * 255).round(), painter);
    }
  }

  @override
  bool shouldRepaint(covariant _AlphaPainter oldPainter) => oldPainter.opacity != opacity;
}

/// [child] blurred by [sigma], the blur drawn once and then reused as an
/// image. A live blur renders offscreen on every frame anything around it
/// moves (Impeller keeps no raster cache); this captures it again only when
/// the child itself repaints or [sigma] changes. Plain [child] at no blur.
class BakedBlur extends StatefulWidget {
  const BakedBlur({super.key, required this.sigma, required this.child});
  final double sigma;
  final Widget child;

  @override
  State<BakedBlur> createState() => _BakedBlurState();
}

class _BakedBlurState extends State<BakedBlur> {
  final SnapshotController _controller = SnapshotController(allowSnapshotting: true);

  @override
  void didUpdateWidget(covariant BakedBlur oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((widget.sigma - oldWidget.sigma).abs() >= 0.05) {
      _controller.clear();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // One shape whatever the sigma, so a line's subtree is never rebuilt
    // when its blur starts or stops.
    final s = widget.sigma < 0.05 ? 0.0 : widget.sigma;
    // A sharp line is drawn live: nothing in it is worth a capture.
    _controller.allowSnapshotting = s > 0;
    return SnapshotWidget(
      controller: _controller,
      mode: SnapshotMode.permissive,
      child: ImageFiltered(
        enabled: s > 0,
        imageFilter: ui.ImageFilter.blur(sigmaX: s, sigmaY: s),
        child: widget.child,
      ),
    );
  }
}

