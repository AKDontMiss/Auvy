import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:auvy/presentation/desktop/desktop_popup.dart';
import 'package:auvy/presentation/widgets/flow_sheet.dart';
import 'package:auvy/services/artwork_export_service.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:flutter/rendering.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:auvy/core/utils/share_origin.dart';
import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/logic/media_kind.dart';
import 'package:auvy/presentation/widgets/auvy_image.dart';
import 'package:auvy/services/haptic_service.dart';
import 'package:auvy/services/lyrics_translation_service.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter/services.dart';
import 'package:auvy/presentation/widgets/animated_toast.dart';

// Share postcard: one 9:16 story card for several kinds of content. It shows what
// a share card is for: the artwork, the name, who it's by, and a quiet mark saying
// where it came from. No fake progress bar or "now playing" chip, and the
// attribution appears once. The ambience is one widget-level blur of the artwork,
// rasterised once because the card is static (no BackdropFilter).

enum PostcardKind { track, artist, album, playlist, lyrics, podcast, radio }

extension _KindLabel on PostcardKind {
  /// The single kind label, in the app's small-caps voice. `podcast` and `radio`
  /// exist because episodes and stations are Songs internally, and the card should
  /// say what the thing actually is (see [postcardKindForSong]).
  String get label => switch (this) {
        PostcardKind.track => 'SONG',
        PostcardKind.artist => 'ARTIST',
        PostcardKind.album => 'ALBUM',
        PostcardKind.playlist => 'PLAYLIST',
        PostcardKind.lyrics => 'LYRICS',
        PostcardKind.podcast => 'PODCAST',
        PostcardKind.radio => 'RADIO',
      };

  /// Artists get a circle; everything else keeps its square artwork.
  bool get isRound => this == PostcardKind.artist;
}

class SharePostcard extends StatelessWidget {
  final Song song;
  final Color themeColor;
  final GlobalKey repaintKey;
  final PostcardKind kind;

  /// Lyrics mode only: the lines the user picked, in order.
  final List<String> lyricLines;

  /// Lyrics mode only: which rendition the lines came from, `'original'` or the code
  /// of the language the user translated to. Shown on the card, because presenting a
  /// machine translation as the songwriter's words would misattribute them.
  final String lyricLanguage;

  const SharePostcard({
    super.key,
    required this.song,
    required this.themeColor,
    required this.repaintKey,
    this.kind = PostcardKind.track,
    this.lyricLines = const [],
    this.lyricLanguage = 'original',
  });

  /// Label for [lyricLanguage], or empty for the original: only translations get a
  /// tag, so it stands out when present. "Translated · Swedish" rather than just
  /// "Swedish", which could read as the song being in Swedish.
  String get _languageLabel {
    final code = lyricLanguage.trim().toLowerCase();
    if (code.isEmpty || code == 'original') return '';
    // Language names come from the translation service's own map, so every language
    // it offers has a proper name here.
    final name = LyricsTranslationService.supportedLanguages[code];
    // A code the service does not know is not worth inventing a name for; the
    // bare code is honest, and there is no longer a routine path to it.
    final label = name ?? lyricLanguage.toUpperCase();
    return 'TRANSLATED · ${label.toUpperCase()}';
  }

  static const double _w = 340;
  static const double _h = 604; // 9:16

  Widget _artwork({required double size}) {
    if (song.image.isEmpty) {
      return Container(
        width: size,
        height: size,
        color: const Color(0xFF181818),
        child: Icon(Icons.music_note_rounded,
            color: Colors.white24, size: size * 0.3),
      );
    }
    return song.image.startsWith('assets/')
        ? Image.asset(song.image, width: size, height: size, fit: BoxFit.cover)
        : AuvyImage(path: song.image, width: size, height: size, fit: BoxFit.cover);
  }

  /// The secondary line under the name. Empty for an artist, whose name IS the
  /// content — a second line there was always either blank or a repeat.
  String get _secondary => switch (kind) {
        PostcardKind.artist => '',
        _ => song.displayArtist,
      };

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      key: repaintKey,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(28),
        child: SizedBox(
          width: _w,
          height: _h,
          child: Stack(
            fit: StackFit.expand,
            children: [
              // Flow's flat tones: the accent's container colour at the top,
              // running into its dark page tone.
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: const [0.0, 0.7],
                    colors: [
                      AccentTones.of(themeColor).primaryContainer,
                      AccentTones.of(themeColor).page,
                    ],
                  ),
                ),
              ),

