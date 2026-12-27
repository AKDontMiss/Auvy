import 'dart:async';
import 'package:auvy/logic/podcast_ids.dart';
import 'package:auvy/services/app_commands.dart';
import 'dart:io' show Platform;
import 'package:auvy/core/large_prefs_store.dart';
import 'package:auvy/services/catalog_api_client.dart';
import 'dart:ui' show PlatformDispatcher;
import 'package:auvy/services/activity_log.dart';
import 'package:auvy/services/performance_monitor.dart';
import 'package:auvy/presentation/widgets/flow_motion.dart';
import 'package:flutter/material.dart';
import 'package:auvy/core/native_licenses.dart';

import 'package:auvy/core/native_audio_engine.dart';
import 'package:auvy/core/net/app_token.dart';
import 'package:auvy/presentation/widgets/dynamic_background.dart';
import 'package:flutter/services.dart';
import 'package:flutter/gestures.dart' show kBackMouseButton;
import 'package:auvy/core/app_navigation.dart';
import 'package:auvy/logic/audio_cache_manager.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:auvy/services/haptic_service.dart';
import 'package:auvy/services/listening_policy.dart';
import 'package:auvy/services/alarm_service.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/providers/density_provider.dart';
import 'package:auvy/presentation/widgets/splash_screen.dart';
import 'package:auvy/logic/session_cookie_manager.dart';
import 'package:auvy/providers/connectivity_provider.dart';
// LicenseRegistry/LicenseEntryWithLineBreaks are imported for the GPL licence
// registration in main().
import 'package:flutter/foundation.dart'
    show kDebugMode, kIsWeb, kReleaseMode, LicenseRegistry, LicenseEntryWithLineBreaks;
import 'package:firebase_core/firebase_core.dart';
import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseFirestore, Settings;
import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:auvy/services/cloud_sync_service.dart';
import 'package:auvy/logic/stall_watchdog.dart';
import 'package:auvy/logic/recognition/headless_recognition.dart'
    show headlessRecognitionMain;
import 'package:auvy/presentation/pages/alarm_ringing_page.dart'
    show alarmWindowMain;
import 'package:auvy/core/app_colors.dart';
import 'package:auvy/services/device_info_service.dart';
import 'package:auvy/core/utils/container_path_resolver.dart';
import 'package:auvy/core/desktop/desktop_platform.dart';
import 'package:auvy/presentation/widgets/apple_glass_slider.dart';
import 'package:auvy/core/desktop/mac_file_secure_storage.dart';
import 'package:auvy/core/desktop/windows_firebase_preflight.dart';
import 'package:auvy/providers/account_provider.dart';
import 'package:path_provider/path_provider.dart';
import 'package:auvy/core/desktop/windows_system_channels.dart' show DesktopToast;
import 'package:auvy/presentation/desktop/desktop_shell.dart' show DesktopScrollBehavior;

/// Entry point for the headless engine that identifies a quick-settings capture
/// while Auvy is closed. Started by name from AudioCaptureService.
///
/// It must live in main.dart: the engine only looks up named entry points in the
/// root library. The `show` import above is also required, because it is what
/// compiles the implementation into the app; it is not an unused import.
@pragma('vm:entry-point')
Future<void> auvyHeadlessRecognitionMain() => headlessRecognitionMain();

/// Entry point for Android's standalone lock-screen wake-up alarm Activity
/// (`AlarmActivity`). Runs in an isolated engine without plugins so the alarm
/// operates independently of Auvy's main app task.
@pragma('vm:entry-point')
Future<void> auvyAlarmMain() => alarmWindowMain();

