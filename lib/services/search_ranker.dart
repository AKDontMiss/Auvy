import 'dart:math' as math;

import 'package:auvy/data/dummy_data.dart';

/// A single item chosen for the Search "Top results" section.
class RankedTopResult {
  final String type; // 'artist' | 'song' | 'album' | 'playlist'
  final Song data;
  final double score;

  const RankedTopResult({
    required this.type,
    required this.data,
    required this.score,
  });
}

/// Complete ranked & deduplicated result set for a search query.
class RankedSearchResults {
  final RankedTopResult? topResult;
  final List<RankedTopResult> topResults;
  final List<Song> songs;
  final List<Song> artists;
  final List<Song> albums;
  final List<Song> playlists;

  const RankedSearchResults({
    required this.topResult,
    this.topResults = const [],
    required this.songs,
    required this.artists,
    required this.albums,
    required this.playlists,
  });
}

/// Pure, deterministic search ranking and Top Result selection.
///
/// Goals:
///  • Respect what the user actually typed (exact artist, exact song,
///    "<song> <artist>" combined queries, exact album/playlist, diacritics,
///    non-Latin scripts, and small typos).
///  • Respect YouTube Music's own popularity/authority ordering as a strong
///    prior so an obscure artist sharing a hit song's title doesn't hijack Top
///    Result.
///  • Demote unofficial/variant uploads (karaoke, cover, slowed, sped up, 8D,
///    nightcore, remix, live, acoustic, instrumental) unless the user asked for
///    that variant.
///  • Apply personal listening affinity as a gentle tie-breaker rather than a
///    hard override (so playing song B once never outranks an exact search for
///    song A).
///  • Deduplicate near-identical entries within each category.
class SearchRanker {
  SearchRanker._();

  static final RegExp _nonWord = RegExp(r'[^\p{L}\p{N}]+', unicode: true);
  static final RegExp _multiSpace = RegExp(r'\s+');
  static final RegExp _leadingThe = RegExp(r'^the\s+');
  static final RegExp _artistSplit = RegExp(
    r'\s*(?:,|;|&|\+|/|×)\s*|\s+(?:feat\.?|ft\.?|featuring|with|x)\s+',
    caseSensitive: false,
  );
  static final RegExp _featParen = RegExp(
    r'[\(\[](?:feat|ft|featuring|with)\.?[^\)\]]*[\)\]]',
    caseSensitive: false,
  );

  // Variant qualifiers that mark a non-original version unless explicitly queried.
  static final RegExp _heavyVariant = RegExp(
    r'\b(karaoke|cover|tribute|ringtone|8d|nightcore|sped\s*up|speed\s*up|'
    r'slowed|reverb|lullaby|made\s+famous\s+by|originally\s+performed\s+by|'
    r'piano\s+version|music\s+box|chipmunk|bass\s+boosted|mashup|parody)\b',
    caseSensitive: false,
  );
  static final RegExp _softVariant = RegExp(
    r'\b(remix|live|acoustic|unplugged|instrumental|demo|extended|radio\s*edit|vip|bootleg|lo[\-\s]?fi)\b',
    caseSensitive: false,
  );

  // Explicit intent keywords in the user's query.
  static final RegExp _albumIntent = RegExp(
    r'\b(album|ep|lp|soundtrack|ost|deluxe|discography)\b',
    caseSensitive: false,
  );
  static final RegExp _playlistIntent = RegExp(
    r'\b(playlist|mix|essentials|hits|workout|study|chill\s+vibes)\b',
    caseSensitive: false,
  );
  static final RegExp _songIntent = RegExp(
    r'\b(song|track|lyrics|audio|single)\b',
    caseSensitive: false,
  );

