import 'package:auvy/services/battery_optimization_service.dart';
import 'package:auvy/core/desktop/desktop_platform.dart';
import 'package:auvy/presentation/widgets/search_back_scope.dart';
import 'package:auvy/services/play_tally.dart';
import 'package:flutter/material.dart';
import 'package:auvy/presentation/desktop/desktop_shell.dart';
import 'package:auvy/presentation/desktop/flow_desktop.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:auvy/presentation/widgets/links_from_other_apps_sheet.dart';
import 'package:auvy/presentation/widgets/auvy_pill.dart';
import 'package:auvy/presentation/theme/auvy_tokens.dart';
import 'package:auvy/presentation/widgets/dynamic_background.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/providers/player_provider.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/services/updater_service.dart';
import 'package:auvy/presentation/main_layout.dart';
import 'package:auvy/logic/audio_cache_manager.dart';
import 'package:auvy/providers/data_usage_provider.dart';
import 'package:auvy/presentation/widgets/animated_toast.dart';
import 'package:auvy/providers/connectivity_provider.dart';
import 'package:auvy/providers/slider_provider.dart';
import 'package:auvy/presentation/widgets/custom_sliders.dart';
import 'package:auvy/presentation/widgets/squiggly_wavy_slider.dart';
import 'package:auvy/services/haptic_service.dart';
import 'package:auvy/services/app_icon_service.dart';
import 'package:auvy/services/library_export_service.dart';
import 'dart:io';
import 'package:auvy/services/foreign_backup_reader.dart';
import 'package:auvy/services/track_list_file_parser.dart';
import 'package:auvy/providers/home_provider.dart' show homeProvider;
import 'package:auvy/providers/search_provider.dart' show searchServiceProvider;
import 'package:auvy/services/recognition_history.dart';
import 'package:auvy/data/artist_model.dart';
import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/services/update_state.dart';
import 'package:auvy/providers/intelligence_provider.dart';
import 'package:auvy/presentation/pages/active_devices_page.dart';
import 'package:auvy/presentation/pages/changelog_page.dart';
import 'package:auvy/services/scrobble_service.dart';
import 'package:auvy/services/listening_policy.dart';
import 'package:auvy/providers/account_provider.dart';
import 'package:auvy/providers/library_provider.dart';
import 'package:auvy/presentation/widgets/splash_screen.dart';
import 'package:auvy/services/cloud_sync_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:auvy/presentation/pages/sidestore_refresh_page.dart';
import 'package:auvy/presentation/widgets/coach_marks.dart';
import 'package:auvy/presentation/widgets/alarm_settings_block.dart';
import 'package:auvy/presentation/widgets/info_hint.dart';
import 'package:auvy/presentation/widgets/settings_kit.dart';
import 'package:auvy/presentation/pages/privacy_page.dart';
import 'package:auvy/presentation/pages/theme_page.dart';
import 'package:auvy/presentation/pages/about_page.dart';
import 'package:auvy/presentation/pages/romanization_page.dart';
import 'package:auvy/presentation/pages/stream_sources_page.dart';
import 'package:auvy/presentation/widgets/diagnostics_sheet.dart';
import 'package:auvy/services/activity_log.dart';
import 'package:auvy/services/performance_monitor.dart';
import 'package:auvy/services/speed_probe.dart';
import 'package:auvy/core/app_colors.dart';
import 'package:auvy/providers/signing_reminder_provider.dart';
import 'package:auvy/providers/whats_new_provider.dart';
import 'package:auvy/providers/artwork_override_provider.dart';
import 'package:auvy/providers/recent_playlists_provider.dart';
import 'package:auvy/providers/audiobook_provider.dart';
import 'package:auvy/providers/keep_fresh_provider.dart';
import 'package:auvy/presentation/desktop/desktop_popup.dart';

// Settings. Sections are rounded cards with tinted icon chips. Every player-state
// read is select()-scoped, so a periodic state write only rebuilds the row that
// changed, not the whole list.

class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  /// Live filter text. Empty means "show everything", which is the normal state —
  /// the field is an accelerator, not a mode.
  final TextEditingController _searchController = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  /// Words that should match a section beyond its own title.
  ///
  /// Needed because the thing people search for is rarely the heading it lives
  /// under: "equalizer" is in Sound, "crossfade" is in Playback, "backup" is in
  /// Account. Matching titles alone would make the box look broken for exactly
  /// the queries someone bothers to type.
  static const Map<String, String> _sectionKeywords = {
    'Motion': 'animation reduce transition',
    'Playback': 'crossfade fade gapless normalize normalise volume skip silence '
        'autoplay similar connect audio quality video',
    'Sound': 'equalizer eq bass treble pitch speed stream sources clients '
        'loudness normalisation',
    'Intelligence': 'recommendations taste discovery bias smart mix',
    'Listening data': 'history privacy pause scrobble last.fm lastfm',
    'Other apps': 'links link spotify apple music youtube share sheet copy paste shortcuts siri open',
    'Data & storage': 'cache size downloads storage offline data saver',
    'Account': 'sign out login backup sync cloud delete account profile',
    'Diagnostics': 'tutorial log activity export diagnostics bug report support',
    'Updates': 'update check announce release apk',
    'Info': 'privacy about version licence license build info credits changelog release notes whats new sidestore refresh signature reminder shortcut notifications alerts',
  };

  bool _matches(String label) {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return true;
    if (label.toLowerCase().contains(q)) return true;
    return (_sectionKeywords[label] ?? '').contains(q);
  }

  @override
  Widget build(BuildContext context) {
    // Subscribed on purpose even though nothing here reads the value: the
    // accent is consumed by child widgets, but this page paints its own
    // backdrop and must repaint when the colour changes.
    ref.watch(themeProvider);

    // Its own backdrop (force), so the page under it never shows through,
    // however it was opened.
    return DynamicBackground(
      force: true,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        // The filter field opens the keyboard, and the backdrop above is painted
        // OUTSIDE this Scaffold at full height — so a Scaffold that shrank would
        // expose the bare backdrop as a slab over the list. The scroll view
        // already handles a shortened viewport by scrolling.
        resizeToAvoidBottomInset: false,
        body: SafeArea(
          bottom: false,
          child: CustomScrollView(
          physics: const BouncingScrollPhysics(),
          slivers: [
            // The title row the app's other pages use (see AuvyPageHeader).
            const SliverToBoxAdapter(child: AuvyPageHeader(title: 'Settings')),

            // Filter
            // Settings is nine sections long; finding one setting meant
            // remembering which heading someone else filed it under. Typing
            // narrows to the section that contains it, matching keywords as well
            // as titles (see _sectionKeywords) — "equalizer" finds Sound,
            // "backup" finds Account.
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 0),
                // Back with text typed clears it first.
                child: SearchBackScope(
                  active: _query.isNotEmpty,
                  onClear: () {
                    _searchController.clear();
                    setState(() => _query = '');
                  },
                  child: TextField(
                  controller: _searchController,
                  onChanged: (v) => setState(() => _query = v),
                  // Filters as you type — see the note on the History search
                  // field. The action key dismisses the keyboard.
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => FocusScope.of(context).unfocus(),
                  style: AuvyTokens.field(const TextStyle(color: Colors.white, fontSize: AuvyTokens.fontMd)),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: 'Search settings',
                    hintStyle: AuvyTokens.field(const TextStyle(color: Colors.white60, fontSize: AuvyTokens.fontMd)),
                    prefixIcon: const Icon(Icons.search_rounded,
                        color: Colors.white38, size: 20),
                    suffixIcon: _query.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear search',
                            icon: const Icon(Icons.close_rounded,
                                color: Colors.white38, size: 18),
                            onPressed: () {
                              _searchController.clear();
                              setState(() => _query = '');
                            },
                          ),
                    filled: true,
                    fillColor: Colors.white.withOpacity(0.06),
                    contentPadding: const EdgeInsets.symmetric(vertical: 12),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
                ),
              ),
            ),

            // The groups: one column on a phone, two side by side on a
            // computer's window (see settingsColumns).
            settingsColumns(context, [
              // The app's own places: how it looks, what it keeps, and about it.
              // No separate "App icon" row: the launcher icon follows the accent
              // colour (see AppIconService.applyForAccent).
              _section("App", [
                if (DesktopShell.computer(context)) ...[
                  _NavRow(
                    icon: Icons.keyboard_outlined,
                    tint: const Color(0xFF90CAF9),
                    title: "Keyboard shortcuts",
                    subtitle: "Play, skip, search and more from the keyboard (${DesktopShell.cmdName} + /)",
                    onTap: () => showKeyboardShortcuts(context),
                  ),
                  const _SectionDivider(),
                ],
                _NavRow(
                  icon: Icons.palette_outlined,
                  tint: const Color(0xFFCE93D8),
                  title: "Appearance",
                  subtitle: "Accent colour, player, mini player, lyrics",
                  onTap: () => Navigator.push(context, MainLayout.smoothRoute(const ThemePage())),
                ),
              ]),
  
              _section("Motion", [
                const _ReduceMotionRow(),
              ]),
  
              _section("Playback", [
                const _PlaybackToggles(),
                // The sleep timer lives in the library side panel (Tools) and the player
                // menu, not here.
              ]),
  
              _section("Sound", [
                const _AudioQualityBlock(),
                const _SectionDivider(),
                const _EqBlock(),
                const _SectionDivider(),
                _NavRow(
                  icon: Icons.cloud_download_rounded,
                  tint: const Color(0xFF80DEEA),
                  title: "Stream sources",
                  subtitle: "Which YouTube clients Auvy resolves audio from",
                  onTap: () => Navigator.push(
                      context, MainLayout.smoothRoute(const StreamSourcesPage())),
                ),
              ]),
  
  
              // Intelligence sits next to Listening data on purpose: one governs
              // what Auvy records, the other what it concludes from it.
              _section("Intelligence", [
                const _DiscoveryBiasBlock(),
                const _SectionDivider(),
                // "Identified songs" lives in the library side panel (Tools).
                const _ResetTasteRow(),
                // No "personalise your taste" questionnaire here: once there's listening history,
                // re-declaring favourites would skew the model toward what the user thinks
                // describes them rather than what they play. "Reset taste profile" above is the
                // control for a profile that has gone wrong: it clears the learned conclusions and
                // lets real plays rebuild them.
              ]),
  
              // Privacy has its own screen (from the library side panel). The switches it
              // summarises (pause listening history, pause search history) are still right
              // below in "Listening data".
              _section("Listening data", [
                const _ListeningPolicyBlock(),
                const _SectionDivider(),
                // Placed inside Listening data, and last: it is the only feature
                // that sends this history OFF the device, so it reads after the
                // switches that decide what is recorded, and it obeys them.
                const _ScrobbleRow(),
              ]),
  
              // "Wake up" lives in Library → Tools, next to where you'd reach for it at
              // bedtime; a second copy here would mean two screens editing the same settings.
  
              // Getting music into Auvy from other apps: links (share, copy, Shortcuts).
              _section("Other apps", [
                _NavRow(
                  icon: Icons.link_rounded,
                  tint: const Color(0xFF81D4FA),
                  title: "Open links from other apps",
                  subtitle: Platform.isIOS
                      ? "Spotify, Apple Music and YouTube links: copy, share or paste"
                      : DesktopPlatform.isComputer
                          ? "Paste Spotify, Apple Music and YouTube links into Auvy"
                          : "Share Spotify, Apple Music and YouTube links to Auvy",
                  onTap: () => showLinksFromOtherAppsSheet(context),
                ),
              ]),
  
              // Data & Storage and Account open their own screens, with a compact summary here,
              // so the main list stays short. The blocks themselves are unchanged, just one
              // level deeper.
              _section("Data & storage", [
                // Data saver stays inline: it's a genuine one-tap toggle people
                // flip when they're on cellular, not something to go hunting for.
                const _DataSaverBlock(),
                const _SectionDivider(),
                const _OfflineModeRow(),
                const _SectionDivider(),
                const _StorageSummaryRow(),
              ]),
  
              _section("Account", [
                const _AccountSummaryRow(),
                // "Hidden Content" lives in the library side panel (Tools).
              ]),
  
              _section("Diagnostics", [
                // The only way into the tutorial: it never starts by itself, and it's always
                // here.
                // The tour walks through the phone's tabs and gestures.
                if (!DesktopPlatform.isComputer) ...[
                _NavRow(
                  icon: Icons.school_rounded,
                  tint: const Color(0xFFFFD54F),
                  title: "Play tutorial",
                  subtitle: "Learn Auvy's gestures, hands-on",
                  // The tour walks through the phone layout's tabs, mini-player and
                  // swipes, which the computer layout does not have.
                  unavailableReason: DesktopPlatform.isComputer
                      ? "The tour shows the phone app's gestures"
                      : null,
                  // The walkthrough spotlights the REAL tabs and mini-player, all
                  // of which Settings is currently covering, so step out to the
                  // app first, then arm it. MainLayout listens for that and starts
                  // the tour (see CoachTour.armedSignal).
                  onTap: () {
                    Navigator.of(context).popUntil((r) => r.isFirst);
                    CoachTour.armed = true;
                  },
                ),
                const _SectionDivider(),
                ],
                // Export diagnostics (from HYDRV) sits beside the activity log:
                // diagnostics is a snapshot of now, the log is how it got there.
                // It has its own visible row because it records what you listen to
                // and should be as easy to turn off and delete as to turn on.
                const _ActivityLogRow(),
                _NavRow(
                  icon: Icons.bug_report_outlined,
                  tint: const Color(0xFF9FA8DA),
                  title: "Export diagnostics",
                  subtitle: "Build, device and playback state — for bug reports",
                  onTap: () => showDiagnosticsSheet(context),
                ),
              ]),

              // Android installs updates through the OS APK installer so it keeps
              // an explicit Updates section. Desktop (macOS/Windows) auto-updates
              // silently in the background on launch, and iOS updates via SideStore.
              if (Platform.isAndroid)
                _section("Updates", const [
                  _UpdateCheckRow(),
                  _SectionDivider(),
                  _UpdateTogglesBlock(),
                ]),

              // Info sits at the very bottom globally across all platforms so
              // Privacy, About, and What's new live together cleanly.
              _section("Info", [
                _NavRow(
                  icon: Icons.shield_outlined,
                  tint: const Color(0xFF80CBC4),
                  title: "Privacy",
                  subtitle: "What Auvy sends and keeps",
                  onTap: () => Navigator.push(
                      context, MainLayout.smoothRoute(const PrivacyPage())),
                ),
                const _SectionDivider(),
                _NavRow(
                  icon: Icons.info_outline_rounded,
                  tint: const Color(0xFF90CAF9),
                  title: "About",
                  subtitle: "Version, licences, credits",
                  onTap: () => Navigator.push(
                      context, MainLayout.smoothRoute(const AboutPage())),
                ),
                const _SectionDivider(),
                _NavRow(
                  icon: Icons.article_outlined,
                  tint: const Color(0xFFCE93D8),
                  title: "What's new",
                  subtitle: "Release notes for this and earlier versions",
                  onTap: () => Navigator.push(
                      context, MainLayout.smoothRoute(const ChangelogPage())),
                ),
                // iOS: reminders before the SideStore signature runs out. Hidden
                // everywhere else (see the row).
                const _SigningReminderRow(),
                const _WhatsNewAlertsRow(),
              ]),
  
              ]),

            // Bottom padding for the mini-player.
            const SliverToBoxAdapter(child: SizedBox(height: 130)),
          ],
          ),
        ),
      ),
    );
  }

  Widget _section(String label, List<Widget> children) {
    // Filtered here rather than at every call site, so a new section is
    // searchable the moment it is added instead of only if someone remembers.
    if (!_matches(label)) return const SizedBox.shrink();
    return Padding(
        padding: const EdgeInsets.fromLTRB(16, 24, 16, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 8, bottom: 10),
              child: Text(
                label,
                style: AuvyTokens.sectionLabel,
              ),
            ),
            SettingsCard(child: Column(children: children)),
          ],
        ),
    );
  }
}

// Shared building blocks
//
// The definitions now live in `widgets/settings_kit.dart` so sub-pages can be
// their own files (Privacy, Theme, Stream sources) instead of being forced into
// this one for access to private widgets. These aliases keep every existing call
// site in this file unchanged — the move is purely where the code lives.

typedef _SectionDivider = SettingsDivider;
typedef _IconChip = SettingsIconChip;
typedef _ToggleRow = SettingsToggleRow;
typedef _NavRow = SettingsNavRow;

// Appearance

// Playback

class _PlaybackToggles extends ConsumerWidget {
  const _PlaybackToggles();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // One record select — rebuilds ONLY when one of these six fields changes,
    // never on position/queue writes.
    final s = ref.watch(playerProvider.select((p) => (
          gapless: p.gaplessPlayback,
          crossfade: p.crossfadeEnabled,
          crossfadeSecs: p.crossfadeDuration.inSeconds,
          normalize: p.audioNormalizationEnabled,
          processVideos: p.processVideosEnabled,
          autoConnect: p.autoPlayOnConnect,
          seekSecs: p.seekJumpSeconds,
          pauseOnZeroVol: p.pauseOnZeroVolume,
          skipSilence: p.silenceSkippingEnabled,
        )));
    final themeColor = ref.watch(themeProvider);
    final notifier = ref.read(playerProvider.notifier);

