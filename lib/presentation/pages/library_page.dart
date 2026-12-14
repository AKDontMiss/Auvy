import 'package:auvy/core/desktop/desktop_platform.dart';
import 'package:auvy/presentation/widgets/search_back_scope.dart';
import 'package:auvy/providers/artist_image_provider.dart';
import 'package:auvy/presentation/desktop/desktop_wide.dart';
import 'package:auvy/presentation/widgets/item_transfer_overlay.dart';
import 'package:flutter/material.dart';
import 'package:auvy/presentation/desktop/desktop_hover.dart';
import 'package:auvy/presentation/desktop/desktop_popup.dart';
import 'package:auvy/presentation/desktop/desktop_shell.dart';
import 'package:auvy/presentation/widgets/flow_menu.dart';
import 'package:auvy/presentation/widgets/flow_row_surface.dart';
import 'package:auvy/presentation/widgets/auvy_pill.dart';
import 'package:auvy/logic/library_integrity.dart';
import 'package:auvy/presentation/widgets/auvy_search_field.dart';
import 'package:auvy/presentation/widgets/dynamic_background.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/presentation/widgets/swipe_action_tile.dart';
import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/core/app_navigation.dart';
import 'package:auvy/providers/library_provider.dart';
import 'package:auvy/core/app_colors.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:auvy/providers/theme_provider.dart'; 
import 'package:auvy/presentation/pages/artist_page.dart'; 
import 'package:auvy/services/haptic_service.dart';
import 'package:auvy/services/listening_policy.dart';
import 'package:auvy/presentation/widgets/content_menus.dart';
import 'package:auvy/presentation/pages/album_page.dart'; 
import 'package:auvy/presentation/pages/playlist_page.dart'; 
import 'package:auvy/data/artist_model.dart'; 
import 'package:auvy/presentation/widgets/auvy_image.dart';
import 'package:auvy/presentation/widgets/animated_toast.dart';
import 'package:auvy/providers/account_provider.dart';
import 'package:auvy/providers/player_provider.dart';
import 'package:auvy/presentation/pages/settings_page.dart';
import 'package:auvy/presentation/main_layout.dart';
import 'package:auvy/presentation/pages/stats_page.dart';
import 'package:auvy/presentation/widgets/expressive_shapes.dart';
import 'package:auvy/presentation/pages/history_page.dart';
import 'package:auvy/presentation/pages/recognition_history_page.dart';
import 'package:auvy/presentation/pages/hidden_content_page.dart';
import 'package:auvy/presentation/widgets/sleep_timer_sheet.dart';
import 'package:auvy/presentation/pages/alarm_settings_page.dart';
import 'package:auvy/services/alarm_service.dart';
import 'package:auvy/presentation/widgets/splash_screen.dart';
import 'package:auvy/logic/audio_cache_manager.dart';
import 'package:auvy/services/search_service.dart';
import 'package:auvy/presentation/widgets/undo_toast.dart';
import 'package:auvy/data/podcast_model.dart';
import 'package:auvy/presentation/pages/podcast_page.dart';
import 'package:auvy/providers/podcast_provider.dart';
import 'package:auvy/providers/connectivity_provider.dart';
import 'package:auvy/presentation/widgets/hold_to_open.dart';
import 'package:auvy/providers/density_provider.dart';
import 'package:auvy/presentation/desktop/desktop_tokens.dart';
import 'package:auvy/presentation/theme/auvy_tokens.dart';


String _getThemedIcon(String originalPath, String title, String suffix) {
  if (!originalPath.startsWith('assets/')) return originalPath;

  if (title == "Liked Songs") return "assets/images/liked_songs_$suffix.webp";
  if (title == "My Top 50") return "assets/images/top_50_$suffix.webp";
  if (title == kWeeklyDiscoveryTitle) return "assets/images/weekly_discovery_$suffix.webp";

  // Followed artists / followed podcasts.
  //
  // "Your Artists" is the folder's old name. The title is stored in the library
  // data, so installs that haven't run the rename migration yet still have it;
  // keep matching it so their tile doesn't go blank.
  if (title == "Followed Artists" || title == "Your Artists") {
    return "assets/images/followed_artists_$suffix.webp";
  }
  if (title == "Followed Podcasts") {
    return "assets/images/followed_podcasts_$suffix.webp";
  }
  if (title == "Liked Albums") return "assets/images/liked_albums_$suffix.webp";
  if (title == "Liked Playlists") return "assets/images/playlist_$suffix.webp"; 
  if (title == "Cached") return "assets/images/cached_$suffix.webp";
  if (title == "Downloads") return "assets/images/download_$suffix.webp";
 
  return "assets/images/playlist_$suffix.webp";
}

/// The icon a phone's library row draws for one of Auvy's own folders and
/// mixes. See [_getThemedIcon] for the pictures they carry elsewhere.
IconData _folderIcon(String title) => switch (title) {
      'Liked Songs' => Icons.favorite_border_rounded,
      'My Top 50' => Icons.leaderboard_rounded,
      kWeeklyDiscoveryTitle => Icons.auto_awesome_rounded,
      'Followed Artists' || 'Your Artists' => Icons.person_outline_rounded,
      'Followed Podcasts' => Icons.podcasts_rounded,
      'Liked Albums' => Icons.album_outlined,
      'Liked Playlists' => Icons.playlist_play_rounded,
      'Cached' => Icons.offline_bolt_outlined,
      'Downloads' => Icons.download_rounded,
      _ => Icons.queue_music_rounded,
    };

/// A row of a phone's Library menu (Flow's): a round icon, the title and
/// what it holds, a chevron.
class _MenuRow extends StatelessWidget {
  const _MenuRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final isDesktop = DesktopShell.computer(context);
    // On desktop, _tileGrid already wraps each _MenuRow in a StreamexTiltCard
    // (borderRadius: 16). Avoid nesting a second StreamexRowHover border inside
    // it, which caused double-border corner overlap, and suppress Material's
    // flat hoverColor so only the clean StreameX glare/rim shows.
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      hoverColor: isDesktop ? Colors.transparent : null,
      highlightColor: isDesktop ? Colors.transparent : null,
      onTap: () {
        HapticService.selection();
        onTap();
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
        child: Row(
          children: [
            Container(
              width: 52,
              height: 52,
              decoration: const BoxDecoration(color: AuvyTokens.raised, shape: BoxShape.circle),
              child: Icon(icon, color: AuvyTokens.textPrimary, size: 24),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          color: AuvyTokens.textPrimary,
                          fontSize: AuvyTokens.fontLg,
                          fontWeight: FontWeight.w500)),
                  if (subtitle.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: AuvyTokens.textSecondary, fontSize: AuvyTokens.fontMd)),
                  ],
                ],
              ),
            ),
            const Icon(Icons.chevron_right_rounded, color: AuvyTokens.textSecondary),
          ],
        ),
      ),
    );
  }
}

/// The card at the top of a phone's library: listening stats, month by
/// month, behind a soft many-sided badge (after Flow's recap card).
class _StatsCard extends StatelessWidget {
  const _StatsCard({required this.accent, required this.onTap});
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
        child: StreamexTiltCard(
          borderRadius: BorderRadius.circular(24),
          maxTiltDeg: 4.0,
          hoverScale: 1.012,
          restBorderAlpha: 0.0,
          showRestShadow: false,
          child: Material(
            color: AuvyTokens.raised,
            borderRadius: BorderRadius.circular(24),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              hoverColor: DesktopShell.computer(context) ? Colors.transparent : null,
              highlightColor: DesktopShell.computer(context) ? Colors.transparent : null,
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 12, 16),
                child: Row(
                  children: [
                    ExpressiveShapeBox(
                      shape: ExpressiveShape.cookie9,
                      size: 56,
                      color: Color.alphaBlend(accent.withValues(alpha: 0.30), const Color(0xFF17171A)),
                      child: const Icon(Icons.insights_rounded, color: Colors.white, size: 26),
                    ),
                    const SizedBox(width: 16),
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Your stats',
                              style: TextStyle(
                                  color: AuvyTokens.textPrimary,
                                  fontSize: AuvyTokens.fontLg,
                                  fontWeight: FontWeight.w500)),
                          SizedBox(height: 2),
                          Text('What you listened to, month by month',
                              style: TextStyle(
                                  color: AuvyTokens.textSecondary, fontSize: AuvyTokens.fontSm)),
                        ],
                      ),
                    ),
                    const Icon(Icons.chevron_right_rounded, color: AuvyTokens.textSecondary),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
}

class LibraryPage extends ConsumerStatefulWidget with DesktopWidePage {
  const LibraryPage({super.key, this.collections = false});

  /// The list of playlists and albums itself, opened from the menu a phone's
  /// Library tab shows (after Flow's library: a menu of your content, each
  /// row opening its own page). The computer always shows the list.
  final bool collections;

  @override
  ConsumerState<LibraryPage> createState() => _LibraryPageState();
}

/// Confirms, signs out and starts over at the splash screen: the Library's
/// account menu on a phone, the sidebar's account on a computer.
Future<void> confirmAndSignOut(BuildContext context, WidgetRef ref) async {
  // Captured first: what opened this can be gone once it returns.
  final rootNav = Navigator.of(context, rootNavigator: true);
  final accountNotifier = ref.read(accountProvider.notifier);
  final confirmed =
      await _LibraryPageState._confirmLogout(context, ref.read(accountProvider).displayName);
  if (confirmed != true) return;
  await accountNotifier.logout();
  rootNav.pushAndRemoveUntil(
    MaterialPageRoute(builder: (_) => const SplashScreen()),
    (route) => false,
  );
}

enum _PlaylistOriginFilter { all, created, saved }

class _LibraryPageState extends ConsumerState<LibraryPage> {
  bool _isSearching = false;
  _PlaylistOriginFilter _playlistFilter = _PlaylistOriginFilter.all;

