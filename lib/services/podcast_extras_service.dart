import 'dart:convert';
import 'package:auvy/core/utils/html_entities.dart';
import 'package:auvy/core/utils/safe_network.dart';
import 'package:auvy/services/http_pool.dart';
import 'package:auvy/services/listening_policy.dart';
import 'package:auvy/data/podcast_model.dart';
import 'package:auvy/data/lyrics_model.dart';

/// Chapters (with ad/sponsor classification) and transcripts for podcast
/// episodes, from Podcasting 2.0 feed extras and show-notes timestamps.
///
/// Only ads baked into the episode and timestamped by the show itself (chapter
/// JSON, or "(00:02:12) Sponsors: …" in the notes) can be marked. Dynamically
/// inserted ads move between downloads, so feed data can't locate them.
class PodcastExtrasService {
  // "Ad", "promo" and "commercial" only as the whole title or a lead-in
  // ("Ads: …", "Ad break", "Commercial break"): anywhere in a title they
  // skipped real chapters ("Rome after 476 AD", "Commercial real estate",
  // "Promo code talk").
  static final RegExp _adTitle = RegExp(
      r'\bsponsor(s|ed|ship)?\b|\badvertis'
      r'|\bad (break|read|spot|segment)s?\b|\bcommercial breaks?\b'
      r'|^\W*(ads?|promos?|commercials?)\W*\d*\W*$'
      r'|^\W*(ads?|promos?)\s*[:\-\u2013\u2014]',
      caseSensitive: false);

  bool _titleIsAd(String title) => _adTitle.hasMatch(title);

  // Chapters

  /// Chapters for [episode]: the `<podcast:chapters>` JSON when present,
  /// otherwise timestamps mined from the show notes. `[]` when neither exists.
  Future<List<PodcastChapter>> getChapters(PodcastEpisode episode) async {
    if (episode.chaptersUrl.isNotEmpty) {
      final fromJson = await _fetchChaptersJson(episode.chaptersUrl);
      if (fromJson.isNotEmpty) return fromJson;
    }
    return parseChaptersFromNotes(episode.description);
  }

  /// Podcast Index chapters format:
  /// `{"chapters":[{"startTime":123.0,"title":"...","endTime":...}, ...]}`.
  Future<List<PodcastChapter>> _fetchChaptersJson(String url) async {
    if (ListeningPolicy.offlineMode || !isPublicHttpUrl(url)) return [];
    try {
      final bytes = await readHttpBytesBounded(
        HttpPool().getClient(),
        Uri.parse(url),
        maxBytes: 4 * 1024 * 1024,
        headers: const {'User-Agent': 'Auvy/1.0'},
        timeout: const Duration(seconds: 10),
      );
      if (bytes == null) return [];
      final data = jsonDecode(utf8.decode(bytes, allowMalformed: true));
      final raw = (data is Map ? data['chapters'] : null) as List? ?? [];
      final chapters = <PodcastChapter>[];
      for (final c in raw) {
        if (c is! Map) continue;
        final startSec = (c['startTime'] as num?)?.toDouble();
        if (startSec == null || !startSec.isFinite || startSec < 0) continue;
        final rawEndSec = (c['endTime'] as num?)?.toDouble();
        final endSec = (rawEndSec != null && rawEndSec.isFinite && rawEndSec >= startSec)
            ? rawEndSec
            : null;
        final title = (c['title'] ?? '').toString().trim();
        chapters.add(PodcastChapter(
          start: Duration(milliseconds: (startSec * 1000).round()),
          end: endSec != null
              ? Duration(milliseconds: (endSec * 1000).round())
              : null,
          title: title.isEmpty ? 'Chapter ${chapters.length + 1}' : title,
          isAd: _titleIsAd(title),
        ));
      }
      chapters.sort((a, b) => a.start.compareTo(b.start));
      return _fillEnds(chapters);
    } catch (_) {
      return [];
    }
  }