    return Column(children: [
      const _AutoplayRow(),
      const _BackgroundPlayRow(),
      const _SectionDivider(),
      _ToggleRow(
        icon: Icons.all_inclusive_rounded,
        tint: const Color(0xFF80CBC4),
        title: "Gapless playback",
        subtitle: "No silence between tracks",
        value: s.gapless,
        onChanged: (_) => notifier.toggleGaplessPlayback(),
      ),
      const _SectionDivider(),
      _ToggleRow(
        icon: Icons.graphic_eq_rounded,
        tint: const Color(0xFFFFD54F),
        // Fades, not a crossfade: between tracks gapless playback takes over (a
        // true crossfade needs two streams at once). The setting keeps its old
        // keys and its slider, which sets the fade-out when you stop.
        title: "Fade in and out",
        subtitle: "Songs fade in as they start, and out over ${s.crossfadeSecs}s when you stop",
        value: s.crossfade,
        onChanged: (_) => notifier.toggleCrossfade(),
      ),
      if (s.crossfade)
        Padding(
          padding: const EdgeInsets.only(left: 48, right: 8),
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
            ),
            child: DesktopGlassSlider(
              activeTrackColor: themeColor,
              inactiveTrackColor: Colors.white.withOpacity(0.12),
              accentColor: themeColor,
              baseTrackHeight: 4.0,
              child: Slider(
                value: s.crossfadeSecs.toDouble(),
                min: 1,
                max: 12,
                divisions: 11,
                activeColor: themeColor,
                inactiveColor: Colors.white.withOpacity(0.12),
                label: "${s.crossfadeSecs}s",
                onChanged: (val) =>
                    notifier.setCrossfadeDuration(Duration(seconds: val.toInt())),
              ),
            ),
          ),
        ),
      const _SectionDivider(),
      _ToggleRow(
        icon: Icons.equalizer_rounded,
        tint: const Color(0xFFA5D6A7),
        title: "Normalize volume",
        subtitle: "Consistent loudness across tracks",
        value: s.normalize,
        onChanged: (_) => notifier.toggleAudioNormalization(),
      ),
      const _SectionDivider(),
      _ToggleRow(
        icon: Icons.volume_off_rounded,
        tint: const Color(0xFFEF9A9A),
        title: "Pause on mute",
        subtitle: "Automatically pause playback when volume reaches zero",
        value: s.pauseOnZeroVol,
        onChanged: (_) => notifier.togglePauseOnZeroVolume(),
      ),
      // See DesktopPlatform.skipSilenceUnavailable.
      if (DesktopPlatform.skipSilenceUnavailable == null) ...[
        const _SectionDivider(),
        _ToggleRow(
          icon: Icons.space_bar_rounded,
          tint: const Color(0xFF80DEEA),
          title: "Skip silence",
          subtitle: "Skip the silent gaps in songs and podcasts (only true silence)",
          value: s.skipSilence,
          onChanged: (_) => notifier.toggleSilenceSkipping(),
        ),
      ],
      const _SectionDivider(),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const _IconChip(icon: Icons.replay_rounded, tint: Color(0xFF81D4FA)),
                const SizedBox(width: 14),
                // On a computer the step is what Shift+← and Shift+→ skip
                // (DesktopShell.transportKeys); there is no double-tap there.
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(DesktopShell.computer(context) ? "Seek step" : "Double-tap seek step",
                          style: settingsTitleStyle(context)),
                      const SizedBox(height: 2),
                      Text(
                        DesktopShell.computer(context)
                            ? "How far Shift+← and Shift+→ skip"
                            : "Seconds to skip backward or forward",
                        style: settingsSubtitleStyle(context),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [5, 10, 15, 30].map((sec) {
                final selected = s.seekSecs == sec;
                return Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: AuvyPill(
                    label: "${sec}s",
                    selected: selected,
                    accent: themeColor,
                    onTap: () => notifier.setSeekJumpSeconds(sec),
                  ),
                );
              }).toList(),
            ),
          ],
        ),
      ),
      // The headset rows are the phones': a computer has no headset connect,
      // headset-started play or earbud bounce for them to act on.
      if (!DesktopPlatform.isComputer) ...[
      const _SectionDivider(),
      _ToggleRow(
        icon: Icons.headset_rounded,
        tint: const Color(0xFFCE93D8),
        title: "Play on device connect",
        subtitle:
            "Start playing whenever headphones connect, even if you paused. "
            "Never on top of another app, and never after you close Auvy",
        value: s.autoConnect,
        onChanged: (val) => notifier.setAutoPlayOnConnect(val),
        unavailableReason: DesktopPlatform.isComputer ? DesktopPlatform.notYet : null,
      ),
      const _SectionDivider(),
      const _ExternalPlayRow(),
      const _SectionDivider(),
      const _EarbudBounceRow(),
      ],
    ]);  // Lyric size, centring, romanisation and share-line count are in
      // Appearance: they are about how lyrics look and read, alongside the
      // accent colour and the slider style.
  }
}

/// Entry point for Settings → Lyrics → Romanization.
///
/// Stateful for the same reason the Privacy row's host is: the summary is built
/// from a STATIC on [ListeningPolicy], so it has to be refreshed when the sub-page
/// pops rather than watched.
class RomanizationNavRow extends ConsumerStatefulWidget {
  const RomanizationNavRow();

  @override
  ConsumerState<RomanizationNavRow> createState() =>
      RomanizationNavRowState();
}

class RomanizationNavRowState extends ConsumerState<RomanizationNavRow> {
  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: ListeningPolicy.changeEpoch,
      builder: (context, _, __) {
        final on = ListeningPolicy.romanizeScripts;
        return _NavRow(
          icon: Icons.translate_rounded,
          tint: const Color(0xFF9FA8DA),
          title: "Romanization",
          subtitle: on.isEmpty
              ? "Read non-Latin lyrics in Latin letters"
              // Name what's on rather than counting it: "2 enabled" makes you open
              // the page to find out which two.
              : on.map((s) => s.label).join(' · '),
          onTap: () => Navigator.push(
              context, MainLayout.smoothRoute(const RomanizationPage())),
        );
      },
    );
  }
}

/// Lyrics alignment. Its own stateful widget for the same reason
/// [_ExternalPlayRow] is: the value lives in a STATIC on [ListeningPolicy], not
/// in a provider, so nothing would rebuild the switch and it would look stuck.
class CentreLyricsRow extends ConsumerStatefulWidget {
  const CentreLyricsRow();

  @override
  ConsumerState<CentreLyricsRow> createState() => CentreLyricsRowState();
}

class CentreLyricsRowState extends ConsumerState<CentreLyricsRow> {
  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: ListeningPolicy.changeEpoch,
      builder: (context, _, __) => _ToggleRow(
        icon: Icons.format_align_center_rounded,
        tint: const Color(0xFF9FA8DA),
        title: "Centre lyrics",
        subtitle: "Centred like a sleeve, or left-aligned for long lines",
        value: ListeningPolicy.lyricsCentered,
        onChanged: (v) {
          ListeningPolicy.setLyricsCentered(v);
        },
      ),
    );
  }
}

/// How many lyric lines a shared card may carry.
///
/// Capped at 10, not unlimited: the card is a fixed 9:16, so each extra line
/// shrinks the type, and past ten a quote is unreadable at the size a story is
/// actually viewed at. The limit is a real constraint, so the control shows it
/// rather than letting you discover it by hitting a wall.
class LyricShareLinesRow extends ConsumerStatefulWidget {
  const LyricShareLinesRow();
  @override
  ConsumerState<LyricShareLinesRow> createState() =>
      LyricShareLinesRowState();
}

class LyricShareLinesRowState extends ConsumerState<LyricShareLinesRow> {
  @override
  Widget build(BuildContext context) {
    final themeColor = ref.watch(themeProvider);
    return ValueListenableBuilder<int>(
      valueListenable: ListeningPolicy.changeEpoch,
      builder: (context, _, __) {
        final value = ListeningPolicy.lyricShareMaxLines;
        return Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 18, 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const _IconChip(
                  icon: Icons.format_quote_rounded, tint: Color(0xFF80DEEA)),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text("Lyric lines per share", style: settingsTitleStyle(context)),
                    const SizedBox(height: 2),
                    Text("Most you can select when sharing lyrics",
                        style: settingsSubtitleStyle(context)),
                  ],
                ),
              ),
              Text('$value',
                  style: TextStyle(
                      color: themeColor,
                      fontSize: AuvyTokens.fontLg,
                      fontWeight: FontWeight.w600)),
            ]),
            DesktopGlassSlider(
              activeTrackColor: themeColor,
              inactiveTrackColor: Colors.white.withOpacity(0.14),
              accentColor: themeColor,
              baseTrackHeight: 4.0,
              child: Slider(
                value: value.toDouble(),
                min: 1,
                max: 10,
                divisions: 9,
                activeColor: themeColor,
                label: '$value',
                onChanged: (v) =>
                    setState(() => ListeningPolicy.lyricShareMaxLines = v.round()),
                onChangeEnd: (v) => ListeningPolicy.setLyricShareMaxLines(v.round()),
              ),
            ),
          ]),
        );
      },
    );
  }
}

/// Lyric type size on the player's lyrics face.
///
/// Shown as a PERCENTAGE rather than a point size, because the control scales
/// three related sizes at once (active line, inactive lines, translation) — see
/// [ListeningPolicy.lyricTextScale]. A number like "18pt" would imply it sets one
/// of them.
class LyricTextScaleRow extends ConsumerStatefulWidget {
  const LyricTextScaleRow();

  @override
  ConsumerState<LyricTextScaleRow> createState() => LyricTextScaleRowState();
}

class LyricTextScaleRowState extends ConsumerState<LyricTextScaleRow> {
  @override
  Widget build(BuildContext context) {
    final themeColor = ref.watch(themeProvider);
    return ValueListenableBuilder<int>(
      valueListenable: ListeningPolicy.changeEpoch,
      builder: (context, _, __) {
        final value = ListeningPolicy.lyricTextScale;
        return Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 18, 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const _IconChip(
                  icon: Icons.format_size_rounded, tint: Color(0xFF9FA8DA)),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text("Lyrics size", style: settingsTitleStyle(context)),
                    const SizedBox(height: 2),
                    Text("Type size on the player's lyrics view",
                        style: settingsSubtitleStyle(context)),
                  ],
                ),
              ),
              Text('${(value * 100).round()}%',
                  style: TextStyle(
                      color: themeColor,
                      fontSize: AuvyTokens.fontLg,
                      fontWeight: FontWeight.w600)),
            ]),
            DesktopGlassSlider(
              activeTrackColor: themeColor,
              inactiveTrackColor: Colors.white.withOpacity(0.14),
              accentColor: themeColor,
              baseTrackHeight: 4.0,
              child: Slider(
                value: value,
                min: 0.8,
                max: 1.4,
                // 0.05 steps: finer than this and the difference between neighbouring
                // stops is invisible, so the slider would feel unresponsive.
                divisions: 12,
                activeColor: themeColor,
                label: '${(value * 100).round()}%',
                onChanged: (v) => setState(() => ListeningPolicy.lyricTextScale = v),
                onChangeEnd: (v) => ListeningPolicy.setLyricTextScale(v),
              ),
            ),
          ]),
        );
      },
    );
  }
}

/// The activity-log switch, plus export and delete. Three controls, because the log
/// records what you listened to and when: whoever can turn it on must be able to
/// read and delete it in the same place, like the other listening-data controls.
/// Export writes to Download/Auvy via the same MediaStore path as the library
/// backup, so it's a real file a file manager can see.
class _ActivityLogRow extends ConsumerStatefulWidget {
  const _ActivityLogRow();
  @override
  ConsumerState<_ActivityLogRow> createState() => _ActivityLogRowState();
}

class _ActivityLogRowState extends ConsumerState<_ActivityLogRow> {
  int _bytes = 0;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _refreshSize();
  }

  Future<void> _refreshSize() async {
    final n = await ActivityLog.instance.sizeOnDisk();
    if (mounted) setState(() => _bytes = n);
  }

  String get _size {
    if (_bytes <= 0) return 'nothing recorded yet';
    if (_bytes < 1024) return '$_bytes B recorded';
    if (_bytes < 1024 * 1024) return '${(_bytes / 1024).toStringAsFixed(0)} KB recorded';
    return '${(_bytes / (1024 * 1024)).toStringAsFixed(1)} MB recorded';
  }

  /// See [SpeedProbe]. Uses the player's own setSpeed, so its state follows
  /// the steps, and returns to the speed it started at.
  Future<void> _runSpeedProbe() async {
    final notifier = ref.read(playerProvider.notifier);
    final restore = ref.read(playerProvider).speed;
    final accent = ref.read(themeProvider);
    final run = SpeedProbe.run(notifier.setSpeed, restore);
    setState(() {});
    AnimatedToast.show(context,
        text: 'Speed probe running for about 35 s',
        icon: Icons.speed_rounded,
        color: accent);
    final result = await run;
    if (!mounted) return;
    setState(() {});
    AnimatedToast.show(context,
        text: 'Speed probe: $result', icon: Icons.speed_rounded, color: accent);
  }

  Future<void> _export() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final bytes = await ActivityLog.instance.exportBytes();
      final name = ActivityLog.instance.exportFilename();
      final path = await LibraryExportService.instance.saveDiagnosticFile(name, bytes);
      if (!mounted) return;
      AnimatedToast.show(context,
          text: path == null ? "Couldn't save the log" : 'Saved to $path',
          icon: path == null ? Icons.error_outline : Icons.save_alt_rounded,
          color: path == null ? Colors.orange : ref.read(themeProvider));
    } catch (e) {
      if (!mounted) return;
      AnimatedToast.show(context,
          text: "Couldn't save the log",
          icon: Icons.error_outline,
          color: Colors.orange);
    } finally {
      if (mounted) setState(() => _busy = false);
      _refreshSize();
    }
  }

  @override
  Widget build(BuildContext context) {
    final on = ActivityLog.instance.isEnabled;
    final accent = ref.watch(themeProvider);
    return Column(
      children: [
        _ToggleRow(
          icon: Icons.timeline_rounded,
          tint: const Color(0xFF9FA8DA),
          title: 'Record activity log',
          subtitle: on
              ? 'Keeping a timestamped transcript · $_size'
              : 'Off — turn on to capture a timeline for bug reports',
          value: on,
          onChanged: (v) async {
            await ActivityLog.instance.setEnabled(v);
            // The performance sampler follows this switch, so turning the log on mid-session
            // also captures CPU and memory figures without a restart.
            PerformanceMonitor.instance.syncWithDiagnostics();
            if (mounted) setState(() {});
            _refreshSize();
          },
        ),
        // Only offered when there is something to act on, so the row does not
        // advertise actions that would do nothing.
        if (_bytes > 0)
          Padding(
            padding: const EdgeInsets.only(left: 56, right: 16, bottom: 10),
            child: Row(
              children: [
                TextButton.icon(
                  onPressed: _busy ? null : _export,
                  icon: const Icon(Icons.save_alt_rounded, size: 16),
                  label: Text(_busy ? 'Saving…' : 'Export'),
                  style: TextButton.styleFrom(foregroundColor: accent),
                ),
                const SizedBox(width: 4),
                TextButton.icon(
                  onPressed: _busy
                      ? null
                      : () async {
                          await ActivityLog.instance.clear();
                          // This `context` belongs to the row's builder, not to
                          // the State, so the State's `mounted` alone does not
                          // vouch for it. See the same pairing in playlist_page.
                          if (!mounted || !context.mounted) return;
                          _refreshSize();
                          AnimatedToast.show(context,
                              text: 'Activity log deleted',
                              icon: Icons.delete_outline_rounded,
                              color: accent);
                        },
                  icon: const Icon(Icons.delete_outline_rounded, size: 16),
                  label: const Text('Delete'),
                  style: TextButton.styleFrom(foregroundColor: Colors.white54),
                ),
              ],
            ),
          ),
        // Diagnostic builds only (see SpeedProbe).
        if (SpeedProbe.available && Platform.isAndroid)
          Padding(
            padding: const EdgeInsets.only(left: 56, right: 16, bottom: 10),
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: SpeedProbe.running ? null : _runSpeedProbe,
                icon: const Icon(Icons.speed_rounded, size: 16),
                label: Text(SpeedProbe.running ? 'Probing… (35 s)' : 'Speed probe'),
                style: TextButton.styleFrom(foregroundColor: accent),
              ),
            ),
          ),
      ],
    );
  }
}

