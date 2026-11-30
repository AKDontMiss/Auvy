import 'package:flutter/material.dart';

import 'package:auvy/presentation/theme/auvy_tokens.dart';
import 'package:auvy/presentation/widgets/expressive_shapes.dart';

/// The pieces the first-run screens share (signing in, picking artists), laid
/// out after Flow's setup screens: a hero badge on a shape, two large shapes
/// in the backdrop, a segmented progress bar with Skip, and one wide action at
/// the bottom. Colours come from the listener's accent; the chrome stays
/// neutral.

/// The accent in the roles these screens use.
class SetupColors {
  SetupColors(Color accent)
      : primary = accent,
        onPrimary = ThemeData.estimateBrightnessForColor(accent) == Brightness.light
            ? Colors.black
            : Colors.white,
        container = Color.alphaBlend(accent.withValues(alpha: 0.30), const Color(0xFF17171A)),
        onContainer = Color.lerp(accent, Colors.white, 0.72)!;

  /// The action button, the progress bar and the brand line.
  final Color primary;
  final Color onPrimary;

  /// The hero badge and what is drawn on it.
  final Color container;
  final Color onContainer;

  /// The two large backdrop shapes: one quiet step above the page.
  static const Color backdrop = Color(0x0CFFFFFF);

  /// A small badge beside the hero.
  static const Color badge = Color(0xFF232326);
}

/// One screen of the setup: its hero's shape and its pair of backdrop shapes.
class SetupStep {
  const SetupStep._(this.index, this.hero, this.near, this.far);

  final int index;
  final ExpressiveShape hero;
  final ExpressiveShape near;
  final ExpressiveShape far;

  static final SetupStep welcome =
      SetupStep._(0, ExpressiveShape.softBurst, ExpressiveShape.flower, ExpressiveShape.cookie6);
  static final SetupStep artists =
      SetupStep._(1, ExpressiveShape.cookie6, ExpressiveShape.cookie6, ExpressiveShape.burst);

  /// The screens with a place in the progress bar.
  static const int count = 2;
}

/// Two large shapes behind the whole screen, in opposite corners. With
/// [progress] they morph and turn from [from]'s pair into [step]'s.
class SetupBackdrop extends StatelessWidget {
  const SetupBackdrop({super.key, required this.step, this.from, this.progress});

  final SetupStep step;
  final SetupStep? from;
  final Animation<double>? progress;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: RepaintBoundary(
        child: CustomPaint(
          size: Size.infinite,
          painter: _BackdropPainter(from ?? step, step, progress ?? kAlwaysCompleteAnimation),
        ),
      ),
    );
  }
}

class _BackdropPainter extends CustomPainter {
  _BackdropPainter(this.from, this.to, this.progress) : super(repaint: progress);

  final SetupStep from, to;
  final Animation<double> progress;

  @override
  void paint(Canvas canvas, Size size) {
    final t = progress.value.clamp(0.0, 1.0);
    final turn = from.index + (to.index - from.index) * t;
    final side = size.shortestSide;
    ExpressiveShape.paint(canvas, from.near.path(to: to.near, t: t), Offset(size.width, 0),
        side * 0.95, 40 * turn, SetupColors.backdrop);
    ExpressiveShape.paint(canvas, from.far.path(to: to.far, t: t), Offset(0, size.height),
        side * 0.70, -30 * turn, SetupColors.backdrop);
  }

  @override
  bool shouldRepaint(_BackdropPainter old) => old.from != from || old.to != to;
}

/// The step's shape with its mark inside. With [from] and [entry] it arrives
/// morphing out of that step's shape, turning and growing into place.
class SetupHero extends StatelessWidget {
  const SetupHero({
    super.key,
    required this.step,
    required this.size,
    required this.colors,
    required this.mark,
    this.from,
    this.entry,
  });

  final SetupStep step;
  final SetupStep? from;
  final Animation<double>? entry;
  final double size;
  final SetupColors colors;
  final Widget mark;

