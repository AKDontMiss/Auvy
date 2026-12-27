import 'dart:async';
import 'dart:ui' as ui;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:auvy/presentation/widgets/playing_equalizer.dart';
import 'package:auvy/presentation/widgets/hydrv_transitions.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/providers/player_provider.dart';
import 'package:auvy/providers/listen_together_provider.dart';
import 'package:auvy/services/haptic_service.dart';
import 'package:auvy/presentation/widgets/auvy_image.dart';
import 'package:auvy/providers/library_provider.dart';
import 'package:auvy/providers/conform_provider.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/providers/mini_player_style_provider.dart';
import 'package:auvy/core/app_colors.dart';
import 'package:auvy/services/listening_policy.dart';
import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/logic/media_kind.dart';
import 'package:auvy/core/app_navigation.dart';
import 'package:auvy/presentation/widgets/coach_marks.dart';
import 'package:auvy/presentation/widgets/queue_fly_overlay.dart';
import 'package:auvy/presentation/theme/auvy_tokens.dart';

/// Compact now-playing bar: artwork, title/artist, like and play/pause, with a
/// thin progress line along the bottom edge. Swipe sideways to skip, swipe up
/// (or tap) to open the player, swipe down to dismiss.
class MiniPlayer extends ConsumerStatefulWidget {
  const MiniPlayer({super.key});

  @override
  ConsumerState<MiniPlayer> createState() => _MiniPlayerState();
}

