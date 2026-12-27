import 'package:flutter/material.dart';
import 'package:auvy/logic/media_kind.dart';
import 'package:auvy/presentation/desktop/desktop_popup.dart';
import 'package:auvy/services/search_service.dart';
import 'package:auvy/presentation/widgets/flow_menu.dart';
import 'package:auvy/presentation/widgets/spoken_word_nav.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/logic/audio_cache_manager.dart';
import 'package:auvy/presentation/widgets/auvy_image.dart';
import 'package:auvy/presentation/widgets/animated_toast.dart';
import 'package:auvy/providers/library_provider.dart';
import 'package:auvy/presentation/widgets/share_postcard.dart';
import 'package:auvy/presentation/widgets/song_details_sheet.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/services/haptic_service.dart';
import 'package:auvy/presentation/pages/album_page.dart';
import 'package:auvy/presentation/pages/artist_page.dart';
import 'package:auvy/core/app_navigation.dart';
import 'package:auvy/logic/download_helper.dart';
import 'package:auvy/providers/player_provider.dart';
import 'package:auvy/providers/listen_together_provider.dart';
import 'package:auvy/providers/search_provider.dart';
import 'package:auvy/data/artist_model.dart';
import 'package:auvy/presentation/widgets/queue_fly_overlay.dart';
import 'package:auvy/presentation/widgets/add_to_playlist_sheet.dart';
import 'package:auvy/providers/artwork_override_provider.dart';
import 'package:image_picker/image_picker.dart';

// Public API — same signatures as before, no call-sites need changing

class ContentMenus {
  static void showSongMenu(BuildContext context, Song song, WidgetRef ref) {
    // The computer layout shows it at the pointer, as a context menu.
    showAdaptiveSheet(
      context: context,
      useRootNavigator: true,
      backgroundColor: Colors.transparent,
      elevation: 0,
      isScrollControlled: true,
      width: 324,
      atPointer: true,
      builder: (_) => _SongMenuSheet(song: song, parentContext: context), 
    );
  }

  /// Whether the radio [song]'s "Artist radio" would start is already playing,
  /// so the button offers to stop it instead. Watched, so the label follows.
  static bool watchRadioOn(WidgetRef ref, Song song) {
    final name = radioArtistOf(song).name;
    return ref.watch(playerProvider.select(
        (s) => s.contextType == 'artist_radio' && s.contextTitle == '$name radio'));
  }

  /// Opens [song]'s album, as the song menu's "View album" does (for an
  /// episode its show, for a chapter its book).
  static Future<void> openAlbum(BuildContext context, WidgetRef ref, Song song) =>
      _SongMenuSheet._navigateToAlbum(context, context, ref, song);

  /// Opens [song]'s artist, as the song menu's "View artist" does: a song
  /// credited to several asks which one first.
  static Future<void> openArtist(BuildContext context, WidgetRef ref, Song song) =>
      _SongMenuSheet._navigateToArtist(context, context, ref, song);

  /// The artist a radio from [song] plays: its first credited artist, with
  /// their channel id when the song links one.
  static SongArtist radioArtistOf(Song song) {
    if (song.artists.isNotEmpty && song.artists.first.name.isNotEmpty) {
      return song.artists.first;
    }
    final source = song.artist.isNotEmpty ? song.artist : song.displayArtist;
    return SongArtist(name: splitArtists(source).first);
  }

