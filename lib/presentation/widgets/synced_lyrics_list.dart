import 'dart:async';
import 'package:flutter/material.dart';
import 'package:auvy/presentation/widgets/snapshot_fade.dart';
import 'dart:math' as math;
import 'package:auvy/presentation/widgets/flow_karaoke_line.dart';
import 'package:auvy/presentation/widgets/flow_lyrics_prefs.dart';
import 'package:flutter/rendering.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/data/lyrics_model.dart';
import 'package:auvy/providers/lyrics_provider.dart';
import 'package:auvy/providers/player_provider.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/services/haptic_service.dart';
import 'package:auvy/presentation/widgets/animated_toast.dart';
import 'package:auvy/presentation/theme/auvy_tokens.dart';
import 'package:auvy/presentation/widgets/share_postcard.dart';
import 'package:auvy/services/listening_policy.dart';
import 'package:auvy/services/romanization_service.dart';

class SyncedLyricsList extends ConsumerStatefulWidget {
  final List<LyricLine> linesToDisplay;
  final Function(Duration) onLineTapped;
  /// The line playing right now, computed by the parent on every position tick.
  ///
  /// **−1 means the song hasn't reached its first line yet** (an intro), kept
  /// distinct from 0 so line one isn't highlighted during the intro.
  ///
  /// This prop is the source of truth, not `activeLyricIndexProvider`: the provider
  /// is global and updated from a post-frame callback, so on a fresh mount (this
  /// subtree is rebuilt on every flip back to lyrics) it can still hold the previous
  /// mount's index, causing a jump there and back.
  final int activeIndex;

  /// Flow's lyrics page: Flow's type, the lines tinted with [accent] and
  /// dimmed, shrunk and blurred by their distance from the sung one, the sung
  /// one filling word by word, and no floating share button (the page's menu
  /// has it, through [shareRequest]).
  final bool flowStyle;
  final Color? accent;

  /// Notified to start choosing lines to share (the page's menu).
  final Listenable? shareRequest;

  /// The menu's "Adjust sync" is open: a tap on a line says "this is playing
  /// now", and the lyrics shift to match (a tap, not a hold, which would be
  /// too easy to do by accident). Otherwise a tap plays from the line.
  final bool syncMode;

  const SyncedLyricsList({
    Key? key,
    required this.linesToDisplay,
    required this.onLineTapped,
    this.activeIndex = -1,
    this.flowStyle = false,
    this.accent,
    this.shareRequest,
    this.syncMode = false,
    this.edgeColor,
  }) : super(key: key);

  /// The solid colour behind the list, when it has one: the edge fade is then
  /// drawn as that colour over the lines, not as a mask, which would render
  /// the whole list offscreen on every frame it moves.
  final Color? edgeColor;

  @override
  ConsumerState<SyncedLyricsList> createState() => _SyncedLyricsListState();
}

class _SyncedLyricsListState extends ConsumerState<SyncedLyricsList> {
  /// Where the active line sits in the card, as a fraction from the top. Above the
  /// middle, because the anchor positions a line's leading edge (a two-line lyric
  /// hangs below it) and more upcoming text is visible. All four anchor sites read
  /// this so the pane doesn't lurch when line one starts.
  double get _anchor => widget.flowStyle ? 0.38 : 0.3;

  /// The floating controls over the list's top edge (the quote button, the
  /// Sync chip): how far in they sit and how tall they are. The fade hides the
  /// lines under them.
  static const double _controlInset = 8;
  static const double _controlExtent = 38;

  /// How much of the height a line takes to fade in or out at an edge.
  static const double _edgeFade = 0.15;

  final ItemScrollController _isc = ItemScrollController();
  bool _isUserScrolling = false;

  /// Resumes auto-scroll a few seconds after the user stops dragging, so a flick
  /// doesn't stop the view following the song. Five seconds is enough to read a
  /// verse further down, short enough that an accidental swipe fixes itself; the
  /// Sync chip is the instant way back.
  Timer? _resumeAutoScrollTimer;
  static const Duration _autoScrollResumeDelay = Duration(seconds: 5);

  /// Cancel any pending resume — the user is still dragging.
  void _holdAutoScroll() {
    _resumeAutoScrollTimer?.cancel();
    _resumeAutoScrollTimer = null;
  }

