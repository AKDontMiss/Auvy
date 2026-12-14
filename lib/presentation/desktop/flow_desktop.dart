import 'package:flutter/material.dart' hide RepeatMode;
import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/physics.dart' show SpringDescription, SpringSimulation;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/presentation/desktop/desktop_hover.dart';
import 'package:auvy/presentation/desktop/desktop_popup.dart';
import 'package:auvy/presentation/widgets/content_menus.dart';
import 'package:auvy/providers/intelligence_provider.dart';
import 'package:auvy/presentation/widgets/flow_menu.dart';
import 'package:auvy/presentation/pages/library_page.dart';

import 'package:auvy/core/app_navigation.dart';
import 'package:auvy/logic/media_kind.dart';
import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/presentation/desktop/desktop_shell.dart';
import 'package:auvy/presentation/pages/player_page.dart';
import 'package:auvy/presentation/pages/playlist_page.dart';
import 'package:auvy/presentation/pages/settings_page.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:auvy/presentation/widgets/auvy_image.dart';
import 'package:auvy/presentation/widgets/coach_marks.dart';
import 'package:auvy/presentation/widgets/player_menu_sheet.dart';
import 'package:auvy/presentation/widgets/queue_sheet.dart';
import 'package:auvy/providers/account_provider.dart';
import 'package:auvy/providers/library_provider.dart';
import 'package:auvy/providers/player_provider.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/services/haptic_service.dart';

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

/// The pane beside the pages, for the session: the queue, or null when it
/// is closed (lyrics are shown only in the player).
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