  /// Builds the [Album] a track's "View Album" should open, shared by every menu
  /// (track sheet, player menu, queue swipe):
  ///  • a real browse id → open the album directly;
  ///  • no id but a real album name (different from the track title) → let AlbumPage
  ///    resolve the album by name (recordType 'album');
  ///  • neither → a genuine single: AlbumPage shows the track itself.
  static Album buildAlbumForSong(Song song) {
    final bool hasRealAlbum =
        song.albumId.isNotEmpty && song.albumId != 'null' && song.albumId != song.id;
    final t = song.albumTitle.trim();
    final bool hasAlbumName = t.isNotEmpty &&
        t != 'null' &&
        t.toLowerCase() != 'single' &&
        t.toLowerCase() != song.title.trim().toLowerCase();
    // diagnose "wrong album from a track" (#11): shows whether the menu opens the
    // track's own albumId directly (source data) vs resolve by name/track.
    print('buildAlbumForSong "${song.title}" by ${song.artist}: '
        'songAlbumId="${song.albumId}" albumTitle="${song.albumTitle}" '
        '→ hasRealAlbum=$hasRealAlbum hasAlbumName=$hasAlbumName');
    return Album(
      id: hasRealAlbum ? song.albumId : song.id,
      title: hasAlbumName ? t : song.title,
      image: song.image,
      releaseDate: song.releaseDate.isNotEmpty ? song.releaseDate : 'Unknown',
      recordType: (hasRealAlbum || hasAlbumName) ? 'album' : 'single',
    );
  }

  /// Split a combined artist credit ("A, B & C", "A feat. B", "A x B") into
  /// the individual artist names, deduped, order preserved.
  static List<String> splitArtists(String raw) {
    final parts = raw
        .split(RegExp(
          r'\s*(?:,|;|&|\+|/)\s*|\s+(?:feat\.?|ft\.?|featuring|x|×)\s+',
          caseSensitive: false,
        ))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    final seen = <String>{};
    final out = <String>[];
    for (final p in parts) {
      if (seen.add(p.toLowerCase())) out.add(p);
    }
    return out.isEmpty ? [raw.trim()] : out;
  }

  /// Which artist does the user mean? Single-artist tracks resolve instantly;
  /// multi-artist tracks show a picker sheet listing every credited artist.
  /// Returns the chosen artist name, or null if dismissed.
  static Future<String?> pickArtist(BuildContext context, Song song) async {
    final source = song.artist.isNotEmpty ? song.artist : song.displayArtist;
    final artists = splitArtists(source);
    if (artists.length <= 1) return artists.isEmpty ? null : artists.first;
    return showAdaptiveSheet<String>(
      context: context,
      useRootNavigator: true,
      backgroundColor: Colors.transparent,
      elevation: 0,
      builder: (_) => _ArtistPickerSheet(song: song, artists: artists),
    );
  }

  /// Best artist-page target id for [name] as credited on [song]: prefer the
  /// song's OWN linked channel id, else resolve the SPECIFIC artist behind the
  /// track (so two same-named artists — e.g. two "Xenia"s — don't collide),
  /// else fall back to the plain name (ArtistPage then name-searches). The
  /// return value is exactly what `ArtistPage`'s `artist.id` expects.
  static Future<String> resolveArtistTarget(WidgetRef ref, Song song, String name) =>
      resolveArtistTargetWith(ref.read(searchServiceProvider), song, name);

  /// [resolveArtistTarget] with the search service in hand, for a caller whose
  /// ref may be gone by the time it resolves (a menu that has closed).
  static Future<String> resolveArtistTargetWith(SearchService search, Song song, String name) async {
    bool sameName(String a, String b) {
      final x = a.toLowerCase().trim(), y = b.toLowerCase().trim();
      return x == y || x.contains(y) || y.contains(x);
    }

    for (final a in song.artists) {
      if (a.id.startsWith('UC') && sameName(a.name, name)) return a.id;
    }
    // A listener upload saved before its uploader's channel was kept: the
    // channel it came from, asked first so a like-named artist can't win.
    final upload = song.musicVideoType.contains('UGC');
    if (upload) {
      final uploader = await search.uploaderChannelId(song.title, name);
      if (uploader != null) return uploader;
    }
    final resolved = await search.resolveArtistIdForTrack(song.title, name);
    return (resolved != null && resolved.startsWith('UC')) ? resolved : name;
  }

}

// Song menu sheet

class _SongMenuSheet extends ConsumerWidget {
  final Song song;
  final BuildContext parentContext; 
  const _SongMenuSheet({required this.song, required this.parentContext});

