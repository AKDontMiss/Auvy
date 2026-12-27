import 'package:flutter/material.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:auvy/presentation/theme/auvy_tokens.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/services/listening_policy.dart';
import 'package:auvy/services/lyrics_translation_service.dart';
import 'package:auvy/presentation/widgets/animated_toast.dart';
import 'package:auvy/providers/lyrics_provider.dart';
import 'package:auvy/providers/player_provider.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/core/app_colors.dart';
import 'package:auvy/data/lyrics_model.dart';
import 'package:auvy/presentation/desktop/desktop_popup.dart';

class LyricsTranslationSelector extends ConsumerWidget {
  /// Rendered at the right-hand end of the row, opposite the language button.
  ///
  /// Exists so the lyric sync stepper can share this row instead of taking one
  /// of its own — see the note at the call site. Optional, because the podcast
  /// path shows a sync bar and no language button at all.
  final Widget? trailing;

  const LyricsTranslationSelector({super.key, this.trailing});

  static int _translateSeq = 0;

  Future<void> _translateLanguage(
    ProviderContainer container,
    String langKey,
    bool isCached,
    LyricsData lyricsData,
  ) async {
    final songId = container.read(playerProvider).currentSong?.id;
    if (isCached || langKey == 'original') {
      _translateSeq++;
      container.read(lyricsStateSongIdProvider.notifier).state = songId;
      container.read(currentLyricsLanguageProvider.notifier).state = langKey;
      container.read(lyricsTranslationLoadingProvider.notifier).state = false;
      return;
    }
    if (ListeningPolicy.offlineMode) {
      AnimatedToast.message('Offline — translation requires an internet connection');
      return;
    }
    final seq = ++_translateSeq;
    final prevLang = container.read(currentLyricsLanguageProvider);
    container.read(lyricsStateSongIdProvider.notifier).state = songId;
    container.read(currentLyricsLanguageProvider.notifier).state = langKey;
    container.read(lyricsTranslationLoadingProvider.notifier).state = true;
    try {
      final lines = lyricsData.lines.map((l) => l.words).toList();
      final translated = await LyricsTranslationService().translateLyricsBatch(lines, langKey);
      // Only commit if this is still the latest request AND the user is still
      // on the same song (never overwrite Song B or a newer language pick).
      if (seq != _translateSeq ||
          container.read(playerProvider).currentSong?.id != songId) {
        return;
      }
      if (translated != null) {
        container.read(lyricsStateSongIdProvider.notifier).state = songId;
        container.read(translatedLyricsProvider.notifier).update((s) => {...s, langKey: translated});
      } else {
        container.read(currentLyricsLanguageProvider.notifier).state = prevLang;
        AnimatedToast.message("Couldn't translate lyrics — try again in a moment");
      }
    } finally {
      if (seq == _translateSeq &&
          container.read(playerProvider).currentSong?.id == songId) {
        container.read(lyricsTranslationLoadingProvider.notifier).state = false;
      }
    }
  }

  /// The languages offered, by name. 'original' is a key of the table but not
  /// a language: the lists show it once, on its own above the rest.
  static List<MapEntry<String, String>> get _languages =>
      LyricsTranslationService.supportedLanguages.entries
          .where((e) => e.key != 'original')
          .toList()
        ..sort((a, b) => a.value.compareTo(b.value));


  /// The language list on its own (the lyrics page's menu opens it directly).
  static void showPicker(BuildContext context, WidgetRef ref) {
    final lyricsData = ref.read(lyricsProvider).value;
    if (lyricsData == null) return;
    const LyricsTranslationSelector()._showAllLanguagesModal(
        context,
        ref,
        ref.read(themeProvider),
        lyricsData,
        ref.read(translatedLyricsProvider),
        ref.read(currentLyricsLanguageProvider));
  }

