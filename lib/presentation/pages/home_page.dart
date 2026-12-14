import 'dart:io' show Platform;
import 'dart:math' show Random;
import 'package:auvy/presentation/desktop/desktop_wide.dart';

import 'package:auvy/services/listening_policy.dart';
import 'package:flutter/material.dart';
import 'package:auvy/presentation/widgets/flow_motion.dart';
import 'package:auvy/logic/autoplay_heard.dart';
import 'package:auvy/presentation/widgets/flow_track_lanes.dart';
import 'package:auvy/presentation/desktop/desktop_hover.dart';
import 'package:auvy/presentation/desktop/desktop_shell.dart';
import 'package:auvy/logic/whats_new_logic.dart';
import 'package:auvy/presentation/widgets/hub_kit.dart';
import 'package:auvy/logic/media_kind.dart';
import 'package:auvy/logic/library_integrity.dart';
import 'package:auvy/providers/library_provider.dart';
import 'package:auvy/services/search_service.dart';

import 'package:auvy/presentation/pages/podcast_page.dart';
import 'package:auvy/presentation/pages/radio_page.dart';
import 'package:auvy/presentation/pages/audiobooks_page.dart';
import 'package:auvy/presentation/widgets/dynamic_background.dart';
import 'package:auvy/services/updater_service.dart';
import 'package:auvy/services/update_state.dart';
import 'package:auvy/services/battery_optimization_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/providers/home_provider.dart';
import 'package:auvy/providers/on_this_day_provider.dart';
import 'package:auvy/presentation/widgets/content_menus.dart';
import 'package:auvy/providers/player_provider.dart';
import 'package:auvy/core/app_navigation.dart';
import 'package:auvy/services/haptic_service.dart';
import 'package:auvy/providers/search_provider.dart';
import 'package:auvy/presentation/widgets/now_playing_row.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/providers/listen_together_provider.dart';
import 'package:auvy/presentation/widgets/listen_together_sheet.dart';
import 'package:auvy/presentation/pages/artist_page.dart';
import 'package:auvy/presentation/widgets/expressive_shapes.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:auvy/presentation/pages/album_page.dart';
import 'package:auvy/presentation/pages/section_page.dart';
import 'package:auvy/presentation/pages/playlist_page.dart';
import 'package:auvy/providers/recent_playlists_provider.dart';
import 'package:auvy/providers/library_provider.dart' show libraryProvider;
import 'package:auvy/data/artist_model.dart';
import 'package:auvy/providers/intelligence_provider.dart';
import 'package:auvy/presentation/widgets/auvy_image.dart';
import 'package:auvy/presentation/widgets/animated_toast.dart';
import 'package:auvy/presentation/widgets/skeleton_loader.dart';
import 'package:auvy/providers/scroll_control_provider.dart';
import 'package:auvy/providers/conform_provider.dart';
import 'package:auvy/presentation/widgets/hold_to_open.dart';
import 'package:auvy/providers/artwork_override_provider.dart';
import 'package:auvy/presentation/widgets/explicit_badge.dart';
import 'package:auvy/presentation/widgets/signing_reminder_card.dart';
import 'package:auvy/presentation/pages/whats_new_page.dart';
import 'package:auvy/providers/whats_new_provider.dart';
import 'package:auvy/presentation/desktop/desktop_tokens.dart';

/// The home screen: a vertical list of horizontally scrolling rails.
///
/// Rails come from home_provider as [HomeSection]s whose TITLE carries the
/// meaning ("For You: Drake"). [_kSectionPrefixes] is the one table used both
/// for the kicker above the header and for working out which artist a tap
/// should open; keep both paths reading it.
///
/// The feed pages in as it scrolls, so build runs often: prefer const
/// children and keep work out of `build`.

class HomePage extends ConsumerStatefulWidget with DesktopWidePage {
  const HomePage({super.key});
  @override
  ConsumerState<HomePage> createState() => _HomePageState();
}

class _HomePageState extends ConsumerState<HomePage> with TickerProviderStateMixin {
  final ScrollController _scrollController = ScrollController();
  late final AnimationController _dieCtrl;
  late final Animation<double> _dieScale;
  late final Animation<double> _dieRotation;
  // Pull-to-refresh: trigger the reload on a modest overscroll (~90px) instead
  // of Flutter's stock ~25%-of-viewport threshold, so it's easy to reach.
  final GlobalKey<RefreshIndicatorState> _refreshKey =
      GlobalKey<RefreshIndicatorState>();
  bool _pullArmed = false;

