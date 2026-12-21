import 'dart:io' show Platform;
import 'package:auvy/presentation/widgets/search_back_scope.dart';
import 'package:auvy/presentation/widgets/flow_motion.dart';
import 'package:auvy/logic/music_link.dart';
import 'package:auvy/presentation/desktop/desktop_wide.dart';
import 'package:auvy/presentation/widgets/open_link_sheet.dart';
import 'package:auvy/services/listening_policy.dart';
import 'package:auvy/providers/view_count_provider.dart';
import 'package:flutter/material.dart';
import 'package:auvy/presentation/widgets/flow_row_surface.dart';
import 'package:auvy/presentation/desktop/desktop_shell.dart';
import 'package:auvy/presentation/widgets/hub_kit.dart';
import 'package:auvy/presentation/widgets/auvy_pill.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:auvy/presentation/widgets/add_to_playlist_sheet.dart';
import 'package:auvy/presentation/widgets/dynamic_background.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/presentation/widgets/swipe_action_tile.dart';
import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/data/artist_model.dart'; 
import 'package:auvy/presentation/pages/artist_page.dart';
import 'package:auvy/core/app_navigation.dart';
import 'package:auvy/providers/intelligence_provider.dart';
import 'package:auvy/presentation/widgets/now_playing_row.dart';
import 'package:auvy/providers/player_provider.dart';
import 'package:auvy/providers/search_provider.dart';
import 'package:auvy/providers/library_provider.dart';
import 'package:auvy/providers/theme_provider.dart'; 
import 'package:auvy/presentation/pages/album_page.dart'; 
import 'package:auvy/presentation/pages/playlist_page.dart';
import 'package:auvy/presentation/widgets/auvy_image.dart'; 
import 'package:auvy/presentation/widgets/animated_toast.dart'; 
import 'package:auvy/presentation/widgets/skeleton_loader.dart';
import 'package:auvy/presentation/pages/moods_page.dart';
import 'package:auvy/presentation/widgets/explicit_badge.dart';
import 'package:auvy/presentation/widgets/song_recognition_sheet.dart';
import 'package:auvy/presentation/widgets/content_menus.dart';
import 'package:auvy/providers/conform_provider.dart';
import 'package:auvy/providers/density_provider.dart';
import 'package:auvy/services/haptic_service.dart'; // Phase 7
import 'package:auvy/services/search_ranker.dart';
import 'package:auvy/presentation/desktop/desktop_tokens.dart';
import 'package:auvy/presentation/theme/auvy_tokens.dart';

class SearchPage extends ConsumerStatefulWidget with DesktopWidePage {
  /// Words to search for as soon as the page opens, so other surfaces can hand free
  /// text to search instead of building their own (e.g. a typed phrase on the moods
  /// page that names no category). Null leaves the page empty, waiting for input.
  final String? initialQuery;

  const SearchPage({super.key, this.initialQuery});

  /// Puts the cursor in the search field (Ctrl+F in the computer layout). A
  /// focused field scrolls itself into view.
  static void requestFocus() => _focusRequests.value++;
  static final ValueNotifier<int> _focusRequests = ValueNotifier(0);

  @override
  ConsumerState<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends ConsumerState<SearchPage> with SingleTickerProviderStateMixin {
  /// Fades in what replaces the page's content when a search starts or is
  /// cleared (the moods and the results), with the app's page fade.
  late final AnimationController _swap =
      AnimationController(vsync: this, duration: FlowMotion.duration, value: 1);
  late final Animation<double> _swapFade = _swap.drive(
      TweenSequence([TweenSequenceItem(tween: CurveTween(curve: Curves.fastOutSlowIn), weight: 250), TweenSequenceItem(tween: ConstantTween(1.0), weight: 100)]));
  bool _wasEmpty = true;

  void _onTextForMotion() {
    final empty = _searchController.text.isEmpty;
    if (empty == _wasEmpty) return;
    _wasEmpty = empty;
    _swap.forward(from: 0);
  }

  late TextEditingController _searchController;
  /// Search scope, fixed at 'All': every search is a mixed search. Still a field
  /// because it gates the results builder; the scope-specific branches below are
  /// unused but kept so scope chips could be added back easily.
  /// Which kind of result is shown: all of them in sections, or one kind
  /// (Flow's filter chips on a phone). The results are already here for every
  /// kind, so a chip only changes what is drawn.
  String _selectedFilter = 'All';
  final FocusNode _searchFocusNode = FocusNode();

  // Ignores a second navigation within a short window, so a double tap can't
  // push the same page twice.
  DateTime? _lastNavTime;
  void _safeNavigate(VoidCallback action) {
    final now = DateTime.now();
    if (_lastNavTime == null || now.difference(_lastNavTime!) > const Duration(milliseconds: 400)) {
      _lastNavTime = now;
      action();
    }
  }

  @override
  void initState() {
    super.initState();
    _searchController = TextEditingController(text: widget.initialQuery ?? '');
    _wasEmpty = _searchController.text.isEmpty;
    _searchController.addListener(_onTextForMotion);
    // Arrived with words already: run them, so the page opens on results
    // rather than on a filled field the reader has to submit themselves.
    // Deferred by a frame because _onSearchChanged touches providers, which
    // must not happen during initState.
    final seed = widget.initialQuery?.trim() ?? '';
    if (seed.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _handleRecentSearchTap(seed);
      });
    }
    // NO autofocus here: this page is built at app START (inside the tab
    // IndexedStack), so requesting focus in initState grabbed the keyboard on
    // launch — while the HOME tab was showing. The user taps the field when
    // they want to type.

