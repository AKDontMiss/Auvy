import 'package:flutter/material.dart';
import 'package:auvy/presentation/widgets/item_transfer_overlay.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/presentation/widgets/animated_toast.dart';
import 'package:auvy/presentation/widgets/auvy_image.dart';
import 'package:auvy/presentation/widgets/auvy_search_field.dart';
import 'package:auvy/logic/playlist_ranker.dart';
import 'package:auvy/providers/intelligence_provider.dart';
import 'package:auvy/providers/library_provider.dart';
import 'package:auvy/services/haptic_service.dart';
import 'package:auvy/services/search_service.dart';
import 'package:auvy/core/app_colors.dart';
import 'package:auvy/presentation/desktop/desktop_popup.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:auvy/presentation/theme/auvy_tokens.dart';

/// "Add to playlist": one implementation for the whole app (track menu, player
/// menu, and the swipe action on search, album and artist pages).
///
///  • The track is in the header, so after a swipe you can see which row it was.
///  • "New playlist" is the first row, so an empty library isn't a dead end.
///  • Playlists that already hold the track are marked with a filled bookmark
///    and tapping one removes the track from that playlist.
///  • A filter appears once there are enough playlists to need one.
///
/// [toastOrigin] is the tap/swipe position, so the confirmation animates out of
/// the touched row.
void showAddToPlaylistSheet(
  BuildContext context,
  WidgetRef ref,
  Song song,
  Color themeColor, {
  Offset? toastOrigin,
  List<Song>? songs,
}) {
  showAdaptiveSheet(
    context: context,
    // Root navigator: tab-level sheets render UNDER the mini-player overlay in
    // MainLayout's stack, so the bar covered the sheet's bottom rows.
    useRootNavigator: true,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (ctx) => _AddToPlaylistSheet(
      song: song,
      songs: songs,
      themeColor: themeColor,
      toastOrigin: toastOrigin,
    ),
  );
}

class _AddToPlaylistSheet extends ConsumerStatefulWidget {
  final Song song;

  /// A whole album or playlist to add, in order; [song] stands for it in the
  /// sheet's header. Null: [song] alone.
  final List<Song>? songs;
  final Color themeColor;
  final Offset? toastOrigin;

  const _AddToPlaylistSheet({
    required this.song,
    this.songs,
    required this.themeColor,
    this.toastOrigin,
  });

  @override
  ConsumerState<_AddToPlaylistSheet> createState() =>
      _AddToPlaylistSheetState();
}

class _AddToPlaylistSheetState extends ConsumerState<_AddToPlaylistSheet> {
  final TextEditingController _filter = TextEditingController();
  String _query = '';

  /// Below this many playlists a filter field costs more height than the
  /// scanning it saves.
  static const int _filterThreshold = 7;