  @override
  void initState() {
    super.initState();
    // If a desktop auto-update just restarted Auvy, tell the user why once
    // the splash screen has cleared.
    Future.delayed(const Duration(milliseconds: 1800), () async {
      if (!mounted) return;
      final themeColor = ref.read(themeProvider);
      await UpdaterService.announceIfJustUpdated(context, themeColor);
    });

    // Startup update check:
    //  • macOS & Windows: always checks on launch and auto-updates in place
    //    (download → verify → atomic swap → relaunch with "Auvy updated!").
    //  • Android: non-blocking dismissible banner gated by "Check on launch".
    //  • iOS: skipped (SideStore handles updates alongside 7-day refreshes).
    Future.delayed(const Duration(seconds: 2), () async {
      if (!mounted || Platform.isIOS) return;
      final themeColor = ref.read(themeProvider);
      if (Platform.isMacOS || Platform.isWindows) {
        UpdaterService.checkForUpdates(context, themeColor, autoInstall: true);
        return;
      }
      if (!await UpdateState.checkOnLaunch()) return;
      if (!mounted) return;
      UpdaterService.checkForUpdates(context, themeColor, reminderMode: true);
    });
    _scrollController.addListener(_onScroll);
    _scrollController.addListener(_maybePullRefresh);

    // One-time prompt to exempt Auvy from battery optimization, which stops some
    // devices (e.g. Samsung/One UI) cutting the network with the screen off and
    // stalling the next track.
    Future.delayed(const Duration(seconds: 5), () {
      if (mounted) BatteryOptimizationService.maybePromptOnce();
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _container = ProviderScope.containerOf(context, listen: false);
      ref.read(homeScrollControlProvider.notifier).state = _scrollToTop;
      // Second tap on the active Home tab → refresh the feed (see
      // MainLayout._onItemTapped). Same work as pull-to-refresh.
      ref.read(tabReloadControlProvider.notifier).update((m) => {
            ...m,
            0: () async {
              if (!mounted) return;
              _scrollToTop();
              await ref.read(homeProvider.notifier).refreshHome();
            },
          });
    });

    // Die roll: a single turn with a slight settle, kept subtle so it isn't the
    // loudest motion on the page.
    _dieCtrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 520));
    _dieScale = TweenSequence<double>([
      TweenSequenceItem(tween: Tween(begin: 1.0, end: 1.08), weight: 35),
      TweenSequenceItem(tween: Tween(begin: 1.08, end: 1.0), weight: 65),
    ]).animate(CurvedAnimation(parent: _dieCtrl, curve: Curves.easeInOut));
    _dieRotation = Tween<double>(begin: 0, end: 2 * 3.14159).animate(
        CurvedAnimation(parent: _dieCtrl, curve: Curves.easeOutCubic));
  }

  // Notification permission is requested ONCE in main._initBackgroundServices —
  // a second concurrent request from here raced it and threw PlatformException
  // ("A request for permissions is already running").

  void _rollDie() {
    HapticService.light();
    _dieCtrl.forward(from: 0.0).orCancel.then((_) {
      if (!mounted) return;
      final home = ref.read(homeProvider);

      // Pick uniformly with Random() below; a clock-based index would cycle
      // through the same few entries on repeated taps.
      final pool = <Song>[
        ...home.quickPicks,
        // When quickPicks is empty (cold start, feed still building), fall back to
        // recent tracks and feed songs; a toast explains if there is still nothing.
        if (home.quickPicks.isEmpty) ...[
          ...home.keepListening,
          for (final section in home.feedSections) ...section.songs,
        ],
      ];
      if (pool.isEmpty) {
        AnimatedToast.show(context,
            text: 'Nothing to pick from yet',
            icon: Icons.casino_rounded,
            color: ref.read(themeProvider));
        return;
      }
      ref
          .read(playerProvider.notifier)
          .playSong(pool[Random().nextInt(pool.length)], source: "Dice");
    }, onError: (_) {});
  }

  void _scrollToTop() {
    if (!mounted) return;
    if (_scrollController.hasClients) {
      _scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 400),
        curve: Curves.easeOut,
      );
    }
  }

  // Pull-to-refresh that fires ON RELEASE, not mid-drag: a pull past ~90px only
  // ARMS the gesture; the reload fires once the overscroll springs back to the
  // top (which only happens when the user lets go). So holding a long pull —
  // or pulling then easing back up before releasing — never triggers until
  // release, and the required pull is far shorter than Flutter's ~25%-of-screen
  // stock threshold.
  void _maybePullRefresh() {
    if (!_scrollController.hasClients) return;
    final p = _scrollController.position.pixels;
    if (p <= -90) {
      _pullArmed = true; // pulled far enough — wait for release
    } else if (_pullArmed && p >= -2) {
      _pullArmed = false; // sprang back to the top ⇒ released
      _refreshKey.currentState?.show(); // no-op if already refreshing
    }
  }



  void _onScroll() {
    final homeState = ref.read(homeProvider);
    
    if (_scrollController.position.pixels >= 
        _scrollController.position.maxScrollExtent - 1000) {
      if (!homeState.isFetchingMore && !homeState.hasReachedEnd) {
        ref.read(homeProvider.notifier).fetchNextSection();
      }
    }
  }

  Widget _buildGridSection(String key, String title, String subtitle, List<Song> songs) {
    if (songs.isEmpty) return const SizedBox.shrink();
    // The real (already-deduped) tracks only, never padded by repeating them.
    final limited = songs.take(28).toList();
    final notifier = ref.read(playerProvider.notifier);

    // The whole section as a queue, from its first song.
    final playAll = _PlayAllPill(onTap: () {
      HapticService.medium();
      notifier.playSong(limited.first,
          newQueue: limited, source: 'Home', locationName: title);
    });
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionHeader(title, trailing: playAll),
        FlowTrackLanes(
          key: PageStorageKey(key),
          songs: limited,
          onTap: (s, _) => notifier.playSong(s, source: "Home"),
        ),
        const SizedBox(height: 8),
      ],
    );
  }


  ProviderContainer? _container;

  @override
  void dispose() {
    final container = _container;
    _container = null;
    if (container != null) {
      try {
        if (container.read(homeScrollControlProvider) == _scrollToTop) {
          container.read(homeScrollControlProvider.notifier).state = null;
        }
        container.read(tabReloadControlProvider.notifier).update((m) {
          if (!m.containsKey(0)) return m;
          return {...m}..remove(0);
        });
      } catch (_) {}
    }
    _scrollController.dispose();
    _dieCtrl.dispose();
    super.dispose();
  }

  // Redirection Logic
  Future<void> _handleTitleTap(HomeSection section) async {
    HapticService.light();

    // Artist-anchored shelves ("More from X" / "Best of X") open that artist.
    if (section.type == 'artist') {
      // Uses the same prefix table as the header (see [_kSectionPrefixes]).
      final query = _bareSectionTitle(section.title);
      final service = ref.read(searchServiceProvider);
      final results = await service.search(query, 'artist');
      // Not results.first. Search ranks by popularity, not by identity, so
      // the top hit for a name can be a different artist entirely — a tribute
      // act, a "- Topic" channel for someone else, or simply a bigger artist
      // with a similar name.
      final match = SearchService.pickArtistMatch(results, query, (s) => s.title);
      if (match != null && mounted) {
        AppNavigation.push(context, ArtistPage(artist: match), name: AppNavigation.artistTag(match));
      } else if (mounted) {
        // Logs the query and the result, so a failure can be told apart: unknown
        // title format, empty search, or a genuine identity mismatch.
        print('WARN: artist shelf "${section.title}" -> query "$query" matched '
            'none of ${results.length} result(s): '
            '${results.take(4).map((s) => s.title).join(" | ")}');
        AnimatedToast.show(context, text: "Artist not found", icon: Icons.error_outline, color: Colors.red);
      }
      return;
    }

    // Everything else ("Take it easy", "All hits", mood mixes…) is a mix, not an
    // artist: open the section itself as a track list with Play/Shuffle.
    if (section.songs.isEmpty) return;
    AppNavigation.push(
        context, SectionPage(title: section.title, songs: section.songs));
  }

  @override
  Widget build(BuildContext context) {
    final isLoading      = ref.watch(homeProvider.select((s) => s.isLoading));
    final currentMood    = ref.watch(homeProvider.select((s) => s.currentMood));
    final quickPicks     = ref.watch(homeProvider.select((s) => s.quickPicks));
    final feedSections   = ref.watch(homeProvider.select((s) => s.feedSections));
    final isFetchingMore = ref.watch(homeProvider.select((s) => s.isFetchingMore));
    final themeColor     = ref.watch(themeProvider);
    // Deduped recents (by id AND title+artist) so the same track resolved under
    // different video ids doesn't appear twice in "Jump Back In". (The provider
    // itself listens to history, so no direct playerProvider.history watch here
    // — that watch rebuilt the entire page on every single play.)
    final keepListening = ref.watch(homeProvider.select((s) => s.keepListening));

    final bool moodActive = currentMood != 'All';
    final bool coldAndEmpty = isLoading &&
        keepListening.isEmpty && quickPicks.isEmpty && feedSections.isEmpty;

    return DynamicBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        resizeToAvoidBottomInset: false,
        body: RepaintBoundary(
          child: Stack(
            children: [
              Positioned.fill(
                child: GestureDetector(
                  onTap: () => ref.read(activeOverlayIdProvider.notifier).state = null,
                  behavior: HitTestBehavior.opaque,
                  child: const SizedBox.expand(),
                ),
              ),

              RefreshIndicator(
                key: _refreshKey,
                displacement: 40,
                color: themeColor,
                backgroundColor: const Color(0xFF2A2A2A),
                strokeWidth: 3.0,
                onRefresh: () async {
                  HapticService.medium();
                  await ref.read(homeProvider.notifier).refreshHome();
                },
                child: CustomScrollView(
                  controller: _scrollController,
                  physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                  slivers: [
                    // HEADER: personalized greeting
                    SliverToBoxAdapter(child: _buildHeader(context, MediaQuery.paddingOf(context).top)),

                    // Mood / filter chips
                    SliverToBoxAdapter(child: _buildMoodChips(currentMood, themeColor)),

                    // iOS: the SideStore signature is about to run out (or the
                    // one-time offer of reminders). Nothing otherwise.
                    const SliverToBoxAdapter(child: SigningReminderCard()),

                    // Subtle loading bar
                    if (isLoading && !coldAndEmpty)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
                          child: LinearProgressIndicator(color: themeColor, backgroundColor: Colors.white10, minHeight: 2),
                        ),
                      ),

                    // Cold start: skeleton shell instead of a lone spinner
                    if (coldAndEmpty) ...[
                      SliverToBoxAdapter(child: _buildMosaicSkeleton()),
                      SliverToBoxAdapter(child: _buildRailSkeleton()),
                      SliverToBoxAdapter(child: _buildRailSkeleton()),
                    ] else ...[
                      // Jump back in: a mosaic on the computer, Flow's
                      // "Listen again" shelf of cards on a phone.
                      SliverToBoxAdapter(child: _buildMosaicGrid(keepListening)),

                      // QUICK ACTIONS (Die, Podcast, Radio): the computer's
                      // row; a phone has them at the start of the chip row.

                      // When a mood chip is active its results come FIRST —
                      // that's what the user just asked for.
                      if (moodActive)
                        ..._buildFeedSlivers(feedSections, isFetchingMore, themeColor),

                      // A phone follows Flow's order: Speed dial, Rediscover
                      // and the artists come before Quick picks.
                      ...[
                        SliverToBoxAdapter(
                          child: Consumer(
                            builder: (_, ref, __) =>
                                _buildSpeedDial(ref.watch(homeProvider.select((s) => s.speedDial))),
                          ),
                        ),
                        // New releases from artists the listener follows.
                        const SliverToBoxAdapter(child: _NewReleasesShelf()),
                        SliverToBoxAdapter(
                          child: Consumer(
                            builder: (_, ref, __) => _buildCardRail('Rediscover', '',
                                ref.watch(homeProvider.select((s) => s.forgottenFavorites))),
                          ),
                        ),
                        const SliverToBoxAdapter(child: _YourArtistsShelf()),
                      ],

                      // QUICK PICKS: made-for-you pager
                      SliverToBoxAdapter(
                        child: _buildGridSection('quickpicks', 'Quick picks', 'Made for you', quickPicks),
                      ),

                      // Weekly Discovery: the built-in playlist rebuilt every Monday
                      // (see KeepFreshNotifier). Nothing until there is a list.
                      SliverToBoxAdapter(
                        child: Consumer(
                          builder: (_, ref, __) {
                            final weekly = ref.watch(libraryProvider
                                .select((s) => s.playlistSongs[kWeeklyDiscoveryTitle]));
                            if (weekly == null || weekly.isEmpty) {
                              return const SizedBox.shrink();
                            }
                            return _buildCardRail(
                              kWeeklyDiscoveryTitle,
                              'New for you every Monday',
                              weekly,
                              onHeaderTap: () {
                                final row = ref
                                    .read(libraryProvider)
                                    .allItems
                                    .where((i) => i.title == kWeeklyDiscoveryTitle)
                                    .firstOrNull;
                                if (row == null) return;
                                AppNavigation.push(
                                    context, PlaylistPage(libraryPlaylist: row),
                                    name: AppNavigation.playlistTag(row.title));
                              },
                            );
                          },
                        ),
                      ),

                      // RAILS: most played / rediscover (the computer's place
                      // for them; a phone has them above Quick picks).

                      // On this day: songs first played on today's date in an earlier year.
                      // Computed locally from existing history (no request), and renders nothing
                      // when there is no match.
                      SliverToBoxAdapter(
                        child: Consumer(
                          builder: (_, ref, __) {
                            final shelf = ref.watch(onThisDayProvider);
                            if (shelf.isEmpty) return const SizedBox.shrink();
                            return _buildCardRail(
                                'On This Day', shelf.subtitle, shelf.songs);
                          },
                        ),
                      ),

                      // DISCOVERY FEED (infinite)
                      if (!moodActive)
                        ..._buildFeedSlivers(feedSections, isFetchingMore, themeColor),
                    ],

                    const SliverToBoxAdapter(child: SizedBox(height: 160)),
                  ],
                ),
              ),
              // Keep status-bar clock/icons legible as content scrolls beneath
              // the transparent system bar on phones.
              if (!DesktopShell.computer(context) && MediaQuery.paddingOf(context).top > 0)
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  height: MediaQuery.paddingOf(context).top + 14,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            FlowMotion.background(ref).withValues(alpha: 0.94),
                            FlowMotion.background(ref).withValues(alpha: 0.65),
                            FlowMotion.background(ref).withValues(alpha: 0.0),
                          ],
                          stops: const [0.0, 0.55, 1.0],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  // Header
  Widget _buildHeader(BuildContext context, double topInset) {
    // Explicit status-bar inset: a SafeArea inside a scroll view sliver sees the
    // top padding already consumed, so the inset is measured outside the scroll
    // view and passed in.
    // The computer layout keeps the greeting as one quiet line and no large
    // name: the sidebar already names the page and the account.
    return Padding(
        padding: EdgeInsets.fromLTRB(20, topInset + (4), 8, 0),
        child: Row(
          children: [
            const Expanded(
                child: Text('HOME',
                    style: TextStyle(
                        color: AuvyTokens.textPrimary,
                        fontSize: 22,
                        fontWeight: FontWeight.w400)),
              ),

            // Computers have no pull-to-refresh gesture: offer a quiet refresh
            // button in the header instead.
            if (DesktopShell.computer(context))
              IconButton(
                tooltip: 'Refresh Home',
                onPressed: () {
                  HapticService.selection();
                  ref.read(homeProvider.notifier).refreshHome();
                },
                icon: Icon(
                  Icons.refresh_rounded,
                  color: Colors.white.withValues(alpha: 0.72),
                  size: 22,
                ),
              ),

            // What's New: releases and episodes from what the listener follows. The
            // dot says something arrived since the page was last opened.
            Consumer(builder: (_, ref, __) {
              final themeColor = ref.watch(themeProvider);
              final unseen = ref.watch(whatsNewProvider.select((s) => s.unseen));
              return IconButton(
                tooltip: unseen > 0 ? "What's New ($unseen new)" : "What's New",
                onPressed: () {
                  HapticService.selection();
                  AppNavigation.push(context, const WhatsNewPage(), name: 'whats-new');
                },
                icon: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Icon(
                      unseen > 0
                          ? Icons.notifications_rounded
                          : Icons.notifications_none_rounded,
                      color: Colors.white.withOpacity(0.72),
                      size: 24,
                    ),
                    if (unseen > 0)
                      Positioned(
                        right: 1,
                        top: 1,
                        child: Container(
                          width: 9,
                          height: 9,
                          decoration: BoxDecoration(
                            color: themeColor,
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.black, width: 1.5),
                          ),
                        ),
                      ),
                  ],
                ),
              );
            }),

            // Listen Together. The player page (its other entry point) needs a current
            // track, so this header button is the only way to start a session before
            // anything has played.
            Consumer(builder: (_, ref, __) {
              final themeColor = ref.watch(themeProvider);
              // Live sessions get the theme colour so an active room is
              // obvious from the feed without opening anything.
              final active = ref.watch(
                  listenTogetherProvider.select((s) => s.active));
              return IconButton(
                tooltip: active
                    ? 'Listen Together — session active'
                    : 'Listen Together',
                onPressed: () {
                  HapticService.selection();
                  showListenTogetherSheet(context);
                },
                icon: Icon(
                  active
                      ? Icons.people_alt_rounded
                      : Icons.people_outline_rounded,
                  color: active ? themeColor : Colors.white.withOpacity(0.72),
                  size: 24,
                ),
              );
            }),
          ],
        ),
    );
  }


  Widget _buildMoodChips(String currentMood, Color themeColor) {
    // On a computer the row fades and offers an arrow where it runs past the
    // window, rather than cutting a chip through at the edge.
    // A phone: the places Auvy has beyond Flow's music tab (Podcasts, Radio,
    // Audiobooks) as three joined tiles in the accent's container colour, so
    // they are hard to miss. No mood filters on a phone.
    final tones = AccentTones.of(themeColor);
    // Shared out across a phone's width; a fixed width each on a computer,
    // where an equal share of the window stretched them into long bars.
    final computer = DesktopShell.computer(context);
    Widget place(String label, IconData icon, BorderRadius radius, VoidCallback onTap) =>
        _hubSlot(computer,
          StreamexTiltCard(
            borderRadius: radius,
            maxTiltDeg: 6.0,
            hoverScale: 1.025,
            restBorderAlpha: 0.0,
            showRestShadow: false,
            child: Semantics(
              button: true,
              label: label,
              excludeSemantics: true,
              child: Material(
                color: tones.secondaryContainer,
                borderRadius: radius,
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  hoverColor: computer ? Colors.transparent : null,
                  highlightColor: computer ? Colors.transparent : null,
                  onTap: () {
                    HapticService.selection();
                    onTap();
                  },
                  child: SizedBox(
                    height: 44,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(icon, color: tones.onSecondaryContainer, size: 18),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  color: tones.onSecondaryContainer,
                                  fontSize: AuvyTokens.fontSm,
                                  fontWeight: FontWeight.w600)),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
    const full = Radius.circular(22);
    const edge = Radius.circular(8);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
      child: Row(
        children: [
          place('Podcasts', Icons.podcasts_rounded,
              const BorderRadius.horizontal(left: full, right: edge),
              () => AppNavigation.push(context, const PodcastPage(), name: AppNavigation.podcastTag)),
          const SizedBox(width: 4),
          place('Radio', Icons.radio_rounded, const BorderRadius.all(edge),
              () => AppNavigation.push(context, const RadioPage(), name: AppNavigation.radioTag)),
          const SizedBox(width: 4),
          place('Audiobooks', Icons.menu_book_rounded,
              const BorderRadius.horizontal(left: edge, right: full),
              () => AppNavigation.push(context, const AudiobooksPage(),
                  name: AppNavigation.audiobooksTag)),
        ],
      ),
    );
  }

  // Jump back in: compact mosaic.
  //
  // The pool mixes recent tracks with all-time most played. When two or more
  // pool tracks share a real album, the grid shows that album as one tile
  // (tap → album page). The first tile is always the current/most recent track.
  //
  // Returns up to 18 entries in page order (chunked into pages of 6 by
  // _buildMosaicGrid, deduplicated across all pages):
  //   0–5   recency-sorted mix.
  //   6–11  all-time most played, by play count (same album collapse).
  //   12–17 variety: remaining most-played interleaved with older recents,
  //         albums and playlists that didn't make earlier pages.
  List<_MosaicEntry> _buildMosaicEntries(
      List<Song> recents, List<RecentPlaylist> recentPlaylists) {
    final intel = ref.read(intelligenceProvider);

    bool realTrack(Song s) =>
        !s.id.startsWith('http') && s.albumTitle != 'Podcast' && s.albumTitle != 'RADIO';
    String sigOf(Song s) => '${s.title.toLowerCase()}|${s.artist.toLowerCase()}';

    // A track PLAYED FROM a collection (album/playlist) that is itself shown in
    // the mosaic is represented by that collection tile ONLY — suppress the
    // individual song so the same play never appears twice (song + collection).
    String normColl(String t) => t.toLowerCase().trim();
    final recentPlaylistKeys = {for (final p in recentPlaylists) p.key};
    final playOrigin = ref.read(recentPlaylistsProvider.notifier).origin;
    // Titles of ALBUMS the user played FROM (recorded in recents). The album tile
    // represents them, so their member tracks are suppressed from the song pool.
    // Matched by TITLE, not id, because the video→audio conform rewrites a
    // track's albumId (and deluxe / name-resolved ids don't always match the
    // recorded album id) — id matching alone let the track slip through next to
    // its album, and let a 2nd album tile with a mismatched id duplicate it.
    final shownAlbumTitles = <String>{
      for (final p in recentPlaylists)
        if (p.isAlbum && p.title.trim().isNotEmpty) normColl(p.title),
    };
    bool inShownAlbum(Song s) =>
        s.albumTitle.trim().isNotEmpty &&
        shownAlbumTitles.contains(normColl(s.albumTitle));
    bool isSubsumed(Song s) {
      if (inShownAlbum(s)) return true;
      final k = playOrigin[s.id] ?? playOrigin[sigOf(s)];
      return k != null && recentPlaylistKeys.contains(k);
    }

    final pool = <Song>[];
    final seenIds = <String>{};
    final seenSigs = <String>{};
    void addCandidate(Song s) {
      if (!realTrack(s) || s.image.isEmpty) return;
      if (isSubsumed(s)) return;
      final sig = sigOf(s);
      if (seenIds.contains(s.id) || seenSigs.contains(sig)) return;
      seenIds.add(s.id);
      seenSigs.add(sig);
      pool.add(s);
    }

    // What the listener came back to: a song autoplay put on in the
    // background counts once it is chosen, liked or played again (see
    // AutoplayHeard).
    final liked = ref.read(libraryProvider).likedSongIds;
    bool onlyAutoplayed(Song s) =>
        AutoplayHeard.contains(s.id) &&
        !liked.contains(s.id) &&
        (intel.playCounts[s.id] ?? 0) < 2;
    for (final s in recents) {
      if (onlyAutoplayed(s)) continue;
      addCandidate(s);
      if (pool.length >= 8) break;
    }
    final topPlayed = intel.playCounts.entries
        .where((e) => e.value >= 2 && intel.trackMetadata.containsKey(e.key))
        .toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    for (final e in topPlayed) {
      addCandidate(intel.trackMetadata[e.key]!);
      if (pool.length >= 14) break;
    }
    // Does this track belong to a GENUINE album — a real album id, not a single,
    // a placeholder, or a self-referential id? (Mirrors buildAlbumForSong.)
    // Title-only bundles are NOT real re-openable playlists, so they are NOT
    // grouped here — they stay individual songs. Real playlists come from the
    // recently-played store below (they alone carry a re-openable id).
    // Never spoken word: an episode's albumId is its feed and a chapter's is the
    // audiobook marker, and grouping them made an album tile that opened nothing
    // (chapters of different books even merged into one).
    bool hasRealAlbumId(Song s) =>
        !s.isSpokenWord &&
        s.albumId.isNotEmpty && s.albumId != 'null' && s.albumId != s.id;

    // When each item was last engaged with, so songs, albums and playlists can
    // be interleaved by true recency (the most recent thing leads the grid).
    int tsOf(Song s) => intel.lastPlayTimestamps[s.id] ?? 0;

    _MosaicEntry albumEntryFor(Song s) => _MosaicEntry.album(
          Album(
            id: s.albumId,
            title: s.albumTitle.trim(),
            image: s.image,
            releaseDate: s.releaseDate.isNotEmpty ? s.releaseDate : 'Unknown',
            recordType: 'album',
          ),
          s.artist,
          s,
        );

    // Only collapse into an ALBUM tile when 2+ of the given tracks share a
    // REAL album; order is preserved (the album sits where its first track was).
    List<_MosaicEntry> collapse(List<Song> songs) {
      final albumCounts = <String, int>{};
      for (final s in songs) {
        if (hasRealAlbumId(s)) {
          albumCounts[s.albumId] = (albumCounts[s.albumId] ?? 0) + 1;
        }
      }
      final out = <_MosaicEntry>[];
      final emittedAlbums = <String>{};
      for (final s in songs) {
        if (hasRealAlbumId(s) && (albumCounts[s.albumId] ?? 0) >= 2) {
          if (emittedAlbums.contains(s.albumId)) continue; // folded into its tile
          emittedAlbums.add(s.albumId);
          out.add(albumEntryFor(s));
        } else {
          out.add(_MosaicEntry.song(s));
        }
      }
      return out;
    }

    final candidates = <({_MosaicEntry entry, int ts})>[];
    for (final e in collapse(pool)) {
      if (e.isAlbum) {
        int albumTs = 0;
        for (final t in pool) {
          if (t.albumId == e.album!.id) {
            final v = tsOf(t);
            if (v > albumTs) albumTs = v;
          }
        }
        candidates.add((entry: e, ts: albumTs));
      } else {
        candidates.add((entry: e, ts: tsOf(e.song!)));
      }
    }

    // Real recently-played playlists AND albums — these reopen the EXACT
    // original (external browse id or library playlist), not a fabricated copy.
    for (final p in recentPlaylists) {
      if (p.image.isEmpty) continue;
      if (p.isAlbum && p.externalId != null) {
        // Opened albums become genuine album tiles (dedupes against albums
        // synthesized from played tracks via the same album id).
        candidates.add((
          entry: _MosaicEntry.album(
            Album(
              id: p.externalId!,
              title: p.title,
              image: p.image,
              releaseDate: 'Unknown',
              recordType: 'album',
            ),
            p.subtitle,
          ),
          ts: p.playedAt,
        ));
      } else {
        candidates.add((entry: _MosaicEntry.playlist(p), ts: p.playedAt));
      }
    }

    if (candidates.isEmpty) return const [];
    // Most-recent first — the top 6 fill page 1's 2×3 grid unchanged.
    candidates.sort((a, b) => b.ts.compareTo(a.ts));

    // Cross-PAGE identity dedupe: each song id / album id / playlist key shows
    // on exactly one page. An emitted ALBUM folds its member songs, and a song
    // shown solo blocks its album tile later — never the same artwork twice.
    final entries = <_MosaicEntry>[];
    final usedSongIds = <String>{};
    final usedSigs = <String>{};
    final usedAlbumIds = <String>{}; // emitted as album tiles
    final soloAlbumIds = <String>{}; // already represented by a solo song tile
    final usedPlaylistKeys = <String>{};
    // Collection identity by TITLE too — catches the same album/playlist showing
    // twice under DIFFERENT ids (recents id vs the tracks' albumId; a playlist
    // opened both externally and from the library). This is what kills the
    // "duplicate album/playlist" tiles.
    final usedCollectionTitles = <String>{};
    bool canEmit(_MosaicEntry e) {
      if (e.isAlbum) {
        return !usedAlbumIds.contains(e.album!.id) &&
            !soloAlbumIds.contains(e.album!.id) &&
            !usedCollectionTitles.contains(normColl(e.album!.title));
      }
      if (e.isPlaylist) {
        return !usedPlaylistKeys.contains(e.playlist!.key) &&
            !usedCollectionTitles.contains(normColl(e.playlist!.title));
      }
      final s = e.song!;
      return !usedSongIds.contains(s.id) &&
          !usedSigs.contains(sigOf(s)) &&
          !(hasRealAlbumId(s) && usedAlbumIds.contains(s.albumId)) &&
          // A song whose album is shown as an album tile (by title) is hidden.
          !(s.albumTitle.trim().isNotEmpty &&
              usedCollectionTitles.contains(normColl(s.albumTitle)));
    }

    void emit(_MosaicEntry e) {
      entries.add(e);
      if (e.isAlbum) {
        usedAlbumIds.add(e.album!.id);
        if (e.album!.title.trim().isNotEmpty) {
          usedCollectionTitles.add(normColl(e.album!.title));
        }
      } else if (e.isPlaylist) {
        usedPlaylistKeys.add(e.playlist!.key);
        if (e.playlist!.title.trim().isNotEmpty) {
          usedCollectionTitles.add(normColl(e.playlist!.title));
        }
      } else {
        usedSongIds.add(e.song!.id);
        usedSigs.add(sigOf(e.song!));
        if (hasRealAlbumId(e.song!)) soloAlbumIds.add(e.song!.albumId);
      }
    }

    // Page 1: the recency mix.
    for (final c in candidates) {
      if (entries.length >= 6) break;
      if (canEmit(c.entry)) emit(c.entry);
    }

    // Page 2 — all-time most played in play-count order, rebuilt from the FULL
    // ranking (not the recency-capped pool) so heavy favorites that lost the
    // recency race still surface. Whatever doesn't fit becomes page-3 fodder.
    final mpSongs = <Song>[];
    final mpIds = <String>{};
    final mpSigs = <String>{};
    for (final e in topPlayed) {
      final s = intel.trackMetadata[e.key]!;
      if (!realTrack(s) || s.image.isEmpty) continue;
      if (isSubsumed(s)) continue; // represented by its collection tile
      if (mpIds.contains(s.id) || mpSigs.contains(sigOf(s))) continue;
      if (!canEmit(_MosaicEntry.song(s))) continue; // already shown on page 1
      mpIds.add(s.id);
      mpSigs.add(sigOf(s));
      mpSongs.add(s);
      if (mpSongs.length >= 14) break;
    }
    final mpLeftovers = <_MosaicEntry>[];
    for (final e in collapse(mpSongs)) {
      if (entries.length < 12 && canEmit(e)) {
        emit(e);
      } else {
        mpLeftovers.add(e);
      }
    }

    // Page 3 — remaining most-played interleaved with the older recents /
    // albums / playlists page 1 had no room for (still recency-ordered).
    final recencyLeftovers = candidates.skip(6).map((c) => c.entry).toList();
    final mixed = <_MosaicEntry>[];
    for (var i = 0; i < mpLeftovers.length || i < recencyLeftovers.length; i++) {
      if (i < mpLeftovers.length) mixed.add(mpLeftovers[i]);
      if (i < recencyLeftovers.length) mixed.add(recencyLeftovers[i]);
    }
    for (final e in mixed) {
      if (entries.length >= 18) break;
      if (canEmit(e)) emit(e);
    }

    return entries;
  }

  Widget _buildMosaicGrid(List<Song> recents) {
    // Watch so the grid refreshes when a playlist is opened/recorded.
    final recentPlaylists = ref.watch(recentPlaylistsProvider);

    // Hide recent playlist tiles whose library playlist was deleted or renamed.
    //
    // Filtered at render time rather than removed from the store, so undoing a
    // delete brings the tile back too. Only library playlists are checked; an
    // entry with an `externalId` opens independently of the library.
    //
    // An empty library means "not loaded yet", not "everything was deleted":
    // Home can build before the library has loaded, so with nothing to check
    // against every tile is shown.
    final libraryTitles = ref
        .watch(libraryProvider.select((s) => s.allItems.map((i) => i.title).toSet()));
    final live = libraryTitles.isEmpty
        ? recentPlaylists
        : recentPlaylists.where((p) {
            final t = p.libraryTitle;
            if (t == null || t.trim().isEmpty) return true;
            return libraryTitles.contains(t);
          }).toList();

    final entries = _buildMosaicEntries(recents, live);
    // A phone shows them as Flow's "Listen again": a shelf of cards, led by
    // the Surprise card (a random pick).
    {
      final computer = DesktopShell.computer(context);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionHeader('Listen again'),
          DesktopHorizontalRail(
            height: computer ? _kCardRailHeight + 18 : _kCardRailHeight,
            builder: (context, ctrl) => ListView.builder(
              controller: ctrl,
              scrollDirection: Axis.horizontal,
              clipBehavior: computer ? Clip.none : Clip.hardEdge,
              padding: EdgeInsets.fromLTRB(16, computer ? 10 : 0, 16, computer ? 8 : 0),
              physics: const BouncingScrollPhysics(),
              itemCount: entries.length + 1,
              itemBuilder: (context, i) => i == 0
                  ? _surpriseCard()
                  : _ListenAgainCard(
                      entry: entries[i - 1], onTap: () => _openMosaicEntry(entries[i - 1])),
            ),
          ),
        ],
      );
    }
  }


  /// The Surprise card: shaped like a song card, a die on the accent's
  /// container colour; a tap rolls it and plays something random.
  Widget _surpriseCard() {
    final tones = AccentTones.of(ref.read(themeProvider));
    const art = 136.0;
    return Container(
      width: art,
      margin: const EdgeInsets.only(right: 12),
      child: DesktopHover(
        builder: (context, hovered) => Semantics(
          button: true,
          label: 'Surprise me',
          child: GestureDetector(
            onTap: _rollDie,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                StreamexArtworkHover(
                  hovered: hovered,
                  borderRadius: ListeningPolicy.roundArtwork(16),
                  width: art,
                  height: art,
                  artwork: Container(
                    width: art,
                    height: art,
                    color: tones.primaryContainer,
                    child: AnimatedBuilder(
                      animation: _dieCtrl,
                      builder: (_, child) => Transform.scale(
                        scale: _dieScale.value,
                        child: Transform.rotate(angle: _dieRotation.value, child: child),
                      ),
                      child: Icon(Icons.casino_rounded, color: tones.onPrimaryContainer, size: 56),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                const Text('Surprise me',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Colors.white, fontSize: AuvyTokens.fontLg)),
                const SizedBox(height: 2),
                const Text('Something random',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: AuvyTokens.textSecondary, fontSize: AuvyTokens.fontMd)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Opens what a "Jump back in" entry stands for: an album page, the exact
  /// playlist it was played from, or the song itself.
  void _openMosaicEntry(_MosaicEntry entry) {
    final notifier = ref.read(playerProvider.notifier);
    if (entry.isAlbum) {
      HapticService.light();
      AppNavigation.push(
        context,
        AlbumPage(
          album: entry.album!,
          artistName: entry.artistName,
          fallbackTrack: entry.seed,
        ),
        name: AppNavigation.albumTag(entry.album!),
      );
    } else if (entry.isPlaylist) {
      HapticService.light();
      // Reopen the EXACT original playlist it was played from — an
      // external browse id, or a library playlist re-resolved by title.
      final p = entry.playlist!;
      AppNavigation.push(
        context,
        p.externalId != null
            ? PlaylistPage(
                externalId: p.externalId,
                externalTitle: p.title,
                externalImage: p.image,
                externalSubtitle: p.subtitle,
              )
            : PlaylistPage(
                libraryPlaylist: LibraryItem(
                  title: p.libraryTitle ?? p.title,
                  subtitle: p.subtitle,
                  image: p.image,
                  dateAdded: DateTime.now(),
                ),
              ),
        name: AppNavigation.playlistTag(
            p.externalId ?? p.libraryTitle ?? p.title),
      );
    } else {
      notifier.playSong(entry.song!, source: 'Home');
    }
  }


  // Discovery feed: sections from the provider (fetchNextSection, moods,
  // curated mixes).
  List<Widget> _buildFeedSlivers(List<HomeSection> sections, bool isFetchingMore, Color themeColor) {
    return [
      SliverList(
        delegate: SliverChildBuilderDelegate(
          (context, i) {
            final sec = sections[i];
            final (title, kicker) = _splitSectionTitle(sec.title, sec.type);
            return _buildCardRail(
              title,
              kicker,
              sec.songs,
              onHeaderTap: (sec.type == 'artist' || sec.type == 'mix')
                  ? () => _handleTitleTap(sec)
                  : null,
            );
          },
          childCount: sections.length,
        ),
      ),
      // Shimmer rail while the next section loads in.
      if (isFetchingMore) SliverToBoxAdapter(child: _buildRailSkeleton()),
    ];
  }

  /// Shelf-title prefix → the kicker shown above the bare title.
  ///
  /// Both the header and the artist tap handler ([_handleTitleTap]) read this
  /// table, so a new shelf format can't be handled by one and missed by the
  /// other (which makes every artist tap fail with "Artist not found").
  /// The feed's kickers a phone still shows above a title: they say whose
  /// music a shelf is ("More from", "Best of"), which the title alone does not.
  static const Set<String> _feedKickers = {
    'For you', 'Best of', 'Your mix', 'Explore', 'More from', 'Daily mix',
    'Right now', 'Charts', 'New releases',
  };

  static const Map<String, String> _kSectionPrefixes = {
    'For You: ': 'For you',
    'Best of ': 'Best of',
    'Mix for ': 'Your mix',
    'Random: ': 'Explore',
    'More from ': 'More from',
    'Daily Mix: ': 'Daily mix',
  };

  /// [raw] without whichever shelf prefix it carries.
  static String _bareSectionTitle(String raw) {
    for (final key in _kSectionPrefixes.keys) {
      if (raw.startsWith(key)) return raw.substring(key.length);
    }
    return raw;
  }

  // "For You: Drake" → ("Drake", "FOR YOU"): the name becomes the header and the
  // prefix a small kicker above it. Unknown patterns get a generic kicker.
  (String, String) _splitSectionTitle(String raw, [String type = 'generic']) {
    // "Right Now" carries the day-part itself as its title ("Friday night"), so
    // the kicker names the feature rather than the usual "Curated for you".
    if (type == 'rightnow') return (raw, 'Right now');
    if (type == 'chart') return (raw, 'Charts');
    if (type == 'release') return (raw, 'New releases');
    for (final e in _kSectionPrefixes.entries) {
      if (raw.startsWith(e.key)) return (raw.substring(e.key.length), e.value);
    }
    return (raw, 'Curated for you');
  }

  /// The most played songs as three rows of compact tiles that scroll
  /// sideways, led by a tile that shuffles them all (after Flow's speed dial).
  Widget _buildSpeedDial(List<Song> songs) {
    if (songs.isEmpty) return const SizedBox.shrink();
    final notifier = ref.read(playerProvider.notifier);
    final themeColor = ref.watch(themeProvider);
    const rowHeight = 64.0, gap = 8.0;
    final tiles = songs.take(17).toList();
    // Two tiles across on a phone, more in a wide window; the next column
    // peeks in so the row reads as scrollable.
    final width = MediaQuery.sizeOf(context).width;
    final columns = (width / 300).floor().clamp(2, 4);
    // Up to three rows, but only as many as the tiles fill across: a short
    // history lies in one row instead of leaving empty rows below it.
    final rows = ((tiles.length + 1) / columns).ceil().clamp(1, 3);
    final cell = (width - 32 - gap * columns) / columns - 12 / columns;

    final computer = DesktopShell.computer(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionHeader('Speed dial'),
        DesktopHorizontalRail(
          height: rowHeight * rows + gap * (rows - 1) + (computer ? 16 : 0),
          arrowVerticalAlignment: 0.0,
          builder: (context, ctrl) => GridView.builder(
            controller: ctrl,
            scrollDirection: Axis.horizontal,
            clipBehavior: computer ? Clip.none : Clip.hardEdge,
            padding: EdgeInsets.fromLTRB(16, computer ? 8 : 0, 16, computer ? 8 : 0),
            physics: const BouncingScrollPhysics(),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: rows,
              mainAxisExtent: cell,
              mainAxisSpacing: gap,
              crossAxisSpacing: gap,
            ),
            itemCount: tiles.length + 1,
            itemBuilder: (context, i) {
              if (i == 0) {
                return _SpeedDialShuffle(
                  accent: themeColor,
                  onTap: () {
                    HapticService.medium();
                    final shuffled = songs.toList()..shuffle();
                    notifier.playSong(shuffled.first,
                        newQueue: shuffled, source: 'Home', locationName: 'Speed Dial');
                  },
                );
              }
              final song = tiles[i - 1];
              return _SpeedDialTile(
                song: song,
                onTap: () => notifier.playSong(song, source: 'Home'),
              );
            },
          ),
        ),
      ],
    );
  }

  /// A phone's section header, Flow's: the title alone at 22, an optional
  /// small line above it, an optional action at the end.
  Widget _sectionHeader(String title, {String kicker = '', Widget? trailing, VoidCallback? onTap}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 22, 12, 10),
      child: Semantics(
        button: onTap != null,
        label: title,
        child: GestureDetector(
          onTap: onTap,
          behavior: HitTestBehavior.opaque,
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (kicker.isNotEmpty) ...[
                      Text(kicker,
                          style: const TextStyle(
                              color: AuvyTokens.textSecondary, fontSize: AuvyTokens.fontSm)),
                      const SizedBox(height: 2),
                    ],
                    Text(title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: AuvyTokens.textPrimary,
                            fontSize: 22,
                            fontWeight: FontWeight.w500)),
                  ],
                ),
              ),
              if (trailing != null) trailing,
              if (onTap != null && trailing == null)
                const Icon(Icons.arrow_forward_rounded, color: AuvyTokens.textPrimary, size: 24),
            ],
          ),
        ),
      ),
    );
  }

  // Horizontal card rail
  Widget _buildCardRail(String title, String subtitle, List<Song> songs, {VoidCallback? onHeaderTap}) {
    if (songs.isEmpty) return const SizedBox.shrink();
    final notifier = ref.read(playerProvider.notifier);
    {
      final computer = DesktopShell.computer(context);
      // Flow's shelf: the title, then square cards.
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionHeader(title,
              kicker: _feedKickers.contains(subtitle) ? subtitle : '', onTap: onHeaderTap),
          DesktopHorizontalRail(
            height: computer ? _kCardRailHeight + 18 : _kCardRailHeight,
            builder: (context, ctrl) => ListView.builder(
              controller: ctrl,
              scrollDirection: Axis.horizontal,
              clipBehavior: computer ? Clip.none : Clip.hardEdge,
              padding: EdgeInsets.fromLTRB(16, computer ? 10 : 0, 16, computer ? 8 : 0),
              physics: const BouncingScrollPhysics(),
              itemCount: songs.length,
              itemBuilder: (context, i) => _HomeSongTile(
                song: songs[i],
                onTap: () => notifier.playSong(songs[i], source: 'Home'),
              ),
            ),
          ),
        ],
      );
    }

  }

  // SKELETONS (cold start / feed loading)
  Widget _buildMosaicSkeleton() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
      child: Column(
        children: List.generate(3, (row) => Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Row(
            children: const [
              Expanded(child: SkeletonLoader(width: double.infinity, height: 64, borderRadius: 14)),
              SizedBox(width: 10),
              Expanded(child: SkeletonLoader(width: double.infinity, height: 64, borderRadius: 14)),
            ],
          ),
        )),
      ),
    );
  }

  Widget _buildRailSkeleton() {
    // The rail's own sizes (see _buildCardRail), so the feed doesn't jump when
    // it arrives.
    final art = 156.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(20, 28, 20, 12),
          child: SkeletonLoader(width: 160, height: 20, borderRadius: 6),
        ),
        SizedBox(
          height: 212,
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 20),
            physics: const NeverScrollableScrollPhysics(),
            itemCount: 4,
            itemBuilder: (_, __) => Padding(
              padding: const EdgeInsets.only(right: 14),
              child: SkeletonLoader(width: art, height: art, borderRadius: 14),
            ),
          ),
        ),
      ],
    );
  }
  
}