/// Switch for misrouted media buttons. A multipoint Bluetooth headset paired to a
/// phone and a computer forwards play presses over both links, so pressing play on
/// the computer can start Auvy on the phone. `AuvyAudioHandler` already refuses the
/// obvious cases, but Android can't tell a key was misrouted, so this row is the
/// certain answer for people whose hardware does it.
/// Backed by [ListeningPolicy.allowExternalPlayStart].
class _ExternalPlayRow extends ConsumerStatefulWidget {
  const _ExternalPlayRow();
  @override
  ConsumerState<_ExternalPlayRow> createState() => _ExternalPlayRowState();
}

class _ExternalPlayRowState extends ConsumerState<_ExternalPlayRow> {
  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: ListeningPolicy.changeEpoch,
      builder: (context, _, __) => _ToggleRow(
        icon: Icons.headset_mic_rounded,
        tint: const Color(0xFF9FA8DA),
        title: "Wake Auvy with a headset button",
        // Describes what the switch does. It's only consulted when nothing has played in
        // this session; once you're listening, a press is honoured regardless (see
        // _shouldIgnoreExternalPlay).
        subtitle: "Lets a headset or lock-screen button start Auvy when nothing "
            "has played yet — once you're listening they always work. Off if a "
            "headset paired to two devices starts Auvy from the other one",
        value: ListeningPolicy.allowExternalPlayStart,
        onChanged: (v) async {
          await ListeningPolicy.setAllowExternalPlayStart(v);
        },
        unavailableReason: DesktopPlatform.isComputer ? DesktopPlatform.notYet : null,
      ),
    );
  }
}

/// Ignores the play some earbuds send by themselves a few seconds after a pause
/// (earbuds going into the case or back in). Backed by
/// [ListeningPolicy.ignoreEarbudBounce]; see AuvyAudioHandler.isEarbudBounce.
class _EarbudBounceRow extends ConsumerStatefulWidget {
  const _EarbudBounceRow();
  @override
  ConsumerState<_EarbudBounceRow> createState() => _EarbudBounceRowState();
}

class _EarbudBounceRowState extends ConsumerState<_EarbudBounceRow> {
  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: ListeningPolicy.changeEpoch,
      builder: (context, _, __) => _ToggleRow(
        icon: Icons.earbuds_rounded,
        tint: const Color(0xFF80DEEA),
        title: "Ignore earbud play after a pause",
        subtitle: "Some earbuds start music by themselves a few seconds after "
            "pausing, when one goes into its case. A quick press always plays, "
            "and headphones you press again are remembered as pressed",
        value: ListeningPolicy.ignoreEarbudBounce,
        onChanged: (v) async {
          await ListeningPolicy.setIgnoreEarbudBounce(v);
        },
        unavailableReason: DesktopPlatform.isComputer ? DesktopPlatform.notYet : null,
      ),
    );
  }
}

/// ListenBrainz scrobbling: paste a user token to turn it on. In Listening data,
/// because it's the only feature that sends listening history off the device, and
/// it obeys those switches (pausing history stops scrobbling; see the submit call in
/// player_system). The token is validated before it's stored, since a wrong token
/// would otherwise fail silently.
class _ScrobbleRow extends ConsumerStatefulWidget {
  const _ScrobbleRow();
  @override
  ConsumerState<_ScrobbleRow> createState() => _ScrobbleRowState();
}

class _ScrobbleRowState extends ConsumerState<_ScrobbleRow> {
  String? _user;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final t = await ScrobbleService.instance.readToken();
    if (!mounted) return;
    setState(() => _user = (t == null || t.isEmpty) ? null : 'Connected');
  }

  Future<void> _edit() async {
    final initialToken = await ScrobbleService.instance.readToken() ?? '';
    if (!mounted) return;
    final controller = TextEditingController(text: initialToken);
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        // Surface/shape/typography come from ThemeData.dialogTheme. See main.dart.
        title: const Text('ListenBrainz token',
            style: TextStyle(color: Colors.white, fontSize: AuvyTokens.fontXl)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Scrobble what you play to your own ListenBrainz history. '
              'Find your token at listenbrainz.org → Settings.',
              style: TextStyle(
                  color: Colors.white.withOpacity(0.72), fontSize: AuvyTokens.fontSm),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: controller,
              autofocus: true,
              // One opaque line, pasted rather than typed. `done` submits so
              // pressing Enter saves immediately without hunting for the button.
              textInputAction: TextInputAction.done,
              onSubmitted: (v) => Navigator.pop(ctx, v),
              style: AuvyTokens.field(const TextStyle(color: Colors.white, fontSize: AuvyTokens.fontMd)),
              decoration: InputDecoration(
                hintText: 'Paste token',
                hintStyle: AuvyTokens.field(TextStyle(color: Colors.white.withOpacity(0.55))),
                filled: true,
                fillColor: Colors.white.withOpacity(0.06),
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide.none),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, 'disconnect'),
              child: const Text('Disconnect',
                  style: TextStyle(color: Colors.redAccent))),
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text('Cancel',
                  style: TextStyle(color: Colors.white.withOpacity(0.78)))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, controller.text),
              child: const Text('Save')),
        ],
      ),
    ).whenComplete(() => Future.delayed(
        const Duration(milliseconds: 600), controller.dispose));
    if (action == null || !mounted) return;

    if (action == 'disconnect') {
      await ScrobbleService.instance.setToken(null);
      await _refresh();
      return;
    }

    setState(() => _busy = true);
    final check = await ScrobbleService.instance.validate(action);
    if (!mounted) return;
    final name = check.user;
    if (name == null) {
      setState(() => _busy = false);
      AnimatedToast.message(check.reached
          ? 'That token was rejected'
          : "Couldn't reach ListenBrainz. Try again when you're online");
      return;
    }
    await ScrobbleService.instance.setToken(action);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _user = name.isEmpty ? 'Connected' : name;
    });
    AnimatedToast.message('Scrobbling as $name');
  }

  @override
  Widget build(BuildContext context) {
    return _NavRow(
      icon: Icons.cloud_upload_outlined,
      tint: const Color(0xFFEBA13F),
      title: 'ListenBrainz',
      subtitle: _busy
          ? 'Checking token…'
          : (_user == null
              ? 'Off — scrobble your listens to an open history'
              : 'Scrobbling as $_user'),
      onTap: _busy ? () {} : _edit,
    );
  }
}

// No "Hide Shorts" row: with videos no longer fetched, a Short can't reach a list.
// SearchService.hideShorts stays true by default.

/// Sleep timer: music pauses after the chosen number of minutes. Armed state
/// shows the exact stop time and highlights the armed duration pill; "Off"
/// cancels. Session-only (never persisted).
/// Privacy switches for what Auvy records, plus what counts as a "play".
/// Local state mirrors the [ListeningPolicy] statics (they're deliberately not
/// a provider — they're read from hot paths like the position tick).
class _ListeningPolicyBlock extends ConsumerStatefulWidget {
  const _ListeningPolicyBlock();
  @override
  ConsumerState<_ListeningPolicyBlock> createState() =>
      _ListeningPolicyBlockState();
}

class _ListeningPolicyBlockState extends ConsumerState<_ListeningPolicyBlock> {
  /// Region chooser. Returns the ISO code, '' for "follow the device", or null
  /// when dismissed without choosing.
  Future<String?> _pickRegion(BuildContext context) async {
    return showAdaptiveSheet<String>(
      context: context,
      useRootNavigator: true,
      backgroundColor: AppColors.modalPanel,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) {
        final popup = DesktopPopupScope.of(ctx);
        return SafeArea(
        top: !popup,
        bottom: !popup,
        child: ConstrainedBox(
          constraints: BoxConstraints(
              maxHeight: MediaQuery.of(ctx).size.height * 0.7),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(20, 18, popup ? 10 : 20, 8),
                child: Row(children: [
                  const Expanded(
                    child: Text('Content region',
                        style: TextStyle(
                            color: Colors.white,
                            fontSize: AuvyTokens.fontXl,
                            fontWeight: FontWeight.w600)),
                  ),
                  if (popup)
                    IconButton(
                      tooltip: 'Close',
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.close_rounded,
                          color: Colors.white60, size: 20),
                      onPressed: () => Navigator.pop(ctx),
                    ),
                ]),
              ),
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 0, 20, 12),
                child: Text(
                    'Charts, new releases and search ranking come from this '
                    'country.',
                    style: TextStyle(color: Colors.white60, fontSize: AuvyTokens.fontSm)),
              ),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: kRegionOptions.length,
                  itemBuilder: (ctx, i) {
                    final (code, label) = kRegionOptions[i];
                    final selected = ListeningPolicy.contentCountry == code;
                    return ListTile(
                      dense: true,
                      onTap: () => Navigator.pop(ctx, code),
                      title: Text(label,
                          style: TextStyle(
                              color: selected ? Colors.white : Colors.white70,
                              fontSize: AuvyTokens.fontMd,
                              fontWeight: selected
                                  ? FontWeight.w600
                                  : FontWeight.w500)),
                      trailing: selected
                          ? Icon(Icons.check_rounded,
                              color: ref.read(themeProvider), size: 19)
                          : null,
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final themeColor = ref.watch(themeProvider);
    return ValueListenableBuilder<int>(
      valueListenable: ListeningPolicy.changeEpoch,
      builder: (context, _, __) {
        final seconds = ListeningPolicy.scrobbleSeconds;
        final percent = ListeningPolicy.scrobblePercent;

        // The "pause history" switches are on PrivacyPage, next to the matching
        // clear actions.
        return Column(children: [
      _ToggleRow(
        icon: Icons.download_for_offline_rounded,
        tint: const Color(0xFFA5D6A7),
        title: "Auto-download liked songs",
        subtitle: "Save liked tracks for offline (Wi-Fi only)",
        value: ListeningPolicy.autoDownloadOnLike,
        onChanged: (v) async {
          await ListeningPolicy.setAutoDownloadOnLike(v);
          if (mounted) setState(() {});
        },
      ),
      const _SectionDivider(),
      // ignore: unused_element
      // Content region. Decides which CHARTS, "new releases" and search ranking
      // YouTube Music returns — it was hardcoded to US for everyone.
      Padding(
        padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
        child: Row(children: [
          const _IconChip(icon: Icons.public_rounded, tint: Color(0xFF81D4FA)),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text("Content region", style: settingsTitleStyle(context)),
                const SizedBox(height: 2),
                Text(
                    ListeningPolicy.contentCountry.isEmpty
                        ? "Following your device (${ListeningPolicy.effectiveCountry})"
                        : "Charts and releases from ${ListeningPolicy.contentCountry}",
                    style: settingsSubtitleStyle(context)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          GestureDetector(
            onTap: () async {
              final picked = await _pickRegion(context);
              if (picked == null) return;
              // '' = follow the device locale again.
              await ListeningPolicy.setRegion(country: picked);
              if (mounted) setState(() {});
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.white.withOpacity(0.08),
                borderRadius: BorderRadius.circular(11),
              ),
              child: Text(
                  ListeningPolicy.contentCountry.isEmpty
                      ? 'Auto'
                      : ListeningPolicy.contentCountry,
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: AuvyTokens.fontXs,
                      fontWeight: FontWeight.w600)),
            ),
          ),
        ]),
      ),
      const _SectionDivider(),
      _ToggleRow(
        icon: Icons.lightbulb_outline_rounded,
        tint: const Color(0xFFFFF176),
        title: "Keep screen on",
        subtitle: "Don't let the screen sleep while Auvy is open",
        value: ListeningPolicy.keepScreenOn,
        onChanged: (v) async {
          await ListeningPolicy.setKeepScreenOn(v);
          if (mounted) setState(() {});
        },
      ),
      const _SectionDivider(),
      // Which tab the app opens on. Someone who lives in their own library
      // shouldn't have to tap past a recommendation feed every launch.
      Padding(
        padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
        child: Row(children: [
          const _IconChip(
              icon: Icons.launch_rounded, tint: Color(0xFF90CAF9)),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text("Open on", style: settingsTitleStyle(context)),
                SizedBox(height: 2),
                Text("Which tab Auvy starts on",
                    style: settingsSubtitleStyle(context)),
              ],
            ),
          ),
          for (final entry in const [(0, 'Home'), (1, 'Search'), (2, 'Library')])
            Padding(
              padding: const EdgeInsets.only(left: 6),
              child: GestureDetector(
                onTap: () async {
                  await ListeningPolicy.setDefaultOpenTab(entry.$1);
                  if (mounted) setState(() {});
                },
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: ListeningPolicy.defaultOpenTab == entry.$1
                        ? const Color(0xFF90CAF9)
                        : Colors.white.withOpacity(0.07),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(entry.$2,
                      style: TextStyle(
                          color: ListeningPolicy.defaultOpenTab == entry.$1
                              ? Colors.black
                              : Colors.white60,
                          fontSize: AuvyTokens.fontXs,
                          fontWeight: FontWeight.w600)),
                ),
              ),
            ),
        ]),
      ),
      const _SectionDivider(),
      // How much of a track must be heard before it counts. Whichever of the
      // two limits comes FIRST wins, so a 2-minute track can still count.
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const _IconChip(
                icon: Icons.timer_outlined, tint: Color(0xFFFFF59D)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text("Counts as a play",
                      style: TextStyle(
                          color: Colors.white,
                          fontSize: AuvyTokens.fontLg,
                          fontWeight: FontWeight.w600)),
                  const SizedBox(height: 2),
                  Text(
                    "After ${seconds}s or ${(percent * 100).round()}% of the track "
                    "— whichever is first",
                    style: TextStyle(
                        color: Colors.white.withOpacity(0.72), fontSize: AuvyTokens.fontXs),
                  ),
                ],
              ),
            ),
          ]),
          const SizedBox(height: 6),
          DesktopGlassSlider(
            activeTrackColor: themeColor,
            inactiveTrackColor: Colors.white.withOpacity(0.14),
            accentColor: themeColor,
            baseTrackHeight: 4.0,
            child: Slider(
              value: seconds.toDouble(),
              min: 5,
              max: 120,
              divisions: 23,
              activeColor: themeColor,
              label: "${seconds}s",
              onChanged: (v) => setState(() {
                ListeningPolicy.scrobbleSeconds = v.round();
              }),
              onChangeEnd: (v) => ListeningPolicy.setScrobbleSeconds(v.round()),
            ),
          ),
          DesktopGlassSlider(
            activeTrackColor: themeColor,
            inactiveTrackColor: Colors.white.withOpacity(0.14),
            accentColor: themeColor,
            baseTrackHeight: 4.0,
            child: Slider(
              value: percent,
              min: 0.1,
              max: 1.0,
              divisions: 9,
              activeColor: themeColor,
              label: "${(percent * 100).round()}%",
              onChanged: (v) => setState(() {
                ListeningPolicy.scrobblePercent = v;
              }),
              onChangeEnd: (v) => ListeningPolicy.setScrobblePercent(v),
            ),
          ),
        ]),
      ),
    ]);
      },
    );
  }
}

/// A status card, not a quality picker: the app measures throughput and mid-track
/// stalls (adaptive_bitrate.dart), so a manual Auto/High/Medium/Low choice would
/// only be less informed. Data saver stays its own setting: it's about a data
/// allowance, not smoothness, which is the user's decision.
class _AudioQualityBlock extends ConsumerWidget {
  const _AudioQualityBlock();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeColor = ref.watch(themeProvider);
    // Read, not watched: the ladder is a transport detail kept off PlayerState
    // so it doesn't rebuild every listening widget on each resolve. It is
    // therefore accurate as of opening this page, which is all a status line
    // needs to be.
    final rung = ref.read(playerProvider.notifier).bitrateDecision;
    final ceiling = rung.ceilingBps;
    final label = ceiling == 0
        ? 'Best available'
        : '${(ceiling / 1000).round()} kbps';
    final detail = ceiling == 0
        ? 'Your connection is keeping up, so Auvy is streaming the highest '
            'quality this track offers.'
        : 'Auvy stepped down to keep the music playing without stalling. It '
            'moves back up on its own when the connection recovers.';

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            const _IconChip(
                icon: Icons.high_quality_rounded, tint: Color(0xFF80D8FF)),
            const SizedBox(width: 12),
            const Text("Streaming quality",
                style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w600,
                    fontSize: AuvyTokens.fontMd)),
          ]),
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            decoration: BoxDecoration(
              color: themeColor.withOpacity(0.12),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: themeColor.withOpacity(0.55), width: 1.2),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.auto_awesome_rounded, color: themeColor, size: 20),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Text("Automatic",
                              style: TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w600,
                                fontSize: AuvyTokens.fontMd,
                              )),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.right,
                                style: TextStyle(
                                  color: themeColor,
                                  fontWeight: FontWeight.w600,
                                  fontSize: AuvyTokens.fontSm,
                                )),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(detail,
                          style: TextStyle(
                              color: Colors.white.withOpacity(0.72),
                              fontSize: AuvyTokens.fontXs,
                              height: 1.35)),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(
            "Quality now follows your measured connection speed, so there is "
            "nothing to choose. To cap data use deliberately, turn on Data saver.",
            style: TextStyle(
                color: Colors.white.withOpacity(0.66), fontSize: AuvyTokens.fontXs, height: 1.35),
          ),
        ],
      ),
    );
  }
}

