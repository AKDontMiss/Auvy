// lib/presentation/widgets/song_recognition_sheet.dart
//
// The user-facing surface for song recognition. Opens as a bottom sheet, listens
// through the mic, fingerprints the audio and either shows the matched track
// (with a one-tap "Play on Auvy") or a friendly no-match/error state with retry.

import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:auvy/presentation/desktop/desktop_popup.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:auvy/providers/player_provider.dart';
import 'package:auvy/providers/search_provider.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/services/haptic_service.dart';
import 'package:auvy/services/song_recognition_service.dart';
import 'package:auvy/services/listening_policy.dart';
import 'package:auvy/services/recognition_history.dart';
import 'package:auvy/services/audio_capture_service.dart';
import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/core/app_navigation.dart';
import 'package:auvy/presentation/pages/album_page.dart';
import 'package:auvy/presentation/pages/artist_page.dart';
import 'package:auvy/presentation/widgets/content_menus.dart';
import 'package:auvy/presentation/widgets/permission_guide.dart';
import 'package:auvy/presentation/theme/auvy_tokens.dart';

/// How the audio to identify is obtained.
enum ListenSource {
  /// Microphone — music in the room.
  mic,

  /// This device's own playback (Instagram, a browser, a game).
  device,
}

/// Opens the recognition sheet.
///
/// [source] defaults to the microphone, which starts listening immediately.
/// [ListenSource.device] instead shows a primed screen first, because Android
/// throws its own screen-capture consent dialog at the user and firing that
/// unannounced reads like the app doing something alarming.
Future<void> showSongRecognitionSheet(
  BuildContext context, {
  ListenSource source = ListenSource.mic,
}) async {
  HapticService.medium();
  // The microphone is asked for here, with a word on what it is for, rather
  // than failing inside the sheet with "permission denied".
  if (source == ListenSource.mic) {
    final ok = await PermissionGuide.ensure(
      context,
      AuvyPermission.microphone,
      why: 'hear the song playing around you, for a few seconds. Nothing is recorded or kept',
      accent: ProviderScope.containerOf(context, listen: false).read(themeProvider),
    );
    if (!ok || !context.mounted) return;
  }
  return showAdaptiveSheet(
    context: context,
    isScrollControlled: true,
    // Render on the ROOT navigator so the sheet sits above MainLayout's
    // mini-player overlay (which otherwise clips the bottom of the sheet).
    useRootNavigator: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.6),
    builder: (_) => _SongRecognitionSheet(source: source),
  );
}

/// Identifies PCM the quick-settings tile already captured.
///
/// Opens straight into the identifying state — the audio is in hand, so there is
/// nothing to prime, consent for, or listen to.
Future<void> showPendingCaptureResult(BuildContext context, Uint8List pcm) {
  return showAdaptiveSheet(
    context: context,
    isScrollControlled: true,
    useRootNavigator: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.6),
    builder: (_) => _SongRecognitionSheet(
      source: ListenSource.device,
      pendingPcm: pcm,
    ),
  );
}

class _SongRecognitionSheet extends ConsumerStatefulWidget {
  final ListenSource source;

  /// Already-captured audio (tile path). When present, recognition starts at once
  /// and no capture is attempted.
  final Uint8List? pendingPcm;

  const _SongRecognitionSheet({required this.source, this.pendingPcm});

  @override
  ConsumerState<_SongRecognitionSheet> createState() =>
      _SongRecognitionSheetState();
}

