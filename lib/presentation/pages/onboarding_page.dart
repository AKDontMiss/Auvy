import 'dart:async';
import 'package:auvy/presentation/desktop/desktop_shell.dart';
import 'package:flutter/material.dart';
import 'package:auvy/presentation/widgets/dynamic_background.dart';
import 'package:auvy/presentation/main_layout.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:auvy/providers/search_provider.dart';
import 'package:auvy/providers/home_provider.dart';
import 'package:auvy/providers/intelligence_provider.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/services/artist_metadata_service.dart';
import 'package:auvy/services/cloud_sync_service.dart';
import 'package:auvy/services/haptic_service.dart';
import 'package:auvy/presentation/theme/auvy_tokens.dart';
import 'package:auvy/presentation/widgets/auvy_image.dart';
import 'package:auvy/presentation/widgets/expressive_shapes.dart';
import 'package:auvy/presentation/widgets/setup_chrome.dart';

// --- Data Models for Onboarding ---
class ArtistItem {
  final String name;
  final String imageUrl;
  bool isSelected;
  bool hasExpanded;
  bool isNewlyAdded; // triggers the pop-in animation

  ArtistItem({
    required this.name,
    required this.imageUrl,
    this.isSelected = false,
    this.hasExpanded = false,
    this.isNewlyAdded = false,
  });
}

/// Onboarding: one question (pick some artists), and the answer is actually used.
///
/// Artists are what the recommender seeds from, and `artistAffinities` is what
/// `isInColdStart` counts. Genres follow from the artists:
/// [IntelligenceNotifier.seedTasteFromPickedArtists] fetches each pick's tags and
/// seeds `genreAffinities` from them. Picks are written directly as declarations,
/// not as fake plays, so nothing shows up in history, stats or the recap.
///
/// Tapping an artist adds similar artists to the list, so the list grows toward the
/// person using it.
///
/// Shown on first run, then the app. It can't be skipped: the picks are what
/// the first mixes and the taste engine start from.
///
/// The second screen of the setup, in the same frame as signing in (see
/// setup_chrome.dart): progress at the top, the step's badge and question, the
/// artists as one group of rows, one action at the bottom.
class OnboardingPage extends ConsumerStatefulWidget {
  const OnboardingPage({super.key});

  @override
  ConsumerState<OnboardingPage> createState() => _OnboardingPageState();
}