              Padding(
                padding: const EdgeInsets.fromLTRB(30, 32, 30, 26),
                child: kind == PostcardKind.lyrics
                    ? _lyricsLayout()
                    : _artworkLayout(),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Track / artist / album / playlist: artwork leads, name below it.
  Widget _artworkLayout() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Spacer(),
        Center(
          child: Container(
            decoration: const BoxDecoration(
              // 34, not 20. On a 284px cover a 20px radius reads as "square with
              // the corners knocked off"; 34 (~12% of the side) is enough to read
              // as a deliberately rounded card, which is what the rest of the
              // postcard already looks like — the card itself is 28 at a much
              // larger size. Artists stay fully round (`isRound`).
            ),
            child: ClipRRect(
              // 34, not 20. On a 284px cover a 20px radius reads as "square with
              // the corners knocked off"; 34 (~12% of the side) is enough to read
              // as a deliberately rounded card, which is what the rest of the
              // postcard already looks like — the card itself is 28 at a much
              // larger size. Artists stay fully round (`isRound`).
              borderRadius: BorderRadius.circular(kind.isRound ? 142 : 34),
              child: _artwork(size: 284),
            ),
          ),
        ),
        const SizedBox(height: 30),
        Text(
          song.title,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 28,
            fontWeight: FontWeight.w500,
            height: 1.15,
          ),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        if (_secondary.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            _secondary,
            style: TextStyle(
              color: AccentTones.of(themeColor).primary,
              fontSize: 17,
              fontWeight: FontWeight.w500,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
        const Spacer(),
        _footer(),
      ],
    );
  }