enum _MosaicKind { song, album, playlist }


/// A mosaic tile's cover, with a user-chosen override applied.
///
/// Playlist covers are keyed `playlist:<title>`, the same key playlist_page
/// writes when a cover is picked. select() narrows the watch to this one
/// key, so only this tile repaints when it changes.
String _entryImage(WidgetRef ref, _MosaicEntry entry) {
  final title = entry.kind == _MosaicKind.playlist
      ? entry.playlist?.libraryTitle ?? entry.playlist?.title
      : null;
  if (title == null || title.trim().isEmpty) return entry.image;
  final override = ref.watch(
      artworkOverrideProvider.select((m) => m['playlist:${title.trim()}']));
  if (override == null || override.isEmpty) return entry.image;
  return override;
}

/// One cell of the Jump Back In mosaic, and which kind it is:
///   • song     — a single playable track.
///   • album    — a real album (2+ pooled tracks sharing a real album id).
///   • playlist — a recently played playlist (external or library) that
///                reopens the original.
class _MosaicEntry {
  final _MosaicKind kind;
  final Song? song;               // song tile
  final Album? album;             // album tile
  final String artistName;        // album navigation
  final Song? seed;               // fallbackTrack for the album page
  final RecentPlaylist? playlist; // playlist tile → reopens the original

