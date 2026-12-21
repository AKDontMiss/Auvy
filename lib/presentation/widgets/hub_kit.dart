import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/providers/theme_provider.dart';

import 'package:auvy/presentation/desktop/desktop_hover.dart';
import 'package:auvy/presentation/desktop/desktop_shell.dart';
import 'package:auvy/presentation/desktop/desktop_tokens.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:auvy/presentation/widgets/auvy_image.dart';
import 'package:auvy/presentation/widgets/interactive_pressable.dart';
import 'package:auvy/presentation/widgets/skeleton_loader.dart';
import 'package:auvy/services/haptic_service.dart';
import 'package:auvy/services/listening_policy.dart';

/// The pieces the browse hubs (Podcasts, Audiobooks, Live Radio) are built
/// from, so the three read as one design: section titles, horizontal rails of
/// covers, and a grid of category tiles.

/// A section title, with "See all" when the rail is a preview of a longer list.
class HubTitle extends StatelessWidget {
  final String text;
  final VoidCallback? onSeeAll;
  final Color? accent;
  const HubTitle(this.text, {super.key, this.onSeeAll, this.accent});

  @override
  Widget build(BuildContext context) {
    // The computer layout: a calmer weight, and "See all" in the text's own
    // colour rather than the accent.
    {
      // Flow's shelf header (the home page's): 22 regular, and when it opens
      // the whole list, the header itself is the button, an arrow at its end.
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 22, 12, 10),
        child: Semantics(
          button: onSeeAll != null,
          label: text,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onSeeAll == null
                ? null
                : () {
                    HapticService.selection();
                    onSeeAll!();
                  },
            child: Row(
              children: [
                Expanded(
                  child: Text(text,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          color: Colors.white, fontSize: 22, fontWeight: FontWeight.w500)),
                ),
                if (onSeeAll != null)
                  const Icon(Icons.arrow_forward_rounded, color: Colors.white, size: 24),
              ],
            ),
          ),
        ),
      );
    }
  }
}

/// One tile in a [HubRail].
class HubRailItem {
  final Widget art;
  final String title;
  final String subtitle;

  /// A coloured dot on the cover (something new).
  final bool dot;

  /// A chart position badge.
  final int? rank;

  /// The subtitle in the accent colour (a chapter in progress, say).
  final bool highlight;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  const HubRailItem({
    required this.art,
    required this.title,
    required this.onTap,
    this.subtitle = '',
    this.dot = false,
    this.rank,
    this.highlight = false,
    this.onLongPress,
  });
}

/// Square artwork for a rail or a row: an image path, rounded.
Widget hubArt(String path, {double size = 112, double radius = 12}) =>
    AuvyImage(path: path, width: size, height: size, borderRadius: radius, decodeWidth: (size * 2.2).round());

/// A titled horizontal row of covers. Built lazily, so a long rail costs only
/// what is on screen.
class HubRail extends StatelessWidget {
  final String title;
  final List<HubRailItem> items;
  final Color accent;
  final VoidCallback? onSeeAll;
  final double size;
  const HubRail({
    super.key,
    required this.title,
    required this.items,
    required this.accent,
    this.onSeeAll,
    this.size = 112,
  });

  /// A phone draws the default rail at the home shelf's card size.
  static double sizeFor(BuildContext context, double size) =>
      size == 112 ? 136 : size;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    final size = sizeFor(context, this.size);
    final computer = DesktopShell.computer(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        HubTitle(title, onSeeAll: onSeeAll, accent: accent),
        DesktopHorizontalRail(
          height: size + (computer ? 78 : 62),
          builder: (context, ctrl) => ListView.separated(
            controller: ctrl,
            scrollDirection: Axis.horizontal,
            clipBehavior: computer ? Clip.none : Clip.hardEdge,
            padding: EdgeInsets.fromLTRB(16, computer ? 10 : 0, 16, computer ? 8 : 0),
            itemCount: items.length,
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (_, i) => _RailTile(item: items[i], accent: accent, size: size),
          ),
        ),
      ],
    );
  }
}

