import 'package:flutter/services.dart';

/// Commands from outside Auvy's screens, over one channel on both platforms.
///
/// What sends them:
///   iPhone   Siri and the Shortcuts app (App Intents), the home-screen and
///            lock-screen widgets, the Control Center button, the icon's
///            long-press menu, `auvy://` links.
///   Android  the icon's long-press menu and pinned playlist shortcuts, the
///            Quick Settings tile, Android's voice search, links shared or opened
///            into Auvy.
///
/// Each is a name and arguments. Native keeps any that arrive before Dart is
/// listening (a cold start from a shortcut) and hands them over on
/// [attachPlayback]. Playback commands run as soon as the audio handler is up;
/// the ones that need a screen ([_screenCommands]) wait for [attachScreen].
///
/// The handler's answer goes back to the sender: Siri speaks it ("Playing Liked
/// Songs", "Your Top 50 is empty").
class AppCommands {
  AppCommands._();

  static const MethodChannel _channel = MethodChannel('com.auvy.app/commands');

  /// Commands that open something on screen. Every other command is playback.
  static const _screenCommands = {'openLink', 'openSearch', 'openNowPlaying'};

  /// Playback commands that can't start anything.
  static const _harmless = {'pause'};

  /// Where an outside command asks first. Native marks what Auvy itself sent
  /// as `trusted` (Android: its shortcuts, pinned
  /// playlists, tile and widget, which carry a per-install secret; iPhone:
  /// quick actions and Siri's App Intents); anything else (an `auvy://` link,
  /// another app's intent, a share, voice search) may open a screen but not
  /// start playback until the listener taps Play. Unmarked counts as untrusted.
  static bool _isTrusted(Map<String, dynamic> args) => args['trusted'] == true;

  /// Untrusted external callers may only ask confirmation for this explicit
  /// allowlist of playback commands (never arbitrary or internal commands like
  /// toggleLike that would get a misleading fallback description).
  static const _confirmableExternal = {
    'play',
    'togglePlay',
    'next',
    'previous',
    'searchPlay',
    'playPlaylist',
    'playCollection',
  };

  /// What an outside command would do, for the question asked before it runs.
  static String describe(String name, Map<String, dynamic> args) {
    String quoted(Object? v) {
      final s = (v ?? '').toString().trim();
      return '“${s.length > 80 ? '${s.substring(0, 80)}…' : s}”';
    }

    switch (name) {
      case 'play':
      case 'togglePlay':
        return 'start playing';
      case 'next':
        return 'skip to the next song';
      case 'previous':
        return 'go back a song';
      case 'searchPlay':
        return 'play ${quoted(args['query'])}';
      case 'playPlaylist':
        return 'play your playlist ${quoted(args['name'])}';
      case 'playCollection':
        switch (args['id']) {
          case 'liked':
            return 'play your Liked Songs';
          case 'weekly':
            return 'play your Weekly Discovery';
          case 'top50':
            return 'play your Top 50';
        }
        return 'play one of your collections';
    }
    return 'play something';
  }

  static Future<String?> Function(String name, Map<String, dynamic> args)? _playback;
  static Future<String?> Function(String name, Map<String, dynamic> args)? _screen;
  static final List<(String, Map<String, dynamic>)> _waitingForScreen = [];
  static bool _listening = false;

  /// Called by the audio handler once it can play. Takes any commands that
  /// arrived during startup.
  static Future<void> attachPlayback(
      Future<String?> Function(String name, Map<String, dynamic> args) handler) async {
    _playback = handler;
    if (!_listening) {
      _listening = true;
      _channel.setMethodCallHandler(_onCall);
    }
    try {
      final pending = await _channel.invokeMethod<List<dynamic>>('ready') ?? const [];
      for (final raw in pending) {
        if (raw is! Map) continue;
        await _dispatch((raw['command'] ?? '').toString(), _args(raw['args']));
      }
    } on MissingPluginException {
      // A headless engine (Android's media-button or widget boot) has no
      // command channel; nothing can be waiting in it.
    } catch (e) {
      print('command: could not take pending commands: $e');
    }
  }

  /// An Activity attached to an engine that started without one (Android
  /// Auto, no screen): the command channel exists only now, so the earlier
  /// "ready" failed and native kept every widget, tile, shortcut and shared
  /// link command waiting for good. Says ready again.
  static Future<void> reannounce() async {
    final h = _playback;
    if (h != null) await attachPlayback(h);
  }

