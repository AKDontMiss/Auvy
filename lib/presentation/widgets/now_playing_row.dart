import 'package:flutter/material.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/logic/track_identity.dart';
import 'package:auvy/presentation/widgets/playing_equalizer.dart';
import 'package:auvy/providers/player_provider.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/services/search_service.dart';

/// Whether a track row is the one currently playing (shown as the equalizer
/// over its artwork and an accent-coloured title), shared by every track list.
///
/// Matching uses [isSameTrack] rather than the id alone: the same recording
/// can have a different id on an album than in the playlist it was played
/// from, so call sites pass the title and artist too.
bool _isCurrent(PlayerState ps, _RowRef row) {
  final playing = ps.currentSong;
  if (playing == null) return false;
  if (SearchService.isSameOrTwin(playing.id, row.rowId) ||
      SearchService.isSameOrTwin(playing.id, row.altId)) {
    return true;
  }
  return isSameTrack(
    playingId: playing.id,
    playingTitle: playing.title,
    playingArtist: playing.displayArtist,
    rowId: row.rowId,
    rowAltId: row.altId,
    rowTitle: row.title,
    rowArtist: row.artist,
    // The tie-breaker for a solo track and a same-named collaboration, whose
    // titles and primary artist are identical once normalised. Both are display
    // strings and either may be absent, which the rule treats as "no evidence"
    // rather than as disagreement — see isSameTrack.
    playingDurationMs: durationMsFromDisplayString(playing.duration),
    rowDurationMs: durationMsFromDisplayString(row.duration),
  );
}

/// What a row knows about itself, so both widgets ask the same question.
class _RowRef {
  final String rowId;
  final String? altId;
  final String title;
  final String artist;
  final String duration;
  const _RowRef(this.rowId, this.altId, this.title, this.artist, this.duration);
}

/// A track title that turns the accent colour while it is the current track.
///
/// Deliberately does NOT require `isPlaying`: a paused track is still the one
/// the user is on, and dropping the highlight on pause makes the list look like
/// it lost its place. The equalizer is what conveys play/pause.
class NowPlayingTitle extends ConsumerWidget {
  final String title;
  final String rowId;
  final String? altId;
  /// The row's artist. Optional only because a few rows genuinely have none;
  /// pass it wherever it exists — without it a same-titled track by a different
  /// artist can match.
  final String artist;
  /// The row's own runtime, as the display string a Song carries.
  /// Optional: absent means 'no evidence', never 'different'.
  final String duration;
  final TextStyle? style;
  final int maxLines;
  final TextAlign? textAlign;

  const NowPlayingTitle({
    super.key,
    required this.title,
    required this.rowId,
    this.altId,
    this.artist = '',
    this.duration = '',
    this.style,
    this.maxLines = 1,
    this.textAlign,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // select() — a whole-provider watch rebuilt every visible tile on each
    // periodic PlayerState write (position ticks included).
    final bool isCurrent = ref.watch(playerProvider
        .select((ps) =>
            _isCurrent(ps, _RowRef(rowId, altId, title, artist, duration))));
    final TextStyle base = style ?? const TextStyle(color: Colors.white);
    return Text(
      title,
      style: isCurrent
          ? base.copyWith(
              color: ref.watch(themeProvider), fontWeight: FontWeight.w600)
          : base,
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
      textAlign: textAlign,
    );
  }
}

/// The scrim over a row's artwork while it is the current item: a spinner
/// while it loads, moving bars while it plays, still bars while paused, so
/// the row picked is marked from the tap on.
///
/// Stack this over the artwork at the same size; it collapses to nothing when
/// the row is not the current one, so it costs a `SizedBox.shrink()` per row.
class NowPlayingArtOverlay extends ConsumerWidget {
  final String rowId;
  final String? altId;
  final String title;
  final String artist;
  /// See NowPlayingTitle.duration.
  final String duration;
  final double size;
  final double borderRadius;
  final double barSize;

  const NowPlayingArtOverlay({
    super.key,
    required this.rowId,
    this.altId,
    this.title = '',
    this.artist = '',
    this.duration = '',
    this.size = 48,
    this.borderRadius = 8,
    this.barSize = 10,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // 0 not current, 1 loading, 2 playing, 3 paused.
    final int state = ref.watch(playerProvider.select((ps) {
      if (!_isCurrent(ps, _RowRef(rowId, altId, title, artist, duration))) return 0;
      if (ps.isLoading) return 1;
      return ps.isPlaying ? 2 : 3;
    }));
    if (state == 0) return const SizedBox.shrink();
    final accent = ref.watch(themeProvider);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: Colors.black.withOpacity(0.45),
        borderRadius: BorderRadius.circular(borderRadius),
      ),
      child: Center(
        child: state == 1
            ? SizedBox(
                width: barSize * 1.4,
                height: barSize * 1.4,
                child: CircularProgressIndicator(strokeWidth: 2, color: accent),
              )
            : PlayingEqualizer(size: barSize, color: accent, playing: state == 2),
      ),
    );
  }
}

/// A row's background while it is the current item, the same tonal fill
/// everywhere (Flow marks the playing track this way): from the tap on,
/// whether it is loading, playing or paused. Wrap a track row in it.
class NowPlayingRowBackground extends ConsumerWidget {
  final String rowId;
  final String? altId;
  final String title;
  final String artist;
  final String duration;
  final double radius;
  final Widget child;

  const NowPlayingRowBackground({
    super.key,
    required this.rowId,
    this.altId,
    this.title = '',
    this.artist = '',
    this.duration = '',
    this.radius = 12,
    required this.child,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bool isCurrent = ref.watch(playerProvider
        .select((ps) => _isCurrent(ps, _RowRef(rowId, altId, title, artist, duration))));
    final fill = AccentTones.of(ref.watch(themeProvider)).scheme.secondaryContainer;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
      decoration: BoxDecoration(
        color: isCurrent ? fill : fill.withValues(alpha: 0),
        borderRadius: BorderRadius.circular(radius),
      ),
      child: child,
    );
  }
}

/// Whether a row is the current item (loading, playing or paused), by the
/// same match as [NowPlayingTitle]. For rows that light their own surface.
bool watchIsCurrentRow(WidgetRef ref,
        {required String rowId,
        String? altId,
        String title = '',
        String artist = '',
        String duration = ''}) =>
    ref.watch(playerProvider
        .select((ps) => _isCurrent(ps, _RowRef(rowId, altId, title, artist, duration))));

/// The fill of the current item's row, the same everywhere.
Color nowPlayingRowFill(WidgetRef ref) =>
    AccentTones.of(ref.watch(themeProvider)).scheme.secondaryContainer;
