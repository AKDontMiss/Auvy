import 'dart:ui' as ui show Image;
import 'dart:ui' show lerpDouble;
import 'package:flutter/physics.dart';
import 'package:flutter/material.dart';
import 'package:auvy/presentation/desktop/flow_desktop.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/presentation/widgets/coach_marks.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/core/desktop/desktop_platform.dart';
import 'package:auvy/presentation/pages/player_page.dart';
import 'package:auvy/presentation/main_layout.dart';
import 'package:auvy/presentation/widgets/hydrv_transitions.dart';
import 'package:auvy/presentation/widgets/mini_player.dart' show MiniBarPicture;
import 'package:auvy/presentation/widgets/snapshot_fade.dart';
import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/data/artist_model.dart';

/// Navigation helpers for an app whose screens live inside bottom-nav tabs.
///
/// Each tab keeps its own history. [pushOnActiveTab] opens a page inside the
/// current tab (nav bar stays, Back returns within the tab); [pushRoot] opens a
/// page above everything, as the full-screen player needs.
///
/// Also tracks whether the player is open, so Back closes it first, and provides
/// route-name helpers used to avoid pushing a duplicate of the current page.
class AppNavigation {
  /// Route name for the now-playing screen, so duplicates can be detected.
  static const String playerRouteName = '/player';

  /// True while a PlayerPage is mounted (set in its initState/dispose), so no open
  /// path stacks a second player on top of an existing one.
  static bool _playerOpen = false;
  static bool get isPlayerOpen =>
      _playerOpen ||
      (DesktopPlatform.isComputer &&
          desktopCenterOverlay.value == DesktopCenterOverlay.player);

  /// The app's root navigator: the player, sheets, menus and popups open
  /// above the pages on it.
  static final GlobalKey<NavigatorState> rootKey = GlobalKey<NavigatorState>();

  /// A computer's Back (Esc, the mouse's back button): closes what is open
  /// above the pages (a menu, a sheet, a popup, the player), as Back does on
  /// a phone. True when something was there to close.
  static bool backAboveThePages() {
    final root = rootKey.currentState;
    if (root == null || !root.canPop()) return false;
    root.maybePop();
    return true;
  }

  /// Bumped every time a PlayerPage mounts, for work that must run once per
  /// opening. Fired from PlayerPage.initState because every open path passes
  /// through it.
  static final ValueNotifier<int> playerOpenedSignal = ValueNotifier<int>(0);

  static void markPlayerOpened() {
    _playerOpen = true;
    playerOpenedSignal.value++;
  }

  static void markPlayerClosed() => _playerOpen = false;


  // Detail-page navigation
  //
  // The standard way to open a detail page (artist, album, playlist, podcast,
  // radio, section):
  //   • Home, Search and Library each keep their own back stack.
  //   • Detail pages push onto the current tab's navigator, so the nav bar and
  //     mini-player stay visible.
  //   • A page is never stacked on an identical copy of itself; pass a stable
  //     [name] (see the tag helpers below) to enable that check.

  /// Pushes [page] onto the current tab's navigator. Does nothing if [name]
  /// matches the page already on top.
  static Future<T?> push<T>(BuildContext context, Widget page, {String? name}) {
    if (name != null && ModalRoute.of(context)?.settings.name == name) {
      // Already on this exact page.
      return Future<T?>.value(null);
    }
    return Navigator.of(context).push<T>(MainLayout.smoothRoute<T>(page, name: name));
  }

  /// Like [push], for callers outside a tab navigator (such as the player, which
  /// lives on the root navigator): the page lands on the active tab's stack.
  static Future<T?> pushOnActiveTab<T>(Widget page, {String? name}) {
    final nav = MainLayout.activeTabNavigator?.currentState;
    if (nav == null) return Future<T?>.value(null);
    // A page opened from the player (its menu, its title) lands on the tab
    // under it, where it can't be seen: the player closes to show it.
    closePlayer(nav.context);
    if (name != null && _topRouteName(nav) == name) {
      // The active tab already shows this exact page.
      return Future<T?>.value(null);
    }
    return nav.push<T>(MainLayout.smoothRoute<T>(page, name: name));
  }