class _EqBlock extends ConsumerWidget {
  const _EqBlock();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final eqEnabled = ref.watch(playerProvider.select((p) => p.eqEnabled));

    return Column(children: [
      _ToggleRow(
        icon: Icons.tune_rounded,
        tint: const Color(0xFFFFAB91),
        title: "Equalizer",
        subtitle: "Adjust audio frequencies to your liking",
        value: eqEnabled,
        onChanged: (_) => ref.read(playerProvider.notifier).toggleEq(),
      ),
      if (eqEnabled) ...[
        const SizedBox(height: 4),
        const EqBandSlider(bandIndex: 0, label: '60 Hz (Bass)'),
        const EqBandSlider(bandIndex: 1, label: '230 Hz'),
        const EqBandSlider(bandIndex: 2, label: '910 Hz (Mids)'),
        const EqBandSlider(bandIndex: 3, label: '3.6 kHz'),
        const EqBandSlider(bandIndex: 4, label: '14 kHz (Treble)'),
        const SizedBox(height: 10),
      ],
    ]);
  }
}

// Interface

class SliderStyleBlock extends ConsumerWidget {
  const SliderStyleBlock();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final currentStyle = ref.watch(sliderStyleProvider);
    final themeColor = ref.watch(themeProvider);

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            const _IconChip(icon: Icons.linear_scale_rounded, tint: Color(0xFF80CBC4)),
            const SizedBox(width: 12),
            const Text("Player slider style",
                style: TextStyle(
                    color: Colors.white, fontWeight: FontWeight.w600, fontSize: AuvyTokens.fontMd)),
          ]),
          const SizedBox(height: 14),

          // Live animated preview.
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
            decoration: BoxDecoration(
              color: Colors.black.withOpacity(0.25),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: Colors.white.withOpacity(0.06)),
            ),
            child: Column(children: [
              const Text('Live preview', style: AuvyTokens.caption),
              const SizedBox(height: 14),
              _SliderPreviewAnimator(style: currentStyle, themeColor: themeColor),
            ]),
          ),
          const SizedBox(height: 12),

          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              childAspectRatio: 3.6,
              crossAxisSpacing: 10,
              mainAxisSpacing: 10,
            ),
            itemCount: SliderStyle.values.length,
            itemBuilder: (context, index) {
              final style = SliderStyle.values[index];
              final isSelected = style == currentStyle;

              return GestureDetector(
                onTap: () {
                  HapticService.selection();
                  ref.read(sliderStyleProvider.notifier).setStyle(style);
                },
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  decoration: BoxDecoration(
                    color: isSelected ? themeColor.withOpacity(0.12) : Colors.white.withOpacity(0.04),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: isSelected ? themeColor : Colors.transparent,
                      width: 1.2,
                    ),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        isSelected ? Icons.check_circle_rounded : Icons.circle_outlined,
                        color: isSelected ? themeColor : Colors.white30,
                        size: 15,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        // Sentence case: "Elastic", not "ELASTIC".
                        style.name.isEmpty
                            ? style.name
                            : style.name[0].toUpperCase() + style.name.substring(1),
                        style: AuvyTokens.caption.copyWith(
                          color: isSelected ? themeColor : AuvyTokens.textSecondary,
                          fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

// Data & Storage

class _DataSaverBlock extends ConsumerWidget {
  const _DataSaverBlock();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final connectivity = ref.watch(connectivityProvider);
    final themeColor = ref.watch(themeProvider);

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const _IconChip(icon: Icons.data_saver_on_rounded, tint: Color(0xFFA5D6A7)),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text("Data saver",
                        style: TextStyle(
                            color: Colors.white, fontWeight: FontWeight.w600, fontSize: AuvyTokens.fontMd)),
                    const SizedBox(height: 2),
                    Text(
                      connectivity.isOffline
                          ? "No internet connection"
                          : "Connected via ${connectivity.isWifi ? 'WiFi' : 'Mobile Data'}",
                      style: TextStyle(
                          color: Colors.white.withOpacity(0.66), fontSize: AuvyTokens.fontXs),
                    ),
                  ],
                ),
              ),
              Icon(
                connectivity.isOffline ? Icons.signal_wifi_off_rounded : Icons.wifi_rounded,
                color: connectivity.isOffline ? Colors.redAccent : const Color(0xFFA5D6A7),
                size: 18,
              ),
            ],
          ),
          const SizedBox(height: 12),
          _DataSaverOption(
            label: "Off",
            subtitle: "Use data freely",
            isSelected: connectivity.dataSaverMode == DataSaverMode.off,
            icon: Icons.cloud_done_rounded,
            onTap: () =>
                ref.read(connectivityProvider.notifier).setDataSaverMode(DataSaverMode.off),
            themeColor: themeColor,
          ),
          _DataSaverOption(
            label: "WiFi Only",
            subtitle: "Limit usage on mobile data",
            isSelected: connectivity.dataSaverMode == DataSaverMode.wifi,
            icon: Icons.wifi_rounded,
            onTap: () =>
                ref.read(connectivityProvider.notifier).setDataSaverMode(DataSaverMode.wifi),
            themeColor: themeColor,
          ),
          _DataSaverOption(
            label: "Always",
            subtitle: "Minimize data usage everywhere",
            isSelected: connectivity.dataSaverMode == DataSaverMode.always,
            icon: Icons.data_saver_on_rounded,
            onTap: () => ref
                .read(connectivityProvider.notifier)
                .setDataSaverMode(DataSaverMode.always),
            themeColor: themeColor,
          ),
        ],
      ),
    );
  }
}

class _UsageBlock extends ConsumerStatefulWidget {
  const _UsageBlock();

  @override
  ConsumerState<_UsageBlock> createState() => _UsageBlockState();
}

class _UsageBlockState extends ConsumerState<_UsageBlock> {
  @override
  void initState() {
    super.initState();
    // Pull the native player's byte count before showing a total: audio never passes
    // Dart's HTTP client (TrackFetcher and ExoPlayer on Android, AuvyStreamLoader on
    // iOS). Done when the screen opens, the only time anyone looks (see
    // DataUsageNotifier.syncNativeAudioBytes).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(dataUsageProvider.notifier).syncNativeAudioBytes();
    });
  }

  @override
  Widget build(BuildContext context) {
    final stats = ref.watch(dataUsageProvider);
    final themeColor = ref.watch(themeProvider);

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        children: [
          Row(children: [
            const _IconChip(icon: Icons.donut_small_rounded, tint: Color(0xFFFFCC80)),
            const SizedBox(width: 12),
            const Expanded(
              child: Text("Session data usage",
                  style: TextStyle(
                      color: Colors.white, fontWeight: FontWeight.w600, fontSize: AuvyTokens.fontMd)),
            ),
            TextButton(
              onPressed: () {
                ref.read(dataUsageProvider.notifier).reset();
                AnimatedToast.show(context,
                    text: "Stats reset", icon: Icons.refresh, color: themeColor);
              },
              style: TextButton.styleFrom(
                foregroundColor: themeColor,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                minimumSize: const Size(0, 32),
              ),
              child: const Text("Reset", style: TextStyle(fontSize: AuvyTokens.fontXs, fontWeight: FontWeight.w600)),
            ),
          ]),
          const SizedBox(height: 10),
          // Labelled for what it measures: data through the app's own HTTP client this
          // session.
          _RowStat("App data this session", "${stats.totalMB} MB"),
          Divider(color: Colors.white.withOpacity(0.06), height: 20),
          _RowStat(
              "Artwork",
              "${((stats.bytesByCategory['artwork'] ?? 0) / (1024 * 1024)).toStringAsFixed(2)} MB"),
          Divider(color: Colors.white.withOpacity(0.06), height: 20),
          _RowStat("Session Requests", "${stats.requestCount}"),
          const SizedBox(height: 8),
          Text(
            "Covers, lyrics and metadata. Music streaming is handled by the "
            "system player and is not included here.",
            style: TextStyle(
                color: Colors.white.withOpacity(0.45), fontSize: AuvyTokens.fontXxs, height: 1.35),
          ),
        ],
      ),
    );
  }
}

class _CacheBlock extends ConsumerWidget {
  const _CacheBlock();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cacheManager = AudioCacheManager();
    final currentLimit = ref.watch(playerProvider.select((s) => s.maxCacheSizeMB));
    final themeColor = ref.watch(themeProvider);

    return ValueListenableBuilder<int>(
      valueListenable: AudioCacheManager.cacheEpoch,
      builder: (context, _, __) {
        final stats = cacheManager.getCacheStats();
        // The limit cannot be dragged below the space the cache already holds — that
        // setting would be violated the moment it was made, and honouring it would
        // mean deleting tracks the user never asked to lose. Kept 100 MB below the
        // ceiling so the control always has somewhere left to travel.
        final cachedFloorMB = cacheManager.autoCacheFloorMB();
        final double sliderMin =
            cachedFloorMB <= 100 ? 100 : cachedFloorMB.clamp(100, 1900).toDouble();

        return Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                const _IconChip(icon: Icons.sd_storage_rounded, tint: Color(0xFF90CAF9)),
                const SizedBox(width: 12),
                const Text("Storage & Cache",
                    style: TextStyle(
                        color: Colors.white, fontWeight: FontWeight.w600, fontSize: AuvyTokens.fontMd)),
              ]),
              const SizedBox(height: 12),
              _RowStat("Cached Tracks", "${stats['cachedTracks']}"),
              Divider(color: Colors.white.withOpacity(0.06), height: 20),
              _RowStat("Storage Used", "${stats['totalSizeMB']} / $currentLimit MB"),
              const SizedBox(height: 14),
              Text("Cache size limit",
                  style: TextStyle(
                      color: Colors.white.withOpacity(0.75),
                      fontSize: AuvyTokens.fontSm,
                      fontWeight: FontWeight.w600)),
              SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 3,
                  thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
                  overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
                ),
                child: DesktopGlassSlider(
                  activeTrackColor: themeColor,
                  inactiveTrackColor: Colors.white.withOpacity(0.12),
                  accentColor: themeColor,
                  baseTrackHeight: 4.0,
                  child: Slider(
                    // Clamped so the thumb can't sit outside its own track after the
                    // floor rises — Slider asserts on a value below `min`.
                    value: currentLimit.toDouble().clamp(sliderMin, 2000),
                    min: sliderMin,
                    max: 2000, // 2GB
                    // One stop per 100 MB across whatever range is left, so the steps
                    // stay round numbers as the floor moves.
                    divisions: ((2000 - sliderMin) / 100).round().clamp(1, 19),
                    activeColor: themeColor,
                    inactiveColor: Colors.white.withOpacity(0.12),
                    label: "$currentLimit MB",
                    onChanged: (val) =>
                        ref.read(playerProvider.notifier).setCacheLimit(val.toInt()),
                  ),
                ),
              ),
              // Says WHY the slider stops where it does. Without this the floor just
              // reads as a broken control.
              if (sliderMin > 100)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    "Can't go below the ${cachedFloorMB} MB already cached — "
                    "clear the cache to free it",
                    style: TextStyle(
                        color: Colors.white.withOpacity(0.66), fontSize: AuvyTokens.fontXs),
                  ),
                ),
              const SizedBox(height: 8),
              Row(children: [
                Expanded(
                  child: _PillButton(
                    icon: Icons.delete_sweep_rounded,
                    label: "Clear cache",
                    onTap: () async {
                      HapticService.medium();
                      await cacheManager.clearAllCache();
                      if (!context.mounted) return;
                      AnimatedToast.show(context,
                          text: "Cache cleared (Downloads kept)",
                          icon: Icons.cleaning_services,
                          color: themeColor);
                    },
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _PillButton(
                    icon: Icons.folder_open_rounded,
                    label: "Scan device",
                    onTap: () async {
                      AnimatedToast.show(context,
                          text: "Scanning device…", icon: Icons.search, color: themeColor);
                      final n =
                          await ref.read(libraryProvider.notifier).importDeviceDownloads();
                      if (context.mounted) {
                        AnimatedToast.show(
                          context,
                          text: n > 0 ? "Imported $n track(s) from device" : "No new tracks found",
                          icon: n > 0 ? Icons.library_music : Icons.info_outline,
                          color: themeColor,
                        );
                      }
                    },
                  ),
                ),
              ]),
            ],
          ),
        );
      },
    );
  }
}

class _PillButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  const _PillButton({required this.icon, required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 44,
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(0.07),
          borderRadius: BorderRadius.circular(13),
          border: Border.all(color: Colors.white.withOpacity(0.07)),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: Colors.white70, size: 16),
            const SizedBox(width: 8),
            Text(label,
                style: const TextStyle(
                    color: Colors.white, fontSize: AuvyTokens.fontSm, fontWeight: FontWeight.w600)),
          ],
        ),
      ),
    );
  }
}

// Account

class _AccountBlock extends ConsumerWidget {
  const _AccountBlock();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accountState = ref.watch(accountProvider);
    final themeColor = ref.watch(themeProvider);

