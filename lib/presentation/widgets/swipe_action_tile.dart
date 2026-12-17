import 'package:flutter/material.dart';
import 'package:auvy/presentation/desktop/desktop_shell.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/providers/search_provider.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/services/haptic_service.dart';
import 'package:auvy/presentation/widgets/queue_fly_overlay.dart';
import 'package:auvy/presentation/widgets/hold_to_open.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:flutter/physics.dart' show SpringSimulation, SpringDescription;

/// One side of a swipeable tile: the pill revealed behind the drag.
class SwipeAction {
  final IconData icon;
  final String label;
  final Color color;
  final void Function(Offset globalTapPosition) onTap;

  /// Queue actions fly an artwork ghost down to the mini-player on trigger.
  final bool flyToMiniPlayer;

  /// For a queue toggle: asked just before [onTap] runs, true when this tap
  /// will take the track out of the queue. The ghost then flies back out of
  /// the queue to the row instead of in.
  final bool Function()? flyRemoves;

  /// The tone of Flow's swipe background on a phone: a queueing action in the
  /// primary container colour, a removal in the error container colour, the
  /// rest in the tertiary one. Worked out from [color] when not given.
  SwipeTone get tone {
    final c = color;
    if (c.r > 0.8 && c.g < 0.5 && c.b < 0.5) return SwipeTone.remove;
    if (c.toARGB32() == 0xFFFFD740) return SwipeTone.queue;
    return SwipeTone.other;
  }

  const SwipeAction({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
    this.flyToMiniPlayer = false,
    this.flyRemoves,
  });
}

enum SwipeTone { queue, remove, other }

/// The app's single swipe-to-reveal tile: drag right for [leftAction], left
/// for [rightAction]. Medium haptic + solid pill at 80px; releasing past that
/// point COMMITS the action directly (no lock-open-then-tap step). Only one
/// tile app-wide is engaged at a time (activeSwipeIdProvider).
/// A null action disables that side entirely (drag is clamped to 0).
class SwipeActionTile extends ConsumerStatefulWidget {
  final String swipeId;
  final Widget child;

  /// Revealed when dragging RIGHT.
  final SwipeAction? leftAction;

  /// Revealed when dragging LEFT.
  final SwipeAction? rightAction;

  final VoidCallback? onTap;

  /// Press-and-hold action (e.g. open the song options menu). The gesture arena
  /// disambiguates this from a tap and a horizontal swipe automatically.
  final VoidCallback? onLongPress;
  final bool enableTapShrink;

  /// Artwork for the queue ghost flight (used by flyToMiniPlayer actions).
  final String? flyImageUrl;

  /// Extra quick actions shown alongside [leftAction] / [rightAction] as hover
  /// buttons on desktop (e.g. "Add to playlist" in Up Next where mobile only
  /// has two swipe directions). Ignored on phones.
  final List<SwipeAction> extraDesktopActions;

  const SwipeActionTile({
    super.key,
    required this.swipeId,
    required this.child,
    this.leftAction,
    this.rightAction,
    this.onTap,
    this.onLongPress,
    this.enableTapShrink = false,
    this.flyImageUrl,
    this.extraDesktopActions = const [],
  });

  @override
  ConsumerState<SwipeActionTile> createState() => _SwipeActionTileState();
}

