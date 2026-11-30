import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// Soft many-sided shapes (cookies, clovers, bursts), after Material 3's shape
/// set: the badge behind a hero mark or an icon, an artist's portrait mask,
/// the two large forms in a setup screen's backdrop.
///
/// A shape is its radius around the centre, sampled once per degree, so any
/// two shapes morph by blending radii, whatever their number of sides.
class ExpressiveShape {
  ExpressiveShape._(this.radii);

  /// Radius at each of [samples] angles, clockwise from the top; the largest
  /// is 1.
  final List<double> radii;

  static const int samples = 360;

  static final ExpressiveShape circle = _build(1, (_) => 1, smooth: 0);

  /// A scalloped circle with [sides] gentle bumps.
  static final ExpressiveShape cookie4 = _build(4, _wave(0.20), smooth: 6);
  static final ExpressiveShape cookie6 = _build(6, _wave(0.13), smooth: 4);
  static final ExpressiveShape cookie9 = _build(9, _wave(0.09), smooth: 2);
  static final ExpressiveShape cookie12 = _build(12, _wave(0.07), smooth: 2);

  /// Round leaves that meet in pinched valleys.
  static final ExpressiveShape clover4 = _build(4, _leaf(0.30), smooth: 7);
  static final ExpressiveShape clover8 = _build(8, _leaf(0.17), smooth: 4);
  static final ExpressiveShape flower = _build(8, _leaf(0.22), smooth: 6);

  /// Pointed stars: sharp, softened, and the eight-point sun.
  static final ExpressiveShape burst = _build(12, _spike(0.18), smooth: 1);
  static final ExpressiveShape softBurst = _build(10, _spike(0.20), smooth: 5);
  static final ExpressiveShape sunny = _build(8, _spike(0.20), smooth: 6);

  // A profile maps the position inside one side (0 at its tip, 0.5 in the
  // valley, 1 at the next tip) to a radius.
  static double Function(double) _wave(double depth) =>
      (u) => 1 - depth * (1 - math.cos(2 * math.pi * u)) / 2;

  static double Function(double) _spike(double depth) =>
      (u) => 1 - depth * (1 - (2 * u - 1).abs());

  static double Function(double) _leaf(double depth) => (u) {
        final x = 1 - (2 * u - 1).abs(); // 0 at the tip, 1 in the valley
        return 1 - depth * (1 - math.sqrt(1 - x * x));
      };

  /// [smooth] is the half-width, in degrees, of the rounding applied to the
  /// profile's corners.
  static ExpressiveShape _build(int sides, double Function(double) profile,
      {required int smooth}) {
    var r = List<double>.generate(samples, (i) {
      final u = (i * sides / samples) % 1.0;
      return profile(u);
    });
    for (var pass = 0; pass < 2 && smooth > 0; pass++) {
      final next = List<double>.filled(samples, 0);
      for (var i = 0; i < samples; i++) {
        var sum = 0.0;
        for (var k = -smooth; k <= smooth; k++) {
          sum += r[(i + k) % samples];
        }
        next[i] = sum / (2 * smooth + 1);
      }
      r = next;
    }
    final peak = r.reduce(math.max);
    return ExpressiveShape._([for (final v in r) v / peak]);
  }

  /// This shape's outline, one unit across and centred on the origin, blended
  /// [t] of the way towards [to].
  Path path({ExpressiveShape? to, double t = 0}) {
    final path = Path();
    for (var i = 0; i < samples; i++) {
      final radius = (to == null ? radii[i] : radii[i] + (to.radii[i] - radii[i]) * t) / 2;
      final angle = 2 * math.pi * i / samples;
      final x = radius * math.sin(angle), y = -radius * math.cos(angle);
      i == 0 ? path.moveTo(x, y) : path.lineTo(x, y);
    }
    return path..close();
  }

  /// Fills the outline, [extent] across, centred on [center] and turned by
  /// [degrees].
  static void paint(Canvas canvas, Path unitPath, Offset center, double extent,
      double degrees, Color color) {
    canvas
      ..save()
      ..translate(center.dx, center.dy)
      ..rotate(degrees * math.pi / 180)
      ..scale(extent);
    canvas.drawPath(unitPath, Paint()..color = color);
    canvas.restore();
  }
}

/// A filled [shape] with [child] centred on it. With [from], it is drawn [t]
/// of the way from that shape, turned by [degrees].
class ExpressiveShapeBox extends StatelessWidget {
  const ExpressiveShapeBox({
    super.key,
    required this.shape,
    required this.size,
    required this.color,
    this.from,
    this.t = 1,
    this.degrees = 0,
    this.child,
  });

  final ExpressiveShape shape;
  final ExpressiveShape? from;
  final double t;
  final double degrees;
  final double size;
  final Color color;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(
        painter: _ShapePainter(from ?? shape, shape, from == null ? 1 : t, degrees, color),
        child: Center(child: child),
      ),
    );
  }
}

class _ShapePainter extends CustomPainter {
  _ShapePainter(this.from, this.to, this.t, this.degrees, this.color);

  final ExpressiveShape from, to;
  final double t, degrees;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    ExpressiveShape.paint(canvas, from.path(to: to, t: t.clamp(0.0, 1.0)),
        size.center(Offset.zero), size.shortestSide, degrees, color);
  }

  @override
  bool shouldRepaint(_ShapePainter old) =>
      old.from != from || old.to != to || old.t != t || old.degrees != degrees || old.color != color;
}

/// Clips its child to [shape] (an artist's portrait in a cookie).
class ExpressiveShapeClipper extends CustomClipper<Path> {
  const ExpressiveShapeClipper(this.shape);

  final ExpressiveShape shape;

  @override
  Path getClip(Size size) => shape.path().transform((Matrix4.identity()
        ..setEntry(0, 0, size.shortestSide)
        ..setEntry(1, 1, size.shortestSide)
        ..setTranslationRaw(size.width / 2, size.height / 2, 0))
      .storage);

  @override
  bool shouldReclip(ExpressiveShapeClipper old) => old.shape != shape;
}