  // Helper: Shows the user's custom playlists to add the song to
  /// Delegates to the shared sheet (see [showAddToPlaylistSheet]).
  static void _showAddToPlaylistSheet(BuildContext context, WidgetRef ref, Song song, Color themeColor) {
    showAddToPlaylistSheet(context, ref, song, themeColor);
  }

  // Helper: Navigate to Album Page
  static Future<void> _navigateToAlbum(
      BuildContext context, BuildContext parentCtx, WidgetRef ref, Song song) async {
    // An episode's "album" is its show, a chapter's is its book.
    if (await openSpokenWordSource(ref, song)) return;
    final album = ContentMenus.buildAlbumForSong(song);
    // Shared standard: land in the active tab's stack (nav bar + mini-player
    // stay visible), never stacking a duplicate of the album already on top.
    AppNavigation.pushOnActiveTab(
      AlbumPage(album: album, artistName: song.artist, fallbackTrack: song),
      name: AppNavigation.albumTag(album),
    );
  }

  // Helper: Navigate to Artist Page
  // Multi-artist tracks first show a picker so the user chooses WHICH artist
  // they meant; single-artist tracks navigate straight away.
  static Future<void> _navigateToArtist(
      BuildContext context, BuildContext parentCtx, WidgetRef ref, Song song) async {
    // Taken now: the menu closes first, and its ref and context go with it
    // while the listener picks an artist.
    final search = ref.read(searchServiceProvider);
    final root = Navigator.of(parentCtx, rootNavigator: true);
    final chosen = await ContentMenus.pickArtist(root.context, song);
    if (chosen == null) return;
    // Resolve the SPECIFIC artist channel (disambiguates same-named artists).
    final targetId = await ContentMenus.resolveArtistTargetWith(search, song, chosen);
    final artistPseudoSong = Song(
      id: targetId,
      title: chosen,
      artist: chosen,
      image: song.image,
    );
    AppNavigation.pushOnActiveTab(
      ArtistPage(artist: artistPseudoSong),
      name: AppNavigation.artistTag(artistPseudoSong),
    );
  }