void main(List<String> args) {
  // Run the app in a zone that silences print() in release builds (each print is
  // a synchronous platform log write). Debug builds keep full logging.
  runZoned(
    // Async because the headless check below must finish before runApp.
    () async {
      // Computers: the platform channels the phones answer natively are answered
      // by Dart hosts (lib/core/desktop/), installed in the binding before
      // anything calls them.
      DesktopPlatform.ensureBinding();
      WidgetsFlutterBinding.ensureInitialized();
      DesktopPlatform.install();
      for (final arg in args) {
        if (arg.toLowerCase().startsWith('auvy://')) {
          unawaited(AppCommands.handleExternalUrl(arg));
          break;
        }
      }

      // The public Mac release keeps its secure storage in a private file, not
      // the keychain (see MacFileSecureStorage). Before anything reads it.
      if (Platform.isMacOS && kMacPublicRelease) {
        MacFileSecureStorage.install((await getApplicationSupportDirectory()).path);
      }

      // iPhone: large preference values (the library, taste data, history) go to
      // files, out of iOS's 4 MB settings store. Before anything reads a
      // preference, because SharedPreferences caches its first read. See
      // LargePrefsStore.
      await LargePrefsStore.install();

      // Start the activity log first, so startup problems are captured. Recording
      // stays off unless the user enabled it.
      await ActivityLog.instance.init();
      final prefsNote = LargePrefsStore.startupNote;
      if (prefsNote != null) print(prefsNote);
      await DeviceInfoService.init();
      await ContainerPathResolver.ensureInitialized();

      // Performance sampler. Does nothing unless the activity log is on (or this is
      // an AUVY_DEBUG_LOG build).
      PerformanceMonitor.instance.syncWithDiagnostics();

      // GPL-3.0 §4: ship the licence text with the program. Registered here so it
      // appears at the top of the licence page the About screen opens. Loaded only
      // when that page is viewed.
      LicenseRegistry.addLicense(() async* {
        yield LicenseEntryWithLineBreaks(
          const <String>['Auvy'],
          await rootBundle.loadString('LICENSE'),
        );
      });
      // Native libraries the Dart-generated list doesn't know about.
      if (!kIsWeb && Platform.isIOS) {
        LicenseRegistry.addLicense(() async* {
          yield const LicenseEntryWithLineBreaks(<String>['libwebp'], kLibwebpLicense);
        });
      }
      if (!kIsWeb && (Platform.isWindows || Platform.isMacOS)) {
        LicenseRegistry.addLicense(() async* {
          yield LicenseEntryWithLineBreaks(<String>['libmpv', 'FFmpeg'],
              Platform.isWindows ? kLibmpvLicense : kLibmpvMacLicense);
          if (Platform.isWindows) {
            yield const LicenseEntryWithLineBreaks(<String>['WebView2'], kWebView2License);
          }
        });
      }
      // The native SDKs each platform links (Dart packages list themselves).
      if (!kIsWeb) {
        LicenseRegistry.addLicense(() async* {
          yield const LicenseEntryWithLineBreaks(<String>['Firebase'], kFirebaseNotice);
          if (Platform.isAndroid) {
            yield const LicenseEntryWithLineBreaks(
                <String>['AndroidX', 'Media3 (ExoPlayer)', 'Material Components', 'Guava', 'Kotlin'],
                kAndroidNativeNotice);
          }
          if (Platform.isIOS || Platform.isMacOS) {
            yield const LicenseEntryWithLineBreaks(
                <String>['gRPC', 'Abseil', 'BoringSSL', 'Promises', 'GTMSessionFetcher', 'GoogleUtilities'],
                kAppleNativeNotice);
            yield const LicenseEntryWithLineBreaks(<String>['LevelDB'], kLevelDbLicense);
            yield const LicenseEntryWithLineBreaks(<String>['nanopb'], kNanopbLicense);
          }
          yield const LicenseEntryWithLineBreaks(<String>['Apache License 2.0'], kApache2License);
        });
      }

      // Image cache limit. Decoded artwork is uncompressed (a 1200×1200 cover is about
      // 5.8 MB), and Flutter's 100 MB default makes the app an easy target for being
      // killed in the background. 48 MB is plenty since AuvyImage decodes at the
      // painted size.
      PaintingBinding.instance.imageCache.maximumSizeBytes = 48 << 20;

      // Swallow two known framework races that are not app bugs; everything else
      // still propagates:
      //  • Material's ink renderer handling a scroll-end notification after its
      //    route was popped mid-scroll.
      //  • The debug-only '!semantics.parentDataDirty' assertion, triggered by
      //    accessibility services during layout.
      final defaultOnError = FlutterError.onError;
      FlutterError.onError = (details) {
        if (details.toString().contains('semantics.parentDataDirty')) return;
        // Debug: print the full report every time (the default collapses repeats).
        if (kDebugMode) {
          FlutterError.dumpErrorToConsole(details, forceReport: true);
          return;
        }
        defaultOnError?.call(details);
      };
      PlatformDispatcher.instance.onError = (error, stack) {
        final msg = error.toString();
        if (msg.contains('Cannot get renderObject of inactive element') &&
            stack.toString().contains('dispatchScrollEndNotification')) {
          print('Ignored benign framework race: ink renderer got scroll-end after pop');
          return true;
        }
        // Into the activity log as well: the engine's own report goes only to
        // the system log (the Xcode console on iPhone), so an exported log would
        // otherwise show no trace of it.
        final top = stack
            .toString()
            .split('\n')
            .where((l) => l.trim().isNotEmpty)
            .take(5)
            .join(' | ');
        print('ERROR: uncaught — $msg @ $top');
        return false; // not handled — normal crash reporting continues
      };

      // Decide whether there is a screen before calling runApp.
      //
      // audio_service starts a headless Flutter engine that runs main() whenever its
      // service starts without an Activity (a quick-settings tile, a widget update, a
      // headset button, a Bluetooth connect, the system's media-resumption probe).
      // Building the whole app there would resolve streams and touch the library with
      // nothing on screen, racing the real app.
      //
      // The reliable signal is whether the native player channel exists: MainActivity
      // registers it, and a headless engine does not have it. The check costs one
      // channel call; in a headless engine it fails immediately.
      // Starts the real app exactly once, however it was reached.
      var appStarted = false;
      void startApp(String why) {
        if (appStarted) return;
        appStarted = true;
        print('Starting app UI ($why)');

        // 1. Start the UI immediately so launch never hangs.
        // Stall watchdog (only with --dart-define=AUVY_DEBUG_LOG=true): detects
        // main-isolate freezes, which frame statistics cannot see.
        StallWatchdog.start();
        runApp(const ProviderScope(child: MyApp()));

        // 2. Start the heavier background services without blocking the UI.
        _initBackgroundServices();
      }

      // Headless: don't start the app, but stay ready. MainActivity reuses
      // audio_service's cached engine, so the engine that started headless may later
      // gain a screen, and main() will not run again. When an Activity attaches, the
      // platform side pings `auvy/engine_lifecycle` and the app starts then.
      //
      // The one exception is Android Auto. The car browses and plays through
      // audio_service, whose requests queue until the app registers its handler,
      // so a car connected to a phone with Auvy closed showed a spinner forever.
      // While the car is connected (AuvyApplication answers on `auvy/engine`),
      // the engine gets its own native player and the app starts with no screen.
      const engine = MethodChannel('auvy/engine');
      Future<bool> startForCar() async {
        if (appStarted) return true;
        try {
          if (await engine.invokeMethod<bool>('carConnected') != true) return false;
          await engine.invokeMethod<bool>('attachPlayer');
        } catch (_) {
          return false; // iOS, or a build without the hook: no car start
        }
        NativeAudioEngine.onActivityAttached();
        await NativeAudioEngine.isMusicActive();
        if (!NativeAudioEngine.platformAvailable) return false;
        startApp('Android Auto connected, no screen');
        return true;
      }

      Future<bool> startForMediaResume() async {
        if (appStarted) return true;
        try {
          if (await engine.invokeMethod<bool>('consumeMediaResume') != true) return false;
          await engine.invokeMethod<bool>('attachPlayer');
        } catch (_) {
          return false;
        }
        NativeAudioEngine.onActivityAttached();
        await NativeAudioEngine.isMusicActive();
        if (!NativeAudioEngine.platformAvailable) return false;
        startApp('Android media resumption, no screen');
        return true;
      }

      const lifecycle = MethodChannel('auvy/engine_lifecycle');
      lifecycle.setMethodCallHandler((call) async {
        if (call.method == 'carConnected') {
          await startForCar();
          return null;
        }
        if (call.method == 'mediaResume') {
          await startForMediaResume();
          return null;
        }
        if (call.method != 'activityAttached') return null;
        // The Activity registered its channels on this engine, so clear the earlier
        // "no native player" verdict.
        NativeAudioEngine.onActivityAttached();
        await NativeAudioEngine.isMusicActive();
        if (NativeAudioEngine.platformAvailable) {
          startApp('Activity attached to a previously headless engine');
        }
        unawaited(AppCommands.reannounce());
        return null;
      });

      await NativeAudioEngine.isMusicActive();
      if (!NativeAudioEngine.platformAvailable) {
        if (await startForCar()) return;
        if (await startForMediaResume()) return;
        print('STOP: No native player in this engine — it has no screen. NOT '
            'starting the app YET. (headless service engine: QS tile render, '
            'widget update, media button, Bluetooth connect, media-resumption '
            'probe). Armed: will start if an Activity attaches, Android Auto '
            'connects, or media resumption requests playback.');
        return;
      }

      startApp('normal launch with a screen');
    },
    zoneSpecification: ZoneSpecification(
      print: (self, parent, zone, line) {
        // Every print passes through here, so the activity log records it without any
        // call-site changes. This sits before the release check because the point is to
        // record release builds. When the log is off this costs one boolean check.
        ActivityLog.instance.add(line);

        // Release builds drop print() output; debug builds keep it. Build with
        // --dart-define=AUVY_DEBUG_LOG=true to see Dart logs in a release build.
        const debugLog =
            bool.fromEnvironment("AUVY_DEBUG_LOG", defaultValue: false);
        if (!kReleaseMode || debugLog) {
          parent.print(zone, line);
        } else if (ActivityLog.instance.isEnabled) {
          // A release build with the activity log on also mirrors to the
          // system console, for USB debugging — redacted, like the log file,
          // because the system log outlives the app and ships in diagnostics.
          parent.print(zone, ActivityLog.redact(line));
        }
      },
    ),
  );
}

