import 'dart:async';
import 'dart:io';
import 'dart:ui' show FontFeature, ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:auvy/presentation/theme/auvy_tokens.dart';
import 'package:auvy/presentation/widgets/auvy_image.dart';
import 'package:auvy/services/alarm_service.dart';
import 'package:auvy/services/haptic_service.dart';
import 'package:auvy/services/listening_policy.dart';

/// What the user chose on the ringing screen.
enum AlarmAction { stop, snooze }

/// Standalone Dart entrypoint run inside Android's dedicated [AlarmActivity].
///
/// Runs in an isolated Flutter engine with zero plugins (no Firebase, Sqflite,
/// Riverpod, or AudioService) so the lock-screen alarm boots immediately and
/// never interferes with Auvy's main app task.
Future<void> alarmWindowMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarIconBrightness: Brightness.light,
    ),
  );
  const ch = MethodChannel('com.auvy.app/alarm_ui');
  Map<String, dynamic> snap = const {};
  try {
    snap = await ch.invokeMapMethod<String, dynamic>('snapshot') ?? const {};
  } catch (_) {}

  runApp(_StandaloneAlarmApp(channel: ch, initialSnapshot: snap));
}

class _StandaloneAlarmApp extends StatefulWidget {
  const _StandaloneAlarmApp({
    required this.channel,
    required this.initialSnapshot,
  });

  final MethodChannel channel;
  final Map<String, dynamic> initialSnapshot;

  @override
  State<_StandaloneAlarmApp> createState() => _StandaloneAlarmAppState();
}

class _StandaloneAlarmAppState extends State<_StandaloneAlarmApp> {
  late Map<String, dynamic> _snap;

  @override
  void initState() {
    super.initState();
    _snap = widget.initialSnapshot;
    // If the snapshot arrived before AlarmAudioService finished setting metadata,
    // refresh once shortly after mount.
    if (_snap['active'] != true && _snap['live'] == true) {
      Future<void>.delayed(const Duration(milliseconds: 160), _refresh);
    }
  }

  Future<void> _refresh() async {
    try {
      final next = await widget.channel.invokeMapMethod<String, dynamic>('snapshot');
      if (mounted && next != null) setState(() => _snap = next);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final accentVal = (_snap['accentColor'] as int?) ?? 0xFF8AB4F8;
    final accent = Color(accentVal);
    final pureBlack = _snap['pureBlack'] == true;
    final background = (_snap['background'] as String?) ?? 'accent';
    final pulse = _snap['pulse'] != false;
    final snoozeMin = ((_snap['snoozeMinutes'] as int?) ?? 10).clamp(1, 60);
    final roundness = ((_snap['artworkRoundness'] as num?)?.toDouble() ?? 1.0)
        .clamp(0.0, 2.0);
    final song = AlarmService.songFromSnapshot(_snap);

    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(useMaterial3: true),
      home: AlarmRingingPage(
        song: song,
        accent: accent,
        pureBlack: pureBlack,
        backgroundOverride: background,
        pulseOverride: pulse,
        snoozeMinutesOverride: snoozeMin,
        artworkRoundnessOverride: roundness,
        standalone: true,
        onAction: (action) async {
          try {
            await widget.channel.invokeMethod(
              action == AlarmAction.snooze ? 'snooze' : 'stop',
            );
          } catch (_) {}
        },
      ),
    );
  }
}

/// Full-screen wake-up alarm screen in pure Flow design.
///
/// Calm, flat, borderless, and unmistakable when barely awake:
///  • Massive tabular clock and clean date at top.
///  • Rounded track artwork (obeying Appearance → Cover corners) with optional
///    subtle breathing accent glow, plus song title & artist.
///  • Effortless Flow stadium pills at the bottom: secondary tonal **Snooze**
///    above primary filled **Stop** (no fussy drag-slider, no noisy borders).
class AlarmRingingPage extends StatefulWidget {
  const AlarmRingingPage({
    super.key,
    required this.song,
    required this.accent,
    this.preview = false,
    this.standalone = false,
    this.pureBlack = false,
    this.backgroundOverride,
    this.pulseOverride,
    this.snoozeMinutesOverride,
    this.artworkRoundnessOverride,
    this.onAction,
  });