  static const Map<String, String> _diacriticMap = {
    'á': 'a', 'à': 'a', 'â': 'a', 'ä': 'a', 'ã': 'a', 'å': 'a', 'ā': 'a', 'ă': 'a', 'ą': 'a',
    'é': 'e', 'è': 'e', 'ê': 'e', 'ë': 'e', 'ē': 'e', 'ĕ': 'e', 'ė': 'e', 'ę': 'e', 'ě': 'e',
    'í': 'i', 'ì': 'i', 'î': 'i', 'ï': 'i', 'ĩ': 'i', 'ī': 'i', 'ĭ': 'i', 'į': 'i', 'ı': 'i',
    'ó': 'o', 'ò': 'o', 'ô': 'o', 'ö': 'o', 'õ': 'o', 'ø': 'o', 'ō': 'o', 'ŏ': 'o', 'ő': 'o',
    'ú': 'u', 'ù': 'u', 'û': 'u', 'ü': 'u', 'ũ': 'u', 'ū': 'u', 'ŭ': 'u', 'ů': 'u', 'ű': 'u', 'ų': 'u',
    'ñ': 'n', 'ń': 'n', 'ņ': 'n', 'ň': 'n',
    'ç': 'c', 'ć': 'c', 'ĉ': 'c', 'ċ': 'c', 'č': 'c',
    'ý': 'y', 'ÿ': 'y', 'ŷ': 'y',
    'ž': 'z', 'ź': 'z', 'ż': 'z',
    'š': 's', 'ś': 's', 'ŝ': 's', 'ş': 's', 'ß': 'ss',
    'ł': 'l', 'ĺ': 'l', 'ļ': 'l', 'ľ': 'l',
    'ř': 'r', 'ŕ': 'r', 'ŗ': 'r',
    'ť': 't', 'ţ': 't', 'ŧ': 't',
    'ď': 'd', 'đ': 'd', 'ð': 'd',
    'ğ': 'g', 'ĝ': 'g', 'ġ': 'g', 'ģ': 'g',
    'æ': 'ae', 'œ': 'oe', 'þ': 'th',
  };

  /// Fold Latin diacritics while preserving all Unicode letters and digits
  /// (so Japanese, Korean, Arabic, Cyrillic, Greek, etc. remain intact).
  static String foldDiacritics(String input) {
    final lower = input.toLowerCase();
    final sb = StringBuffer();
    for (var i = 0; i < lower.length; i++) {
      final ch = lower[i];
      sb.write(_diacriticMap[ch] ?? ch);
    }
    return sb.toString();
  }

  /// Normalized space-separated words (Unicode-safe, diacritic-folded).
  static String normalize(String input) {
    if (input.isEmpty) return '';
    return foldDiacritics(input)
        .replaceAll(_nonWord, ' ')
        .replaceAll(_multiSpace, ' ')
        .trim();
  }

  /// Compact form without spaces for punctuation/spacing-insensitive equality
  /// (e.g. "k-pop" == "kpop", "a.c.d.c" == "acdc", "twenty one pilots").
  static String compact(String normalized) => normalized.replaceAll(' ', '');

  static String _stripLeadingThe(String normalized) =>
      normalized.replaceFirst(_leadingThe, '').trim();

  static List<String> _tokens(String normalized) =>
      normalized.isEmpty ? const [] : normalized.split(' ');

  static Set<String> _variantTokens(String raw) {
    final out = <String>{};
    for (final m in _heavyVariant.allMatches(raw)) {
      out.add(m.group(0)!.toLowerCase().replaceAll(_multiSpace, ' '));
    }
    for (final m in _softVariant.allMatches(raw)) {
      out.add(m.group(0)!.toLowerCase().replaceAll(_multiSpace, ' '));
    }
    return out;
  }

  /// Parse compact view/play strings like "3.2B plays", "450M", "12K", "850"
  /// into an approximate integer count (0 if missing/unparseable).
  static int parsePopularityCount(String raw) {
    if (raw.isEmpty) return 0;
    final m = RegExp(r'(\d+(?:\.\d+)?)\s*([KMB])?', caseSensitive: false)
        .firstMatch(raw.replaceAll(',', ''));
    if (m == null) return 0;
    final n = double.tryParse(m.group(1) ?? '');
    if (n == null || n <= 0) return 0;
    final suffix = (m.group(2) ?? '').toUpperCase();
    return switch (suffix) {
      'B' => (n * 1e9).round(),
      'M' => (n * 1e6).round(),
      'K' => (n * 1e3).round(),
      _ => n.round(),
    };
  }

