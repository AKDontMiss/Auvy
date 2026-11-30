import 'dart:async';
// ImageFilter — the blurred cover-art background option.
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:auvy/presentation/widgets/auvy_image.dart';
import 'package:auvy/services/alarm_service.dart';
import 'package:auvy/services/haptic_service.dart';

/// What the user chose on the ringing screen.
enum AlarmAction { stop, snooze }

/// The alarm screen. Appears over the lock screen when the alarm fires, without
/// the phone being touched (MainActivity.showOverLockscreen turns the display on
/// and draws above the keyguard).
///
/// Designed for someone barely awake:
///  • One primary action, full width, at the bottom where a thumb rests.
///  • Snooze sits above it and reads as secondary.
///  • Large type and tall targets, no small icons.
///  • Back gestures are refused, since swiping back would leave the alarm ringing
///    with its screen gone.
///
/// Stop means stop: it ends the alarm audio and doesn't hand the track to the
/// player.
class AlarmRingingPage extends StatefulWidget {
  const AlarmRingingPage({
    super.key,
    required this.song,
    required this.accent,
  });

  final Song? song;
  final Color accent;

  @override
  State<AlarmRingingPage> createState() => _AlarmRingingPageState();
}

class _AlarmRingingPageState extends State<AlarmRingingPage>
    with SingleTickerProviderStateMixin {
  Timer? _clock;
  late DateTime _now;
  late final AnimationController _pulse;

  @override
  void initState() {
    super.initState();
    _now = DateTime.now();
    // A live clock: an alarm screen frozen at the minute it opened makes you
    // doubt the phone is even awake.
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _now = DateTime.now());
    });
    // A slow breath behind the artwork. Slow on purpose — this is the one screen
    // in the app that must not feel urgent or busy.
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 3),
    );
    // Only run the ticker when the pulse is actually wanted. Repeating it and
    // ignoring the value would still schedule a frame every 16ms all night.
    if (AlarmService.pulse) _pulse.repeat(reverse: true);
  }

  @override
  void dispose() {
    _clock?.cancel();
    _pulse.dispose();
    super.dispose();
  }

  String get _timeLabel =>
      '${_now.hour.toString().padLeft(2, '0')}:${_now.minute.toString().padLeft(2, '0')}';

  String get _dateLabel {
    const days = [
      'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday',
    ];
    const months = [
      'January', 'February', 'March', 'April', 'May', 'June',
      'July', 'August', 'September', 'October', 'November', 'December',
    ];
    return '${days[_now.weekday - 1]} · ${_now.day} ${months[_now.month - 1]}';
  }

  @override
  Widget build(BuildContext context) {
    final song = widget.song;
    final accent = widget.accent;
    // The app's own page colour (the accent diluted with black), as every
    // page has, rather than a separate near-black.
    final page = AccentTones.of(accent).page;

    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: page,
        body: Stack(
          children: [
            // Background, the user's choice: 'art' paints the blurred cover behind
            // everything, 'accent' bleeds the theme colour up from behind the artwork,
            // 'plain' paints nothing (see AlarmService.background). The blur is
            // ImageFiltered on a static image, not a BackdropFilter, which would recompute
            // the blur every frame under the animated artwork.
            if (song != null && AlarmService.background == 'art')
              Positioned.fill(
                child: ImageFiltered(
                  imageFilter: ImageFilter.blur(sigmaX: 42, sigmaY: 42),
                  child: AuvyImage(
                    path: song.image,
                    fit: BoxFit.cover,
                    // Decoded small on purpose — the blur destroys the detail a
                    // full-resolution decode would pay for.
                    decodeWidth: 320,
                  ),
                ),
              ),
            // Scrim over the art so white text stays legible on a pale cover.
            if (song != null && AlarmService.background == 'art')
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.black.withOpacity(0.55),
                        Colors.black.withOpacity(0.75),
                      ],
                    ),
                  ),
                ),
              ),
            if (AlarmService.background == 'accent')
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: RadialGradient(
                      center: const Alignment(0, 0.15),
                      radius: 1.1,
                      // Fading into the page's colour: ending on another
                      // colour drew a dark ring round the cover.
                      colors: [
                        Color.alphaBlend(accent.withValues(alpha: 0.20), page),
                        Color.alphaBlend(accent.withValues(alpha: 0.06), page),
                        page,
                      ],
                      stops: const [0.0, 0.45, 1.0],
                    ),
                  ),
                ),
              ),
            SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 26),
              child: Column(
                children: [
                  const Spacer(flex: 3),

                  // Time
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.alarm_rounded, color: accent, size: 18),
                      const SizedBox(width: 8),
                      Text('Alarm',
                          style: TextStyle(
                              color: accent,
                              fontSize: 12,
                              fontWeight: FontWeight.w600)),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    _timeLabel,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 84,
                      height: 0.95,
                      fontWeight: FontWeight.w100,
                      letterSpacing: -3,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(_dateLabel,
                      style: TextStyle(
                          color: Colors.white.withOpacity(0.66),
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                          letterSpacing: 0.3)),

                  const Spacer(flex: 2),

                  // What is playing
                  if (song != null)
                    Column(children: [
                      AnimatedBuilder(
                        animation: _pulse,
                        builder: (_, child) => Container(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(22),
                            boxShadow: [
                              BoxShadow(
                                color: accent.withOpacity(
                                    0.18 + 0.14 * _pulse.value),
                                blurRadius: 40 + 20 * _pulse.value,
                                spreadRadius: 2,
                              ),
                            ],
                          ),
                          child: child,
                        ),
                        child: AuvyImage(
                          path: song.image,
                          width: 150,
                          height: 150,
                          borderRadius: 22,
                        ),
                      ),
                      const SizedBox(height: 20),
                      Text(
                        song.title,
                        maxLines: 2,
                        textAlign: TextAlign.center,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 19,
                            height: 1.25,
                            fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        song.artist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            color: Colors.white.withOpacity(0.72),
                            fontSize: 14.5),
                      ),
                    ])
                  else
                    // The fallback tone is playing. Said plainly, because the
                    // difference matters: it means the download had not landed.
                    Column(children: [
                      Container(
                        width: 110,
                        height: 110,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: accent.withOpacity(0.14),
                        ),
                        child: Icon(Icons.notifications_active_rounded,
                            color: accent, size: 48),
                      ),
                      const SizedBox(height: 20),
                      const Text('Time to wake up',
                          style: TextStyle(
                              color: Colors.white,
                              fontSize: 19,
                              fontWeight: FontWeight.w600)),
                      const SizedBox(height: 5),
                      Text('Your music was not ready — this is the\n'
                          'default alarm sound',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                              color: Colors.white.withOpacity(0.66),
                              fontSize: 13,
                              height: 1.4)),
                    ]),

                  const Spacer(flex: 3),

                  // SNOOZE (secondary)
                  _SnoozeButton(
                    accent: accent,
                    onTap: () {
                      HapticService.light();
                      Navigator.of(context).pop(AlarmAction.snooze);
                    },
                  ),
                  const SizedBox(height: 14),

                  // STOP (primary, thumb-height)
                  _StopButton(
                    accent: accent,
                    onTap: () {
                      HapticService.medium();
                      Navigator.of(context).pop(AlarmAction.stop);
                    },
                  ),
                  const SizedBox(height: 26),
                ],
              ),
            ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StopButton extends StatelessWidget {
  const _StopButton({required this.accent, required this.onTap});

  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = AccentTones.of(accent).scheme;
    return SizedBox(
      width: double.infinity,
      child: Material(
        color: scheme.primary,
        // Flow's buttons are pills.
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          // 64px tall: the target has to be findable without aiming.
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 21),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.stop_rounded, color: scheme.onPrimary, size: 24),
                const SizedBox(width: 10),
                Text('Stop alarm',
                    style: TextStyle(
                        color: scheme.onPrimary,
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.2)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SnoozeButton extends StatelessWidget {
  const _SnoozeButton({required this.accent, required this.onTap});

  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = AccentTones.of(accent).scheme;
    return SizedBox(
      width: double.infinity,
      child: Material(
        // Flow's tonal button: the accent's container, a pill.
        color: scheme.secondaryContainer,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 17),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.snooze_rounded, color: scheme.onSecondaryContainer, size: 21),
                const SizedBox(width: 10),
                // The CONFIGURED length, not a hardcoded "9 minutes". The snooze
                // duration has been a setting for a while and this label went on
                // claiming nine regardless, so a user who set 15 was told the
                // wrong number by the one button that states it.
                Text('Snooze ${AlarmService.snoozeMinutes} minutes',
                    style: TextStyle(
                        color: scheme.onSecondaryContainer,
                        fontSize: 15,
                        fontWeight: FontWeight.w600)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