class _SwipeActionTileState extends ConsumerState<SwipeActionTile>
    with TickerProviderStateMixin {
  // The ValueNotifier drives everything that moves (pills + tile offset) via
  // ValueListenableBuilder — no per-frame setState during a swipe.
  final ValueNotifier<double> _dragExtent = ValueNotifier<double>(0.0);

  /// A computer: the mouse is over the row, so its swipe actions show as
  /// buttons (a swipe is awkward with a mouse).
  bool _hover = false;

  bool _hasTriggeredHaptic = false;
  bool _isDragging = false;

  /// Monotonic gesture generation incremented on every new drag start or reset
  /// so an interrupted swipe-out animation never still commits `action.onTap`.
  int _gestureGen = 0;

  /// The phone's swipe (Flow's, after Material's swipe-to-dismiss): an
  /// unbounded controller the row's offset follows, the finger's speed
  /// measured for a flick, and the row's width it can travel.
  late final AnimationController _flow = AnimationController.unbounded(vsync: this)
    ..addListener(() => _dragExtent.value = _flow.value);
  double _width = 360;
  static const double _flowTrigger = 56;

  void _flowStart() {
    _gestureGen++;
    _isDragging = true;
    _flow.stop();
  }

  void _flowUpdate(DragUpdateDetails d) {
    if (_flow.value == 0) {
      ref.read(activeSwipeIdProvider.notifier).state = widget.swipeId;
    }
    final min = widget.rightAction == null ? 0.0 : -_width;
    final max = widget.leftAction == null ? 0.0 : _width;
    _flow.value = (_flow.value + d.delta.dx).clamp(min, max);
    final past = _flow.value.abs() >= _flowTrigger;
    if (past && !_hasTriggeredHaptic) {
      HapticService.medium();
      _hasTriggeredHaptic = true;
    } else if (!past) {
      _hasTriggeredHaptic = false;
    }
  }

  Future<void> _flowEnd(DragEndDetails d) async {
    _isDragging = false;
    final gen = _gestureGen;
    final x = _flow.value;
    final v = d.primaryVelocity ?? 0;
    // Material's thresholds: past 56 px, or a flick of 125 px/s the same way.
    final toRight = x > 0 && (x >= _flowTrigger || v > 125);
    final toLeft = x < 0 && (x <= -_flowTrigger || v < -125);
    final action = toRight ? widget.leftAction : (toLeft ? widget.rightAction : null);
    if (action == null) {
      _flowBack(v);
      _releaseIfOwner();
      return;
    }
    // Off it goes with the swipe, then the action runs.
    await _flow.animateTo(toRight ? _width : -_width,
        duration: const Duration(milliseconds: 180), curve: Curves.easeOut);
    if (!mounted || _isDragging || gen != _gestureGen) return;
    final box = context.findRenderObject() as RenderBox?;
    final pos = (box != null && box.attached)
        ? box.localToGlobal(Offset(toRight ? 54 : box.size.width - 54, box.size.height / 2))
        : Offset.zero;
    final removes = action.flyToMiniPlayer && (action.flyRemoves?.call() ?? false);
    action.onTap(pos);
    if (action.flyToMiniPlayer) {
      QueueFlyOverlay.fly(context,
          from: pos, imageUrl: widget.flyImageUrl, accent: ref.read(themeProvider), reverse: removes);
    }
    // A removed row leaves the list with the swipe; anything else swings back.
    if (action.tone == SwipeTone.remove) {
      await Future<void>.delayed(const Duration(milliseconds: 350));
      if (!mounted || _isDragging || gen != _gestureGen) return;
    }
    _flowBack(0);
    _releaseIfOwner();
  }

  /// Back to rest on Material's default spring.
  void _flowBack(double velocity) {
    _gestureGen++;
    _hasTriggeredHaptic = false;
    _flow.animateWith(SpringSimulation(
      SpringDescription.withDampingRatio(mass: 1, stiffness: 400, ratio: 1),
      _flow.value,
      0,
      velocity,
    ));
  }

  @override
  void dispose() {
    _flow.dispose();
    _dragExtent.dispose();
    super.dispose();
  }


  void _releaseIfOwner() {
    if (ref.read(activeSwipeIdProvider) == widget.swipeId) {
      ref.read(activeSwipeIdProvider.notifier).state = null;
    }
  }







  @override
  Widget build(BuildContext context) {
    // One-open-at-a-time: close when any other tile starts a swipe.
    ref.listen(activeSwipeIdProvider, (prev, next) {
      if (next != widget.swipeId && _dragExtent.value != 0) {
        _flowBack(0);
      }
    });
    return _flowBuild();

  }

  /// A phone: Flow's swipe. The row slides the whole width with the finger
  /// over one block in the action's tone, its icon and label at the edge the
  /// row left; while it moves the row paints the page colour behind itself.
  Widget _flowBuild() {
    final tones = AccentTones.of(ref.watch(themeProvider));
    final scheme = tones.scheme;
    (Color, Color) colors(SwipeAction a) => switch (a.tone) {
          SwipeTone.queue => (scheme.primaryContainer, scheme.onPrimaryContainer),
          SwipeTone.remove => (scheme.errorContainer, scheme.onErrorContainer),
          SwipeTone.other => (scheme.tertiaryContainer, scheme.onTertiaryContainer),
        };
    final computer = DesktopShell.computer(context);
    final desktopActions = <SwipeAction>[
      if (widget.leftAction != null) widget.leftAction!,
      ...widget.extraDesktopActions,
      if (widget.rightAction != null) widget.rightAction!,
    ];
    return LayoutBuilder(builder: (context, box) {
      _width = box.maxWidth.isFinite ? box.maxWidth : 360;
      final row = GestureDetector(
        // Disable sideways mouse-drag swipe on desktop: hover buttons + right-click
        // replace touch swipes universally so mouse dragging never fights selection
        // or vertical reordering.
        onHorizontalDragStart: computer ? null : (_) => _flowStart(),
        onHorizontalDragUpdate: computer ? null : _flowUpdate,
        onHorizontalDragEnd: computer ? null : _flowEnd,
        onHorizontalDragCancel: computer
            ? null
            : () {
                _isDragging = false;
                _flowBack(0);
                _releaseIfOwner();
              },
        onTap: () {
          if (_isDragging) return;
          widget.onTap?.call();
        },
        // Desktop right-click is handled by the inner HoldToOpen Listener;
        // registering onSecondaryTapUp here as well fired widget.onLongPress
        // twice per right-click (two stacked duplicate menus).
        child: HoldToOpen(
          onHold: widget.onLongPress,
          borderRadius: BorderRadius.circular(12),
          child: ValueListenableBuilder<double>(
            valueListenable: _dragExtent,
            // A computer: the swipe actions as buttons while the mouse is
            // over the row, drawn by the row's own [SwipeHoverSlot] so they
            // take a place in its layout instead of covering what is there.
            child: _SwipeHover(
              shown: computer && _hover,
              buttons: [
                for (final a in desktopActions) _hoverButton(a, colors(a)),
              ],
              child: widget.child,
            ),
            builder: (context, x, child) {
              final action = x > 0 ? widget.leftAction : (x < 0 ? widget.rightAction : null);
              // Consistent curved swipe pill everywhere (matching AlbumPage's
              // rounded row feel even on pages without FlowRowSurface).
              const pillRadius = BorderRadius.all(Radius.circular(14));
              // The same tree at rest and mid-swipe, so the row keeps its state.
              return ClipRRect(
                borderRadius: x == 0 ? BorderRadius.zero : pillRadius,
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: action == null
                          ? const SizedBox.shrink()
                          : Builder(builder: (_) {
                              final (bg, fg) = colors(action);
                              return DecoratedBox(
                                decoration: BoxDecoration(
                                  color: bg,
                                  borderRadius: pillRadius,
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 24),
                                  child: Align(
                                    alignment: x > 0 ? Alignment.centerLeft : Alignment.centerRight,
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(action.icon, color: fg, size: 24),
                                        const SizedBox(width: 8),
                                        Text(action.label,
                                            style: TextStyle(color: fg, fontSize: 14, fontWeight: FontWeight.w500)),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            }),
                    ),
                    Transform.translate(
                      offset: Offset(x, 0),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: x == 0 ? Colors.transparent : tones.page,
                          borderRadius: x == 0 ? BorderRadius.zero : pillRadius,
                        ),
                        child: child,
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      );
      if (!computer || desktopActions.isEmpty) return row;
      return MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: row,
      );
    });
  }

  /// One swipe action as a compact desktop hover button, tinted quietly at rest
  /// and lighting into its action tone on hover.
  Widget _hoverButton(SwipeAction a, (Color, Color) tone) {
    final (bg, fg) = tone;
    return _DesktopHoverActionButton(
      action: a,
      hoverBg: bg,
      hoverFg: fg,
      onInvoke: (pos) {
        HapticService.selection();
        final removes = a.flyToMiniPlayer && (a.flyRemoves?.call() ?? false);
        a.onTap(pos);
        if (a.flyToMiniPlayer && mounted) {
          QueueFlyOverlay.fly(
            context,
            from: pos,
            imageUrl: widget.flyImageUrl,
            accent: ref.read(themeProvider),
            reverse: removes,
          );
        }
      },
    );
  }

}

class _DesktopHoverActionButton extends StatefulWidget {
  const _DesktopHoverActionButton({
    required this.action,
    required this.hoverBg,
    required this.hoverFg,
    required this.onInvoke,
  });

  final SwipeAction action;
  final Color hoverBg;
  final Color hoverFg;
  final void Function(Offset globalPos) onInvoke;

  @override
  State<_DesktopHoverActionButton> createState() => _DesktopHoverActionButtonState();
}

class _DesktopHoverActionButtonState extends State<_DesktopHoverActionButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final isRemove = widget.action.tone == SwipeTone.remove;
    final restFg = isRemove
        ? Colors.redAccent.withValues(alpha: 0.85)
        : Colors.white.withValues(alpha: 0.82);
    return Padding(
      padding: const EdgeInsets.only(left: 5),
      child: Center(
        child: Tooltip(
          message: widget.action.label,
          waitDuration: const Duration(milliseconds: 350),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => setState(() => _hovered = true),
            onExit: (_) => setState(() => _hovered = false),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (d) => widget.onInvoke(d.globalPosition),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: _hovered
                      ? widget.hoverBg
                      : Colors.white.withValues(alpha: 0.08),
                ),
                alignment: Alignment.center,
                child: Icon(
                  widget.action.icon,
                  size: 16,
                  color: _hovered ? widget.hoverFg : restFg,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The hover buttons of the [SwipeActionTile] above, for its [SwipeHoverSlot].
class _SwipeHover extends InheritedWidget {
  const _SwipeHover({required this.shown, required this.buttons, required super.child});
  final bool shown;
  final List<Widget> buttons;

  @override
  bool updateShouldNotify(_SwipeHover old) => old.shown != shown || old.buttons != buttons;
}

/// Where a row of a [SwipeActionTile] shows its swipe actions as buttons on a
/// computer while the mouse is over it: placed by the row in its trailing
/// part, just before the play count, so nothing is covered. Nothing on a
/// phone, or while the mouse is elsewhere.
class SwipeHoverSlot extends StatelessWidget {
  const SwipeHoverSlot({super.key});

  @override
  Widget build(BuildContext context) {
    final hover = context.dependOnInheritedWidgetOfExactType<_SwipeHover>();
    if (hover == null || !hover.shown || hover.buttons.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(right: 10),
      child: Row(mainAxisSize: MainAxisSize.min, children: hover.buttons),
    );
  }
}

/// [trailing] with the row's [SwipeHoverSlot] before it.
Widget withSwipeHover(Widget? trailing) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [const SwipeHoverSlot(), ?trailing],
    );