class _RailTile extends StatelessWidget {
  final HubRailItem item;
  final Color accent;
  final double size;
  const _RailTile({required this.item, required this.accent, required this.size});

  @override
  Widget build(BuildContext context) {
    return DesktopHover(
      builder: (context, hovered) => InteractivePressable(
        scaleDown: 0.95,
        borderRadius: BorderRadius.circular(16),
        onTap: () {
          HapticService.light();
          item.onTap();
        },
        onLongPress: item.onLongPress,
        child: SizedBox(
          width: size,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  SizedBox(
                    width: size,
                    height: size,
                    // Flow's card corners on a phone; StreameX lift, rim glow and
                    // 700 ms inner zoom on a computer.
                    child: StreamexArtworkHover(
                      hovered: hovered,
                      artwork: item.art,
                      borderRadius: 16,
                      width: size,
                      height: size,
                    ),
                  ),
                if (item.rank != null)
                  Positioned(
                    left: 6,
                    top: 6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                          color: AccentTones.of(accent).scheme.secondaryContainer,
                          borderRadius: BorderRadius.circular(8)),
                      child: Text('${item.rank}',
                          style: TextStyle(
                              color: AccentTones.of(accent).scheme.onSecondaryContainer,
                              fontSize: AuvyTokens.fontXs,
                              fontWeight: FontWeight.w600)),
                    ),
                  ),
                if (item.dot)
                  Positioned(
                    right: -3,
                    top: -3,
                    child: Container(
                      width: 14,
                      height: 14,
                      decoration: BoxDecoration(
                        color: accent,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.black, width: 2),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Text(item.title,
                maxLines: item.subtitle.isEmpty ? 2 : 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontSize: AuvyTokens.fontLg, fontWeight: FontWeight.w400)),
            if (item.subtitle.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(item.subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      color: item.highlight
                          ? (AccentTones.of(accent).primary)
                          : (AuvyTokens.textSecondary),
                      fontSize: AuvyTokens.fontMd)),
            ],
            ],
          ),
        ),
      ),
    );
  }
}

/// A rail-shaped placeholder while a rail's list loads.
class HubRailSkeleton extends StatelessWidget {
  final String title;
  final double size;
  const HubRailSkeleton({super.key, required this.title, this.size = 112});

  @override
  Widget build(BuildContext context) {
    final size = HubRail.sizeFor(context, this.size);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        HubTitle(title),
        SizedBox(
          height: size + (62),
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            physics: const NeverScrollableScrollPhysics(),
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: 4,
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (_, __) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SkeletonLoader(
                    width: size, height: size, borderRadius: 16),
                const SizedBox(height: 8),
                SkeletonLoader(width: size * 0.8, height: 11, borderRadius: 5),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Rows of placeholder art and text while a list loads. Shrink-wrapped and
/// not scrollable, so it sits in a page body or above other content alike.
class HubRowsSkeleton extends StatelessWidget {
  final int rows;
  final double art;
  const HubRowsSkeleton({super.key, this.rows = 8, this.art = 52});

  @override
  Widget build(BuildContext context) {
    // As many columns as the rows it stands in for (see DesktopShell.rows).
    return LayoutBuilder(builder: (context, box) {
      final columns = DesktopShell.computer(context) ? DesktopShell.rowColumns(box.maxWidth) : 1;
      return ListView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        itemCount: rows,
        itemBuilder: (_, __) => Row(children: [
          for (var c = 0; c < columns; c++) ...[
            if (c > 0) const SizedBox(width: 24),
            Expanded(child: _row()),
          ],
        ]),
      );
    });
  }

  Widget _row() => Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Row(
          children: [
            SkeletonLoader(width: art, height: art, borderRadius: 10),
            const SizedBox(width: 12),
            const Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SkeletonLoader(width: 180, height: 12, borderRadius: 6),
                  SizedBox(height: 8),
                  SkeletonLoader(width: 100, height: 10, borderRadius: 5),
                ],
              ),
            ),
          ],
        ),
      );
}