  final Song? song;
  final Color accent;
  final bool preview;

  /// True when hosted inside Android's standalone `AlarmActivity` (no Riverpod
  /// or plugin dependencies; renders local cover files directly).
  final bool standalone;
  final bool pureBlack;
  final String? backgroundOverride;
  final bool? pulseOverride;
  final int? snoozeMinutesOverride;
  final double? artworkRoundnessOverride;
  final Future<void> Function(AlarmAction action)? onAction;

  @override
  State<AlarmRingingPage> createState() => _AlarmRingingPageState();
}

class _AlarmRingingPageState extends State<AlarmRingingPage>
    with SingleTickerProviderStateMixin {
  Timer? _clock;
  late DateTime _now;
  late final AnimationController _pulse;
  bool _acted = false;

  String get _background => widget.backgroundOverride ?? AlarmService.background;
  bool get _pulseEnabled =>
      (widget.pulseOverride ?? AlarmService.pulse) && !ListeningPolicy.reduceMotion;
  int get _snoozeMinutes => widget.snoozeMinutesOverride ?? AlarmService.snoozeMinutes;
  double get _roundness =>
      widget.artworkRoundnessOverride ?? ListeningPolicy.artworkRoundness;

  @override
  void initState() {
    super.initState();
    _now = DateTime.now();
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _now = DateTime.now());
    });
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 3200),
    );
    if (_pulseEnabled) {
      _pulse.repeat(reverse: true);
    }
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
      'Monday',
      'Tuesday',
      'Wednesday',
      'Thursday',
      'Friday',
      'Saturday',
      'Sunday',
    ];
    const months = [
      'January',
      'February',
      'March',
      'April',
      'May',
      'June',
      'July',
      'August',
      'September',
      'October',
      'November',
      'December',
    ];
    return '${days[_now.weekday - 1]}, ${_now.day} ${months[_now.month - 1]}';
  }

  String get _snoozeAgainTime {
    final target = _now.add(Duration(minutes: _snoozeMinutes));
    return '${target.hour.toString().padLeft(2, '0')}:'
        '${target.minute.toString().padLeft(2, '0')}';
  }

  Future<void> _dispatch(AlarmAction action) async {
    if (_acted) return;
    _acted = true;
    if (widget.standalone) {
      HapticFeedback.mediumImpact();
    } else if (action == AlarmAction.snooze) {
      HapticService.light();
    } else {
      HapticService.medium();
    }
    if (widget.onAction != null) {
      await widget.onAction!(action);
      return;
    }
    if (mounted) Navigator.of(context).pop(action);
  }

  Widget _buildCover(String path, double size, double radius, ColorScheme scheme) {
    final isLocalFile = path.isNotEmpty &&
        !path.startsWith('http://') &&
        !path.startsWith('https://') &&
        !path.startsWith('assets/');

    if (isLocalFile) {
      final f = File(path);
      if (f.existsSync()) {
        return ClipRRect(
          borderRadius: BorderRadius.circular(radius),
          child: Image.file(
            f,
            width: size,
            height: size,
            fit: BoxFit.cover,
            gaplessPlayback: true,
            errorBuilder: (_, __, ___) => _placeholder(size, radius, scheme),
          ),
        );
      }
    }

    if (widget.standalone) {
      if (path.startsWith('http://') || path.startsWith('https://')) {
        return ClipRRect(
          borderRadius: BorderRadius.circular(radius),
          child: Image.network(
            path,
            width: size,
            height: size,
            fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => _placeholder(size, radius, scheme),
          ),
        );
      }
      return _placeholder(size, radius, scheme);
    }

    return AuvyImage(
      path: path,
      width: size,
      height: size,
      borderRadius: radius,
    );
  }

  Widget _placeholder(double size, double radius, ColorScheme scheme) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(radius),
      ),
      child: Icon(
        Icons.music_note_rounded,
        color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
        size: size * 0.34,
      ),
    );
  }

  Widget _buildArtBackdrop(String path, Color baseBg) {
    final isLocalFile = path.isNotEmpty &&
        !path.startsWith('http://') &&
        !path.startsWith('https://') &&
        !path.startsWith('assets/');

    Widget? img;
    if (isLocalFile && File(path).existsSync()) {
      img = Image.file(
        File(path),
        fit: BoxFit.cover,
        cacheWidth: 320,
        errorBuilder: (_, __, ___) => ColoredBox(color: baseBg),
      );
    } else if (!widget.standalone && path.isNotEmpty) {
      img = AuvyImage(
        path: path,
        fit: BoxFit.cover,
        decodeWidth: 320,
      );
    } else if (path.startsWith('http://') || path.startsWith('https://')) {
      img = Image.network(
        path,
        fit: BoxFit.cover,
        cacheWidth: 320,
        errorBuilder: (_, __, ___) => ColoredBox(color: baseBg),
      );
    }
    if (img == null) return const SizedBox.shrink();

    return Stack(
      fit: StackFit.expand,
      children: [
        ImageFiltered(
          imageFilter: ImageFilter.blur(sigmaX: 44, sigmaY: 44),
          child: img,
        ),
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Colors.black.withValues(alpha: 0.52),
                Colors.black.withValues(alpha: 0.78),
              ],
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final song = widget.song;
    final tones = AccentTones.of(widget.accent);
    final scheme = tones.scheme;
    final bgMode = _background;
    final baseBg = (widget.pureBlack || bgMode == 'plain') ? Colors.black : tones.page;
    final artRadius = 20.0 * _roundness;

    return PopScope(
      canPop: widget.preview,
      child: Scaffold(
        backgroundColor: baseBg,
        body: Stack(
          fit: StackFit.expand,
          children: [
            if (song != null && song.image.isNotEmpty && bgMode == 'art')
              Positioned.fill(child: _buildArtBackdrop(song.image, baseBg)),
            if (bgMode == 'accent')
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: RadialGradient(
                      center: const Alignment(0, 0.08),
                      radius: 1.05,
                      colors: [
                        Color.alphaBlend(
                          widget.accent.withValues(alpha: 0.16),
                          baseBg,
                        ),
                        Color.alphaBlend(
                          widget.accent.withValues(alpha: 0.05),
                          baseBg,
                        ),
                        baseBg,
                      ],
                      stops: const [0.0, 0.45, 1.0],
                    ),
                  ),
                ),
              ),
            SafeArea(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final compact = constraints.maxHeight < 680;
                  final artSize = compact ? 136.0 : 172.0;

                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    child: Column(
                      children: [
                        const Spacer(flex: 3),

                        if (widget.preview) ...[
                          Text(
                            'Alarm preview',
                            style: TextStyle(
                              color: scheme.primary,
                              fontSize: AuvyTokens.fontXs,
                              fontWeight: FontWeight.w600,
                              letterSpacing: 0.3,
                            ),
                          ),
                          const SizedBox(height: 8),
                        ],

                        // Pure Flow display clock
                        Text(
                          _timeLabel,
                          style: TextStyle(
                            color: AuvyTokens.textPrimary,
                            fontSize: compact ? 74 : 88,
                            height: 0.96,
                            fontWeight: FontWeight.w200,
                            letterSpacing: -3.0,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          _dateLabel,
                          style: TextStyle(
                            color: scheme.onSurfaceVariant,
                            fontSize: AuvyTokens.fontMd,
                            fontWeight: FontWeight.w500,
                          ),
                        ),

                        const Spacer(flex: 2),

                        // Track showcase or calm fallback emblem
                        if (song != null)
                          Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              AnimatedBuilder(
                                animation: _pulse,
                                builder: (_, child) => Container(
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(artRadius),
                                    boxShadow: _pulseEnabled
                                        ? [
                                            BoxShadow(
                                              color: widget.accent.withValues(
                                                alpha: 0.14 + 0.12 * _pulse.value,
                                              ),
                                              blurRadius: 34 + 18 * _pulse.value,
                                              spreadRadius: 1,
                                            ),
                                          ]
                                        : null,
                                  ),
                                  child: child,
                                ),
                                child: _buildCover(
                                  song.image,
                                  artSize,
                                  artRadius,
                                  scheme,
                                ),
                              ),
                              SizedBox(height: compact ? 16 : 22),
                              Text(
                                song.title,
                                maxLines: 2,
                                textAlign: TextAlign.center,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: AuvyTokens.textPrimary,
                                  fontSize: AuvyTokens.font2xl,
                                  height: 1.22,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                song.artist,
                                maxLines: 1,
                                textAlign: TextAlign.center,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: scheme.onSurfaceVariant,
                                  fontSize: AuvyTokens.fontMd,
                                  fontWeight: FontWeight.w400,
                                ),
                              ),
                            ],
                          )
                        else
                          Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 104,
                                height: 104,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: scheme.secondaryContainer,
                                ),
                                child: Icon(
                                  Icons.alarm_rounded,
                                  color: scheme.onSecondaryContainer,
                                  size: 44,
                                ),
                              ),
                              const SizedBox(height: 20),
                              const Text(
                                'Wake up',
                                style: TextStyle(
                                  color: AuvyTokens.textPrimary,
                                  fontSize: AuvyTokens.font2xl,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                'Playing default alarm sound',
                                style: TextStyle(
                                  color: scheme.onSurfaceVariant,
                                  fontSize: AuvyTokens.fontMd,
                                ),
                              ),
                            ],
                          ),

                        const Spacer(flex: 3),

                        // Pure Flow stadium pills — clean, direct, thumb-friendly
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 380),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              SizedBox(
                                width: double.infinity,
                                height: 56,
                                child: Material(
                                  color: scheme.secondaryContainer,
                                  shape: const StadiumBorder(),
                                  clipBehavior: Clip.antiAlias,
                                  child: InkWell(
                                    onTap: () => _dispatch(AlarmAction.snooze),
                                    child: Row(
                                      mainAxisAlignment: MainAxisAlignment.center,
                                      children: [
                                        Icon(
                                          Icons.snooze_rounded,
                                          color: scheme.onSecondaryContainer,
                                          size: 20,
                                        ),
                                        const SizedBox(width: 10),
                                        Text(
                                          'Snooze · $_snoozeMinutes min',
                                          style: TextStyle(
                                            color: scheme.onSecondaryContainer,
                                            fontSize: 15.5,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        Text(
                                          _snoozeAgainTime,
                                          style: TextStyle(
                                            color: scheme.onSecondaryContainer
                                                .withValues(alpha: 0.72),
                                            fontSize: 14,
                                            fontWeight: FontWeight.w500,
                                            fontFeatures: const [
                                              FontFeature.tabularFigures(),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 12),
                              SizedBox(
                                width: double.infinity,
                                height: 62,
                                child: Material(
                                  color: scheme.primary,
                                  shape: const StadiumBorder(),
                                  clipBehavior: Clip.antiAlias,
                                  child: InkWell(
                                    onTap: () => _dispatch(AlarmAction.stop),
                                    child: Row(
                                      mainAxisAlignment: MainAxisAlignment.center,
                                      children: [
                                        Icon(
                                          Icons.stop_rounded,
                                          color: scheme.onPrimary,
                                          size: 24,
                                        ),
                                        const SizedBox(width: 10),
                                        Text(
                                          widget.preview ? 'Close preview' : 'Stop',
                                          style: TextStyle(
                                            color: scheme.onPrimary,
                                            fontSize: 17,
                                            fontWeight: FontWeight.w600,
                                            letterSpacing: 0.1,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),

                        SizedBox(height: compact ? 20 : 28),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