Future<bool> _initFirebaseCore() async {
  final t = DateTime.now();
  try {
    // Null on the phones, which read their config files; a computer has none.
    await Firebase.initializeApp(options: DesktopPlatform.firebaseOptions);
    // Windows: Firestore's on-disk cache is opened synchronously on the thread
    // that also draws the window, which froze the app for about two seconds at
    // every launch. Auvy keeps its own local copy of everything it syncs, so on
    // Windows the cloud is read as the backup it is, without that cache.
    if (DesktopPlatform.isWindows) {
      FirebaseFirestore.instance.settings = const Settings(persistenceEnabled: false);
    }
    // App Check attests that requests come from the genuine app. Safe to activate
    // before enforcement is enabled in the Firebase console.
    //   • Debug builds use the debug provider; register the printed debug token in
    //     Firebase console → App Check → Manage debug tokens.
    //   • Release builds use Play Integrity (Android) and App Attest (iOS).
    //
    // Firestore access is currently protected by the security rules (the user's uid
    // from the Worker's custom token), not by App Check. To enforce App Check:
    // Firebase console → App Check → register both apps → set Firestore to
    // "Enforced".
    //
    // Android and iOS only: on a computer App Check offers nothing but a debug
    // provider, which attests no one and must not ship in a release.
    if (Platform.isAndroid || Platform.isIOS) {
      try {
        await FirebaseAppCheck.instance.activate(
          providerAndroid: kDebugMode
              ? const AndroidDebugProvider()
              : const AndroidPlayIntegrityProvider(),
          providerApple: kDebugMode
              ? const AppleDebugProvider()
              : const AppleAppAttestProvider(),
        );
        print('App Check activated (${kDebugMode ? "debug" : "playIntegrity/appAttest"})');
      } catch (e) {
        print("WARN: App Check activation failed (non-fatal): $e");
      }
    }
    CloudSyncService.markAvailable();
    print("Firebase ready — cloud sync enabled");
    print('boot: firebase ${DateTime.now().difference(t).inMilliseconds}ms');
    return true;
  } catch (e) {
    print("Firebase not configured — running local-only: $e");
    print('boot: firebase ${DateTime.now().difference(t).inMilliseconds}ms');
    return false;
  }
}