  /// The order of the rows under "Your content" (keys: 'history',
  /// 'playlists', 'albums', and each folder's title). Rows not in it go last.
  List<String> _menuOrder = const [];
  static const _kMenuOrder = 'library_menu_order';

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) {
      final saved = p.getStringList(_kMenuOrder);
      if (saved != null && mounted) setState(() => _menuOrder = saved);
    });
  }

  Future<void> _saveMenuOrder(List<String> order) async {
    setState(() => _menuOrder = order);
    (await SharedPreferences.getInstance()).setStringList(_kMenuOrder, order);
  }
  final TextEditingController _searchController = TextEditingController();
  // Anchor for the account menu so it can expand OUT of the avatar icon
  // (top-left) instead of sliding up from the bottom.
  final GlobalKey _accountIconKey = GlobalKey();

  void _dismissKeyboard() => FocusManager.instance.primaryFocus?.unfocus();

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }
  

  // Opens the account side panel from the avatar (top-left). Settings lives
  // here rather than as a header icon, and opens full-screen on the root
  // navigator so it never gets stuck as a Library-tab sub-page.
  /// The account icon's sheet (Flow's): who is signed in, then Settings and
  /// Sign out. History and Stats are on the Library page itself; Appearance,
  /// Privacy and About are in Settings; the tools are at the foot of Library.
  /// Closes [sheet], confirms, signs out and starts over at the splash screen.
  Future<void> _signOut(BuildContext pageContext, BuildContext sheet) async {
    // Captured before the sheet closes: closing it can dispose this page, and
    // `ref` after that throws.
    final rootNav = Navigator.of(pageContext, rootNavigator: true);
    final accountNotifier = ref.read(accountProvider.notifier);
    final name = ref.read(accountProvider).displayName;
    Navigator.pop(sheet);
    final confirmed = await _confirmLogout(pageContext, name);
    if (confirmed != true) return;
    await accountNotifier.logout();
    rootNav.pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const SplashScreen()),
      (route) => false,
    );
  }

  void _showAccountMenu(BuildContext context) {
    HapticService.selection();
    final pageContext = context;
    final tones = AccentTones.of(ref.read(themeProvider));
    // A phone: icon-anchored account popover expanding out of the tapped avatar.
    {
      showFlowMenu<void>(context, anchored: true, builder: (sheet) {
        final account = ref.read(accountProvider);
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FlowMenuHeader(
              title: account.displayName ?? 'Signed in',
              subtitle: account.email,
              artwork: account.avatarUrl != null
                  ? Image.network(account.avatarUrl!, fit: BoxFit.cover)
                  : ColoredBox(
                      color: tones.secondaryContainer,
                      child: Icon(Icons.person_rounded, color: tones.onSecondaryContainer)),
            ),
            FlowMenuGroup(rows: [
              FlowMenuRow(
                icon: Icons.settings_outlined,
                title: 'Settings',
                onTap: () {
                  Navigator.pop(sheet);
                  // Inside the current tab, as on the computer: the mini
                  // player and the tab bar stay over Settings and its pages.
                  AppNavigation.pushOnActiveTab(const SettingsPage(), name: 'settings');
                },
              ),
              if (account.isLoggedIn)
                FlowMenuRow(
                  icon: Icons.logout_rounded,
                  title: 'Sign out',
                  destructive: true,
                  onTap: () => _signOut(pageContext, sheet),
                ),
            ]),
          ],
        );
      });
      return;
    }
  }

  /// Sign-out confirmation dialog. Names the account and explains what is lost
  /// (downloads and cached audio) and what comes back on sign-in (library,
  /// playlists and history, from the cloud backup).
  static Future<bool?> _confirmLogout(BuildContext context, String? displayName) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        // Surface/shape/typography come from ThemeData.dialogTheme. See main.dart.
        titlePadding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
        contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
        title: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: Colors.redAccent.withOpacity(0.14),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(Icons.logout_rounded,
                  color: Colors.redAccent, size: 18),
            ),
            const SizedBox(width: 12),
            const Expanded(
              child: Text('Log out?',
                  style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                      fontSize: AuvyTokens.fontXl)),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              displayName == null || displayName.isEmpty
                  ? "You'll need to sign in with Google again to get back in."
                  : "You'll be signed out of $displayName and will need to sign in "
                      'with Google again to get back in.',
              style: TextStyle(
                  color: Colors.white.withOpacity(0.78),
                  fontSize: AuvyTokens.fontMd,
                  height: 1.5),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: Colors.white.withOpacity(0.04),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.cloud_done_rounded,
                      size: 15, color: Colors.white.withOpacity(0.4)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Your library, playlists and listening history are backed up '
                      'and restore when you sign back in. Downloads are removed.',
                      style: TextStyle(
                          color: Colors.white.withOpacity(0.66),
                          fontSize: AuvyTokens.fontXs,
                          height: 1.45),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actionsPadding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Stay signed in',
                style: TextStyle(
                    color: Colors.white54, fontWeight: FontWeight.w600)),
          ),
          TextButton(
            onPressed: () {
              HapticService.medium();
              Navigator.pop(ctx, true);
            },
            child: const Text('Log out',
                style: TextStyle(
                    color: Colors.redAccent, fontWeight: FontWeight.w600)),
          ),
        ],
      ),
    );
  }

  /// The running-import strip, or nothing at all when none is running.
  ///
  /// Its own widget watching its own slice, so the count climbing does not
  /// rebuild the whole library list underneath it — an import matches several
  /// tracks a second, and the list it is about to add to is the most expensive
  /// thing on this screen.
  Widget _importBanner(Color accent) {
    return Consumer(builder: (context, r, _) {
      final p = r.watch(libraryProvider.select((s) => s.linkImport));
      if (p == null) return const SizedBox.shrink();
      final counting = p.isCounting;
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        child: Container(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: accent.withValues(alpha: 0.24)),
          ),
          child: Row(
            children: [
              SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2.2,
                  color: accent,
                  // Indeterminate until the total is known (the source playlist is still
                  // being read), so the ring doesn't look stuck at zero.
                  value: p.fraction,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      counting
                          ? 'Reading the playlist…'
                          : 'Importing ${p.done} of ${p.total}',
                      style: TextStyle(
                          color: accent,
                          fontSize: AuvyTokens.fontSm,
                          fontWeight: FontWeight.w600),
                    ),
                    if (!counting && p.name.isNotEmpty) ...[
                      const SizedBox(height: 1),
                      Text(
                        p.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.60),
                            fontSize: AuvyTokens.fontXs),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    });
  }

  Widget build(BuildContext context) {
    final libState = ref.watch(libraryProvider);
    final notifier = ref.read(libraryProvider.notifier);
    final themeColor = ref.watch(themeProvider);
    if (!widget.collections) {
      return _buildFlowMenu(libState, notifier, themeColor);
    }
    final suffix = themedArtSuffix(themeColor); 
    final double keyboardHeight = MediaQuery.of(context).viewInsets.bottom;
    final bool isKeyboardOpen = keyboardHeight > 0;
    final double bottomGap = isKeyboardOpen ? 20.0 : 150.0;

    final savedPlaylistTitles = {
      for (final p in libState.likedPlaylists) p.title,
    };
    final showPlaylistOriginFilters = widget.collections &&
        libState.selectedCategory == LibraryCategory.playlist;
    int createdPlaylistCount = 0;
    int savedPlaylistCount = 0;
    if (showPlaylistOriginFilters) {
      for (final i in libState.filteredItems) {
        if (i.isSystemFolder || i.subtitle.startsWith('Podcast • ')) continue;
        if (savedPlaylistTitles.contains(i.title)) {
          savedPlaylistCount++;
        } else {
          createdPlaylistCount++;
        }
      }
    }

    // One list per zone (pinned, the built-in folders, the user's own; see
    // LibraryZone), computed ONCE per build instead of re-filtering in both
    // itemCount and itemBuilder of each SliverReorderableList. filteredItems is
    // already sorted by zone.
    final zoned = {for (final z in LibraryZone.values) z: <LibraryItem>[]};
    for (final i in libState.filteredItems) {
      // The Albums and Playlists pages hold their own kind only: Auvy's
      // folders live on the Library menu.
      if (widget.collections && i.isSystemFolder) continue;
      if (showPlaylistOriginFilters && i.subtitle.startsWith('Podcast • ')) continue;
      if (showPlaylistOriginFilters) {
        final isSaved = savedPlaylistTitles.contains(i.title);
        if (_playlistFilter == _PlaylistOriginFilter.created && isSaved) continue;
        if (_playlistFilter == _PlaylistOriginFilter.saved && !isSaved) continue;
      }
      zoned[libraryZoneOf(i)]!.add(i);
    }
    final shownZones =
        LibraryZone.values.where((z) => zoned[z]!.isNotEmpty).toList();
    // The first run's header shares the row with the view toggle; each later
    // run gets its own, in the list. While searching there are none: the
    // results are one short list.
    final firstZone = shownZones.isEmpty ? LibraryZone.recent : shownZones.first;
    // The computer layout: one toolbar row holds the filters, search, sort and
    // the view switch, so every run has its own header and rows are a
    // computer's (see _DesktopLibraryRow).
    bool ownHeader(LibraryZone z) =>
        !_isSearching && zoned[z]!.isNotEmpty && (z != firstZone);
    // Position-free row keys — see [_libraryRowKeys]. Block mode derives its own
    // inside _gridSection, where the zone's items are what it is handed.
    final zoneKeys = {
      for (final z in LibraryZone.values) z: _libraryRowKeys(z.name, zoned[z]!),
    };

      return DynamicBackground(child: Scaffold(
    backgroundColor: Colors.transparent, 
    resizeToAvoidBottomInset: false, 
    body: NestedScrollView(
      headerSliverBuilder: (context, innerBoxIsScrolled) => [
        SliverToBoxAdapter(
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
              // Back with the search open closes it first (the Library tab's
              // root takes Back before MainLayout switches tabs). Kept outside
              // AnimatedSwitcher so the outgoing bar does not hold Back active
              // during the 200 ms fade-out.
              child: SearchBackScope(
                active: _isSearching,
                onClear: () {
                  setState(() => _isSearching = false);
                  _searchController.clear();
                  notifier.setSearchQuery('');
                },
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 200),
                  child: _isSearching
                      ? _buildSearchBar(notifier)
                      : _buildDefaultHeader(notifier),
                ),
              ),
            ),
          ),
        ),
        // Listening stats, month by month, as the card at the top (after
        // Flow's recap card). The same page the account menu opens.
        if (!_isSearching && !widget.collections)
          SliverToBoxAdapter(
            child: _StatsCard(
              accent: themeColor,
              onTap: () {
                HapticService.selection();
                Navigator.of(context).push(MainLayout.smoothRoute(const StatsPage()));
              },
            ),
          ),
        // Progress strip for a playlist import that keeps running after its sheet
        // is closed. Rendered only while an import is running.
        SliverToBoxAdapter(child: _importBanner(themeColor)),

        if (!_isSearching && showPlaylistOriginFilters)
          SliverToBoxAdapter(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Row(
                children: [
                  _FilterChip(
                    label: 'All',
                    isSelected: _playlistFilter == _PlaylistOriginFilter.all,
                    onTap: () => setState(() => _playlistFilter = _PlaylistOriginFilter.all),
                  ),
                  const SizedBox(width: 8),
                  _FilterChip(
                    label: createdPlaylistCount > 0
                        ? 'Created ($createdPlaylistCount)'
                        : 'Created',
                    isSelected: _playlistFilter == _PlaylistOriginFilter.created,
                    onTap: () => setState(() => _playlistFilter = _PlaylistOriginFilter.created),
                  ),
                  const SizedBox(width: 8),
                  _FilterChip(
                    label: savedPlaylistCount > 0
                        ? 'Saved ($savedPlaylistCount)'
                        : 'Saved',
                    isSelected: _playlistFilter == _PlaylistOriginFilter.saved,
                    onTap: () => setState(() => _playlistFilter = _PlaylistOriginFilter.saved),
                  ),
                ],
              ),
            ),
          ),

        if (!_isSearching && !widget.collections)
          SliverToBoxAdapter(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(left: 16, bottom: 16),
              child: Row(
                children: [
                  _FilterChip(label: "Playlists", isSelected: libState.selectedCategory == LibraryCategory.playlist, onTap: () => notifier.setCategory(libState.selectedCategory == LibraryCategory.playlist ? LibraryCategory.all : LibraryCategory.playlist)),
                  const SizedBox(width: 8),
                  _FilterChip(label: "Albums", isSelected: libState.selectedCategory == LibraryCategory.album, onTap: () => notifier.setCategory(libState.selectedCategory == LibraryCategory.album ? LibraryCategory.all : LibraryCategory.album)),
                ],
              ),
            ),
          ),

        if (!_isSearching)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 4, 16, 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  _zoneTitle(firstZone,
                      sort: libState.sortOption,
                      onSort: () => _showSortSheet(notifier),
                      large: true),
                  if (!DesktopShell.computer(context))
                  Semantics(
                    label: libState.isGrid ? 'Switch to list view' : 'Switch to block view',
                    button: true,
                    child: GestureDetector(
                      onTap: () {
                        HapticService.selection();
                        notifier.toggleView();
                      },
                      behavior: HitTestBehavior.opaque,
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Icon(
                            libState.isGrid
                                ? Icons.view_list_rounded
                                : Icons.grid_view_rounded,
                            color: Colors.white.withOpacity(0.7),
                            size: 19),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
      body: AnimatedSwitcher(
        duration: const Duration(milliseconds: 300),
        child: shownZones.isEmpty
            ? Center(
                key: ValueKey('empty_${libState.selectedCategory}_${_playlistFilter.name}_$_isSearching'),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      showPlaylistOriginFilters && _playlistFilter == _PlaylistOriginFilter.saved
                          ? Icons.bookmark_border_rounded
                          : Icons.playlist_play_rounded,
                      size: 48,
                      color: Colors.white.withOpacity(0.18),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      showPlaylistOriginFilters && _playlistFilter == _PlaylistOriginFilter.created
                          ? 'No playlists created yet'
                          : (showPlaylistOriginFilters && _playlistFilter == _PlaylistOriginFilter.saved
                              ? 'No saved playlists yet'
                              : 'Nothing here yet'),
                      style: TextStyle(
                        color: Colors.white.withOpacity(0.72),
                        fontSize: AuvyTokens.fontMd,
                      ),
                    ),
                  ],
                ),
              )
            : libState.isGrid || DesktopShell.computer(context)
            // Grid mode: pin and reorder.
            //
            // Grids can't swipe or use SliverReorderableList, so each tile gets a pin
            // button, and long-press-and-drag onto another tile reorders (built from
            // LongPressDraggable + DragTarget). Reordering stays within the tile's
            // zone and reuses reorderLibraryItems(zone:), so a drag never changes a
            // tile's pinned state or moves it under another header.
            ? CustomScrollView(
                key: ValueKey('grid_${libState.selectedCategory}_${_playlistFilter.name}_$_isSearching'),
                slivers: [
                  for (final z in shownZones) ...[
                    if (ownHeader(z))
                      _zoneHeader(z,
                          sort: libState.sortOption,
                          onSort: () => _showSortSheet(notifier),
                          large: true),
                    _gridSection(
                      context: context,
                      ref: ref,
                      items: zoned[z]!,
                      suffix: suffix,
                      zone: z,
                      notifier: notifier,
                      savedPlaylistTitles: savedPlaylistTitles,
                      allowReorder: _playlistFilter == _PlaylistOriginFilter.all,
                      onTapItem: (it) => _handleItemTap(context, it, ref),
                    ),
                  ],
                  SliverToBoxAdapter(child: SizedBox(height: bottomGap)),
                ],
              )
            : CustomScrollView(
                key: ValueKey('list_scroll_${libState.selectedCategory}_${_playlistFilter.name}_$_isSearching'),
                slivers: [
                  // One reorderable list per zone, each under its header.
                  for (final z in LibraryZone.values) ...[
                    if (ownHeader(z))
                      _zoneHeader(z,
                          sort: libState.sortOption,
                          onSort: () => _showSortSheet(notifier),
                          large: true),
                    SliverReorderableList(
                      onReorder: (oldIdx, newIdx) {
                        if (_playlistFilter != _PlaylistOriginFilter.all) return;
                        notifier.reorderLibraryItems(zone: z, oldIndex: oldIdx, newIndex: newIdx);
                      },
                      itemCount: zoned[z]!.length,
                      itemBuilder: (context, index) {
                        final item = zoned[z]![index];
                        final isSavedPlaylist = !item.isSystemFolder &&
                            item.category == LibraryCategory.playlist &&
                            savedPlaylistTitles.contains(item.title);
                        return ReorderableDelayedDragStartListener(
                          key: ValueKey(zoneKeys[z]![index]),
                          index: index,
                          enabled: _playlistFilter == _PlaylistOriginFilter.all,
                          child: _SwipeableLibraryTile(
                                  item: item,
                                  suffix: suffix,
                                  isSavedPlaylist: isSavedPlaylist,
                                  onTap: () => _handleItemTap(context, item, ref),
                                  onPin: () => notifier.togglePin(item),
                                  onDelete: (pos) => _showDeleteConfirmation(context, item, notifier, pos),
                                ),
                        );
                      },
                    ),
                  ],
                  // Bottom gap sized to clear the nav bar and mini-player.
                  SliverToBoxAdapter(child: SizedBox(height: bottomGap)), 
                ],
              ),
          ),
        ),
      ),
    );
  }


  /// A phone's Library tab, Flow's: the account and title, the stats card,
  /// "Your content" (history, playlists, albums and each of Auvy's own
  /// folders, with what they hold), then the app's places.
  Widget _buildFlowMenu(LibraryState libState, LibraryNotifier notifier, Color themeColor) {
    final pageContext = context;
    final followedPodcastTitles = {
      for (final a in libState.likedAlbums)
        if (a.recordType == 'podcast') a.title
    };
    final playlists = libState.allItems
        .where((i) =>
            i.category == LibraryCategory.playlist &&
            !i.isSystemFolder &&
            !i.subtitle.startsWith('Podcast • ') &&
            !followedPodcastTitles.contains(i.title))
        .length;
    final likedAlbumTitles = {
      for (final a in libState.likedAlbums)
        if (a.recordType != 'podcast') a.title
    };
    final albums = likedAlbumTitles.length +
        libState.allItems
            .where((i) =>
                i.category == LibraryCategory.album &&
                !i.isSystemFolder &&
                !likedAlbumTitles.contains(i.title))
            .length;
    // Liked albums and playlists are saved as albums and playlists, so their
    // folders would only repeat what Albums and Playlists hold.
    final folders = libState.allItems
        .where((i) =>
            i.isSystemFolder && i.title != 'Liked Albums' && i.title != 'Liked Playlists')
        .toList();
    String count(int n, String one, String many) => n == 1 ? '1 $one' : '$n $many';
    // What a folder holds, counted from its songs where they are known (a
    // stored subtitle can lag behind, e.g. Downloads saying 0 while it has
    // two); otherwise the stored line without its kind ("Playlist • ").
    String what(LibraryItem item) {
      if (item.title == 'Followed Artists' || item.title == 'Your Artists') {
        return count(libState.subscribedArtists.length, 'artist', 'artists');
      }
      if (item.title == 'Followed Podcasts') {
        final pods = libState.likedAlbums.where((a) => a.recordType == 'podcast').length;
        return count(pods, 'podcast', 'podcasts');
      }
      final n = libState.playlistSongs[item.title]?.length;
      if (n != null && n > 0) return count(n, 'song', 'songs');
      return item.subtitle.replaceFirst(RegExp(r'^[A-Za-z ]+\s*[•·]\s*'), '');
    }

    void openCollections(LibraryCategory category) {
      notifier.setCategory(category);
      Navigator.push(pageContext, MainLayout.smoothRoute(const LibraryPage(collections: true)));
    }

    Widget heading(String text) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 22, 20, 6),
          child: Text(text,
              style: const TextStyle(
                  color: AuvyTokens.textPrimary, fontSize: AuvyTokens.fontLg, fontWeight: FontWeight.w500)),
        );

    return DynamicBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: Stack(
          children: [
            CustomScrollView(
          physics: const BouncingScrollPhysics(),
          slivers: [
            SliverToBoxAdapter(
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 8, 16),
                  child: Row(
                    children: [
                      Consumer(builder: (context, ref, _) {
                        final account = ref.watch(accountProvider);
                        // The computer's sidebar holds the account.
                        if (DesktopShell.computer(context)) return const SizedBox.shrink();
                        return Semantics(
                          label: 'Account',
                          button: true,
                          child: GestureDetector(
                            key: _accountIconKey,
                            onTap: () => _showAccountMenu(context),
                            child: CircleAvatar(
                              backgroundColor: const Color(0xFF2A2A2E),
                              radius: 17,
                              backgroundImage: account.avatarUrl != null
                                  ? NetworkImage(account.avatarUrl!)
                                  : null,
                              child: account.avatarUrl == null
                                  ? const Icon(Icons.person_rounded, color: Colors.white70, size: 18)
                                  : null,
                            ),
                          ),
                        );
                      }),
                      if (!DesktopShell.computer(context)) const SizedBox(width: 14),
                      const Expanded(
                        child: Text('LIBRARY',
                            style: TextStyle(
                                color: AuvyTokens.textPrimary, fontSize: 22, fontWeight: FontWeight.w400)),
                      ),
                      // No + here: a playlist is created from the Playlists page.
                    ],
                  ),
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: _StatsCard(
                accent: themeColor,
                onTap: () {
                  HapticService.selection();
                  Navigator.of(context).push(MainLayout.smoothRoute(const StatsPage()));
                },
              ),
            ),
            SliverToBoxAdapter(child: _importBanner(themeColor)),
            SliverToBoxAdapter(child: heading('Your content')),
            // Hold a row and drag it to reorder; the order is kept.
            Builder(builder: (context) {
              final rows = <String, Widget Function()>{
                'history': () => _MenuRow(
                      icon: Icons.history_rounded,
                      title: 'History',
                      subtitle: 'What you played, day by day',
                      onTap: () => Navigator.push(context, MainLayout.smoothRoute(const HistoryPage())),
                    ),
                'playlists': () => _MenuRow(
                      icon: Icons.playlist_play_rounded,
                      title: 'Playlists',
                      subtitle: count(playlists, 'playlist', 'playlists'),
                      onTap: () => openCollections(LibraryCategory.playlist),
                    ),
                'albums': () => _MenuRow(
                      icon: Icons.album_outlined,
                      title: 'Albums',
                      subtitle: count(albums, 'album', 'albums'),
                      // Liked albums live apart from the library's own
                      // entries, so they get the page that lists them.
                      onTap: () => Navigator.push(context,
                          MainLayout.smoothRoute(const _FolderPage(title: 'Albums', type: 'album'))),
                    ),
                for (final item in folders)
                  item.title: () => _MenuRow(
                        icon: _folderIcon(item.title),
                        title: item.title,
                        subtitle: what(item),
                        onTap: () => openLibraryItem(context, ref, item),
                      ),
              };
              final keys = [
                for (final k in _menuOrder) if (rows.containsKey(k)) k,
                for (final k in rows.keys) if (!_menuOrder.contains(k)) k,
              ];
              // A computer: tiles, as many across as fit.
              if (DesktopShell.computer(context)) {
                // Drag a tile onto another to move it there; the order is kept.
                return _tileGrid([for (final k in keys) rows[k]!()], onMove: (from, to) {
                  final next = List<String>.from(keys);
                  final moved = next.removeAt(from);
                  next.insert(to, moved);
                  HapticService.selection();
                  _saveMenuOrder(next);
                });
              }
              return SliverReorderableList(
                itemCount: keys.length,
                onReorder: (from, to) {
                  final next = List<String>.from(keys);
                  final moved = next.removeAt(from);
                  next.insert(to > from ? to - 1 : to, moved);
                  HapticService.selection();
                  _saveMenuOrder(next);
                },
                itemBuilder: (context, i) => ReorderableDelayedDragStartListener(
                  key: ValueKey('menu_${keys[i]}'),
                  index: i,
                  child: Material(color: Colors.transparent, child: rows[keys[i]]!()),
                ),
              );
            }),
            SliverToBoxAdapter(child: heading('Tools')),
            _toolsList(context, [
                Builder(builder: (_) {
                  final t = ref.watch(playerProvider.select((p) => (
                        endsAt: p.sleepTimerEndsAt,
                        endOfTrack: p.sleepAtEndOfTrack,
                      )));
                  final label = t.endOfTrack
                      ? 'Stops after this track'
                      : (t.endsAt != null
                          ? 'Stops at ${t.endsAt!.hour.toString().padLeft(2, '0')}:'
                              '${t.endsAt!.minute.toString().padLeft(2, '0')}'
                          : 'Off');
                  return _MenuRow(
                    icon: Icons.bedtime_outlined,
                    title: 'Sleep timer',
                    subtitle: label,
                    onTap: () => showSleepTimerSheet(context, ref, themeColor),
                  );
                }),
                if (!DesktopPlatform.isComputer)
                  _MenuRow(
                    icon: Icons.alarm_rounded,
                    title: 'Wake up to music',
                    subtitle: AlarmService.enabled ? 'At ${AlarmService.timeLabel}' : 'Off',
                    onTap: () async {
                      await Navigator.push(context, MainLayout.smoothRoute(const AlarmSettingsPage()));
                      if (mounted) setState(() {});
                    },
                  ),
                _MenuRow(
                  icon: Icons.graphic_eq_rounded,
                  title: 'Recognised songs',
                  subtitle: 'What Auvy heard around you',
                  onTap: () =>
                      Navigator.push(context, MainLayout.smoothRoute(const RecognitionHistoryPage())),
                ),
                _MenuRow(
                  icon: Icons.block_flipped,
                  title: 'Hidden songs',
                  subtitle: "What you asked not to hear",
                  onTap: () =>
                      Navigator.push(context, MainLayout.smoothRoute(const HiddenContentPage())),
                ),
              ]),
            const SliverToBoxAdapter(child: SizedBox(height: 150)),
          ],
        ),
            // Soft top status-bar gradient scrim on phones so scrolled library
            // rows never clash with status-bar clock/battery icons.
            if (!DesktopShell.computer(context))
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: MediaQuery.paddingOf(context).top + 28,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.black.withValues(alpha: 0.72),
                          Colors.black.withValues(alpha: 0.34),
                          Colors.black.withValues(alpha: 0.0),
                        ],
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

  /// Picks how the user's own playlists and albums are ordered. A plain list
  /// of choices, the current one ticked; choosing applies it and closes.
  void _showSortSheet(LibraryNotifier notifier) {
    // A phone: the shared menu, the current order picked out.
    {
      final current = ref.read(libraryProvider).sortOption;
      showFlowMenu<void>(context, builder: (sheet) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FlowMenuGroup(title: 'Sort by', rows: [
                for (final (option, title, detail, icon) in _sortChoices)
                  FlowMenuRow(
                    icon: icon,
                    title: title,
                    supporting: detail,
                    selected: option == current,
                    trailing: option == current ? const Icon(Icons.check_rounded) : null,
                    onTap: () {
                      HapticService.selection();
                      notifier.setSortOption(option);
                      Navigator.pop(sheet);
                    },
                  ),
              ]),
            ],
          ));
      return;
    }
  }

  Widget _buildSearchBar(LibraryNotifier notifier) {
    // Shared pill. See [AuvySearchField] for why a fixed-height Container plus a
    // prefixIcon can't centre its text.
    return AuvySearchField(
      key: const ValueKey('searchBar'),
      controller: _searchController,
      hint: "Search library",
      height: 46,
      fontSize: AuvyTokens.fontMd,
      hintColor: Colors.white30,
      iconColor: Colors.white30,
      autofocus: true,
      onChanged: (val) => notifier.setSearchQuery(val),
      trailing: IconButton(
        tooltip: 'Clear search',
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
        icon: const Icon(Icons.close_rounded, color: Colors.white54, size: 20),
        onPressed: () {
          setState(() => _isSearching = false);
          _searchController.clear();
          notifier.setSearchQuery('');
        },
      ),
    );
  }


  // Header: profile avatar on the left, actions as quiet icons on the right.
  Widget _buildDefaultHeader(LibraryNotifier notifier) {
    Widget action(IconData icon, String tooltip, VoidCallback onTap) {
      return Tooltip(
        message: tooltip,
        child: GestureDetector(
          onTap: () {
            HapticService.selection();
            onTap();
          },
          behavior: HitTestBehavior.opaque,
          child: Container(
            width: 40,
            height: 40,
            alignment: Alignment.center,
            child: Icon(icon, color: Colors.white.withOpacity(0.85), size: 24),
          ),
        ),
      );
    }


    return Row(
      key: const ValueKey('defaultHeader'),
      children: [
        if (widget.collections) ...[
          IconButton(
            tooltip: 'Back',
            icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
            onPressed: () => Navigator.of(context).maybePop(),
          ),
          const SizedBox(width: 4),
        ],
        // The computer layout keeps the account at the top of its sidebar.
        if (!widget.collections) ...[
        Consumer(
          builder: (context, ref, _) {
            final account = ref.watch(accountProvider);
            if (DesktopShell.computer(context)) return const SizedBox.shrink();
            return Semantics(
              label: 'Account',
              button: true,
              child: GestureDetector(
                key: _accountIconKey,
                onTap: () => _showAccountMenu(context),
                child: Container(
                  padding: const EdgeInsets.all(2),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                        color: account.isLoggedIn
                            ? ref.watch(themeProvider).withOpacity(0.8)
                            : Colors.white24,
                        width: 1.6),
                  ),
                  child: CircleAvatar(
                    backgroundColor: const Color(0xFF2A2A2E),
                    radius: 16,
                    backgroundImage: account.avatarUrl != null
                        ? NetworkImage(account.avatarUrl!)
                        : null,
                    child: account.avatarUrl == null
                        ? const Icon(Icons.person_rounded, color: Colors.white70, size: 18)
                        : null,
                  ),
                ),
              ),
            );
          },
        ),
        const SizedBox(width: 12),
        ],
        Text(
            widget.collections
                ? (ref.watch(libraryProvider.select((s) => s.selectedCategory)) ==
                        LibraryCategory.album
                    ? 'Albums'
                    : 'Playlists')
                : 'Library',
            style: AuvyTokens.pageTitle),
        const Spacer(),
        action(Icons.search_rounded, 'Search library',
            () => setState(() => _isSearching = true)),
        // The computer layout's sidebar has its own + beside Your Playlists.
        if (ref.watch(libraryProvider.select((s) => s.selectedCategory)) != LibraryCategory.album)
          action(Icons.add_rounded, 'Create playlist',
              () => _showAddPlaylistDialog(context, notifier)),
        // No import button: a pasted or copied link opens the link sheet.
      ],
    );
  }

  void _handleItemTap(BuildContext context, LibraryItem item, WidgetRef ref) {
    _dismissKeyboard();
    openLibraryItem(context, ref, item);
  }

  /// [origin] is where the swipe action was released — the ghost has to start
  /// from the row, and this method only ever receives the PAGE context, whose
  /// centre is the middle of the screen.
  void _showDeleteConfirmation(BuildContext context, LibraryItem item,
      LibraryNotifier notifier, [Offset? origin]) {
    if (item.isSystemFolder) return;

    // Dynamically change text based on whether it is an Album or a Playlist
    final type = item.category == LibraryCategory.album ? "Album" : "Playlist";

    // Optimistic delete with an Undo toast: the item disappears immediately, and
    // downloaded files are only wiped from disk once the undo window closes.
    final snapshot = notifier.deleteItem(item);
    ItemTransferOverlay.discard(context, origin: origin);
    if (snapshot == null) return;
    HapticService.medium();
    UndoToast.show(
      context,
      text: "$type \"${item.title}\" deleted",
      icon: item.category == LibraryCategory.album
          ? Icons.album_rounded
          : Icons.playlist_remove_rounded,
      onUndo: () => notifier.restoreItem(snapshot),
      onExpire: () => notifier.commitDeletedCollection(item),
    );
  }

  /// Create a playlist, in Flow's style: a bottom sheet with a handle, a
  /// title, a filled name field, and a full-width Create button.
  void _showAddPlaylistDialog(BuildContext context, LibraryNotifier notifier) {
    final controller = TextEditingController();
    final tones = AccentTones.of(ref.read(themeProvider));
    showAdaptiveSheet<void>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheet) {
        void create() {
          final name = controller.text.trim();
          if (name.isEmpty) return;
          _dismissKeyboard();
          notifier.addPlaylist(name);
          Navigator.pop(sheet);
        }

        return Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(sheet).bottom),
          child: ClipRRect(
            borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
            child: ColoredBox(
              color: AppColors.modalPanel,
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
                  child: StatefulBuilder(
                    builder: (context, setLocal) => Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Center(
                          child: Container(
                            margin: const EdgeInsets.only(top: 12, bottom: 16),
                            width: 36,
                            height: 4,
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                        const Text('New playlist',
                            style: TextStyle(
                                color: Colors.white, fontSize: 22, fontWeight: FontWeight.w400)),
                        const SizedBox(height: 16),
                        TextField(
                          controller: controller,
                          autofocus: true,
                          textCapitalization: TextCapitalization.sentences,
                          textInputAction: TextInputAction.done,
                          onSubmitted: (_) => create(),
                          onChanged: (_) => setLocal(() {}),
                          cursorColor: tones.primary,
                          style: AuvyTokens.field(const TextStyle(color: Colors.white, fontSize: AuvyTokens.fontLg)),
                          decoration: InputDecoration(
                            hintText: 'Playlist name',
                            hintStyle: AuvyTokens.field(const TextStyle(color: Colors.white54)),
                            filled: true,
                            fillColor: Colors.white.withValues(alpha: 0.08),
                            contentPadding:
                                const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(16),
                              borderSide: BorderSide.none,
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(16),
                              borderSide: BorderSide(color: tones.primary, width: 2),
                            ),
                          ),
                        ),
                        const SizedBox(height: 20),
                        SizedBox(
                          width: double.infinity,
                          height: 56,
                          child: FilledButton(
                            style: FilledButton.styleFrom(
                              backgroundColor: tones.primary,
                              foregroundColor: tones.onPrimary,
                              disabledBackgroundColor: Colors.white.withValues(alpha: 0.08),
                              disabledForegroundColor: Colors.white38,
                              shape: const StadiumBorder(),
                            ),
                            onPressed: controller.text.trim().isEmpty ? null : create,
                            child: const Text('Create',
                                style: TextStyle(
                                    fontSize: AuvyTokens.fontLg, fontWeight: FontWeight.w600)),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Center(
                          child: TextButton(
                            onPressed: () => Navigator.pop(sheet),
                            child: Text('Cancel', style: TextStyle(color: tones.primary)),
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
    ).whenComplete(() =>
        // Disposed after the sheet's exit animation, which still rebuilds the
        // field (disposing at once used a disposed controller).
        Future.delayed(const Duration(milliseconds: 600), controller.dispose));
  }
}

/// Resolve a library row back to its live PodcastShow (subscribed stations
/// are stored as likedAlbums with recordType 'podcast' and the RSS feed URL
/// in Album.id). Null for everything that isn't a podcast.
PodcastShow? _podcastShowFor(LibraryItem item, WidgetRef ref) {
  if (item.isSystemFolder) return null;
  final libState = ref.read(libraryProvider);
  for (final a in libState.likedAlbums) {
    if (a.recordType == 'podcast' && a.title == item.title) {
      final artist = item.subtitle.startsWith('Podcast • ')
          ? item.subtitle.substring('Podcast • '.length)
          : '';
      return PodcastShow(
        collectionName: a.title,
        artistName: artist,
        artworkUrl: a.image.isNotEmpty ? a.image : item.image,
        feedUrl: a.id,
      );
    }
  }
  return null;
}

/// Opens [item] as the Library does: a podcast as its live show, a folder as
/// its folder, an album as an album page, a playlist as a playlist page.
/// [fromRootRoute] is for a caller outside the tab (the computer's sidebar),
/// whose pushes must land on the active tab rather than over the shell.
void openLibraryItem(BuildContext context, WidgetRef ref, LibraryItem item,
    {bool fromRootRoute = false}) {
  void push(Widget page, {String? name}) => fromRootRoute
      ? AppNavigation.pushOnActiveTab(page, name: name)
      : AppNavigation.push(context, page, name: name);
  // Subscribed podcast stations open the LIVE episode sheet (fresh RSS pull)
  // instead of the frozen snapshot playlist, so new daily episodes show up
  // the moment you open the show.
  final podcastShow = _podcastShowFor(item, ref);
  if (podcastShow != null) {
    if (!ref.read(connectivityProvider).isOffline) {
      // Force a re-fetch past the provider's 24h keepAlive so today's
      // episodes appear; offline keeps serving the cached feed.
      ref.invalidate(podcastEpisodesProvider(podcastShow));
    }
    openPodcastShow(context, podcastShow, ref.read(themeProvider),
        fromRootRoute: fromRootRoute);
    return;
  }
  // Both titles route here: the folder title is persisted, so an install that
  // has not yet run the rename migration still says "Your Artists".
  if (item.title == "Followed Artists" || item.title == "Your Artists") {
    push(
        _FolderPage(title: item.title, type: 'artist'));
  }
  else if (item.title == "Followed Podcasts") {
    push(
        const _FolderPage(title: "Followed Podcasts", type: 'podcast'));
  }
  else if (item.title == "Liked Albums") {
    push(const _FolderPage(title: "Liked Albums", type: 'album_liked'));
  }
  else if (item.title == "Liked Playlists") {
    push(const _FolderPage(title: "Liked Playlists", type: 'playlist_liked'));
  }
  else if (item.title == "Cached") {
    push(PlaylistPage(libraryPlaylist: item), name: AppNavigation.playlistTag(item.title));
  }
  else if (item.title == "Downloads") {
    push(PlaylistPage(libraryPlaylist: item), name: AppNavigation.playlistTag(item.title));
  }
  else if (item.category == LibraryCategory.album) {
    // Downloaded/saved albums open as a REAL album page (release header,
    // year, album chrome), not the playlist editor view. The item stores no
    // browse id, so the album resolves by name — artist parsed from the
    // "Album • <artist> • N songs" subtitle, tracks falling back to the
    // downloaded copies via the album page's name-resolution cache.
    final parts = item.subtitle.split('•').map((p) => p.trim()).toList();
    final artistName = parts.length >= 2 ? parts[1] : '';
    final localTracks =
        ref.read(libraryProvider).playlistSongs[item.title] ?? const <Song>[];
    push(
      AlbumPage(
        album: Album(
          id: '',
          title: item.title,
          image: item.image,
          releaseDate: '',
          recordType: 'album',
          artist: artistName,
        ),
        artistName: artistName.isNotEmpty ? artistName : 'Unknown',
        fallbackTrack: localTracks.isNotEmpty ? localTracks.first : null,
      ),
      name: AppNavigation.albumTag(Album(
        id: '',
        title: item.title,
        image: item.image,
        releaseDate: '',
        recordType: 'album',
      )),
    );
  }
  else if (
    item.title == "Liked Songs" ||
    item.title == "My Top 50" ||
    item.category == LibraryCategory.playlist
  ) {
    push(
      PlaylistPage(
        libraryPlaylist: item,
      ),
      name: AppNavigation.playlistTag(item.title),
    );
  }
}

/// Cloud-backup status + on-demand "Back up now" for the account panel. Shows
/// whether sync is active and lets the user push a backup immediately (useful,
/// unlike the removed "Logout All"). Owns its own busy/result state.
class _CloudBackupCard extends ConsumerStatefulWidget {
  const _CloudBackupCard();
  @override
  ConsumerState<_CloudBackupCard> createState() => _CloudBackupCardState();
}

class _CloudBackupCardState extends ConsumerState<_CloudBackupCard> {
  bool _busy = false;
  String? _result;

  @override
  Widget build(BuildContext context) {
    final themeColor = ref.watch(themeProvider);
    final active = ref.read(accountProvider.notifier).isCloudActive;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.05),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white.withOpacity(0.06)),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
                color: themeColor.withOpacity(0.15), shape: BoxShape.circle),
            child: Icon(active ? Icons.cloud_done_rounded : Icons.cloud_off_rounded,
                color: themeColor, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text("Cloud backup",
                    style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                        fontSize: AuvyTokens.fontMd)),
                const SizedBox(height: 2),
                Text(
                    _result ??
                        (active
                            ? "Library & settings sync automatically"
                            : "Connecting…"),
                    style: TextStyle(
                        color: Colors.white.withOpacity(0.72), fontSize: AuvyTokens.fontXs),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis),
              ],
            ),
          ),
          const SizedBox(width: 8),
          _busy
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : TextButton(
                  onPressed: () async {
                    HapticService.selection();
                    setState(() {
                      _busy = true;
                      _result = null;
                    });
                    final ok = await ref
                        .read(accountProvider.notifier)
                        .backupNow();
                    if (!mounted) return;
                    setState(() {
                      _busy = false;
                      _result = ok
                          ? "Backed up just now"
                          : "Backup failed — tap to retry";
                    });
                  },
                  child: Text("Back up now",
                      style: TextStyle(
                          color: themeColor, fontWeight: FontWeight.w600)),
                ),
        ],
      ),
    );
  }
}

