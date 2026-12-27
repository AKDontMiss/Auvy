import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/providers/player_provider.dart';
import 'package:auvy/services/haptic_service.dart';
import 'package:auvy/presentation/widgets/auvy_image.dart';
import 'package:auvy/core/app_navigation.dart';
import 'package:auvy/presentation/desktop/desktop_shell.dart';

/// Bumped once per landed ghost. MiniPlayer listens and plays a dock-style
/// scale pop when it changes.
final miniPlayerBounceProvider = StateProvider<int>((_) => 0);

/// The Queue button in the desktop player bar. On a computer the ghost lands
/// there, since the bar's artwork sits in a different place than a phone's
/// mini-player.
final GlobalKey desktopQueueButtonKey = GlobalKey(debugLabel: 'desktopQueueButton');

/// Flies a small artwork ghost from a swipe-action pill down into the
/// mini-player — same shrink-toward-the-bar language as the player dismiss.
class QueueFlyOverlay {
  QueueFlyOverlay._();

  /// Fly from the center of [context]'s render box (for buttons and tiles that
  /// add to the queue directly). Falls back to the lower center of the screen
  /// when the widget can't be measured (e.g. the parent of a sheet that just
  /// closed). Returns false when nothing flew (no mini-player to land on), so the
  /// caller can show a toast instead.
  static bool flyFrom(BuildContext context,
      {String? imageUrl, Color? accent, bool reverse = false}) {
    if (!context.mounted) return false;
    Offset from;
    final ro = context.findRenderObject();
    if (ro is RenderBox && ro.attached && ro.hasSize && ro.size.height < 200) {
      from = ro.localToGlobal(ro.size.center(Offset.zero));
    } else {
      // Whole-page context or unmeasurable widget: rise from the lower third,
      // where a sheet/menu just was.
      final media = MediaQuery.of(context);
      from = Offset(media.size.width / 2, media.size.height * 0.72);
    }
    return fly(context,
        from: from, imageUrl: imageUrl, accent: accent, reverse: reverse);
  }

  /// [reverse] plays the flight backwards, out of the queue to [from], for a
  /// tap that took the track out of the queue.
  static bool fly(BuildContext context,
      {required Offset from, String? imageUrl, Color? accent, bool reverse = false}) {
    if (!context.mounted) return false;
    final container = ProviderScope.containerOf(context, listen: false);
    final player = container.read(playerProvider);
    // No mini-player on screen (no song, dismissed, covered by PlayerPage, or
    // covered by the keyboard): nothing to fly to.
    if (player.currentSong == null || !player.miniPlayerVisible) return false;
    if (!DesktopShell.computer(context) && AppNavigation.isPlayerOpen) return false;
    if (MediaQuery.of(context).viewInsets.bottom > 0) return false;

    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return false;
    // Measure from the root overlay so nested scaffolds can't skew the insets.
    final media = MediaQuery.of(overlay.context);

    final Offset target;
    if (DesktopShell.computer(context)) {
      // A computer: the Queue button in the player bar. The bar is hidden
      // while the full player or lyrics fill the centre, and then there is
      // nothing to land on.
      final box = desktopQueueButtonKey.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) return false;
      target = box.localToGlobal(box.size.center(Offset.zero));
    } else {
      // Matches main_layout's mini-player geometry: the bar sits at
      // bottom = nav bar (70 + bottom inset) + 10, height 64, side margin 12,
      // with its 46px artwork about 9px in; land on the artwork's center.
      final double navBarHeight = 70.0 + media.padding.bottom;
      target = Offset(
        12.0 + 8.0 + 24.0,
        media.size.height - (navBarHeight + 10.0) - 32.0,
      );
    }

    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) => _QueueFlyGhost(
        from: from,
        to: target,
        imageUrl: imageUrl,
        accent: accent,
        reverse: reverse,
        onDone: () {
          if (entry.mounted) entry.remove();
          // Only an arrival bumps the bar; a track leaving taps on take-off.
          if (!reverse) {
            HapticService.light();
            try {
              container.read(miniPlayerBounceProvider.notifier).state++;
            } catch (_) {
              // ProviderContainer already disposed during teardown/sign-out.
            }
          }
        },
      ),
    );
    if (reverse) HapticService.light();
    overlay.insert(entry);
    return true;
  }
}

class _QueueFlyGhost extends StatefulWidget {
  final Offset from;
  final Offset to;
  final String? imageUrl;
  final Color? accent;
  final bool reverse;
  final VoidCallback onDone;

  const _QueueFlyGhost({
    required this.from,
    required this.to,
    required this.imageUrl,
    required this.accent,
    required this.reverse,
    required this.onDone,
  });

  @override
  State<_QueueFlyGhost> createState() => _QueueFlyGhostState();
}

class _QueueFlyGhostState extends State<_QueueFlyGhost>
    with SingleTickerProviderStateMixin {
  static const double _size = 48.0;

  // A removal runs the same flight backwards: it rises out of the queue,
  // grows, and settles on the row it came from.
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 480),
  )
    ..addStatusListener((status) {
      if (status ==
          (widget.reverse
              ? AnimationStatus.dismissed
              : AnimationStatus.completed)) {
        widget.onDone();
      }
    });

  @override
  void initState() {
    super.initState();
    if (widget.reverse) {
      _controller.reverse(from: 1.0);
    } else {
      _controller.forward();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      // Align loosens the overlay's tight full-screen constraints so the ghost
      // lays out at 48x48; the transforms below are paint-only (no relayout).
      child: Align(
        alignment: Alignment.topLeft,
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, child) {
            final double t = _controller.value;
            final double move = Curves.easeInOutCubic.transform(t);
            final Offset pos = Offset.lerp(widget.from, widget.to, move)! -
                // Slight upward arc: picked up, then dropped into the bar.
                Offset(0, math.sin(math.pi * t) * 36.0);
            final double scale =
                1.0 - 0.55 * Curves.easeOutCubic.transform(t);
            // Fades out on arrival at the queue; going backwards it also fades
            // as it reaches the row, so it doesn't stop dead there.
            double opacity =
                t < 0.8 ? 1.0 : ((1.0 - t) / 0.2).clamp(0.0, 1.0);
            if (widget.reverse && t < 0.2) {
              opacity = (t / 0.2).clamp(0.0, 1.0);
            }
            return Opacity(
              opacity: opacity,
              child: Transform.translate(
                offset: pos - const Offset(_size / 2, _size / 2),
                child: Transform.scale(scale: scale, child: child),
              ),
            );
          },
          child: _buildGhost(),
        ),
      ),
    );
  }

  Widget _buildGhost() {
    final String? url = widget.imageUrl;
    final bool hasArt = url != null && url.isNotEmpty;
    return Container(
      width: _size,
      height: _size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        // Static shadow, never animated.
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.45),
            blurRadius: 12,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: hasArt
          ? AuvyImage(path: url, width: _size, height: _size, borderRadius: 12)
          : Container(
              decoration: BoxDecoration(
                color: widget.accent ?? const Color(0xFF2C2C2C),
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.queue_music_rounded,
                color: widget.accent != null ? Colors.black : Colors.white,
                size: 24,
              ),
            ),
    );
  }
}
