import 'package:auvy/services/listening_policy.dart';
import 'package:auvy/presentation/desktop/desktop_wide.dart';
import 'package:auvy/presentation/widgets/flow_motion.dart';
import 'package:auvy/providers/view_count_provider.dart';
import 'package:flutter/material.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:auvy/presentation/widgets/flow_row_surface.dart';
import 'package:auvy/presentation/widgets/now_playing_row.dart';
import 'package:auvy/presentation/widgets/add_to_playlist_sheet.dart';
import 'package:auvy/presentation/widgets/dynamic_background.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/presentation/widgets/swipe_action_tile.dart';
import 'package:auvy/data/artist_model.dart';
import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/presentation/widgets/explicit_badge.dart';
import 'package:auvy/providers/artist_provider.dart';
import 'package:auvy/providers/library_provider.dart';
import 'package:auvy/logic/audio_cache_manager.dart';
import 'package:auvy/core/app_navigation.dart';
import 'package:auvy/providers/player_provider.dart';
import 'package:auvy/presentation/pages/album_page.dart'; 
import 'package:auvy/services/haptic_service.dart';
import 'package:auvy/presentation/widgets/content_menus.dart';
import 'package:auvy/services/artist_info_service.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/providers/conform_provider.dart';
import 'package:auvy/presentation/widgets/auvy_image.dart';
import 'package:auvy/presentation/widgets/track_download_overlay.dart'; 
import 'package:auvy/presentation/widgets/animated_toast.dart';
import 'package:auvy/presentation/widgets/share_postcard.dart';
import 'package:auvy/presentation/pages/playlist_page.dart';
import 'package:auvy/presentation/widgets/fullscreen_artwork.dart';
import 'package:auvy/presentation/widgets/page_skeletons.dart';
import 'package:auvy/providers/density_provider.dart';
import 'package:auvy/presentation/desktop/desktop_hover.dart';
import 'package:auvy/presentation/desktop/desktop_shell.dart';
import 'package:auvy/presentation/desktop/desktop_tokens.dart';

class ArtistPage extends ConsumerWidget with DesktopWidePage {
  final Song artist;
  const ArtistPage({super.key, required this.artist});