  /// Extracts "(00:02:12) Sponsors: AG1…" / "00:02:12 Sponsors" style timestamp
  /// lines from show notes (HTML is fine; tags are stripped first).
  List<PodcastChapter> parseChaptersFromNotes(String notesHtml) {
    if (notesHtml.trim().isEmpty) return [];
    // <br>/<p>/<li> separate lines in HTML notes, so turn them into newlines
    // before stripping tags, or every timestamp ends up on one line.
    var text = notesHtml
        .replaceAll(RegExp(r'<\s*(br|/p|/li|/div|/h\d)\s*/?>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'<[^>]*>'), '')
        .replaceAllMapped(RegExp(r'[^\n]+'), (m) => decodeHtmlEntities(m[0]!));

    // (00:02:12) Title • 00:02:12 Title • [1:02:12] Title • 02:12 - Title
    final line = RegExp(
        r'^\s*[\(\[]?(\d{1,2}):(\d{2})(?::(\d{2}))?[\)\]]?\s*[-–—:•]?\s*(\S.*)$');
    final chapters = <PodcastChapter>[];
    for (final row in text.split('\n')) {
      final m = line.firstMatch(row.trim());
      if (m == null) continue;
      final a = int.parse(m.group(1)!);
      final b = int.parse(m.group(2)!);
      final c = m.group(3) != null ? int.parse(m.group(3)!) : null;
      // h:mm:ss when three parts, else m:ss.
      final start = c != null
          ? Duration(hours: a, minutes: b, seconds: c)
          : Duration(minutes: a, seconds: b);
      final title = m.group(4)!.trim();
      if (title.isEmpty || title.length > 120) continue;
      chapters.add(PodcastChapter(
          start: start, title: title, isAd: _titleIsAd(title)));
    }
    // A real chapter list has ascending start times; timestamp-looking noise
    // doesn't. Keep only entries that move forward.
    final filtered = <PodcastChapter>[];
    for (final ch in chapters) {
      if (filtered.isEmpty || ch.start >= filtered.last.start) filtered.add(ch);
    }
    if (filtered.length < 2) return [];
    return _fillEnds(filtered);
  }

  /// Every chapter without an explicit end runs until the next one starts.
  List<PodcastChapter> _fillEnds(List<PodcastChapter> chapters) {
    return [
      for (var i = 0; i < chapters.length; i++)
        PodcastChapter(
          start: chapters[i].start,
          end: chapters[i].end ??
              (i + 1 < chapters.length ? chapters[i + 1].start : null),
          title: chapters[i].title,
          isAd: chapters[i].isAd,
        )
    ];
  }

  // Transcripts

  /// Downloads and parses a `<podcast:transcript>` file into timed lines.
  /// Handles SRT, WebVTT and the Podcast Index JSON transcript format.
  Future<List<LyricLine>> fetchTranscript(String url) async {
    if (ListeningPolicy.offlineMode || !isPublicHttpUrl(url)) return [];
    try {
      final bytes = await readHttpBytesBounded(
        HttpPool().getClient(),
        Uri.parse(url),
        maxBytes: 4 * 1024 * 1024,
        headers: const {'User-Agent': 'Auvy/1.0'},
        timeout: const Duration(seconds: 15),
      );
      if (bytes == null) return [];
      final body = utf8.decode(bytes, allowMalformed: true);
      final trimmed = body.trimLeft();
      if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
        return _parseJsonTranscript(trimmed);
      }
      return parseSrtVtt(body);
    } catch (_) {
      return [];
    }
  }

  /// `{"segments":[{"startTime":1.2,"body":"..."} ...]}` (Podcast Index).
  List<LyricLine> _parseJsonTranscript(String body) {
    try {
      final data = jsonDecode(body);
      final segments =
          (data is Map ? data['segments'] : data) as List? ?? [];
      final lines = <LyricLine>[];
      for (final s in segments) {
        if (s is! Map) continue;
        final start = (s['startTime'] as num?)?.toDouble();
        final text = (s['body'] ?? '').toString().trim();
        if (start == null || !start.isFinite || start < 0 || text.isEmpty) continue;
        lines.add(LyricLine(
            startTime: Duration(milliseconds: (start * 1000).round()),
            words: text));
      }
      return _mergeShortLines(lines);
    } catch (_) {
      return [];
    }
  }

  /// SRT (`00:00:01,000 --> …`) and WebVTT (`00:00:01.000 --> …`) both reduce
  /// to "timestamp line, then text lines until a blank".
  List<LyricLine> parseSrtVtt(String body) {
    final ts = RegExp(r'(?:(\d+):)?(\d{1,2}):(\d{2})(?:[.,](\d+))?\s*-->');
    final lines = <LyricLine>[];
    Duration? current;
    final buf = StringBuffer();

    void flush() {
      final text = buf.toString().trim();
      if (current != null && text.isNotEmpty) {
        lines.add(LyricLine(startTime: current, words: text));
      }
      buf.clear();
    }

    for (final raw in body.split(RegExp(r'\r?\n'))) {
      final row = raw.trim();
      final m = ts.firstMatch(row);
      if (m != null) {
        flush();
        final h = int.tryParse(m.group(1) ?? '') ?? 0;
        final frac = m.group(4);
        final ms = frac == null
            ? 0
            : int.tryParse((frac.length > 3 ? frac.substring(0, 3) : frac)
                    .padRight(3, '0')) ??
                0;
        current = Duration(
          hours: h,
          minutes: int.parse(m.group(2)!),
          seconds: int.parse(m.group(3)!),
          milliseconds: ms,
        );
        continue;
      }
      if (row.isEmpty) {
        flush();
        current = null;
        continue;
      }
      // Skip cue indexes ("42"), VTT headers and metadata rows.
      if (current == null) continue;
      final cleaned = decodeHtmlEntities(row.replaceAll(RegExp(r'<[^>]*>'), '')).trim();
      if (cleaned.isEmpty) continue;
      if (buf.isNotEmpty) buf.write(' ');
      buf.write(cleaned);
    }
    flush();
    return _mergeShortLines(lines);
  }

  /// Speech-recognition transcripts often come word by word or in tiny
  /// fragments, which are unreadable as scrolling lines, so merge them into
  /// roughly sentence-sized lines.
  List<LyricLine> _mergeShortLines(List<LyricLine> lines) {
    if (lines.length < 3) return lines;
    final merged = <LyricLine>[];
    Duration? start;
    final buf = StringBuffer();
    for (final l in lines) {
      start ??= l.startTime;
      if (buf.isNotEmpty) buf.write(' ');
      buf.write(l.words);
      final text = buf.toString();
      final sentenceEnd = RegExp(r'[.!?…]"?$').hasMatch(text.trimRight());
      if (text.length >= 90 || (sentenceEnd && text.length >= 35)) {
        merged.add(LyricLine(startTime: start, words: text.trim()));
        buf.clear();
        start = null;
      }
    }
    if (buf.isNotEmpty && start != null) {
      merged.add(LyricLine(startTime: start, words: buf.toString().trim()));
    }
    return merged;
  }
}
