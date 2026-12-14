import 'package:flutter/material.dart';
import 'package:auvy/presentation/theme/auvy_tokens.dart';
import 'package:auvy/presentation/widgets/settings_kit.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/presentation/widgets/animated_toast.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/presentation/widgets/dynamic_background.dart';
import 'package:auvy/presentation/widgets/auvy_image.dart';
import 'package:auvy/presentation/pages/terms_page.dart';
import 'package:auvy/services/app_icon_service.dart';
import 'package:auvy/services/haptic_service.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:package_info_plus/package_info_plus.dart';

// About page: transparent scaffold over the shared DynamicBackground, a
// collapsing title, and rounded cards with tinted icon chips (same style as
// Settings and Library).

class AboutPage extends ConsumerWidget {
  const AboutPage({super.key});

  Future<void> _launchUrl(String url) async {
    try {
      final Uri uri = Uri.parse(url);
      if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        AnimatedToast.message("Couldn't open link");
      }
    } catch (_) {
      AnimatedToast.message("Couldn't open link");
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeColor = ref.watch(themeProvider);

    return DynamicBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: SafeArea(
          bottom: false,
          child: CustomScrollView(
          physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
          slivers: [
            // The title row the app's other pages use (see AuvyPageHeader).
            const SliverToBoxAdapter(child: AuvyPageHeader(title: 'About')),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Column(
                  children: [
                    const SizedBox(height: 18),

                    // App icon & wordmark
                    Container(
                      width: 104,
                      height: 104,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(26),
                        boxShadow: [
                          BoxShadow(
                            color: themeColor.withOpacity(0.30),
                            blurRadius: 30,
                            spreadRadius: 2,
                            offset: const Offset(0, 10),
                          ),
                        ],
                      ),
                      child: AuvyImage(
                        // Accent-matched, same as the launcher icon and splash.
                        path: AppIconService.assetForAccent(themeColor),
                        borderRadius: 26,
                      ),
                    ),
                    const SizedBox(height: 20),
                    const Text(
                      "Auvy",
                      style: TextStyle(
                        fontSize: 30,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                        letterSpacing: -0.8,
                      ),
                    ),
                    const SizedBox(height: 8),

                    // Dynamic version badge
                    FutureBuilder<PackageInfo>(
                      future: PackageInfo.fromPlatform(),
                      builder: (context, snapshot) {
                        final versionText = snapshot.hasData
                            ? "Version ${snapshot.data!.version}"
                            : "…";
                        return Container(
                          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
                          decoration: BoxDecoration(
                            color: themeColor.withOpacity(0.14),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(color: themeColor.withOpacity(0.35)),
                          ),
                          child: Text(
                            versionText,
                            style: TextStyle(
                              color: themeColor,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        );
                      },
                    ),

                    const SizedBox(height: 26),

                    // Mission
                    _card(
                      child: Padding(
                        padding: const EdgeInsets.all(18),
                        child: Text(
                          "Experience music your way. Designed for seamless streaming "
                          "and smart offline access, Auvy lets you cache your library "
                          "locally and shape your listening experience without cost "
                          "or compromise.",
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: Colors.white.withOpacity(0.78),
                            fontSize: 14,
                            height: 1.65,
                          ),
                        ),
                      ),
                    ),

                    const SizedBox(height: 24),

                    // Connect
                    _sectionLabel("Connect"),
                    _card(
                      child: Column(
                        children: [
                          _SocialRow(
                            iconPath: 'assets/icons/github_logo.webp',
                            fallbackIcon: Icons.code_rounded,
                            tint: const Color(0xFFB0BEC5),
                            title: "GitHub",
                            subtitle: "Source, releases and issue tracker",
                            // Straight to the repository that holds THIS build's source, not the
                            // profile. GPL-3.0 asks that whoever has the binary can get
                            // the corresponding source; one tap to the right repo is the
                            // clearest way to honour that.
                            onTap: () => _launchUrl(
                                "https://github.com/AKDontMiss/Auvy"),
                          ),
                          _divider(),
                          // No personal social links here (e.g. LinkedIn, a Discord user id): the GitHub
                          // row covers releases and issues, which is all the app depends on. If a contact
                          // channel is wanted, use one that belongs to the project, not to a person.
                          //
                          // Third-party attribution: the MIT, BSD and Apache-2.0 packages the app uses
                          // require their notices to be reproduced, and Flutter's licence page aggregates
                          // them from package metadata, which stays complete as dependencies change (so
                          // no hand-written count here).
                          //
                          // The Terms & data row sits above the licence page: it answers "what are the
                          // terms, and what leaves my phone", the questions people open About to ask.
                          _SocialRow(
                            iconPath: null,
                            fallbackIcon: Icons.gavel_rounded,
                            tint: const Color(0xFF80CBC4),
                            title: "Terms & data",
                            subtitle: "How Auvy may be used, and what it sends",
                            onTap: () {
                              HapticService.selection();
                              Navigator.of(context).push(MaterialPageRoute(
                                  builder: (_) => const TermsPage()));
                            },
                          ),
                          _divider(),
                          _SocialRow(
                            iconPath: null,
                            fallbackIcon: Icons.description_outlined,
                            tint: const Color(0xFF9FA8DA),
                            title: "Open-source licences",
                            subtitle: "The libraries Auvy is built on",
                            // These are the "Appropriate Legal Notices" of GPL-3.0 §7(b): NOTICE.md adds a
                            // term requiring the attribution below to be preserved in the notices a work
                            // displays, so it must appear here, not only in the repository. The copyright
                            // line comes first so it stays intact (§4).
                            onTap: () => showLicensePage(
                              context: context,
                              applicationName: 'Auvy',
                              applicationLegalese:
                                  'Auvy — © 2026 Akram Ahmed. GPL-3.0.\n\n'
                                  'Free software under the GNU General Public '
                                  'License v3.0; the full text is included below. '
                                  'The song-recognition fingerprinter is a port '
                                  'of Metrolist\'s Kotlin, which ports SongRec, '
                                  'alongside MusicRecognizer — all GPL-3.0 — see '
                                  'NOTICE.md in the source '
                                  'repository, which also carries additional terms '
                                  'under GPL-3.0 §7(b) and §7(c): keep this '
                                  'attribution, and do not present a modified '
                                  'version as Auvy.\n\n'
                                  'The app\'s layout, look and motion follow '
                                  'Flow by A-EDev (GPL-3.0), whose design Auvy '
                                  'adopts across the phone and the computer.\n\n'
                                  'The licences of the bundled open-source '
                                  'libraries follow.',
                            ),
                          ),
                        ],
                      ),
                    ),

                    const SizedBox(height: 40),

                    // Footer
                    Icon(Icons.graphic_eq_rounded,
                        color: themeColor.withOpacity(0.55), size: 20),
                    const SizedBox(height: 10),
                    // Copyright
                    //
                    // "All rights reserved" was dropped: it is a vestige of the
                    // Buenos Aires Convention and has had no legal effect anywhere
                    // since 2000. Copyright attaches automatically; the year and
                    // the holder are the only parts that do any work.
                    Text(
                      // Names the AUTHOR, not just the app. A notice that says
                      // only "Auvy" attributes the work to itself, which gives
                      // §4 and the §7(b) term in NOTICE.md nothing to preserve.
                      "© 2026 Akram Ahmed · Auvy · GPL-3.0",
                      style: TextStyle(
                        color: Colors.white.withOpacity(0.66),
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 6),
                    // Disclaimer: only statements that are true and useful, namely no warranty and no
                    // affiliation. Nothing here restricts redistribution, which GPL-3.0 grants. The
                    // cover-art terms (used by permission, non-commercial, served at runtime, not in
                    // the source distribution; see NOTICE.md) are stated in full on the Terms & data
                    // page.
                    Text(
                      "Provided as is, without warranty. Not affiliated with, "
                      "endorsed by, or sponsored by any music, streaming or "
                      "media-recognition service.",
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.white.withOpacity(0.55),
                        fontSize: 11,
                        height: 1.5,
                      ),
                    ),
                    const SizedBox(height: 110),
                  ],
                ),
              ),
            ),
          ],
          ),
        ),
      ),
    );
  }

  // The settings kit's card, gap and label: Flow's segmented groups on a
  // phone, the same block as before on the computer.
  Widget _sectionLabel(String label) {
    return Builder(builder: (context) {
      return SettingsGroupLabel(label);
    });
  }


  Widget _card({required Widget child}) => SettingsCard(child: child);

  Widget _divider() => const SettingsDivider();
}

class _SocialRow extends StatelessWidget {
  /// Null for rows with no brand asset — the [fallbackIcon] is used instead.
  final String? iconPath;
  final IconData fallbackIcon;
  final Color tint;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const _SocialRow({
    this.iconPath,
    required this.fallbackIcon,
    required this.tint,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    {
      // Flow's settings row: the glyph bare, the settings kit's type.
      return InkWell(
        onTap: () {
          HapticService.selection();
          onTap();
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
          child: Row(children: [
            SizedBox.square(
              dimension: 34,
              child: Center(
                child: iconPath == null
                    ? Icon(fallbackIcon, color: AuvyTokens.textSecondary, size: 24)
                    : Image.asset(iconPath!,
                        width: 22,
                        height: 22,
                        color: AuvyTokens.textSecondary,
                        errorBuilder: (_, _, _) => Icon(fallbackIcon, color: AuvyTokens.textSecondary, size: 24)),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: settingsTitleStyle(context)),
                  const SizedBox(height: 2),
                  Text(subtitle, style: settingsSubtitleStyle(context)),
                ],
              ),
            ),
            Icon(Icons.open_in_new_rounded, color: AuvyTokens.textSecondary, size: 20),
          ]),
        ),
      );
    }
  }
}