  void _shareArtist(BuildContext context, WidgetRef ref) {
    final themeColor = ref.read(themeProvider);
    // The `artist` Song this page was opened with often carries an EMPTY or stale
    // image (e.g. an artist row tapped from search). The page header shows the
    // RESOLVED profile picture from the artist provider (`data.image`) — the
    // postcard must use that same resolved art/name, or it renders the empty
    // placeholder. Fall back to the passed-in values when the fetch hasn't
    // landed yet.
    final data = ref.read(artistProvider(artist.artistPageKey)).valueOrNull;
    final resolvedImage =
        (data?.image.isNotEmpty ?? false) ? data!.image : artist.image;
    final resolvedName =
        (data?.name.isNotEmpty ?? false) ? data!.name : artist.title;
    final shareArtist =
        artist.copyWith(image: resolvedImage, title: resolvedName);
    showSharePostcardDialog(context, shareArtist, themeColor,
        kind: PostcardKind.artist);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The portrait, resolved once, in order of trust: the YouTube Music channel
    // header (the picture on the artist's own page), then Deezer's artist portrait (a
    // music-only catalogue), then nothing (AuvyImage draws a placeholder). Not
    // `resolvedImage`, which falls back to track artwork.
    //
    // The Deezer fallback only runs after the YouTube fetch has settled with nothing,
    // so it's requested at most once, under a stable name key. Shared by the header
    // tile and the full-screen viewer, so the enlarged picture is the one shown.
    final headerAsync = ref.watch(artistProvider(artist.artistPageKey));
    final headerData = headerAsync.valueOrNull;
    final ytPortrait = headerData?.image ?? '';

    var portrait = ytPortrait;
    // True while nothing can be drawn yet. Drives a shimmer circle rather than
    // AuvyImage's static placeholder, so the header does not show a grey
    // silhouette and then swap.
    var portraitPending = false;
    if (ytPortrait.isEmpty) {
      if (headerAsync.isLoading) {
        portraitPending = true;
      } else {
        final fallback = ref.watch(
            artistPortraitProvider(headerData?.name ?? artist.title));
        portrait = fallback.valueOrNull ?? '';
        portraitPending = fallback.isLoading;
      }
    }
    // 1. Optimized Provider Usage
    final artistDataAsync = ref.watch(artistProvider(artist.artistPageKey));
    final themeColor = ref.watch(themeProvider);
    final data = artistDataAsync.valueOrNull;
    final resolvedName = data?.name;
    final isSubscribed = ref.watch(libraryProvider.select((s) =>
        s.subscribedArtists.any((a) =>
            (artist.id.isNotEmpty && a.id == artist.id) ||
            a.title == artist.title ||
            (resolvedName != null && a.title == resolvedName))));

    // In the computer layout the header reads left to right, as Cider's and
    // the album page's do: the portrait, then the name large beside it.
    // This artist's radio is playing: the play button stops it.
    final radioName = data?.name ?? artist.title;
    final radioOn = ref.watch(playerProvider.select(
        (s) => s.contextType == 'artist_radio' && s.contextTitle == '$radioName radio'));

    // The round portrait, shared by the phone's centred header and the
    // computer layout's header (portrait beside the name).

    // A phone's header, after Flow's artist page: the portrait across the
    // whole width with rounded lower corners, and the name large beneath it.
    // The page's width; a phone's portrait is nearly square to it. On a
    // computer the page is wide, and a square would fill the window (every
    // click on the page opened the portrait), so it is a banner there.
    final double pageWidth = MediaQuery.sizeOf(context).width;
    final double heroHeight =
        DesktopShell.computer(context) ? 340 : pageWidth * 0.92;
    final Widget heroImage = ClipRRect(
      borderRadius: const BorderRadius.vertical(bottom: Radius.circular(28)),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          HapticService.light();
          showFullScreenArtwork(context,
              path: portrait, caption: headerData?.name ?? artist.title);
        },
        child: portraitPending
            ? Shimmer(child: ShimmerBox(width: pageWidth, height: heroHeight))
            : AuvyImage(
                path: portrait,
                width: pageWidth,
                height: heroHeight,
                fit: BoxFit.cover,
              ),
      ),
    );

    return DynamicBackground(child: Scaffold(
      backgroundColor: Colors.transparent, 
      body: Stack(
        children: [
          CustomScrollView(
            slivers: [
              // Artist header: a circular portrait with a themed glow over the ambient
              // backdrop. The name collapses into the pinned bar on scroll.
              SliverAppBar(
                // The page's own colour: the rows scrolling under the pinned bar
                  // never show through it.
                  backgroundColor: FlowMotion.background(ref),
                  surfaceTintColor: Colors.transparent,
                  scrolledUnderElevation: 0,
                pinned: true,
                // In the computer layout, the portrait (164), its padding (22) and
                // the toolbar above it, with no empty band between them.
                expandedHeight: heroHeight + 64 - MediaQuery.paddingOf(context).top,
                leading: IconButton(
                  tooltip: 'Back',
                  icon: const Icon(Icons.arrow_back_ios_new_rounded, color: Colors.white, size: 20),
                  onPressed: () => Navigator.of(context).pop(),
                ),
                actions: [
                  IconButton(
                      tooltip: 'Share artist',
                      icon: const Icon(Icons.ios_share_rounded, color: Colors.white, size: 20),
                      onPressed: () => _shareArtist(context, ref)),
                ],
                flexibleSpace: FlexibleSpaceBar(
                  centerTitle: false,
                  titlePadding: const EdgeInsets.only(left: 20, right: 20, bottom: 14),
                  expandedTitleScale: 1.8,
                  // On a phone the name sits at the page's edge under the
                  // portrait and moves in beside the back button as the bar
                  // collapses.
                  title: Builder(builder: (context) {
                    final bar = context
                        .dependOnInheritedWidgetOfExactType<FlexibleSpaceBarSettings>();
                    final range = bar == null ? 0.0 : bar.maxExtent - bar.minExtent;
                    final t = range <= 0
                        ? 1.0
                        : ((bar!.currentExtent - bar.minExtent) / range).clamp(0.0, 1.0);
                    return Padding(
                      padding: EdgeInsets.only(left: 36 * (1 - t)),
                      child: Text(
                        data?.name ?? artist.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                            fontSize: AuvyTokens.fontXl),
                      ),
                    );
                  }),
                  background: Stack(
                    fit: StackFit.expand,
                    children: [
                      DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: RadialGradient(
                            center: const Alignment(0, -0.55),
                            radius: 1.1,
                            colors: [themeColor.withValues(alpha: AuvyTokens.headerWash), Colors.transparent],
                          ),
                        ),
                      ),
                      Positioned(top: 0, left: 0, right: 0, height: heroHeight, child: heroImage),
                      // Subtle dark top scrim so status bar & Back/Share icons stay legible
                      // over bright artist portraits.
                      Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        height: MediaQuery.paddingOf(context).top + 72,
                        child: IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  Colors.black.withValues(alpha: 0.55),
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
              ),

            // ACTION BAR (Instant)
            // On desktop, keep Shuffle play + Follow together on the left side
            // rather than centering them; phones keep Flow's Follow-left /
            // Shuffle-right layout.
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
                child: _artistActions(
                  DesktopShell.computer(context),
                  data?.subscriberCount ?? '',
                  [
                    // Primary action: start a radio of this artist alone, and
                    // stop it while it plays.
                    Expanded(
                      child: StreamexTiltCard(
                        borderRadius: BorderRadius.circular(23),
                        maxTiltDeg: 5,
                        hoverScale: 1.03,
                        restBorderAlpha: 0.0,
                        hoverBorderAlpha: 0.24,
                        showRestShadow: false,
                        child: GestureDetector(
                          onTap: () {
                            if (radioOn) {
                              HapticService.medium();
                              ref.read(playerProvider.notifier).stopArtistRadio();
                              return;
                            }
                            if (data != null && data.topTracks.isNotEmpty) {
                              HapticService.medium();
                              // Seed with the artist's top songs shuffled, as an
                              // artist radio (contextType 'artist_radio'): autoplay
                              // then adds more of this artist's songs and only
                              // theirs (PlayerNotifier._artistRadioPicks).
                              final pool = data.topTracks.toList()..shuffle();
                              ref.read(playerProvider.notifier).playSong(
                                pool.first,
                                newQueue: pool,
                                unshuffledQueue: data.topTracks,
                                replaceContext: true,
                                shuffleOverride: true,
                                source: 'Artist radio',
                                contextType: 'artist_radio',
                                contextTitle: '${data.name} radio',
                                contextId: artist.id,
                                locationName: '${data.name} radio',
                              );
                            }
                          },
                          child: Container(
                            height: 46,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: themeColor,
                              borderRadius: BorderRadius.circular(23),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(radioOn ? Icons.stop_rounded : Icons.shuffle_rounded,
                                    color: Colors.black, size: 18),
                                const SizedBox(width: 8),
                                Text(radioOn ? 'Stop radio' : 'Shuffle play',
                                    style: const TextStyle(color: Colors.black, fontWeight: FontWeight.w600, fontSize: AuvyTokens.fontMd)),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    StreamexTiltCard(
                      borderRadius: BorderRadius.circular(23),
                      maxTiltDeg: 5,
                      hoverScale: 1.03,
                      restBorderAlpha: 0.0,
                      hoverBorderAlpha: 0.28,
                      showRestShadow: false,
                      child: GestureDetector(
                        onTap: () {
                          HapticService.selection();
                          ref.read(libraryProvider.notifier).toggleArtistSubscription(
                              data?.name ?? artist.title, data?.image ?? artist.image, artist.id);
                        },
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 220),
                          height: 46,
                          padding: const EdgeInsets.symmetric(horizontal: 18),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: isSubscribed ? Colors.white.withOpacity(0.10) : Colors.transparent,
                            borderRadius: BorderRadius.circular(23),
                            border: Border.all(color: Colors.white.withOpacity(isSubscribed ? 0.10 : 0.30), width: 1.2),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(isSubscribed ? Icons.check_rounded : Icons.person_add_alt_1_rounded,
                                  color: Colors.white, size: 16),
                              const SizedBox(width: 8),
                              Text(isSubscribed ? "Following" : "Follow",
                                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: AuvyTokens.fontSm)),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // DYNAMIC CONTENT (Appears when ready)
            //
            // Shaped like the body that is coming — a shelf of releases over the
            // top tracks — rather than a spinner. Opening an artist from the
            // player is a cold fetch every time, so this is the state a first
            // visit actually spends its first second in.
            if (artistDataAsync.isLoading && data == null)
              const ArtistBodySkeleton(),

            // Error state with a retry button, rather than an empty page.
            if (artistDataAsync.hasError && data == null)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(40, 60, 40, 20),
                  child: Column(
                    children: [
                      const Icon(Icons.cloud_off_rounded, color: Colors.white24, size: 42),
                      const SizedBox(height: 14),
                      const Text("Couldn't load this artist",
                          style: TextStyle(color: Colors.white70, fontSize: AuvyTokens.fontLg, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 16),
                      OutlinedButton(
                        onPressed: () => ref.invalidate(artistProvider(artist.artistPageKey)),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white,
                          side: BorderSide(color: Colors.white.withOpacity(0.25)),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                        ),
                        child: const Text("Retry", style: TextStyle(fontSize: AuvyTokens.fontSm, fontWeight: FontWeight.w600)),
                      ),
                    ],
                  ),
                ),
              ),

            if (data != null) ...[
              // Who this is, before what they made: the about card sits under the header, kept
              // short (two lines, tap to expand) so it doesn't push the music below the fold.
              // Falls back to a Wikipedia summary when YouTube has no blurb, and hides only when
              // neither has anything.
              SliverToBoxAdapter(
                child: _ArtistBioCard(
                  artistName: data.name,
                  description: data.description,
                  subscriberCount: data.subscriberCount,
                  themeColor: themeColor,
                ),
              ),

              // 0. LATEST RELEASE (a phone, as YouTube Music and Flow show it):
              // the newer of the newest album and the newest single.
              if (_latestRelease(data) != null) ...[
                _buildSectionHeader(context, "Latest release", null),
                SliverToBoxAdapter(child: _latestReleaseCard(context, _latestRelease(data)!, data.name, themeColor)),
              ],

              // 1. TOP SONGS
              if (data.topTracks.isNotEmpty) ...[
              _buildSectionHeader(context, "Popular", null),
              SliverList(
                delegate: SliverChildBuilderDelegate(
                  (context, index) {
                    final song = data.topTracks[index];
                    
                    // No per-tile entry animation (see album_page.dart): in a lazy list it would
                    // replay whenever a row scrolled back into view.
                    return _SwipeableArtistSongTile(
                        song: song,
                        rank: index + 1,
                        onTap: () => ref.read(playerProvider.notifier).playSong(
                          song,
                          // The artist's remaining top tracks queue up after the tapped one, before any
                          // recommendations.
                          newQueue: data.topTracks,
                          source: "Artist",
                          locationName: data.name,
                          contextType: "artist",
                          contextTitle: data.name,
                        ),
                        onQueue: (pos) {
                          bool added = ref.read(playerProvider.notifier).toggleQueue(song);
                          AnimatedToast.show(context, text: added ? "Added to Queue" : "Removed from Queue", icon: added ? Icons.queue_music : Icons.remove_circle_outline, color: themeColor, startOffset: pos);
                        },
                        onPlaylist: (pos) => _handleAddToPlaylist(context, ref, song, pos),
                    );
                  },
                  childCount: data.topTracks.length > 5 ? 5 : data.topTracks.length,
                ),
              ),
              ],

              // 2. ALBUMS
              if (data.albums.isNotEmpty) ...[
                _buildSectionHeader(context, "Albums", () => _navigateToViewAll(context, "Albums", data.albums, data.name)),
                _buildHorizontalList(context, data.albums, data.name),
              ],

              // 3. SINGLES & EPs
              if (data.singles.isNotEmpty) ...[
                _buildSectionHeader(context, "Singles & EPs", () => _navigateToViewAll(context, "Singles & EPs", data.singles, data.name)),
                _buildHorizontalList(context, data.singles, data.name),
              ],

              // 4. LIVE PERFORMANCES
              if (data.liveAlbums.isNotEmpty) ...[
                _buildSectionHeader(context, "Live performances", () => _navigateToViewAll(context, "Live performances", data.liveAlbums, data.name)),
                _buildHorizontalList(context, data.liveAlbums, data.name),
              ],

              // 4b. FEATURED ON — albums / compilations the artist appears on
              if (data.featuredAlbums.isNotEmpty) ...[
                _buildSectionHeader(context, "Featured on", () => _navigateToViewAll(context, "Featured on", data.featuredAlbums, data.name)),
                _buildHorizontalList(context, data.featuredAlbums, data.name),
              ],

              // 5. ARTIST PLAYLISTS (Restored Section)
              if (data.playlists.isNotEmpty) ...[
                _buildSectionHeader(context, "Artist playlists", null),
                SliverToBoxAdapter(
                  child: DesktopHorizontalRail(
                    height: DesktopShell.computer(context) ? 228 : 210,
                    builder: (context, ctrl) => ListView.builder(
                      controller: ctrl,
                      scrollDirection: Axis.horizontal,
                      clipBehavior: DesktopShell.computer(context) ? Clip.none : Clip.hardEdge,
                      padding: EdgeInsets.fromLTRB(
                          16, DesktopShell.computer(context) ? 10 : 0, 16, DesktopShell.computer(context) ? 8 : 0),
                      itemCount: data.playlists.length,
                      itemBuilder: (context, index) {
                        final p = data.playlists[index];
                        return DesktopHover(
                          builder: (context, hovered) => GestureDetector(
                            onTap: () => AppNavigation.push(
                              context,
                              PlaylistPage(
                                externalId: p.id,
                                externalTitle: p.title,
                                externalImage: p.image,
                                externalSubtitle: p.artist,
                                isAlbumView: false,
                              ),
                              name: AppNavigation.playlistTag(p.id),
                            ),
                            child: Container(
                              width: 140,
                              margin: const EdgeInsets.only(right: 16),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  StreamexArtworkHover(
                                    hovered: hovered,
                                    borderRadius: ListeningPolicy.roundArtwork(14),
                                    width: 140,
                                    height: 140,
                                    artwork: AuvyImage(path: p.image, width: 140, height: 140, fit: BoxFit.cover),
                                  ),
                                  const SizedBox(height: 8),
                                  Text(p.title, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600), maxLines: 1, overflow: TextOverflow.ellipsis),
                                  Text(p.artist, style: const TextStyle(color: Colors.white54, fontSize: AuvyTokens.fontXs), maxLines: 1, overflow: TextOverflow.ellipsis),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ],

              // 6. RELATED ARTISTS (Restored Section)
              if (data.relatedArtists.any((a) => a.image.isNotEmpty && a.image != 'null')) ...[
                _buildSectionHeader(context, "Fans might also like", null),
                SliverToBoxAdapter(
                  child: Builder(
                    builder: (context) {
                      // Only show related artists that have an image.
                      final validRelated = data.relatedArtists.where((a) => a.image.isNotEmpty && a.image != 'null').toList();
                      final computer = DesktopShell.computer(context);
                      return DesktopHorizontalRail(
                        height: computer ? 236 : 220,
                        builder: (context, ctrl) => ListView.builder(
                          controller: ctrl,
                          scrollDirection: Axis.horizontal,
                          clipBehavior: computer ? Clip.none : Clip.hardEdge,
                          padding: EdgeInsets.fromLTRB(16, computer ? 10 : 0, 16, computer ? 8 : 0),
                          itemCount: validRelated.length,
                          itemBuilder: (context, index) {
                            final relArtist = validRelated[index];
                            return DesktopHover(
                              builder: (context, hovered) => GestureDetector(
                                onTap: () => AppNavigation.push(
                                  context,
                                  ArtistPage(artist: relArtist),
                                  name: AppNavigation.artistTag(relArtist),
                                ),
                                child: Container(
                                  width: 140,
                                  margin: const EdgeInsets.only(right: 16),
                                  child: Column(
                                    children: [
                                      StreamexTiltCard(
                                        borderRadius: BorderRadius.circular(70),
                                        width: 140,
                                        height: 140,
                                        externalHover: hovered,
                                        maxTiltDeg: 10.0,
                                        hoverScale: 1.04,
                                        restBorderAlpha: 0.0,
                                        showRestShadow: false,
                                        child: ClipOval(
                                          child: AuvyImage(
                                            path: relArtist.image,
                                            width: 140,
                                            height: 140,
                                            fit: BoxFit.cover,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 12),
                                      Text(
                                        relArtist.title,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontWeight: FontWeight.w600,
                                          fontSize: AuvyTokens.fontMd,
                                        ),
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        textAlign: TextAlign.center,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      );
                    },
                  ),
                ),
              ],
            ],
            const SliverToBoxAdapter(child: SizedBox(height: 120)),
          ],
        ),
        ],
      ),
    ),
    );
  }

  /// The artist's newest release: the newer of the first album and the first
  /// single (YouTube Music lists both newest first). A tie goes to the single,
  /// the more frequent kind of new release.
  static Album? _latestRelease(ArtistData data) {
    final album = data.albums.isEmpty ? null : data.albums.first;
    final single = data.singles.isEmpty ? null : data.singles.first;
    if (album == null) return single;
    if (single == null) return album;
    int when(Album a) {
      final m = RegExp(r'(\d{4})(?:-(\d{2}))?(?:-(\d{2}))?').firstMatch('${a.releaseDate} ${a.subtitle}');
      if (m == null) return 0;
      return int.parse(m.group(1)!) * 10000 +
          int.parse(m.group(2) ?? '0') * 100 +
          int.parse(m.group(3) ?? '0');
    }
    return when(album) > when(single) ? album : single;
  }

  /// The latest release as one tonal card: its cover, title and what it is.
  Widget _latestReleaseCard(BuildContext context, Album item, String artistName, Color themeColor) {
    final tones = AccentTones.of(themeColor);
    final fg = tones.scheme.onSecondaryContainer;
    // Compact, as a row with its own background: on a computer no wider than
    // a readable row.
    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: DesktopShell.computer(context) ? 560 : double.infinity),
      child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Material(
        color: tones.secondaryContainer,
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _openAlbumOrPlaylist(context, item, artistName),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: AuvyImage(path: item.image, width: 64, height: 64, fit: BoxFit.cover),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(item.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: fg, fontSize: 16, fontWeight: FontWeight.w600, height: 1.2)),
                      const SizedBox(height: 4),
                      Text(item.subtitle.isNotEmpty ? item.subtitle : item.releaseDate,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: fg.withValues(alpha: 0.8), fontSize: 13)),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right_rounded, color: fg),
              ],
            ),
          ),
        ),
      ),
      ),
      ),
    );
  }

  // A section is titled as the other pages title theirs (size, not capitals),
  // on the phones and the computer alike.
  Widget _buildSectionHeader(BuildContext context, String title, VoidCallback? onViewAll) {
    return SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 30, 20, 12),
        child: Row(
          children: [
            Expanded(
              child: Text(title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AuvyTokens.sectionTitle),
            ),
            if (onViewAll != null)
              GestureDetector(
                onTap: () {
                  HapticService.selection();
                  onViewAll();
                },
                child: Row(
                  children: [
                    const Text('See all', style: AuvyTokens.textAction),
                    const Icon(Icons.chevron_right_rounded, color: AuvyTokens.textMuted, size: 18),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildHorizontalList(BuildContext context, List<Album> items, String artistName) {
    final computer = DesktopShell.computer(context);
    return SliverToBoxAdapter(
      child: DesktopHorizontalRail(
        height: computer ? 228 : 210,
        builder: (context, ctrl) => ListView.builder(
          controller: ctrl,
          scrollDirection: Axis.horizontal,
          clipBehavior: computer ? Clip.none : Clip.hardEdge,
          padding: EdgeInsets.fromLTRB(16, computer ? 10 : 0, 16, computer ? 8 : 0),
          // No item cap: sections are newest-first, so any cap silently hides older
          // releases. This is a ListView.builder, so only visible tiles are built anyway.
          itemCount: items.length,
          itemBuilder: (context, index) {
            final item = items[index];
            return DesktopHover(
              builder: (context, hovered) => GestureDetector(
                onTap: () => _openAlbumOrPlaylist(context, item, artistName),
                child: Container(
                  width: 140,
                  margin: const EdgeInsets.only(right: 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      StreamexArtworkHover(
                        hovered: hovered,
                        borderRadius: ListeningPolicy.roundArtwork(14),
                        width: 140,
                        height: 140,
                        artwork: AuvyImage(path: item.image, width: 140, height: 140, fit: BoxFit.cover),
                      ),
                      const SizedBox(height: 8),
                      Text(item.title, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600), maxLines: 1, overflow: TextOverflow.ellipsis),
                      Text(item.displaySubtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white54, fontSize: AuvyTokens.fontXs)),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  void _navigateToViewAll(BuildContext context, String title, List<Album> items, String artistName) {
    AppNavigation.push(context, _SectionViewAllPage(title: title, items: items, artistName: artistName));
  }
}

// Widget representing the full-list view for a specific discography section.
/// The action row's [items] (the radio button, a gap, Follow). On a computer,
/// Shuffle play and Follow sit together on the left side beneath the
/// subscriber line; on a phone, Follow sits left and Shuffle play sits right,
/// after Flow's artist page.
Widget _artistActions(bool wide, String subscribers, List<Widget> items) {
  final subs = subscribers.trim();
  // YouTube gives this worded ("1.2M subscribers") or as a bare count.
  final subsLine = subs.isEmpty
      ? ''
      : (RegExp(r'[a-zA-Z]{3,}').hasMatch(subs) ? subs : '$subs subscribers');
  final shuffleButton = SizedBox(width: 176, child: (items[0] as Expanded).child);
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      if (subsLine.isNotEmpty) ...[
        Text(subsLine,
            style: const TextStyle(
                color: AuvyTokens.textSecondary, fontSize: AuvyTokens.fontMd)),
        const SizedBox(height: 14),
      ],
      if (wide)
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            shuffleButton,
            const SizedBox(width: 12),
            items[2],
          ],
        )
      else
        Row(
          children: [
            items[2],
            const Spacer(),
            SizedBox(width: 172, child: (items[0] as Expanded).child),
          ],
        ),
    ],
  );
}

class _SectionViewAllPage extends StatelessWidget with DesktopWidePage {
  final String title;
  final List<Album> items;
  final String artistName;

  const _SectionViewAllPage({required this.title, required this.items, required this.artistName});

  @override
  Widget build(BuildContext context) {
    return DynamicBackground(child: Scaffold(
      backgroundColor: Colors.transparent, 
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        title: Text(title, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
        iconTheme: const IconThemeData(color: Colors.white),
      ),
      body: DesktopShell.rows(
        context,
        padding: const EdgeInsets.all(16),
        itemCount: items.length,
        itemBuilder: (context, index) {
          final item = items[index];
          return ListTile(
            // Was a flat 16 at the bottom, which is a large fixed gap and the
            // single biggest reason this list ignored the density setting.
            contentPadding:
                EdgeInsets.only(bottom: 4 + densityNow.rowVerticalPadding),
            leading: ClipRRect(
                borderRadius: BorderRadius.circular(
                    ListeningPolicy.roundArtwork(4)),
                child: AuvyImage(
                    path: item.image,
                    width: densityNow.artwork(56),
                    height: densityNow.artwork(56),
                    fit: BoxFit.cover)),
            title: Text(item.title, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w500)),
            subtitle: Text(item.displaySubtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white54)),
            onTap: () => _openAlbumOrPlaylist(context, item, artistName),
          );
        },
      ),
    )
    );
  }
}

/// Open a discography item to the CORRECT destination. Playlists (incl. those
/// in "Featured on") must go to the PlaylistPage — the album browse endpoint
/// returns nothing for a playlist id, which is why those tiles opened empty.
/// Everything else is an album/single/EP and opens the AlbumPage.
void _openAlbumOrPlaylist(BuildContext context, Album item, String artistName) {
  if (item.recordType == 'playlist') {
    AppNavigation.push(
      context,
      PlaylistPage(
        externalId: item.id,
        externalTitle: item.title,
        externalImage: item.image,
        externalSubtitle: item.displaySubtitle,
        isAlbumView: false,
      ),
      name: AppNavigation.playlistTag(item.id),
    );
  } else {
    AppNavigation.push(context, AlbumPage(album: item, artistName: artistName),
        name: AppNavigation.albumTag(item));
  }
}
/// Delegates to the shared sheet. See [showAddToPlaylistSheet].
void _handleAddToPlaylist(BuildContext context, WidgetRef ref, Song song, Offset tapPos) {
  showAddToPlaylistSheet(context, ref, song, ref.read(themeProvider),
      toastOrigin: tapPos);
}


class _SwipeableArtistSongTile extends ConsumerWidget {
  final Song song;
  final VoidCallback onTap;
  final Function(Offset) onQueue;
  final Function(Offset) onPlaylist;
  /// Chart position within "Top songs" (1-based). Rendered as a quiet numeral
  /// before the artwork — part of Auvy's ranked-list identity.
  final int? rank;

  const _SwipeableArtistSongTile({
    required this.song,
    required this.onTap,
    required this.onQueue,
    required this.onPlaylist,
    this.rank,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeColor = ref.watch(themeProvider);
    final cacheManager = AudioCacheManager();
    // Show the audio track's square cover + clean title once resolved; playback
    // still targets the original row (onTap) so queue logic is unchanged.
    final display = conformedForDisplay(ref, song);
    // On a phone each row is a rounded card with a hairline gap to the next
    // and a menu button at its end (after Flow's artist page).

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 1, 14, 1),
      // Flow's press: the corners round out and the row sinks while held.
      child: FlowRowSurface(
      enabled: true,
      child: Material(
      // The current song's row is lit, the same as everywhere.
      color: watchIsCurrentRow(ref,
              rowId: song.id,
              altId: display.id,
              title: display.title,
              artist: song.displayArtist,
              duration: song.duration)
          ? nowPlayingRowFill(ref)
          : AuvyTokens.raised,
      child: SwipeActionTile(
      swipeId: song.id,
      onTap: onTap,
      // Press-and-hold opens the song options menu (same ContentMenu as home).
      // HoldToOpen inside SwipeActionTile fires the haptic as the charge lands.
      onLongPress: () => ContentMenus.showSongMenu(context, song, ref),
      flyImageUrl: display.image,
      // Queue is the LEFT pill on every page. See _SwipeableAlbumTrackTile.
      leftAction: SwipeAction(
        icon: Icons.queue_music_rounded,
        label: "Queue",
        color: const Color(0xFFFFD740),
        flyToMiniPlayer: true,
        flyRemoves: () =>
            ref.read(playerProvider.notifier).isPendingInQueue(song),
        onTap: (pos) => onQueue(pos),
      ),
      rightAction: SwipeAction(
        icon: Icons.playlist_add_rounded,
        label: "Playlist",
        color: themeColor,
        onTap: (pos) => onPlaylist(pos),
      ),
      child: Container(
        color: Colors.transparent,
        child: ListTile(
          leading: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (rank != null) ...[
                SizedBox(
                  width: 20,
                  child: Text(
                    '$rank',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        color: Colors.white.withOpacity(0.66),
                        fontSize: AuvyTokens.fontSm,
                        fontWeight: FontWeight.w600,
                        fontFeatures: const [FontFeature.tabularFigures()]),
                  ),
                ),
                const SizedBox(width: 10),
              ],
              Stack(
                children: [
                  AuvyImage(
                      path: display.image,
                      width: densityNow.artwork(50),
                      height: densityNow.artwork(50),
                      borderRadius: 8),
                  // Under the cache badge, so a downloaded track still shows its
                  // tick while playing.
                  NowPlayingArtOverlay(
                      rowId: song.id,
                      altId: display.id,
                      title: display.title,
                      artist: song.displayArtist,
                      duration: song.duration,
                      // The cover's own size and corners: a fixed box
                      // stuck out past a density-scaled cover like a shadow.
                      size: densityNow.artwork(50),
                      borderRadius: ListeningPolicy.roundArtwork(8)),
                  // Cache badge updates live as tracks stream into the cache
                  // (cacheEpoch) instead of only on a full page rebuild.
                  Positioned(
                    right: 0,
                    bottom: 0,
                    child: ValueListenableBuilder<int>(
                      valueListenable: AudioCacheManager.cacheEpoch,
                      builder: (_, __, ___) => cacheManager.isCached(song.id)
                          ? Container(
                              padding: const EdgeInsets.all(2),
                              decoration: BoxDecoration(
                                color: Colors.grey[800],
                                shape: BoxShape.circle,
                                border: Border.all(color: Colors.grey[900]!, width: 1),
                              ),
                              child: const Icon(Icons.check, color: Colors.grey, size: 10),
                            )
                          : const SizedBox.shrink(),
                    ),
                  ),
                ],
              ),
            ],
          ),
          title: Row(
            children: [
              ValueListenableBuilder<int>(
                valueListenable: AudioCacheManager.cacheEpoch,
                builder: (_, __, ___) {
                  final downloaded = cacheManager.isExplicitlyDownloadedOrTwin(
                          song.id,
                          verifyFile: true) ||
                      (display.id != song.id &&
                          cacheManager.isExplicitlyDownloadedOrTwin(display.id,
                              verifyFile: true));
                  return downloaded
                      ? const Padding(
                          padding: EdgeInsets.only(right: 4),
                          child: Icon(Icons.download_done, color: Colors.grey, size: 16),
                        )
                      : const SizedBox.shrink();
                },
              ),
              Expanded(
                child: NowPlayingTitle(
                  title: display.title,
                  rowId: song.id,
                  altId: display.id,
                  artist: song.displayArtist,
                  duration: song.duration,
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w500),
                ),
              ),
            ],
          ),
          subtitle: TrackDownloadBar(
            songId: song.id,
            fallback: ExplicitArtistLine(
              isExplicit: song.isExplicit == true,
              text: song.displayArtist,
              style: const TextStyle(color: Colors.white54, fontSize: AuvyTokens.fontXs),
              badgeSize: 12,
            ),
          ),
          // Play count, the same field on every page (see [watchTrackViews]),
          // then the song's menu.
          contentPadding: const EdgeInsets.only(left: 12, right: 0),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SwipeHoverSlot(),
              if (watchTrackViews(ref, song.id, song.viewCount) case final v?)
                Text(v,
                    style: TextStyle(
                        color: Colors.white.withOpacity(0.72), fontSize: AuvyTokens.fontXs)),
              IconButton(
                tooltip: 'More',
                icon: const Icon(Icons.more_vert_rounded, color: AuvyTokens.textSecondary),
                onPressed: () => ContentMenus.showSongMenu(context, song, ref),
              ),
            ],
          ),
        ),
      ),
    ))));
  }

}

/// The artist page's "About" card: subscriber count, an expandable bio, and
/// where the bio came from.
class _ArtistBioCard extends ConsumerStatefulWidget {
  final String artistName;
  final String description;
  final String subscriberCount;
  final Color themeColor;

  const _ArtistBioCard({
    required this.artistName,
    required this.description,
    required this.subscriberCount,
    required this.themeColor,
  });

  @override
  ConsumerState<_ArtistBioCard> createState() => _ArtistBioCardState();
}

class _ArtistBioCardState extends ConsumerState<_ArtistBioCard> {
  bool _expanded = false;

  // YouTube blurbs under this length are usually a single marketing line —
  // worth upgrading with the Wikipedia summary.
  static const int _thinBioLength = 120;

  @override
  Widget build(BuildContext context) {
    final ytBio = widget.description.trim();
    final needsWiki = ytBio.length < _thinBioLength;
    // Only reaches for Wikipedia when YouTube's blurb is missing/thin.
    final wiki = needsWiki
        ? ref.watch(artistWikiBioProvider(widget.artistName)).asData?.value
        : null;

    final String bioText;
    final String source;
    if (wiki != null && wiki.extract.length > ytBio.length) {
      bioText = wiki.extract;
      source = "Source: ${wiki.source}";
    } else {
      bioText = ytBio;
      source = "Source: YouTube Music";
    }
    // Neither source has anything worth a card.
    if (bioText.isEmpty && widget.subscriberCount.trim().isEmpty) {
      return const SizedBox.shrink();
    }
    // A phone shows the biography as plain text under the buttons, three
    // lines until tapped (after Flow's artist page); the audience size is
    // already on the line above the buttons there.
    {
      if (bioText.isEmpty) return const SizedBox.shrink();
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          HapticService.selection();
          setState(() => _expanded = !_expanded);
        },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
          child: AnimatedSize(
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  bioText,
                  maxLines: _expanded ? null : 3,
                  overflow: _expanded ? null : TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AuvyTokens.textSecondary,
                    fontSize: AuvyTokens.fontMd,
                    height: 1.5,
                  ),
                ),
                if (_expanded) ...[
                  const SizedBox(height: 8),
                  Text(source,
                      style: TextStyle(
                        color: Colors.white.withOpacity(0.45),
                        fontSize: AuvyTokens.fontXxs,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.4,
                      )),
                ],
              ],
            ),
          ),
        ),
      );
    }

  }
}