  static const double small = 72;
  static const double large = 220;

  @override
  Widget build(BuildContext context) {
    final entry = this.entry;
    if (entry == null || from == null) {
      return ExpressiveShapeBox(shape: step.hero, size: size, color: colors.container, child: mark);
    }
    return AnimatedBuilder(
      animation: entry,
      child: mark,
      builder: (context, mark) {
        final t = entry.value;
        return Transform.scale(
          scale: 0.86 + 0.14 * t,
          child: ExpressiveShapeBox(
            shape: step.hero,
            from: from!.hero,
            t: t,
            degrees: -45 * (1 - t),
            size: size,
            color: colors.container,
            child: mark,
          ),
        );
      },
    );
  }
}

/// Content that springs in after [index] siblings, so a group lands one by
/// one. Plays once.
class SetupPopIn extends StatefulWidget {
  const SetupPopIn({super.key, required this.index, required this.child});

  final int index;
  final Widget child;

  @override
  State<SetupPopIn> createState() => _SetupPopInState();
}

class _SetupPopInState extends State<SetupPopIn> with SingleTickerProviderStateMixin {
  static const int _staggerMs = 70, _popMs = 420;
  late final AnimationController _controller;
  late final Animation<double> _scale, _fade;

  @override
  void initState() {
    super.initState();
    final total = _staggerMs * widget.index + _popMs;
    final start = _staggerMs * widget.index / total;
    _controller = AnimationController(vsync: this, duration: Duration(milliseconds: total));
    _scale = CurvedAnimation(parent: _controller, curve: Interval(start, 1, curve: Curves.easeOutBack));
    _fade = CurvedAnimation(
        parent: _controller, curve: Interval(start, start + (1 - start) * 0.5, curve: Curves.easeOut));
    _controller.forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ScaleTransition(
        scale: _scale,
        child: FadeTransition(opacity: _fade, child: widget.child),
      );
}

/// A small shape with an icon, beside the hero.
class SetupBadge extends StatelessWidget {
  const SetupBadge({super.key, required this.shape, required this.icon, required this.size});

  final ExpressiveShape shape;
  final IconData icon;
  final double size;

  @override
  Widget build(BuildContext context) => ExpressiveShapeBox(
        shape: shape,
        size: size,
        color: SetupColors.badge,
        child: Icon(icon, size: size * 0.4, color: AuvyTokens.textPrimary),
      );
}

/// The bar across the top: where this screen is in the setup, and Skip.
class SetupTopBar extends StatelessWidget {
  const SetupTopBar({super.key, required this.step, required this.colors, this.onSkip});