  /// Closes the player (and desktop center lyrics overlay), plus any popup
  /// sheet/menu open over it; the tabs and whatever else is under it stay intact.
  static void closePlayer(BuildContext context) {
    if (DesktopPlatform.isComputer &&
        desktopCenterOverlay.value != DesktopCenterOverlay.none) {
      closeDesktopPlayerAndLyrics();
      final root = Navigator.of(context, rootNavigator: true);
      root.popUntil((r) => r.isFirst || r is! PopupRoute);
      return;
    }
    if (!_playerOpen) return;
    final root = Navigator.of(context, rootNavigator: true);
    // From the top: a sheet or dialog over the player closes, then the player;
    // anything else (a page above it) stops the walk, so nothing else closes.
    var passed = false;
    root.popUntil((r) {
      if (passed || r.isFirst) return true;
      if (r is PlayerRoute) {
        passed = true;
        return false;
      }
      return r is! PopupRoute;
    });
  }

  /// Pushes [page] onto the root navigator, above the tabs, nav bar and
  /// mini-player. Used for app-wide pages such as Settings, so closing them always
  /// returns to wherever the user was.
  static Future<T?> pushRoot<T>(BuildContext context, Widget page,
      {String? name, bool opaque = false}) {
    return Navigator.of(context, rootNavigator: true)
        .push<T>(MainLayout.smoothRoute<T>(page, name: name, opaque: opaque));
  }

  /// The name of a navigator's top route. `popUntil` checks the top route first,
  /// and returning true stops it immediately, so nothing is popped.
  static String? _topRouteName(NavigatorState nav) {
    String? topName;
    nav.popUntil((route) {
      topName = route.settings.name;
      return true;
    });
    return topName;
  }

  // Stable route names for the de-duplication above. Falls back to the title when
  // an id is missing, so different items with blank ids don't share a tag.
  static String artistTag(Song artist) =>
      'artist:${artist.id.isNotEmpty ? artist.id : artist.title.toLowerCase().trim()}';
  static String albumTag(Album album) =>
      'album:${album.id.isNotEmpty ? album.id : album.title.toLowerCase().trim()}';
  static String playlistTag(String id) => 'playlist:${id.toLowerCase().trim()}';
  static const String podcastTag = 'podcast';
  static const String radioTag = 'radio';
  static const String audiobooksTag = 'audiobooks';

  /// The player's open transition, shared by every path that opens it.
  ///
  /// On phones, Flow's unified spring sheet morphs from the mini bar.
  /// On computers (macOS & Windows), a smooth GPU-only vertical slide rises up
  /// from the docked bottom mini-player on open (340 ms) and glides smoothly
  /// back down on close (280 ms) with a lightweight backdrop scrim — avoiding
  /// whole-window `Opacity` / `SaveLayer` allocations that spike Impeller VRAM.
  static PlayerRoute playerRoute() {
    final desktopSlide = DesktopPlatform.isComputer;
    return PlayerRoute(
      desktopSlide: desktopSlide,
      settings: const RouteSettings(name: playerRouteName),
      // Opaque: once the transition finishes, the routes underneath stop painting.
      // The app background sits behind the navigator, so it still shows through.
      opaque: true,
      fullscreenDialog: true,
      barrierColor: Colors.transparent,
      barrierDismissible: false,
      transitionDuration:
          desktopSlide ? const Duration(milliseconds: 340) : HydrvMotion.sheetEnterDuration,
      reverseTransitionDuration:
          desktopSlide ? const Duration(milliseconds: 280) : HydrvMotion.sheetExitDuration,
      // A wide computer window gets the computer's now-playing view; the phones
      // (and a narrow window) keep PlayerPage.
      pageBuilder: (context, animation, secondaryAnimation) =>
          const DesktopPlayerKeys(child: PlayerPage()),
    );
  }
}

