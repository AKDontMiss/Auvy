import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:auvy/logic/precise_playhead.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:auvy/data/lyrics_model.dart';
import 'package:auvy/providers/player_provider.dart';

/// The line being sung, drawn the way Flow draws it: each word fills from the
/// unsung colour to the sung one behind a soft front as it is sung, lifts a
/// little with a spring as it starts, and a long held note glows.
///
/// Words come from the line's own timing when it has one; otherwise the line's
/// time is spread over its words by length, so every line animates.
///
/// Redrawn every frame while it is the current line and playing, from a
/// position projected forward from the last reported one (the player reports
/// a few times a second).
class FlowKaraokeLine extends ConsumerStatefulWidget {
  const FlowKaraokeLine({
    super.key,
    required this.text,
    required this.timedWords,
    required this.lineStart,
    required this.lineEnd,
    required this.style,
    required this.sung,
    required this.unsung,
    required this.align,
    this.leadMs = 120,
  });

  /// How far ahead of the audio the displayed lines (and their word times)
  /// are moved, so the line lights up early enough to read. The fill itself
  /// follows the audio, so this is taken back off.
  final int leadMs;

  final String text;
  final List<LyricWord>? timedWords;
  final Duration lineStart;

  /// When the next line starts, or null for the last line.
  final Duration? lineEnd;
  final TextStyle style;
  final Color sung;
  final Color unsung;
  final TextAlign align;

  @override
  ConsumerState<FlowKaraokeLine> createState() => _FlowKaraokeLineState();
}

class _Word {
  _Word(this.text, this.startMs, this.endMs);
  final String text;
  final int startMs;
  final int endMs;
}

