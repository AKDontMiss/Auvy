part of 'stats_page.dart';

// THE RECAP STORY: Flow's recap as a story that plays itself, built from the
// period Stats is showing. Each page runs for a few seconds; holding the
// screen pauses it, a tap on the left third goes back and anywhere else goes
// on, and a swipe skips. Every page has its own tone and two large shapes
// that turn and morph behind it while it plays. It ends on a poster that can
// be shared as an image. Pages exist only when the period has the data.

/// The colours one page is painted in.
class _StoryTint {
  final Color container, onContainer, accent, raised;
  const _StoryTint(this.container, this.onContainer, this.accent, this.raised);
}

enum _StoryKind { intro, topArtist, onRepeat, songs, clock, streak, afterDark, newToYou, spoken, summary }

/// What the story needs beyond Stats' own figures, worked out once from the
/// play ledger for the period: plays per day, the longest run of days in a
/// row, and the artist played most out of proportion late at night.
class _StoryFacts {
  final Map<DateTime, int> perDay;
  final int longestStreak;
  final DateTime? busiestDay;
  final int busiestPlays;
  final String nightArtist;
  final int nightPlays;
  const _StoryFacts(this.perDay, this.longestStreak, this.busiestDay, this.busiestPlays,
      this.nightArtist, this.nightPlays);

  static _StoryFacts of(
    IntelligenceState intel,
    DateTime? from,
    DateTime? to, {
    int source = 0,
  }) {
    final perDay = <DateTime, int>{};
    final artistAll = <String, int>{};
    final artistNight = <String, int>{};
    intel.playHistory.forEach((id, stamps) {
      final song = intel.trackMetadata[id];
      if (!_StatsPageState._matchesSource(song, source)) return;
      final isMusic = _StatsPageState._isMusicTrack(song);
      for (final raw in stamps) {
        var ts = raw;
        if (ts <= 0) continue;
        if (ts < 10000000000) ts *= 1000;
        final d = DateTime.fromMillisecondsSinceEpoch(ts);
        if (from != null && d.isBefore(from)) continue;
        if (to != null && !d.isBefore(to)) continue;
        final day = DateTime(d.year, d.month, d.day);
        perDay[day] = (perDay[day] ?? 0) + 1;
        if (!isMusic || song == null) continue;
        for (final a in ContentMenus.splitArtists(song.artist).toSet()) {
          artistAll[a] = (artistAll[a] ?? 0) + 1;
          if (d.hour < 5) artistNight[a] = (artistNight[a] ?? 0) + 1;
        }
      }
    });
    // Longest run of consecutive days with a play.
    final days = perDay.keys.toList()..sort();
    var longest = 0, run = 0;
    DateTime? prev;
    for (final d in days) {
      run = (prev != null && d.difference(prev).inHours.round() <= 26 && d.day != prev.day &&
              DateTime(prev.year, prev.month, prev.day + 1) == d)
          ? run + 1
          : 1;
      if (run > longest) longest = run;
      prev = d;
    }
    DateTime? busiest;
    var busiestPlays = 0;
    perDay.forEach((d, n) {
      if (n > busiestPlays) {
        busiestPlays = n;
        busiest = d;
      }
    });
    // The night artist: at least three plays between midnight and five, and
    // the largest share of their plays falling then. Nothing when the night
    // holds too little to say anything.
    var nightTotal = 0;
    artistNight.forEach((_, n) => nightTotal += n);
    var bestName = '';
    var bestLift = 0.0;
    var bestPlays = 0;
    if (nightTotal >= 5) {
      artistNight.forEach((a, n) {
        if (n < 3) return;
        final lift = n / (artistAll[a] ?? n);
        if (lift > bestLift || (lift == bestLift && n > bestPlays)) {
          bestLift = lift;
          bestName = a;
          bestPlays = n;
        }
      });
    }
    return _StoryFacts(perDay, longest, busiest, busiestPlays, bestName, bestPlays);
  }
}

class _RecapStory extends ConsumerStatefulWidget {
  const _RecapStory({
    required this.data,
    required this.periodLabel,
    required this.from,
    required this.to,
    required this.month,
    this.source = 0,
  });

  final _StatsData data;

  /// "November 2026" for a month, "2026" for a year.
  final String periodLabel;
  final DateTime? from, to;

  /// The month shown, for its calendar; null for a year.
  final DateTime? month;
  final int source;

  @override
  ConsumerState<_RecapStory> createState() => _RecapStoryState();
}