  const _MosaicEntry.song(Song this.song)
      : kind = _MosaicKind.song,
        album = null,
        artistName = '',
        seed = null,
        playlist = null;

  const _MosaicEntry.album(Album this.album, this.artistName, [this.seed])
      : kind = _MosaicKind.album,
        song = null,
        playlist = null;

  const _MosaicEntry.playlist(RecentPlaylist this.playlist)
      : kind = _MosaicKind.playlist,
        song = null,
        album = null,
        artistName = '',
        seed = null;

  bool get isAlbum => kind == _MosaicKind.album;
  bool get isPlaylist => kind == _MosaicKind.playlist;
  bool get isSong => kind == _MosaicKind.song;

  /// The image the entry was RECORDED with.
  ///
  /// A snapshot, not a live value — for a playlist this is the cover copied
  /// in when the play was recorded. Anything rendering a tile should go through
  /// [_entryImage], which lets a user-chosen cover override it; this getter is
  /// the fallback that runs when there is no override.
  String get image {
    switch (kind) {
      case _MosaicKind.album:
        return album!.image;
      case _MosaicKind.playlist:
        return playlist!.image;
      case _MosaicKind.song:
        return song!.image;
    }
  }

  String get title {
    switch (kind) {
      case _MosaicKind.album:
        return album!.title;
      case _MosaicKind.playlist:
        return playlist!.title;
      case _MosaicKind.song:
        return song!.title;
    }
  }
}