  /// Small-string bounded Levenshtein distance for typo resilience.
  static int _editDistance(String a, String b, {int maxDist = 2}) {
    if (a == b) return 0;
    if ((a.length - b.length).abs() > maxDist) return maxDist + 1;
    if (a.isEmpty) return b.length;
    if (b.isEmpty) return a.length;

    var prev = List<int>.generate(b.length + 1, (i) => i);
    var curr = List<int>.filled(b.length + 1, 0);
    for (var i = 1; i <= a.length; i++) {
      curr[0] = i;
      var rowMin = i;
      final ca = a.codeUnitAt(i - 1);
      for (var j = 1; j <= b.length; j++) {
        final cost = ca == b.codeUnitAt(j - 1) ? 0 : 1;
        final v = math.min(
          math.min(prev[j] + 1, curr[j - 1] + 1),
          prev[j - 1] + cost,
        );
        curr[j] = v;
        if (v < rowMin) rowMin = v;
      }
      if (rowMin > maxDist) return maxDist + 1;
      final tmp = prev;
      prev = curr;
      curr = tmp;
    }
    return prev[b.length];
  }

  /// Text relevance score of a single field (`title` or `artist name`) against
  /// the normalized query. Returns 0..100.
  static double _fieldMatchScore(String normQuery, String normCandidate) {
    if (normQuery.isEmpty || normCandidate.isEmpty) return 0;
    if (normCandidate == normQuery) return 100;

    final cq = compact(normQuery);
    final cc = compact(normCandidate);
    if (cq.isNotEmpty && cc == cq) return 98;

    // Leading "the " tolerance ("weeknd" ↔ "the weeknd", "beatles" ↔ "the beatles").
    final qNoThe = _stripLeadingThe(normQuery);
    final cNoThe = _stripLeadingThe(normCandidate);
    if (qNoThe.isNotEmpty && qNoThe == cNoThe) return 95;

    // Exact prefix match on whole word boundary ("blinding" → "blinding lights").
    if (normCandidate.startsWith('$normQuery ')) {
      final ratio = (normQuery.length / normCandidate.length).clamp(0.0, 1.0);
      return 74 + 14 * ratio;
    }
    if (normCandidate.startsWith(normQuery)) {
      final ratio = (normQuery.length / normCandidate.length).clamp(0.0, 1.0);
      return 66 + 14 * ratio;
    }

    // Typo tolerance on full candidate (e.g. "weknd" ↔ "weeknd", "coldply" ↔ "coldplay").
    if (cq.length >= 4 && cc.length >= 4) {
      final maxDist = cq.length >= 7 ? 2 : 1;
      final d = _editDistance(cq, cc, maxDist: maxDist);
      if (d <= maxDist) {
        return d == 1 ? 82 : 70;
      }
      if (qNoThe.isNotEmpty && cNoThe.isNotEmpty) {
        final dNoThe = _editDistance(compact(qNoThe), compact(cNoThe), maxDist: maxDist);
        if (dNoThe <= maxDist) {
          return dNoThe == 1 ? 78 : 66;
        }
      }
    }

    // Whole-word substring containment.
    if (' $normCandidate '.contains(' $normQuery ')) {
      final ratio = (normQuery.length / normCandidate.length).clamp(0.0, 1.0);
      return 56 + 16 * ratio;
    }

    // Token coverage (with 1-edit typo forgiveness on longer tokens).
    final qTokens = _tokens(normQuery);
    final cTokens = _tokens(normCandidate);
    if (qTokens.isEmpty || cTokens.isEmpty) return 0;

    var matched = 0.0;
    for (final qt in qTokens) {
      if (cTokens.contains(qt)) {
        matched += 1.0;
      } else if (qt.length >= 3 && cTokens.any((ct) => ct.startsWith(qt))) {
        matched += 0.78;
      } else if (qt.length >= 5 &&
          cTokens.any((ct) => _editDistance(qt, ct, maxDist: 1) <= 1)) {
        matched += 0.72;
      }
    }
    final coverage = matched / qTokens.length;
    if (coverage <= 0) return 0;
    // Reward higher precision (fewer unrelated extra tokens in candidate).
    final precision = (matched / cTokens.length).clamp(0.0, 1.0);
    return coverage * 54 + precision * 14;
  }