class _FolderPage extends ConsumerStatefulWidget with DesktopWidePage {
  final String title;
  final String type;

  const _FolderPage({required this.title, required this.type});

  @override
  ConsumerState<_FolderPage> createState() => _FolderPageState();
}

enum _AlbumFilter { all, liked, downloaded }

class _FolderPageState extends ConsumerState<_FolderPage> {
  _AlbumFilter _albumFilter = _AlbumFilter.all;
  String _query = '';
  bool _gridView = true;
  final TextEditingController _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  /// A track counts by its own id or by its audio version's: a music video is
  /// downloaded (and cached) as its audio twin, under the twin's id.
  bool _trackDownloaded(Song t, AudioCacheManager cache) {
    bool on(String id) => cache.isExplicitlyDownloaded(id) && cache.downloadedFileExists(id);
    if (on(t.id)) return true;
    final twin = SearchService.peekConformedAudio(t.id);
    return twin != null && twin.id != t.id && on(twin.id);
  }

  bool _trackOffline(Song t, AudioCacheManager cache) {
    if (_trackDownloaded(t, cache) || cache.isCached(t.id)) return true;
    final twin = SearchService.peekConformedAudio(t.id);
    return twin != null && twin.id != t.id && cache.isCached(twin.id);
  }

  bool _isAlbumDownloaded(
    String albumTitle,
    LibraryState libState,
    AudioCacheManager cacheManager,
  ) {
    final albumTracks = libState.playlistSongs[albumTitle] ?? const <Song>[];
    if (albumTracks.isEmpty) return false;
    return albumTracks.every((t) => _trackDownloaded(t, cacheManager));
  }

