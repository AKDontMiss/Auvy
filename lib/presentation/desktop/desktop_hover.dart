import 'dart:math' as math;

import 'package:auvy/core/desktop/desktop_platform.dart';
import 'package:auvy/presentation/desktop/desktop_shell.dart';
import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HardwareKeyboard;

/// Shared StreameX timing curves & durations used across desktop sidebar items,
/// media cards, rows, and interactive tiles (Mac and Windows). Off a computer
/// these are never instantiated.
abstract final class StreamexMotion {
  /// Default Tailwind cubic-bezier(0.4, 0, 0.2, 1) — sidebar pills & icons.
  static const Curve standard = Cubic(0.4, 0.0, 0.2, 1.0);

  /// StreameX `.tilt-card` exit & `.card-overlay-icon` curve:
  /// `cubic-bezier(0.2, 0.8, 0.2, 1)`.
  static const Curve tiltSettle = Cubic(0.2, 0.8, 0.2, 1.0);

  /// StreameX `.is-tilting` fast cursor-tracking curve: `ease-out`.
  static const Curve easeOut = Cubic(0.0, 0.0, 0.2, 1.0);

  static const Duration navDuration = Duration(milliseconds: 200);
  static const Duration pressDuration = Duration(milliseconds: 90);
  static const Duration tiltTrackDuration = Duration(milliseconds: 120);
  static const Duration tiltResetDuration = Duration(milliseconds: 500);
  static const Duration glareDuration = Duration(milliseconds: 350);
  static const Duration overlayDuration = Duration(milliseconds: 250);
  static const Duration overlayIconDuration = Duration(milliseconds: 300);
}

/// A computer's hover state for a tile otherwise drawn as on a phone:
/// [builder] is told whether the pointer is over it, and the pointer becomes
/// the hand. Off a computer, [builder] with false and nothing tracked, so a
/// phone's tile is built exactly as before.
class DesktopHover extends StatefulWidget {
  const DesktopHover({super.key, required this.builder});

  final Widget Function(BuildContext context, bool hovered) builder;

  @override
  State<DesktopHover> createState() => _DesktopHoverState();
}

class _DesktopHoverState extends State<DesktopHover> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    if (!DesktopPlatform.isComputer) return widget.builder(context, false);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: widget.builder(context, _hovered),
    );
  }
}

/// Exact StreameX `.tilt-card` hover & click-press effect for computers
/// (Mac & Windows):
/// - `perspective: 800px` 3D tilt tracking cursor position `(nx, ny)`:
///   `ry = (nx - 0.5) * maxTiltDeg`, `rx = (0.5 - ny) * maxTiltDeg`.
/// - Two-phase transition: `120 ms ease-out` while tracking the pointer,
///   `500 ms cubic-bezier(0.2, 0.8, 0.2, 1)` springy return on exit.
/// - Tactile press feedback: compresses to `0.955` on pointer down (`90 ms`),
///   then springs back on release so clicks feel physical.
/// - Tight cursor-tracking radial specular glare (`.tilt-glare`, `#FFFFFF34`).
/// - Optional StreameX `.card-overlay` + `.card-overlay-icon` badge that shows
///   a play triangle at rest/hover and two vertical pause bars (`Icons.pause_rounded`)
///   when [isPlaying] is true.
///
/// On phones (`!DesktopPlatform.isComputer`) this returns [child] untouched
/// with zero listeners, animations, or extra layers.
class StreamexTiltCard extends StatefulWidget {
  const StreamexTiltCard({
    super.key,
    required this.child,
    required this.borderRadius,
    this.width,
    this.height,
    this.externalHover,
    this.maxTiltDeg = 14.0,
    this.hoverScale = 1.04,
    this.restBorderAlpha = 0.09,
    this.hoverBorderAlpha = 0.30,
    this.showRestShadow = true,
    this.showPlayOverlay = false,
    this.isPlaying = false,
    this.playIconSize = 44.0,
    this.clip = true,
  });

  final Widget child;
  final BorderRadius borderRadius;
  final double? width;
  final double? height;
  final bool? externalHover;
  final double maxTiltDeg;
  final double hoverScale;
  final double restBorderAlpha;
  final double hoverBorderAlpha;
  final bool showRestShadow;
  final bool showPlayOverlay;
  final bool isPlaying;
  final double playIconSize;
  final bool clip;