  /// A radio of this song's artist (its first credited one): the song, then
  /// that artist's songs and only theirs (PlayerNotifier.startArtistRadio).
  static Future<void> _startSongRadio(
      BuildContext context, WidgetRef ref, Color themeColor, Song song) async {
    HapticService.medium();
    // Taken before the menu closes: its ref goes with it, and reading through it
    // after the await below threw, so the radio never started.
    final player = ref.read(playerProvider.notifier);
    Navigator.pop(context);
    final artist = ContentMenus.radioArtistOf(song);
    // The button that starts a radio stops it while it plays.
    if (player.artistRadioIsOn(artist.name)) {
      await player.stopArtistRadio();
      AnimatedToast.message('${artist.name} radio stopped');
      return;
    }
    AnimatedToast.message('Starting ${artist.name} radio…');
    final queued = await player.startArtistRadio(
      artistId: artist.id.isNotEmpty ? artist.id : artist.name,
      artistName: artist.name,
      seed: song,
    );
    AnimatedToast.message(queued > 0
        ? '${artist.name} radio · $queued songs'
        : 'No radio available for ${artist.name}');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeColor = ref.watch(themeProvider);

    final radioOn = ContentMenus.watchRadioOn(ref, song);

    {
      // Flow's song menu, the structure every menu shares (flow_menu.dart).
      final hasOverride =
          ref.watch(artworkOverrideProvider.select((m) => m.containsKey(song.id)));
      final inQueue = ref.watch(playerProvider.select(
          (s) => s.userQueue.any((q) => q.id == song.id)));
      return FlowMenuSheet(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FlowMenuHeader(
              title: song.title,
              subtitle: song.displayArtist,
              artwork: Hero(
                tag: 'menu_art_${song.id}',
                child: AuvyImage(path: song.image, width: 56, height: 56, fit: BoxFit.cover),
              ),
              trailing: _HeaderLikeButton(song: song, themeColor: themeColor),
            ),
            _PrimaryActions(song: song, themeColor: themeColor, parentContext: parentContext),
            FlowMenuGroup(title: 'Playback', rows: [
              // A song's; an episode or a chapter has no radio.
              if (song.mediaKind == MediaKind.music)
                FlowMenuRow(
                  icon: radioOn ? Icons.stop_circle_outlined : Icons.radio_outlined,
                  title: radioOn ? 'Stop radio' : 'Start radio',
                  supporting: radioOn ? 'Back to your queue' : 'Songs by this artist, endlessly',
                  onTap: () => _SongActions.radio(context, ref, themeColor, song),
                ),
              FlowMenuRow(
                icon: Icons.queue_play_next_rounded,
                title: 'Play next',
                supporting: 'Right after the current song',
                onTap: () => _SongActions.playNext(context, parentContext, ref, song, themeColor),
              ),
              FlowMenuRow(
                icon: inQueue
                    ? Icons.remove_from_queue_rounded
                    : Icons.playlist_play_rounded,
                title: inQueue ? 'Remove from queue' : 'Add to queue',
                supporting: inQueue
                    ? 'Take it out of your upcoming queue'
                    : 'At the end of the queue',
                onTap: () => _SongActions.addToQueue(context, parentContext, ref, song, themeColor),
              ),
            ]),
            FlowMenuGroup(title: 'Go to', rows: [
              FlowMenuRow(
                icon: Icons.person_outline_rounded,
                title: song.displayArtist.isNotEmpty ? song.displayArtist : 'Artist',
                onTap: () => _SongActions.viewArtist(context, parentContext, ref, song),
              ),
              FlowMenuRow(
                icon: Icons.album_outlined,
                title: song.albumTitle.isNotEmpty && song.albumTitle != 'null' ? song.albumTitle : 'Album',
                onTap: () => _SongActions.viewAlbum(context, parentContext, ref, song),
              ),
            ]),
            FlowMenuGroup(title: 'Recommendations', rows: [
              FlowMenuRow(
                icon: Icons.block_rounded,
                title: "Don't play this again",
                supporting: 'Keeps it out of mixes and autoplay',
                destructive: true,
                onTap: () => _SongActions.hide(context, parentContext, ref, song),
              ),
            ]),
            FlowMenuGroup(title: 'More', rows: [
              FlowMenuRow(
                icon: hasOverride ? Icons.image_not_supported_outlined : Icons.image_outlined,
                title: hasOverride ? 'Reset artwork' : 'Change artwork',
                onTap: () => _SongActions.artwork(context, ref, song, hasOverride),
              ),
              FlowMenuRow(
                icon: Icons.info_outline_rounded,
                title: 'Details',
                supporting: 'Album, length, plays, where it streams from',
                onTap: () => _SongActions.details(context, parentContext, ref, song),
              ),
            ]),
          ],
        ),
      );
    }

  }
}
/// What each song-menu action does, shared by the phones' sheet and the
/// computer's context menu so the two can't drift apart. [menu] is the menu's
/// own context, closed first; [parent] the page it was opened from.
class _SongActions {
  _SongActions._();

  static void playNext(
      BuildContext menu, BuildContext parent, WidgetRef ref, Song song, Color themeColor) {
    HapticService.selection();
    final lt = ref.read(listenTogetherProvider.notifier);
    final player = ref.read(playerProvider.notifier);
    Navigator.pop(menu);
    if (!lt.requestQueueAdd(song, playNext: true)) {
      player.addToQueueNext(song);
    }
    if (!parent.mounted || !QueueFlyOverlay.flyFrom(parent, imageUrl: song.image)) {
      AnimatedToast.message('Playing next');
    }
  }

  static void addToQueue(
      BuildContext menu, BuildContext parent, WidgetRef ref, Song song, Color themeColor) {
    HapticService.selection();
    final rootCtx = Navigator.of(menu, rootNavigator: true).context;
    final lt = ref.read(listenTogetherProvider.notifier);
    final player = ref.read(playerProvider.notifier);
    final already = player.isPendingInQueue(song);
    final targetCtx = parent.mounted ? parent : rootCtx;
    Navigator.pop(menu);
    if (already) {
      player.toggleQueue(song);
    } else if (!lt.requestQueueAdd(song)) {
      player.addToQueue(song);
    }
    if (!targetCtx.mounted ||
        !QueueFlyOverlay.flyFrom(targetCtx, imageUrl: song.image, reverse: already)) {
      AnimatedToast.message(already ? 'Removed from queue' : 'Added to queue');
    }
  }