    if (!accountState.isLoggedIn) {
      return Padding(
        padding: const EdgeInsets.all(14),
        child: Row(children: [
          const _IconChip(icon: Icons.person_off_rounded, tint: Color(0xFFB0BEC5)),
          const SizedBox(width: 12),
          Text("No accounts connected.",
              style: TextStyle(color: Colors.white.withOpacity(0.72), fontSize: AuvyTokens.fontSm)),
        ]),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            const _IconChip(icon: Icons.account_circle_rounded, tint: Color(0xFF80D8FF)),
            const SizedBox(width: 12),
            const Expanded(
              child: Text("Primary display profile",
                  style: TextStyle(
                      color: Colors.white, fontWeight: FontWeight.w600, fontSize: AuvyTokens.fontMd)),
            ),
          ]),
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.only(left: 46),
            child: Text("Choose which profile to show as your main avatar and name.",
                style: TextStyle(color: Colors.white.withOpacity(0.66), fontSize: AuvyTokens.fontXs)),
          ),
          const SizedBox(height: 14),

          if (accountState.youtube != null)
            _ProfileOption(
              label: "YouTube",
              username: accountState.youtube!.displayName,
              icon: Icons.play_circle_fill_rounded,
              // YouTube is the only account profile.
              isSelected: true,
              onTap: () =>
                  ref.read(accountProvider.notifier).setPreferredPrimary(AccountType.youtube),
              themeColor: themeColor,
            ),

          Divider(color: Colors.white.withOpacity(0.06), height: 28),

          // Cloud backup status (automatic, with live state): backups run after every
          // library, history and taste change, and this row shows the real state, including
          // failures.
          _CloudBackupStatusRow(themeColor: themeColor),

          Divider(color: Colors.white.withOpacity(0.06), height: 28),

          // Which devices this account is signed in on, next to cloud backup: where the
          // account lives, and who else holds it. Only shown when signed in. Not a session
          // limit (see ActiveDevicesPage for why).
          if (accountState.youtube != null) ...[
            _NavRow(
              icon: Icons.devices_rounded,
              tint: const Color(0xFFA5D6A7),
              title: "Active devices",
              subtitle: "See where you're signed in, and sign a device out",
              onTap: () => Navigator.push(context,
                  MainLayout.smoothRoute(const ActiveDevicesPage())),
            ),
            Divider(color: Colors.white.withOpacity(0.06), height: 28),
          ],

          // A copy of the library the USER owns
          // Sits beside the cloud row on purpose: that one protects against
          // Auvy's mistakes, this one protects against Auvy being unavailable.
          // See LibraryExportService.
          _LibraryExportRow(themeColor: themeColor),

          Divider(color: Colors.white.withOpacity(0.06), height: 28),

          // Connect / disconnect actions.
          Align(
            alignment: Alignment.centerLeft,
            child: const Text('Connections', style: AuvyTokens.sectionLabel),
          ),
          const SizedBox(height: 10),
          // Import the signed-in account's YouTube Music playlists. This lived on
          // the removed Library account panel as an easily-missed ⟳ icon; it's the
          // one genuinely useful ACTION in that panel, so it gets a real labelled
          // button here.
          if (accountState.youtube != null) ...[
            SizedBox(
              width: double.infinity,
              height: 44,
              child: TextButton.icon(
                onPressed: () async {
                  AnimatedToast.message('Syncing YouTube Music library…');
                  final count = await ref
                      .read(accountProvider.notifier)
                      .importAllAccountPlaylists();
                  AnimatedToast.message(count > 0
                      ? 'Imported $count YouTube Music playlist'
                          '${count == 1 ? '' : 's'}'
                      : 'Nothing imported — is your YT Music library empty?');
                },
                icon: const Icon(Icons.sync_rounded, size: 18),
                label: const Text("Sync YouTube Music playlists"),
                style: TextButton.styleFrom(
                  backgroundColor: Colors.red.withOpacity(0.14),
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
              ),
            ),
            const SizedBox(height: 8),
          ],
          Divider(color: Colors.white.withOpacity(0.06), height: 28),

          // Danger zone: delete Auvy account
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.red.withOpacity(0.07),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.redAccent.withOpacity(0.25)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // The four-line explanation moved behind an ⓘ — it matters once,
                // then costs a quarter of the screen forever. See InfoHint.
                Row(children: [
                  const Text("Danger zone",
                      style: TextStyle(
                          color: Colors.redAccent,
                          fontWeight: FontWeight.w600,
                          fontSize: AuvyTokens.fontSm)),
                  const Spacer(),
                  const InfoHint(
                    title: 'Deleting your account',
                    tint: Colors.redAccent,
                    message:
                        'Delete removes your Auvy data — library, listening '
                        'history, taste profile and downloads — from Auvy and '
                        'from this device.\n\n'
                        'Your Google/YouTube account is NOT affected: nothing is '
                        'changed or removed on YouTube itself.\n\n'
                        'Signing in again starts completely fresh, with no way to '
                        'recover the deleted data.',
                  ),
                ]),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  height: 44,
                  child: TextButton.icon(
                    onPressed: () => _confirmDeleteAccount(context, ref, themeColor),
                    icon: const Icon(Icons.delete_forever_rounded, size: 18),
                    label: const Text("Delete account"),
                    style: TextButton.styleFrom(
                      backgroundColor: Colors.red.withOpacity(0.14),
                      foregroundColor: Colors.redAccent,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Confirms and performs the "Delete account" flow (see
  /// [AccountNotifier.deleteAuvyAccount]), then hard-resets the app to the
  /// splash/login-gate so the user starts as a brand-new user.
  void _confirmDeleteAccount(BuildContext context, WidgetRef ref, Color themeColor) {
    final accountNotifier = ref.read(accountProvider.notifier);
    final rootNav = Navigator.of(context, rootNavigator: true);
    showDialog(
      context: context,
      useRootNavigator: true,
      builder: (ctx) => AlertDialog(
        // Surface/shape/typography come from ThemeData.dialogTheme. See main.dart.
        title: const Text("Delete account?", style: TextStyle(color: Colors.white)),
        content: const Text(
          "This permanently deletes your Auvy data (library, playlists, listening "
          "history, recommendations and downloaded files) from Auvy's servers and "
          "this phone.\n\nThis does NOT delete your Google/YouTube account. If you "
          "sign in again with the same account, you'll start over from scratch.\n\n"
          "The sign-in record Auvy's service keeps (your account and its devices) "
          "is erased when you ask the person who approved your account.",
          style: TextStyle(color: Colors.white70, fontSize: AuvyTokens.fontSm, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text("Cancel", style: TextStyle(color: Colors.white54)),
          ),
          TextButton(
            onPressed: () async {
              Navigator.pop(ctx); // close the confirm dialog
              // Non-dismissible progress spinner while everything is wiped.
              showDialog(
                context: rootNav.context,
                useRootNavigator: true,
                barrierDismissible: false,
                builder: (_) => const Center(child: CircularProgressIndicator()),
              );
              bool erased = false;
              try {
                erased = await accountNotifier.deleteAuvyAccount();
              } catch (_) {
                if (rootNav.mounted && rootNav.canPop()) rootNav.pop();
                AnimatedToast.message("Couldn't delete account right now — try again");
                return;
              }
              if (!rootNav.mounted) return;
              // A partial delete mustn't look complete: if the cloud copy survived, signing in
              // again with the same account would restore everything (the backup is keyed by
              // the Google identity), so the user is told now.
              if (!erased) {
                AnimatedToast.message(
                    'Deleted on this device, but the cloud copy could not be '
                    'erased — try again while signed in');
              }
              // Hard-reset the navigation stack back to the splash screen, which
              // re-runs the login-gate → onboarding → tutorial as a new user.
              rootNav.pushAndRemoveUntil(
                MaterialPageRoute(builder: (_) => const SplashScreen()),
                (route) => false,
              );
            },
            child: const Text("Delete",
                style: TextStyle(color: Colors.redAccent, fontWeight: FontWeight.w600)),
          ),
        ],
      ),
    );
  }
}

class _ProfileOption extends StatelessWidget {
  final String label;
  final String username;
  final IconData icon;
  final bool isSelected;
  final VoidCallback onTap;
  final Color themeColor;

  const _ProfileOption({
    required this.label,
    required this.username,
    required this.icon,
    required this.isSelected,
    required this.onTap,
    required this.themeColor,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () {
        HapticService.selection();
        onTap();
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        decoration: BoxDecoration(
          color: isSelected ? themeColor.withOpacity(0.14) : Colors.white.withOpacity(0.04),
          borderRadius: BorderRadius.circular(14),
          border:
              Border.all(color: isSelected ? themeColor : Colors.transparent, width: 1.2),
        ),
        child: Row(
          children: [
            Icon(icon, color: isSelected ? themeColor : Colors.white54, size: 20),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label,
                      style: TextStyle(
                        color: isSelected ? Colors.white : Colors.white70,
                        fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                        fontSize: AuvyTokens.fontMd,
                      )),
                  Text(username,
                      style:
                          TextStyle(color: Colors.white.withOpacity(0.66), fontSize: AuvyTokens.fontXs)),
                ],
              ),
            ),
            if (isSelected) Icon(Icons.check_circle_rounded, color: themeColor, size: 20),
          ],
        ),
      ),
    );
  }
}

class _RowStat extends StatelessWidget {
  final String label;
  final String value;
  const _RowStat(this.label, this.value);

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(label, style: TextStyle(color: Colors.white.withOpacity(0.78), fontSize: AuvyTokens.fontSm)),
        Text(value,
            style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w600,
                fontSize: AuvyTokens.fontSm,
                fontFamily: 'monospace')),
      ],
    );
  }
}

class EqBandSlider extends ConsumerStatefulWidget {
  final int bandIndex;
  final String label;

  const EqBandSlider({
    super.key,
    required this.bandIndex,
    required this.label,
  });

  @override
  ConsumerState<EqBandSlider> createState() => _EqBandSliderState();
}

class _EqBandSliderState extends ConsumerState<EqBandSlider> {
  // Holds the temporary slider value only while the user's finger is dragging
  double? _localDragValue;

  @override
  Widget build(BuildContext context) {
    // select(), so the band sliders don't rebuild on every PlayerState write.
    final isEqEnabled = ref.watch(playerProvider.select((p) => p.eqEnabled));
    final savedValue =
        ref.watch(playerProvider.select((p) => p.eqBands[widget.bandIndex]));
    final themeColor = ref.watch(themeProvider);

    // If dragging, use the local value for smooth UI. Otherwise, use the global saved state.
    final currentValue = _localDragValue ?? savedValue;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24.0),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                widget.label,
                style: TextStyle(
                    color: isEqEnabled ? Colors.white.withOpacity(0.75) : Colors.grey,
                    fontSize: AuvyTokens.fontSm),
              ),
              Text(
                '${(currentValue > 0 ? '+' : '')}${currentValue.toStringAsFixed(1)} dB',
                style: TextStyle(
                  color: isEqEnabled ? themeColor : Colors.grey,
                  fontWeight: FontWeight.w600,
                  fontSize: AuvyTokens.fontSm,
                ),
              ),
            ],
          ),
        ),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 3,
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
          ),
          child: DesktopGlassSlider(
            activeTrackColor: themeColor,
            inactiveTrackColor: Colors.white.withOpacity(0.12),
            accentColor: themeColor,
            baseTrackHeight: 4.0,
            enabled: isEqEnabled,
            child: Slider(
              min: -12.0,
              max: 12.0,
              divisions: 24, // Snaps to 1dB increments
              value: currentValue,
              label: '${currentValue > 0 ? '+' : ''}${currentValue.round()} dB',
              activeColor: themeColor,
              inactiveColor: Colors.white.withOpacity(0.12),
              // Only enable the slider if the master EQ switch is ON
              onChanged: isEqEnabled
                  ? (newValue) {
                      // 1. Update UI smoothly
                      setState(() {
                        _localDragValue = newValue;
                      });

                      // 2. Apply DSP effect in real-time to the audio layer, but DON'T persist/save yet
                      final newBands =
                          List<double>.from(ref.read(playerProvider).eqBands);
                      newBands[widget.bandIndex] = newValue;
                      ref
                          .read(playerProvider.notifier)
                          .applyEqBands(newBands, persist: false);
                    }
                  : null,
              onChangeEnd: isEqEnabled
                  ? (finalValue) {
                      // 3. User let go of the slider. Save to disk and update global Riverpod state.
                      final newBands =
                          List<double>.from(ref.read(playerProvider).eqBands);
                      newBands[widget.bandIndex] = finalValue;
                      ref
                          .read(playerProvider.notifier)
                          .applyEqBands(newBands, persist: true);

                      // 4. Clear local state so it goes back to safely reading from Riverpod
                      setState(() {
                        _localDragValue = null;
                      });
                    }
                  : null,
            ),
          ),
        ),
      ],
    );
  }
}

class _DataSaverOption extends StatelessWidget {
  final String label;
  final String subtitle;
  final bool isSelected;
  final IconData icon;
  final VoidCallback onTap;
  final Color themeColor;

  const _DataSaverOption({
    required this.label,
    required this.subtitle,
    required this.isSelected,
    required this.icon,
    required this.onTap,
    required this.themeColor,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () {
        HapticService.selection();
        onTap();
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        decoration: BoxDecoration(
          color: isSelected ? themeColor.withOpacity(0.14) : Colors.white.withOpacity(0.04),
          borderRadius: BorderRadius.circular(14),
          border:
              Border.all(color: isSelected ? themeColor : Colors.transparent, width: 1.2),
        ),
        child: Row(
          children: [
            Icon(icon, color: isSelected ? themeColor : Colors.white54, size: 20),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      color: isSelected ? Colors.white : Colors.white70,
                      fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                      fontSize: AuvyTokens.fontMd,
                    ),
                  ),
                  Text(
                    subtitle,
                    style: TextStyle(color: Colors.white.withOpacity(0.66), fontSize: AuvyTokens.fontXs),
                  ),
                ],
              ),
            ),
            if (isSelected) Icon(Icons.check_circle_rounded, color: themeColor, size: 20),
          ],
        ),
      ),
    );
  }
}

class _SliderPreviewAnimator extends StatefulWidget {
  final SliderStyle style;
  final Color themeColor;
  const _SliderPreviewAnimator({required this.style, required this.themeColor});

  @override
  State<_SliderPreviewAnimator> createState() => _SliderPreviewAnimatorState();
}

class _SliderPreviewAnimatorState extends State<_SliderPreviewAnimator>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: const Duration(seconds: 4));
    _play();
  }

  /// Two sweeps, then it rests part-way: a preview that never stopped
  /// would redraw the screen every frame for as long as Settings is open.
  /// Picking another style plays it again.
  void _play() {
    _controller.repeat(count: 2).then((_) {
      // A last part-sweep, so it rests part-way along like a playing song.
      if (!mounted) return;
      _controller
        ..value = 0
        ..animateTo(0.62, duration: const Duration(milliseconds: 2480));
    }, onError: (_) {});
  }

  @override
  void didUpdateWidget(_SliderPreviewAnimator old) {
    super.didUpdateWidget(old);
    if (old.style != widget.style) _play();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // RepaintBoundary: contains the preview's repaints to the slider while
    // it plays.
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, child) {
          final progress = _controller.value;
          switch (widget.style) {
            case SliderStyle.liquid:
              // Must match the player page exactly: the squiggly fluid slider.
              return AuvyFluidSlider(
                value: progress,
                isPlaying: true,
                activeColor: widget.themeColor,
                inactiveColor: Colors.white24,
                onChanged: (_) {},
              );
            case SliderStyle.waveform:
              return WaveformSlider(progress: progress, themeColor: widget.themeColor, onChanged: (_) {}, levels: WaveformSlider.sample);
            case SliderStyle.material:
              return MaterialThumbSlider(progress: progress, themeColor: widget.themeColor, onChanged: (_) {});
            case SliderStyle.minimal:
              return MinimalSlider(progress: progress, themeColor: widget.themeColor, onChanged: (_) {});
            // isPlaying: true in the picker — a preview that sat still would show
            // the paused look and misrepresent what the style does.
            case SliderStyle.comet:
              return CometSlider(progress: progress, themeColor: widget.themeColor, isPlaying: true, onChanged: (_) {});
            case SliderStyle.elastic:
              return ElasticSlider(progress: progress, themeColor: widget.themeColor, onChanged: (_) {});
            case SliderStyle.pulse:
              return PulseSlider(progress: progress, themeColor: widget.themeColor, isPlaying: true, onChanged: (_) {});
            case SliderStyle.flow:
              return FlowSlider(progress: progress, themeColor: widget.themeColor, isPlaying: true, onChanged: (_) {});
            case SliderStyle.segmented:
              return SegmentedSlider(progress: progress, themeColor: widget.themeColor, onChanged: (_) {});
            case SliderStyle.timeline:
              return TimelineSlider(progress: progress, themeColor: widget.themeColor, onChanged: (_) {});
          }
        },
      ),
    );
  }
}

/// Live cloud-backup status row for the account section. Shows the real sync
/// state (last successful backup / failure reason / not connected) and lets
/// the user tap to force a backup right now. Replaces a static "Automatic"
/// label that kept claiming success while pushes silently failed.
class _CloudBackupStatusRow extends ConsumerStatefulWidget {
  final Color themeColor;
  const _CloudBackupStatusRow({required this.themeColor});

  @override
  ConsumerState<_CloudBackupStatusRow> createState() =>
      _CloudBackupStatusRowState();
}

class _CloudBackupStatusRowState extends ConsumerState<_CloudBackupStatusRow> {
  bool _busy = false;
  int? _lastBackupMs;

  @override
  void initState() {
    super.initState();
    _loadMarker();
  }

  Future<void> _loadMarker() async {
    final prefs = await SharedPreferences.getInstance();
    if (mounted) {
      setState(() => _lastBackupMs = prefs.getInt('cloud_last_backup_ms'));
    }
  }

