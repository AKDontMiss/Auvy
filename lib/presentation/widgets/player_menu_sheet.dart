import 'package:auvy/presentation/widgets/sleep_timer_sheet.dart';
import 'package:flutter/material.dart';
import 'package:auvy/core/desktop/desktop_platform.dart';
import 'package:auvy/presentation/widgets/pitch_tempo_sheet.dart';
import 'package:auvy/presentation/widgets/flow_menu.dart';
import 'package:auvy/services/artwork_export_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/logic/audio_cache_manager.dart';
import 'package:auvy/presentation/widgets/song_details_sheet.dart';
import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/providers/player_provider.dart';

import 'package:auvy/presentation/widgets/share_postcard.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/presentation/widgets/auvy_image.dart';
import 'package:auvy/presentation/widgets/add_to_playlist_sheet.dart';
import 'package:auvy/services/haptic_service.dart';
import 'package:auvy/services/track_refetch_service.dart';
import 'package:auvy/presentation/widgets/animated_toast.dart';
import 'package:auvy/presentation/widgets/listen_together_sheet.dart';
import 'package:auvy/providers/listen_together_provider.dart';
import 'package:auvy/presentation/widgets/ab_looper_sheet.dart';
import 'package:auvy/logic/media_kind.dart';
import 'package:auvy/presentation/widgets/content_menus.dart';

class PlayerMenuSheet extends ConsumerWidget {
  final Song song;

  const PlayerMenuSheet({super.key, required this.song});

  Future<void> shareSong(BuildContext context, WidgetRef ref) async {
    final rootCtx = Navigator.of(context, rootNavigator: true).context;
    final themeColor = ref.read(themeProvider);
    Navigator.pop(context);
    showSharePostcardDialog(rootCtx, song, themeColor);
  }

  /// Replaces what's coming up with a radio of this track's artist: the
  /// current track keeps playing and stays first, and everything after it is
  /// that artist's songs and only theirs (PlayerNotifier.startArtistRadio).
  Future<void> startSongRadio(
      BuildContext context, WidgetRef ref, Color themeColor) async {
    HapticService.medium();
    // Taken before the menu closes: its ref goes with it, and reading through it
    // after the await below threw, so the radio never started.
    final player = ref.read(playerProvider.notifier);
    Navigator.pop(context);
    // Live streams, podcasts and local imports have no artist catalogue.
    if (song.id.length != 11) {
      AnimatedToast.message('No radio available for this track');
      return;
    }
    final artist = ContentMenus.radioArtistOf(song);
    // The button that starts a radio stops it while it plays.
    if (player.artistRadioIsOn(artist.name)) {
      await player.stopArtistRadio();
      AnimatedToast.message('${artist.name} radio stopped');
      return;
    }
    AnimatedToast.show(context,
        text: 'Starting ${artist.name} radio…',
        icon: Icons.radio_rounded,
        color: themeColor);
    final queued = await player.startArtistRadio(
      artistId: artist.id.isNotEmpty ? artist.id : artist.name,
      artistName: artist.name,
      seed: song,
    );
    // message(), not show(): this follows an await and the context is discarded
    // anyway. See the note on AnimatedToast.show.
    AnimatedToast.message(queued > 0
        ? '${artist.name} radio · $queued songs'
        : 'No radio available for ${artist.name}');
  }

  /// Re-resolves everything about this track (cover art, metadata, lyrics). Closes
  /// the menu first and reports through toasts, since the work takes several network
  /// round trips. The result toast is specific ("Updated cover art and album" or
  /// "Nothing new found for this track"), because finding nothing is common.
  Future<void> refetch(
      BuildContext context, WidgetRef ref, Color themeColor) async {
    HapticService.medium();
    // The app's providers, not this menu's ref, which closes with the menu
    // before the refetch's awaits are done.
    final providers = ProviderScope.containerOf(context, listen: false);
    Navigator.pop(context);
    AnimatedToast.show(context,
        text: 'Refetching track details…',
        icon: Icons.refresh_rounded,
        color: themeColor);
    final outcome = await TrackRefetchService.refetch(providers, song);
    AnimatedToast.message(outcome.message);
  }

  // This menu opens from the PlayerPage AND from plain list pages (History).
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final activeDuration = ref.watch(playerProvider.select((s) => s.duration));
    final themeColor = ref.watch(themeProvider);
    final isLoopActive = ref.watch(playerProvider.select((s) => s.isLoopActive));
    final isLiveRadio = song.mediaKind == MediaKind.liveStream;
    final radioOn = ContentMenus.watchRadioOn(ref, song);