  /// Called by the main layout once there is a screen to open things on.
  static void attachScreen(
      Future<String?> Function(String name, Map<String, dynamic> args) handler) {
    _screen = handler;
    final waiting = List.of(_waitingForScreen);
    _waitingForScreen.clear();
    for (final (name, args) in waiting) {
      handler(name, args);
    }
  }

  static void detachScreen(Future<String?> Function(String, Map<String, dynamic>) handler) {
    if (identical(_screen, handler)) _screen = null;
  }

  /// Runs a command from inside the app (a pasted link in Search, say, or one
  /// the listener confirmed), through the same path as one from outside.
  static Future<String?> run(String name, [Map<String, dynamic> args = const {}]) =>
      _dispatch(name, {...args, 'trusted': true});

  /// The user's playlist names, for Siri's playlist picker and the long-press
  /// menu. Native keeps the last list, so Siri can offer them with Auvy closed.
  static void publishPlaylists(List<String> names) {
    _channel.invokeMethod('setPlaylists', {'names': names}).catchError((_) => null);
  }

  /// Android: puts a shortcut on the home screen that plays [name]. False when
  /// the launcher can't pin shortcuts.
  static Future<bool> pinPlaylist(String name, {String image = ''}) async {
    try {
      return await _channel.invokeMethod<bool>('pinPlaylist', {'name': name, 'image': image}) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// Whether a web link sits on the clipboard, asked without reading it (no
  /// paste prompt on iPhone, no "pasted" notice on Android). [changeCount]
  /// identifies the copy, so the same one isn't offered twice. Null when the
  /// platform can't say.
  static Future<({int changeCount, bool hasUrl})?> clipboardHint() async {
    try {
      final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>('clipboardHint');
      if (raw == null) return null;
      return (
        changeCount: (raw['changeCount'] as num?)?.toInt() ?? 0,
        hasUrl: raw['hasURL'] == true,
      );
    } catch (_) {
      return null;
    }
  }

  /// Android: opens Auvy's "Open by default" settings, where music links can be
  /// allowed to open in Auvy. False where there is no such screen (iPhone).
  static Future<bool> openLinkSettings() async {
    try {
      return await _channel.invokeMethod<bool>('openLinkSettings') ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<dynamic> _onCall(MethodCall call) async {
    if (call.method != 'run') return null;
    final raw = call.arguments;
    if (raw is! Map) return null;
    return _dispatch((raw['command'] ?? '').toString(), _args(raw['args']));
  }

  static Map<String, dynamic> _args(Object? raw) =>
      raw is Map ? raw.map((k, v) => MapEntry(k.toString(), v)) : <String, dynamic>{};

  static Future<String?> _dispatch(String name, Map<String, dynamic> args) async {
    if (name.isEmpty) return null;
    final trusted = _isTrusted(args);
    // Where it came from and what, never the arguments themselves: a link or a
    // search is listening history.
    print('command: $name from ${args['from'] ?? 'unknown'}'
        '${args['held'] == true ? ' (held until start-up)' : ''}'
        '${trusted ? '' : ' (from outside)'}');
    try {
      if (!trusted) {
        if (name == 'openLink') {
          // Only Siri's own links play in the background.
          args = {...args}..remove('background');
        } else if (!_screenCommands.contains(name) && !_harmless.contains(name)) {
          if (!_confirmableExternal.contains(name)) {
            print('command: rejected unrecognized untrusted command $name');
            return null;
          }
          return await _toScreen('confirmCommand', {'name': name, 'args': args});
        }
      }
      // A link from Siri plays in the background; one shared into the app opens
      // the sheet.
      if (_screenCommands.contains(name) && args['background'] != true) {
        return await _toScreen(name, args);
      }
      final playback = _playback;
      if (playback == null) {
        print('command: $name arrived before the player was ready');
        return null;
      }
      return await playback(name, args);
    } catch (e) {
      print('ERROR: command $name failed: $e');
      return "Auvy couldn't do that right now.";
    }
  }

  /// Hands a command to the screen, or holds it until there is one.
  static Future<String?> _toScreen(String name, Map<String, dynamic> args) async {
    final screen = _screen;
    if (screen == null) {
      _waitingForScreen.add((name, args));
      return null;
    }
    return await screen(name, args);
  }
}