  @override
  State<StreamexTiltCard> createState() => _StreamexTiltCardState();
}

class _StreamexTiltCardState extends State<StreamexTiltCard> {
  bool _localHovered = false;
  bool _pressed = false;
  double _nx = 0.5;
  double _ny = 0.5;
  double _aspect = 1.0;

  void _updatePointer(Offset localPos) {
    final ro = context.findRenderObject();
    if (ro is! RenderBox || !ro.hasSize) return;
    final sz = ro.size;
    if (sz.width <= 0 || sz.height <= 0) return;
    final nx = (localPos.dx / sz.width).clamp(0.0, 1.0);
    final ny = (localPos.dy / sz.height).clamp(0.0, 1.0);
    final aspect = sz.width / sz.height;
    if ((nx - _nx).abs() < 0.008 && (ny - _ny).abs() < 0.008 && _localHovered) return;
    setState(() {
      _localHovered = true;
      _nx = nx;
      _ny = ny;
      _aspect = aspect;
    });
  }

  void _onExit() {
    if (!_localHovered && !_pressed) return;
    setState(() {
      _localHovered = false;
      _pressed = false;
      _nx = 0.5;
      _ny = 0.5;
    });
  }

  void _setPressed(bool v) {
    if (_pressed == v) return;
    setState(() => _pressed = v);
  }

