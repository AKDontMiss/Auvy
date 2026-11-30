import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/services/haptic_service.dart';
import 'package:auvy/presentation/widgets/coach_marks.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';

/// The tab bar: a floating glass capsule with a glass lens over the selected
/// tab, after Apple's Liquid Glass tab bars (Auvy's own; Flow has no such
/// bar). The lens springs from tab to tab and stretches
/// while it travels; a finger can also slide it along the bar, and lifting
/// selects the tab under it.
///
/// Glass without a live blur: the capsule is a translucent tint of the page
/// colour with a top sheen and a hairline edge. A BackdropFilter over the
/// scrolling pages would blur again on every scrolled frame.
class AuvyNavBar extends ConsumerStatefulWidget {
  final int currentIndex;
  final Function(int) onTap;

  const AuvyNavBar({
    super.key,
    required this.currentIndex,
    required this.onTap,
  });

  static const items = [
    (Icons.home_outlined, Icons.home_rounded, 'Home'),
    (Icons.search_outlined, Icons.search_rounded, 'Search'),
    (Icons.library_music_outlined, Icons.library_music_rounded, 'Library'),
  ];

  /// The capsule's geometry, shared with anything that aims at a tab (the
  /// "added to Library" flight).
  static const double barHeight = 64;
  static const double capsuleHeight = 58;
  static const double sideMargin = 22;
  static const double inset = 4;

  /// The space kept under the bar for a bottom system inset of [inset]. A
  /// home indicator's inset (34 pt on a Face ID iPhone) lifted the capsule
  /// well clear of it, leaving an empty band below; the system's own tab bars
  /// let the indicator sit under them, so the bar takes [_indicatorOverlap]
  /// of a tall inset. A small inset (Android gesture or button navigation)
  /// is kept whole.
  static double bottomGap(double inset) =>
      (!kIsWeb && Platform.isIOS && inset >= 24) ? inset - _indicatorOverlap : inset;
  static const double _indicatorOverlap = 16;

  /// Centre of tab [index] on screen, for a screen of [size] with bottom
  /// system inset [bottomInset].
  static Offset tabCentre(int index, Size size, double bottomInset) {
    final slot = (size.width - 2 * (sideMargin + inset)) / items.length;
    return Offset(
      sideMargin + inset + slot * (index + 0.5),
      size.height - bottomGap(bottomInset) - barHeight / 2,
    );
  }

  @override
  ConsumerState<AuvyNavBar> createState() => _AuvyNavBarState();
}

class _AuvyNavBarState extends ConsumerState<AuvyNavBar> with SingleTickerProviderStateMixin {
  /// The lens's position in tabs (0 = first tab), unbounded so the spring
  /// can overshoot a little.
  late final AnimationController _lens =
      AnimationController.unbounded(vsync: this, value: widget.currentIndex.toDouble());

  // A touch of bounce, as Apple's lens has.
  static final SpringDescription _spring =
      SpringDescription.withDampingRatio(mass: 1, stiffness: 520, ratio: 0.72);

  bool _dragging = false;
  int _lastHapticSlot = -1;

