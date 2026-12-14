import 'dart:async';

import 'package:audio_service/audio_service.dart';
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

  static void attach(AudioHandler handler) {
    if (_handler != null) return;
    _handler = handler;
    _channel.setMethodCallHandler(_onCall);
    _items = handler.mediaItem.listen((_) => _send());
    _states = handler.playbackState.listen((_) => _send());
  }

  static Future<void> detach() async {
    await _items?.cancel();
    await _states?.cancel();
    _items = _states = null;
    _handler = null;
    _lastKey = '';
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
    final gen = ++_sendGen;
    final item = handler.mediaItem.value;
    final state = handler.playbackState.value;
    if (item == null || state.processingState == AudioProcessingState.idle && !state.playing) {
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
    final controls = state.controls.map((c) => c.action).toSet();
    final canNext = controls.contains(MediaAction.skipToNext);
    final canPrevious = controls.contains(MediaAction.skipToPrevious);
    final key = [
      item.id,
      item.title,
      item.artist ?? '',
      item.album ?? '',
      art?.toString() ?? '',
      item.duration?.inMilliseconds ?? 0,
      state.playing,
      canNext,
      canPrevious,
    ].join('\u0001');
    // The timeline only needs resending when the position jumped (a seek)
    // rather than moved on with the clock; Windows advances it itself.
    final now = DateTime.now();
    final expected = _lastSentPosition +
        (state.playing ? now.difference(_lastSentAt) : Duration.zero);
    final jumped = (position - expected).abs() > const Duration(seconds: 2);
    if (key == _lastKey && !jumped) return;
    _lastKey = key;
    _lastSentAt = now;
    _lastSentPosition = position;

    try {
      final ok = await _channel.invokeMethod<bool>('update', {
        'title': item.title,
        'artist': item.artist ?? '',
        'album': item.album ?? '',
        if (art != null && art.isScheme('file')) 'artPath': art.toFilePath(),
        if (art != null && (art.isScheme('http') || art.isScheme('https')))
          'artUrl': art.toString(),
        'durationMs': item.duration?.inMilliseconds ?? 0,
        'positionMs': position.inMilliseconds,
        'playing': state.playing,
        'canNext': controls.isEmpty || controls.contains(MediaAction.skipToNext),
        'canPrevious': controls.isEmpty || controls.contains(MediaAction.skipToPrevious),
      });
      if (gen == _sendGen) active.value = ok ?? false;
    } on MissingPluginException {
      active.value = false;
    } catch (_) {}
  }

  static Future<Object?> _onCall(MethodCall call) async {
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
    }
    return null;
  }
}
