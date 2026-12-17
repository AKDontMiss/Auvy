import 'package:flutter/material.dart';
import 'package:auvy/presentation/desktop/desktop_shell.dart';
import 'package:auvy/presentation/desktop/desktop_wide.dart';
import 'package:auvy/presentation/widgets/search_back_scope.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:auvy/presentation/theme/auvy_tokens.dart';
import 'package:auvy/presentation/widgets/animated_toast.dart';
import 'package:auvy/presentation/widgets/auvy_image.dart';
import 'package:auvy/presentation/widgets/auvy_search_field.dart';
import 'package:auvy/presentation/widgets/content_menus.dart';
import 'package:auvy/presentation/widgets/dynamic_background.dart';
import 'package:auvy/presentation/widgets/flow_menu.dart';
import 'package:auvy/presentation/widgets/flow_row_surface.dart';
import 'package:auvy/presentation/widgets/hold_to_open.dart';
import 'package:auvy/presentation/widgets/settings_kit.dart';
import 'package:auvy/providers/player_provider.dart';
import 'package:auvy/providers/search_provider.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/services/haptic_service.dart';
import 'package:auvy/services/recognition_history.dart';

/// Everything Auvy has identified, newest first, under day headers (Flow's
/// lists). Recognition without a log is a feature you can only use in the
/// moment: the song identified in a shop is gone once the sheet closes. This
/// is the other half of it.
class RecognitionHistoryPage extends ConsumerStatefulWidget with DesktopWidePage {
  const RecognitionHistoryPage({super.key});

  @override
  ConsumerState<RecognitionHistoryPage> createState() => _RecognitionHistoryPageState();
}

