import 'package:auvy/services/performance_monitor.dart';
import 'package:auvy/services/listening_policy.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:auvy/logic/song_details_completion.dart';
import 'package:auvy/presentation/theme/auvy_tokens.dart';
import 'package:auvy/logic/media_kind.dart';
import 'package:auvy/presentation/widgets/spoken_word_nav.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/presentation/widgets/explicit_badge.dart';
import 'package:auvy/providers/player_provider.dart';
import 'package:auvy/providers/listen_together_provider.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/services/haptic_service.dart';
import 'package:auvy/logic/audio_cache_manager.dart';
import 'package:auvy/core/app_navigation.dart';
import 'package:auvy/presentation/widgets/auvy_image.dart';
import 'package:auvy/presentation/pages/album_page.dart';
import 'package:auvy/presentation/widgets/content_menus.dart';
import 'package:auvy/presentation/widgets/add_to_playlist_sheet.dart';
import 'package:auvy/presentation/widgets/swipe_action_tile.dart';
import 'package:auvy/presentation/widgets/animated_toast.dart';
import 'package:auvy/providers/conform_provider.dart';
import 'package:auvy/providers/density_provider.dart';
import 'package:auvy/presentation/widgets/playing_equalizer.dart';
import 'package:auvy/presentation/desktop/desktop_hover.dart';
import 'package:auvy/presentation/desktop/desktop_shell.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:auvy/presentation/widgets/queue_pull.dart';
import 'package:auvy/providers/search_provider.dart';

// Fixed row metrics — the initial auto-scroll offset math depends on these.
const double _kTileHeight = 64.0;
const double _kHeaderHeight = 44.0;
const double _kSheetRadius = 28.0;

/// Where a row's visible card sits inside its 64 px slot. Shared by
/// [_buildTrackTile] and [_buildProxyDecorator] so the drag highlight lines up with
/// the card. A function rather than a constant, because these hand-built rows follow
/// Appearance → List spacing through it.
EdgeInsets get _kTileInset => EdgeInsets.symmetric(
    horizontal: 14, vertical: 3 + densityNow.rowVerticalPadding / 2);

/// The Autoplay row's marker in the list (Flow's endless-radio row).
const String _autoplayRow = 'Autoplay';

/// The "Show previously played" row's marker in the list.
const String _historyToggleRow = 'HistoryToggle';

class QueueSheet extends ConsumerStatefulWidget {
  /// The DraggableScrollableSheet's controller, when hosted in one. A
  /// DraggableScrollableSheet only knows a drag means "scroll the list" rather than
  /// "resize the sheet" if the list uses the controller the sheet handed out, so it's
  /// passed through here. Null at a fixed height; the sheet then owns (and disposes)
  /// a private controller. See [dispose].
  final ScrollController? scrollController;

  /// The host sheet's extent controller, if any. The header isn't part of the
  /// scrollable, so the sheet's built-in drag handling can't see drags starting on
  /// it; with this the header can expand or collapse the sheet.
  final DraggableScrollableController? sheetController;

  /// The height the sheet opens at, and the middle snap point.
  static const double collapsedSize = 0.62;

  /// Drag below this and releasing dismisses instead of snapping back.
  static const double minSize = 0.4;

  /// Flow's pull-up host inside the player (see queue_pull.dart). When set,
  /// the header and the list's top edge drive the pull (Flow's drag handle
  /// and nested scroll), the host clips the corners, and the header keeps
  /// clear of the status bar.
  final QueuePull? pull;

  /// Shown in a pane rather than a sheet (the computer's side pane): no grab
  /// handle, and a drag on the header moves nothing (a sheet's drag would
  /// close the page the pane is on).
  final bool embedded;

  /// When true, omits the opaque sheet fill so the host's ambient backdrop
  /// (e.g. desktop PlayerPage's fused studio canvas) flows seamlessly behind
  /// the queue rows.
  final bool transparentBackground;

  const QueueSheet({
    super.key,
    this.scrollController,
    this.sheetController,
    this.pull,
    this.embedded = false,
    this.transparentBackground = false,
  });

  @override
  ConsumerState<QueueSheet> createState() => _QueueSheetState();
}

