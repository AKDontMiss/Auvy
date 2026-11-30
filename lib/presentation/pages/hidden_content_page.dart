import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/presentation/widgets/animated_toast.dart';
import 'package:auvy/presentation/widgets/auvy_image.dart';
import 'package:auvy/presentation/widgets/dynamic_background.dart';
import 'package:auvy/providers/intelligence_provider.dart';
import 'package:auvy/providers/player_provider.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/services/haptic_service.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:auvy/presentation/widgets/flow_menu.dart';
import 'package:auvy/presentation/widgets/settings_kit.dart';

// Hidden content. Shows the union of both dislike layers (player blacklist and
// intelligence blacklist) so nothing stays invisibly blocked, and Restore goes
// through PlayerNotifier.unhideSong, which clears both layers and any active
// failure block.

class HiddenContentPage extends ConsumerWidget {
  const HiddenContentPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = ref.watch(themeProvider);
    final blacklistedIds = ref.watch(intelligenceProvider.select((i) => i.blacklistedIds));
    final trackMetadata = ref.watch(intelligenceProvider.select((i) => i.trackMetadata));
    final playerBlacklist = ref.watch(playerProvider.select((p) => p.blacklistedIds));

    // Union of both persisted dislike layers.
    final allIds = <String>{...blacklistedIds, ...playerBlacklist};
    final hidden = allIds.map((id) {
      return trackMetadata[id] ??
          Song(id: id, title: 'Unknown track', artist: 'Not in your library', image: '');
    }).toList()
      ..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));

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
                subtitle: hidden.length == 1 ? '1 song' : '${hidden.length} songs'),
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
      ref.read(playerProvider.notifier).unhideAll(hidden);
      AnimatedToast.message('All songs restored');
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
                  if (hidden.isNotEmpty)
                    IconButton(
                      tooltip: 'More options',
                      icon: const Icon(Icons.more_vert_rounded, color: Colors.white),
                      onPressed: pageMenu,
                    ),
                ],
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
                                width: 96,
                                height: 96,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                    color: tones.surfaceHigh, borderRadius: BorderRadius.circular(28)),
                                child: Icon(Icons.visibility_off_outlined,
                                    size: 44, color: Colors.white.withValues(alpha: 0.7)),
                              ),
                              const SizedBox(height: 12),
                              Text('Nothing hidden',
                                  style: TextStyle(color: Colors.white.withValues(alpha: 0.7), fontSize: 16)),
                              const SizedBox(height: 12),
                              Text("Songs you mark \"Don't play this again\" show up here.",
                                  textAlign: TextAlign.center,
                                  style: TextStyle(color: Colors.white.withValues(alpha: 0.7), fontSize: 14)),
                            ],
                          ),
                        ),
                      )
                    : ListView(
                        physics: const BouncingScrollPhysics(),
                        padding: const EdgeInsets.only(bottom: 180),
                        children: [
                          // What hiding does, as Flow's tonal note.
                          Container(
                            margin: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                            padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
                            decoration: BoxDecoration(
                                color: tones.surfaceHigh, borderRadius: BorderRadius.circular(24)),
                            child: Row(
                              children: [
                                Icon(Icons.block_rounded, color: tones.primary, size: 22),
                                const SizedBox(width: 14),
                                Expanded(
                                  child: Text(
                                    'Hidden songs never play, never join your queue and are never '
                                    'suggested, and their artist is suggested less, until you restore them.',
                                    style: TextStyle(
                                        color: Colors.white.withValues(alpha: 0.8), fontSize: 14, height: 1.4),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          for (final song in hidden)
                            _HiddenTile(
                              song: song,
                              tones: tones,
                              onRestore: () {
                                HapticService.selection();
                                ref.read(playerProvider.notifier).unhideSong(song);
                                AnimatedToast.message('${song.title} restored');
                              },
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

/// Flow's list row (72 tall, a 56 cover, dimmed because the song is
/// blocked), with a tonal Restore at the end.
class _HiddenTile extends StatelessWidget {
  final Song song;
  final AccentTones tones;
  final VoidCallback onRestore;

  const _HiddenTile({required this.song, required this.tones, required this.onRestore});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 72,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox.square(
                dimension: 56,
                child: song.image.isNotEmpty
                    ? Opacity(
                        opacity: 0.55,
                        child: AuvyImage(path: song.image, width: 56, height: 56, fit: BoxFit.cover))
                    : ColoredBox(
                        color: tones.surfaceHigh,
                        child: Icon(Icons.music_off_rounded, color: Colors.white.withValues(alpha: 0.5), size: 24),
                      ),
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(song.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w500)),
                  const SizedBox(height: 4),
                  Text(song.displayArtist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: Colors.white.withValues(alpha: 0.6), fontSize: 12)),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Material(
              color: tones.secondaryContainer,
              shape: const StadiumBorder(),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: onRestore,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
                  child: Text('Restore',
                      style: TextStyle(
                          color: tones.onSecondaryContainer, fontSize: 14, fontWeight: FontWeight.w600)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