  String _ago(int ms) {
    final d =
        DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(ms));
    if (d.inMinutes < 1) return 'just now';
    if (d.inHours < 1) return '${d.inMinutes} min ago';
    if (d.inDays < 1) return '${d.inHours} h ago';
    return '${d.inDays} day${d.inDays == 1 ? '' : 's'} ago';
  }

  Future<void> _backupNow() async {
    if (_busy) return;
    HapticService.light();
    setState(() => _busy = true);
    final ok = await ref.read(accountProvider.notifier).backupNow();
    await _loadMarker();
    if (!mounted) return;
    setState(() => _busy = false);
    AnimatedToast.message(ok
        ? "Backup complete"
        : "Backup failed — ${CloudSyncService.lastPushError ?? 'not signed in'}");
  }

  @override
  Widget build(BuildContext context) {
    // Watch accountProvider so sign-in/out or backup updates repaint this row live.
    ref.watch(accountProvider);
    final active = CloudSyncService.instance.isActive;
    final error = CloudSyncService.lastPushError;
    final needsMerge = active && CloudSyncService.instance.needsRemoteMerge;
    final failed = active && (error != null || needsMerge);

    final IconData icon;
    final Color iconColor;
    final String title;
    final String subtitle;
    if (!active) {
      icon = Icons.cloud_off_rounded;
      iconColor = Colors.white38;
      title = "Cloud backup — not connected";
      subtitle = "Tap to sign in and back up your library, history and taste.";
    } else if (needsMerge) {
      icon = Icons.cloud_sync_rounded;
      iconColor = Colors.amberAccent;
      title = "Cloud backup — out of sync";
      subtitle = "Another device pushed newer data. Tap to sync & converge.";
    } else if (failed) {
      icon = Icons.cloud_off_rounded;
      iconColor = Colors.redAccent;
      title = "Cloud backup — failed";
      subtitle = "Last attempt didn't reach the cloud — tap to retry. ($error)";
    } else {
      icon = Icons.cloud_done_rounded;
      iconColor = widget.themeColor;
      title = "Cloud backup — automatic";
      // "Last synced", because the value is the sync watermark: after a restore it's the
      // time the restored backup was made, not the time of the restore.
      subtitle = _lastBackupMs != null
          ? "Syncs after every change. Last synced ${_ago(_lastBackupMs!)} — tap to back up now."
          : "Your library, history and taste sync to your account after every change.";
    }

    return InkWell(
      onTap: _busy ? null : _backupNow,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          children: [
            _busy
                ? SizedBox(
                    width: 34,
                    height: 34,
                    child: Center(
                      child: SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: widget.themeColor)),
                    ))
                : _IconChip(icon: icon, tint: iconColor),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: failed
                          ? settingsTitleStyle(context).copyWith(color: Colors.redAccent)
                          : settingsTitleStyle(context)),
                  const SizedBox(height: 2),
                  Text(subtitle, style: settingsSubtitleStyle(context)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// Library export row (Account card). Writes a plain-JSON copy of the library, taste
// profile and recognition history to a public folder and can read the newest back.
// Beside the cloud row because it covers a different case: Auvy not being there at
// all (no approved account, no Worker, no install). Restore is always confirmed and
// describes the file first ("412 tracks, 11 playlists"); the service also refuses
// to replace content with emptiness (see LibraryExportService.import).
class _LibraryExportRow extends ConsumerStatefulWidget {
  final Color themeColor;
  const _LibraryExportRow({required this.themeColor});

  @override
  ConsumerState<_LibraryExportRow> createState() => _LibraryExportRowState();
}

class _LibraryExportRowState extends ConsumerState<_LibraryExportRow> {
  /// Stands for the "Choose a file…" row so the sheet can return one type.
  /// A File that cannot exist, so it can never be confused with a real one.
  static final File _pickSentinel = File(String.fromCharCode(0));

  bool _busy = false;
  String? _note;

  /// The folder part of a path, for telling the user where the file went.
  String _folderOf(String path) {
    final parts = path.split(RegExp(r'[/\\]')).where((p) => p.isNotEmpty).toList();
    return parts.length >= 2 ? parts[parts.length - 2] : path;
  }

  Future<void> _export() async {
    setState(() { _busy = true; _note = null; });
    final path = await LibraryExportService.instance.export();
    if (!mounted) return;
    // Report where the file landed. On desktop, saveToDownloads writes straight
    // to ~/Downloads/Auvy (absolute path, visible in Finder/Explorer). On
    // Android, a MediaStore save returns a relative display path ("Download/Auvy/…")
    // while an absolute path means private storage. On iOS, Documents is visible
    // in Files ("On My iPhone → Auvy").
    final bool saved = path != null;
    final bool isDesktop = Platform.isMacOS || Platform.isWindows;
    final bool visible = saved && (Platform.isIOS || isDesktop || !path.startsWith('/'));
    setState(() {
      _busy = false;
      _note = !saved
          ? "Couldn't write anywhere — storage is unavailable."
          : Platform.isIOS
              ? 'Saved to Files, under "On My iPhone → Auvy". Copy it off the '
                  'phone to keep it beyond this install.'
              : isDesktop
                  ? 'Saved to $path — visible in Downloads/Auvy.'
                  : visible
                      ? 'Saved to $path — visible in Files under Download/Auvy.'
                      : 'Saved inside the app, where no file manager can show it. '
                          'That copy also goes when Auvy is uninstalled.';
    });
    AnimatedToast.message(!saved
        ? 'Export failed'
        : Platform.isIOS
            ? 'Saved to Files → On My iPhone → Auvy'
            : isDesktop
                ? 'Saved to Downloads/Auvy'
                : visible
                    ? 'Saved to Download/Auvy'
                    : 'Saved inside the app only');
  }

  /// Pick a backup file, then restore it — Auvy's own or another app's.
  ///
  /// The list is what the device actually holds (see
  /// LibraryExportService.findBackups), so a `.backup` copied over from another
  /// phone or another player shows up beside Auvy's own exports.
  Future<void> _restore() async {
    setState(() { _busy = true; _note = null; });
    final files = await LibraryExportService.instance.findBackups();
    // Stat backup files asynchronously up front so ListView.builder never calls
    // statSync() on the UI thread while scrolling the sheet.
    final entries = await Future.wait(files.map((f) async {
      var size = '';
      var when = '';
      try {
        final stat = await f.stat();
        size = '${(stat.size / 1024).toStringAsFixed(0)} KB';
        when = stat.modified.toLocal().toString().split('.').first;
      } catch (_) {}
      return (file: f, size: size, when: when);
    }));
    if (!mounted) return;
    setState(() => _busy = false);
    final chosen = await showAdaptiveSheet<File>(
      context: context,
      useRootNavigator: true,
      backgroundColor: AppColors.modalPanel,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) {
        final popup = DesktopPopupScope.of(ctx);
        return SafeArea(
        top: !popup,
        bottom: !popup,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(20, 18, popup ? 10 : 20, 6),
              child: Row(
                children: [
                  const Expanded(
                    child: Text('Restore from a file',
                        style: TextStyle(
                            color: Colors.white,
                            fontSize: AuvyTokens.fontLg,
                            fontWeight: FontWeight.w600)),
                  ),
                  if (popup)
                    IconButton(
                      tooltip: 'Close',
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.close_rounded,
                          color: Colors.white60, size: 20),
                      onPressed: () => Navigator.pop(ctx),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                    'Auvy backups, other players’ backups (Metrolist and the '
                    'apps it shares a format with) and Spotify data exports.',
                    style: TextStyle(
                        color: Colors.white.withOpacity(0.66), fontSize: AuvyTokens.fontXs)),
              ),
            ),
            // First, not a fallback: without "all files access" the scanned list below only
            // shows files Auvy wrote itself. The system picker reaches other apps' backups,
            // Drive, SD cards and so on.
            ListTile(
              leading: Icon(Icons.folder_open_rounded,
                  color: widget.themeColor, size: 22),
              title: const Text('Choose a file…',
                  style: TextStyle(
                      color: Colors.white,
                      fontSize: AuvyTokens.fontMd,
                      fontWeight: FontWeight.w600)),
              subtitle: Text(
                  Platform.isIOS
                      ? 'Browse Files, iCloud Drive or another service'
                      : 'Browse the phone, Drive or an SD card',
                  style: TextStyle(
                      color: Colors.white.withOpacity(0.55), fontSize: AuvyTokens.fontXs)),
              onTap: () => Navigator.pop(ctx, _pickSentinel),
            ),
            Divider(height: 1, color: Colors.white.withOpacity(0.06)),
            if (entries.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 18),
                child: Text(
                    'No backups saved by Auvy on this phone yet. Use “Choose a '
                    'file…” for one from another app.',
                    style: TextStyle(
                        color: Colors.white.withOpacity(0.5), fontSize: AuvyTokens.fontXs)),
              ),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: entries.length,
                itemBuilder: (_, i) {
                  final entry = entries[i];
                  final f = entry.file;
                  final name = f.path.split(RegExp(r'[/\\]')).last;
                  final size = entry.size;
                  final when = entry.when;
                  final mine = name.startsWith('auvy-library-');
                  return ListTile(
                    leading: Icon(
                        mine
                            ? Icons.restore_rounded
                            : Icons.folder_zip_outlined,
                        color: mine
                            ? widget.themeColor
                            : Colors.white.withOpacity(0.6),
                        size: 22),
                    title: Text(name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: AuvyTokens.fontMd,
                            fontWeight: FontWeight.w600)),
                    subtitle: Text(
                        '${_folderOf(f.path)}  ·  $size  ·  $when',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            color: Colors.white.withOpacity(0.55),
                            fontSize: AuvyTokens.fontXs)),
                    onTap: () => Navigator.pop(ctx, f),
                  );
                },
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      );
      },
    );
    if (chosen == null || !mounted) return;

    // "Choose a file…": use the system picker's result. Every branch below reads
    // `target`, never `chosen`, because for the picker option `chosen` is a
    // placeholder file that doesn't exist.
    File target = chosen;
    // The picked file is a copy in the app cache (the picker grants a URI, not a
    // lasting path), and it's deleted in the finally below so another app's library
    // doesn't stay inside Auvy.
    File? pickedCopy;
    try {
      if (chosen == _pickSentinel) {
        final picked = await LibraryExportService.instance.pickBackupFile();
        pickedCopy = picked?.file;
        if (picked == null || !mounted) return;
        target = picked.file;
        print('restore: picked "${picked.name}" '
            '(${await target.length()} bytes)');
      } else {
        print('restore: chosen ${target.path}');
      }
      await _dispatchRestore(target);
    } finally {
      try {
        if (pickedCopy != null && await pickedCopy.exists()) {
          await pickedCopy.delete();
        }
      } catch (_) {}
    }
  }

  /// Route one file to the importer that understands it.
  Future<void> _dispatchRestore(File target) async {

    // Auvy's own format first: it is the only one that can restore SETTINGS and
    // play history wholesale, so it must not be mistaken for a foreign archive.
    // Busy while it's read: a large file takes a moment, and the screen sat
    // still with nothing to show for it.
    setState(() => _busy = true);
    final summary = await LibraryExportService.instance.peek(target);
    if (!mounted) return;
    setState(() => _busy = false);
    if (summary != null) {
      await _restoreOwn(target, summary);
      return;
    }
    // Then a foreign DATABASE backup (Metrolist and the players it shares a
    // format with) — real ids, importable as-is.
    if (await ForeignBackupReader.looksForeign(target)) {
      await _restoreForeign(target);
      return;
    }
    // Last, a file with only names (a Spotify data export, a CSV): each track must be
    // matched against the catalogue.
    print('restore: not an Auvy or database backup — trying it as a track list');
    await _importTrackListFile(target);
  }

  Future<void> _restoreOwn(File file, Map<String, int> summary) async {
    final ok = await _confirm(
      title: 'Restore this backup?',
      body: '${file.path.split(RegExp(r'[/\\]')).last}\n\n'
          '${summary['playlists'] ?? 0} playlists · '
          '${summary['likedSongs'] ?? 0} liked songs\n\n'
          'Your current library will be replaced by this copy. Anything the '
          'file does not contain is left alone.',
      action: 'Restore',
    );
    if (ok != true || !mounted) return;

    setState(() => _busy = true);
    final prefsBefore = await SharedPreferences.getInstance();
    final countsBefore =
        PlayTally.decode(prefsBefore.getString('intel_play_counts'));
    final restored = await LibraryExportService.instance.import(file);
    if (restored > 0) {
      // Plays the file adds, credited to this device so the next merge
      // (baseline + every device's tally) doesn't drop them.
      final countsAfter =
          PlayTally.decode(prefsBefore.getString('intel_play_counts'));
      await PlayTally.instance.credit({
        for (final e in countsAfter.entries)
          if (e.value > (countsBefore[e.key] ?? 0))
            e.key: e.value - (countsBefore[e.key] ?? 0),
      });
    }
    // Prefs are the source of truth for these providers, so they have to be told
    // to re-read — the same reason the cloud restore reloads them.
    if (restored > 0) {
      try { await ref.read(intelligenceProvider.notifier).reloadFromStorage(); } catch (_) {}
      try { await ref.read(artworkOverrideProvider.notifier).reloadFromStorage(); } catch (_) {}
      try { await ref.read(libraryProvider.notifier).reloadFromStorage(); } catch (_) {}
      try {
        final intel = ref.read(intelligenceProvider);
        ref.read(libraryProvider.notifier).refreshTop50(
            intel.playCounts, intel.trackMetadata, intel.firstPlayTimestamps);
      } catch (_) {}
      try { await ref.read(playerProvider.notifier).reloadSettings(); } catch (_) {}
      try { await ref.read(audiobookLibraryProvider.notifier).reload(); } catch (_) {}
      try { await ref.read(keepFreshProvider.notifier).reload(); } catch (_) {}
      try { ref.invalidate(recentPlaylistsProvider); } catch (_) {}
      // An unpushed change like any edit: without it, the next launch saw a
      // newer cloud copy, no local changes, and restored over the file.
      try { CloudSyncService.instance.scheduleBackup(); } catch (_) {}
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _note = restored < 0
          ? 'That file could not be restored.'
          : 'Restored $restored section(s).';
    });
    AnimatedToast.message(
        restored < 0 ? 'Restore failed' : 'Library restored from file');
  }

  /// Imports another player's backup, merged, never applied wholesale: another app's
  /// library is additional, and overwriting would delete playlists made here. See
  /// LibraryNotifier.mergeImportedLibrary.
  Future<void> _restoreForeign(File file) async {
    setState(() => _busy = true);
    final imported = await ForeignBackupReader.read(file);
    if (!mounted) return;
    setState(() => _busy = false);
    if (imported == null || imported.isEmpty) {
      setState(() => _note =
          "That file isn't a library backup Auvy can read.");
      AnimatedToast.message("Can't read that backup");
      return;
    }

    // Say what is in the file, including what is NOT.
    //
    // A Metrolist library whose playlists are its own generated ones (Weekly /
    // Monthly Most Played) has NO local track mappings at all, so "0 playlists"
    // is the honest count, and a user who expected their playlists needs to be
    // told that before the import, not left wondering afterwards.
    final ok = await _confirm(
      title: 'Import from ${imported.sourceApp}?',
      body: '${file.path.split(RegExp(r'[/\\]')).last}\n\n'
          '${imported.likedSongs.length} liked songs · '
          '${imported.playlists.length} playlists · '
          '${imported.librarySongs.length} in library · '
          '${imported.trackCount} tracks in total\n\n'
          '${imported.playlists.isEmpty ? 'This backup holds no playlist track '
              'lists — that app keeps its playlists on YouTube, so only the '
              'songs themselves are in the file.\n\n' : ''}'
          'Everything is ADDED to your library — nothing you already have is '
          'replaced or removed. A playlist whose name you already use is '
          'imported alongside yours, not merged into it.',
      action: 'Import',
    );
    if (ok != true || !mounted) return;

    setState(() => _busy = true);
    final lib = ref.read(libraryProvider.notifier);
    // Library-but-not-liked tracks would otherwise be read, counted and then
    // silently dropped — they land in their own playlist so nothing in the file
    // goes missing without being mentioned.
    final playlists = Map<String, List<Song>>.from(imported.playlists);
    final likedIds = imported.likedSongs.map((s) => s.id).toSet();
    final extras =
        imported.librarySongs.where((s) => !likedIds.contains(s.id)).toList();
    if (extras.isNotEmpty) {
      playlists['${imported.sourceApp} Library'] = extras;
    }
    final result = lib.mergeImportedLibrary(
      sourceApp: imported.sourceApp,
      likedSongs: imported.likedSongs,
      playlists: playlists,
      albums: [
        for (final a in imported.albums)
          Album(
            id: a.id,
            title: a.title,
            image: a.image,
            releaseDate: a.year?.toString() ?? '',
            recordType: 'album',
            subtitle: a.year != null ? 'Album • ${a.year}' : 'Album',
          ),
      ],
      artists: [
        for (final a in imported.artists)
          Song(id: a.id, title: a.name, artist: a.name, image: a.image),
      ],
    );

    // Play counts feed Top 50, Quick Picks and Wrapped. Merged with the
    // metadata for the same tracks, because a count for a track the app has no
    // metadata for cannot be rendered or recommended and is dropped.
    try {
      final meta = <String, Song>{
        // Every track the backup has a count or a play date for. Without this the
        // profile could only keep numbers for tracks that also happened to be in
        // a playlist or liked, and the rest were read and thrown away.
        ...imported.tracksWithHistory,
      };
      for (final s in [
        ...imported.likedSongs,
        ...imported.librarySongs,
        ...imported.history,
        for (final list in imported.playlists.values) ...list,
      ]) {
        meta[s.id] = s;
      }
      ref.read(intelligenceProvider.notifier).mergeImportedPlayCounts(
            imported.playCounts,
            meta,
            // The event log, so the taste profile inherits WHEN they listened —
            // not just how often. Everything time-based in stats and Wrapped
            // reads these stamps.
            playStamps: imported.playLog.stamps,
            firstPlayMs: imported.playLog.firstPlayMs,
            lastPlayMs: imported.playLog.lastPlayMs,
          );
    } catch (_) {}

    // Their searches, so the search screen does not start blank on a phone that
    // has years of history behind it.
    try {
      if (imported.searchHistory.isNotEmpty) {
        final search = ref.read(searchServiceProvider);
        for (final q in imported.searchHistory) {
          await search.addQueryToHistory(q);
        }
      }
    } catch (_) {}

    // Make the app act on the imported data: My Top 50 and Quick Picks are derived
    // from the taste profile and don't re-derive by themselves, so refresh them now.
    try {
      final intel = ref.read(intelligenceProvider);
      ref.read(libraryProvider.notifier).refreshTop50(
          intel.playCounts, intel.trackMetadata, intel.firstPlayTimestamps);
    } catch (_) {}
    // Unawaited: it fetches over the network, and the import is already finished.
    try {
      ref.read(homeProvider.notifier).refreshHome();
    } catch (_) {}

    // Identified songs the other app logged. Appended, then the ledger is
    // re-capped by its own writer. See RecognitionHistory.
    try {
      if (imported.recognitions.isNotEmpty) {
        await RecognitionHistory.addAll([
          for (final r in imported.recognitions)
            RecognitionEntry(
              title: r.title,
              artist: r.artist,
              coverArtUrl: r.cover.isEmpty ? null : r.cover,
              at: DateTime.fromMillisecondsSinceEpoch(
                  r.atMs > 0 ? r.atMs : DateTime.now().millisecondsSinceEpoch),
            ),
        ]);
      }
    } catch (_) {}

    if (!mounted) return;
    setState(() {
      _busy = false;
      _note = result.isEmpty
          ? 'Nothing new to import — you already have all of it.'
          : 'Added ${result.playlists} playlists (${result.playlistTracks} '
              'tracks) and ${result.likedSongs} liked songs.';
    });
    AnimatedToast.message(result.isEmpty
        ? 'Already up to date'
        : 'Imported from ${imported.sourceApp}');
  }

  /// Imports a file with only track names (a Spotify "Download your data" export, an
  /// Exportify CSV, a hand-made list). One catalogue search per track (the same
  /// matcher as pasted Spotify links), so the user is told before it starts that it
  /// can take minutes.
  Future<void> _importTrackListFile(File file) async {
    setState(() => _busy = true);
    final parsed = await TrackListFileParser.parse(file);
    if (!mounted) return;
    setState(() => _busy = false);
    if (parsed == null || parsed.trackCount == 0) {
      setState(() =>
          _note = "That file isn't a backup or a track list Auvy can read.");
      AnimatedToast.message("Can't read that file");
      return;
    }

    final ok = await _confirm(
      title: 'Import from ${parsed.sourceApp}?',
      body: '${file.path.split(RegExp(r'[/\\]')).last}\n\n'
          '${parsed.groups.length} list(s) · ${parsed.trackCount} tracks\n\n'
          'This file has no playable links in it — only song and artist names — '
          'so each track is matched against the catalogue first. That takes '
          'roughly a second per track and needs a connection. Nothing you '
          'already have is replaced.',
      action: 'Import',
    );
    if (ok != true || !mounted) return;

    final progress = ValueNotifier<String>('Starting…');
    var dialogOpen = true;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            children: [
              const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2)),
              const SizedBox(width: 14),
              Expanded(
                child: ValueListenableBuilder<String>(
                  valueListenable: progress,
                  builder: (_, text, __) => Text(text,
                      style: const TextStyle(color: Colors.white, fontSize: AuvyTokens.fontSm)),
                ),
              ),
            ],
          ),
        ),
      ),
    ).whenComplete(() {
      dialogOpen = false;
      progress.dispose();
    });

    final rootNav = Navigator.of(context, rootNavigator: true);
    final lib = ref.read(libraryProvider.notifier);
    final search = ref.read(searchServiceProvider);
    final playlists = <String, List<Song>>{};
    final liked = <Song>[];
    var missing = 0;
    Object? importError;

    try {
      for (final group in parsed.groups) {
        final label = group.name;
        final resolved = await lib.resolveQueriesToSongs(
          group.queries,
          search,
          onProgress: (done, total) {
            if (dialogOpen) {
              progress.value = 'Matching “$label” — $done of $total';
            }
          },
        );
        missing += resolved.missing;
        if (resolved.songs.isEmpty) continue;
        if (group.kind == GroupKind.liked) {
          liked.addAll(resolved.songs);
        } else {
          playlists[label] = resolved.songs;
        }
      }
    } catch (e) {
      importError = e;
      print('ERROR: track list import error: $e');
    } finally {
      if (dialogOpen && rootNav.mounted && rootNav.canPop()) {
        rootNav.pop();
      }
    }

    if (!mounted) return;

    if (importError != null && liked.isEmpty && playlists.isEmpty) {
      setState(() {
        _busy = false;
        _note = 'Import failed — check your network connection and try again.';
      });
      AnimatedToast.message('Import failed');
      return;
    }

    final result = lib.mergeImportedLibrary(
      sourceApp: parsed.sourceApp,
      likedSongs: liked,
      playlists: playlists,
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      _note = result.isEmpty
          ? 'Nothing new to import — you already have all of it.'
          : 'Added ${result.playlists} playlists (${result.playlistTracks} '
              'tracks) and ${result.likedSongs} liked songs'
              '${missing > 0 ? ', $missing could not be matched' : ''}'
              '${importError != null ? ' (import partially interrupted)' : ''}.';
    });
    AnimatedToast.message(result.isEmpty
        ? 'Already up to date'
        : 'Imported from ${parsed.sourceApp}');
  }

  Future<bool?> _confirm(
          {required String title,
          required String body,
          required String action}) =>
      showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title,
              style: const TextStyle(color: Colors.white, fontSize: AuvyTokens.fontLg)),
          content: Text(body,
              style: TextStyle(
                  color: Colors.white.withOpacity(0.72), fontSize: AuvyTokens.fontSm)),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                style: TextButton.styleFrom(foregroundColor: widget.themeColor),
                child: Text(action)),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    // A settings row like the others (icon chip, shared title and subtitle
    // styles), with its two actions under the text so the description is
    // never cut short.
    // The page pads the row (padded()), as it does the cloud row above.
    return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _IconChip(icon: Icons.save_alt_rounded, tint: widget.themeColor),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Save a copy to this phone', style: settingsTitleStyle(context)),
                const SizedBox(height: 2),
                Text(
                  _note ??
                      'Writes your playlists, likes and listening history to a '
                          '.backup file you can copy anywhere. Restore reads '
                          'Auvy backups and other players’ too.',
                  style: settingsSubtitleStyle(context),
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: _busy
                      ? const Padding(
                          padding: EdgeInsets.all(12),
                          child: SizedBox(
                              width: 16, height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2)),
                        )
                      : Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            TextButton(
                              onPressed: _restore,
                              style: TextButton.styleFrom(
                                  foregroundColor: Colors.white.withValues(alpha: 0.7)),
                              child: const Text('Restore'),
                            ),
                            TextButton(
                              onPressed: _export,
                              style: TextButton.styleFrom(foregroundColor: widget.themeColor),
                              child: const Text('Save'),
                            ),
                          ],
                        ),
                ),
              ],
            ),
          ),
        ],
    );
  }
}