  bool _hasAnyDownloadedTrack(
    String albumTitle,
    LibraryState libState,
    AudioCacheManager cacheManager,
  ) {
    final albumTracks = libState.playlistSongs[albumTitle] ?? const <Song>[];
    return albumTracks.any((t) => _trackDownloaded(t, cacheManager));
  }

  bool _isAlbumCached(
    String albumTitle,
    LibraryState libState,
    AudioCacheManager cacheManager,
  ) {
    final albumTracks = libState.playlistSongs[albumTitle] ?? const <Song>[];
    if (albumTracks.isEmpty) return false;
    return albumTracks.every((t) => _trackOffline(t, cacheManager));
  }

  Future<void> _showAlbumRowMenu(
    BuildContext context, {
    required String albumTitle,
    required String artistName,
    required String imageUrl,
    required bool isLiked,
    required bool hasDownloads,
    Album? likedAlbum,
  }) async {
    HapticService.selection();
    final picked = await showFlowMenu<String>(context, builder: (sheet) {
      void pick(String v) => Navigator.pop(sheet, v);
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FlowMenuHeader(
            title: albumTitle,
            subtitle: artistName.isNotEmpty ? artistName : 'Album',
            artwork: imageUrl.isNotEmpty
                ? AuvyImage(path: imageUrl, width: 56, height: 56, fit: BoxFit.cover)
                : null,
          ),
          FlowMenuGroup(title: 'Manage', rows: [
            if (hasDownloads)
              FlowMenuRow(
                icon: Icons.delete_outline_rounded,
                title: 'Remove downloads',
                supporting: 'Delete downloaded audio from device',
                destructive: true,
                onTap: () => pick('remove_downloads'),
              ),
            if (isLiked && likedAlbum != null)
              FlowMenuRow(
                icon: Icons.heart_broken_outlined,
                title: 'Remove from Liked Albums',
                destructive: true,
                onTap: () => pick('unlike'),
              ),
          ]),
        ],
      );
    });
    if (!mounted || picked == null) return;
    final notifier = ref.read(libraryProvider.notifier);
    if (picked == 'remove_downloads') {
      await notifier.removeCollectionDownloads(albumTitle, isPlaylist: false);
      if (mounted) AnimatedToast.message('Downloads removed');
    } else if (picked == 'unlike' && likedAlbum != null) {
      notifier.toggleAlbumLike(likedAlbum, artistName);
      if (mounted) AnimatedToast.message('Removed from Liked Albums');
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: AudioCacheManager.cacheEpoch,
      builder: (context, _, __) => _buildContent(context),
    );
  }

  Widget _buildContent(BuildContext context) {
    final title = widget.title;
    final type = widget.type;
    final libState = ref.watch(libraryProvider);
    final themeColor = ref.watch(themeProvider);
    final cacheManager = AudioCacheManager();
    // Build a Set of cached song ids ONCE per build instead of linear-scanning
    // the "Cached" list with .any() for every row in the itemBuilder below.
    final Set<String> cachedIds =
        (libState.playlistSongs["Cached"] ?? const []).map((s) => s.id).toSet();
    final likedAlbumTitles = {
      for (final a in libState.likedAlbums)
        if (a.recordType != 'podcast') a.title,
    };
    List<dynamic> items = [];

    if (type == 'cached') {
      items = libState.playlistSongs["Cached"] ?? [];
    } else if (type == 'downloads') {
      items = libState.playlistSongs["Downloads"] ?? [];
    } else if (type == 'artist') {
      items = libState.subscribedArtists;
    } else if (type == 'album_liked') {
      items = libState.likedAlbums.where((a) => a.recordType != 'podcast').toList();
    } else if (type == 'album') {
      // Followed podcasts are stored in likedAlbums too (recordType 'podcast');
      // filter them out so this folder only lists albums, matching its count.
      final liked = libState.likedAlbums.where((a) => a.recordType != 'podcast').toList();
      final downloadedOnly = libState.allItems
          .where((i) =>
              i.category == LibraryCategory.album &&
              !i.isSystemFolder &&
              !likedAlbumTitles.contains(i.title))
          .toList();
      final allAlbums = <dynamic>[...liked, ...downloadedOnly];
      items = switch (_albumFilter) {
        _AlbumFilter.all => allAlbums,
        _AlbumFilter.liked => liked,
        _AlbumFilter.downloaded => allAlbums.where((entry) {
            final t = entry is Album ? entry.title : (entry as LibraryItem).title;
            return _hasAnyDownloadedTrack(t, libState, cacheManager);
          }).toList(),
      };
    } else if (type == 'podcast') {
      items = libState.likedAlbums.where((a) => a.recordType == 'podcast').toList();
    } else if (type == 'playlist_liked') {
      items = libState.likedPlaylists;
    }

    final showAlbumFilters = type == 'album';
    final isFollowingFolder = type == 'podcast' || type == 'artist';
    final totalUnfilteredCount = items.length;
    final q = _query.trim().toLowerCase();
    if (isFollowingFolder && q.isNotEmpty) {
      items = items.where((entry) {
        if (entry is Album) {
          return entry.title.toLowerCase().contains(q) ||
              entry.artist.toLowerCase().contains(q);
        }
        if (entry is Song) {
          return entry.title.toLowerCase().contains(q) ||
              entry.artist.toLowerCase().contains(q);
        }
        return true;
      }).toList();
    }
    final totalLikedCount = likedAlbumTitles.length;
    final totalDownloadedCount = showAlbumFilters
        ? {
            ...likedAlbumTitles,
            for (final i in libState.allItems)
              if (i.category == LibraryCategory.album && !i.isSystemFolder) i.title,
          }.where((t) => _hasAnyDownloadedTrack(t, libState, cacheManager)).length
        : 0;

    final tones = AccentTones.of(themeColor);

    void openFolderEntry(dynamic item) {
      if (type == 'artist') {
        final s = item as Song;
        AppNavigation.push(context, ArtistPage(artist: s),
            name: AppNavigation.artistTag(s));
      } else if ((type == 'album' || type == 'album_liked') && item is Album) {
        final album = item;
        String artistName = album.artist;
        if (artistName.isEmpty) {
          final match = libState.allItems
              .where((i) => i.title == album.title && i.subtitle.contains('•'))
              .toList();
          if (match.isNotEmpty) {
            artistName = match.first.subtitle.split('•').last.trim();
          }
        }
        AppNavigation.push(context,
            AlbumPage(album: album, artistName: artistName),
            name: AppNavigation.albumTag(album));
      } else if (type == 'podcast') {
        final album = item as Album;
        String artistName = album.artist;
        if (artistName.isEmpty) {
          final match = libState.allItems
              .where((i) =>
                  i.title == album.title &&
                  i.subtitle.startsWith('Podcast • '))
              .toList();
          if (match.isNotEmpty) {
            artistName = match.first.subtitle.substring('Podcast • '.length);
          }
        }
        final show = PodcastShow(
          collectionName: album.title,
          artistName: artistName,
          artworkUrl: album.image,
          feedUrl: album.id,
        );
        if (!ref.read(connectivityProvider).isOffline) {
          ref.invalidate(podcastEpisodesProvider(show));
        }
        openPodcastShow(context, show, ref.read(themeProvider));
      } else if (item is LibraryItem) {
        openLibraryItem(context, ref, item);
      } else if (item is Song) {
        ref.read(playerProvider.notifier)
            .playSong(item, source: 'Library', locationName: title);
      }
    }

    return DynamicBackground(child: Scaffold(
      // Transparent so the shared DynamicBackground shows through.
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        centerTitle: false,
        // Flow's top bar: the title at 22, regular weight.
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(title,
                  style: AuvyTokens.pageTitle,
                  overflow: TextOverflow.ellipsis),
            ),
            if (isFollowingFolder && totalUnfilteredCount > 0) ...[
              const SizedBox(width: 10),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                decoration: BoxDecoration(
                  color: themeColor.withOpacity(0.14),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '$totalUnfilteredCount',
                  style: TextStyle(
                    color: themeColor,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ],
        ),
        iconTheme: const IconThemeData(color: Colors.white),
        actions: [
          if (isFollowingFolder && totalUnfilteredCount > 0)
            IconButton(
              tooltip: _gridView ? 'Switch to list' : 'Switch to grid',
              icon: Icon(
                _gridView ? Icons.view_list_rounded : Icons.grid_view_rounded,
                color: Colors.white70,
                size: 22,
              ),
              onPressed: () {
                HapticService.selection();
                setState(() => _gridView = !_gridView);
              },
            ),
          if (type == 'cached' || type == 'downloads')
            IconButton(
              tooltip: 'Rescan folder',
              icon: const Icon(Icons.refresh_rounded, color: Colors.white70),
              onPressed: () {
                final notifier = ref.read(libraryProvider.notifier);
                if (type == 'cached') {
                  notifier.refreshCachedFolder();
                } else if (type == 'downloads') {
                  notifier.refreshDownloadsFolder();
                }
              },
            ),
        ],
      ),
      body: Column(
        children: [
          if (isFollowingFolder && (totalUnfilteredCount >= 5 || _query.isNotEmpty))
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
              // Back with text typed clears it first.
              child: SearchBackScope(
                active: _query.isNotEmpty,
                onClear: () {
                  _searchCtrl.clear();
                  setState(() => _query = '');
                },
                child: AuvySearchField(
                controller: _searchCtrl,
                hint: type == 'podcast' ? 'Filter podcasts' : 'Filter artists',
                onChanged: (v) => setState(() => _query = v),
                trailing: _query.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Clear filter',
                        icon: const Icon(Icons.close_rounded, color: Colors.white70, size: 18),
                        onPressed: () {
                          _searchCtrl.clear();
                          setState(() => _query = '');
                        },
                      ),
              ),
              ),
            ),
          if (showAlbumFilters)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
              child: Row(
                children: [
                  _FilterChip(
                    label: 'All',
                    isSelected: _albumFilter == _AlbumFilter.all,
                    onTap: () => setState(() => _albumFilter = _AlbumFilter.all),
                  ),
                  const SizedBox(width: 8),
                  _FilterChip(
                    label: totalLikedCount > 0 ? 'Liked ($totalLikedCount)' : 'Liked',
                    isSelected: _albumFilter == _AlbumFilter.liked,
                    onTap: () => setState(() => _albumFilter = _AlbumFilter.liked),
                  ),
                  const SizedBox(width: 8),
                  _FilterChip(
                    label: totalDownloadedCount > 0
                        ? 'Downloaded ($totalDownloadedCount)'
                        : 'Downloaded',
                    isSelected: _albumFilter == _AlbumFilter.downloaded,
                    onTap: () => setState(() => _albumFilter = _AlbumFilter.downloaded),
                  ),
                ],
              ),
            ),
          Expanded(
            child: items.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(32),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Container(
                            width: 76,
                            height: 76,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: AuvyTokens.raised,
                              borderRadius: BorderRadius.circular(22),
                              border: Border.all(color: tones.primary.withOpacity(0.16)),
                            ),
                            child: Icon(
                              q.isNotEmpty
                                  ? Icons.search_off_rounded
                                  : (type == 'podcast'
                                      ? Icons.podcasts_rounded
                                      : (type == 'artist'
                                          ? Icons.person_outline_rounded
                                          : Icons.folder_open_rounded)),
                              size: 36,
                              color: tones.primary.withOpacity(0.85),
                            ),
                          ),
                          const SizedBox(height: 14),
                          Text(
                            q.isNotEmpty
                                ? 'No matches for "$_query"'
                                : showAlbumFilters && _albumFilter == _AlbumFilter.downloaded
                                    ? "No downloaded albums yet"
                                    : (showAlbumFilters && _albumFilter == _AlbumFilter.liked
                                        ? "No liked albums yet"
                                        : (type == 'podcast'
                                            ? "No followed podcasts yet"
                                            : (type == 'artist'
                                                ? "No followed artists yet"
                                                : "Nothing here yet"))),
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w600,
                                fontSize: AuvyTokens.fontLg),
                          ),
                          if (isFollowingFolder && q.isEmpty) ...[
                            const SizedBox(height: 6),
                            Text(
                              type == 'podcast'
                                  ? 'Follow shows from Podcasts or Search to keep them here.'
                                  : 'Follow artists you love to see their releases and jump right in.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  color: Colors.white.withOpacity(0.58),
                                  fontSize: AuvyTokens.fontSm),
                            ),
                          ],
                        ],
                      ),
                    ),
                  )
                : (isFollowingFolder && _gridView)
                    ? GridView.builder(
                        physics: const BouncingScrollPhysics(),
                        padding: const EdgeInsets.fromLTRB(16, 6, 16, 140),
                        gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: type == 'artist' ? 168 : 200,
                          mainAxisSpacing: 14,
                          crossAxisSpacing: 14,
                          childAspectRatio: type == 'artist' ? 0.78 : 0.76,
                        ),
                        itemCount: items.length,
                        itemBuilder: (context, index) {
                          final entry = items[index];
                          final isArtist = type == 'artist';
                          final titleText = entry is Album
                              ? entry.title
                              : (entry is Song ? entry.title : '');
                          final rawImage = entry is Album
                              ? entry.image
                              : (entry is Song ? entry.image : '');
                          final subtitleText = entry is Album
                              ? (entry.artist.isNotEmpty ? entry.artist : 'Podcast')
                              : 'Artist';
                          final artworkPath = isArtist
                              ? (ref.watch(artistImageProvider(titleText)).valueOrNull
                                          ?.isNotEmpty ==
                                      true
                                  ? ref.watch(artistImageProvider(titleText)).value!
                                  : rawImage)
                              : rawImage;

                          return FlowRowSurface(
                            enabled: true,
                            radius: 18,
                            child: Material(
                              color: AuvyTokens.raised,
                              child: InkWell(
                                onTap: () {
                                  HapticService.light();
                                  openFolderEntry(entry);
                                },
                                child: Padding(
                                  padding: const EdgeInsets.all(10),
                                  child: Column(
                                    crossAxisAlignment: isArtist
                                        ? CrossAxisAlignment.center
                                        : CrossAxisAlignment.start,
                                    children: [
                                      Expanded(
                                        child: Center(
                                          child: AspectRatio(
                                            aspectRatio: 1,
                                            child: Container(
                                              decoration: BoxDecoration(
                                                shape: isArtist
                                                    ? BoxShape.circle
                                                    : BoxShape.rectangle,
                                                borderRadius: isArtist
                                                    ? null
                                                    : BorderRadius.circular(
                                                        ListeningPolicy.roundArtwork(14)),
                                                border: artworkPath.startsWith('assets/images/')
                                                    ? null
                                                    : Border.all(
                                                        color: Colors.white.withOpacity(0.07),
                                                      ),
                                              ),
                                              clipBehavior: Clip.antiAlias,
                                              child: AuvyImage(
                                                path: artworkPath,
                                                width: double.infinity,
                                                height: double.infinity,
                                                decodeWidth: 400,
                                                borderRadius: isArtist ? 200 : 14,
                                                fit: BoxFit.cover,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 10),
                                      Text(
                                        titleText,
                                        textAlign: isArtist
                                            ? TextAlign.center
                                            : TextAlign.start,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontWeight: FontWeight.w600,
                                          fontSize: 14,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        subtitleText,
                                        textAlign: isArtist
                                            ? TextAlign.center
                                            : TextAlign.start,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: Colors.white.withOpacity(0.56),
                                          fontSize: 11.5,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      )
                    : DesktopShell.rows(
                    context,
                    padding: const EdgeInsets.only(bottom: 120),
                    itemCount: items.length,
                    itemBuilder: (context, index) {
                      final item = items[index];
                      String imageUrl = '';
                      String titleText = '';
                      String subtitleText = '';
                      bool isDownloaded = false;
                      bool isCached = false;
                      bool isLikedEntry = false;

                      if (item is Song) {
                        imageUrl = item.image;
                        titleText = item.title;
                        subtitleText = item.artist;
                        isDownloaded = cacheManager.isExplicitlyDownloaded(item.id);
                        isCached = !isDownloaded && cachedIds.contains(item.id);
                      } else if (item is Album) {
                        imageUrl = item.image;
                        titleText = item.title;
                        isLikedEntry = type != 'podcast';
                        final kind = type == 'podcast' ? 'Podcast' : 'Album';
                        final allDl = _isAlbumDownloaded(item.title, libState, cacheManager);
                        final anyDl = allDl || _hasAnyDownloadedTrack(item.title, libState, cacheManager);
                        final allOff = allDl || _isAlbumCached(item.title, libState, cacheManager);
                        isDownloaded = allDl;
                        isCached = !allDl && (anyDl || allOff);
                        final statusTag = type == 'podcast'
                            ? null
                            : (allDl
                                ? 'Liked · Downloaded'
                                : (anyDl ? 'Liked · Partially downloaded' : 'Liked'));
                        subtitleText = [
                          if (item.artist.isNotEmpty) item.artist else kind,
                          if (statusTag != null) statusTag,
                        ].join(' • ');
                      } else if (item is LibraryItem) {
                        imageUrl = item.image;
                        titleText = item.title;
                        isLikedEntry = likedAlbumTitles.contains(item.title);
                        if (type == 'album' || item.category == LibraryCategory.album) {
                          final allDl = _isAlbumDownloaded(item.title, libState, cacheManager);
                          final anyDl = allDl || _hasAnyDownloadedTrack(item.title, libState, cacheManager);
                          final allOff = allDl || _isAlbumCached(item.title, libState, cacheManager);
                          isDownloaded = allDl;
                          isCached = !allDl && (anyDl || allOff);
                          final parts = item.subtitle.split('•').map((p) => p.trim()).toList();
                          final artistPart = parts.length >= 2 ? parts[1] : 'Album';
                          final dlLabel = allDl
                              ? 'Downloaded'
                              : (anyDl ? 'Partially downloaded' : null);
                          final statusTag = dlLabel != null
                              ? (isLikedEntry ? 'Liked · $dlLabel' : dlLabel)
                              : (isLikedEntry ? 'Liked' : 'Saved');
                          subtitleText = '$artistPart • $statusTag';
                        } else {
                          subtitleText = item.subtitle;
                        }
                      }

                      // Artists show their official channel picture once it resolves. The stored
                      // image (whatever was on screen when the artist was followed, often a track
                      // thumbnail) is shown until then. Lookups are memoised per name for the
                      // session (see artistImageProvider).
                      final String artworkPath = type == 'artist'
                          ? (ref.watch(artistImageProvider(titleText)).valueOrNull
                                  ?.isNotEmpty ==
                              true
                              ? ref.watch(artistImageProvider(titleText)).value!
                              : imageUrl)
                          : imageUrl;

                      final isAlbumEntry = (type == 'album' || type == 'album_liked') &&
                          (item is Album || item is LibraryItem);
                      final tile = HoldToOpen(
                        borderRadius: BorderRadius.circular(14),
                        ripple: false,
                        onHold: item is Song && type != 'artist'
                            ? () => ContentMenus.showSongMenu(context, item, ref)
                            : (isAlbumEntry
                                ? () {
                                    final likedAlbumObj = item is Album
                                        ? item
                                        : libState.likedAlbums
                                            .cast<Album?>()
                                            .firstWhere(
                                              (a) =>
                                                  a?.recordType != 'podcast' &&
                                                  a?.title == titleText,
                                              orElse: () => null,
                                            );
                                    final artist = item is Album
                                        ? item.artist
                                        : (subtitleText.split('•').first.trim());
                                    final hasDl = _hasAnyDownloadedTrack(
                                        titleText, libState, cacheManager);
                                    if (!hasDl && likedAlbumObj == null) return;
                                    _showAlbumRowMenu(
                                      context,
                                      albumTitle: titleText,
                                      artistName: artist,
                                      imageUrl: imageUrl,
                                      isLiked: likedAlbumObj != null,
                                      hasDownloads: hasDl,
                                      likedAlbum: likedAlbumObj,
                                    );
                                  }
                                : null),
                        child: ListTile(
                        leading: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            // Artists are circles (radius is half the 52px tile); other covers get
                            // rounded corners. AuvyImage scales the radius by the roundness setting.
                            AuvyImage(
                                path: artworkPath,
                                width: 52,
                                height: 52,
                                borderRadius: type == 'artist' ? 26 : 12),
                            if (isDownloaded || isCached)
                              Positioned(
                                right: -4,
                                bottom: -4,
                                child: Container(
                                  padding: const EdgeInsets.all(2),
                                  decoration: const BoxDecoration(
                                    color: Colors.black,
                                    shape: BoxShape.circle,
                                  ),
                                  child: Icon(
                                    isDownloaded ? Icons.check_circle : Icons.offline_bolt_rounded,
                                    color: isDownloaded ? Colors.greenAccent : Colors.blueGrey,
                                    size: 18,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        title: Text(titleText,
                            style: const TextStyle(
                                color: Colors.white, fontWeight: FontWeight.w600, fontSize: AuvyTokens.fontLg),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis),
                        subtitle: Text(subtitleText,
                            style: const TextStyle(
                                color: AuvyTokens.textSecondary, fontSize: AuvyTokens.fontMd),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis),
                        trailing: (type == 'album' || type == 'album_liked')
                            ? Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (isLikedEntry)
                                    Icon(
                                      Icons.favorite_rounded,
                                      size: 16,
                                      color: themeColor.withOpacity(0.9),
                                    ),
                                  if (isLikedEntry && isDownloaded)
                                    const SizedBox(width: 6),
                                  if (isDownloaded)
                                    const Icon(
                                      Icons.download_done_rounded,
                                      size: 18,
                                      color: Colors.greenAccent,
                                    ),
                                ],
                              )
                            : (isFollowingFolder
                                ? Icon(Icons.chevron_right_rounded,
                                    color: Colors.white.withOpacity(0.35), size: 20)
                                : null),
                        onTap: () => openFolderEntry(item),
                        // The hold lives on HoldToOpen above, so the visual and the
                        // action share one clock.
                      ));

                      if (isFollowingFolder) {
                        return Padding(
                          padding: const EdgeInsets.fromLTRB(14, 3, 14, 3),
                          child: FlowRowSurface(
                            enabled: true,
                            radius: 14,
                            child: Material(
                              color: AuvyTokens.raised,
                              child: tile,
                            ),
                          ),
                        );
                      }
                      return tile;
                    },
                  ),
          ),
        ],
      ),
    ));
  }
}

class _SwipeableLibraryTile extends ConsumerWidget {
  final LibraryItem item;
  final String suffix;
  final bool isSavedPlaylist;
  final VoidCallback onTap;
  final VoidCallback onPin;
  final Function(Offset) onDelete;

  // No `key`: the reorderable wrapper at the call site carries it, so one here
  // would never be given a value.
  //
  // No `index` either. It was passed in and never read — the row identifies
  // itself by title (the swipe tile's own id), and taking a position it does
  // not use is what invites a position back into the key.
  const _SwipeableLibraryTile({
    required this.item,
    required this.suffix,
    this.isSavedPlaylist = false,
    required this.onTap,
    required this.onPin,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeColor = ref.watch(themeProvider);
    final iconSuffix = themedArtSuffix(themeColor);
    final themedIconPath = _getThemedIcon(item.image, item.title, iconSuffix);

    return Material(
      color: Colors.transparent,
      child: SwipeActionTile(
        swipeId: item.title,
        onTap: onTap,
        enableTapShrink: true,
        // Swipe actions: the left pill pins/unpins, the right pill removes.
        //
        // Library rows are playlists, albums and folders rather than tracks, so the
        // queue action never applies here and the left side is free for pin. Remove
        // is red and labelled; system folders pass null to disable it.
        leftAction: SwipeAction(
          icon: item.isPinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
          label: item.isPinned ? "UNPIN" : "PIN",
          color: themeColor,
          onTap: (pos) => onPin(),
        ),
        // System folders can't be removed — a null action locks that side.
        rightAction: item.isSystemFolder
            ? null
            : SwipeAction(
                icon: Icons.delete_outline_rounded,
                label: "Remove",
                color: Colors.redAccent,
                onTap: (pos) => onDelete(pos),
              ),
        child: Container(
          color: Colors.transparent,
          child: ListTile(
            contentPadding: EdgeInsets.symmetric(
                horizontal: 16, vertical: densityNow.rowVerticalPadding),
            leading: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Auvy's own folders and mixes (their picture is one of the
                // app's) as a round icon, after Flow's library rows; the
                // user's playlists and albums keep their covers.
                if (item.image.startsWith('assets/'))
                  Container(
                    width: densityNow.artwork(54),
                    height: densityNow.artwork(54),
                    decoration: const BoxDecoration(
                        color: AuvyTokens.raised, shape: BoxShape.circle),
                    child: Icon(_folderIcon(item.title),
                        color: AuvyTokens.textPrimary, size: 24),
                  )
                else
                  AuvyImage(
                      path: themedIconPath,
                      width: densityNow.artwork(54),
                      height: densityNow.artwork(54),
                      borderRadius: item.isCircle ? (densityNow.artwork(54) / 2) : 14),
              ],
            ),
            // Holding a row still drags it (the reorderable wrapper at the
            // call site); the chevron says a tap opens it.
            trailing: withSwipeHover(Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isSavedPlaylist) ...[
                  Icon(Icons.bookmark_rounded,
                      color: themeColor.withOpacity(0.85), size: 17),
                  const SizedBox(width: 4),
                ],
                Icon(Icons.chevron_right_rounded,
                    color: Colors.white.withOpacity(0.55), size: 24),
              ],
            )),
            title: Row(
              children: [
                if (item.isPinned) ...[
                  Icon(Icons.push_pin_rounded, color: themeColor.withOpacity(0.85), size: 12),
                  const SizedBox(width: 6),
                ],
                Expanded(
                  child: Text(
                    item.title,
                    style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w500,
                        fontSize: AuvyTokens.fontLg),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                      isSavedPlaylist && !item.subtitle.toLowerCase().contains('saved')
                          ? '${item.subtitle} • Saved'
                          : item.subtitle,
                      style: TextStyle(
                          color: Colors.white.withOpacity(0.66),
                          fontSize: AuvyTokens.fontSm),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                ),

                // The per-item progress bar
                Consumer(builder: (context, ref, _) {
                  final progress = ref.watch(libraryProvider.select(
                    (s) => s.downloadProgressMap[item.title] ?? 0.0
                  ));

                  if (progress <= 0 || progress >= 1.0) return const SizedBox.shrink();

                  return Padding(
                    padding: const EdgeInsets.only(top: 8.0),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(2),
                      child: LinearProgressIndicator(
                        value: progress,
                        minHeight: 3,
                        backgroundColor: Colors.white10,
                        color: themeColor,
                      ),
                    ),
                  );
                }),
              ],
            ),
          ),
        ),
      ),
    );
  }
}



