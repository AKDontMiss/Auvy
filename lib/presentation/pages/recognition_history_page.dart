import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:auvy/presentation/widgets/animated_toast.dart';
import 'package:auvy/presentation/widgets/auvy_image.dart';
import 'package:auvy/presentation/widgets/content_menus.dart';
import 'package:auvy/presentation/widgets/dynamic_background.dart';
import 'package:auvy/presentation/widgets/flow_menu.dart';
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
class RecognitionHistoryPage extends ConsumerStatefulWidget {
  const RecognitionHistoryPage({super.key});

  @override
  ConsumerState<RecognitionHistoryPage> createState() => _RecognitionHistoryPageState();
}

class _RecognitionHistoryPageState extends ConsumerState<RecognitionHistoryPage> {
  List<RecognitionEntry>? _entries;
  String? _resolving;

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
    final tones = AccentTones.of(ref.watch(themeProvider));
    final entries = _entries;

    final children = <Widget>[];
    if (entries != null) {
      String? lastDay;
      for (final e in entries) {
        final day = _day(e.at);
        if (day != lastDay) {
          lastDay = day;
          children.add(Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Text(day,
                style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w600)),
          ));
        }
        children.add(Padding(padding: const EdgeInsets.only(bottom: 4), child: _row(e, tones)));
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
                  if (entries != null && entries.isNotEmpty)
                    IconButton(
                      tooltip: 'More options',
                      icon: const Icon(Icons.more_vert_rounded, color: Colors.white),
                      onPressed: _showPageMenu,
                    ),
                ],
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
                        ? _empty(tones)
                        : ListView(
                            physics: const BouncingScrollPhysics(),
                            padding: const EdgeInsets.only(bottom: 180),
                            children: children,
                          ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Flow's empty state: the icon on a large rounded tile, then the line.
  Widget _empty(AccentTones tones) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 96,
                height: 96,
                alignment: Alignment.center,
                decoration: BoxDecoration(color: tones.surfaceHigh, borderRadius: BorderRadius.circular(28)),
                child: Icon(Icons.graphic_eq_rounded, size: 44, color: Colors.white.withValues(alpha: 0.7)),
              ),
              const SizedBox(height: 12),
              Text('Nothing recognised yet',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white.withValues(alpha: 0.7), fontSize: 16)),
              const SizedBox(height: 12),
              Text('Tap the recognise button in Search, or the Quick Settings tile, while a song plays.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white.withValues(alpha: 0.7), fontSize: 14, height: 1.4)),
            ],
          ),
        ),
      );

  /// Flow's list row: 72 tall, a 56 cover, the title over "artist • when",
  /// the song's menu at the end. Tap plays; a long press opens the menu too.
  Widget _row(RecognitionEntry e, AccentTones tones) {
    final busy = _resolving == '${e.title}|${e.at.millisecondsSinceEpoch}';
    return HoldToOpen(
      borderRadius: BorderRadius.circular(16),
      ripple: false,
      onHold: busy ? null : () => _openMenu(e),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: busy ? null : () => _play(e),
          child: SizedBox(
            height: 72,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 4, 8),
              child: Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: SizedBox.square(
                      dimension: 56,
                      // An on-device match has no artwork: a glyph, not a broken image.
                      child: e.coverArtUrl != null
                          ? AuvyImage(path: e.coverArtUrl!, width: 56, height: 56, fit: BoxFit.cover)
                          : ColoredBox(
                              color: tones.surfaceHigh,
                              child: Icon(Icons.music_note_rounded,
                                  color: Colors.white.withValues(alpha: 0.5), size: 24),
                            ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(e.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w500)),
                        const SizedBox(height: 4),
                        Text([if (e.artist.isNotEmpty) e.artist, _ago(e.at)].join(' • '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: Colors.white.withValues(alpha: 0.6), fontSize: 12)),
                      ],
                    ),
                  ),
                  busy
                      ? Padding(
                          padding: const EdgeInsets.all(14),
                          child: SizedBox.square(
                              dimension: 20,
                              child: CircularProgressIndicator(strokeWidth: 2, color: tones.primary)),
                        )
                      : IconButton(
                          tooltip: 'More options',
                          icon: Icon(Icons.more_vert_rounded, color: Colors.white.withValues(alpha: 0.7), size: 22),
                          onPressed: () => _openMenu(e),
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