  /// Lyrics: the WORDS are the subject, so they get the space the artwork
  /// normally takes and the artwork shrinks to a credit line.
  Widget _lyricsLayout() {
    // Long selections need smaller type to stay on one card. Stepped rather
    // than continuous so two similar-length shares don't look inconsistent.
    final chars = lyricLines.fold<int>(0, (a, l) => a + l.length);
    final double size = chars > 220
        ? 19
        : chars > 140
            ? 22
            : chars > 70
                ? 25
                : 28;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Spacer(),
        // A quiet accent rule instead of a quotation mark: a big glyph would be
        // one more decoration competing with the lines themselves.
        Row(
          children: [
            Container(
              width: 34,
              height: 3,
              decoration: BoxDecoration(
                color: themeColor,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            // Provenance, beside the rule rather than buried in the footer: when
            // it applies, the recipient should see it at the same moment they
            // read the words. Absent entirely for original lyrics — see
            // _languageLabel.
            if (_languageLabel.isNotEmpty) ...[
              const SizedBox(width: 10),
              Text(
                _languageLabel,
                style: TextStyle(
                  color: Colors.white.withOpacity(0.66),
                  fontSize: 8.5,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.4,
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 20),
        // One Text per line rather than one joined Text, so a wrapped line can be told
        // from the next line: tight leading within a line (1.22) and a real gap between
        // lines, scaled to the type size. Full width and left-aligned, so a short quote
        // doesn't sit in a narrow centred column.
        SizedBox(
          width: double.infinity,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var i = 0; i < lyricLines.length; i++) ...[
                if (i > 0) SizedBox(height: size * 0.46),
                Text(
                  lyricLines[i],
                  textAlign: TextAlign.left,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: size,
                    fontWeight: FontWeight.w700,
                    height: 1.22,
                    letterSpacing: -0.4,
                  ),
                ),
              ],
            ],
          ),
        ),
        const Spacer(),
        // Credit: small artwork + who it's by. The song matters here, but it is
        // the attribution, not the headline.
        Row(
          children: [
            ClipRRect(
              // Same ~12%-of-side proportion as the big cover above, so the
              // attribution thumbnail belongs to the same family instead of
              // looking squarer than the headline artwork.
              borderRadius: BorderRadius.circular(12),
              child: _artwork(size: 46),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    song.title,
                    style: const TextStyle(
                        color: Colors.white,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    song.displayArtist,
                    style: TextStyle(
                        color: Colors.white.withOpacity(0.78),
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 20),
        _footer(),
      ],
    );
  }

  /// The one attribution: mark, wordmark, kind.
  Widget _footer() {
    return Row(
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: Image.asset(
            'assets/icons/app_icon.webp',
            width: 20,
            height: 20,
            fit: BoxFit.cover,
            errorBuilder: (context, error, stackTrace) => Container(
              width: 20,
              height: 20,
              color: themeColor,
              child: const Icon(Icons.graphic_eq_rounded,
                  color: Colors.black, size: 12),
            ),
          ),
        ),
        const SizedBox(width: 8),
        const Text('Auvy',
            style: TextStyle(
                color: Colors.white,
                fontSize: 15,
                fontWeight: FontWeight.w500)),
        const SizedBox(width: 10),
        // What it is, as Flow's tonal chip.
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: AccentTones.of(themeColor).secondaryContainer,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            kind.label,
            style: TextStyle(
              color: AccentTones.of(themeColor).onSecondaryContainer,
              fontSize: 11,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.6,
            ),
          ),
        ),
        // The link, printed on the card. The tappable link travels as share text (see
        // _handlePostcardShare); this printed line is the backup for targets that keep
        // only the image (Instagram Stories, gallery saves). Album and playlist cards print
        // their YouTube Music source; artist cards and local-only items print nothing (see
        // _universalLink).
        if (_universalLink(song, kind).isNotEmpty) ...[
          // Expanded, not Spacer, so the URL gets exactly the remaining space (right-aligned,
          // ellipsised) and can't overlap the kind label. The card is rasterised at 3x, so an
          // overlap would be baked into the saved image.
          const SizedBox(width: 10),
          Expanded(
            child: GestureDetector(
              // Tappable in the preview, invisible in the PNG: a GestureDetector draws nothing,
              // so the exported image is unchanged.
              behavior: HitTestBehavior.opaque,
              onTap: () => _openShareLink(_universalLink(song, kind)),
              child: Text(
                _universalLink(song, kind).replaceFirst('https://', ''),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
                style: TextStyle(
                  color: Colors.white.withOpacity(0.66),
                  fontSize: 8.5,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.2,
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// Open the printed share link, or put it on the clipboard if nothing can.
///
/// The fallback is not decoration: this runs from a modal sheet on a device
/// that may have no browser willing to take the intent, and a tap that appears
/// to do nothing is worse than one that quietly hands over the url. Either way
/// the user ends up able to reach it.
Future<void> _openShareLink(String url) async {
  if (url.isEmpty) return;
  HapticService.light();
  try {
    final ok = await launchUrl(Uri.parse(url),
        mode: LaunchMode.externalApplication);
    if (ok) return;
  } catch (e) {
    print('could not open the share link: $e');
  }
  try {
    await Clipboard.setData(ClipboardData(text: url));
    AnimatedToast.message('Link copied');
  } catch (_) {}
}

/// A universal link for [song], or '' when an honest one can't be built. A shared
/// picture with no link forces the recipient to retype the title, so each kind gets
/// the link that works for it:
///
///  • track / lyrics → **song.link** (Odesli), which resolves the same track on
///    Spotify, Apple Music, YouTube Music and others. Needs a YouTube video id.
///  • album → `music.youtube.com/browse/<browseId>` (Odesli can't take browse ids
///    like `OLAK5uy…` or `MPREb…`).
///  • playlist → `music.youtube.com/playlist?list=<id>`.
///  • artist and everything else → nothing.
String _universalLink(Song song, PostcardKind kind) {
  final id = song.id;

  switch (kind) {
    case PostcardKind.track:
    case PostcardKind.lyrics:
      // Video ids are exactly 11 chars of [A-Za-z0-9_-]. Radio streams (http…)
      // and browse ids all fail this, which is the intent.
      if (!RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(id)) return '';
      // …but the length test ALONE is not enough. This app mints its own ids
      // in the same character class, and `local_12345` is exactly 11 legal
      // characters, so an imported file could slip through and produce a
      // song.link that resolves to nothing. Reject Auvy's own namespaces
      // explicitly.
      if (_isAppLocalId(id)) return '';
      return 'https://song.link/y/$id';

    case PostcardKind.album:
      // Callers pass the catalog id, which carries an `album_` prefix in this
      // app's own namespace — strip it before it reaches a real URL.
      final browseId = id.replaceFirst('album_', '');
      if (!_isCatalogBrowseId(browseId)) return '';
      return 'https://music.youtube.com/browse/$browseId';

    case PostcardKind.playlist:
      // `VL` is the browse-prefix form of a playlist id; the ?list= parameter
      // wants the bare id. Same strip the library import does.
      var listId = id;
      if (listId.startsWith('VL')) listId = listId.substring(2);
      if (!_isCatalogPlaylistId(listId)) return '';
      return 'https://music.youtube.com/playlist?list=$listId';

    default:
      return '';
  }
}

/// Ids this app mints itself, which never exist on the source.
///
/// Kept as one list so the track, album and playlist cases agree about what
/// "not a real catalog id" means.
bool _isAppLocalId(String id) =>
    id.startsWith('local_') ||
    id.startsWith('local:') ||
    id.startsWith('album_') ||
    id.startsWith('playlist_') ||
    id.startsWith('imported_');

/// Does this look like a real album browse id, rather than a local placeholder?
///
/// Locally-created and imported albums have ids like `local_…` or a bare title,
/// and there is nothing on the source to point at, so they must produce no
/// link at all rather than a 404.
bool _isCatalogBrowseId(String id) =>
    RegExp(r'^(OLAK5uy|MPREb)[A-Za-z0-9_-]+$').hasMatch(id);

/// Same test for playlists. A user's own playlist lives only on this device, so
/// `playlist_share` and friends correctly yield nothing.
bool _isCatalogPlaylistId(String id) =>
    RegExp(r'^(PL|RD|OLAK5uy)[A-Za-z0-9_-]{6,}$').hasMatch(id);

/// What a [Song] actually is, for labelling a card. Podcast episodes and live
/// stations are Songs internally (their ids are the enclosure / stream URL; see
/// `PodcastEpisode.toSong` / `RadioStation.toSong`), so deriving the kind here keeps
/// every share path correct. Podcasts also have `http` ids, so they're checked
/// before radio.
PostcardKind postcardKindForSong(Song song) {
  return switch (song.mediaKind) {
    MediaKind.podcast || MediaKind.audiobook => PostcardKind.podcast,
    MediaKind.liveStream => PostcardKind.radio,
    MediaKind.music => PostcardKind.track,
  };
}

Future<void> _handlePostcardShare(
    BuildContext context, GlobalKey key, Song song, PostcardKind kind) async {
  try {
    final origin = shareOriginOf(context);
    final boundary = key.currentContext?.findRenderObject() as RenderRepaintBoundary?;
    if (boundary == null) return;

    final image = await boundary.toImage(pixelRatio: 3.0);
    final ByteData? byteData;
    try {
      byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    } finally {
      // Native image memory, not GC'd by Dart. Always release even on error.
      image.dispose();
    }
    if (byteData == null) return;
    final pngBytes = byteData.buffer.asUint8List();

    final tempDir = await getTemporaryDirectory();
    // Clean up old share images first. Each PNG is 1.5–4 MB (1020×1812 at 3x) with a
    // unique timestamped name, so without cleanup every share ever made would stay in
    // the cache directory. Swept before sharing as well as deleted after.
    try {
      await for (final f in tempDir.list(followLinks: false)) {
        if (f is File && f.path.contains('auvy_share_')) {
          try { await f.delete(); } catch (_) {}
        }
      }
    } catch (_) {}

    final file = File('${tempDir.path}/auvy_share_${DateTime.now().millisecondsSinceEpoch}.png');
    await file.writeAsBytes(pngBytes);

    if (context.mounted) Navigator.pop(context);

    // Image plus a tappable link. An image can't carry a hyperlink, so the link travels
    // as share text, last and on its own line, which most targets treat as a caption.
    // (A QR code on the card was dropped: the recipient would need a second device to
    // scan it.)
    final link = _universalLink(song, kind);
    await SharePlus.instance.share(ShareParams(
      files: [XFile(file.path, mimeType: 'image/png')],
      // Title and artist too: targets that keep only the text (SMS, notes) would
      // otherwise reduce the share to a bare URL.
      text: link.isEmpty ? null : '${song.title} — ${song.displayArtist}\n$link',
      // Required on iPad, ignored elsewhere (see shareOriginOf); without it sharing
      // fails on iPad.
      sharePositionOrigin: origin,
    ));
  } catch (e) {
    AnimatedToast.message('Failed to share: $e');
  }
}

void showSharePostcardDialog(
  BuildContext context,
  Song song,
  Color themeColor, {
  PostcardKind kind = PostcardKind.track,
  List<String> lyricLines = const [],
  String lyricLanguage = 'original',
}) {
  // Upgrade ONLY a plain `track`. Everything else — album, playlist, artist,
  // lyrics — was asked for explicitly and must stay what the caller said, but
  // `track` is the default, which is how episodes and stations ended up labelled
  // SONG. Resolving it here fixes every share entry point at once.
  final resolved = kind == PostcardKind.track ? postcardKindForSong(song) : kind;
  _showFlowShareSheet(context, song, themeColor, resolved, lyricLines, lyricLanguage);
}


// ── Flow's share sheet (phones) ─────────────────────────────────────────────
//
// As Flow shares lyrics (LyricsShareSheet + LyricsShareStyler): a sheet with a
// header, the card as it will be shared, its colours as swatches, connected
// toggles for its size (and, for lyrics, layout and alignment), then Share,
// Save image and Copy as one connected row.

enum _CardStyle { cover, surface, inverse, primary, primaryContainer, secondaryContainer, tertiary, tertiaryContainer }

enum _CardSize { fit, square, story }

enum _CardLayout { classic, poster }

/// The card's ground and ink in [style]. `cover` is the artwork itself,
/// blurred and darkened until white reads on it.
(Color, Color) _cardColors(_CardStyle style, ColorScheme s) => switch (style) {
      _CardStyle.cover => (Colors.black, Colors.white),
      _CardStyle.surface => (s.surfaceContainerHighest, s.onSurface),
      _CardStyle.inverse => (s.inverseSurface, s.onInverseSurface),
      _CardStyle.primary => (s.primary, s.onPrimary),
      _CardStyle.primaryContainer => (s.primaryContainer, s.onPrimaryContainer),
      _CardStyle.secondaryContainer => (s.secondaryContainer, s.onSecondaryContainer),
      _CardStyle.tertiary => (s.tertiary, s.onTertiary),
      _CardStyle.tertiaryContainer => (s.tertiaryContainer, s.onTertiaryContainer),
    };

void _showFlowShareSheet(BuildContext context, Song song, Color themeColor, PostcardKind kind,
    List<String> lyricLines, String lyricLanguage) {
  showAdaptiveSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _FlowShareSheet(
      song: song,
      themeColor: themeColor,
      kind: kind,
      lyricLines: lyricLines,
      lyricLanguage: lyricLanguage,
    ),
  );
}

class _FlowShareSheet extends StatefulWidget {
  const _FlowShareSheet({
    required this.song,
    required this.themeColor,
    required this.kind,
    required this.lyricLines,
    required this.lyricLanguage,
  });
  final Song song;
  final Color themeColor;
  final PostcardKind kind;
  final List<String> lyricLines;
  final String lyricLanguage;

  @override
  State<_FlowShareSheet> createState() => _FlowShareSheetState();
}

class _FlowShareSheetState extends State<_FlowShareSheet> {
  final _key = GlobalKey();
  var _style = _CardStyle.cover;
  late var _size = widget.kind == PostcardKind.lyrics ? _CardSize.fit : _CardSize.story;
  var _layout = _CardLayout.classic;
  var _align = TextAlign.left;
  bool _busy = false;

  bool get _lyrics => widget.kind == PostcardKind.lyrics;

  Future<Uint8List?> _capture() async {
    final boundary = _key.currentContext?.findRenderObject() as RenderRepaintBoundary?;
    if (boundary == null) return null;
    final image = await boundary.toImage(pixelRatio: 3.0);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      return data?.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  }

  Future<void> _share() async {
    if (_busy) return;
    HapticService.medium();
    setState(() => _busy = true);
    try {
      await _handlePostcardShare(context, _key, widget.song, widget.kind);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    if (_busy) return;
    HapticService.light();
    setState(() => _busy = true);
    try {
      final bytes = await _capture();
      if (bytes == null) {
        AnimatedToast.message("Couldn't make the image");
        return;
      }
      final song = widget.song;
      final r = await ArtworkExportService.savePng(
          bytes, 'Auvy - ${song.title}${song.displayArtist.isEmpty ? '' : ' - ${song.displayArtist}'}');
      AnimatedToast.message(r.path != null
          ? ArtworkExportService.savedLocationLabel(r.path)
          : r.error ?? "Couldn't save the image");
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copy() async {
    HapticService.light();
    final song = widget.song;
    final link = _universalLink(song, widget.kind);
    final text = _lyrics
        ? '${widget.lyricLines.join('\n')}\n\n${song.title} — ${song.displayArtist}${link.isEmpty ? '' : '\n$link'}'
        : link.isNotEmpty
            ? link
            : '${song.title} — ${song.displayArtist}';
    await Clipboard.setData(ClipboardData(text: text));
    AnimatedToast.message(_lyrics ? 'Lyrics copied' : (link.isNotEmpty ? 'Link copied' : 'Copied'));
  }

  @override
  Widget build(BuildContext context) {
    final tones = AccentTones.of(widget.themeColor);
    final scheme = tones.scheme;
    final screen = MediaQuery.sizeOf(context);
    final popup = DesktopPopupScope.of(context);
    return FlowDraggableSheet(
      initial: 0.92,
      color: scheme.surfaceContainerLow,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!popup)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 22),
              child: Center(
                child: Container(
                  width: 32,
                  height: 4,
                  decoration: BoxDecoration(
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            )
          else
            const SizedBox(height: 16),
          // Header: what is being shared, and a close button.
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 12, 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_lyrics ? 'Share lyrics' : 'Share',
                          style: TextStyle(color: scheme.onSurface, fontSize: 22, fontWeight: FontWeight.w500)),
                      Text(widget.song.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 14)),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Close',
                  icon: Icon(Icons.close_rounded, color: scheme.onSurfaceVariant),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
          ),
          // The card as it will be shared, scaled to fit.
          Padding(
            padding: const EdgeInsets.all(16),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: screen.height * 0.52),
              child: FittedBox(
                fit: BoxFit.contain,
                child: _FlowShareCard(
                  repaintKey: _key,
                  song: widget.song,
                  kind: widget.kind,
                  scheme: scheme,
                  style: _style,
                  size: _size,
                  layout: _layout,
                  align: _align,
                  lyricLines: widget.lyricLines,
                  lyricLanguage: widget.lyricLanguage,
                ),
              ),
            ),
          ),
          // Its colours.
          SizedBox(
            height: 48,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              children: [
                for (final st in _CardStyle.values) ...[
                  _Swatch(
                    color: _cardColors(st, scheme).$1,
                    image: st == _CardStyle.cover ? widget.song.image : null,
                    selected: st == _style,
                    ring: scheme.primary,
                    onTap: () => setState(() => _style = st),
                  ),
                  const SizedBox(width: 12),
                ],
              ],
            ),
          ),
          if (_lyrics && _size == _CardSize.fit)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: FlowConnectedButtons<_CardLayout>(
                options: const [(_CardLayout.classic, 'Classic'), (_CardLayout.poster, 'Poster')],
                selected: _layout,
                onSelected: (v) => setState(() => _layout = v),
                tones: tones,
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: FlowConnectedButtons<_CardSize>(
              options: const [(_CardSize.fit, 'Fit'), (_CardSize.square, 'Square'), (_CardSize.story, 'Story')],
              selected: _size,
              onSelected: (v) => setState(() => _size = v),
              tones: tones,
            ),
          ),
          if (_lyrics)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: FlowConnectedButtons<TextAlign>(
                options: const [(TextAlign.left, 'Left'), (TextAlign.center, 'Centre'), (TextAlign.right, 'Right')],
                selected: _align,
                onSelected: (v) => setState(() => _align = v),
                tones: tones,
              ),
            ),
          // Share, Save image, Copy: Flow's connected action row.
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
            child: SizedBox(
              height: 56,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: _PairButton(
                      icon: Icons.share_outlined,
                      label: 'Share',
                      color: scheme.primary,
                      ink: scheme.onPrimary,
                      radius: const BorderRadius.horizontal(left: Radius.circular(28), right: Radius.circular(8)),
                      onTap: _share,
                    ),
                  ),
                  const SizedBox(width: 2),
                  Expanded(
                    child: _PairButton(
                      icon: Icons.save_alt_rounded,
                      label: 'Save image',
                      color: scheme.secondaryContainer,
                      ink: scheme.onSecondaryContainer,
                      radius: BorderRadius.circular(8),
                      onTap: _save,
                    ),
                  ),
                  const SizedBox(width: 2),
                  SizedBox(
                    width: 64,
                    child: _PairButton(
                      icon: Icons.content_copy_rounded,
                      label: null,
                      tooltip: 'Copy',
                      color: scheme.secondaryContainer,
                      ink: scheme.onSecondaryContainer,
                      radius: const BorderRadius.horizontal(left: Radius.circular(8), right: Radius.circular(28)),
                      onTap: _copy,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// One of the connected action buttons: a filled tone, an icon and a label
/// (or the icon alone, named by [tooltip]).
class _PairButton extends StatelessWidget {
  const _PairButton({
    required this.icon,
    required this.label,
    required this.color,
    required this.ink,
    required this.radius,
    required this.onTap,
    this.tooltip,
  });
  final IconData icon;
  final String? label;
  final String? tooltip;
  final Color color;
  final Color ink;
  final BorderRadius radius;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final button = Material(
      color: color,
      borderRadius: radius,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 22, color: ink),
            if (label != null) ...[
              const SizedBox(width: 8),
              Flexible(
                child: Text(label!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: ink, fontSize: 16, fontWeight: FontWeight.w500)),
              ),
            ],
          ],
        ),
      ),
    );
    return tooltip == null ? button : Tooltip(message: tooltip!, child: button);
  }
}

/// A colour to pick: a 48 circle (the cover itself for the cover style), a
/// ring around the chosen one.
class _Swatch extends StatelessWidget {
  const _Swatch({required this.color, required this.selected, required this.ring, required this.onTap, this.image});
  final Color color;
  final String? image;
  final bool selected;
  final Color ring;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      child: GestureDetector(
        onTap: () {
          HapticService.selection();
          onTap();
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          width: 48,
          height: 48,
          padding: EdgeInsets.all(selected ? 4 : 0),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: selected ? ring : Colors.transparent, width: 2),
          ),
          child: ClipOval(
            child: image != null && image!.isNotEmpty && !image!.startsWith('assets/')
                ? AuvyImage(path: image!, width: 48, height: 48, fit: BoxFit.cover)
                : ColoredBox(color: color),
          ),
        ),
      ),
    );
  }
}