class _FilterChip extends StatelessWidget {
  final String label; final bool isSelected; final VoidCallback onTap;
  const _FilterChip({required this.label, required this.isSelected, required this.onTap});

  @override
  Widget build(BuildContext context) =>
      AuvyPill(label: label, selected: isSelected, onTap: onTap);
}

/// The header over one run of the library. See [LibraryZone] for what each
/// holds; the names say it plainly rather than one "RECENTS" over all three.
/// The user's own run is named by how it is sorted (see [SortOption]).
String _zoneLabel(LibraryZone z, SortOption sort) => switch (z) {
      LibraryZone.pinned => 'Pinned',
      LibraryZone.folders => 'Your content',
      LibraryZone.recent => _sortLabel(sort),
    };

String _sortLabel(SortOption sort) => switch (sort) {
      SortOption.dateAdded => 'Recently added',
      SortOption.recentlyPlayed => 'Recently played',
      SortOption.name => 'A to Z',
      SortOption.songCount => 'Most songs',
      SortOption.custom => 'Your order',
    };

TextStyle get _zoneStyle => AuvyTokens.sectionLabel;

/// A run's header. The user's own run's header is also its sort control: the
/// label says the order, the arrows say it can change.
Widget _zoneTitle(LibraryZone z,
    {required SortOption sort, VoidCallback? onSort, bool large = false}) {
  // [large]: a phone's header, a plain title as Flow's library has.
  final label = Text(_zoneLabel(z, sort),
      style: large
          ? const TextStyle(
              color: AuvyTokens.textPrimary,
              fontSize: AuvyTokens.fontLg,
              fontWeight: FontWeight.w500)
          : _zoneStyle);
  if (z != LibraryZone.recent || onSort == null) {
    return Semantics(header: true, child: label);
  }
  return Semantics(
    header: true,
    button: true,
    label: 'Sorted by ${_zoneLabel(z, sort).toLowerCase()}. Change the order',
    excludeSemantics: true,
    child: GestureDetector(
      onTap: () {
        HapticService.selection();
        onSort();
      },
      behavior: HitTestBehavior.opaque,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            label,
            const SizedBox(width: 4),
            Icon(Icons.swap_vert_rounded,
                size: 14, color: Colors.white.withOpacity(0.66)),
          ],
        ),
      ),
    ),
  );
}

