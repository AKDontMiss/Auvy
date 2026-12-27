import 'dart:io' show Platform;
import 'dart:math' as math;
import 'package:auvy/presentation/widgets/seek_hover.dart';
import 'package:auvy/presentation/widgets/sleep_timer_sheet.dart';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'dart:ui';
import 'dart:async';
import 'package:auvy/core/utils/duration_ext.dart';
import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/material.dart';
import 'package:auvy/presentation/desktop/desktop_hover.dart';
import 'package:auvy/presentation/desktop/desktop_popup.dart';
import 'package:auvy/presentation/desktop/flow_desktop.dart';
import 'package:auvy/presentation/desktop/desktop_shell.dart';
import 'package:auvy/presentation/widgets/flow_menu.dart';
import 'package:auvy/logic/precise_playhead.dart';
import 'package:flutter/physics.dart' show SpringSimulation, SpringDescription;
import 'package:auvy/presentation/widgets/flow_sheet.dart';
import 'package:auvy/presentation/widgets/pitch_tempo_sheet.dart';
import 'package:auvy/providers/podcast_provider.dart' show showForEpisodeSong;
import 'package:flutter/services.dart';
import 'package:auvy/services/search_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/presentation/widgets/custom_sliders.dart';
import 'package:auvy/presentation/widgets/visible_clock_hold.dart';
import 'package:auvy/presentation/widgets/hydrv_transitions.dart';
import 'package:auvy/providers/conform_provider.dart';
import 'package:auvy/logic/media_kind.dart';
import 'package:auvy/presentation/pages/audiobooks_page.dart';
import 'package:auvy/providers/search_provider.dart';
import 'package:auvy/presentation/widgets/synced_lyrics_list.dart';
import 'package:auvy/core/app_navigation.dart';
import 'package:auvy/presentation/widgets/queue_sheet.dart';
import 'package:auvy/presentation/widgets/queue_pull.dart';
import 'package:auvy/presentation/widgets/auvy_image.dart';
import 'package:auvy/providers/slider_provider.dart';
import 'package:auvy/providers/player_provider.dart' hide RepeatMode;
import 'package:auvy/providers/player_provider.dart' as pp show RepeatMode;
import 'package:auvy/services/event_log.dart';
import 'package:auvy/services/haptic_service.dart';
import 'package:auvy/presentation/widgets/coach_marks.dart';
import 'package:auvy/services/listening_policy.dart';
import 'package:auvy/providers/lyrics_provider.dart';
import 'package:auvy/services/audio_output_service.dart';
import 'package:auvy/presentation/widgets/audio_output_sheet.dart';
import 'package:auvy/providers/library_provider.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/presentation/widgets/share_postcard.dart'; 
import 'package:auvy/presentation/widgets/squiggly_wavy_slider.dart';
import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/data/artist_model.dart';
import 'package:auvy/presentation/pages/artist_page.dart';
import 'package:auvy/data/lyrics_model.dart';
import 'package:auvy/presentation/widgets/lyrics_translation_selector.dart';
import 'package:auvy/presentation/widgets/no_lyrics_view.dart';
import 'package:auvy/presentation/widgets/playing_from_label.dart';
import 'package:auvy/presentation/theme/auvy_tokens.dart';
import 'package:auvy/presentation/widgets/player_menu_sheet.dart';
import 'package:auvy/presentation/widgets/add_to_playlist_sheet.dart';
import 'package:auvy/logic/audio_cache_manager.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:auvy/presentation/widgets/playing_equalizer.dart';
import 'package:auvy/presentation/widgets/flow_lyrics_prefs.dart';
import 'package:auvy/presentation/pages/romanization_page.dart';
import 'package:auvy/presentation/pages/album_page.dart';
import 'package:auvy/presentation/pages/podcast_page.dart';
import 'package:auvy/presentation/pages/radio_page.dart';
import 'package:auvy/data/podcast_model.dart';
import 'package:auvy/providers/podcast_extras_provider.dart';
import 'package:auvy/presentation/widgets/listen_together_sheet.dart';
import 'package:auvy/presentation/widgets/animated_toast.dart';
import 'package:auvy/presentation/widgets/content_menus.dart' show removeSongDownload;
import 'package:auvy/providers/listen_together_provider.dart';
import 'package:auvy/providers/connectivity_provider.dart';
import 'package:auvy/presentation/widgets/ab_looper_sheet.dart';
import 'package:auvy/services/radio_schedule_service.dart';
import 'package:auvy/providers/radio_provider.dart';
import 'package:auvy/logic/audio_level_meter.dart';

/// How far left of the screen's centre the top bar's context badge sits. The
/// badge is an Expanded between a leading chevron and the trailing icons, so it
/// centres on the leftover space, not the screen, and anything that should line up
/// with it needs the same offset.
///
/// Both tap targets are an 8 px-padded icon, so each is the icon size plus 16:
///
///   leading  — chevron_down at 30 → 46
///   trailing — output speaker at 24 → 40 (the overflow menu is on the action
///              row under the transport)
///
/// The badge's centre lands (trailing − leading) / 2 = (40 − 46) / 2 to the left,
/// which is negative: it sits that far to the RIGHT of the screen's centre.
/// Written out from its parts so adding or resizing a button visibly changes it.
const double _kTopBarCentreOffset = (40 - 46) / 2;

class PlayerPage extends ConsumerStatefulWidget {
  const PlayerPage({super.key, this.embeddedInDesktopShell = false});

  /// True when hosted inside MainLayout's desktop center stage (alongside the
  /// left sidebar and the unified right Up next / Lyrics side pane).
  final bool embeddedInDesktopShell;

  @override
  ConsumerState<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends ConsumerState<PlayerPage> with TickerProviderStateMixin {
  /// Drives the artwork ⇄ lyrics face swap. See [HydrvFaceSwap].
  late AnimationController _flipController;
  final ValueNotifier<double> _hOffset = ValueNotifier<double>(0.0);

  /// Which face is showing. The ONLY piece of swap state — the previous
  /// implementation also tracked a current and a target rotation angle, and kept
  /// them out of sync with the controller.
  /// Stable identities for the two faces, so the swap REPARENTS them instead
  /// of rebuilding them. See the AnimatedBuilder that uses them.
  final GlobalKey _artworkFaceKey = GlobalKey();
  final GlobalKey _lyricsFaceKey = GlobalKey();
  bool _showLyrics = false;

  /// Direction the content travelled on the last swap: +1 right, −1 left.
  int _swapDirection = -1;
  double _horizontalDragDelta = 0;

  /// The artwork as a pager (Flow's player): the cover follows a sideways
  /// drag with the previous and next covers beside it; past 30% of its width
  /// a release finishes the slide and changes song, else it springs back.
  /// Kept at the neighbour after a committed swipe until the song changes,
  /// so the hand-over to the new cover doesn't jump.
  late final AnimationController _swipe = AnimationController.unbounded(vsync: this);
  double _artSide = 300;
  String? _swipeSongId;
  Song? _swipePrev, _swipeNext;
  bool _swiping = false;
  bool _poppingOnEmptySong = false;

  void _onArtworkDragStart() {
    _swipe.stop();
    final n = ref.read(playerProvider.notifier);
    _swipePrev = n.peekPreviousSong;
    _swipeNext = n.peekNextSong;
    _swiping = true;
  }

  void _onArtworkDrag(double dx) {
    if (!_swiping) return;
    final target = _swipe.value + dx;
    final hasNeighbour = target < 0 ? _swipeNext != null : _swipePrev != null;
    // No song that way: the cover resists rather than slide.
    _swipe.value = (_swipe.value + dx * (hasNeighbour ? 1.0 : 0.3)).clamp(-_artSide, _artSide);
  }

  Future<void> _onArtworkDragEnd() async {
    if (!_swiping) return;
    _swiping = false;
    final offset = _swipe.value;
    final threshold = _artSide * 0.3;
    final notifier = ref.read(playerProvider.notifier);
    final beforeId = ref.read(playerProvider).currentSong?.id;
    void springBackIfUnchanged() {
      Future.delayed(const Duration(milliseconds: 450), () {
        if (!mounted || _swiping || _swipe.value == 0) return;
        if (ref.read(playerProvider).currentSong?.id == beforeId) {
          _swipe.animateWith(SpringSimulation(
            SpringDescription.withDampingRatio(mass: 1, stiffness: 1500, ratio: 0.5),
            _swipe.value,
            0,
            0,
          ));
        }
      });
    }
    if (offset < -threshold && _swipeNext != null) {
      try {
        await _swipe
            .animateTo(-_artSide, duration: const Duration(milliseconds: 200), curve: Curves.fastOutSlowIn)
            .orCancel;
      } on TickerCanceled {
        return;
      }
      if (!mounted) return;
      notifier.playNext();
      springBackIfUnchanged();
    } else if (offset > threshold && _swipePrev != null) {
      try {
        await _swipe
            .animateTo(_artSide, duration: const Duration(milliseconds: 200), curve: Curves.fastOutSlowIn)
            .orCancel;
      } on TickerCanceled {
        return;
      }
      if (!mounted) return;
      notifier.playPrevious(restartFirst: false);
      springBackIfUnchanged();
    } else {
      // Medium-bouncy spring back, as Flow's.
      _swipe.animateWith(SpringSimulation(
        SpringDescription.withDampingRatio(mass: 1, stiffness: 1500, ratio: 0.5),
        offset,
        0,
        0,
      ));
    }
  }


  late AnimationController _slideRecenterController;
  late Animation<double> _slideAnimation;

  late AnimationController _heartBurstController;
  late Animation<double> _heartScaleAnimation;
  late Animation<double> _heartOpacityAnimation;
  bool _showHeartBurst = false;

  void _triggerHeartBurst() {
    setState(() => _showHeartBurst = true);
    _heartBurstController.forward(from: 0.0).then((_) {
      if (mounted) setState(() => _showHeartBurst = false);
    });
  }

  bool _showLeftFeedback = false; 
  bool _showRightFeedback = false; 
  bool _isSpeedingUp = false;      
  bool _isSlowingDown = false;
  double _speedBeforeScrub = 1.0;

  Timer? _feedbackTimer;

  Timer? _loadingCheckTimer;
  Timer? _loadingFailsafeTimer;
  bool _isLoadingNewSong = false;
  

  // Seek scrubbing: while the user drags the progress slider, _seekPreview holds
  // the finger position (0..1) so the slider + time label follow instantly,
  // decoupled from the native clock. The actual (expensive) native seek is fired
  // ONCE, debounced, after the user pauses/releases — issuing it on every drag
  // delta thrashed ExoPlayer, which stuttered the audio and flickered the
  // play/pause button. Null when not scrubbing (live position drives the UI).
  final ValueNotifier<double?> _seekPreview = ValueNotifier<double?>(null);
  Timer? _seekCommitTimer;
  Timer? _seekClearTimer;

  void _onSeekScrub(double percent) {
    final p = percent.clamp(0.0, 1.0);
    _seekPreview.value = p; // instant visual, no setState / full rebuild
    _seekClearTimer?.cancel();
    _seekCommitTimer?.cancel();
    // Commit once the finger settles (approximates release across all slider
    // styles, none of which expose a drag-end callback).
    _seekCommitTimer = Timer(const Duration(milliseconds: 140), () {
      final target = _seekPreview.value;
      if (target == null) return;
      ref.read(playerProvider.notifier).seek(target);
      // Keep showing the preview briefly so the native position can catch up,
      // then hand control back to the live clock without a visible jump.
      _seekClearTimer = Timer(const Duration(milliseconds: 350), () {
        _seekPreview.value = null;
      });
    });
  }

  // True once the open transition has finished. The expensive first paints
  // (full-screen sigma-60 blur rasterization, lyrics fetch) are deferred until
  // then, so the slide-in animates a CHEAP frame — this is the core fix for
  // "opening the player sometimes lags".
  bool _routeSettled = false;

  /// The queue sheet inside the player (Flow's pull-up).
  late final QueuePull _queuePull;

  /// This drag went up first, so it is the queue's (Flow's queuePullUpGesture
  /// claims only clearly upward drags).
  bool _queueClaimed = false;

  /// Whether this page is holding the level meter that drives the cover's glow.
  bool _meterHeld = false;

  /// False while another page covers this one.
  bool _shown = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final shown = TickerMode.valuesOf(context).enabled;
    if (shown != _shown) {
      _shown = shown;
      _syncMeter(ref.read(artworkGlowModeProvider));
    }
  }

  /// The glow follows the music in "With the music" and "Bright"; only then is
  /// the music measured (see AudioLevelMeter).
  void _syncMeter(String glowMode) {
    // macOS bundled libmpv has no astats meter filter, so avoid 20 Hz polling.
    if (Platform.isMacOS) return;
    final follows = glowMode == 'reactive' || glowMode == 'vibrant';
    // Not while another page covers this one (see VisibleClockHold).
    final want = follows && _shown;
    if (want == _meterHeld) return;
    _meterHeld = want;
    if (want) {
      AudioLevelMeter.instance.acquire();
    } else {
      AudioLevelMeter.instance.release();
    }
  }