/// The card that is shared, in Flow's layouts: 340 wide (exported at 3x),
/// as tall as its content (fit), square, or 9:16 (story).
class _FlowShareCard extends StatelessWidget {
  const _FlowShareCard({
    required this.repaintKey,
    required this.song,
    required this.kind,
    required this.scheme,
    required this.style,
    required this.size,
    required this.layout,
    required this.align,
    required this.lyricLines,
    required this.lyricLanguage,
  });
  final GlobalKey repaintKey;
  final Song song;
  final PostcardKind kind;
  final ColorScheme scheme;
  final _CardStyle style;
  final _CardSize size;
  final _CardLayout layout;
  final TextAlign align;
  final List<String> lyricLines;
  final String lyricLanguage;

  static const double _w = 340;

  double? get _height => switch (size) {
        _CardSize.fit => null,
        _CardSize.square => _w,
        _CardSize.story => _w * 16 / 9,
      };

  bool get _fill => _height != null;

  String get _translated {
    final code = lyricLanguage.trim().toLowerCase();
    if (code.isEmpty || code == 'original') return '';
    final name = LyricsTranslationService.supportedLanguages[code] ?? lyricLanguage.toUpperCase();
    return 'Translated · $name';
  }

  Widget _art(double side, {double radius = 12}) {
    final round = kind.isRound && radius > 0;
    final img = song.image.isEmpty
        ? Container(
            width: side,
            height: side,
            color: scheme.surfaceContainerHighest,
            child: Icon(Icons.music_note_rounded, color: scheme.onSurfaceVariant, size: side * 0.4))
        : song.image.startsWith('assets/')
            ? Image.asset(song.image, width: side, height: side, fit: BoxFit.cover)
            : AuvyImage(path: song.image, width: side, height: side, fit: BoxFit.cover, decodeWidth: 900);
    return ClipRRect(borderRadius: BorderRadius.circular(round ? side / 2 : radius), child: img);
  }

