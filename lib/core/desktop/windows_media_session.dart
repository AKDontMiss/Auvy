import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:auvy/core/image_cache_manager.dart';
import 'package:auvy/logic/audio_cache_manager.dart';
import 'package:auvy/services/app_commands.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Auvy as a media app to Windows: the song in Windows' media panel (the
/// taskbar's and the volume flyout's) with its cover and controls, and the
/// keyboard's media keys, through `com.auvy.app/media_session` (the runner's
/// media_session.cpp).
///
/// Fed from the same place the phones' notification and lock screen are: the
/// app's [AudioHandler], its media item and playback state. Windows'
/// buttons call the handler's play, pause, skip and seek, the methods a
/// phone's lock-screen buttons call, so they behave the same way.
class WindowsMediaSession {
  WindowsMediaSession._();

  static const MethodChannel _channel = MethodChannel('com.auvy.app/media_session');

  static StreamSubscription<MediaItem?>? _items;
  static StreamSubscription<PlaybackState>? _states;
  static AudioHandler? _handler;

  /// Whether Windows took the controls; until then the app's own media-key
  /// shortcuts stay on (see DesktopShell.shortcuts, which rebuilds on a change).
  static final ValueNotifier<bool> active = ValueNotifier(false);

  // What was last sent, so a state broadcast that changes nothing visible
  // (they arrive often) costs no channel call.
  static String _lastKey = '';
  static DateTime _lastSentAt = DateTime.fromMillisecondsSinceEpoch(0);
  static Duration _lastSentPosition = Duration.zero;
  // Remote cover URLs already resolved to a local file path for SMTC (C++
  // intentionally refuses remote URLs in CreateFromUri to prevent WinRT SSRF).
  static String? _resolvedArtUrl;
  static String? _resolvedArtPath;
  static String? _inflightArtUrl;

  static void attach(AudioHandler handler) {
    if (_handler != null) return;
    _handler = handler;
    _channel.setMethodCallHandler(_onCall);
    _items = handler.mediaItem.listen((_) => _send());
    _states = handler.playbackState.listen((_) => _send());
    unawaited(_drainPendingUrls());
  }

  static Future<void> _drainPendingUrls() async {
    try {
      final urls =
          await _channel.invokeMethod<List<dynamic>>('takePendingUrls') ??
              const [];
      for (final raw in urls) {
        final url = raw.toString();
        if (url.isNotEmpty) await AppCommands.handleExternalUrl(url);
      }
    } catch (_) {}
  }

  static Future<void> detach() async {
    await _items?.cancel();
    await _states?.cancel();
    _items = _states = null;
    _handler = null;
    _lastKey = '';
    _resolvedArtUrl = null;
    _resolvedArtPath = null;
    _inflightArtUrl = null;
    _sendGen++;
    active.value = false;
    try {
      await _channel.invokeMethod('clear');
    } catch (_) {}
  }

  /// Bumped by every send, so a late reply to an older update can't mark
  /// the session active after a newer clear (media keys then went nowhere).
  static int _sendGen = 0;

  static Future<void> _send() async {
    final handler = _handler;
    if (handler == null) return;
    final item = handler.mediaItem.value;
    final state = handler.playbackState.value;
    if (item == null || state.processingState == AudioProcessingState.idle && !state.playing) {
      ++_sendGen;
      active.value = false;
      if (_lastKey.isNotEmpty) {
        _lastKey = '';
        try {
          await _channel.invokeMethod('clear');
        } catch (_) {}
      }
      return;
    }

    // Where the song is now: updatePosition is where it was at the last
    // broadcast, which can be seconds old by the time a play/pause sends it.
    final position = state.position;
    final art = item.artUri;
    final artUrl = (art != null && (art.isScheme('http') || art.isScheme('https')))
        ? art.toString()
        : null;
    String? artPath;
    if (art != null && art.isScheme('file')) {
      artPath = art.toFilePath();
    } else if (artUrl != null) {
      artPath = AudioCacheManager().getLocalPathFromUrl(artUrl);
      if (artPath == null && _resolvedArtUrl == artUrl) {
        artPath = _resolvedArtPath;
      }
    }
    final controls = state.controls.map((c) => c.action).toSet();
    final canNext = controls.isEmpty || controls.contains(MediaAction.skipToNext);
    final canPrevious = controls.isEmpty || controls.contains(MediaAction.skipToPrevious);
    final speed = state.speed > 0 ? state.speed : 1.0;
    final repeatMode = switch (state.repeatMode) {
      AudioServiceRepeatMode.one => 'one',
      AudioServiceRepeatMode.all || AudioServiceRepeatMode.group => 'all',
      AudioServiceRepeatMode.none => 'none',
    };
    final shuffle = state.shuffleMode != AudioServiceShuffleMode.none;
    final extras = item.extras;
    final trackNumber = (extras?['android.media.metadata.TRACK_NUMBER'] as num?)?.toInt() ?? 0;
    final queueCount = (extras?['queueCount'] as num?)?.toInt() ?? 0;
    final genre = item.genre ?? '';
    final key = [
      item.id,
      item.title,
      item.artist ?? '',
      item.album ?? '',
      genre,
      trackNumber,
      queueCount,
      artPath ?? artUrl ?? '',
      item.duration?.inMilliseconds ?? 0,
      state.playing,
      speed.toStringAsFixed(2),
      repeatMode,
      shuffle,
      canNext,
      canPrevious,
    ].join('\u0001');
    // The timeline only needs resending when the position jumped (a seek)
    // rather than moved on with the clock; Windows advances it itself.
    final now = DateTime.now();
    final expected = _lastSentPosition +
        (state.playing
            ? Duration(
                milliseconds:
                    (now.difference(_lastSentAt).inMilliseconds * speed).round(),
              )
            : Duration.zero);
    final jumped = (position - expected).abs() > const Duration(seconds: 2);
    if (key == _lastKey && !jumped) return;
    final gen = ++_sendGen;
    _lastKey = key;
    _lastSentAt = now;
    _lastSentPosition = position;

    try {
      final ok = await _channel.invokeMethod<bool>('update', {
        'title': item.title,
        'artist': item.artist ?? '',
        'album': item.album ?? '',
        if (genre.isNotEmpty) 'genre': genre,
        if (trackNumber > 0) 'trackNumber': trackNumber,
        if (queueCount > 0) 'queueCount': queueCount,
        if (artPath != null && artPath.isNotEmpty) 'artPath': artPath,
        'durationMs': item.duration?.inMilliseconds ?? 0,
        'positionMs': position.inMilliseconds,
        'playing': state.playing,
        'speed': speed,
        'repeatMode': repeatMode,
        'shuffle': shuffle,
        'canNext': canNext,
        'canPrevious': canPrevious,
      });
      if (gen == _sendGen) active.value = ok ?? false;
    } on MissingPluginException {
      active.value = false;
    } catch (_) {}

    // Streamed track whose cover isn't cached yet: fetch via the SSRF-guarded
    // Dart image cache and push the local file path to SMTC once ready.
    if (artUrl != null && (artPath == null || artPath.isEmpty)) {
      _resolveRemoteArtForSmtc(artUrl);
    }
  }

  static Future<void> _resolveRemoteArtForSmtc(String url) async {
    if (_inflightArtUrl == url) return;
    _inflightArtUrl = url;
    try {
      final file = await CustomImageCacheManager().getSingleFile(url);
      if (_inflightArtUrl == url) _inflightArtUrl = null;
      // Only discard if the track actually changed; state ticks/duration updates
      // for the same track must never drop the resolved cover.
      if (_handler?.mediaItem.value?.artUri?.toString() != url) return;
      _resolvedArtUrl = url;
      _resolvedArtPath = file.path;
      // Re-run _send() so SMTC picks up the now-local artPath.
      _lastKey = '';
      await _send();
    } catch (_) {
      if (_inflightArtUrl == url) _inflightArtUrl = null;
    }
  }

  static Future<Object?> _onCall(MethodCall call) async {
    if (call.method == 'openUrl') {
      final url = (call.arguments ?? '').toString();
      if (url.isNotEmpty) {
        await AppCommands.handleExternalUrl(url);
      }
      return null;
    }
    final handler = _handler;
    if (handler == null) return null;
    switch (call.method) {
      case 'button':
        switch (call.arguments) {
          case 'play':
            await handler.play();
          case 'pause':
            await handler.pause();
          case 'next':
            await handler.skipToNext();
          case 'previous':
            await handler.skipToPrevious();
          // Stop in the panel pauses: the handler's stop() ends the whole
          // session, which no press in the panel should do.
          case 'stop':
            await handler.pause();
        }
      case 'seek':
        final ms = (call.arguments as num?)?.toInt();
        if (ms != null) await handler.seek(Duration(milliseconds: ms));
      case 'repeat':
        final mode = switch (call.arguments) {
          'one' => AudioServiceRepeatMode.one,
          'all' => AudioServiceRepeatMode.all,
          _ => AudioServiceRepeatMode.none,
        };
        await handler.setRepeatMode(mode);
      case 'shuffle':
        await handler.setShuffleMode(
          call.arguments == true
              ? AudioServiceShuffleMode.all
              : AudioServiceShuffleMode.none,
        );
    }
    return null;
  }
}
