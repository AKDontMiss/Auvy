import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';

import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:auvy/presentation/widgets/browse_hub_scaffold.dart';
import 'package:auvy/presentation/widgets/dynamic_background.dart';
import 'package:auvy/presentation/widgets/settings_kit.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/services/http_pool.dart';
import 'package:auvy/services/updater_service.dart';

/// In-app changelog: every published release, with the installed one marked.
/// Reuses [UpdaterService.parseReleaseNotes] so notes render the same as in the
/// update dialog.
class ChangelogPage extends ConsumerStatefulWidget {
  const ChangelogPage({super.key});

  @override
  ConsumerState<ChangelogPage> createState() => _ChangelogPageState();
}

class _ChangelogPageState extends ConsumerState<ChangelogPage> {
  List<_Release>? _releases;
  String? _error;
  String _currentVersion = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _error = null;
      _releases = null;
    });
    try {
      final info = await PackageInfo.fromPlatform();
      // Through the Worker, not api.github.com. The repo is public, so this is
      // no longer about access — it is the 60-req/hour-per-IP unauthenticated
      // limit, which users behind one carrier NAT would share. The Worker's
      // token raises that to 5,000 and caches the answer. Same JSON shape,
      // trimmed. See UpdaterService for the full reasoning.
      final res = await HttpPool().getClient().get(
        Uri.parse('https://${UpdaterService.updateHost}/release/list'),
        headers: const {'User-Agent': 'Auvy-App'},
      ).timeout(const Duration(seconds: 10),
              onTimeout: () => http.Response('', 408));
      if (!mounted) return;
      if (res.statusCode == 403 || res.statusCode == 429) {
        setState(() => _error = 'GitHub rate limit reached. Try again shortly.');
        return;
      }
      // The releases repo is public, so a 404 means no releases have been published
      // yet.
      if (res.statusCode == 404) {
        setState(() => _error = 'No releases published yet.');
        return;
      }
      if (res.statusCode != 200) {
        setState(() => _error = 'Could not load releases (HTTP ${res.statusCode}).');
        return;
      }
      final list = (jsonDecode(res.body) as List)
          .whereType<Map<String, dynamic>>()
          .where((r) => r['draft'] != true)
          .map((r) => _Release(
                // Anchored, so only a leading 'v' is removed (`v1.2.4-preview` must not become
                // `1.2.4-preiew`).
                tag: (r['tag_name'] as String? ?? '')
                    .replaceFirst(RegExp(r'^[vV]'), ''),
                name: r['name'] as String? ?? '',
                body: r['body'] as String? ?? '',
                publishedAt: DateTime.tryParse(r['published_at'] as String? ?? ''),
                prerelease: r['prerelease'] == true,
              ))
          .toList();
      setState(() {
        _currentVersion = info.version;
        _releases = list;
      });
    } catch (_) {
      if (mounted) setState(() => _error = 'Network error. Could not load releases.');
    }
  }

  /// Flow's release notes (UpdateNotes): each release's facts as small tonal
  /// badges, then its notes as segmented groups under their section headers.
  @override
  Widget build(BuildContext context) {
    final tones = AccentTones.of(ref.watch(themeProvider));
    final releases = _releases;
    return DynamicBackground(
      force: true,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: SafeArea(
          bottom: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AuvyPageHeader(title: "What's new", actions: [
                IconButton(
                  tooltip: 'Reload',
                  icon: const Icon(Icons.refresh_rounded, color: Colors.white),
                  onPressed: (_releases == null && _error == null) ? null : _load,
                ),
              ]),
              Expanded(
                child: _error != null
                    ? Center(
                        child: BrowseHubStatus(
                          icon: Icons.cloud_off_rounded,
                          title: _error!,
                          actionLabel: 'Retry',
                          onAction: _load,
                        ),
                      )
                    : releases == null
                        ? Center(
                            child: SizedBox(
                              width: 26,
                              height: 26,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2.4, color: tones.primary),
                            ),
                          )
                        : releases.isEmpty
                            ? const Center(
                                child: BrowseHubStatus(
                                    icon: Icons.inbox_rounded,
                                    title: 'No releases published yet.'),
                              )
                            : ListView.builder(
                                padding: const EdgeInsets.fromLTRB(16, 4, 16, 120),
                                itemCount: releases.length,
                                itemBuilder: (_, i) => Padding(
                                  padding: const EdgeInsets.only(bottom: 28),
                                  child: _ReleaseNotes(
                                      release: releases[i],
                                      current: _currentVersion,
                                      tones: tones),
                                ),
                              ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Release {
  final String tag;
  final String name;
  final String body;
  final DateTime? publishedAt;
  final bool prerelease;
  const _Release({
    required this.tag,
    required this.name,
    required this.body,
    required this.publishedAt,
    required this.prerelease,
  });
}

/// One release: its facts (version, installed, preview, date) as badges, its
/// name, then its notes, one segment per line, grouped under the release's
/// own section headers.
class _ReleaseNotes extends StatelessWidget {
  final _Release release;
  final String current;
  final AccentTones tones;
  const _ReleaseNotes({required this.release, required this.current, required this.tones});

  String _date() {
    final d = release.publishedAt;
    if (d == null) return '';
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
    ];
    return '${months[d.month - 1]} ${d.day}, ${d.year}';
  }

  @override
  Widget build(BuildContext context) {
    final lines = UpdaterService.parseReleaseNotes(release.body);
    // Sections: a header starts one; lines before any header form an untitled one.
    final sections = <(String?, List<String>)>[];
    for (final line in lines) {
      if (line.isHeader) {
        sections.add((line.text, <String>[]));
      } else {
        if (sections.isEmpty) sections.add((null, <String>[]));
        sections.last.$2.add(line.text);
      }
    }
    final date = _date();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            _Fact(icon: Icons.sell_outlined, text: 'v${release.tag}', tones: tones),
            if (release.tag == current)
              _Fact(icon: Icons.check_circle_outline_rounded, text: 'Installed', tones: tones),
            if (release.prerelease)
              _Fact(icon: Icons.science_outlined, text: 'Preview', tones: tones),
            if (date.isNotEmpty)
              _Fact(icon: Icons.event_outlined, text: date, tones: tones),
          ],
        ),
        if (release.name.isNotEmpty && release.name != release.tag)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(release.name,
                style: const TextStyle(
                    color: Colors.white, fontSize: 18, fontWeight: FontWeight.w500)),
          ),
        const SizedBox(height: 8),
        if (sections.every((s) => s.$2.isEmpty))
          Text('No notes for this release.',
              style: TextStyle(color: Colors.white.withValues(alpha: 0.66), fontSize: 13))
        else
          for (final (title, items) in sections)
            if (items.isNotEmpty) ...[
              if (title != null) SettingsGroupLabel(title),
              for (var i = 0; i < items.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: tones.scheme.surfaceContainerHigh,
                      // Flow's segment shape: 16 at the group's outer corners, 4 inside.
                      borderRadius: BorderRadius.vertical(
                        top: Radius.circular(i == 0 ? 16 : 4),
                        bottom: Radius.circular(i == items.length - 1 ? 16 : 4),
                      ),
                    ),
                    child: SizedBox(
                      width: double.infinity,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                        child: Text(items[i],
                            style: const TextStyle(
                                color: Colors.white, fontSize: 14, height: 1.4)),
                      ),
                    ),
                  ),
                ),
              const SizedBox(height: 12),
            ],
      ],
    );
  }
}

/// A small fact about a release (Flow's ReleaseFact): icon and label on the
/// secondary container tone.
class _Fact extends StatelessWidget {
  const _Fact({required this.icon, required this.text, required this.tones});
  final IconData icon;
  final String text;
  final AccentTones tones;

  @override
  Widget build(BuildContext context) {
    final fg = tones.scheme.onSecondaryContainer;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: tones.scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: fg),
            const SizedBox(width: 6),
            Text(text,
                style: TextStyle(color: fg, fontSize: 14, fontWeight: FontWeight.w500)),
          ],
        ),
      ),
    );
  }
}