  @override
  Widget build(BuildContext context) {
    final (ground, ink) = _cardColors(style, scheme);
    final bleed = size == _CardSize.square && kind != PostcardKind.lyrics;
    final body = bleed
        ? _coverSquare(ground, ink)
        : Padding(padding: const EdgeInsets.all(24), child: _content(ink));
    return RepaintBoundary(
      key: repaintKey,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(28),
        child: SizedBox(
          width: _w,
          height: _height,
          child: Stack(
            children: [
              Positioned.fill(child: ColoredBox(color: ground)),
              // The cover style: the artwork, blurred, darkened for white ink.
              if (style == _CardStyle.cover && song.image.isNotEmpty && !song.image.startsWith('assets/'))
                Positioned.fill(
                  child: ImageFiltered(
                    imageFilter: ui.ImageFilter.blur(sigmaX: 40, sigmaY: 40, tileMode: TileMode.clamp),
                    child: AuvyImage(path: song.image, width: _w, height: _w, fit: BoxFit.cover, decodeWidth: 200),
                  ),
                ),
              if (style == _CardStyle.cover)
                Positioned.fill(child: ColoredBox(color: Colors.black.withValues(alpha: 0.45))),
              if (_fill) Positioned.fill(child: body) else body,
            ],
          ),
        ),
      ),
    );
  }

  /// The song's names, title over who it's by.
  Widget _names(Color ink, {double title = 16, TextAlign textAlign = TextAlign.left}) {
    final by = kind == PostcardKind.artist ? kind.label.toLowerCase().capitalised : song.displayArtist;
    final cross = switch (textAlign) {
      TextAlign.center => CrossAxisAlignment.center,
      TextAlign.right => CrossAxisAlignment.end,
      _ => CrossAxisAlignment.start,
    };
    return Column(
      crossAxisAlignment: cross,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(song.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: textAlign,
            style: TextStyle(color: ink, fontSize: title, fontWeight: FontWeight.w600, height: 1.2)),
        if (by.isNotEmpty)
          Text(by,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: textAlign,
              style: TextStyle(color: ink.withValues(alpha: 0.75), fontSize: title * 0.82)),
      ],
    );
  }

  /// The Auvy mark: the icon and the name, and what is shared.
  Widget _mark(Color ink) {
    return Row(
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: Image.asset('assets/icons/app_icon.webp',
              width: 20,
              height: 20,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => SizedBox.square(dimension: 20, child: ColoredBox(color: ink))),
        ),
        const SizedBox(width: 8),
        Text('Auvy', style: TextStyle(color: ink, fontSize: 14, fontWeight: FontWeight.w600)),
        const Spacer(),
        Text(_translated.isNotEmpty ? _translated : kind.label.toLowerCase().capitalised,
            style: TextStyle(color: ink.withValues(alpha: 0.7), fontSize: 12, fontWeight: FontWeight.w500)),
      ],
    );
  }

  Widget _lines(Color ink, double fontSize) {
    final chars = lyricLines.fold<int>(0, (a, l) => a + l.length);
    final scale = chars > 220 ? 0.72 : chars > 140 ? 0.82 : chars > 70 ? 0.92 : 1.0;
    final cross = switch (align) {
      TextAlign.center => CrossAxisAlignment.center,
      TextAlign.right => CrossAxisAlignment.end,
      _ => CrossAxisAlignment.start,
    };
    return Column(
      crossAxisAlignment: cross,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final l in lyricLines)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(l,
                textAlign: align,
                style: TextStyle(
                    color: ink, fontSize: fontSize * scale, fontWeight: FontWeight.w700, height: 1.25)),
          ),
      ],
    );
  }

  /// Each size is its own design, not one layout stretched:
  /// fit is a compact strip, square a cover (or, for lyrics, a quote),
  /// story a tall poster with the cover at the top.
  Widget _content(Color ink) {
    final lyrics = kind == PostcardKind.lyrics;
    return switch (size) {
      _CardSize.fit => lyrics ? _lyricsFit(ink) : _songStrip(ink),
      _CardSize.square => _lyricsQuote(ink),
      _CardSize.story => lyrics ? _lyricsStory(ink) : _songStory(ink),
    };
  }

  /// Fit, a song: the cover beside its names, the mark under them.
  Widget _songStrip(Color ink) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(children: [
          _art(104, radius: 12),
          const SizedBox(width: 16),
          Expanded(child: _names(ink, title: 20)),
        ]),
        const SizedBox(height: 18),
        _mark(ink),
      ],
    );
  }

  /// Square, a song: the cover fills the card; the names and the mark sit on
  /// it, over a fade into the card's colour.
  Widget _coverSquare(Color ground, Color ink) {
    return Stack(
      fit: StackFit.expand,
      children: [
        _art(_w, radius: 0),
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              stops: const [0.35, 0.92],
              colors: [ground.withValues(alpha: 0), ground],
            ),
          ),
        ),
        Positioned(
          left: 24,
          right: 24,
          bottom: 20,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _names(ink, title: 24),
              const SizedBox(height: 14),
              _mark(ink),
            ],
          ),
        ),
      ],
    );
  }

  /// Story, a song: a tall poster, the cover large at the top, the names big
  /// under it, the mark at the foot.
  Widget _songStory(Color ink) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 24),
        Center(child: _art(292, radius: kind.isRound ? 146 : 20)),
        const SizedBox(height: 28),
        _names(ink, title: 28),
        const Spacer(),
        _mark(ink),
      ],
    );
  }

  /// Fit, lyrics: Classic (the song, a rule, the lines) or Poster (a quote
  /// mark, the lines, the song) at the height they need.
  Widget _lyricsFit(Color ink) {
    final cross = switch (align) {
      TextAlign.center => CrossAxisAlignment.center,
      TextAlign.right => CrossAxisAlignment.end,
      _ => CrossAxisAlignment.stretch,
    };
    if (layout == _CardLayout.poster) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: cross,
        children: [
          Icon(Icons.format_quote_rounded, size: 56, color: ink.withValues(alpha: 0.5)),
          const SizedBox(height: 8),
          _lines(ink, 28),
          const SizedBox(height: 14),
          Row(children: [
            _art(40, radius: 8),
            const SizedBox(width: 12),
            Expanded(child: _names(ink, title: 14)),
          ]),
          const SizedBox(height: 14),
          _mark(ink),
        ],
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: cross,
      children: [
        Row(children: [
          _art(56, radius: 8),
          const SizedBox(width: 12),
          Expanded(child: _names(ink)),
        ]),
        const SizedBox(height: 14),
        Divider(height: 1, thickness: 1, color: ink.withValues(alpha: 0.2)),
        const SizedBox(height: 14),
        _lines(ink, 24),
        const SizedBox(height: 14),
        _mark(ink),
      ],
    );
  }

  /// Square: a quote. The lines large in the middle, a quote mark over them,
  /// the song and the mark along the foot. A song's square is its cover
  /// (see [_coverSquare]); this is the lyrics one.
  Widget _lyricsQuote(Color ink) {
    final cross = switch (align) {
      TextAlign.center => CrossAxisAlignment.center,
      TextAlign.right => CrossAxisAlignment.end,
      _ => CrossAxisAlignment.start,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: switch (align) {
            TextAlign.center => Alignment.center,
            TextAlign.right => Alignment.centerRight,
            _ => Alignment.centerLeft,
          },
          child: Icon(Icons.format_quote_rounded, size: 40, color: ink.withValues(alpha: 0.45)),
        ),
        Expanded(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: cross,
            children: [
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.center,
                child: SizedBox(width: _w - 48, child: _lines(ink, 26)),
              ),
            ],
          ),
        ),
        Row(children: [
          _art(36, radius: 8),
          const SizedBox(width: 10),
          Expanded(child: _names(ink, title: 13)),
          const SizedBox(width: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: Image.asset('assets/icons/app_icon.webp',
                width: 20,
                height: 20,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => SizedBox.square(dimension: 20, child: ColoredBox(color: ink))),
          ),
        ]),
      ],
    );
  }

  /// Story, lyrics: the cover large at the top, the song under it, then the
  /// lines filling the rest, the mark at the foot.
  Widget _lyricsStory(Color ink) {
    final cross = switch (align) {
      TextAlign.center => CrossAxisAlignment.center,
      TextAlign.right => CrossAxisAlignment.end,
      _ => CrossAxisAlignment.stretch,
    };
    return Column(
      crossAxisAlignment: cross,
      children: [
        Center(child: _art(220, radius: 20)),
        const SizedBox(height: 16),
        Center(child: _names(ink, title: 18, textAlign: TextAlign.center)),
        const SizedBox(height: 20),
        Divider(height: 1, thickness: 1, color: ink.withValues(alpha: 0.2)),
        Expanded(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: cross,
            children: [
              FittedBox(
                fit: BoxFit.scaleDown,
                child: SizedBox(width: _w - 48, child: _lines(ink, 28)),
              ),
            ],
          ),
        ),
        _mark(ink),
      ],
    );
  }
}

extension on String {
  String get capitalised => isEmpty ? this : this[0].toUpperCase() + substring(1);
}