    // Needed for the suggestion list to appear and disappear: _buildSuggestions reads
    // _searchFocusNode.hasFocus, which doesn't subscribe to changes, and the search
    // bar's AnimatedBuilder only rebuilds the bar itself.
    _searchFocusNode.addListener(_onFocusChanged);
    SearchPage._focusRequests.addListener(_focusField);
  }

  void _onFocusChanged() {
    if (mounted) setState(() {});
  }

  void _focusField() {
    if (mounted) _searchFocusNode.requestFocus();
  }

  @override
  void dispose() {
    _searchFocusNode.removeListener(_onFocusChanged);
    SearchPage._focusRequests.removeListener(_focusField);
    _searchController.removeListener(_onTextForMotion);
    _swap.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  /// The field's text at the last change, to tell a paste from typing.
  String _lastSearchText = '';

  /// A computer: completions stay up from typing until a search runs. A
  /// mouse press takes the field's focus before its click lands, so tying
  /// them to focus (as a phone does) took them away under the click.
  bool _completionsOpen = false;

  void _onSearchChanged(String query) {
    // A Spotify, Apple Music or YouTube link pasted in opens it instead of
    // searching for its text. Only on a paste (many characters at once), so
    // typing can never trigger it.
    final grew = query.length - _lastSearchText.length;
    _lastSearchText = query;
    _completionsOpen = query.trim().isNotEmpty;
    if (grew > 10 && _openIfMusicLink(query)) return;
    // Rebuild only: flips the idle↔results branch and the clear button. It rebuilds
    // the whole page, which is why the ranking below is cached.
    setState(() {});
  }

  bool _openIfMusicLink(String text) {
    final link = MusicLink.find(text);
    if (link == null) return false;
    _searchController.clear();
    _lastSearchText = '';
    FocusScope.of(context).unfocus();
    setState(() {});
    showOpenLinkSheet(context, link);
    return true;
  }

  // Cached ranking for the current search results, keyed on the query and list
  // identities it reads. Typing in the field doesn't change state.query or the
  // result lists, so keystrokes never re-rank stale results.
  String? _rankedQuery;
  Object? _splitFromSongs;
  Object? _splitFromArtists;
  Object? _splitFromAlbums;
  Object? _splitFromPlaylists;
  Object? _splitFromAffinities;
  Object? _splitFromTop;
  RankedSearchResults? _ranked;

  /// A spelling correction belongs to the results of the text in the field.
  bool _correctionShown(SearchState s) =>
      s.correction != null &&
      !s.isLoading &&
      s.query.isNotEmpty &&
      s.query.trim() == _searchController.text.trim();

  /// "Showing results for blinding lights" when YouTube corrected the query,
  /// or "Did you mean blinding lights?" (a tap searches it) when it only
  /// offered the correction.
  Widget _correctionLine(SearchState s, Color themeColor) {
    final fixed = s.correction!['query']!;
    final applied = s.correction!['applied'] == 'true';
    final base = TextStyle(
        color: Colors.white.withValues(alpha: 0.6), fontSize: AuvyTokens.fontSm);
    final strong = TextStyle(
        color: applied ? Colors.white : themeColor,
        fontWeight: FontWeight.w700,
        fontStyle: FontStyle.italic);
    final line = Text.rich(
      key: const ValueKey('search_correction'),
      TextSpan(style: base, children: [
        TextSpan(text: applied ? 'Showing results for ' : 'Did you mean '),
        TextSpan(text: fixed, style: strong),
        if (!applied) const TextSpan(text: '?'),
      ]),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
      child: Align(
        alignment: Alignment.centerLeft,
        child: applied
            ? line
            : MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _handleRecentSearchTap(fixed),
                  child: line,
                ),
              ),
      ),
    );
  }

  void _handleRecentSearchTap(String query) {
    _completionsOpen = false;
    _searchController.text = query;
    _lastSearchText = query;
    setState(() {});
    
    // Trigger actual search
    String type = _selectedFilter == 'All' ? 'all' : _selectedFilter.toLowerCase().substring(0, _selectedFilter.length - 1);
    ref.read(searchProvider.notifier).performSearch(query, type: type);
    
    // Tapping a history entry also moves it to the top
    ref.read(searchProvider.notifier).saveSearch(query);
    FocusManager.instance.primaryFocus?.unfocus();
  }

  @override
  Widget build(BuildContext context) {
    final searchState = ref.watch(searchProvider);
    final themeColor = ref.watch(themeProvider);
    final double keyboardHeight = MediaQuery.of(context).viewInsets.bottom;

    return DynamicBackground(child: Scaffold(
      backgroundColor: Colors.transparent,
      resizeToAvoidBottomInset: false,
      body: SafeArea(
        child: CustomScrollView(
          physics: const BouncingScrollPhysics(),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          slivers: [
            // Back with results open returns to the Search page's moods.
            SliverToBoxAdapter(
              child: SearchBackScope(
                active: _searchController.text.isNotEmpty,
                onClear: () {
                  _searchController.clear();
                  _lastSearchText = '';
                  _completionsOpen = false;
                  ref.read(searchProvider.notifier).performSearch('');
                  setState(() {});
                },
                child: _buildSearchBar(themeColor),
              ),
            ),
            if (_searchController.text.isNotEmpty)
              SliverToBoxAdapter(child: _filterChips()),
            // No scope filter chips: search always runs in "All" mode (`_selectedFilter`
            // stays 'All'), and the results already separate Top Results from the rest.
            const SliverToBoxAdapter(child: SizedBox(height: 14)),

            // Nothing typed: the moods and genres to browse, or, once the field
            // is focused to type, the recent searches. Then completions and
            // results as the query is typed.
            if (_searchController.text.isEmpty)
              // A computer's focus moves with every click and key, which made
              // the page flick between the two: both, the recent ones first.
              SliverFadeTransition(opacity: _swapFade, sliver: DesktopShell.computer(context)
                  ? SliverMainAxisGroup(slivers: [
                      _buildRecentSearches(searchState, themeColor),
                      const MoodsBrowse(),
                    ])
                  : _searchFocusNode.hasFocus
                      ? _buildRecentSearches(searchState, themeColor)
                      : const MoodsBrowse())
            else
              // Completions sit ABOVE the results, not instead of them: results
              // for the previous query stay visible and usable while the user
              // keeps typing, which is what makes refining a search feel instant
              // rather than like starting over.
              SliverFadeTransition(
                opacity: _swapFade,
                sliver: SliverMainAxisGroup(slivers: [
                  _buildSuggestions(themeColor),
                  if (_correctionShown(searchState))
                    SliverToBoxAdapter(child: _correctionLine(searchState, themeColor)),
                  ..._buildSliverResults(searchState, themeColor),
                ]),
              ),
              
            SliverPadding(
              padding: EdgeInsets.only(bottom: keyboardHeight > 0 ? keyboardHeight + 20 : 120),
              sliver: const SliverToBoxAdapter(child: SizedBox.shrink()),
            ),
          ],
        ),
      ),
    ),
    );
  }

  List<Widget> _buildSliverResults(SearchState state, Color themeColor) {
  // Use optimized skeleton while loading
  if (state.isLoading) return [_buildSliverSkeleton()];
  
  if (state.results.isEmpty &&
      state.songs.isEmpty &&
      state.artists.isEmpty &&
      state.albums.isEmpty &&
      state.playlists.isEmpty) {
    // Nothing searched for this text yet (it's being typed; the completions
    // above are what to show): "No results found" read as a verdict on a
    // search that never ran.
    if (state.error == null &&
        state.query.trim() != _searchController.text.trim()) {
      return const [];
    }
    return [
      SliverToBoxAdapter(
        child: Container(
          padding: const EdgeInsets.only(top: 100),
          alignment: Alignment.center,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // A failed search and an empty one are different: state.error carries the reason
              // (offline, rate-limited, …) and the message follows it.
              Icon(
                  state.error == null
                      ? Icons.search_off_rounded
                      : Icons.cloud_off_rounded,
                  size: 48,
                  color: Colors.white.withOpacity(0.25)),
              const SizedBox(height: 12),
              Text(state.error == null ? "No results found" : "Search unavailable",
                  style: TextStyle(
                      color: Colors.white.withOpacity(0.7), fontSize: AuvyTokens.fontLg, fontWeight: FontWeight.w600)),
              const SizedBox(height: 6),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 40),
                child: Text(
                    state.error ?? "Try a different keyword or filter",
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        color: Colors.white.withOpacity(0.66), fontSize: AuvyTokens.fontSm)),
              ),
            ],
          ),
        ),
      )
    ];
  }

  RankedSearchResults _rankState(SearchState state) {
    final trackAffinities = ref.watch(
        intelligenceProvider.select((s) => s.trackAffinities));
    // Scored against what the results were found for: YouTube's spelling
    // correction when it applied one ("blindng lihgts" → "blinding lights").
    final effectiveQuery = state.query.isNotEmpty
        ? state.effectiveQuery
        : _searchController.text.trim();
    final bool cacheFresh = _ranked != null &&
        _rankedQuery == effectiveQuery &&
        identical(_splitFromSongs, state.songs) &&
        identical(_splitFromArtists, state.artists) &&
        identical(_splitFromAlbums, state.albums) &&
        identical(_splitFromPlaylists, state.playlists) &&
        identical(_splitFromAffinities, trackAffinities) &&
        identical(_splitFromTop, state.youtubeTop);
    if (cacheFresh) return _ranked!;

    final ranked = SearchRanker.rank(
      query: effectiveQuery,
      songs: state.songs,
      artists: state.artists,
      albums: state.albums,
      playlists: state.playlists,
      trackAffinities: trackAffinities,
      youtubeTop: state.youtubeTop,
    );
    _rankedQuery = effectiveQuery;
    _splitFromSongs = state.songs;
    _splitFromArtists = state.artists;
    _splitFromAlbums = state.albums;
    _splitFromPlaylists = state.playlists;
    _splitFromAffinities = trackAffinities;
    _splitFromTop = state.youtubeTop;
    _ranked = ranked;
    print('search results ranked: ${ranked.songs.length} song(s), '
        '${ranked.artists.length} artist(s), ${ranked.albums.length} album(s) — '
        'top: ${ranked.topResult?.type ?? 'none'} "${ranked.topResult?.data.title ?? ''}"');
    return ranked;
  }

  // --- ALL FILTER: Sectioned & Ranked UI ---
  final ranked = _rankState(state);
  if (_selectedFilter == 'All') {
    return _flowAllResults(ranked, themeColor);
  }

  // --- SPECIFIC FILTERS: Tracks ---
  if (_selectedFilter == 'Tracks') {
    return [
      _rowsSliver(context, ranked.songs.length,
          (index) => _buildTrackTile(ranked.songs[index], ranked.songs, index, themeColor)),
    ];
  }

  // --- SPECIFIC FILTERS: Artists ---
  if (_selectedFilter == 'Artists') {
    return [
      _rowsSliver(context, ranked.artists.length, (index) => Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: _buildArtistListItem(ranked.artists[index]),
          )),
    ];
  }

  // --- SPECIFIC FILTERS: Albums ---
  if (_selectedFilter == 'Albums') {
    return [
      _rowsSliver(context, ranked.albums.length,
          (index) => _buildSwipeableAlbumTile(ranked.albums[index], themeColor)),
    ];
  }

  // --- SPECIFIC FILTERS: Playlists ---
  if (_selectedFilter == 'Playlists') {
    return [
      _rowsSliver(context, ranked.playlists.length,
          (index) => _buildPlaylistListTile(ranked.playlists[index])),
    ];
  }
  return [];
}

  /// Flow's filter chips: All, Songs, Artists, Albums, Playlists.
  Widget _filterChips() {
    const chips = [('All', 'All'), ('Tracks', 'Songs'), ('Artists', 'Artists'), ('Albums', 'Albums'), ('Playlists', 'Playlists')];
    return SizedBox(
      height: 52,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        children: [
          for (final (value, label) in chips)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: AuvyPill(
                label: label,
                selected: _selectedFilter == value,
                onTap: () {
                  FocusScope.of(context).unfocus();
                  setState(() => _selectedFilter = value);
                },
              ),
            ),
        ],
      ),
    );
  }

  /// A phone's All view, after Flow's music search: the top result as a card
  /// of its own, then a section per kind (Songs, Artists, Albums, Playlists),
  /// each a few rows; a section's title opens that kind alone.
  List<Widget> _flowAllResults(RankedSearchResults ranked, Color themeColor) {
    final top = ranked.topResult;
    final topId = top?.data.id;
    final topSongs = ranked.songs
        .where((s) => !(top?.type == 'song' && s.id == topId))
        .take(5)
        .toList();
    final artists = ranked.artists
        .where((a) => !(top?.type == 'artist' && a.id == topId))
        .take(3)
        .toList();
    final albums = ranked.albums
        .where((a) => !(top?.type == 'album' && a.id == topId))
        .take(3)
        .toList();
    final playlists = ranked.playlists
        .where((p) => !(top?.type == 'playlist' && p.id == topId))
        .take(3)
        .toList();
    Widget header(String title, String filter) => SliverToBoxAdapter(
          child: HubTitle(title, onSeeAll: () {
            FocusScope.of(context).unfocus();
            setState(() => _selectedFilter = filter);
          }),
        );
    return [
      if (top != null) ...[
        const SliverToBoxAdapter(child: HubTitle('Top result')),
        SliverToBoxAdapter(child: _topResultCard(top.type, top.data, themeColor)),
      ],
      if (topSongs.isNotEmpty) ...[
        header('Songs', 'Tracks'),
        _rowsSliver(context, topSongs.length, (i) => _buildTrackTile(topSongs[i], topSongs, i, themeColor)),
      ],
      if (artists.isNotEmpty) ...[
        header('Artists', 'Artists'),
        _rowsSliver(context, artists.length, (i) => Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: _buildArtistListItem(artists[i]),
            )),
      ],
      if (albums.isNotEmpty) ...[
        header('Albums', 'Albums'),
        _rowsSliver(context, albums.length, (i) => _buildSwipeableAlbumTile(albums[i], themeColor)),
      ],
      if (playlists.isNotEmpty) ...[
        header('Playlists', 'Playlists'),
        _rowsSliver(context, playlists.length, (i) => _buildPlaylistListTile(playlists[i])),
      ],
    ];
  }

  void _openResult(String type, Song data) {
    FocusScope.of(context).unfocus();
    HapticService.selection();
    _safeNavigate(() {
      switch (type) {
        case 'song':
          ref.read(playerProvider.notifier).playSong(data, source: 'Search');
        case 'artist':
          AppNavigation.push(context, ArtistPage(artist: data), name: AppNavigation.artistTag(data));
        case 'album':
          AppNavigation.push(
            context,
            AlbumPage(
              album: Album(
                id: data.id.replaceFirst('album_', ''),
                title: data.title,
                image: data.image,
                releaseDate: data.releaseDate,
                recordType: 'album',
              ),
              artistName: data.artist,
            ),
          );
        case 'playlist':
          final id = data.id.replaceFirst('playlist_', '');
          AppNavigation.push(
            context,
            PlaylistPage(
              externalId: id,
              externalTitle: data.title,
              externalImage: data.image,
              externalSubtitle: '${data.songCount ?? 0} tracks',
              isAlbumView: false,
            ),
            name: AppNavigation.playlistTag(id),
          );
      }
    });
  }

  /// Flow's TopResultCard: the first hit in a large tonal card, its artwork
  /// (round for an artist) beside its title and what it is; an artist also
  /// gets Shuffle and Radio.
  Widget _topResultCard(String type, Song data, Color themeColor) {
    final tones = AccentTones.of(themeColor);
    final fg = tones.scheme.onPrimaryContainer;
    final isArtist = type == 'artist';
    final subtitle = switch (type) {
      'artist' => 'Artist',
      'song' => 'Song • ${data.displayArtist}',
      'album' => 'Album • ${data.artist}',
      _ => 'Playlist • ${data.artist}',
    };
    Widget button(IconData icon, String label, Color bg, Color fgc, VoidCallback onTap) => Expanded(
          child: Material(
            color: bg,
            shape: const StadiumBorder(),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () {
                HapticService.medium();
                onTap();
              },
              child: SizedBox(
                height: 40,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(icon, size: 20, color: fgc),
                    const SizedBox(width: 8),
                    Text(label, style: TextStyle(color: fgc, fontSize: 14, fontWeight: FontWeight.w500)),
                  ],
                ),
              ),
            ),
          ),
        );
    // Compact: the answer at a glance, without pushing the songs below off
    // the screen; on a computer no wider than a readable row.
    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: DesktopShell.computer(context) ? 560 : double.infinity),
      child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Material(
        color: tones.primaryContainer,
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _openResult(type, data),
          onLongPress: type == 'song' ? () => ContentMenus.showSongMenu(context, data, ref) : null,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              children: [
                Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(isArtist ? 32 : 10),
                      child: AuvyImage(path: data.image, width: 64, height: 64, fit: BoxFit.cover),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(data.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: fg, fontSize: 18, fontWeight: FontWeight.w600, height: 1.2)),
                          const SizedBox(height: 2),
                          Text(subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: fg.withValues(alpha: 0.8), fontSize: 13)),
                        ],
                      ),
                    ),
                    if (type == 'song')
                      IconButton(
                        tooltip: 'More options',
                        icon: Icon(Icons.more_vert_rounded, color: fg),
                        onPressed: () => ContentMenus.showSongMenu(context, data, ref),
                      )
                    else
                      Icon(Icons.chevron_right_rounded, color: fg),
                  ],
                ),
                if (isArtist) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      button(Icons.shuffle_rounded, 'Shuffle', tones.primary, tones.onPrimary, () async {
                        final player = ref.read(playerProvider.notifier);
                        final pool = await ref
                            .read(searchServiceProvider)
                            .getArtistRadioPool(data.id, name: data.title);
                        if (pool.isEmpty) {
                          AnimatedToast.message('No songs found for ${data.title}');
                          return;
                        }
                        final queue = [...pool]..shuffle();
                        player.playSong(queue.first,
                            newQueue: queue, index: 0, source: 'Search', locationName: data.title);
                      }),
                      const SizedBox(width: 8),
                      button(Icons.radio_rounded, 'Radio', tones.scheme.secondaryContainer,
                          tones.scheme.onSecondaryContainer, () async {
                        final queued = await ref.read(playerProvider.notifier).startArtistRadio(
                              artistId: data.id,
                              artistName: data.title,
                            );
                        if (queued == 0) AnimatedToast.message('No radio available for ${data.title}');
                      }),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      ),
      ),
    );
  }