// Updates

/// "Check for updates" with the last-check time underneath and a spinner while
/// checking. The time comes from [UpdateState], so it's accurate after a restart.
class _UpdateCheckRow extends ConsumerStatefulWidget {
  const _UpdateCheckRow();

  @override
  ConsumerState<_UpdateCheckRow> createState() => _UpdateCheckRowState();
}

class _UpdateCheckRowState extends ConsumerState<_UpdateCheckRow> {
  DateTime? _lastChecked;
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final at = await UpdateState.lastCheckedAt();
    if (mounted) setState(() => _lastChecked = at);
  }

  Future<void> _check() async {
    if (_checking) return;
    setState(() => _checking = true);
    HapticService.selection();
    await UpdaterService.checkForUpdates(
        context, ref.read(themeProvider), manualCheck: true);
    if (!mounted) return;
    setState(() => _checking = false);
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final themeColor = ref.watch(themeProvider);
    return InkWell(
      onTap: _check,
      borderRadius: BorderRadius.circular(20),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            _IconChip(
                icon: Icons.system_update_alt_rounded,
                tint: const Color(0xFF80D8FF)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text("Check for updates",
                      style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                          fontSize: AuvyTokens.fontMd)),
                  const SizedBox(height: 2),
                  Text(
                    _checking
                        ? "Checking…"
                        : UpdateState.formatLastChecked(_lastChecked),
                    style: TextStyle(
                        color: Colors.white.withOpacity(0.66), fontSize: AuvyTokens.fontXs),
                  ),
                ],
              ),
            ),
            if (_checking)
              SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: themeColor),
              )
            else
              Icon(Icons.chevron_right_rounded,
                  color: Colors.white.withOpacity(0.30), size: 20),
          ],
        ),
      ),
    );
  }
}

/// The two update toggles (like HYDRV's `UpdatePreferences`): whether to check on
/// launch, and whether a found update shows a banner. Separate because one is a
/// data choice ("may Auvy contact GitHub?") and the other an attention choice ("may
/// it interrupt me?").
class _UpdateTogglesBlock extends ConsumerStatefulWidget {
  const _UpdateTogglesBlock();

  @override
  ConsumerState<_UpdateTogglesBlock> createState() =>
      _UpdateTogglesBlockState();
}

class _UpdateTogglesBlockState extends ConsumerState<_UpdateTogglesBlock> {
  bool? _onLaunch;
  String _skipped = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final a = await UpdateState.checkOnLaunch();
    final s = await UpdateState.skippedTag();
    if (mounted) {
      setState(() {
        _onLaunch = a;
        _skipped = s;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    // Nothing renders until both prefs are read, so the switches don't visibly flip
    // after appearing.
    if (_onLaunch == null) {
      return const SizedBox(height: 8);
    }
    return Column(
      children: [
        _ToggleRow(
          icon: Icons.cloud_sync_rounded,
          tint: const Color(0xFF80CBC4),
          title: "Check on launch",
          subtitle: "Look for a new version when Auvy starts",
          value: _onLaunch!,
          onChanged: (v) async {
            setState(() => _onLaunch = v);
            await UpdateState.setCheckOnLaunch(v);
          },
        ),
        // Only shown when there IS something skipped — otherwise it's a dead row
        // explaining a state you're not in.
        if (_skipped.isNotEmpty) ...[
          const _SectionDivider(),
          _NavRow(
            icon: Icons.undo_rounded,
            tint: const Color(0xFFB0BEC5),
            title: "Un-skip v$_skipped",
            subtitle: "You chose to skip this version — show it again",
            onTap: () async {
              final wasSkipped = _skipped;
              await UpdateState.setSkippedTag('');
              await UpdateState.setLastNotifiedTag('');
              if (mounted) setState(() => _skipped = '');
              if (context.mounted) {
                AnimatedToast.show(context,
                    text: "v$wasSkipped will be offered again",
                    icon: Icons.undo_rounded,
                    color: ref.read(themeProvider));
              }
            },
          ),
        ],
      ],
    );
  }
}

/// Android: whether battery optimization may stop music with the screen
/// off. Shown only while it can (Auvy not exempt); a tap brings Android's own
/// prompt.
class _BackgroundPlayRow extends StatefulWidget {
  const _BackgroundPlayRow();

  @override
  State<_BackgroundPlayRow> createState() => _BackgroundPlayRowState();
}

class _BackgroundPlayRowState extends State<_BackgroundPlayRow>
    with WidgetsBindingObserver {
  bool _exempt = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _check();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Back from Android's prompt or its settings: read it again.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _check();
  }

  Future<void> _check() async {
    if (!Platform.isAndroid) return;
    final exempt = await BatteryOptimizationService.isExempt();
    if (mounted && exempt != _exempt) setState(() => _exempt = exempt);
  }

  @override
  Widget build(BuildContext context) {
    if (!Platform.isAndroid || _exempt) return const SizedBox.shrink();
    return Column(children: [
      const _SectionDivider(),
      _NavRow(
        icon: Icons.battery_alert_rounded,
        tint: const Color(0xFFFFB74D),
        title: "Keep playing with the screen off",
        subtitle: "Battery optimization can pause music or stop the next track "
            "loading while the phone is locked. Tap to let Auvy run.",
        onTap: BatteryOptimizationService.request,
      ),
    ]);
  }
}

/// New release alerts are always on; this row shows only when the phone has
/// notifications blocked for Auvy, and opens the way to allow them.
class _WhatsNewAlertsRow extends ConsumerWidget {
  const _WhatsNewAlertsRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(whatsNewProvider);
    if (Platform.isWindows || s.permission != 'denied') return const SizedBox.shrink();
    return Column(children: [
      const _SectionDivider(),
      _NavRow(
      icon: Icons.notifications_off_outlined,
      tint: const Color(0xFF90CAF9),
      title: "Release alerts are blocked",
      subtitle: Platform.isMacOS
          ? "Notifications are off for Auvy in System Settings. Click to allow them."
          : "Notifications are off for Auvy in your phone's settings. Tap to allow them.",
      onTap: () => ref.read(whatsNewProvider.notifier).enableNotifications(),
      ),
    ]);
  }
}

/// "SideStore refresh": the signature's status, opening the page that keeps it
/// fresh (the automation, the reminders and the by-hand confirmation). Only on
/// an iPhone install that has a signature (not Android, not an App Store build).
class _SigningReminderRow extends ConsumerWidget {
  const _SigningReminderRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(signingReminderProvider);
    if (!Platform.isIOS || (s.expiresAt == null && !s.renewedUnseen)) {
      return const SizedBox.shrink();
    }
    return Column(
      children: [
        const _SectionDivider(),
        _NavRow(
          icon: Icons.verified_user_outlined,
          tint: const Color(0xFFA5D6A7),
          title: "SideStore refresh",
          subtitle: sideStoreRefreshSummary(context, s),
          onTap: () => Navigator.push(
              context, MainLayout.smoothRoute(const SideStoreRefreshPage())),
        ),
      ],
    );
  }
}

// Sub-page shells. These two live in this file because they render the private
// `_CacheBlock`/`_UsageBlock`/`_AccountBlock` widgets; sub-pages that don't
// (Privacy, Theme, Stream sources) are separate files built on the same
// `SettingsSubPage` shell.

typedef _SubSettingsPage = SettingsSubPage;

class StoragePage extends StatelessWidget {
  const StoragePage({super.key});

  @override
  Widget build(BuildContext context) => const _SubSettingsPage(
        title: 'Storage & data',
        children: [_StorageBreakdownBlock(), _CacheBlock(), _UsageBlock()],
      );
}

class AccountPage extends StatelessWidget {
  const AccountPage({super.key});

  @override
  Widget build(BuildContext context) => const _AccountFlowPage();
}

/// Account & backup on a phone, in Flow's settings groups: who is signed in,
/// the backups, the devices, YouTube Music, and deleting the account.
class _AccountFlowPage extends ConsumerWidget {
  const _AccountFlowPage();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final account = ref.watch(accountProvider);
    final themeColor = ref.watch(themeProvider);
    final scheme = AccentTones.of(themeColor).scheme;
    Widget padded(Widget row) =>
        Padding(padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12), child: row);

    if (!account.isLoggedIn) {
      return _SubSettingsPage(title: 'Account & backup', children: [
        padded(Row(children: [
          Icon(Icons.person_off_rounded, color: scheme.onSurfaceVariant),
          const SizedBox(width: 16),
          Text('No account connected', style: settingsTitleStyle(context)),
        ])),
      ]);
    }
    return _SubSettingsPage(
      title: 'Account & backup',
      // Who is signed in, above the groups.
      header: Padding(
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
        child: Row(children: [
          CircleAvatar(
            radius: 28,
            backgroundColor: scheme.secondaryContainer,
            backgroundImage: account.avatarUrl != null ? NetworkImage(account.avatarUrl!) : null,
            child: account.avatarUrl == null
                ? Icon(Icons.person_rounded, color: scheme.onSecondaryContainer)
                : null,
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(account.displayName ?? 'Signed in',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: scheme.onSurface, fontSize: 20, fontWeight: FontWeight.w500)),
                if (account.email != null)
                  Text(account.email!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 14)),
              ],
            ),
          ),
        ]),
      ),
      children: [
        const SettingsGroupLabel('Backup'),
        Column(children: [
          padded(_CloudBackupStatusRow(themeColor: themeColor)),
          const SettingsDivider(),
          padded(_LibraryExportRow(themeColor: themeColor)),
        ]),
        if (account.youtube != null) ...[
          const SettingsGroupLabel('Devices'),
          _NavRow(
            icon: Icons.devices_rounded,
            tint: const Color(0xFFA5D6A7),
            title: "Active devices",
            subtitle: "See where you're signed in, and sign a device out",
            onTap: () => Navigator.push(context, MainLayout.smoothRoute(const ActiveDevicesPage())),
          ),
          const SettingsGroupLabel('YouTube Music'),
          SettingsActionRow(
            icon: Icons.sync_rounded,
            tint: scheme.primary,
            title: 'Sync YouTube Music playlists',
            subtitle: 'Bring in the playlists from your YouTube Music library',
            onTap: () async {
              AnimatedToast.message('Syncing YouTube Music library…');
              final count = await ref.read(accountProvider.notifier).importAllAccountPlaylists();
              AnimatedToast.message(count > 0
                  ? 'Imported $count YouTube Music playlist${count == 1 ? '' : 's'}'
                  : 'Nothing imported — is your YT Music library empty?');
            },
          ),
        ],
        const SettingsGroupLabel('Danger zone'),
        SettingsActionRow(
          icon: Icons.delete_forever_rounded,
          tint: scheme.error,
          title: 'Delete account',
          subtitle: 'Removes your Auvy data from Auvy and this phone. Your Google account is not touched.',
          destructive: true,
          onTap: () => const _AccountBlock()._confirmDeleteAccount(context, ref, themeColor),
        ),
      ],
    );
  }
}

/// Compact Settings row for storage, showing live usage so the number you'd have
/// scrolled to read is still visible without opening anything.
class _StorageSummaryRow extends ConsumerWidget {
  const _StorageSummaryRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final limit = ref.watch(playerProvider.select((s) => s.maxCacheSizeMB));
    return ValueListenableBuilder<int>(
      valueListenable: AudioCacheManager.cacheEpoch,
      builder: (context, _, __) {
        final stats = AudioCacheManager().getCacheStats();
        return _NavRow(
          icon: Icons.sd_storage_rounded,
          tint: const Color(0xFF90CAF9),
          title: "Storage & data",
          subtitle:
              "${stats['totalSizeMB']} of $limit MB used · ${stats['cachedTracks']} cached tracks",
          onTap: () =>
              Navigator.push(context, MainLayout.smoothRoute(const StoragePage())),
        );
      },
    );
  }
}