/// One category tile. Its look comes from its content: [preview] loads a few
/// cover images from inside the category (the top shows, books or playlists),
/// shown fanned on the tile; [color] is the category's own colour where the
/// catalogue gives one, else one derived from its name. [more] draws it plain
/// with an arrow ("All categories").
class HubTile {
  final String label;
  final VoidCallback onTap;
  final Color? color;
  final Future<List<String>> Function()? preview;

  /// Names the preview in the session cache: the same label can be a podcast
  /// category and a book genre ("Fiction"), with different covers.
  final String? previewKey;
  final bool more;
  const HubTile(this.label, this.onTap,
      {this.color, this.preview, this.previewKey, this.more = false});
}

/// A stable colour for a name, so a category keeps its colour across visits
/// without a hand-made palette.
Color colorForName(String name) {
  var h = 0;
  for (final c in name.codeUnits) {
    h = (h * 31 + c) & 0x7fffffff;
  }
  return HSLColor.fromAHSL(1, (h % 360).toDouble(), 0.5, 0.42).toColor();
}

/// A grid of category tiles, as a sliver (the hubs are CustomScrollViews).
class HubCategoryGrid extends StatelessWidget {
  final List<HubTile> tiles;
  final double aspectRatio;
  const HubCategoryGrid({super.key, required this.tiles, this.aspectRatio = 2.2});

  @override
  Widget build(BuildContext context) {
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      // Two across on a phone. In the computer layout, as many as fit at a
      // tile size made for a mouse, so a wide window adds columns rather than
      // stretching two tiles across it.
      sliver: SliverGrid(
              // Flow's moods and genres: two across, 12 apart, each a 56-tall
              // tonal button.
              // Two across on a phone, as many as fit on a wide window.
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 260,
                mainAxisSpacing: 12,
                crossAxisSpacing: 12,
                mainAxisExtent: 56,
              ),
              delegate: SliverChildListDelegate([
                for (final (i, t) in tiles.indexed) HubMoodButton(tile: t, index: i),
              ]),
            ),
    );
  }
}

