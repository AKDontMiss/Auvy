import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart' show SpringDescription, SpringSimulation;
import 'package:auvy/core/desktop/desktop_platform.dart';

/// Apple Liquid Glass oval capsule thumb used globally across all desktop
/// sliders in Auvy.
///
/// Supports two modes:
///  • **Spring mode** (when [lift] is explicitly passed, e.g. via
///    [DesktopGlassSlider]): drives smooth +depth pop-out and 0-depth spring
///    settle-back with hover swell.
///  • **Global theme mode** (when [lift] is `null`, installed in
///    `ThemeData.sliderTheme` on desktop): automatically animates lift from
///    Flutter's built-in `activationAnimation` on press/drag and release so
///    every standard [Slider] in the desktop app gets the glass oval look.
class AppleGlassOvalThumbShape extends SliderComponentShape {
  final double hover;

  /// Explicit lift (`0.0` at rest, `1.0` lifted off the track; may slightly
  /// overshoot on spring). When `null`, derived from `activationAnimation`.
  final double? lift;

  /// Optional accent tint for the subtle lower glass refraction & underglow.
  /// Defaults to `sliderTheme.activeTrackColor` when `null`.
  final Color? accentColor;

  /// Scale multiplier for compact sliders (e.g. mini-player volume).
  final double scale;

  const AppleGlassOvalThumbShape({
    this.hover = 0.0,
    this.lift,
    this.accentColor,
    this.scale = 1.0,
  });

  @override
  Size getPreferredSize(bool isEnabled, bool isDiscrete) =>
      Size(18 * scale, 12 * scale);

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    final canvas = context.canvas;
    final accent = accentColor ?? sliderTheme.activeTrackColor ?? Colors.white;
    final enabled = enableAnimation.value.clamp(0.0, 1.0);
    final h = hover.clamp(0.0, 1.0);

    // When no explicit spring lift is supplied (global SliderTheme usage),
    // curve Flutter's built-in activationAnimation so pressing any Slider
    // pops the oval glass pill outward and releasing fastens it back.
    final rawLift = lift ??
        Curves.easeOutCubic.transform(activationAnimation.value.clamp(0.0, 1.0));
    final l = rawLift.clamp(0.0, 1.0);
    final lScale = rawLift.clamp(-0.08, 1.15);

    final baseW = (17.0 + 2.0 * h) * scale;
    final baseH = (10.5 + 1.0 * h) * scale;
    final width = (baseW + 8.5 * scale * lScale).clamp(13.0 * scale, 30.0 * scale);
    final height = (baseH + 5.2 * scale * lScale).clamp(8.0 * scale, 19.0 * scale);
    final radius = height / 2;

    final rect = Rect.fromCenter(center: center, width: width, height: height);
    final pill = RRect.fromRectAndRadius(rect, Radius.circular(radius));

    // 1. Elevation shadow (+depth lift off the bar, tightens back at 0 depth).
    final shadowOffsetY = lerpDouble(1.0, 5.2, l)! * scale;
    final shadowBlur = lerpDouble(2.8, 11.0, l)! * scale;
    final shadowSpread = lerpDouble(0.0, 1.2, l)! * scale;
    final shadowRect = rect
        .inflate(shadowSpread)
        .shift(Offset(0, shadowOffsetY));
    canvas.drawRRect(
      RRect.fromRectAndRadius(
          shadowRect, Radius.circular(shadowRect.height / 2)),
      Paint()
        ..color = Colors.black
            .withValues(alpha: lerpDouble(0.36, 0.56, l)! * (0.4 + 0.6 * enabled))
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, shadowBlur),
    );

    // Subtle colored refraction cast underneath while lifted.
    if (l > 0.02 && enabled > 0.1) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          rect.shift(Offset(0, 2.5 * l * scale)),
          Radius.circular(radius),
        ),
        Paint()
          ..color = accent.withValues(alpha: 0.24 * l * enabled)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, 7.5 * l * scale),
      );
    }

    // 2. Solid frosted Liquid Glass capsule body: substantial pearl-white glass
    // at rest and still richly frosted/solid when lifted so it never looks hollow.
    final alphaFactor = 0.45 + 0.55 * enabled;
    final topAlpha = lerpDouble(0.98, 0.88, l)! * alphaFactor;
    final midAlpha = lerpDouble(0.92, 0.78, l)! * alphaFactor;
    final botAlpha = lerpDouble(0.95, 0.84, l)! * alphaFactor;
    final bodyPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        stops: const [0.0, 0.48, 1.0],
        colors: [
          Colors.white.withValues(alpha: topAlpha),
          Colors.white.withValues(alpha: midAlpha),
          Color.lerp(Colors.white, accent, 0.14 * l + 0.04)!
              .withValues(alpha: botAlpha),
        ],
      ).createShader(rect);
    canvas.drawRRect(pill, bodyPaint);

    // 3. Inner curved top specular crescent (liquid glass surface sheen).
    canvas.save();
    canvas.clipRRect(pill);
    final sheenRect = Rect.fromLTWH(
      rect.left + 1.4 * scale,
      rect.top + 0.9 * scale,
      (rect.width - 2.8 * scale).clamp(0.0, double.infinity),
      rect.height * 0.46,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(sheenRect, Radius.circular(sheenRect.height / 2)),
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.white.withValues(alpha: lerpDouble(0.70, 0.95, l)! * alphaFactor),
            Colors.white.withValues(alpha: 0.0),
          ],
        ).createShader(sheenRect),
    );

    // 4. Lower internal caustic bounce along the bottom curvature of the lens.
    final causticRect = Rect.fromLTWH(
      rect.left + 2.0 * scale,
      rect.bottom - rect.height * 0.30,
      (rect.width - 4.0 * scale).clamp(0.0, double.infinity),
      rect.height * 0.28,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
          causticRect, Radius.circular(causticRect.height / 2)),
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [
            Color.lerp(Colors.white, accent, 0.22)!
                .withValues(alpha: lerpDouble(0.22, 0.46, l)! * alphaFactor),
            Colors.transparent,
          ],
        ).createShader(causticRect),
    );
    canvas.restore();

    // 5. Crisp glass perimeter bevel rim.
    final borderPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = lerpDouble(1.0, 1.35, l)!
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        stops: const [0.0, 0.5, 1.0],
        colors: [
          Colors.white.withValues(alpha: lerpDouble(0.92, 1.0, l)! * alphaFactor),
          Colors.white.withValues(alpha: lerpDouble(0.42, 0.54, l)! * alphaFactor),
          Colors.white.withValues(alpha: lerpDouble(0.58, 0.78, l)! * alphaFactor),
        ],
      ).createShader(rect);
    canvas.drawRRect(pill, borderPaint);
  }
}