/// The player's route: Flow's unified music player sheet
/// (`UnifiedMusicPlayerSheet`, `MusicSheetGeometry`, `MusicSheetSettleEffect`,
/// `MusicSheetDragMath` in Flow-Tube/Flow), ported number for number.
///
/// One morphing card. Its top, sides, height and corners interpolate with the
/// expansion fraction f from the mini bar to the screen; inside it the mini
/// bar's content fades out by halfway (alpha 1 - 2f) and the full player fades
/// in over the last three quarters (alpha (f - 0.25) / 0.75) while rising the
/// last 24 dp. The card's background is the bar's colour.
///
/// Motion is springs, not curves: opening settles on damping ratio 0.85 and
/// stiffness 380, carrying the finger's speed; closing on stiffness 200 with
/// a damping ratio that eases from 1.0 (closed from near the bar) to 0.75
/// (closed from fully open). Opening from below 95 % stretches the card 4.5 %
/// taller and back over 250 ms; closing from above 5 % starts it squashed (up
/// to 3 %) and lets it bounce back, both anchored at the bottom edge.
///
/// A finger moves it exactly; on release, a drag of more than 5 px settles
/// the way it went (Flow's resolveMusicSheetDragTarget).
class PlayerRoute extends PageRouteBuilder<void> {
  PlayerRoute({
    required this.desktopSlide,
    super.settings,
    super.opaque,
    super.fullscreenDialog,
    super.barrierColor,
    super.barrierDismissible,
    super.transitionDuration,
    super.reverseTransitionDuration,
    required super.pageBuilder,
  }) : super(
          transitionsBuilder: (context, animation, secondaryAnimation, child) => child,
        );

  final bool desktopSlide;
  bool get instant => desktopSlide;

  // Flow's SheetDefaultSpring.
  static final SpringDescription _openSpring =
      SpringDescription.withDampingRatio(mass: 1, stiffness: 380, ratio: 0.85);

  // Flow's musicSheetSettleSpring(collapseSpringDampingForFraction(f)):
  // Spring.DampingRatioNoBouncy (1.0) → DampingRatioLowBouncy (0.75),
  // Spring.StiffnessLow (200).
  static SpringDescription _closeSpring(double fromFraction) {
    final ratio = lerpDouble(1.0, 0.75, fromFraction.clamp(0.0, 1.0))!;
    return SpringDescription.withDampingRatio(mass: 1, stiffness: 200, ratio: ratio);
  }

  /// Dragged more than this, a release settles the way the finger went.
  static const double dragDecidesPx = 5;

  /// True while a finger is on the sheet.
  bool _fingerDown = false;

  /// The vertical stretch and squash (Flow's overshootScaleY).
  AnimationController? _scaleY;

  /// The mini bar's picture, fading out at the card's top.
  ui.Image? _barPicture;

  AnimationController _scale() =>
      _scaleY ??= AnimationController.unbounded(vsync: navigator!, value: 1.0);

  /// Pixels between the bar and the top: a finger's speed divided by this is
  /// the fraction's speed (Flow's velocityScale).
  double _travel() => (_barRect()?.top ?? 800.0).clamp(1.0, double.infinity);

  @override
  TickerFuture didPush() {
    _barPicture?.dispose();
    _barPicture = desktopSlide ? null : MiniBarPicture.capture();
    final pushed = super.didPush();
    if (!desktopSlide) _settle(open: true, velocity: 0);
    return pushed;
  }

  @override
  bool didPop(void result) {
    final popped = super.didPop(result);
    if (!desktopSlide) _settle(open: false, velocity: _pendingVelocity);
    _pendingVelocity = 0;
    return popped;
  }

  /// The finger's speed at release (px/s, down positive), for the close the
  /// pop starts.
  double _pendingVelocity = 0;