  final SetupStep step;
  final SetupColors colors;
  final VoidCallback? onSkip;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 64,
      child: Padding(
        padding: const EdgeInsets.only(left: 24, right: 8),
        child: Row(
          children: [
            Expanded(
              child: Semantics(
                label: 'Step ${step.index + 1} of ${SetupStep.count}',
                child: CustomPaint(
                  size: const Size.fromHeight(6),
                  painter: _ProgressPainter(SetupStep.count, step.index, colors.primary),
                ),
              ),
            ),
            const SizedBox(width: 12),
            // Kept in the layout when there is nothing to skip, so the bar
            // ends at the same place on every step.
            Visibility(
              visible: onSkip != null,
              maintainSize: true,
              maintainAnimation: true,
              maintainState: true,
              child: TextButton(
                onPressed: onSkip,
                style: TextButton.styleFrom(
                  foregroundColor: colors.primary,
                  // On the theme's own label style, so the family follows the app's.
                  textStyle: Theme.of(context)
                      .textTheme
                      .labelLarge
                      ?.copyWith(fontSize: AuvyTokens.fontMd, fontWeight: FontWeight.w600),
                ),
                child: const Text('Skip'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Rounded segments, one per step: filled up to the current one, which is
/// drawn wider.
class _ProgressPainter extends CustomPainter {
  _ProgressPainter(this.count, this.current, this.color);

  final int count, current;
  final Color color;

  static const double _gap = 4, _currentWeight = 2.4;

  @override
  void paint(Canvas canvas, Size size) {
    final total = (count - 1) + _currentWeight;
    final available = size.width - _gap * (count - 1);
    final radius = Radius.circular(size.height / 2);
    var x = 0.0;
    for (var i = 0; i < count; i++) {
      final width = available * (i == current ? _currentWeight : 1) / total;
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(x, 0, width, size.height), radius),
        Paint()..color = i <= current ? color : AuvyTokens.raised,
      );
      x += width + _gap;
    }
  }

  @override
  bool shouldRepaint(_ProgressPainter old) =>
      old.count != count || old.current != current || old.color != color;
}

/// The one wide action at the bottom of a setup screen. Disabled it turns
/// quiet and keeps its label (which then says what is still needed); [busy]
/// shows a spinner beside the label and takes no presses.
class SetupActionButton extends StatelessWidget {
  const SetupActionButton({
    super.key,
    required this.label,
    required this.colors,
    required this.onPressed,
    this.leading,
    this.trailing,
    this.busy = false,
  });

  final String label;
  final SetupColors colors;
  final VoidCallback? onPressed;
  final IconData? leading;
  final IconData? trailing;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 56,
      width: double.infinity,
      child: FilledButton(
        onPressed: busy ? null : onPressed,
        style: FilledButton.styleFrom(
          backgroundColor: colors.primary,
          foregroundColor: colors.onPrimary,
          // Busy keeps the accent, dimmed: the action was taken and is under
          // way. Otherwise a disabled button is neutral.
          disabledBackgroundColor:
              busy ? colors.primary.withValues(alpha: 0.55) : AuvyTokens.raised,
          disabledForegroundColor:
              busy ? colors.onPrimary.withValues(alpha: 0.9) : AuvyTokens.textMuted,
          shape: const StadiumBorder(),
          padding: const EdgeInsets.symmetric(horizontal: 24),
          // On the theme's own label style, so the family follows the app's.
          textStyle: Theme.of(context)
              .textTheme
              .labelLarge
              ?.copyWith(fontSize: AuvyTokens.fontLg, fontWeight: FontWeight.w600),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (busy) ...[
              SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(
                    strokeWidth: 2.2, color: colors.onPrimary.withValues(alpha: 0.9)),
              ),
              const SizedBox(width: 12),
            ] else if (leading != null) ...[
              Icon(leading, size: 22),
              const SizedBox(width: 8),
            ],
            Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis)),
            if (!busy && trailing != null) ...[
              const SizedBox(width: 8),
              Icon(trailing, size: 22),
            ],
          ],
        ),
      ),
    );
  }
}

/// A screen's large title and the sentence under it.
class SetupCopy extends StatelessWidget {
  const SetupCopy({super.key, required this.title, required this.subtitle, this.display = false});

  final String title;
  final String subtitle;

  /// The welcome's larger title.
  final bool display;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          title,
          style: TextStyle(
            color: AuvyTokens.textPrimary,
            fontSize: display ? AuvyTokens.fontDisplay : AuvyTokens.font4xl,
            fontWeight: FontWeight.w600,
            height: 1.15,
          ),
        ),
        SizedBox(height: display ? 10 : 12),
        Text(
          subtitle,
          style: const TextStyle(
            color: AuvyTokens.textSecondary,
            fontSize: AuvyTokens.fontLg,
            fontWeight: FontWeight.w400,
            height: 1.5,
          ),
        ),
      ],
    );
  }
}

/// The corners of row [index] of [count] stacked in one group: large on the
/// group's outer corners, small where two rows meet.
BorderRadius setupRowRadius(int index, int count) {
  const outer = Radius.circular(20), inner = Radius.circular(6);
  return BorderRadius.vertical(
    top: index == 0 ? outer : inner,
    bottom: index == count - 1 ? outer : inner,
  );
}
