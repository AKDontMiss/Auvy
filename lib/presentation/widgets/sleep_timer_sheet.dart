import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/player_provider.dart';
import '../../providers/theme_provider.dart';
import '../../services/haptic_service.dart';
import 'animated_toast.dart';
import 'package:auvy/presentation/desktop/desktop_popup.dart';
import 'package:auvy/presentation/widgets/apple_glass_slider.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:auvy/presentation/widgets/flow_sheet.dart';
import 'package:auvy/presentation/theme/auvy_tokens.dart';

/// The one sleep-timer UI, opened from both the player menu and Settings →
/// Playback.
///
/// It leads with what's already set ("42 minutes left") and preset durations,
/// since the answer to "when should the music stop" is usually a round number.
/// "End of track" and "Off" are shown as their own choices. "Custom" opens the
/// same two-wheel picker as the alarm, so any duration can still be set.
Future<void> showSleepTimerSheet(
    BuildContext context, WidgetRef ref, Color themeColor) async {
  await showAdaptiveSheet<void>(
    context: context,
    useRootNavigator: true,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    anchored: true,
    builder: (_) => const _SleepTimerSheet(),
  );
}

class _SleepTimerSheet extends ConsumerStatefulWidget {
  const _SleepTimerSheet();

  @override
  ConsumerState<_SleepTimerSheet> createState() => _SleepTimerSheetState();
}

class _SleepTimerSheetState extends ConsumerState<_SleepTimerSheet> {


  /// Redraws the remaining-time line. ONE SECOND, and only while a timer is
  /// armed — a countdown that updates per minute looks frozen, and one that
  /// runs when nothing is set is a timer for its own sake.
  Timer? _tick;

  @override
  void dispose() {
    _tick?.cancel();
    _customController.dispose();
    super.dispose();
  }

  // ── Flow's sheet (phones) ────────────────────────────────────────────────

  /// Flow's quick choices, in minutes.
  static const _flowPresets = <int>[10, 15, 30, 45, 60, 90];

  /// The slider's value, in minutes (5 to 120, in fives).
  double? _minutes;
  final TextEditingController _customController = TextEditingController();
  bool _inputError = false;