  @override
  void initState() {
    super.initState();
    PlaylistActivityStore.instance.ensureLoaded().then((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  void _setQuery(String v) => setState(() => _query = v);

  /// Same signature `addSongToPlaylist` dedupes on (id, learned twin id, OR
  /// title+artist), so the tick shown here matches exactly what a tap would do.
  bool _contains(List<Song> songs, Song song) {
    final twins = SearchService.knownTwinIds(song.id);
    final sig =
        '${song.title.toLowerCase().trim()}|${song.artist.toLowerCase().trim()}';
    return songs.any((s) =>
        s.id == song.id ||
        twins.contains(s.id) ||
        '${s.title.toLowerCase().trim()}|${s.artist.toLowerCase().trim()}' ==
            sig);
  }

  /// What a tap adds: the whole list, or the one song.
  List<Song> get _adding => widget.songs ?? [widget.song];

  /// Adds [_adding] to [playlistTitle]; true when at least one was new there.
  bool _addAll(String playlistTitle) {
    final notifier = ref.read(libraryProvider.notifier);
    var any = false;
    for (final s in _adding) {
      if (notifier.addSongToPlaylist(playlistTitle, s)) any = true;
    }
    return any;
  }

  /// Removes [_adding] from [playlistTitle] (matching by id, learned twin id,
  /// OR title+artist — the same signature [_contains] checks); true when at
  /// least one was removed.
  bool _removeAll(String playlistTitle) {
    final notifier = ref.read(libraryProvider.notifier);
    final current = ref.read(libraryProvider).playlistSongs[playlistTitle] ?? const <Song>[];
    final targetIds = <String>{};
    for (final target in _adding) {
      final twins = SearchService.knownTwinIds(target.id);
      final sig =
          '${target.title.toLowerCase().trim()}|${target.artist.toLowerCase().trim()}';
      for (final existing in current) {
        if (existing.id == target.id ||
            twins.contains(existing.id) ||
            '${existing.title.toLowerCase().trim()}|${existing.artist.toLowerCase().trim()}' ==
                sig) {
          targetIds.add(existing.id);
        }
      }
    }
    var any = false;
    for (final id in targetIds) {
      if (notifier.removeSongFromPlaylist(playlistTitle, id) >= 0) any = true;
    }
    return any;
  }

  void _remove(String playlistTitle) {
    HapticService.selection();
    final removed = _removeAll(playlistTitle);
    Navigator.pop(context);
    if (!removed) return;
    AnimatedToast.message('Removed from $playlistTitle');
  }

  void _add(String playlistTitle) {
    HapticService.selection();
    final added = _addAll(playlistTitle);
    // BEFORE the pop: the root overlay outlives this sheet, but its context does
    // not. Only on a real add — a duplicate did not go anywhere.
    if (added) {
      ItemTransferOverlay.toLibrary(context,
          imageUrl: widget.song.image,
          accent: widget.themeColor,
          origin: widget.toastOrigin);
    }
    Navigator.pop(context);
    AnimatedToast.message(
        added ? 'Added to $playlistTitle' : 'Already in $playlistTitle');
  }

  Future<void> _createAndAdd() async {
    HapticService.selection();
    // Read before the dialog: what this sheet adds must not depend on the
    // sheet still being there when the name comes back.
    final notifier = ref.read(libraryProvider.notifier);
    final adding = _adding;
    final name = await _askForName();
    if (name == null || name.trim().isEmpty) return;
    final title = name.trim();
    if (!notifier.addPlaylist(title)) {
      AnimatedToast.message('A playlist named "$title" already exists');
      return;
    }
    for (final s in adding) {
      notifier.addSongToPlaylist(title, s);
    }
    if (!mounted) return;
    ItemTransferOverlay.toLibrary(context,
        imageUrl: widget.song.image,
        accent: widget.themeColor,
        origin: widget.toastOrigin);
    Navigator.pop(context);
    AnimatedToast.message('Created $title');
  }

  Future<String?> _askForName() {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      useRootNavigator: true,
      builder: (dctx) => AlertDialog(
        // Surface/shape/typography come from ThemeData.dialogTheme. See main.dart.
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('New playlist',
            style: TextStyle(color: Colors.white, fontSize: 18)),
        content: TextField(
          controller: controller,
          autofocus: true,
          style: AuvyTokens.field(const TextStyle(color: Colors.white)),
          cursorColor: widget.themeColor,
          textCapitalization: TextCapitalization.sentences,
          // The action key already creates the playlist; declaring `done` is
          // what makes the key SAY so instead of offering a newline.
          textInputAction: TextInputAction.done,
          onSubmitted: (v) => Navigator.pop(dctx, v),
          decoration: InputDecoration(
            hintText: 'Playlist name',
            hintStyle: AuvyTokens.field(const TextStyle(color: Colors.white60)),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx),
            child: const Text('Cancel',
                style: TextStyle(color: Colors.white54)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dctx, controller.text),
            child: Text('Create',
                style: TextStyle(
                    color: widget.themeColor, fontWeight: FontWeight.w600)),
          ),
        ],
      ),
      // Disposed after the fade-out — disposing while the dialog is still
      // animating away throws "used after disposed".
    ).whenComplete(() => Future.delayed(
        const Duration(milliseconds: 600), controller.dispose));
  }

  @override
  Widget build(BuildContext context) {
    // watch, not read: creating a playlist from inside this sheet must make it
    // appear in the list underneath.
    final library = ref.watch(libraryProvider);
    final artistGenres =
        ref.watch(intelligenceProvider.select((i) => i.artistGenres));
    final recentTopics =
        ref.watch(intelligenceProvider.select((i) => i.recentTopics));
    final currentContext = recentTopics.isNotEmpty ? recentTopics.first : '';
    final all = library.allItems
        .where((i) =>
            !i.isSystemFolder && i.category == LibraryCategory.playlist)
        .toList();
    final ranked = PlaylistRanker.rank(
      playlists: all,
      playlistSongs: library.playlistSongs,
      addingSongs: _adding,
      activity: PlaylistActivityStore.instance.snapshot(),
      artistGenres: artistGenres,
      currentContext: currentContext,
      containsCheck: _contains,
    );
    final q = _query.trim().toLowerCase();
    final playlists = q.isEmpty
        ? ranked
        : ([
            ...ranked.where((r) => r.item.title.toLowerCase().startsWith(q)),
            ...ranked.where((r) =>
                !r.item.title.toLowerCase().startsWith(q) &&
                r.item.title.toLowerCase().contains(q)),
          ]);
    final showFilter = all.length >= _filterThreshold;

    // Keep the sheet steady while typing in the filter:
    //
    // 1. Once the filter is shown, the sheet's height depends only on the keyboard,
    //    not on how many playlists match, so it doesn't shrink and slide with each
    //    keystroke. Without a filter the sheet stays content-sized.
    // 2. A modal bottom sheet stays anchored to the bottom of the screen, so the
    //    bottom margin (viewInsets.bottom, the keyboard height, updated every frame
    //    while it animates) lifts it above the keyboard. Height is measured against
    //    the space above the keyboard so the two fit on screen.
    final media = MediaQuery.of(context);
    final keyboard = media.viewInsets.bottom;
    final ceiling = media.size.height * 0.7;
    final usable = media.size.height - keyboard - 24;
    final pinned = ceiling < usable ? ceiling : usable;

    {
      return _flowSheet(library, playlists, showFilter, q, keyboard, pinned);
    }

  }
}

extension on _AddToPlaylistSheetState {
  /// Flow's "Add to playlist": the handle, the title (the track under it, so
  /// a swipe shows which row it was), a divider, the playlists as list rows
  /// ending in a bookmark (filled in the accent where the track already is),
  /// and "Create new playlist" as a tonal button after them.
  Widget _flowSheet(LibraryState library, List<RankedPlaylistOption> playlists, bool showFilter,
      String q, double keyboard, double pinned) {
    final tones = AccentTones.of(widget.themeColor);
    final inPopup = DesktopPopupScope.of(context);
    final media = MediaQuery.of(context);
    final ceiling = media.size.height * (inPopup ? 0.72 : 0.65);
    final usable = media.size.height - keyboard - 24;
    final capped = (ceiling < usable ? ceiling : usable).clamp(0.0, ceiling);
    final subtitleText = (widget.songs != null && widget.songs!.length > 1)
        ? '${widget.song.title} · ${widget.songs!.length} songs'
        : widget.song.title;

    final create = Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        10,
        16,
        (inPopup ? 14 : media.padding.bottom + 12),
      ),
      child: Material(
        color: tones.scheme.secondaryContainer,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: _createAndAdd,
          child: SizedBox(
            height: inPopup ? 46 : 54,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.add_rounded, color: tones.scheme.onSecondaryContainer, size: 22),
                const SizedBox(width: 8),
                Text('Create new playlist',
                    style: TextStyle(
                        color: tones.scheme.onSecondaryContainer,
                        fontSize: inPopup ? 14.5 : 16,
                        fontWeight: FontWeight.w500)),
              ],
            ),
          ),
        ),
      ),
    );

    return Container(
      margin: EdgeInsets.only(bottom: keyboard),
      height: showFilter ? capped : null,
      constraints: BoxConstraints(maxHeight: capped),
      decoration: BoxDecoration(
        color: AppColors.modalPanel,
        borderRadius: inPopup
            ? BorderRadius.zero
            : const BorderRadius.vertical(top: Radius.circular(28)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!inPopup)
            Padding(
              padding: const EdgeInsets.only(top: 22, bottom: 6),
              child: Center(
                child: Container(
                  width: 32,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ),
          Padding(
            padding: EdgeInsets.fromLTRB(24, inPopup ? 18 : 16, inPopup ? 16 : 24, 14),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Add to playlist',
                          style: TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w400)),
                      const SizedBox(height: 2),
                      Text(subtitleText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: Colors.white.withValues(alpha: 0.6), fontSize: 14)),
                    ],
                  ),
                ),
                if (inPopup)
                  IconButton(
                    tooltip: 'Close',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.close_rounded,
                        color: Colors.white.withValues(alpha: 0.65), size: 20),
                    onPressed: () => Navigator.pop(context),
                  ),
              ],
            ),
          ),
          Divider(height: 1, thickness: 1, color: Colors.white.withValues(alpha: 0.12)),
          if (showFilter)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: AuvySearchField(
                controller: _filter,
                hint: 'Find a playlist',
                onChanged: _setQuery,
              ),
            ),
          Flexible(
            child: ListView(
              shrinkWrap: !showFilter,
              physics: const ClampingScrollPhysics(),
              padding: const EdgeInsets.symmetric(vertical: 8),
              children: [
                if (playlists.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 16, 24, 16),
                    child: Text(
                      q.isEmpty ? 'No playlists yet' : 'No playlist matches “$_query”',
                      style: TextStyle(color: Colors.white.withValues(alpha: 0.7), fontSize: 14),
                    ),
                  ),
                for (final entry in playlists)
                  Builder(builder: (_) {
                    final p = entry.item;
                    final songs = library.playlistSongs[p.title] ?? const <Song>[];
                    final already = _adding.every((s) => _contains(songs, s));
                    final countLabel =
                        songs.length == 1 ? '1 song' : '${songs.length} songs';
                    return InkWell(
                      onTap: () => already ? _remove(p.title) : _add(p.title),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                        child: Row(
                          children: [
                            AuvyImage(path: p.image, width: 52, height: 52, borderRadius: 8),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(p.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 15.5,
                                          fontWeight: FontWeight.w500)),
                                  const SizedBox(height: 3),
                                  Text.rich(
                                    TextSpan(
                                      children: [
                                        TextSpan(
                                          text: countLabel,
                                          style: TextStyle(
                                            color: Colors.white.withValues(alpha: 0.6),
                                            fontSize: 12,
                                          ),
                                        ),
                                        if (entry.cue != null) ...[
                                          TextSpan(
                                            text: ' · ',
                                            style: TextStyle(
                                              color: Colors.white.withValues(alpha: 0.60),
                                              fontSize: 12,
                                            ),
                                          ),
                                          TextSpan(
                                            text: entry.cue!,
                                            style: TextStyle(
                                              color: tones.primary.withValues(alpha: 0.9),
                                              fontSize: 12,
                                              fontWeight: FontWeight.w500,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 12),
                            Icon(
                              already ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
                              size: 26,
                              color: already ? tones.primary : Colors.white.withValues(alpha: 0.7),
                            ),
                          ],
                        ),
                      ),
                    );
                  }),
              ],
            ),
          ),
          Divider(height: 1, thickness: 1, color: Colors.white.withValues(alpha: 0.08)),
          create,
        ],
      ),
    );
  }
}