// Discovery-rail card: 156px artwork, title + artist. Select-based playing
// state so a card only rebuilds when ITS song starts/stops.
class _HomeSongTile extends ConsumerWidget {
  final Song song;
  final VoidCallback onTap;
  const _HomeSongTile({required this.song, required this.onTap});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Show the audio track's square cover + clean title once resolved; playback
    // still targets the original row (onTap) so queue logic is unchanged.
    final display = conformedForDisplay(ref, song);
    final isCurrent = watchIsCurrentRow(
      ref,
      rowId: song.id,
      altId: display.id,
      title: display.title,
      artist: song.displayArtist,
      duration: song.duration,
    );
    final isPlaying = isCurrent && ref.watch(playerProvider.select((p) => p.isPlaying));
    // In the computer layout the covers are larger, the size of the shelves
    // in Liner and Cider; on a phone 156.
    final art = 136.0;

    return Container(
      width: art,
      margin: const EdgeInsets.only(right: 14),
      child: DesktopHover(
        builder: (context, hovered) => HoldToOpen(
          borderRadius: BorderRadius.circular(ListeningPolicy.roundArtwork(14)),
          onHold: () => ContentMenus.showSongMenu(context, song, ref),
          child: GestureDetector(
            onTap: () {
              if (isCurrent && DesktopShell.computer(context)) {
                ref.read(playerProvider.notifier).togglePlay();
                return;
              }
              onTap();
            },
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                StreamexArtworkHover(
                  hovered: hovered,
                  borderRadius: ListeningPolicy.roundArtwork(16),
                  width: art,
                  height: art,
                  showPlayOverlay: true,
                  isPlaying: isPlaying,
                  artwork: AuvyImage(path: display.image, width: art, height: art, fit: BoxFit.cover),
                  overlay: DesktopShell.computer(context)
                      ? null
                      : NowPlayingArtOverlay(
                          rowId: song.id,
                          altId: display.id,
                          title: display.title,
                          artist: song.displayArtist,
                          duration: song.duration,
                          size: art,
                          borderRadius: 0,
                          barSize: 16),
                ),
            const SizedBox(height: 8),
            NowPlayingTitle(
              title: display.title,
              rowId: song.id,
              altId: display.id,
              artist: song.displayArtist,
              duration: song.duration,
              style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w400,
                  fontSize: AuvyTokens.fontLg),
            ),
            const SizedBox(height: 2),
            // Flexible so oversized system font scales compress instead of
            // painting overflow stripes.
            Flexible(
              child: ExplicitArtistLine(
                isExplicit: song.isExplicit == true,
                text: song.displayArtist,
                style: TextStyle(
                    color: Colors.white.withOpacity(0.72),
                    fontSize: AuvyTokens.fontMd),
                badgeSize: 11,
              ),
            ),
          ],
        ),
      ))),
    );
  }
}