  /// Score a song/album/playlist where the user may have typed just the title,
  /// just the artist, OR "<title> <artist>" / "<artist> <title>".
  static double _titleAndArtistMatchScore(
    String normQuery,
    String rawTitle,
    String rawArtist,
  ) {
    // Strip "(feat. ...)" when evaluating core title equality so searching
    // "Dusk Till Dawn" still exact-matches "Dusk Till Dawn (feat. Sia)".
    final coreTitle = normalize(rawTitle.replaceAll(_featParen, ' '));
    final fullTitle = normalize(rawTitle);
    final normArtist = normalize(rawArtist);

    var best = math.max(
      _fieldMatchScore(normQuery, fullTitle),
      coreTitle.isNotEmpty ? _fieldMatchScore(normQuery, coreTitle) : 0.0,
    );

    // Combined "<title> <artist>" or "<artist> <title>" matching.
    if (normArtist.isNotEmpty && fullTitle.isNotEmpty) {
      final qTokens = _tokens(normQuery);
      if (qTokens.length >= 2) {
        final titleTokens = _tokens(fullTitle).toSet();
        final artistTokens = _tokens(normArtist).toSet();
        var titleHits = 0;
        var artistHits = 0;
        var covered = 0.0;

        for (final qt in qTokens) {
          final inTitle = titleTokens.contains(qt) ||
              (qt.length >= 4 &&
                  titleTokens.any((t) =>
                      t.startsWith(qt) || _editDistance(qt, t, maxDist: 1) <= 1));
          final inArtist = artistTokens.contains(qt) ||
              (qt.length >= 4 &&
                  artistTokens.any((t) =>
                      t.startsWith(qt) || _editDistance(qt, t, maxDist: 1) <= 1));
          if (inTitle) titleHits++;
          if (inArtist) artistHits++;
          if (inTitle || inArtist) covered += 1.0;
        }

        // Only count as a combined title+artist hit if BOTH sides contributed.
        if (titleHits > 0 && artistHits > 0) {
          final coverage = covered / qTokens.length;
          // Did the query cover almost the entire core title?
          final coreTokens = _tokens(coreTitle.isNotEmpty ? coreTitle : fullTitle);
          final coreRatio = coreTokens.isEmpty
              ? 0.0
              : (titleHits / coreTokens.length).clamp(0.0, 1.0);
          final combined = coverage * 80 + coreRatio * 18;
          if (combined > best) best = combined;
        }
      }
    }

    // Artist-only query (e.g. searching "The Weeknd"): songs by that artist are
    // relevant, though slightly below an exact title match or the Artist entity.
    if (normArtist.isNotEmpty) {
      final artistOnly = _fieldMatchScore(normQuery, normArtist) * 0.58;
      if (artistOnly > best) best = artistOnly;
    }

    return best;
  }

  /// Position prior from YouTube Music's own ranking (0-indexed).
  static double _rankPrior(int index) {
    if (index <= 0) return 38;
    if (index == 1) return 26;
    if (index == 2) return 19;
    if (index == 3) return 14;
    if (index == 4) return 10;
    return math.max(0.0, 9.0 - (index - 4) * 0.9);
  }

  /// Popularity bonus from play/view counts (log-scaled, capped at +16).
  static double _popularityBonus(Song item) {
    final views = parsePopularityCount(item.viewCount);
    if (views <= 0) return 0;
    // 10K → ~4, 1M → ~9, 100M → ~13, 1B+ → ~16
    final log10 = math.log(views) / math.ln10;
    return ((log10 - 2.0) * 2.2).clamp(0.0, 16.0);
  }