  @override
  void didUpdateWidget(AuvyNavBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.currentIndex != widget.currentIndex && !_dragging) {
      _springTo(widget.currentIndex);
    }
  }

  void _springTo(int index) {
    _lens.animateWith(
        SpringSimulation(_spring, _lens.value, index.toDouble(), _lens.velocity));
  }

  @override
  void dispose() {
    _lens.dispose();
    super.dispose();
  }

  double _slotAt(double x, double slot) =>
      ((x - AuvyNavBar.inset) / slot - 0.5).clamp(0.0, AuvyNavBar.items.length - 1.0);

  @override
  Widget build(BuildContext context) {
    final themeColor = ref.watch(themeProvider);
    final tones = AccentTones.of(themeColor);
    final scheme = tones.scheme;
    final pureBlack = ref.watch(pureBlackProvider);
    final base = pureBlack ? Colors.black : tones.page;

    return SizedBox(
      height: AuvyNavBar.barHeight,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(AuvyNavBar.sideMargin, 2, AuvyNavBar.sideMargin, 4),
        child: LayoutBuilder(builder: (context, c) {
          final n = AuvyNavBar.items.length;
          final slot = (c.maxWidth - 2 * AuvyNavBar.inset) / n;
          final r = c.maxHeight / 2;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (d) {
              final i = _slotAt(d.localPosition.dx, slot).round();
              HapticService.selection();
              widget.onTap(i);
              // A tap on the tab already shown still answers (to the top,
              // reload); the lens just stays.
              if (i == widget.currentIndex) _springTo(i);
            },
            onHorizontalDragStart: (d) {
              _dragging = true;
              _lens.stop();
              _lastHapticSlot = _lens.value.round();
            },
            onHorizontalDragUpdate: (d) {
              _lens.value = _slotAt(d.localPosition.dx, slot);
              final s = _lens.value.round();
              if (s != _lastHapticSlot) {
                _lastHapticSlot = s;
                HapticService.selection();
              }
            },
            onHorizontalDragEnd: (d) {
              _dragging = false;
              final i = _lens.value.round();
              _springTo(i);
              if (i != widget.currentIndex) widget.onTap(i);
            },
            onHorizontalDragCancel: () {
              _dragging = false;
              _springTo(widget.currentIndex);
            },
            child: Stack(
              children: [
                // The capsule: drawn once, never with the lens.
                Positioned.fill(
                  child: RepaintBoundary(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(r),
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          // Denser and a step lighter than the page, so it
                          // reads as its own surface over any content.
                          colors: [
                            Color.alphaBlend(Colors.white.withValues(alpha: 0.16), base)
                                .withValues(alpha: 0.96),
                            Color.alphaBlend(Colors.white.withValues(alpha: 0.10), base)
                                .withValues(alpha: 0.97),
                          ],
                        ),
                        border: Border.all(color: Colors.white.withValues(alpha: 0.18), width: 0.8),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.38),
                            blurRadius: 22,
                            offset: const Offset(0, 8),
                          ),
                        ],
                      ),
                      // The sheen along the top edge.
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(r),
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: const Alignment(0, 0.1),
                            colors: [
                              Colors.white.withValues(alpha: 0.10),
                              Colors.white.withValues(alpha: 0.0),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                // The lens and the tabs over it.
                Positioned.fill(
                  child: AnimatedBuilder(
                    animation: _lens,
                    builder: (context, _) {
                      final p = _lens.value;
                      // Stretches with its speed, up to a quarter wider and
                      // a little flatter, as liquid glass does in motion.
                      final speed = _dragging ? 0.0 : _lens.velocity.abs();
                      final stretch = (speed * 0.035).clamp(0.0, 0.25);
                      final lensW = (slot - 4) * (1 + stretch);
                      final lensH = (c.maxHeight - 2 * AuvyNavBar.inset) * (1 - stretch * 0.25);
                      final cx = AuvyNavBar.inset + slot * (p + 0.5);
                      return Stack(
                        children: [
                          Positioned(
                            left: cx - lensW / 2,
                            top: (c.maxHeight - lensH) / 2,
                            width: lensW,
                            height: lensH,
                            child: _Lens(color: scheme.primaryContainer),
                          ),
                          for (int i = 0; i < n; i++)
                            Positioned(
                              left: AuvyNavBar.inset + slot * i,
                              width: slot,
                              top: 0,
                              bottom: 0,
                              // Anchored so the walkthrough can spotlight each
                              // tab where it actually is.
                              child: CoachAnchor(
                                id: 'nav.$i',
                                child: _Tab(
                                  index: i,
                                  // 1 under the lens, 0 a tab away.
                                  near: (1 - (p - i).abs()).clamp(0.0, 1.0),
                                  scheme: scheme,
                                ),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ),
              ],
            ),
          );
        }),
      ),
    );
  }
}

class _Lens extends StatelessWidget {
  const _Lens({required this.color});
  final Color color;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color.alphaBlend(Colors.white.withValues(alpha: 0.14), color),
            color,
          ],
        ),
        border: Border.all(color: Colors.white.withValues(alpha: 0.18), width: 0.8),
      ),
    );
  }
}

class _Tab extends StatelessWidget {
  const _Tab({required this.index, required this.near, required this.scheme});
  final int index;
  final double near;
  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    final (icon, selectedIcon, label) = AuvyNavBar.items[index];
    // Unselected tabs in near-white, the selected one in the lens's own
    // on-colour: both read clearly on the glass.
    final color = Color.lerp(
        Colors.white.withValues(alpha: 0.80), scheme.onPrimaryContainer, near)!;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(near > 0.5 ? selectedIcon : icon, color: color, size: 24),
        const SizedBox(height: 2),
        Text(
          label,
          style: TextStyle(
            color: color,
            fontSize: 11.5,
            fontWeight: FontWeight.lerp(FontWeight.w500, FontWeight.w700, near),
            height: 1.1,
          ),
        ),
      ],
    );
  }
}