  /// "12:04", or "1:02:09" past an hour.
  static String _countdown(Duration d) {
    if (d.isNegative) d = Duration.zero;
    final h = d.inHours;
    final m = (d.inMinutes % 60).toString().padLeft(2, '0');
    final sec = (d.inSeconds % 60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$sec' : '${d.inMinutes}:$sec';
  }

  static String _span(int minutes) => minutes < 60
      ? '$minutes minutes'
      : minutes % 60 == 0
          ? '${minutes ~/ 60}h'
          : '${minutes ~/ 60}h ${minutes % 60}m';

  Widget _flowSheet(BuildContext context, Color themeColor, PlayerNotifier notifier,
      DateTime? endsAt, int? armedMinutes, bool endOfTrack) {
    final tones = AccentTones.of(themeColor);
    final armed = endsAt != null || endOfTrack;
    final minutes = _minutes ??= (armedMinutes ?? 30).clamp(5, 120).toDouble();
    // What Start sets: a typed length (any up to a day) over the slider's,
    // which only reaches 5 to 120.
    final typedMinutes = int.tryParse(_customController.text.trim());
    final shownMinutes = (typedMinutes != null && typedMinutes >= 1 && typedMinutes <= 1440)
        ? typedMinutes
        : minutes.round();

    void start() {
      final typed = _customController.text.trim();
      final n = int.tryParse(typed);
      if (typed.isNotEmpty && (n == null || n < 1 || n > 1440)) {
        setState(() => _inputError = true);
        return;
      }
      final m = typed.isNotEmpty ? n! : minutes.round();
      notifier.setSleepTimer(Duration(minutes: m));
      _toast('Sleeping in ${_span(m)}', themeColor);
      Navigator.of(context).pop();
    }

    final Widget body;
    final Widget actions;
    if (armed) {
      // What is set, large, on the accent's container colour.
      body = Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
            decoration: BoxDecoration(
              color: tones.primaryContainer,
              borderRadius: BorderRadius.circular(28),
            ),
            child: Column(
              children: [
                Icon(Icons.bedtime_outlined, size: 28, color: tones.scheme.onPrimaryContainer),
                const SizedBox(height: 8),
                Text('Stops in',
                    style: TextStyle(
                        color: tones.scheme.onPrimaryContainer,
                        fontSize: 14,
                        fontWeight: FontWeight.w500)),
                const SizedBox(height: 8),
                Text(
                  endsAt != null ? _countdown(endsAt.difference(DateTime.now())) : 'End of track',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: tones.scheme.onPrimaryContainer,
                    fontSize: endsAt != null ? 57 : 28,
                    fontWeight: FontWeight.w700,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ],
      );
      actions = Row(
        children: [
          Expanded(
            child: FlowButton(
              label: 'Reset',
              tones: tones,
              // Starts the same length over again; nothing to restart when
              // it stops with the track.
              onTap: endOfTrack || armedMinutes == null
                  ? null
                  : () {
                      notifier.setSleepTimer(Duration(minutes: armedMinutes));
                      _toast('Sleeping in ${_span(armedMinutes)}', themeColor);
                    },
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: FlowButton(
              label: 'Cancel timer',
              tones: tones,
              filled: true,
              onTap: () {
                notifier.setSleepTimer(null);
                _toast('Sleep timer off', themeColor);
                Navigator.of(context).pop();
              },
            ),
          ),
        ],
      );
    } else {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // The length, large, over its slider.
          Container(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
            decoration: BoxDecoration(
              color: tones.surfaceHigh,
              borderRadius: BorderRadius.circular(28),
            ),
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Text('$shownMinutes',
                        style: TextStyle(
                            color: tones.primary,
                            fontSize: 57,
                            fontWeight: FontWeight.w700,
                            fontFeatures: const [FontFeature.tabularFigures()])),
                    const SizedBox(width: 6),
                    Text('min',
                        style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.7), fontSize: 16)),
                  ],
                ),
                SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    activeTrackColor: tones.primary,
                    inactiveTrackColor: tones.scheme.secondaryContainer,
                    thumbColor: tones.primary,
                    overlayColor: tones.primary.withValues(alpha: 0.12),
                    activeTickMarkColor: Colors.transparent,
                    inactiveTickMarkColor: Colors.transparent,
                    trackHeight: 16,
                  ),
                  child: DesktopGlassSlider(
                    activeTrackColor: tones.primary,
                    inactiveTrackColor: tones.scheme.secondaryContainer,
                    accentColor: tones.primary,
                    baseTrackHeight: 5.0,
                    child: Slider(
                      value: minutes,
                      min: 5,
                      max: 120,
                      divisions: 23,
                      label: '${minutes.round()} min',
                      onChanged: (v) {
                        if (v.round() != minutes.round()) HapticService.selection();
                        setState(() {
                          _minutes = v;
                          _customController.text = '${v.round()}';
                          _inputError = false;
                        });
                      },
                    ),
                  ),
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('5 min',
                        style: TextStyle(color: Colors.white.withValues(alpha: 0.6), fontSize: 11)),
                    Text('2 h',
                        style: TextStyle(color: Colors.white.withValues(alpha: 0.6), fontSize: 11)),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          FlowConnectedButtons<int>(
            tones: tones,
            options: [for (final m in _flowPresets) (m, '$m')],
            selected: _flowPresets.contains(minutes.round()) ? minutes.round() : null,
            onSelected: (m) => setState(() {
              _minutes = m.toDouble();
              _customController.text = '$m';
              _inputError = false;
            }),
          ),
          const SizedBox(height: 16),
          // Any length, typed: up to a day.
          TextField(
            controller: _customController,
            keyboardType: TextInputType.number,
            // Whole minutes only: the number pad also offers a comma, a dot and a dash.
            inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(4)],
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => start(),
            onChanged: (t) {
              final trimmed = t.trim();
              final n = int.tryParse(trimmed);
              final invalid = trimmed.isNotEmpty && (n == null || n < 1 || n > 1440);
              setState(() {
                _inputError = invalid;
                if (!invalid && n != null) _minutes = n.clamp(5, 120).toDouble();
              });
            },
            style: AuvyTokens.field(const TextStyle(color: Colors.white, fontSize: 16)),
            cursorColor: tones.primary,
            decoration: InputDecoration(
              labelText: 'Custom minutes',
              labelStyle: TextStyle(color: Colors.white.withValues(alpha: 0.7)),
              floatingLabelStyle: TextStyle(color: _inputError ? const Color(0xFFF2B8B5) : tones.primary),
              errorText: _inputError ? 'Enter 1 to 1440 minutes' : null,
              suffixText: 'min',
              suffixStyle: TextStyle(color: Colors.white.withValues(alpha: 0.7)),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(4),
                borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.4)),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(4),
                borderSide: BorderSide(color: tones.primary, width: 2),
              ),
              errorBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(4),
                borderSide: const BorderSide(color: Color(0xFFF2B8B5)),
              ),
              focusedErrorBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(4),
                borderSide: const BorderSide(color: Color(0xFFF2B8B5), width: 2),
              ),
            ),
          ),
          const SizedBox(height: 16),
          FlowButton(
            label: 'End of song',
            icon: Icons.bedtime_outlined,
            tones: tones,
            onTap: () {
              notifier.setSleepAtEndOfTrack(true);
              _toast('Sleeping at end of track', themeColor);
              Navigator.of(context).pop();
            },
          ),
        ],
      );
      actions = Row(
        children: [
          Expanded(
            child: FlowButton(
              label: 'Cancel',
              tones: tones,
              onTap: () => Navigator.of(context).pop(),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: FlowButton(label: 'Start', tones: tones, filled: true, onTap: start),
          ),
        ],
      );
    }

    return FlowSheetScaffold(
      icon: Icons.bedtime_outlined,
      title: 'Sleep timer',
      accent: tones.primary,
      body: body,
      actions: actions,
    );
  }

  void _syncTicker(bool armed) {
    if (armed && _tick == null) {
      _tick = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else if (!armed && _tick != null) {
      _tick!.cancel();
      _tick = null;
    }
  }

  void _toast(String text, Color themeColor) {
    // The ROOT context, resolved before this sheet pops: the caller's context
    // may belong to a menu that is itself closing, and a toast fired on a
    // defunct element goes nowhere.
    final rootCtx = Navigator.of(context, rootNavigator: true).context;
    if (rootCtx.mounted) {
      AnimatedToast.show(rootCtx,
          text: text, icon: Icons.bedtime_rounded, color: themeColor);
    }
  }


  @override
  Widget build(BuildContext context) {
    final themeColor = ref.watch(themeProvider);
    final notifier = ref.read(playerProvider.notifier);
    final s = ref.watch(playerProvider.select((p) =>
        (p.sleepTimerEndsAt, p.sleepTimerMinutes, p.sleepAtEndOfTrack)));
    final endsAt = s.$1;
    final armedMinutes = s.$2;
    final endOfTrack = s.$3;
    _syncTicker(endsAt != null);
    {
      return _flowSheet(context, themeColor, notifier, endsAt, armedMinutes, endOfTrack);
    }

  }




}