/// A later run's header, in the list itself. Lined up with the first one,
/// which sits in the row above the list next to the view toggle.
Widget _zoneHeader(LibraryZone z,
        {required SortOption sort, VoidCallback? onSort, bool large = false}) =>
    SliverToBoxAdapter(
      child: Padding(
        padding: EdgeInsets.fromLTRB(18, large ? 22 : 14, 16, 8),
        child: Align(
          alignment: Alignment.centerLeft,
          child: _zoneTitle(z, sort: sort, onSort: onSort, large: large),
        ),
      ),
    );

/// The orders the user's own playlists and albums can take, as the sort sheet
/// offers them. See [SortOption].
const List<(SortOption, String, String, IconData)> _sortChoices = [
  (SortOption.dateAdded, 'Recently added', 'Newest first', Icons.schedule_rounded),
  (SortOption.recentlyPlayed, 'Recently played', 'What you played lately comes first',
      Icons.history_rounded),
  (SortOption.name, 'A to Z', 'By name', Icons.sort_by_alpha_rounded),
  (SortOption.songCount, 'Most songs', 'Biggest first', Icons.queue_music_rounded),
  (SortOption.custom, 'Your order', 'As you arrange them: hold a row and drag it',
      Icons.drag_indicator_rounded),
];

/// Per-row widget keys for one zone of the library, in list or block mode.
///
/// Keys must not include the row's position: if they did, every row shifted
/// by a drop would get a new key, and Flutter would rebuild it instead of
/// moving it (killing the move animation and flashing the list).
///
/// Keyed on zone + category + title, which is how a library entry is
/// identified elsewhere. A numeric suffix is added only when two entries
/// genuinely share a category and title, since duplicate keys are an error.
List<String> _libraryRowKeys(String zone, List<LibraryItem> items) {
  final seen = <String, int>{};
  final keys = <String>[];
  for (final item in items) {
    final base = '${zone}_${item.category.name}_${item.title}';
    final n = seen.update(base, (v) => v + 1, ifAbsent: () => 0);
    keys.add(n == 0 ? base : '$base#$n');
  }
  return keys;
}