class _QueueSheetState extends ConsumerState<QueueSheet>
    with SingleTickerProviderStateMixin {
  Timer? _undoTimer;
  // When Undo last gave way to Clear: a tap meant for Undo that lands just
  // after must not clear the queue.
  DateTime _undoEndedAt = DateTime.fromMillisecondsSinceEpoch(0);
  static const _undoWindow = Duration(seconds: 5);
  static const _clearGrace = Duration(milliseconds: 1200);

  /// Recently played sits folded behind one row, so opening the queue goes
  /// straight to what is playing. [_historyOpen] is the user's choice;
  /// [_historyReveal] grows and shrinks the rows. While fully folded the rows
  /// are left out of the list entirely, so they cost nothing.
  bool _historyOpen = false;
  late final AnimationController _historyReveal = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 320),
    reverseDuration: const Duration(milliseconds: 260),
  )..addStatusListener((s) {
      // Folded: drop the rows from the list.
      if (s == AnimationStatus.dismissed && mounted) setState(() {});
    });
  late final Animation<double> _historyCurve =
      _historyReveal.drive(CurveTween(curve: Curves.easeOutCubic));

  void _toggleHistory() {
    HapticService.selection();
    PerformanceMonitor.instance
        .markMotion('queue history', const Duration(milliseconds: 400));
    setState(() => _historyOpen = !_historyOpen);
    if (!_historyOpen) {
      _historyReveal.reverse();
      return;
    }
    // The rows are built in this frame, at zero height; the opening starts
    // in the next, so building them and moving them never share a frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _historyOpen) _historyReveal.forward();
    });
  }
  /// Only non-null when NOBODY passed a controller in. Disposing a controller
  /// owned by the host DraggableScrollableSheet would tear down a scrollable
  /// that outlives this widget.
  ScrollController? _ownedController;
  bool _hasScrolledToCurrent = false;
  // One-shot guard: drag events keep arriving during the sheet's exit
  // animation — a second pop here would dismiss the PLAYER underneath too.
  bool _dismissing = false;

  /// Pixels the current header drag has moved the pulled sheet.
  double _headerDrag = 0;
  bool _headerDragging = false;

  /// The list's share of a pull: pixels it has moved the sheet this drag.
  double _listPull = 0;
  bool _listPulling = false;

  /// Flow's nested scroll for the pulled sheet: dragging down past the
  /// list's top moves the sheet down, and while the sheet is part-way the
  /// list gives an upward drag to the sheet first. The release settles it.
  bool _onPullScroll(ScrollNotification n) {
    final pull = widget.pull;
    if (pull == null) return false;
    if (n is OverscrollNotification && n.dragDetails != null && n.overscroll < 0) {
      if (!_listPulling) {
        _listPulling = true;
        _listPull = 0;
        pull.claim();
      }
      _listPull += -n.overscroll;
      pull.dragBy(-n.overscroll);
    } else if (n is ScrollUpdateNotification &&
        n.dragDetails != null &&
        _listPulling &&
        (n.scrollDelta ?? 0) > 0 &&
        pull.offset.value > 0) {
      // Finger back up while the sheet is lowered: the sheet rises first.
      final d = n.scrollDelta!;
      _listPull -= d;
      pull.dragBy(-d);
      if (_scrollController.hasClients) _scrollController.jumpTo(0);
    } else if (n is ScrollEndNotification && _listPulling) {
      _listPulling = false;
      pull.settle(n.dragDetails?.primaryVelocity ?? 0, _listPull);
    }
    return false;
  }

  ScrollController get _scrollController =>
      widget.scrollController ?? (_ownedController ??= ScrollController());

  @override
  void dispose() {
    _undoTimer?.cancel();
    _historyReveal.dispose();
    _ownedController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final currentSong   = ref.watch(playerProvider.select((ps) => ps.currentSong));
    final userQueue     = ref.watch(playerProvider.select((ps) => ps.userQueue));
    final contextQueue  = ref.watch(playerProvider.select((ps) => ps.contextQueue));
    final autoplayQueue = ref.watch(playerProvider.select((ps) => ps.autoplayQueue));
    final queue         = ref.watch(playerProvider.select((ps) => ps.queue));
    final isShuffle     = ref.watch(playerProvider.select((ps) => ps.isShuffle));
    final history       = ref.watch(playerProvider.select((ps) => ps.history));
    final historyCursor = ref.watch(playerProvider.select((ps) => ps.historyCursor));
    final isPlaying     = ref.watch(playerProvider.select((ps) => ps.isPlaying));

    // Songs that came without a length (some feeds give none) are looked up
    // in one batch, so every row shows one.
    askQueueLengths(ProviderScope.containerOf(context, listen: false),
        [?currentSong, ...queue, ...history.take(15)]);
    final notifier = ref.read(playerProvider.notifier);
    final themeColor = ref.watch(themeProvider);
    final lastRemoved = ref.watch(lastRemovedItemProvider);

    ref.listen(lastRemovedItemProvider, (previous, next) {
      _undoTimer?.cancel();
      if (next != null) {
        _undoTimer = Timer(_undoWindow, () {
          if (mounted) {
            _undoEndedAt = DateTime.now();
            ref.read(lastRemovedItemProvider.notifier).state = null;
          }
        });
      } else if (previous != null) {
        _undoEndedAt = DateTime.now();
      }
    });

    final List<Map<String, dynamic>> displayItems = [];
    int upcomingCount = 0;
    if (currentSong != null) {
      final currentId = currentSong.id;

      // After Previous, the tracks stepped back over play next (see
      // PlayerState.historyAhead), so they are listed as upcoming, and Recently
      // Played starts below the track playing, as Next goes to them.
      final ahead = (historyCursor > 0 && historyCursor < history.length)
          ? history.sublist(0, historyCursor).reversed.where((s) => s.id != currentId).toList()
          : const <Song>[];
      final played = historyCursor > 0 && historyCursor < history.length
          ? history.skip(historyCursor + 1)
          : history;

      // History (Deduplicated, older first)
      final seenIds = <String>{currentId, for (final s in ahead) s.id};
      final distinctHistory = <Song>[];
      for (final song in played) {
        if (!seenIds.contains(song.id)) {
          seenIds.add(song.id);
          distinctHistory.add(song);
        }
      }

      final historyItems = distinctHistory.take(15).toList().reversed.toList();
      // One continuous list, as Flow's queue is: what played, what is playing
      // (its own colour) and what comes next, with no headers between them.
      if (historyItems.isNotEmpty) {
        displayItems.add({
          'item': _historyToggleRow,
          'realIdx': -4,
          'zone': 'histToggle',
          'count': historyItems.length,
        });
        // Listed while open or still folding away.
        if (_historyOpen || !_historyReveal.isDismissed) {
          for (final song in historyItems) {
            displayItems.add({'item': song, 'realIdx': -2, 'zone': 'history'});
          }
        }
      }

      // Current track, always shown (even when history is empty).
      displayItems.add({'item': currentSong, 'realIdx': -3, 'zone': 'current'});

      // Upcoming
      final safeUser    = userQueue.where((s) => s.id != currentId).toList();
      final safeContext = contextQueue.where((s) => s.id != currentId).toList();
      final safeAuto    = autoplayQueue.where((s) => s.id != currentId).toList();
      upcomingCount = ahead.length + safeUser.length + safeContext.length + safeAuto.length;

      if (ahead.isNotEmpty) {
        for (final s in ahead) {
          displayItems.add({'item': s, 'realIdx': -2, 'zone': 'ahead'});
        }
      }
      if (safeUser.isNotEmpty) {
        for (final s in safeUser) {
          displayItems.add({'item': s, 'realIdx': queue.indexOf(s), 'zone': 'upcoming'});
        }
      }
      if (safeContext.isNotEmpty) {
        for (final s in safeContext) {
          displayItems.add({'item': s, 'realIdx': queue.indexOf(s), 'zone': 'upcoming'});
        }
      }
      // Flow's endless-radio row: Autoplay with its switch, then the songs it
      // added, each marked as such.
      displayItems.add({'item': _autoplayRow, 'realIdx': -1, 'zone': 'header'});
      if (safeAuto.isNotEmpty && ListeningPolicy.autoplay) {
        for (final s in safeAuto) {
          displayItems.add({'item': s, 'realIdx': queue.indexOf(s), 'zone': 'auto'});
        }
      }
    }

    // Auto-Scroll to Current Song
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_hasScrolledToCurrent && _scrollController.hasClients) {
        double offset = 0;
        for (var item in displayItems) {
          if (item['zone'] == 'current') break;
          offset += switch (item['zone']) {
            'header' => _kHeaderHeight,
            'history' => _kTileHeight * _historyReveal.value,
            _ => _kTileHeight,
          };
        }
        // Land with one played row above the playing one.
        offset = (offset - _kTileHeight).clamp(0.0, double.infinity);
        if (offset > 0 && _scrollController.position.maxScrollExtent > 0) {
          _scrollController.jumpTo(
              offset.clamp(0.0, _scrollController.position.maxScrollExtent));
        }
        _hasScrolledToCurrent = true;
      }
    });

    // The sheet clips EVERYTHING (backdrop included) to its rounded top —
    // DynamicBackground paints a full-bleed square backdrop, and unclipped its
    // corners poked out past the rounded sheet as a dark "block" at the top.
    final pull = widget.pull;
    return ClipRRect(
      borderRadius: (pull != null || widget.embedded)
          ? BorderRadius.zero
          : const BorderRadius.vertical(top: Radius.circular(_kSheetRadius)),
      // One flat surface in the accent's tone, or transparent when fused into
      // the desktop PlayerPage's continuous ambient backdrop.
      child: ColoredBox(
        color: widget.transparentBackground
            ? Colors.transparent
            : AccentTones.of(themeColor).surfaceHigh,
        child: Container(
          color: Colors.transparent,
          child: Column(
            children: [
              if (pull != null)
                // Only add status-bar clearance as the sheet actually enters
                // the top inset near full screen; at half-open there is zero
                // dead blank margin above "Up next" (fixes iOS 59 pt notch gap).
                AnimatedBuilder(
                  animation: pull.offset,
                  child: _buildHeader(context, ref, upcomingCount, isShuffle, themeColor, lastRemoved),
                  builder: (context, header) {
                    final topInset = MediaQuery.paddingOf(context).top;
                    final sheetTop = pull.offset.value.clamp(0.0, 1.0) * pull.hiddenY;
                    final topPad = (topInset - sheetTop).clamp(0.0, topInset);
                    return Padding(
                      padding: EdgeInsets.only(top: topPad),
                      child: header,
                    );
                  },
                )
              else
                _buildHeader(context, ref, upcomingCount, isShuffle, themeColor, lastRemoved),
              Expanded(
                child: _PullLock(
                  pull: pull,
                  builder: (context, locked) => NotificationListener<ScrollNotification>(
                  onNotification: (n) {
                    // Diagnostics only (a no-op unless they're on).
                    if (n is ScrollStartNotification && n.depth == 0) {
                      PerformanceMonitor.instance
                          .markMotion('queue scroll', const Duration(milliseconds: 1200));
                    }
                    return pull == null ? false : _onPullScroll(n);
                  },
                  // No overscroll stretch when pulled from the player: pulling
                  // past the top moves the sheet instead, and Android's
                  // stretch re-rastered the whole list every frame of that
                  // drag (30 of 55 frames over budget, worst 128 ms).
                  child: ScrollConfiguration(
                  behavior: ScrollConfiguration.of(context).copyWith(
                    overscroll: pull == null,
                    scrollbars: !widget.embedded,
                  ),
                  child: ReorderableListView.builder(
                  scrollController: _scrollController,
                  // Pulled from the player: locked while half-open so vertical
                  // drags resize the sheet without fighting the list; once at
                  // full height, clamping physics lets an overscroll pull down.
                  // Always scrollable: with Previously played folded the
                  // list often fits the screen, and a list that fits never
                  // starts a drag, so pulling down to hide the queue did
                  // nothing until the history was unfolded.
                  physics: pull != null
                      ? (locked
                          ? const NeverScrollableScrollPhysics()
                          : const ClampingScrollPhysics(
                              parent: AlwaysScrollableScrollPhysics()))
                      : null,
                  padding: const EdgeInsets.only(bottom: 120, top: 4),
                  buildDefaultDragHandles: false,
                  proxyDecorator: (child, index, animation) =>
                      _buildProxyDecorator(child, index, animation, themeColor),

                  // "Now playing" is a floor. Recently played, the Now Playing header, the current
                  // track and the section dividers are fixed: none can be dragged and nothing can be
                  // dropped above them. A track dragged to the top becomes the next track to play.
                  // Only rows with realIdx >= 0 are considered as targets, so the sentinel values
                  // (−1 header, −2 history, −3 current) never reach reorderQueue.
                  onReorder: (oldIdx, newIdx) {
                    final int fromIdx = displayItems[oldIdx]['realIdx'] as int;
                    // Fixed rows aren't draggable, so this is belt-and-braces.
                    if (fromIdx < 0) return;

                    // The first still-upcoming row — the floor for any move.
                    int firstUpcoming = queue.length;
                    for (final d in displayItems) {
                      final r = d['realIdx'] as int;
                      if (r >= 0) {
                        firstUpcoming = r;
                        break;
                      }
                    }

                    // Resolve the drop position to a real queue index by scanning
                    // FORWARD past any fixed row. Falling off the end means "last".
                    int targetIdx = queue.length;
                    for (int i = newIdx; i < displayItems.length; i++) {
                      final r = displayItems[i]['realIdx'] as int;
                      if (r >= 0) {
                        targetIdx = r;
                        break;
                      }
                    }

                    // Dropped into the played / now-playing region: attach to the
                    // top of the upcoming list.
                    if (targetIdx < firstUpcoming) targetIdx = firstUpcoming;

                    if (fromIdx != targetIdx) {
                      // A listener is editing the SHARED queue, so it goes to the
                      // host — by TRACK, not by index: the mirror is a bounded,
                      // current-first view of the host's full queue, so the same
                      // number means a different song on each device.
                      final moved = queue[fromIdx];
                      // The track it should land after: the row above the drop
                      // point, or null when it goes to the very top.
                      // The track currently sitting at the destination; null
                      // means "past the end". The host resolves it in its own
                      // queue, so a downward drag needs no ±1 correction here.
                      final dest = (targetIdx >= 0 && targetIdx < queue.length)
                          ? queue[targetIdx]
                          : null;
                      if (!ref
                          .read(listenTogetherProvider.notifier)
                          .requestQueueMove(moved, dest)) {
                        notifier.reorderQueue(fromIdx, targetIdx);
                      }
                    }
                  },

                  itemCount: displayItems.length,
                  itemBuilder: (context, index) {
                    final data = displayItems[index];
                    if (data['zone'] == 'histToggle') {
                      return _buildHistoryToggle(themeColor, data['count'] as int,
                          key: const ValueKey('history_toggle'));
                    }
                    final row = _buildRow(context, index, displayItems, queue,
                        notifier, themeColor, isPlaying);
                    if (data['zone'] != 'history') return row;
                    // Grows and shrinks with the fold. Laid out once at full
                    // height; only the clip changes per frame. No fade: an
                    // opacity layer per row cost more than the move itself.
                    return KeyedSubtree(
                      key: ValueKey('reveal_${row.key}'),
                      child: SizeTransition(
                        sizeFactor: _historyCurve,
                        axisAlignment: -1,
                        child: RepaintBoundary(child: row),
                      ),
                    );
                  },
                ),
                ),
                ),
                ),
              )
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRow(
      BuildContext context,
      int index,
      List<Map<String, dynamic>> displayItems,
      List<Song> queue,
      PlayerNotifier notifier,
      Color themeColor,
      bool isPlaying) {
                    final data    = displayItems[index];
                    final item    = data['item'];
                    final int realIdx = data['realIdx'] as int;
                    final String zone = data['zone'] as String? ?? 'upcoming';

                    if (item is String) {
                      return _buildAutoplayRow(themeColor, key: ValueKey('header_${item}_$index'));
                    }

                    final song = item as Song;
                    final bool isCurrent = zone == 'current';
                    final bool isHistory = zone == 'history';

                    // Non-draggable items (history, current)
                    if (realIdx < 0) {
                      final tile = _buildTrackTile(
                        song: song,
                        themeColor: themeColor,
                        isCurrent: isCurrent,
                        isHistory: isHistory,
                        isPlaying: isPlaying,
                        // The playing row plays and pauses (Flow's queue); the
                        // others jump to their song.
                        onTap: isCurrent
                            ? () {
                                HapticService.selection();
                                if (ref.read(listenTogetherProvider.notifier).scheduleToggle()) {
                                  return;
                                }
                                notifier.togglePlay();
                              }
                            : () {
                                if (ref
                                    .read(listenTogetherProvider.notifier)
                                    .requestPlayTrack(song)) {
                                  return;
                                }
                                notifier.playSong(song, source: "Queue");
                              },
                      );
                      // HISTORY rows are swipeable on phones (→ View Album, ← re-Queue);
                      // on desktop, SwipeActionTile surfaces Add to Playlist / View Album /
                      // Queue as hover buttons + right-click context menu instead of a
                      // mouse-hostile Dismissible.
                      // Stepped back over with Previous: up next, so the same
                      // View album / Remove from queue as the queued rows. They
                      // live in history, not the queue (removeFromHistoryAhead).
                      final bool isAhead = zone == 'ahead';
                      if (isHistory || isAhead) {
                        void openAlbum() {
                          HapticService.light();
                          final album = ContentMenus.buildAlbumForSong(song);
                          if (widget.pull != null) {
                            widget.pull!.close();
                          } else if (!widget.embedded && Navigator.of(context).canPop()) {
                            Navigator.pop(context);
                          }
                          if (AppNavigation.isPlayerOpen) {
                            AppNavigation.closePlayer(context);
                          }
                          if (song.isSpokenWord) {
                            openSpokenWordSource(ref, song);
                          } else {
                            AppNavigation.pushOnActiveTab(
                              AlbumPage(
                                  album: album,
                                  artistName: song.artist,
                                  fallbackTrack: song),
                              name: AppNavigation.albumTag(album),
                            );
                          }
                        }

                        void requeueSong() {
                          HapticService.medium();
                          final lt = ref.read(listenTogetherProvider.notifier);
                          final added = lt.requestQueueAdd(song)
                              ? true
                              : notifier.toggleQueue(song);
                          AnimatedToast.show(context,
                              text: added ? "Added to queue" : "Removed from queue",
                              icon: added
                                  ? Icons.queue_music
                                  : Icons.remove_circle_outline,
                              color: themeColor);
                        }

                        // A listener's Up next is the host's, so only the
                        // person playing can take one out.
                        final canRemoveAhead = isAhead &&
                            ref.read(listenTogetherProvider).role != LtRole.guest;
                        void removeAhead() {
                          HapticService.medium();
                          if (notifier.removeFromHistoryAhead(song.id)) {
                            AnimatedToast.show(context,
                                text: "Removed from queue",
                                icon: Icons.remove_circle_outline,
                                color: themeColor);
                          }
                        }

                        if (isAhead && DesktopShell.computer(context)) {
                          return SwipeActionTile(
                            key: ValueKey('ahead_desk_${song.id}_$index'),
                            swipeId: 'ahead_${song.id}_$index',
                            flyImageUrl: song.image,
                            onLongPress: () => ContentMenus.showSongMenu(context, song, ref),
                            leftAction: SwipeAction(
                              icon: Icons.album_outlined,
                              label: song.isSpokenWord ? 'View show' : 'View album',
                              color: themeColor,
                              onTap: (_) => openAlbum(),
                            ),
                            extraDesktopActions: [
                              SwipeAction(
                                icon: Icons.playlist_add_rounded,
                                label: 'Add to playlist',
                                color: themeColor,
                                onTap: (_) => showAddToPlaylistSheet(context, ref, song, themeColor),
                              ),
                            ],
                            rightAction: canRemoveAhead
                                ? SwipeAction(
                                    icon: Icons.remove_circle_outline_rounded,
                                    label: 'Remove from queue',
                                    color: Colors.redAccent,
                                    onTap: (_) => removeAhead(),
                                  )
                                : null,
                            child: tile,
                          );
                        }
                        if (isAhead) {
                          return Dismissible(
                            key: ValueKey('ahead_${song.id}'),
                            direction: canRemoveAhead
                                ? DismissDirection.horizontal
                                : DismissDirection.startToEnd,
                            confirmDismiss: (dir) async {
                              if (dir == DismissDirection.startToEnd) {
                                openAlbum();
                                return false;
                              }
                              return true;
                            },
                            onDismissed: (_) => removeAhead(),
                            background: _buildSwipeAction(Alignment.centerLeft,
                                Icons.album_outlined, themeColor, "View album"),
                            secondaryBackground: _buildSwipeAction(Alignment.centerRight,
                                Icons.playlist_remove_rounded, themeColor, "Remove",
                                remove: true),
                            child: tile,
                          );
                        }

                        if (DesktopShell.computer(context)) {
                          return SwipeActionTile(
                            key: ValueKey('hist_desk_${song.id}_$index'),
                            swipeId: 'hist_${song.id}_$index',
                            flyImageUrl: song.image,
                            onLongPress: () => ContentMenus.showSongMenu(context, song, ref),
                            leftAction: SwipeAction(
                              icon: Icons.album_outlined,
                              label: song.isSpokenWord ? 'View show' : 'View album',
                              color: themeColor,
                              onTap: (_) => openAlbum(),
                            ),
                            extraDesktopActions: [
                              SwipeAction(
                                icon: Icons.playlist_add_rounded,
                                label: 'Add to playlist',
                                color: themeColor,
                                onTap: (_) => showAddToPlaylistSheet(context, ref, song, themeColor),
                              ),
                            ],
                            rightAction: SwipeAction(
                              icon: Icons.queue_music_rounded,
                              label: 'Add to queue',
                              color: const Color(0xFFFFD740),
                              flyToMiniPlayer: true,
                              flyRemoves: () => notifier.isPendingInQueue(song),
                              onTap: (_) => requeueSong(),
                            ),
                            child: tile,
                          );
                        }

                        Widget swipeBg(Alignment a, IconData ic, Color c, String label,
                            {bool queue = false}) {
                          final scheme = AccentTones.of(themeColor).scheme;
                          final bg = queue ? scheme.primaryContainer : scheme.tertiaryContainer;
                          final fg = queue ? scheme.onPrimaryContainer : scheme.onTertiaryContainer;
                          return Container(
                            margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 3),
                            decoration: BoxDecoration(
                              color: bg,
                              borderRadius: BorderRadius.circular(14),
                            ),
                            alignment: a,
                            padding: const EdgeInsets.symmetric(horizontal: 24),
                            child: Row(mainAxisSize: MainAxisSize.min, children: [
                              Icon(ic, color: fg, size: 22),
                              const SizedBox(width: 8),
                              Text(label,
                                  style: TextStyle(
                                      color: fg, fontWeight: FontWeight.w500, fontSize: AuvyTokens.fontSm)),
                            ]),
                          );
                        }
                        return Dismissible(
                          key: ValueKey('hist_${song.id}_$index'),
                          direction: DismissDirection.horizontal,
                          confirmDismiss: (dir) async {
                            if (dir == DismissDirection.startToEnd) {
                              openAlbum();
                            } else {
                              requeueSong();
                            }
                            return false; // never actually dismiss a history row
                          },
                          background: swipeBg(Alignment.centerLeft,
                              Icons.album_rounded, themeColor, "View Album"),
                          secondaryBackground: swipeBg(Alignment.centerRight,
                              Icons.queue_music_rounded, const Color(0xFFFFD740), "Queue",
                              queue: true),
                          child: tile,
                        );
                      }
                      if (DesktopShell.computer(context)) {
                        return SwipeActionTile(
                          key: ValueKey('${zone}_${song.id}_$index'),
                          swipeId: 'cur_${song.id}_$index',
                          onLongPress: () => ContentMenus.showSongMenu(context, song, ref),
                          extraDesktopActions: [
                            SwipeAction(
                              icon: Icons.playlist_add_rounded,
                              label: 'Add to playlist',
                              color: themeColor,
                              onTap: (_) => showAddToPlaylistSheet(context, ref, song, themeColor),
                            ),
                          ],
                          child: tile,
                        );
                      }
                      return ReorderableDragStartListener(
                        key: ValueKey('${zone}_${song.id}_$index'),
                        index: index,
                        enabled: false,
                        child: tile,
                      );
                    }

                    // Draggable upcoming items
                    return _QueueItemTile(
                      key: ValueKey('queued_${song.id}_${song.hashCode}'),
                      index: realIdx,
                      displayIndex: index,
                      song: song,
                      themeColor: themeColor,
                      fromAutoplay: zone == 'auto',
                      embedded: widget.embedded,
                      pull: widget.pull,
                    );
  }

  Widget _buildTrackTile({
    required Song song,
    required Color themeColor,
    required bool isCurrent,
    required bool isHistory,
    required bool isPlaying,
    VoidCallback? onTap,
  }) {
    return SizedBox(
      height: _kTileHeight,
      child: Padding(
        // The SAME inset the drag highlight uses. See _kTileInset.
        padding: _kTileInset,
        // Each row a rounded block a step above the sheet, the playing one
        // rounder and in the accent's container colour (after Flow's queue).
        child: Material(
          color: isCurrent
              ? AccentTones.of(themeColor).secondaryContainer
              : _kRowColor,
          borderRadius: BorderRadius.circular(isCurrent ? 30 : 14),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Row(
                children: [
                  // Scaled with density: padding alone cannot shorten a row whose
                  // cover is taller than the space you are trying to save.
                  SizedBox(
                    width: densityNow.artwork(44),
                    height: densityNow.artwork(44),
                    child: Stack(children: [
                      AuvyImage(
                          path: song.image,
                          width: densityNow.artwork(44),
                          height: densityNow.artwork(44),
                          borderRadius: isCurrent ? 22 : 10),
                      if (isCurrent)
                        Positioned.fill(
                          child: Container(
                            decoration: BoxDecoration(
                              color: Colors.black.withOpacity(0.35),
                              borderRadius: BorderRadius.circular(22),
                            ),
                            child: Center(
                              child: isPlaying
                                  ? const PlayingEqualizer(size: 12)
                                  // Paused: a play glyph, since a tap plays.
                                  : const Icon(Icons.play_arrow_rounded, color: Colors.white, size: 24),
                            ),
                          ),
                        ),
                    ]),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(song.title,
                            maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: isCurrent
                                  ? AccentTones.of(themeColor).primary
                                  : Colors.white,
                              fontSize: AuvyTokens.fontMd,
                              fontWeight: FontWeight.w600,
                            )),
                        SizedBox(height: densityNow.lineGap),
                        Row(
                          children: [
                            // Marks a row that smart shuffle added, so a suggestion isn't mistaken for
                            // something the user queued.
                            Consumer(builder: (context, ref, _) {
                              final injected = ref.watch(
                                  smartShuffleInjectedProvider
                                      .select((s) => s.contains(song.id)));
                              if (!injected) return const SizedBox.shrink();
                              return Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: Icon(Icons.auto_awesome_rounded,
                                    size: 12,
                                    color: themeColor.withOpacity(
                                        isHistory ? 0.45 : 0.85)),
                              );
                            }),
                            Flexible(
                              child: ExplicitArtistLine(
                                  isExplicit: song.isExplicit == true,
                                  text: _artistAndLength(ref, song, conformedForDisplay(ref, song)),
                                  badgeSize: 12,
                                  style: const TextStyle(
                                      color: AuvyTokens.textSecondary,
                                      fontSize: AuvyTokens.fontXs)),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SwipeHoverSlot(),
                  _DownloadedMark(songId: song.id, color: AccentTones.of(themeColor).primary),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context, WidgetRef ref, int upcomingCount,
      bool isShuffle, Color themeColor, RemovedQueueItem? lastRemoved) {
    final showUndo = lastRemoved != null &&
        DateTime.now().difference(lastRemoved.timestamp) < _undoWindow;
    final isSmartShuffle = ref.watch(smartShuffleModeProvider);

    // Dragging the header RESIZES the sheet, and only dismisses if you pull it
    // well down. The header sits outside the scrollable, so the host
    // DraggableScrollableSheet cannot see these drags on its own — without the
    // handoff below the header could not pull the sheet up at all, and its old
    // handler popped the whole sheet on the first 12px of downward movement.
    final drags = !widget.embedded;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onVerticalDragStart: !drags
          ? null
          : (_) {
              _headerDragging = true;
              _headerDrag = 0;
              widget.pull?.claim();
            },
      onVerticalDragUpdate: !drags ? null : (details) {
        final pull = widget.pull;
        if (pull != null) {
          // Flow's drag handle: the sheet follows the finger.
          final dy = details.primaryDelta ?? 0;
          _headerDrag += dy;
          pull.dragBy(dy);
          return;
        }
        final sheet = widget.sheetController;
        if (sheet == null) {
          // Fixed-height host (no draggable sheet): a downward drag dismisses.
          if (!_dismissing && (details.primaryDelta ?? 0) > 12) {
            _dismissing = true;
            Navigator.pop(context);
          }
          return;
        }
        if (_dismissing || !sheet.isAttached) return;
        // Extent is a FRACTION of screen height, so convert the pixel delta.
        // Upward drag is a negative delta and should grow the sheet.
        final h = MediaQuery.of(context).size.height;
        if (h <= 0) return;
        final next = sheet.size - ((details.primaryDelta ?? 0) / h);
        // Allowed a little below minSize so a downward pull feels continuous
        // rather than hitting a wall before the dismiss threshold.
        sheet.jumpTo(next.clamp(QueueSheet.minSize * 0.75, 1.0));
      },
      onVerticalDragEnd: !drags ? null : (details) {
        final drag = _headerDrag;
        _headerDragging = false;
        _headerDrag = 0;
        final pull = widget.pull;
        if (pull != null) {
          pull.settle(details.primaryVelocity ?? 0, drag);
          return;
        }
        final sheet = widget.sheetController;
        if (sheet == null || _dismissing || !sheet.isAttached) return;
        final size = sheet.size;
        // A firm downward flick dismisses regardless of where it ended, which is
        // how a sheet is normally thrown away.
        final flungDown = (details.primaryVelocity ?? 0) > 700;
        if (flungDown || size < QueueSheet.minSize) {
          _dismissing = true;
          Navigator.pop(context);
          return;
        }
        // Otherwise settle on whichever of the two useful heights is closer.
        final target =
            (size - QueueSheet.collapsedSize).abs() < (size - 1.0).abs()
                ? QueueSheet.collapsedSize
                : 1.0;
        sheet.animateTo(target,
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic);
      },
      onVerticalDragCancel: !drags
          ? null
          : () {
              if (!_headerDragging) return;
              final drag = _headerDrag;
              _headerDragging = false;
              _headerDrag = 0;
              final pull = widget.pull;
              if (pull != null) {
                pull.settle(0, drag);
                return;
              }
              final sheet = widget.sheetController;
              if (sheet == null || _dismissing || !sheet.isAttached) return;
              final size = sheet.size;
              final target =
                  (size - QueueSheet.collapsedSize).abs() < (size - 1.0).abs()
                      ? QueueSheet.collapsedSize
                      : 1.0;
              sheet.animateTo(target,
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic);
            },
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 10, 16, 12),
        child: Column(
          children: [
            // Tapping the grabber toggles collapsed ↔ full. Cheap discoverable
            // shortcut for the drag, and the only way to expand the sheet
            // without a gesture. The hit target is padded well past the 4px bar
            // so it is actually reachable.
            if (drags) GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                if (widget.pull != null) {
                  HapticService.light();
                  // Half-open → expand to full; already full → close (one-tap ergonomics).
                  if (widget.pull!.fraction < 0.75) {
                    widget.pull!.animateTo(0);
                  } else {
                    widget.pull!.close();
                  }
                  return;
                }
                final sheet = widget.sheetController;
                if (sheet == null || !sheet.isAttached) return;
                HapticService.light();
                final expanded = sheet.size > (QueueSheet.collapsedSize + 1.0) / 2;
                sheet.animateTo(
                  expanded ? QueueSheet.collapsedSize : 1.0,
                  duration: const Duration(milliseconds: 260),
                  curve: Curves.easeOutCubic,
                );
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 40),
                child: Container(
                  width: 36, height: 4,
                  decoration: BoxDecoration(
                      color: Colors.white.withOpacity(0.22),
                      borderRadius: BorderRadius.circular(4)),
                ),
              ),
            ),
            if (drags) const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // One line, always. With Undo beside the header icons
                      // (after a removal) the desktop queue pane left this
                      // column a few pixels, and the title wrapped a letter
                      // per line.
                      const Text("UP NEXT",
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.fade,
                          style: TextStyle(
                              color: Colors.white,
                              fontSize: AuvyTokens.fontLg,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 1)),
                      const SizedBox(height: 2),
                      Text(
                        upcomingCount == 1 ? "1 track" : "$upcomingCount tracks",
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.fade,
                        style: const TextStyle(
                            color: AuvyTokens.textSecondary,
                            fontSize: AuvyTokens.fontXs),
                      ),
                    ],
                  ),
                ),
                // Shuffle cycles: off → shuffle → smart shuffle.
                _HeaderIcon(
                  icon: isSmartShuffle ? Icons.auto_awesome_rounded : Icons.shuffle_rounded,
                  active: isShuffle || isSmartShuffle,
                  activeColor: themeColor,
                  side: _Side.left,
                  onTap: () {
                    HapticService.light();
                    ref.read(playerProvider.notifier).cycleShuffleMode();
                  },
                ),
                const SizedBox(width: 4),
                // ALWAYS-available radio top-up: regenerate autoplay from the
                // current track even after the queue was fully cleared (the
                // per-section ↻ disappears with the Autoplay section, leaving no
                // way to reload from here). Highlights while a refresh is running.
                Consumer(builder: (context, ref, _) {
                  final refreshing = ref.watch(autoplayRefreshingProvider);
                  return _HeaderIcon(
                    icon: Icons.refresh_rounded,
                    active: false,
                    busy: refreshing,
                    activeColor: themeColor,
                    side: _Side.right,
                    onTap: () async {
                      if (refreshing) return;
                      HapticService.medium();
                      // Awaited and confirmed: the refresh can finish in ~20 ms and adds tracks far down
                      // the list, so without a message it looks like nothing happened.
                      // Refreshing locally regenerated this device's suggestions only, and the
                      // host's next mirror overwrote them — so a listener asks the host instead.
                      String said;
                      if (ref.read(listenTogetherProvider.notifier).requestQueueRefresh()) {
                        said = 'Asked the host for more like this';
                      } else {
                        said = await ref.read(playerProvider.notifier).refreshAutoplay();
                      }
                      if (!context.mounted || said.isEmpty) return;
                      final ok = said.startsWith('Queued') || said.startsWith('Asked');
                      AnimatedToast.show(
                        context,
                        text: said,
                        icon: ok ? Icons.playlist_add_check_rounded : Icons.refresh_rounded,
                        color: ok ? themeColor : Colors.orange,
                      );
                    },
                  );
                }),
                // Undo takes Clear's place for its few seconds rather than
                // joining the row: beside Clear it left UP NEXT a few pixels
                // in the desktop queue pane (and Clear isn't wanted right
                // after a removal anyway).
                if (showUndo || upcomingCount > 0) ...[
                  const SizedBox(width: 6),
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 250),
                    child: showUndo
                        ? _HeaderPill(
                                key: const ValueKey('undo_button'),
                                icon: Icons.undo_rounded,
                                label: "Undo",
                                color: themeColor,
                                filled: true,
                                onTap: () {
                                  HapticService.light();
                                  // A listener's undo puts the track back into the SHARED queue: undoing
                                  // locally would restore it on this device only, and the next mirror
                                  // would take it straight back out again.
                                  final lt = ref.read(listenTogetherProvider.notifier);
                                  if (lt.requestQueueAdd(lastRemoved.song, playNext: true)) {
                                    ref.read(lastRemovedItemProvider.notifier).state = null;
                                  } else {
                                    ref.read(playerProvider.notifier).undoRemoveFromQueue();
                                  }
                                },
                              )
                        : _HeaderPill(
                            key: const ValueKey('clear_button'),
                            icon: Icons.clear_all_rounded,
                            label: "Clear",
                            color: Colors.white70,
                            onTap: () {
                              if (DateTime.now().difference(_undoEndedAt) < _clearGrace) return;
                              HapticService.medium();
                              if (!ref.read(listenTogetherProvider.notifier).requestQueueClear()) {
                                ref.read(playerProvider.notifier).clearAllQueue();
                              }
                            },
                          ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// Flow's endless-radio row: a radio glyph in the accent, the name, a switch.
  /// The folded Recently played: one row in the shape of a track, its
  /// chevron turning as the rows open beneath it.
  Widget _buildHistoryToggle(Color themeColor, int count, {Key? key}) {
    final tones = AccentTones.of(themeColor);
    final art = densityNow.artwork(44);
    return SizedBox(
      key: key,
      height: _kTileHeight,
      child: Padding(
        padding: _kTileInset,
        child: Material(
          color: _kRowColor,
          borderRadius: BorderRadius.circular(14),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: _toggleHistory,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Row(
                children: [
                  Container(
                    width: art,
                    height: art,
                    decoration: BoxDecoration(
                      color: tones.primary.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(Icons.history_rounded,
                        color: tones.primary, size: 22),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                            _historyOpen
                                ? 'Hide previously played'
                                : 'Show previously played',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                color: Colors.white,
                                fontSize: AuvyTokens.fontMd,
                                fontWeight: FontWeight.w600)),
                        SizedBox(height: densityNow.lineGap),
                        Text(count == 1 ? '1 track' : '$count tracks',
                            maxLines: 1,
                            style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.6),
                                fontSize: AuvyTokens.fontSm)),
                      ],
                    ),
                  ),
                  RotationTransition(
                    turns: Tween(begin: 0.0, end: 0.5).animate(_historyCurve),
                    child: Icon(Icons.expand_more_rounded,
                        color: Colors.white.withValues(alpha: 0.7)),
                  ),
                  const SizedBox(width: 6),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAutoplayRow(Color themeColor, {Key? key}) {
    final tones = AccentTones.of(themeColor);
    return StatefulBuilder(
      key: key,
      builder: (context, setLocal) => Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () async {
              HapticService.selection();
              await ListeningPolicy.setAutoplay(!ListeningPolicy.autoplay);
              if (!mounted) return;
              setLocal(() {});
              setState(() {});
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              child: Row(
                children: [
                  Icon(Icons.sensors_rounded, color: tones.primary, size: 22),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Text('Autoplay',
                        style: TextStyle(
                            color: Colors.white,
                            fontSize: AuvyTokens.fontMd,
                            fontWeight: FontWeight.w600)),
                  ),
                  Switch(
                    value: ListeningPolicy.autoplay,
                    activeTrackColor: tones.primary,
                    activeThumbColor: tones.onPrimary,
                    onChanged: (v) async {
                      HapticService.selection();
                      await ListeningPolicy.setAutoplay(v);
                      if (!mounted) return;
                      setLocal(() {});
                      setState(() {});
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }


  /// The lifted-tile look while reordering: drawn at the tile's own inset (12, 2) and
  /// radius (14) behind the row via a Stack, so the highlight matches the card rather
  /// than the row's outer bounds, and the row doesn't shift when lifted.
  Widget _buildProxyDecorator(
      Widget child, int index, Animation<double> animation, Color themeColor) {
    return AnimatedBuilder(
      animation: animation,
      builder: (context, animChild) {
        final t = Curves.easeOut.transform(animation.value);
        return Transform.scale(
          // Deliberately small. At 1.02 a ~360px row grows ~3.6px per side,
          // which stays INSIDE the 12px inset, so the lifted card still cannot
          // touch the sheet edge.
          scale: 1 + (0.02 * t),
          child: Stack(
            children: [
              Positioned.fill(
                child: Padding(
                  padding: _kTileInset,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(14),
                      // Top-lit: brighter along the top edge, so the card reads
                      // as physically picked up rather than just tinted.
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          themeColor.withOpacity(0.20 * t),
                          themeColor.withOpacity(0.10 * t),
                        ],
                      ),
                      border: Border.all(
                        color: themeColor.withOpacity(0.45 * t),
                        width: 1,
                      ),
                      boxShadow: [
                        // Depth.
                        BoxShadow(
                          color: Colors.black.withOpacity(0.45 * t),
                          blurRadius: 20 * t,
                          offset: Offset(0, 7 * t),
                        ),
                        // Accent bloom, matching the player's other lifted
                        // surfaces. Negative spread keeps it a glow behind the
                        // card rather than a halo around the whole row.
                        BoxShadow(
                          color: themeColor.withOpacity(0.22 * t),
                          blurRadius: 26 * t,
                          spreadRadius: -8,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              animChild!,
            ],
          ),
        );
      },
      child: child,
    );
  }
}

/// A queue row's block (Flow's): darker than the sheet.
const Color _kRowColor = Color(0x38000000);

/// "Artist • 3:45", the line under a queue row's title (Flow's). The length
/// is the version shown and played ([shown], the audio of a video Auvy swapped
/// in, whose intro and outro made the video's longer), else the row's own; an
/// unknown length ('' or the "0:00" an old save carries) is left out.
String _artistAndLength(WidgetRef ref, Song song, [Song? shown]) {
  final looked = ref.watch(queueLengthsProvider.select((m) => m[song.id])) ?? '';
  final d = [shown?.duration ?? '', song.duration, looked]
      .firstWhere(hasKnownLength, orElse: () => '');
  if (d.isEmpty) return song.displayArtist;
  return '${song.displayArtist} • $d';
}

/// A small tick on a downloaded song's row.
class _DownloadedMark extends StatelessWidget {
  const _DownloadedMark({required this.songId, required this.color});
  final String songId;
  final Color color;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
        valueListenable: AudioCacheManager.cacheEpoch,
        builder: (context, _, __) => AudioCacheManager().isExplicitlyDownloadedOrTwin(songId)
            ? Padding(
                padding: const EdgeInsets.only(left: 8),
                child: Icon(Icons.check_circle_outline_rounded, size: 16, color: color),
              )
            : const SizedBox.shrink(),
      );
}

/// Which end of a joined pair a header button is.
enum _Side { left, right }

class _HeaderIcon extends StatelessWidget {
  final IconData icon;
  final bool active;
  final Color activeColor;
  final VoidCallback onTap;
  final _Side side;

  /// Replaces the glyph with a spinner and ignores taps. A tint alone wasn't visible
  /// long enough; refreshAutoplay keeps its busy flag for at least 550 ms so the
  /// spinner is seen.
  final bool busy;

  const _HeaderIcon({
    required this.icon,
    required this.active,
    required this.activeColor,
    required this.onTap,
    required this.side,
    this.busy = false,
  });

  @override
  Widget build(BuildContext context) {
    final lit = active || busy;
    // Flow's tonal pair: the accent's primary when on, its secondary
    // container when off; the outer ends round, the inner ones tight.
    final tones = AccentTones.of(activeColor);
    const full = Radius.circular(21);
    const edge = Radius.circular(6);
    // On a computer, hovered: lighter, with the hand pointer, as Clear is.
    return DesktopHover(
      builder: (context, hovered) {
    final base = lit ? tones.primary : tones.secondaryContainer;
    return GestureDetector(
      // Swallow taps while busy so a second press cannot re-enter the work. The
      // caller also guards, but the button should not even look tappable here.
      onTap: busy ? null : onTap,
      behavior: HitTestBehavior.opaque,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        width: 52, height: 42,
        decoration: BoxDecoration(
          color: hovered && !busy
              ? Color.alphaBlend(Colors.white.withOpacity(0.16), base)
              : base,
          borderRadius: BorderRadius.horizontal(
              left: side == _Side.left ? full : edge,
              right: side == _Side.right ? full : edge),
        ),
        child: busy
            ? Center(
                child: SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: tones.onPrimary),
                ),
              )
            : Icon(icon, size: 20, color: lit ? tones.onPrimary : tones.onSecondaryContainer),
      ),
    );
      },
    );
  }
}

class _HeaderPill extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final bool filled;
  final VoidCallback onTap;
  const _HeaderPill({super.key, required this.icon, required this.label, required this.color, this.filled = false, required this.onTap});

  @override
  Widget build(BuildContext context) {
    // On a computer, hovered: the hand pointer and a brighter pill, as the
    // header's other buttons show they can be clicked.
    return DesktopHover(
      builder: (context, hovered) {
        final fg = filled ? color : (hovered ? Colors.white : Colors.white70);
        return GestureDetector(
          onTap: onTap,
          behavior: HitTestBehavior.opaque,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            curve: Curves.easeOut,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: filled
                  ? color.withOpacity(hovered ? 0.26 : 0.16)
                  : Colors.white.withOpacity(hovered ? 0.16 : 0.08),
              borderRadius: BorderRadius.circular(21),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 16, color: fg),
                const SizedBox(width: 4),
                Text(label,
                    style: TextStyle(
                        color: fg,
                        fontSize: AuvyTokens.fontXs,
                        fontWeight: FontWeight.w600)),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _QueueItemTile extends ConsumerWidget {
  final int index;
  final int displayIndex;
  final Song song;
  final Color themeColor;

  /// Added by autoplay: marked with the radio glyph, as Flow marks radio songs.
  final bool fromAutoplay;
  final bool embedded;
  final QueuePull? pull;

  const _QueueItemTile({super.key, required this.index, required this.displayIndex, required this.song, required this.themeColor, this.fromAutoplay = false, this.embedded = false, this.pull});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cacheManager = AudioCacheManager();
    final isDownloaded = cacheManager.isExplicitlyDownloadedOrTwin(song.id);
    // Show the audio cover + clean title for un-played video rows in the queue.
    final display = conformedForDisplay(ref, song);

    final computer = DesktopShell.computer(context);

    void openAlbum() {
      HapticService.light();
      final album = ContentMenus.buildAlbumForSong(song);

      if (pull != null) {
        pull!.close();
      } else if (!embedded && Navigator.of(context).canPop()) {
        Navigator.pop(context); // close the queue sheet
      }
      if (AppNavigation.isPlayerOpen) {
        AppNavigation.closePlayer(context);
      }

      if (song.isSpokenWord) {
        openSpokenWordSource(ref, song);
      } else {
        AppNavigation.pushOnActiveTab(
          AlbumPage(album: album, artistName: song.artist, fallbackTrack: song),
          name: AppNavigation.albumTag(album),
        );
      }
    }

    void removeTrack() {
      HapticService.medium();
      if (!ref
          .read(listenTogetherProvider.notifier)
          .requestQueueRemove(song)) {
        ref.read(playerProvider.notifier).removeFromQueue(index);
      }
    }

    final rowCard = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 3),
      // Holding anywhere on the row picks it up to reorder (Flow's queue
      // has no handle).
      child: ReorderableDelayedDragStartListener(
        index: displayIndex,
        child: StreamexRowHover(
          borderRadius: BorderRadius.circular(14),
          child: Material(
            color: _kRowColor,
            borderRadius: BorderRadius.circular(14),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              hoverColor: computer ? Colors.transparent : null,
              highlightColor: computer ? Colors.transparent : null,
              onTap: () {
                if (ref
                    .read(listenTogetherProvider.notifier)
                    .requestQueueJump(song)) {
                  return;
                }
                ref.read(playerProvider.notifier).jumpToQueueIndex(index);
              },
              borderRadius: BorderRadius.circular(ListeningPolicy.roundArtwork(14)),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Row(
                  children: [
                    AuvyImage(path: display.image, width: 44, height: 44, borderRadius: 10),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(display.title,
                              maxLines: 1, overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: AuvyTokens.fontMd,
                                  fontWeight: FontWeight.w600)),
                          const SizedBox(height: 2),
                          Text(_artistAndLength(ref, song, display),
                              maxLines: 1, overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  color: AuvyTokens.textSecondary, fontSize: AuvyTokens.fontXs)),
                        ],
                      ),
                    ),
                    const SwipeHoverSlot(),
                    if (isDownloaded) ...[
                      const SizedBox(width: 8),
                      Icon(Icons.check_circle_outline_rounded,
                          size: 16, color: AccentTones.of(themeColor).primary),
                    ],
                    if (fromAutoplay) ...[
                      const SizedBox(width: 8),
                      Icon(Icons.sensors_rounded,
                          size: 18,
                          color: AccentTones.of(themeColor).primary.withValues(alpha: 0.75)),
                      const SizedBox(width: 4),
                    ],
                    // The handle says the row can be moved, and drags at once
                    // (holding anywhere on the row drags it too).
                    ReorderableDragStartListener(
                      index: displayIndex,
                      child: Container(
                        width: 40,
                        height: 56,
                        alignment: Alignment.center,
                        color: Colors.transparent,
                        child: Icon(Icons.drag_handle_rounded,
                            color: Colors.white.withValues(alpha: 0.35), size: 22),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );

    if (computer) {
      return SizedBox(
        height: _kTileHeight,
        child: SwipeActionTile(
          key: ValueKey('queue_desk_${song.id}_$displayIndex'),
          swipeId: 'queue_${song.id}_$displayIndex',
          onLongPress: () => ContentMenus.showSongMenu(context, song, ref),
          leftAction: SwipeAction(
            icon: Icons.album_outlined,
            label: song.isSpokenWord ? 'View show' : 'View album',
            color: themeColor,
            onTap: (_) => openAlbum(),
          ),
          extraDesktopActions: [
            SwipeAction(
              icon: Icons.playlist_add_rounded,
              label: 'Add to playlist',
              color: themeColor,
              onTap: (_) => showAddToPlaylistSheet(context, ref, song, themeColor),
            ),
          ],
          // A circled minus, so it can't be mistaken for Add to playlist's
          // list-and-plus beside it.
          rightAction: SwipeAction(
            icon: Icons.remove_circle_outline_rounded,
            label: 'Remove from queue',
            color: Colors.redAccent,
            onTap: (_) => removeTrack(),
          ),
          child: rowCard,
        ),
      );
    }

    return SizedBox(
      height: _kTileHeight,
      child: Dismissible(
        key: ValueKey('dismiss_${song.id}_$displayIndex'),
        direction: DismissDirection.horizontal,
        confirmDismiss: (direction) async {
          if (direction == DismissDirection.startToEnd) {
            openAlbum();
            return false;
          }
          return true;
        },
        onDismissed: (_) => removeTrack(),
        background: _buildSwipeAction(Alignment.centerLeft, Icons.album_outlined, themeColor, "View album"),
        secondaryBackground: _buildSwipeAction(Alignment.centerRight, Icons.playlist_remove_rounded, themeColor, "Remove", remove: true),
        child: rowCard,
      ),
    );
  }
}

/// Flow's queue swipe background: one block in the action's tone (the
/// error container colour for a removal, the tertiary one otherwise), its
/// icon and label side by side at the edge the row left.
Widget _buildSwipeAction(Alignment alignment, IconData icon, Color accent, String label,
    {bool remove = false}) {
  final scheme = AccentTones.of(accent).scheme;
  final bg = remove ? scheme.errorContainer : scheme.tertiaryContainer;
  final fg = remove ? scheme.onErrorContainer : scheme.onTertiaryContainer;
  return Container(
    margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 3),
    padding: const EdgeInsets.symmetric(horizontal: 24),
    alignment: alignment,
    decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(14)),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, color: fg, size: 24),
        const SizedBox(width: 8),
        Text(label, style: TextStyle(color: fg, fontSize: 14, fontWeight: FontWeight.w500)),
      ],
    ),
  );
}

/// The pulled queue's list while the sheet is below full height: held still,
/// and a drag on it moves the sheet instead (see [QueuePull.locked]). The
/// plain list otherwise, and always outside the player.
class _PullLock extends StatefulWidget {
  const _PullLock({required this.pull, required this.builder});
  final QueuePull? pull;
  final Widget Function(BuildContext context, bool locked) builder;

  @override
  State<_PullLock> createState() => _PullLockState();
}

class _PullLockState extends State<_PullLock> {
  double _drag = 0;
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    final pull = widget.pull;
    if (pull == null) return widget.builder(context, false);
    return ValueListenableBuilder<bool>(
      valueListenable: pull.locked,
      builder: (context, locked, _) => GestureDetector(
        behavior: HitTestBehavior.translucent,
        onVerticalDragStart: !locked
            ? null
            : (_) {
                _dragging = true;
                _drag = 0;
                pull.claim();
              },
        onVerticalDragUpdate: !locked
            ? null
            : (d) {
                final dy = d.primaryDelta ?? 0;
                _drag += dy;
                pull.dragBy(dy);
              },
        onVerticalDragEnd: !locked
            ? null
            : (d) {
                final drag = _drag;
                _dragging = false;
                _drag = 0;
                pull.settle(d.primaryVelocity ?? 0, drag);
              },
        onVerticalDragCancel: !locked
            ? null
            : () {
                if (!_dragging) return;
                final drag = _drag;
                _dragging = false;
                _drag = 0;
                pull.settle(0, drag);
              },
        child: widget.builder(context, locked),
      ),
    );
  }
}

/// Lengths found for queue songs that arrived without one, by song id.
final queueLengthsProvider = StateProvider<Map<String, String>>((ref) => const {});

/// Song ids already looked up this session, found or not.
final Set<String> _queueLengthsAsked = {};

/// Looks up, in one batch, the lengths of [songs] that have none (YouTube
/// songs only), and adds what it finds to [queueLengthsProvider].
void askQueueLengths(ProviderContainer container, Iterable<Song> songs) {
  if (ListeningPolicy.offlineMode) return;
  final ids = <String>[
    for (final s in songs)
      if (s.id.length == 11 &&
          !hasKnownLength(s.duration) &&
          (container.read(queueLengthsProvider)[s.id] == null) &&
          _queueLengthsAsked.add(s.id))
        s.id,
  ];
  if (ids.isEmpty) return;
  unawaited(() async {
    try {
      final found = await container.read(searchServiceProvider).songDetails(ids);
      final add = <String, String>{
        for (final e in found.entries)
          if (hasKnownLength(e.value.duration)) e.key: e.value.duration,
      };
      if (add.isEmpty) return;
      container.read(queueLengthsProvider.notifier).update((m) => {...m, ...add});
    } catch (_) {
      // Offline or refused: asked again next time the queue is shown.
      _queueLengthsAsked.removeAll(ids);
    }
  }());
}