// Auvy's section voice: quiet small-caps overlines (same recipe as
// artist_page) — ONE helper for every header on this page.
Widget _sectionHeader(String title, {String? actionLabel, VoidCallback? onAction}) {
  return Padding(
    padding: const EdgeInsets.fromLTRB(20, 28, 20, 12),
    child: Row(
      children: [
        Expanded(
          child: Text(title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AuvyTokens.sectionTitle),
        ),
        if (actionLabel != null && onAction != null)
          GestureDetector(
            onTap: () {
              HapticService.selection();
              onAction();
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Text(actionLabel, style: AuvyTokens.textAction),
            ),
          ),
      ],
    ),
  );
}


Widget _buildSwipeableAlbumTile(Song album, Color themeColor) {
  return _SwipeableAlbumSearchTile(
    album: album,
    onTap: () {
      FocusScope.of(context).unfocus();
      if (_completionsOpen) setState(() => _completionsOpen = false);
      HapticService.selection();
      _safeNavigate(() {
        final a = Album(
          id: album.id.replaceFirst('album_', ''),
          title: album.title,
          image: album.image,
          releaseDate: album.releaseDate,
          recordType: 'album',
        );
        AppNavigation.push(
          context,
          AlbumPage(album: a, artistName: album.artist, fallbackTrack: album),
          name: AppNavigation.albumTag(a),
        );
      },
      );
    },
    onQueue: (pos) async {
      // Capture providers before awaiting so navigating away during the
      // network lookup cannot throw "Cannot use ref after widget was disposed".
      final search = ref.read(searchServiceProvider);
      final player = ref.read(playerProvider.notifier);
      final tracks = await search.getAlbumTracks(album.id.replaceFirst('album_', ''));
      if (tracks.isNotEmpty) {
        player.addListToQueue(tracks);
        // message(), not show(): this follows an await, and every argument
        // show() takes besides the text is discarded anyway. See the note on
        // AnimatedToast.show.
        AnimatedToast.message("Album added to queue");
      }
    },
    onFavorite: (pos) {
      final albumModel = Album(
        id: album.id.replaceFirst('album_', ''),
        title: album.title,
        image: album.image,
        releaseDate: album.releaseDate,
        recordType: 'album',
      );
      ref.read(libraryProvider.notifier).toggleAlbumLike(albumModel, album.artist);
      final isLiked = ref.read(libraryProvider.notifier).isAlbumLiked(album.title);
      AnimatedToast.show(
        context,
        text: isLiked ? "Added to Liked Albums" : "Removed from Liked Albums",
        icon: isLiked ? Icons.favorite : Icons.favorite_border,
        color: themeColor,
        startOffset: pos,
      );
    },
  );
}