class _FlowKaraokeLineState extends ConsumerState<FlowKaraokeLine>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  late List<_Word> _words;

  int _sampleMs = 0;
  int _sampleAt = 0;
  int _nowMs = 0;

  /// Flow's LyricsFillClock: the position shown, and the frame it was for.
  double _shownMs = double.nan;
  int _lastFrameMs = 0;

  int _clock(int playerMs, int frameMs, double speed) {
    final elapsed = (frameMs - _lastFrameMs).clamp(0, 1 << 30) * speed;
    final predicted = _shownMs + elapsed;
    final error = playerMs - predicted;
    if (_shownMs.isNaN || error.abs() >= 800) {
      _shownMs = playerMs.toDouble();
    } else if (error.abs() > 25) {
      // Gentle convergence suppresses discrete position-tick jitter while
      // staying locked to the real audio clock.
      _shownMs = predicted + error.clamp(-elapsed * 0.25, elapsed * 0.25);
    } else {
      _shownMs = predicted;
    }
    _lastFrameMs = frameMs;
    return _shownMs.round();
  }

  static const int _heldNoteMs = 1100;
  static const double _liftDp = 1.2;
  static const double _featherEm = 0.9;

  @override
  void initState() {
    super.initState();
    _words = _buildWords();
    PrecisePlayhead.instance.acquire();
    _sampleMs = currentPositionProvider.value.inMilliseconds;
    _sampleAt = DateTime.now().millisecondsSinceEpoch;
    _nowMs = PrecisePlayhead.instance.nowMs() ?? _sampleMs;
    currentPositionProvider.addListener(_onPosition);
    _ticker = createTicker((elapsed) {
      if (!mounted) return;
      final speed = ref.read(playerProvider).speed;
      final shown = _clock(_estimate(), elapsed.inMilliseconds, speed <= 0 ? 1 : speed);
      if (shown != _nowMs) setState(() => _nowMs = shown);
    });
    // Runs only while the song plays: a paused song doesn't move, and a ticker
    // left running would keep drawing frames for nothing.
    ref.listenManual(playerProvider.select((s) => s.isPlaying), (_, playing) {
      if (playing && !_ticker.isActive) {
        _ticker.start();
      } else if (!playing && _ticker.isActive) {
        _ticker.stop();
        _shownMs = double.nan;
        if (mounted) setState(() => _nowMs = _sampleMs);
      }
    }, fireImmediately: true);
  }

  @override
  void didUpdateWidget(FlowKaraokeLine old) {
    super.didUpdateWidget(old);
    if (old.text != widget.text ||
        old.timedWords != widget.timedWords ||
        old.lineStart != widget.lineStart ||
        old.lineEnd != widget.lineEnd) {
      _words = _buildWords();
    }
  }

  @override
  void dispose() {
    PrecisePlayhead.instance.release();
    currentPositionProvider.removeListener(_onPosition);
    _ticker.dispose();
    super.dispose();
  }

  void _onPosition() => _sample(currentPositionProvider.value);

  void _sample(Duration pos) {
    _sampleMs = pos.inMilliseconds;
    _sampleAt = DateTime.now().millisecondsSinceEpoch;
    if (!_ticker.isActive && _nowMs != _sampleMs) {
      if (mounted) {
        setState(() => _nowMs = _sampleMs);
      } else {
        _nowMs = _sampleMs;
      }
    }
  }

  /// Where the song is now: the last report, moved on by the time since, at
  /// the playing speed. Never more than a report's gap ahead, so a stall
  /// can't run the fill away from the audio.
  int _estimate() {
    final st = ref.read(playerProvider);
    if (!st.isPlaying) return _sampleMs;
    // Android: the playhead read ten times a second (PrecisePlayhead), which
    // the reported position, moving in ~270 ms steps, lags behind.
    final precise = PrecisePlayhead.instance.nowMs();
    if (precise != null) return precise;
    final elapsed = (DateTime.now().millisecondsSinceEpoch - _sampleAt) * st.speed;
    return _sampleMs + elapsed.clamp(0, 700).round();
  }

  List<_Word> _buildWords() {
    final start = widget.lineStart.inMilliseconds;
    final timed = widget.timedWords;
    if (timed != null && timed.isNotEmpty) {
      final out = <_Word>[];
      for (var i = 0; i < timed.length; i++) {
        final s = timed[i].start.inMilliseconds;
        final next = i + 1 < timed.length
            ? timed[i + 1].start.inMilliseconds
            : (widget.lineEnd?.inMilliseconds ?? s + 800);
        // Only starts are known: a word lasts until the next one starts, but
        // never longer than its syllables would take (650 ms each), so a word
        // before a pause doesn't creep across the pause.
        final cap = s + _syllables(timed[i].text.trim()) * 650;
        out.add(_Word(timed[i].text, s, math.max(math.min(next, cap), s + 1)));
      }
      return out;
    }
    // No word timing: estimate word cadence by syllable weight, keeping max
    // syllable duration realistic (~340 ms) so lines followed by a long
    // instrumental pause don't crawl across the silence.
    final tokens = _tokens(widget.text);
    if (tokens.isEmpty) return [];
    final weights = [for (final t in tokens) _syllables(t.trim())];
    final total = weights.fold<int>(0, (a, b) => a + b).clamp(1, 1 << 30);
    final next = widget.lineEnd?.inMilliseconds;
    final available = (next != null && next - start > 0) ? next - start : total * 280 + 350;
    final breath = math.min(550, (available * 0.16).round());
    final sung = (available - breath)
        .clamp(math.min(available, total * 110), total * 340)
        .toDouble();
    var cursor = start.toDouble();
    return [
      for (var k = 0; k < tokens.length; k++)
        () {
          final d = sung * weights[k] / total;
          final w = _Word(tokens[k], cursor.round(), (cursor + d).round());
          cursor += d;
          return w;
        }(),
    ];
  }

  /// The line's words with the space after each kept for display; a line in a
  /// script written without spaces (Chinese, Japanese) goes per character.
  static List<String> _tokens(String text) {
    final words = RegExp(r'\S+\s*').allMatches(text).map((m) => m.group(0)!).toList();
    if (words.length == 1 && words.first.runes.any(_isCjk)) {
      return [for (final r in words.first.trim().runes) String.fromCharCode(r)];
    }
    return words;
  }

  static bool _isCjk(int r) =>
      (r >= 0x4E00 && r <= 0x9FFF) || (r >= 0x3040 && r <= 0x30FF) || (r >= 0xAC00 && r <= 0xD7AF);

  /// Flow's syllable count: vowel groups for Latin text, one per character
  /// for CJK, about one per three letters for scripts without those vowels.
  static int _syllables(String token) {
    if (token.runes.any(_isCjk)) return token.runes.where(_isCjk).length.clamp(1, 1 << 30);
    final plain = token.toLowerCase();
    final letters = plain.runes.where((r) => String.fromCharCode(r).toUpperCase() != String.fromCharCode(r).toLowerCase()).length;
    if (letters == 0) return 1;
    const vowels = 'aeiouyàáâãäåèéêëìíîïòóôõöùúûüý';
    if (!plain.split('').any(vowels.contains)) return ((letters + 2) ~/ 3).clamp(1, 1 << 30);
    var groups = 0;
    var inVowel = false;
    for (final c in plain.split('')) {
      final v = vowels.contains(c);
      if (v && !inVowel) groups++;
      inVowel = v;
    }
    return groups < 1 ? 1 : groups;
  }

  /// Smooth, near-critically-damped word lift (zero jittery overshoot bounce).
  static double _lift(int elapsedMs) {
    if (elapsedMs <= 0) return 0;
    final t = elapsedMs / 1000.0;
    const zeta = 0.95;
    const omega = 2 * math.pi / 0.36;
    final damped = omega * math.sqrt(1 - zeta * zeta);
    final decay = math.exp(-zeta * omega * t);
    return (1 -
            decay *
                (math.cos(damped * t) +
                    zeta / math.sqrt(1 - zeta * zeta) * math.sin(damped * t)))
        .clamp(0.0, 1.0);
  }

  @override
  Widget build(BuildContext context) {
    final now = _nowMs - widget.leadMs;
    final fontSize = widget.style.fontSize ?? 36;
    final wrapAlign = switch (widget.align) {
      TextAlign.left || TextAlign.start => WrapAlignment.start,
      TextAlign.right || TextAlign.end => WrapAlignment.end,
      _ => WrapAlignment.center,
    };
    return Semantics(
      label: widget.text,
      excludeSemantics: true,
      child: Wrap(
        alignment: wrapAlign,
        children: [
          for (final w in _words) _word(w, now, fontSize),
        ],
      ),
    );
  }

  Widget _word(_Word w, int now, double fontSize) {
    final p = now <= w.startMs
        ? 0.0
        : (now >= w.endMs ? 1.0 : (now - w.startMs) / (w.endMs - w.startMs));
    final held = w.endMs - w.startMs >= _heldNoteMs;
    final glow = held && p > 0 && p < 1 ? math.sin(p * math.pi) * 0.5 : 0.0;
    final lift = now >= w.startMs ? _lift(now - w.startMs) * _liftDp : 0.0;
    final text = Text(
      w.text,
      style: widget.style.copyWith(
        color: Colors.white,
        shadows: glow > 0
            ? [Shadow(color: widget.sung.withValues(alpha: glow), blurRadius: 10)]
            : null,
      ),
    );
    Widget filled;
    if (p <= 0) {
      filled = Text(w.text, style: widget.style.copyWith(color: widget.unsung));
    } else if (p >= 1) {
      filled = Text(w.text,
          style: widget.style.copyWith(
            color: widget.sung,
            shadows: glow > 0
                ? [Shadow(color: widget.sung.withValues(alpha: glow), blurRadius: 10)]
                : null,
          ));
    } else {
      // The soft front: sung to the left of it, unsung to the right, blended
      // across about one em.
      filled = ShaderMask(
        blendMode: BlendMode.srcIn,
        shaderCallback: (rect) {
          final f = rect.width <= 0 ? 0.0 : (fontSize * _featherEm / rect.width).clamp(0.0, 1.0);
          final x = -f / 2 + p * (1 + f);
          final a = (x - f / 2).clamp(0.0, 1.0);
          final b = (x + f / 2).clamp(0.0, 1.0);
          return LinearGradient(
            colors: [widget.sung, widget.sung, widget.unsung, widget.unsung],
            stops: [0, a, b <= a ? a : b, 1],
          ).createShader(rect);
        },
        child: text,
      );
    }
    return Transform.translate(offset: Offset(0, -lift), child: filled);
  }
}