/// Starts Firebase and App Check, or stays local-only.
///
/// Runs alongside the other startup work. Everything is inside a try, so a
/// missing Firebase config leaves the app working without cloud sync.
Future<void> _initFirebase() async {
  if (DesktopPlatform.isWindows) {
    if (DesktopPlatform.firebaseOptions == null) {
      print('Firebase not configured — running local-only (no desktop options)');
      return;
    }
    // Windows: FirebaseAuthPlugin::GetPluginConstantsForFirebaseApp runs
    // synchronously on the Win32 UI thread during InitializeApp and can block
    // for 300s (libcurl's default connect timeout) if securetoken.googleapis.com
    // is blocked or blackholed. Probe reachability asynchronously first.
    await WindowsFirebasePreflight.runGuarded(_initFirebaseCore);
    return;
  }
  await _initFirebaseCore();
}

Future<void> _initBackgroundServices() async {
  // Is there a UI to serve? A headless engine (see main) would otherwise run
  // everything below with no screen, including permission requests nobody can
  // answer. In a normal launch the player's own probe has usually already set
  // the result, so this costs nothing.
  await NativeAudioEngine.isMusicActive();
  if (!NativeAudioEngine.platformAvailable) {
    print('STOP: headless engine (no Activity) — skipping app startup entirely');
    return;
  }

  // Load .env first, so anything reading it during startup sees its values.
  // Release builds do not bundle .env (keys arrive via --dart-define), so a
  // missing file is normal and not logged as a warning.
  try {
    await dotenv.load(fileName: ".env");
  } catch (_) {
    print("no .env on this build — keys come from --dart-define (expected)");
  }

  // The haptics setting must apply app-wide even if Settings is never opened.
  try {
    final prefs = await SharedPreferences.getInstance();
    HapticService.enabled = prefs.getBool('auvy_haptics_enabled') ?? true;
    // The history-pause switches gate hot paths and must be set before the first
    // play.
    ListeningPolicy.reloadFrom(prefs);
    // The alarm may be what launched the app, so its config is needed up front.
    AlarmService.reloadFrom(prefs);
    // Apply the keep-screen-on and screenshot-blocking settings now.
    ListeningPolicy.applyKeepScreenOn();
    ListeningPolicy.applyBlockScreenshots();
  } catch (e) { print("WARN: Haptics pref load failed: $e"); }

  // The audio cache scan, the session restore and Firebase start in parallel,
  // since none depends on the others. Each keeps its own try/catch so one failure
  // cannot stop the rest. The preferences block above stays first because the
  // alarm launch handler needs it.
  final bootStart = DateTime.now();
  await Future.wait([
    () async {
      final t = DateTime.now();
      try {
        final cacheManager = AudioCacheManager();
        await cacheManager.initialize();
        // Saved podcast episodes keep their ids when a feed moves their URLs.
        PodcastIds.learn(cacheManager.getDownloadedTracks(), downloaded: true);
        PodcastIds.learn(cacheManager.getAutoCachedTracks(), downloaded: true);
        Timer.periodic(const Duration(hours: 1), (_) => cacheManager.cleanup());
      } catch (e) { print("WARN: CacheManager init error: $e"); }
      print('boot: cache manager ${DateTime.now().difference(t).inMilliseconds}ms');
    }(),
    () async {
      final t = DateTime.now();
      // Before the first secure-storage read: whether this version of the
      // plugin can still decrypt what an earlier one stored. Read-only (it never
      // migrates or deletes) and it names no key or value. A sign-out after an
      // update then has its cause in the log. Android only: elsewhere the plugin
      // answers "ok" without checking, and the log would claim a check that
      // never ran.
      if (Platform.isAndroid) {
        try {
          final status = await appSecureStorage.checkUpgradeStatus();
          print(status.hasDataLoss
              ? 'WARN: secure storage: ${status.state.name} '
                  '(${status.reason.name}, ${status.entryCount} entries)'
              : 'boot: secure storage ${status.state.name}');
        } catch (e) {
          print('WARN: secure storage check failed: ${e.runtimeType}');
        }
      }
      // iPhone, once: the keychain items become "this device only". Before the
      // first read or write, so nothing races it.
      if (Platform.isIOS) {
        try {
          await migrateKeychainToThisDevice();
        } catch (e) {
          print('WARN: keychain move failed (${e.runtimeType}); trying again next launch');
        }
      }
      try {
        final cookieManager = SessionCookieManager();
        await cookieManager.loadCookies();
      } catch (e) { print("WARN: CookieManager init error: $e"); }
      print('boot: session cookies ${DateTime.now().difference(t).inMilliseconds}ms');
    }(),
    _initFirebase(),
  ]);
  print('boot: background services ready in '
      '${DateTime.now().difference(bootStart).inMilliseconds}ms');

  // Load remembered play counts. Not awaited: rows update as the cache fills.
  CatalogApiClient.primeViewCounts();

  // Load the proxy token before the first Worker request needs it.
  unawaited(AuvyAppToken.load());


  try { await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]); } catch (e) { print("WARN: Orientation lock failed: $e"); }

  // No permission is asked for at launch. Android 13+ shows the playback
  // notification and its controls without notification permission (media
  // sessions are exempt); each feature that needs a permission asks when it
  // is used (see PermissionGuide).
}

