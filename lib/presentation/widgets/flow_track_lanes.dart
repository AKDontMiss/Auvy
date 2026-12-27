import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:auvy/core/desktop/desktop_platform.dart';
import 'package:auvy/presentation/desktop/desktop_hover.dart';
import 'package:auvy/presentation/desktop/desktop_shell.dart';
import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/presentation/theme/auvy_tokens.dart';
import 'package:auvy/presentation/widgets/add_to_playlist_sheet.dart';
import 'package:auvy/presentation/widgets/animated_toast.dart';
import 'package:auvy/presentation/widgets/auvy_image.dart';
import 'package:auvy/presentation/widgets/content_menus.dart';
import 'package:auvy/presentation/widgets/explicit_badge.dart';
import 'package:auvy/presentation/widgets/hold_to_open.dart';
import 'package:auvy/presentation/widgets/now_playing_row.dart';
import 'package:auvy/presentation/widgets/queue_fly_overlay.dart';
import 'package:auvy/providers/conform_provider.dart';
import 'package:auvy/providers/density_provider.dart';
import 'package:auvy/providers/listen_together_provider.dart';
import 'package:auvy/providers/player_provider.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/services/haptic_service.dart';
import 'package:auvy/services/listening_policy.dart';

/// Flow's track shelf (MusicTrackShelf): songs as pages of four compact rows
/// that swipe sideways, one rounded group per page with a hairline between
/// rows, and dots under it. Used for Quick picks, and for any browse section
/// that holds only songs.
///
/// A computer's page holds as many columns of four as the width fits (up to
/// three), with floating `<` / `>` arrow buttons and clickable dots so mouse
/// users never have to drag-slide. At most seven pages; the songs are shown as
/// given, never repeated to fill a page.
class FlowTrackLanes extends ConsumerStatefulWidget {
  const FlowTrackLanes({super.key, required this.songs, required this.onTap, this.trailing});

  final List<Song> songs;

  /// An action at the end of each row (a playlist's suggestions put their add
  /// button here). Null, as on Home, leaves the rows as they were.
  final Widget Function(Song song)? trailing;

  /// A row was tapped: the song, and every song the lanes show, in order.
  final void Function(Song song, List<Song> shown) onTap;

  static const int perColumn = 4;
  static const int maxPages = 7;

  @override
  ConsumerState<FlowTrackLanes> createState() => _FlowTrackLanesState();
}

class _FlowTrackLanesState extends ConsumerState<FlowTrackLanes> {
  final PageController _controller = PageController();
  final ValueNotifier<int> _page = ValueNotifier(0);

  @override
  void dispose() {
    _controller.dispose();
    _page.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.songs.isEmpty) return const SizedBox.shrink();
    const per = FlowTrackLanes.perColumn;
    final columns = DesktopPlatform.isComputer
        ? (MediaQuery.sizeOf(context).width / 380).floor().clamp(1, 3)
        : 1;
    final perPage = per * columns;
    final shown = widget.songs.take(perPage * FlowTrackLanes.maxPages).toList();
    final pageCount = (shown.length / perPage).ceil().clamp(1, FlowTrackLanes.maxPages);
    final accent = ref.watch(themeProvider);