  /// Start the countdown back to following the playhead.
  void _scheduleAutoScrollResume() {
    _resumeAutoScrollTimer?.cancel();
    _resumeAutoScrollTimer = Timer(_autoScrollResumeDelay, () {
      if (!mounted || !_isUserScrolling) return;
      // Selecting lines to share is a deliberate mode; snapping the list out
      // from under a selection would be hostile.
      if (_selecting) return;
      setState(() => _isUserScrolling = false);
      // Re-centre immediately rather than waiting for the next line change,
      // which on a slow verse can be twenty seconds away.
      final lines = widget.linesToDisplay;
      if (_isc.isAttached && lines.isNotEmpty) {
        _isc.scrollTo(
          index: widget.activeIndex.clamp(0, lines.length - 1),
          alignment: _anchor,
          duration: const Duration(milliseconds: 400),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  @override
  void dispose() {
    _holdAutoScroll();
    widget.shareRequest?.removeListener(_onShareRequest);
    ListeningPolicy.changeEpoch.removeListener(_onPolicyChanged);
    super.dispose();
  }

  void _onPolicyChanged() {
    if (!mounted) return;
    setState(() {});
  }

  static const bool _kDebugLog =
      bool.fromEnvironment('AUVY_DEBUG_LOG', defaultValue: false);

  /// Last lyric set reported, so the summary below is logged once per song.
  String _lastRomanReport = "";

  /// The scripts to romanise THIS lyric with, decided once for the whole song.
  ///
  /// Recomputed only when the lyric identity changes, not per line and not per
  /// position tick: the ideograph scan walks the entire text, and itemBuilder
  /// runs for every visible row several times a second.
  Set<RomanizableScript>? _lyricScripts;
  String _lyricScriptsFor = "";

  Set<RomanizableScript> _scriptsForCurrentLyric() {
    // Same identity the ScrollablePositionedList is keyed on — cheap, and it
    // changes exactly when the words do.
    final scriptKeys =
        (ListeningPolicy.romanizeScripts.map((s) => s.key).toList()..sort())
            .join(',');
    final id = widget.linesToDisplay.isEmpty
        ? "empty"
        : '${widget.linesToDisplay.length}:${widget.linesToDisplay.first.words}'
          ':$scriptKeys';
    final cached = _lyricScripts;
    if (cached != null && _lyricScriptsFor == id) return cached;
    final whole = widget.linesToDisplay.map((l) => l.words).join(" ");
    final scripts = ListeningPolicy.scriptsForLyric(whole);
    _lyricScripts = scripts;
    _lyricScriptsFor = id;
    return scripts;
  }

  /// Logs romanisation once per song: detected scripts vs enabled scripts. That
  /// separates the reasons "romanisation does nothing": no convertible script (Latin,
  /// or Chinese/kanji-only, which isn't attempted), the script is switched off, the
  /// conversion changed nothing, or the toggle didn't persist.
  void _reportRomanization() {
    if (!_kDebugLog || widget.linesToDisplay.isEmpty) return;
    // Separator is irrelevant: detection is per character.
    final joined = widget.linesToDisplay.map((l) => l.words).join(" ");
    final detected = RomanizationService.scriptsIn(joined);
    final enabled = ListeningPolicy.romanizeScripts;
    // What will ACTUALLY be used, after the song-wide kana decision.
    final effective = ListeningPolicy.scriptsForLyric(joined);
    final applied = detected.intersection(effective);
    var changed = 0;
    if (applied.isNotEmpty) {
      for (final l in widget.linesToDisplay) {
        if (ListeningPolicy.romanizeLine(l.words, scripts: effective) !=
            l.words) changed++;
      }
    }
    // Named separately so the log distinguishes "you did not enable it" from
    // "it was enabled and the song ruled it out".
    final suppressed = enabled.difference(effective);
    final report =
        "${widget.linesToDisplay.length}|${detected.map((s) => s.key).join(",")}"
        "|${enabled.map((s) => s.key).join(",")}|$changed";
    if (report == _lastRomanReport) return;
    _lastRomanReport = report;
    print("LT romanize: lines=${widget.linesToDisplay.length} "
        "${suppressed.isEmpty ? '' : 'suppressed=${suppressed.map((s) => s.key).join('+')}(kanji) '}"
        "detected=${detected.isEmpty ? "none" : detected.map((s) => s.key).join("+")} "
        "enabled=${enabled.isEmpty ? "none" : enabled.map((s) => s.key).join("+")} "
        "applied=${applied.isEmpty ? "none" : applied.map((s) => s.key).join("+")} "
        "changedLines=$changed/${widget.linesToDisplay.length} "
        "asMain=${ListeningPolicy.romanizeAsMain}");
  }

  /// Auto-scroll follows the prop via didUpdateWidget, which fires in the same frame
  /// the parent hands down a new line, only for this instance (a global provider
  /// listener would be a frame late and stale on a fresh mount).
  @override
  void didUpdateWidget(SyncedLyricsList old) {
    super.didUpdateWidget(old);
    if (old.shareRequest != widget.shareRequest) {
      old.shareRequest?.removeListener(_onShareRequest);
      widget.shareRequest?.addListener(_onShareRequest);
    }
    // Before the early returns below — the interesting case is lyrics arriving
    // or the toggle changing, and both can leave activeIndex untouched.
    _reportRomanization();
    final next = widget.activeIndex;

    // Lines arriving is also a reason to re-anchor: lyrics load asynchronously, so the
    // list is often built empty first, and `initialScrollIndex` only applies to that
    // first build. Without this the list would stay at pixel 0 (the top of the 250 px
    // leading pad) until the active line changed.
    final bool linesArrived =
        widget.linesToDisplay.length != old.linesToDisplay.length;
    final bool lyricIdentityChanged = linesArrived ||
        (widget.linesToDisplay.isNotEmpty &&
            old.linesToDisplay.isNotEmpty &&
            (widget.linesToDisplay.first.words != old.linesToDisplay.first.words ||
                widget.linesToDisplay.last.words != old.linesToDisplay.last.words));
    if (lyricIdentityChanged && (_selecting || _selected.isNotEmpty)) {
      _selecting = false;
      _selected.clear();
      _isUserScrolling = false;
      _holdAutoScroll();
    }
    if (next == old.activeIndex && !linesArrived) return;
    if (_isUserScrolling) return;
    if (widget.linesToDisplay.isEmpty) return;
    // "Not attached yet" isn't "nothing to do": when lyrics arrive the list is being
    // rebuilt (its key changed) and the controller is between attachments, so retry
    // once after the frame. Guarded on mounted, attached and the index not having
    // moved, so a retry never fights a newer scroll.
    if (!_isc.isAttached) {
      final pending = next;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _isUserScrolling) return;
        if (!_isc.isAttached || widget.linesToDisplay.isEmpty) return;
        if (widget.activeIndex != pending) return; // superseded
        _isc.jumpTo(
          index: pending < 0
              ? 0
              : pending.clamp(0, widget.linesToDisplay.length - 1),
          alignment: _anchor,
        );
      });
      return;
    }
    // −1 parks the list on line one. Highlight and scroll are separate: the isActive
    // test below never matches −1, so nothing is lit during an intro, while the list
    // still sits at line one, waiting (−1 becomes 0 below). This also resets the view
    // to the top when the track changes with the lyrics card open.
    final int target = next < 0 ? 0 : next.clamp(0, widget.linesToDisplay.length - 1);
    if (linesArrived && old.linesToDisplay.isEmpty) {
      // First population: be THERE, do not slide there. Animating from an empty
      // list reads as the pane drifting on open.
      _isc.jumpTo(index: target, alignment: _anchor);
      return;
    }
    _isc.scrollTo(
      index: target,
      alignment: _anchor,
      duration: const Duration(milliseconds: 350),
      curve: Curves.easeInOutCubic,
    );
  }

  // Lyric sharing. Selection lives in this widget because the page rebuilds this
  // subtree on every flip back to lyrics. It's entered from the menu's Share, or
  // by holding a line (which starts with that line picked); while selecting, a
  // tap selects instead of seeking.
  bool _selecting = false;
  final Set<int> _selected = {};

  void _onShareRequest() {
    if (!mounted) return;
    _holdAutoScroll();
    setState(() {
      _selecting = true;
      _selected.clear();
    });
  }

  @override
  void initState() {
    super.initState();
    widget.shareRequest?.addListener(_onShareRequest);
    ListeningPolicy.changeEpoch.addListener(_onPolicyChanged);
  }

  /// One line in Flow's style (see [SyncedLyricsList.flowStyle]).
  Widget _flowBody(int index, LyricLine line, String displayText, String? subLine,
      bool isActive, int activeIndex) {
    final accent = widget.accent ?? Colors.white;
    return ValueListenableBuilder<String>(
      valueListenable: FlowLyricsPrefs.align,
      builder: (context, _, __) => ValueListenableBuilder<bool>(
        valueListenable: FlowLyricsPrefs.blurOthers,
        builder: (context, blurOthers, __) {
          final dist = activeIndex < 0 ? 99 : (index - activeIndex).abs();
          final double alpha = isActive
              ? 1.0
              : (_isUserScrolling || activeIndex < 0)
                  ? 0.45
                  : switch (dist) {
                      1 => 0.4,
                      2 => 0.35,
                      3 => 0.3,
                      _ => 0.45,
                    };
          final size = adaptiveLyricSize(36 * ListeningPolicy.lyricTextScale, displayText.length);
          final style = TextStyle(
            fontSize: size,
            fontWeight: FontWeight.w700,
            height: 1.3,
            letterSpacing: 0,
          );
          final align = FlowLyricsPrefs.textAlign;
          final cross = switch (align) {
            TextAlign.left => CrossAxisAlignment.start,
            TextAlign.right => CrossAxisAlignment.end,
            _ => CrossAxisAlignment.center,
          };
          final lines = widget.linesToDisplay;
          Widget body = Column(
            crossAxisAlignment: cross,
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: double.infinity,
                child: isActive
                    ? FlowKaraokeLine(
                        text: displayText,
                        // Word timings index the original words, so a romanised or
                        // translated line spreads its time over its own words.
                        timedWords: displayText == line.words ? line.timedWords : null,
                        lineStart: line.startTime,
                        lineEnd: index + 1 < lines.length ? lines[index + 1].startTime : null,
                        style: style,
                        sung: accent,
                        unsung: accent.withValues(alpha: 0.45),
                        align: align,
                      )
                    : Text(displayText,
                        textAlign: align, style: style.copyWith(color: accent.withValues(alpha: alpha))),
              ),
              if (subLine != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: SizedBox(
                    width: double.infinity,
                    child: Text(
                      subLine,
                      textAlign: align,
                      style: TextStyle(
                        fontSize: math.max(size * 0.52, 15),
                        height: 1.3,
                        fontWeight: FontWeight.w600,
                        color: accent.withValues(
                            alpha: isActive ? 0.72 : (alpha * 0.78).clamp(0.08, 0.6)),
                      ),
                    ),
                  ),
                ),
            ],
          );
          body = AnimatedScale(
            scale: isActive ? 1.03 : 0.94,
            alignment: FlowLyricsPrefs.alignment,
            duration: const Duration(milliseconds: 280),
            curve: Curves.easeOutCubic,
            child: body,
          );
          final sigma = (!blurOthers || isActive || activeIndex < 0)
              ? 0.0
              : math.min(dist, 4) * 2.0;
          // Baked: each line's blur is drawn once, not on every frame the
          // list moves (see BakedBlur).
          return BakedBlur(sigma: sigma, child: body);
        },
      ),
    );
  }