/// A phone's shelf height: a 136 card, its gap and two lines of text, with
/// slack for device font metrics.
const double _kCardRailHeight = 196;

/// A "Listen again" card: the entry's cover, its name, and what it is.
class _ListenAgainCard extends ConsumerWidget {
  const _ListenAgainCard({required this.entry, required this.onTap});
  final _MosaicEntry entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final Song? display = entry.isSong ? conformedForDisplay(ref, entry.song!) : null;
    final bool isCurrent = entry.isSong &&
        watchIsCurrentRow(
          ref,
          rowId: entry.song!.id,
          altId: display?.id,
          title: display?.title ?? entry.song!.title,
          artist: entry.song!.displayArtist,
          duration: entry.song!.duration,
        );
    final bool isPlaying =
        isCurrent && ref.watch(playerProvider.select((p) => p.isPlaying));
    const art = 136.0;
    final kind = entry.isAlbum
        ? 'Album'
        : entry.isPlaylist
            ? 'Playlist'
            : (entry.song?.displayArtist ?? '');
    return Container(
      width: art,
      margin: const EdgeInsets.only(right: 12),
      child: DesktopHover(
        builder: (context, hovered) => GestureDetector(
          onTap: () {
            HapticService.light();
            if (isCurrent && DesktopShell.computer(context)) {
              ref.read(playerProvider.notifier).togglePlay();
              return;
            }
            onTap();
          },
          onLongPress: entry.isSong
              ? () => ContentMenus.showSongMenu(context, entry.song!, ref)
              : null,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              StreamexArtworkHover(
                hovered: hovered,
                borderRadius: ListeningPolicy.roundArtwork(16),
                width: art,
                height: art,
                showPlayOverlay: entry.isSong,
                isPlaying: isPlaying,
                artwork: AuvyImage(
                    path: display?.image ?? _entryImage(ref, entry),
                    width: art,
                    height: art,
                    fit: BoxFit.cover),
                overlay: (entry.isSong && !DesktopShell.computer(context))
                    ? NowPlayingArtOverlay(
                        rowId: entry.song!.id,
                        altId: display?.id,
                        title: display?.title ?? entry.song!.title,
                        artist: entry.song!.displayArtist,
                        duration: entry.song!.duration,
                        size: art,
                        borderRadius: 0,
                        barSize: 16,
                      )
                    : null,
              ),
              const SizedBox(height: 8),
              if (entry.isSong)
                NowPlayingTitle(
                  title: display?.title ?? entry.title,
                  rowId: entry.song!.id,
                  altId: display?.id,
                  artist: entry.song!.displayArtist,
                  duration: entry.song!.duration,
                  style: const TextStyle(color: Colors.white, fontSize: AuvyTokens.fontLg),
                )
              else
                Text(display?.title ?? entry.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, fontSize: AuvyTokens.fontLg)),
              const SizedBox(height: 2),
              Text(kind,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      color: AuvyTokens.textSecondary, fontSize: AuvyTokens.fontMd)),
            ],
          ),
        ),
      ),
    );
  }
}