    Widget group(List<Song> songs) => ClipRRect(
          borderRadius: BorderRadius.circular(18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < songs.length; i++) ...[
                if (i > 0) const SizedBox(height: 2),
                ColoredBox(
                  color: AuvyTokens.raised,
                  // The current song's row is lit, the same as everywhere.
                  child: NowPlayingRowBackground(
                    rowId: songs[i].id,
                    title: songs[i].title,
                    artist: songs[i].displayArtist,
                    duration: songs[i].duration,
                    radius: 0,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      child: FlowTrackRow(
                        song: songs[i],
                        onTap: () => widget.onTap(songs[i], shown),
                        trailing: widget.trailing?.call(songs[i]),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        );

    final computer = DesktopShell.computer(context);
    void goPage(int target) {
      if (!_controller.hasClients) return;
      _controller.animateToPage(
        target.clamp(0, pageCount - 1),
        duration: const Duration(milliseconds: 340),
        curve: StreamexMotion.tiltSettle,
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          height: 254,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              PageView.builder(
                controller: _controller,
                itemCount: pageCount,
                onPageChanged: (p) => _page.value = p,
                itemBuilder: (context, pageIdx) {
                  final start = pageIdx * perPage;
                  final end = (start + perPage).clamp(0, shown.length);
                  final pageSongs = shown.sublist(start, end);
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (var c = 0; c < columns; c++) ...[
                          if (c > 0) const SizedBox(width: 12),
                          Expanded(child: group(pageSongs.skip(c * per).take(per).toList())),
                        ],
                      ],
                    ),
                  );
                },
              ),
              if (computer && pageCount > 1)
                ValueListenableBuilder<int>(
                  valueListenable: _page,
                  builder: (_, cur, _) => Stack(
                    children: [
                      if (cur > 0)
                        Align(
                          alignment: Alignment.centerLeft,
                          child: Padding(
                            padding: const EdgeInsets.only(left: 8),
                            child: DesktopRailArrowButton(
                              icon: Icons.chevron_left_rounded,
                              tooltip: 'Previous page',
                              onPressed: () => goPage(cur - 1),
                            ),
                          ),
                        ),
                      if (cur < pageCount - 1)
                        Align(
                          alignment: Alignment.centerRight,
                          child: Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: DesktopRailArrowButton(
                              icon: Icons.chevron_right_rounded,
                              tooltip: 'Next page',
                              onPressed: () => goPage(cur + 1),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        if (pageCount > 1)
          ValueListenableBuilder<int>(
            valueListenable: _page,
            builder: (_, cur, _) => Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: List.generate(
                  pageCount,
                  (i) => Semantics(
                    button: computer,
                    label: 'Page ${i + 1}',
                    child: MouseRegion(
                      cursor: computer ? SystemMouseCursors.click : MouseCursor.defer,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: computer ? () => goPage(i) : null,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 220),
                            width: cur == i ? 18 : 6,
                            height: 6,
                            decoration: BoxDecoration(
                              color: cur == i ? accent : Colors.white24,
                              borderRadius: BorderRadius.circular(3),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// One compact song row of a track lane: cover, title, artist. Press and hold
/// opens the song's menu; the hold is visible while it charges.
class FlowTrackRow extends ConsumerWidget {
  final Song song;
  final VoidCallback onTap;
  final Widget? trailing;
  final bool showDesktopMore;
  const FlowTrackRow({
    super.key,
    required this.song,
    required this.onTap,
    this.trailing,
    this.showDesktopMore = true,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The played version's square cover and clean title once resolved; the
    // tap still plays the original row, so queue logic is unchanged.
    final display = conformedForDisplay(ref, song);
    final isDesktop = DesktopShell.computer(context);
    final isCurrent = watchIsCurrentRow(
      ref,
      rowId: song.id,
      altId: display.id,
      title: display.title,
      artist: song.displayArtist,
      duration: song.duration,
    );
    final isPlaying = isCurrent && ref.watch(playerProvider.select((p) => p.isPlaying));
    final artSize = densityNow.artwork(48);

    // This InkWell's own ripple is the hold animation every other tile
    // copies, so it draws none (see HoldToOpen).
    return DesktopHover(
      builder: (context, hovered) => HoldToOpen(
        borderRadius: BorderRadius.circular(10),
        ripple: false,
        onHold: () => ContentMenus.showSongMenu(context, song, ref),
        child: StreamexRowHover(
          borderRadius: BorderRadius.circular(10),
          child: Semantics(
            button: true,
            label: '${display.title}, ${song.displayArtist}',
            child: InkWell(
              onTap: () {
                if (isCurrent && isDesktop) {
                  if (!ref.read(listenTogetherProvider.notifier).scheduleToggle()) {
                    ref.read(playerProvider.notifier).togglePlay();
                  }
                  return;
                }
                onTap();
              },
              borderRadius: BorderRadius.circular(10),
              hoverColor: Colors.transparent,
              highlightColor: isDesktop ? Colors.transparent : null,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
                child: Row(
                  children: [
                    AnimatedScale(
                      scale: hovered ? 1.05 : 1.0,
                      duration: StreamexMotion.navDuration,
                      curve: StreamexMotion.standard,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(ListeningPolicy.roundArtwork(8)),
                        child: SizedBox(
                          width: artSize,
                          height: artSize,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              AuvyImage(
                                  path: display.image,
                                  width: artSize,
                                  height: artSize,
                                  fit: BoxFit.cover),
                              if (!isDesktop)
                                NowPlayingArtOverlay(
                                    rowId: song.id,
                                    altId: display.id,
                                    title: display.title,
                                    artist: song.displayArtist,
                                    duration: song.duration,
                                    borderRadius: 0,
                                    barSize: 12)
                              else
                                AnimatedOpacity(
                                  opacity: (hovered || isPlaying) ? 1.0 : 0.0,
                                  duration: StreamexMotion.overlayDuration,
                                  curve: StreamexMotion.standard,
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      color: Colors.black.withValues(alpha: 0.45),
                                    ),
                                    child: Center(
                                      child: AnimatedSwitcher(
                                        duration: const Duration(milliseconds: 160),
                                        child: Icon(
                                          isPlaying
                                              ? Icons.pause_rounded
                                              : Icons.play_arrow_rounded,
                                          key: ValueKey<bool>(isPlaying),
                                          color: Colors.white,
                                          size: 22,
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
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          NowPlayingTitle(
                              title: display.title,
                              rowId: song.id,
                              altId: display.id,
                              artist: song.displayArtist,
                              duration: song.duration,
                              style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: AuvyTokens.fontMd,
                                  fontWeight: FontWeight.w600)),
                          ExplicitArtistLine(
                            isExplicit: song.isExplicit == true,
                            text: song.displayArtist,
                            style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.72),
                                fontSize: AuvyTokens.fontXs),
                            badgeSize: 11,
                          ),
                        ],
                      ),
                    ),
                    if (isDesktop && hovered && trailing == null) ...[
                      const SizedBox(width: 4),
                      Builder(builder: (ctx) {
                        final isQueued =
                            ref.read(playerProvider.notifier).isPendingInQueue(song);
                        return _DesktopLaneQuickAction(
                          icon: isQueued
                              ? Icons.remove_from_queue_rounded
                              : Icons.queue_music_rounded,
                          tooltip: isQueued ? 'Remove from queue' : 'Add to queue',
                          color: const Color(0xFFFFD740),
                          onTap: (pos) {
                            HapticService.medium();
                            final player = ref.read(playerProvider.notifier);
                            final wasQueued = player.isPendingInQueue(song);
                            final added = player.toggleQueue(song);
                            if (!QueueFlyOverlay.fly(
                              context,
                              from: pos,
                              imageUrl: display.image,
                              reverse: wasQueued,
                            )) {
                              AnimatedToast.message(
                                  added ? 'Added to queue' : 'Removed from queue');
                            }
                          },
                        );
                      }),
                      _DesktopLaneQuickAction(
                        icon: Icons.playlist_add_rounded,
                        tooltip: 'Add to playlist',
                        color: ref.read(themeProvider),
                        onTap: (pos) {
                          HapticService.selection();
                          showAddToPlaylistSheet(
                            context,
                            ref,
                            song,
                            ref.read(themeProvider),
                            toastOrigin: pos,
                          );
                        },
                      ),
                      if (showDesktopMore)
                        _DesktopLaneQuickAction(
                          icon: Icons.more_vert_rounded,
                          tooltip: 'More options',
                          color: Colors.white70,
                          onTap: (_) => ContentMenus.showSongMenu(context, song, ref),
                        ),
                    ] else if (trailing != null) ...[
                      const SizedBox(width: 8),
                      trailing!,
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DesktopLaneQuickAction extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final Color color;
  final ValueChanged<Offset> onTap;

  const _DesktopLaneQuickAction({
    required this.icon,
    required this.tooltip,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        type: MaterialType.transparency,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          hoverColor: color.withValues(alpha: 0.16),
          onTap: () {
            final box = context.findRenderObject() as RenderBox?;
            final pos = box != null && box.hasSize
                ? box.localToGlobal(box.size.center(Offset.zero))
                : Offset.zero;
            onTap(pos);
          },
          child: SizedBox(
            width: 30,
            height: 30,
            child: Icon(icon, size: 17, color: color),
          ),
        ),
      ),
    );
  }
}
