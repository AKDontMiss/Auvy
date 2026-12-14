import 'dart:io' show Platform;

import 'package:auvy/logic/audio_cache_manager.dart';
import 'package:auvy/core/desktop/hosted_channels.dart';
import 'package:auvy/core/desktop/windows_player.dart';
import 'package:auvy/core/desktop/windows_prefs_store.dart';
import 'package:auvy/core/large_prefs_store.dart';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/widgets.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:auvy/core/desktop/windows_system_channels.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:media_kit/media_kit.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Brings up the computer builds' platform layer (Windows and the Mac).
///
/// Most of the phones' native layers (Kotlin, Swift) are replaced on a computer
/// by Dart hosts answering the same channels (see HostedChannels), so this is
/// the only place the app's start-up differs there. Sign-in
/// (`com.auvy.app/cookies`), the system's media controls and the tray are
/// native, in each runner: windows/runner (WebView2, the media session, the
/// notification-area icon) and macos/Runner (WKWebView, Now Playing, the
/// menu-bar item).
class DesktopPlatform {
  DesktopPlatform._();

  /// Saves the app's own pending changes (position, library, taste) before
  /// the process ends. Quitting with the window open (tray Quit, the
  /// updater) never reports "hidden" to Dart: the engine queues it on
  /// WM_DESTROY and is destroyed before it runs, so the hooks that save on
  /// leaving never ran. Awaited by the exit flush, before the stores.
  static final List<Future<void> Function()> beforeExit = [];

  static bool get isWindows => !kIsWeb && Platform.isWindows;

  static bool get isMac => !kIsWeb && Platform.isMacOS;

  /// The reason on a computer row for something the phones have and this
  /// computer does not yet.
  static String get notYet =>
      isMac ? 'Not available on the Mac yet' : 'Not available on Windows yet';

  /// Windows or the Mac: the computer's layout, mouse and keys, and the Dart
  /// platform layer. What is about Windows itself (its folders, its Firestore
  /// SDK, the Win32 calls) still asks [isWindows].
  static bool get isComputer => isWindows || isMac;

  static bool get _isIOS => !kIsWeb && Platform.isIOS;

  /// Why silence skipping is off on this device, or null where it works.
  /// Windows and the Mac (both libmpv): libmpv's silence filter removes the quiet stretches from what is
  /// heard but its clock then runs behind the song, so lyrics, the seek bar
  /// and the song's end would drift. iPhone: AVPlayer has no silence trimmer
  /// (AuvyPlayer answers setSkipSilence as unsupported). The equaliser and key
  /// shift work on Windows (see WindowsPlayerHost's audio effects).
  static String? get skipSilenceUnavailable => isComputer
      ? notYet
      : _isIOS
          ? 'Not available on iPhone'
          : null;

  /// Why key shift (pitch without speed) is off on this device, or null where
  /// it works. AVPlayer has no independent pitch shift (AuvyPlayer answers
  /// setPitch as unsupported), so the iPhone shows only the speed; the Mac's
  /// libmpv lacks the filters it is built from.
  static String? get pitchUnavailable => _isIOS
      ? 'Not available on iPhone'
      // The Mac's FFmpeg has no asetrate or atempo (see WindowsPlayerHost).
      : isMac
          ? notYet
          : null;

  /// Firebase's settings on a computer, where there is no config file for it
  /// to read (the phones read google-services.json and GoogleService-Info.plist).
  /// The build passes the same project's values as defines: Windows from
  /// android/app/google-services.json (tool/build_windows.ps1), the Mac from
  /// ios/Runner/GoogleService-Info.plist (tool/build_macos.sh). Null on the
  /// phones, and on a computer build without them (cloud backup is then off).
  static FirebaseOptions? get firebaseOptions {
    if (!isComputer) return null;
    const apiKey = String.fromEnvironment('AUVY_FIREBASE_KEY');
    const appId = String.fromEnvironment('AUVY_FIREBASE_APP_ID');
    const senderId = String.fromEnvironment('AUVY_FIREBASE_SENDER_ID');
    const projectId = String.fromEnvironment('AUVY_FIREBASE_PROJECT_ID');
    const bucket = String.fromEnvironment('AUVY_FIREBASE_BUCKET');
    if (apiKey.isEmpty || appId.isEmpty || senderId.isEmpty || projectId.isEmpty) return null;
    return const FirebaseOptions(
      apiKey: apiKey,
      appId: appId,
      messagingSenderId: senderId,
      projectId: projectId,
      storageBucket: bucket == '' ? null : bucket,
    );
  }

  /// Must run before anything else touches the binding: the hosted channels
  /// live in the binding's messenger.
  static void ensureBinding() {
    if (isComputer) HostedChannelsBinding.ensureInitialized();
  }

  /// Registers the channel hosts and the libraries they stand on. Before the
  /// first channel call (main's native-player probe).
  static void install() {
    if (!isComputer) return;
    WindowsPrefsStore? prefs;
    if (isWindows) {
      // Before LargePrefsStore.install, which wraps whatever store is in place.
      // The Mac keeps the platform store (NSUserDefaults), as the iPhone does.
      prefs = WindowsPrefsStore();
      SharedPreferencesStorePlatform.instance = prefs;
      // sqflite has no Windows plugin; the same API runs on SQLite through FFI.
      // On the Mac sqflite's own plugin runs it.
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    }
    MediaKit.ensureInitialized();
    final playerHost = WindowsPlayerHost();
    HostedChannels.register(playerHost);
    WidgetsBinding.instance.addObserver(_FlushOnExit(prefs, playerHost));
    for (final host in windowsSystemChannels()) {
      HostedChannels.register(host);
    }
  }
}

/// Writes the preferences still waiting (WindowsPrefsStore coalesces writes,
/// and LargePrefsStore writes its files asynchronously) and disposes the
/// desktop audio engine before the window closes the app.
class _FlushOnExit with WidgetsBindingObserver {
  _FlushOnExit(this._prefs, this._playerHost);
  final WindowsPrefsStore? _prefs;
  final WindowsPlayerHost _playerHost;

  @override
  Future<AppExitResponse> didRequestAppExit() async {
    // Data first, each step bounded, the player last: a hung libmpv teardown
    // awaited first meant nothing was saved and Quit never finished (and the
    // updater's wait for the app to close ran out).
    Future<void> bounded(Future<void> Function() step, int seconds) async {
      try {
        await step().timeout(Duration(seconds: seconds));
      } catch (_) {}
    }

    await bounded(
        () => Future.wait([
              for (final hook in DesktopPlatform.beforeExit)
                Future(hook).catchError((_) {}),
            ]),
        4);
    // The cache index's own write is coalesced too; queue it into prefs first.
    await bounded(() => AudioCacheManager().flushIndex(), 2);
    final store = SharedPreferencesStorePlatform.instance;
    if (store is LargePrefsStore) await bounded(store.flush, 4);
    final prefs = _prefs;
    if (prefs != null) await bounded(prefs.flush, 4);
    await bounded(_playerHost.dispose, 3);
    return AppExitResponse.exit;
  }
}