  /// User-configurable in Settings → Playback. Default 6 — a chorus or a couplet;
  /// the card is a fixed 9:16, so every extra line shrinks the type.
  int get _maxLines => ListeningPolicy.lyricShareMaxLines;

  /// "This line is what's playing right now": the sync offset is worked out
  /// from it in one tap (sync mode only). For podcasts (ad insertion shifts
  /// timing) and music lyrics whose timing is off against the stream.
  void _syncLineToNow(LyricLine line, int index) {
    final song = ref.read(playerProvider).currentSong;
    if (song == null) return;
    final isPodcast = song.albumTitle == 'Podcast';
    HapticService.medium();
    final pos = currentPositionProvider.value;
    final oldOffset = ref.read(podcastLyricsOffsetProvider);
    // Rendered time = original + oldOffset − 200ms advance; recover the
    // original, then pin it to the playhead.
    // The line's own time when it can be had: the shown one is clamped at
    // zero, so near the start it can't be worked back.
    final source = ref.read(lyricsProvider).valueOrNull?.lines;
    final original = (source != null &&
            index >= 0 &&
            index < source.length &&
            source[index].words == line.words)
        ? source[index].startTime
        : line.startTime - oldOffset + const Duration(milliseconds: 200);
    final newOffset = pos - original;
    ref.read(podcastLyricsOffsetProvider.notifier).state = newOffset;
    // Remembered for this song, so the next listen starts in sync.
    saveLyricOffsetForSong(song.id, newOffset);
    print('lyrics offset: ${newOffset.inMilliseconds}ms (synced '
        'to line $index at ${pos.inMilliseconds}ms)');
    setState(() => _isUserScrolling = false);
    AnimatedToast.show(context,
        text: isPodcast ? 'Transcript synced to this line' : 'Lyrics synced to this line',
        icon: Icons.my_location,
        color: ref.read(themeProvider));
  }

