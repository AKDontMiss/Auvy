import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:auvy/presentation/theme/auvy_tokens.dart';
import 'package:auvy/providers/player_provider.dart';

/// Where the music comes from, above the player: the playlist's or album's
/// own name when there is one, else the source as it is named ("Search",
/// "Android Auto"), on its own under "Now playing". Never lower-cased: sources include
/// names (Auvy, Last.fm, Listen Together) that would read wrong. The phones'
/// player and the computer's now-playing view show the same line.
///
/// Its own widget so only this line rebuilds when the collection changes:
/// the player page watching the location would rebuild the whole page.
class PlayingFromLabel extends ConsumerWidget {
  const PlayingFromLabel({super.key});

  /// The line's text for a [source] kind and an optional collection name.
  static String textFor(String source, String? location) {
    final name = location?.trim() ?? '';
    return name.isNotEmpty ? name : source.trim();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final source = ref.watch(playerProvider.select((p) => p.playbackSource));
    final location = ref.watch(playerProvider.select((p) => p.locationName));
    return Text(
      textFor(source, location),
      textAlign: TextAlign.center,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: AuvyTokens.playingFrom,
    );
  }
}