  /// One action, two states: a downloaded track offers to un-download rather
  /// than a dead "Download" it would silently ignore.
  static Future<void> download(
      BuildContext menu, WidgetRef ref, Song song, bool downloaded) async {
    HapticService.medium();
    final library = downloaded ? ref.read(libraryProvider.notifier) : null;
    Navigator.pop(menu);
    if (downloaded) {
      AudioCacheManager().removeFromCache(song.id);
      library!.refreshDownloadsFolder();
      AnimatedToast.message('Download removed');
      return;
    }
    AnimatedToast.message('Downloading...');
    // Report the outcome of the download.
    final r = await DownloadHelper.downloadCollection([song]);
    AnimatedToast.message(r.summary);
  }

  static void share(BuildContext menu, BuildContext parent, Song song, Color themeColor) {
    HapticService.selection();
    final rootCtx = Navigator.of(menu, rootNavigator: true).context;
    Navigator.pop(menu);
    final ctx = parent.mounted ? parent : rootCtx;
    if (ctx.mounted) showSharePostcardDialog(ctx, song, themeColor);
  }

  static void addToPlaylist(
      BuildContext menu, BuildContext parent, WidgetRef ref, Song song, Color themeColor) {
    final rootCtx = Navigator.of(menu, rootNavigator: true).context;
    Navigator.pop(menu);
    final ctx = parent.mounted ? parent : rootCtx;
    if (ctx.mounted) _SongMenuSheet._showAddToPlaylistSheet(ctx, ref, song, themeColor);
  }

  static void viewAlbum(BuildContext menu, BuildContext parent, WidgetRef ref, Song song) {
    final rootCtx = Navigator.of(menu, rootNavigator: true).context;
    Navigator.pop(menu);
    _SongMenuSheet._navigateToAlbum(rootCtx, parent.mounted ? parent : rootCtx, ref, song);
  }

  static void viewArtist(BuildContext menu, BuildContext parent, WidgetRef ref, Song song) {
    final rootCtx = Navigator.of(menu, rootNavigator: true).context;
    Navigator.pop(menu);
    _SongMenuSheet._navigateToArtist(rootCtx, parent.mounted ? parent : rootCtx, ref, song);
  }

  static void details(BuildContext menu, BuildContext parent, WidgetRef ref, Song song) {
    final rootCtx = Navigator.of(menu, rootNavigator: true).context;
    Navigator.pop(menu);
    final ctx = parent.mounted ? parent : rootCtx;
    if (ctx.mounted) showSongDetailsSheet(ctx, ref, song);
  }

  static Future<void> artwork(
      BuildContext menu, WidgetRef ref, Song song, bool hasOverride) async {
    final notifier = ref.read(artworkOverrideProvider.notifier);
    Navigator.pop(menu);
    if (hasOverride) {
      await notifier.clearOverride(song.id);
      AnimatedToast.message('Artwork reset');
      return;
    }
    final picked = await ImagePicker().pickImage(source: ImageSource.gallery);
    if (picked == null) return;
    final ok = await notifier.setOverride(song.id, picked.path);
    AnimatedToast.message(ok ? 'Artwork updated' : "Couldn't use that image");
  }

  static Future<void> radio(BuildContext menu, WidgetRef ref, Color themeColor, Song song) =>
      _SongMenuSheet._startSongRadio(menu, ref, themeColor, song);

  static void hide(BuildContext menu, BuildContext parent, WidgetRef ref, Song song) {
    HapticService.heavy();
    final player = ref.read(playerProvider.notifier);
    Navigator.pop(menu);
    player.dontRecommend(song);
    AnimatedToast.message('${song.title} hidden');
  }
}