/// The artists the listener follows, as Flow's artist shelf: round, softly
/// scalloped portraits with the name under each. Nothing when none are
/// followed.
/// Home's New releases: what artists the listener follows have put out
/// lately, newest first, from What's New (which also notifies about them).
/// Unseen ones carry a dot; the title opens What's New.
class _NewReleasesShelf extends ConsumerWidget {
  const _NewReleasesShelf();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(whatsNewProvider);
    final now = DateTime.now();
    final releases = [
      for (final i in s.items)
        if (i.kind == WhatsNewKind.release && !i.isUpcoming(now)) i
    ]..sort((a, b) => b.dateMs.compareTo(a.dateMs));
    if (releases.isEmpty) return const SizedBox.shrink();
    return HubRail(
      title: 'New releases',
      accent: ref.watch(themeProvider),
      onSeeAll: () => AppNavigation.push(
          context, NewReleasesPage(releases: releases),
          name: 'new-releases'),
      items: [
        for (final r in releases.take(12))
          HubRailItem(
            art: hubArt(r.image),
            title: r.title,
            subtitle: '${r.source} • ${r.label}',
            dot: !s.seen.contains(r.key),
            onTap: () => openWhatsNewRelease(context, ref, r),
          ),
      ],
    );
  }
}

class _YourArtistsShelf extends ConsumerWidget {
  const _YourArtistsShelf();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final artists = ref.watch(libraryProvider.select((s) => s.subscribedArtists));
    if (artists.isEmpty) return const SizedBox.shrink();
    const size = 96.0;
    final computer = DesktopShell.computer(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 22, 12, 10),
          child: Text('Your artists',
              style: TextStyle(
                  color: AuvyTokens.textPrimary, fontSize: 22, fontWeight: FontWeight.w500)),
        ),
        DesktopHorizontalRail(
          height: size + (computer ? 48 : 34),
          builder: (context, ctrl) => ListView.separated(
            controller: ctrl,
            scrollDirection: Axis.horizontal,
            clipBehavior: computer ? Clip.none : Clip.hardEdge,
            padding: EdgeInsets.fromLTRB(16, computer ? 8 : 0, 16, computer ? 6 : 0),
            physics: const BouncingScrollPhysics(),
            itemCount: artists.length,
            separatorBuilder: (_, __) => const SizedBox(width: 14),
            itemBuilder: (context, i) {
              final a = artists[i];
              return DesktopHover(
                builder: (context, hovered) => GestureDetector(
                  onTap: () {
                    HapticService.light();
                    AppNavigation.push(context, ArtistPage(artist: a),
                        name: AppNavigation.artistTag(a));
                  },
                  child: SizedBox(
                    width: size,
                    child: Column(
                      children: [
                        StreamexTiltCard(
                          borderRadius: BorderRadius.circular(size / 2),
                          width: size,
                          height: size,
                          externalHover: hovered,
                          maxTiltDeg: 10.0,
                          hoverScale: 1.05,
                          restBorderAlpha: 0.0,
                          hoverBorderAlpha: 0.28,
                          showRestShadow: false,
                          clip: false,
                          child: ClipPath(
                            clipper: ExpressiveShapeClipper(ExpressiveShape.cookie12),
                            child: AuvyImage(path: a.image, width: size, height: size, fit: BoxFit.cover),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(a.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: Colors.white, fontSize: AuvyTokens.fontLg)),
                      ],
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
}

/// "Play all" beside a section's title: a quiet pill.
class _PlayAllPill extends StatelessWidget {
  const _PlayAllPill({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final computer = DesktopShell.computer(context);
    return StreamexTiltCard(
      borderRadius: BorderRadius.circular(24),
      maxTiltDeg: 5.0,
      hoverScale: 1.03,
      restBorderAlpha: 0.0,
      hoverBorderAlpha: 0.22,
      showRestShadow: false,
      child: Material(
        color: AuvyTokens.raised,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          hoverColor: computer ? Colors.transparent : null,
          highlightColor: computer ? Colors.transparent : null,
          onTap: onTap,
          child: const Padding(
            padding: EdgeInsets.fromLTRB(12, 8, 16, 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.play_arrow_rounded, size: 20, color: AuvyTokens.textPrimary),
                SizedBox(width: 6),
                Text('Play all',
                    style: TextStyle(
                        color: AuvyTokens.textPrimary,
                        fontSize: AuvyTokens.fontMd,
                        fontWeight: FontWeight.w600)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The speed dial's first tile: shuffles everything in it.
class _SpeedDialShuffle extends StatelessWidget {
  const _SpeedDialShuffle({required this.accent, required this.onTap});
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final computer = DesktopShell.computer(context);
    return StreamexTiltCard(
      borderRadius: BorderRadius.circular(14),
      maxTiltDeg: 6.0,
      hoverScale: 1.02,
      restBorderAlpha: 0.0,
      showRestShadow: false,
      child: Material(
        color: Color.alphaBlend(accent.withValues(alpha: 0.22), const Color(0xFF1C1C1F)),
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          hoverColor: computer ? Colors.transparent : null,
          highlightColor: computer ? Colors.transparent : null,
          onTap: onTap,
          child: Row(
            children: [
              const SizedBox(
                width: 64,
                child: Icon(Icons.shuffle_rounded, size: 26, color: AuvyTokens.textPrimary),
              ),
              const Expanded(
                child: Text('Shuffle play',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: AuvyTokens.textPrimary,
                        fontSize: AuvyTokens.fontMd,
                        fontWeight: FontWeight.w600)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One song in the speed dial: its cover filling the tile's height, then the
/// title and artist. A hold opens the song's menu.
class _SpeedDialTile extends ConsumerWidget {
  const _SpeedDialTile({required this.song, required this.onTap});
  final Song song;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final display = conformedForDisplay(ref, song);
    final computer = DesktopShell.computer(context);
    return StreamexTiltCard(
      borderRadius: BorderRadius.circular(14),
      maxTiltDeg: 6.0,
      hoverScale: 1.02,
      restBorderAlpha: 0.0,
      showRestShadow: false,
      child: HoldToOpen(
        borderRadius: BorderRadius.circular(14),
        onHold: () => ContentMenus.showSongMenu(context, song, ref),
        child: Material(
          // The current song's tile is lit, the same as every row.
          color: watchIsCurrentRow(ref,
                rowId: song.id,
                altId: display.id,
                title: display.title,
                artist: song.displayArtist,
                duration: song.duration)
              ? nowPlayingRowFill(ref)
              : AuvyTokens.raised,
          borderRadius: BorderRadius.circular(14),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            hoverColor: computer ? Colors.transparent : null,
            highlightColor: computer ? Colors.transparent : null,
            onTap: onTap,
            child: Row(
              children: [
                AspectRatio(
                  aspectRatio: 1,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      AuvyImage(path: display.image, width: 64, height: 64, fit: BoxFit.cover),
                      NowPlayingArtOverlay(
                          rowId: song.id,
                          altId: display.id,
                          title: display.title,
                          artist: song.displayArtist,
                          duration: song.duration,
                          size: 64,
                          borderRadius: 0,
                          barSize: 14),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      NowPlayingTitle(
                        title: display.title,
                        rowId: song.id,
                        altId: display.id,
                        artist: song.displayArtist,
                        duration: song.duration,
                        style: const TextStyle(
                            color: AuvyTokens.textPrimary,
                            fontWeight: FontWeight.w600,
                            fontSize: AuvyTokens.fontMd),
                      ),
                      const SizedBox(height: 2),
                      Text(song.displayArtist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              color: AuvyTokens.textSecondary, fontSize: AuvyTokens.fontXs)),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
              ],
            ),
          ),
        ),
      ),
    );
  }
}




/// One of Home's place buttons (Podcasts, Radio, Audiobooks): an equal share
/// of a phone's width, capped at 180 px on a computer while shrinking cleanly
/// when the window narrows or the side pane opens (no RenderFlex overflow).
Widget _hubSlot(bool computer, Widget child) => computer
    ? Flexible(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 180),
          child: child,
        ),
      )
    : Expanded(child: child);
