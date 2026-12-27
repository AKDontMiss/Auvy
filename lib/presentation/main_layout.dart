import 'dart:async';
import 'dart:io' show Platform;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:auvy/presentation/widgets/permission_guide.dart';
import 'package:auvy/presentation/widgets/undo_toast.dart';
import 'package:auvy/providers/download_provider.dart'; 
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/gestures.dart' show kBackMouseButton;
import 'package:flutter/material.dart';
import 'package:auvy/presentation/desktop/desktop_popup.dart';
import 'package:auvy/presentation/desktop/flow_desktop.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:auvy/providers/account_provider.dart';
import 'package:auvy/services/cloud_sync_service.dart';
import 'package:auvy/logic/session_cookie_manager.dart';
import 'package:auvy/presentation/pages/login_gate_page.dart';
import 'package:auvy/services/http_pool.dart';
import 'package:auvy/providers/connectivity_provider.dart';
import 'package:auvy/providers/data_usage_provider.dart';
import 'package:auvy/presentation/widgets/dynamic_background.dart';
import 'package:auvy/presentation/widgets/flow_motion.dart';
import 'package:auvy/services/audio_capture_service.dart';
import 'package:auvy/services/song_recognition_service.dart';
import 'package:auvy/presentation/widgets/song_recognition_sheet.dart';
import 'package:auvy/presentation/widgets/content_menus.dart';
import 'package:auvy/presentation/widgets/connection_banner.dart';
import 'package:auvy/presentation/pages/album_page.dart';
import 'package:auvy/presentation/pages/playlist_page.dart';
import 'package:auvy/presentation/pages/artist_page.dart';
import 'package:auvy/presentation/pages/podcast_page.dart' show PodcastShowPage;
import 'package:auvy/presentation/pages/audiobooks_page.dart' show AudiobookDetailPage;
import 'package:auvy/core/desktop/desktop_platform.dart';
import 'package:auvy/providers/search_provider.dart';
import 'package:flutter/services.dart';
import 'package:audio_service/audio_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/providers/player_provider.dart';
import 'package:auvy/providers/listen_together_provider.dart'
    show listenTogetherProvider, LtRole;
import 'package:auvy/services/performance_monitor.dart';
import 'package:auvy/core/native_audio_engine.dart'
    show NativeAudioEngine; 
import 'package:auvy/presentation/pages/home_page.dart';
import 'package:auvy/presentation/pages/library_page.dart';
import 'package:auvy/presentation/pages/player_page.dart';
import 'package:auvy/presentation/pages/search_page.dart';
import 'package:auvy/presentation/widgets/auvy_nav_bar.dart';
import 'package:auvy/presentation/widgets/coach_marks.dart';
import 'package:auvy/presentation/tutorial_tour.dart';
import 'package:auvy/presentation/widgets/mini_player.dart';
import 'package:auvy/presentation/widgets/animated_toast.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/providers/scroll_control_provider.dart';
import 'package:auvy/services/haptic_service.dart';
import 'package:auvy/providers/library_provider.dart';
import 'package:auvy/providers/signing_reminder_provider.dart';
import 'package:auvy/providers/whats_new_provider.dart';
import 'package:auvy/providers/audiobook_provider.dart';
import 'package:auvy/presentation/pages/whats_new_page.dart';
import 'package:auvy/services/listening_policy.dart';
import 'package:auvy/services/alarm_service.dart';
import 'package:auvy/providers/intelligence_provider.dart';
import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/core/app_navigation.dart';
import 'package:auvy/logic/music_link.dart';
import 'package:auvy/presentation/widgets/open_link_sheet.dart';
import 'package:auvy/services/app_commands.dart';
import 'package:auvy/presentation/desktop/desktop_shell.dart';
import 'package:auvy/logic/audio_cache_manager.dart';
import 'package:auvy/services/recognition_history.dart';
import 'package:auvy/services/updater_service.dart';
import 'package:auvy/presentation/theme/auvy_tokens.dart';

class MainLayout extends ConsumerStatefulWidget {
  const MainLayout({super.key});

  static GlobalKey<NavigatorState>? activeTabNavigator;

  // Page transition: Flow's (see [FlowPageMotion]). The new page fades in and
  // slides the last 6 % in from the right on a no-bounce spring; the covered
  // page fades out. A pop runs the reverse.
  //
  // Every page gets an opaque floor of the page colour, so the route is opaque:
  // once a push settles, the pages underneath stop painting.
  static Route<T> smoothRoute<T>(Widget page, {String? name, bool opaque = true}) {
    return PageRouteBuilder<T>(
      // The page rides along as the arguments, so a navigator observer can
      // tell what kind of page a route holds (see _SameKindReplaces).
      settings: RouteSettings(name: name, arguments: _RoutePage(page)),
      // Opaque: FlowPageMotion paints the page colour under every page.
      opaque: opaque,
      pageBuilder: (context, animation, secondaryAnimation) => _RootEdgeSwipeBack(child: page),
      transitionDuration: FlowMotion.duration,
      reverseTransitionDuration: FlowMotion.duration,
      transitionsBuilder: (context, animation, secondaryAnimation, child) =>
          FlowPageMotion(
        animation: animation,
        secondaryAnimation: secondaryAnimation,
        child: child,
      ),
    );
  }

  @override
  ConsumerState<MainLayout> createState() => _MainLayoutState();
}

