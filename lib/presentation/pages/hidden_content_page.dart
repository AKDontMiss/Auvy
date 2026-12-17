import 'package:flutter/material.dart';
import 'package:auvy/presentation/desktop/desktop_shell.dart';
import 'package:auvy/presentation/desktop/desktop_wide.dart';
import 'package:auvy/presentation/widgets/search_back_scope.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/presentation/widgets/animated_toast.dart';
import 'package:auvy/presentation/widgets/auvy_image.dart';
import 'package:auvy/presentation/widgets/auvy_search_field.dart';
import 'package:auvy/presentation/widgets/dynamic_background.dart';
import 'package:auvy/presentation/widgets/flow_row_surface.dart';
import 'package:auvy/presentation/widgets/swipe_action_tile.dart';
import 'package:auvy/providers/intelligence_provider.dart';
import 'package:auvy/providers/player_provider.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/services/haptic_service.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:auvy/presentation/theme/auvy_tokens.dart';
import 'package:auvy/presentation/widgets/flow_menu.dart';
import 'package:auvy/presentation/widgets/settings_kit.dart';

// Hidden content. Shows the union of both dislike layers (player blacklist and
// intelligence blacklist) so nothing stays invisibly blocked, and Restore goes
// through PlayerNotifier.unhideSong, which clears both layers and any active
// failure block.

class HiddenContentPage extends ConsumerStatefulWidget with DesktopWidePage {
  const HiddenContentPage({super.key});

  @override
  ConsumerState<HiddenContentPage> createState() => _HiddenContentPageState();
}

class _HiddenContentPageState extends ConsumerState<HiddenContentPage> {
  String _query = '';
  final TextEditingController _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = ref.watch(themeProvider);
    final blacklistedIds = ref.watch(intelligenceProvider.select((i) => i.blacklistedIds));
    final trackMetadata = ref.watch(intelligenceProvider.select((i) => i.trackMetadata));
    final playerBlacklist = ref.watch(playerProvider.select((p) => p.blacklistedIds));