  /// Runs the sheet to open or closed on Flow's springs, with its stretch.
  void _settle({required bool open, required double velocity}) {
    final c = controller;
    if (c == null) return;
    final from = c.value;
    // Down is positive on screen; the fraction grows upward.
    final fractionVelocity = -velocity / _travel();
    if (open) {
      c.animateWith(_EndsAtTarget(
          SpringSimulation(_openSpring, from, 1.0, fractionVelocity), 1.0));
      if (from < 0.95) {
        // Flow's keyframes: 1.0 at 0 ms, 1.045 at 125, 1.0 at 250.
        final s = _scale();
        s.value = 1.0;
        s.animateTo(1.045, duration: const Duration(milliseconds: 125), curve: Curves.linear)
            .whenCompleteOrCancel(() {
          final now = _scaleY;
          if (now != null && !now.isAnimating && now.value > 1.0) {
            now.animateTo(1.0, duration: const Duration(milliseconds: 125), curve: Curves.linear);
          }
        });
      }
    } else {
      c.animateBackWith(_EndsAtTarget(
          SpringSimulation(_closeSpring(from), from, 0.0, fractionVelocity), 0.0));
      if (from > 0.05) {
        // Flow: snap to the squash, then Spring.DampingRatioMediumBouncy (0.5),
        // Spring.StiffnessLow (200) back to 1.
        final squash = lerpDouble(1.0, 0.97, from)!;
        _scale().animateWith(SpringSimulation(
            SpringDescription.withDampingRatio(mass: 1, stiffness: 200, ratio: 0.5),
            squash,
            1.0,
            0));
      }
    }
  }

  /// Starts a finger-driven move: the sheet stops where it is.
  void beginTracking() {
    final c = controller;
    if (c == null || desktopSlide) return;
    _fingerDown = true;
    c.stop();
    _scaleY?.stop();
    _scaleY?.value = 1.0;
    navigator?.didStartUserGesture();
  }

  /// Puts the sheet [fraction] of the way open (0 closed, 1 open).
  ///
  /// Held just short of either end while the finger is down: at exactly 0 or
  /// 1 the route's status flips to dismissed or completed, which hides the
  /// pages underneath (completed) or ends the move (dismissed), and the
  /// finger could not bring the sheet back.
  void track(double fraction) {
    final c = controller;
    if (c == null || !_fingerDown) return;
    c.value = fraction.clamp(0.001, 0.999);
  }

  /// Ends a finger-driven move with the finger's [velocity] (px/s, down
  /// positive): springs open when [open], else closes (pops) from where the
  /// finger left it. Always settles the sheet one way or the other.
  void endTracking({required bool open, double velocity = 0}) {
    final c = controller;
    if (c == null) return;
    final wasDown = _fingerDown;
    _fingerDown = false;
    if (wasDown) navigator?.didStopUserGesture();
    if (open) {
      _settle(open: true, velocity: velocity);
    } else if (isActive) {
      _pendingVelocity = velocity;
      navigator?.pop();
    }
  }

  bool get isTracking => _fingerDown;

  CurvedAnimation? _desktopCurve;

  @override
  void dispose() {
    _desktopCurve?.dispose();
    _desktopCurve = null;
    _scaleY?.dispose();
    _scaleY = null;
    _barPicture?.dispose();
    _barPicture = null;
    super.dispose();
  }

  /// Where the mini player's bar was last seen. Kept, because the bar can
  /// be off screen (under the player) when the sheet starts closing.
  static Rect? _lastBar;

  static Rect? _barRect() {
    final r = CoachAnchor.rectOf('miniplayer');
    if (r != null && r.height > 0) _lastBar = r;
    return _lastBar;
  }

