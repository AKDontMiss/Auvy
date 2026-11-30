import 'package:flutter/material.dart';
import 'package:auvy/presentation/desktop/desktop_wide.dart';
import 'package:auvy/presentation/widgets/now_playing_row.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/presentation/desktop/desktop_shell.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:auvy/presentation/widgets/content_menus.dart';
import 'package:auvy/presentation/widgets/flow_row_surface.dart';
import 'package:auvy/presentation/widgets/flow_sheet.dart';
import 'package:auvy/presentation/widgets/flow_track_lanes.dart';
import 'package:auvy/presentation/widgets/hub_kit.dart';
import 'package:auvy/providers/conform_provider.dart';
import 'package:auvy/providers/player_provider.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/providers/view_count_provider.dart';
import 'package:auvy/services/haptic_service.dart';

/// A Home section's full song list ("Take it easy", "All hits", …), Flow's
/// "see all" page (ArtistItemsScreen): the small top bar, then the songs as
/// rows with a menu each. Play and Shuffle sit above the list.
///
/// A section title is a mood or a mix, not an artist, so this lists its songs
/// rather than searching for an artist of that name.
class SectionPage extends ConsumerWidget with DesktopWidePage {
  final String title;
  final List<Song> songs;

  const SectionPage({super.key, required this.title, required this.songs});

  /// Plays [queue] from [index]. A section is always opened from Home, so the
  /// player names Home as the kind of place and the section as its name.
  void _play(WidgetRef ref, List<Song> queue, int index) {
    if (queue.isEmpty) return;
    ref
        .read(playerProvider.notifier)
        .playSong(queue[index], newQueue: queue, index: index, source: 'Home', locationName: title);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tones = AccentTones.of(ref.watch(themeProvider));

    return HubListPage(
      title: title,
      subtitle: "${songs.length} ${songs.length == 1 ? 'song' : 'songs'}",
      // Play and Shuffle, then the songs: one column on a phone, as many as
      // the page holds on a computer.
      body: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: DesktopShell.capActions(
                context,
                Row(
                  children: [
                    Expanded(
                      child: FlowButton(
                        label: 'Play',
                        icon: Icons.play_arrow_rounded,
                        filled: true,
                        tones: tones,
                        onTap: songs.isEmpty ? null : () => _play(ref, songs, 0),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FlowButton(
                        label: 'Shuffle',
                        icon: Icons.shuffle_rounded,
                        tones: tones,
                        onTap: songs.isEmpty ? null : () => _play(ref, songs.toList()..shuffle(), 0),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          DesktopShell.rowsSliver(
            context,
            itemCount: songs.length,
            itemBuilder: (context, index) {
              // Conform a few rows ahead. See [warmAhead].
              warmAhead(ref, songs, index);
              return _SectionRow(
                song: songs[index],
                onTap: () {
                  HapticService.light();
                  _play(ref, songs, index);
                },
              );
            },
          ),
          const SliverToBoxAdapter(child: SizedBox(height: 140)),
        ],
      ),
    );
  }
}

/// One song of the list: Flow's track row with its menu button, and the play
/// count where it is known.
class _SectionRow extends ConsumerWidget {
  final Song song;
  final VoidCallback onTap;
  const _SectionRow({required this.song, required this.onTap});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Play count, the same field on every page. See [watchTrackViews].
    final views = watchTrackViews(ref, song.id, song.viewCount);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: FlowRowSurface(
        child: NowPlayingRowBackground(
          rowId: song.id,
          title: song.title,
          artist: song.displayArtist,
          duration: song.duration,
          radius: 0,
          child: Row(
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: FlowTrackRow(song: song, onTap: onTap),
                ),
              ),
              if (views != null)
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Text(views, style: TextStyle(color: Colors.white.withValues(alpha: 0.66), fontSize: 11.5)),
                ),
              IconButton(
                tooltip: 'More',
                icon: Icon(Icons.more_vert_rounded, color: Colors.white.withValues(alpha: 0.72)),
                onPressed: () => ContentMenus.showSongMenu(context, song, ref),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