class _SongRecognitionSheetState extends ConsumerState<_SongRecognitionSheet>
    with SingleTickerProviderStateMixin {
  final SongRecognitionService _service = SongRecognitionService();
  late final AnimationController _pulse;

  RecognitionPhase? _phase;
  RecognitionOutcome? _outcome;
  String? _inlineNote;

  /// Which control is waiting on a catalogue lookup ('play' | 'album' |
  /// 'artist'), so only that one shows a spinner and the rest disable.
  String? _busyAction;

  /// The recognised track resolved to a real Auvy [Song] — cached so tapping
  /// Play then Artist doesn't run the same search twice.
  Song? _resolved;

  /// (done, total) while the local fingerprint index is being built; null when
  /// idle. Only ever non-null on the first run, or after new tracks were cached.
  (int, int)? _indexProgress;

  bool get _busy => _outcome == null;

  /// Capture mode waits for a tap before starting; mic mode listens immediately.
  /// Android throws a full-screen "Auvy will capture everything on your screen"
  /// warning at the user, and firing that the instant a sheet opens reads like the
  /// app doing something it shouldn't.
  bool _awaitingCaptureStart = false;

  @override
  void initState() {
    super.initState();
    // Runs only while the busy view is up (see _start), so the result and
    // error views draw no frames for it.
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    );
    if (widget.pendingPcm != null) {
      // A tile capture is already in hand — identify it straight away. Nothing to
      // prime, consent for, or listen to.
      _start();
    } else if (Platform.isAndroid && widget.source == ListenSource.device) {
      _awaitingCaptureStart = true;
    } else {
      _start();
    }
  }

  Future<void> _start() async {
    final usePendingPcm = widget.pendingPcm != null && !_pendingPcmUsed;
    if (usePendingPcm) _pendingPcmUsed = true;
    setState(() {
      _outcome = null;
      _resolved = null;
      _viaMicFallback = false;
      _inlineNote = null;
      _awaitingCaptureStart = false;
      _phase = RecognitionPhase.requestingPermission;
    });
    _pulse.repeat();

    final outcome = widget.source == ListenSource.device
        ? await _captureAndRecognise(pendingPcm: usePendingPcm ? widget.pendingPcm : null)
        : await _service.recognize(
            onPhase: (p) {
              if (mounted) setState(() => _phase = p);
            },
          );
    // Post the result notification first, before any mounted check: the tile posted
    // "Identifying…", and replacing it must happen even if the sheet was dismissed.
    // Only for the initial quick-settings capture; manual retries happen with the
    // sheet on screen.
    if (usePendingPcm) {
      if (outcome.isSuccess) {
        final r = outcome.result!;
        await AudioCaptureService.notifyFound(r.title, r.artist);
      } else {
        // Says which of the two actually happened: "no match" and "something went
        // wrong" call for different responses from the user.
        await AudioCaptureService.notifyFound(
          outcome.isError ? 'Could not identify' : 'No match found',
          outcome.message ??
              (outcome.isError
                  ? 'Something went wrong listening.'
                  : 'Nothing recognisable in that audio.'),
          found: false,
        );
      }
    }

    // History is also worth keeping whether or not the sheet survived — the user
    // asked what was playing, and the answer belongs in their list either way.
    if (outcome.isSuccess &&
        !ListeningPolicy.pauseListeningHistory &&
        !ListeningPolicy.privateSession) {
      final r = outcome.result!;
      await RecognitionHistory.add(RecognitionEntry(
        title: r.title,
        artist: r.artist,
        coverArtUrl: r.bestCoverArt,
        at: DateTime.now(),
      ));
    }

    // Everything past here touches the widget, so now the check matters.
    if (!mounted) return;
    if (outcome.isSuccess) HapticService.medium();
    _pulse.stop();
    setState(() => _outcome = outcome);
  }

  /// True when app-audio capture was blocked and the mic was used instead, so the
  /// sheet can say so.
  bool _viaMicFallback = false;

  /// Ensures a tile-captured [widget.pendingPcm] buffer is consumed only once, so
  /// tapping "Try again" captures fresh audio instead of re-submitting the failed clip.
  bool _pendingPcmUsed = false;

  Future<RecognitionOutcome> _captureAndRecognise({Uint8List? pendingPcm}) async {
    try {
      // A tile capture is already recorded — never re-capture, which would prompt
      // for consent and record the wrong moment.
      final pcm = pendingPcm ??
          await AudioCaptureService.capture(seconds: 8.0);
      if (pendingPcm == null && !mounted) {
        return RecognitionOutcome.error('Cancelled.');
      }
      return await _service.recognizeFromPcm(
        pcm,
        onPhase: (p) {
          if (mounted) setState(() => _phase = p);
        },
      );
    } on CaptureException catch (e) {
      switch (e.reason) {
        case CaptureFailure.denied:
          return RecognitionOutcome.error(
              'Auvy needs the screen-capture permission to hear this device\'s '
              'audio. Your device asks every time — nothing is recorded or saved.');
        case CaptureFailure.noAudio:
          // Fall back to the microphone. Silence here almost always means the source app
          // opted out of playback capture (android:allowAudioPlaybackCapture="false", as
          // TikTok, Spotify, Netflix and YouTube do); Android returns zeros rather than an
          // error. The speaker is still playing the song, so the microphone works for any
          // app, and retrying automatically gives a result instead of a dead end.
          if (!mounted) return RecognitionOutcome.error('Cancelled.');
          if (!await PermissionGuide.ensure(
            context,
            AuvyPermission.microphone,
            why: 'hear the song through the speaker instead, since that app blocks '
                'audio capture. Nothing is recorded or kept',
            accent: ref.read(themeProvider),
          )) {
            return RecognitionOutcome.error(
                'That app blocks audio capture. Auvy can listen through the '
                'microphone instead once microphone access is on.');
          }
          if (!mounted) return RecognitionOutcome.error('Cancelled.');
          setState(() => _viaMicFallback = true);
          return await _service.recognize(
            onPhase: (p) {
              if (mounted) setState(() => _phase = p);
            },
          );
        case CaptureFailure.unsupported:
          return RecognitionOutcome.error(
              'Capturing app audio is not available on this device. Use the microphone '
              'instead.');
        case CaptureFailure.other:
          return RecognitionOutcome.error(e.message);
      }
    }
  }

  /// Resolves the recognised track to a real Auvy [Song].
  ///
  /// Every action needs this, not just Play: an album or artist page can't be
  /// opened from a title string alone — it needs the real ids, artwork and album
  /// name that only a catalogue lookup provides. Cached in [_resolved] so tapping
  /// Play then Artist doesn't search twice.
  Future<Song?> _resolveSong() async {
    if (_resolved != null) return _resolved;
    final result = _outcome?.result;
    if (result == null) return null;
    final songs = await ref
        .read(searchServiceProvider)
        .search(result.searchQuery, 'track');
    if (songs.isEmpty) return null;
    _resolved = songs.first;
    return _resolved;
  }

  /// Runs [action] with the resolved song, showing a spinner on the tapped
  /// control and reporting failure inline instead of silently doing nothing.
  Future<void> _withResolved(String busyKey, void Function(Song) action) async {
    if (_busyAction != null) return;
    HapticService.medium();
    setState(() {
      _busyAction = busyKey;
      _inlineNote = null;
    });
    try {
      final song = await _resolveSong();
      if (!mounted) return;
      if (song == null) {
        setState(() {
          _busyAction = null;
          _inlineNote = "Couldn't find this track on Auvy.";
        });
        return;
      }
      action(song);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busyAction = null;
        _inlineNote = 'Something went wrong. Try again.';
      });
    }
  }

  void _playResult() => _withResolved('play', (song) {
        ref
            .read(playerProvider.notifier)
            .playSong(song, source: 'Song Recognition');
        Navigator.of(context).maybePop();
      });

  /// The sheet lives on the ROOT navigator, so it must be dismissed before
  /// pushing onto the active tab — otherwise the destination renders behind it.
  void _openAlbum() => _withResolved('album', (song) {
        final album = ContentMenus.buildAlbumForSong(song);
        Navigator.of(context).maybePop();
        AppNavigation.pushOnActiveTab(
          AlbumPage(album: album, artistName: song.artist, fallbackTrack: song),
          name: AppNavigation.albumTag(album),
        );
      });

  void _openArtist() => _withResolved('artist', (song) async {
        // Capture search service before popping the sheet (popping disposes ref).
        final search = ref.read(searchServiceProvider);
        final rootCtx = Navigator.of(context, rootNavigator: true).context;
        Navigator.of(context).maybePop();
        // Same disambiguation the track menus use: a multi-artist track asks
        // which artist was meant, and the channel id is resolved so same-named
        // artists don't collide.
        final chosen = await ContentMenus.pickArtist(rootCtx, song);
        if (chosen == null) return;
        final targetId =
            await ContentMenus.resolveArtistTargetWith(search, song, chosen);
        final pseudo = Song(
          id: targetId,
          title: chosen,
          artist: chosen,
          image: song.image,
        );
        AppNavigation.pushOnActiveTab(
          ArtistPage(artist: pseudo),
          name: AppNavigation.artistTag(pseudo),
        );
      });

  @override
  void dispose() {
    _pulse.dispose();
    _service.cancel();
    _service.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final accent = ref.watch(themeProvider);
    final tones = AccentTones.of(accent);
    final popup = DesktopPopupScope.of(context);
    // The app's own surface, tinted by the accent like the pages behind it,
    // with a soft wash of the accent from the top. A computer's popup has its
    // own frame and no handle.
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color.alphaBlend(tones.primaryContainer.withValues(alpha: 0.32), tones.page),
            tones.page,
          ],
        ),
        borderRadius: popup ? null : const BorderRadius.vertical(top: Radius.circular(28)),
      ),
      padding: EdgeInsets.only(
        left: 24,
        right: 24,
        top: popup ? 24 : 12,
        bottom: 24 + (popup ? 0 : MediaQuery.of(context).padding.bottom),
      ),
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!popup) ...[
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 16),
          ],
          // The sheet grows and shrinks smoothly between its views (listening is
          // shorter than a result), and the cross-fade is anchored at the top,
          // so the height never snaps when the fade ends.
          AnimatedSize(
            duration: const Duration(milliseconds: 260),
            curve: AuvyTokens.ease,
            alignment: Alignment.topCenter,
            child: AnimatedSwitcher(
              duration: AuvyTokens.menu,
              switchInCurve: AuvyTokens.ease,
              switchOutCurve: AuvyTokens.ease,
              layoutBuilder: (current, previous) => Stack(
                alignment: Alignment.topCenter,
                children: [...previous, ?current],
              ),
              child: _awaitingCaptureStart
                  ? _buildCapturePrimer(accent)
                  : _busy
                      ? _buildBusy(accent)
                      : _buildOutcome(accent, _outcome!),
            ),
          ),
        ],
          ),
        ),
      ),
    );
  }

  // ── Shared pieces ─────────────────────────────────────────────────────

  /// The one filled action of a view (Listen, Play on Auvy, Try again).
  Widget _primaryButton(Color accent,
      {required String label, required Widget icon, VoidCallback? onPressed}) {
    // Flow's action button: full width, 56 tall, fully round, in the
    // accent's primary tone.
    final tones = AccentTones.of(accent);
    return SizedBox(
      width: double.infinity,
      height: 56,
      child: FilledButton.icon(
        style: FilledButton.styleFrom(
          backgroundColor: tones.primary,
          foregroundColor: tones.onPrimary,
          disabledBackgroundColor: tones.primary.withValues(alpha: 0.45),
          disabledForegroundColor: tones.onPrimary.withValues(alpha: 0.8),
          shape: const StadiumBorder(),
          textStyle: const TextStyle(
              fontSize: AuvyTokens.fontLg, fontWeight: FontWeight.w600),
        ),
        onPressed: onPressed,
        icon: icon,
        label: Text(label),
      ),
    );
  }

  /// The quiet way out under it (Cancel, Close, Identify again).
  Widget _quietButton(String label, VoidCallback? onPressed) {
    return SizedBox(
      height: 44,
      child: TextButton(
        onPressed: onPressed,
        child: Text(label,
            style: AuvyTokens.textAction.copyWith(
                color: AccentTones.of(ref.read(themeProvider)).primary)),
      ),
    );
  }

  /// A paragraph under a view's title: secondary, centred.
  static const TextStyle _body = TextStyle(
      color: AuvyTokens.textSecondary, fontSize: AuvyTokens.fontSm, height: 1.45);

  /// Shown before capture mode starts, so Android's screen-capture warning is
  /// expected. That dialog's generic MediaProjection wording says Auvy will
  /// "capture everything displayed on your screen"; Auvy only reads the audio
  /// stream, never pixels.
  Widget _buildCapturePrimer(Color accent) {
    return Column(
      key: const ValueKey('primer'),
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 80,
          height: 80,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: accent.withValues(alpha: 0.14),
          ),
          child: Icon(Icons.speaker_phone_rounded, size: 32, color: accent),
        ),
        const SizedBox(height: 20),
        const Text('Identify this device’s audio',
            textAlign: TextAlign.center, style: AuvyTokens.sheetTitle),
        const SizedBox(height: 8),
        const Text(
          'Start whatever is playing in the other app, then tap Listen. Auvy reads '
          'the audio directly, not through the microphone, so background noise '
          'doesn’t matter.',
          textAlign: TextAlign.center,
          style: _body,
        ),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: AuvyTokens.card(radius: 12),
          child: const Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.info_outline_rounded,
                  size: 16, color: AuvyTokens.textMuted),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Your phone will ask to “record or cast your screen”. That is its '
                  'standard wording: Auvy only reads the audio, never your screen, '
                  'and nothing is saved. It asks every time.',
                  style: TextStyle(
                      color: AuvyTokens.textMuted,
                      fontSize: AuvyTokens.fontXs,
                      height: 1.45),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        _primaryButton(accent,
            label: 'Listen',
            icon: const Icon(Icons.graphic_eq_rounded, size: 20),
            onPressed: _start),
        const SizedBox(height: 8),
        _quietButton('Cancel', () => Navigator.of(context).maybePop()),
      ],
    );
  }

  // Listening / processing.
  //
  // Every slot here has a fixed size, so nothing below the stage moves while
  // the sheet listens or when it moves on to identifying. A row sized by its
  // content (level bars, say) would follow the tallest bar every frame and
  // move the label, hint and button with it.
  Widget _buildBusy(Color accent) {
    // First-run indexing takes visibly longer than anything else here, so it gets
    // its own label with a count — otherwise it reads as the app having hung.
    final progress = _indexProgress;
    final label = progress != null
        ? 'Learning your library… ${progress.$1}/${progress.$2}'
        : switch (_phase) {
            RecognitionPhase.requestingPermission => 'Preparing…',
            RecognitionPhase.listening => 'Listening…',
            // "Identifying" now covers the local-library match too, which runs
            // before Shazam is contacted at all.
            RecognitionPhase.processing => 'Identifying…',
            RecognitionPhase.querying => 'Searching Shazam…',
            null => 'Listening…',
          };
    final listening = _phase == RecognitionPhase.listening ||
        _phase == RecognitionPhase.requestingPermission;
    // The hint matches the phase ("keep your phone near the music" is wrong once
    // the mic has closed). It also says when the mic fallback is in use (apps that
    // block playback capture), so "turn the volume up" is the obvious next step.
    final hint = _indexProgress != null
        ? 'One-time setup so Auvy can match offline'
        : listening
            ? (_viaMicFallback
                ? 'That app blocks recording, so Auvy is listening on the '
                    'microphone. Play it out loud.'
                : (Platform.isMacOS || Platform.isWindows || Platform.isLinux)
                    ? 'Keep the music close to this computer'
                    : 'Keep your phone near the music')
            : 'Working out what that was';
    // Two lines of hint at the user's text size, reserved even for one.
    final hintHeight =
        MediaQuery.textScalerOf(context).scale(AuvyTokens.fontSm) * 1.45 * 2 + 2;

    return Column(
      key: const ValueKey('busy'),
      mainAxisSize: MainAxisSize.min,
      children: [
        // Flow's recognition button: a large circle in the accent's primary
        // tone, the rings pulsing out of it while listening.
        SizedBox.square(
          dimension: _stage,
          child: AnimatedBuilder(
            animation: _pulse,
            builder: (context, _) => Stack(
              alignment: Alignment.center,
              children: [
                if (listening) ...[_ring(accent, 0.0), _ring(accent, 0.5)],
                Container(
                  width: _disc,
                  height: _disc,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: AccentTones.of(accent).primary,
                    boxShadow: [
                      BoxShadow(
                        color: AccentTones.of(accent).primary.withValues(alpha: 0.35),
                        blurRadius: 32,
                        spreadRadius: 2,
                      ),
                    ],
                  ),
                  alignment: Alignment.center,
                  child: AnimatedSwitcher(
                    duration: AuvyTokens.quick,
                    child: listening
                        // Neutral glyph, not the Shazam mark. See the note in
                        // search_page.dart.
                        ? Icon(Icons.mic_rounded,
                            key: const ValueKey('ear'),
                            size: _disc * 0.4,
                            color: AccentTones.of(accent).onPrimary)
                        : SizedBox.square(
                            key: const ValueKey('spin'),
                            dimension: 40,
                            child: CircularProgressIndicator(
                                strokeWidth: 3.5, color: AccentTones.of(accent).onPrimary),
                          ),
                  ),
                ),
              ],
            ),
          ),
        ),
        // The real microphone level, only while it is open and reporting (the
        // device-capture path has none). The slot keeps its size either way.
        SizedBox(
          height: 32,
          child: ValueListenableBuilder<double?>(
            valueListenable: _service.level,
            builder: (context, level, _) => AnimatedOpacity(
              opacity: listening && level != null ? 1 : 0,
              duration: AuvyTokens.quick,
              child: _LevelMeter(level: level ?? 0, accent: accent),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Text(label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: AuvyTokens.sheetTitle),
        const SizedBox(height: 8),
        SizedBox(
          height: hintHeight,
          child: Text(hint,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: _body),
        ),
        const SizedBox(height: 16),
        _quietButton('Cancel', () => Navigator.of(context).maybePop()),
      ],
    );
  }

  /// The listening stage and its disc: smaller in a computer's popup and on a
  /// short screen, so the sheet never fills the window.
  bool get _compact =>
      DesktopPopupScope.of(context) || MediaQuery.sizeOf(context).height < 700;
  double get _stage => _compact ? 168 : 200;
  double get _disc => _compact ? 104 : 124;

  Widget _ring(Color accent, double phaseOffset) {
    final t = (_pulse.value + phaseOffset) % 1.0;
    final size = _disc + t * (_stage - _disc);
    return Opacity(
      opacity: (1.0 - t) * 0.5,
      child: Container(
        height: size,
        width: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: AccentTones.of(accent).primary.withValues(alpha: 0.18),
        ),
      ),
    );
  }

  // Result / no-match / error
  Widget _buildOutcome(Color accent, RecognitionOutcome outcome) {
    switch (outcome.state) {
      case RecognitionState.success:
        return _buildSuccess(accent, outcome.result!);
      case RecognitionState.noMatch:
      case RecognitionState.error:
        return _buildMiss(accent, outcome);
    }
  }

  Widget _buildSuccess(Color accent, SongRecognitionResult r) {
    final cover = r.bestCoverArt;
    return Column(
      key: const ValueKey('success'),
      mainAxisSize: MainAxisSize.min,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: SizedBox.square(
            dimension: 160,
            child: cover != null
                ? CachedNetworkImage(
                    imageUrl: cover,
                    fit: BoxFit.cover,
                    placeholder: (_, _) => Container(color: AuvyTokens.raised),
                    errorWidget: (_, _, _) => _coverFallback(accent),
                  )
                : _coverFallback(accent),
          ),
        ),
        const SizedBox(height: 20),
        // Title and artist are TAPPABLE — the title opens the album, the artist
        // opens the artist page. Recognising a song and then having to retype its
        // name into search to explore it was the obvious dead end here. Each needs
        // a catalogue lookup first (see _resolveSong), so each shows its own
        // spinner rather than a single global one.
        _TappableLine(
          text: r.title.isEmpty ? 'Unknown title' : r.title,
          icon: Icons.album_rounded,
          busy: _busyAction == 'album',
          // Nothing to open if the lookup can't run; also true while another
          // action holds the resolver.
          enabled: _busyAction == null,
          accent: accent,
          fontSize: AuvyTokens.font2xl,
          weight: FontWeight.w600,
          color: AuvyTokens.textPrimary,
          onTap: _openAlbum,
        ),
        const SizedBox(height: 4),
        _TappableLine(
          text: r.artist,
          icon: Icons.person_rounded,
          busy: _busyAction == 'artist',
          enabled: _busyAction == null && r.artist.isNotEmpty,
          accent: accent,
          fontSize: AuvyTokens.fontLg,
          weight: FontWeight.w500,
          color: AuvyTokens.textSecondary,
          onTap: _openArtist,
        ),
        if ((r.album ?? '').isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            r.album!,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
                color: AuvyTokens.textMuted, fontSize: AuvyTokens.fontSm),
          ),
        ],
        const SizedBox(height: 24),
        _primaryButton(accent,
            label: _busyAction == 'play' ? 'Finding on Auvy…' : 'Play on Auvy',
            icon: _busyAction == 'play'
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.white),
                  )
                : const Icon(Icons.play_arrow_rounded),
            onPressed: _busyAction != null ? null : _playResult),
        if (_inlineNote != null) ...[
          const SizedBox(height: 8),
          Text(_inlineNote!,
              textAlign: TextAlign.center,
              style: TextStyle(
                  color: Colors.orange.shade300, fontSize: AuvyTokens.fontSm)),
        ],
        const SizedBox(height: 8),
        _quietButton('Identify again', _busyAction != null ? null : _start),
      ],
    );
  }

  Widget _coverFallback(Color accent) => Container(
        color: accent.withValues(alpha: 0.15),
        child: Icon(Icons.music_note_rounded,
            color: accent.withValues(alpha: 0.7), size: 48),
      );

  Widget _buildMiss(Color accent, RecognitionOutcome outcome) {
    final isError = outcome.state == RecognitionState.error;
    return Column(
      key: const ValueKey('miss'),
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          height: 88,
          width: 88,
          decoration: const BoxDecoration(
            shape: BoxShape.circle,
            color: AuvyTokens.raised,
          ),
          child: Icon(
            isError ? Icons.error_outline_rounded : Icons.search_off_rounded,
            color: AuvyTokens.textMuted,
            size: 40,
          ),
        ),
        const SizedBox(height: 20),
        Text(isError ? 'Something went wrong' : 'No match found',
            textAlign: TextAlign.center, style: AuvyTokens.sheetTitle),
        const SizedBox(height: 8),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Text(
            outcome.message ??
                'Try again closer to the music, or where it is quieter around you.',
            textAlign: TextAlign.center,
            style: _body,
          ),
        ),
        const SizedBox(height: 24),
        _primaryButton(accent,
            label: 'Try again',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _start),
        const SizedBox(height: 8),
        _quietButton('Close', () => Navigator.of(context).maybePop()),
      ],
    );
  }
}