  void _exitSelection() {
    setState(() {
      _selecting = false;
      _selected.clear();
    });
  }

  void _toggleLine(int index) {
    HapticService.light();
    setState(() {
      if (_selected.contains(index)) {
        _selected.remove(index);
      } else {
        if (_selected.length >= _maxLines) {
          AnimatedToast.message('Up to $_maxLines lines');
          return;
        }
        _selected.add(index);
      }
    });
  }

  void _shareSelection() {
    final song = ref.read(playerProvider).currentSong;
    if (song == null || _selected.isEmpty) return;
    // Document order, whatever order they were tapped in — a quote that runs
    // backwards is never what was meant.
    final ordered = _selected.toList()..sort();
    final lines = ordered
        .where((i) => i >= 0 && i < widget.linesToDisplay.length)
        .map((i) => widget.linesToDisplay[i].words.trim())
        .where((w) => w.isNotEmpty)
        .toList();
    if (lines.isEmpty) return;
    HapticService.medium();
    showSharePostcardDialog(
      context,
      song,
      ref.read(themeProvider),
      kind: PostcardKind.lyrics,
      lyricLines: lines,
      // The rendition actually on screen. Auvy can show machine translations, and
      // a translated line shared as the songwriter's words misattributes them —
      // the recipient can't tell, so the card states it.
      lyricLanguage: ref.read(currentLyricsLanguageProvider),
    );
    _exitSelection();
  }