/// Compact Settings row for privacy. The subtitle names what is currently
/// switched ON rather than saying "History, screenshots" — a privacy row that
/// doesn't tell you your own state is the one row that shouldn't need opening.
class _PrivacySummaryRow extends StatefulWidget {
  const _PrivacySummaryRow();
  @override
  State<_PrivacySummaryRow> createState() => _PrivacySummaryRowState();
}

class _PrivacySummaryRowState extends State<_PrivacySummaryRow> {
  String get _summary {
    final on = <String>[
      if (ListeningPolicy.pauseListeningHistory) 'listening paused',
      if (ListeningPolicy.pauseSearchHistory) 'search paused',
      if (ListeningPolicy.blockScreenshots) 'screenshots blocked',
    ];
    if (on.isEmpty) return 'History and screenshots — nothing restricted';
    return on.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: ListeningPolicy.changeEpoch,
      builder: (context, _, __) => _NavRow(
        icon: Icons.shield_outlined,
        tint: const Color(0xFF80CBC4),
        title: 'Privacy',
        subtitle: _summary,
        onTap: () => Navigator.push(
            context, MainLayout.smoothRoute(const PrivacyPage())),
      ),
    );
  }
}

/// Compact Settings row for the account, surfacing WHO is signed in so the
/// common question is answered without a tap.
class _AccountSummaryRow extends ConsumerWidget {
  const _AccountSummaryRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final account = ref.watch(accountProvider);
    final names = <String>[
      if (account.youtube != null) account.youtube!.displayName,
    ];
    return _NavRow(
      icon: Icons.account_circle_rounded,
      tint: const Color(0xFF80D8FF),
      title: "Account & backup",
      subtitle: names.isEmpty
          ? "No accounts connected · cloud backup off"
          : "${names.join(' · ')} · cloud backup",
      onTap: () =>
          Navigator.push(context, MainLayout.smoothRoute(const AccountPage())),
    );
  }
}

/// "Autoplay", backed by [ListeningPolicy.autoplay], which `_topUpQueueInner`
/// checks.
class _AutoplayRow extends ConsumerStatefulWidget {
  const _AutoplayRow();

  @override
  ConsumerState<_AutoplayRow> createState() => _AutoplayRowState();
}

class _AutoplayRowState extends ConsumerState<_AutoplayRow> {
  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: ListeningPolicy.changeEpoch,
      builder: (context, _, __) => _ToggleRow(
        icon: Icons.auto_mode_rounded,
        tint: const Color(0xFFCE93D8),
        title: "Autoplay similar music",
        subtitle: "Keep playing when the queue ends — off lets albums finish",
        value: ListeningPolicy.autoplay,
        onChanged: (v) async {
          await ListeningPolicy.setAutoplay(v);
        },
      ),
    );
  }
}

/// Offline mode. `ConnectivityState.isOffline` already folds this in, so every
/// existing gate (preload, prefetch, top-up, stream resolution) honours it —
/// the mechanism existed but had no way to be switched on.
class _OfflineModeRow extends ConsumerWidget {
  const _OfflineModeRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final conn = ref.watch(connectivityProvider);
    return _ToggleRow(
      icon: Icons.cloud_off_rounded,
      tint: const Color(0xFFFFAB91),
      title: "Offline mode",
      subtitle: conn.isInOfflineMode
          ? "Only downloaded and cached music will play"
          : "Play only what's already on this device",
      value: conn.isInOfflineMode,
      onChanged: (_) =>
          ref.read(connectivityProvider.notifier).toggleOfflineMode(),
    );
  }
}

/// App-icon picker (HYDRV's launcher-icon switching).
///
/// The swatches preview the Flutter assets; the launcher itself reads the
/// generated `res/mipmap-*/ic_launcher_<variant>.png` resources, since a launcher
/// can't see Flutter assets.
class _AppIconPickerRow extends ConsumerStatefulWidget {
  const _AppIconPickerRow();

  @override
  ConsumerState<_AppIconPickerRow> createState() => _AppIconPickerRowState();
}

class _AppIconPickerRowState extends ConsumerState<_AppIconPickerRow> {
  String? _current;

  @override
  void initState() {
    super.initState();
    AppIconService.current().then((v) {
      if (mounted) setState(() => _current = v);
    });
  }

  Future<void> _pick(AppIconOption opt) async {
    if (_current == opt.variant) return;
    HapticService.selection();
    final themeColor = ref.read(themeProvider);
    final ok = await AppIconService.setIcon(opt.variant);
    if (!mounted) return;
    if (ok) {
      setState(() => _current = opt.variant);
      AnimatedToast.show(context,
          text: "Icon set to ${opt.label} — your launcher may take a moment",
          icon: Icons.check_rounded,
          color: themeColor);
    } else {
      AnimatedToast.show(context,
          text: "Couldn't change the icon on this device",
          icon: Icons.error_outline_rounded,
          color: Colors.orange);
    }
  }

  @override
  Widget build(BuildContext context) {
    final themeColor = ref.watch(themeProvider);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            const _IconChip(icon: Icons.apps_rounded, tint: Color(0xFFFFD54F)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text("App icon",
                      style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                          fontSize: AuvyTokens.fontMd)),
                  const SizedBox(height: 2),
                  Text("Change how Auvy looks on your home screen",
                      style: TextStyle(
                          color: Colors.white.withOpacity(0.66), fontSize: AuvyTokens.fontXs)),
                ],
              ),
            ),
          ]),
          const SizedBox(height: 14),
          // Horizontal strip: six 56px swatches don't fit a phone width, and a
          // wrap would make the section tall again right after de-bloating it.
          SizedBox(
            height: 74,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: AppIconService.options.length,
              separatorBuilder: (_, _) => const SizedBox(width: 12),
              itemBuilder: (ctx, i) {
                final opt = AppIconService.options[i];
                final selected = _current == opt.variant;
                return GestureDetector(
                  onTap: () => _pick(opt),
                  child: Column(
                    children: [
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        width: 52,
                        height: 52,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                              color: selected ? themeColor : Colors.white.withOpacity(0.10),
                              width: selected ? 2.2 : 1),
                        ),
                        padding: const EdgeInsets.all(4),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(11),
                          child: Image.asset(opt.asset,
                              fit: BoxFit.cover, filterQuality: FilterQuality.medium),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(opt.label,
                          style: TextStyle(
                              color: selected
                                  ? themeColor
                                  : Colors.white.withOpacity(0.66),
                              fontSize: AuvyTokens.fontXxs,
                              fontWeight: selected ? FontWeight.w600 : FontWeight.w600)),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Storage broken down by kind, with a proportional bar.
///
/// Answers the question the single "Storage Used" figure couldn't: WHY Auvy is
/// taking up space, and which part is safe to reclaim. Downloads are called out
/// as protected because the cache limit doesn't apply to them and they're never
/// auto-evicted — deleting those is a deliberate act, not housekeeping.
class _StorageBreakdownBlock extends ConsumerStatefulWidget {
  const _StorageBreakdownBlock();

  @override
  ConsumerState<_StorageBreakdownBlock> createState() =>
      _StorageBreakdownBlockState();
}

class _StorageBreakdownBlockState extends ConsumerState<_StorageBreakdownBlock> {
  Map<String, dynamic> _b = const {};

  @override
  void initState() {
    super.initState();
    AudioCacheManager.cacheEpoch.addListener(_onCacheEpochChanged);
    _reload();
  }

  @override
  void dispose() {
    AudioCacheManager.cacheEpoch.removeListener(_onCacheEpochChanged);
    super.dispose();
  }

  void _onCacheEpochChanged() {
    if (!mounted) return;
    setState(() => _b = AudioCacheManager().getStorageBreakdown());
  }

  /// "Recalculate" re-measures files on disk first, so files deleted outside the app
  /// stop being counted.
  Future<void> _reload() async {
    await AudioCacheManager().reconcileCacheSizes();
    if (!mounted) return;
    setState(() => _b = AudioCacheManager().getStorageBreakdown());
  }

  static String _mb(int bytes) {
    if (bytes <= 0) return '0 MB';
    final mb = bytes / 1024 / 1024;
    if (mb < 0.1) return '<0.1 MB';
    if (mb >= 1024) return '${(mb / 1024).toStringAsFixed(2)} GB';
    return '${mb.toStringAsFixed(mb < 10 ? 1 : 0)} MB';
  }

  @override
  Widget build(BuildContext context) {
    if (_b.isEmpty) return const SizedBox(height: 8);
    final themeColor = ref.watch(themeProvider);

    final auto = (_b['autoBytes'] as int?) ?? 0;
    final dl = (_b['downloadBytes'] as int?) ?? 0;
    final img = (_b['imageBytes'] as int?) ?? 0;
    final lyrics = (_b['lyricsBytes'] as int?) ?? 0;
    final total = (_b['totalBytes'] as int?) ?? 0;

    final segments = <({String label, int bytes, Color color, String detail})>[
      (
        label: 'Downloads',
        bytes: dl,
        color: const Color(0xFF80D8FF),
        detail: '${_b['downloadCount']} tracks · kept until you remove them',
      ),
      (
        label: 'Streaming cache',
        bytes: auto,
        color: themeColor,
        detail: '${_b['autoCount']} tracks · evicted oldest-first',
      ),
      (
        label: 'Cover art',
        bytes: img,
        color: const Color(0xFFCE93D8),
        detail: 'Re-downloaded on demand',
      ),
      (
        label: 'Lyrics',
        bytes: lyrics,
        color: const Color(0xFFA5D6A7),
        detail: 'Saved with the track · re-fetched if missing',
      ),
    ];

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            const _IconChip(icon: Icons.pie_chart_rounded, tint: Color(0xFFB39DDB)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text("What's using space",
                      style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                          fontSize: AuvyTokens.fontMd)),
                  const SizedBox(height: 2),
                  Text("${_mb(total)} total on this device",
                      style: TextStyle(
                          color: Colors.white.withOpacity(0.66), fontSize: AuvyTokens.fontXs)),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Recalculate',
              icon: Icon(Icons.refresh_rounded,
                  size: 18, color: Colors.white.withOpacity(0.5)),
              onPressed: _reload,
            ),
          ]),
          const SizedBox(height: 14),
          // Proportional bar. Hidden entirely at zero rather than shown as an
          // empty trough that looks broken.
          if (total > 0)
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: SizedBox(
                height: 7,
                child: Row(
                  children: [
                    for (final s in segments)
                      if (s.bytes > 0)
                        Expanded(
                          flex: (s.bytes / total * 1000).round().clamp(1, 1000),
                          child: ColoredBox(color: s.color),
                        ),
                  ],
                ),
              ),
            ),
          const SizedBox(height: 14),
          for (final s in segments)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 9,
                    height: 9,
                    margin: const EdgeInsets.only(top: 4, right: 10),
                    decoration: BoxDecoration(
                        color: s.bytes > 0
                            ? s.color
                            : Colors.white.withOpacity(0.14),
                        shape: BoxShape.circle),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(s.label,
                            style: const TextStyle(
                                color: Colors.white,
                                fontSize: AuvyTokens.fontSm,
                                fontWeight: FontWeight.w600)),
                        const SizedBox(height: 1),
                        Text(s.detail,
                            style: TextStyle(
                                color: Colors.white.withOpacity(0.66),
                                fontSize: AuvyTokens.fontXxs)),
                      ],
                    ),
                  ),
                  Text(_mb(s.bytes),
                      style: TextStyle(
                          color: Colors.white.withOpacity(0.72),
                          fontSize: AuvyTokens.fontSm,
                          fontWeight: FontWeight.w600)),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Reduce motion — drops the travel from navigation transitions, keeping a short
/// cross-fade. Writes straight through to [HydrvMotion] so it applies on the very
/// next navigation, with no restart.
class _ReduceMotionRow extends ConsumerStatefulWidget {
  const _ReduceMotionRow();

  @override
  ConsumerState<_ReduceMotionRow> createState() => _ReduceMotionRowState();
}

class _ReduceMotionRowState extends ConsumerState<_ReduceMotionRow> {
  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: ListeningPolicy.changeEpoch,
      builder: (context, _, __) => _ToggleRow(
        icon: Icons.motion_photos_off_rounded,
        tint: const Color(0xFF9FA8DA),
        title: "Reduce motion",
        subtitle: "Pages cross-fade instead of sliding",
        value: ListeningPolicy.reduceMotion,
        onChanged: (v) async {
          await ListeningPolicy.setReduceMotion(v);
        },
      ),
    );
  }
}

// Intelligence

/// Discovery balance. Genuinely wired: [ListeningPolicy.discoveryBias] is read by
/// `_scoreAndRankRecommendations`, where it scales the learned-taste terms against
/// the novelty bonus. Not a decorative slider.
class _DiscoveryBiasBlock extends ConsumerStatefulWidget {
  const _DiscoveryBiasBlock();

  @override
  ConsumerState<_DiscoveryBiasBlock> createState() =>
      _DiscoveryBiasBlockState();
}

class _DiscoveryBiasBlockState extends ConsumerState<_DiscoveryBiasBlock> {
  double? _draggingValue;

  double get _value => _draggingValue ?? ListeningPolicy.discoveryBias;

  @override
  void initState() {
    super.initState();
    ListeningPolicy.changeEpoch.addListener(_onPolicyChanged);
  }

  @override
  void dispose() {
    ListeningPolicy.changeEpoch.removeListener(_onPolicyChanged);
    super.dispose();
  }

  void _onPolicyChanged() {
    if (!mounted || _draggingValue != null) return;
    setState(() {});
  }

  String get _label {
    if (_value < 0.2) return 'Mostly what you know';
    if (_value < 0.4) return 'Leaning familiar';
    if (_value < 0.6) return 'Balanced';
    if (_value < 0.8) return 'Leaning new';
    return 'Mostly new music';
  }

  @override
  Widget build(BuildContext context) {
    final themeColor = ref.watch(themeProvider);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            const _IconChip(
                icon: Icons.explore_rounded, tint: Color(0xFF80DEEA)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text("Discovery",
                      style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                          fontSize: AuvyTokens.fontMd)),
                  const SizedBox(height: 2),
                  Text("How adventurous autoplay and radio should be",
                      style: TextStyle(
                          color: Colors.white.withOpacity(0.66), fontSize: AuvyTokens.fontXs)),
                ],
              ),
            ),
          ]),
          const SizedBox(height: 6),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
            ),
            child: DesktopGlassSlider(
              activeTrackColor: themeColor,
              inactiveTrackColor: Colors.white.withOpacity(0.12),
              accentColor: themeColor,
              baseTrackHeight: 4.0,
              child: Slider(
                value: _value,
                min: 0.0,
                max: 1.0,
                divisions: 10,
                label: '${(_value * 100).round()}%',
                activeColor: themeColor,
                inactiveColor: Colors.white.withOpacity(0.12),
                // Written on release, not on every tick: each change is a disk
                // write, and dragging would fire dozens.
                onChanged: (v) => setState(() => _draggingValue = v),
                onChangeEnd: (v) {
                  setState(() => _draggingValue = null);
                  ListeningPolicy.setDiscoveryBias(v);
                },
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 4),
            child: Text(_label,
                style: TextStyle(
                    color: themeColor,
                    fontSize: AuvyTokens.fontXs,
                    fontWeight: FontWeight.w600)),
          ),
        ],
      ),
    );
  }
}

/// Wipes the learned taste model. Separate from "clear listening history"
/// because they answer different questions: history is the RECORD of what you
/// played, the taste model is the CONCLUSIONS drawn from it. Someone who wants
/// better recommendations wants the conclusions gone, not their stats.
class _ResetTasteRow extends ConsumerWidget {
  const _ResetTasteRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return _NavRow(
      icon: Icons.psychology_rounded,
      tint: const Color(0xFFFFAB91),
      title: "Reset taste profile",
      subtitle: "Forget learned preferences and start fresh",
      onTap: () async {
        final themeColor = ref.read(themeProvider);
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
        // Surface/shape/typography come from ThemeData.dialogTheme. See main.dart.
            title: const Text('Reset taste profile?',
                style: TextStyle(color: Colors.white, fontSize: AuvyTokens.fontXl)),
            content: Text(
              'Auvy will forget the genres, artists and time-of-day patterns it '
              'has learned.\n\nYour playlists, downloads, liked songs, play counts, '
              'stats and hidden tracks are all kept — only the predictions are '
              'cleared.',
              style: TextStyle(
                  color: Colors.white.withOpacity(0.78), fontSize: AuvyTokens.fontMd, height: 1.5),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel',
                    style: TextStyle(color: Colors.white54)),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text('Reset',
                    style: TextStyle(
                        color: themeColor, fontWeight: FontWeight.w600)),
              ),
            ],
          ),
        );
        if (confirmed != true) return;
        HapticService.medium();
        await ref.read(intelligenceProvider.notifier).resetTasteModel();
        if (context.mounted) {
          AnimatedToast.show(context,
              text: "Taste profile reset",
              icon: Icons.psychology_rounded,
              color: themeColor);
        }
      },
    );
  }
}