/// A title/artist line that behaves like a link: tap to open the album or artist.
///
/// Kept visually quiet — an underline or button chrome on a 20pt title would
/// fight the artwork above it. The trailing glyph is the whole affordance, and it
/// swaps to a spinner in place so the row never changes height mid-tap.
class _TappableLine extends StatelessWidget {
  final String text;
  final IconData icon;
  final bool busy;
  final bool enabled;
  final Color accent;
  final double fontSize;
  final FontWeight weight;
  final Color color;
  final VoidCallback onTap;

  const _TappableLine({
    required this.text,
    required this.icon,
    required this.busy,
    required this.enabled,
    required this.accent,
    required this.fontSize,
    required this.weight,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final glyph = busy
        ? SizedBox(
            width: fontSize * 0.8,
            height: fontSize * 0.8,
            child: CircularProgressIndicator(strokeWidth: 1.8, color: accent),
          )
        : Icon(icon, size: fontSize * 0.85, color: accent.withValues(alpha: 0.75));

    return InkWell(
      onTap: enabled ? onTap : null,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            // Flexible, not Expanded: the row must hug its text so the glyph sits
            // beside the title rather than pinned to the sheet edge.
            Flexible(
              child: Text(
                text,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    color: color, fontSize: fontSize, fontWeight: weight),
              ),
            ),
            const SizedBox(width: 7),
            glyph,
          ],
        ),
      ),
    );
  }
}


/// The microphone's real level while recognition listens.
///
/// Driven by [SongRecognitionService.level] (RMS of the samples it receives),
/// eased so the bars glide instead of stepping at each chunk. The bars stand
/// in a fixed-height box, centred, so nothing around them moves.
class _LevelMeter extends StatelessWidget {
  final double level;
  final Color accent;
  const _LevelMeter({required this.level, required this.accent});

  /// The meter's shape: taller in the middle.
  static const List<double> _profile = [0.45, 0.7, 0.9, 1.0, 0.9, 0.7, 0.45];

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(end: level),
      duration: const Duration(milliseconds: 120),
      curve: Curves.easeOut,
      builder: (context, v, _) => Row(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          for (var i = 0; i < _profile.length; i++) ...[
            Container(
              width: 4,
              height: 4 + 24 * v * _profile[i],
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.5 + 0.5 * v),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            if (i != _profile.length - 1) const SizedBox(width: 4),
          ],
        ],
      ),
    );
  }
}