    return ValueListenableBuilder<int>(
      valueListenable: AudioCacheManager.cacheEpoch,
      builder: (context, _, __) {
        final isDownloaded =
            AudioCacheManager().isExplicitlyDownloadedOrTwin(song.id);
        return _flowMenu(context, ref, themeColor, activeDuration, isDownloaded,
            isLoopActive, isLiveRadio, radioOn);
      },
    );
  }

  /// A phone: Flow's song menu (MusicQuickActionsSheet), the structure every
  /// menu in the app shares (see flow_menu.dart): the song, its three main
  /// actions, then Playback, Go to, Recommendations and More. Auvy's own
  /// tools (speed and pitch, the looper, Listen Together, the output, saving
  /// the cover, refetching) sit in the group they belong to. A live station
  /// has no playlist, download, album or recommendations; an episode or a
  /// chapter no radio, recommendations or refetch, and goes to its show or book.
  Widget _flowMenu(BuildContext context, WidgetRef ref, Color themeColor, Duration activeDuration,
      bool isDownloaded, bool isLoopActive, bool isLiveRadio, bool radioOn) {
    void close() => Navigator.pop(context);
    // Capture a live ancestor context before closing the sheet so follow-up
    // dialogs, sheets, and artist pickers never operate on a popped context.
    final rootCtx = Navigator.of(context, rootNavigator: true).context;
    final sleep = ref.watch(playerProvider.select((s) => (s.sleepTimerMinutes, s.sleepAtEndOfTrack)));
    final sleepOn = sleep.$1 != null || sleep.$2;
    final ltLive = ref.watch(listenTogetherProvider.select((s) => s.active));
    final artist = ContentMenus.radioArtistOf(song);
    // An episode or a chapter: no radio, recommendations or refetch, which
    // are a song's, and "Go to" opens its show or book.
    final isMusic = song.mediaKind == MediaKind.music;

    final playback = <FlowMenuRow>[
      if (isMusic)
        FlowMenuRow(
          icon: radioOn ? Icons.stop_circle_outlined : Icons.radio_outlined,
          title: radioOn ? 'Stop radio' : 'Start radio',
          supporting: radioOn ? 'Back to your queue' : 'Songs by ${artist.name}, endlessly',
          onTap: () => startSongRadio(context, ref, themeColor),
        ),
      if (!isLiveRadio)
        FlowMenuRow(
          icon: Icons.tune_rounded,
          title: DesktopPlatform.pitchUnavailable == null ? 'Speed & pitch' : 'Speed',
          onTap: () {
            final player = ref.read(playerProvider.notifier);
            close();
            showPitchTempoSheet(rootCtx, player, themeColor);
          },
        ),
      FlowMenuRow(
        icon: Icons.bedtime_outlined,
        title: 'Sleep timer',
        supporting: sleep.$2 ? 'At the end of this song' : (sleep.$1 != null ? '${sleep.$1} minutes' : null),
        selected: sleepOn,
        onTap: () {
          close();
          showSleepTimerSheet(rootCtx, ref, themeColor);
        },
      ),
      if (!isLiveRadio)
        FlowMenuRow(
          icon: Icons.repeat_on_rounded,
          title: 'A-B looper',
          supporting: isLoopActive ? 'Looping a section' : 'Loop a solo, chorus or beat',
          selected: isLoopActive,
          onTap: () {
            close();
            showABLooperSheet(rootCtx, ref, themeColor);
          },
        ),
      FlowMenuRow(
        icon: Icons.groups_outlined,
        title: 'Listen together',
        supporting: ltLive ? 'In a session' : 'Listen in sync with friends',
        selected: ltLive,
        onTap: () {
          close();
          showListenTogetherSheet(rootCtx);
        },
      ),
      // No Audio output row: the player has its own button for it.
    ];

    return FlowMenuSheet(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FlowMenuHeader(
            title: song.title,
            subtitle: song.displayArtist,
            artwork: AuvyImage(path: song.image, width: 56, height: 56, fit: BoxFit.cover),
          ),
          if (!isLiveRadio)
            FlowPrimaryActions(actions: [
              FlowPrimaryAction(
                icon: Icons.playlist_add_rounded,
                label: 'Add to playlist',
                onTap: () => showPlaylistSelector(context, ref, themeColor),
              ),
              FlowPrimaryAction(
                icon: Icons.download_outlined,
                checkedIcon: Icons.download_done_rounded,
                label: isDownloaded ? 'Downloaded' : 'Download',
                checked: isDownloaded,
                onTap: () {
                  close();
                  if (isDownloaded) {
                    removeSongDownload(ref, song);
                    return;
                  }
                  ref.read(playerProvider.notifier).downloadSong(song);
                },
              ),
              FlowPrimaryAction(
                icon: Icons.share_outlined,
                label: 'Share',
                onTap: () => shareSong(context, ref),
              ),
            ]),
          FlowMenuGroup(title: 'Playback', rows: playback),
          if (!isLiveRadio && !isMusic)
            FlowMenuGroup(title: 'Go to', rows: [
              FlowMenuRow(
                icon: song.mediaKind == MediaKind.audiobook
                    ? Icons.menu_book_outlined
                    : Icons.podcasts_rounded,
                title: song.displayArtist,
                onTap: () {
                  close();
                  // Its show or its book (see openSpokenWordSource).
                  ContentMenus.openAlbum(rootCtx, ref, song);
                },
              ),
            ]),
          if (isMusic)
            FlowMenuGroup(title: 'Go to', rows: [
              FlowMenuRow(
                icon: Icons.person_outline_rounded,
                title: song.displayArtist,
                onTap: () {
                  close();
                  ContentMenus.openArtist(rootCtx, ref, song);
                },
              ),
              if (song.albumTitle.isNotEmpty && song.albumTitle != 'null')
                FlowMenuRow(
                  icon: Icons.album_outlined,
                  title: song.albumTitle,
                  onTap: () {
                    close();
                    ContentMenus.openAlbum(rootCtx, ref, song);
                  },
                ),
            ]),
          if (isMusic)
            FlowMenuGroup(title: 'Recommendations', rows: [
              FlowMenuRow(
                icon: Icons.block_rounded,
                title: "Don't play this again",
                supporting: 'Keeps it out of mixes and autoplay',
                destructive: true,
                onTap: () => hideTrack(context, ref),
              ),
            ]),
          FlowMenuGroup(title: 'More', rows: [
            FlowMenuRow(
              icon: Icons.info_outline_rounded,
              title: isLiveRadio ? 'Stream info' : 'Details',
              supporting: 'Quality, source and more',
              onTap: () {
                close();
                showSongDetailsSheet(rootCtx, ref, song, activeDuration: activeDuration);
              },
            ),
            FlowMenuRow(
              icon: Icons.image_outlined,
              title: isLiveRadio ? 'Save logo' : 'Save cover',
              onTap: () => saveArtwork(context, logo: isLiveRadio),
            ),
            if (isMusic)
              FlowMenuRow(
                icon: Icons.refresh_rounded,
                title: 'Refetch details',
                supporting: 'Cover, album and lyrics again',
                onTap: () => refetch(context, ref, themeColor),
              ),
          ]),
        ],
      ),
    );
  }

  /// Saves the cover (a station's [logo]) to Pictures/Auvy.
  Future<void> saveArtwork(BuildContext context, {required bool logo}) async {
    HapticService.selection();
    Navigator.pop(context);
    AnimatedToast.message(logo ? 'Saving station logo…' : 'Saving cover art…');
    final r = await ArtworkExportService.saveCover(song);
    if (r.error != null) {
      AnimatedToast.message(r.error!);
    } else {
      AnimatedToast.message(ArtworkExportService.savedLocationLabel(r.path));
    }
  }

  /// "Don't play this track again".
  void hideTrack(BuildContext context, WidgetRef ref) {
    HapticService.heavy();
    Navigator.pop(context);
    ref.read(playerProvider.notifier).dontRecommend(song);
    AnimatedToast.show(context,
        text: '${song.title} hidden',
        icon: Icons.block_rounded,
        color: Colors.redAccent);
  }

  /// Delegates to the shared sheet (see [showAddToPlaylistSheet]).
  void showPlaylistSelector(BuildContext context, WidgetRef ref, Color themeColor) {
    final rootCtx = Navigator.of(context, rootNavigator: true).context;
    Navigator.pop(context); // close the player menu first
    showAddToPlaylistSheet(rootCtx, ref, song, themeColor);
  }
}