/// Flow's mood button (MusicMoodButton): a fully rounded tonal button, 56
/// tall, its label on one line. The tones take turns by place, primary,
/// secondary, tertiary container, all from the accent, so a grid reads as one
/// palette rather than a colour per name.
class HubMoodButton extends ConsumerWidget {
  const HubMoodButton({super.key, required this.tile, required this.index});
  final HubTile tile;
  final int index;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = AccentTones.of(ref.watch(themeProvider)).scheme;
    final (container, content) = switch (index % 3) {
      0 => (scheme.primaryContainer, scheme.onPrimaryContainer),
      1 => (scheme.secondaryContainer, scheme.onSecondaryContainer),
      _ => (scheme.tertiaryContainer, scheme.onTertiaryContainer),
    };
    return StreamexTiltCard(
      borderRadius: BorderRadius.circular(28),
      maxTiltDeg: 6.0,
      hoverScale: 1.03,
      restBorderAlpha: 0.0,
      showRestShadow: false,
      child: Material(
        color: container,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          hoverColor: DesktopShell.computer(context) ? Colors.transparent : null,
          highlightColor: DesktopShell.computer(context) ? Colors.transparent : null,
          onTap: () {
            HapticService.light();
            tile.onTap();
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Flexible(
                  child: Text(tile.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: content, fontSize: 14, fontWeight: FontWeight.w600)),
                ),
                if (tile.more) ...[
                  const SizedBox(width: 6),
                  Icon(Icons.arrow_forward_rounded, size: 18, color: content),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One tile: a gradient in its colour, its label, and up to two covers from
/// inside it. Previews are fetched once per session (built lazily, so only the
/// tiles scrolled to cost anything).
class HubCategoryTile extends StatefulWidget {
  final HubTile tile;
  const HubCategoryTile({super.key, required this.tile});

  static const int _maxPreviewEntries = 64;
  static final Map<String, Future<List<String>>> _previews = {};

  @override
  State<HubCategoryTile> createState() => _HubCategoryTileState();
}

class _HubCategoryTileState extends State<HubCategoryTile> {
  Future<List<String>>? _preview;

  @override
  void initState() {
    super.initState();
    final t = widget.tile;
    if (t.preview != null && !t.more) {
      final key = t.previewKey ?? t.label;
      final existing = HubCategoryTile._previews[key];
      if (existing != null) {
        _preview = existing;
      } else if (!ListeningPolicy.offlineMode) {
        if (HubCategoryTile._previews.length >= HubCategoryTile._maxPreviewEntries) {
          HubCategoryTile._previews.remove(HubCategoryTile._previews.keys.first);
        }
        late final Future<List<String>> future;
        future = t.preview!().then((list) {
          if (list.isEmpty && identical(HubCategoryTile._previews[key], future)) {
            HubCategoryTile._previews.remove(key);
          }
          return list;
        }).catchError((_) {
          if (identical(HubCategoryTile._previews[key], future)) {
            HubCategoryTile._previews.remove(key);
          }
          return const <String>[];
        });
        HubCategoryTile._previews[key] = future;
        _preview = future;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final tile = widget.tile;
    final plain = tile.more;
    final t = plain ? Colors.white : (tile.color ?? colorForName(tile.label));
    return _flowTile(tile, t, plain);
  }
}

extension on _HubCategoryTileState {
  /// Flow's flat tile: one tone (the category's colour mixed into the dark
  /// page), 16 corners, no border or shadow; the covers sit straight in the
  /// corner, overlapping a little.
  Widget _flowTile(HubTile tile, Color t, bool plain) {
    final fill = plain
        ? Colors.white.withValues(alpha: 0.08)
        : Color.alphaBlend(t.withValues(alpha: 0.42), const Color(0xFF141414));
    return StreamexTiltCard(
      borderRadius: BorderRadius.circular(16),
      maxTiltDeg: 8.0,
      hoverScale: 1.03,
      restBorderAlpha: 0.0,
      showRestShadow: false,
      child: InteractivePressable(
        scaleDown: 0.96,
        borderRadius: BorderRadius.circular(16),
        onTap: () {
          HapticService.light();
          tile.onTap();
        },
        child: ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: ColoredBox(
            color: fill,
            child: LayoutBuilder(builder: (context, box) {
              final art = (box.maxHeight * 0.6).clamp(32.0, 80.0);
              return Stack(
                children: [
                  if (_preview != null)
                    Positioned(
                      right: 8,
                      bottom: 8,
                      child: FutureBuilder<List<String>>(
                        future: _preview,
                        builder: (_, snap) {
                          final images = (snap.data ?? const <String>[])
                              .where((u) => u.isNotEmpty)
                              .take(2)
                              .toList();
                          if (images.isEmpty) return const SizedBox.shrink();
                          return SizedBox(
                            width: art + (images.length - 1) * art * 0.4,
                            height: art,
                            child: Stack(
                              children: [
                                for (final (i, url) in images.reversed.indexed)
                                  Positioned(
                                    right: i * art * 0.4,
                                    child: hubArt(url, size: art, radius: 8),
                                  ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(tile.label,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  color: Colors.white, fontSize: 15, fontWeight: FontWeight.w500)),
                        ),
                        if (plain)
                          const Icon(Icons.arrow_forward_rounded, color: Colors.white70, size: 20),
                      ],
                    ),
                  ),
                ],
              );
            }),
          ),
        ),
      ),
    );
  }
}

/// A plain page (back button, title, a quiet line under it) for a "See all"
/// list or a category.
class HubListPage extends StatelessWidget {
  final String title;
  final String? subtitle;
  final Widget body;
  final Widget? background;
  const HubListPage({super.key, required this.title, required this.body, this.subtitle, this.background});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        titleSpacing: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AuvyTokens.pageTitle),
            if (subtitle != null)
              Text(subtitle!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: AuvyTokens.fontSm, color: AuvyTokens.textSecondary)),
          ],
        ),
      ),
      body: body,
    );
  }
}