/// One zone of the block-mode grid (see [LibraryZone]), with long-press drag
/// reordering and a per-tile pin button. See the note at the call site.
Widget _gridSection({
  required BuildContext context,
  required WidgetRef ref,
  required List<LibraryItem> items,
  required String suffix,
  required LibraryZone zone,
  required dynamic notifier,
  Set<String> savedPlaylistTitles = const {},
  bool allowReorder = true,
  // Passed in rather than called directly: _handleItemTap is a State method and
  // this builder is top-level, so the tap has to arrive as a callback.
  required void Function(LibraryItem) onTapItem,
}) {
  // Tiles are keyed by identity, and the reverse map lets the sliver find a
  // tile by key, so a reorder moves tiles instead of rebuilding every tile
  // after the drop point (and re-running their cover lookups).
  final keys = _libraryRowKeys(zone.name, items);
  final slotOfKey = <String, int>{
    for (var i = 0; i < keys.length; i++) keys[i]: i,
  };
  return SliverPadding(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
    sliver: SliverGrid(
      // As many across as fit at a card's size: two on a phone, a row of
      // them on a wide window, rather than two stretched across it.
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 220,
        childAspectRatio: 0.75,
        crossAxisSpacing: 16,
        mainAxisSpacing: 16,
      ),
      delegate: SliverChildBuilderDelegate(
        childCount: items.length,
        findChildIndexCallback: (key) =>
            slotOfKey[(key as ValueKey<String>).value],
        (context, index) {
          final item = items[index];
          final isSavedPlaylist = !item.isSystemFolder &&
              item.category == LibraryCategory.playlist &&
              savedPlaylistTitles.contains(item.title);
          final tile = GestureDetector(
            onTap: () => onTapItem(item),
            child: _LibraryGridItem(
              item: item,
              suffix: suffix,
              isSavedPlaylist: isSavedPlaylist,
              // Still no PIN on a system folder — Liked Songs, Downloads, Cached
              // and My Top 50 are structural, and the list mode locks their swipe
              // side for the same reason.
              onPin: item.isSystemFolder ? null : () => notifier.togglePin(item),
            ),
          );
          if (!allowReorder) {
            return KeyedSubtree(key: ValueKey(keys[index]), child: tile);
          }
          // System folders can be dragged and accept drops too: they can't be pinned,
          // but they can be reordered, the same as in list mode. reorderLibraryItems
          // only permutes `allItems`, so nothing downstream special-cases them.

          // DragTarget accepts the index being dragged and hands both to the
          // same reorder call list mode uses.
          return DragTarget<int>(
            key: ValueKey(keys[index]),
            onWillAcceptWithDetails: (d) => d.data != index,
            onAcceptWithDetails: (d) {
              HapticService.light();
              notifier.reorderLibraryItems(
                zone: zone,
                oldIndex: d.data,
                // SliverReorderableList's contract: a forward move lands one
                // past the target, because the dragged item is removed first.
                newIndex: d.data < index ? index + 1 : index,
              );
            },
            builder: (context, candidate, rejected) {
              final hovering = candidate.isNotEmpty;
              return AnimatedContainer(
                duration: const Duration(milliseconds: 140),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(32),
                  border: Border.all(
                    color: hovering
                        ? ref.read(themeProvider)
                        : Colors.transparent,
                    width: 2,
                  ),
                ),
                // A phone: hold, then drag. A computer: a plain mouse drag,
                // since holding still before dragging isn't how a mouse works.
                child: _GridDrag(
                  index: index,
                  // Half-size ghost so the grid underneath stays readable while
                  // aiming — a full-size one covers the drop target.
                  feedback: Opacity(
                    opacity: 0.85,
                    child: SizedBox(
                      width: 130,
                      height: 175,
                      child: _LibraryGridItem(item: item, suffix: suffix),
                    ),
                  ),
                  child: tile,
                ),
              );
            },
          );
        },
      ),
    ),
  );
}