class _MainLayoutState extends ConsumerState<MainLayout>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  // Which tab the app opens on.
  //
  // This initializer is a BEST GUESS, not the truth: `_initBackgroundServices()`
  // (which calls `ListeningPolicy.reloadFrom`) runs AFTER `runApp`, so on a fast
  // boot this can be read before prefs have loaded and fall back to Home. The
  // authoritative apply happens in initState. See `_applyDefaultTab`.
  int _selectedIndex = ListeningPolicy.defaultOpenTab;

  /// How far the tab bar has slid down out of sight, in pixels (0 shown).
  /// It follows the page's scroll as Flow's does (Material's "exit always"
  /// bottom bar): down and out with the content while scrolling down, back up
  /// on the way up, settling shown or hidden when the scroll stops. The pages
  /// never resize for it (the bar slides over them), so a scroll never lays a
  /// page out again. The mini player moves with it.
  late final AnimationController _nav = AnimationController.unbounded(vsync: this);

  /// How far the bar can travel: its own height and the system inset.
  double _navTravel = 64;

  bool _onScroll(ScrollNotification n) {
    if (n.metrics.axis != Axis.vertical || DesktopShell.computer(context)) return false;
    if (n is ScrollUpdateNotification) {
      final delta = n.scrollDelta ?? 0;
      final m = n.metrics;
      // Back at the top: the bar is always shown there.
      if (m.pixels <= m.minScrollExtent) {
        _showNav();
        return false;
      }
      // A bounce past either end moves nothing.
      if (m.pixels > m.maxScrollExtent) return false;
      if (delta != 0) {
        if (_nav.isAnimating) _nav.stop();
        _nav.value = (_nav.value + delta).clamp(0.0, _navTravel);
      }
    } else if (n is ScrollEndNotification) {
      // Settle the nearer way, as Material's snap does.
      final v = _nav.value;
      if (v > 0 && v < _navTravel) {
        _nav.animateTo(v > _navTravel / 2 ? _navTravel : 0,
            duration: const Duration(milliseconds: 220), curve: Curves.easeOutCubic);
      }
    }
    return false;
  }

  /// The bar back in full: at the top of a page, on a tab tap, when a page
  /// opens or closes (Flow brings it back on every route change).
  void _showNav() {
    if (_nav.value == 0 && !_nav.isAnimating) return;
    _nav.animateTo(0, duration: const Duration(milliseconds: 260), curve: Curves.easeOutCubic);
  }

  /// Set once the user taps a tab themselves, so a late-arriving preference can
  /// never yank them off the tab they just chose.
  bool _userChoseTab = false;
  DateTime? _lastPressedAt;
  StreamSubscription? _notificationSubscription;
  Timer? _desktopUpdateTimer;
  ProviderSubscription<bool>? _desktopPlayPauseSub;
  bool _desktopUpdateDeferred = false;

  // One navigator key per tab, so each tab keeps its own history.
  final Map<int, GlobalKey<NavigatorState>> _navigatorKeys = {
    0: GlobalKey<NavigatorState>(),
    1: GlobalKey<NavigatorState>(),
    2: GlobalKey<NavigatorState>(),
  };

  /// Starts the walkthrough if something has armed it. Called only from
  /// [CoachTour.armedSignal] (Settings → "Play tutorial"); it never starts by itself.
  void _maybeStartTour() {
    if (!mounted || !CoachTour.armed || CoachTour.isRunning) return;
    CoachTour.armed = false;
    startAuvyTour(
      context,
      accent: ref.read(themeProvider),
      // Which tab is showing is this widget's own state to change.
      onTab: (i) {
        if (mounted) setState(() => _selectedIndex = i);
      },
      // Whether the player lessons can run, decided here: with nothing playing there's
      // no mini-player or player page, so those steps are left out.
      canOpenPlayer: ref.read(playerProvider).currentSong != null,
      openPlayer: () async {
        if (!mounted) return;
        if (ref.read(playerProvider).currentSong == null) return;
        _navigateToPlayer();
      },
      // The counterpart of openPlayer: `onEnter` runs in both directions, so steps that
      // need the player closed call this (otherwise stepping back out of the player
      // steps would spotlight a mini-player hidden behind the player page). A no-op when
      // the player isn't open, so every pre-player step can declare it.
      closePlayer: () async {
        if (!mounted || !AppNavigation.isPlayerOpen) return;
        AppNavigation.closePlayer(context);
        // Let the route / center-stage transition settle before measuring the
        // mini player underneath.
        await Future<void>.delayed(const Duration(milliseconds: 280));
      },
    );
  }

  @override
  void initState() {
    super.initState();
    // Track tap/click coordinates globally across phones and computers so
    // anchored popovers expand smoothly out of the icon that opened them.
    DesktopPointer.listen();
    WidgetsBinding.instance.addObserver(this);
    if (DesktopPlatform.isComputer) {
      DesktopPlatform.beforeExit
        ..remove(_saveBeforeExit)
        ..add(_saveBeforeExit);
      // Users often leave Auvy open in the macOS Dock or Windows tray for days
      // without quitting; check periodically and on resume when idle/paused so
      // silent auto-updates still land without cutting off active playback.
      _desktopUpdateTimer = Timer.periodic(
        UpdaterService.desktopAutoRecheckGap,
        (_) => unawaited(_maybeAutoUpdateDesktop()),
      );
      _desktopPlayPauseSub = ref.listenManual<bool>(
        playerProvider.select((p) => p.isPlaying),
        (prev, next) {
          if (prev == true && !next && _desktopUpdateDeferred) {
            _desktopUpdateDeferred = false;
            unawaited(_maybeAutoUpdateDesktop());
          }
        },
      );
    }
    CoachTour.armedSignal.addListener(_maybeStartTour);
    accessRevokedProvider.addListener(_onRevokedSignal);
    // Tells the performance sampler what the app was doing: without it, screen-off
    // streaming and genuine idle look the same (no frames) but differ hugely in CPU.
    // See PerformanceMonitor.contextProbe. Registered here because this shell outlives
    // every page; cheap (three in-memory reads every 30 s, only when sampling is on).
    PerformanceMonitor.instance.contextProbe = _describeForPerf;
    PerformanceMonitor.instance.whereProbe = _whereForPerf;
    _applyDefaultTab();
    _notificationSubscription = AudioService.notificationClicked.listen((clicked) {
      if (clicked) {
        final playerState = ref.read(playerProvider);
        if (playerState.currentSong != null) {
          _navigateToPlayer();
        }
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // No tutorial on the first frame; _maybeStartTour is only wired to
      // CoachTour.armedSignal.

      final dataTracker = ref.read(dataUsageProvider.notifier);
      HttpPool().attachDataTracker(dataTracker);
      // Library's reload hook lives here rather than in library_page (which has
      // no initState). Home registers its own. Search is deliberately absent —
      // "reload" is meaningless for results that depend on a typed query.
      ref.read(tabReloadControlProvider.notifier).update((m) => {
            ...m,
            2: () async {
              final lib = ref.read(libraryProvider.notifier);
              await lib.reloadFromStorage();
              lib.forceRefreshAllFolders();
            },
          });
      // Keep tomorrow's wake-up alarm track pre-cached on disk. The ringing
      // lock-screen UI runs independently in standalone AlarmActivity, so
      // opening Auvy manually never pushes an alarm popup over the main app.
      _refreshAlarmTrack();
      // Answer tile captures the moment they land, rather than when the user next
      // opens the app. See _handlePendingCapture.
      AudioCaptureService.listenForPendingCaptures();
      // The same serialised entry point as mount and resume, so the three callers can't
      // race.
      AudioCaptureService.onPendingReady = _maybeIdentifyPendingCapture;
      // At mount as well as on resume: a cold start delivers no "resumed" event (Flutter
      // reports changes, not the initial state), and tapping a "found" notification is
      // now always a cold start. `consumeFoundTap` is read-and-clear natively, so mount
      // and resume can't both navigate.
      _maybeOpenFoundAlbum();
      _maybeIdentifyPendingCapture();
      // The access check at mount too, for the same reason: a blocked account restarting
      // the app would otherwise never be checked. Forced past the throttle, which exists
      // to limit mid-session checks, not the launch check.
      _maybeEjectIfRevoked(force: true);
      // Android: the first download asks where downloads may go, with a word
      // on why, rather than a bare prompt at launch. Only with Auvy on screen.
      AudioCacheManager.askMusicFolderAccess = () async {
        final ctx = AppNavigation.rootKey.currentContext;
        if (ctx == null ||
            WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
          return null;
        }
        return PermissionGuide.ensure(
          ctx,
          AuvyPermission.musicFiles,
          why: 'save downloads in your Music folder, where your file manager and '
              'other music apps can find them. Without it they stay inside Auvy',
          accent: ref.read(themeProvider),
        );
      };
      // iOS: when the sideload signature runs out, and the reminders before it.
      ref.read(signingReminderProvider.notifier).refresh().then((_) => _maybeOfferSigningReminders());
      // What's New: a notification tap opens the page; checks start a little
      // after launch so they never compete with the first screen.
      CloudSyncService.onHeld = _onBackupHeld;
      // Links shared into Auvy and "open Search" from the icon's shortcuts.
      AppCommands.attachScreen(_runScreenCommand);
      _maybeOfferCopiedLink();
      WhatsNewNotifier.attachChannel();
      WhatsNewNotifier.onOpenRequested = _maybeOpenWhatsNew;
      _maybeOpenWhatsNew();
      final whatsNew = ref.read(whatsNewProvider.notifier)..start();
      // Created now so it follows the player from the start: a chapter resumed
      // from the queue moves its book's bookmark without the page being opened.
      ref.read(audiobookLibraryProvider.notifier);
      Future.delayed(const Duration(seconds: 45), () {
        if (mounted) whatsNew.maybeCheck();
      });
    });
  }

  /// What leaving the app saves (see the paused branch), for a quit that
  /// never reports leaving (DesktopPlatform.beforeExit).
  Future<void> _saveBeforeExit() async {
    if (!mounted) return;
    await Future.wait([
      ref.read(playerProvider.notifier).persistPositionNow(),
      ref.read(libraryProvider.notifier).flushPendingLibrarySave(),
      ref.read(intelligenceProvider.notifier).flushPendingSave(),
    ]);
  }

  @override
  void dispose() {
    _desktopUpdateTimer?.cancel();
    _desktopPlayPauseSub?.close();
    DesktopPlatform.beforeExit.remove(_saveBeforeExit);
    _nav.dispose();
    WidgetsBinding.instance.removeObserver(this);
    // Static callbacks, so they must not outlive this State.
    if (WhatsNewNotifier.onOpenRequested == _maybeOpenWhatsNew) {
      WhatsNewNotifier.onOpenRequested = null;
    }
    if (CloudSyncService.onHeld == _onBackupHeld) CloudSyncService.onHeld = null;
    if (AudioCaptureService.onPendingReady == _maybeIdentifyPendingCapture) {
      AudioCaptureService.onPendingReady = null;
    }
    CoachTour.dismiss();
    AppCommands.detachScreen(_runScreenCommand);
    CoachTour.armedSignal.removeListener(_maybeStartTour);
    accessRevokedProvider.removeListener(_onRevokedSignal);
    _notificationSubscription?.cancel();
    // The monitor is a singleton and outlives this State, so a probe left
    // behind would `ref.read` a disposed container on its next tick.
    PerformanceMonitor.instance.contextProbe = null;
    PerformanceMonitor.instance.whereProbe = null;
    super.dispose();
  }

  /// Last value of the paused-position counter, so the perf line can report a
  /// RATE. A cumulative total only says something happened at some point; a
  /// per-sample delta says whether it is still happening.
  int _lastPausedPosCount = 0;

  /// One line of "what was running", for the perf sampler.
  ///
  /// Deliberately terse and deliberately SILENT about anything inactive: a
  /// Listen Together field that says "none" on every line for two days is the
  /// same fault as a warning that fires on a normal event — it trains the
  /// reader to skip the column. What is absent is not happening.
  /// The screen showing, for PerformanceMonitor.whereProbe: a page over the
  /// tabs (the player, say) when there is one, else the tab and the page open
  /// in it.
  String _whereForPerf() {
    if (!mounted) return '?';
    String? top(NavigatorState? nav) {
      if (nav == null) return null;
      Route<dynamic>? route;
      nav.popUntil((r) {
        route = r;
        return true;
      });
      final r = route;
      if (r == null || r.isFirst) return null;
      final page = r.settings.arguments;
      if (page is _RoutePage) return page.page.runtimeType.toString();
      if (page is Widget) return page.runtimeType.toString();
      return r.settings.name ?? r.runtimeType.toString();
    }

    final over = top(Navigator.maybeOf(context, rootNavigator: true));
    if (over != null) return over;
    const tabs = ['home', 'search', 'library'];
    final tab = _selectedIndex < tabs.length ? tabs[_selectedIndex] : 'tab$_selectedIndex';
    final inTab = top(_navigatorKeys[_selectedIndex]?.currentState);
    return inTab == null ? tab : '$tab/$inTab';
  }

  String _describeForPerf() {
    final p = ref.read(playerProvider);
    final parts = <String>[];

    // The field the probe exists for. Checked most-specific first: a stalled track is
    // also `isPlaying`, and a loading one is more interesting than paused.
    if (p.currentSong == null) {
      parts.add('no track');
    } else if (p.isStalled) {
      parts.add('audio STALLED');
    } else if (p.isLoading) {
      parts.add('audio loading');
    } else if (p.isPlaying) {
      parts.add('audio PLAYING');
    } else {
      parts.add('audio paused');
    }

    // Queue depth, because an autoplay top-up that keeps re-running is a cost
    // that shows up as CPU with nothing else in the log to explain it.
    if (p.queue.isNotEmpty) parts.add('q${p.queue.length}');

    // Only while a session is live.
    final lt = ref.read(listenTogetherProvider);
    if (lt.role != LtRole.none) parts.add('lt ${lt.role.name}');

    // Only while a timer is set — it changes what "still playing at 3am" means.
    if (p.sleepTimerEndsAt != null) parts.add('sleep-timer set');
    if (p.sleepAtEndOfTrack) parts.add('sleep-at-track-end');

    // The position feed's drain detector, reported as a delta since the last sample.
    // A handful per interval is normal (a seek while paused, a duration resolving); a
    // steady ~60 per 30 s means the feed failed to stop.
    final pos = NativeAudioEngine.positionUpdatesWhilePaused;
    final delta = pos - _lastPausedPosCount;
    _lastPausedPosCount = pos;
    if (delta > 0) parts.add('pos-while-paused $delta');

    return parts.join(' · ');
  }

  DateTime? _backgroundedAt;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _keepKeyboardAcrossSwitch(state);
    // Re-check for a pending alarm on every resume: `onNewIntent` sets the native flag
    // when an alarm arrives while Auvy is already running in the background.
    // `consumePendingAlarm` is read-and-clear natively, so it can't fire twice.
    if (state == AppLifecycleState.resumed) {
      final bgAt = _backgroundedAt;
      _backgroundedAt = null;
      final idleDuration =
          bgAt == null ? Duration.zero : DateTime.now().difference(bgAt);
      // Settle OS connectivity immediately on wake/resume instead of waiting
      // up to 20s for a periodic recheck (and verify real DNS if the OS plugin
      // is stuck reporting `none` after sleep or VPN route changes).
      unawaited(ref.read(connectivityProvider.notifier).recheckNow());
      // After a multi-minute idle/sleep span, recycle stale keep-alive HTTP
      // sockets and (when paused) drop expired native stream caches so the
      // very first uncached play succeeds without needing an app relaunch.
      if (idleDuration >= const Duration(minutes: 2)) {
        HttpPool().resetConnections();
        if (!ref.read(playerProvider).isPlaying) {
          NativeAudioEngine.clearUrlCache();
        }
      }
      // Keep tomorrow's alarm audio on disk. Every resume, because there is no
      // background job to rely on and the alarm has to work on a morning the
      // user never opened the app the night before.
      _refreshAlarmTrack();
      _maybeIdentifyPendingCapture();
      _maybeOpenFoundAlbum();
      _maybeEjectIfRevoked();
      // A SideStore refresh re-signs the app with a new expiry.
      ref.read(signingReminderProvider.notifier).refresh();
      _maybeOpenWhatsNew();
      ref.read(whatsNewProvider.notifier)
        ..refreshPermission()
        ..maybeCheck();
      _catchUpWithOtherDevices();
      _maybeOfferCopiedLink();
      if (DesktopPlatform.isComputer) {
        unawaited(_maybeAutoUpdateDesktop());
      }
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        (DesktopPlatform.isComputer && state == AppLifecycleState.inactive)) {
      _backgroundedAt ??= DateTime.now();
      if (state != AppLifecycleState.inactive) {
        // The position is saved every 15-30 s while playing; leaving the app saves
        // it exactly, in case the system ends the process.
        ref.read(playerProvider.notifier).persistPositionNow();
        // Cache index writes are coalesced; put the latest on disk now.
        AudioCacheManager().flushIndex();
      }
    }
  }

  Future<void> _maybeAutoUpdateDesktop() async {
    if (!mounted || !DesktopPlatform.isComputer) return;
    if (ref.read(playerProvider).isPlaying) {
      _desktopUpdateDeferred = true;
      return;
    }
    _desktopUpdateDeferred = false;
    await UpdaterService.maybeCheckDesktopIdleUpdate(
      context,
      ref.read(themeProvider),
      isPlaying: () {
        if (!mounted) return true;
        final playing = ref.read(playerProvider).isPlaying;
        if (playing) _desktopUpdateDeferred = true;
        return playing;
      },
    );
  }


  /// Whether the keyboard was up, over a focused field, when the user left.
  bool _keyboardUpOnLeave = false;

  /// Leaving for another app and coming straight back left the field focused
  /// but the keyboard gone: Android hides it when the app goes to the
  /// background and Flutter does not ask for it again. Noted while still
  /// [AppLifecycleState.inactive] (the keyboard is still measured then) and
  /// shown again on return if the same field still has focus. Only on phones.
  void _keepKeyboardAcrossSwitch(AppLifecycleState state) {
    if (!(Platform.isAndroid || Platform.isIOS)) return;
    if (state == AppLifecycleState.inactive) {
      // inactive also comes on the way back; only the first one counts.
      if (_keyboardUpOnLeave) return;
      final view = WidgetsBinding.instance.platformDispatcher.views.firstOrNull;
      _keyboardUpOnLeave = DesktopShell.textFieldFocused() &&
          (view?.viewInsets.bottom ?? 0) > 0;
    } else if (state == AppLifecycleState.resumed) {
      if (!_keyboardUpOnLeave) return;
      _keyboardUpOnLeave = false;
      // After the window has focus again, or the request is dropped.
      Future.delayed(const Duration(milliseconds: 150), () {
        if (!mounted) return;
        final ctx = FocusManager.instance.primaryFocus?.context;
        if (ctx == null) return;
        final field = (ctx is StatefulElement && ctx.state is EditableTextState)
            ? ctx.state as EditableTextState
            : ctx.findAncestorStateOfType<EditableTextState>();
        field?.requestKeyboard();
      });
    }
  }

  /// Revocation mid-session: the approval check also runs on every resume
  /// (throttled), so an account blocked or put back in the queue doesn't keep using an
  /// open app for days. An account verdict (pending / blocked / closed) ends the
  /// session and returns to the sign-in page, which explains what happened.
  /// `unavailable` never ejects anyone: a Worker outage or dead network must not cost
  /// people their music.
  DateTime? _lastRevokeCheck;

  /// Fires the instant ANY code path sees a verdict, not only on resume —
  /// blocking someone mid-listen has to take effect while they are listening.
  void _onRevokedSignal() {
    final v = accessRevokedProvider.value;
    if (v == null || !mounted) return;
    // Consume it, or returning to the gate re-triggers this on every rebuild.
    accessRevokedProvider.value = null;
    _ejectTo(v.status, v.identity);
  }

  /// [force] skips the throttle. Used at launch, where the answer decides whether
  /// the app should be open at all — a recent check from the previous session is
  /// not evidence about this one.
  Future<void> _maybeEjectIfRevoked({bool force = false}) async {
    final now = DateTime.now();
    if (!force &&
        _lastRevokeCheck != null &&
        now.difference(_lastRevokeCheck!) < const Duration(minutes: 10)) {
      return;
    }
    _lastRevokeCheck = now;

    final notifier = ref.read(accountProvider.notifier);
    final access = await notifier.verifyAccess();
    if (!mounted) return;

    final revoked = access.status == 'pending' ||
        access.status == 'blocked' ||
        access.status == 'closed' ||
        access.status == 'device_revoked';
    if (!revoked) return;

    _ejectTo(access.status, access.identity);
  }

  /// Stop playback, drop the session, and replace the whole stack with the
  /// sign-in page carrying the verdict.
  Future<void> _ejectTo(String status, String? identity) async {
    CoachTour.dismiss();
    // Stop the audio first, so the login page isn't shown with music still playing.
    try {
      ref.read(playerProvider.notifier).stopAndDismiss();
    } catch (_) {}
    if (status == 'device_revoked' || status == 'blocked' || status == 'closed') {
      // Fully tear down CloudSync, Firebase Auth, DevicePresence, Listen
      // Together, and cookies so a revoked/blocked/closed account cannot keep
      // syncing or streaming in the background.
      try {
        await ref.read(accountProvider.notifier).resetDeviceSession();
      } catch (_) {}
    } else if (status != 'pending') {
      // Drop the session so the sign-in page offers the account chooser again;
      // keep cookies intact for 'pending' so _resumeIfApproved() can re-check
      // automatically once approved.
      try {
        await SessionCookieManager().clearCookies();
      } catch (_) {}
    }
    var hasOnboarded = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      hasOnboarded = prefs.getBool('has_onboarded') ?? false;
    } catch (_) {}
    if (!mounted) return;

    Navigator.of(context, rootNavigator: true).pushAndRemoveUntil(
      MaterialPageRoute(
        builder: (_) => LoginGatePage(
          hasOnboarded: hasOnboarded,
          initialStatus: status,
          initialIdentity: identity,
        ),
      ),
      (route) => false,
    );
  }

  /// Opened by tapping a "song found" notification: go to that album and play it. The
  /// notification only carries title and artist, so the album is looked up here; if
  /// the lookup misses, the user still lands in Auvy. Playback is started by AlbumPage
  /// once its track list resolves (see [AlbumPage.autoplayTrack]), so the rest of the
  /// album queues behind it.
  DateTime? _lastCatchUp;
  bool _catchingUp = false;

  /// On returning to the app: if another device on the account has pushed since,
  /// pull it in (library, settings, and where it left off; see
  /// playback_handoff.dart). One document read to ask, at most once a minute.
  ///
  /// [held]: a push was just held because the other device pushed, which is
  /// already known, so no question and no wait.
  Future<void> _catchUpWithOtherDevices({bool held = false}) async {
    if (_catchingUp) return;
    final now = DateTime.now();
    if (!held &&
        _lastCatchUp != null &&
        now.difference(_lastCatchUp!) < const Duration(minutes: 1)) {
      return;
    }
    _lastCatchUp = now;
    _catchingUp = true;
    try {
      if (!held && !await CloudSyncService.instance.hasNewerBackup()) return;
      if (!mounted) return;
      print(held
          ? 'cloud: a push was held for another device\'s newer backup — merging it in'
          : 'cloud: another device backed up while this one was away — catching up');
      await ref.read(accountProvider.notifier).restoreCloudBackup();
    } finally {
      _catchingUp = false;
    }
  }

  void _onBackupHeld() => _catchUpWithOtherDevices(held: true);

  /// The commands that need a screen (see AppCommands): a link shared or opened
  /// into Auvy, and the icon shortcut that opens Search.
  Future<String?> _runScreenCommand(String name, Map<String, dynamic> args) async {
    if (!mounted) return null;
    switch (name) {
      case 'openLink':
        final link = MusicLink.find((args['url'] ?? '').toString());
        if (link == null) {
          AnimatedToast.message("That isn't a Spotify, Apple Music or YouTube link");
          return null;
        }
        // Over the player page too, if it's open: the sheet is on the root navigator.
        showOpenLinkSheet(context, link);
        return null;
      case 'openSearch':
        _userChoseTab = true;
        setState(() => _selectedIndex = 1);
        return null;
      case 'openNowPlaying':
        _openNowPlayingSource();
        return null;
      case 'confirmCommand':
        // Playback asked for from outside Auvy (see AppCommands): runs only
        // once the listener says so.
        final command = (args['name'] ?? '').toString();
        final raw = args['args'];
        final commandArgs =
            raw is Map ? raw.map((k, v) => MapEntry(k.toString(), v)) : <String, dynamic>{};
        if (command.isEmpty || !await _confirmOutsideCommand(command, commandArgs)) return null;
        return AppCommands.run(command, commandArgs);
    }
    return null;
  }

  Future<bool> _confirmOutsideCommand(String name, Map<String, dynamic> args) async {
    if (!mounted) return false;
    HapticService.selection();
    final play = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Play in Auvy?', style: AuvyTokens.sheetTitle),
        content: Text(
          'Another app or a link asked Auvy to ${AppCommands.describe(name, args)}.',
          style: AuvyTokens.message,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Not now', style: AuvyTokens.textAction),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Play',
                style: TextStyle(
                    color: AuvyTokens.textPrimary,
                    fontSize: AuvyTokens.fontMd,
                    fontWeight: FontWeight.w600)),
          ),
        ],
      ),
    );
    return play == true;
  }

  /// The copy already offered (or declined), so one link is offered once.
  int? _offeredClipboardCopy;

  /// "Share → Copy Link" in Spotify, then Auvy: offers to open what was copied.
  /// iOS has no way for a free app into another app's share sheet (that needs a
  /// share extension, a fourth app on a free Apple ID), so this is the route on
  /// iPhone; Android also gets "Share → Auvy". The clipboard is only READ when
  /// the listener taps Open (iOS may ask to allow pasting once).
  Future<void> _maybeOfferCopiedLink() async {
    final hint = await AppCommands.clipboardHint();
    if (hint == null || !hint.hasUrl || !mounted) return;
    final prefs = await SharedPreferences.getInstance();
    final seen = _offeredClipboardCopy ?? prefs.getInt('auvy_clipboard_offered');
    if (hint.changeCount == seen) return;
    _offeredClipboardCopy = hint.changeCount;
    await prefs.setInt('auvy_clipboard_offered', hint.changeCount);
    if (!mounted) return;
    UndoToast.show(
      context,
      text: 'Open the link you copied?',
      icon: Icons.link_rounded,
      actionLabel: 'Open',
      actionIcon: Icons.open_in_new_rounded,
      duration: const Duration(seconds: 8),
      onUndo: () async {
        final data = await Clipboard.getData(Clipboard.kTextPlain);
        if (!mounted) return;
        final link = MusicLink.find(data?.text ?? '');
        if (link == null) {
          AnimatedToast.message("That isn't a Spotify, Apple Music or YouTube link");
          return;
        }
        showOpenLinkSheet(context, link);
      },
    );
  }

  /// The widget's song was tapped: open the playlist it's playing from, or,
  /// when it isn't playing from one of the library's playlists, its album. The
  /// player page as a last resort (radio, a podcast, nothing to show).
  void _openNowPlayingSource() {
    final state = ref.read(playerProvider);
    final song = state.currentSong;
    if (song == null || !mounted) return;
    // On top of the player page the new page would be hidden; close it first.
    if (AppNavigation.isPlayerOpen) Navigator.of(context).maybePop();

    // Matched by name, not only when the context says "playlist": skipping
    // within a list keeps "Liked Songs" as where it plays from (locationName)
    // but drops the context type. An album or
    // artist context goes to the album below.
    if (state.contextType != 'album' && state.contextType != 'artist') {
      final lib = ref.read(libraryProvider);
      final wanted = {state.contextId, state.contextTitle, state.locationName}
          .whereType<String>()
          .map((s) => s.toLowerCase().trim())
          .where((s) => s.isNotEmpty)
          .toSet();
      for (final item in lib.allItems) {
        // The same rule the library page opens by: Liked Songs and My Top 50
        // are stored as folders, not playlists, and open the playlist page.
        final opensAsPlaylist = item.category == LibraryCategory.playlist ||
            item.title == 'Liked Songs' ||
            item.title == 'My Top 50';
        if (opensAsPlaylist && wanted.contains(item.title.toLowerCase().trim())) {
          AppNavigation.pushOnActiveTab(PlaylistPage(libraryPlaylist: item),
              name: AppNavigation.playlistTag(item.title));
          return;
        }
      }
    }
    if (song.albumId.isNotEmpty || song.albumTitle.isNotEmpty) {
      final album = ContentMenus.buildAlbumForSong(song);
      AppNavigation.pushOnActiveTab(
        AlbumPage(album: album, artistName: song.artist, fallbackTrack: song),
        name: AppNavigation.albumTag(album),
      );
      return;
    }
    _navigateToPlayer();
  }

  /// Opened by tapping a What's New notification (read-and-clear natively, so
  /// it opens once).
  Future<void> _maybeOpenWhatsNew() async {
    if (!await WhatsNewNotifier.consumeOpenRequest() || !mounted) return;
    AppNavigation.pushOnActiveTab(const WhatsNewPage(), name: 'whats-new');
  }

  /// iOS, sideloaded: the expiry reminders are notifications, so a launch with
  /// a reminder near asks iOS once, with its own prompt.
  bool _signingOffered = false;
  Future<void> _maybeOfferSigningReminders() async {
    if (_signingOffered || !mounted) return;
    final s = ref.read(signingReminderProvider);
    if (!s.shouldOffer(DateTime.now())) return;
    _signingOffered = true;
    // After the first screen has settled.
    await Future<void>.delayed(const Duration(seconds: 2));
    if (!mounted) return;
    final ctx = AppNavigation.rootKey.currentContext ?? context;
    final ok = await PermissionGuide.ensure(
      ctx,
      AuvyPermission.notifications,
      why: 'warn you 2 days, 1 day and 3 hours before Auvy stops opening, so you '
          'can refresh it in SideStore in time',
      accent: ref.read(themeProvider),
    );
    if (ok) await ref.read(signingReminderProvider.notifier).enable();
  }

    Future<void> _maybeOpenFoundAlbum() async {
    final query = await AudioCaptureService.consumeFoundTap();
    if (query == null || query.trim().isEmpty || !mounted) return;
    try {
      final songs = await ref.read(searchServiceProvider).search(query, 'track');
      if (!mounted || songs.isEmpty) return;
      final song = songs.first;
      final album = ContentMenus.buildAlbumForSong(song);
      AppNavigation.pushOnActiveTab(
        AlbumPage(
          album: album,
          artistName: song.artist,
          fallbackTrack: song,
          // Tapping an answer is a request to HEAR it. Landing on the album and
          // waiting for a second tap made the notification feel like a bookmark
          // rather than a result.
          autoplayTrack: song,
        ),
        name: AppNavigation.albumTag(album),
      );
    } catch (_) {
      // Network hiccup — the user is in the app, which is the important part.
    }
  }

  /// The capture being identified right now, so the three triggers (mount, resume,
  /// native handoff) can't race. `takePendingCapture` is read-and-clear, so the first
  /// caller owns the capture through to a posted result and the others join its
  /// future.
  Future<void>? _captureWork;

  /// Identifies audio the quick-settings tile captured. The tile doesn't open the
  /// app (that would pause whatever was playing), so it saves raw PCM to disk and
  /// recognition happens here, when Auvy is next in front of the user.
  /// `takePendingCapture` clears the marker as it reads, so a capture is never
  /// identified twice.
  Future<void> _maybeIdentifyPendingCapture() {
    final inFlight = _captureWork;
    if (inFlight != null) return inFlight;
    final work = _handlePendingCapture();
    _captureWork = work;
    return work.whenComplete(() {
      if (identical(_captureWork, work)) _captureWork = null;
    });
  }

  Future<void> _handlePendingCapture() async {
    final pcm = await AudioCaptureService.takePendingCapture();
    if (pcm == null) {
      print('identify: nothing pending');
      return;
    }
    print('identify: took ${pcm.length} bytes of pending capture');

    // `mounted` and `isCurrent` don't mean "on screen" (both hold while backgrounded);
    // only the lifecycle state says whether a sheet can be seen.
    final resumed =
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

    // One lookup per question: the sheet runs its own recognition (with progress and
    // artwork) and posts the tile notification itself.
    if (resumed && mounted) {
      print('identify: on screen — handing to the result sheet');
      showPendingCaptureResult(context, pcm);
      return;
    }

    // Never discard a capture already taken (the take is destructive): off screen,
    // identify here so the notification can carry the answer.
    print('identify: not on screen — recognising here for the notification');
    final svc = SongRecognitionService();
    try {
      final outcome = await svc.recognizeFromPcm(pcm);
      final r = outcome.result;
      if (r != null) {
        // Kept in Recognised songs like the sheet and the closed-app path do;
        // otherwise the answer is gone once the notification is swiped.
        if (!ListeningPolicy.historyPaused) {
          try {
            await RecognitionHistory.add(RecognitionEntry(
              title: r.title,
              artist: r.artist,
              coverArtUrl: r.bestCoverArt,
              at: DateTime.now(),
            ));
          } catch (_) {}
        }
        await AudioCaptureService.notifyFound(r.title, r.artist);
      } else {
        // Say what happened. A silent failure looks identical to a tile that does
        // not work, which is how a feature gets abandoned.
        await AudioCaptureService.notifyFound(
            'No match', outcome.message ?? 'Could not identify that audio.',
            found: false);
      }
    } catch (e) {
      print('WARN: tile capture identify failed: $e');
      await AudioCaptureService.notifyFound(
          'Could not identify', 'Something went wrong listening.',
          found: false);
    } finally {
      await svc.dispose();
    }
  }

  /// Applies the "Open on" preference, reading prefs directly because
  /// `ListeningPolicy.reloadFrom` runs after `runApp`, so MainLayout can be built
  /// first. Skipped once the user has picked a tab.
  Future<void> _applyDefaultTab() async {
    await ListeningPolicy.load();
    if (!mounted || _userChoseTab) return;
    final want = ListeningPolicy.defaultOpenTab;
    if (want != _selectedIndex) setState(() => _selectedIndex = want);
  }

  /// Candidate tracks for the alarm, in taste order, each falling back to the
  /// next — an alarm that stays silent because one list happened to be empty is
  /// the failure mode that actually matters here.
  List<Song> _alarmPool() {
    final lib = ref.read(libraryProvider);
    final intel = ref.read(intelligenceProvider);

    List<Song> pool = const [];
    switch (AlarmService.source) {
      case 'song':
        final picked = AlarmService.pickedSong;
        if (picked != null) return <Song>[picked, ...lib.likedSongs];
        pool = lib.likedSongs;
        break;
      // A saved album or playlist, in its own order. The alarm plays its FIRST
      // track (that is what gets pre-cached), and the rest becomes the queue — so
      // waking to an album starts where the album starts, not somewhere in it.
      case 'collection':
        final name = AlarmService.pickedCollection;
        final tracks = name == null ? const <Song>[] : (lib.playlistSongs[name] ?? const <Song>[]);
        if (tracks.isNotEmpty) return tracks;
        pool = lib.likedSongs;
        break;
      case 'top':
        final ranked = intel.playCounts.entries
            .where((e) => intel.trackMetadata.containsKey(e.key))
            .toList()
          ..sort((a, b) => b.value.compareTo(a.value));
        pool = ranked.take(40).map((e) => intel.trackMetadata[e.key]!).toList();
        break;
      case 'recent':
        pool = ref.read(playerProvider).history;
        break;
      case 'liked':
      default:
        pool = lib.likedSongs;
    }
    if (pool.isEmpty) pool = lib.likedSongs;
    if (pool.isEmpty) pool = ref.read(playerProvider).history;
    return pool;
  }

  /// Keep a playable file on disk for the next alarm. Cheap on most resumes —
  /// it returns immediately unless the file is missing, stale or for the wrong
  /// track, so calling it on every resume is what keeps the alarm dependable
  /// without a background job.
  Future<void> _refreshAlarmTrack() async {
    // Load the alarm prefs rather than trusting the static: AlarmService.reloadFrom
    // runs after runApp, so on a cold start this can run first (same reason as
    // _applyDefaultTab).
    await AlarmService.load();
    if (!mounted || !AlarmService.enabled) return;
    // iOS before 26 can't ring it, so there's nothing to download for; and a
    // one-off alarm that already rang is switched off rather than re-set.
    if (!await AlarmService.isSupported()) return;
    await AlarmService.syncRungOnce();
    if (!mounted || !AlarmService.enabled) return;
    final pool = _alarmPool();
    // Fire and forget: a download must never hold up a resume.
    ref.read(playerProvider.notifier).prepareAlarmTrack(pool);
  }

  void _navigateToPlayer() {
    if (!mounted) return;
    if (DesktopPlatform.isComputer) {
      if (desktopCenterOverlay.value != DesktopCenterOverlay.player) {
        openDesktopPlayer();
      }
      return;
    }
    // A PlayerPage is already showing (opened via mini-player OR a previous
    // notification tap) — bring nothing new; just keep the existing one. This is
    // what stops the player from stacking on every notification tap.
    if (AppNavigation.isPlayerOpen) return;

    final nav = Navigator.of(context, rootNavigator: true);
    // Belt-and-suspenders: pop any stray /player route before pushing one.
    nav.popUntil((route) => route.settings.name != AppNavigation.playerRouteName);
    nav.push(AppNavigation.playerRoute());
  }

  // When the active tab was last re-tapped, for "tap again to reload".

  /// When the active tab was last re-tapped, so a SECOND tap can mean "reload"
  /// (see [_onItemTapped]).
  DateTime? _lastTabRetapAt;
  int? _lastRetapIndex;

  /// How long after a scroll-to-top another tap still counts as "…and reload".
  static const Duration _retapReloadWindow = Duration(seconds: 2);

  void _onItemTapped(int index) {
    _showNav();
    if (DesktopPlatform.isComputer &&
        desktopCenterOverlay.value != DesktopCenterOverlay.none) {
      closeDesktopPlayerAndLyrics();
      if (index == _selectedIndex) return;
    }
    if (index == _selectedIndex) {
      // Tapping the ALREADY-SELECTED tab, in escalating order:
      //   1. inside a sub-page  → pop back to the tab's root
      //   2. at the root        → scroll to the top
      //   3. tap again quickly  → RELOAD the tab's content
      final navigator = _navigatorKeys[index]?.currentState;
      if (navigator != null && navigator.canPop()) {
        navigator.popUntil((route) => route.isFirst);
        _lastTabRetapAt = null;
        return;
      }

      final now = DateTime.now();
      final isSecondTap = _lastRetapIndex == index &&
          _lastTabRetapAt != null &&
          now.difference(_lastTabRetapAt!) <= _retapReloadWindow;

      if (isSecondTap) {
        final reload = ref.read(tabReloadControlProvider)[index];
        if (reload != null) {
          HapticService.medium();
          _lastTabRetapAt = null; // consume it — don't reload twice in a row
          reload();
          return;
        }
      }

      _lastTabRetapAt = now;
      _lastRetapIndex = index;
      if (index == 0) {
        final scrollCallback = ref.read(homeScrollControlProvider);
        if (scrollCallback != null) scrollCallback();
      }
      return;
    }
    _lastTabRetapAt = null;
    _userChoseTab = true; // a late "Open on" apply must not override this
    if (DesktopPlatform.isComputer) {
      // Settings opens inside whichever desktop tab was active; switching tabs
      // pops any Settings stack from both the departing and target tabs so
      // clicking Home/Search/Library always shows that tab instead of a stale
      // Settings screen.
      for (final tabIdx in [_selectedIndex, index]) {
        final nav = _navigatorKeys[tabIdx]?.currentState;
        if (nav == null || !nav.canPop()) continue;
        bool hasSettings = false;
        nav.popUntil((route) {
          if (route.settings.name == 'settings') hasSettings = true;
          return true;
        });
        if (hasSettings) {
          var poppedSettings = false;
          nav.popUntil((route) {
            if (poppedSettings || route.isFirst) return true;
            if (route.settings.name == 'settings') {
              poppedSettings = true;
              return false;
            }
            return false;
          });
        }
      }
    }
    PerformanceMonitor.instance.markMotion('tab $_selectedIndex>$index', FlowMotion.duration);
    setState(() => _selectedIndex = index);
  }

  // Helper to wrap each page in a tab-specific Navigator
  Widget _buildTabNavigator(int index, Widget rootPage) {
    return Navigator(
      key: _navigatorKeys[index],
      observers: [
        if (DesktopPlatform.isComputer) _SameKindReplaces(),
        MotionProbeObserver(const ['home', 'search', 'library'][index]),
      ],
      onGenerateRoute: (settings) => MainLayout.smoothRoute(rootPage,
      ),
    );
  }


  /// Left-edge swipe to go back, iOS only: iOS has no system back button, and screens
  /// pushed with PageRouteBuilder have no Cupertino back gesture. A narrow translucent
  /// strip (taps still pass through), rightward flicks only, so it doesn't take the
  /// player page's horizontal drags. Android keeps its own back.
  Widget _withIosBackGesture(Widget child) {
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
              if ((details.primaryVelocity ?? 0) > 150) _handleBack();
            },
          ),
        ),
      ],
    );
  }

  /// The one back implementation, shared by Android's system back and iOS's edge
  /// swipe, so there's a single tested traversal.
  void _handleBack() {
        // A computer: what is open above the pages closes first (a menu or a
        // popup whose focus stayed on the pages), then the center player or
        // lyrics view, then the queue pane, then the tab's own pages.
        if (DesktopShell.computer(context)) {
          if (AppNavigation.backAboveThePages()) return;
          if (desktopCenterOverlay.value != DesktopCenterOverlay.none) {
            closeDesktopOverlay();
            return;
          }
          if (desktopPane.value != null) {
            desktopPane.value = null;
            return;
          }
        }

        // 1) Inside the current tab: step back one page, retracing the path within this
        //    tab.
        final currentNavigator = _navigatorKeys[_selectedIndex]?.currentState;
        // maybePop, not pop: a page can take Back itself first (Search,
        // Podcasts, Radio and Audiobooks close an open search to their home).
        if (currentNavigator != null && currentNavigator.canPop()) {
          currentNavigator.maybePop();
          return;
        }
        // A tab's own root page can take it too (Search with results open):
        // maybePop reports whether it did; if not, on to the steps below.
        if (currentNavigator != null) {
          final tab = _selectedIndex;
          currentNavigator.maybePop().then((handled) {
            if (!handled && mounted && _selectedIndex == tab) _backPastTabRoot();
          });
          return;
        }
        _backPastTabRoot();
  }

  /// Back at the root of a tab that didn't take it: to Home, then (Android)
  /// press again to exit.
  void _backPastTabRoot() {
        // 2) At the root of a NON-Home tab → return to Home. Reset the Home tab
        //    to its root first so the user always lands on a CLEAN home screen
        //    (never a leftover Album/Artist page) — that's the single, defined
        //    "exit point", and it makes the double-press-to-exit predictable.
        if (_selectedIndex != 0) {
          final home = _navigatorKeys[0]?.currentState;
          if (home != null && home.canPop()) {
            home.popUntil((route) => route.isFirst);
          }
          setState(() => _selectedIndex = 0);
          _lastPressedAt = null; // fresh two-press sequence once Home is reached
          return;
        }

        // 3) On the Home tab root: the first back shows "Press back again to exit"; a
        //    second within 2 s exits.
        // Android only: an iOS app doesn't close itself, so on iOS a swipe at the Home root
        // does nothing.
        if (!Platform.isAndroid) return;

        final now = DateTime.now();
        if (_lastPressedAt == null || now.difference(_lastPressedAt!) > const Duration(seconds: 2)) {
          _lastPressedAt = now;
          AnimatedToast.show(context,
              text: 'Press back again to exit',
              icon: Icons.exit_to_app,
              color: ref.read(themeProvider));
          return;
        }

        SystemNavigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    MainLayout.activeTabNavigator = _navigatorKeys[_selectedIndex];
    // A computer: the same Flow layout with the rail at the side (below).
    final computer = DesktopShell.computer(context);

    final themeColor = ref.watch(themeProvider); 
    final double keyboardHeight = MediaQuery.of(context).viewInsets.bottom;
    final bool isKeyboardOpen = keyboardHeight > 0;
    // Flow's short navigation bar: 64 tall, then the system inset.
    final navBarGap = AuvyNavBar.bottomGap(MediaQuery.of(context).padding.bottom);
    final navBarHeight = computer ? 0.0 : AuvyNavBar.barHeight + navBarGap;
    _navTravel = navBarHeight;
    final totalBottomHeight = navBarHeight;
    final hasSong = ref.watch(playerProvider.select((p) => p.currentSong != null));
    final miniPlayerVisible = ref.watch(playerProvider.select((p) => p.miniPlayerVisible));
    
    return PopScope(
      canPop: false,
      // Use onPopInvokedWithResult: the deprecated onPopInvoked doesn't fire reliably
      // under Android 13+ predictive back, which let the OS exit the app directly from a
      // tab root.
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        _handleBack();
      },      child: _withIosBackGesture(DynamicBackground(
        child: Scaffold(
          backgroundColor: Colors.transparent,
          resizeToAvoidBottomInset: false, 
          body: _computerChrome(computer, Stack(
            children: [
              // 1. Content / Pages (Bottom Layer)
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                // A phone's pages run under the bar, which slides over them;
                // the computer keeps its own layout.
                bottom: isKeyboardOpen
                    ? keyboardHeight
                    : MediaQuery.of(context).padding.bottom,
                // Swallow the tab navigators' NavigationNotifications so they never reach the
                // framework's system-back dispatcher. Each inner Navigator reports "can't handle
                // pop" at its root, which under Android 13+ predictive back would tell the OS the
                // app can't handle back, so the next back from a Search/Library root would exit
                // the app. The root PopScope (canPop: false) handles back and forwards pops to the
                // active tab.
                child: NotificationListener<NavigationNotification>(
                  // A page opened or closed: the bar comes back (after this
                  // frame, since the notice can arrive during a build).
                  onNotification: (_) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (mounted) _showNav();
                    });
                    return true;
                  },
                  // Tab switches: Flow's page motion, coming from the side the new
                  // tab sits on (see [TabMotionStack]; up or down on the computer,
                  // whose tabs are a column). Every tab stays mounted, keeping its
                  // navigator stack and scroll position.
                  child: NotificationListener<ScrollNotification>(
                    onNotification: _onScroll,
                    child: TabMotionStack(
                      index: _selectedIndex,
                      background: ref.watch(pureBlackProvider)
                          ? Colors.black
                          : AccentTones.of(themeColor).page,
                      axis: computer ? Axis.vertical : Axis.horizontal,
                      children: [
                        _buildTabNavigator(0, const HomePage()),
                        _buildTabNavigator(1, const SearchPage()),
                        _buildTabNavigator(2, const LibraryPage()),
                      ],
                    ),
                  ),
                ),
              ),

              // 2. Download progress banner — floats cleanly below the status bar
              // (top of the app) instead of stacking above the mini-player.
              Consumer(
                builder: (context, ref, child) {
                  final downloadState = ref.watch(downloadProvider);
                  final topOffset = MediaQuery.of(context).padding.top + 10.0;
                  
                  return AnimatedPositioned(
                    duration: const Duration(milliseconds: 420),
                    curve: Curves.easeOutExpo,
                    top: downloadState.isDownloading ? topOffset : -100,
                    left: 16,
                    right: 16,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      // A solid banner, since it floats over scrolling pages while a download runs (a
                      // BackdropFilter would re-blur every scroll frame).
                      child: Container(
                          height: 56,
                          decoration: BoxDecoration(
                            color: const Color(0xFF121212).withOpacity(0.96),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: Colors.white.withOpacity(0.08)),
                            boxShadow: [
                              BoxShadow(color: Colors.black.withOpacity(0.4), blurRadius: 20, offset: const Offset(0, 10)),
                            ],
                          ),
                          child: Stack(
                            children: [
                              // Text & Icon Content
                              Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 16),
                                child: Row(
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.all(8),
                                      decoration: BoxDecoration(color: Colors.white.withOpacity(0.1), shape: BoxShape.circle),
                                      child: const Icon(Icons.download_rounded, color: Colors.white, size: 16),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        mainAxisAlignment: MainAxisAlignment.center,
                                        children: [
                                          Text(
                                            downloadState.collectionKind.isEmpty
                                                ? 'Downloading ${downloadState.currentItemName}'
                                                : 'Downloading ${downloadState.collectionKind.toLowerCase()} · ${downloadState.currentItemName}',
                                            style: AuvyTokens.rowTitle,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                          const SizedBox(height: 2),
                                          // The preparing stage needs its own sentence.
                                          //
                                          // Stream resolution happens before anything is
                                          // saved, and it is the slow part. Saying "0 of 20
                                          // tracks saved" throughout it is why this looked
                                          // broken rather than busy.
                                          Text(
                                            downloadState.phase == DownloadPhase.preparing
                                                ? (downloadState.totalTracks > 0
                                                    ? 'Preparing ${downloadState.downloadedTracks} of ${downloadState.totalTracks}…'
                                                    : 'Preparing…')
                                                : '${downloadState.downloadedTracks} of ${downloadState.totalTracks} tracks saved',
                                            style: TextStyle(color: Colors.white.withOpacity(0.78), fontSize: AuvyTokens.fontXs, fontWeight: FontWeight.w500),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              // Progress Bar
                              Align(
                                alignment: Alignment.bottomCenter,
                                child: LayoutBuilder(
                                  builder: (context, constraints) {
                                    // While preparing there is no honest
                                    // fraction of SAVED tracks to draw, so the
                                    // bar tracks resolve progress instead of
                                    // sitting at zero. DownloadState.fraction
                                    // returns null in that stage; this uses the
                                    // resolve ratio so the bar always moves.
                                    // One bar for both stages, only ever
                                    // moving forward: finding the streams fills
                                    // the first 15%, saving the files the rest.
                                    // Each stage filling the whole bar made it
                                    // run to the end and drop back to empty,
                                    // which read as the download starting over.
                                    final ratio = downloadState.totalTracks > 0
                                        ? (downloadState.downloadedTracks / downloadState.totalTracks).clamp(0.0, 1.0)
                                        : 0.0;
                                    const prepShare = 0.15;
                                    final progress = downloadState.phase == DownloadPhase.preparing
                                        ? prepShare * ratio
                                        : prepShare + (1 - prepShare) * ratio;
                                    return Container(
                                      height: 3, width: constraints.maxWidth, color: Colors.white.withOpacity(0.05), alignment: Alignment.centerLeft,
                                      child: AnimatedContainer(
                                        duration: const Duration(milliseconds: 300), height: 3, width: constraints.maxWidth * progress,
                                        decoration: BoxDecoration(
                                          color: themeColor,
                                          borderRadius: const BorderRadius.vertical(bottom: Radius.circular(12)),
                                        ),
                                      ),
                                    );
                                  }
                                ),
                              ),
                            ],
                          ),
                        ),
                    ),
                  );
                },
              ),

              // 3. NavBar with gradient, sliding away while the page scrolls down.
              if (!isKeyboardOpen && !computer)
                Align(
                  alignment: Alignment.bottomCenter,
                  child: AnimatedBuilder(
                          animation: _nav,
                          builder: (context, child) => Transform.translate(
                              offset: Offset(0, _nav.value.clamp(0.0, _navTravel)), child: child),
                          child: RepaintBoundary(
                            // The glass capsule floats over the pages; a soft
                            // fade of the page colour under it keeps its
                            // labels readable over whatever scrolls past.
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                    (ref.watch(pureBlackProvider)
                                            ? Colors.black
                                            : AccentTones.of(themeColor).page)
                                        .withValues(alpha: 0.0),
                                    (ref.watch(pureBlackProvider)
                                            ? Colors.black
                                            : AccentTones.of(themeColor).page)
                                        .withValues(alpha: 0.85),
                                  ],
                                ),
                              ),
                              child: Padding(
                                padding: EdgeInsets.only(bottom: navBarGap),
                                child: AuvyNavBar(currentIndex: _selectedIndex, onTap: _onItemTapped),
                              ),
                            ),
                          ),
                        ),
                ),

              // 4. MiniPlayer — TOPMOST (moved down here so it renders above sub-page Scaffolds)
              // (A computer docks the player bar along the bottom instead.)
              if (hasSong && !computer)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: totalBottomHeight + 10,
                  child: AnimatedBuilder(
                    animation: _nav,
                    // Down as far as the bar's own height, so it rests just
                    // above the system inset while the bar is away.
                    builder: (context, child) => Transform.translate(
                        offset: Offset(0, _nav.value.clamp(0.0, navBarHeight - navBarGap)),
                        child: child),
                    child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 400),
                    transitionBuilder: (Widget child, Animation<double> animation) {
                      return FadeTransition(
                        opacity: animation,
                        child: SlideTransition(
                          position: Tween<Offset>(begin: const Offset(0, 0.2), end: Offset.zero).animate(animation),
                          child: child,
                        ),
                      );
                    },
                    // No CoachAnchor here: the key lives on the container that draws the bar (see
                    // mini_player.dart), and adding it here too would register the same GlobalKey
                    // twice (a crash).
                    child: (hasSong && !isKeyboardOpen && miniPlayerVisible)
                      ? const MiniPlayer(key: ValueKey('active_miniplayer'))
                      : const SizedBox.shrink(),
                  ),
                  ),
                ),

              // The connection banner sits ABOVE the mini player: it is a
              // transient announcement, and the one moment it matters most is
              // when playback has just stalled, which is exactly when the user
              // is looking at the player controls.
              const Positioned(
                left: 0,
                right: 0,
                top: 0,
                child: ConnectionBanner(),
              ),

            ],
          )),
        ),
      )
    ));
  }

  /// On a computer, Flow's look in a desktop's arrangement around [content]
  /// (see flow_desktop.dart): the sidebar, the search bar over the pages, the
  /// side pane beside them, the player bar along the bottom; and the
  /// computer's keys (Esc and the mouse's back button go back, Ctrl+F
  /// searches, the media keys play). On a phone, [content] as it is.
  /// Search on a computer: the Search tab, its field focused.
  void _desktopSearch() {
    _onItemTapped(1);
    // Always pop back to the Search root so Cmd/Ctrl+F or clicking Search in
    // the sidebar reveals the search bar instead of focusing a hidden field
    // behind a previously opened Artist or Album page.
    final searchNav = _navigatorKeys[1]?.currentState;
    if (searchNav != null && searchNav.canPop()) {
      searchNav.popUntil((route) => route.isFirst);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => SearchPage.requestFocus());
  }

  Widget _computerChrome(bool computer, Widget content) {
    if (!computer) return content;
    // Menus open beside the click that asked for them.
    DesktopPointer.listen();
    return Listener(
      onPointerDown: (event) {
        // Something open above the pages takes the mouse's back button
        // itself (see _ComputerBack in main.dart); this is the pages' own.
        if (event.buttons & kBackMouseButton != 0 && !(AppNavigation.rootKey.currentState?.canPop() ?? false)) {
          _handleBack();
        }
      },
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape, includeRepeats: false): () {
            if (DesktopShell.textFieldFocused()) {
              FocusManager.instance.primaryFocus?.unfocus();
            } else {
              _handleBack();
            }
          },
          DesktopShell.cmd(LogicalKeyboardKey.slash, includeRepeats: false): () =>
              showKeyboardShortcuts(context),
        },
        child: DesktopShell.keyboard(
          ref,
          onSearch: _desktopSearch,
          child: Column(
            children: [
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    FlowDesktopSidebar(
                        currentIndex: _selectedIndex,
                        // Search from the sidebar puts the cursor in the field,
                        // as Ctrl+F does: on a computer you click it and type.
                        onTab: (i) => i == 1 ? _desktopSearch() : _onItemTapped(i)),
                    // The pages see the room they really have: beside the
                    // sidebar and, when it is open, the side pane. A page that
                    // sizes itself from the screen otherwise laid out for the
                    // whole window and ran on under the pane.
                    Expanded(
                      child: _DesktopCenterStage(content: content),
                    ),
                    ValueListenableBuilder<DesktopCenterOverlay>(
                      valueListenable: desktopCenterOverlay,
                      builder: (context, centerOverlay, _) =>
                          ValueListenableBuilder<DesktopPane?>(
                        valueListenable: desktopPane,
                        builder: (context, pane, _) {
                          // PlayerPage already fuses Queue directly into its
                          // own desktop stage, and full-page Lyrics owns the
                          // whole center canvas, so the standalone browsing
                          // Queue pane only renders alongside browsing pages.
                          final showStandaloneQueue = pane != null &&
                              centerOverlay != DesktopCenterOverlay.player &&
                              centerOverlay != DesktopCenterOverlay.lyrics &&
                              MediaQuery.sizeOf(context).width >= roomyWidth;
                          return ClipRect(
                            child: AnimatedSize(
                              duration: const Duration(milliseconds: 260),
                              curve: Curves.easeOutCubic,
                              alignment: Alignment.centerLeft,
                              child: showStandaloneQueue
                                  ? FlowDesktopSidePane(pane: pane)
                                  : const SizedBox.shrink(),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
              const FlowDesktopPlayerBar(),
            ],
          ),
        ),
      ),
    );
  }
}

/// iOS's left-edge swipe back for pages above the tabs (Settings, its
/// sub-pages, About). MainLayout's own strip (see _withIosBackGesture) sits
/// over the tab navigators, so a page pushed on the root navigator above it
/// never received it: Settings ignored the swipe every other page answers.
/// Same strip and the same rightward-flick rule; on a tab page this does
/// nothing, and the tab strip keeps handling it.
class _RootEdgeSwipeBack extends StatelessWidget {
  const _RootEdgeSwipeBack({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // Off the iPhone this wraps nothing, except that the computer layout gives
    // each page its width here (see DesktopShell.fitPage), since every page
    // passes through this one route.
    if (kIsWeb || !Platform.isIOS) return DesktopShell.fitPage(context, child);
    final nav = Navigator.maybeOf(context);
    final root = Navigator.maybeOf(context, rootNavigator: true);
    if (nav == null || !identical(nav, root)) return child;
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
              if ((details.primaryVelocity ?? 0) > 150) nav.maybePop();
            },
          ),
        ),
      ],
    );
  }
}


