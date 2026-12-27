import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:auvy/core/desktop/desktop_platform.dart';
import 'package:auvy/presentation/desktop/desktop_popup.dart';
import 'package:auvy/presentation/widgets/apple_glass_slider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:auvy/presentation/widgets/flow_sheet.dart';
import 'package:auvy/providers/player_provider.dart';
import 'package:auvy/services/haptic_service.dart';

/// Pitch and speed, in Flow's sheet: each a tonal card with its value
/// large, a slider and a row of common settings; Reset and Done under them.
void showPitchTempoSheet(BuildContext context, PlayerNotifier notifier, Color themeColor) {
  showAdaptiveSheet(
    context: context,
    useRootNavigator: true,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    anchored: true,
    builder: (context) => Consumer(
      builder: (context, ref, _) {
        final state = ref.watch(
            playerProvider.select((p) => (pitch: p.pitch, speed: p.speed)));
        final tones = AccentTones.of(themeColor);
        // The iPhone's player has no key shift (DesktopPlatform.pitchUnavailable):
        // the sheet is speed alone there, and Reset leaves the pitch alone.
        final withPitch = DesktopPlatform.pitchUnavailable == null;
        // The slider and its label work in semitones; the player's pitch is a
        // frequency ratio (1.0 = unchanged, 2.0 = an octave up). Handing the
        // slider's semitones to setPitch as a ratio turned 0 st (and Reset)
        // into 0.25, two octaves down, which Listen Together then sent to
        // every listener.
        final semitones = state.pitch > 0
            ? (12 * math.log(state.pitch) / math.ln2).round().clamp(-6, 6)
            : 0;
        // The nearest step of the slider, so a preset reads as chosen.
        final speedStep = (state.speed * 10).round() / 10;

        Widget card({
          required IconData icon,
          required String label,
          required String value,
          required Widget slider,
          required Widget presets,
        }) {
          return Container(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
            decoration: BoxDecoration(color: tones.surfaceHigh, borderRadius: BorderRadius.circular(28)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(icon, size: 20, color: tones.primary),
                    const SizedBox(width: 10),
                    Text(label,
                        style: TextStyle(color: tones.primary, fontSize: 14, fontWeight: FontWeight.w500)),
                    const Spacer(),
                    Text(value,
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 28,
                            fontWeight: FontWeight.w700,
                            fontFeatures: [FontFeature.tabularFigures()])),
                  ],
                ),
                SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    activeTrackColor: tones.primary,
                    inactiveTrackColor: tones.secondaryContainer,
                    thumbColor: tones.primary,
                    overlayColor: tones.primary.withValues(alpha: 0.12),
                    activeTickMarkColor: Colors.transparent,
                    inactiveTickMarkColor: Colors.transparent,
                    trackHeight: 16,
                  ),
                  child: DesktopGlassSlider(
                    activeTrackColor: tones.primary,
                    inactiveTrackColor: tones.secondaryContainer,
                    accentColor: tones.primary,
                    baseTrackHeight: 5.0,
                    child: slider,
                  ),
                ),
                const SizedBox(height: 4),
                presets,
              ],
            ),
          );
        }

        return FlowSheetScaffold(
          icon: Icons.tune_rounded,
          title: withPitch ? 'Pitch & tempo' : 'Speed',
          accent: tones.primary,
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (withPitch) ...[
              card(
                icon: Icons.music_note_rounded,
                label: 'Pitch',
                value: '${semitones > 0 ? '+' : ''}$semitones st',
                slider: Slider(
                  value: semitones.toDouble(),
                  min: -6.0,
                  max: 6.0,
                  divisions: 12,
                  label: semitones == 0
                      ? 'Original key'
                      : '${semitones > 0 ? '+' : ''}$semitones semitone${semitones.abs() == 1 ? '' : 's'}',
                  onChanged: (val) {
                    if (val.round() != semitones) HapticService.selection();
                    notifier.setPitchSemitones(val.round());
                  },
                ),
                presets: FlowConnectedButtons<int>(
                  tones: tones,
                  height: 40,
                  options: const [(-2, '−2'), (-1, '−1'), (0, '0'), (1, '+1'), (2, '+2')],
                  selected: semitones,
                  onSelected: notifier.setPitchSemitones,
                ),
              ),
              const SizedBox(height: 12),
              ],
              card(
                icon: Icons.speed_rounded,
                label: 'Speed',
                value: '${state.speed.toStringAsFixed(2).replaceFirst(RegExp(r'0$'), '')}×',
                slider: Slider(
                  value: state.speed.clamp(0.5, 2.0),
                  min: 0.5,
                  max: 2.0,
                  divisions: 15,
                  label: '${state.speed.toStringAsFixed(2).replaceFirst(RegExp(r'0$'), '')}×',
                  onChanged: (val) => notifier.setSpeed(val),
                ),
                presets: FlowConnectedButtons<double>(
                  tones: tones,
                  height: 40,
                  options: const [(0.8, '0.8'), (1.0, '1'), (1.2, '1.2'), (1.5, '1.5'), (2.0, '2')],
                  selected: speedStep,
                  onSelected: notifier.setSpeed,
                ),
              ),
            ],
          ),
          actions: Row(
            children: [
              Expanded(
                child: FlowButton(
                  label: 'Reset',
                  icon: Icons.refresh_rounded,
                  tones: tones,
                  onTap: (!withPitch || semitones == 0) && state.speed == 1.0
                      ? null
                      : () {
                          if (withPitch) notifier.setPitch(1.0);
                          notifier.setSpeed(1.0);
                        },
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FlowButton(
                  label: 'Done',
                  tones: tones,
                  filled: true,
                  onTap: () => Navigator.of(context).pop(),
                ),
              ),
            ],
          ),
        );
      }
    ),
  );
}