/// Flow's primary actions: three joined tonal buttons (Add to playlist,
/// Download, Share), the outer ends round and the inner corners tight.
class _PrimaryActions extends ConsumerWidget {
  final Song song;
  final Color themeColor;
  final BuildContext parentContext;
  const _PrimaryActions({
    required this.song,
    required this.themeColor,
    required this.parentContext,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ValueListenableBuilder<int>(
      valueListenable: AudioCacheManager.cacheEpoch,
      builder: (context, _, __) {
        final downloaded = AudioCacheManager().isExplicitlyDownloadedOrTwin(song.id);
        return FlowPrimaryActions(actions: [
          FlowPrimaryAction(
            icon: Icons.playlist_add_rounded,
            label: 'Add to playlist',
            onTap: () => _SongActions.addToPlaylist(context, parentContext, ref, song, themeColor),
          ),
          // One button, two states: a downloaded song offers to remove the
          // download rather than a dead "Download".
          FlowPrimaryAction(
            icon: Icons.download_outlined,
            checkedIcon: Icons.download_done_rounded,
            label: downloaded ? 'Downloaded' : 'Download',
            checked: downloaded,
            onTap: () => _SongActions.download(context, ref, song, downloaded),
          ),
          FlowPrimaryAction(
            icon: Icons.share_outlined,
            label: 'Share',
            onTap: () => _SongActions.share(context, parentContext, song, themeColor),
          ),
        ]);
      },
    );
  }
}

class _HeaderLikeButton extends ConsumerWidget {
  final Song song;
  final Color themeColor;
  const _HeaderLikeButton({required this.song, required this.themeColor});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isLiked = ref.watch(libraryProvider.select((l) => l.isSongLiked(song.id)));
    return Semantics(
      label: isLiked ? 'Unlike' : 'Like',
      button: true,
      child: GestureDetector(
        onTap: () {
          HapticService.selection();
          if (SearchService.isSameOrTwin(ref.read(playerProvider).currentSong?.id, song.id)) {
            ref.read(playerProvider.notifier).toggleLike();
          } else {
            ref.read(libraryProvider.notifier).toggleSongLike(song);
          }
        },
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 250),
            transitionBuilder: (child, anim) => ScaleTransition(scale: anim, child: child),
            child: Icon(
              isLiked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
              key: ValueKey(isLiked),
              color: isLiked ? themeColor : Colors.white.withOpacity(0.4),
              size: 24,
            ),
          ),
        ),
      ),
    );
  }
}



// Artist picker sheet — shown when a track credits multiple artists and the
// user taps "View Artist": lists every artist so they choose the one they mean.

class _ArtistPickerSheet extends StatelessWidget {
  final Song song;
  final List<String> artists;
  const _ArtistPickerSheet({required this.song, required this.artists});

  @override
  Widget build(BuildContext context) {
    {
      return FlowMenuSheet(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FlowMenuHeader(title: 'Which artist?', subtitle: song.title),
            FlowMenuGroup(rows: [
              for (final name in artists)
                FlowMenuRow(
                  icon: Icons.person_outline_rounded,
                  title: name,
                  chevron: true,
                  onTap: () => Navigator.pop(context, name),
                ),
            ]),
          ],
        ),
      );
    }
  }
}

// Shared micro-widgets

/// Removes [song]'s download from this device (the file too; removeFromCache
/// unlinks it) and refreshes Downloads. Shared by every Download button that
/// shows a song as downloaded, so none of them is a dead "Downloaded".
void removeSongDownload(WidgetRef ref, Song song) {
  final cache = AudioCacheManager();
  final targets = <String>{
    if (cache.isExplicitlyDownloaded(song.id)) song.id,
    for (final twinId in SearchService.knownTwinIds(song.id))
      if (cache.isExplicitlyDownloaded(twinId)) twinId,
  };
  if (targets.isEmpty) {
    cache.removeFromCache(song.id);
  } else {
    for (final id in targets) {
      cache.removeFromCache(id);
    }
  }
  ref.read(libraryProvider.notifier).refreshDownloadsFolder();
  AnimatedToast.message('Download removed');
}