    // Union of both persisted dislike layers.
    final allIds = <String>{...blacklistedIds, ...playerBlacklist};
    final allHidden = allIds.map((id) {
      return trackMetadata[id] ??
          Song(id: id, title: 'Unknown track', artist: 'Not in your library', image: '');
    }).toList()
      ..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));

    final q = _query.trim().toLowerCase();
    final hidden = q.isEmpty
        ? allHidden
        : allHidden
            .where((s) =>
                s.title.toLowerCase().contains(q) ||
                s.displayArtist.toLowerCase().contains(q))
            .toList();

    final tones = AccentTones.of(theme);

    Future<void> pageMenu() async {
      HapticService.selection();
      final picked = await showFlowMenu<String>(context, builder: (sheet) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FlowMenuHeader(
                title: 'Hidden songs',
                subtitle: allHidden.length == 1 ? '1 song' : '${allHidden.length} songs'),
            FlowMenuGroup(rows: [
              FlowMenuRow(
                icon: Icons.restore_rounded,
                title: 'Restore all',
                supporting: 'They can play and be suggested again',
                onTap: () => Navigator.pop(sheet, 'all'),
              ),
            ]),
          ],
        );
      });
      if (picked != 'all' || !context.mounted) return;
      HapticService.medium();
      ref.read(playerProvider.notifier).unhideAll(allHidden);
      AnimatedToast.message('All songs restored');
    }

    void restoreSong(Song song) {
      HapticService.selection();
      ref.read(playerProvider.notifier).unhideSong(song);
      AnimatedToast.message('${song.title} restored');
    }

    return DynamicBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: SafeArea(
          bottom: false,
          child: Column(
            children: [
              AuvyPageHeader(
                title: 'Hidden songs',
                actions: [
                  if (allHidden.isNotEmpty) ...[
                    Container(
                      margin: const EdgeInsets.only(right: 4),
                      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                      decoration: BoxDecoration(
                        color: theme.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '${allHidden.length}',
                        style: TextStyle(
                          color: theme,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'More options',
                      icon: const Icon(Icons.more_vert_rounded, color: Colors.white),
                      onPressed: pageMenu,
                    ),
                  ],
                ],
              ),
              if (allHidden.length >= 6 || _query.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
                  // Back with text typed clears it first.
                  child: SearchBackScope(
                    active: _query.isNotEmpty,
                    onClear: () {
                      _searchCtrl.clear();
                      setState(() => _query = '');
                    },
                    child: AuvySearchField(
                    controller: _searchCtrl,
                    hint: 'Search hidden songs',
                    onChanged: (v) => setState(() => _query = v),
                    trailing: _query.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear search',
                            icon: const Icon(Icons.close_rounded, color: Colors.white70, size: 18),
                            onPressed: () {
                              _searchCtrl.clear();
                              setState(() => _query = '');
                            },
                          ),
                  ),
                  ),
                ),
              Expanded(
                child: hidden.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(32),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 80,
                                height: 80,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: AuvyTokens.raised,
                                  borderRadius: BorderRadius.circular(24),
                                  border: Border.all(color: tones.primary.withValues(alpha: 0.16)),
                                ),
                                child: Icon(
                                  q.isNotEmpty ? Icons.search_off_rounded : Icons.visibility_off_outlined,
                                  size: 38,
                                  color: tones.primary.withValues(alpha: 0.85),
                                ),
                              ),
                              const SizedBox(height: 14),
                              Text(
                                q.isNotEmpty ? 'No matches for "$_query"' : 'Nothing hidden',
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                    color: Colors.white, fontSize: 16, fontWeight: FontWeight.w600),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                q.isNotEmpty
                                    ? 'Try a different song title or artist name.'
                                    : "Songs you mark \"Don't play this again\" show up here.",
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                    color: Colors.white.withValues(alpha: 0.6), fontSize: 13.5, height: 1.4),
                              ),
                            ],
                          ),
                        ),
                      )
                    : CustomScrollView(
                        physics: const BouncingScrollPhysics(),
                        slivers: [
                          SliverToBoxAdapter(
                            child: Container(
                              margin: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                              decoration: BoxDecoration(
                                color: AuvyTokens.raised,
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(color: tones.primary.withValues(alpha: 0.14)),
                              ),
                              child: Row(
                                children: [
                                  Icon(Icons.visibility_off_rounded, color: tones.primary, size: 18),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Text(
                                      'Hidden songs are skipped in playback, queues and recommendations until restored.',
                                      style: TextStyle(
                                        color: Colors.white.withValues(alpha: 0.72),
                                        fontSize: 12.5,
                                        height: 1.35,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          SliverPadding(
                            padding: EdgeInsets.symmetric(
                              horizontal: DesktopShell.computer(context) ? 8 : 14,
                            ),
                            sliver: DesktopShell.rowsSliver(
                              context,
                              itemCount: hidden.length,
                              itemBuilder: (_, i) => Padding(
                                padding: const EdgeInsets.symmetric(vertical: 3),
                                child: _HiddenTile(
                                  song: hidden[i],
                                  themeColor: theme,
                                  tones: tones,
                                  onRestore: () => restoreSong(hidden[i]),
                                ),
                              ),
                            ),
                          ),
                          SliverToBoxAdapter(
                            child: SizedBox(
                              height: DesktopShell.computer(context) ? 120 : 180,
                            ),
                          ),
                        ],
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// On-theme hidden track row inside [FlowRowSurface] + [SwipeActionTile]:
/// dimmed artwork with badge, Restore pill button, and swipe-right to restore.
class _HiddenTile extends StatelessWidget {
  final Song song;
  final Color themeColor;
  final AccentTones tones;
  final VoidCallback onRestore;

  const _HiddenTile({
    required this.song,
    required this.themeColor,
    required this.tones,
    required this.onRestore,
  });

  @override
  Widget build(BuildContext context) {
    return FlowRowSurface(
      enabled: true,
      radius: 14,
      child: Material(
        color: AuvyTokens.raised,
        child: SwipeActionTile(
          swipeId: 'hidden_${song.id}',
          leftAction: SwipeAction(
            icon: Icons.restore_rounded,
            label: 'Restore',
            color: themeColor,
            onTap: (_) => onRestore(),
          ),
          child: SizedBox(
            height: 68,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  Stack(
                    clipBehavior: Clip.none,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: SizedBox.square(
                          dimension: 50,
                          child: song.image.isNotEmpty
                              ? Opacity(
                                  opacity: 0.52,
                                  child: AuvyImage(
                                      path: song.image, width: 50, height: 50, fit: BoxFit.cover),
                                )
                              : Container(
                                  color: Colors.white.withValues(alpha: 0.06),
                                  child: Icon(Icons.music_off_rounded,
                                      color: Colors.white.withValues(alpha: 0.45), size: 22),
                                ),
                        ),
                      ),
                      Positioned(
                        right: -3,
                        bottom: -3,
                        child: Container(
                          padding: const EdgeInsets.all(2.5),
                          decoration: const BoxDecoration(
                            color: Color(0xFF141418),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(Icons.visibility_off_rounded,
                              size: 12, color: Colors.white.withValues(alpha: 0.65)),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          song.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          song.displayArtist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.56),
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Material(
                    color: themeColor.withValues(alpha: 0.14),
                    shape: StadiumBorder(
                      side: BorderSide(color: themeColor.withValues(alpha: 0.35)),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: onRestore,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                        child: Text(
                          'Restore',
                          style: TextStyle(
                            color: tones.primary,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
