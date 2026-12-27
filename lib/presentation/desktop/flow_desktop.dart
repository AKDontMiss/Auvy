import 'dart:async';
import 'package:flutter/material.dart' hide RepeatMode;
import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/physics.dart' show SpringDescription, SpringSimulation;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/presentation/desktop/desktop_hover.dart';
import 'package:auvy/presentation/desktop/desktop_popup.dart';
import 'package:auvy/presentation/widgets/apple_glass_slider.dart';
export 'package:auvy/presentation/widgets/apple_glass_slider.dart';
import 'package:auvy/presentation/widgets/content_menus.dart';
import 'package:auvy/providers/intelligence_provider.dart';
import 'package:auvy/presentation/pages/library_page.dart';

import 'package:auvy/core/app_navigation.dart';
import 'package:auvy/logic/media_kind.dart';
import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/presentation/desktop/desktop_shell.dart';
import 'package:auvy/presentation/pages/history_page.dart';
import 'package:auvy/presentation/pages/player_page.dart';
import 'package:auvy/presentation/pages/playlist_page.dart';
import 'package:auvy/presentation/pages/settings_page.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:auvy/presentation/widgets/auvy_image.dart';
import 'package:auvy/presentation/widgets/coach_marks.dart';
import 'package:auvy/presentation/widgets/seek_hover.dart';
import 'package:auvy/presentation/widgets/player_menu_sheet.dart';
import 'package:auvy/presentation/widgets/queue_fly_overlay.dart';
import 'package:auvy/presentation/widgets/queue_sheet.dart';
import 'package:auvy/providers/account_provider.dart';
import 'package:auvy/providers/conform_provider.dart';
import 'package:auvy/providers/library_provider.dart';
import 'package:auvy/providers/player_provider.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/services/haptic_service.dart';
import 'package:auvy/services/listening_policy.dart';

// Auvy on a computer: Flow's look in a desktop's arrangement. The expanded
// navigation rail as a sidebar (with the pinned playlists), a search bar over
// the pages, a player bar docked along the bottom, and Flow's side pane (the
// queue or the lyrics) beside the pages. Everything inside is the phones' own
// pages, menus and sheets.

ColorScheme _scheme(WidgetRef ref) => AccentTones.of(ref.watch(themeProvider)).scheme;

/// What the side pane shows, or null when it is closed.
enum DesktopPane { queue, lyrics }

/// The window width from which the sidebar opens out and the queue pane
/// sits beside a page; below it the page keeps its room.
const double roomyWidth = 1000;

/// What currently occupies the desktop center pane above the active tab page.
///
/// Both [player] and [lyrics] stay framed inside the center column beside the
/// left sidebar. The docked bottom mini-player stays visible only while
/// browsing (`none`), and the standalone browsing Queue pane is dismissed when
/// opening [lyrics].
enum DesktopCenterOverlay { none, player, lyrics }

/// Active desktop center-pane overlay (`none` = regular tab pages).
final ValueNotifier<DesktopCenterOverlay> desktopCenterOverlay =
    ValueNotifier(DesktopCenterOverlay.none);

/// Where closing desktop full-page lyrics should return (`player` if opened
/// from the player, `none` if opened from the mini-player / browsing pages).
DesktopCenterOverlay _desktopLyricsReturnTarget = DesktopCenterOverlay.none;

void openDesktopPlayer() {
  desktopCenterOverlay.value = DesktopCenterOverlay.player;
}

void openDesktopLyrics() {
  if (desktopCenterOverlay.value != DesktopCenterOverlay.lyrics) {
    _desktopLyricsReturnTarget = desktopCenterOverlay.value;
  }
  // Dismiss the standalone browsing Queue pane so desktop Lyrics gets the full
  // studio canvas and closing Lyrics returns cleanly to browsing without the
  // Queue sliding back open.
  if (desktopPane.value != null) {
    desktopPane.value = null;
  }
  desktopCenterOverlay.value = DesktopCenterOverlay.lyrics;
}

void toggleDesktopLyrics() {
  if (desktopCenterOverlay.value == DesktopCenterOverlay.lyrics) {
    closeDesktopOverlay();
  } else {
    openDesktopLyrics();
  }
}

void closeDesktopOverlay() {
  if (desktopCenterOverlay.value == DesktopCenterOverlay.lyrics) {
    final back = _desktopLyricsReturnTarget;
    _desktopLyricsReturnTarget = DesktopCenterOverlay.none;
    desktopCenterOverlay.value = back;
  } else {
    _desktopLyricsReturnTarget = DesktopCenterOverlay.none;
    desktopCenterOverlay.value = DesktopCenterOverlay.none;
  }
}

void closeDesktopPlayerAndLyrics() {
  _desktopLyricsReturnTarget = DesktopCenterOverlay.none;
  desktopCenterOverlay.value = DesktopCenterOverlay.none;
}

/// The pane beside the pages, for the session: Up next or Lyrics, or null when
/// it is closed.
final ValueNotifier<DesktopPane?> desktopPane = ValueNotifier(null);

/// The player's own side pane tab, kept apart from [desktopPane] so that
/// choosing a tab in the player never opens a pane beside the pages.
final ValueNotifier<DesktopPane> playerPaneTab = ValueNotifier(DesktopPane.queue);

/// Whether the player's desktop side pane (Up next / Lyrics) is shown when the
/// window is wide enough. Toggled from the player top bar.
// Hidden when the player opens: the cover and controls get the room, and the
// pane is one click away (the player's top-right button, or its queue and
// lyrics buttons, which open it on their tab). Kept for the session once
// opened.
final ValueNotifier<bool> playerSidePaneVisible = ValueNotifier(false);

/// Whether the sidebar is expanded (labels and playlists) or collapsed to
/// the rail.
final ValueNotifier<bool> desktopSidebarExpanded = ValueNotifier(true);

void _togglePane(DesktopPane p) {
  final opening = desktopPane.value != p;
  if (opening && desktopCenterOverlay.value == DesktopCenterOverlay.lyrics) {
    closeDesktopPlayerAndLyrics();
  }
  desktopPane.value = opening ? p : null;
}

// ── Sidebar ────────────────────────────────────────────────────────────────

/// StreameX-inspired floating glass sidebar for computers (Mac and Windows):
/// inset 12 px floating card (`rounded-2xl`), translucent vertical glass
/// gradient with `white/10` hairline border, top sheen, and ambient shadow;
/// `Home`, `Search`, `Library` nav items with active frosted pill and
/// `200 ms cubic-bezier(0.4, 0, 0.2, 1)` hover highlight + icon `scale(1.10)`.
class FlowDesktopSidebar extends ConsumerWidget {
  const FlowDesktopSidebar({super.key, required this.currentIndex, required this.onTab});
  final int currentIndex;
  final ValueChanged<int> onTab;

  static const double width = 256;
  static const double collapsedWidth = 84;