  /// Adjustment for unofficial/variant tracks:
  ///  • When the user did NOT ask for a variant, penalize covers/karaoke/slowed/
  ///    sped-up/remixes so the original recording wins.
  ///  • When the user DID ask for a variant (e.g. "Blinding Lights slowed" or
  ///    "Yellow acoustic"), reward items that actually contain the requested
  ///    variant and don't penalize natural companions like "reverb" alongside
  ///    "slowed".
  static double _variantAdjustment(String query, String title, String artist) {
    final qVariants = _variantTokens(query);
    final titleVariants = _variantTokens(title);
    final itemVariants = _variantTokens('$title $artist');

    if (qVariants.isNotEmpty) {
      final matched = qVariants.intersection(itemVariants);
      if (matched.isNotEmpty) {
        return 24.0;
      }
      // User explicitly asked for a variant, and this candidate isn't it.
      return 0.0;
    }

    if (itemVariants.isEmpty) return 0;
    var penalty = 0.0;
    for (final v in itemVariants) {
      final inTitle = titleVariants.contains(v);
      if (_heavyVariant.hasMatch(v)) {
        penalty += inTitle ? 34 : 20;
      } else {
        penalty += inTitle ? 16 : 8;
      }
    }
    return -math.min(penalty, 48.0);
  }

  /// An id without YouTube's browse prefix for playlists ("VL…"), so a
  /// playlist matches whichever form it was listed under.
  static String _bareId(String id) =>
      id.startsWith('VL') && id.length > 2 ? id.substring(2) : id;

  static String _primaryArtist(String artist) {
    final first = artist
        .split(_artistSplit)
        .map((s) => s.trim())
        .firstWhere((s) => s.isNotEmpty, orElse: () => artist.trim());
    return normalize(first);
  }

  static List<Song> _dedupeSongs(List<Song> items, {bool preferExplicit = true}) {
    final seenIds = <String>{};
    final seenKeyIndex = <String, int>{};
    final out = <Song>[];
    for (final s in items) {
      if (s.id.isNotEmpty && !seenIds.add(s.id)) continue;
      final coreTitle = normalize(s.title.replaceAll(_featParen, ' '));
      final artistKey = _primaryArtist(s.artist);
      final variants = (_variantTokens(s.title).toList()..sort()).join(',');
      // Unless the user explicitly searched for a clean/censored edit, collapse
      // clean/explicit twins onto the explicit master in place (preserving the
      // twin's highest rank slot so a clean upload at #0 never shadows the
      // explicit master at #1..#N).
      final sig = preferExplicit
          ? '$coreTitle|$artistKey|$variants'
          : '$coreTitle|$artistKey|$variants|${s.isExplicit == true ? 'E' : 'C'}';
      if (coreTitle.isNotEmpty && artistKey.isNotEmpty) {
        final existingIdx = seenKeyIndex[sig];
        if (existingIdx != null) {
          if (preferExplicit &&
              s.isExplicit == true &&
              out[existingIdx].isExplicit != true) {
            out[existingIdx] = s;
          }
          continue;
        }
        seenKeyIndex[sig] = out.length;
      }
      out.add(s);
    }
    return out;
  }

  static List<Song> _dedupeByIdAndName(
    List<Song> items, {
    bool includeArtist = false,
    bool preferExplicit = false,
  }) {
    final seenIds = <String>{};
    final seenKeyIndex = <String, int>{};
    final out = <Song>[];
    for (final item in items) {
      if (item.id.isNotEmpty && !seenIds.add(item.id)) continue;
      final nameKey = normalize(item.title);
      final key = includeArtist ? '$nameKey|${_primaryArtist(item.artist)}' : nameKey;
      if (nameKey.isNotEmpty) {
        final existingIdx = seenKeyIndex[key];
        if (existingIdx != null) {
          if (preferExplicit &&
              item.isExplicit == true &&
              out[existingIdx].isExplicit != true) {
            out[existingIdx] = item;
          }
          continue;
        }
        seenKeyIndex[key] = out.length;
      }
      out.add(item);
    }
    return out;
  }