class MyApp extends ConsumerWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final density = ref.watch(densityProvider);
    final primaryColor = ref.watch(themeProvider);

    // "Accent follows artwork": listened to at the root so the accent tracks the
    // playing artwork across the whole app. `ref.listen` rather than `ref.watch`,
    // so MaterialApp is not rebuilt on every colour.
    ref.listen(playerColorProvider, (_, next) {
      if (!ref.read(dynamicAccentProvider)) return;
      ref.read(themeProvider.notifier).applyDynamic(next);
    });
    ref.listen(dynamicAccentProvider, (_, on) {
      if (on) {
        // Apply immediately rather than waiting for the next track.
        ref.read(themeProvider.notifier).applyDynamic(ref.read(playerColorProvider));
      } else {
        ref.read(themeProvider.notifier).restoreManual();
      }
    });
    if (DesktopPlatform.isWindows) {
      WindowsFirebasePreflight.setOnDeferredReady(() {
        if (ref.read(accountProvider).isLoggedIn &&
            CloudSyncService.instance.currentUserId == null) {
          unawaited(ref
              .read(accountProvider.notifier)
              .enableCloudBackup(interactive: false));
        }
      });
    }
    ref.listen(connectivityProvider, (previous, next) {
      if (previous?.isOffline == false && next.isOffline) {
        print("App went offline");
      } else if (previous?.isOffline == true && next.isConnected) {
        print("OK: App back online");
        if (DesktopPlatform.isWindows && WindowsFirebasePreflight.isDeferred) {
          WindowsFirebasePreflight.retryNow();
        }
      }
    });

    return MaterialApp(
      navigatorKey: AppNavigation.rootKey,
      debugShowCheckedModeBanner: false,
      navigatorObservers: [MotionProbeObserver('root')],
      title: 'Auvy',
      // Computers: a mouse drags lists too (sideways shelves have no other way to
      // move without a trackpad). Null on the phones: Flutter's default.
      scrollBehavior: DesktopPlatform.isComputer ? const DesktopScrollBehavior() : null,
      // A computer draws its own toasts (the phones show the system's).
      builder: (context, child) => DynamicBackground(
          child: DesktopPlatform.isComputer ? DesktopToast.layer(_ComputerBack(child: child!)) : child!),
      theme: ThemeData(
        // No tooltip boxes anywhere: the buttons already say what they do in
        // the app, and the box only repeated it. The text stays the
        // button's name for screen readers.
        // Hovered buttons (InkWell, IconButton, TextButton …) visibly lit:
        // Flutter's own 4% barely showed on the dark surfaces.
        hoverColor: Colors.white.withValues(alpha: 0.08),
        tooltipTheme: const TooltipThemeData(
          waitDuration: Duration(days: 1),
          triggerMode: TooltipTriggerMode.manual,
        ),
        brightness: Brightness.dark,
        primaryColor: primaryColor,
        colorScheme: ColorScheme.dark(
          primary: primaryColor,
          secondary: primaryColor,
          surface: const Color(0xFF121212),
        ),
        scaffoldBackgroundColor: Colors.transparent,
        canvasColor: Colors.transparent,
        useMaterial3: true,
        // Flow's page motion for every MaterialPageRoute too (see flow_motion.dart).
        pageTransitionsTheme: const PageTransitionsTheme(builders: {
          TargetPlatform.android: FlowPageTransitionsBuilder(),
          TargetPlatform.iOS: FlowPageTransitionsBuilder(),
          TargetPlatform.windows: FlowPageTransitionsBuilder(),
          TargetPlatform.macOS: FlowPageTransitionsBuilder(),
          TargetPlatform.linux: FlowPageTransitionsBuilder(),
        }),
        // UI density: ListTiles and Material controls read these two theme values, so
        // every list row in the app follows the setting (see density_provider.dart).
        visualDensity: density.visual,
        listTileTheme: ListTileThemeData(
          minVerticalPadding: density.minVerticalPadding,
        ),
        // One look for every dialog, defined once so new dialogs inherit it.
        dialogTheme: DialogThemeData(
          backgroundColor: AppColors.modalPanel,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(22),
            side: BorderSide(color: Colors.white.withOpacity(0.07)),
          ),
          titleTextStyle: const TextStyle(
              color: Colors.white, fontSize: 17, fontWeight: FontWeight.w700),
          contentTextStyle: TextStyle(
              color: Colors.white.withOpacity(0.78), fontSize: 13.5, height: 1.45),
        ),
        // Bottom sheets use the same surface and a matching top radius.
        bottomSheetTheme: const BottomSheetThemeData(
          backgroundColor: AppColors.modalPanel,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
        ),
        progressIndicatorTheme: ProgressIndicatorThemeData(color: primaryColor),
        sliderTheme: SliderThemeData(
          activeTrackColor: DesktopPlatform.isComputer ? primaryColor : Colors.white,
          inactiveTrackColor: Colors.white24,
          thumbColor: Colors.white,
          overlayColor: primaryColor.withOpacity(0.2),
          trackHeight: DesktopPlatform.isComputer ? 4.5 : null,
          overlayShape:
              DesktopPlatform.isComputer ? SliderComponentShape.noOverlay : null,
          thumbShape: DesktopPlatform.isComputer
              ? AppleGlassOvalThumbShape(accentColor: primaryColor)
              : null,
          // A slider with a label shows its value in a bubble while it is
          // dragged or pressed (volume, speed, the timer, the equaliser).
          showValueIndicator: ShowValueIndicator.onDrag,
        ),
      ),
      home: const SplashScreen(),
    );
  }
}

/// A computer's Back for whatever is open above the pages: Esc, or the
/// mouse's back button, closes the top menu, sheet, popup or the player, as
/// Back does on a phone. A key or click the pages take for themselves (the
/// tabs' own back) never reaches this.
class _ComputerBack extends StatelessWidget {
  const _ComputerBack({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (event) {
        if (event.buttons & kBackMouseButton != 0) AppNavigation.backAboveThePages();
      },
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (node, event) {
          if (event is KeyDownEvent &&
              event.logicalKey == LogicalKeyboardKey.escape &&
              AppNavigation.backAboveThePages()) {
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: child,
      ),
    );
  }
}