  @override
  void initState() {
    super.initState();
    ref.listenManual<String>(artworkGlowModeProvider, (_, mode) => _syncMeter(mode),
        fireImmediately: true);
    // Paused, the meter reads until the glow has faded, then sleeps.
    ref.listenManual<bool>(playerProvider.select((s) => s.isPlaying),
        (_, playing) => AudioLevelMeter.instance.setPlaying(playing),
        fireImmediately: true);
    // Mark the player as open so neither the mini-player nor the media
    // notification can push a second, stacked PlayerPage on top of this one.
    AppNavigation.markPlayerOpened();
    // 240 ms (HydrvMotion.faceDuration), so the card doesn't keep moving long after
    // the finger has left.
    _flipController = AnimationController(vsync: this, duration: HydrvMotion.faceDuration);
    _queuePull = QueuePull(this);
    _slideRecenterController = AnimationController(vsync: this, duration: const Duration(milliseconds: 300));
    _slideRecenterController.addListener(() {
      _hOffset.value = _slideAnimation.value;
    });

    _heartBurstController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 650),
    );
    _heartScaleAnimation = TweenSequence<double>([
      TweenSequenceItem(
        tween: Tween<double>(begin: 0.2, end: 1.25)
            .chain(CurveTween(curve: Curves.easeOutBack)),
        weight: 60,
      ),
      TweenSequenceItem(
        tween: Tween<double>(begin: 1.25, end: 1.0)
            .chain(CurveTween(curve: Curves.easeInOut)),
        weight: 40,
      ),
    ]).animate(_heartBurstController);
    _heartOpacityAnimation = TweenSequence<double>([
      TweenSequenceItem(
        tween: Tween<double>(begin: 0.0, end: 1.0)
            .chain(CurveTween(curve: Curves.easeIn)),
        weight: 25,
      ),
      TweenSequenceItem(
        tween: ConstantTween<double>(1.0),
        weight: 45,
      ),
      TweenSequenceItem(
        tween: Tween<double>(begin: 1.0, end: 0.0)
            .chain(CurveTween(curve: Curves.easeOut)),
        weight: 30,
      ),
    ]).animate(_heartBurstController);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _watchRouteSettle();
    });
  }

  Animation<double>? _routeAnim;
  AnimationStatusListener? _routeStatusListener;
  Timer? _settleTimer;

  void _watchRouteSettle() {
    if (!mounted) return;
    if (widget.embeddedInDesktopShell) {
      if (MediaQuery.disableAnimationsOf(context)) {
        if (!_routeSettled) setState(() => _routeSettled = true);
        return;
      }
      _settleTimer?.cancel();
      _settleTimer = Timer(const Duration(milliseconds: 240), () {
        if (mounted && !_routeSettled) setState(() => _routeSettled = true);
      });
      return;
    }
    final anim = ModalRoute.of(context)?.animation;
    if (anim == null || anim.isCompleted) {
      if (mounted && !_routeSettled) setState(() => _routeSettled = true);
      return;
    }
    _routeAnim = anim;
    _routeStatusListener = (status) {
      if (status == AnimationStatus.completed) {
        anim.removeStatusListener(_routeStatusListener!);
        _routeAnim = null;
        _routeStatusListener = null;
        if (mounted && !_routeSettled) setState(() => _routeSettled = true);
      }
    };
    anim.addStatusListener(_routeStatusListener!);
  }

  /// The artist line under the title. When the track credits multiple artists
  /// (e.g. "A, B, C"), each name is INDIVIDUALLY tappable and routes to that
  /// specific artist — not always the primary. Falls back to a single tappable
  /// string when per-artist data isn't available.
  Widget _buildArtistLine(BuildContext context, Song song) {
    final refs = song.artists.where((a) => a.name.trim().isNotEmpty).toList();
    final isComputer = DesktopShell.computer(context);
    final style = TextStyle(
        color: Colors.white.withOpacity(0.72),
        fontSize: isComputer ? 15 : AuvyTokens.fontLg,
        fontWeight: FontWeight.w400);

    if (refs.length <= 1) {
      final id = refs.isNotEmpty ? refs.first.id : '';
      return _PlayerHoverLink(
        enabled: isComputer,
        onTap: () => _openArtist(context, song.artist, id),
        builder: (hovered) => Hero(
          tag: 'player_artist_${song.id}',
          child: Material(
            color: Colors.transparent,
            child: Text(
              song.displayArtist,
              style: style.copyWith(
                color: hovered ? Colors.white : style.color,
                decoration: hovered ? TextDecoration.underline : null,
                decorationColor: Colors.white70,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
      );
    }

    final children = <Widget>[];
    for (var i = 0; i < refs.length; i++) {
      final a = refs[i];
      children.add(_PlayerHoverLink(
        enabled: isComputer,
        onTap: () => _openArtist(context, a.name, a.id),
        builder: (hovered) => Text(
          a.name,
          style: style.copyWith(
            color: hovered ? Colors.white : style.color,
            decoration: hovered ? TextDecoration.underline : null,
            decorationColor: Colors.white70,
          ),
        ),
      ));
      if (i < refs.length - 1) children.add(Text(', ', style: style));
    }
    return Hero(
      tag: 'player_artist_${song.id}',
      child: Material(
        color: Colors.transparent,
        child: Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: children),
      ),
    );
  }

  /// Navigate to a specific artist. See [PlayerLinks.openArtist].
  Future<void> _openArtist(BuildContext context, String name, String id) =>
      PlayerLinks.openArtist(context, ref, name, id);

  @override
  void dispose() {
    if (_routeAnim != null && _routeStatusListener != null) {
      _routeAnim!.removeStatusListener(_routeStatusListener!);
      _routeAnim = null;
      _routeStatusListener = null;
    }
    _queuePull.dispose();
    if (_meterHeld) {
      _meterHeld = false;
      AudioLevelMeter.instance.release();
    }
    AppNavigation.markPlayerClosed();
    _flipController.dispose();
    _swipe.dispose();
    _slideRecenterController.dispose();
    _heartBurstController.dispose();
    _hOffset.dispose();
    _loadingCheckTimer?.cancel();
    _loadingFailsafeTimer?.cancel();
    _settleTimer?.cancel();
    _feedbackTimer?.cancel();
    _feedbackTimer = null;
    _seekCommitTimer?.cancel();
    _seekClearTimer?.cancel();
    _seekPreview.dispose();
    super.dispose();
  }

  void _triggerFeedback(bool isLeft) { 
    setState(() { 
      if (isLeft) { _showLeftFeedback = true; _showRightFeedback = false; } 
      else { _showRightFeedback = true; _showLeftFeedback = false; } 
    }); 
    _feedbackTimer?.cancel(); 
    _feedbackTimer = Timer(const Duration(milliseconds: 600), () { 
      if (mounted) setState(() { _showLeftFeedback = false; _showRightFeedback = false; }); 
    }); 
  }

  /// Flips between the artwork and the lyrics face, carrying the content in the
  /// direction of the swipe. [velocity] gives the direction: negative for
  /// right-to-left, positive for left-to-right; a tap control passes the direction it
  /// wants.
  ///
  /// One direction per face: swipe left to reveal the lyrics, swipe right to return
  /// to the artwork. A left-to-right swipe on the artwork face does nothing, because
  /// that's the iOS back gesture (main_layout gives it a left-edge strip) and the two
  /// would otherwise fight.
  void _handleFlip(double velocity) {
    // Input during a swap is dropped rather than queued.
    if (_flipController.isAnimating) return;
    final bool wantsLyrics = velocity < 0;
    // Everything but live radio: a sideways swipe on the artwork does
    // nothing; the lyrics open from their button (Flow's player). Radio still
    // flips to its schedule.
    final current = ref.read(playerProvider).currentSong;
    if (current != null && current.mediaKind != MediaKind.liveStream) return;
    // Already on the face this gesture asks for — i.e. it was swiped the wrong
    // way. Ignored rather than toggled, so the stroke stays available to
    // whatever else wants it.
    if (wantsLyrics == _showLyrics) return;
    setState(() {
      _showLyrics = wantsLyrics;
      _swapDirection = wantsLyrics ? -1 : 1;
    });
    _flipController.forward(from: 0.0);
  }

  void _openLyrics() => openFlowLyrics(context);

  /// Flow's lyrics page: on computers opens inside the desktop center stage
  /// (replacing PlayerPage while keeping the sidebar, right side pane, and
  /// bottom mini-player visible); on phones rises over the player.
  static void openFlowLyrics(BuildContext context) {
    HapticService.selection();
    if (DesktopShell.computer(context)) {
      openDesktopLyrics();
      return;
    }
    Navigator.of(context, rootNavigator: true).push(PageRouteBuilder<void>(
      opaque: true,
      transitionDuration: const Duration(milliseconds: 340),
      reverseTransitionDuration: const Duration(milliseconds: 260),
      pageBuilder: (_, __, ___) => const DesktopPlayerKeys(child: FlowLyricsPage()),
      // Rises from the bottom edge, as Flow's lyrics sheet does. No fade: a
      // full-screen page at part opacity is drawn offscreen every frame, the
      // costliest kind of frame there is (the stutters in the perf log), while
      // a slide only moves an already drawn page.
      transitionsBuilder: (_, animation, __, child) => SlideTransition(
        position: animation.drive(
          Tween(begin: const Offset(0, 1), end: Offset.zero)
              .chain(CurveTween(curve: Curves.easeOutCubic)),
        ),
        child: RepaintBoundary(child: child),
      ),
    ));
  }

  /// Vertical drags on the player (Flow's): down closes it to the mini
  /// player, up opens the queue. Content that scrolls vertically inside the
  /// page takes its own drags first.
  double _verticalDrag = 0;

  /// Downward: the sheet follows the finger (Flow's player), from the first
  /// movement down.
  void _onVerticalDragUpdate(DragUpdateDetails details) {
    final dy = details.primaryDelta ?? 0;
    _verticalDrag += dy;
    final route = ModalRoute.of(context);
    // Upward first: the queue sheet follows the finger, both ways, until release.
    if (_queueClaimed ||
        (!DesktopShell.computer(context) &&
            !(route is PlayerRoute && route.isTracking) &&
            _verticalDrag < 0)) {
      if (!_queueClaimed) {
        _queueClaimed = true;
        _queuePull.claim();
      }
      _queuePull.dragBy(dy);
      return;
    }
    if (route is! PlayerRoute) return;
    if (!route.isTracking && _verticalDrag > 6) route.beginTracking();
    if (route.isTracking) {
      route.track(1 - _verticalDrag.clamp(0.0, double.infinity) / MediaQuery.sizeOf(context).height);
    }
  }

  void _onVerticalDragEnd(DragEndDetails details) {
    final v = details.primaryVelocity ?? 0;
    final d = _verticalDrag;
    _verticalDrag = 0;
    if (_queueClaimed) {
      _queueClaimed = false;
      _queuePull.settle(v, d);
      return;
    }
    final route = ModalRoute.of(context);
    if (route is PlayerRoute && route.isTracking) {
      // Flow's resolveMusicSheetDragTarget for an open sheet: a drag that
      // ended no lower than it began stays open; otherwise more than 5 px
      // down closes it, and a smaller one goes by a flick past 150 px/s.
      final close = d <= 0
          ? false
          : (d > PlayerRoute.dragDecidesPx ? true : v > 150);
      route.endTracking(open: !close, velocity: v);
      return;
    }
    if (v > 700 || d > 110) {
      _animateAndPop();
    } else if (v < -700 || d < -110) {
      HapticService.light();
      _showQueueSheet(context);
    }
  }

  void _showQueueSheet(BuildContext context) {
    // Phones: Flow's pull-up queue inside the player, opened all the way.
    if (!DesktopShell.computer(context)) {
      _queuePull.open();
      return;
    }
    // Owned by this call, not the State: the sheet is transient, and holding a
    // controller past its route would keep a dead extent around. Disposed in
    // whenComplete below, which runs whether the sheet is dismissed by drag,
    // back button or tapping the scrim.
    final sheetController = DraggableScrollableController();
    showAdaptiveSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      // Keeps a fully-expanded sheet clear of the status bar, so maxChildSize
      // 1.0 means "all the usable height" rather than "up under the clock".
      useSafeArea: true,
      builder: (context) {
        // A draggable sheet that can be pulled up to cover the page, after which the list
        // scrolls. QueueSheet drives its list with the controller the sheet hands out,
        // which is what lets one gesture resize the sheet while short and scroll the queue
        // while full.
        return DraggableScrollableSheet(
          controller: sheetController,
          // Opens full from the player page, since the queue is what you came for. Still
          // draggable: collapsedSize remains a snap point.
          initialChildSize: 1.0,
          minChildSize: QueueSheet.minSize,
          maxChildSize: 1.0,
          // The sheet takes only the height it is given rather than filling the
          // modal, so the area above it stays tappable to dismiss.
          expand: false,
          // Settle on a useful height rather than wherever the finger stopped.
          // minChildSize and maxChildSize are implicit snap points, so listing
          // only the middle one avoids duplicating them.
          snap: true,
          snapSizes: const [QueueSheet.collapsedSize],
          builder: (ctx, controller) => QueueSheet(
            scrollController: controller,
            sheetController: sheetController,
          ),
        );
      },
    ).whenComplete(sheetController.dispose);
  }

  /// Left-edge swipe to close the player, iOS only. The player is pushed on the root
  /// navigator, so MainLayout's edge strip (`_withIosBackGesture`) sits underneath and
  /// never sees the gesture, and this PageRouteBuilder has no Cupertino back gesture
  /// of its own. Calls exactly what the chevron calls. Rightward flick only, in the
  /// 22 px strip, so it doesn't take the artwork's horizontal drag (which opens lyrics
  /// with a leftward swipe; see [_handleFlip]). Android keeps its system back
  /// gesture.
  Widget _withEdgeBackGesture(Widget child) {
    if (kIsWeb || !Platform.isIOS) return child;
    return Stack(
      children: [
        child,
        Positioned(
          left: 0,
          top: 0,
          bottom: 0,
          width: 22,
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onHorizontalDragEnd: (details) {
              if ((details.primaryVelocity ?? 0) > 150) _animateAndPop();
            },
          ),
        ),
      ],
    );
  }

  void _animateAndPop() {
    if (!mounted) return;
    if (widget.embeddedInDesktopShell) {
      closeDesktopOverlay();
      return;
    }
    // The route handles the collapse animation (HydrvTransition in reverse).
    Navigator.of(context).pop();
  }

 @override
  Widget build(BuildContext context) {
    // Watch each field separately via select(), so the page doesn't rebuild on every
    // position update. Position is read through currentPositionProvider instead. Only
    // fields this build actually reads are watched; each extra watch would re-render
    // the whole page (blur, artwork card, gradients) when that field changed.
    final song           = ref.watch(playerProvider.select((p) => p.currentSong));
    // isPlaying is deliberately not watched here: it's read in a Consumer around the
    // transport controls (the only part that changes on play/pause), so the whole page
    // doesn't rebuild.
    final repeatMode     = ref.watch(playerProvider.select((p) => p.repeatMode));
    final duration       = ref.watch(playerProvider.select((p) => p.duration));
    // The source and the collection's name are NOT watched here: the header's
    // PlayingFromLabel watches them itself, since watching them on this page
    // rebuilt the whole player whenever a collection label changed.

    ref.listen(playerProvider.select((s) => s.currentSong?.id), (prev, next) {
      if (prev != next && next != null) {
        _slideRecenterController.stop();
        _hOffset.value = 0.0;
        
        if (mounted) {
          setState(() {
            _isLoadingNewSong = true;
            
            // A new track always arrives showing its artwork. Snapped, not
            // animated — the swap animation belongs to the swipe gesture, and
            // playing it here would read as the card flipping on its own.
            _showLyrics = false;
            _flipController.value = 1.0;
          });
          ref.invalidate(lyricsProvider);
          
          _loadingCheckTimer?.cancel();
          _loadingFailsafeTimer?.cancel();
          _loadingCheckTimer = Timer.periodic(const Duration(milliseconds: 300), (timer) {
            if (!mounted) { timer.cancel(); return; }
            final currentPos = currentPositionProvider.value;
            final playerState = ref.read(playerProvider);

            if (currentPos.inMilliseconds > 100 ||
                playerState.isPlaying ||
                (!playerState.isLoading && playerState.currentSong?.id == next)) {
              setState(() { _isLoadingNewSong = false; });
              timer.cancel();
            }
          });

          // Failsafe: clear the loading overlay after 4 s regardless, and stop the 300 ms
          // poll. Stored in a field so it's cancelled on the next song change and on
          // dispose.
          _loadingFailsafeTimer = Timer(const Duration(seconds: 4), () {
            _loadingCheckTimer?.cancel();
            if (mounted && _isLoadingNewSong) {
              setState(() { _isLoadingNewSong = false; });
            }
          });
        }
      }
    });

    // Lyrics kick off a network fetch the moment they're watched — deferred
    // until the open transition has landed so it never competes with the slide.
    final AsyncValue<LyricsData?> lyricsAsync =
        _routeSettled ? ref.watch(lyricsProvider) : const AsyncValue.loading();
    final notifier = ref.read(playerProvider.notifier);
    // `liked` is deliberately not watched here; it's read in a narrow Consumer on the
    // heart button (see _buildControls), so a like doesn't re-run the whole build.
    final screenWidth = MediaQuery.of(context).size.width;
    final themeColor = ref.watch(playerColorProvider);

    if (song == null) {
      // Never trap the user on an indefinite loading spinner if playback was
      // dismissed or cleared (e.g. notification stop, account reset) while
      // PlayerPage was open on top of the stack. Pop cleanly back to the tab.
      if (!_poppingOnEmptySong) {
        _poppingOnEmptySong = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          if (ref.read(playerProvider).currentSong != null) {
            _poppingOnEmptySong = false;
            return;
          }
          if (widget.embeddedInDesktopShell) {
            closeDesktopPlayerAndLyrics();
            return;
          }
          final nav = Navigator.of(context);
          if (nav.canPop()) nav.pop();
        });
      }
      return Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          elevation: 0,
          leading: IconButton(
            tooltip: 'Close player',
            icon: const Icon(Icons.keyboard_arrow_down_rounded, color: Colors.white),
            onPressed: () {
              if (widget.embeddedInDesktopShell) {
                closeDesktopPlayerAndLyrics();
                return;
              }
              final nav = Navigator.of(context);
              if (nav.canPop()) nav.pop();
            },
          ),
        ),
        body: const SizedBox.shrink(),
      );
    }
    _poppingOnEmptySong = false;


    final isComputer = DesktopShell.computer(context);

    final playerContent = RepaintBoundary(
      child: _withEdgeBackGesture(Scaffold(
          backgroundColor: Colors.transparent,
          // The player has no text fields of its own; without this, every
          // keyboard frame from sheets ABOVE it (Listen Together's join code)
          // re-laid-out this entire page beneath the transparent modal — the
          // "bloaty" keyboard feel.
          resizeToAvoidBottomInset: false,
          body: Stack(
            children: [
              // 1. Background layer: full-bleed blurred cover art, edge to edge.
              //    • SizedBox.expand forces tight full-screen constraints down to the image, so
              //      it can never be a floating square;
              //    • BoxFit.cover plus Transform.scale(1.6) pushes the blur's soft edge off
              //      screen, and ClipRect trims it;
              //    • a light scrim (30→70% black) keeps the art visible all the way down;
              //    • an opaque black floor, so the route below never shows through while the
              //      page slides or is dragged away;
              //    • the blur is rasterised once per song in a RepaintBoundary, deferred until
              //      the open transition finishes (_routeSettled) so it never costs animation
              //      frames.
              Positioned.fill(
                // No ValueListenableBuilder any more: the drag-dismiss that used
                // to fade this layer as your finger moved is gone, so the
                // background is simply static for the page's lifetime.
                child: Builder(
                  builder: (context) {
                    final isOled = ref.watch(pureBlackProvider) ||
                        ref.watch(playerBackgroundStyleProvider) == 'black';
                    final bgStyle = ref.watch(playerBackgroundStyleProvider);
                    if (isOled) {
                      return const ColoredBox(color: Colors.black);
                    }
                    if (bgStyle == 'radial') {
                      return DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: RadialGradient(
                            center: const Alignment(0.0, -0.35),
                            radius: 1.15,
                            colors: [
                              themeColor.withValues(alpha: 0.25),
                              const Color(0xFF060606),
                              Colors.black,
                            ],
                          ),
                        ),
                      );
                    }
                    if (bgStyle == 'aurora') {
                      final HSLColor hsl = HSLColor.fromColor(themeColor);
                      final Color secondaryColor = hsl
                          .withHue((hsl.hue + 48) % 360)
                          .withLightness((hsl.lightness * 0.85).clamp(0.2, 0.7))
                          .toColor();
                      return DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              themeColor.withValues(alpha: 0.32),
                              secondaryColor.withValues(alpha: 0.18),
                              const Color(0xFF07090E),
                              Colors.black,
                            ],
                            stops: const [0.0, 0.45, 0.8, 1.0],
                          ),
                        ),
                      );
                    }
                    return RepaintBoundary(
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          const ColoredBox(color: Colors.black),
                          AnimatedSwitcher(
                            duration: const Duration(milliseconds: 350),
                            child: !_routeSettled
                                ? const SizedBox.expand(key: ValueKey('bg_settling'))
                                : SizedBox.expand(
                                    key: ValueKey(song.image),
                                    child: _BakedBlur(
                                        path: song.image, sigma: 30, zoom: 1.35, decodeWidth: 360),
                                  ),
                          ),
                          const DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  Color(0x4D000000), // black 30%
                                  Color(0x73000000), // black 45%
                                  Color(0xB3000000), // black 70%
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),

              // 2. FOREGROUND LAYER
              //
              // A plain subtree: the route's own transition handles the movement.
              Builder(
                builder: (context) {
                  // The cover (it turns to the lyrics) and the controls, built
                  // once and arranged below: one column on a phone, Flow's
                  // wide player on a computer.
                  Widget artPane() =>
                      Expanded(
                        child: GestureDetector(
                          // The tour spotlights the swipe surface itself, since an action step only passes
                          // touches through the spotlit rect, and this widget handles the drag.
                          key: CoachAnchor.keyFor('player.artwork'),
                          behavior: HitTestBehavior.translucent,
                          onHorizontalDragStart: (_) {
                            _horizontalDragDelta = 0;
                            if (song.mediaKind != MediaKind.liveStream && !_showLyrics) {
                              _onArtworkDragStart();
                            }
                          },
                          onHorizontalDragUpdate: (details) {
                            _horizontalDragDelta += details.primaryDelta ?? 0;
                            _onArtworkDrag(details.primaryDelta ?? 0);
                          },
                          onHorizontalDragEnd: (details) {
                            if (_swiping) {
                              _onArtworkDragEnd();
                              _horizontalDragDelta = 0;
                              return;
                            }
                            final vel = details.primaryVelocity ?? 0;
                            if (vel.abs() > 160) {
                              _handleFlip(vel);
                            } else if (_horizontalDragDelta.abs() > 36) {
                              _handleFlip(_horizontalDragDelta);
                            }
                            _horizontalDragDelta = 0;
                          },
                          onHorizontalDragCancel: () {
                            _horizontalDragDelta = 0;
                            if (_swiping) _onArtworkDragEnd();
                          },
                          child: AnimatedBuilder(
                            animation: _flipController,
                            builder: (context, child) {
                              // The GlobalKeys keep the cover from blinking during a swipe. At rest the face is
                              // the direct child here; mid-swap it sits inside HydrvFaceSwap. Without a
                              // GlobalKey that move creates a fresh Image element with no retained frame, which
                              // paints the placeholder for a frame. With it, the element is reparented and keeps
                              // its decoded image.
                              Widget artworkFace() => KeyedSubtree(
                                    key: _artworkFaceKey,
                                    child: _buildArtworkCard(song.image, song),
                                  );
                              Widget lyricsFace() => KeyedSubtree(
                                    key: _lyricsFaceKey,
                                    child: _lyricsFace(lyricsAsync, notifier),
                                  );
                              // AT REST there is exactly ONE face in the tree —
                              // no transform, no opacity layer, and (when showing
                              // artwork) no lyrics subtree built just to be
                              // hidden. The controller stops before its last
                              // notification, so this branch also paints the
                              // settled frame of every swap.
                              if (!_flipController.isAnimating) {
                                return _showLyrics ? lyricsFace() : artworkFace();
                              }
                              return HydrvFaceSwap(
                                animation: _flipController,
                                direction: _swapDirection,
                                incoming:
                                    _showLyrics ? lyricsFace() : artworkFace(),
                                outgoing:
                                    _showLyrics ? artworkFace() : lyricsFace(),
                              );
                            },
                          ),
                        ),
                      );
                  Widget controlsPane() =>
                    // Controls: the only part that rebuilds on play/pause, since isPlaying is read
                    // here rather than in build().
                    Consumer(builder: (context, ref, _) {
                      final playing =
                          ref.watch(playerProvider.select((p) => p.isPlaying));
                      return _buildControls(context, song, notifier, playing,
                          repeatMode, screenWidth, themeColor, duration);
                    });
                  Widget buildTopHeader() {
                    Widget nowPlayingBadge() => Builder(builder: (context) {
                          final lt = ref.watch(listenTogetherProvider
                              .select((s) => s.active
                                  ? (s.role == LtRole.host
                                      ? '${s.members.length} listening'
                                      : 'with ${s.hostName ?? 'Host'}')
                                  : null));
                          if (lt != null) {
                            return GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () => showListenTogetherSheet(context),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      _LiveSessionDot(color: themeColor),
                                      const SizedBox(width: 6),
                                      const Text('Listen together', style: AuvyTokens.sectionLabel),
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    lt,
                                    style: AuvyTokens.rowTitle,
                                    textAlign: TextAlign.center,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              ),
                            );
                          }
                          return Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                'NOW PLAYING',
                                style: TextStyle(
                                  color: const Color(0xE6FFFFFF),
                                  fontSize: isComputer ? 12.5 : AuvyTokens.fontLg,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: isComputer ? 1.4 : 1.0,
                                ),
                              ),
                              const SizedBox(height: 2),
                              const PlayingFromLabel(),
                            ],
                          );
                        });

                    if (isComputer) {
                      return Padding(
                        padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
                        child: SizedBox(
                          height: 42,
                          child: Stack(
                            alignment: Alignment.center,
                            children: [
                              Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 108),
                                child: nowPlayingBadge(),
                              ),
                              Align(
                                alignment: Alignment.centerLeft,
                                child: _DesktopTopAction(
                                  icon: Icons.keyboard_arrow_down_rounded,
                                  iconSize: 24,
                                  tooltip: 'Close player (Esc)',
                                  onTap: () => widget.embeddedInDesktopShell
                                      ? closeDesktopOverlay()
                                      : Navigator.of(context).maybePop(),
                                ),
                              ),
                              Align(
                                alignment: Alignment.centerRight,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    _DesktopTopAction(
                                      icon: Icons.ios_share_rounded,
                                      iconSize: 19,
                                      tooltip: 'Share',
                                      onTap: () {
                                        HapticService.light();
                                        showSharePostcardDialog(
                                            context, song, ref.read(themeProvider));
                                      },
                                    ),
                                    const SizedBox(width: 6),
                                    const _AudioOutputButton(desktop: true),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    }

                    return Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          // No close arrow (Flow's player): dragging down
                          // or back closes it. Its corner holds Share; the
                          // slot keeps its width so the title stays centred
                          // (see _kTopBarCentreOffset).
                          SizedBox(
                            width: 46,
                            height: 46,
                            child: Center(
                              child: AuvyBounce(
                                onTap: () {
                                  HapticService.light();
                                  showSharePostcardDialog(
                                      context, song, ref.read(themeProvider));
                                },
                                child: const Padding(
                                  padding: EdgeInsets.all(8.0),
                                  child: Icon(Icons.ios_share_rounded,
                                      color: Colors.white70, size: 24),
                                ),
                              ),
                            ),
                          ),
                          Expanded(child: nowPlayingBadge()),
                          const _AudioOutputButton(),
                        ],
                      ),
                    );
                  }

                  if (isComputer) {
                    final fullWindowW = widget.embeddedInDesktopShell
                        ? View.of(context).physicalSize.width /
                            View.of(context).devicePixelRatio
                        : MediaQuery.sizeOf(context).width;
                    final showFusedQueue =
                        song.mediaKind != MediaKind.liveStream &&
                        fullWindowW >= roomyWidth;
                    final queueWidth =
                        (fullWindowW * 0.255).clamp(320.0, 390.0);
                    return SafeArea(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: Column(
                              children: [
                                buildTopHeader(),
                                Expanded(
                                  child: LayoutBuilder(builder: (context, box) {
                                    final noScrollbars =
                                        ScrollConfiguration.of(context)
                                            .copyWith(scrollbars: false);
                                    const estControlsHeight = 262.0;
                                    const gap = 22.0;
                                    final maxSideH =
                                        (box.maxHeight - estControlsHeight - gap - 24)
                                            .clamp(190.0, 380.0);
                                    final maxSideW =
                                        (box.maxWidth - 72).clamp(190.0, 380.0);
                                    final side =
                                        math.min(maxSideH, maxSideW).toDouble();
                                    final controlsW = (box.maxWidth - 64)
                                        .clamp(320.0, 560.0)
                                        .toDouble();
                                    return Center(
                                      child: ScrollConfiguration(
                                        behavior: noScrollbars,
                                        child: SingleChildScrollView(
                                          physics: const ClampingScrollPhysics(),
                                          padding: const EdgeInsets.fromLTRB(
                                              24, 4, 24, 20),
                                          child: SizedBox(
                                            width: controlsW,
                                            child: Column(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                SizedBox(
                                                  width: side,
                                                  height: side,
                                                  child: Column(
                                                      children: [artPane()]),
                                                ),
                                                const SizedBox(height: gap),
                                                Consumer(
                                                  builder: (context, ref, _) {
                                                    final playing = ref.watch(
                                                        playerProvider.select(
                                                            (p) => p.isPlaying));
                                                    return _buildDesktopControls(
                                                      context,
                                                      song,
                                                      notifier,
                                                      playing,
                                                      repeatMode,
                                                      themeColor,
                                                      duration,
                                                      showNarrowQueueButton:
                                                          !showFusedQueue &&
                                                              song.mediaKind !=
                                                                  MediaKind
                                                                      .liveStream,
                                                    );
                                                  },
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                    );
                                  }),
                                ),
                              ],
                            ),
                          ),
                          if (showFusedQueue)
                            Container(
                              width: queueWidth,
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.28),
                                border: Border(
                                  left: BorderSide(
                                    color: Colors.white.withValues(alpha: 0.08),
                                    width: 1,
                                  ),
                                ),
                              ),
                              padding: const EdgeInsets.only(top: 10),
                              child: const QueueSheet(
                                embedded: true,
                                transparentBackground: true,
                              ),
                            ),
                        ],
                      ),
                    );
                  }

                  return SafeArea(
                  child: Column(
                    children: [
                      buildTopHeader(),
                      // Swipe hint for the lyrics face; otherwise nothing suggests the artwork can be
                      // swiped. Deliberately quiet (a small chevron and faint label, no background), and
                      // hidden once lyrics are showing and for live radio (no lyrics face).
                      //
                      // Offset left by the same amount as the top bar's context badge
                      // ([_kTopBarCentreOffset]) so the two line up.
                      Padding(
                        padding: EdgeInsets.only(
                            left: _kTopBarCentreOffset < 0 ? -_kTopBarCentreOffset * 2 : 0,
                            right: _kTopBarCentreOffset > 0 ? _kTopBarCentreOffset * 2 : 0),
                        // Flow shows nothing between the bar and the cover;
                        // radio keeps the hint to its schedule.
                        child: song.mediaKind == MediaKind.liveStream
                            ? _LyricsSwipeHint(showing: _showLyrics, isRadio: true)
                            : const SizedBox(height: 12, width: double.infinity),
                      ),

                      artPane(),
                      controlsPane(),
                    ],
                  ),
                );
                },
              ),
            ],
          ),
        )),
    );

    if (isComputer) return playerContent;

    return _withQueuePull(
      context,
      GestureDetector(
        onVerticalDragStart: (_) {
          _verticalDrag = 0;
          _queueClaimed = false;
        },
        onVerticalDragUpdate: _onVerticalDragUpdate,
        onVerticalDragEnd: _onVerticalDragEnd,
        // A drag the system takes away part-way must still settle the sheet,
        // or it stays where the finger left it.
        onVerticalDragCancel: () {
          _verticalDrag = 0;
          if (_queueClaimed) {
            _queueClaimed = false;
            _queuePull.settle(0, 0);
          }
          final route = ModalRoute.of(context);
          if (route is PlayerRoute && route.isTracking) route.endTracking(open: true);
        },
        child: playerContent,
      ),
    );
  }

  /// Flow's queue: a sheet inside the player that an upward drag pulls up
  /// with the finger and the queue button opens (see queue_pull.dart). Back
  /// closes it before it closes the player. The computer keeps its queue
  /// beside the player.
  Widget _withQueuePull(BuildContext context, Widget player) {
    if (DesktopShell.computer(context)) return player;
    return ValueListenableBuilder<bool>(
      valueListenable: _queuePull.shown,
      builder: (context, shown, child) => PopScope(
        canPop: !shown,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _queuePull.close();
        },
        child: child!,
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Flow's CompactPlayerLayout: as the queue pulls up, the player
          // underneath scales down smoothly (up to 6%) so the sheet feels
          // spatially layered. Transform.scale stays unconditionally in the
          // tree so crossing f=0.005 never remounts PlayerPage or kills the
          // active vertical drag gesture.
          AnimatedBuilder(
            animation: _queuePull.offset,
            child: player,
            builder: (context, child) {
              final f = _queuePull.fraction;
              final scale = f <= 0.005 ? 1.0 : 1.0 - (f * 0.06);
              return Transform.scale(
                scale: scale,
                alignment: Alignment.topCenter,
                // Under a fully open queue the player can't be seen, so it isn't
                // painted (its seek bar and meter otherwise redraw it every frame
                // while the queue scrolls). Kept mounted and sized, so nothing
                // restarts when the sheet comes down.
                child: Visibility(
                  visible: f < 0.999,
                  maintainState: true,
                  maintainAnimation: true,
                  maintainSize: true,
                  child: child!,
                ),
              );
            },
          ),
          QueuePullSheet(pull: _queuePull, child: QueueSheet(pull: _queuePull)),
        ],
      ),
    );
  }

  /// Bespoke desktop-native controls for the fused Now Playing studio stage:
  /// wide desktop proportions (up to 560 px), inline flanking seekbar
  /// timestamps, spacious circular 5-control transport cluster, and a sleek
  /// bottom utility & volume strip — distinct from the mobile pill layout.
  Widget _buildDesktopControls(
    BuildContext context,
    Song song,
    PlayerNotifier notifier,
    bool isPlaying,
    pp.RepeatMode repeatMode,
    Color themeColor,
    Duration duration, {
    required bool showNarrowQueueButton,
  }) {
    final bool isLiveRadio = song.mediaKind == MediaKind.liveStream;
    final bool isPodcast = song.mediaKind == MediaKind.podcast;
    final chapters = isPodcast
        ? (ref.watch(podcastChaptersProvider).valueOrNull ??
            const <PodcastChapter>[])
        : const <PodcastChapter>[];
    final controlsColor = ref.watch(resolvedControlsColorProvider);
    final bool isControlsBlack =
        controlsColor.toARGB32() == 0xFF000000 ||
            controlsColor.computeLuminance() < 0.05;
    final Color accent = isControlsBlack ? Colors.white : controlsColor;
    final bool isControlsLight =
        ThemeData.estimateBrightnessForColor(controlsColor) == Brightness.light;
    final Color playIconColor = isControlsLight ? Colors.black : Colors.white;

    Widget buildDesktopTransport() {
      if (isLiveRadio) {
        return _buildRadioTransport(
          context,
          song,
          notifier,
          isPlaying,
          controlsColor,
          isControlsBlack,
          accent,
          playIconColor,
          themeColor,
        );
      }
      return Consumer(builder: (context, ref, _) {
        final isShuffle = ref.watch(playerProvider.select((p) => p.isShuffle));
        final isSmart = ref.watch(smartShuffleModeProvider);
        final isLoop = ref.watch(playerProvider.select((s) => s.isLoopActive));
        final repeatOn = isLoop || repeatMode != pp.RepeatMode.off;
        final seekSec =
            ref.watch(playerProvider.select((s) => s.seekJumpSeconds));
        final String repeatLabel;
        if (isLoop) {
          repeatLabel = 'A-B loop active. Long press to configure';
        } else {
          switch (repeatMode) {
            case pp.RepeatMode.off:
              repeatLabel =
                  'Repeat off. Click for repeat all. Hold for A-B looper';
            case pp.RepeatMode.all:
              repeatLabel =
                  'Repeat all. Click for repeat one. Hold for A-B looper';
            case pp.RepeatMode.one:
              repeatLabel =
                  'Repeat one. Click to turn off. Hold for A-B looper';
          }
        }

        Widget iconBtn({
          required IconData icon,
          required String tooltip,
          required VoidCallback onTap,
          VoidCallback? onDoubleTap,
          VoidCallback? onLongPress,
          GestureLongPressStartCallback? onLongPressStart,
          GestureLongPressEndCallback? onLongPressEnd,
          VoidCallback? onLongPressCancel,
          bool active = false,
          double size = 22,
          double box = 42,
          String? badge,
          Widget? overrideChild,
        }) {
          final fg = active
              ? accent
              : Colors.white.withValues(alpha: 0.80);
          return Tooltip(
            message: tooltip,
            child: Semantics(
              label: tooltip,
              button: true,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onTap,
                onDoubleTap: onDoubleTap,
                onLongPress: onLongPress,
                onLongPressStart: onLongPressStart,
                onLongPressEnd: onLongPressEnd,
                onLongPressCancel: onLongPressCancel,
                child: DesktopHover(
                  builder: (context, hovered) => AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    width: box,
                    height: box,
                    decoration: BoxDecoration(
                      color: active
                          ? accent.withValues(alpha: hovered ? 0.24 : 0.16)
                          : (hovered
                              ? Colors.white.withValues(alpha: 0.10)
                              : Colors.transparent),
                      shape: BoxShape.circle,
                    ),
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        overrideChild ?? Icon(icon, color: fg, size: size),
                        if (badge != null)
                          Positioned(
                            right: 4,
                            top: 4,
                            child: Text(
                              badge,
                              style: TextStyle(
                                color: accent,
                                fontSize: 8.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          )
                        else if (active)
                          Positioned(
                            bottom: 4,
                            child: Container(
                              width: 4,
                              height: 4,
                              decoration: BoxDecoration(
                                color: accent,
                                shape: BoxShape.circle,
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

        Widget skipBtn({required bool next}) {
          final tooltip = next
              ? 'Next (${DesktopShell.cmdName}+→)'
              : 'Previous (${DesktopShell.cmdName}+←)';
          final feedback = next ? _showRightFeedback : _showLeftFeedback;
          final speedActive = next ? _isSpeedingUp : _isSlowingDown;
          return iconBtn(
            icon: next ? Icons.skip_next_rounded : Icons.skip_previous_rounded,
            tooltip: tooltip,
            size: 30,
            box: 46,
            onTap: () {
              HapticService.light();
              _pulseSkip(next);
              if (ref
                  .read(listenTogetherProvider.notifier)
                  .requestSkip(next: next)) {
                return;
              }
              next ? notifier.playNext() : notifier.playPrevious();
            },
            onDoubleTap: () {
              HapticService.light();
              next ? notifier.seekForward() : notifier.seekBackward();
              _triggerFeedback(!next);
            },
            onLongPressStart: (_) {
              _speedBeforeScrub = ref.read(playerProvider).speed;
              notifier.setSpeed(next ? 2.0 : 0.5);
              setState(
                  () => next ? _isSpeedingUp = true : _isSlowingDown = true);
              HapticService.light();
            },
            onLongPressEnd: (_) {
              notifier.setSpeed(_speedBeforeScrub);
              setState(() => next
                  ? _isSpeedingUp = false
                  : _isSlowingDown = false);
            },
            onLongPressCancel: () {
              if (_isSpeedingUp || _isSlowingDown) {
                notifier.setSpeed(_speedBeforeScrub);
                setState(() {
                  _isSpeedingUp = false;
                  _isSlowingDown = false;
                });
              }
            },
            overrideChild: feedback
                ? _FeedbackIcon(
                    icon: next ? Icons.forward_rounded : Icons.replay_rounded,
                    text: next ? '+${seekSec}s' : '-${seekSec}s',
                  )
                : (speedActive
                    ? _FeedbackIcon(
                        icon: next ? Icons.fast_forward : Icons.fast_rewind,
                        text: next ? '2x' : '0.5x',
                      )
                    : null),
          );
        }

        final playBtn = Tooltip(
          message: isPlaying ? 'Pause (Space)' : 'Play (Space)',
          child: Semantics(
            label: isPlaying ? 'Pause' : 'Play',
            button: true,
            child: AuvyBounce(
              onTap: () {
                HapticService.selection();
                if (ref
                    .read(listenTogetherProvider.notifier)
                    .scheduleToggle()) {
                  return;
                }
                notifier.togglePlay();
              },
              child: DesktopHover(
                builder: (context, hovered) => AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOutCubic,
                  width: 58,
                  height: 58,
                  decoration: BoxDecoration(
                    color: hovered
                        ? Color.alphaBlend(
                            Colors.white.withValues(alpha: 0.12),
                            controlsColor,
                          )
                        : controlsColor,
                    shape: BoxShape.circle,
                    border: isControlsBlack
                        ? Border.all(
                            color: Colors.white.withValues(alpha: 0.28),
                            width: 1.5,
                          )
                        : null,
                    boxShadow: [
                      BoxShadow(
                        color: accent.withValues(alpha: hovered ? 0.36 : 0.22),
                        blurRadius: hovered ? 22 : 14,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: Icon(
                    isPlaying
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                    color: playIconColor,
                    size: 32,
                  ),
                ),
              ),
            ),
          ),
        );

        return Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (isPodcast)
              iconBtn(
                icon: Icons.replay_10_rounded,
                tooltip: 'Back 10 seconds',
                onTap: () {
                  HapticService.light();
                  notifier.seekBy(const Duration(seconds: -10));
                },
              )
            else
              iconBtn(
                icon: isSmart
                    ? Icons.auto_awesome_rounded
                    : Icons.shuffle_rounded,
                tooltip: isSmart
                    ? 'Smart shuffle'
                    : (isShuffle ? 'Shuffle on' : 'Shuffle off'),
                active: isShuffle || isSmart,
                onTap: () {
                  HapticService.light();
                  notifier.cycleShuffleMode();
                },
              ),
            const SizedBox(width: 16),
            skipBtn(next: false),
            const SizedBox(width: 18),
            playBtn,
            const SizedBox(width: 18),
            skipBtn(next: true),
            const SizedBox(width: 16),
            if (isPodcast)
              iconBtn(
                icon: Icons.forward_30_rounded,
                tooltip: 'Forward 30 seconds',
                onTap: () {
                  HapticService.light();
                  notifier.seekBy(const Duration(seconds: 30));
                },
              )
            else
              iconBtn(
                icon: isLoop
                    ? Icons.repeat_on_rounded
                    : (repeatMode == pp.RepeatMode.one
                        ? Icons.repeat_one_rounded
                        : Icons.repeat_rounded),
                tooltip: repeatLabel,
                active: repeatOn,
                badge: isLoop ? 'AB' : null,
                onTap: () => notifier.cycleRepeatMode(),
                onLongPress: () {
                  HapticService.selection();
                  showABLooperSheet(context, ref, themeColor);
                },
              ),
          ],
        );
      });
    }

    Widget buildDesktopFooter() {
      if (isLiveRadio) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildRadioActions(
                context, song, controlsColor, isControlsBlack, themeColor),
            const SizedBox(height: 12),
            _DesktopPlayerVolume(accent: accent),
          ],
        );
      }

      Widget utilityPill({
        required IconData icon,
        required String label,
        required VoidCallback onTap,
        bool active = false,
      }) {
        return Tooltip(
          message: label,
          child: Semantics(
            label: label,
            button: true,
            child: AuvyBounce(
              onTap: onTap,
              child: DesktopHover(
                builder: (context, hovered) => AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  height: 36,
                  padding: const EdgeInsets.symmetric(horizontal: 13),
                  decoration: BoxDecoration(
                    color: active
                        ? accent.withValues(alpha: hovered ? 0.30 : 0.22)
                        : Colors.white
                            .withValues(alpha: hovered ? 0.12 : 0.065),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: active
                          ? accent.withValues(alpha: 0.38)
                          : Colors.white
                              .withValues(alpha: hovered ? 0.16 : 0.08),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        icon,
                        size: 16,
                        color: active
                            ? accent
                            : Colors.white.withValues(alpha: 0.88),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        label,
                        style: TextStyle(
                          color: active
                              ? accent
                              : Colors.white.withValues(alpha: 0.88),
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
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

      Widget utilityIcon({
        required IconData icon,
        required String tooltip,
        required VoidCallback onTap,
      }) {
        return Tooltip(
          message: tooltip,
          child: Semantics(
            label: tooltip,
            button: true,
            child: AuvyBounce(
              onTap: onTap,
              child: DesktopHover(
                builder: (context, hovered) => AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: Colors.white
                        .withValues(alpha: hovered ? 0.12 : 0.065),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: Colors.white
                          .withValues(alpha: hovered ? 0.16 : 0.08),
                    ),
                  ),
                  child: Icon(
                    icon,
                    size: 18,
                    color: Colors.white.withValues(alpha: 0.88),
                  ),
                ),
              ),
            ),
          ),
        );
      }

      return Consumer(builder: (context, ref, _) {
        final speed = ref.watch(playerProvider.select((s) => s.speed));
        final speedLabel =
            '${speed.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '')}×';
        return Row(
          children: [
            CoachAnchor(
              id: 'player.lyrics',
              child: utilityPill(
                icon: Icons.lyrics_outlined,
                label: isPodcast ? 'Transcript' : 'Lyrics',
                onTap: _openLyrics,
              ),
            ),
            if (isPodcast) ...[
              const SizedBox(width: 8),
              utilityPill(
                icon: Icons.speed_rounded,
                label: speedLabel,
                active: speed != 1.0,
                onTap: () {
                  HapticService.light();
                  showPitchTempoSheet(context, notifier, themeColor);
                },
              ),
            ],
            if (chapters.isNotEmpty) ...[
              const SizedBox(width: 8),
              utilityIcon(
                icon: Icons.toc_rounded,
                tooltip: 'Chapters',
                onTap: () {
                  HapticService.light();
                  _showChaptersSheet(context, chapters, themeColor, notifier);
                },
              ),
            ],
            if (showNarrowQueueButton) ...[
              const SizedBox(width: 8),
              utilityIcon(
                icon: Icons.queue_music_rounded,
                tooltip: 'Queue',
                onTap: () {
                  HapticService.light();
                  _showQueueSheet(context);
                },
              ),
            ],
            const SizedBox(width: 8),
            utilityIcon(
              icon: Icons.more_horiz_rounded,
              tooltip: 'More options',
              onTap: () => showAdaptiveSheet(
                context: context,
                backgroundColor: Colors.transparent,
                isScrollControlled: true,
                width: 324,
                atPointer: true,
                builder: (context) => PlayerMenuSheet(song: song),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: _DesktopPlayerVolume(accent: accent),
            ),
          ],
        );
      });
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // 1. Track title, artist, and download/like controls.
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _PlayerHoverLink(
                    enabled: true,
                    onTap: () {
                      HapticService.light();
                      PlayerLinks.openTitle(context, ref, song);
                    },
                    builder: (hovered) => Hero(
                      tag: 'player_title_${song.id}',
                      child: Material(
                        color: Colors.transparent,
                        child: MarqueeText(
                          text: song.title,
                          style: AuvyTokens.playerTitle.copyWith(
                            fontSize: 25,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.4,
                            decoration:
                                hovered ? TextDecoration.underline : null,
                            decorationColor: Colors.white70,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 3),
                  _buildArtistLine(context, song),
                ],
              ),
            ),
            const SizedBox(width: 14),
            if (!isLiveRadio)
              _LibraryCapsules(
                song: song,
                controlsColor: controlsColor,
                isControlsBlack: isControlsBlack,
              )
            else
              Consumer(
                builder: (context, ref, _) {
                  final isLiked = ref.watch(libraryProvider
                      .select((s) => s.isSongLiked(song.id)));
                  return AuvyBounce(
                    onTap: () {
                      HapticService.light();
                      ref.read(playerProvider.notifier).toggleLike();
                    },
                    child: Padding(
                      padding: const EdgeInsets.all(8.0),
                      child: Icon(
                        isLiked
                            ? Icons.favorite_rounded
                            : Icons.favorite_border_rounded,
                        color: isLiked
                            ? accent
                            : accent.withValues(alpha: 0.65),
                        size: 28,
                      ),
                    ),
                  );
                },
              ),
          ],
        ),
        SizedBox(height: isLiveRadio ? 12 : 18),

        // 2. Desktop inline seekbar with flanking tabular timestamps.
        ValueListenableBuilder<Duration>(
          valueListenable: currentPositionProvider,
          builder: (context, currentPos, _) {
            if (isLiveRadio) {
              return _RadioLiveBar(
                isPlaying: isPlaying,
                onAir: currentPos,
                themeColor: themeColor,
                onGoLive: notifier.goLiveRadio,
              );
            }
            final liveProgress = (duration.inMilliseconds > 0)
                ? (currentPos.inMilliseconds / duration.inMilliseconds)
                    .clamp(0.0, 1.0)
                : 0.0;
            return ValueListenableBuilder<double?>(
              valueListenable: _seekPreview,
              builder: (context, preview, ___) {
                final progress = preview ?? liveProgress;
                final shownPos = preview != null
                    ? Duration(
                        milliseconds:
                            (duration.inMilliseconds * preview).round())
                    : currentPos;
                // Desktop PlayerPage uses the global Apple Liquid Glass oval
                // slider for visual consistency with the desktop mini-player,
                // lyrics page, and settings sliders.
                Widget activeSlider = SizedBox(
                  height: 28,
                  child: DesktopGlassSlider(
                    activeTrackColor: themeColor,
                    inactiveTrackColor: Colors.white24,
                    accentColor: themeColor,
                    baseTrackHeight: 4.5,
                    enabled: duration.inMilliseconds > 0,
                    child: Slider(
                      value: progress.clamp(0.0, 1.0),
                      onChanged: duration.inMilliseconds <= 0
                          ? null
                          : (v) {
                              _seekCommitTimer?.cancel();
                              _seekClearTimer?.cancel();
                              _seekPreview.value = v;
                            },
                      onChangeEnd: duration.inMilliseconds <= 0
                          ? null
                          : (v) {
                              _seekCommitTimer?.cancel();
                              _seekClearTimer?.cancel();
                              _seekPreview.value = v;
                              notifier.seek(v);
                              _seekClearTimer = Timer(
                                const Duration(milliseconds: 350),
                                () => _seekPreview.value = null,
                              );
                            },
                    ),
                  ),
                );
                // On a computer: the pointer is over the seek bar (see SeekHover).
                activeSlider = SeekHover(
                    total: duration,
                    color: themeColor,
                    inset: 9,
                    child: activeSlider);

                final adRanges = <List<double>>[];
                final tickFracs = <double>[];
                PodcastChapter? adNow;
                if (isPodcast &&
                    duration.inMilliseconds > 0 &&
                    chapters.isNotEmpty) {
                  for (final c in chapters) {
                    final s = (c.start.inMilliseconds / duration.inMilliseconds)
                        .clamp(0.0, 1.0)
                        .toDouble();
                    if (s > 0.001 && s < 0.999) tickFracs.add(s);
                    if (!c.isAd) continue;
                    final e = ((c.end ?? duration).inMilliseconds /
                            duration.inMilliseconds)
                        .clamp(0.0, 1.0)
                        .toDouble();
                    if (e > s) adRanges.add([s, e]);
                    if (currentPos >= c.start &&
                        currentPos < (c.end ?? duration)) {
                      adNow = c;
                    }
                  }
                }
                final Duration? adEnd =
                    adNow == null ? null : (adNow.end ?? duration);
                final timeStyle = AuvyTokens.figure.copyWith(
                  color: AuvyTokens.textSecondary,
                  fontSize: 12.5,
                );
                final isStalled =
                    ref.watch(playerProvider.select((p) => p.isStalled));

                return Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (adNow != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: AuvyBounce(
                          onTap: () {
                            HapticService.light();
                            if (adEnd != null) notifier.seek(adEnd);
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 14, vertical: 6),
                            decoration: BoxDecoration(
                              color: Colors.redAccent.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(30),
                              border: Border.all(
                                  color:
                                      Colors.redAccent.withValues(alpha: 0.4)),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.fast_forward_rounded,
                                    color: Colors.redAccent, size: 15),
                                SizedBox(width: 4),
                                Text('Skip sponsor',
                                    style: TextStyle(
                                        color: Colors.redAccent,
                                        fontSize: AuvyTokens.fontXs,
                                        fontWeight: FontWeight.w500)),
                              ],
                            ),
                          ),
                        ),
                      ),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        GestureDetector(
                          onLongPress: () {
                            HapticService.medium();
                            showPitchTempoSheet(context, notifier, themeColor);
                          },
                          child: SizedBox(
                            width: 46,
                            child: Text(
                              shownPos.toMmSs(),
                              style: timeStyle,
                              textAlign: TextAlign.left,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: adRanges.isEmpty && tickFracs.isEmpty
                              ? activeSlider
                              : Stack(
                                  alignment: Alignment.center,
                                  children: [
                                    activeSlider,
                                    Positioned.fill(
                                      child: IgnorePointer(
                                        child: CustomPaint(
                                          painter: _ChapterMarkPainter(
                                            adRanges: adRanges,
                                            ticks: tickFracs,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                        ),
                        const SizedBox(width: 8),
                        GestureDetector(
                          onLongPress: () {
                            HapticService.medium();
                            showPitchTempoSheet(context, notifier, themeColor);
                          },
                          child: SizedBox(
                            width: 46,
                            child: Text(
                              duration.toMmSs(),
                              style: timeStyle,
                              textAlign: TextAlign.right,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (isStalled)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          ref.watch(connectivityProvider
                                  .select((c) => c.isOffline))
                              ? 'Offline — waiting for connection'
                              : 'Reconnecting…',
                          style: timeStyle.copyWith(
                            color: themeColor,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                  ],
                );
              },
            );
          },
        ),
        const SizedBox(height: 18),

        // 3. Desktop 5-control circular studio transport.
        buildDesktopTransport(),
        const SizedBox(height: 20),

        // 4. Desktop utility + inline volume footer bar.
        buildDesktopFooter(),
      ],
    );
  }

  Widget _buildControls(BuildContext context, Song song, PlayerNotifier notifier, bool isPlaying, pp.RepeatMode repeatMode, double screenWidth, Color themeColor, Duration duration) {
    final bool isLiveRadio = song.mediaKind == MediaKind.liveStream;
    final bool isPodcast = song.mediaKind == MediaKind.podcast;
    // Feed-declared chapters for the playing episode (sponsor segments get
    // shaded on the seek bar + a skip pill). Empty while loading / not found.
    final chapters = isPodcast
        ? (ref.watch(podcastChaptersProvider).valueOrNull ?? const <PodcastChapter>[])
        : const <PodcastChapter>[];
    final controlsColor = ref.watch(resolvedControlsColorProvider);
    final bool isControlsBlack =
        controlsColor.toARGB32() == 0xFF000000 || controlsColor.computeLuminance() < 0.05;
    final Color peripheralControlsColor = isControlsBlack ? Colors.white : controlsColor;
    final bool isControlsLight =
        ThemeData.estimateBrightnessForColor(controlsColor) == Brightness.light;
    final Color playIconColor = isControlsLight ? Colors.black : Colors.white;
    
    final bool isComputer = DesktopShell.computer(context);
    return Container(
      // Bottom padding under the transport: a SafeArea already wraps this column, so
      // this is only visual spacing. Desktop trims horizontal padding so the
      // column aligns cleanly inside its sized pane.
      padding: isComputer
          ? const EdgeInsets.symmetric(horizontal: 6, vertical: 4)
          : const EdgeInsets.only(bottom: 24, left: 24, right: 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 1. HEADER ROW: Title, Artist, & Like Button 
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _PlayerHoverLink(
                      enabled: isComputer,
                      onTap: () {
                        HapticService.light();
                        PlayerLinks.openTitle(context, ref, song);
                      },
                      builder: (hovered) => Hero(
                        tag: 'player_title_${song.id}',
                        child: Material(
                          color: Colors.transparent,
                          child: MarqueeText(
                            text: song.title,
                            // Flow's player sizes: the title at 22, bold (24 on desktop).
                            style: AuvyTokens.playerTitle.copyWith(
                              fontSize: isComputer ? 24 : 22,
                              fontWeight: FontWeight.w700,
                              decoration: hovered ? TextDecoration.underline : null,
                              decorationColor: Colors.white70,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    _buildArtistLine(context, song),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              
              if (!isLiveRadio)
                _LibraryCapsules(
                  song: song,
                  controlsColor: controlsColor,
                  isControlsBlack: isControlsBlack,
                )
              else
              // Watch `liked` in a NARROW Consumer so tapping the heart rebuilds
              // ONLY this icon — not the whole player page. Reading it at the
              // top-level build re-ran everything (incl. re-rasterising the
              // blurred background) on every like → the visible flicker.
              Consumer(
                builder: (context, ref, _) {
                  final isLiked = ref.watch(libraryProvider
                      .select((s) => s.isSongLiked(song.id)));
                  return AuvyBounce(
                    onTap: () {
                      HapticService.light();
                      ref.read(playerProvider.notifier).toggleLike();
                    },
                    child: Padding(
                      padding: const EdgeInsets.all(8.0),
                      child: Icon(
                        isLiked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                        color: isLiked ? peripheralControlsColor : peripheralControlsColor.withValues(alpha: 0.65),
                        size: 32,
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
          
          SizedBox(height: isLiveRadio ? 8 : 18),

          // 2. SLIDER & TIMESTAMPS
          ValueListenableBuilder<Duration>(
            valueListenable: currentPositionProvider, 
            builder: (context, currentPos, _) {
              if (isLiveRadio) {
                // Radio has no timeline to scrub, so the seek bar is replaced by
                // a status bar that tells the truth about where the listener is
                // relative to the broadcast. See [_RadioLiveBar].
                return _RadioLiveBar(
                  isPlaying: isPlaying,
                  onAir: currentPos,
                  themeColor: themeColor,
                  onGoLive: notifier.goLiveRadio,
                );
              }
              
              final liveProgress = (duration.inMilliseconds > 0) ? (currentPos.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0) : 0.0;
              final currentSliderStyle = ref.watch(sliderStyleProvider);
              return ValueListenableBuilder<double?>(
                valueListenable: _seekPreview,
                builder: (context, preview, ___) {
                  final progress = preview ?? liveProgress;
                  final shownPos = preview != null
                      ? Duration(milliseconds: (duration.inMilliseconds * preview).round())
                      : currentPos;
                  Widget activeSlider;
              
              switch (currentSliderStyle) {
                // The liquid style (AuvyFluidSlider).
                case SliderStyle.liquid:
                  activeSlider = AuvyFluidSlider(
                    value: progress,
                    isPlaying: isPlaying,
                    activeColor: themeColor,
                    inactiveColor: Colors.white24,
                    onChanged: _onSeekScrub,
                  );
                  break;
                case SliderStyle.waveform:
                  // The song's own waveform (TrackWaveform), not a drawn pattern.
                  activeSlider = TrackWaveformSlider(
                    songId: song.id,
                    progress: progress,
                    playhead: liveProgress,
                    isPlaying: isPlaying,
                    themeColor: themeColor,
                    onChanged: _onSeekScrub,
                  );
                  break;
                case SliderStyle.material: activeSlider = MaterialThumbSlider(progress: progress, themeColor: themeColor, onChanged: _onSeekScrub); break;
                case SliderStyle.minimal: activeSlider = MinimalSlider(progress: progress, themeColor: themeColor, onChanged: _onSeekScrub); break;
                // These three take isPlaying: their motion is meant to STOP when
                // audio does, so the slider itself reports the transport state.
                case SliderStyle.comet: activeSlider = CometSlider(progress: progress, themeColor: themeColor, isPlaying: isPlaying, onChanged: _onSeekScrub); break;
                case SliderStyle.elastic: activeSlider = ElasticSlider(progress: progress, themeColor: themeColor, onChanged: _onSeekScrub); break;
                case SliderStyle.pulse: activeSlider = PulseSlider(progress: progress, themeColor: themeColor, isPlaying: isPlaying, onChanged: _onSeekScrub); break;
                case SliderStyle.flow: activeSlider = FlowSlider(progress: progress, themeColor: themeColor, isPlaying: isPlaying, onChanged: _onSeekScrub); break;
                case SliderStyle.segmented: activeSlider = SegmentedSlider(progress: progress, themeColor: themeColor, onChanged: _onSeekScrub); break;
                case SliderStyle.timeline: activeSlider = TimelineSlider(progress: progress, themeColor: themeColor, onChanged: _onSeekScrub); break;
              }
              // On a computer: the pointer is over the seek bar (see SeekHover).
              activeSlider = SeekHover(total: duration, color: themeColor, child: activeSlider);

              final timeStyle = AuvyTokens.figure.copyWith(color: AuvyTokens.textSecondary);

              // Sponsor segments as fractions of the episode, shaded over the
              // seek bar (style-agnostic: painted on top of whichever slider
              // widget is active).
              final adRanges = <List<double>>[];
              final tickFracs = <double>[];
              PodcastChapter? adNow;
              if (isPodcast && duration.inMilliseconds > 0 && chapters.isNotEmpty) {
                for (final c in chapters) {
                  final s = (c.start.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0).toDouble();
                  if (s > 0.001 && s < 0.999) tickFracs.add(s);
                  if (!c.isAd) continue;
                  final e = ((c.end ?? duration).inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0).toDouble();
                  if (e > s) adRanges.add([s, e]);
                  if (currentPos >= c.start && currentPos < (c.end ?? duration)) adNow = c;
                }
              }
              final Duration? adEnd = adNow == null ? null : (adNow.end ?? duration);

              return Column(
                children: [
                  if (adNow != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          AuvyBounce(
                            onTap: () {
                              HapticService.light();
                              if (adEnd != null) notifier.seek(adEnd);
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                              decoration: BoxDecoration(
                                color: Colors.redAccent.withOpacity(0.14),
                                borderRadius: BorderRadius.circular(30),
                                border: Border.all(color: Colors.redAccent.withOpacity(0.4), width: 1),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: const [
                                  Icon(Icons.fast_forward_rounded, color: Colors.redAccent, size: 16),
                                  SizedBox(width: 4),
                                  Text('Skip sponsor',
                                      style: TextStyle(
                                          color: Colors.redAccent,
                                          fontSize: AuvyTokens.fontXs,
                                          fontWeight: FontWeight.w500)),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  adRanges.isEmpty && tickFracs.isEmpty
                      ? activeSlider
                      : Stack(
                          alignment: Alignment.center,
                          children: [
                            activeSlider,
                            Positioned.fill(
                              child: IgnorePointer(
                                child: CustomPaint(
                                  painter: _ChapterMarkPainter(adRanges: adRanges, ticks: tickFracs),
                                ),
                              ),
                            ),
                          ],
                        ),
                  const SizedBox(height: 10),
                  AuvyBounce(
                    onLongPressStart: (_) { HapticService.medium(); showPitchTempoSheet(context, notifier, themeColor); },
                    child: Container(
                      color: Colors.transparent,
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(shownPos.toMmSs(), style: timeStyle),
                          // Say something when no audio is coming out: a stall otherwise looks like normal
                          // playback with a frozen clock. Only shown once the stall has persisted (see the
                          // onBuffering listener), placed between the timestamps where the eye already is.
                          // It says which kind: a dropped connection (the user's to fix or wait out) or a
                          // stall on a working network (Auvy's own; waiting is the right response).
                          if (ref.watch(playerProvider
                              .select((p) => p.isStalled)))
                            Text(
                              ref.watch(connectivityProvider
                                      .select((c) => c.isOffline))
                                  ? 'Offline — waiting for connection'
                                  : 'Reconnecting…',
                              style: timeStyle.copyWith(
                                color: themeColor,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          Text(duration.toMmSs(), style: timeStyle),
                        ],
                      ),
                    ),
                  )
                ]
              );
                },
              );
            }
          ),

          // 3. Main media controls. Everything but radio: Flow's transport (round
          // previous and next either side of a wide play pill), then a row of
          // joined toggles (lyrics, shuffle, repeat, queue) and the menu. Live
          // radio keeps its own row below: pin, snap to live, the schedule, the
          // stream sheet.
          if (!isLiveRadio) ...[
            const SizedBox(height: 14),
            _buildFlowTransport(context, song, notifier, isPlaying, controlsColor,
                isControlsBlack, peripheralControlsColor, playIconColor),
            SizedBox(height: isComputer ? 14 : 18),
            _buildFlowActions(context, song, notifier, repeatMode, controlsColor,
                isControlsBlack, themeColor, isPodcast ? chapters : const []),
          ] else ...[
            // Live radio in Flow's layout: the same transport and joined
            // action row, with what a live station can do.
            const SizedBox(height: 14),
            _buildRadioTransport(context, song, notifier, isPlaying, controlsColor,
                isControlsBlack, peripheralControlsColor, playIconColor, themeColor),
            SizedBox(height: isComputer ? 14 : 18),
            _buildRadioActions(context, song, controlsColor, isControlsBlack, themeColor),
          ],
          if (isComputer) ...[
            const SizedBox(height: 14),
            _DesktopPlayerVolume(accent: peripheralControlsColor),
          ],
        ],
      ),
    );
  }

  /// Flow's transport for live radio: the previous and next stations of the
  /// list this one was started from (dimmed with none), and the play pill,
  /// which reconnects a stopped stream at the live point. Going back to live
  /// after a pause is on the live bar above.
  Widget _buildRadioTransport(
      BuildContext context,
      Song song,
      PlayerNotifier notifier,
      bool isPlaying,
      Color controlsColor,
      bool isControlsBlack,
      Color peripheral,
      Color playIconColor,
      Color themeColor) {
    final isComputer = DesktopShell.computer(context);
    final double btnH = isComputer ? 56 : 68;
    final double roundR = btnH / 2;
    final tonal = peripheral.withValues(alpha: 0.14);
    Widget round({required String label, required VoidCallback? onTap, required Widget child, Color? fill}) =>
        Expanded(
          flex: 45,
          child: Semantics(
            label: label,
            button: true,
            child: AuvyBounce(
              onTap: onTap ?? () {},
              child: DesktopHover(
                builder: (context, hovered) => AnimatedContainer(
                  duration: const Duration(milliseconds: 220),
                  height: btnH,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                      color: fill ?? (hovered ? peripheral.withValues(alpha: 0.22) : tonal),
                      borderRadius: BorderRadius.circular(roundR)),
                  child: child,
                ),
              ),
            ),
          ),
        );

    return SizedBox(
      height: btnH,
      child: Consumer(builder: (context, ref, _) {
        // Rebuilt as the station changes; the dial is set with it.
        final currentId = ref.watch(playerProvider.select((s) => s.currentSong?.id));
        final dial = notifier.radioStations;
        final others = dial.length > 1 && dial.any((s) => s.id == currentId);
        Widget step(bool next) => round(
              label: next ? 'Next station' : 'Previous station',
              onTap: !others
                  ? null
                  : () {
                      HapticService.light();
                      if (ref.read(listenTogetherProvider.notifier).requestSkip(next: next)) {
                        return;
                      }
                      next ? notifier.playNext() : notifier.playPrevious();
                    },
              child: Icon(next ? Icons.skip_next_rounded : Icons.skip_previous_rounded,
                  color: others ? peripheral : peripheral.withValues(alpha: 0.3),
                  size: isComputer ? 28 : 32),
            );
        return Row(
        children: [
          step(false),
          const SizedBox(width: 10),
          Expanded(
            flex: 130,
            child: AuvyBounce(
              onTap: () {
                HapticService.selection();
                if (!isPlaying) {
                  // A stopped stream is reconnected at the live point.
                  notifier.playSong(song, isManual: true, source: "Live Radio");
                  return;
                }
                if (ref.read(listenTogetherProvider.notifier).scheduleToggle()) return;
                notifier.togglePlay();
              },
              child: DesktopHover(
                builder: (context, hovered) => AnimatedContainer(
                  duration: const Duration(milliseconds: 240),
                  curve: Curves.easeOutBack,
                  height: btnH,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: hovered
                        ? Color.alphaBlend(Colors.white.withValues(alpha: 0.10), controlsColor)
                        : controlsColor,
                    borderRadius: BorderRadius.circular(isPlaying ? (isComputer ? 16 : 18) : roundR),
                    border: isControlsBlack
                        ? Border.all(color: Colors.white.withValues(alpha: 0.28), width: 1.5)
                        : null,
                  ),
                  child: Icon(
                    isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                    color: playIconColor,
                    size: isComputer ? 32 : 36,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          step(true),
        ],
      );
      }),
    );
  }

  /// Flow's joined action row for live radio: pin the station, what is on
  /// air (the cover turns to the programme, or the current track where the
  /// station publishes no schedule), the sleep timer and the stream's details,
  /// then the menu.
  Widget _buildRadioActions(BuildContext context, Song song, Color controlsColor,
      bool isControlsBlack, Color themeColor) {
    final accent = isControlsBlack ? Colors.white : controlsColor;
    return Consumer(builder: (context, ref, _) {
      final isPinned = ref.watch(pinnedRadioStationsProvider.select((list) => list.any(
          (s) => s.id == song.id || (s.urlResolved.isNotEmpty && s.urlResolved == song.id))));
      final segments = <_Segment>[
        _Segment(
          icon: isPinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
          label: isPinned ? 'Pinned' : 'Pin station',
          checked: isPinned,
          onTap: () {
            HapticService.selection();
            ref.read(pinnedRadioStationsProvider.notifier).togglePinFromSong(song);
            final pinned = ref.read(pinnedRadioStationsProvider.notifier).isSongPinned(song);
            AnimatedToast.show(
              context,
              text: pinned ? 'Pinned ${song.title}' : 'Unpinned ${song.title}',
              icon: pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
              color: themeColor,
            );
          },
        ),
        _Segment(
          icon: Icons.schedule_rounded,
          label: _showLyrics ? 'Show the cover' : 'On air',
          checked: _showLyrics,
          onTap: () {
            HapticService.selection();
            _handleFlip(_showLyrics ? 1.0 : -1.0);
          },
        ),
        _Segment(
          icon: Icons.bedtime_outlined,
          label: 'Sleep timer',
          checked: false,
          onTap: () {
            HapticService.light();
            showSleepTimerSheet(context, ref, themeColor);
          },
        ),
        _Segment(
          icon: Icons.tune_rounded,
          label: 'Stream info',
          checked: false,
          onTap: () {
            HapticService.selection();
            final schedule = RadioScheduleService.getScheduleForStation(song);
            final liveProgram =
                schedule.firstWhere((p) => p.isLiveNow, orElse: () => schedule.first);
            _showRadioTechnicalSheet(context, song, liveProgram, themeColor);
          },
        ),
      ];
      return Row(
        children: [
          Expanded(
            child: SizedBox(
              height: 42,
              child: Row(
                children: [
                  for (var i = 0; i < segments.length; i++) ...[
                    if (i > 0) const SizedBox(width: 4),
                    Expanded(
                      child: _SegmentButton(
                        segment: segments[i],
                        first: i == 0,
                        last: i == segments.length - 1,
                        accent: accent,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(width: 6),
          Semantics(
            label: 'More options',
            button: true,
            child: AuvyBounce(
              onTap: () => showAdaptiveSheet(
                context: context,
                backgroundColor: Colors.transparent,
                isScrollControlled: true,
                width: 324,
                atPointer: true,
                builder: (context) => PlayerMenuSheet(song: song),
              ),
              child: Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.22),
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.more_vert_rounded, color: Colors.white, size: 22),
              ),
            ),
          ),
        ],
      );
    });
  }

  /// Flow's transport: previous and next as round tonal buttons either side of
  /// a wide play pill whose corners round further while paused. Every gesture
  /// of the old row is kept: a tap skips (through Listen Together when in a
  /// session), a double tap seeks, a hold plays at 0.5× or 2×.
  bool _prevPulse = false;
  bool _nextPulse = false;

  /// The brief morph on a skip tap; see the side buttons in
  /// [_buildFlowTransport].
  void _pulseSkip(bool next) {
    setState(() => next ? _nextPulse = true : _prevPulse = true);
    Future.delayed(const Duration(milliseconds: 220), () {
      if (!mounted) return;
      setState(() => next ? _nextPulse = false : _prevPulse = false);
    });
  }

  Widget _buildFlowTransport(
      BuildContext context,
      Song song,
      PlayerNotifier notifier,
      bool isPlaying,
      Color controlsColor,
      bool isControlsBlack,
      Color peripheral,
      Color playIconColor) {
    final isComputer = DesktopShell.computer(context);
    final double btnH = isComputer ? 56 : 68;
    final double roundR = btnH / 2;
    final tonal = peripheral.withValues(alpha: 0.14);
    Widget side({
      required Key key,
      required bool next,
      required Widget child,
    }) =>
        Expanded(
          flex: 45,
          child: Consumer(builder: (context, ref, _) {
            final tooltip = next
                ? 'Next (${DesktopShell.cmdName}+→)'
                : 'Previous (${DesktopShell.cmdName}+←)';
            Widget button = AuvyBounce(
              key: key,
              onTap: () {
                HapticService.light();
                _pulseSkip(next);
                if (ref.read(listenTogetherProvider.notifier).requestSkip(next: next)) {
                  return;
                }
                next ? notifier.playNext() : notifier.playPrevious();
              },
              onDoubleTap: () {
                next ? notifier.seekForward() : notifier.seekBackward();
                _triggerFeedback(!next);
              },
              onLongPressStart: (_) {
                _speedBeforeScrub = ref.read(playerProvider).speed;
                notifier.setSpeed(next ? 2.0 : 0.5);
                setState(() => next ? _isSpeedingUp = true : _isSlowingDown = true);
                HapticService.light();
              },
              onLongPressEnd: (_) {
                notifier.setSpeed(_speedBeforeScrub);
                setState(() => next ? _isSpeedingUp = false : _isSlowingDown = false);
              },
              onLongPressCancel: () {
                if (_isSpeedingUp || _isSlowingDown) {
                  notifier.setSpeed(_speedBeforeScrub);
                  setState(() {
                    _isSpeedingUp = false;
                    _isSlowingDown = false;
                  });
                }
              },
              child: DesktopHover(
                builder: (context, hovered) {
                  // In action (just tapped, or held to scrub) the pill morphs
                  // to a rounded square and springs back, the way play does
                  // between play and pause.
                  final active = (next ? _nextPulse : _prevPulse) ||
                      (next ? _isSpeedingUp : _isSlowingDown);
                  return AnimatedContainer(
                    duration: const Duration(milliseconds: 240),
                    curve: Curves.easeOutBack,
                    height: btnH,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: active
                          ? peripheral.withValues(alpha: 0.26)
                          : (hovered ? peripheral.withValues(alpha: 0.22) : tonal),
                      borderRadius: BorderRadius.circular(
                          active ? (isComputer ? 16 : 18) : roundR),
                    ),
                    child: AnimatedSlide(
                      duration: const Duration(milliseconds: 240),
                      curve: Curves.easeOutBack,
                      offset: Offset(
                          (next ? _nextPulse : _prevPulse) ? (next ? 0.08 : -0.08) : 0,
                          0),
                      child: child,
                    ),
                  );
                },
              ),
            );
            return isComputer ? Tooltip(message: tooltip, child: button) : button;
          }),
        );

    final Widget playButton = AuvyBounce(
      onTap: () {
        HapticService.selection();
        // In a session the press becomes a SCHEDULE both devices
        // execute on the same server tick. See scheduleToggle.
        if (ref.read(listenTogetherProvider.notifier).scheduleToggle()) {
          return;
        }
        notifier.togglePlay();
      },
      child: DesktopHover(
        builder: (context, hovered) => AnimatedContainer(
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutBack,
          height: btnH,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: hovered
                ? Color.alphaBlend(Colors.white.withValues(alpha: 0.10), controlsColor)
                : controlsColor,
            borderRadius: BorderRadius.circular(isPlaying ? (isComputer ? 16 : 18) : roundR),
            border: isControlsBlack
                ? Border.all(color: Colors.white.withValues(alpha: 0.28), width: 1.5)
                : null,
          ),
          child: Icon(
            isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
            color: playIconColor,
            size: isComputer ? 32 : 36,
          ),
        ),
      ),
    );

    return SizedBox(
      height: btnH,
      child: Row(
        children: [
          side(
            key: CoachAnchor.keyFor('player.prev'),
            next: false,
            child: Consumer(builder: (context, ref, _) {
              final seekSec = ref.watch(playerProvider.select((s) => s.seekJumpSeconds));
              return _showLeftFeedback
                  ? _FeedbackIcon(icon: Icons.replay_rounded, text: "-${seekSec}s")
                  : (_isSlowingDown
                      ? const _FeedbackIcon(icon: Icons.slow_motion_video, text: "0.5x")
                      : Icon(Icons.skip_previous_rounded,
                          color: peripheral, size: isComputer ? 28 : 32));
            }),
          ),
          const SizedBox(width: 10),
          Expanded(
            flex: 130,
            child: isComputer
                ? Tooltip(
                    message: isPlaying ? 'Pause (Space)' : 'Play (Space)',
                    child: playButton,
                  )
                : playButton,
          ),
          const SizedBox(width: 10),
          side(
            key: CoachAnchor.keyFor('player.next'),
            next: true,
            child: Consumer(builder: (context, ref, _) {
              final seekSec = ref.watch(playerProvider.select((s) => s.seekJumpSeconds));
              return _showRightFeedback
                  ? _FeedbackIcon(icon: Icons.forward_rounded, text: "+${seekSec}s")
                  : (_isSpeedingUp
                      ? const _FeedbackIcon(icon: Icons.fast_forward, text: "2x")
                      : Icon(Icons.skip_next_rounded,
                          color: peripheral, size: isComputer ? 28 : 32));
            }),
          ),
        ],
      ),
    );
  }

  /// Flow's action row: joined toggles for lyrics, shuffle, repeat and the
  /// queue (plus chapters for an episode that has them), then the menu.
  /// Repeat keeps its hold for the A–B looper; shuffle cycles off → shuffle →
  /// smart shuffle as the queue sheet's button does. An episode has what
  /// listening to talk needs in their place: back 10 s, forward 30 s and its
  /// speed, as live radio has its own row.
  Widget _buildFlowActions(
      BuildContext context,
      Song song,
      PlayerNotifier notifier,
      pp.RepeatMode repeatMode,
      Color controlsColor,
      bool isControlsBlack,
      Color themeColor,
      List<PodcastChapter> chapters) {
    final accent = isControlsBlack ? Colors.white : controlsColor;
    return Consumer(builder: (context, ref, _) {
      final isShuffle = ref.watch(playerProvider.select((p) => p.isShuffle));
      final isSmart = ref.watch(smartShuffleModeProvider);
      final isLoop = ref.watch(playerProvider.select((s) => s.isLoopActive));
      final repeatOn = isLoop || repeatMode != pp.RepeatMode.off;
      final isEpisode = song.mediaKind == MediaKind.podcast;
      final speed = ref.watch(playerProvider.select((s) => s.speed));
      // 1.5×, 1.25×, 2×: no trailing zeros.
      final speedLabel =
          '${speed.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '')}×';

      final String repeatLabel;
      if (isLoop) {
        repeatLabel = 'A-B loop active. Long press to configure';
      } else {
        switch (repeatMode) {
          case pp.RepeatMode.off:
            repeatLabel = 'Repeat off. Tap to repeat all. Long press for A-B looper';
          case pp.RepeatMode.all:
            repeatLabel = 'Repeat all. Tap to repeat one. Long press for A-B looper';
          case pp.RepeatMode.one:
            repeatLabel = 'Repeat one. Tap to turn repeat off. Long press for A-B looper';
        }
      }

      final isComputer = DesktopShell.computer(context);
      final fullWindowW = widget.embeddedInDesktopShell
          ? View.of(context).physicalSize.width / View.of(context).devicePixelRatio
          : MediaQuery.sizeOf(context).width;
      final hasSidePane = isComputer && fullWindowW >= roomyWidth;

      return ValueListenableBuilder<DesktopPane?>(
        valueListenable: desktopPane,
        builder: (context, shellPane, _) => ValueListenableBuilder<bool>(
        valueListenable: playerSidePaneVisible,
        builder: (context, paneOpen, _) => ValueListenableBuilder<DesktopPane>(
          valueListenable: playerPaneTab,
          builder: (context, activePane, _) {
            final queueChecked = widget.embeddedInDesktopShell
                ? (hasSidePane && shellPane == DesktopPane.queue)
                : (hasSidePane && paneOpen);
            final segments = <_Segment>[
              _Segment(
                icon: Icons.lyrics_outlined,
                label: isEpisode ? 'Transcript' : 'Lyrics',
                checked: false,
                onTap: _openLyrics,
                anchorId: 'player.lyrics',
              ),
              if (isEpisode) ...[
                _Segment(
                  icon: Icons.replay_10_rounded,
                  label: 'Back 10 seconds',
                  checked: false,
                  onTap: () {
                    HapticService.light();
                    notifier.seekBy(const Duration(seconds: -10));
                  },
                ),
                _Segment(
                  icon: Icons.forward_30_rounded,
                  label: 'Forward 30 seconds',
                  checked: false,
                  onTap: () {
                    HapticService.light();
                    notifier.seekBy(const Duration(seconds: 30));
                  },
                ),
                _Segment(
                  icon: Icons.speed_rounded,
                  label: 'Speed $speedLabel',
                  // Lit, with the pace beside it, while not at normal speed.
                  checked: speed != 1.0,
                  badge: speed != 1.0 ? speedLabel : null,
                  onTap: () {
                    HapticService.light();
                    showPitchTempoSheet(context, notifier, themeColor);
                  },
                ),
              ] else ...[
              _Segment(
                icon: isSmart ? Icons.auto_awesome_rounded : Icons.shuffle_rounded,
                label: isSmart ? 'Smart shuffle' : (isShuffle ? 'Shuffle on' : 'Shuffle off'),
                checked: isShuffle || isSmart,
                onTap: () {
                  HapticService.light();
                  notifier.cycleShuffleMode();
                },
              ),
              _Segment(
                icon: isLoop
                    ? Icons.repeat_on_rounded
                    : (repeatMode == pp.RepeatMode.one ? Icons.repeat_one_rounded : Icons.repeat_rounded),
                label: repeatLabel,
                checked: repeatOn,
                badge: isLoop ? 'AB' : null,
                onTap: () => notifier.cycleRepeatMode(),
                onLongPress: () {
                  HapticService.selection();
                  showABLooperSheet(context, ref, themeColor);
                },
              ),
              ],
              if (chapters.isNotEmpty)
                _Segment(
                  icon: Icons.toc_rounded,
                  label: 'Chapters',
                  checked: false,
                  onTap: () {
                    HapticService.light();
                    _showChaptersSheet(context, chapters, themeColor, notifier);
                  },
                ),
              _Segment(
                icon: Icons.queue_music_rounded,
                label: 'Queue',
                checked: queueChecked,
                onTap: () {
                  HapticService.light();
                  if (widget.embeddedInDesktopShell) {
                    if (hasSidePane) {
                      desktopPane.value =
                          shellPane == DesktopPane.queue ? null : DesktopPane.queue;
                      return;
                    }
                    _showQueueSheet(context);
                    return;
                  }
                  if (hasSidePane) {
                    if (paneOpen && activePane == DesktopPane.queue) {
                      playerSidePaneVisible.value = false;
                    } else {
                      playerPaneTab.value = DesktopPane.queue;
                      playerSidePaneVisible.value = true;
                    }
                    return;
                  }
                  _showQueueSheet(context);
                },
              ),
            ];

            final moreBtn = Semantics(
              label: 'More options',
              button: true,
              child: AuvyBounce(
                onTap: () => showAdaptiveSheet(
                  context: context,
                  backgroundColor: Colors.transparent,
                  isScrollControlled: true,
                  width: 324,
                  atPointer: true,
                  builder: (context) => PlayerMenuSheet(song: song),
                ),
                child: DesktopHover(
                  builder: (context, hovered) => AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: hovered ? 0.32 : 0.22),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.more_vert_rounded, color: Colors.white, size: 22),
                  ),
                ),
              ),
            );

            return Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 42,
                    child: Row(
                      children: [
                        for (var i = 0; i < segments.length; i++) ...[
                          if (i > 0) const SizedBox(width: 4),
                          Expanded(
                            child: segments[i].anchorId == null
                                ? _SegmentButton(
                                    segment: segments[i],
                                    first: i == 0,
                                    last: i == segments.length - 1,
                                    accent: accent,
                                  )
                                : CoachAnchor(
                                    id: segments[i].anchorId!,
                                    child: _SegmentButton(
                                      segment: segments[i],
                                      first: i == 0,
                                      last: i == segments.length - 1,
                                      accent: accent,
                                    ),
                                  ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                isComputer ? Tooltip(message: 'More options', child: moreBtn) : moreBtn,
              ],
            );
          },
        ),
        ),
      );
    });
  }

  /// Chapter list for the playing episode — sponsor rows tinted red; tapping
  /// a chapter seeks to it.
  /// The episode's chapters in Flow's sheet: each its start time in the
  /// accent, then its title; sponsor segments marked. A tap goes there.
  void _showChaptersSheet(BuildContext context, List<PodcastChapter> chapters,
      Color themeColor, PlayerNotifier notifier) {
    final tones = AccentTones.of(themeColor);
    showAdaptiveSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) => FlowSheetScaffold(
        icon: Icons.format_list_numbered_rounded,
        title: 'Chapters',
        subtitle: '${chapters.length} ${chapters.length == 1 ? 'chapter' : 'chapters'}',
        accent: tones.primary,
        body: ClipRRect(
          borderRadius: BorderRadius.circular(20),
          child: Column(
            children: [
              for (var i = 0; i < chapters.length; i++) ...[
                if (i > 0) const SizedBox(height: 2),
                Builder(builder: (_) {
                  final c = chapters[i];
                  return Material(
                    color: tones.surfaceHigh,
                    child: InkWell(
                      onTap: () {
                        HapticService.light();
                        notifier.seek(c.start);
                        Navigator.pop(ctx);
                      },
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 60),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(18, 10, 14, 10),
                          child: Row(
                            children: [
                              SizedBox(
                                width: 64,
                                child: Text(c.start.toMmSs(),
                                    style: TextStyle(
                                        color: c.isAd ? const Color(0xFFF2B8B5) : tones.primary,
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                        fontFeatures: const [FontFeature.tabularFigures()])),
                              ),
                              Expanded(
                                child: Text(c.title,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                        color: c.isAd ? Colors.white.withValues(alpha: 0.6) : Colors.white,
                                        fontSize: 16,
                                        fontWeight: FontWeight.w500)),
                              ),
                              if (c.isAd)
                                Container(
                                  margin: const EdgeInsets.only(left: 8),
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF8C1D18),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: const Text('Sponsor',
                                      style: TextStyle(
                                          color: Color(0xFFF9DEDC),
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600)),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                }),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildArtworkCard(String rawImageUrl, Song song) {
    final themeColor = ref.watch(playerColorProvider);
    final bool showLoading = _isLoadingNewSong;
    // A user-set cover wins here too. The player reads the playing song straight
    // from `playerProvider`, so it never passes through `conformedForDisplay` —
    // without this hook a corrected cover would appear in every list and still be
    // wrong on the one screen the user was looking at when they fixed it.
    final String imageUrl = overriddenArtwork(ref, song);
    // Radio mode: the reactive artwork glow broadcasts in red ("on air"),
    // with a floor so the halo breathes even while intensity data is quiet.
    final bool isRadioGlow =
        song.mediaKind == MediaKind.liveStream;
    final glowMode = ref.watch(artworkGlowModeProvider);
    final isLiked = ref.watch(
        libraryProvider.select((s) => s.isSongLiked(song.id)));
    
    final isComputer = DesktopShell.computer(context);
    return Padding(
      // Asymmetric on phones so the cover sits slightly above centre; on
      // computers the layout already centres the square beside the controls.
      padding: isComputer
          ? EdgeInsets.zero
          : const EdgeInsets.fromLTRB(24, 8, 24, 40),
      child: Center(
        child: AspectRatio(
          aspectRatio: 1,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onDoubleTap: () {
              HapticService.medium();
              ref.read(playerProvider.notifier).toggleLike();
              _triggerHeartBurst();
            },
            child: ValueListenableBuilder<double>(
              valueListenable: audioIntensityProvider,
              child: Hero(
                tag: 'player_artwork_${song.id}',
                child: StreamexTiltCard(
                  borderRadius: BorderRadius.circular(ListeningPolicy.playerArtworkRadius),
                  maxTiltDeg: 4.5,
                  hoverScale: 1.012,
                  restBorderAlpha: 0.08,
                  hoverBorderAlpha: 0.24,
                  showRestShadow: false,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(ListeningPolicy.playerArtworkRadius),
                  child: LayoutBuilder(builder: (context, box) {
                  _artSide = box.maxWidth;
                  // A new song: the cover is back in the middle (after a swipe it
                  // was left on the neighbour that is now this song).
                  if (_swipeSongId != song.id) {
                    _swipeSongId = song.id;
                    if (!_swiping && _swipe.value != 0) {
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted && !_swiping) _swipe.value = 0;
                      });
                    }
                  }
                  final notifier = ref.read(playerProvider.notifier);
                  final prev = _swiping ? _swipePrev : notifier.peekPreviousSong;
                  final next = _swiping ? _swipeNext : notifier.peekNextSong;
                  Widget neighbour(Song s) => AuvyImage(
                      path: overriddenArtwork(ref, s),
                      decodeWidth: 720,
                      borderRadius: 0,
                      fit: BoxFit.cover);
                  return AnimatedBuilder(
                    animation: _swipe,
                    builder: (context, current) {
                      final x = _swipe.value;
                      // The same three slots at rest and mid-swipe, so the cover
                      // keeps its place in the tree (and its decoded image).
                      return Stack(
                        fit: StackFit.expand,
                        children: [
                          prev != null && x > 0
                              ? Transform.translate(offset: Offset(x - _artSide, 0), child: neighbour(prev))
                              : const SizedBox.shrink(),
                          next != null && x < 0
                              ? Transform.translate(offset: Offset(x + _artSide, 0), child: neighbour(next))
                              : const SizedBox.shrink(),
                          Transform.translate(offset: Offset(x, 0), child: current),
                        ],
                      );
                    },
                    // Filtered only while loading: a ColorFiltered, even a no-op
                    // one, renders the cover offscreen on every frame.
                    child: _DarkenWhile(
                    darken: showLoading,
                    child: AuvyImage(
                      // Keyed on the URL, so a new track builds a fresh image element and the previous
                      // cover can't bleed onto the next track.
                      key: ValueKey(imageUrl),
                      path: imageUrl,
                      // An explicit decode width: with no width/height (an AspectRatio sizes this),
                      // the full source image would be decoded and cached per track (a 1200 px cover is
                      // about 5.8 MB of pixels). ≥ 600 also opts this cover into the sharp CDN variant
                      // (see AuvyImage). Done here rather than with a LayoutBuilder inside AuvyImage (see
                      // the note there).
                      decodeWidth: 720,
                      borderRadius: 0,
                      fit: BoxFit.cover,
                    ),
                  ),
                  );
                  }),
                ),
                ),
              ),
              builder: (context, intensity, cachedArtwork) {
                return Stack(
                  alignment: Alignment.center,
                  children: [
                    Positioned.fill(
                      // Not an AnimatedContainer: the level changes every 50 ms,
                      // so a tween longer than that restarts before it ends and
                      // never stops, drawing at the display rate (120 a second)
                      // with a large blur in every frame. AudioLevelMeter already
                      // smooths the level, so this draws once per reading.
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(ListeningPolicy.playerArtworkRadius),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.6),
                              blurRadius: 35, 
                              spreadRadius: 5, 
                              offset: const Offset(0, 15), 
                            ),
                            if (glowMode != 'off')
                              BoxShadow(
                                color: isRadioGlow
                                    ? Colors.redAccent.withValues(
                                        alpha: (0.22 + intensity * 0.5).clamp(0.0, 0.7))
                                    : (glowMode == 'subtle' ||
                                            (Platform.isMacOS &&
                                                glowMode == 'reactive'))
                                        ? themeColor.withValues(alpha: 0.22)
                                        : glowMode == 'vibrant'
                                            ? themeColor.withValues(
                                                alpha: (0.35 + intensity * 0.45).clamp(0.0, 0.85))
                                            : intensity > 0.01
                                                ? themeColor.withValues(
                                                    alpha: (intensity * 0.6).clamp(0.0, 1.0))
                                                : Colors.transparent,
                                blurRadius: glowMode == 'subtle'
                                    ? 28.0
                                    : glowMode == 'vibrant'
                                        ? 45.0 + (intensity * 45)
                                        : 40.0 + (intensity * 40),
                                spreadRadius: glowMode == 'subtle'
                                    ? 6.0
                                    : glowMode == 'vibrant'
                                        ? 14.0 + (intensity * 25)
                                        : 10.0 + (intensity * 25),
                                offset: Offset.zero,
                              ),
                          ],
                        ),
                        child: cachedArtwork, 
                      ),
                    ),
                    
                    if (showLoading)
                      IgnorePointer(
                        child: Center(
                          child: SizedBox(
                            width: 80,
                            height: 80,
                            child: CircularProgressIndicator(
                              strokeWidth: 4,
                              valueColor: AlwaysStoppedAnimation<Color>(themeColor),
                            ),
                          ),
                        ),
                      ),

                    if (_showHeartBurst)
                      IgnorePointer(
                        child: AnimatedBuilder(
                          animation: _heartBurstController,
                          builder: (context, _) {
                            return Opacity(
                              opacity: _heartOpacityAnimation.value,
                              child: Transform.scale(
                                scale: _heartScaleAnimation.value,
                                child: Container(
                                  padding: const EdgeInsets.all(18),
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: Colors.black.withValues(alpha: 0.50),
                                    boxShadow: [
                                      BoxShadow(
                                        color: (isLiked ? themeColor : Colors.white)
                                            .withValues(alpha: 0.5),
                                        blurRadius: 32,
                                        spreadRadius: 10,
                                      ),
                                    ],
                                  ),
                                  child: Icon(
                                    isLiked
                                        ? Icons.favorite_rounded
                                        : Icons.favorite_border_rounded,
                                    color: isLiked
                                        ? (themeColor.computeLuminance() < 0.2
                                            ? Colors.pinkAccent
                                            : themeColor)
                                        : Colors.white,
                                    size: 72,
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                  ],
                );
              }
            ),
          ),
        ),
      ),
    );
  }
  
  /// How far the lyrics / schedule card sits above where the slot would centre it.
  /// Applied as a paint-time translation of the lyrics face only: the card and cover
  /// share one Expanded, so layout changes would move both or resize the card. A
  /// translation moves the card without resizing it and costs no relayout.
  static const double _kCardLift = 22.0;

  Widget _lyricsFace(AsyncValue<LyricsData?> lyricsAsync, PlayerNotifier notifier) {
    final song = ref.watch(playerProvider.select((s) => s.currentSong));
    if (song != null && song.mediaKind == MediaKind.liveStream) {
      final themeColor = ref.watch(playerColorProvider);
      return Transform.translate(
        offset: const Offset(0, -_kCardLift),
        child: _RadioScheduleCard(song: song, themeColor: themeColor),
      );
    }

    // Wrapped OUTSIDE the ValueListenableBuilder so the transform is built once
    // rather than rebuilt twice a second with the position.
    return Transform.translate(
      offset: const Offset(0, -_kCardLift),
      child: ValueListenableBuilder<Duration>(
        valueListenable: currentPositionProvider,
        builder: (context, currentPos, _) =>
            _buildLyricsCard(lyricsAsync, currentPos, notifier),
      ),
    );
  }

  Widget _buildLyricsCard(AsyncValue<LyricsData?> lyricsAsync, Duration pos, PlayerNotifier n) {
    final song = ref.watch(playerProvider.select((s) => s.currentSong));
    if (song == null) return const SizedBox.shrink();

    return Padding(
      // Wider and taller margins than the cover's, since lyrics read better with more
      // room (about one more line and fewer wraps). The radio schedule card uses the
      // same numbers. Moving the lyrics up is done by [_kCardLift], not these margins
      // (shifting margins would change their height).
      //
      // No card: the lyrics sit on the player's backdrop, as the computer's
      // now-playing view shows them, with their tools in the row above. The
      // backdrop's scrim is the same on both, and the list fades at its edges.
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      child: lyricsAsync.when(
          data: (l) {
            // Nothing found, or metadata without synced lines: offer a fresh
            // search. A confirmed instrumental says so, with no button.
            if (l == null || (!l.instrumental && l.lines.isEmpty)) {
              return NoLyricsView(song: song, fetchFailed: true);
            }
            if (l.instrumental) return NoLyricsView(song: song, fetchFailed: false);
            // Podcast transcripts replace the translation selector with a sync nudge:
            // dynamically inserted ads shift the audio relative to the feed transcript, and
            // only the listener can hear by how much.
            final bool isPodcastTranscript = song.mediaKind == MediaKind.podcast;
            return Column(
              children: [
                // Music gets the sync control too, because a song's LRC can be timed to a
                // different release of the recording. The offset is stored per track id and
                // restored on the next play (see loadLyricOffsetForSong). The stepper sits at the
                // end of the language row rather than in its own row; a podcast has no language
                // row, so it keeps the full bar with coarser ±5 s/±30 s steps.
                isPodcastTranscript
                    ? const _LyricSyncBar(transcript: true)
                    : const LyricsTranslationSelector(
                        trailing: _LyricSyncBar(compact: true),
                      ), //  Selector widget added
                Expanded(
                  child: LyricsViewer(
                    lyrics: l,
                    currentPosition: pos,
                    onLineTapped: (t) => n.playFrom(t)
                  ),
                ),
              ],
            );
          },
          loading: () => Center(
            child: CircularProgressIndicator(color: Colors.white.withValues(alpha: 0.7))
          ),
          error: (_, _) => NoLyricsView(song: song, fetchFailed: true),
        ),
    );
  }

}

class _RadioScheduleCard extends ConsumerStatefulWidget {
  final Song song;
  final Color themeColor;

  const _RadioScheduleCard({
    required this.song,
    required this.themeColor,
  });

  @override
  ConsumerState<_RadioScheduleCard> createState() => _RadioScheduleCardState();
}

class _RadioScheduleCardState extends ConsumerState<_RadioScheduleCard> {
  Timer? _tickerTimer;
  bool _isRefreshing = false;

  @override
  void initState() {
    super.initState();
    // Read live stream metadata from cache or lightweight check (never touches playing socket)
    _fetchMetadata(force: false);
    RadioScheduleService.liveIcyUpdateNotifier.addListener(_onLiveIcyUpdate);
    // 30-second smooth ticker to advance elapsed/remaining countdowns in real-time
    _tickerTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  void _onLiveIcyUpdate() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(covariant _RadioScheduleCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.song.id != widget.song.id) {
      _fetchMetadata(force: false);
    }
  }

  @override
  void dispose() {
    RadioScheduleService.liveIcyUpdateNotifier.removeListener(_onLiveIcyUpdate);
    _tickerTimer?.cancel();
    super.dispose();
  }

  Future<void> _fetchMetadata({bool force = false}) async {
    RadioScheduleService.refreshLiveMetadata(
      widget.song,
      () {
        if (mounted) setState(() {});
      },
      force: force,
      isCurrentlyPlaying: true,
    );
  }

  Future<void> _handleManualRefresh() async {
    if (_isRefreshing) return;
    HapticService.selection();
    setState(() => _isRefreshing = true);
    await RadioScheduleService.refreshLiveMetadata(
      widget.song,
      () {
        if (mounted) setState(() {});
      },
      force: true,
      isCurrentlyPlaying: true,
    );
    if (mounted) {
      setState(() => _isRefreshing = false);
    }
  }

  void _openStreamInspector(RadioProgram liveProgram) {
    HapticService.selection();
    _showRadioTechnicalSheet(context, widget.song, liveProgram, widget.themeColor);
  }

  @override
  Widget build(BuildContext context) {
    final schedule = RadioScheduleService.getScheduleForStation(widget.song);
    final liveProgram =
        schedule.firstWhere((p) => p.isLiveNow, orElse: () => schedule.first);
    final upcoming = schedule.where((p) => p != liveProgram).toList();
    final themeColor = widget.themeColor;

    return Container(
      // Same numbers as the lyrics, and lifted by the same constant — see the
      // notes there. Two views of one slot that must not disagree: like the
      // lyrics, the schedule sits on the player's backdrop without a card.
      margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Header with live station indicator, inspector and refresh
            Container(
              padding: const EdgeInsets.fromLTRB(16, 12, 12, 10),
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(
                    color: Colors.white.withValues(alpha: 0.08),
                    width: 1,
                  ),
                ),
              ),
              child: Row(
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: Colors.redAccent,
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: Colors.redAccent.withValues(alpha: 0.8),
                          blurRadius: 6,
                          spreadRadius: 1,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    // "On air" rather than "broadcast schedule" when there's no official schedule:
                    // non-official stations get a single live entry from the station record and ICY
                    // metadata (see RadioScheduleService).
                    liveProgram.isOfficialSchedule
                        ? 'Broadcast schedule'
                        : 'On air',
                    style: AuvyTokens.sectionLabel.copyWith(color: AuvyTokens.textSecondary),
                  ),
                  if (liveProgram.isOfficialSchedule) ...[
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: themeColor.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(5),
                        border: Border.all(
                          color: themeColor.withValues(alpha: 0.45),
                          width: 0.8,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.verified_rounded, size: 10, color: themeColor),
                          const SizedBox(width: 4),
                          Text(
                            'Official',
                            style: AuvyTokens.caption.copyWith(color: themeColor),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const Spacer(),
                  // Technical inspector button
                  GestureDetector(
                    onTap: () => _openStreamInspector(liveProgram),
                    behavior: HitTestBehavior.opaque,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      margin: const EdgeInsets.only(right: 6),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(7),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.12),
                          width: 0.8,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.tune_rounded, size: 12, color: themeColor),
                          const SizedBox(width: 4),
                          Text(
                            'INFO',
                            style: TextStyle(
                              color: themeColor,
                              fontSize: AuvyTokens.fontXxs,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  // Force refresh button
                  Semantics(
                    label: 'Refresh lyrics',
                    button: true,
                    child: GestureDetector(
                      onTap: _handleManualRefresh,
                      behavior: HitTestBehavior.opaque,
                      child: Container(
                        padding: const EdgeInsets.all(4),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(7),
                        ),
                        child: _isRefreshing
                            ? SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 1.8,
                                  color: themeColor,
                                ),
                              )
                            : Icon(
                                Icons.refresh_rounded,
                                size: 15,
                                color: Colors.white.withValues(alpha: 0.75),
                              ),
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // Content: Live on-air card & upcoming guide
            Expanded(
              child: ListView(
                physics: const BouncingScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                children: [
                  // Live Now Banner Card
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: AuvyTokens.card(),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 7, vertical: 2.5),
                              decoration: BoxDecoration(
                                color: Colors.redAccent.withValues(alpha: 0.85),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                'On air now',
                                style: AuvyTokens.caption.copyWith(color: AuvyTokens.textPrimary),
                              ),
                            ),
                            if (liveProgram.streamBitrate != null) ...[
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(5),
                                ),
                                child: Text(
                                  liveProgram.streamBitrate!,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: AuvyTokens.fontXxs,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                            const Spacer(),
                            Icon(Icons.access_time_rounded,
                                size: 13,
                                color: Colors.white.withValues(alpha: 0.6)),
                            const SizedBox(width: 4),
                            Text(
                              liveProgram.timeRange,
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.85),
                                fontSize: AuvyTokens.fontXs,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                        if (liveProgram.liveStreamTitle != null &&
                            liveProgram.liveStreamTitle!.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 6),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.35),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: themeColor.withValues(alpha: 0.35),
                                width: 0.8,
                              ),
                            ),
                            child: Row(
                              children: [
                                Icon(Icons.graphic_eq_rounded,
                                    size: 13, color: themeColor),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    'PLAYING: ${liveProgram.liveStreamTitle!}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: Colors.white.withValues(alpha: 0.95),
                                      fontSize: AuvyTokens.fontXs,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        const SizedBox(height: 8),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (liveProgram.imageUrl != null &&
                                liveProgram.imageUrl!.isNotEmpty) ...[
                              ClipRRect(
                                borderRadius: BorderRadius.circular(8),
                                child: Image.network(
                                  liveProgram.imageUrl!,
                                  width: 48,
                                  height: 48,
                                  fit: BoxFit.cover,
                                  errorBuilder: (ctx, err, stack) =>
                                      const SizedBox.shrink(),
                                ),
                              ),
                              const SizedBox(width: 10),
                            ],
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    liveProgram.title,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: AuvyTokens.fontLg,
                                      fontWeight: FontWeight.w600,
                                      letterSpacing: -0.2,
                                    ),
                                  ),
                                  if (liveProgram.host.isNotEmpty) ...[
                                    const SizedBox(height: 4),
                                    Text(
                                      'Hosted by ${liveProgram.host}',
                                      style: TextStyle(
                                        color: themeColor.withValues(alpha: 0.95),
                                        fontSize: AuvyTokens.fontXs,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          liveProgram.description,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.7),
                            fontSize: AuvyTokens.fontXs,
                            height: 1.35,
                          ),
                        ),
                        const SizedBox(height: 10),
                        // Live progress indicator
                        ClipRRect(
                          borderRadius: BorderRadius.circular(3),
                          child: LinearProgressIndicator(
                            value: liveProgram.progress.clamp(0.0, 1.0),
                            backgroundColor:
                                Colors.white.withValues(alpha: 0.12),
                            valueColor:
                                AlwaysStoppedAnimation<Color>(themeColor),
                            minHeight: 4,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            Text(
                              '${liveProgram.elapsedMinutes}m elapsed',
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.6),
                                fontSize: AuvyTokens.fontXxs,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            const Spacer(),
                            Text(
                              '${liveProgram.remainingMinutes}m remaining',
                              style: TextStyle(
                                color: themeColor,
                                fontSize: AuvyTokens.fontXxs,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  // Upcoming header
                  Row(
                    children: [
                      Icon(Icons.schedule_rounded,
                          size: 14, color: Colors.white.withValues(alpha: 0.55)),
                      const SizedBox(width: 6),
                      const Text(
                        'Upcoming broadcasts',
                        style: AuvyTokens.sectionLabel,
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  // Upcoming items
                  ...upcoming.map((prog) {
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 13, vertical: 10),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.04),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.06),
                            width: 0.8,
                          ),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 6, vertical: 3),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withValues(alpha: 0.07),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    prog.timeRange,
                                    style: TextStyle(
                                      color: Colors.white.withValues(alpha: 0.8),
                                      fontSize: AuvyTokens.fontXxs,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  '${prog.durationMinutes} min',
                                  style: TextStyle(
                                    color: Colors.white.withValues(alpha: 0.6),
                                    fontSize: AuvyTokens.fontXxs,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ],
                            ),
                            if (prog.imageUrl != null &&
                                prog.imageUrl!.isNotEmpty) ...[
                              const SizedBox(width: 8),
                              ClipRRect(
                                borderRadius: BorderRadius.circular(6),
                                child: Image.network(
                                  prog.imageUrl!,
                                  width: 36,
                                  height: 36,
                                  fit: BoxFit.cover,
                                  errorBuilder: (ctx, err, stack) =>
                                      const SizedBox.shrink(),
                                ),
                              ),
                            ],
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    prog.title,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: AuvyTokens.fontSm,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  if (prog.host.isNotEmpty) ...[
                                    const SizedBox(height: 2),
                                    Text(
                                      prog.host,
                                      style: TextStyle(
                                        color: Colors.white.withValues(alpha: 0.5),
                                        fontSize: AuvyTokens.fontXs,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ],
                                  const SizedBox(height: 4),
                                  Text(
                                    prog.description,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: Colors.white.withValues(alpha: 0.6),
                                      fontSize: AuvyTokens.fontXxs,
                                      height: 1.3,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  }),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

void _showRadioTechnicalSheet(
  BuildContext context,
  Song song,
  RadioProgram liveProgram,
  Color themeColor,
) {
  showAdaptiveSheet(
    context: context,
    useRootNavigator: true,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (ctx) {
      final popup = DesktopPopupScope.of(ctx);
      return Container(
        padding: EdgeInsets.fromLTRB(20, popup ? 18 : 12, 20, popup ? 20 : 28),
        decoration: BoxDecoration(
          color: const Color(0xFF141416),
          borderRadius: popup ? null : const BorderRadius.vertical(top: Radius.circular(24)),
          border: popup
              ? null
              : Border.all(
                  color: Colors.white.withValues(alpha: 0.1),
                  width: 1,
                ),
          boxShadow: popup
              ? null
              : [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.7),
                    blurRadius: 32,
                    offset: const Offset(0, -8),
                  ),
                ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!popup) ...[
              Center(
                child: Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.25),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
            ],
            Row(
              children: [
                Icon(Icons.cell_tower_rounded, color: themeColor, size: 22),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    'Broadcast Stream Details',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: AuvyTokens.fontLg,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (popup)
                  IconButton(
                    tooltip: 'Close',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.close_rounded,
                        color: Colors.white60, size: 20),
                    onPressed: () => Navigator.of(ctx).pop(),
                  ),
              ],
            ),
            const SizedBox(height: 16),

            // Station info card
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.05),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    song.title,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: AuvyTokens.fontMd,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    song.artist,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.6),
                      fontSize: AuvyTokens.fontXs,
                    ),
                  ),
                  if (liveProgram.liveStreamTitle != null &&
                      liveProgram.liveStreamTitle!.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: themeColor.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        'Live ICY: ${liveProgram.liveStreamTitle!}',
                        style: TextStyle(
                          color: themeColor,
                          fontSize: AuvyTokens.fontXs,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 14),

            // Stream stats
            Row(
              children: [
                Expanded(
                  child: _StreamStatChip(
                    label: 'Bitrate',
                    value: liveProgram.streamBitrate ?? '128 kbps',
                    icon: Icons.speed_rounded,
                    accent: themeColor,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _StreamStatChip(
                    label: 'Format',
                    value: 'MP3 / AAC Stream',
                    icon: Icons.audio_file_rounded,
                    accent: themeColor,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),

            // Stream URL with Copy Link
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.white.withValues(alpha: 0.07)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      song.id,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.7),
                        fontSize: AuvyTokens.fontXs,
                        fontFamily: 'monospace',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  GestureDetector(
                    onTap: () {
                      HapticService.selection();
                      Clipboard.setData(ClipboardData(text: song.id));
                      AnimatedToast.message('Stream URL copied to clipboard');
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: themeColor.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: themeColor.withValues(alpha: 0.4),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.copy_rounded, size: 12, color: themeColor),
                          const SizedBox(width: 4),
                          Text(
                            'Copy',
                            style: TextStyle(
                              color: themeColor,
                              fontSize: AuvyTokens.fontXs,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    },
  );
}

class _StreamStatChip extends StatelessWidget {
  final String label;
  final String value;
  final IconData icon;
  final Color accent;

  const _StreamStatChip({
    required this.label,
    required this.value,
    required this.icon,
    required this.accent,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 16, color: accent),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: AuvyTokens.caption,
              ),
              const SizedBox(height: 1),
              Text(
                value,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: AuvyTokens.fontXs,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _FeedbackIcon extends StatelessWidget { final IconData icon; final String text; const _FeedbackIcon({required this.icon, required this.text}); @override Widget build(BuildContext context) { return Container(padding: const EdgeInsets.all(8), decoration: BoxDecoration(color: Colors.black.withOpacity(0.6), borderRadius: BorderRadius.circular(50)), child: Column(mainAxisSize: MainAxisSize.min, children: [Icon(icon, color: Colors.white, size: 24), Text(text, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: AuvyTokens.fontXxs))])); } }
/// The player-page title, sliding sideways when it's too long to fit.
///
///   * **Paint, don't lay out.** The text is measured once per build with a
///     TextPainter and slid with a `Transform.translate` inside a RepaintBoundary,
///     so sliding is a paint-time offset with no layout. (Driving it with a
///     ScrollController dirtied layout every frame.)
///   * **Stop when the music stops.** Only animates while playing and when the
///     title actually overflows, so a paused player renders nothing.
///   * **Rest at the ends.** Slides at reading speed and rests 2.5 s at each
///     end, stepping on a timer (see [_MarqueeTextState]).
/// Flow's lyrics page: the cover blurred behind everything, the song as a pill
/// at the top, the lyrics in the middle, and back, play/pause and the menu at
/// the bottom. The lyrics body and its tools (translation, sync) are the
/// artwork face's.
class FlowLyricsPage extends ConsumerStatefulWidget {
  const FlowLyricsPage({super.key, this.embeddedInDesktopShell = false});

  /// True when hosted inside MainLayout's desktop center stage (replacing
  /// PlayerPage while keeping the sidebar, side pane, and bottom mini-player).
  final bool embeddedInDesktopShell;

  @override
  ConsumerState<FlowLyricsPage> createState() => _FlowLyricsPageState();
}

class _FlowLyricsPageState extends ConsumerState<FlowLyricsPage> {
  /// The sync row at the bottom ("Adjust sync" in the menu).
  bool _showSync = false;
  bool _autoPopping = false;
  double? _lyricsSeekDrag;
  Timer? _lyricsSeekClearTimer;
  String? _lyricsSeekSongId;

  /// Pinged to start choosing lines to share ("Share lyrics" in the menu).
  final ValueNotifier<int> _share = ValueNotifier(0);

  @override
  void initState() {
    super.initState();
    FlowLyricsPrefs.load();
  }

  @override
  void dispose() {
    _lyricsSeekClearTimer?.cancel();
    _share.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final song = ref.watch(playerProvider.select((s) => s.currentSong));
    if (song != null && _lyricsSeekSongId != song.id) {
      _lyricsSeekSongId = song.id;
      if (_lyricsSeekDrag != null) {
        _lyricsSeekClearTimer?.cancel();
        _lyricsSeekDrag = null;
      }
    }
    if (song == null) {
      if (!_autoPopping) {
        _autoPopping = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          if (widget.embeddedInDesktopShell) {
            closeDesktopPlayerAndLyrics();
            return;
          }
          if (Navigator.of(context).canPop()) {
            Navigator.of(context).pop();
          }
        });
      }
      return const ColoredBox(color: Colors.black);
    }
    final lyricsAsync = ref.watch(lyricsProvider);
    final notifier = ref.read(playerProvider.notifier);
    final tones = AccentTones.of(ref.watch(playerColorProvider));
    final transcript = song.mediaKind == MediaKind.podcast;
    final isComputer = DesktopShell.computer(context);

    if (isComputer) {
      return _buildDesktopLyricsStudio(
        context,
        song: song,
        lyricsAsync: lyricsAsync,
        notifier: notifier,
        tones: tones,
        transcript: transcript,
      );
    }

    return Scaffold(
      backgroundColor: tones.page,
      resizeToAvoidBottomInset: false,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // Flow's backgrounds: the song's colour darkened (solid), or its cover
          // blurred far enough to read as colour.
          ValueListenableBuilder<String>(
            valueListenable: FlowLyricsPrefs.background,
            builder: (context, bg, _) => bg != 'cover'
                ? ColoredBox(color: tones.page)
                : Stack(fit: StackFit.expand, children: [
                    _BakedBlur(
                      key: ValueKey(song.image),
                      path: song.image,
                      sigma: 40,
                      zoom: 1.4,
                      decodeWidth: 240,
                    ),
                    const ColoredBox(color: Color(0x9E000000)),
                  ]),
          ),
          SafeArea(
            // A computer: the lyrics in a readable centred column inside the
            // available center pane (not sized from the whole window when
            // embedded alongside the sidebar and queue pane).
            minimum: EdgeInsets.symmetric(
                horizontal: DesktopShell.computer(context)
                    ? ((MediaQuery.sizeOf(context).width - 760) / 2).clamp(0.0, double.infinity)
                    : 0),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 8, 24, 4),
                  child: _LyricsTrackPill(song: song, accent: tones.primary),
                ),
                Expanded(
                  child: lyricsAsync.when(
                    data: (l) {
                      if (l == null || (!l.instrumental && l.lines.isEmpty)) {
                        return NoLyricsView(song: song, fetchFailed: true);
                      }
                      if (l.instrumental) return NoLyricsView(song: song, fetchFailed: false);
                      return ValueListenableBuilder<Duration>(
                        valueListenable: currentPositionProvider,
                        builder: (context, pos, _) => LyricsViewer(
                          syncMode: _showSync,
                          lyrics: l,
                          currentPosition: pos,
                          onLineTapped: (t) => notifier.playFrom(t),
                          flowStyle: true,
                          accent: tones.primary,
                          shareRequest: _share,
                          // A solid background: the edges fade into its colour.
                          edgeColor: FlowLyricsPrefs.background.value == 'cover'
                              ? null
                              : tones.page,
                        ),
                      );
                    },
                    loading: () => Center(
                      child: CircularProgressIndicator(color: tones.primary),
                    ),
                    error: (_, _) => NoLyricsView(song: song, fetchFailed: true),
                  ),
                ),
                // A transcript says it may be wrong; the sync row, when open,
                // says it itself.
                if (transcript &&
                    !_showSync &&
                    (lyricsAsync.asData?.value?.lines.isNotEmpty ?? false))
                  Padding(
                    padding: const EdgeInsets.fromLTRB(28, 0, 28, 4),
                    child: _TranscriptNote(
                      hint: 'Tap here to line it up.',
                      onTap: () => setState(() => _showSync = true),
                    ),
                  ),
                // Flow's sync row, opened from the menu.
                AnimatedSize(
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  child: _showSync
                      ? Padding(
                          padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(transcript
                                      ? 'Tap the line being said to sync it, or nudge'
                                      : 'Tap the line being sung to sync it, or nudge',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(color: Colors.white.withValues(alpha: 0.7), fontSize: 12)),
                              const SizedBox(height: 6),
                              Row(
                            children: [
                              Expanded(
                                child: transcript
                                    ? const _LyricSyncBar(transcript: true)
                                    : const _LyricSyncBar(),
                              ),
                              IconButton(
                                tooltip: 'Hide',
                                icon: const Icon(Icons.close_rounded, color: Colors.white70),
                                onPressed: () => setState(() => _showSync = false),
                              ),
                            ],
                          ),
                            ],
                          ),
                        )
                      : const SizedBox(width: double.infinity),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                  child: Row(
                    children: [
                      _roundButton(
                        icon: Icons.arrow_back_rounded,
                        label: 'Close lyrics',
                        color: Colors.white.withValues(alpha: 0.16),
                        iconColor: Colors.white,
                        onTap: () => widget.embeddedInDesktopShell
                            ? closeDesktopOverlay()
                            : Navigator.of(context).pop(),
                      ),
                      const Spacer(),
                      Consumer(builder: (context, ref, _) {
                        final playing = ref.watch(playerProvider.select((p) => p.isPlaying));
                        return Semantics(
                          label: playing ? 'Pause' : 'Play',
                          button: true,
                          child: AuvyBounce(
                            onTap: () {
                              HapticService.selection();
                              if (ref.read(listenTogetherProvider.notifier).scheduleToggle()) return;
                              notifier.togglePlay();
                            },
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 260),
                              curve: Curves.easeOutBack,
                              width: 64,
                              height: 64,
                              decoration: BoxDecoration(
                                color: tones.primary,
                                borderRadius: BorderRadius.circular(playing ? 18 : 32),
                              ),
                              child: Icon(
                                playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                                color: tones.onPrimary,
                                size: 30,
                              ),
                            ),
                          ),
                        );
                      }),
                      const Spacer(),
                      _roundButton(
                        icon: Icons.more_vert_rounded,
                        label: 'Lyrics options',
                        color: tones.secondaryContainer,
                        iconColor: tones.onSecondaryContainer,
                        onTap: () => _showActions(context, lyricsAsync.valueOrNull),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Bespoke desktop-native split-stage Lyrics Studio: continuous ambient
  /// artwork glow edge-to-edge, left Now Playing rail (artwork, title/artist,
  /// seekbar, transport, inline volume & options), right spacious synced
  /// lyrics stage with zero desktop scrollbar.
  Widget _buildDesktopLyricsStudio(
    BuildContext context, {
    required Song song,
    required AsyncValue<LyricsData?> lyricsAsync,
    required PlayerNotifier notifier,
    required AccentTones tones,
    required bool transcript,
  }) {
    final accent = tones.primary;
    final duration = ref.watch(playerProvider.select((p) => p.duration));
    final isLiveRadio = song.mediaKind == MediaKind.liveStream;
    final noScrollbars =
        ScrollConfiguration.of(context).copyWith(scrollbars: false);

    Widget buildLyricsBody(String bg) {
      return lyricsAsync.when(
        data: (l) {
          if (l == null || (!l.instrumental && l.lines.isEmpty)) {
            return NoLyricsView(song: song, fetchFailed: true);
          }
          if (l.instrumental) {
            return NoLyricsView(song: song, fetchFailed: false);
          }
          return ValueListenableBuilder<Duration>(
            valueListenable: currentPositionProvider,
            builder: (context, pos, _) => LyricsViewer(
              syncMode: _showSync,
              lyrics: l,
              currentPosition: pos,
              onLineTapped: (t) => notifier.playFrom(t),
              flowStyle: true,
              accent: accent,
              shareRequest: _share,
              edgeColor: null,
            ),
          );
        },
        loading: () => Center(
          child: CircularProgressIndicator(color: accent),
        ),
        error: (_, _) => NoLyricsView(song: song, fetchFailed: true),
      );
    }

    Widget buildSyncArea() {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (transcript &&
              !_showSync &&
              (lyricsAsync.asData?.value?.lines.isNotEmpty ?? false))
            Padding(
              padding: const EdgeInsets.fromLTRB(32, 0, 32, 8),
              child: _TranscriptNote(
                hint: 'Tap here to line it up.',
                onTap: () => setState(() => _showSync = true),
              ),
            ),
          AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            child: _showSync
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(32, 4, 32, 16),
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(16, 10, 10, 10),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.34),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.08),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            transcript
                                ? 'Click the line being said to sync it, or nudge'
                                : 'Click the line being sung to sync it, or nudge',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.72),
                              fontSize: 12,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              Expanded(
                                child: transcript
                                    ? const _LyricSyncBar(transcript: true)
                                    : const _LyricSyncBar(),
                              ),
                              IconButton(
                                tooltip: 'Hide',
                                icon: const Icon(Icons.close_rounded,
                                    color: Colors.white70, size: 19),
                                onPressed: () =>
                                    setState(() => _showSync = false),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  )
                : const SizedBox(width: double.infinity),
          ),
        ],
      );
    }

    Widget buildLeftTrackRail(double railWidth) {
      final artSize = (railWidth - 48).clamp(185.0, 276.0);
      return Container(
        width: railWidth,
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.24),
          border: Border(
            right: BorderSide(
              color: Colors.white.withValues(alpha: 0.08),
              width: 1,
            ),
          ),
        ),
        child: Column(
          children: [
            // Top bar inside left rail: Back, LYRICS label, Options
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 8),
              child: Row(
                children: [
                  _DesktopTopAction(
                    icon: Icons.arrow_back_rounded,
                    iconSize: 20,
                    tooltip: 'Back (Esc)',
                    onTap: () => widget.embeddedInDesktopShell
                        ? closeDesktopOverlay()
                        : Navigator.of(context).pop(),
                  ),
                  Expanded(
                    child: Text(
                      transcript ? 'TRANSCRIPT' : 'LYRICS',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Color(0xCCFFFFFF),
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.5,
                      ),
                    ),
                  ),
                  _DesktopTopAction(
                    icon: Icons.more_horiz_rounded,
                    iconSize: 20,
                    tooltip: 'Lyrics options',
                    onTap: () =>
                        _showActions(context, lyricsAsync.valueOrNull),
                  ),
                ],
              ),
            ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, railBox) => SingleChildScrollView(
                  physics: const ClampingScrollPhysics(),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: railBox.maxHeight),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          // Artwork, with the controls directly beneath it; the
                          // pair sits centred in the rail as one group.
                          Padding(
                            padding: const EdgeInsets.only(bottom: 22),
                            child: ValueListenableBuilder<double>(
                              valueListenable:
                                  ListeningPolicy.artworkRoundnessNotifier,
                              builder: (context, _, _) {
                                final coverPath = overriddenArtwork(ref, song);
                                final r = ListeningPolicy.playerArtworkRadius
                                    .clamp(0.0, artSize / 2);
                                return Container(
                                  width: artSize,
                                  height: artSize,
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(r),
                                    boxShadow: [
                                      BoxShadow(
                                        color:
                                            Colors.black.withValues(alpha: 0.44),
                                        blurRadius: 32,
                                        offset: const Offset(0, 14),
                                      ),
                                    ],
                                  ),
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(r),
                                    child: AuvyImage(
                                      path: coverPath,
                                      width: artSize,
                                      height: artSize,
                                      borderRadius: r,
                                      fit: BoxFit.cover,
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                          Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              // Title + clickable artist + Like
                              Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _PlayerHoverLink(
                                  enabled: true,
                                  onTap: () {
                                    HapticService.light();
                                    PlayerLinks.openTitle(context, ref, song);
                                  },
                                  builder: (hovered) => MarqueeText(
                                    text: song.title,
                                    style: AuvyTokens.playerTitle.copyWith(
                                      fontSize: 20,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: -0.3,
                                      decoration: hovered
                                          ? TextDecoration.underline
                                          : null,
                                      decorationColor: Colors.white70,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 3),
                                _PlayerHoverLink(
                                  enabled: true,
                                  onTap: () {
                                    final refs = song.artists
                                        .where((a) => a.name.trim().isNotEmpty)
                                        .toList();
                                    final artistId =
                                        refs.isNotEmpty ? refs.first.id : '';
                                    PlayerLinks.openArtist(
                                        context, ref, song.artist, artistId);
                                  },
                                  builder: (hovered) => Text(
                                    song.artist,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: Colors.white.withValues(
                                          alpha: hovered ? 0.94 : 0.72),
                                      fontSize: 14,
                                      fontWeight: FontWeight.w400,
                                      decoration: hovered
                                          ? TextDecoration.underline
                                          : null,
                                      decorationColor: Colors.white60,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Consumer(builder: (context, ref, _) {
                            final isLiked = ref.watch(libraryProvider.select(
                                (s) => s.isSongLiked(song.id)));
                            return Tooltip(
                              message: isLiked ? 'Remove like' : 'Like',
                              child: AuvyBounce(
                                onTap: () {
                                  HapticService.light();
                                  ref.read(playerProvider.notifier).toggleLike();
                                },
                                child: DesktopHover(
                                  builder: (context, hovered) =>
                                      AnimatedContainer(
                                    duration:
                                        const Duration(milliseconds: 160),
                                    width: 36,
                                    height: 36,
                                    decoration: BoxDecoration(
                                      color: Colors.white.withValues(
                                          alpha: hovered ? 0.14 : 0.06),
                                      shape: BoxShape.circle,
                                    ),
                                    child: Icon(
                                      isLiked
                                          ? Icons.favorite_rounded
                                          : Icons.favorite_border_rounded,
                                      color: isLiked
                                          ? accent
                                          : Colors.white
                                              .withValues(alpha: 0.80),
                                      size: 19,
                                    ),
                                  ),
                                ),
                              ),
                            );
                          }),
                        ],
                      ),
                      const SizedBox(height: 16),
                      // Compact desktop seekbar (smooth preview while dragging, commit on release)
                      if (!isLiveRadio)
                        ValueListenableBuilder<Duration>(
                          valueListenable: currentPositionProvider,
                          builder: (context, pos, _) {
                            final totalMs = duration.inMilliseconds;
                            final liveFrac = totalMs > 0
                                ? (pos.inMilliseconds / totalMs)
                                    .clamp(0.0, 1.0)
                                : 0.0;
                            final progress = _lyricsSeekDrag ?? liveFrac;
                            final shownPos = _lyricsSeekDrag != null && totalMs > 0
                                ? Duration(
                                    milliseconds:
                                        (_lyricsSeekDrag! * totalMs).round())
                                : pos;
                            final timeStyle = AuvyTokens.figure.copyWith(
                              color: Colors.white.withValues(alpha: 0.65),
                              fontSize: 11.5,
                            );
                            return Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                SeekHover(
                                  total: duration,
                                  color: accent,
                                  inset: 9,
                                  child: SizedBox(
                                    height: 26,
                                    child: DesktopGlassSlider(
                                      activeTrackColor: accent,
                                      inactiveTrackColor:
                                          Colors.white.withValues(alpha: 0.18),
                                      accentColor: accent,
                                      baseTrackHeight: 4.0,
                                      enabled: totalMs > 0,
                                      child: Slider(
                                        value: progress.clamp(0.0, 1.0),
                                        onChanged: totalMs <= 0
                                            ? null
                                            : (v) {
                                                _lyricsSeekClearTimer?.cancel();
                                                setState(
                                                    () => _lyricsSeekDrag = v);
                                              },
                                        onChangeEnd: totalMs <= 0
                                            ? null
                                            : (v) {
                                                _lyricsSeekClearTimer?.cancel();
                                                setState(
                                                    () => _lyricsSeekDrag = v);
                                                notifier.seek(Duration(
                                                    milliseconds:
                                                        (v * totalMs).round()));
                                                _lyricsSeekClearTimer = Timer(
                                                  const Duration(
                                                      milliseconds: 350),
                                                  () {
                                                    if (mounted) {
                                                      setState(() =>
                                                          _lyricsSeekDrag =
                                                              null);
                                                    }
                                                  },
                                                );
                                              },
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text(shownPos.toMmSs(), style: timeStyle),
                                    Text(duration.toMmSs(), style: timeStyle),
                                  ],
                                ),
                              ],
                            );
                          },
                        ),
                      const SizedBox(height: 14),
                      // Circular Previous / Play-Pause / Next cluster
                      Consumer(builder: (context, ref, _) {
                        final playing = ref
                            .watch(playerProvider.select((p) => p.isPlaying));
                        Widget skip({required bool next}) => Tooltip(
                              message: next ? 'Next' : 'Previous',
                              child: AuvyBounce(
                                onTap: () {
                                  HapticService.light();
                                  if (ref
                                      .read(listenTogetherProvider.notifier)
                                      .requestSkip(next: next)) {
                                    return;
                                  }
                                  next
                                      ? notifier.playNext()
                                      : notifier.playPrevious();
                                },
                                child: DesktopHover(
                                  builder: (context, hovered) =>
                                      AnimatedContainer(
                                    duration:
                                        const Duration(milliseconds: 160),
                                    width: 42,
                                    height: 42,
                                    decoration: BoxDecoration(
                                      color: hovered
                                          ? Colors.white.withValues(alpha: 0.10)
                                          : Colors.transparent,
                                      shape: BoxShape.circle,
                                    ),
                                    child: Icon(
                                      next
                                          ? Icons.skip_next_rounded
                                          : Icons.skip_previous_rounded,
                                      color: Colors.white.withValues(alpha: 0.88),
                                      size: 28,
                                    ),
                                  ),
                                ),
                              ),
                            );
                        return Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            skip(next: false),
                            const SizedBox(width: 18),
                            Tooltip(
                              message: playing ? 'Pause (Space)' : 'Play (Space)',
                              child: Semantics(
                                label: playing ? 'Pause' : 'Play',
                                button: true,
                                child: AuvyBounce(
                                  onTap: () {
                                    HapticService.selection();
                                    if (ref
                                        .read(listenTogetherProvider.notifier)
                                        .scheduleToggle()) {
                                      return;
                                    }
                                    notifier.togglePlay();
                                  },
                                  child: DesktopHover(
                                    builder: (context, hovered) =>
                                        AnimatedContainer(
                                      duration:
                                          const Duration(milliseconds: 180),
                                      width: 52,
                                      height: 52,
                                      decoration: BoxDecoration(
                                        color: hovered
                                            ? Color.alphaBlend(
                                                Colors.white
                                                    .withValues(alpha: 0.12),
                                                accent)
                                            : accent,
                                        shape: BoxShape.circle,
                                        boxShadow: [
                                          BoxShadow(
                                            color: accent.withValues(
                                                alpha: hovered ? 0.36 : 0.22),
                                            blurRadius: hovered ? 20 : 12,
                                            offset: const Offset(0, 4),
                                          ),
                                        ],
                                      ),
                                      child: Icon(
                                        playing
                                            ? Icons.pause_rounded
                                            : Icons.play_arrow_rounded,
                                        color: tones.onPrimary,
                                        size: 28,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 18),
                            skip(next: true),
                          ],
                        );
                      }),
                      const SizedBox(height: 18),
                      _DesktopPlayerVolume(accent: accent),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Scaffold(
      backgroundColor: tones.page,
      resizeToAvoidBottomInset: false,
      body: ScrollConfiguration(
        behavior: noScrollbars,
        child: ValueListenableBuilder<String>(
          valueListenable: FlowLyricsPrefs.background,
          builder: (context, bg, _) => Stack(
            fit: StackFit.expand,
            children: [
              // Continuous edge-to-edge desktop backdrop (cover blur or soft
              // radial accent glow over deep canvas).
              if (bg == 'cover') ...[
                _BakedBlur(
                  key: ValueKey('desk_lyr_${song.image}'),
                  path: song.image,
                  sigma: 48,
                  zoom: 1.4,
                  decodeWidth: 240,
                ),
                const ColoredBox(color: Color(0x8F000000)),
              ] else
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: RadialGradient(
                      center: const Alignment(-0.55, -0.35),
                      radius: 1.25,
                      colors: [
                        Color.alphaBlend(
                          accent.withValues(alpha: 0.16),
                          tones.page,
                        ),
                        tones.page,
                      ],
                    ),
                  ),
                ),
              SafeArea(
                child: LayoutBuilder(
                  builder: (context, box) {
                    final wide = box.maxWidth >= 760;
                    if (!wide) {
                      return Column(
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(18, 14, 18, 6),
                            child: Row(
                              children: [
                                _DesktopTopAction(
                                  icon: Icons.arrow_back_rounded,
                                  iconSize: 20,
                                  tooltip: 'Back (Esc)',
                                  onTap: () => widget.embeddedInDesktopShell
                                      ? closeDesktopOverlay()
                                      : Navigator.of(context).pop(),
                                ),
                                Expanded(
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 12),
                                    child: _LyricsTrackPill(
                                        song: song, accent: accent),
                                  ),
                                ),
                                _DesktopTopAction(
                                  icon: Icons.more_horiz_rounded,
                                  iconSize: 20,
                                  tooltip: 'Lyrics options',
                                  onTap: () => _showActions(
                                      context, lyricsAsync.valueOrNull),
                                ),
                              ],
                            ),
                          ),
                          Expanded(
                            child: Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 24),
                              child: buildLyricsBody(bg),
                            ),
                          ),
                          buildSyncArea(),
                        ],
                      );
                    }
                    final railWidth =
                        (box.maxWidth * 0.30).clamp(300.0, 360.0);
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        buildLeftTrackRail(railWidth),
                        Expanded(
                          child: Column(
                            children: [
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 40),
                                  child: buildLyricsBody(bg),
                                ),
                              ),
                              buildSyncArea(),
                            ],
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Flow's lyrics menu: what can be done with the lyrics, how they look, and
  /// their sync. Each row is one of Auvy's own lyric features.
  void _showActions(BuildContext context, LyricsData? lyrics) {
    final hasLines = lyrics != null && lyrics.lines.isNotEmpty;
    showFlowMenu<void>(
      context,
      builder: (sheet) => _LyricsActionsSheet(
        hasLines: hasLines,
        onRefresh: () {
          Navigator.pop(sheet);
          ref.invalidate(lyricsProvider);
        },
        onCopy: hasLines
            ? () {
                Navigator.pop(sheet);
                final text = lyrics.lines.map((l) => l.words).join('\n');
                Clipboard.setData(ClipboardData(text: text));
                AnimatedToast.message('Lyrics copied');
              }
            : null,
        onShare: hasLines
            ? () {
                Navigator.pop(sheet);
                _share.value++;
              }
            : null,
        onTranslate: () {
          Navigator.pop(sheet);
          LyricsTranslationSelector.showPicker(context, ref);
        },
        onRomanize: () {
          Navigator.pop(sheet);
          Navigator.push(context, MaterialPageRoute(builder: (_) => const RomanizationPage()));
        },
        onSync: () {
          Navigator.pop(sheet);
          setState(() => _showSync = true);
        },
      ),
    );
  }

  static Widget _roundButton({
    required IconData icon,
    required String label,
    required Color color,
    required Color iconColor,
    required VoidCallback onTap,
  }) =>
      Semantics(
        label: label,
        button: true,
        child: AuvyBounce(
          onTap: onTap,
          child: Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            child: Icon(icon, color: iconColor, size: 22),
          ),
        ),
      );
}

/// Flow's lyrics actions sheet, with Auvy's lyric features in its places.
class _LyricsActionsSheet extends ConsumerWidget {
  const _LyricsActionsSheet({
    required this.hasLines,
    required this.onRefresh,
    required this.onCopy,
    required this.onShare,
    required this.onTranslate,
    required this.onRomanize,
    required this.onSync,
  });
  final bool hasLines;
  final VoidCallback onRefresh;
  final VoidCallback? onCopy;
  final VoidCallback? onShare;
  final VoidCallback onTranslate;
  final VoidCallback onRomanize;
  final VoidCallback onSync;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = AccentTones.of(ref.watch(themeProvider)).scheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FlowMenuGroup(title: 'Lyrics', rows: [
          FlowMenuRow(icon: Icons.refresh_rounded, title: 'Refresh lyrics', onTap: onRefresh),
          if (onCopy != null)
            FlowMenuRow(icon: Icons.content_copy_rounded, title: 'Copy lyrics', onTap: onCopy!),
          if (onShare != null)
            FlowMenuRow(
                icon: Icons.format_quote_rounded,
                title: 'Share lyrics',
                supporting: 'Pick lines for a card, or hold a line',
                onTap: onShare!),
        ]),
        Padding(
          padding: const EdgeInsets.fromLTRB(32, 0, 32, 8),
          child: Text('Display',
              style: TextStyle(color: scheme.primary, fontSize: 14, fontWeight: FontWeight.w600)),
        ),
        // Alignment: Flow's joined three-way toggle.
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: ValueListenableBuilder<String>(
            valueListenable: FlowLyricsPrefs.align,
            builder: (context, align, _) {
              Widget opt(String value, IconData icon, String label, BorderRadius r) {
                final on = align == value;
                return Expanded(
                  child: Semantics(
                    label: label,
                    button: true,
                    selected: on,
                    child: GestureDetector(
                      onTap: () {
                        HapticService.selection();
                        FlowLyricsPrefs.setAlign(value);
                      },
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 200),
                        height: 48,
                        decoration: BoxDecoration(
                          color: on ? scheme.primary : scheme.surfaceContainerHigh,
                          borderRadius: on ? BorderRadius.circular(24) : r,
                        ),
                        child: Icon(icon, color: on ? scheme.onPrimary : scheme.onSurfaceVariant),
                      ),
                    ),
                  ),
                );
              }

              const full = Radius.circular(24);
              const edge = Radius.circular(8);
              return Row(children: [
                opt('left', Icons.format_align_left_rounded, 'Align left',
                    const BorderRadius.horizontal(left: full, right: edge)),
                const SizedBox(width: 3),
                opt('center', Icons.format_align_center_rounded, 'Centre',
                    const BorderRadius.all(edge)),
                const SizedBox(width: 3),
                opt('right', Icons.format_align_right_rounded, 'Align right',
                    const BorderRadius.horizontal(left: edge, right: full)),
              ]);
            },
          ),
        ),
        ValueListenableBuilder<bool>(
          valueListenable: FlowLyricsPrefs.blurOthers,
          builder: (context, blur, _) => ValueListenableBuilder<String>(
            valueListenable: FlowLyricsPrefs.background,
            builder: (context, bg, _) => FlowMenuGroup(rows: [
              FlowMenuRow(
                  icon: Icons.translate_rounded,
                  title: 'Translation',
                  supporting: 'Show the lyrics in another language',
                  onTap: onTranslate),
              FlowMenuRow(
                  icon: Icons.abc_rounded,
                  title: 'Romanisation',
                  supporting: 'Latin letters under other scripts',
                  onTap: onRomanize),
              FlowMenuRow(
                icon: Icons.blur_on_rounded,
                title: 'Blur other lines',
                supporting: 'Soften the lines around the one being sung',
                trailing: Switch(value: blur, onChanged: (v) => FlowLyricsPrefs.setBlurOthers(v)),
                onTap: () => FlowLyricsPrefs.setBlurOthers(!blur),
              ),
              FlowMenuRow(
                icon: Icons.wallpaper_rounded,
                title: 'Background',
                supporting: bg == 'cover' ? 'The cover, blurred' : "The song's colour",
                onTap: () => FlowLyricsPrefs.setBackground(bg == 'cover' ? 'solid' : 'cover'),
              ),
            ]),
          ),
        ),
        FlowMenuGroup(title: 'Sync', rows: [
          FlowMenuRow(
              icon: Icons.timer_outlined,
              title: 'Adjust sync',
              supporting: 'Tap the line being sung, or shift earlier or later',
              onTap: onSync),
        ]),
      ],
    );
  }
}

/// The song at the top of the lyrics page: a round cover, the title and the
/// artist in a pill, with the playing bars beside them (Flow's track pill).
class _LyricsTrackPill extends ConsumerWidget {
  const _LyricsTrackPill({required this.song, required this.accent});
  final Song song;
  final Color accent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final playing = ref.watch(playerProvider.select((p) => p.isPlaying));
    return Container(
      padding: const EdgeInsets.fromLTRB(6, 6, 18, 6),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(32),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ClipOval(child: AuvyImage(path: song.image, width: 40, height: 40, fit: BoxFit.cover)),
          const SizedBox(width: 10),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(song.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        color: Colors.white, fontSize: AuvyTokens.fontMd, fontWeight: FontWeight.w600)),
                Text(song.displayArtist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        color: AuvyTokens.textSecondary, fontSize: AuvyTokens.fontXs)),
              ],
            ),
          ),
          if (playing) ...[
            const SizedBox(width: 10),
            const PlayingEqualizer(size: 12),
          ],
        ],
      ),
    );
  }
}

/// One toggle in the player's action row (see _buildFlowActions).
class _Segment {
  final IconData icon;
  final String label;
  final bool checked;
  final String? badge;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  /// A coach-tour anchor on this segment (the tour's lyrics step).
  final String? anchorId;
  const _Segment({
    required this.icon,
    required this.label,
    required this.checked,
    required this.onTap,
    this.badge,
    this.onLongPress,
    this.anchorId,
  });
}

/// A segment of the joined row: the outer ends fully round, the inner corners
/// tight, and a checked segment fully round in the accent (Flow's toggle row).
class _SegmentButton extends StatelessWidget {
  const _SegmentButton({
    required this.segment,
    required this.first,
    required this.last,
    required this.accent,
  });
  final _Segment segment;
  final bool first;
  final bool last;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final isComputer = DesktopShell.computer(context);
    const full = Radius.circular(21);
    const edge = Radius.circular(8);
    final radius = segment.checked
        ? const BorderRadius.all(full)
        : BorderRadius.horizontal(left: first ? full : edge, right: last ? full : edge);
    final onAccent = ThemeData.estimateBrightnessForColor(accent) == Brightness.light
        ? Colors.black
        : Colors.white;
    // excludeSemantics drops the GestureDetector's actions, so the node
    // carries them itself; without them VoiceOver and TalkBack read the
    // segment as a dimmed, disabled switch.
    final btn = Semantics(
      label: segment.label,
      button: true,
      toggled: segment.checked,
      enabled: true,
      onTap: segment.onTap,
      onLongPress: segment.onLongPress,
      excludeSemantics: true,
      child: DesktopHover(
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: segment.onTap,
          onLongPress: segment.onLongPress,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            decoration: BoxDecoration(
              color: segment.checked
                  ? (hovered
                      ? Color.alphaBlend(Colors.white.withValues(alpha: 0.12), accent)
                      : accent)
                  : Colors.white.withValues(alpha: hovered ? 0.15 : 0.08),
              borderRadius: radius,
            ),
            alignment: Alignment.center,
            child: Stack(
              clipBehavior: Clip.none,
              alignment: Alignment.center,
              children: [
                Icon(segment.icon,
                    size: 20,
                    color: segment.checked
                        ? onAccent
                        : Colors.white.withValues(alpha: hovered ? 0.96 : 0.78)),
                if (segment.badge != null)
                  Positioned(
                    right: -10,
                    bottom: -6,
                    child: Text(segment.badge!,
                        style: TextStyle(
                            color: segment.checked ? onAccent : Colors.white,
                            fontSize: AuvyTokens.fontMicro,
                            fontWeight: FontWeight.w700)),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    return isComputer ? Tooltip(message: segment.label, child: btn) : btn;
  }
}

/// Download and like as a joined pair beside the title (Flow's player). Holding
/// like adds the song to a playlist. Each half watches only its own state, so a
/// like or a finished download rebuilds this pair and nothing else.
class _LibraryCapsules extends ConsumerWidget {
  const _LibraryCapsules({
    required this.song,
    required this.controlsColor,
    required this.isControlsBlack,
  });
  final Song song;
  final Color controlsColor;
  final bool isControlsBlack;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isComputer = DesktopShell.computer(context);
    final accent = isControlsBlack ? Colors.white : controlsColor;
    final onAccent = ThemeData.estimateBrightnessForColor(accent) == Brightness.light
        ? Colors.black
        : Colors.white;
    final isLiked =
        ref.watch(libraryProvider.select((s) => s.isSongLiked(song.id)));
    final double w = isComputer ? 48 : 58;
    final double h = isComputer ? 42 : 48;
    final double outerR = h / 2;

    Widget capsule({
      required bool active,
      required IconData icon,
      required String label,
      required String tooltip,
      required BorderRadius radius,
      required VoidCallback onTap,
      VoidCallback? onLongPress,
    }) {
      final body = Semantics(
        label: label,
        button: true,
        child: AuvyBounce(
          onTap: onTap,
          onLongPress: onLongPress,
          child: DesktopHover(
            builder: (context, hovered) => AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              width: w,
              height: h,
              decoration: BoxDecoration(
                color: active
                    ? (hovered
                        ? Color.alphaBlend(Colors.white.withValues(alpha: 0.12), accent)
                        : accent)
                    : accent.withValues(alpha: hovered ? 0.28 : 0.18),
                borderRadius: radius,
              ),
              child: Icon(icon, size: isComputer ? 20 : 22, color: active ? onAccent : Colors.white),
            ),
          ),
        ),
      );
      return isComputer ? Tooltip(message: tooltip, child: body) : body;
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ValueListenableBuilder<int>(
          valueListenable: AudioCacheManager.cacheEpoch,
          builder: (context, _, __) {
            final downloaded = AudioCacheManager().isExplicitlyDownloadedOrTwin(song.id);
            return capsule(
              active: downloaded,
              icon: downloaded ? Icons.offline_pin_rounded : Icons.download_rounded,
              label: downloaded ? 'Downloaded' : 'Download',
              tooltip: downloaded ? 'Downloaded' : 'Download track',
              radius: BorderRadius.horizontal(
                  left: Radius.circular(outerR), right: const Radius.circular(6)),
              onTap: () async {
                if (downloaded) {
                  // Asked first: this big button is easy to brush, and the
                  // file is gone once removed.
                  final ok = await showDialog<bool>(
                    context: context,
                    builder: (d) => AlertDialog(
                      title: const Text('Remove download?'),
                      content: Text('"${song.title}" will no longer play offline.'),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Keep')),
                        TextButton(onPressed: () => Navigator.pop(d, true), child: const Text('Remove')),
                      ],
                    ),
                  );
                  if (ok == true && context.mounted) removeSongDownload(ref, song);
                  return;
                }
                HapticService.light();
                ref.read(playerProvider.notifier).downloadSong(song);
                AnimatedToast.message('Downloading ${song.title}');
              },
            );
          },
        ),
        const SizedBox(width: 6),
        capsule(
          active: isLiked,
          icon: isLiked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
          label: isLiked ? 'Liked. Hold to add to a playlist' : 'Like. Hold to add to a playlist',
          tooltip: isLiked
              ? 'Remove from Liked Songs (${DesktopShell.cmdName}+L)'
              : 'Like (${DesktopShell.cmdName}+L)',
          radius: BorderRadius.horizontal(
              left: const Radius.circular(6), right: Radius.circular(outerR)),
          onTap: () {
            HapticService.light();
            ref.read(playerProvider.notifier).toggleLike();
          },
          onLongPress: () {
            HapticService.medium();
            showAddToPlaylistSheet(context, ref, song, ref.read(themeProvider));
          },
        ),
      ],
    );
  }
}

class MarqueeText extends ConsumerStatefulWidget {
  final String text;
  final TextStyle style;
  const MarqueeText({super.key, required this.text, required this.style});
  @override
  ConsumerState<MarqueeText> createState() => _MarqueeTextState();
}

class _MarqueeTextState extends ConsumerState<MarqueeText>
    with WidgetsBindingObserver {
  /// Where the slide is: 0 at the start of the title, 1 at its end. Painted
  /// through a listenable, so a step moves the cached text layer and nothing
  /// else rebuilds.
  final ValueNotifier<double> _pos = ValueNotifier<double>(0);

  /// Slides at reading speed, rests at each end, and steps on a timer rather
  /// than every vsync.
  ///
  /// A vsync animation draws at the display rate (120 a second on these
  /// screens), and on Android each frame renders the whole player page, cover
  /// glow included: a long title kept a phone at a full core for as long as
  /// it played. Moving at [_pxPerSecond] in [_tick] steps caps that at 30 a
  /// second (1.3 px a step, the rate the moving seek bars use; 60 still came
  /// to ~35 frames a second on average with a long episode title), and
  /// resting [_restFor] at each end draws nothing at all (it also leaves a new
  /// title readable before it moves). Stops when the app isn't in front.
  static const Duration _tick = Duration(milliseconds: 33);
  static const double _pxPerSecond = 40;
  static const Duration _restFor = Duration(milliseconds: 2500);

  Timer? _step;
  Timer? _rest;
  int _dir = 1;
  bool _foreground = true;
  /// False while the player page is covered by another page (see
  /// VisibleClockHold).
  bool _visible = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = TickerMode.valuesOf(context).enabled;
    _sync();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final s = WidgetsBinding.instance.lifecycleState;
    _foreground = s == null || s == AppLifecycleState.resumed;
  }

  /// How far the text exceeds its box, in logical pixels. 0 means it fits.
  double _overflow = 0;

  /// Last playing state acted on, so [_sync] is not re-run on every rebuild.
  bool _playing = false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _sync();
  }

  /// Start or stop the slide. Idempotent: a rebuild storm can't stack timers.
  void _sync() {
    final bool shouldRun = _playing && _overflow > 0.5 && _foreground && _visible;
    if (!shouldRun) {
      // Parks where it is rather than snapping home: a title that jumped back
      // to the start on pause would read as a glitch, and the position it
      // stopped at is the one the listener was reading.
      _step?.cancel();
      _step = null;
      _rest?.cancel();
      _rest = null;
      return;
    }
    if (_step != null || _rest != null) return; // already going
    _restThenSlide();
  }

  void _restThenSlide() {
    _rest = Timer(_restFor, () {
      _rest = null;
      if (mounted) _slide();
    });
  }

  void _slide() {
    if (_overflow <= 0.5) return;
    _step = Timer.periodic(_tick, (t) {
      // Per step, so a layout change mid-slide keeps the same speed.
      final perStep = _pxPerSecond * _tick.inMilliseconds / 1000 / _overflow;
      final v = _pos.value + _dir * perStep;
      if (v >= 1 || v <= 0) {
        _pos.value = v.clamp(0.0, 1.0);
        t.cancel();
        _step = null;
        _dir = -_dir;
        _restThenSlide();
        return;
      }
      _pos.value = v;
    });
  }

  @override
  void didUpdateWidget(MarqueeText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      // A new track: back to the start, and re-measure on the coming build.
      _step?.cancel();
      _step = null;
      _rest?.cancel();
      _rest = null;
      _pos.value = 0;
      _dir = 1;
      _overflow = 0;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _step?.cancel();
    _rest?.cancel();
    _pos.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // select() so a position tick does not rebuild the title twice a second.
    // Without it this widget would rebuild on every PlayerState change, which
    // for a 2Hz position feed is the very cost being removed.
    final playing = ref.watch(playerProvider.select((s) => s.isPlaying));

    return LayoutBuilder(builder: (context, constraints) {
      // Measured here rather than from scroll metrics, which is the whole
      // point: this runs on layout changes and text changes, not per frame.
      final tp = TextPainter(
        text: TextSpan(text: widget.text, style: widget.style),
        maxLines: 1,
        textDirection: Directionality.of(context),
      )..layout();

      final double overflow =
          (tp.width - constraints.maxWidth).clamp(0.0, double.infinity);

      // State the slide depends on changed → reconcile after this frame, so
      // a build never starts or stops timers itself.
      if (overflow != _overflow || playing != _playing) {
        _overflow = overflow;
        _playing = playing;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _sync();
        });
      }

      // Fits: a plain Text, no clip, no transform, no timer. The common case
      // for most titles, and it must stay free.
      if (overflow <= 0.5) {
        return Text(widget.text,
            style: widget.style, maxLines: 1, softWrap: false);
      }

      return SizedBox(
        height: tp.height,
        child: ClipRect(
          child: OverflowBox(
            // Lets the text lay itself out at natural width inside a narrower
            // box. A plain Text here would be constrained and would ellipsize
            // instead of overflowing, leaving nothing to slide.
            maxWidth: double.infinity,
            alignment: Alignment.centerLeft,
            child: ValueListenableBuilder<double>(
              valueListenable: _pos,
              // `child` is passed in, so the Text is built ONCE and only the
              // Transform is rebuilt per step, and the RepaintBoundary keeps
              // it a cached layer.
              child: RepaintBoundary(
                child: Text(widget.text,
                    style: widget.style, maxLines: 1, softWrap: false),
              ),
              builder: (context, v, child) => Transform.translate(
                offset: Offset(-overflow * v, 0),
                // The text is wider than the clip in every position, so hit
                // testing does not need to follow the slide — and leaving it
                // untransformed keeps the title's tap target (album) still.
                transformHitTests: false,
                child: child,
              ),
            ),
          ),
        ),
      );
    });
  }
}

class LyricsViewer extends ConsumerStatefulWidget {
  final LyricsData lyrics;
  final Duration currentPosition;
  final Function(Duration) onLineTapped;

  /// Flow's lyrics page style; see SyncedLyricsList.flowStyle.
  final bool flowStyle;
  final Color? accent;
  final Listenable? shareRequest;

  /// A tap on a line syncs it to now (see SyncedLyricsList.syncMode).
  final bool syncMode;

  const LyricsViewer({
    super.key,
    required this.lyrics,
    required this.currentPosition,
    required this.onLineTapped,
    this.flowStyle = false,
    this.accent,
    this.shareRequest,
    this.syncMode = false,
    this.edgeColor,
  });

  /// See [SyncedLyricsList.edgeColor].
  final Color? edgeColor;

  @override
  ConsumerState<LyricsViewer> createState() => _LyricsViewerState();
}

class _LyricsViewerState extends ConsumerState<LyricsViewer> {
  // Timed line changes. Position arrives about twice a second, so highlighting only
  // on samples would be up to half a second late. On each sample it's known when the
  // next line is due, so a single timer is armed for that moment, landing line
  // changes within a few ms. Every sample re-arms it, so a seek, pause or speed
  // change can't leave it firing on a stale prediction.
  Timer? _nextLineTimer;
  DateTime? _positionSampledAt;

  /// The index this state has decided on but not yet published. See the note in
  /// [_updateIndex] — the publish is a frame late, and without claiming it a
  /// second pass in the same frame re-does the whole line change.
  int? _claimedIndex;

  @override
  void initState() {
    super.initState();
    // Initialize the index based on starting position
    WidgetsBinding.instance.addPostFrameCallback((_) => _updateIndex());
  }

  @override
  void didUpdateWidget(LyricsViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.currentPosition != widget.currentPosition) {
      _positionSampledAt = DateTime.now();
    }
    // Sync index when position updates from the parent ValueListenableBuilder
    _updateIndex();
  }

  @override
  void dispose() {
    _nextLineTimer?.cancel();
    super.dispose();
  }

  /// Where playback actually is now, rather than where it was at the last
  /// sample. Extrapolated from the sample and the wall clock, at the current
  /// speed, and only while playing — a paused track does not advance.
  Duration _livePosition() {
    final at = _positionSampledAt;
    if (at == null) return widget.currentPosition;
    final st = ref.read(playerProvider);
    if (!st.isPlaying) return widget.currentPosition;
    // Android: the playhead read ten times a second while the lyrics show
    // (PrecisePlayhead); the twice-a-second samples lag it.
    final precise = PrecisePlayhead.instance.nowMs();
    if (precise != null) return Duration(milliseconds: precise);
    final elapsed = DateTime.now().difference(at).inMilliseconds * st.speed;
    // Never extrapolate past one sample interval: if samples stop arriving
    // (buffering, a stall, the app backgrounded) the guess must not run away
    // from the audio.
    final capped = elapsed.clamp(0, 600).toDouble();
    return widget.currentPosition + Duration(milliseconds: capped.round());
  }

  /// Arm a one-shot timer for the moment [lines] reaches its next line.
  void _armNextLine(List<LyricLine> lines, int currentIndex) {
    _nextLineTimer?.cancel();
    final next = currentIndex + 1;
    if (next < 0 || next >= lines.length) return;
    final st = ref.read(playerProvider);
    if (!st.isPlaying) return;
    // A stale sample must not arm a timer: _livePosition stops extrapolating after
    // 600 ms, so without fresh samples the gap would stop shrinking and the timer
    // would re-arm itself continuously. The next sample re-arms it.
    final sampledAt = _positionSampledAt;
    if (sampledAt == null) return;
    if (DateTime.now().difference(sampledAt).inMilliseconds > 700) return;

    final speed = st.speed <= 0 ? 1.0 : st.speed;
    final untilMs =
        (lines[next].startTime - _livePosition()).inMilliseconds / speed;
    // Always re-armed, at least a frame ahead. A line due within a few ms (two
    // lines 10 ms apart, a timer that fired a hair early, a seek to a line's exact
    // start) was otherwise left to the next position sample, and the highlight
    // sat on the previous line for up to seconds.
    final delayMs = untilMs < 16 ? 16 : untilMs.round();
    _nextLineTimer = Timer(Duration(milliseconds: delayMs), () {
      if (mounted) _updateIndex();
    });
  }

  void _updateIndex() {
    // Use the same shifted lines the list renders (displayedLyricsProvider applies the
    // 200 ms advance and any offset), so the highlight respects the offset.
    final lines = ref.read(displayedLyricsProvider) ?? widget.lyrics.lines;
    // −1 means nothing has been sung yet; must match `liveIndex` in build(). The list
    // still scrolls to line one during an intro (SyncedLyricsList clamps its anchor to
    // 0) but highlights nothing until the first line starts. Uses the live
    // (extrapolated) position, not the last sample (see _livePosition).
    final pos = _livePosition();
    int newIndex = -1;
    for (int i = 0; i < lines.length; i++) {
      if (pos >= lines[i].startTime) {
        newIndex = i;
      } else {
        break;
      }
    }

    // Re-armed on every pass, not only on a line change: a seek, pause or speed change
    // arrives as a sample with the same index.
    _armNextLine(lines, newIndex);

    // The new index is published in a post-frame callback (provider state can't change
    // during build), but this can run more than once before then, so claim the index
    // synchronously to make repeat passes no-ops.
    final currentIndex = _claimedIndex ?? ref.read(activeLyricIndexProvider);
    if (newIndex != currentIndex) {
      _claimedIndex = newIndex;
      // Log each line change with its skew: `+Nms` means highlighted late, `-Nms` early.
      // Within a couple of hundred ms is the intended advance; a steady second or more
      // suggests the position source is wrong. Logged on transitions only.
      if (newIndex >= 0 && newIndex < lines.length) {
        final start = lines[newIndex].startTime;
        final skew = pos.inMilliseconds - start.inMilliseconds;
        final text = lines[newIndex].words.trim();
        // Only large skews (> 400 ms, beyond the intended advance) go to the event log,
        // since a track has dozens of lines and the ring holds 300. Such a line suggests
        // lyrics timed to a different recording.
        if (skew.abs() > 400) {
          final nowPlaying =
              ref.read(playerProvider.select((s) => s.currentSong?.title));
          EventLog.add('lyric skew ${skew >= 0 ? "+" : ""}${skew}ms on line '
              '$newIndex/${lines.length} of "${nowPlaying ?? "?"}"');
        }
        print('lyric line $newIndex/${lines.length} at '
            '${pos.inMilliseconds}ms '
            '(line starts ${start.inMilliseconds}ms, '
            '${skew >= 0 ? "+" : ""}${skew}ms) '
            '"${text.length > 40 ? '${text.substring(0, 40)}…' : text}"');
      } else if (newIndex == -1 && currentIndex != -1) {
        print('lyric highlight cleared at '
            '${pos.inMilliseconds}ms (before the first line)');
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          ref.read(activeLyricIndexProvider.notifier).state = newIndex;
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final displayedLines = ref.watch(displayedLyricsProvider);
    // Re-run the highlight immediately when the lines shift (offset nudge /
    // long-press pin) instead of waiting for the next 1s position tick.
    ref.listen(displayedLyricsProvider, (_, __) => _updateIndex());
    final linesToDisplay = displayedLines ?? widget.lyrics.lines;
    // Live line computed synchronously: this subtree is disposed while the card shows
    // artwork, so on flip-back activeLyricIndexProvider can still hold an old value.
    // Passing the real line lets the list start in sync. −1 before the first line (the
    // list parks on line one and highlights nothing until it's sung).
    int liveIndex = -1;
    final pos = _livePosition();
    for (int i = 0; i < linesToDisplay.length; i++) {
      if (pos >= linesToDisplay[i].startTime) {
        liveIndex = i;
      } else {
        break;
      }
    }
    return SyncedLyricsList(
      linesToDisplay: linesToDisplay,
      activeIndex: liveIndex,
      onLineTapped: (time) => widget.onLineTapped(time),
      flowStyle: widget.flowStyle,
      accent: widget.accent,
      shareRequest: widget.shareRequest,
      syncMode: widget.syncMode,
      edgeColor: widget.edgeColor,
    );
  }
}

class StardustParticle {
  Offset position, velocity; Color color; double size, life = 1.0; 
  StardustParticle({required this.position, required this.velocity, required this.color, required this.size});
  void update() { position += velocity; velocity += const Offset(0, 0.005); life -= 0.005; size *= 0.99; }
}

class AuvyBounce extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onDoubleTap;
  final VoidCallback? onLongPress;
  final Function(LongPressStartDetails)? onLongPressStart;
  final Function(LongPressEndDetails)? onLongPressEnd;
  final VoidCallback? onLongPressCancel;

  const AuvyBounce({
    super.key, 
    required this.child, 
    this.onTap, 
    this.onDoubleTap,
    this.onLongPress,
    this.onLongPressStart,
    this.onLongPressEnd,
    this.onLongPressCancel,
  });

  @override
  State<AuvyBounce> createState() => _AuvyBounceState();
}

class _AuvyBounceState extends State<AuvyBounce> with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _scaleAnimation;

  /// A mouse is over it: lifted a little, so it reads as clickable whatever
  /// its shape (a press still shrinks it).
  bool _hovered = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 75), // Extremely fast instant shrink
      reverseDuration: const Duration(milliseconds: 150), // a quicker spring back
    );

    _scaleAnimation = Tween<double>(begin: 1.0, end: 0.90).animate( // a slight shrink while pressed
      CurvedAnimation(
        parent: _controller,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeOutBack, 
      ),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _shrink() {
    if (mounted) _controller.forward();
  }

  void _restore() {
    if (mounted) {
      // Guarantee the animation finishes the 'down' state before popping up on a very quick tap
      if (_controller.isAnimating && _controller.status == AnimationStatus.forward) {
        _controller.forward().then((_) {
          if (mounted) _controller.reverse();
        });
      } else {
        _controller.reverse();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // Listener catches the RAW touch instantly, ignoring any double-tap delays!
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      // Only button-sized: a lift on a wide row or banner would jump.
      onEnter: (_) {
        final w = context.size?.width ?? double.infinity;
        if (w <= 200) setState(() => _hovered = true);
      },
      onExit: (_) {
        if (_hovered) setState(() => _hovered = false);
      },
      child: Listener(
        onPointerDown: (_) => _shrink(),
        onPointerUp: (_) => _restore(),
        onPointerCancel: (_) {
          _restore();
          widget.onLongPressCancel?.call();
        },
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: widget.onTap,
          onDoubleTap: widget.onDoubleTap,
          onLongPress: widget.onLongPress,
          onLongPressStart: widget.onLongPressStart,
          onLongPressEnd: widget.onLongPressEnd,
          onLongPressCancel: widget.onLongPressCancel,
          child: ScaleTransition(
            scale: _scaleAnimation,
            child: AnimatedScale(
              scale: _hovered ? 1.06 : 1.0,
              duration: const Duration(milliseconds: 140),
              curve: Curves.easeOut,
              child: widget.child,
            ),
          ),
        ),
      ),
    );
  }
}

/// Said plainly wherever a podcast transcript shows: it is the show's own
/// file, often wrong, and ads put into the audio after it was made push it out
/// of step, so it may need lining up by hand.
class _TranscriptNote extends StatelessWidget {
  final String hint;
  final VoidCallback? onTap;
  const _TranscriptNote({required this.hint, this.onTap});

  @override
  Widget build(BuildContext context) {
    final text = Text(
      "The show's own transcript: it can be inaccurate, and is often out of "
      'step with the audio (ads added later shift it). $hint',
      key: const ValueKey('transcript-disclaimer'),
      textAlign: TextAlign.center,
      style: AuvyTokens.rowMeta.copyWith(fontSize: 11.5),
    );
    if (onTap == null) return text;
    return Semantics(
      button: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: text),
      ),
    );
  }
}

/// Lyric and transcript sync controls: nudge until the highlighted line matches what
/// you hear; tap the label to reset.
///
/// Two step sizes: podcast transcripts drift by tens of seconds (inserted ads), so
/// ±5 s / ±30 s; songs are usually a fixed fraction of a second off (lyrics timed to
/// a different release), so 250 ms steps. The correction is saved per song
/// (saveLyricOffsetForSong), the same as long-pressing a line.
class _LyricSyncBar extends ConsumerWidget {
  /// A podcast transcript rather than song lyrics: coarser steps and "transcript"
  /// wording.
  final bool transcript;

  /// Sits at the end of the translation row instead of its own row: no outer padding
  /// or label, just the two steppers and the current shift when non-zero.
  final bool compact;

  const _LyricSyncBar({this.transcript = false, this.compact = false});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final offset = ref.watch(podcastLyricsOffsetProvider);
    final songId = ref.watch(playerProvider.select((s) => s.currentSong?.id));

    final int tapMs = transcript ? 5000 : 250;
    final int longMs = transcript ? 30000 : 1000;
    final String noun = transcript ? 'Transcript' : 'Lyrics';

    // Seconds to one decimal for music (a 250 ms step needs it), whole seconds for a
    // transcript.
    String fmt(Duration d) {
      final ms = d.inMilliseconds;
      final sign = ms > 0 ? '+' : '-';
      final abs = ms.abs();
      if (transcript) return '$sign${(abs / 1000).round()} s';
      return '$sign${(abs / 1000).toStringAsFixed(2)} s';
    }

    final label = offset == Duration.zero
        ? '$noun sync'
        : 'Shifted ${fmt(offset)} • tap to reset';

    // Persisted on every change, so the nudge survives the track change that
    // resets the provider. Saving under the CURRENT song id, which is what
    // loadLyricOffsetForSong reads back.
    void apply(Duration next) {
      HapticService.light();
      ref.read(podcastLyricsOffsetProvider.notifier).state = next;
      if (songId != null) saveLyricOffsetForSong(songId, next);
      print('lyrics offset: ${next.inMilliseconds}ms (nudged)');
    }

    void nudge(int ms) => apply(offset + Duration(milliseconds: ms));

    Widget chip(String text, int tap, int long) => AuvyBounce(
          onTap: () => nudge(tap),
          onLongPressStart: (_) => nudge(long),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: AuvyTokens.raised,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: AuvyTokens.hairline),
            ),
            child: Text(text,
                style: AuvyTokens.figure.copyWith(
                    color: AuvyTokens.textSecondary, fontWeight: FontWeight.w500)),
          ),
        );

    // Earlier lyrics = NEGATIVE offset. Left chip pulls them earlier, which is
    // the direction wanted when the words arrive late.
    final String minusLabel = transcript ? '−5s' : '−0.25s';
    final String plusLabel = transcript ? '+5s' : '+0.25s';

    if (compact) {
      Widget step(IconData icon, int tap, int long) => AuvyBounce(
            onTap: () => nudge(tap),
            onLongPressStart: (_) => nudge(long),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: AuvyTokens.raised,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Icon(icon, size: 16, color: AuvyTokens.textSecondary),
            ),
          );

      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          step(Icons.remove_rounded, -tapMs, -longMs),
          // The shift is shown ONLY when it is not zero, and tapping it resets.
          // How far it has been nudged matters while it is nudged, so it
          // appears the moment it means something and costs nothing before
          // then — which is what stops this being a third permanent label.
          if (offset != Duration.zero) ...[
            const SizedBox(width: 4),
            AuvyBounce(
              onTap: () => apply(Duration.zero),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
                child: Text(
                  fmt(offset),
                  style: AuvyTokens.figure.copyWith(color: AuvyTokens.textSecondary),
                ),
              ),
            ),
          ],
          const SizedBox(width: 4),
          step(Icons.add_rounded, tapMs, longMs),
        ],
      );
    }

    final bar = Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        chip(minusLabel, -tapMs, -longMs),
        const SizedBox(width: 10),
        AuvyBounce(
          onTap: () => apply(Duration.zero),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
            child: Text(label, style: AuvyTokens.rowMeta),
          ),
        ),
        const SizedBox(width: 10),
        chip(plusLabel, tapMs, longMs),
      ],
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 2),
      child: transcript
          // Said plainly, beside the fix: a show's transcript is often wrong,
          // and ads put into the audio after it was made push it out of step.
          ? Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                bar,
                const SizedBox(height: 6),
                const _TranscriptNote(hint: 'Use −5s / +5s to line it up.'),
              ],
            )
          : bar,
    );
  }
}

/// Radio's replacement for the seek bar, with three states:
///   • at the live edge, playing → LIVE + how long you've been on air
///   • paused                    → PAUSED + the gap growing in real time
///   • playing, but behind       → BEHIND m:ss + a GO LIVE action
/// The gap is owned by the player (see radioBehindLiveProvider), so it survives
/// closing this page.
class _RadioLiveBar extends StatefulWidget {
  final bool isPlaying;
  final Duration onAir;
  final Color themeColor;
  final Future<void> Function() onGoLive;

  const _RadioLiveBar({
    required this.isPlaying,
    required this.onAir,
    required this.themeColor,
    required this.onGoLive,
  });

  @override
  State<_RadioLiveBar> createState() => _RadioLiveBarState();
}

class _RadioLiveBarState extends State<_RadioLiveBar> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    // While paused the engine stops reporting positions, so nothing else would
    // drive a repaint — the growing gap needs its own second hand.
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && radioPausedAtProvider.value != null) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Duration>(
      valueListenable: radioBehindLiveProvider,
      builder: (context, behind, _) {
        final pausedAt = radioPausedAtProvider.value;
        final Duration gap = pausedAt == null
            ? behind
            : behind + DateTime.now().difference(pausedAt);
        final bool isBehind = gap.inSeconds >= 2 || pausedAt != null;

        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 10.0),
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 250),
            child: isBehind
                ? AuvyBounce(
                    key: const ValueKey('radio_behind_banner'),
                    onTap: () async {
                      HapticService.selection();
                      await widget.onGoLive();
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      decoration: BoxDecoration(
                        color: Colors.redAccent.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(30),
                        border: Border.all(
                          color: Colors.redAccent.withValues(alpha: 0.45),
                          width: 1.2,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.redAccent.withValues(alpha: 0.15),
                            blurRadius: 14,
                            spreadRadius: 1,
                          ),
                        ],
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            pausedAt != null
                                ? Icons.pause_circle_filled_rounded
                                : Icons.history_rounded,
                            size: 16,
                            color: Colors.redAccent,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            pausedAt != null
                                ? 'Paused · -${gap.toMmSs()}'
                                : '-${gap.toMmSs()} behind live',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: AuvyTokens.fontSm,
                              fontWeight: FontWeight.w600,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                          // No separate "go live" chip here: the transport already has that button. The whole
                          // pill is still tappable as a shortcut to it.
                        ],
                      ),
                    ),
                  )
                : Container(
                    key: const ValueKey('radio_live_banner'),
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.06),
                      borderRadius: BorderRadius.circular(30),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.12),
                        width: 1,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const _LivePulseDot(),
                        const SizedBox(width: 8),
                        const Text(
                          'Live broadcast',
                          style: TextStyle(
                            color: Colors.redAccent,
                            fontSize: AuvyTokens.fontXs,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        if (widget.onAir > Duration.zero) ...[
                          const SizedBox(width: 10),
                          Container(
                            width: 3,
                            height: 3,
                            decoration: const BoxDecoration(
                              shape: BoxShape.circle,
                              color: Colors.white38,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Text(
                            widget.onAir.toMmSs(),
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: AuvyTokens.fontXs,
                              fontWeight: FontWeight.w600,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
          ),
        );
      },
    );
  }
}

/// Pulsing red "on air" dot inside the radio LIVE pill.
class _LivePulseDot extends StatefulWidget {
  const _LivePulseDot();
  @override
  State<_LivePulseDot> createState() => _LivePulseDotState();
}

/// Shades sponsor segments (red bands) and marks chapter starts (ticks) over
/// whatever seek-bar style is active. Painted as an IgnorePointer overlay so
/// scrubbing still hits the slider beneath.
class _ChapterMarkPainter extends CustomPainter {
  final List<List<double>> adRanges; // [startFrac, endFrac]
  final List<double> ticks; // chapter-start fractions
  _ChapterMarkPainter({required this.adRanges, required this.ticks});

  @override
  void paint(Canvas canvas, Size size) {
    final cy = size.height / 2;
    final band = Paint()..color = Colors.redAccent.withOpacity(0.85);
    // A minimum width so sponsor-break marks are visible (a 2-minute ad in a long
    // episode is only a few pixels), plus higher opacity and standing slightly proud of
    // the track.
    const double minW = 7.0;
    for (final r in adRanges) {
      double left = r[0] * size.width;
      double right = r[1] * size.width;
      if (right - left < minW) {
        final mid = (left + right) / 2;
        left = mid - minW / 2;
        right = mid + minW / 2;
      }
      // Keep a widened band inside the track instead of overhanging the ends.
      if (left < 0) {
        right -= left;
        left = 0;
      }
      if (right > size.width) {
        left -= (right - size.width);
        right = size.width;
      }
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTRB(left, cy - 4.5, right, cy + 4.5),
          const Radius.circular(3),
        ),
        band,
      );
    }
    final tick = Paint()
      ..color = Colors.white.withOpacity(0.35)
      ..strokeWidth = 2;
    for (final t in ticks) {
      final x = t * size.width;
      canvas.drawLine(Offset(x, cy - 5), Offset(x, cy + 5), tick);
    }
  }

  @override
  bool shouldRepaint(_ChapterMarkPainter old) =>
      old.adRanges != adRanges || old.ticks != ticks;
}

/// The player's output button: shows where audio is going and opens the output
/// picker. The icon comes from the platform's actual route (a neutral speaker when
/// it can't be determined), refreshed on app resume, since routes change when
/// devices connect or switch, which takes the user out of the app.
class _AudioOutputButton extends StatefulWidget {
  const _AudioOutputButton({this.desktop = false});
  final bool desktop;

  @override
  State<_AudioOutputButton> createState() => _AudioOutputButtonState();
}

class _AudioOutputButtonState extends State<_AudioOutputButton>
    with WidgetsBindingObserver {
  String? _route;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    final r = await AudioOutputService.currentRoute();
    if (!mounted || r == _route) return;
    setState(() => _route = r);
  }

  Future<void> _openPicker() async {
    HapticService.light();
    await showAudioOutputSheet(context);
    // Picking inside the sheet, or in the system dialog it links to, can both
    // change where audio is going, so re-read rather than assume.
    _refresh();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.desktop) {
      return _DesktopTopAction(
        icon: AudioOutputService.iconFor(_route),
        iconSize: 20,
        tooltip: 'Audio output',
        onTap: _openPicker,
      );
    }
    return AuvyBounce(
      onTap: _openPicker,
      child: Padding(
        padding: const EdgeInsets.all(8.0),
        child: Icon(AudioOutputService.iconFor(_route),
            color: Colors.white70, size: 24),
      ),
    );
  }
}

/// Sleek translucent desktop top-bar icon button used inside [PlayerPage] on
/// macOS & Windows: crisp hover pill, hairline border, and keyboard-hint tooltip.
class _DesktopTopAction extends StatelessWidget {
  const _DesktopTopAction({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.iconSize = 20,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        child: AuvyBounce(
          onTap: onTap,
          child: DesktopHover(
            builder: (context, hovered) => AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              width: 38,
              height: 38,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: hovered ? 0.14 : 0.06),
                borderRadius: BorderRadius.circular(19),
                border: Border.all(
                  color: Colors.white.withValues(alpha: hovered ? 0.18 : 0.08),
                  width: 1,
                ),
              ),
              child: Icon(
                icon,
                size: iconSize,
                color: hovered ? Colors.white : Colors.white.withValues(alpha: 0.80),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Clickable title/artist text on [PlayerPage] that shows a pointer cursor and
/// subtle underline on desktop hover, while staying a plain GestureDetector on phones.
class _PlayerHoverLink extends StatefulWidget {
  const _PlayerHoverLink({
    required this.enabled,
    required this.onTap,
    required this.builder,
  });

  final bool enabled;
  final VoidCallback onTap;
  final Widget Function(bool hovered) builder;

  @override
  State<_PlayerHoverLink> createState() => _PlayerHoverLinkState();
}

class _PlayerHoverLinkState extends State<_PlayerHoverLink> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) {
      return GestureDetector(onTap: widget.onTap, child: widget.builder(false));
    }
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: widget.builder(_hovered),
      ),
    );
  }
}

/// Compact desktop-only volume bar below Flow's action row on [PlayerPage]:
/// lets listeners mute, drag, or mouse-wheel volume without closing the player.
class _DesktopPlayerVolume extends ConsumerWidget {
  const _DesktopPlayerVolume({required this.accent});

  final Color accent;
  static double _beforeMute = 0.6;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final volume = ref.watch(playerProvider.select((p) => p.volume)).clamp(0.0, 1.0);
    final notifier = ref.read(playerProvider.notifier);
    final percent = '${(volume * 100).round()}%';
    void setVol(double v) => notifier.setVolume(v.clamp(0.0, 1.0));

    return Listener(
      onPointerSignal: (event) {
        if (event is PointerScrollEvent) {
          setVol(volume + (event.scrollDelta.dy < 0 ? 0.05 : -0.05));
        }
      },
      child: Container(
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: Colors.white.withValues(alpha: 0.07), width: 1),
        ),
        child: Row(
          children: [
            Tooltip(
              message: volume <= 0 ? 'Unmute' : 'Mute ($percent)',
              child: DesktopHover(
                builder: (context, hovered) => GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    if (volume > 0) {
                      _beforeMute = volume;
                      setVol(0);
                    } else {
                      setVol(_beforeMute > 0 ? _beforeMute : 0.6);
                    }
                  },
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(
                      volume <= 0
                          ? Icons.volume_off_rounded
                          : volume < 0.5
                              ? Icons.volume_down_rounded
                              : Icons.volume_up_rounded,
                      size: 18,
                      color: hovered ? Colors.white : Colors.white.withValues(alpha: 0.78),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              // Hovered: the level a click sets (see SeekHover).
              child: SeekHover.level(
                color: accent,
                inset: 8,
                level: (f) => '${(f * 100).round()}%',
                child: DesktopGlassSlider(
                  activeTrackColor: accent.withValues(alpha: 0.90),
                  inactiveTrackColor: Colors.white.withValues(alpha: 0.16),
                  accentColor: accent,
                  baseTrackHeight: 4.0,
                  thumbScale: 0.90,
                  showValueIndicator: ShowValueIndicator.never,
                  child: Slider(
                    value: volume,
                    semanticFormatterCallback: (v) =>
                        'Volume ${(v * 100).round()}%',
                    onChanged: setVol,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            SizedBox(
              width: 42,
              child: Text(
                percent,
                maxLines: 1,
                softWrap: false,
                textAlign: TextAlign.right,
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.68),
                  fontSize: 11.5,
                  fontWeight: FontWeight.w500,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LiveSessionDot extends StatefulWidget {
  final Color color;
  const _LiveSessionDot({required this.color});

  @override
  State<_LiveSessionDot> createState() => _LiveSessionDotState();
}

class _LiveSessionDotState extends State<_LiveSessionDot>
    with VisibleClockHold {
  @override
  void acquireClock() => _PulseClock.instance.acquire();
  @override
  void releaseClock() => _PulseClock.instance.release();

  @override
  void initState() {
    super.initState();
    wantClock(true);
  }

  @override
  Widget build(BuildContext context) {
    // FadeTransition inside a RepaintBoundary, so the pulse runs on the
    // compositor (layer opacity) and repaints nothing. Animating the boxShadow
    // blur instead would repaint the whole player page every frame. Stepped by
    // the shared pulse clock, not a ticker (see _PulseClock).
    return RepaintBoundary(
      child: ValueListenableBuilder<double>(
        valueListenable: _PulseClock.instance.opacity,
        builder: (context, v, child) => Opacity(opacity: v, child: child),
        child: Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: widget.color,
            boxShadow: [
              BoxShadow(
                color: widget.color.withOpacity(0.6),
                blurRadius: 8,
                spreadRadius: 1.5,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LivePulseDotState extends State<_LivePulseDot>
    with VisibleClockHold {
  @override
  void acquireClock() => _PulseClock.instance.acquire();
  @override
  void releaseClock() => _PulseClock.instance.release();

  @override
  void initState() {
    super.initState();
    wantClock(true);
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: ValueListenableBuilder<double>(
        valueListenable: _PulseClock.instance.opacity,
        builder: (context, v, child) => Opacity(opacity: v, child: child),
        child: Container(
          width: 9,
          height: 9,
          decoration: const BoxDecoration(
            shape: BoxShape.circle,
            color: Colors.redAccent,
            boxShadow: [
              BoxShadow(
                color: Color(0x99FF5252),
                blurRadius: 8,
                spreadRadius: 1.5,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
/// The clock behind the live dots (Listen Together's and live radio's): the
/// same 1.2 s ease-in-out pulse between 45% and 100%, stepped every 80 ms on a
/// timer instead of on every screen refresh.
///
/// As a repeating AnimationController each dot asked for a frame on every
/// vsync for as long as the session or station lasted, ~120 a second, and on
/// Android every frame redraws the whole player page (blurred lyric lines
/// included): measured at 107-115% of a core and ~118 frames a second on
/// Android as a Listen Together guest, ~121 on an iOS host. A
/// dot this small looks the same at 12.5 steps a second. Shared, so two dots
/// step together, and stopped while the app isn't in the foreground.
class _PulseClock with WidgetsBindingObserver {
  _PulseClock._();
  static final _PulseClock instance = _PulseClock._();

  static const Duration _step = Duration(milliseconds: 80);
  static const int _stepsPerHalf = 8; // 8 × 80 ms ≈ the old 600 ms half cycle

  final ValueNotifier<double> opacity = ValueNotifier<double>(1.0);
  Timer? _timer;
  int _tick = 0;
  int _users = 0;
  bool _observing = false;
  bool _foreground = true;

  void acquire() {
    _users++;
    if (!_observing) {
      _observing = true;
      WidgetsBinding.instance.addObserver(this);
      final s = WidgetsBinding.instance.lifecycleState;
      _foreground = s == null || s == AppLifecycleState.resumed;
    }
    _sync();
  }

  void release() {
    if (_users > 0) _users--;
    _sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _sync();
  }

  void _sync() {
    final want = _users > 0 && _foreground;
    if (want && _timer == null) {
      _timer = Timer.periodic(_step, (_) {
        _tick++;
        const span = _stepsPerHalf * 2;
        final p = _tick % span;
        final t = (p < _stepsPerHalf ? p : span - p) / _stepsPerHalf;
        opacity.value = 0.45 + 0.55 * Curves.easeInOut.transform(t);
      });
    } else if (!want && _timer != null) {
      _timer!.cancel();
      _timer = null;
    }
  }

  @visibleForTesting
  static bool get running => instance._timer != null;
}

/// Test access to the live dots' shared clock.
@visibleForTesting
bool get livePulseClockRunning => _PulseClock.running;

/// The quiet "you can swipe this" hint above the artwork: legible but not a button
/// (a 16 px chevron at 55% white with the word LYRICS, no background, since tapping
/// does nothing). Fades out once lyrics are showing.
class _LyricsSwipeHint extends StatefulWidget {
  final bool showing;
  final bool isRadio;
  const _LyricsSwipeHint({required this.showing, this.isRadio = false});

  @override
  State<_LyricsSwipeHint> createState() => _LyricsSwipeHintState();
}

class _LyricsSwipeHintState extends State<_LyricsSwipeHint>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c;

  @override
  void initState() {
    super.initState();
    _c = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1900),
    );
    if (!widget.showing) _play();
  }

  /// Which run of [_play] is current, so a finished old run doesn't act.
  int _run = 0;

  /// A few drifts, then rest in view at mid-cycle (fully visible). Looping forever
  /// would keep the player drawing at the display's full rate for as long as it is
  /// open (120 fps, about a CPU core on a 120 Hz Android phone).
  void _play() {
    final run = ++_run;
    // NOT reverse: the drift is one-directional now — see the builder.
    _c.repeat(count: 3).whenCompleteOrCancel(() {
      if (!mounted || run != _run || widget.showing) return;
      _c.value = 0;
      _c.animateTo(0.5, duration: const Duration(milliseconds: 950));
    });
  }

  @override
  void didUpdateWidget(covariant _LyricsSwipeHint oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.showing != oldWidget.showing) {
      if (widget.showing) {
        _c.stop();
      } else {
        _play();
      }
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: AnimatedOpacity(
        opacity: widget.showing ? 0.0 : 1.0,
        duration: const Duration(milliseconds: 260),
        child: RepaintBoundary(
          child: Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 2),
            child: AnimatedBuilder(
            animation: _c,
            builder: (context, _) {
              // One arrow, drifting left, the direction that opens lyrics (see _handleFlip). The
              // cycle doesn't reverse; it fades in and out at the ends.
              final t = _c.value;
              final slide = -7.0 * Curves.easeInOut.transform(t);
              const edge = 0.25;
              final fade = t < edge
                  ? t / edge
                  : (t > 1 - edge ? (1 - t) / edge : 1.0);
              return Opacity(
                opacity: fade,
                child: Transform.translate(
                  offset: Offset(3.5 + slide, 0),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.chevron_left_rounded,
                          size: 16, color: Colors.white.withOpacity(0.55)),
                      const SizedBox(width: 6),
                      if (widget.isRadio) ...[
                        Icon(Icons.schedule_rounded,
                            size: 12, color: Colors.white.withOpacity(0.65)),
                        const SizedBox(width: 4),
                      ],
                      Text(
                        widget.isRadio ? 'Schedule' : 'Lyrics',
                        style: AuvyTokens.caption.copyWith(
                          color: AuvyTokens.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
      ),
    );
  }
}

/// The player's links: the title opens what the track belongs to, an artist
/// name opens the artist. The player lives on the root navigator, so each one
/// closes it first and opens the page on the active tab. The computer layout's
/// now-playing view uses the same links.
class PlayerLinks {
  PlayerLinks._();

  /// Safely closes the player / lyrics host before opening a detail page on
  /// the active tab. On desktop, embedded center-pane overlays live directly
  /// inside MainLayout (on the root Navigator), so calling raw
  /// `Navigator.pop(context)` would pop MainLayout itself and leave a blank
  /// background!
  static void _dismissHost(BuildContext context) {
    if (DesktopShell.computer(context) &&
        desktopCenterOverlay.value != DesktopCenterOverlay.none) {
      closeDesktopPlayerAndLyrics();
      return;
    }
    final nav = Navigator.of(context);
    if (nav.canPop()) nav.pop();
  }

  /// The title: the episode's show, the stations browser, the book, or the
  /// album.
  static void openTitle(BuildContext context, WidgetRef ref, Song song) {
    final bool isPodcast = song.mediaKind == MediaKind.podcast;
    final bool isRadio = song.mediaKind == MediaKind.liveStream;
    if (isPodcast) {
      // Episode title → the show page (episode list, notes and
      // listening progress), not a meaningless album page for a
      // fake "Podcast" album.
      openShow(context, ref, song);
      return;
    }
    if (isRadio) {
      // Station name → back to the stations browser.
      _dismissHost(context);
      AppNavigation.pushOnActiveTab(const RadioPage(),
          name: AppNavigation.radioTag);
      return;
    }
    if (song.mediaKind == MediaKind.audiobook) {
      // Chapter title → its book's page, not an album page for
      // the audiobook marker.
      _dismissHost(context);
      openAudiobookOfSong(ref, song);
      return;
    }
    _dismissHost(context); // 1. Close the PlayerPage / desktop center overlay
    final album = Album(
      id: song.albumId.isNotEmpty ? song.albumId : song.id,
      title: song.albumTitle.isNotEmpty ? song.albumTitle : song.title,
      image: song.image,
      releaseDate: song.releaseDate.isNotEmpty ? song.releaseDate : 'Unknown Date',
      recordType: 'album'
    );
    AppNavigation.pushOnActiveTab(
      AlbumPage(album: album, artistName: song.artist, fallbackTrack: song),
      name: AppNavigation.albumTag(album),
    );
  }

  /// Podcast title tap: open the SHOW PAGE for the episode that is playing, so
  /// the listener can read the notes, see how far into each episode they got, and
  /// pick another one.
  /// The show comes from the feed URL the episode carries (no request), or for an
  /// older episode, a small name search (see showForEpisodeSong).
  static Future<void> openShow(BuildContext context, WidgetRef ref, Song episode) async {
    final show = await showForEpisodeSong(episode);
    if (!context.mounted || show == null) return;
    // The player lives on the ROOT navigator (or desktop center stage), so
    // route onto the active tab and close the player — otherwise the show page
    // would open UNDER it.
    _dismissHost(context);
    openPodcastShow(context, show, ref.read(themeProvider), fromRootRoute: true);
  }

  /// Navigate to a specific artist. Uses the artist's channel/browse id when
  /// known (resolves directly, no search); otherwise searches by name.
  static Future<void> openArtist(
      BuildContext context, WidgetRef ref, String name, String id) async {
    HapticService.light();
    // Podcast show / radio station names have no artist page — route to the
    // matching hub instead of searching YT Music for a nonsense "artist".
    final current = ref.read(playerProvider).currentSong;
    final kind = current?.mediaKind;
    // Each browse hub owns its kind of media, so the title returns to the one this
    // came from (see media_kind.dart).
    if (kind == MediaKind.podcast ||
        kind == MediaKind.liveStream ||
        kind == MediaKind.audiobook) {
      _dismissHost(context);
      AppNavigation.pushOnActiveTab(
        kind == MediaKind.podcast
            ? const PodcastPage()
            : kind == MediaKind.audiobook
                ? const AudiobooksPage()
                : const RadioPage(),
        name: kind == MediaKind.podcast
            ? AppNavigation.podcastTag
            : kind == MediaKind.audiobook
                ? AppNavigation.audiobooksTag
                : AppNavigation.radioTag,
      );
      return;
    }
    if (id.startsWith('UC')) {
      final pseudo = Song(id: id, title: name, artist: name, image: '');
      if (context.mounted) {
        _dismissHost(context);
        AppNavigation.pushOnActiveTab(ArtistPage(artist: pseudo),
            name: AppNavigation.artistTag(pseudo));
      }
      return;
    }
    // No linked channel id on the track → resolve the SPECIFIC artist behind
    // THIS song (its title + name) so the right one opens when several artists
    // share a name (e.g. two "Xenia"s), instead of trusting the first name hit.
    final svc = ref.read(searchServiceProvider);
    final resolvedId =
        await svc.resolveArtistIdForTrack(current?.title ?? '', name);
    if (resolvedId != null && resolvedId.startsWith('UC') && context.mounted) {
      final pseudo = Song(id: resolvedId, title: name, artist: name, image: '');
      _dismissHost(context);
      AppNavigation.pushOnActiveTab(ArtistPage(artist: pseudo),
          name: AppNavigation.artistTag(pseudo));
      return;
    }
    final results = await svc.search(name, 'artist');
    // Identity, not ranking. See SearchService.artistNameMatches. The top hit
    // for a name is regularly a tribute act or a bigger artist with a similar
    // name, and opening their page from "View artist" is silently wrong.
    final match = SearchService.pickArtistMatch(results, name, (s) => s.title);
    if (match != null && context.mounted) {
      _dismissHost(context);
      AppNavigation.pushOnActiveTab(ArtistPage(artist: match),
          name: AppNavigation.artistTag(match));
    }
  }
}

/// Opens Flow's full lyrics view (see the player's lyrics page).
void openFlowLyrics(BuildContext context) => _PlayerPageState.openFlowLyrics(context);

/// Darkens [child] while [darken], and draws it plainly otherwise: a
/// ColorFiltered, even a no-op one, renders its child offscreen on every frame.
class _DarkenWhile extends StatelessWidget {
  const _DarkenWhile({required this.darken, required this.child});
  final bool darken;
  final Widget child;

  @override
  Widget build(BuildContext context) => darken
      ? ColorFiltered(
          colorFilter: ColorFilter.mode(Colors.black.withValues(alpha: 0.5), BlendMode.darken),
          child: child)
      : child;
}

/// A blurred cover drawn once and then reused as an image.
///
/// Impeller keeps no raster cache, so a RepaintBoundary around an
/// ImageFiltered blur does not keep the result: a live full-screen blur runs
/// again on every frame the player sheet moves, which is enough on its own to
/// miss a 120 Hz frame. A snapshot is taken again only when the blurred
/// subtree itself repaints (a new cover arriving), never because the sheet
/// around it moves.
class _BakedBlur extends StatefulWidget {
  const _BakedBlur({
    super.key,
    required this.path,
    required this.sigma,
    required this.zoom,
    required this.decodeWidth,
  });
  final String path;
  final double sigma;

  /// How far the cover is enlarged, pushing the blur's soft edge off screen.
  final double zoom;
  final int decodeWidth;

  /// The blur is drawn at this fraction of the screen's size and enlarged:
  /// a blur loses nothing, and the one-off capture costs a sixteenth.
  static const double _scale = 4;

  @override
  State<_BakedBlur> createState() => _BakedBlurState();
}

class _BakedBlurState extends State<_BakedBlur> {
  // Starts disabled so frame 1's dark placeholder is never frozen into the
  // snapshot; turned on once AuvyImage paints real decoded pixels.
  final _controller = SnapshotController(allowSnapshotting: false);

  /// Freezes the blur even when the cover never paints (no cover, a missing
  /// file, a failed load). Waiting for a cover that never comes left the blur
  /// live, and the whole player redrew it on every frame the queue sheet moved:
  /// 50 to 200 ms a frame on a Galaxy S24+. A cover that arrives later still
  /// replaces the snapshot (see [_onCoverReady]).
  Timer? _fallback;

  @override
  void initState() {
    super.initState();
    _armFallback();
  }

  void _armFallback() {
    _fallback?.cancel();
    _fallback = Timer(const Duration(milliseconds: 1500), () {
      if (mounted && !_controller.allowSnapshotting) {
        _controller.allowSnapshotting = true;
      }
    });
  }

  @override
  void didUpdateWidget(covariant _BakedBlur oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path ||
        oldWidget.sigma != widget.sigma ||
        oldWidget.zoom != widget.zoom ||
        oldWidget.decodeWidth != widget.decodeWidth) {
      _controller.allowSnapshotting = false;
      _controller.clear();
      _armFallback();
    }
  }

  void _onCoverReady() {
    if (!mounted) return;
    _fallback?.cancel();
    _controller.clear();
    _controller.allowSnapshotting = true;
  }

  @override
  void dispose() {
    _fallback?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Nothing to blur: a blurred placeholder is a flat tone, and the page's
    // own background is already behind this.
    if (widget.path.trim().isEmpty) return const SizedBox.expand();
    const k = _BakedBlur._scale;
    return ClipRect(
      child: LayoutBuilder(builder: (context, c) {
        return Align(
          alignment: Alignment.topLeft,
          child: Transform.scale(
            scale: k,
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: c.maxWidth / k,
              height: c.maxHeight / k,
              child: SnapshotWidget(
                controller: _controller,
                // Permissive: a child that can't be captured is drawn live
                // instead of throwing.
                mode: SnapshotMode.permissive,
                child: ClipRect(
                  child: Transform.scale(
                    scale: widget.zoom,
                    child: ImageFiltered(
                      imageFilter: ImageFilter.blur(
                          sigmaX: widget.sigma / k,
                          sigmaY: widget.sigma / k,
                          tileMode: TileMode.clamp),
                      child: AuvyImage(
                        path: widget.path,
                        fit: BoxFit.cover,
                        width: double.infinity,
                        height: double.infinity,
                        decodeWidth: widget.decodeWidth,
                        onImagePainted: _onCoverReady,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      }),
    );
  }
}