  void _showAllLanguagesModal(BuildContext context, WidgetRef ref, Color themeColor, LyricsData lyricsData, Map<String, dynamic> cache, String currentLang) {
    final tones = AccentTones.of(themeColor);
    showAdaptiveSheet(
      context: context,
      useRootNavigator: true,
      backgroundColor: AppColors.modalPanel,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      builder: (context) {
        final inPopup = DesktopPopupScope.of(context);
        // Original is the first row, pinned above the divider: this sheet is the route
        // back to the untranslated lyrics, and it isn't one of the languages.
        final langs = <MapEntry<String, String>>[
          const MapEntry('original', 'Original'),
          ..._languages,
        ];

        return SizedBox(
          height: MediaQuery.of(context).size.height * 0.6,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Flow's sheet: a handle on phones, plain header + close button in a desktop popup.
              if (!inPopup)
                Center(
                  child: Container(
                    margin: const EdgeInsets.only(top: 12, bottom: 8),
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
              Padding(
                padding: EdgeInsets.fromLTRB(24, inPopup ? 16 : 4, inPopup ? 16 : 24, 12),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text('Translation',
                          style: TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w400)),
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
              Expanded(
                child: ListView.builder(
                  physics: const BouncingScrollPhysics(),
                  itemCount: langs.length,
                  itemBuilder: (context, index) {
                    final lang = langs[index];
                    final isCached = cache.containsKey(lang.key);
                    final isSelected = currentLang == lang.key;

                    // Flow's segmented rows: one group, each row its own block,
                    // the chosen one in the accent's container colour.
                    final first = index == 0;
                    final last = index == langs.length - 1;
                    return Padding(
                      padding: EdgeInsets.fromLTRB(16, first ? 0 : 1, 16, last ? 24 : 1),
                      child: Material(
                        color: isSelected ? tones.secondaryContainer : Colors.white.withValues(alpha: 0.06),
                        borderRadius: BorderRadius.vertical(
                          top: Radius.circular(first ? 20 : 4),
                          bottom: Radius.circular(last ? 20 : 4),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          onTap: () {
                            final container = ProviderScope.containerOf(context, listen: false);
                            Navigator.pop(context);
                            _translateLanguage(container, lang.key, isCached, lyricsData);
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 15),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(lang.value,
                                      style: TextStyle(
                                          color: isSelected ? tones.onSecondaryContainer : Colors.white,
                                          fontSize: AuvyTokens.fontLg,
                                          fontWeight: FontWeight.w500)),
                                ),
                                if (isSelected)
                                  Icon(Icons.check_rounded, color: tones.onSecondaryContainer, size: 22)
                                else if (isCached)
                                  Icon(Icons.offline_pin_outlined, color: tones.primary, size: 18),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  }
                ),
              ),
            ],
          ),
        );
      }
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final currentLang = ref.watch(currentLyricsLanguageProvider);
    final lyricsData = ref.watch(lyricsProvider).value;
    final themeColor = ref.watch(themeProvider);
    final translatedCache = ref.watch(translatedLyricsProvider);
    final isLoadingGlobal = ref.watch(lyricsTranslationLoadingProvider);

    if (lyricsData == null) return const SizedBox.shrink();

    final isOriginal = currentLang == 'original';
    final label = isOriginal
        ? 'Translate'
        : (LyricsTranslationService.supportedLanguages[currentLang] ??
            currentLang.toUpperCase());

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          // One button that names the current language and opens the full list, instead of
          // a scrolling strip of pills that could hide the active choice.
          Builder(
            builder: (anchor) => _TranslateButton(
              label: label,
              isActive: !isOriginal,
              isLoading: isLoadingGlobal,
              themeColor: themeColor,
              onTap: () => _showAllLanguagesModal(
                      context, ref, themeColor, lyricsData, translatedCache, currentLang),
            ),
          ),
          const Spacer(),
          // One row: the language button on the left and the sync stepper on the right,
          // both about how these lyrics are presented.
          if (trailing != null) ...[
            const SizedBox(width: 8),
            trailing!,
          ],
        ],
      ),
    );
  }
}

/// The single control that replaced the pill strip.
///
/// Reads as its own state: faded and captioned "Translate" while the original
/// lyrics are showing, tinted with the theme colour and captioned with the
/// language once a translation is active.
class _TranslateButton extends StatelessWidget {
  final String label;
  final bool isActive;
  final bool isLoading;
  final Color themeColor;
  final VoidCallback onTap;

  const _TranslateButton({
    required this.label,
    required this.isActive,
    required this.isLoading,
    required this.themeColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final fg = isActive ? Colors.black : Colors.white70;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 250),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: isActive ? themeColor : AppColors.whiteFaded08,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isLoading)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2, color: fg),
                ),
              )
            else
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Icon(Icons.translate, size: 16, color: fg),
              ),
            Text(
              label,
              style: TextStyle(
                color: fg,
                fontSize: AuvyTokens.fontSm,
                fontWeight: isActive ? FontWeight.w600 : FontWeight.w600,
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(left: 4),
              child: Icon(Icons.expand_more, size: 16, color: fg),
            ),
          ],
        ),
      ),
    );
  }
}