class _RecapStoryState extends ConsumerState<_RecapStory>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  static const _pageMs = 6500;

  late final PageController _pager = PageController();

  /// The page's clock, 0 to 1 across the page on screen. Every animation on
  /// the page reads it, so a paused story draws nothing new.
  late final AnimationController _clock =
      AnimationController(vsync: this, duration: const Duration(milliseconds: _pageMs))
        ..addStatusListener(_onClockStatus);

  /// A one-shot entrance for the page's contents as it lands.
  late final AnimationController _pop =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 900));

  final GlobalKey _posterKey = GlobalKey();
  late final _StoryFacts _facts;
  late final List<_StoryKind> _pages;
  int _page = 0;
  bool _held = false;
  bool _pausedByUser = false;
  bool _dragging = false;
  bool _appActive = true;
  bool _sharing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _facts = _StoryFacts.of(
        ref.read(intelligenceProvider), widget.from, widget.to,
        source: widget.source);
    final d = widget.data;
    final music = widget.source != 2;
    final spoken = widget.source != 1;
    _pages = [
      _StoryKind.intro,
      if (music && d.topArtists.isNotEmpty) _StoryKind.topArtist,
      if (music && d.topTracks.isNotEmpty && d.topTracks.first.plays >= 2) _StoryKind.onRepeat,
      if (music && d.topTracks.length >= 2) _StoryKind.songs,
      if (d.hourly.any((h) => h > 0)) _StoryKind.clock,
      if (_facts.longestStreak >= 2) _StoryKind.streak,
      if (music && _facts.nightArtist.isNotEmpty) _StoryKind.afterDark,
      if (music && (d.newArtists > 0 || d.newTracks > 0)) _StoryKind.newToYou,
      if (spoken && (d.podcasts.isNotEmpty || d.radio.isNotEmpty)) _StoryKind.spoken,
      _StoryKind.summary,
    ];
    _pop.forward();
    _sync();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _clock.dispose();
    _pop.dispose();
    _pager.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appActive = state == AppLifecycleState.resumed;
    _sync();
  }

  bool get _running => _appActive && !_held && !_pausedByUser && !_dragging;

  /// Runs the clock from where it is, or holds it.
  void _sync() {
    if (_running) {
      if (!_clock.isAnimating && _clock.value < 1) _clock.forward();
    } else if (_clock.isAnimating) {
      _clock.stop();
    }
  }

  void _onClockStatus(AnimationStatus s) {
    // The last page waits rather than closing.
    if (s == AnimationStatus.completed && _page < _pages.length - 1) _step(1);
  }

  void _step(int delta) {
    final to = (_page + delta).clamp(0, _pages.length - 1);
    if (to == _page) {
      // Back on the first page starts it over.
      if (delta < 0) {
        _clock.value = 0;
        _sync();
      }
      return;
    }
    _pager.animateToPage(to, duration: const Duration(milliseconds: 450), curve: Curves.easeOutCubic);
  }

  void _onPage(int i) {
    setState(() => _page = i);
    _clock.value = 0;
    _pop.forward(from: 0);
    _sync();
  }

  /// The page's clock as its shapes see it: running on the page on screen,
  /// full once passed, empty ahead.
  double _pageClock(int index) => index == _page ? _clock.value : (index < _page ? 1 : 0);

  List<_StoryTint> _tints(ColorScheme s) => [
        _StoryTint(s.primaryContainer, s.onPrimaryContainer, s.primary, s.surfaceContainerHighest),
        _StoryTint(s.tertiaryContainer, s.onTertiaryContainer, s.tertiary, s.surfaceContainerHighest),
        _StoryTint(s.secondaryContainer, s.onSecondaryContainer, s.secondary, s.surfaceContainerHighest),
        _StoryTint(s.surfaceContainerHigh, s.onSurface, s.primary, s.surfaceContainerHighest),
      ];

  Future<void> _share() async {
    if (_sharing) return;
    setState(() => _sharing = true);
    HapticService.medium();
    try {
      final boundary = _posterKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) return;
      final image = await boundary.toImage(pixelRatio: 3.0);
      final ByteData? bytes;
      try {
        bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      } finally {
        image.dispose();
      }
      if (bytes == null) return;
      final dir = await getTemporaryDirectory();
      try {
        await for (final f in dir.list(followLinks: false)) {
          if (f is File && f.path.contains('auvy_recap_')) {
            try { await f.delete(); } catch (_) {}
          }
        }
      } catch (_) {}
      final file = File('${dir.path}/auvy_recap_${DateTime.now().millisecondsSinceEpoch}.png');
      await file.writeAsBytes(bytes.buffer.asUint8List());
      if (!mounted) return;
      final kindNoun = widget.source == 1
          ? 'of music'
          : (widget.source == 2 ? 'of podcasts & radio' : 'of listening');
      await SharePlus.instance.share(ShareParams(
        files: [XFile(file.path, mimeType: 'image/png')],
        text: 'My ${widget.periodLabel} on Auvy: '
            '${_StatsPageState._formatListeningTime(widget.data.totalMinutes)} $kindNoun',
        sharePositionOrigin: shareOriginOf(context),
      ));
    } catch (_) {
      AnimatedToast.message("Couldn't share the recap");
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  void _playTopSongs() {
    final songs = [for (final t in widget.data.topTracks.take(5)) t.source];
    if (songs.isEmpty) return;
    HapticService.medium();
    ref.read(playerProvider.notifier).playSong(songs.first,
        newQueue: songs, index: 0, source: 'Recap', locationName: 'Your top songs');
    Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = AccentTones.of(ref.watch(themeProvider)).scheme;
    final roles = _tints(scheme);
    _StoryTint tintAt(int i) => roles[i % roles.length];
    final tint = tintAt(_page);
    final last = _page == _pages.length - 1;
    final pad = MediaQuery.paddingOf(context);

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowRight): () => _step(1),
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _step(-1),
        const SingleActivator(LogicalKeyboardKey.space): () {
          setState(() => _pausedByUser = !_pausedByUser);
          _sync();
        },
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).maybePop(),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: Colors.black,
      body: Stack(
        children: [
          NotificationListener<ScrollNotification>(
            onNotification: (n) {
              if (n is ScrollStartNotification && n.dragDetails != null) {
                _dragging = true;
                _sync();
              } else if (n is ScrollEndNotification && _dragging) {
                _dragging = false;
                _sync();
              }
              return false;
            },
            child: PageView.builder(
              controller: _pager,
              itemCount: _pages.length,
              onPageChanged: _onPage,
              itemBuilder: (context, i) {
                final t = tintAt(i);
                return Listener(
                  // Holding the page pauses it.
                  onPointerDown: (_) {
                    _held = true;
                    _sync();
                  },
                  onPointerUp: (_) {
                    _held = false;
                    _sync();
                  },
                  onPointerCancel: (_) {
                    _held = false;
                    _sync();
                  },
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapUp: (e) {
                      final w = MediaQuery.sizeOf(context).width;
                      _step(e.localPosition.dx < w * 0.3 ? -1 : 1);
                    },
                    child: CustomPaint(
                      painter: _StoryBackdrop(t.container, t.onContainer, i, () => _pageClock(i), _clock),
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(20, pad.top + 72, 20, pad.bottom + 88),
                        child: DefaultTextStyle(
                          style: TextStyle(color: t.onContainer),
                          child: IconTheme(
                            data: IconThemeData(color: t.onContainer),
                            child: Center(
                              child: _pages[i] == _StoryKind.summary
                                  ? FittedBox(
                                      child: RepaintBoundary(
                                        key: _posterKey,
                                        child: _poster(t),
                                      ),
                                    )
                                  : SingleChildScrollView(
                                      child: ConstrainedBox(
                                        constraints: const BoxConstraints(maxWidth: 560),
                                        child: _content(_pages[i], t, i == _page),
                                      ),
                                    ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          // The progress segments and the close button, in the page's ink.
          Positioned(
            left: 20,
            right: 8,
            top: pad.top + 12,
            child: TweenAnimationBuilder<Color?>(
              tween: ColorTween(end: tint.onContainer),
              duration: const Duration(milliseconds: 300),
              builder: (context, chrome, _) {
                final c = chrome ?? tint.onContainer;
                return Row(
                  children: [
                    Expanded(
                      child: AnimatedBuilder(
                        animation: _clock,
                        builder: (context, _) => Row(
                          children: [
                            for (var i = 0; i < _pages.length; i++) ...[
                              if (i > 0) const SizedBox(width: 4),
                              Expanded(
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(2),
                                  child: SizedBox(
                                    height: 4,
                                    child: Stack(children: [
                                      Positioned.fill(child: ColoredBox(color: c.withValues(alpha: 0.3))),
                                      FractionallySizedBox(
                                        widthFactor: _pageClock(i).clamp(0.0, 1.0),
                                        child: ColoredBox(color: c),
                                      ),
                                    ]),
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      icon: Icon(Icons.close_rounded, color: c),
                      onPressed: () => Navigator.of(context).maybePop(),
                    ),
                  ],
                );
              },
            ),
          ),
          // Pause, and on the last page what to do with it.
          Positioned(
            left: 20,
            right: 20,
            bottom: pad.bottom + 20,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (last && widget.data.topTracks.isNotEmpty) ...[
                  _pill(
                    icon: Icons.play_arrow_rounded,
                    label: 'Top songs',
                    bg: tint.raised,
                    fg: tint.onContainer,
                    onTap: _playTopSongs,
                  ),
                  const SizedBox(width: 12),
                ],
                Semantics(
                  button: true,
                  label: _pausedByUser ? 'Play story' : 'Pause story',
                  child: Material(
                  color: scheme.secondaryContainer,
                  shape: const CircleBorder(),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () {
                      HapticService.selection();
                      setState(() => _pausedByUser = !_pausedByUser);
                      _sync();
                    },
                    child: SizedBox.square(
                      dimension: 48,
                      child: Icon(_pausedByUser ? Icons.play_arrow_rounded : Icons.pause_rounded,
                          color: scheme.onSecondaryContainer),
                    ),
                  ),
                ),
                ),
                if (last) ...[
                  const SizedBox(width: 12),
                  _pill(
                    icon: Icons.share_outlined,
                    label: 'Share',
                    bg: tint.accent,
                    fg: tint.container,
                    busy: _sharing,
                    onTap: _share,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    ),
    ),
    );
  }

  Widget _pill({
    required IconData icon,
    required String label,
    required Color bg,
    required Color fg,
    required VoidCallback onTap,
    bool busy = false,
  }) {
    return Material(
      color: bg,
      shape: const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: busy ? null : onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 13),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              busy
                  ? SizedBox.square(
                      dimension: 18, child: CircularProgressIndicator(strokeWidth: 2, color: fg))
                  : Icon(icon, color: fg, size: 20),
              const SizedBox(width: 8),
              Text(label, style: TextStyle(color: fg, fontSize: 14, fontWeight: FontWeight.w600)),
            ],
          ),
        ),
      ),
    );
  }

  // ── Page contents ──────────────────────────────────────────────────────────

  /// An element landing on the page: it grows and fades in, [order] a beat
  /// after the one before.
  Widget _popIn(int order, Widget child, {bool active = true}) {
    if (!active) return child;
    final start = (order * 0.09).clamp(0.0, 0.6);
    // drive() rather than CurvedAnimation: each build made two new
    // CurvedAnimations on _pop, each adding a status listener never removed.
    final fade = _pop.drive(CurveTween(
        curve: Interval(start, (start + 0.3).clamp(0.0, 1.0), curve: Curves.easeOut)));
    final scale = _pop.drive(Tween(begin: 0.82, end: 1.0).chain(CurveTween(
        curve: Interval(start, (start + 0.55).clamp(0.0, 1.0), curve: Curves.easeOutBack))));
    return FadeTransition(
      opacity: fade,
      child: ScaleTransition(scale: scale, child: child),
    );
  }

  /// A number that counts up as its page lands.
  Widget _countUp(int target, String Function(int) format, TextStyle style, bool active) {
    if (!active) return Text(format(target), style: style, textAlign: TextAlign.center);
    return AnimatedBuilder(
      animation: _pop,
      builder: (_, _) => Text(
        format((target * Curves.easeOutCubic.transform(_pop.value)).round()),
        style: style,
        textAlign: TextAlign.center,
      ),
    );
  }

  Widget _eyebrow(String text, _StoryTint t) => Text(text,
      textAlign: TextAlign.center,
      style: TextStyle(color: t.accent, fontSize: 16, fontWeight: FontWeight.w600));

  TextStyle _heroStyle(_StoryTint t) => TextStyle(
      color: t.onContainer,
      fontSize: 57,
      fontWeight: FontWeight.w900,
      height: 1.05,
      fontFeatures: const [FontFeature.tabularFigures()]);

  Widget _headline(String text, _StoryTint t) => Text(text,
      textAlign: TextAlign.center,
      maxLines: 3,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(color: t.onContainer, fontSize: 36, fontWeight: FontWeight.w700, height: 1.12));

  Widget _body(String text, _StoryTint t) => Text(text,
      textAlign: TextAlign.center,
      style: TextStyle(color: t.onContainer, fontSize: 16, height: 1.4));

  Widget _statPill(String value, String label, _StoryTint t) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
        decoration: BoxDecoration(color: t.raised, borderRadius: BorderRadius.circular(28)),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(value,
                style: TextStyle(color: t.onContainer, fontSize: 24, fontWeight: FontWeight.w700)),
            Text(label, style: TextStyle(color: t.onContainer, fontSize: 12, fontWeight: FontWeight.w500)),
          ],
        ),
      );

  Widget _gap() => const SizedBox(height: 20);

  Widget _content(_StoryKind kind, _StoryTint t, bool active) {
    final d = widget.data;
    final time = _StatsPageState._formatListeningTime;
    List<Widget> children;
    switch (kind) {
      case _StoryKind.intro:
        children = [
          _popIn(0, _eyebrow('Your ${widget.periodLabel} on Auvy', t), active: active),
          _gap(),
          _countUp(d.totalMinutes, time, _heroStyle(t), active),
          const SizedBox(height: 6),
          // Said, not implied: Auvy counts plays, not listened time.
          Text('Estimated from your plays and their lengths',
              textAlign: TextAlign.center,
              style: TextStyle(color: t.onContainer.withValues(alpha: 0.7), fontSize: 12)),
          _gap(),
          _body('Across ${d.activeDays} ${d.activeDays == 1 ? 'day' : 'days'} of listening', t),
          _gap(),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 10,
            runSpacing: 10,
            children: [
              _popIn(1, _statPill('${d.totalPlays}', 'Plays', t), active: active),
              _popIn(2, _statPill('${d.uniqueArtists}', 'Artists', t), active: active),
              _popIn(3, _statPill('${_facts.longestStreak}', 'Day streak', t), active: active),
            ],
          ),
          if (ListeningPolicy.historyPaused) ...[
            _gap(),
            _body('Listening history is paused, so plays made while it is off are not here.', t),
          ],
        ];
      case _StoryKind.topArtist:
        final a = d.topArtists.first;
        final share = d.totalPlays > 0 ? (a.plays * 100 / d.totalPlays).round().clamp(0, 100) : 0;
        final rest = d.topArtists.skip(1).take(4).toList();
        children = [
          _popIn(0, _StoryPortrait(name: a.title, size: 176, accent: t.accent, shape: ExpressiveShape.cookie12),
              active: active),
          _gap(),
          _eyebrow('Your top artist', t),
          _gap(),
          _headline(a.title, t),
          _gap(),
          _body('${a.plays} ${a.plays == 1 ? 'play' : 'plays'}, $share% of everything you played', t),
          if (rest.isNotEmpty) ...[
            _gap(),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final (i, r) in rest.indexed)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 5),
                    child: SizedBox(
                      width: 72,
                      child: _popIn(
                          i + 2,
                          Column(children: [
                            _StoryPortrait(name: r.title, size: 56, accent: t.accent, shape: ExpressiveShape.cookie9),
                            const SizedBox(height: 4),
                            Text(r.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
                                style: TextStyle(color: t.onContainer, fontSize: 11, fontWeight: FontWeight.w500)),
                          ]),
                          active: active),
                    ),
                  ),
              ],
            ),
          ],
        ];
      case _StoryKind.onRepeat:
        final top = d.topTracks.first;
        children = [
          _popIn(
              0,
              SizedBox(
                width: 260,
                height: 260,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(ListeningPolicy.roundArtwork(28)),
                      child: AuvyImage(path: top.image, width: 260, height: 260, fit: BoxFit.cover),
                    ),
                    Positioned(
                      right: -10,
                      top: -10,
                      child: _popIn(
                          3,
                          ExpressiveShapeBox(
                            shape: ExpressiveShape.softBurst,
                            size: 88,
                            color: t.accent,
                            child: Text('×${top.plays}',
                                style: TextStyle(
                                    color: t.container, fontSize: 24, fontWeight: FontWeight.w900)),
                          ),
                          active: active),
                    ),
                  ],
                ),
              ),
              active: active),
          _gap(),
          _eyebrow('On repeat', t),
          _gap(),
          _headline(top.title, t),
          if (top.subtitle.isNotEmpty) ...[_gap(), _body(top.subtitle, t)],
        ];
      case _StoryKind.songs:
        children = [
          _eyebrow('Your top songs', t),
          _gap(),
          for (final (i, s) in d.topTracks.take(5).indexed)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: _popIn(
                  i,
                  _rankRow(i + 1, s.image, s.title, s.subtitle,
                      '${s.plays} ${s.plays == 1 ? 'play' : 'plays'}', t),
                  active: active),
            ),
        ];
      case _StoryKind.clock:
        var peak = 0;
        for (var h = 1; h < 24; h++) {
          if (d.hourly[h] > d.hourly[peak]) peak = h;
        }
        final (title, line) = peak < 5
            ? ('Night owl', 'Most of your listening came after midnight.')
            : peak < 10
                ? ('Early riser', 'Your mornings had a soundtrack.')
                : peak < 17
                    ? ('Daytime listener', 'Music kept you company through the day.')
                    : ('Evening listener', 'Your evenings were the loudest part of the day.');
        children = [
          _eyebrow('Your listening clock', t),
          _gap(),
          _headline(title, t),
          _gap(),
          _body('$line Your busiest hour was ${_StatsPageState._hourLabel(peak)}.', t),
          _gap(),
          _hourBars(d.hourly, t, active),
        ];
      case _StoryKind.streak:
        final busy = _facts.busiestDay;
        children = [
          _eyebrow('Your longest streak', t),
          _gap(),
          _countUp(_facts.longestStreak, (n) => '$n ${n == 1 ? 'day' : 'days'}', _heroStyle(t), active),
          _gap(),
          if (busy != null)
            _body(
                'Your busiest day was ${_StatsPageState._formatDay(busy)}, with ${_facts.busiestPlays} plays.',
                t),
          if (widget.month != null) ...[_gap(), _calendar(widget.month!, t)],
        ];
      case _StoryKind.afterDark:
        children = [
          _popIn(0, _StoryPortrait(name: _facts.nightArtist, size: 176, accent: t.accent, shape: ExpressiveShape.flower),
              active: active),
          _gap(),
          _eyebrow('After dark', t),
          _gap(),
          _headline(_facts.nightArtist, t),
          _gap(),
          _body(
              'Your artist for the small hours: ${_facts.nightPlays} plays between midnight and five, '
              'more of theirs than anyone else\'s.',
              t),
        ];
      case _StoryKind.newToYou:
        children = [
          _eyebrow('New to you', t),
          _gap(),
          if (d.newArtists > 0)
            _popIn(0, _headline('${d.newArtists} new ${d.newArtists == 1 ? 'artist' : 'artists'}', t),
                active: active),
          if (d.newArtists > 0 && d.newTracks > 0) const SizedBox(height: 10),
          if (d.newTracks > 0)
            _popIn(1, _headline('${d.newTracks} new ${d.newTracks == 1 ? 'song' : 'songs'}', t), active: active),
          _gap(),
          _body('Heard for the first time in ${widget.periodLabel}.', t),
        ];
      case _StoryKind.spoken:
        final items = [
          for (final p in d.podcasts.take(3)) (p, '${p.plays} ${p.plays == 1 ? 'episode' : 'episodes'}'),
          for (final r in d.radio.take(3 - d.podcasts.take(3).length))
            (r, '${r.plays} ${r.plays == 1 ? 'session' : 'sessions'}'),
        ];
        children = [
          _eyebrow('Beyond music', t),
          _gap(),
          for (final (i, (item, label)) in items.indexed)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: _popIn(i, _rankRow(i + 1, item.image, item.title, item.subtitle, label, t), active: active),
            ),
        ];
      case _StoryKind.summary:
        children = const [];
    }
    return Column(mainAxisSize: MainAxisSize.min, children: children);
  }

  Widget _rankRow(int rank, String image, String title, String subtitle, String value, _StoryTint t) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: t.raised, borderRadius: BorderRadius.circular(16)),
      child: Row(
        children: [
          SizedBox(
            width: 28,
            child: Text('$rank',
                textAlign: TextAlign.center,
                style: TextStyle(color: t.accent, fontSize: 22, fontWeight: FontWeight.w700)),
          ),
          const SizedBox(width: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(ListeningPolicy.roundArtwork(12)),
            child: AuvyImage(path: image, width: 52, height: 52, fit: BoxFit.cover),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: t.onContainer, fontSize: 16, fontWeight: FontWeight.w500)),
                if (subtitle.isNotEmpty)
                  Text(subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: t.onContainer.withValues(alpha: 0.7), fontSize: 12)),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Text(value, style: TextStyle(color: t.onContainer, fontSize: 14, fontWeight: FontWeight.w500)),
        ],
      ),
    );
  }

  /// The day's hours as bars rising in turn as the page lands.
  Widget _hourBars(List<int> hourly, _StoryTint t, bool active) {
    final peak = hourly.fold<int>(1, (m, v) => v > m ? v : m);
    const h = 120.0;
    return Column(
      children: [
        AnimatedBuilder(
          animation: _pop,
          builder: (_, _) => SizedBox(
            height: h,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (var i = 0; i < 24; i++)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 1.5),
                      child: Container(
                        height: (hourly[i] == 0 ? 4 : (h * hourly[i] / peak).clamp(4, h)) *
                            (active
                                ? Curves.easeOutCubic
                                    .transform(((_pop.value - i * 0.015) / 0.6).clamp(0.0, 1.0))
                                : 1),
                        decoration: BoxDecoration(
                          color: hourly[i] == peak ? t.accent : t.raised,
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 6),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            for (final l in const ['12 AM', '6 AM', '12 PM', '6 PM', '11 PM'])
              Text(l, style: TextStyle(color: t.onContainer.withValues(alpha: 0.7), fontSize: 11)),
          ],
        ),
      ],
    );
  }

  /// The month's days, each filled by how much was played on it.
  Widget _calendar(DateTime month, _StoryTint t) {
    final days = DateTime(month.year, month.month + 1, 0).day;
    final lead = DateTime(month.year, month.month, 1).weekday - 1;
    var peak = 1;
    for (var day = 1; day <= days; day++) {
      final n = _facts.perDay[DateTime(month.year, month.month, day)] ?? 0;
      if (n > peak) peak = n;
    }
    return GridView.count(
      crossAxisCount: 7,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: 4,
      crossAxisSpacing: 4,
      children: [
        for (var i = 0; i < lead; i++) const SizedBox.shrink(),
        for (var day = 1; day <= days; day++)
          Builder(builder: (_) {
            final n = _facts.perDay[DateTime(month.year, month.month, day)] ?? 0;
            return Container(
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: n == 0 ? t.raised : Color.lerp(t.raised, t.accent, 0.35 + 0.65 * n / peak),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text('$day',
                  style: TextStyle(
                      color: n == 0 ? t.onContainer.withValues(alpha: 0.6) : t.container,
                      fontSize: 11,
                      fontWeight: FontWeight.w600)),
            );
          }),
      ],
    );
  }

  /// The poster the story ends on and the image that is shared: a 9:16 card
  /// in the page's tint turned inside out (accent ground, container ink).
  Widget _poster(_StoryTint t) {
    final d = widget.data;
    final ground = t.accent;
    final ink = t.container;
    final artist = d.topArtists.isEmpty ? null : d.topArtists.first;
    final song = d.topTracks.isEmpty ? null : d.topTracks.first;
    var peak = 0;
    for (var h = 1; h < 24; h++) {
      if (d.hourly[h] > d.hourly[peak]) peak = h;
    }
    final trait = peak < 5
        ? 'Night owl'
        : peak < 10
            ? 'Early riser'
            : peak < 17
                ? 'Daytime listener'
                : 'Evening listener';
    Widget tile(String value, String label) => Expanded(
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: t.raised, borderRadius: BorderRadius.circular(16)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(value,
                    style: TextStyle(color: t.onContainer, fontSize: 22, fontWeight: FontWeight.w900)),
                Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: t.onContainer, fontSize: 12, fontWeight: FontWeight.w500)),
              ],
            ),
          ),
        );
    Widget named(String label, String? value) => value == null || value.isEmpty
        ? const SizedBox.shrink()
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: TextStyle(color: ink, fontSize: 12, fontWeight: FontWeight.w500)),
              Text(value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: ink, fontSize: 16, fontWeight: FontWeight.w700)),
            ],
          );
    return ClipRRect(
      borderRadius: BorderRadius.circular(28),
      child: CustomPaint(
        painter: _StoryBackdrop(ground, ink, 3, () => 0.35, null),
        child: SizedBox(
          width: 360,
          height: 640,
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('RECAP',
                    style: TextStyle(color: ink, fontSize: 14, fontWeight: FontWeight.w700, letterSpacing: 2)),
                const SizedBox(height: 4),
                Text(widget.periodLabel,
                    style: TextStyle(color: ink, fontSize: 28, fontWeight: FontWeight.w900)),
                const SizedBox(height: 12),
                Row(
                  children: [
                    if (artist != null)
                      _StoryPortrait(
                          name: artist.title, size: 124, accent: t.raised, shape: ExpressiveShape.cookie12),
                    if (song != null)
                      Transform.translate(
                        offset: Offset(artist != null ? -30 : 0, 0),
                        child: ClipPath(
                          clipper: _ShapeClipper(ExpressiveShape.clover8),
                          child: AuvyImage(path: song.image, width: 124, height: 124, fit: BoxFit.cover),
                        ),
                      ),
                  ],
                ),
                const Spacer(),
                Text(_StatsPageState._formatListeningTime(d.totalMinutes),
                    style: TextStyle(color: ink, fontSize: 36, fontWeight: FontWeight.w900)),
                Text('Total time', style: TextStyle(color: ink, fontSize: 14, fontWeight: FontWeight.w500)),
                const SizedBox(height: 12),
                Row(children: [
                  tile('${d.totalPlays}', 'Plays'),
                  const SizedBox(width: 8),
                  tile('${d.uniqueArtists}', 'Artists'),
                ]),
                const SizedBox(height: 8),
                Row(children: [
                  tile('${d.activeDays}', 'Active days'),
                  const SizedBox(width: 8),
                  tile('${_facts.longestStreak}', 'Day streak'),
                ]),
                const SizedBox(height: 12),
                named('Top artist', artist?.title),
                const SizedBox(height: 8),
                named('Top song', song?.title),
                const SizedBox(height: 12),
                Row(
                  children: [
                    ExpressiveShapeBox(
                      shape: ExpressiveShape.sunny,
                      size: 40,
                      color: ink,
                      child: Icon(Icons.auto_awesome_outlined, size: 20, color: ground),
                    ),
                    const SizedBox(width: 8),
                    Text(trait, style: TextStyle(color: ink, fontSize: 16, fontWeight: FontWeight.w700)),
                    const Spacer(),
                    Text('Made with Auvy', style: TextStyle(color: ink, fontSize: 12, fontWeight: FontWeight.w500)),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// An artist's picture cut to one of Flow's shapes, ringed by nothing; their
/// initial on the [accent] while no picture is known.
class _StoryPortrait extends ConsumerWidget {
  const _StoryPortrait({required this.name, required this.size, required this.accent, required this.shape});
  final String name;
  final double size;
  final Color accent;
  final ExpressiveShape shape;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final url = ref.watch(artistImageProvider(name)).asData?.value ?? '';
    return ClipPath(
      clipper: _ShapeClipper(shape),
      child: SizedBox.square(
        dimension: size,
        child: url.isNotEmpty
            ? AuvyImage(path: url, width: size, height: size, fit: BoxFit.cover)
            : ColoredBox(
                color: accent,
                child: Center(
                  child: Text(name.trim().isEmpty ? '?' : name.trim()[0].toUpperCase(),
                      style: TextStyle(
                          color: Colors.black.withValues(alpha: 0.7),
                          fontSize: size * 0.4,
                          fontWeight: FontWeight.w700)),
                ),
              ),
      ),
    );
  }
}

class _ShapeClipper extends CustomClipper<Path> {
  _ShapeClipper(this.shape);
  final ExpressiveShape shape;

  @override
  Path getClip(Size size) {
    final unit = shape.path();
    final m = Matrix4.identity()
      ..translateByDouble(size.width / 2, size.height / 2, 0, 1)
      ..scaleByDouble(size.width, size.height, 1, 1);
    return unit.transform(m.storage);
  }

  @override
  bool shouldReclip(_ShapeClipper old) => old.shape != shape;
}

/// A page's ground: its colour, and two large shapes that turn and morph as
/// its clock runs. Painted only when the clock moves.
class _StoryBackdrop extends CustomPainter {
  _StoryBackdrop(this.ground, this.ink, this.seed, this.clock, Listenable? repaint)
      : super(repaint: repaint);

  final Color ground, ink;
  final int seed;
  final double Function() clock;

  static final List<(ExpressiveShape, ExpressiveShape)> _pairs = [
    (ExpressiveShape.cookie12, ExpressiveShape.clover8),
    (ExpressiveShape.sunny, ExpressiveShape.softBurst),
    (ExpressiveShape.cookie9, ExpressiveShape.flower),
    (ExpressiveShape.cookie4, ExpressiveShape.cookie6),
    (ExpressiveShape.clover4, ExpressiveShape.burst),
    (ExpressiveShape.cookie6, ExpressiveShape.cookie9),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = ground);
    final t = clock().clamp(0.0, 1.0);
    final near = _pairs[seed % _pairs.length];
    final far = _pairs[(seed + 1) % _pairs.length];
    final m = size.shortestSide;
    ExpressiveShape.paint(canvas, near.$1.path(to: near.$2, t: t), Offset(size.width, 0), m * 0.95,
        70 * t, ink.withValues(alpha: 0.16));
    ExpressiveShape.paint(canvas, far.$1.path(to: far.$2, t: 1 - t), Offset(0, size.height), m * 0.7,
        -50 * t, ink.withValues(alpha: 0.10));
  }

  @override
  bool shouldRepaint(_StoryBackdrop old) =>
      old.ground != ground || old.ink != ink || old.seed != seed;
}