/// The page a route was built for (MainLayout.smoothRoute).
class _RoutePage {
  const _RoutePage(this.page);
  final Widget page;

  /// The screen's name, for MotionProbeObserver's log lines.
  @override
  String toString() => page.runtimeType.toString();
}

/// The computer layout's rule for detail pages: one opened directly from a
/// page of the same kind (a playlist from a playlist, an album from an album,
/// an artist from an artist, a show from a show, a book from a book) takes
/// that page's place instead of stacking on it. Opening playlists one after
/// another from the sidebar, Back then returns to wherever the first one was
/// opened from rather than through each playlist in turn.
///
/// The page beneath is removed once the new one has finished coming in, so the
/// transition still plays over it.
class _SameKindReplaces extends NavigatorObserver {
  static const Set<Type> _kinds = {
    PlaylistPage,
    AlbumPage,
    ArtistPage,
    PodcastShowPage,
    AudiobookDetailPage,
  };

  static Type? _kindOf(Route<dynamic>? route) {
    final arguments = route?.settings.arguments;
    if (arguments is! _RoutePage) return null;
    final type = arguments.page.runtimeType;
    return _kinds.contains(type) ? type : null;
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    final kind = _kindOf(route);
    if (kind == null || previousRoute == null || _kindOf(previousRoute) != kind) return;
    // Never the navigator's first page: there must stay something to return to.
    if (previousRoute.isFirst) return;
    final nav = navigator;
    void removeBelow() {
      if (nav != null && nav.mounted && previousRoute.isActive && route.isActive) {
        nav.removeRoute(previousRoute);
      }
    }

    final animation = route is TransitionRoute ? route.animation : null;
    if (animation == null || animation.isCompleted) {
      WidgetsBinding.instance.addPostFrameCallback((_) => removeBelow());
      return;
    }
    late final AnimationStatusListener listener;
    listener = (status) {
      if (status == AnimationStatus.completed) {
        animation.removeStatusListener(listener);
        removeBelow();
      } else if (status == AnimationStatus.dismissed) {
        animation.removeStatusListener(listener);
      }
    };
    animation.addStatusListener(listener);
  }
}