class _RecognitionHistoryPageState extends ConsumerState<RecognitionHistoryPage> {
  List<RecognitionEntry>? _entries;
  String? _resolving;
  String _query = '';
  final TextEditingController _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final e = await RecognitionHistory.load();
    if (mounted) setState(() => _entries = e);
  }

  /// A recognition carries only a title and artist (no YouTube id), so the
  /// song is found by search: the result whose title and artist match what
  /// was heard, not simply the first (often a cover, a remix or a video).
  Future<Song?> _find(RecognitionEntry e) async {
    final songs = await ref.read(searchServiceProvider).search('${e.title} ${e.artist}'.trim(), 'track');
    if (songs.isEmpty) return null;
    String norm(String s) => s
        .toLowerCase()
        .replaceAll(RegExp(r'\(.*?\)|\[.*?\]'), ' ')
        .replaceAll(RegExp(r'[^a-z0-9 ]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final title = norm(e.title);
    final artist = norm(e.artist);
    bool titleMatches(Song s) {
      final t = norm(s.title);
      return t == title || t.startsWith(title) || title.startsWith(t);
    }

    bool artistMatches(Song s) {
      if (artist.isEmpty) return true;
      final a = norm(s.artist);
      return a.contains(artist) || artist.contains(a) ||
          ContentMenus.splitArtists(s.artist).any((n) => artist.contains(norm(n)));
    }

    return songs.where((s) => titleMatches(s) && artistMatches(s)).firstOrNull ??
        songs.where(titleMatches).firstOrNull ??
        songs.first;
  }

  Future<void> _play(RecognitionEntry e) async {
    if (_resolving != null) return;
    HapticService.selection();
    setState(() => _resolving = '${e.title}|${e.at.millisecondsSinceEpoch}');
    try {
      final song = await _find(e);
      if (!mounted) return;
      if (song == null) {
        AnimatedToast.message("Couldn't find this song");
        return;
      }
      ref.read(playerProvider.notifier).playSong(song, source: 'Recognition history');
    } catch (_) {
      if (mounted) AnimatedToast.message('Something went wrong. Try again.');
    } finally {
      if (mounted) setState(() => _resolving = null);
    }
  }

  Future<void> _openMenu(RecognitionEntry e) async {
    if (_resolving != null) return;
    HapticService.medium();
    setState(() => _resolving = '${e.title}|${e.at.millisecondsSinceEpoch}');
    try {
      final song = await _find(e);
      if (!mounted) return;
      if (song == null) {
        AnimatedToast.message("Couldn't find this song");
        return;
      }
      ContentMenus.showSongMenu(context, song, ref);
    } catch (_) {
      if (mounted) AnimatedToast.message("Couldn't find this song");
    } finally {
      if (mounted) setState(() => _resolving = null);
    }
  }

  Future<void> _showPageMenu() async {
    HapticService.selection();
    final picked = await showFlowMenu<String>(context, builder: (sheet) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const FlowMenuHeader(title: 'Recognised songs', subtitle: 'What Auvy heard around you'),
          FlowMenuGroup(rows: [
            FlowMenuRow(
              icon: Icons.delete_outline_rounded,
              title: 'Clear all',
              supporting: 'Removes every song Auvy has identified',
              destructive: true,
              onTap: () => Navigator.pop(sheet, 'clear'),
            ),
          ]),
        ],
      );
    });
    if (picked != 'clear' || !mounted) return;
    await RecognitionHistory.clear();
    await _load();
    AnimatedToast.message('Recognised songs cleared');
  }

  static String _ago(DateTime at) {
    final d = DateTime.now().difference(at);
    if (d.inMinutes < 1) return 'Just now';
    if (d.inMinutes < 60) return '${d.inMinutes} min ago';
    if (d.inHours < 24) return '${d.inHours} h ago';
    final h = at.hour == 0 ? 12 : (at.hour > 12 ? at.hour - 12 : at.hour);
    return '$h:${at.minute.toString().padLeft(2, '0')} ${at.hour < 12 ? 'AM' : 'PM'}';
  }

  static String _day(DateTime d) {
    final now = DateTime.now();
    final diff = DateTime(now.year, now.month, now.day).difference(DateTime(d.year, d.month, d.day)).inDays;
    if (diff == 0) return 'Today';
    if (diff == 1) return 'Yesterday';
    const week = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
    if (diff < 7) return week[d.weekday - 1];
    const months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August',
        'September', 'October', 'November', 'December'];
    return '${months[d.month - 1]} ${d.day}, ${d.year}';
  }

  @override
  Widget build(BuildContext context) {
    final themeColor = ref.watch(themeProvider);
    final tones = AccentTones.of(themeColor);
    final allEntries = _entries;
    final q = _query.trim().toLowerCase();
    final entries = allEntries == null
        ? null
        : (q.isEmpty
            ? allEntries
            : allEntries
                .where((e) =>
                    e.title.toLowerCase().contains(q) ||
                    e.artist.toLowerCase().contains(q))
                .toList());

    final computer = DesktopShell.computer(context);
    final grouped = <String, List<RecognitionEntry>>{};
    if (entries != null) {
      for (final e in entries) {
        grouped.putIfAbsent(_day(e.at), () => []).add(e);
      }
    }

    return DynamicBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: SafeArea(
          bottom: false,
          child: Column(
            children: [
              AuvyPageHeader(
                title: 'Recognised songs',
                actions: [
                  if (allEntries != null && allEntries.isNotEmpty) ...[
                    Container(
                      margin: const EdgeInsets.only(right: 4),
                      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                      decoration: BoxDecoration(
                        color: themeColor.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '${allEntries.length}',
                        style: TextStyle(
                          color: themeColor,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'More options',
                      icon: const Icon(Icons.more_vert_rounded, color: Colors.white),
                      onPressed: _showPageMenu,
                    ),
                  ],
                ],
              ),
              if (allEntries != null && (allEntries.length >= 6 || _query.isNotEmpty))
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
                    hint: 'Search recognised songs',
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
                child: entries == null
                    ? Center(
                        child: SizedBox.square(
                          dimension: 24,
                          child: CircularProgressIndicator(strokeWidth: 2.2, color: tones.primary),
                        ),
                      )
                    : entries.isEmpty
                        ? _empty(tones, filtered: q.isNotEmpty)
                        : CustomScrollView(
                            physics: const BouncingScrollPhysics(),
                            slivers: [
                              for (final g in grouped.entries) ...[
                                SliverToBoxAdapter(
                                  child: Padding(
                                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            g.key,
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 15,
                                              fontWeight: FontWeight.w700,
                                              letterSpacing: -0.2,
                                            ),
                                          ),
                                        ),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 8, vertical: 2),
                                          decoration: BoxDecoration(
                                            color: themeColor.withValues(alpha: 0.14),
                                            borderRadius: BorderRadius.circular(999),
                                          ),
                                          child: Text(
                                            '${g.value.length}',
                                            style: TextStyle(
                                              color: themeColor,
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.w600,
                                              fontFeatures: const [FontFeature.tabularFigures()],
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                SliverPadding(
                                  padding: EdgeInsets.symmetric(
                                    horizontal: computer ? 8 : 14,
                                  ),
                                  sliver: DesktopShell.rowsSliver(
                                    context,
                                    itemCount: g.value.length,
                                    itemBuilder: (_, i) => Padding(
                                      padding: const EdgeInsets.symmetric(vertical: 3),
                                      child: _row(g.value[i], tones, themeColor),
                                    ),
                                  ),
                                ),
                              ],
                              SliverToBoxAdapter(
                                child: SizedBox(height: computer ? 120 : 180),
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

  /// On-theme empty state: rounded card icon + clear hint.
  Widget _empty(AccentTones tones, {bool filtered = false}) => Center(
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
                  filtered ? Icons.search_off_rounded : Icons.graphic_eq_rounded,
                  size: 38,
                  color: tones.primary.withValues(alpha: 0.85),
                ),
              ),
              const SizedBox(height: 14),
              Text(
                filtered ? 'No matches for "$_query"' : 'Nothing recognised yet',
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              Text(
                filtered
                    ? 'Try a different song title or artist name.'
                    : 'Tap the recognise button in Search, or the Quick Settings tile, while a song plays.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white.withValues(alpha: 0.6), fontSize: 13.5, height: 1.4),
              ),
            ],
          ),
        ),
      );

  /// On-theme recognised track card: crisp rounded artwork, title, artist + time,
  /// tap to play, long-press or menu icon for song options.
  Widget _row(RecognitionEntry e, AccentTones tones, Color themeColor) {
    final busy = _resolving == '${e.title}|${e.at.millisecondsSinceEpoch}';
    return FlowRowSurface(
      enabled: true,
      radius: 14,
      child: Material(
        color: AuvyTokens.raised,
        child: HoldToOpen(
          borderRadius: BorderRadius.circular(14),
          ripple: false,
          onHold: busy ? null : () => _openMenu(e),
          child: InkWell(
            onTap: busy ? null : () => _play(e),
            child: SizedBox(
              height: 68,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
                child: Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: SizedBox.square(
                        dimension: 50,
                        child: e.coverArtUrl != null
                            ? AuvyImage(path: e.coverArtUrl!, width: 50, height: 50, fit: BoxFit.cover)
                            : Container(
                                color: themeColor.withValues(alpha: 0.14),
                                child: Icon(Icons.graphic_eq_rounded,
                                    color: themeColor, size: 22),
                              ),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            e.title,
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
                            [if (e.artist.isNotEmpty) e.artist, _ago(e.at)].join(' • '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.58),
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    busy
                        ? Padding(
                            padding: const EdgeInsets.all(14),
                            child: SizedBox.square(
                              dimension: 20,
                              child: CircularProgressIndicator(strokeWidth: 2, color: tones.primary),
                            ),
                          )
                        : IconButton(
                            tooltip: 'More options',
                            icon: Icon(Icons.more_vert_rounded,
                                color: Colors.white.withValues(alpha: 0.65), size: 20),
                            onPressed: () => _openMenu(e),
                          ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
