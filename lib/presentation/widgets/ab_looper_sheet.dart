import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/player_provider.dart';
import '../../services/haptic_service.dart';
import 'animated_toast.dart';
import 'package:auvy/presentation/desktop/desktop_popup.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:auvy/presentation/widgets/flow_sheet.dart';

/// Interactive modal sheet to configure and control A-B section repeat looping.
/// This tool enables musicians, dancers, language learners, or any music lover
/// to continuously loop any segment of a track with millisecond accuracy.
void showABLooperSheet(
    BuildContext context, WidgetRef ref, Color themeColor) {
  showAdaptiveSheet(
    context: context,
    useRootNavigator: true,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    anchored: true,
    builder: (context) => _ABLooperSheetContent(themeColor: themeColor),
  );
}

class _ABLooperSheetContent extends ConsumerWidget {
  final Color themeColor;

  const _ABLooperSheetContent({required this.themeColor});

  String _formatDuration(Duration? d) {
    if (d == null) return '--:--';
    final hours = d.inHours;
    final minutes = d.inMinutes % 60;
    final seconds = d.inSeconds % 60;
    if (hours > 0) {
      return '$hours:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
    }
    return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Select only the fields this sheet reads: position updates about once a second,
    // and watching the whole state would rebuild the sheet each time. A record
    // compares by value, so it rebuilds only when one of these changes (currentSong
    // compares by identity, which copyWith preserves).
    final s = ref.watch(playerProvider.select((p) => (
          p.currentSong,
          p.loopStart,
          p.loopEnd,
          p.isLoopActive,
          p.duration,
        )));
    final notifier = ref.read(playerProvider.notifier);
    final song = s.$1;
    final loopStart = s.$2;
    final loopEnd = s.$3;
    final isLoopActive = s.$4;
    final songDuration = s.$5;

    // A phone: Flow's sheet. The same controls, in its frame and tones.
    {
      final tones = AccentTones.of(themeColor);
      void setA() {
        HapticService.selection();
        final cur = currentPositionProvider.value;
        if (loopEnd != null && cur >= loopEnd) {
          AnimatedToast.message('Point A must be before Point B');
          return;
        }
        notifier.setLoopStart(cur);
      }

      void setB() {
        HapticService.selection();
        final cur = currentPositionProvider.value;
        if (loopStart != null && cur <= loopStart) {
          AnimatedToast.message('Point B must be after Point A');
          return;
        }
        notifier.setLoopEnd(cur);
      }

      return FlowSheetScaffold(
        icon: Icons.repeat_on_rounded,
        title: 'A-B looper',
        subtitle: isLoopActive ? 'Looping' : 'Loop a solo, chorus or beat',
        accent: tones.primary,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (song != null) ...[
              Container(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                decoration: BoxDecoration(
                  color: tones.surfaceHigh,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(song.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  color: Colors.white, fontSize: 16, fontWeight: FontWeight.w500)),
                          const SizedBox(height: 2),
                          Text(song.artist,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.6), fontSize: 12)),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    ValueListenableBuilder<Duration>(
                      valueListenable: currentPositionProvider,
                      builder: (context, pos, _) => Text(
                        '${_formatDuration(pos)} / ${_formatDuration(songDuration)}',
                        style: TextStyle(
                          color: tones.primary,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
            ],
            Row(
              children: [
                Expanded(
                  child: _FlowPoint(
                    label: 'A · Start',
                    time: _formatDuration(loopStart),
                    isSet: loopStart != null,
                    tones: tones,
                    onSet: setA,
                    onMinus: loopStart != null && loopStart > Duration.zero
                        ? () {
                            final t = loopStart - const Duration(seconds: 1);
                            notifier.setLoopStart(t < Duration.zero ? Duration.zero : t);
                          }
                        : null,
                    onPlus: loopStart != null &&
                            (loopEnd == null ||
                                loopStart + const Duration(seconds: 1) < loopEnd) &&
                            (songDuration == Duration.zero ||
                                loopStart + const Duration(seconds: 1) < songDuration)
                        ? () {
                            notifier.setLoopStart(
                                loopStart + const Duration(seconds: 1));
                          }
                        : null,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _FlowPoint(
                    label: 'B · End',
                    time: _formatDuration(loopEnd),
                    isSet: loopEnd != null,
                    tones: tones,
                    onSet: setB,
                    onMinus: loopEnd != null &&
                            loopEnd > Duration.zero &&
                            (loopStart == null ||
                                loopEnd - const Duration(seconds: 1) > loopStart)
                        ? () {
                            final t = loopEnd - const Duration(seconds: 1);
                            notifier.setLoopEnd(t < Duration.zero ? Duration.zero : t);
                          }
                        : null,
                    onPlus: loopEnd != null &&
                            (songDuration == Duration.zero || loopEnd < songDuration)
                        ? () {
                            final next = loopEnd + const Duration(seconds: 1);
                            notifier.setLoopEnd(
                              songDuration > Duration.zero && next > songDuration
                                  ? songDuration
                                  : next,
                            );
                          }
                        : null,
                  ),
                ),
              ],
            ),
          ],
        ),
        actions: Row(
          children: [
            Expanded(
              child: FlowButton(
                label: 'Jump to A',
                icon: Icons.skip_previous_rounded,
                tones: tones,
                onTap: loopStart == null ? null : () => notifier.seek(loopStart),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FlowButton(
                label: 'Clear loop',
                tones: tones,
                filled: true,
                onTap: loopStart == null && loopEnd == null
                    ? null
                    : () {
                        notifier.clearLoopRegion();
                        AnimatedToast.message('Loop cleared');
                      },
              ),
            ),
          ],
        ),
      );
    }

  }
}


/// One end of the loop on a phone: Flow's tonal card, the accent's
/// container colour once it is set; "Set here" and a one-second nudge each
/// way under the time.
class _FlowPoint extends StatelessWidget {
  final String label;
  final String time;
  final bool isSet;
  final AccentTones tones;
  final VoidCallback onSet;
  final VoidCallback? onMinus;
  final VoidCallback? onPlus;

  const _FlowPoint({
    required this.label,
    required this.time,
    required this.isSet,
    required this.tones,
    required this.onSet,
    this.onMinus,
    this.onPlus,
  });

  @override
  Widget build(BuildContext context) {
    final fg = isSet ? tones.scheme.onPrimaryContainer : Colors.white;
    Widget nudge(String text, VoidCallback? onTap, {required bool left}) => Expanded(
          child: Material(
            color: tones.scheme.secondaryContainer.withValues(alpha: onTap == null ? 0.4 : 1),
            borderRadius: BorderRadius.horizontal(
              left: Radius.circular(left ? 18 : 6),
              right: Radius.circular(left ? 6 : 18),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap == null
                  ? null
                  : () {
                      HapticService.light();
                      onTap();
                    },
              child: SizedBox(
                height: 36,
                child: Center(
                  child: Text(text,
                      style: TextStyle(
                          color: tones.scheme.onSecondaryContainer
                              .withValues(alpha: onTap == null ? 0.5 : 1),
                          fontSize: 13,
                          fontWeight: FontWeight.w600)),
                ),
              ),
            ),
          ),
        );
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 16, 14, 14),
      decoration: BoxDecoration(
        color: isSet ? tones.primaryContainer : tones.surfaceHigh,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Column(
        children: [
          Text(label,
              style: TextStyle(
                  color: isSet ? fg : tones.primary, fontSize: 13, fontWeight: FontWeight.w500)),
          const SizedBox(height: 6),
          Text(time,
              style: TextStyle(
                color: isSet ? fg : Colors.white.withValues(alpha: 0.4),
                fontSize: 28,
                fontWeight: FontWeight.w700,
                fontFeatures: const [FontFeature.tabularFigures()],
              )),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            height: 40,
            child: Material(
              color: tones.primary,
              shape: const StadiumBorder(),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: onSet,
                child: Center(
                  child: Text('Set here',
                      style: TextStyle(
                          color: tones.onPrimary, fontSize: 13, fontWeight: FontWeight.w600)),
                ),
              ),
            ),
          ),
          if (isSet) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                nudge('−1s', onMinus, left: true),
                const SizedBox(width: 2),
                nudge('+1s', onPlus, left: false),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

