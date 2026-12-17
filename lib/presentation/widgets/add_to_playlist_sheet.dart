import 'package:flutter/material.dart';
import 'package:auvy/presentation/widgets/item_transfer_overlay.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/presentation/widgets/animated_toast.dart';
import 'package:auvy/presentation/widgets/auvy_image.dart';
import 'package:auvy/presentation/widgets/auvy_search_field.dart';
import 'package:auvy/providers/library_provider.dart';
import 'package:auvy/services/haptic_service.dart';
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
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  void _setQuery(String v) => setState(() => _query = v);

  /// Same signature `addSongToPlaylist` dedupes on (id OR title+artist), so the
  /// tick shown here matches exactly what a tap would do.
  bool _contains(List<Song> songs, Song song) {
    final sig =
        '${song.title.toLowerCase().trim()}|${song.artist.toLowerCase().trim()}';
    return songs.any((s) =>
        s.id == song.id ||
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

  /// Removes [_adding] from [playlistTitle] (matching by id OR title+artist,
  /// the same signature [_contains] checks); true when at least one was removed.
  bool _removeAll(String playlistTitle) {
    final notifier = ref.read(libraryProvider.notifier);
    final current = ref.read(libraryProvider).playlistSongs[playlistTitle] ?? const <Song>[];
    final targetIds = <String>{};
    for (final target in _adding) {
      final sig =
          '${target.title.toLowerCase().trim()}|${target.artist.toLowerCase().trim()}';
      for (final existing in current) {
        if (existing.id == target.id ||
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
    AnimatedToast.show(
      context,
      text: 'Removed from $playlistTitle',
      icon: Icons.playlist_remove_rounded,
      color: widget.themeColor,
      startOffset: widget.toastOrigin,
    );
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
    AnimatedToast.show(
      context,
      text: added ? 'Added to $playlistTitle' : 'Already in $playlistTitle',
      icon: added ? Icons.playlist_add_check_rounded : Icons.info_outline,
      color: widget.themeColor,
      startOffset: widget.toastOrigin,
    );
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
    notifier.addPlaylist(title);
    for (final s in adding) {
      notifier.addSongToPlaylist(title, s);
    }
    if (!mounted) return;
    ItemTransferOverlay.toLibrary(context,
        imageUrl: widget.song.image,
        accent: widget.themeColor,
        origin: widget.toastOrigin);
    Navigator.pop(context);
    AnimatedToast.show(
      context,
      text: 'Created $title',
      icon: Icons.playlist_add_check_rounded,
      color: widget.themeColor,
      startOffset: widget.toastOrigin,
    );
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
    final all = library.allItems
        .where((i) =>
            !i.isSystemFolder && i.category == LibraryCategory.playlist)
        .toList();
    final q = _query.trim().toLowerCase();
    final playlists = q.isEmpty
        ? all
        : all.where((p) => p.title.toLowerCase().contains(q)).toList();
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
  Widget _flowSheet(LibraryState library, List<LibraryItem> playlists, bool showFilter,
      String q, double keyboard, double pinned) {
    final tones = AccentTones.of(widget.themeColor);
    final media = MediaQuery.of(context);
    final ceiling = media.size.height * 0.65;
    final usable = media.size.height - keyboard - 24;
    final capped = (ceiling < usable ? ceiling : usable).clamp(0.0, ceiling);

    final create = Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Material(
        color: tones.scheme.secondaryContainer,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: _createAndAdd,
          child: SizedBox(
            height: 56,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.add_rounded, color: tones.scheme.onSecondaryContainer, size: 24),
                const SizedBox(width: 8),
                Text('Create new playlist',
                    style: TextStyle(
                        color: tones.scheme.onSecondaryContainer,
                        fontSize: 16,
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
      decoration: const BoxDecoration(
        color: AppColors.modalPanel,
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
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
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Add to playlist',
                    style: TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w400)),
                const SizedBox(height: 2),
                Text(widget.song.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Colors.white.withValues(alpha: 0.6), fontSize: 14)),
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
              padding: EdgeInsets.only(top: 8, bottom: media.padding.bottom),
              children: [
                if (playlists.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 16, 24, 16),
                    child: Text(
                      q.isEmpty ? 'No playlists yet' : 'No playlist matches “$_query”',
                      style: TextStyle(color: Colors.white.withValues(alpha: 0.7), fontSize: 14),
                    ),
                  ),
                for (final p in playlists)
                  Builder(builder: (_) {
                    final songs = library.playlistSongs[p.title] ?? const <Song>[];
                    final already = _adding.every((s) => _contains(songs, s));
                    return InkWell(
                      onTap: () => already ? _remove(p.title) : _add(p.title),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                        child: Row(
                          children: [
                            AuvyImage(path: p.image, width: 56, height: 56, borderRadius: 8),
                            const SizedBox(width: 16),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(p.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 16,
                                          fontWeight: FontWeight.w500)),
                                  const SizedBox(height: 4),
                                  Text(songs.length == 1 ? '1 song' : '${songs.length} songs',
                                      style: TextStyle(
                                          color: Colors.white.withValues(alpha: 0.6), fontSize: 12)),
                                ],
                              ),
                            ),
                            const SizedBox(width: 12),
                            Icon(
                              already ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
                              size: 28,
                              color: already ? tones.primary : Colors.white.withValues(alpha: 0.7),
                            ),
                          ],
                        ),
                      ),
                    );
                  }),
                create,
              ],
            ),
          ),
        ],
      ),
    );
  }
}