  /// Rank all four scopes and pick the single best Top Result.
  static RankedSearchResults rank({
    required String query,
    required List<Song> songs,
    required List<Song> artists,
    required List<Song> albums,
    required List<Song> playlists,
    Map<String, double> trackAffinities = const {},
    Map<String, String>? youtubeTop,
  }) {
    // YouTube Music's own Top result (its unfiltered search's card): a strong
    // vote for what was meant, weighed with the text match rather than
    // obeyed, so a typo-tolerant or exact match can still win.
    final topId = _bareId(youtubeTop?['id'] ?? '');
    final topKind = youtubeTop?['kind'] ?? '';
    bool isTop(Song s, String kind) =>
        topId.isNotEmpty && topKind == kind && _bareId(s.id) == topId;
    final trimmedQuery = query.trim();
    final normQuery = normalize(trimmedQuery);
    final wantsAlbum = _albumIntent.hasMatch(trimmedQuery);
    final wantsPlaylist = _playlistIntent.hasMatch(trimmedQuery);
    final wantsSong = _songIntent.hasMatch(trimmedQuery);
    final wantsClean = RegExp(
      r'\b(clean|censored|radio\s+edit|edited)\b',
      caseSensitive: false,
    ).hasMatch(trimmedQuery);

    // Strip intent filler words ("album", "song", "playlist") for text scoring
    // so "after hours album" matches album "After Hours" cleanly.
    final cleanQueryForMatch = normalize(
      trimmedQuery
          .replaceAll(RegExp(r'\b(album|playlist|song|track|artist)\b', caseSensitive: false), ' '),
    );
    final matchQuery = cleanQueryForMatch.isNotEmpty ? cleanQueryForMatch : normQuery;

    // 1. Score & sort songs (keep YouTube's strong order while lifting exact
    // matches, demoting unrequested covers/remixes, and applying gentle affinity).
    final scoredSongs = <({Song item, double score, int index})>[];
    for (var i = 0; i < songs.length; i++) {
      final s = songs[i];
      final match = _titleAndArtistMatchScore(matchQuery, s.title, s.artist);
      final prior = _rankPrior(i);
      final pop = _popularityBonus(s);
      final variantAdj = _variantAdjustment(trimmedQuery, s.title, s.artist);
      final affinityRaw = trackAffinities[s.id] ?? 0.0;
      // Gentle tie-breaker (max +12): helps familiar tracks bubble up among
      // peer results without ever overriding a better text match.
      final affinityBonus = affinityRaw > 0.25
          ? ((affinityRaw - 0.25) * 16.0).clamp(0.0, 12.0)
          : 0.0;
      final intentBonus = wantsSong ? 14.0 : 0.0;
      final audioBonus = s.isMusicVideo ? -8.0 : 3.0;
      final explicitBonus = (!wantsClean && s.isExplicit == true) ? 10.0 : 0.0;
      final topBonus = isTop(s, 'track') ? 18.0 : 0.0;
      scoredSongs.add((
        item: s,
        score: match +
            prior +
            pop +
            affinityBonus +
            intentBonus +
            audioBonus +
            explicitBonus +
            variantAdj +
            topBonus,
        index: i,
      ));
    }
    scoredSongs.sort((a, b) {
      final cmp = b.score.compareTo(a.score);
      return cmp != 0 ? cmp : a.index.compareTo(b.index);
    });
    final rankedSongs = _dedupeSongs(
      scoredSongs.map((e) => e.item).toList(),
      preferExplicit: !wantsClean,
    );

    // 2. Score & sort artists.
    final scoredArtists = <({Song item, double score, double match, int index})>[];
    for (var i = 0; i < artists.length; i++) {
      final a = artists[i];
      final match = _fieldMatchScore(matchQuery, normalize(a.title));
      final prior = _rankPrior(i);
      final variantAdj = _variantAdjustment(trimmedQuery, a.title, '');
      scoredArtists.add((
        item: a,
        score: match + prior + variantAdj + (isTop(a, 'artist') ? 18.0 : 0.0),
        match: match,
        index: i,
      ));
    }
    scoredArtists.sort((a, b) {
      final cmp = b.score.compareTo(a.score);
      return cmp != 0 ? cmp : a.index.compareTo(b.index);
    });
    final rankedArtists = _dedupeByIdAndName(scoredArtists.map((e) => e.item).toList());

    // 3. Score & sort albums.
    final scoredAlbums = <({Song item, double score, double match, int index})>[];
    for (var i = 0; i < albums.length; i++) {
      final alb = albums[i];
      final match = _titleAndArtistMatchScore(matchQuery, alb.title, alb.artist);
      final prior = _rankPrior(i);
      final variantAdj = _variantAdjustment(trimmedQuery, alb.title, alb.artist);
      final intentBonus = wantsAlbum ? 22.0 : 0.0;
      final explicitBonus = (!wantsClean && alb.isExplicit == true) ? 10.0 : 0.0;
      scoredAlbums.add((
        item: alb,
        score: match + prior + intentBonus + explicitBonus + variantAdj + (isTop(alb, 'album') ? 18.0 : 0.0),
        match: match,
        index: i,
      ));
    }
    scoredAlbums.sort((a, b) {
      final cmp = b.score.compareTo(a.score);
      return cmp != 0 ? cmp : a.index.compareTo(b.index);
    });
    final rankedAlbums = _dedupeByIdAndName(
      scoredAlbums.map((e) => e.item).toList(),
      includeArtist: true,
      preferExplicit: !wantsClean,
    );

    // 4. Score & sort playlists.
    final scoredPlaylists = <({Song item, double score, int index})>[];
    for (var i = 0; i < playlists.length; i++) {
      final pl = playlists[i];
      final match = _titleAndArtistMatchScore(matchQuery, pl.title, pl.artist);
      final prior = _rankPrior(i);
      final intentBonus = wantsPlaylist ? 24.0 : 0.0;
      scoredPlaylists.add((
        item: pl,
        score: match + prior + intentBonus + (isTop(pl, 'playlist') ? 18.0 : 0.0),
        index: i,
      ));
    }
    scoredPlaylists.sort((a, b) {
      final cmp = b.score.compareTo(a.score);
      return cmp != 0 ? cmp : a.index.compareTo(b.index);
    });
    final rankedPlaylists = _dedupeByIdAndName(scoredPlaylists.map((e) => e.item).toList());

    // 5. Pick the single best Top Result across all four scopes.
    final candidates = <RankedTopResult>[];

    if (scoredArtists.isNotEmpty) {
      final best = scoredArtists.first;
      // An exact/near-exact top-ranked artist ("Coldplay", "The Weeknd",
      // "Drake", "Beyonce") is the natural Top Result unless the user
      // explicitly asked for a song/album/playlist or a massively popular
      // exact-titled song clearly dominates an obscure artist.
      var topScore = best.score;
      if (best.match >= 92 && best.index <= 1 && !wantsSong && !wantsAlbum && !wantsPlaylist) {
        topScore += 20;
      } else if (best.match >= 78 && best.index == 0 && !wantsSong && !wantsAlbum && !wantsPlaylist) {
        topScore += 10;
      }
      // Guard against an obscure artist whose name matches a hit song when the
      // top song ALSO has an exact title match + massive play count (e.g.
      // searching "Starboy" or "Dreams"): don't let a lower-ranked artist steal
      // Top Result.
      if (best.index >= 2) {
        topScore -= 14;
      }
      // Hardly the name typed ("Given up on me x i was never there" gave The
      // Weeknd, top of the artist list only for one of the songs in the
      // query): an artist that doesn't match isn't the result, however high
      // YouTube listed it.
      if (best.match < 45) {
        topScore -= 30;
      }
      if (isTop(best.item, 'artist')) topScore += 22;
      candidates.add(RankedTopResult(type: 'artist', data: best.item, score: topScore));
    }

    if (scoredSongs.isNotEmpty && rankedSongs.isNotEmpty) {
      final best = scoredSongs.first;
      final bestItem = rankedSongs.first;
      var topScore = best.score;
      // Exact or combined title+artist song match ("Blinding Lights",
      // "Blinding Lights The Weeknd").
      final songTitleMatch = _fieldMatchScore(
        matchQuery,
        normalize(bestItem.title.replaceAll(_featParen, ' ')),
      );
      if (songTitleMatch >= 95 && best.index <= 2) {
        topScore += 12;
      }
      // If an iconic song has >= 10M plays AND exact-matches the query, boost
      // it so obscure same-named artists don't hijack it.
      if (songTitleMatch >= 95 && parsePopularityCount(bestItem.viewCount) >= 10000000) {
        topScore += 14;
      }
      if (isTop(bestItem, 'track') || isTop(best.item, 'track')) topScore += 22;
      candidates.add(RankedTopResult(type: 'song', data: bestItem, score: topScore));
    }

    if (scoredAlbums.isNotEmpty && rankedAlbums.isNotEmpty) {
      final best = scoredAlbums.first;
      final bestItem = rankedAlbums.first;
      var topScore = best.score;
      // Exact album title match (e.g. "Random Access Memories", "Dark Side of
      // the Moon") — boost when no song has an exact title match (or when the
      // user explicitly asked for an album).
      final topSongExact = scoredSongs.isNotEmpty &&
          _fieldMatchScore(
                matchQuery,
                normalize(scoredSongs.first.item.title.replaceAll(_featParen, ' ')),
              ) >=
              95;
      if (best.match >= 92 && best.index <= 1 && (!topSongExact || wantsAlbum)) {
        topScore += 16;
      }
      if (isTop(bestItem, 'album') || isTop(best.item, 'album')) topScore += 22;
      candidates.add(RankedTopResult(type: 'album', data: bestItem, score: topScore));
    }

    if (scoredPlaylists.isNotEmpty) {
      final best = scoredPlaylists.first;
      // Playlists only win Top Result when explicitly requested or clearly best
      // (no strong artist/song/album match).
      final topScore = best.score - (wantsPlaylist ? 0.0 : 18.0) +
          (isTop(best.item, 'playlist') ? 22.0 : 0.0);
      candidates.add(RankedTopResult(type: 'playlist', data: best.item, score: topScore));
    }

    candidates.sort((a, b) => b.score.compareTo(a.score));

    // 6. Build the multi-item Top Results list (mixed types: songs, artists,
    // albums, playlists) anchored by `candidates.first` so the #1 pick is
    // strictly preserved, followed by other high-confidence hits across scopes.
    final topResults = <RankedTopResult>[];
    if (candidates.isNotEmpty) {
      final best = candidates.first;
      topResults.add(best);
      final seenTop = <String>{'${best.type}:${best.data.id}'};

      // Gather the remaining scope leaders plus the runner-up song & album
      // (deduplicated against the ranked lists so we never surface dupes).
      final pool = <RankedTopResult>[
        ...candidates.skip(1),
      ];
      final rankedSongIds = rankedSongs.map((s) => s.id).toSet();
      final rankedAlbumIds = rankedAlbums.map((a) => a.id).toSet();
      final secondSong = scoredSongs
          .skip(1)
          .where((e) => rankedSongIds.contains(e.item.id))
          .firstOrNull;
      if (secondSong != null) {
        pool.add(RankedTopResult(
          type: 'song',
          data: secondSong.item,
          score: secondSong.score,
        ));
      }
      final secondAlbum = scoredAlbums
          .skip(1)
          .where((e) => rankedAlbumIds.contains(e.item.id))
          .firstOrNull;
      if (secondAlbum != null) {
        pool.add(RankedTopResult(
          type: 'album',
          data: secondAlbum.item,
          score: secondAlbum.score,
        ));
      }

      pool.sort((a, b) => b.score.compareTo(a.score));
      final minScore = math.max(52.0, best.score * 0.54);
      for (final c in pool) {
        if (topResults.length >= 4) break;
        if (c.score < minScore) continue;
        final key = '${c.type}:${c.data.id}';
        if (seenTop.add(key)) {
          topResults.add(c);
        }
      }
    }

    return RankedSearchResults(
      topResult: candidates.isEmpty ? null : candidates.first,
      topResults: topResults,
      songs: rankedSongs,
      artists: rankedArtists,
      albums: rankedAlbums,
      playlists: rankedPlaylists,
    );
  }
}