/// The desktop shell's center column: hosts the active tab pages underneath
/// and smoothly glides [PlayerPage] or [FlowLyricsPage] over just the center
/// pane so [FlowDesktopSidebar] and [FlowDesktopSidePane] remain visible on
/// either side.
class _DesktopCenterStage extends StatefulWidget {
  const _DesktopCenterStage({required this.content});
  final Widget content;

  @override
  State<_DesktopCenterStage> createState() => _DesktopCenterStageState();
}

class _DesktopCenterStageState extends State<_DesktopCenterStage>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double> _curved;
  late final Animation<Offset> _slide;
  late final Animation<double> _scale;
  DesktopCenterOverlay _shown = desktopCenterOverlay.value;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 320),
      reverseDuration: const Duration(milliseconds: 260),
      value: _shown == DesktopCenterOverlay.none ? 0.0 : 1.0,
    );
    _curved = CurvedAnimation(
      parent: _ctrl,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    _slide = Tween<Offset>(
      begin: const Offset(0, 0.08),
      end: Offset.zero,
    ).animate(_curved);
    _scale = Tween<double>(
      begin: 0.985,
      end: 1.0,
    ).animate(_curved);
    _ctrl.addStatusListener(_onAnimStatus);
    desktopCenterOverlay.addListener(_onOverlayChanged);
  }

  void _onAnimStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed &&
        desktopCenterOverlay.value == DesktopCenterOverlay.none &&
        _shown != DesktopCenterOverlay.none) {
      if (mounted) setState(() => _shown = DesktopCenterOverlay.none);
    }
  }

  void _onOverlayChanged() {
    if (!mounted) return;
    final next = desktopCenterOverlay.value;
    final instant = MediaQuery.disableAnimationsOf(context);
    if (next == DesktopCenterOverlay.none) {
      if (instant) {
        _ctrl.value = 0.0;
        setState(() => _shown = DesktopCenterOverlay.none);
      } else {
        _ctrl.reverse();
      }
      return;
    }
    setState(() => _shown = next);
    if (instant) {
      _ctrl.value = 1.0;
    } else if (_ctrl.status != AnimationStatus.forward &&
        _ctrl.status != AnimationStatus.completed) {
      _ctrl.forward();
    }
  }

  @override
  void dispose() {
    desktopCenterOverlay.removeListener(_onOverlayChanged);
    _ctrl.removeStatusListener(_onAnimStatus);
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final active = desktopCenterOverlay.value != DesktopCenterOverlay.none;
    return LayoutBuilder(
      builder: (context, box) {
        final mq = MediaQuery.of(context);
        final centerMq = mq.copyWith(size: Size(box.maxWidth, box.maxHeight));
        return Stack(
          fit: StackFit.expand,
          children: [
            FadeTransition(
              opacity: ReverseAnimation(_curved),
              child: MediaQuery(
                data: centerMq,
                child: IgnorePointer(
                  ignoring: active,
                  child: widget.content,
                ),
              ),
            ),
            if (_shown != DesktopCenterOverlay.none)
              Positioned.fill(
                child: FadeTransition(
                  opacity: _curved,
                  child: SlideTransition(
                    position: _slide,
                    child: ScaleTransition(
                      scale: _scale,
                      child: ValueListenableBuilder<DesktopPane?>(
                        valueListenable: desktopPane,
                        builder: (context, pane, _) {
                          final rightPaneShown = pane != null &&
                              _shown != DesktopCenterOverlay.player &&
                              _shown != DesktopCenterOverlay.lyrics &&
                              (View.of(context).physicalSize.width /
                                      View.of(context).devicePixelRatio) >=
                                  roomyWidth;
                          return Padding(
                            padding: EdgeInsets.fromLTRB(
                                4, 8, rightPaneShown ? 4 : 8, 8),
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.08),
                                ),
                              ),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(14),
                                child: LayoutBuilder(
                                  builder: (context, inner) => MediaQuery(
                                    data: mq.copyWith(
                                      size: Size(inner.maxWidth, inner.maxHeight),
                                    ),
                                    child: AnimatedSwitcher(
                                      duration: const Duration(milliseconds: 240),
                                      switchInCurve: Curves.easeOutCubic,
                                      switchOutCurve: Curves.easeInCubic,
                                      transitionBuilder: (child, animation) =>
                                          FadeTransition(
                                        opacity: animation,
                                        child: SlideTransition(
                                          position: Tween<Offset>(
                                            begin: const Offset(0, 0.03),
                                            end: Offset.zero,
                                          ).animate(animation),
                                          child: child,
                                        ),
                                      ),
                                      child: _shown == DesktopCenterOverlay.lyrics
                                          ? const FlowLyricsPage(
                                              key: ValueKey('desktop_center_lyrics'),
                                              embeddedInDesktopShell: true,
                                            )
                                          : const PlayerPage(
                                              key: ValueKey('desktop_center_player'),
                                              embeddedInDesktopShell: true,
                                            ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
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