Widget _buildTrackTile(Song song, List<Song> allSongs, int index, Color themeColor) {
return TweenAnimationBuilder<double>(
  key: ValueKey('search_anim_${song.id}'), // Crucial for performance and correctness
  duration: Duration(milliseconds: 300 + (index.clamp(0, 6) * 50)),
  tween: Tween(begin: 0.0, end: 1.0),
  builder: (context, value, child) => Opacity(
    opacity: value,
    child: Transform.translate(
      offset: Offset(0, 15 * (1 - value)),
      child: child,
    ),
  ),
  child: _SwipeableSearchTile(
    key: ValueKey('search_tile_${song.id}'),
    song: song,
    onTap: () {
      FocusScope.of(context).unfocus();
      // A computer's completions follow this, not focus: a song played from
      // them (or below them) closes them.
      if (_completionsOpen) setState(() => _completionsOpen = false);
      HapticService.selection();
      _safeNavigate(() {
      ref.read(playerProvider.notifier).playSong(
        song,
        source: "Search",
      );
      },
      );
    },
    onQueue: (pos) {
      HapticService.medium();
      final wasAdded = ref.read(playerProvider.notifier).toggleQueue(song);
      AnimatedToast.show(context, text: wasAdded ? "Added to queue" : "Removed from queue", icon: wasAdded ? Icons.queue_music : Icons.remove_circle_outline, color: themeColor, startOffset: pos);
    },
    onPlaylist: (pos) => _handleAddToPlaylist(context, ref, song, pos),
    ),
  );
}

  // Helper to build artist list item (horizontal)
  Widget _buildArtistListItem(Song artist) {
    return InkWell(
      onTap: () {
      FocusScope.of(context).unfocus();
      if (_completionsOpen) setState(() => _completionsOpen = false);
      HapticService.selection(); //
      _safeNavigate(() {
        AppNavigation.push(context, ArtistPage(artist: artist),
            name: AppNavigation.artistTag(artist));
        },
      );
      },
      child: Row(
        children: [
          ClipOval(
            child: AuvyImage(
              path: artist.image,
              width: 56,
              height: 56,
              fit: BoxFit.cover,
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  artist.title,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w500,
                    fontSize: AuvyTokens.fontLg,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const Text(
                  "Artist",
                  style: TextStyle(color: Colors.white54, fontSize: AuvyTokens.fontSm),
                ),
              ],
            ),
          ),
          const Icon(Icons.chevron_right, color: Colors.white54),
        ],
      ),
    );
  }

  // CHANGE 6: Playlist list tile builder
  Widget _buildPlaylistListTile(Song playlist) {
    return ListTile(
      // Vertical from the density setting, not a literal. A ListTile's own
      // contentPadding REPLACES the themed one, so a hardcoded 8 here pinned the
      // row height at every density. See AppDensity for why that made the whole
      // setting look broken everywhere except the album page.
      contentPadding: EdgeInsets.symmetric(
          horizontal: 16, vertical: densityNow.rowVerticalPadding),
      leading: ClipRRect(
        borderRadius: BorderRadius.circular(ListeningPolicy.roundArtwork(8)),
        child: AuvyImage(
            path: playlist.image,
            width: densityNow.artwork(56),
            height: densityNow.artwork(56),
            fit: BoxFit.cover),
      ),
      title: Text(
        playlist.title,
        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w500),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        (playlist.songCount != null && playlist.songCount! > 0)
            ? "Playlist • ${playlist.songCount} tracks"
            : "Playlist • ${playlist.artist}",
        style: const TextStyle(color: Colors.white54, fontSize: AuvyTokens.fontSm),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      onTap: () {
        FocusScope.of(context).unfocus();
        HapticService.selection();
        _safeNavigate(() {
        AppNavigation.push(
          context,
          PlaylistPage(
            externalId: playlist.id.replaceFirst('playlist_', ''),
            externalTitle: playlist.title,
            externalImage: playlist.image,
            externalSubtitle: "${playlist.songCount ?? 0} tracks",
            isAlbumView: false,
          ),
          name: AppNavigation.playlistTag(playlist.id.replaceFirst('playlist_', '')),
        );
        });
      },
    );
  }

  Widget _buildSliverSkeleton() {
    return SliverPadding(
      padding: const EdgeInsets.all(16),
      sliver: _rowsSliver(context, 8, (index) => Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Row(children: [
              const SkeletonLoader(width: 56, height: 56, borderRadius: 8),
              const SizedBox(width: 16),
              // Sized from the row, not the window: on a computer the rows sit
              // in columns, and half the window overflowed one.
              Expanded(
                child: LayoutBuilder(
                  builder: (context, box) =>
                      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    SkeletonLoader(width: box.maxWidth * 0.7, height: 16),
                    const SizedBox(height: 8),
                    SkeletonLoader(width: box.maxWidth * 0.42, height: 12),
                  ]),
                ),
              ),
            ]),
          )),
    );
  }

  Widget _buildSearchBar(Color themeColor) {
    final bar = Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      // Rebuilds only on focus flips — drives the pill's accent treatment.
      child: AnimatedBuilder(
        animation: _searchFocusNode,
        builder: (context, child) {
          final focused = _searchFocusNode.hasFocus;
          // The computer layout: an input's radius and a neutral focus ring,
          // no coloured glow.
          // Flow's search bar: 56 tall, fully round, one surface step up, no
          // outline or glow (a little lighter while typing).
          return AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOut,
            height: 56,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: focused ? 0.12 : 0.09),
              borderRadius: BorderRadius.circular(28),
            ),
            child: child,
          );
        },
        child: TextField(
          controller: _searchController,
          focusNode: _searchFocusNode,
          // The hint and the typed text sit in the middle of the pill, between
          // the two 48 px icons, whichever icon is showing: without this the
          // text was placed by its padding alone and sat off centre.
          textAlignVertical: TextAlignVertical.center,
          onChanged: _onSearchChanged,
          textInputAction: TextInputAction.search, // Keyboard shows "Search"
          onSubmitted: (query) {
            if (_openIfMusicLink(query)) return;
            if (query.trim().isNotEmpty) {
              HapticService.medium();
              // Save to history only when submitted from the search box.
              ref.read(searchProvider.notifier).saveSearch(query);

              String type = _selectedFilter == 'All' ? 'all' : _selectedFilter.toLowerCase().substring(0, _selectedFilter.length - 1);
              ref.read(searchProvider.notifier).performSearch(query, type: type);
              _completionsOpen = false;
              FocusScope.of(context).unfocus();
            }
          },
          style: AuvyTokens.field(const TextStyle(color: Colors.white, fontSize: AuvyTokens.fontLg)),
          decoration: InputDecoration(
            // Says that a link works here too: a pasted Spotify, Apple Music or
            // YouTube link opens it (see _openIfMusicLink).
            hintText: "Search, or paste a music link",
            // Same size as the typed text, so neither jumps when one replaces the other.
            hintStyle: AuvyTokens.field(const TextStyle(color: Colors.white60, fontSize: AuvyTokens.fontLg)),
            hintMaxLines: 1,
            isDense: true,
            prefixIcon: const Icon(Icons.search_rounded, color: Colors.white38),
            prefixIconConstraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            suffixIconConstraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            suffixIcon: _searchController.text.isNotEmpty
                ? IconButton(
                    tooltip: 'Clear search',
                    icon: const Icon(Icons.close_rounded, color: Colors.white38),
                    onPressed: () {
                      _searchController.clear();
                      _lastSearchText = '';
                      _completionsOpen = false;
                      ref.read(searchProvider.notifier).performSearch("");
                      setState(() {});
                    },
                  )
                // Idle state: the song recognition button. Tap = microphone (music in the room);
                // long-press = capture this device's audio (playing in another app). One control
                // for both, since the mic is what people use most. An InkWell handles both
                // gestures itself; a GestureDetector around an IconButton would lose the
                // long-press to the button's own tap recognizer.
                : Semantics(
                    button: true,
                    label: Platform.isAndroid
                        ? "Identify song. Hold to capture this device's audio."
                        : 'Identify song.',
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () => showSongRecognitionSheet(context),
                      onLongPress: Platform.isAndroid
                          ? () => showSongRecognitionSheet(context,
                              source: ListenSource.device)
                          : null,
                      child: Padding(
                        // Keeps the 48dp minimum touch target the IconButton gave
                        // for free.
                        padding: const EdgeInsets.all(12),
                        // A neutral glyph rather than the Shazam logo: Auvy has no agreement with
                        // Shazam/Apple, so it shouldn't carry their trademark.
                        child: Icon(
                          Icons.graphic_eq_rounded,
                          size: 21,
                          color: themeColor.withOpacity(0.9),
                        ),
                      ),
                    ),
                  ),
            border: InputBorder.none,
            contentPadding: const EdgeInsets.symmetric(vertical: 14),
          ),
        ),
      ),
    );
    // A phone: Flow's plain top bar over the search bar.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(20, 12, 20, 10),
          child: Text('SEARCH',
              style: TextStyle(color: AuvyTokens.textPrimary, fontSize: 22, fontWeight: FontWeight.w400)),
        ),
        bar,
      ],
    );
  }

  // Search always shows one blended list; the results view groups Top Results /
  // Other across types. `_selectedFilter` stays at 'All'.

  // Idle state: moods, then recent searches. Both work with no network. (Artist
  // rails built from playback history had no real artist images to show, so there
  // isn't one.)

  /// Recent searches, shown while the field is focused and still empty: the
  /// moment the listener is about to type, which is when a past query is a
  /// shortcut rather than clutter.
  Widget _buildRecentSearches(SearchState state, Color themeColor) {
    final recent = state.recentQueries.take(12).toList();
    if (recent.isEmpty) {
      return SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 0),
          child: Text('Search songs, artists and albums, or paste a music link',
              style: TextStyle(color: Colors.white.withOpacity(0.55), fontSize: AuvyTokens.fontSm)),
        ),
      );
    }
    // Rows, not a chip cloud: as history accumulates, wrapped pills reflow
    // into an untidy block; rows stay aligned and keep the remove button in a
    // fixed place. In columns on a computer.
    return SliverMainAxisGroup(slivers: [
      SliverToBoxAdapter(
        child: _sectionHeader(
          "Recent searches",
          actionLabel: "Clear all",
          onAction: () => ref.read(searchProvider.notifier).clearHistory(),
        ),
      ),
      _rowsSliver(context, recent.length, (i) => _buildRecentRow(recent[i])),
    ]);
  }

  /// YouTube Music's query completions for what's typed. Shows nothing while
  /// loading or on error, so nothing flickers next to the field as you type;
  /// suggestions are an accelerator, and their absence should be silent.
  Widget _buildSuggestions(Color themeColor) {
    // Only while the field has focus: after a search is submitted they'd just push
    // results down. Both submit paths unfocus, so this gives the right behaviour both
    // ways, and tapping the field again brings them back. Rebuilt via the focus
    // listener registered in initState.
    final shownHere = DesktopShell.computer(context) ? _completionsOpen : _searchFocusNode.hasFocus;
    if (!shownHere) {
      return const SliverToBoxAdapter(child: SizedBox.shrink());
    }

    final query = _searchController.text;
    final async = ref.watch(searchSuggestionsProvider(query));
    final items = async.asData?.value ?? const <String>[];

    // Drop a completion identical to what is already typed — it would look like
    // a row that does nothing.
    final shown = items
        .where((s) => s.toLowerCase() != query.trim().toLowerCase())
        .take(6)
        .toList();
    // Songs, artists and albums already: one click plays or opens them.
    final things =
        ref.watch(searchSuggestionItemsProvider(query)).asData?.value ??
            const <({String kind, Song song})>[];
    if (shown.isEmpty && things.isEmpty) {
      return const SliverToBoxAdapter(child: SizedBox.shrink());
    }
    final songs = [for (final t in things) if (t.kind == 'track') t.song];

    return SliverToBoxAdapter(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _rowsBox(context, shown.length, (i) => _buildSuggestionRow(shown[i], themeColor)),
          for (final t in things)
            KeyedSubtree(
              key: ValueKey('suggest_item_${t.song.id}'),
              child: switch (t.kind) {
                'artist' => Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: _buildArtistListItem(t.song),
                  ),
                'album' => _buildSwipeableAlbumTile(t.song, themeColor),
                _ => _buildTrackTile(t.song, songs, songs.indexOf(t.song), themeColor),
              },
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 6, 20, 10),
            child: Divider(color: Colors.white.withOpacity(0.07), height: 1),
          ),
        ],
      ),
    );
  }

  Widget _buildSuggestionRow(String suggestion, Color themeColor) {
    return InkWell(
      // Same handler as a history row: fills the field, runs the search, and
      // records it, so a suggestion the user acted on becomes history like any
      // other query rather than being a special case.
      onTap: () => _handleRecentSearchTap(suggestion),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 12, 12),
        child: Row(
          children: [
            Icon(Icons.search_rounded,
                size: 18, color: themeColor.withOpacity(0.75)),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                suggestion,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    color: Colors.white,
                    fontSize: AuvyTokens.fontMd,
                    fontWeight: FontWeight.w500),
              ),
            ),
            const SizedBox(width: 10),
            // Fills the field WITHOUT searching, so a suggestion can be used as a
            // starting point to refine — the standard behaviour of this glyph in
            // every search UI, and the reason it points up-left.
            Semantics(
              label: 'Use this suggestion',
              button: true,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  _searchController.text = suggestion;
                  _searchController.selection = TextSelection.fromPosition(
                      TextPosition(offset: suggestion.length));
                  setState(() {});
                },
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: Icon(Icons.north_west_rounded,
                      size: 16, color: Colors.white.withOpacity(0.4)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// One recent-search row: a history glyph, the query, and a button that removes
  /// it. Tapping the row re-runs the search. Full width, so the remove button is
  /// always in the same place and long queries are truncated.
  Widget _buildRecentRow(String query) {
    return InkWell(
      onTap: () => _handleRecentSearchTap(query),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 12, 12),
        child: Row(
          children: [
            Icon(Icons.history_rounded,
                size: 18, color: Colors.white.withOpacity(0.35)),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                query,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    color: Colors.white,
                    fontSize: AuvyTokens.fontMd,
                    fontWeight: FontWeight.w500),
              ),
            ),
            const SizedBox(width: 10),
            // Generous tap target — a 15px glyph alone was easy to miss and easy
            // to hit by accident when it sat inline in a pill.
            Semantics(
              label: 'Remove from search history',
              button: true,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () =>
                    ref.read(searchProvider.notifier).removeHistoryItem(query),
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: Icon(Icons.close_rounded,
                      color: Colors.white.withOpacity(0.35), size: 17),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
  

  /// Delegates to the shared sheet. See [showAddToPlaylistSheet]. Was one of five
  /// hand-rolled copies; this one carried its own create-playlist dialog too.
  void _handleAddToPlaylist(BuildContext context, WidgetRef ref, Song song, Offset tapPos) {
    showAddToPlaylistSheet(context, ref, song, ref.read(themeProvider),
        toastOrigin: tapPos);
  }
}

class _SwipeableSearchTile extends ConsumerWidget {
  final Song song;
  final VoidCallback onTap;
  final Function(Offset) onQueue;
  final Function(Offset) onPlaylist;

  const _SwipeableSearchTile({super.key, required this.song, required this.onTap, required this.onQueue, required this.onPlaylist});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeColor = ref.watch(themeProvider);
    // Show the audio track's square cover + clean title once resolved; playback
    // still targets the original row (onTap) so queue logic is unchanged.
    final display = conformedForDisplay(ref, song);
    // A computer: the row lightens under the mouse (FlowRowSurface); a
    // phone's row as it was.
    return FlowRowSurface(
      enabled: DesktopShell.computer(context),
      child: SwipeActionTile(
      swipeId: song.id,
      onTap: onTap,
      // Press-and-hold opens the song options menu (same ContentMenu as home).
      // HoldToOpen inside SwipeActionTile fires the haptic as the charge lands.
      onLongPress: () => ContentMenus.showSongMenu(context, song, ref),
      flyImageUrl: display.image,
      // Queue is the LEFT pill on every page. See _SwipeableAlbumTrackTile.
      leftAction: SwipeAction(
        icon: Icons.queue_music_rounded,
        label: "Queue",
        color: const Color(0xFFFFD740),
        flyToMiniPlayer: true,
        flyRemoves: () =>
            ref.read(playerProvider.notifier).isPendingInQueue(song),
        onTap: (pos) => onQueue(pos),
      ),
      rightAction: SwipeAction(
        icon: Icons.playlist_add_rounded,
        label: "Playlist",
        color: themeColor,
        onTap: (pos) => onPlaylist(pos),
      ),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        // The current song's row is lit, the same as everywhere.
        color: watchIsCurrentRow(ref,
              rowId: song.id,
              altId: display.id,
              title: display.title,
              artist: song.displayArtist,
              duration: song.duration)
            ? nowPlayingRowFill(ref)
            : Colors.transparent,
        child: ListTile(
          leading: Stack(
            children: [
              // Scaled: the cover is the row's real height floor, so trimming
              // padding alone could not make a compact row compact.
              AuvyImage(
                  path: display.image,
                  width: densityNow.artwork(56),
                  height: densityNow.artwork(56),
                  borderRadius: 8),
              NowPlayingArtOverlay(
                  rowId: song.id,
                  altId: display.id,
                  title: display.title,
                  artist: song.displayArtist,
                  duration: song.duration,
                  barSize: 12,
                  // The cover's own size and corners: a fixed box stuck out
                  // past a density-scaled cover like a shadow.
                  size: densityNow.artwork(56),
                  borderRadius: ListeningPolicy.roundArtwork(8)),
            ],
          ),
          title: Row(
            children: [
              Expanded(
                child: NowPlayingTitle(
                  title: display.title,
                  rowId: song.id,
                  altId: display.id,
                  artist: song.displayArtist,
                  duration: song.duration,
                  style: const TextStyle(color: Colors.white, fontSize: AuvyTokens.fontLg, fontWeight: FontWeight.w500),
                ),
              ),
            ],
          ),
          // EXPLICIT marker beside the artist. `ExplicitBadge` already existed in
          // the codebase but was never used ANYWHERE, so `Song.isExplicit` was
          // parsed, carried and stored, then never shown outside the song-details
          // sheet. That's why explicit and clean editions looked identical in
          // search results.
          subtitle: Row(
            children: [
              ExplicitBadge(isExplicit: song.isExplicit == true, size: 13),
              Expanded(
                child: Text(
                  song.displayArtist,
                  style: const TextStyle(color: Colors.white54, fontSize: AuvyTokens.fontSm),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          // Stream/view count (e.g. "12M plays") when YouTube exposes it —
          // matches the album page. The options menu opens on press-and-hold
          // (long-press on the whole tile, wired below).
          trailing: withSwipeHover(() {
            final v = watchTrackViews(ref, song.id, song.viewCount);
            return v == null
                ? null
                : Text(v,
                    style: TextStyle(
                        color: Colors.white.withOpacity(0.72), fontSize: AuvyTokens.fontXs));
          }()),
        ),
      ),
    ));
  }

}

class _SwipeableAlbumSearchTile extends ConsumerWidget {
  final Song album;
  final VoidCallback onTap;
  final Function(Offset) onQueue;
  final Function(Offset) onFavorite;

  const _SwipeableAlbumSearchTile({
    required this.album,
    required this.onTap,
    required this.onQueue,
    required this.onFavorite,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeColor = ref.watch(themeProvider);

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 2),
      child: FlowRowSurface(
        child: SwipeActionTile(
          swipeId: album.id,
          onTap: onTap,
          enableTapShrink: true,
          flyImageUrl: album.image,
          // Queue is the LEFT pill on every page. See _SwipeableAlbumTrackTile.
          leftAction: SwipeAction(
            icon: Icons.queue_music_rounded,
            label: "Queue",
            color: const Color(0xFFFFD740),
            flyToMiniPlayer: true,
            onTap: (pos) => onQueue(pos),
          ),
          rightAction: SwipeAction(
            icon: Icons.favorite,
            label: "Like",
            color: themeColor,
            onTap: (pos) => onFavorite(pos),
          ),
          child: Container(
            color: Colors.transparent,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(ListeningPolicy.roundArtwork(8)),
                  child: AuvyImage(
                    path: album.image,
                    width: 56,
                    height: 56,
                    fit: BoxFit.cover,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        album.title,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w500,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        "Album • ${album.artist}",
                        style: const TextStyle(
                          color: Colors.white54,
                          fontSize: AuvyTokens.fontSm,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                const SwipeHoverSlot(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// [count] rows a phone lists one under another; on a computer dealt into as
/// many columns as fit (about 480 each, at most three), so a wide window
/// shows more of them rather than wider rows. Rows keep their own heights.
Widget _rowsBox(BuildContext context, int count, Widget Function(int) row) {
  if (!DesktopShell.computer(context)) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [for (var i = 0; i < count; i++) row(i)]);
  }
  return LayoutBuilder(builder: (context, box) {
    final cols = (box.maxWidth / 480).floor().clamp(1, 3);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var c = 0; c < cols; c++)
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [for (var i = c; i < count; i += cols) row(i)],
            ),
          ),
      ],
    );
  });
}

/// [_rowsBox] as a sliver: a lazy list on a phone.
Widget _rowsSliver(BuildContext context, int count, Widget Function(int) row) {
  if (!DesktopShell.computer(context)) {
    return SliverList(delegate: SliverChildBuilderDelegate((_, i) => row(i), childCount: count));
  }
  return SliverToBoxAdapter(child: _rowsBox(context, count, row));
}