/// Interactive desktop wrapper that gives any child [Slider] the full spring
/// +depth lift / 0-depth fasten Apple Liquid Glass oval thumb + hover track
/// swell. On mobile platforms it renders [child] directly untouched.
class DesktopGlassSlider extends StatefulWidget {
  final Widget child;
  final Color activeTrackColor;
  final Color inactiveTrackColor;
  final Color? accentColor;
  final double baseTrackHeight;
  final double thumbScale;
  final bool enabled;
  final ShowValueIndicator? showValueIndicator;
  final ValueChanged<bool>? onHoverChanged;

  const DesktopGlassSlider({
    super.key,
    required this.child,
    required this.activeTrackColor,
    required this.inactiveTrackColor,
    this.accentColor,
    this.baseTrackHeight = 4.0,
    this.thumbScale = 1.0,
    this.enabled = true,
    this.showValueIndicator,
    this.onHoverChanged,
  });

  @override
  State<DesktopGlassSlider> createState() => _DesktopGlassSliderState();
}

class _DesktopGlassSliderState extends State<DesktopGlassSlider>
    with TickerProviderStateMixin {
  bool _hovered = false;
  bool _pressed = false;

  late final AnimationController _hoverCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 160),
  );
  late final AnimationController _liftCtrl = AnimationController.unbounded(
    vsync: this,
    value: 0.0,
  );

  void _setHovered(bool hovered) {
    if (_hovered == hovered) return;
    _hovered = hovered;
    _hoverCtrl.animateTo(hovered ? 1.0 : 0.0, curve: Curves.easeOutCubic);
    widget.onHoverChanged?.call(hovered);
  }

  void _setLift(bool lifted) {
    final next = lifted && widget.enabled;
    if (_pressed == next) return;
    _pressed = next;
    final spring = SpringDescription(
      mass: 1.0,
      stiffness: next ? 420.0 : 380.0,
      damping: next ? 23.0 : 25.0,
    );
    _liftCtrl.animateWith(
      SpringSimulation(
        spring,
        _liftCtrl.value,
        next ? 1.0 : 0.0,
        _liftCtrl.velocity,
      ),
    );
  }

  @override
  void didUpdateWidget(covariant DesktopGlassSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled && _pressed) _setLift(false);
  }

  @override
  void dispose() {
    _hoverCtrl.dispose();
    _liftCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!DesktopPlatform.isComputer) return widget.child;
    return MouseRegion(
      onEnter: (_) => _setHovered(true),
      onExit: (_) => _setHovered(false),
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: widget.enabled ? (_) => _setLift(true) : null,
        onPointerUp: (_) => _setLift(false),
        onPointerCancel: (_) => _setLift(false),
        child: AnimatedBuilder(
          animation: Listenable.merge([_hoverCtrl, _liftCtrl]),
          builder: (context, child) {
            final hoverT = _hoverCtrl.value.clamp(0.0, 1.0);
            final liftT = _liftCtrl.value;
            final liftClamped = liftT.clamp(0.0, 1.0);
            final base = SliderTheme.of(context);
            return SliderTheme(
              data: base.copyWith(
                trackHeight:
                    widget.baseTrackHeight + 0.8 * hoverT + 1.0 * liftClamped,
                activeTrackColor: widget.activeTrackColor,
                inactiveTrackColor: widget.inactiveTrackColor,
                thumbColor: Colors.white,
                overlayShape: SliderComponentShape.noOverlay,
                activeTickMarkColor: Colors.transparent,
                inactiveTickMarkColor: Colors.transparent,
                showValueIndicator:
                    widget.showValueIndicator ?? base.showValueIndicator,
                thumbShape: AppleGlassOvalThumbShape(
                  hover: hoverT,
                  lift: liftT,
                  accentColor: widget.accentColor ?? widget.activeTrackColor,
                  scale: widget.thumbScale,
                ),
              ),
              child: child!,
            );
          },
          child: widget.child,
        ),
      ),
    );
  }
}