  static const _tabs = [
    (Icons.home_outlined, Icons.home_rounded, 'Home'),
    (Icons.search_outlined, Icons.search_rounded, 'Search'),
    (Icons.library_music_outlined, Icons.library_music_rounded, 'Library'),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = _scheme(ref);
    return ValueListenableBuilder<bool>(
      valueListenable: desktopSidebarExpanded,
      builder: (context, wanted, _) {
        // Collapsed on its own in a narrow window, leaving the page room.
        final canExpand = MediaQuery.sizeOf(context).width >= roomyWidth;
        final expanded = wanted && canExpand;
        final playlists = _playlists(ref);
        final likedCount = ref.watch(libraryProvider.select((s) => s.likedSongIds.length));
        final downloadsCount = ref.watch(
          libraryProvider.select((s) => (s.playlistSongs['Downloads'] ?? const <Song>[]).length),
        );
        return AnimatedContainer(
          duration: const Duration(milliseconds: 240),
          curve: StreamexMotion.standard,
          width: expanded ? width : collapsedWidth,
          padding: const EdgeInsets.fromLTRB(8, 8, 4, 8),
          child: Container(
            // Keeps Auvy's own themed background (DynamicBackground shows
            // through naturally) while framing the floating StreameX rail with
            // a quiet hairline border.
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.white.withValues(alpha: 0.045),
                  Colors.white.withValues(alpha: 0.022),
                ],
              ),
              border: Border.all(color: Colors.white.withValues(alpha: 0.065)),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: LayoutBuilder(
                builder: (context, box) {
                  // Only reveal expanded text labels once the animated width
                  // has opened past 180 px, preventing any text/avatar/playlist
                  // clipping or RenderFlex overflow mid-transition.
                  final showLabels = expanded && box.maxWidth >= 180;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Brand header + collapse toggle.
                      SizedBox(
                        height: 56,
                        child: Padding(
                          padding: EdgeInsets.symmetric(horizontal: showLabels ? 14 : 6),
                          child: Row(
                            mainAxisAlignment: showLabels ? MainAxisAlignment.spaceBetween : MainAxisAlignment.center,
                            children: [
                              if (showLabels)
                                Padding(
                                  padding: const EdgeInsets.only(left: 6),
                                  child: Text(
                                    'Auvy',
                                    style: TextStyle(
                                      color: scheme.onSurface,
                                      fontSize: 20,
                                      fontWeight: FontWeight.w600,
                                      letterSpacing: -0.4,
                                    ),
                                  ),
                                ),
                              if (canExpand)
                                IconButton(
                                  tooltip: expanded ? 'Collapse' : 'Expand',
                                  icon: Icon(
                                    expanded ? Icons.menu_open_rounded : Icons.menu_rounded,
                                    color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
                                    size: 19,
                                  ),
                                  hoverColor: Colors.white.withValues(alpha: 0.06),
                                  onPressed: () => desktopSidebarExpanded.value = !expanded,
                                )
                              else
                                Icon(Icons.graphic_eq_rounded, color: scheme.primary, size: 22),
                            ],
                          ),
                        ),
                      ),
                      // Primary navigation (Home, Search, Library) with
                      // StreameX spring-gliding active glass pill.
                      Padding(
                        padding: EdgeInsets.symmetric(horizontal: showLabels ? 10 : 8),
                        child: _PrimaryNavStack(
                          tabs: _tabs,
                          currentIndex: currentIndex,
                          expanded: showLabels,
                          scheme: scheme,
                          onTab: onTab,
                        ),
                      ),
                      // Scrollable library shortcuts (Liked Songs, Recently,
                      // Downloads) + pinned & most-played playlists. Keeping
                      // both in one Expanded ListView prevents any overflow on
                      // shorter desktop windows.
                      Expanded(
                        child: ListView(
                          padding: EdgeInsets.fromLTRB(
                              showLabels ? 10 : 8, 10, showLabels ? 10 : 8, 8),
                          children: [
                            Padding(
                              padding: EdgeInsets.fromLTRB(
                                  showLabels ? 8 : 6, 2, showLabels ? 8 : 6, 8),
                              child: Divider(height: 1, color: Colors.white.withValues(alpha: 0.08)),
                            ),
                            _SidebarShortcutItem(
                              label: 'Liked Songs',
                              count: likedCount > 0 ? likedCount : null,
                              expanded: showLabels,
                              scheme: scheme,
                              badge: _ShortcutBadge(
                                size: showLabels ? 32 : 38,
                                radius: showLabels ? 7 : 8,
                                icon: Icons.favorite_rounded,
                                iconSize: showLabels ? 16 : 19,
                                iconColor: scheme.onPrimary,
                                gradient: LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: [
                                    scheme.primary,
                                    Color.lerp(scheme.primary, scheme.tertiary, 0.45) ??
                                        scheme.primaryContainer,
                                  ],
                                ),
                                borderColor: Colors.white.withValues(alpha: 0.16),
                              ),
                              onTap: () => _openSystemFolder(ref, 'Liked Songs', likedCount),
                            ),
                            _SidebarShortcutItem(
                              label: 'Recently',
                              expanded: showLabels,
                              scheme: scheme,
                              badge: _ShortcutBadge(
                                size: showLabels ? 32 : 38,
                                radius: showLabels ? 7 : 8,
                                icon: Icons.history_rounded,
                                iconSize: showLabels ? 17 : 20,
                                iconColor: scheme.onSecondaryContainer,
                                color: scheme.secondaryContainer.withValues(alpha: 0.65),
                                borderColor: Colors.white.withValues(alpha: 0.09),
                              ),
                              onTap: () => AppNavigation.pushOnActiveTab(
                                const HistoryPage(),
                                name: 'history',
                              ),
                            ),
                            if (downloadsCount > 0)
                              _SidebarShortcutItem(
                                label: 'Downloads',
                                count: downloadsCount,
                                expanded: showLabels,
                                scheme: scheme,
                                badge: _ShortcutBadge(
                                  size: showLabels ? 32 : 38,
                                  radius: showLabels ? 7 : 8,
                                  icon: Icons.download_done_rounded,
                                  iconSize: showLabels ? 17 : 20,
                                  iconColor: scheme.primary,
                                  color: scheme.secondaryContainer.withValues(alpha: 0.65),
                                  borderColor: Colors.white.withValues(alpha: 0.09),
                                ),
                                onTap: () => _openSystemFolder(ref, 'Downloads', downloadsCount),
                              ),
                            if (playlists.isNotEmpty) ...[
                              if (showLabels)
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(10, 18, 4, 6),
                                  child: Text(
                                    'PLAYLISTS',
                                    style: TextStyle(
                                      color: Colors.white.withValues(alpha: 0.55),
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      letterSpacing: 1.1,
                                    ),
                                  ),
                                )
                              else
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(6, 8, 6, 8),
                                  child: Divider(height: 1, color: Colors.white.withValues(alpha: 0.08)),
                                ),
                              for (final p in playlists)
                                showLabels ? _PlaylistItem(item: p) : _PlaylistCover(item: p),
                            ],
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        child: Divider(height: 1, color: Colors.white.withValues(alpha: 0.08)),
                      ),
                      const SizedBox(height: 8),
                      Padding(
                        padding: EdgeInsets.symmetric(horizontal: showLabels ? 10 : 8),
                        child: _NavItem(
                          icon: Icons.settings_outlined,
                          selectedIcon: Icons.settings_rounded,
                          label: 'Settings',
                          selected: false,
                          expanded: showLabels,
                          scheme: scheme,
                          onTap: () => AppNavigation.pushOnActiveTab(const SettingsPage(), name: 'settings'),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Padding(
                        padding: EdgeInsets.symmetric(horizontal: showLabels ? 10 : 8),
                        child: _AccountItem(expanded: showLabels),
                      ),
                      const SizedBox(height: 12),
                    ],
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }

  /// Opens one of Auvy's built-in library folders (`Liked Songs`, `Downloads`)
  /// on the active tab, matching LibraryPage's destination and route name so
  /// tapping it when already open de-duplicates instead of stacking.
  static void _openSystemFolder(WidgetRef ref, String title, int count) {
    final all = ref.read(libraryProvider).allItems;
    LibraryItem? existing;
    for (final i in all) {
      if (i.title == title) {
        existing = i;
        break;
      }
    }
    final item = existing ??
        LibraryItem(
          title: title,
          subtitle: 'Playlist • $count ${count == 1 ? 'song' : 'songs'}',
          image: title == 'Downloads'
              ? 'assets/images/download_cyan.webp'
              : 'assets/images/liked_songs_cyan.webp',
          isPinned: title == 'Liked Songs',
          category: LibraryCategory.folder,
          dateAdded: DateTime(2024),
          songCount: count,
          isSystemFolder: true,
        );
    AppNavigation.pushOnActiveTab(
      PlaylistPage(libraryPlaylist: item),
      name: AppNavigation.playlistTag(title),
    );
  }

  /// How many most-played playlists join the pinned ones.
  static const int _mostPlayed = 5;

  /// The pinned playlists, then the most played of the rest (by the plays of
  /// the songs in them).
  static List<LibraryItem> _playlists(WidgetRef ref) {
    final (allItems, playlistSongs) = ref.watch(
      libraryProvider.select((s) => (s.allItems, s.playlistSongs)),
    );
    final counts = ref.watch(intelligenceProvider.select((s) => s.playCounts));
    final lists = [
      for (final i in allItems)
        if (i.category == LibraryCategory.playlist && !i.isSystemFolder) i,
    ];
    final pinned = [for (final i in lists) if (i.isPinned) i];
    final scored = <(LibraryItem, int)>[];
    for (final i in lists) {
      if (i.isPinned) continue;
      var plays = 0;
      for (final song in playlistSongs[i.title] ?? const <Song>[]) {
        plays += counts[song.id] ?? 0;
      }
      if (plays > 0) scored.add((i, plays));
    }
    scored.sort((a, b) => b.$2.compareTo(a.$2));
    return [...pinned, for (final (i, _) in scored.take(_mostPlayed)) i];
  }
}

/// StreameX-style primary sidebar nav stack: a single frosted glass active pill
/// that glides smoothly with spring physics from Home → Search → Library
/// (matching Framer Motion's `layoutId` pill on streamex.sh), layered beneath
/// interactive 3D-tilting sidebar tiles.
class _PrimaryNavStack extends StatefulWidget {
  const _PrimaryNavStack({
    required this.tabs,
    required this.currentIndex,
    required this.expanded,
    required this.scheme,
    required this.onTab,
  });

  final List<(IconData, IconData, String)> tabs;
  final int currentIndex;
  final bool expanded;
  final ColorScheme scheme;
  final ValueChanged<int> onTab;

  static const double _itemHeight = 42.0;
  static const double _itemGap = 4.0;
  static const double _stride = _itemHeight + _itemGap;

  @override
  State<_PrimaryNavStack> createState() => _PrimaryNavStackState();
}

class _PrimaryNavStackState extends State<_PrimaryNavStack>
    with SingleTickerProviderStateMixin {
  static const _spring = SpringDescription(mass: 1.0, stiffness: 380.0, damping: 32.0);
  late final AnimationController _pillCtrl;
  int? _hoveredIndex;

  int get _clampedIndex => widget.currentIndex.clamp(0, widget.tabs.length - 1);

  @override
  void initState() {
    super.initState();
    _pillCtrl = AnimationController.unbounded(
      vsync: this,
      value: _clampedIndex.toDouble(),
    );
  }

  @override
  void didUpdateWidget(covariant _PrimaryNavStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.currentIndex != widget.currentIndex) {
      final target = _clampedIndex.toDouble();
      if (MediaQuery.disableAnimationsOf(context)) {
        _pillCtrl.value = target;
      } else {
        final sim = SpringSimulation(_spring, _pillCtrl.value, target, _pillCtrl.velocity);
        _pillCtrl.animateWith(sim);
      }
    }
  }

  @override
  void dispose() {
    _pillCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = widget.scheme;
    final activeHovered = _hoveredIndex == _clampedIndex;

    return Stack(
      clipBehavior: Clip.none,
      children: [
        // Single spring-gliding frosted active pill (matches StreameX's
        // Framer Motion layoutId pill cleanly without exaggerated stretch).
        AnimatedBuilder(
          animation: _pillCtrl,
          builder: (context, child) {
            final top = (_pillCtrl.value * _PrimaryNavStack._stride)
                .clamp(0.0, (widget.tabs.length - 1) * _PrimaryNavStack._stride);
            return Positioned(
              left: 0,
              right: 0,
              top: top,
              height: _PrimaryNavStack._itemHeight,
              child: IgnorePointer(child: child),
            );
          },
          child: AnimatedContainer(
            duration: StreamexMotion.navDuration,
            curve: StreamexMotion.standard,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              color: scheme.secondaryContainer
                  .withValues(alpha: activeHovered ? 0.88 : 0.78),
              border: Border.all(
                color: Colors.white.withValues(alpha: activeHovered ? 0.14 : 0.09),
                width: 1,
              ),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x66000000),
                  offset: Offset(0, 6),
                  blurRadius: 14,
                  spreadRadius: -8,
                ),
              ],
            ),
          ),
        ),
        Column(
          children: [
            for (var i = 0; i < widget.tabs.length; i++) ...[
              if (i > 0) const SizedBox(height: _PrimaryNavStack._itemGap),
              CoachAnchor(
                id: 'nav.$i',
                child: _NavItem(
                  icon: widget.tabs[i].$1,
                  selectedIcon: widget.tabs[i].$2,
                  label: widget.tabs[i].$3,
                  selected: i == _clampedIndex,
                  expanded: widget.expanded,
                  scheme: scheme,
                  useExternalActivePill: true,
                  onHoverChanged: (h) {
                    if (h) {
                      setState(() => _hoveredIndex = i);
                    } else if (_hoveredIndex == i) {
                      setState(() => _hoveredIndex = null);
                    }
                  },
                  onTap: () => widget.onTab(i),
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

/// One StreameX sidebar item (`h-11 rounded-xl`): subtle 3D perspective tilt,
/// cursor-tracking specular glare, hairline rim glow, tactile click press,
/// and icon `scale(1.10)` on hover.
class _NavItem extends StatefulWidget {
  const _NavItem({
    required this.icon,
    required this.selectedIcon,
    required this.label,
    required this.selected,
    required this.expanded,
    required this.scheme,
    required this.onTap,
    this.useExternalActivePill = false,
    this.onHoverChanged,
  });
  final IconData icon, selectedIcon;
  final String label;
  final bool selected, expanded, useExternalActivePill;
  final ColorScheme scheme;
  final VoidCallback onTap;
  final ValueChanged<bool>? onHoverChanged;

  @override
  State<_NavItem> createState() => _NavItemState();
}

class _NavItemState extends State<_NavItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final active = widget.selected;
    final scheme = widget.scheme;
    final fg = active
        ? scheme.onSecondaryContainer
        : (_hovered ? scheme.onSurface : scheme.onSurfaceVariant);

    final pill = StreamexSidebarTile(
      borderRadius: BorderRadius.circular(10),
      showHoverFill: !(active && widget.useExternalActivePill),
      onHoverChanged: (h) {
        if (_hovered != h) setState(() => _hovered = h);
        widget.onHoverChanged?.call(h);
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          HapticService.selection();
          widget.onTap();
        },
        child: Container(
          height: 42,
          padding: EdgeInsets.symmetric(horizontal: widget.expanded ? 12 : 0),
          decoration: (active && !widget.useExternalActivePill)
              ? BoxDecoration(
                  color: scheme.secondaryContainer.withValues(alpha: 0.78),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.white.withValues(alpha: 0.09)),
                )
              : null,
          child: Row(
            mainAxisAlignment: widget.expanded ? MainAxisAlignment.start : MainAxisAlignment.center,
            children: [
              AnimatedScale(
                scale: (!active && _hovered) ? 1.08 : 1.0,
                duration: StreamexMotion.navDuration,
                curve: StreamexMotion.standard,
                child: Icon(active ? widget.selectedIcon : widget.icon, color: fg, size: 20),
              ),
              if (widget.expanded) ...[
                const SizedBox(width: 12),
                Expanded(
                  child: AnimatedDefaultTextStyle(
                    duration: StreamexMotion.navDuration,
                    curve: StreamexMotion.standard,
                    style: TextStyle(
                      color: active ? scheme.onSecondaryContainer : (_hovered ? scheme.onSurface : scheme.onSurfaceVariant),
                      fontSize: 14,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                    ),
                    child: Text(
                      widget.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
    return widget.expanded ? pill : Tooltip(message: widget.label, child: pill);
  }
}

class _ShortcutBadge extends StatelessWidget {
  const _ShortcutBadge({
    required this.size,
    required this.radius,
    required this.icon,
    required this.iconSize,
    required this.iconColor,
    this.color,
    this.gradient,
    required this.borderColor,
  });

  final double size;
  final double radius;
  final IconData icon;
  final double iconSize;
  final Color iconColor;
  final Color? color;
  final Gradient? gradient;
  final Color borderColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: gradient == null ? color : null,
        gradient: gradient,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: borderColor, width: 0.9),
      ),
      child: Icon(icon, size: iconSize, color: iconColor),
    );
  }
}

class _SidebarShortcutItem extends StatefulWidget {
  const _SidebarShortcutItem({
    required this.label,
    required this.expanded,
    required this.scheme,
    required this.badge,
    required this.onTap,
    this.count,
  });

  final String label;
  final int? count;
  final bool expanded;
  final ColorScheme scheme;
  final Widget badge;
  final VoidCallback onTap;

  @override
  State<_SidebarShortcutItem> createState() => _SidebarShortcutItemState();
}

class _SidebarShortcutItemState extends State<_SidebarShortcutItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final scheme = widget.scheme;
    if (!widget.expanded) {
      return Tooltip(
        message: widget.count != null ? '${widget.label} (${widget.count})' : widget.label,
        child: Semantics(
          button: true,
          label: widget.label,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: StreamexSidebarTile(
              borderRadius: BorderRadius.circular(10),
              onHoverChanged: (h) {
                if (_hovered != h) setState(() => _hovered = h);
              },
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  HapticService.selection();
                  widget.onTap();
                },
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Center(
                    child: AnimatedScale(
                      scale: _hovered ? 1.05 : 1.0,
                      duration: StreamexMotion.navDuration,
                      curve: StreamexMotion.standard,
                      child: widget.badge,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1.5),
      child: StreamexSidebarTile(
        borderRadius: BorderRadius.circular(10),
        onHoverChanged: (h) {
          if (_hovered != h) setState(() => _hovered = h);
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            HapticService.selection();
            widget.onTap();
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Row(
              children: [
                AnimatedScale(
                  scale: _hovered ? 1.05 : 1.0,
                  duration: StreamexMotion.navDuration,
                  curve: StreamexMotion.standard,
                  child: widget.badge,
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: AnimatedDefaultTextStyle(
                    duration: StreamexMotion.navDuration,
                    curve: StreamexMotion.standard,
                    style: TextStyle(
                      color: _hovered ? scheme.onSurface : scheme.onSurfaceVariant,
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                    ),
                    child: Text(
                      widget.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                if (widget.count != null) ...[
                  const SizedBox(width: 6),
                  Text(
                    '${widget.count}',
                    style: TextStyle(
                      color: scheme.onSurfaceVariant.withValues(alpha: _hovered ? 0.82 : 0.52),
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PlaylistItem extends ConsumerStatefulWidget {
  const _PlaylistItem({required this.item});
  final LibraryItem item;

  @override
  ConsumerState<_PlaylistItem> createState() => _PlaylistItemState();
}

class _PlaylistItemState extends ConsumerState<_PlaylistItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final scheme = _scheme(ref);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1.5),
      child: StreamexSidebarTile(
        borderRadius: BorderRadius.circular(10),
        onHoverChanged: (h) {
          if (_hovered != h) setState(() => _hovered = h);
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => AppNavigation.pushOnActiveTab(
            PlaylistPage(libraryPlaylist: item),
            name: AppNavigation.playlistTag(item.title),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Row(
              children: [
                AnimatedScale(
                  scale: _hovered ? 1.04 : 1.0,
                  duration: StreamexMotion.navDuration,
                  curve: StreamexMotion.standard,
                  child: AuvyImage(path: item.image, width: 32, height: 32, borderRadius: 7, fit: BoxFit.cover),
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: AnimatedDefaultTextStyle(
                    duration: StreamexMotion.navDuration,
                    curve: StreamexMotion.standard,
                    style: TextStyle(
                      color: _hovered ? scheme.onSurface : scheme.onSurfaceVariant,
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                    ),
                    child: Text(
                      item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                if (item.isPinned) ...[
                  const SizedBox(width: 6),
                  Icon(Icons.push_pin_rounded, size: 13, color: scheme.primary),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A playlist in the collapsed sidebar: centered cover in a 3D-tilting StreameX
/// tile, named on hover, with ample breathing room so corners never clip.
class _PlaylistCover extends StatelessWidget {
  const _PlaylistCover({required this.item});
  final LibraryItem item;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: item.title,
      child: Semantics(
        button: true,
        label: item.title,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: StreamexSidebarTile(
            borderRadius: BorderRadius.circular(10),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => AppNavigation.pushOnActiveTab(
                PlaylistPage(libraryPlaylist: item),
                name: AppNavigation.playlistTag(item.title),
              ),
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: Center(
                  child: AuvyImage(path: item.image, width: 38, height: 38, borderRadius: 8, fit: BoxFit.cover),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Direct Sign out action at the sidebar's foot (below Settings).
class _AccountItem extends ConsumerStatefulWidget {
  const _AccountItem({required this.expanded});
  final bool expanded;

  @override
  ConsumerState<_AccountItem> createState() => _AccountItemState();
}

class _AccountItemState extends ConsumerState<_AccountItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final isLoggedIn = ref.watch(accountProvider.select((a) => a.isLoggedIn));
    if (!isLoggedIn) return const SizedBox.shrink();
    final expanded = widget.expanded;
    final fg = _hovered
        ? Colors.redAccent
        : Colors.redAccent.withValues(alpha: 0.85);

    final pill = StreamexSidebarTile(
      borderRadius: BorderRadius.circular(10),
      onHoverChanged: (h) {
        if (_hovered != h) setState(() => _hovered = h);
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          HapticService.selection();
          confirmAndSignOut(context, ref);
        },
        child: Container(
          height: 42,
          padding: EdgeInsets.symmetric(horizontal: expanded ? 12 : 0),
          child: Row(
            mainAxisAlignment:
                expanded ? MainAxisAlignment.start : MainAxisAlignment.center,
            children: [
              AnimatedScale(
                scale: _hovered ? 1.08 : 1.0,
                duration: StreamexMotion.navDuration,
                curve: StreamexMotion.standard,
                child: Icon(Icons.logout_rounded, color: fg, size: 20),
              ),
              if (expanded) ...[
                const SizedBox(width: 12),
                Expanded(
                  child: AnimatedDefaultTextStyle(
                    duration: StreamexMotion.navDuration,
                    curve: StreamexMotion.standard,
                    style: TextStyle(
                      color: fg,
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                    ),
                    child: const Text(
                      'Sign out',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
    return expanded ? pill : Tooltip(message: 'Sign out', child: pill);
  }
}

// ── Player bar ─────────────────────────────────────────────────────────────

/// The player docked edge-to-edge along the bottom, shaped like Spotify's
/// desktop bar: flat full-width bar with a subtle top hairline (no floating
/// curved pill), rounded-square album cover, title & artist with the Like
/// button tucked snugly beside them, centered circular transport + seek bar,
/// and volume/lyrics/queue/menu on the right.
class FlowDesktopPlayerBar extends ConsumerStatefulWidget {
  const FlowDesktopPlayerBar({super.key});

  static const double height = 92;

  @override
  ConsumerState<FlowDesktopPlayerBar> createState() => _FlowDesktopPlayerBarState();
}

class _FlowDesktopPlayerBarState extends ConsumerState<FlowDesktopPlayerBar> {
  bool _coverHovered = false;

  @override
  Widget build(BuildContext context) {
    final scheme = _scheme(ref);
    final song = ref.watch(playerProvider.select((p) => p.currentSong));
    if (song == null) return const SizedBox.shrink();
    final loading = ref.watch(playerProvider.select((p) => p.isLoading));
    final accent = ref.watch(themeProvider);
    void openPlayer() {
      if (DesktopShell.computer(context)) {
        if (desktopCenterOverlay.value != DesktopCenterOverlay.player) {
          openDesktopPlayer();
        }
        return;
      }
      if (AppNavigation.isPlayerOpen) return;
      Navigator.of(context).push(AppNavigation.playerRoute());
    }
    final barBg = Color.alphaBlend(
      Colors.black.withValues(alpha: 0.44),
      scheme.surfaceContainerLow,
    );
    final coverPath = overriddenArtwork(ref, song);
    return ValueListenableBuilder<DesktopCenterOverlay>(
      valueListenable: desktopCenterOverlay,
      builder: (context, centerOverlay, _) {
        final hideForOverlay = centerOverlay != DesktopCenterOverlay.none;
        return ClipRect(
          child: AnimatedSize(
            duration: const Duration(milliseconds: 280),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: hideForOverlay
                ? const SizedBox(width: double.infinity, height: 0)
                : DecoratedBox(
                    decoration: BoxDecoration(
                      color: barBg,
                      border: Border(
                        top: BorderSide(
                          color: Colors.white.withValues(alpha: 0.08),
                          width: 1,
                        ),
                      ),
                    ),
                    child: Material(
                      type: MaterialType.transparency,
                      child: SizedBox(
                        height: FlowDesktopPlayerBar.height,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: Row(
        children: [
          // Left: rounded artwork matching Appearance → Cover corners, title &
          // artist, and the Like button tucked immediately beside the text.
          Expanded(
            flex: 3,
            child: Row(
              children: [
                ValueListenableBuilder<double>(
                  valueListenable: ListeningPolicy.artworkRoundnessNotifier,
                  builder: (context, _, _) {
                    final artRadius = ListeningPolicy.roundArtwork(8);
                    return MouseRegion(
                      onEnter: (_) => setState(() => _coverHovered = true),
                      onExit: (_) => setState(() => _coverHovered = false),
                      child: Tooltip(
                        message: 'Open player',
                        child: StreamexTiltCard(
                          borderRadius: BorderRadius.circular(artRadius),
                          maxTiltDeg: 7,
                          hoverScale: 1.06,
                          restBorderAlpha: 0.08,
                          hoverBorderAlpha: 0.28,
                          showRestShadow: false,
                          child: InkWell(
                            borderRadius: BorderRadius.circular(artRadius),
                            hoverColor: Colors.transparent,
                            highlightColor: Colors.transparent,
                            onTap: openPlayer,
                            child: SizedBox(
                              width: 56,
                              height: 56,
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  AuvyImage(
                                    path: coverPath,
                                    width: 56,
                                    height: 56,
                                    borderRadius: artRadius,
                                    fit: BoxFit.cover,
                                  ),
                                  if (!loading)
                                    AnimatedOpacity(
                                      opacity: _coverHovered ? 1 : 0,
                                      duration: const Duration(milliseconds: 140),
                                      child: DecoratedBox(
                                        decoration: BoxDecoration(
                                          color: Colors.black.withValues(alpha: 0.40),
                                          borderRadius: BorderRadius.circular(artRadius),
                                        ),
                                        child: const Center(
                                          child: Icon(Icons.keyboard_arrow_up_rounded,
                                              semanticLabel: 'Open player',
                                              color: Colors.white, size: 28),
                                        ),
                                      ),
                                    ),
                                  if (loading)
                                    DecoratedBox(
                                      decoration: BoxDecoration(
                                        color: Colors.black.withValues(alpha: 0.45),
                                        borderRadius: BorderRadius.circular(artRadius),
                                      ),
                                      child: Center(
                                        child: SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: accent,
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
                  },
                ),
                const SizedBox(width: 14),
                Flexible(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _BarLink(
                        text: song.title,
                        style: TextStyle(color: scheme.onSurface, fontSize: 14, fontWeight: FontWeight.w600),
                        onTap: () => ContentMenus.openAlbum(context, ref, song),
                      ),
                      const SizedBox(height: 2),
                      _BarLink(
                        text: song.displayArtist,
                        style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12.5),
                        onTap: () => ContentMenus.openArtist(context, ref, song),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                // Like button placed snugly next to the title & artist, like Spotify.
                Padding(
                  padding: const EdgeInsets.all(5),
                  child: Consumer(builder: (context, ref, _) {
                    final liked = ref.watch(libraryProvider.select((s) => s.isSongLiked(song.id)));
                    return Tooltip(
                      message: liked
                          ? 'Remove from Liked Songs (${DesktopShell.cmdName}+L)'
                          : 'Like (${DesktopShell.cmdName}+L)',
                      child: StreamexTiltCard(
                        borderRadius: BorderRadius.circular(18),
                        maxTiltDeg: 5,
                        hoverScale: 1.12,
                        restBorderAlpha: 0.0,
                        hoverBorderAlpha: 0.0,
                        showRestShadow: false,
                        child: Semantics(
                          button: true,
                          toggled: liked,
                          label: liked
                              ? 'Remove from Liked Songs'
                              : 'Like',
                          child: Material(
                            type: MaterialType.transparency,
                            shape: const CircleBorder(),
                            child: InkWell(
                              customBorder: const CircleBorder(),
                              hoverColor: Colors.white.withValues(alpha: 0.08),
                              highlightColor: Colors.transparent,
                              onTap: () => ref.read(playerProvider.notifier).toggleLike(),
                              child: SizedBox(
                                width: 34,
                                height: 34,
                                child: Icon(
                                  liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                                  semanticLabel: liked ? 'Remove from Liked Songs' : 'Like',
                                  color: liked ? scheme.primary : scheme.onSurfaceVariant,
                                  size: 20,
                                ),
                              ),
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
          // The transport and the seek bar.
          Expanded(
            flex: 4,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 620),
                child: const _Transport(),
              ),
            ),
          ),
          // Volume, panes, expand, menu.
          Expanded(
            flex: 3,
            child: Align(
              alignment: Alignment.centerRight,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  // The one part that gives way in a narrow window (see _Volume).
                  const Flexible(child: _Volume()),
                  ValueListenableBuilder<DesktopPane?>(
                    valueListenable: desktopPane,
                    builder: (context, pane, _) => Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _PaneButton(
                          icon: Icons.lyrics_outlined,
                          tooltip: 'Lyrics',
                          on: centerOverlay == DesktopCenterOverlay.lyrics,
                          onTap: () => DesktopShell.computer(context)
                              ? toggleDesktopLyrics()
                              : openFlowLyrics(context),
                        ),
                        _QueueLandingPop(
                          key: desktopQueueButtonKey,
                          child: _PaneButton(
                          icon: Icons.queue_music_rounded,
                          tooltip: 'Queue',
                          on: pane != null &&
                              MediaQuery.sizeOf(context).width >= roomyWidth,
                          onTap: () {
                            if (MediaQuery.sizeOf(context).width < roomyWidth) {
                              showAdaptiveSheet(
                                context: context,
                                backgroundColor: Colors.transparent,
                                isScrollControlled: true,
                                builder: (_) => const QueueSheet(),
                              );
                              return;
                            }
                            _togglePane(DesktopPane.queue);
                          },
                        ),
                        ),
                        if (MediaQuery.sizeOf(context).width >= 900)
                          _PaneButton(
                            icon: Icons.open_in_full_rounded,
                            tooltip: 'Open player',
                            on: false,
                            onTap: openPlayer,
                          ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'More',
                    icon: Icon(Icons.more_vert_rounded, color: scheme.onSurfaceVariant),
                    onPressed: () => showAdaptiveSheet(
                      context: context,
                      backgroundColor: Colors.transparent,
                      isScrollControlled: true,
                      width: 324,
                      atPointer: true,
                      builder: (_) => PlayerMenuSheet(song: song),
                    ),
                  ),
                ],
              ),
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
      },
    );
  }
}

/// The Queue button's small pop when an added track's ghost lands on it
/// (the phone's mini-player artwork does the same).
class _QueueLandingPop extends ConsumerStatefulWidget {
  const _QueueLandingPop({super.key, required this.child});
  final Widget child;

  @override
  ConsumerState<_QueueLandingPop> createState() => _QueueLandingPopState();
}

class _QueueLandingPopState extends ConsumerState<_QueueLandingPop>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pop = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 320),
  );

  @override
  void dispose() {
    _pop.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<int>(miniPlayerBounceProvider, (_, _) {
      if (!MediaQuery.disableAnimationsOf(context)) _pop.forward(from: 0);
    });
    return AnimatedBuilder(
      animation: _pop,
      builder: (context, child) {
        // Up to 1.18x and back, eased both ways.
        final t = _pop.value;
        final scale = 1 + 0.18 * Curves.easeOut.transform(t < 0.5 ? t * 2 : (1 - t) * 2);
        return Transform.scale(scale: scale, child: child);
      },
      child: widget.child,
    );
  }
}

class _PaneButton extends ConsumerWidget {
  const _PaneButton({required this.icon, required this.tooltip, required this.on, required this.onTap});
  final IconData icon;
  final String tooltip;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = _scheme(ref);
    return IconButton(
      tooltip: tooltip,
      isSelected: on,
      style: IconButton.styleFrom(backgroundColor: on ? scheme.secondaryContainer : Colors.transparent),
      icon: Icon(icon, color: on ? scheme.onSecondaryContainer : scheme.onSurfaceVariant),
      onPressed: onTap,
    );
  }
}

/// Whether the bar shows the time left instead of the length.
final ValueNotifier<bool> _showRemaining = ValueNotifier(false);

class _Transport extends ConsumerStatefulWidget {
  const _Transport();

  @override
  ConsumerState<_Transport> createState() => _TransportState();
}

class _TransportState extends ConsumerState<_Transport> {
  double? _dragValue;
  Timer? _dragClearTimer;
  String? _dragSongId;

  @override
  void dispose() {
    _dragClearTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = _scheme(ref);
    final playing = ref.watch(playerProvider.select((p) => p.isPlaying));
    final shuffle = ref.watch(playerProvider.select((p) => p.isShuffle));
    final smartShuffle = ref.watch(smartShuffleModeProvider);
    final repeat = ref.watch(playerProvider.select((p) => p.repeatMode));
    final duration = ref.watch(playerProvider.select((p) => p.duration));
    final songId = ref.watch(playerProvider.select((p) => p.currentSong?.id));
    if (_dragSongId != songId) {
      _dragSongId = songId;
      if (_dragValue != null) {
        _dragClearTimer?.cancel();
        _dragValue = null;
      }
    }
    // A live station has no length to seek in (its "duration" is what is
    // buffered), so the bar says LIVE instead, as the phones' mini player
    // hides its progress.
    final live = ref.watch(
        playerProvider.select((p) => !(p.currentSong?.hasSeekablePosition ?? true)));
    final n = ref.read(playerProvider.notifier);
    Color tone(bool on) => on ? scheme.primary : scheme.onSurfaceVariant;
    const btnConstraints = BoxConstraints.tightFor(width: 34, height: 34);
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Column(
      mainAxisAlignment: MainAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(
              constraints: btnConstraints,
              padding: EdgeInsets.zero,
              tooltip: smartShuffle
                  ? 'Smart shuffle on'
                  : (shuffle ? 'Shuffle on' : 'Shuffle'),
              icon: Icon(
                  smartShuffle ? Icons.auto_awesome_rounded : Icons.shuffle_rounded,
                  color: tone(shuffle || smartShuffle),
                  size: 19),
              onPressed: n.cycleShuffleMode,
            ),
            const SizedBox(width: 8),
            IconButton(
              constraints: btnConstraints,
              padding: EdgeInsets.zero,
              tooltip: 'Previous (${DesktopShell.cmdName}+←)',
              icon: Icon(Icons.skip_previous_rounded, color: scheme.onSurface, size: 24),
              onPressed: () => DesktopControls.previous(ref),
            ),
            const SizedBox(width: 10),
            // Circular Spotify-style play/pause button with tactile StreameX hover + click press.
            Tooltip(
              message: playing ? 'Pause (Space)' : 'Play (Space)',
              child: StreamexTiltCard(
                borderRadius: BorderRadius.circular(18),
                maxTiltDeg: 5,
                hoverScale: 1.08,
                restBorderAlpha: 0.0,
                hoverBorderAlpha: 0.22,
                showRestShadow: false,
                child: Semantics(
                  button: true,
                  label: playing ? 'Pause' : 'Play',
                  child: Material(
                    color: scheme.primary,
                    shape: const CircleBorder(),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      hoverColor: Colors.transparent,
                      highlightColor: Colors.transparent,
                      onTap: () => DesktopControls.togglePlay(ref),
                      child: SizedBox(
                        width: 36,
                        height: 36,
                        child: Icon(
                          playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                          color: scheme.onPrimary,
                          size: 22,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            IconButton(
              constraints: btnConstraints,
              padding: EdgeInsets.zero,
              tooltip: 'Next (${DesktopShell.cmdName}+→)',
              icon: Icon(Icons.skip_next_rounded, color: scheme.onSurface, size: 24),
              onPressed: () => DesktopControls.next(ref),
            ),
            const SizedBox(width: 8),
            IconButton(
              constraints: btnConstraints,
              padding: EdgeInsets.zero,
              tooltip: switch (repeat) {
                RepeatMode.off => 'Repeat off',
                RepeatMode.all => 'Repeat all',
                RepeatMode.one => 'Repeat one',
              },
              icon: Icon(
                repeat == RepeatMode.one ? Icons.repeat_one_rounded : Icons.repeat_rounded,
                color: tone(repeat != RepeatMode.off),
                size: 19,
              ),
              onPressed: n.cycleRepeatMode,
            ),
          ],
        ),
        // Balanced gap between transport buttons and the seek bar.
        const SizedBox(height: 6),
        if (live)
          SizedBox(
            height: 20,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.sensors_rounded, size: 14, color: scheme.primary),
                const SizedBox(width: 6),
                Text('LIVE',
                    style: TextStyle(
                        color: scheme.primary, fontSize: 12, fontWeight: FontWeight.w700, letterSpacing: 1)),
              ],
            ),
          )
        else
        ValueListenableBuilder<Duration>(
          valueListenable: currentPositionProvider,
          builder: (context, livePos, _) {
            final total = duration.inMilliseconds;
            final at = _dragValue ??
                (total <= 0 ? 0.0 : (livePos.inMilliseconds / total).clamp(0.0, 1.0));
            final pos = _dragValue != null && total > 0
                ? Duration(milliseconds: (_dragValue! * total).round())
                : livePos;
            final hasHours = duration.inHours > 0;
            final style = TextStyle(color: scheme.onSurfaceVariant, fontSize: 12);
            return Row(
              children: [
                SizedBox(
                  width: hasHours ? 52 : 40,
                  child: Text(
                    SeekHover.label(pos),
                    textAlign: TextAlign.right,
                    maxLines: 1,
                    softWrap: false,
                    style: style,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  // Taller than the track so a click a little off it seeks
                  // cleanly; hovered, it shows the timestamp preview.
                  child: SeekHover(
                    total: duration,
                    color: scheme.primary,
                    inset: 9,
                    child: SizedBox(
                      height: 24,
                      child: DesktopGlassSlider(
                        activeTrackColor: scheme.primary,
                        inactiveTrackColor: scheme.surfaceContainerHighest,
                        accentColor: scheme.primary,
                        baseTrackHeight: 4.0,
                        enabled: total > 0,
                        child: Slider(
                          value: at.clamp(0.0, 1.0),
                          onChanged: total <= 0
                              ? null
                              : (v) {
                                  _dragClearTimer?.cancel();
                                  setState(() => _dragValue = v);
                                },
                          onChangeEnd: total <= 0
                              ? null
                              : (v) {
                                  _dragClearTimer?.cancel();
                                  setState(() => _dragValue = v);
                                  n.seek(Duration(
                                      milliseconds: (v * total).round()));
                                  _dragClearTimer = Timer(
                                      const Duration(milliseconds: 350), () {
                                    if (mounted) {
                                      setState(() => _dragValue = null);
                                    }
                                  });
                                },
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                // The length, or a click away the time left (kept for the
                // session).
                SizedBox(
                  width: hasHours ? 58 : 46,
                  child: ValueListenableBuilder<bool>(
                    valueListenable: _showRemaining,
                    builder: (context, remaining, _) => Tooltip(
                      message: remaining ? 'Show the length' : 'Show the time left',
                      child: InkWell(
                        onTap: () => _showRemaining.value = !remaining,
                        child: Text(
                          remaining
                              ? '-${SeekHover.label(duration - pos < Duration.zero ? Duration.zero : duration - pos)}'
                              : SeekHover.label(duration),
                          maxLines: 1,
                          softWrap: false,
                          style: style,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ],
    ),
    );
  }
}

/// The volume: the speaker mutes and unmutes, the slider shows the level in
/// per cent while it is dragged or clicked, and the mouse wheel over either
/// moves it by 5%. In a narrow window the slider shortens, then leaves the
/// speaker alone, so the buttons beside it stay on the bar.
class _Volume extends ConsumerWidget {
  const _Volume();

  /// The level a mute returns to.
  static double _beforeMute = 0.6;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = _scheme(ref);
    final volume = ref.watch(playerProvider.select((p) => p.volume)).clamp(0.0, 1.0);
    final n = ref.read(playerProvider.notifier);
    final percent = '${(volume * 100).round()}%';
    void set(double v) => n.setVolume(v.clamp(0.0, 1.0));
    return LayoutBuilder(builder: (context, constraints) {
    // The speaker button and the gap after the slider take 56.
    final sliderWidth = (constraints.maxWidth - 56).clamp(0.0, 110.0);
    return Listener(
      onPointerSignal: (event) {
        if (event is PointerScrollEvent && event.scrollDelta.dy != 0) {
          set(volume + (event.scrollDelta.dy < 0 ? 0.05 : -0.05));
        }
      },
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: volume <= 0 ? 'Unmute' : 'Mute ($percent)',
            icon: Icon(
              volume <= 0
                  ? Icons.volume_off_rounded
                  : volume < 0.5
                      ? Icons.volume_down_rounded
                      : Icons.volume_up_rounded,
              color: scheme.onSurfaceVariant,
              size: 20,
            ),
            onPressed: () {
              if (volume > 0) {
                _beforeMute = volume;
                set(0);
              } else {
                set(_beforeMute > 0 ? _beforeMute : 0.6);
              }
            },
          ),
          if (sliderWidth >= 48) ...[
          SizedBox(
            width: sliderWidth,
            height: 24,
            // Hovered: the level a click sets, as on the seek bar. It also
            // follows a drag, so the slider's own drag bubble is off.
            child: SeekHover.level(
              color: scheme.onSurfaceVariant,
              inset: 8,
              level: (f) => '${(f * 100).round()}%',
              child: DesktopGlassSlider(
                activeTrackColor: scheme.onSurfaceVariant,
                inactiveTrackColor: scheme.surfaceContainerHighest,
                accentColor: scheme.primary,
                baseTrackHeight: 4.0,
                thumbScale: 0.90,
                showValueIndicator: ShowValueIndicator.never,
                child: Slider(
                  value: volume,
                  label: percent,
                  semanticFormatterCallback: (v) => 'Volume ${(v * 100).round()}%',
                  onChanged: set,
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          ],
        ],
      ),
    );
    });
  }
}

// ── Side pane ──────────────────────────────────────────────────────────────

/// The desktop Queue side pane, sitting cleanly alongside the active tab page,
/// center-pane PlayerPage, or center-pane FlowLyricsPage. Lyrics have their
/// own dedicated center-pane view from both the player and the bottom bar, so
/// the side pane stays focused exclusively on the Up next queue.
class FlowDesktopSidePane extends ConsumerWidget {
  const FlowDesktopSidePane(
      {super.key, required this.pane, this.inPlayer = false, this.width = defaultWidth});
  final DesktopPane pane;

  /// True only when mounted inside a standalone (non-embedded) PlayerPage.
  final bool inPlayer;

  /// Slim beside the desktop shell so the center page / player keeps generous
  /// horizontal room.
  final double width;
  static const double defaultWidth = 340;

  static double responsivePlayerWidth(double windowWidth) =>
      (windowWidth * 0.30).clamp(340.0, 420.0);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tones = AccentTones.of(ref.watch(themeProvider));
    final scheme = tones.scheme;
    final bgColor = inPlayer
        ? scheme.surfaceContainer.withValues(alpha: 0.72)
        : scheme.surfaceContainer;
    return Container(
      width: width,
      margin: inPlayer
          ? const EdgeInsets.fromLTRB(0, 6, 16, 16)
          : const EdgeInsets.fromLTRB(4, 8, 8, 8),
      // Matches FlowDesktopSidebar and _DesktopCenterStage's 14 px floating card.
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: Colors.white.withValues(alpha: inPlayer ? 0.09 : 0.065),
          width: 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 8, 2),
            child: Row(
              children: [
                Icon(
                  Icons.queue_music_rounded,
                  size: 18,
                  color: scheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Queue',
                    style: TextStyle(
                      color: scheme.onSurface,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.2,
                    ),
                  ),
                ),
                if (!inPlayer)
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints.tightFor(width: 34, height: 34),
                    padding: EdgeInsets.zero,
                    tooltip: 'Close queue',
                    icon: Icon(Icons.close_rounded, color: scheme.onSurfaceVariant, size: 19),
                    onPressed: () => desktopPane.value = null,
                  ),
              ],
            ),
          ),
          const Expanded(
            child: QueueSheet(embedded: true, transparentBackground: true),
          ),
        ],
      ),
    );
  }
}


/// The computer's keys inside the player, which opens above the layout that
/// answers them elsewhere: Esc closes it, Space and the media keys play.
class DesktopPlayerKeys extends ConsumerWidget {
  const DesktopPlayerKeys({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!DesktopShell.computer(context)) return child;
    return DesktopShell.shortcuts(
      ref,
      extra: {const SingleActivator(LogicalKeyboardKey.escape): () => Navigator.of(context).maybePop()},
      child: Focus(autofocus: true, child: child),
    );
  }
}

/// A line of the player bar that leads somewhere: a pointer, underlined on
/// hover, as a link on a computer is.
class _BarLink extends StatefulWidget {
  const _BarLink({required this.text, required this.style, required this.onTap});
  final String text;
  final TextStyle style;
  final VoidCallback onTap;

  @override
  State<_BarLink> createState() => _BarLinkState();
}

class _BarLinkState extends State<_BarLink> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Text(
          widget.text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: widget.style.copyWith(decoration: _hover ? TextDecoration.underline : null),
        ),
      ),
    );
  }
}

bool _shortcutsPopupOpen = false;

/// The computer's keyboard shortcuts, listed (Settings → Keyboard shortcuts,
/// or Ctrl+/ (⌘/ on the Mac) anywhere).
void showKeyboardShortcuts(BuildContext context) {
  if (_shortcutsPopupOpen) return;
  _shortcutsPopupOpen = true;
  final cmd = DesktopShell.cmdName;
  final keys = <(String, String)>[
    ('Space', 'Play or pause'),
    ('$cmd + →', 'Next song'),
    ('$cmd + ←', 'Previous song'),
    ('Shift + →', 'Skip forward'),
    ('Shift + ←', 'Skip back'),
    ('$cmd + ↑ / ↓', 'Volume up or down'),
    ('$cmd + L', 'Like the song playing'),
    ('$cmd + F', 'Search'),
    ('Esc', 'Back: closes a menu, a sheet, the queue or the player'),
    ('Mouse back button', 'Back'),
    ('Right-click', 'A song\'s or a list\'s menu'),
    ('$cmd + /', 'This list'),
  ];
  showDesktopPopup<void>(
    context,
    width: 440,
    builder: (ctx) => Consumer(builder: (ctx, ref, _) {
      final scheme = _scheme(ref);
      return ColoredBox(
        color: scheme.surfaceContainerLow,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text('Keyboard shortcuts',
                        style: TextStyle(color: scheme.onSurface, fontSize: 22, fontWeight: FontWeight.w400)),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.close_rounded, color: scheme.onSurfaceVariant, size: 20),
                    onPressed: () => Navigator.of(ctx).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              for (final (key, what) in keys)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(key,
                          style: TextStyle(color: scheme.onSurface, fontSize: 13, fontWeight: FontWeight.w600)),
                    ),
                    const SizedBox(width: 16),
                    Expanded(child: Text(what, style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 14))),
                  ]),
                ),
            ],
          ),
        ),
      );
    }),
  ).whenComplete(() => _shortcutsPopupOpen = false);
}