  @override
  Widget build(BuildContext context) {
    if (!DesktopPlatform.isComputer) return widget.child;

    final active = _localHovered || (widget.externalHover == true);
    final rxRad = (_localHovered && !_pressed)
        ? ((0.5 - _ny) * widget.maxTiltDeg) * (math.pi / 180.0)
        : 0.0;
    final ryRad = (_localHovered && !_pressed)
        ? -((_nx - 0.5) * widget.maxTiltDeg) * (math.pi / 180.0)
        : 0.0;
    final double scale = _pressed
        ? (widget.hoverScale * 0.935).clamp(0.94, 0.98)
        : (active ? widget.hoverScale : 1.0);

    final Matrix4 transform = Matrix4.identity()
      ..setEntry(3, 2, 1.0 / 800.0)
      ..rotateX(rxRad)
      ..rotateY(ryRad)
      ..scaleByDouble(scale, scale, 1.0, 1.0);

    final borderAlpha = _pressed
        ? (widget.hoverBorderAlpha + 0.14).clamp(0.0, 0.55)
        : (active ? widget.hoverBorderAlpha : widget.restBorderAlpha);
    final showBadge = widget.showPlayOverlay && (active || widget.isPlaying);

    final Widget inner = Stack(
      fit: StackFit.passthrough,
      children: [
        widget.child,
        // StreameX .card-overlay + .card-overlay-icon:
        // Play triangle on hover; switches to two vertical bars (pause icon)
        // when this track is actively playing!
        if (widget.showPlayOverlay)
          Positioned.fill(
            child: IgnorePointer(
              child: AnimatedOpacity(
                duration: StreamexMotion.overlayDuration,
                curve: StreamexMotion.standard,
                opacity: showBadge ? 1.0 : 0.0,
                child: ColoredBox(
                  color: Colors.black.withValues(alpha: active ? 0.36 : 0.24),
                  child: Center(
                    child: AnimatedScale(
                      scale: _pressed ? 0.86 : (showBadge ? 1.0 : 0.80),
                      duration: _pressed
                          ? StreamexMotion.pressDuration
                          : StreamexMotion.overlayIconDuration,
                      curve: _pressed ? StreamexMotion.easeOut : StreamexMotion.tiltSettle,
                      child: Container(
                        width: widget.playIconSize,
                        height: widget.playIconSize,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: Colors.white.withValues(alpha: _pressed ? 0.34 : 0.22),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: _pressed ? 0.55 : 0.34),
                            width: 1,
                          ),
                          boxShadow: const [
                            BoxShadow(
                              color: Color(0x66000000),
                              blurRadius: 14,
                              offset: Offset(0, 6),
                            ),
                          ],
                        ),
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 180),
                          transitionBuilder: (child, anim) => ScaleTransition(
                            scale: anim,
                            child: FadeTransition(opacity: anim, child: child),
                          ),
                          child: Icon(
                            widget.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                            key: ValueKey<bool>(widget.isPlaying),
                            color: Colors.white,
                            size: widget.playIconSize * 0.56,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        // Tighter StreameX .tilt-glare cursor-following radial specular spotlight
        Positioned.fill(
          child: IgnorePointer(
            child: AnimatedOpacity(
              duration: StreamexMotion.glareDuration,
              curve: StreamexMotion.standard,
              opacity: active ? (_pressed ? 0.65 : 1.0) : 0.0,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: Alignment(_nx * 2.0 - 1.0, _ny * 2.0 - 1.0),
                    radius: _aspect > 1.5
                        ? (0.58 * _aspect * 0.42).clamp(0.66, 1.35)
                        : 0.56,
                    colors: [
                      _aspect > 1.8
                          ? const Color(0x22FFFFFF)
                          : const Color(0x32FFFFFF),
                      const Color(0x00FFFFFF),
                    ],
                    stops: const [0.0, 0.68],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _setPressed(true),
      onPointerUp: (_) => _setPressed(false),
      onPointerCancel: (_) => _setPressed(false),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (e) => _updatePointer(e.localPosition),
        onHover: (e) => _updatePointer(e.localPosition),
        onExit: (_) => _onExit(),
        child: AnimatedContainer(
          duration: _pressed
              ? StreamexMotion.pressDuration
              : (active ? StreamexMotion.tiltTrackDuration : StreamexMotion.tiltResetDuration),
          curve: (_pressed || active) ? StreamexMotion.easeOut : StreamexMotion.tiltSettle,
          width: widget.width,
          height: widget.height,
          transformAlignment: Alignment.center,
          transform: transform,
          decoration: BoxDecoration(
            borderRadius: widget.borderRadius,
            boxShadow: [
              if (active && !_pressed) ...const [
                BoxShadow(
                  color: Color(0xF2000000),
                  offset: Offset(0, 20),
                  blurRadius: 32,
                  spreadRadius: -16,
                ),
                BoxShadow(
                  color: Color(0x0DFFFFFF),
                  spreadRadius: 1,
                ),
              ] else if (widget.showRestShadow)
                const BoxShadow(
                  color: Color(0xCC000000),
                  offset: Offset(0, 6),
                  blurRadius: 16,
                  spreadRadius: -10,
                ),
            ],
          ),
          // Always keep foregroundDecoration non-null (transparent when alpha == 0)
          // so AnimatedContainer never inserts or removes a DecoratedBox ancestor
          // mid-click, which would unmount and cancel child InkWell/IconButton taps.
          foregroundDecoration: BoxDecoration(
            borderRadius: widget.borderRadius,
            border: Border.all(
              color: Colors.white.withValues(alpha: borderAlpha),
              width: 1,
            ),
          ),
          child: widget.clip
              ? ClipRRect(borderRadius: widget.borderRadius, child: inner)
              : inner,
        ),
      ),
    );
  }
}

/// Lightweight StreameX hover + click-press treatment for list rows (AlbumPage,
/// PlaylistPage, ArtistPage, Search results, Settings rows) on computers:
/// subtle cursor-following specular sheen + quiet hairline rim glow + physical
/// press dip (`0.988`) — never washes out row text or artwork.
///
/// On phones (`!DesktopPlatform.isComputer`) returns [child] untouched.
class StreamexRowHover extends StatefulWidget {
  const StreamexRowHover({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(12)),
    this.onHoverChanged,
  });

  final Widget child;
  final BorderRadius borderRadius;
  final ValueChanged<bool>? onHoverChanged;

  @override
  State<StreamexRowHover> createState() => _StreamexRowHoverState();
}

class _StreamexRowHoverState extends State<StreamexRowHover> {
  bool _hovered = false;
  bool _pressed = false;
  double _nx = 0.5;
  double _ny = 0.5;

  void _update(Offset pos) {
    final ro = context.findRenderObject();
    if (ro is! RenderBox || !ro.hasSize) return;
    final sz = ro.size;
    if (sz.width <= 0 || sz.height <= 0) return;
    final nx = (pos.dx / sz.width).clamp(0.0, 1.0);
    final ny = (pos.dy / sz.height).clamp(0.0, 1.0);
    if ((nx - _nx).abs() < 0.012 && (ny - _ny).abs() < 0.012 && _hovered) return;
    final wasHovered = _hovered;
    setState(() {
      _hovered = true;
      _nx = nx;
      _ny = ny;
    });
    if (!wasHovered) widget.onHoverChanged?.call(true);
  }

  void _exit() {
    if (!_hovered && !_pressed) return;
    setState(() {
      _hovered = false;
      _pressed = false;
    });
    widget.onHoverChanged?.call(false);
  }

  @override
  Widget build(BuildContext context) {
    if (!DesktopPlatform.isComputer) return widget.child;
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) {
        if (!_pressed) setState(() => _pressed = true);
      },
      onPointerUp: (_) {
        if (_pressed) setState(() => _pressed = false);
      },
      onPointerCancel: (_) {
        if (_pressed) setState(() => _pressed = false);
      },
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (e) => _update(e.localPosition),
        onHover: (e) => _update(e.localPosition),
        onExit: (_) => _exit(),
        child: AnimatedScale(
          scale: _pressed ? 0.988 : 1.0,
          duration: _pressed ? StreamexMotion.pressDuration : StreamexMotion.navDuration,
          curve: StreamexMotion.standard,
          child: AnimatedContainer(
            duration: StreamexMotion.navDuration,
            curve: StreamexMotion.standard,
            decoration: BoxDecoration(
              borderRadius: widget.borderRadius,
              color: _pressed
                  ? Colors.white.withValues(alpha: 0.07)
                  : (_hovered ? Colors.white.withValues(alpha: 0.035) : Colors.transparent),
            ),
            foregroundDecoration: BoxDecoration(
              borderRadius: widget.borderRadius,
              border: Border.all(
                color: Colors.white.withValues(
                  alpha: _pressed ? 0.24 : (_hovered ? 0.16 : 0.0),
                ),
                width: 1,
              ),
            ),
            child: ClipRRect(
              borderRadius: widget.borderRadius,
              child: Stack(
                fit: StackFit.passthrough,
                children: [
                  widget.child,
                  Positioned.fill(
                    child: IgnorePointer(
                      child: AnimatedOpacity(
                        duration: StreamexMotion.navDuration,
                        opacity: _hovered ? 1.0 : 0.0,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: RadialGradient(
                              center: Alignment(_nx * 2.0 - 1.0, _ny * 2.0 - 1.0),
                              radius: 1.15,
                              colors: const [
                                Color(0x16FFFFFF),
                                Color(0x00FFFFFF),
                              ],
                              stops: const [0.0, 0.65],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Quiet, authentic StreameX / macOS desktop hover & press surface for
/// side-panel navigation rows and toggles: smooth translucent fill fade
/// (`white/06` hover, `white/10` press) with a subtle `0.985` tactile click
/// dip — deliberately free of glowing outlines, radial glare blobs, or 3D
/// text skew. Returns [child] untouched off a computer.
class StreamexSidebarTile extends StatefulWidget {
  const StreamexSidebarTile({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(10)),
    this.showHoverFill = true,
    this.onHoverChanged,
  });

  final Widget child;
  final BorderRadius borderRadius;
  final bool showHoverFill;
  final ValueChanged<bool>? onHoverChanged;

  @override
  State<StreamexSidebarTile> createState() => _StreamexSidebarTileState();
}

class _StreamexSidebarTileState extends State<StreamexSidebarTile> {
  bool _hovered = false;
  bool _pressed = false;

  void _setHovered(bool v) {
    if (_hovered == v) return;
    setState(() {
      _hovered = v;
      if (!v) _pressed = false;
    });
    widget.onHoverChanged?.call(v);
  }

  @override
  Widget build(BuildContext context) {
    if (!DesktopPlatform.isComputer) return widget.child;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final fillColor = !widget.showHoverFill
        ? Colors.transparent
        : (_pressed
            ? Colors.white.withValues(alpha: 0.095)
            : (_hovered ? Colors.white.withValues(alpha: 0.06) : Colors.transparent));

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) {
        if (!_pressed) setState(() => _pressed = true);
      },
      onPointerUp: (_) {
        if (_pressed) setState(() => _pressed = false);
      },
      onPointerCancel: (_) {
        if (_pressed) setState(() => _pressed = false);
      },
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => _setHovered(true),
        onExit: (_) => _setHovered(false),
        child: AnimatedScale(
          scale: (!reduceMotion && _pressed) ? 0.985 : 1.0,
          duration: reduceMotion
              ? Duration.zero
              : (_pressed ? StreamexMotion.pressDuration : StreamexMotion.navDuration),
          curve: StreamexMotion.standard,
          child: AnimatedContainer(
            duration: reduceMotion ? Duration.zero : StreamexMotion.navDuration,
            curve: StreamexMotion.standard,
            decoration: BoxDecoration(
              borderRadius: widget.borderRadius,
              color: fillColor,
            ),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// StreameX-style media card artwork wrapper for computers (Mac and Windows):
/// powered by [StreamexTiltCard] (3D perspective tilt, tight cursor-tracking
/// radial glare, scale `1.04`, rim glow, shadow lift, tactile press dip, and
/// optional frosted play/pause badge).
///
/// On phones (`!DesktopPlatform.isComputer`) this returns [artwork] clipped to
/// [borderRadius] with zero hover machinery or extra layers.
class StreamexArtworkHover extends StatelessWidget {
  const StreamexArtworkHover({
    super.key,
    required this.artwork,
    required this.borderRadius,
    this.width,
    this.height,
    this.hovered,
    this.hoverScale = 1.04,
    this.maxTiltDeg = 14.0,
    this.showPlayOverlay = false,
    this.isPlaying = false,
    this.overlay,
  });

  final Widget artwork;
  final double borderRadius;
  final double? width;
  final double? height;
  final bool? hovered;
  final double hoverScale;
  final double maxTiltDeg;
  final bool showPlayOverlay;
  final bool isPlaying;
  final Widget? overlay;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(borderRadius);
    // On computers, when showPlayOverlay handles the playing pause-bars badge,
    // keep the phone equalizer overlay out of the way so the two vertical bars
    // read cleanly without colliding.
    final showMobileOverlay = overlay != null && !(DesktopPlatform.isComputer && showPlayOverlay && isPlaying);
    final content = !showMobileOverlay
        ? artwork
        : Stack(fit: StackFit.passthrough, children: [artwork, overlay!]);
    if (!DesktopPlatform.isComputer) {
      return ClipRRect(borderRadius: radius, child: content);
    }
    return StreamexTiltCard(
      borderRadius: radius,
      width: width,
      height: height,
      externalHover: hovered,
      hoverScale: hoverScale,
      maxTiltDeg: maxTiltDeg,
      showPlayOverlay: showPlayOverlay,
      isPlaying: isPlaying,
      child: content,
    );
  }
}

/// Wraps a horizontal scrollable rail on computers with desktop-friendly left
/// and right navigation arrow buttons + Shift+wheel horizontal scrolling, so
/// mouse users never have to drag-slide sideways like on a phone.
///
/// On phones (`!DesktopShell.computer(context)`), builds [builder] directly
/// with a null controller and zero wrapper overhead.
class DesktopHorizontalRail extends StatefulWidget {
  const DesktopHorizontalRail({
    super.key,
    required this.height,
    required this.builder,
    this.arrowVerticalAlignment = -0.18,
  });

  final double height;
  final Widget Function(BuildContext context, ScrollController? controller) builder;
  final double arrowVerticalAlignment;

  @override
  State<DesktopHorizontalRail> createState() => _DesktopHorizontalRailState();
}

class _DesktopHorizontalRailState extends State<DesktopHorizontalRail> {
  ScrollController? _controller;
  bool _canLeft = false;
  bool _canRight = false;
  bool _railHovered = false;

  ScrollController _ensureController() {
    return _controller ??= ScrollController()..addListener(_syncEdges);
  }

  void _syncEdges() {
    final c = _controller;
    if (c == null || !c.hasClients) return;
    final pos = c.position;
    final left = pos.pixels > 4;
    final right = pos.maxScrollExtent > 4 && pos.pixels < pos.maxScrollExtent - 4;
    if (left != _canLeft || right != _canRight) {
      if (mounted) {
        setState(() {
          _canLeft = left;
          _canRight = right;
        });
      }
    }
  }

  void _scheduleSync() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncEdges();
    });
  }

  @override
  void initState() {
    super.initState();
    _scheduleSync();
  }

  @override
  void didUpdateWidget(covariant DesktopHorizontalRail oldWidget) {
    super.didUpdateWidget(oldWidget);
    _scheduleSync();
  }

  @override
  void dispose() {
    _controller?.removeListener(_syncEdges);
    _controller?.dispose();
    super.dispose();
  }

  void _scrollBy(int dir) {
    final c = _controller;
    if (c == null || !c.hasClients) return;
    final pos = c.position;
    final step = (pos.viewportDimension * 0.72).clamp(240.0, 760.0);
    final target = (pos.pixels + dir * step).clamp(0.0, pos.maxScrollExtent);
    c.animateTo(
      target,
      duration: const Duration(milliseconds: 380),
      curve: StreamexMotion.tiltSettle,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!DesktopShell.computer(context)) {
      return SizedBox(height: widget.height, child: widget.builder(context, null));
    }
    final ctrl = _ensureController();
    _scheduleSync();
    return SizedBox(
      height: widget.height,
      child: MouseRegion(
        onEnter: (_) => setState(() => _railHovered = true),
        onExit: (_) => setState(() => _railHovered = false),
        child: Listener(
          onPointerSignal: (event) {
            if (event is PointerScrollEvent &&
                HardwareKeyboard.instance.isShiftPressed &&
                event.scrollDelta.dy != 0 &&
                ctrl.hasClients) {
              final target = (ctrl.offset + event.scrollDelta.dy)
                  .clamp(0.0, ctrl.position.maxScrollExtent);
              ctrl.jumpTo(target);
            }
          },
          child: NotificationListener<ScrollMetricsNotification>(
            onNotification: (_) {
              _syncEdges();
              return false;
            },
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned.fill(child: widget.builder(context, ctrl)),
                if (_canLeft)
                  Align(
                    alignment: Alignment(-1.0, widget.arrowVerticalAlignment),
                    child: Padding(
                      padding: const EdgeInsets.only(left: 10),
                      child: DesktopRailArrowButton(
                        icon: Icons.chevron_left_rounded,
                        tooltip: 'Scroll left',
                        emphasized: _railHovered,
                        onPressed: () => _scrollBy(-1),
                      ),
                    ),
                  ),
                if (_canRight)
                  Align(
                    alignment: Alignment(1.0, widget.arrowVerticalAlignment),
                    child: Padding(
                      padding: const EdgeInsets.only(right: 10),
                      child: DesktopRailArrowButton(
                        icon: Icons.chevron_right_rounded,
                        tooltip: 'Scroll right',
                        emphasized: _railHovered,
                        onPressed: () => _scrollBy(1),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Circular floating carousel navigation button for desktop rails & pagers.
class DesktopRailArrowButton extends StatefulWidget {
  const DesktopRailArrowButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.emphasized = true,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final bool emphasized;

  @override
  State<DesktopRailArrowButton> createState() => _DesktopRailArrowButtonState();
}

class _DesktopRailArrowButtonState extends State<DesktopRailArrowButton> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: widget.tooltip,
      child: Listener(
        onPointerDown: (_) => setState(() => _pressed = true),
        onPointerUp: (_) => setState(() => _pressed = false),
        onPointerCancel: (_) => setState(() => _pressed = false),
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() {
            _hovered = false;
            _pressed = false;
          }),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onPressed,
            child: AnimatedOpacity(
              duration: StreamexMotion.navDuration,
              opacity: _hovered ? 1.0 : (widget.emphasized ? 0.94 : 0.72),
              child: AnimatedScale(
                duration: _pressed ? StreamexMotion.pressDuration : StreamexMotion.navDuration,
                curve: StreamexMotion.standard,
                scale: _pressed ? 0.90 : (_hovered ? 1.08 : 1.0),
                child: AnimatedContainer(
                  duration: StreamexMotion.navDuration,
                  curve: StreamexMotion.standard,
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: _hovered
                        ? const Color(0xEE222228)
                        : const Color(0xCC141418),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: _hovered ? 0.38 : 0.18),
                      width: 1,
                    ),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0xB8000000),
                        blurRadius: 16,
                        offset: Offset(0, 6),
                      ),
                    ],
                  ),
                  child: Icon(widget.icon, color: Colors.white, size: 22),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