  @override
  Widget build(BuildContext context) {
    // The parent's synchronously-computed line, not the global provider — see
    // [SyncedLyricsList.activeIndex] for why the provider is unsafe on remount.
    // −1 while the song is still before its first line, so nothing is highlighted
    // and nothing is scrolled to during an intro.
    final activeIndex = widget.activeIndex;

    return Stack(
      children: [
        // Fading Gradient Mask
        _EdgeFade(
          color: widget.edgeColor,
          stopsFor: (double height) {
            // Lines are hidden under the floating controls (the quote button,
            // the Sync chip) and fade in below them, so no line is read through
            // a button. Never as far as the playing line, which rests at
            // [_anchor] of the height, and no band while selecting, when the
            // quote button is gone.
            final h = height > 0 ? height : 1.0;
            final band = _selecting
                ? 0.0
                : ((_controlInset + _controlExtent) / h).clamp(0.0, _anchor * 0.5).toDouble();
            final shown = (band + _edgeFade).clamp(band, _anchor * 0.9).toDouble();
            return [0.0, band, shown, 1 - _edgeFade, 1.0];
          },
          child: NotificationListener<ScrollNotification>(
            onNotification: (scrollInfo) {
              if (scrollInfo is UserScrollNotification) {
                if (scrollInfo.direction != ScrollDirection.idle) {
                  // Still dragging. Take the flag up and hold off any pending
                  // resume so the countdown starts from the LAST movement, not
                  // the first.
                  _holdAutoScroll();
                  if (!_isUserScrolling) {
                    setState(() {
                      _isUserScrolling = true;
                    });
                  }
                } else {
                  // `idle` means the scroll ended: start the timer to return to the playhead.
                  if (_isUserScrolling) _scheduleAutoScrollResume();
                }
              }
              return false;
            },
            child: ScrollablePositionedList.builder(
              // Keyed on the TEXT identity, not the list instance. Transcript
              // offset nudges emit a new list with identical words — the old
              // instance key recreated the whole scroll view and snapped it to
              // the top on every nudge. A different song/translation (different
              // words) still resets the view as before.
              key: ValueKey(widget.linesToDisplay.isEmpty
                  ? 'empty'
                  : '${widget.linesToDisplay.length}:${widget.linesToDisplay.first.words}:${widget.linesToDisplay.last.words}'),
              itemScrollController: _isc,
              // Born on the line that's playing right now (see initialScrollIndex) —
              // same anchor the auto-scroll uses.
              // −1 (pre-first-line) anchors at the TOP, which is where an intro
              // should sit. clamp handles it: max(0, …).
              initialScrollIndex: widget.activeIndex
                  .clamp(0, widget.linesToDisplay.isEmpty ? 0 : widget.linesToDisplay.length - 1),
              initialAlignment: _anchor,
              padding: EdgeInsets.symmetric(vertical: 250, horizontal: widget.flowStyle ? 0 : 24),
              itemCount: widget.linesToDisplay.length,
              itemBuilder: (context, index) {
                final isActive = index == activeIndex;
                final line = widget.linesToDisplay[index];

                // Romanisation (Settings → Lyrics)
                // Computed per VISIBLE line, which is cheap and also correct:
                // the toggles can change while the player is open, and a value
                // cached at load time would go stale. Lines are only rebuilt when
                // on screen (`ScrollablePositionedList` is lazy).
                final String original = line.words;
                // One romanisation decision for the whole song, not per line (see
                // ListeningPolicy.scriptsForLyric).
                final lyricScripts = _scriptsForCurrentLyric();
                final String romanized = lyricScripts.isEmpty
                    ? ''
                    // Via the policy helper, NOT the service directly: the
                    // service defaults its three system parameters, so a
                    // direct call here would quietly render Hepburn while the
                    // settings screen previewed Kunrei.
                    : ListeningPolicy.romanizeLine(original,
                        scripts: lyricScripts);
                // Only treat it as a romanisation if it actually CHANGED the line
                // — an all-Latin lyric would otherwise get a duplicate copy of
                // itself printed underneath.
                final bool hasRomanization =
                    romanized.isNotEmpty && romanized != original;
                final String displayText = (hasRomanization &&
                        ListeningPolicy.romanizeAsMain)
                    ? romanized
                    : original;
                // Shown under the line unless it IS the line.
                final String? subLine =
                    (hasRomanization && !ListeningPolicy.romanizeAsMain)
                        ? romanized
                        : null;

                final double targetBlur = isActive || _isUserScrolling ? 0.0 : 1.5;
                final bool isNearActive = (index - activeIndex).abs() <= 2; 

                return Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap: () {
                      // In selection mode a tap picks the line instead of
                      // seeking to it — sharing a quote shouldn't mean jumping
                      // the playhead around the song while you choose.
                      if (_selecting) {
                        _toggleLine(index);
                        return;
                      }
                      if (widget.syncMode) {
                        _syncLineToNow(line, index);
                        return;
                      }
                      HapticService.selection();
                      widget.onLineTapped(line.startTime);
                      setState(() {
                        _isUserScrolling = false;
                      });
                    },
                    // Hold a line to share it: the selection starts with that
                    // line picked, and more can be added by tapping.
                    onLongPress: () {
                      if (_selecting) return;
                      HapticService.medium();
                      _holdAutoScroll();
                      setState(() {
                        _selecting = true;
                        _selected
                          ..clear()
                          ..add(index);
                        _isUserScrolling = false;
                      });
                    },
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      padding: widget.flowStyle
                          ? const EdgeInsets.symmetric(vertical: 12, horizontal: 24)
                          : const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
                      // Selected lines get a tinted plate. Only drawn while
                      // selecting, so normal reading is unchanged.
                      decoration: _selecting && _selected.contains(index)
                          ? BoxDecoration(
                              color: ref
                                  .read(themeProvider)
                                  .withOpacity(0.18),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                  color: ref
                                      .read(themeProvider)
                                      .withOpacity(0.55)),
                            )
                          : null,
                      // Lines other than the one playing sit slightly smaller,
                      // growing from their own edge (after Flow's lyrics). A
                      // paint-time scale: the column's layout never changes, so
                      // the "one size for every line" rule below still holds.
                      child: widget.flowStyle
                          ? _flowBody(index, line, displayText, subLine, isActive, activeIndex)
                          : AnimatedScale(
                        scale: isActive ? 1.0 : 0.92,
                        alignment: ListeningPolicy.lyricsCentered
                            ? Alignment.center
                            : Alignment.centerLeft,
                        duration: const Duration(milliseconds: 300),
                        curve: Curves.easeOutCubic,
                      child: TweenAnimationBuilder<double>(
                        duration: const Duration(milliseconds: 300),
                        curve: Curves.easeOutCubic,
                        tween: Tween<double>(end: targetBlur),
                        builder: (context, blur, child) {
                          final text = AnimatedDefaultTextStyle(
                            duration: const Duration(milliseconds: 300),
                            curve: Curves.easeOutCubic,
                            style: TextStyle(
                              color: isActive
                                  ? Colors.white
                                  : Colors.white.withOpacity(isNearActive ? 0.65 : 0.35),
                              // Scaled by the Settings → Lyrics size control, but
                              // still ONE size for active and inactive lines: the
                              // original note holds — animating the font size per
                              // line makes the whole column re-lay-out on every
                              // beat, which is the morphing jump. Emphasis comes
                              // from weight, colour and blur instead.
                              fontSize: AuvyTokens.font3xl * ListeningPolicy.lyricTextScale,
                              // One weight for every line, and no shadow: the active
                              // line stands out by brightness alone. A heavier weight
                              // (w800 over w600) with a 12 px shadow read as bloated,
                              // and the type visibly changed as each line came on.
                              fontWeight: FontWeight.w700,
                              height: 1.4, // Keeping height constant is vital for stability
                            ),
                            child: subLine == null
                                ? (isActive && line.hasWordTiming &&
                                        displayText == original
                                    // `displayText == original` is a correctness guard: word timings index the
                                    // original words, so a romanised or transformed line would highlight the wrong
                                    // syllables. Those lines keep line-level highlighting.
                                    ? _KaraokeLine(
                                        line: line,
                                        centered:
                                            ListeningPolicy.lyricsCentered)
                                    : Text(displayText,
                                        textAlign: ListeningPolicy.lyricsCentered
                                            ? TextAlign.center
                                            : TextAlign.left))
                                : Column(
                                    crossAxisAlignment:
                                        ListeningPolicy.lyricsCentered
                                            ? CrossAxisAlignment.center
                                            : CrossAxisAlignment.start,
                                    children: [
                                      Text(displayText,
                                          textAlign:
                                              ListeningPolicy.lyricsCentered
                                                  ? TextAlign.center
                                                  : TextAlign.left),
                                      const SizedBox(height: 2),
                                      // Quieter and smaller — a pronunciation aid
                                      // under the line, not a second lyric
                                      // competing with it. Inherits nothing from
                                      // the AnimatedDefaultTextStyle above, so it
                                      // stays put while the active line animates.
                                      Text(
                                        subLine,
                                        textAlign:
                                            ListeningPolicy.lyricsCentered
                                                ? TextAlign.center
                                                : TextAlign.left,
                                        style: TextStyle(
                                          color: Colors.white.withOpacity(
                                              isActive ? 0.62 : 0.28),
                                          fontSize:
                                              15 * ListeningPolicy.lyricTextScale,
                                          fontWeight: FontWeight.w500,
                                          height: 1.3,
                                        ),
                                      ),
                                    ],
                                  ),
                          );
                          // Baked: drawn once per blur level, not on every
                          // frame the lyrics scroll (see BakedBlur).
                          return BakedBlur(sigma: blur, child: text);
                        },
                      ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),

        // "Back to the playhead": a small outlined chip in the top-right corner, so it
        // doesn't cover the lyrics. Hidden while selecting, when taps pick lines.
        if (_isUserScrolling && !_selecting)
          Positioned(
            // Flow's re-sync button sits at the bottom right; the chip at the top.
            top: widget.flowStyle ? null : _controlInset,
            bottom: widget.flowStyle ? 16 : null,
            right: widget.flowStyle ? 16 : _controlInset,
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0.0, end: 1.0),
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              builder: (context, val, child) => Opacity(
                opacity: val.clamp(0.0, 1.0),
                child: Transform.translate(
                    offset: Offset(0, -6 * (1 - val)), child: child),
              ),
              child: _GhostChip(
                icon: widget.flowStyle ? Icons.sync_rounded : Icons.my_location_rounded,
                label: 'Sync',
                round: widget.flowStyle,
                accent: widget.flowStyle ? (widget.accent ?? Colors.white) : ref.read(themeProvider),
                onTap: () {
                  HapticService.light();
                  setState(() {
                    _isUserScrolling = false;
                  });
                  // clamp: activeIndex is −1 before the first line, and
                  // scrollTo(-1) throws. Recentring during an intro means line
                  // one.
                  if (_isc.isAttached && widget.linesToDisplay.isNotEmpty) {
                    _isc.scrollTo(
                      index: activeIndex.clamp(
                          0, widget.linesToDisplay.length - 1),
                      alignment: _anchor,
                      duration: const Duration(milliseconds: 400),
                      curve: Curves.easeInOut,
                    );
                  }
                },
              ),
            ),
          ),

        // Enter selection: top-left, so it never swaps places with the Sync chip. Stays
        // visible while scrolling, which is how people find the line to quote.
        if (!_selecting && !widget.flowStyle)
          Positioned(
            top: _controlInset,
            left: _controlInset,
            child: _GlassIconButton(
              icon: Icons.format_quote_rounded,
              tooltip: 'Share lyrics',
              onTap: () {
                HapticService.light();
                _holdAutoScroll();
                setState(() {
                  _selecting = true;
                  _selected.clear();
                });
              },
            ),
          ),

        // Selection action bar
        if (_selecting)
          Positioned(
            left: 12,
            right: 12,
            bottom: 12,
            child: _SelectionBar(
              count: _selected.length,
              max: _maxLines,
              accent: ref.read(themeProvider),
              onCancel: _exitSelection,
              onShare: _selected.isEmpty ? null : _shareSelection,
            ),
          ),
      ],
    );
  }
}

/// Compact outlined chip: accent as a border and glyph, not a fill.
///
/// Sized to sit level with [_GlassIconButton] on the opposite corner so the two
/// read as a matched pair rather than one button and one interruption.
class _GhostChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color accent;
  final VoidCallback onTap;

  /// Flow's re-sync button: a round dark button with the icon in the accent.
  final bool round;

  const _GhostChip({
    required this.icon,
    required this.label,
    required this.accent,
    required this.onTap,
    this.round = false,
  });

  @override
  Widget build(BuildContext context) {
    if (round) {
      return Semantics(
        label: 'Back to the line being sung',
        button: true,
        child: Material(
          color: Colors.black.withValues(alpha: 0.42),
          borderRadius: BorderRadius.circular(28),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: SizedBox(width: 56, height: 56, child: Icon(icon, color: accent)),
          ),
        ),
      );
    }
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        height: _SyncedLyricsListState._controlExtent,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.35),
          borderRadius: BorderRadius.circular(_SyncedLyricsListState._controlExtent / 2),
          border: Border.all(color: accent.withValues(alpha: 0.55)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: accent),
            const SizedBox(width: 6),
            Text(label, style: AuvyTokens.rowMeta.copyWith(color: accent, fontWeight: FontWeight.w500)),
          ],
        ),
      ),
    );
  }
}

