import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/logic/media_kind.dart';
import 'package:auvy/presentation/theme/auvy_tokens.dart';
import 'package:auvy/providers/connectivity_provider.dart';
import 'package:auvy/providers/lyrics_provider.dart';
import 'package:auvy/services/lyrics_service.dart';
import 'package:auvy/services/lyrics_translation_service.dart';

/// Searches for [song]'s lyrics again, landing on a different source than
/// the last attempt: the rotation memory is kept, since clearing what the
/// last attempt picked is what made repeated searches return the same answer
/// (see LyricsService.clearCacheForSong).
Future<void> refetchLyrics(WidgetRef ref, Song song) async {
  await LyricsService().clearCacheForSong(
    song.id,
    title: song.title,
    artist: song.artist,
    keepSourceRotation: true,
  );
  LyricsTranslationService().clearCache();
  ref.read(lyricsRefreshTriggerProvider.notifier).state++;
  ref.invalidate(lyricsProvider);
}

/// Where lyrics would be when there are none: says why, and when the search
/// failed (rather than the track being instrumental) offers a fresh one. The
/// phones' player and the computer's now-playing view show the same thing.
class NoLyricsView extends ConsumerStatefulWidget {
  const NoLyricsView({super.key, required this.song, required this.fetchFailed});

  final Song song;

  /// The search found nothing, as opposed to a confirmed instrumental.
  final bool fetchFailed;

  @override
  ConsumerState<NoLyricsView> createState() => _NoLyricsViewState();
}

class _NoLyricsViewState extends ConsumerState<NoLyricsView> {
  bool _refetching = false;

  @override
  void didUpdateWidget(covariant NoLyricsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.song.id != widget.song.id || oldWidget.fetchFailed != widget.fetchFailed) {
      _refetching = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final failed = widget.fetchFailed;
    final offline = ref.watch(connectivityProvider.select((c) => c.isOffline));
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            failed ? Icons.lyrics_outlined : Icons.music_note_outlined,
            size: 56,
            color: AuvyTokens.textMuted,
          ),
          const SizedBox(height: 16),
          Text(
            // A podcast's words are its transcript, which most shows don't publish.
            !failed
                ? 'This track is instrumental'
                : widget.song.mediaKind == MediaKind.podcast
                    ? 'No transcript for this episode'
                    : offline
                        ? 'Lyrics unavailable offline'
                        : 'No lyrics found',
            style: AuvyTokens.message,
          ),
          if (failed) ...[
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: _refetching
                  ? null
                  : () async {
                      setState(() => _refetching = true);
                      try {
                        await refetchLyrics(ref, widget.song);
                      } finally {
                        if (mounted) setState(() => _refetching = false);
                      }
                    },
              icon: _refetching
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2, color: AuvyTokens.textPrimary),
                    )
                  : const Icon(Icons.refresh_rounded, size: 18),
              label: Text(_refetching ? 'Searching…' : 'Search again'),
              style: FilledButton.styleFrom(
                backgroundColor: AuvyTokens.raised,
                foregroundColor: AuvyTokens.textPrimary,
                disabledBackgroundColor: AuvyTokens.hover,
                disabledForegroundColor: AuvyTokens.textSecondary,
                textStyle: AuvyTokens.rowTitle,
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                shape: const StadiumBorder(side: BorderSide(color: AuvyTokens.hairline)),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