class _LibraryGridItem extends ConsumerWidget {
  final LibraryItem item;
  final String suffix;
  final bool isSavedPlaylist;

  /// Pin toggle. Null on system folders and on the drag ghost, which needs no
  /// controls. Block mode has no swipe to offer, so pinning needs a real target.
  final VoidCallback? onPin;
  const _LibraryGridItem({
    required this.item,
    required this.suffix,
    this.isSavedPlaylist = false,
    this.onPin,
  });
  
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeColor = ref.watch(themeProvider);
    
    // Only fall back to album-track cover art for albums or items without their
    // own cover, so a custom playlist cover isn't overridden by a same-named album.
    final String? localArt = (item.category == LibraryCategory.album || item.image.isEmpty)
        ? AudioCacheManager().getAlbumCoverArt(item.title)
        : null;
    
    // Resolve path: Local Art > Themed Icon > Original Item Image
    final String displayPath = localArt ?? _getThemedIcon(item.image, item.title, suffix);

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
          child: StreamexTiltCard(
            borderRadius: BorderRadius.circular(32),
            maxTiltDeg: 12.0,
            hoverScale: 1.035,
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(32),
                color: Colors.white.withOpacity(0.05),
              ),
              child: Stack(
                children: [
                  Positioned.fill(
                    // double.infinity is not FINITE, so _decodeDim returns null and this
                    // decoded at full source size. 720 matches the ladder cap.
                    child: AuvyImage(path: displayPath, width: double.infinity, decodeWidth: 720, borderRadius: 32, fit: BoxFit.cover),
                  ),
                  // Pin toggle, top-right — MUST sit AFTER the artwork so it is
                  // visible and receives taps in Grid mode and on Desktop.
                  if (onPin != null)
                    Positioned(
                      top: 8,
                      right: 8,
                      child: Material(
                        color: Colors.black.withOpacity(0.55),
                        shape: const CircleBorder(),
                        child: Semantics(
                          label: item.isPinned ? 'Unpin' : 'Pin',
                          button: true,
                          child: InkWell(
                            customBorder: const CircleBorder(),
                            onTap: () {
                              HapticService.selection();
                              onPin!();
                            },
                            child: Padding(
                              padding: const EdgeInsets.all(8),
                              child: Icon(
                                item.isPinned
                                    ? Icons.push_pin_rounded
                                    : Icons.push_pin_outlined,
                                size: 15,
                                color: item.isPinned ? themeColor : Colors.white70,
                              ),
                            ),
                          ),
                        ),
                      ),
                    )
                  else if (item.isPinned)
                    Positioned(
                      top: 10,
                      right: 10,
                      child: Container(
                        padding: const EdgeInsets.all(4),
                        decoration: const BoxDecoration(color: Colors.black54, shape: BoxShape.circle),
                        child: Icon(Icons.push_pin_rounded, color: themeColor, size: 12),
                      ),
                    ),
                  if (isSavedPlaylist)
                    Positioned(
                      bottom: 10,
                      right: 10,
                      child: Container(
                        padding: const EdgeInsets.all(5),
                        decoration: const BoxDecoration(color: Colors.black54, shape: BoxShape.circle),
                        child: Icon(Icons.bookmark_rounded, color: themeColor, size: 14),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(item.title,
            style: const TextStyle(
                color: Colors.white, fontWeight: FontWeight.w600, fontSize: AuvyTokens.fontMd),
            maxLines: 1,
            overflow: TextOverflow.ellipsis),
        const SizedBox(height: 2),
        Text(
            isSavedPlaylist && !item.subtitle.toLowerCase().contains('saved')
                ? '${item.subtitle} • Saved'
                : item.subtitle,
            style: TextStyle(color: Colors.white.withOpacity(0.66), fontSize: AuvyTokens.fontXs),
            maxLines: 1,
            overflow: TextOverflow.ellipsis)
      ]);
  }
}

/// [tiles] across a wide window: Flow's tonal cards, as many as fit (about
/// 380 each), each as tall as its own content needs.
/// With [onMove], a tile dragged onto another moves to its place.
Widget _tileGrid(List<Widget> tiles, {void Function(int from, int to)? onMove}) => SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      sliver: SliverToBoxAdapter(
        child: LayoutBuilder(builder: (context, box) {
          const gap = 8.0;
          final cols = (box.maxWidth / 380).floor().clamp(1, 4);
          final w = (box.maxWidth - gap * (cols - 1)) / cols;
          return Wrap(
            spacing: gap,
            runSpacing: gap,
            children: [
              for (final (i, t) in tiles.indexed)
                SizedBox(
                  width: w,
                  child: Consumer(builder: (context, ref, _) {
                    final scheme = AccentTones.of(ref.watch(themeProvider)).scheme;
                    Widget card(bool target) => StreamexTiltCard(
                          borderRadius: BorderRadius.circular(16),
                          maxTiltDeg: 5.0,
                          hoverScale: 1.016,
                          restBorderAlpha: 0.0,
                          showRestShadow: false,
                          child: Material(
                            color: target ? scheme.secondaryContainer : scheme.surfaceContainer,
                            borderRadius: BorderRadius.circular(16),
                            clipBehavior: Clip.antiAlias,
                            child: t,
                          ),
                        );
                    if (onMove == null) return card(false);
                    return DragTarget<int>(
                      onWillAcceptWithDetails: (d) => d.data != i,
                      onAcceptWithDetails: (d) => onMove(d.data, i),
                      builder: (context, candidate, _) => Draggable<int>(
                        data: i,
                        feedback: SizedBox(width: w, child: Opacity(opacity: 0.85, child: card(false))),
                        childWhenDragging: Opacity(opacity: 0.3, child: card(false)),
                        child: card(candidate.isNotEmpty),
                      ),
                    );
                  }),
                ),
            ],
          );
        }),
      ),
    );

/// The Tools rows: a list on a phone, tiles across a computer's window.
Widget _toolsList(BuildContext context, List<Widget> rows) => DesktopShell.computer(context)
    ? _tileGrid(rows)
    : SliverList(delegate: SliverChildListDelegate(rows));

/// A grid tile that can be dragged to a new place: after a hold on a phone,
/// at once with a mouse on a computer.
class _GridDrag extends StatelessWidget {
  const _GridDrag({required this.index, required this.feedback, required this.child});
  final int index;
  final Widget feedback;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final dragging = Opacity(opacity: 0.25, child: child);
    if (DesktopShell.computer(context)) {
      return Draggable<int>(
        data: index,
        feedback: feedback,
        childWhenDragging: dragging,
        child: MouseRegion(cursor: SystemMouseCursors.grab, child: child),
      );
    }
    return LongPressDraggable<int>(
      data: index,
      onDragStarted: HapticService.medium,
      feedback: feedback,
      childWhenDragging: dragging,
      child: child,
    );
  }
}