void _togglePane(DesktopPane p) => desktopPane.value = desktopPane.value == p ? null : p;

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
                      // Pinned & most-played playlists.
                      if (playlists.isNotEmpty) ...[
                        if (showLabels)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(20, 20, 14, 6),
                            child: Text(
                              'PLAYLISTS',
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.60),
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                letterSpacing: 1.1,
                              ),
                            ),
                          )
                        else
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                            child: Divider(height: 1, color: Colors.white.withValues(alpha: 0.08)),
                          ),
                        Expanded(
                          child: ListView(
                            padding: EdgeInsets.fromLTRB(
                                showLabels ? 10 : 8, 4, showLabels ? 10 : 8, 8),
                            children: [
                              for (final p in playlists)
                                showLabels ? _PlaylistItem(item: p) : _PlaylistCover(item: p),
                            ],
                          ),
                        ),
                      ] else
                        const Spacer(),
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

  /// How many most-played playlists join the pinned ones.
  static const int _mostPlayed = 5;

  /// The pinned playlists, then the most played of the rest (by the plays of
  /// the songs in them).
  static List<LibraryItem> _playlists(WidgetRef ref) {
    final library = ref.watch(libraryProvider);
    final counts = ref.watch(intelligenceProvider.select((s) => s.playCounts));
    final lists = [
      for (final i in library.allItems)
        if (i.category == LibraryCategory.playlist && !i.isSystemFolder) i,
    ];
    final pinned = [for (final i in lists) if (i.isPinned) i];
    final scored = <(LibraryItem, int)>[];
    for (final i in lists) {
      if (i.isPinned) continue;
      var plays = 0;
      for (final song in library.playlistSongs[i.title] ?? const <Song>[]) {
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

/// Who is signed in, at the sidebar's foot; it signs out. (Settings, just
/// above it, holds the account's page.)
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
    final scheme = _scheme(ref);
    final account = ref.watch(accountProvider);
    if (!account.isLoggedIn) return const SizedBox.shrink();
    final expanded = widget.expanded;

    // Sized at 28×28 with a subtle rim ring and BoxFit.cover so the circular
    // avatar aligns cleanly with the 22 px icons above and never feels cramped
    // against the sidebar's rounded corner.
    final avatar = Container(
      width: 28,
      height: 28,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: scheme.secondaryContainer,
        border: Border.all(
          color: Colors.white.withValues(alpha: _hovered ? 0.30 : 0.14),
          width: 1.2,
        ),
      ),
      child: ClipOval(
        child: account.avatarUrl != null
            ? Image.network(
                account.avatarUrl!,
                width: 28,
                height: 28,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => Icon(
                  Icons.person_rounded,
                  size: 16,
                  color: scheme.onSecondaryContainer,
                ),
              )
            : Icon(Icons.person_rounded, size: 16, color: scheme.onSecondaryContainer),
      ),
    );

    void open() {
      HapticService.selection();
      showFlowMenu<void>(context, builder: (sheet) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FlowMenuHeader(
                title: account.displayName ?? 'Signed in',
                subtitle: account.email,
                artwork: account.avatarUrl != null
                    ? Image.network(account.avatarUrl!, fit: BoxFit.cover)
                    : ColoredBox(
                        color: scheme.secondaryContainer,
                        child: Icon(Icons.person_rounded, color: scheme.onSecondaryContainer)),
              ),
              FlowMenuGroup(rows: [
                FlowMenuRow(
                  icon: Icons.logout_rounded,
                  title: 'Sign out',
                  destructive: true,
                  onTap: () {
                    Navigator.pop(sheet);
                    confirmAndSignOut(context, ref);
                  },
                ),
              ]),
            ],
          ));
    }

    final pill = StreamexSidebarTile(
      borderRadius: BorderRadius.circular(10),
      onHoverChanged: (h) {
        if (_hovered != h) setState(() => _hovered = h);
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: open,
        child: Container(
          height: 42,
          padding: EdgeInsets.symmetric(horizontal: expanded ? 10 : 0),
          child: Row(
            mainAxisAlignment: expanded ? MainAxisAlignment.start : MainAxisAlignment.center,
            children: [
              AnimatedScale(
                scale: _hovered ? 1.07 : 1.0,
                duration: StreamexMotion.navDuration,
                curve: StreamexMotion.standard,
                child: avatar,
              ),
              if (expanded) ...[
                const SizedBox(width: 10),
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
                      account.displayName ?? 'Signed in',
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
    return expanded ? pill : Tooltip(message: account.displayName ?? 'Account', child: pill);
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

  static const double height = 84;

  @override
  ConsumerState<FlowDesktopPlayerBar> createState() => _FlowDesktopPlayerBarState();
}

class _FlowDesktopPlayerBarState extends ConsumerState<FlowDesktopPlayerBar> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final scheme = _scheme(ref);
    final song = ref.watch(playerProvider.select((p) => p.currentSong));
    if (song == null) return const SizedBox.shrink();
    final loading = ref.watch(playerProvider.select((p) => p.isLoading));
    final accent = ref.watch(themeProvider);
    void openPlayer() {
      if (AppNavigation.isPlayerOpen) return;
      Navigator.of(context).push(AppNavigation.playerRoute());
    }
    final barBg = Color.alphaBlend(
      Colors.black.withValues(alpha: 0.44),
      scheme.surfaceContainerLow,
    );
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedContainer(
        duration: StreamexMotion.navDuration,
        curve: StreamexMotion.standard,
        decoration: BoxDecoration(
          color: barBg,
          border: Border(
            top: BorderSide(
              color: Colors.white.withValues(alpha: _hovered ? 0.16 : 0.08),
              width: 1,
            ),
          ),
        ),
        child: Material(
          type: MaterialType.transparency,
          // A click on open space in the bar opens the full player; its
          // buttons, seek bar and links keep their own clicks. Hover/splash
          // stay transparent so the bar never washes out its contents.
          child: InkWell(
            onTap: openPlayer,
            mouseCursor: SystemMouseCursors.click,
            hoverColor: Colors.transparent,
            highlightColor: Colors.transparent,
            splashColor: Colors.white.withValues(alpha: 0.03),
            child: SizedBox(
              height: FlowDesktopPlayerBar.height,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
        children: [
          // Left: Spotify-style rounded-square artwork, shrink-wrapped title &
          // artist, and the Like button tucked immediately beside the text.
          Expanded(
            flex: 3,
            child: Row(
              children: [
                Tooltip(
                  message: 'Open player',
                  child: StreamexTiltCard(
                    borderRadius: BorderRadius.circular(6),
                    maxTiltDeg: 7,
                    hoverScale: 1.06,
                    restBorderAlpha: 0.08,
                    hoverBorderAlpha: 0.28,
                    showRestShadow: false,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(6),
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
                              path: song.image,
                              width: 56,
                              height: 56,
                              borderRadius: 6,
                              fit: BoxFit.cover,
                            ),
                            if (loading)
                              DecoratedBox(
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.45),
                                  borderRadius: BorderRadius.circular(6),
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
                const SizedBox(width: 14),
                Flexible(
                  child: Column(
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
                Consumer(builder: (context, ref, _) {
                  final liked = ref.watch(libraryProvider.select((s) => s.likedSongIds.contains(song.id)));
                  return StreamexTiltCard(
                    borderRadius: BorderRadius.circular(18),
                    maxTiltDeg: 5,
                    hoverScale: 1.12,
                    restBorderAlpha: 0.0,
                    hoverBorderAlpha: 0.0,
                    showRestShadow: false,
                    child: IconButton(
                      tooltip: liked
                          ? 'Remove from Liked Songs (${DesktopShell.cmdName}+L)'
                          : 'Like (${DesktopShell.cmdName}+L)',
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints.tightFor(width: 34, height: 34),
                      icon: Icon(
                        liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                        color: liked ? scheme.primary : scheme.onSurfaceVariant,
                        size: 20,
                      ),
                      onPressed: () => ref.read(playerProvider.notifier).toggleLike(),
                    ),
                  );
                }),
              ],
            ),
          ),
          // The transport and the seek bar.
          const Expanded(flex: 4, child: _Transport()),
          // Volume, panes, menu.
          Expanded(
            flex: 3,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                // The one part that gives way in a narrow window (see _Volume).
                const Flexible(child: _Volume()),
                ValueListenableBuilder<DesktopPane?>(
                  valueListenable: desktopPane,
                  builder: (context, pane, _) => Row(
                    children: [
                      _PaneButton(
                        icon: Icons.lyrics_outlined,
                        tooltip: 'Lyrics',
                        on: false,
                        onTap: () => openFlowLyrics(context),
                      ),
                      _PaneButton(
                        icon: Icons.queue_music_rounded,
                        tooltip: 'Queue',
                        on: pane == DesktopPane.queue &&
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

  @override
  Widget build(BuildContext context) {
    final scheme = _scheme(ref);
    final playing = ref.watch(playerProvider.select((p) => p.isPlaying));
    final shuffle = ref.watch(playerProvider.select((p) => p.isShuffle));
    final smartShuffle = ref.watch(smartShuffleModeProvider);
    final repeat = ref.watch(playerProvider.select((p) => p.repeatMode));
    final duration = ref.watch(playerProvider.select((p) => p.duration));
    // A live station has no length to seek in (its "duration" is what is
    // buffered), so the bar says LIVE instead, as the phones' mini player
    // hides its progress.
    final live = ref.watch(
        playerProvider.select((p) => !(p.currentSong?.hasSeekablePosition ?? true)));
    final n = ref.read(playerProvider.notifier);
    Color tone(bool on) => on ? scheme.primary : scheme.onSurfaceVariant;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(
              tooltip: smartShuffle
                  ? 'Smart shuffle on'
                  : (shuffle ? 'Shuffle on' : 'Shuffle'),
              icon: Icon(
                  smartShuffle ? Icons.auto_awesome_rounded : Icons.shuffle_rounded,
                  color: tone(shuffle || smartShuffle),
                  size: 20),
              onPressed: n.cycleShuffleMode,
            ),
            IconButton(
              tooltip: 'Previous (${DesktopShell.cmdName}+←)',
              icon: Icon(Icons.skip_previous_rounded, color: scheme.onSurface),
              onPressed: () => DesktopControls.previous(ref),
            ),
            const SizedBox(width: 4),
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
            const SizedBox(width: 4),
            IconButton(
              tooltip: 'Next (${DesktopShell.cmdName}+→)',
              icon: Icon(Icons.skip_next_rounded, color: scheme.onSurface),
              onPressed: () => DesktopControls.next(ref),
            ),
            IconButton(
              tooltip: 'Repeat',
              icon: Icon(
                repeat == RepeatMode.one ? Icons.repeat_one_rounded : Icons.repeat_rounded,
                color: tone(repeat != RepeatMode.off),
                size: 20,
              ),
              onPressed: n.cycleRepeatMode,
            ),
          ],
        ),
        const SizedBox(height: 4),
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
            String t(Duration d) => '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';
            final style = TextStyle(color: scheme.onSurfaceVariant, fontSize: 12);
            return Row(
              children: [
                SizedBox(
                  width: 40,
                  child: Text(t(pos), textAlign: TextAlign.right, style: style),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: SliderTheme(
                    data: SliderThemeData(
                      trackHeight: 4,
                      activeTrackColor: scheme.primary,
                      inactiveTrackColor: scheme.surfaceContainerHighest,
                      thumbColor: scheme.primary,
                      overlayShape: SliderComponentShape.noOverlay,
                      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                    ),
                    child: Slider(
                      value: at.clamp(0.0, 1.0),
                      onChanged: total <= 0
                          ? null
                          : (v) => setState(() => _dragValue = v),
                      onChangeEnd: total <= 0
                          ? null
                          : (v) {
                              setState(() => _dragValue = null);
                              n.seek(Duration(milliseconds: (v * total).round()));
                            },
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                // The length, or a click away the time left (kept for the
                // session).
                SizedBox(
                  width: 46,
                  child: ValueListenableBuilder<bool>(
                    valueListenable: _showRemaining,
                    builder: (context, remaining, _) => Tooltip(
                      message: remaining ? 'Show the length' : 'Show the time left',
                      child: InkWell(
                        onTap: () => _showRemaining.value = !remaining,
                        child: Text(
                          remaining
                              ? '-${t(duration - pos < Duration.zero ? Duration.zero : duration - pos)}'
                              : t(duration),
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
        if (event is PointerScrollEvent) set(volume + (event.scrollDelta.dy < 0 ? 0.05 : -0.05));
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
            child: SliderTheme(
              data: SliderThemeData(
                trackHeight: 4,
                activeTrackColor: scheme.onSurfaceVariant,
                inactiveTrackColor: scheme.surfaceContainerHighest,
                thumbColor: scheme.onSurface,
                overlayShape: SliderComponentShape.noOverlay,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                // The level in a bubble above the thumb while it is held.
                showValueIndicator: ShowValueIndicator.onDrag,
                valueIndicatorColor: scheme.inverseSurface,
                valueIndicatorTextStyle: TextStyle(color: scheme.onInverseSurface, fontSize: 12),
              ),
              child: Slider(
                value: volume,
                label: percent,
                semanticFormatterCallback: (v) => 'Volume ${(v * 100).round()}%',
                onChanged: set,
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

/// The side pane. Beside the player (Flow's PlayerSidePane): Up next or the
/// lyrics following the song, switched by the connected toggle at its top,
/// with the full lyrics view a button away. Beside the pages, opened from the
/// player bar: the queue only, as lyrics belong to the player.
class FlowDesktopSidePane extends ConsumerWidget {
  const FlowDesktopSidePane(
      {super.key, required this.pane, this.inPlayer = false, this.width = defaultWidth});
  final DesktopPane pane;

  /// Beside the player: the lyrics are offered and the pane stays open.
  /// Beside a page: the queue alone, with a close button.
  final bool inPlayer;

  /// Beside a page the queue is kept slim, so the page keeps room for more
  /// of its own items; beside the player it scales with the window so the
  /// cover and controls keep generous horizontal room.
  final double width;
  static const double defaultWidth = 340;

  static double responsivePlayerWidth(double windowWidth) =>
      (windowWidth * 0.30).clamp(360.0, 440.0);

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
          ? const EdgeInsets.fromLTRB(0, 6, 20, 20)
          : const EdgeInsets.fromLTRB(0, 12, 16, 16),
      // Flow's surfaceContainer, rounded corners + subtle desktop rim.
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(inPlayer ? 24 : 28),
        border: Border.all(
          color: Colors.white.withValues(alpha: inPlayer ? 0.09 : 0.06),
          width: 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 8, 8),
            child: Row(
              children: inPlayer
                  ? [
                      Expanded(child: _PaneToggle(pane: pane, scheme: scheme)),
                      const SizedBox(width: 4),
                      IconButton(
                        tooltip: 'Full-screen lyrics',
                        icon: Icon(Icons.open_in_full_rounded, color: scheme.onSurfaceVariant, size: 19),
                        onPressed: () => openFlowLyrics(context),
                      ),
                    ]
                  : [
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.only(left: 12),
                          child: Text('Up next',
                              style: TextStyle(color: scheme.onSurface, fontSize: 22, fontWeight: FontWeight.w400)),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Close',
                        icon: Icon(Icons.close_rounded, color: scheme.onSurfaceVariant),
                        onPressed: () => desktopPane.value = null,
                      ),
                    ],
            ),
          ),
          Expanded(
            child: inPlayer && pane == DesktopPane.lyrics
                ? const PaneLyrics()
                : const QueueSheet(embedded: true),
          ),
        ],
      ),
    );
  }
}

/// StreameX-upgraded connected toggle group for the desktop side pane:
/// a single frosted glass pill glides horizontally with spring physics between
/// `Up next` and `Lyrics`, paired with subtle 3D tilt & cursor glare on hover.
class _PaneToggle extends StatefulWidget {
  const _PaneToggle({required this.pane, required this.scheme});
  final DesktopPane pane;
  final ColorScheme scheme;

  @override
  State<_PaneToggle> createState() => _PaneToggleState();
}

class _PaneToggleState extends State<_PaneToggle>
    with SingleTickerProviderStateMixin {
  static const _spring = SpringDescription(mass: 1.0, stiffness: 360.0, damping: 28.0);
  late final AnimationController _pillCtrl;
  DesktopPane? _hovered;

  double _targetFor(DesktopPane p) => p == DesktopPane.lyrics ? 1.0 : 0.0;

  @override
  void initState() {
    super.initState();
    _pillCtrl = AnimationController.unbounded(
      vsync: this,
      value: _targetFor(widget.pane),
    );
  }

  @override
  void didUpdateWidget(covariant _PaneToggle oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pane != widget.pane) {
      final target = _targetFor(widget.pane);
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
    final activeHovered = _hovered == widget.pane;

    Widget option(DesktopPane value, String label, IconData icon) {
      final on = widget.pane == value;
      final hovered = _hovered == value;
      final fg = on
          ? scheme.onSecondaryContainer
          : (hovered ? scheme.onSurface : scheme.onSurfaceVariant);
      return Expanded(
        child: StreamexSidebarTile(
          borderRadius: BorderRadius.circular(18),
          showHoverFill: !on,
          onHoverChanged: (h) {
            if (h) {
              setState(() => _hovered = value);
            } else if (_hovered == value) {
              setState(() => _hovered = null);
            }
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              HapticService.selection();
              playerPaneTab.value = value;
            },
            child: SizedBox(
              height: 34,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  AnimatedScale(
                    scale: (!on && hovered) ? 1.08 : 1.0,
                    duration: StreamexMotion.navDuration,
                    curve: StreamexMotion.standard,
                    child: Icon(icon, size: 17, color: fg),
                  ),
                  const SizedBox(width: 7),
                  AnimatedDefaultTextStyle(
                    duration: StreamexMotion.navDuration,
                    curve: StreamexMotion.standard,
                    style: TextStyle(
                      color: fg,
                      fontSize: 13.5,
                      fontWeight: on ? FontWeight.w600 : FontWeight.w500,
                    ),
                    child: Text(label),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      height: 38,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.045),
        borderRadius: BorderRadius.circular(19),
        border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
      ),
      child: LayoutBuilder(
        builder: (context, box) {
          final slotW = box.maxWidth / 2;
          return Stack(
            clipBehavior: Clip.none,
            children: [
              AnimatedBuilder(
                animation: _pillCtrl,
                builder: (context, child) {
                  final left = (_pillCtrl.value * slotW).clamp(0.0, slotW);
                  return Positioned(
                    left: left,
                    top: 0,
                    bottom: 0,
                    width: slotW,
                    child: IgnorePointer(child: child),
                  );
                },
                child: AnimatedContainer(
                  duration: StreamexMotion.navDuration,
                  curve: StreamexMotion.standard,
                  decoration: BoxDecoration(
                    color: scheme.secondaryContainer
                        .withValues(alpha: activeHovered ? 0.88 : 0.78),
                    borderRadius: BorderRadius.circular(17),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: activeHovered ? 0.14 : 0.09),
                    ),
                  ),
                ),
              ),
              Row(
                children: [
                  option(DesktopPane.queue, 'Up next', Icons.queue_music_rounded),
                  option(DesktopPane.lyrics, 'Lyrics', Icons.lyrics_outlined),
                ],
              ),
            ],
          );
        },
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
              Text('Keyboard shortcuts',
                  style: TextStyle(color: scheme.onSurface, fontSize: 22, fontWeight: FontWeight.w400)),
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