class _MiniPlayerState extends ConsumerState<MiniPlayer>
    with TickerProviderStateMixin {
  // Drag variables
  double _dragX = 0.0;
  double _dragY = 0.0;

  late AnimationController _recenterController;
  late Animation<Offset> _recenterAnimation;

  // Dock-style landing pop when a queue ghost lands on the bar.
  late AnimationController _bounceController;
  late Animation<double> _bounceScale;

  final double _triggerThreshold = 70.0;
  String? _currentSongId;
  bool _isTransitioningToNewSong = false;
  Timer? _transitionTimeoutTimer;

  /// How long a loading state must HOLD before the dim overlay + spinner appear.
  /// Long enough that a pause-induced blip never shows, short enough that a real
  /// stall still reports itself promptly.
  static const Duration _spinnerDelay = Duration(milliseconds: 400);
  bool _spinnerVisible = false;
  Timer? _spinnerTimer;

  /// Arm or disarm the delayed spinner. Called from build with the raw
  /// condition; only flips [_spinnerVisible] after the delay, and hides it
  /// immediately when the condition clears.
  void _syncSpinner(bool want) {
    if (want) {
      if (_spinnerVisible || _spinnerTimer != null) return;
      _spinnerTimer = Timer(_spinnerDelay, () {
        _spinnerTimer = null;
        if (mounted) setState(() => _spinnerVisible = true);
      });
    } else {
      _spinnerTimer?.cancel();
      _spinnerTimer = null;
      if (_spinnerVisible) {
        // Post-frame: this runs from build, and setState during build throws.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) setState(() => _spinnerVisible = false);
        });
      }
    }
  }

  @override
  void initState() {
    super.initState();
    // Elastic snap-back controller
    _recenterController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 600),
    );

    _recenterController.addListener(() {
      setState(() {
        _dragX = _recenterAnimation.value.dx;
        _dragY = _recenterAnimation.value.dy;
      });
    });

    _bounceController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 340),
    );
    _bounceScale = TweenSequence<double>([
      TweenSequenceItem(tween: Tween(begin: 1.0, end: 1.07), weight: 35),
      TweenSequenceItem(tween: Tween(begin: 1.07, end: 0.97), weight: 35),
      TweenSequenceItem(tween: Tween(begin: 0.97, end: 1.0), weight: 30),
    ]).animate(
        CurvedAnimation(parent: _bounceController, curve: Curves.easeOut));
  }

  @override
  void dispose() {
    // Only registered while a pull is under way.
    if (_pulling != null) _stopRawPull();
    _recenterController.dispose();
    _bounceController.dispose();
    _transitionTimeoutTimer?.cancel();
    _spinnerTimer?.cancel();
    super.dispose();
  }

  void _handleDragEnd(Velocity velocity) {
    final isLiveRadio =
        ref.read(playerProvider).currentSong?.mediaKind == MediaKind.liveStream;

    // 1. SWIPE UP -> Open Player
    if (_dragY < -(MediaQuery.of(context).size.height * 0.15) ||
        velocity.pixelsPerSecond.dy < -600) {
      ref.read(playerProvider.notifier).updateSwipeProgress(0.0);
      _openPlayer(context);

      // Reset drag state once the PlayerPage covers the mini-player. Tracks
      // HydrvMotion.sheetEnterDuration rather than hardcoding a guess — resetting
      // early leaves the mini-player visibly snapping back underneath a
      // still-transparent player.
      Future.delayed(HydrvMotion.sheetEnterDuration, () {
        if (mounted) setState(() { _dragX = 0.0; _dragY = 0.0; });
      });

      return;
    }

    // 2. SWIPE DOWN -> Completely Remove
    if (_dragY > _triggerThreshold || velocity.pixelsPerSecond.dy > 600) {
      HapticService.medium();
      ref.read(playerProvider.notifier).dismissMiniPlayer();
      return;
    }

    ref.read(playerProvider.notifier).updateSwipeProgress(0.0);

    // 3. HORIZONTAL SWIPE -> Skip Tracks
    if (!isLiveRadio && _dragX.abs() > _triggerThreshold) {
      HapticService.light();
      if (_dragX > 0) {
        ref.read(playerProvider.notifier).playPrevious();
      } else {
        ref.read(playerProvider.notifier).playNext();
      }
    }

    // 4. Snap Back
    _animateRecenter();
  }

  void _animateRecenter() {
    ref.read(playerProvider.notifier).updateSwipeProgress(0.0);
    _recenterAnimation = _recenterController.drive(
      Tween<Offset>(begin: Offset(_dragX, _dragY), end: Offset.zero)
          .chain(CurveTween(curve: Curves.elasticOut)),
    );
    _recenterController.reset();
    _recenterController.forward();
  }

  /// The player sheet a finger is pulling up from the bar, and how far.
  /// Set from the first upward movement until release (Flow's mini player:
  /// the player follows the finger instead of opening at a threshold).
  PlayerRoute? _pulling;
  double _pullDistance = 0;

  void _onVerticalDragUpdate(DragUpdateDetails details) {
    final dy = details.delta.dy;
    // While the sheet is being pulled the global listener below follows the
    // finger; the gesture detector's own callbacks are over by then.
    if (_pulling != null) return;
    // The first movement upward pulls the player up with the finger.
    if (_dragY <= 0 && _dragY + dy < -6) {
      // A player still closing: the bar moves with the finger instead.
      if (AppNavigation.isPlayerOpen) {
        setState(() => _dragY += dy);
        return;
      }
      final route = AppNavigation.playerRoute();
      if (!route.instant) {
        _startPull(route, -(_dragY + dy));
        return;
      }
    }
    setState(() => _dragY += dy);
  }

  /// Pushing the player cancels every pointer on the screen (the navigator's
  /// guard against touches leaking onto a new page). A cancelled finger is
  /// gone for Flutter: its later moves and its release are delivered to no
  /// one (GestureBinding drops events for a pointer with no hit test), so the
  /// sheet stayed where the push left it, over the bar, until the next touch.
  /// The finger is followed instead in the raw touches the engine hands to
  /// Flutter, ahead of all that, for as long as the pull lasts.
  VelocityTracker? _pullVelocity;
  ui.PointerDataPacketCallback? _rawBefore;
  double? _rawLastY;
  int? _rawDevice;
  double _pullHeight = 800.0;

  void _startPull(PlayerRoute route, double distance) {
    HapticService.light();
    final h = MediaQuery.sizeOf(context).height;
    _pullHeight = h > 0 ? h : 800.0;
    _pullDistance = distance;
    setState(() => _dragY = 0);
    ref.read(playerProvider.notifier).updateSwipeProgress(0.0);
    _pulling = route;
    _pullVelocity = VelocityTracker.withKind(PointerDeviceKind.touch);
    _rawLastY = null;
    _rawDevice = null;
    final dispatcher = ui.PlatformDispatcher.instance;
    _rawBefore = dispatcher.onPointerDataPacket;
    dispatcher.onPointerDataPacket = _onRawPackets;
    Navigator.of(context).push(route);
    route.beginTracking();
    route.track(_pullDistance / _pullHeight);
  }

  /// The raw touches during a pull: each move moves the sheet, the lift
  /// settles it. Then handed on unchanged, so the rest of the app sees them
  /// as it always does.
  void _onRawPackets(ui.PointerDataPacket packet) {
    final pulling = _pulling;
    if (pulling != null && mounted) {
      final dpr = View.of(context).devicePixelRatio;
      final h = MediaQuery.sizeOf(context).height;
      if (h > 0) _pullHeight = h;
      for (final d in packet.data) {
        if (d.signalKind != null && d.signalKind != ui.PointerSignalKind.none) continue;
        // Lock onto the single dragging finger so a second touch on the screen
        // cannot corrupt _rawLastY or prematurely end the pull on its own lift.
        if (_rawDevice == null) {
          if (d.change != ui.PointerChange.move) continue;
          _rawDevice = d.device;
        } else if (d.device != _rawDevice) {
          continue;
        }
        final y = d.physicalY / dpr;
        if (d.change == ui.PointerChange.move) {
          final last = _rawLastY;
          _rawLastY = y;
          _pullVelocity?.addPosition(d.timeStamp, Offset(d.physicalX / dpr, y));
          if (last == null) continue;
          _pullDistance -= y - last;
          pulling.track(_pullDistance / _pullHeight);
        } else if (d.change == ui.PointerChange.up) {
          _pullVelocity?.addPosition(d.timeStamp, Offset(d.physicalX / dpr, y));
          final v = _pullVelocity?.getVelocity().pixelsPerSecond.dy ?? 0;
          // Settled after this packet is handed on, not in the middle of it.
          scheduleMicrotask(() => _finishPull(v));
          break;
        } else if (d.change == ui.PointerChange.cancel) {
          // The system took the touch away (the navigator's own cancel never
          // comes through here).
          scheduleMicrotask(() => _finishPull(0));
          break;
        }
      }
    }
    _rawBefore?.call(packet);
  }

  /// Gives the raw touches back to Flutter alone.
  void _stopRawPull() {
    final before = _rawBefore;
    if (before != null) ui.PlatformDispatcher.instance.onPointerDataPacket = before;
    _rawBefore = null;
    _rawDevice = null;
  }

  void _finishPull(double velocity) {
    final pulling = _pulling;
    _stopRawPull();
    _pulling = null;
    _pullVelocity = null;
    if (pulling == null) return;
    // _finishPull runs in a microtask and can fire after MiniPlayer unmounts
    // (e.g. account eject/logout); never look up MediaQuery on a dead context.
    final h = mounted ? MediaQuery.sizeOf(context).height : _pullHeight;
    // Flow's resolveMusicSheetDragTarget: moved more than 5 px, the sheet
    // settles the way the finger went; less, by a flick past 150 px/s; else
    // by which half it is in.
    final open = _pullDistance.abs() > PlayerRoute.dragDecidesPx
        ? _pullDistance > 0
        : (velocity.abs() > 150 ? velocity < 0 : _pullDistance / h > 0.5);
    pulling.endTracking(open: open, velocity: velocity);
    if (mounted) {
      setState(() {
        _dragX = 0.0;
        _dragY = 0.0;
      });
    }
  }

  void _onVerticalDragEnd(DragEndDetails details) {
    // A pull is finished by the global listener when the finger lifts.
    if (_pulling != null) return;
    _handleDragEnd(details.velocity);
  }

  void _openPlayer(BuildContext context) {
    // Never stack a second PlayerPage on top of one that's already showing.
    if (AppNavigation.isPlayerOpen) return;
    HapticService.light();
    // Shared HYDRV sheet route — same one the media-notification path uses.
    Navigator.of(context).push(AppNavigation.playerRoute());
  }

  @override
  Widget build(BuildContext context) {
    // Queue ghost landed → macOS-dock pop.
    ref.listen<int>(miniPlayerBounceProvider, (prev, next) {
      if (prev != next) _bounceController.forward(from: 0);
    });

    // Clean up drag state on song change
    ref.listen<String?>(playerProvider.select((s) => s.currentSong?.id), (prev, next) {
      if (next != null && prev != next) {
        if (_dragX != 0.0 || _dragY != 0.0) {
          setState(() { _dragX = 0.0; _dragY = 0.0; });
        }
      }
    });

    final song        = ref.watch(playerProvider.select((s) => s.currentSong));
    final isPlaying   = ref.watch(playerProvider.select((s) => s.isPlaying));
    final isLoading   = ref.watch(playerProvider.select((s) => s.isLoading));
    final swipeProgress = ref.watch(playerProvider.select((s) => s.swipeProgress));
    final isLiked     = ref.watch(libraryProvider.select((s) => s.isSongLiked(song?.id ?? '')));
    final themeColor  = ref.watch(themeProvider);
    // Appearance → Mini-player. Watched, so a new style restyles the bar on screen.
    final m = MiniPlayerMetrics.of(ref.watch(miniPlayerStyleProvider));
    // Only the cover style needs the artwork colour; watching it in the others
    // would rebuild the bar on every song for nothing.
    final Color? cover = m.surface == MiniSurface.cover
        ? _coverSurface(ref.watch(playerColorProvider))
        : null;

    if (song == null) return const SizedBox.shrink();

    final String? newSongId = song.id;

    // Detect new song
    if (_currentSongId != newSongId) {
      _currentSongId = newSongId;
      _isTransitioningToNewSong = true;

      // SAFETY: Force clear transition flag after 3 seconds (fallback)
      _transitionTimeoutTimer?.cancel();
      _transitionTimeoutTimer = Timer(const Duration(seconds: 3), () {
        if (mounted && _isTransitioningToNewSong) {
          setState(() {
            _isTransitioningToNewSong = false;
          });
        }
      });
    }

    // Clear the transition flag as soon as playback actually starts (or the
    // load settles without playing).
    if (_isTransitioningToNewSong) {
      if (isPlaying || (!isLoading && !isPlaying)) {
        _isTransitioningToNewSong = false;
        _transitionTimeoutTimer?.cancel();
      }
    }

    // The spinner is delayed: `isLoading && !isPlaying` becomes true the instant you
    // pause if anything has isLoading set (a gapless prefetch, a retry), which would
    // flash a dimmed cover. A real stall lasts, so the overlay only appears once the
    // condition has held for [_spinnerDelay].
    final bool wantSpinner =
        _isTransitioningToNewSong || (isLoading && !isPlaying);
    _syncSpinner(wantSpinner);
    final bool showSpinner = _spinnerVisible;

    // Opacity calculation for dismiss gesture
    final double downProgress = (_dragY > 0) ? (_dragY / (_triggerThreshold * 2)) : 0.0;
    final double dismissOpacity = (1.0 - downProgress - swipeProgress).clamp(0.0, 1.0);
    final bool isHorizontalTriggerActive = _dragX.abs() > _triggerThreshold;
    final bool isVerticalTriggerActive = _dragY < -_triggerThreshold;

    return AnimatedBuilder(
      animation: _bounceScale,
      builder: (context, child) =>
          Transform.scale(scale: _bounceScale.value, child: child),
      child: GestureDetector(
      onHorizontalDragUpdate: (details) => setState(() => _dragX += details.delta.dx),
      onHorizontalDragEnd: (details) => _handleDragEnd(details.velocity),
      onHorizontalDragCancel: () {
        if (_dragX != 0.0) _animateRecenter();
      },
      onVerticalDragStart: (_) {
        if (_pulling != null) return;
        if (_recenterController.isAnimating) _recenterController.stop();
        _dragX = 0.0;
        _dragY = 0.0;
      },
      onVerticalDragUpdate: _onVerticalDragUpdate,
      onVerticalDragEnd: _onVerticalDragEnd,
      // A pull is followed past the push's cancel (see _onRawPackets); a plain
      // downward dismiss drag that gets cancelled mid-flight still springs back.
      onVerticalDragCancel: () {
        if (_pulling == null && _dragY != 0.0) _animateRecenter();
      },
      onTap: () => _openPlayer(context),
      child: Stack(
        alignment: Alignment.center,
        clipBehavior: Clip.none,
        children: [
          // Gesture feedback layer, behind the main player.
          _buildGestureFeedbackLayer(
              isHorizontalTriggerActive, isVerticalTriggerActive, themeColor, m),

          // Main mini-player card.
          Opacity(
            opacity: dismissOpacity,
            child: Transform.translate(
              offset: Offset(_dragX, _dragY),
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: m.horizontalMargin),
                // Its own layer, so the player sheet can take a picture of the
                // bar to fade out inside the growing card (Flow's mini layer).
                child: RepaintBoundary(
                key: MiniBarPicture.key,
                // Animated so the cover style eases from one song's colour to
                // the next instead of jumping.
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 350),
                  // The tour anchor is on the container that draws the bar (inside the horizontal
                  // margin), so the spotlight matches the visible bar. `localToGlobal` accounts for
                  // the transforms above, so it stays correct during a bounce or drag.
                  key: CoachAnchor.keyFor('miniplayer'),
                  height: m.height,
                  decoration: _surfaceDecoration(m, themeColor, cover),
                  child: ClipRRect(
                    borderRadius: _surfaceRadius(m),
                    child: Stack(
                      children: [
                        if (m.progress == MiniProgress.fill) _buildProgressFill(themeColor),
                        Row(
                          children: [
                            // The same inset on three sides, so the cover sits
                            // optically centred in the bar.
                            if (!m.artFlush)
                              SizedBox(width: (m.height - m.artwork) / 2),
                            _buildArtwork(song, showSpinner, themeColor, m,
                                fadeInto: cover),
                            SizedBox(width: m.artFlush ? 10 : 12),
                            _buildMetadata(song),
                            _buildActions(song, isLiked, isPlaying, showSpinner, themeColor, m),
                          ],
                        ),
                        // Live progress hairline along the bottom edge, white on
                        // a cover colour the accent might clash with.
                        if (m.progress == MiniProgress.bottomLine)
                          _buildBottomProgressBar(
                              cover != null ? Colors.white : themeColor,
                              m.pill ? m.height / 2 : 14),
                      ],
                    ),
                  ),
                ),
                ),
              ),
            ),
          ),
        ],
      ),
      ),
    );
  }

  Widget _buildGestureFeedbackLayer(
      bool hActive, bool vActive, Color themeColor, MiniPlayerMetrics m) {
    return Container(
      height: m.height,
      margin: EdgeInsets.symmetric(horizontal: m.horizontalMargin),
      decoration: BoxDecoration(
        color: Colors.black.withOpacity(0.15),
        // Sits directly behind the bar, so it takes the bar's own corners.
        borderRadius: _surfaceRadius(m),
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _buildFeedbackIcon(Icons.skip_previous_rounded, _dragX > 0, hActive, themeColor),
              _buildFeedbackIcon(Icons.skip_next_rounded, _dragX < 0, hActive, themeColor),
            ],
          ),
          _buildFeedbackIcon(Icons.expand_less_rounded, _dragY < 0, vActive, themeColor),
        ],
      ),
    );
  }

  Widget _buildFeedbackIcon(IconData icon, bool visible, bool active, Color themeColor) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 22),
      child: AnimatedScale(
        scale: (visible && active) ? 1.4 : 0.8,
        duration: const Duration(milliseconds: 200),
        child: Icon(
          icon,
          color: visible ? (active ? themeColor : Colors.white24) : Colors.transparent,
          size: 30,
        ),
      ),
    );
  }

  /// One definition of the surface shape, used by the decoration, the clip and
  /// the gesture layer behind it, so they can't disagree.
  BorderRadius _surfaceRadius(MiniPlayerMetrics m) {
    final r = m.pill ? m.height / 2 : m.radius;
    MiniBarPicture.radius = r;
    return BorderRadius.circular(r);
  }

  /// The cover colour darkened until white text reads on it, keeping its hue, so
  /// a pale cover gives a deep tint rather than a grey.
  static Color _coverSurface(Color c) {
    final hsl = HSLColor.fromColor(c);
    return hsl.withLightness(hsl.lightness.clamp(0.12, 0.26)).toColor();
  }

  BoxDecoration _surfaceDecoration(
      MiniPlayerMetrics m, Color themeColor, Color? cover) {
    final radius = _surfaceRadius(m);
    // A plain shadow: it gives height without colouring anything.
    final grounded = BoxShadow(
      color: Colors.black.withOpacity(0.55),
      blurRadius: 18,
      offset: const Offset(0, 8),
    );
    return switch (m.surface) {
      // Raised above the page rather than matching it: a graphite a few
      // steps lighter, washed with the accent from the top-left corner.
      MiniSurface.lit => BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Color.alphaBlend(
                  themeColor.withValues(alpha: 0.20), const Color(0xFF2A2A30)),
              const Color(0xFF222227),
            ],
          ),
          borderRadius: radius,
          // A faintly tinted edge, so the border belongs to the glow beneath it.
          border: Border.all(color: themeColor.withOpacity(0.28), width: 1.0),
          boxShadow: [
            // An accent-tinted shadow reads as LIGHT coming off the panel; a
            // black one only reads as height.
            BoxShadow(
              color: themeColor.withOpacity(0.34),
              blurRadius: 26,
              spreadRadius: -4,
              offset: const Offset(0, 8),
            ),
            // Kept underneath the glow so the panel still has weight against
            // bright artwork — a tinted shadow on its own floats without
            // grounding anything.
            BoxShadow(
              color: Colors.black.withOpacity(0.45),
              blurRadius: 14,
              offset: const Offset(0, 6),
            ),
          ],
        ),
      // The cover's colour, a touch deeper toward the controls so the white
      // buttons sit on the darkest part.
      MiniSurface.cover => BoxDecoration(
          gradient: LinearGradient(colors: [
            cover ?? AppColors.matteBlack,
            Color.lerp(cover ?? AppColors.matteBlack, Colors.black, 0.28)!,
          ]),
          borderRadius: radius,
          boxShadow: [grounded],
        ),
      // Flat and quiet, a step above the page, so the fill is the only
      // thing that moves.
      MiniSurface.plain => BoxDecoration(
          color: const Color(0xFF232328),
          borderRadius: radius,
          border: Border.all(color: AppColors.whiteFaded08, width: 1.0),
          boxShadow: [grounded],
        ),
      MiniSurface.tonal => BoxDecoration(
          color: AccentTones.of(themeColor).bar,
          borderRadius: radius,
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.35),
              blurRadius: 12,
              offset: const Offset(0, 4),
            ),
          ],
        ),
    };
  }

  Widget _buildArtwork(
      Song song, bool showSpinner, Color themeColor, MiniPlayerMetrics m,
      {Color? fadeInto}) {
    if (m.progress == MiniProgress.artRing) {
      return MiniRingArtwork(
        path: overriddenArtwork(ref, song),
        size: m.artwork,
        showSpinner: showSpinner,
        accent: themeColor,
      );
    }
    final size = m.artwork;
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          ValueListenableBuilder<double>(
            valueListenable: ListeningPolicy.artworkRoundnessNotifier,
            builder: (_, __, child) => ClipRRect(
              // Scaled by the user's cover corners setting, like every other cover
              // in the app. Clamped to half the size so the slider can never push
              // a cover past a circle.
              // A flush cover is cut by the bar's own corners instead.
              borderRadius: m.artFlush
                  ? BorderRadius.zero
                  : BorderRadius.circular(ListeningPolicy.roundArtwork(m.artworkRadius)
                      .clamp(0.0, size / 2)),
              child: child,
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                AuvyImage(
                  // Honour a user-chosen cover. The mini-player reads the playing
                  // song from `playerProvider`, so it never passes through
                  // `conformedForDisplay` the way list tiles do — without this it
                  // kept showing the ORIGINAL art while the full player showed the
                  // override, for the same track.
                  path: overriddenArtwork(ref, song),
                  width: size,
                  height: size,
                  fit: BoxFit.cover,
                ),
                // Plain dark tint only while loading — avoids a no-op
                // ColorFiltered that forces an offscreen Impeller saveLayer on
                // every mini-player repaint.
                // A flush cover dissolves into the bar's colour on its right
                // edge, so artwork and surface read as one piece.
                if (m.artFlush)
                  Positioned(
                    top: 0,
                    bottom: 0,
                    right: 0,
                    width: size * 0.45,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 350),
                      decoration: BoxDecoration(
                        gradient: LinearGradient(colors: [
                          (fadeInto ?? AppColors.matteBlack).withValues(alpha: 0),
                          fadeInto ?? AppColors.matteBlack,
                        ]),
                      ),
                    ),
                  ),
                if (showSpinner) const ColoredBox(color: Color(0x80000000)),
              ],
            ),
          ),
          if (showSpinner)
            SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(
                strokeWidth: 2.2,
                valueColor: AlwaysStoppedAnimation<Color>(themeColor),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildMetadata(Song song) {
    return Expanded(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            song.title,
            style: AuvyTokens.rowTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 2),
          Text(
            song.displayArtist,
            style: AuvyTokens.rowMeta,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }

  Widget _buildActions(Song song, bool isLiked, bool isPlaying,
      bool showSpinner, Color themeColor, MiniPlayerMetrics m) {
    final isLiveRadio = song.mediaKind == MediaKind.liveStream;
    // Tap targets run the full bar height, so there is no dead strip above or
    // below a button.
    final barHeight = m.height;
    // On the cover colour a liked heart is white: the accent can clash with it.
    final likedColor = m.surface == MiniSurface.cover ? Colors.white : themeColor;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (m.showLike)
          Semantics(
              label: isLiked ? 'Unlike' : 'Like',
              button: true,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  HapticService.selection();
                  ref.read(playerProvider.notifier).toggleLike();
                },
                child: Container(
                  width: 40,
                  height: barHeight,
                  alignment: Alignment.center,
                  child: Icon(
                    isLiked ? Icons.favorite_rounded : Icons.favorite_outline_rounded,
                    color: isLiked ? likedColor : Colors.white38,
                    size: 22,
                  ),
                ),
              ),
            ),
        // A dedicated play/pause button; tapping the bar opens the player.
        Semantics(
          label: isPlaying ? 'Pause' : 'Play',
          button: true,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              if (showSpinner) return;
              HapticService.light();
              if (isLiveRadio && !isPlaying) {
                ref.read(playerProvider.notifier).playSong(song, isManual: true, source: "Live Radio");
              } else {
                if (!ref
                    .read(listenTogetherProvider.notifier)
                    .scheduleToggle()) {
                  ref.read(playerProvider.notifier).togglePlay();
                }
              }
            },
            child: m.progress == MiniProgress.artRing
                ? Container(
                    width: 56,
                    height: barHeight,
                    alignment: Alignment.center,
                    // Flow's play button: filled in the accent's primary tone,
                    // a rounded square while playing, a circle while paused.
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 260),
                      curve: Curves.easeOutBack,
                      width: 48,
                      height: 48,
                      decoration: BoxDecoration(
                        color: AccentTones.of(themeColor).primary,
                        borderRadius: BorderRadius.circular(isPlaying ? 14 : 24),
                      ),
                      child: Icon(
                        isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                        color: AccentTones.of(themeColor).onPrimary,
                        size: 26,
                      ),
                    ),
                  )
                : Container(
              width: 46,
              height: barHeight,
              alignment: Alignment.center,
              child: m.progress == MiniProgress.ring
                  // White on a cover colour the accent might clash with.
                  ? _PlayRing(
                      isPlaying: isPlaying,
                      themeColor: m.surface == MiniSurface.cover
                          ? Colors.white
                          : themeColor,
                      ref: ref)
                  : Icon(
                      isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                      color: Colors.white,
                      size: 30,
                    ),
            ),
          ),
        ),
        // Live radio has nowhere to skip to.
        if (m.showNext && !isLiveRadio)
          Semantics(
            label: 'Next track',
            button: true,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                HapticService.light();
                ref.read(playerProvider.notifier).playNext();
              },
              child: Container(
                width: 38,
                height: barHeight,
                alignment: Alignment.center,
                child: Icon(Icons.skip_next_rounded,
                    color: m.progress == MiniProgress.artRing
                        ? AuvyTokens.textSecondary
                        : Colors.white70,
                    size: 26),
              ),
            ),
          ),
        SizedBox(width: m.pill ? 10 : 6),
      ],
    );
  }

  /// [sideInset] keeps the hairline off each end, inside the rounded corners.
  Widget _buildBottomProgressBar(Color color, double sideInset) {
    final song = ref.watch(playerProvider.select((s) => s.currentSong));
    // Duration is watched live: it resolves about a second into each track.
    final duration = ref.watch(playerProvider.select((s) => s.duration));
    final isLiveRadio = song?.mediaKind == MediaKind.liveStream;

    if (isLiveRadio) return const SizedBox.shrink();

    return Positioned(
      bottom: 0,
      left: sideInset,
      right: sideInset,
      child: ValueListenableBuilder<Duration>(
        valueListenable: currentPositionProvider,
        builder: (context, pos, _) {
          final double progress = duration.inMilliseconds > 0
              ? (pos.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0)
              : 0.0;

          return Container(
            height: 3,
            decoration: BoxDecoration(
              color: AppColors.whiteFaded04,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(2)),
            ),
            child: Stack(
              children: [
                FractionallySizedBox(
                  alignment: Alignment.centerLeft,
                  widthFactor: progress,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 300),
                    decoration: BoxDecoration(
                      color: color,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  /// Fill style: the accent sweeps across the whole bar, behind the text, as the
  /// song plays. In its own RepaintBoundary, so a position tick repaints this
  /// layer only, not the cover and text drawn over it.
  Widget _buildProgressFill(Color themeColor) {
    final song = ref.watch(playerProvider.select((s) => s.currentSong));
    final duration = ref.watch(playerProvider.select((s) => s.duration));
    if (song?.mediaKind == MediaKind.liveStream) return const SizedBox.shrink();
    return Positioned.fill(
      child: RepaintBoundary(
        child: ValueListenableBuilder<Duration>(
          valueListenable: currentPositionProvider,
          builder: (context, pos, _) {
            final double p = duration.inMilliseconds > 0
                ? (pos.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0)
                : 0.0;
            return FractionallySizedBox(
              alignment: Alignment.centerLeft,
              widthFactor: p,
              // Brighter at the leading edge, so the front of the fill reads as
              // where the song is.
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(colors: [
                    themeColor.withOpacity(0.16),
                    themeColor.withOpacity(0.38),
                  ]),
                  // A bright leading edge marks exactly where the song is.
                  border: Border(
                    right: BorderSide(
                        color: themeColor.withOpacity(p > 0 ? 0.9 : 0),
                        width: 2),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Play/pause with playback progress as a ring around it (the Capsule style),
/// so progress sits where the thumb already is and the round ends stay clean.
/// Listens to `currentPositionProvider` itself, since only the ring needs
/// per-tick updates.
class _PlayRing extends StatelessWidget {
  final bool isPlaying;
  final Color themeColor;
  final WidgetRef ref;
  const _PlayRing(
      {required this.isPlaying, required this.themeColor, required this.ref});

  @override
  Widget build(BuildContext context) {
    final duration = ref.watch(playerProvider.select((s) => s.duration));
    return ValueListenableBuilder<Duration>(
      valueListenable: currentPositionProvider,
      builder: (context, pos, _) {
        final double p = duration.inMilliseconds > 0
            ? (pos.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0)
            : 0.0;
        return SizedBox(
          width: 38,
          height: 38,
          child: Stack(
            alignment: Alignment.center,
            children: [
              // Inside the 38px box, so the ring can't clip against the
              // neighbouring buttons.
              SizedBox(
                width: 34,
                height: 34,
                child: CircularProgressIndicator(
                  value: p,
                  strokeWidth: 2.2,
                  backgroundColor: Colors.white.withOpacity(0.16),
                  valueColor: AlwaysStoppedAnimation<Color>(themeColor),
                ),
              ),
              Icon(
                isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                color: Colors.white,
                size: 22,
              ),
            ],
          ),
        );
      },
    );
  }
}


/// Flow's mini-player cover: round, inside a ring that fills with the song's
/// progress, with the playing bars over it while it plays. The phone's mini
/// player and the computer's player bar both show it.
class MiniRingArtwork extends ConsumerWidget {
  const MiniRingArtwork({
    super.key,
    required this.path,
    required this.size,
    required this.showSpinner,
    required this.accent,
  });
  final String path;
  final double size;
  final bool showSpinner;
  final Color accent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final duration = ref.watch(playerProvider.select((s) => s.duration));
    final playing = ref.watch(playerProvider.select((s) => s.isPlaying));
    final art = size * 43 / 52;
    final ringColor = AccentTones.of(accent).primary;
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          RepaintBoundary(
            child: ValueListenableBuilder<Duration>(
              valueListenable: currentPositionProvider,
              builder: (context, pos, _) => CustomPaint(
                size: Size.square(size),
                painter: _ProgressRingPainter(
                  fraction: duration.inMilliseconds > 0
                      ? (pos.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0)
                      : 0.0,
                  color: ringColor,
                ),
              ),
            ),
          ),
          ClipOval(
            child: SizedBox(
              width: art,
              height: art,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  AuvyImage(path: path, width: art, height: art, fit: BoxFit.cover),
                  if (playing && !showSpinner)
                    const ColoredBox(
                      color: Color(0x59000000),
                      child: Center(child: PlayingEqualizer(size: 12)),
                    ),
                  if (showSpinner)
                    ColoredBox(
                      color: const Color(0x80000000),
                      child: Center(
                        child: SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2, color: ringColor),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ProgressRingPainter extends CustomPainter {
  _ProgressRingPainter({required this.fraction, required this.color});
  final double fraction;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    const stroke = 2.5;
    final rect = Rect.fromLTWH(stroke / 2, stroke / 2, size.width - stroke, size.height - stroke);
    final track = Paint()
      ..color = const Color(0x1AFFFFFF)
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke;
    canvas.drawArc(rect, 0, 6.283185307179586, false, track);
    if (fraction > 0) {
      final fill = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round;
      canvas.drawArc(rect, -1.5707963267948966, 6.283185307179586 * fraction, false, fill);
    }
  }

  @override
  bool shouldRepaint(_ProgressRingPainter old) => old.fraction != fraction || old.color != color;
}

/// The mini bar's picture, for the player sheet (Flow's unified card: the
/// bar's content fades out inside the card as it grows, gone by halfway).
class MiniBarPicture {
  const MiniBarPicture._();

  static final GlobalKey key = GlobalKey(debugLabel: 'mini-bar-picture');

  /// The bar's corner radius as last drawn.
  static double radius = 32;

  /// The bar as an image, or null when it isn't on screen. The caller owns
  /// the image and disposes it.
  static ui.Image? capture() {
    try {
      final obj = key.currentContext?.findRenderObject();
      if (obj is! RenderRepaintBoundary || !obj.attached || !obj.hasSize) return null;
      final dpr = WidgetsBinding.instance.platformDispatcher.views.first.devicePixelRatio;
      return obj.toImageSync(pixelRatio: dpr);
    } catch (_) {
      return null;
    }
  }
}