  @override
  Widget buildTransitions(BuildContext context, Animation<double> animation,
      Animation<double> secondaryAnimation, Widget child) {
    if (desktopSlide) {
      // Smooth GPU-only vertical slide up from the docked bottom mini-player
      // and back down on close. Never uses whole-window Opacity/SaveLayer.
      if (_desktopCurve == null || _desktopCurve!.parent != animation) {
        _desktopCurve?.dispose();
        _desktopCurve = CurvedAnimation(
          parent: animation,
          curve: const Cubic(0.20, 0.85, 0.20, 1.0),
          reverseCurve: const Cubic(0.32, 0.0, 0.20, 1.0),
        );
      }
      final curved = _desktopCurve!;
      return AnimatedBuilder(
        animation: curved,
        child: RepaintBoundary(child: child),
        builder: (context, inner) {
          final t = curved.value.clamp(0.0, 1.0);
          final atRest = t >= 0.998;
          final topRadius = atRest ? 0.0 : 20.0 * (1.0 - t);
          return Stack(
            fit: StackFit.expand,
            children: [
              if (!atRest)
                IgnorePointer(
                  child: ColoredBox(
                    color: Colors.black.withValues(alpha: 0.42 * t),
                  ),
                ),
              FractionalTranslation(
                translation: Offset(0, 1.0 - t),
                child: ClipRRect(
                  borderRadius: BorderRadius.vertical(top: Radius.circular(topRadius)),
                  clipBehavior: topRadius > 0 ? Clip.antiAlias : Clip.none,
                  child: inner,
                ),
              ),
            ],
          );
        },
      );
    }
    final barColor = AccentTones.of(
            ProviderScope.containerOf(context, listen: false).read(themeProvider))
        .bar;
    final scale = _scale();
    const rise = 24.0; // Flow's fullEnterOffsetPx (24 dp)
    return AnimatedBuilder(
      animation: Listenable.merge([animation, scale]),
      child: RepaintBoundary(child: child),
      builder: (context, child) {
        final f = animation.value.clamp(0.0, 1.0);
        final size = MediaQuery.sizeOf(context);
        final screen = Offset.zero & size;
        // From the bar (or, with no bar on screen, from below the bottom edge).
        final from = _barRect() ?? Rect.fromLTWH(0, size.height, size.width, 0);
        final rect = f >= 1 ? screen : Rect.lerp(from, screen, f)!;
        // Rounded whenever it is off full height (a drag down shows a card,
        // not a cut-out page), from the bar's corners to 28 as it grows;
        // square only in the last 2 % of opening, where it fills the screen.
        final radius = f >= 1
            ? 0.0
            : lerpDouble(MiniBarPicture.radius, 28, f)! * ((1 - f) / 0.02).clamp(0.0, 1.0);
        final miniAlpha = (1 - f * 2).clamp(0.0, 1.0);
        final fullAlpha = (f - 0.25).clamp(0.0, 0.75) / 0.75;
        final picture = _barPicture;
        final moving = f < 1 || animation.status != AnimationStatus.completed;
        // The tree keeps one shape at every point of the motion: had it
        // changed at the ends, Flutter would rebuild the whole player there.
        // An Opacity at exactly 1 or 0 adds no layer.
        return Stack(
          children: [
            Positioned.fromRect(
              rect: rect,
              child: Transform(
                alignment: Alignment.bottomCenter,
                transform: Matrix4.diagonal3Values(1.0, scale.value, 1.0),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(radius),
                  clipBehavior: radius > 0 ? Clip.antiAlias : Clip.none,
                  child: ColoredBox(
                    color: barColor,
                    child: Stack(
                      clipBehavior: Clip.hardEdge,
                      children: [
                        // The full player at its full size, its top at the card's top.
                        Positioned(
                          left: -rect.left,
                          top: 0,
                          width: size.width,
                          height: size.height,
                          child: Transform.translate(
                            offset: Offset(0, rise * (1 - fullAlpha)),
                            // Drawn from a picture while the sheet moves, so
                            // the fade costs one image draw a frame instead
                            // of the whole player offscreen.
                            child: SnapshotFade(
                              opacity: fullAlpha,
                              snapshot: moving,
                              child: child!,
                            ),
                          ),
                        ),
                        // The mini bar's content at the card's top, gone by halfway.
                        Positioned(
                          left: 0,
                          right: 0,
                          top: 0,
                          height: from.height,
                          child: IgnorePointer(
                            child: picture == null || miniAlpha <= 0
                                ? const SizedBox.shrink()
                                : RawImage(
                                    image: picture,
                                    fit: BoxFit.fill,
                                    filterQuality: FilterQuality.medium,
                                    // Alpha on the image's paint: no layer.
                                    opacity: AlwaysStoppedAnimation(miniAlpha),
                                  ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// A spring that counts as done the moment it reaches its target. The route's
/// controller is clamped to 0..1, so a spring past the end only waits there,
/// and a closed sheet would hold the page above the mini bar for half a second.
class _EndsAtTarget extends Simulation {
  _EndsAtTarget(this.inner, this.target);
  final Simulation inner;
  final double target;

  @override
  double x(double time) => inner.x(time);

  @override
  double dx(double time) => inner.dx(time);

  @override
  bool isDone(double time) {
    if (inner.isDone(time)) return true;
    final x = inner.x(time);
    return target >= 1 ? x >= target : x <= target;
  }
}