/// Small translucent circular button. Plain container fill rather than a
/// BackdropFilter: this sits over scrolling lyrics, and a real blur here would
/// force a saveLayer on every frame of that scroll.
class _GlassIconButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  const _GlassIconButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Container(
          width: _SyncedLyricsListState._controlExtent,
          height: _SyncedLyricsListState._controlExtent,
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.35),
            shape: BoxShape.circle,
            border: Border.all(color: AuvyTokens.hairline),
          ),
          child: Icon(icon, color: Colors.white.withOpacity(0.85), size: 20),
        ),
      ),
    );
  }
}

/// The bar shown while picking lines: how many are chosen, cancel, share.
///
/// States the LIMIT up front rather than only complaining when it's hit — being
/// told "up to 6" after tapping a seventh line is a worse experience than
/// knowing the budget while choosing.
class _SelectionBar extends StatelessWidget {
  final int count;
  final int max;
  final Color accent;
  final VoidCallback onCancel;
  final VoidCallback? onShare;

  const _SelectionBar({
    required this.count,
    required this.max,
    required this.accent,
    required this.onCancel,
    required this.onShare,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 10, 10),
      decoration: BoxDecoration(
        color: const Color(0xFF15151A).withOpacity(0.96),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white.withOpacity(0.08)),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withOpacity(0.4),
              blurRadius: 20,
              offset: const Offset(0, 8)),
        ],
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              count == 0
                  ? 'Tap lines to share · up to $max'
                  : '$count of $max selected',
              style: TextStyle(
                color: count == 0 ? Colors.white.withOpacity(0.78) : Colors.white,
                fontSize: AuvyTokens.fontSm,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          GestureDetector(
            onTap: onCancel,
            behavior: HitTestBehavior.opaque,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Text('Cancel',
                  style: TextStyle(
                      color: Colors.white.withOpacity(0.78),
                      fontSize: AuvyTokens.fontSm,
                      fontWeight: FontWeight.w700)),
            ),
          ),
          Opacity(
            opacity: onShare == null ? 0.35 : 1,
            child: GestureDetector(
              onTap: onShare,
              behavior: HitTestBehavior.opaque,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                decoration: BoxDecoration(
                  color: accent,
                  borderRadius: BorderRadius.circular(13),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.ios_share_rounded,
                        size: 15, color: Colors.black),
                    SizedBox(width: 8),
                    Text('Share',
                        style: TextStyle(
                            color: Colors.black,
                            fontSize: AuvyTokens.fontSm,
                            fontWeight: FontWeight.w800)),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
/// The active line, highlighted word by word. Only built for a line with real
/// `<mm:ss.xx>` word timings (see [LyricLine.timedWords]) whose displayed text is
/// the original words; the call site checks both.
///
/// Its own widget because word highlighting needs the live position, which ticks
/// several times a second. `SyncedLyricsList` doesn't take the position as a prop
/// (that would rebuild the whole column and re-romanise every line each tick);
/// listening to `currentPositionProvider` (a ValueNotifier) here limits rebuilds to
/// the line being sung.
class _KaraokeLine extends StatelessWidget {
  final LyricLine line;
  final bool centered;
  const _KaraokeLine({required this.line, required this.centered});

  @override
  Widget build(BuildContext context) {
    final words = line.timedWords!;
    // Inherits size/weight/shadow from the AnimatedDefaultTextStyle above, so the
    // karaoke line and a plain active line are typographically identical — only
    // the per-word colour differs. Anything else would make the highlight look
    // like a different font appearing mid-song.
    final base = DefaultTextStyle.of(context).style;

    return ValueListenableBuilder<Duration>(
      valueListenable: currentPositionProvider,
      builder: (context, pos, _) {
        return Text.rich(
          TextSpan(
            children: [
              for (int i = 0; i < words.length; i++)
                TextSpan(
                  text: words[i].text,
                  style: base.copyWith(
                    // A word is "sung" once its own timestamp has passed. The
                    // NEXT word's timestamp is what ends it, so the last word
                    // stays lit until the line changes, which is correct: it is
                    // still being held.
                    color: pos >= words[i].start
                        ? Colors.white
                        // Not fully hidden: an unsung word has to stay readable
                        // so you can see what is coming. Karaoke that blanks the
                        // rest of the line is useless for reading ahead.
                        : Colors.white.withOpacity(0.42),
                  ),
                ),
            ],
          ),
          textAlign: centered ? TextAlign.center : TextAlign.left,
        );
      },
    );
  }
}

/// The lyrics' edge fade: hidden at the top, shown in the middle, fading out
/// at the bottom, at the five [stopsFor] stops. Over a solid [color] it is that
/// colour drawn over the lines (one gradient); otherwise a mask, which renders
/// the list offscreen on every frame it moves.
class _EdgeFade extends StatelessWidget {
  const _EdgeFade({required this.color, required this.stopsFor, required this.child});
  final Color? color;
  final List<double> Function(double height) stopsFor;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = color;
    if (c == null) {
      return ShaderMask(
        shaderCallback: (rect) => LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: const [
            Colors.transparent,
            Colors.transparent,
            Colors.black,
            Colors.black,
            Colors.transparent,
          ],
          stops: stopsFor(rect.height),
        ).createShader(rect),
        blendMode: BlendMode.dstIn,
        child: child,
      );
    }
    final clear = c.withValues(alpha: 0);
    return LayoutBuilder(
      builder: (context, box) => Stack(
        children: [
          child,
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [c, c, clear, clear, c],
                    stops: stopsFor(box.maxHeight),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
