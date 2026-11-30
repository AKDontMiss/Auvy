import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/presentation/widgets/add_to_playlist_sheet.dart';
import 'package:auvy/presentation/widgets/animated_toast.dart';
import 'package:auvy/presentation/widgets/content_menus.dart';
import 'package:auvy/presentation/widgets/flow_menu.dart';
import 'package:auvy/providers/player_provider.dart';
import 'package:auvy/providers/theme_provider.dart';

/// An album's or a playlist's menu rows: only what the page's own buttons
/// don't already do (playing, shuffling and queueing are on the page): a
/// radio from it, adding all of its songs to another playlist, its link.
/// [close] closes the menu first. Nothing while [songs] is empty.
Widget collectionPlayGroup(
  BuildContext context,
  WidgetRef ref, {
  required List<Song> songs,
  required String source,
  required String name,
  required VoidCallback close,
  String? artistName,
  String? link,
}) {
  if (songs.isEmpty) return const SizedBox.shrink();
  final count = songs.length == 1 ? '1 song' : '${songs.length} songs';
  // One artist: a credit naming several ("A, B") is a radio of the first,
  // as the song menu's is (ContentMenus.radioArtistOf).
  final credit = (artistName?.trim().isNotEmpty ?? false)
      ? artistName!.trim()
      : songs.first.displayArtist;
  final radioArtist = ContentMenus.splitArtists(credit).firstOrNull ?? credit;
  return Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      FlowMenuGroup(rows: [
        FlowMenuRow(
          icon: Icons.radio_rounded,
          title: 'Start radio',
          supporting: 'Songs like $radioArtist, endlessly',
          onTap: () async {
            close();
            final queued = await ref.read(playerProvider.notifier).startArtistRadio(
                  artistId: radioArtist,
                  artistName: radioArtist,
                  source: source,
                );
            if (queued == 0) AnimatedToast.message('No radio available for $radioArtist');
          },
        ),
        FlowMenuRow(
          icon: Icons.playlist_add_rounded,
          title: 'Add to playlist',
          supporting: 'All $count',
          onTap: () {
            close();
            showAddToPlaylistSheet(
                context,
                ref,
                // The sheet names what it adds: the album or playlist, and its count.
                songs.first.copyWith(title: '$name · $count'),
                ref.read(themeProvider),
                songs: songs);
          },
        ),
      ]),
      if (link?.isNotEmpty ?? false)
        FlowMenuGroup(title: 'More', rows: [
          if (link?.isNotEmpty ?? false)
            FlowMenuRow(
              icon: Icons.link_rounded,
              title: 'Copy link',
              onTap: () {
                close();
                Clipboard.setData(ClipboardData(text: link!));
                AnimatedToast.message('Link copied');
              },
            ),
        ]),
    ],
  );
}