class _OnboardingPageState extends ConsumerState<OnboardingPage>
    with SingleTickerProviderStateMixin {
  /// Plays once as the screen opens: the badge and the backdrop arrive out of
  /// the welcome's shapes.
  late final AnimationController _entryController = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 650))
    ..forward();
  late final Animation<double> _entry =
      CurvedAnimation(parent: _entryController, curve: AuvyTokens.ease);

  /// How many picks before the mix is worth building. Five is enough for the
  /// similar-artist halo to cover a range without the screen feeling like a
  /// form; below that the seeds all sound like one artist.
  static const int _kMinPicks = 5;

  /// True while the seed is being written, so the CTA can say what it is doing
  /// instead of appearing to hang. Genre tags and similar artists are network
  /// calls, and this screen is the one place the user is waiting on them.
  bool _seeding = false;

  // Multiplexing Artist List
  final List<ArtistItem> _displayedArtists = [];
  // Artist search (find + add any artist, not just the seeded grid).
  final TextEditingController _artistSearchCtrl = TextEditingController();
  final FocusNode _artistSearchFocus = FocusNode();
  final GlobalKey _artistSearchKey = GlobalKey();
  bool _artistSearching = false;

  /// What the search finds as it is typed, listed under the field until one
  /// is picked or the text is cleared.
  List<ArtistItem> _matches = const [];
  Timer? _searchDebounce;

  /// Bumped per query, so a slower earlier answer never replaces a later one.
  int _searchSeq = 0;

  // Seed-artist POOL — a broad, genre-diverse set. A fresh RANDOM SUBSET is
  // shown each time onboarding runs (see initState), so deleting the account
  // and re-onboarding surfaces DIFFERENT artists (YouTube-Music-style), not the
  // same fixed grid every time. Tapping one still expands with Last.fm similars.
  static const List<String> _seedArtistPool = [
    'The Weeknd', 'Taylor Swift', 'Drake', 'Bad Bunny', 'Billie Eilish',
    'Kendrick Lamar', 'Ariana Grande', 'Travis Scott', 'SZA', 'Arctic Monkeys',
    'Rosalía', 'Frank Ocean', 'Ed Sheeran', 'Dua Lipa', 'Post Malone',
    'J. Cole', 'Olivia Rodrigo', 'Coldplay', 'Beyoncé', 'Kanye West',
    'Rihanna', 'Lana Del Rey', 'Tyler, The Creator', 'Doja Cat', 'Metro Boomin',
    'Bruno Mars', 'Adele', 'Harry Styles', 'Playboi Carti', 'Daft Punk',
    'BTS', 'BLACKPINK', 'Karol G', 'Peso Pluma', 'Burna Boy', 'Tame Impala',
    'Radiohead', 'Lady Gaga', 'Nirvana', 'Kali Uchis', 'Future', '21 Savage',
    'Cardi B', 'Nicki Minaj', 'Sabrina Carpenter', 'Chappell Roan',
  ];

  @override
  void initState() {
    super.initState();
    // Shuffle the pool and take a subset → a different grid every onboarding.
    final pool = List<String>.of(_seedArtistPool)..shuffle();
    _displayedArtists.addAll(
        pool.take(18).map((name) => ArtistItem(name: name, imageUrl: '')));
    _fetchSeedImages();
    // Focusing the search brings it to the top of the list, so the matches
    // have the room the keyboard leaves.
    _artistSearchFocus.addListener(() {
      if (!_artistSearchFocus.hasFocus) return;
      Future.delayed(const Duration(milliseconds: 280), () {
        final ctx = _artistSearchKey.currentContext;
        if (!mounted || ctx == null || !_artistSearchFocus.hasFocus) return;
        Scrollable.ensureVisible(ctx,
            alignment: 0, duration: const Duration(milliseconds: 250), curve: AuvyTokens.ease);
      });
    });
  }

  /// Similar artists found after a tap, held until the taps pause
  /// ([_settleAfterTap]) so the rows never move under a finger mid-run.
  final List<(String, ArtistItem)> _heldSuggestions = [];
  Timer? _suggestionTimer;
  static const Duration _settleAfterTap = Duration(milliseconds: 1100);

  /// (Re)starts the quiet period after a tap; the held suggestions go in when
  /// it ends.
  void _armSuggestionFlush() {
    _suggestionTimer?.cancel();
    _suggestionTimer = Timer(_settleAfterTap, _flushSuggestions);
  }

  void _flushSuggestions() {
    if (!mounted || _heldSuggestions.isEmpty) return;
    setState(() {
      for (final (anchorName, item) in _heldSuggestions) {
        final names = _displayedArtists.map((a) => a.name.toLowerCase()).toSet();
        if (names.contains(item.name.toLowerCase())) continue;
        // Right below the artist that brought it up, looked up now: earlier
        // inserts may have moved it.
        final anchor = _displayedArtists.indexWhere((a) => a.name == anchorName);
        _displayedArtists.insert(anchor == -1 ? _displayedArtists.length : anchor + 1, item);
      }
      _heldSuggestions.clear();
    });
    // One-shot: once the pop-in has played, scrolling the tile out of the
    // grid's cache and back must not replay it.
    Future.delayed(const Duration(milliseconds: 450), () {
      for (final a in _displayedArtists) {
        a.isNewlyAdded = false;
      }
    });
  }

  @override
  void dispose() {
    _suggestionTimer?.cancel();
    _searchDebounce?.cancel();
    _entryController.dispose();
    _artistSearchCtrl.dispose();
    _artistSearchFocus.dispose();
    super.dispose();
  }

  /// How many seed pictures to fetch at once. Bounded, since an unbounded
  /// Future.wait would open a connection per artist and hold every response in
  /// memory. Each fetch is a single search, so nine at a time fills the 18-tile grid
  /// in two waves.
  static const int _seedImageConcurrency = 9;

  /// Fetches the seed pictures concurrently (the work is network-bound). Each result
  /// is written back by name, not by a captured index, because tapping an artist
  /// inserts similar ones into the grid while these are in flight.
  Future<void> _fetchSeedImages() async {
    final searchService = ref.read(searchServiceProvider);

    final pending = <String>[
      for (final a in _displayedArtists)
        if (a.imageUrl.isEmpty || a.imageUrl.contains('lastfm')) a.name,
    ];
    if (pending.isEmpty) return;

    var next = 0;

    Future<void> worker() async {
      while (true) {
        // Stop the whole queue the moment the screen goes away, rather than
        // finishing a dozen fetches whose results nothing can receive.
        if (!mounted) return;
        final slot = next++;
        if (slot >= pending.length) return;
        final name = pending[slot];
        try {
          // resolveArtistCard, NOT getArtistData. The latter resolves the name
          // with a search and then browses the artist's ENTIRE PAGE — discography,
          // related artists, playlists — to read one thumbnail off the header.
          // That second request is the expensive half of the pair and none of it
          // reaches this grid. See SearchService.resolveArtistCard.
          final card = await searchService.resolveArtistCard(name);
          final resolved = card?.image ?? '';
          if (resolved.isEmpty || !mounted) continue;
          final at = _displayedArtists.indexWhere((a) => a.name == name);
          if (at < 0) continue;
          setState(() {
            _displayedArtists[at] = ArtistItem(
              name: _displayedArtists[at].name,
              imageUrl: resolved,
              // Preserve anything the user did while this was in flight.
              isSelected: _displayedArtists[at].isSelected,
              hasExpanded: _displayedArtists[at].hasExpanded,
            );
          });
        } catch (_) {}
      }
    }

    await Future.wait(<Future<void>>[
      for (var w = 0;
          w < (pending.length < _seedImageConcurrency
              ? pending.length
              : _seedImageConcurrency);
          w++)
        worker(),
    ]);
  }

  // --- MULTIPLEXING LOGIC ---
  void _onArtistTapped(int index) async {
    final artist = _displayedArtists[index];

    setState(() {
      artist.isSelected = !artist.isSelected;
    });
    // Another tap: the held suggestions wait a little longer.
    _armSuggestionFlush();

    // Inject similar artists using proper APIs
    if (artist.isSelected && !artist.hasExpanded) {
      artist.hasExpanded = true;

      try {
        final searchService = ref.read(searchServiceProvider);

        // Similar artists from Last.fm — time-bounded so a slow relation
        // lookup can never make the grid feel dead after a tap.
        final similar = await ArtistMetadataService()
            .getSimilarArtists(artist.name, limit: 3)
            .timeout(const Duration(seconds: 3));
        final existingNames =
            _displayedArtists.map((a) => a.name.toLowerCase()).toSet();

        // Resolve the suggestions' images in parallel and insert each as soon as it
        // resolves, so the first appears one search round trip after the tap.
        for (final s in similar) {
          if (existingNames.contains(s.title.toLowerCase())) continue;
          // Same resolver as the seed grid above — otherwise tapping an artist
          // would inject suggestions whose pictures came from a different source
          // than the tiles already on screen, and the grid would be visibly
          // mixed. Both now stop at the artist SEARCH result rather than
          // browsing the artist page for its header art.
          searchService
              .resolveArtistCard(s.title)
              .timeout(const Duration(seconds: 4))
              .then((resolved) {
            if (!mounted || resolved == null || resolved.image.isEmpty) return;
            final item = ArtistItem(
              name: s.title,
              imageUrl: resolved.image,
              isNewlyAdded: true, // trigger the pop-in animation
            );
            // Held, not inserted: they go in together once the taps pause.
            _heldSuggestions.add((artist.name, item));
            if (!(_suggestionTimer?.isActive ?? false)) _flushSuggestions();
          }).catchError((_) {});
        }
      } catch (_) {}
    }
  }

  /// The picks, in the order the grid shows them.
  List<String> get _picked => _displayedArtists
      .where((a) => a.isSelected)
      .map((a) => a.name)
      .toList();


  void _finishOnboarding() async {
    if (_seeding) return; // the CTA is a network call now; one at a time
    HapticService.light();
    setState(() => _seeding = true);
    try {
      final intel = ref.read(intelligenceProvider.notifier);

      // The picks go straight into the affinity maps via seedTasteFromPickedArtists,
      // which writes them by name, derives their genres and adds a bounded set of
      // similar artists, so the first mix is drawn from these names. It creates no
      // track row, so nothing appears as a play. Awaited, because the model should be
      // populated before the first recommendation is requested; the button says it's
      // working meanwhile.
      await intel.seedTasteFromPickedArtists(_picked);
      if (!mounted) return;

      // Legacy cleanup, not part of the new path: builds that predate the `onb_`
      // guard could have real placeholder rows on disk, and this is the only
      // thing that removes them. Cheap, and it never has anything to do now.
      intel.pruneOnboardingData();

      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('has_onboarded', true);
      print('DIAG: Onboarding _finishOnboarding: set has_onboarded to true');
      // Push the flag (plus the freshly-seeded taste data) to the cloud now, so a
      // future reinstall + same-account login restores "already onboarded" and
      // skips this flow. Safe no-op when cloud sync isn't active.
      CloudSyncService.instance.scheduleBackup();
      if (!mounted) return;
      // Home skipped its load before sign-in, and only a restored backup starts
      // it again: an account with no backup would sit on Home's placeholders.
      // Started here, after the picks are seeded, so the first mixes use them.
      ref.read(homeProvider.notifier).refreshHome();

      // NO TUTORIAL HERE either — same reason as the skip path above.
      Navigator.of(context).pushReplacement(
        PageRouteBuilder(
          pageBuilder: (context, animation, secondaryAnimation) => const MainLayout(),
          transitionsBuilder: (context, animation, secondaryAnimation, child) {
            return FadeTransition(opacity: animation, child: child);
          },
          transitionDuration: const Duration(milliseconds: 700),
        ),
      );
    } catch (_) {
      if (mounted) setState(() => _seeding = false);
    }
  }

  // Step metadata

  bool get _canProceed => _picked.length >= _kMinPicks;

  /// What the button says: how many picks are still needed while it is
  /// locked (an instruction, counting down), then what it does.
  String get _actionLabel {
    if (_seeding) return 'Building your mix…';
    final left = _kMinPicks - _picked.length;
    if (left <= 0) return 'Build my mix';
    return left == _kMinPicks ? 'Pick $_kMinPicks artists' : 'Pick $left more';
  }

  @override
  Widget build(BuildContext context) {
    final colors = SetupColors(ref.watch(themeProvider));

    // A computer window: the question, the search and the button in a panel
    // on the left, the artists as a grid filling the rest (_computerLayout).
    // The phones, and a narrow computer window (a phone-width column centred
    // in it, DesktopShell.phoneColumn), keep the list.
    if (DesktopShell.computer(context)) return _computerLayout(colors);
    return DynamicBackground(
      child: DesktopShell.phoneColumn(Scaffold(
        backgroundColor: Colors.transparent,
        // Deliberately NOT resizeToAvoidBottomInset: false, unlike the pages
        // with a search field and no footer. The button lives at the bottom of
        // a Column, and letting the keyboard shrink the page is what keeps it
        // reachable while the artist search is focused.
        body: Stack(
          children: [
            Positioned.fill(
              child: SetupBackdrop(
                  step: SetupStep.artists, from: SetupStep.welcome, progress: _entry),
            ),
            SafeArea(
              child: Column(
                children: [
                  // No Skip: the picks are a required step.
                  SetupTopBar(step: SetupStep.artists, colors: colors),
                  Expanded(child: _artistList(colors)),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
                    // The button shows that it's working, since seeding
                    // fetches genre tags and similar artists after the tap.
                    child: SetupActionButton(
                      colors: colors,
                      label: _actionLabel,
                      busy: _seeding,
                      trailing: _canProceed ? Icons.auto_awesome_rounded : null,
                      onPressed: _canProceed ? _finishOnboarding : null,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      )),
    );
  }

  /// The computer's artist step: a panel on the left with the step, the
  /// question, the search (its matches as rows beneath it) and the button;
  /// the artists as round portraits in a grid across the rest of the window.
  Widget _computerLayout(SetupColors colors) {
    return DynamicBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: Stack(
          children: [
            Positioned.fill(
              child: SetupBackdrop(
                  step: SetupStep.artists, from: SetupStep.welcome, progress: _entry),
            ),
            SafeArea(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    width: 420,
                    child: Column(
                      children: [
                        SetupTopBar(step: SetupStep.artists, colors: colors),
                        Expanded(
                          child: ListView(
                            padding: const EdgeInsets.fromLTRB(32, 8, 24, 16),
                            children: [
                              _header(colors),
                              _searchField(colors),
                              for (var m = 0; m < _matches.length; m++)
                                Builder(builder: (context) {
                                  final match = _matches[m];
                                  final listed = _displayedArtists
                                      .where((a) => a.name.toLowerCase() == match.name.toLowerCase())
                                      .firstOrNull;
                                  return _artistTile(colors, match,
                                      selected: listed?.isSelected ?? false,
                                      radius: setupRowRadius(m, _matches.length),
                                      onTap: () => _pickMatch(match));
                                }),
                            ],
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(32, 12, 24, 28),
                          child: SetupActionButton(
                            colors: colors,
                            label: _actionLabel,
                            busy: _seeding,
                            trailing: _canProceed ? Icons.auto_awesome_rounded : null,
                            onPressed: _canProceed ? _finishOnboarding : null,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: GridView.builder(
                      key: const ValueKey('onboarding_artist_grid'),
                      padding: const EdgeInsets.fromLTRB(24, 32, 40, 32),
                      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: 168,
                        mainAxisSpacing: 18,
                        crossAxisSpacing: 18,
                        childAspectRatio: 0.78,
                      ),
                      itemCount: _displayedArtists.length,
                      itemBuilder: (context, i) => _artistCard(colors, i),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// One artist in the computer's grid: the portrait, a tick on it once
  /// picked, and the name. The whole card toggles; a new one pops in.
  Widget _artistCard(SetupColors colors, int index) {
    final artist = _displayedArtists[index];
    final selected = artist.isSelected;
    final hash = artist.name.hashCode;
    final c1 = HSLColor.fromAHSL(1.0, (hash % 360).toDouble(), 0.7, 0.5).toColor();
    final c2 = HSLColor.fromAHSL(1.0, ((hash + 40) % 360).toDouble(), 0.8, 0.4).toColor();
    return TweenAnimationBuilder<double>(
      key: ValueKey(artist.name),
      tween: Tween(begin: artist.isNewlyAdded ? 0.0 : 1.0, end: 1.0),
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutBack,
      builder: (context, value, child) => Transform.scale(
        scale: value,
        child: Opacity(opacity: value.clamp(0.0, 1.0), child: child),
      ),
      child: Material(
        color: selected ? colors.primary.withValues(alpha: 0.16) : AuvyTokens.raised,
        borderRadius: BorderRadius.circular(24),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () {
            HapticService.medium();
            _onArtistTapped(index);
          },
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
            child: Column(
              children: [
                Expanded(
                  child: Center(
                  child: AspectRatio(
                  aspectRatio: 1,
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: ClipPath(
                          clipper: _portraitClip,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                  colors: [c1, c2],
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight),
                            ),
                            child: artist.imageUrl.isNotEmpty
                                ? AuvyImage(path: artist.imageUrl, decodeWidth: 320, fit: BoxFit.cover)
                                : Center(
                                    child: Text(artist.name[0],
                                        style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 34,
                                            fontWeight: FontWeight.w600)),
                                  ),
                          ),
                        ),
                      ),
                      Positioned(
                        right: 0,
                        bottom: 0,
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 200),
                          curve: AuvyTokens.ease,
                          width: 34,
                          height: 34,
                          decoration: BoxDecoration(
                            color: selected ? colors.primary : AuvyTokens.raised,
                            borderRadius: BorderRadius.circular(selected ? 12 : 17),
                          ),
                          child: Icon(selected ? Icons.check_rounded : Icons.add_rounded,
                              size: 20,
                              color: selected ? colors.onPrimary : AuvyTokens.textSecondary),
                        ),
                      ),
                    ],
                  ),
                  ),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  artist.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      color: AuvyTokens.textPrimary,
                      fontSize: AuvyTokens.fontMd,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Searches as the text changes, once the typing pauses.
  void _onSearchChanged(String text) {
    _searchDebounce?.cancel();
    if (text.trim().isEmpty) {
      _searchSeq++;
      if (_matches.isNotEmpty || _artistSearching) {
        setState(() {
          _matches = const [];
          _artistSearching = false;
        });
      }
      return;
    }
    _searchDebounce = Timer(const Duration(milliseconds: 350), () => _searchArtists(text));
  }

  Future<void> _searchArtists(String query) async {
    final q = query.trim();
    if (q.isEmpty) return;
    final seq = ++_searchSeq;
    setState(() => _artistSearching = true);
    try {
      final results = await ref
          .read(searchServiceProvider)
          .search(q, 'artist')
          .timeout(const Duration(seconds: 6));
      if (!mounted || seq != _searchSeq) return;
      final seen = <String>{};
      final found = <ArtistItem>[];
      for (final r in results) {
        final name = r.title.trim();
        if (name.isEmpty || !seen.add(name.toLowerCase())) continue;
        found.add(ArtistItem(name: name, imageUrl: r.image));
        if (found.length == 5) break;
      }
      setState(() => _matches = found);
    } catch (_) {
      // A failed lookup leaves the previous matches.
    } finally {
      if (mounted && seq == _searchSeq) setState(() => _artistSearching = false);
    }
  }

  /// A match picked: it joins the list at the top, picked, and brings up
  /// artists like it, as a tap on a listed artist does. The field clears for
  /// the next search.
  void _pickMatch(ArtistItem match) {
    HapticService.medium();
    _searchDebounce?.cancel();
    _searchSeq++;
    var at = _displayedArtists.indexWhere((a) => a.name.toLowerCase() == match.name.toLowerCase());
    setState(() {
      if (at < 0) {
        _displayedArtists.insert(0, match..isNewlyAdded = true);
        at = 0;
      }
      _matches = const [];
      _artistSearching = false;
      _artistSearchCtrl.clear();
    });
    if (!_displayedArtists[at].isSelected) _onArtistTapped(at);
    Future.delayed(const Duration(milliseconds: 450), () => match.isNewlyAdded = false);
  }

  static final CustomClipper<Path> _portraitClip =
      ExpressiveShapeClipper(ExpressiveShape.cookie9);

  /// The step's badge, the question and what the picks are for; the search;
  /// then the artists, as one group of rows.
  Widget _artistList(SetupColors colors) {
    return ListView.builder(
      key: const ValueKey('onboarding_artists'),
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
      physics: const BouncingScrollPhysics(),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      itemCount: _displayedArtists.length + 2 + _matches.length,
      itemBuilder: (context, i) {
        if (i == 0) return _header(colors);
        if (i == 1) return _searchField(colors);
        final m = i - 2;
        if (m < _matches.length) {
          final match = _matches[m];
          final listed = _displayedArtists
              .where((a) => a.name.toLowerCase() == match.name.toLowerCase())
              .firstOrNull;
          return Padding(
            padding: EdgeInsets.only(bottom: m == _matches.length - 1 ? 16 : 0),
            child: _artistTile(colors, match,
                selected: listed?.isSelected ?? false,
                radius: setupRowRadius(m, _matches.length),
                onTap: () => _pickMatch(match)),
          );
        }
        return _artistRow(colors, m - _matches.length);
      },
    );
  }

  Widget _header(SetupColors colors) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SetupHero(
            step: SetupStep.artists,
            from: SetupStep.welcome,
            entry: _entry,
            size: SetupHero.small,
            colors: colors,
            mark: Icon(Icons.library_music_outlined, size: 32, color: colors.onContainer),
          ),
          const SizedBox(height: 12),
          // Says what the picks are used for: they become the seeds, and
          // tapping one grows the list.
          const SetupCopy(
            title: 'Who do you listen to?',
            subtitle: 'Auvy builds your first mixes from these — and '
                'tapping one brings up artists like them.',
          ),
        ],
      ),
    );
  }

  /// Search any artist, not just the ones listed.
  Widget _searchField(SetupColors colors) {
    return Padding(
      key: _artistSearchKey,
      padding: const EdgeInsets.only(bottom: 14),
      child: TextField(
        controller: _artistSearchCtrl,
        focusNode: _artistSearchFocus,
        onChanged: _onSearchChanged,
        onSubmitted: (text) {
          _searchDebounce?.cancel();
          _searchArtists(text);
        },
        textInputAction: TextInputAction.search,
        style: AuvyTokens.field(const TextStyle(color: AuvyTokens.textPrimary, fontSize: AuvyTokens.fontLg)),
        cursorColor: colors.primary,
        decoration: InputDecoration(
          hintText: 'Search for an artist…',
          hintStyle: AuvyTokens.field(const TextStyle(color: AuvyTokens.textMuted, fontSize: AuvyTokens.fontLg)),
          prefixIcon: _artistSearching
              ? Padding(
                  padding: const EdgeInsets.all(15),
                  child: SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2, color: colors.primary),
                  ),
                )
              : const Icon(Icons.search_rounded, color: AuvyTokens.textSecondary, size: 22),
          filled: true,
          fillColor: AuvyTokens.raised,
          contentPadding: const EdgeInsets.symmetric(vertical: 15),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(28),
            borderSide: BorderSide.none,
          ),
        ),
      ),
    );
  }

  /// One artist: the portrait, the name, and whether they are picked. The
  /// whole row toggles.
  Widget _artistRow(SetupColors colors, int index) {
    final artist = _displayedArtists[index];
    return TweenAnimationBuilder<double>(
      // Keyed by artist, so Flutter tracks rows by identity, not position:
      // a row inserted for a similar artist gets its own element and plays
      // the pop-in.
      key: ValueKey(artist.name),
      tween: Tween(begin: artist.isNewlyAdded ? 0.0 : 1.0, end: 1.0),
      // A quick pop (300 ms); a long elastic curve spends most of its time wobbling.
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutBack,
      builder: (context, value, child) {
        return Transform.scale(
          scale: value,
          child: Opacity(opacity: value.clamp(0.0, 1.0), child: child),
        );
      },
      child: _artistTile(colors, artist,
          selected: artist.isSelected,
          radius: setupRowRadius(index, _displayedArtists.length),
          onTap: () {
            HapticService.medium();
            _onArtistTapped(index);
          }),
    );
  }

  /// An artist's row: the portrait, the name, and whether they are picked.
  Widget _artistTile(SetupColors colors, ArtistItem artist,
      {required bool selected, required BorderRadius radius, required VoidCallback onTap}) {
    final isSelected = selected;

    // Behind the portrait, and all there is until it loads: two tones from
    // the name, with its initial.
    final colorHash = artist.name.hashCode;
    final color1 = HSLColor.fromAHSL(1.0, (colorHash % 360).toDouble(), 0.7, 0.5).toColor();
    final color2 =
        HSLColor.fromAHSL(1.0, ((colorHash + 40) % 360).toDouble(), 0.8, 0.4).toColor();

    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Material(
        color: AuvyTokens.raised,
        borderRadius: radius,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
              child: Row(
                children: [
                  SizedBox.square(
                    dimension: 52,
                    child: ClipPath(
                      clipper: _portraitClip,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                              colors: [color1, color2],
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight),
                        ),
                        child: artist.imageUrl.isNotEmpty
                            ? AuvyImage(path: artist.imageUrl, decodeWidth: 256, fit: BoxFit.cover)
                            : Center(
                                child: Text(artist.name[0],
                                    style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: AuvyTokens.font2xl,
                                        fontWeight: FontWeight.w600)),
                              ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Text(
                      artist.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          color: AuvyTokens.textPrimary,
                          fontSize: AuvyTokens.fontLg,
                          fontWeight: FontWeight.w500),
                    ),
                  ),
                  const SizedBox(width: 12),
                  // Add, or added: the accent marks the choice.
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    curve: AuvyTokens.ease,
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: isSelected ? colors.primary : AuvyTokens.raised,
                      borderRadius: BorderRadius.circular(isSelected ? 14 : 20),
                    ),
                    child: Icon(
                      isSelected ? Icons.check_rounded : Icons.add_rounded,
                      size: 22,
                      color: isSelected ? colors.onPrimary : AuvyTokens.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
    );
  }
}
