import 'dart:async';
import 'dart:io' show InternetAddress, Platform;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:auvy/services/device_presence_service.dart';
import 'package:auvy/services/listening_policy.dart';

/// Whether the network is usable, and what the app is allowed to spend on it.
///
/// This is a POLICY object, not just a connectivity reading. Every gate that
/// costs data — preload, prefetch, autoplay top-up, search breadth, feed
/// sections, audio quality — asks here rather than deciding for itself, so the
/// data-saver rules live in exactly one place.
///
/// [DataSaverMode] is the user setting; [ConnectivityState.isInOfflineMode] is
/// the manual offline switch. Both fold into [ConnectivityState.isOffline],
/// which is why every gate below starts by consulting that one getter: a manual
/// switch has to bind the same code paths a real disconnection does, or half the
/// app carries on using the network.
///
/// A caution the getters encode: connectivity_plus reports the LINK, not whether
/// packets flow. [ConnectivityState.isConnected] can be true on a captive portal
/// or a half-open cell handover, so code that waits for a reconnect EVENT also
/// needs a timeout under it.

enum DataSaverMode { off, wifi, always }

class ConnectivityState {
  final bool isConnected;
  final bool isWifi;
  final DataSaverMode dataSaverMode;
  final DateTime? lastDisconnected;
  final bool isInOfflineMode;

  ConnectivityState({
    this.isConnected = true,
    this.isWifi = true,
    this.dataSaverMode = DataSaverMode.off,
    this.lastDisconnected,
    this.isInOfflineMode = false,
  });

  ConnectivityState copyWith({
    bool? isConnected,
    bool? isWifi,
    DataSaverMode? dataSaverMode,
    DateTime? lastDisconnected,
    bool clearLastDisconnected = false,
    bool? isInOfflineMode,
  }) {
    return ConnectivityState(
      isConnected: isConnected ?? this.isConnected,
      isWifi: isWifi ?? this.isWifi,
      dataSaverMode: dataSaverMode ?? this.dataSaverMode,
      lastDisconnected:
          clearLastDisconnected ? null : (lastDisconnected ?? this.lastDisconnected),
      isInOfflineMode: isInOfflineMode ?? this.isInOfflineMode,
    );
  }

  // Offline detection
  // Manual "Offline mode" toggle now actually takes effect: it was written by
  // toggleOfflineMode() but read nowhere, so turning it on did nothing. Folding
  // it in here makes every gate (shouldPreload/shouldPrefetch/allowAutoplay/…)
  // that keys off isOffline respect the manual switch.
  bool get isOffline => !isConnected || isInOfflineMode;
  bool get hasInternet => isConnected && !isInOfflineMode;

  // Helper: preload now?
  bool get shouldPreload {
    if (isOffline) return false; // Don't preload offline
    if (dataSaverMode == DataSaverMode.always) return false;
    if (dataSaverMode == DataSaverMode.wifi && !isWifi) return false;
    return true;
  }

  // Helper: load high-res images?
  bool get shouldLoadHighResImages {
    if (isOffline) return false;
    if (dataSaverMode == DataSaverMode.always) return false;
    if (dataSaverMode == DataSaverMode.wifi && !isWifi) return false;
    return true;
  }

  bool get shouldUseLowQualityAudio {
    if (isOffline) return false; // Offline means cached only
    if (dataSaverMode == DataSaverMode.always) return true;
    if (dataSaverMode == DataSaverMode.wifi && !isWifi) return true;
    return false;
  }

  bool get shouldPrefetch {
    if (isOffline) return false;
    if (dataSaverMode == DataSaverMode.always) return false;
    if (dataSaverMode == DataSaverMode.wifi && !isWifi) {
      return false;
    }
    return true;
  }

  // How many home feed sections to build.
  int get maxHomeSections {
    if (isOffline) return 0; // No feed offline
    if (dataSaverMode == DataSaverMode.always) return 30;
    if (dataSaverMode == DataSaverMode.wifi && !isWifi) return 40;
    return 50;
  }
}

class ConnectivityNotifier extends StateNotifier<ConnectivityState> {
  final Connectivity _connectivity = Connectivity();
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;

  /// The FIRST emission always counts, whatever it says.
  ///
  /// A plain "is it different from current state" test would swallow it: the
  /// constructor's defaults can happen to match the real network, and then the
  /// app would start having never announced or recorded its connectivity at
  /// all. An explicit flag is unambiguous where a value comparison is not.
  bool _sawFirstEvent = false;

  /// How long "no network" must last before the app treats itself as offline.
  static const Duration offlineGrace = Duration(milliseconds: 1500);
  Timer? _offlineTimer;

  ConnectivityNotifier() : super(ConnectivityState()) {
    _init();
  }

  void _init() async {
    // 1. Load saved data saver settings
    final prefs = await SharedPreferences.getInstance();
    final savedMode = prefs.getInt('data_saver_mode') ?? 0;
    // Started unawaited by the constructor, so the notifier may be disposed by now
    // (a rebuild on sign-in or restore); writing state would throw.
    if (!mounted) return;
    final offline = prefs.getBool(kOfflineMode) ?? false;
    DevicePresenceService.setOfflineMode(offline);
    state = state.copyWith(
      dataSaverMode:
          DataSaverMode.values[savedMode.clamp(0, DataSaverMode.values.length - 1)],
      isInOfflineMode: offline,
    );
    ListeningPolicy.offlineMode = state.isOffline;

    // 2. Monitor connectivity changes. connectivity_plus v5+ emits a
    // List<ConnectivityResult> (one per active interface), not a single value.
    _connectivitySub = _connectivity.onConnectivityChanged.listen((List<ConnectivityResult> results) {
      // Any live interface means online, not just the first one. A device can have
      // several paths at once (Wi-Fi plus VPN, Wi-Fi plus cellular) in no particular
      // order; iOS often reports more than one, and reading only `.first` made it
      // announce "Gone offline" while Wi-Fi was up.
      final isConnected = anyConnected(results);
      final isWifi = anyWifi(results);

      // Only act on a transition. The platform reports every network change (Wi-Fi
      // re-association, new IP, VPN change), usually with the same connected/wifi
      // values. copyWith always creates a new object, so writing state on each event
      // would rebuild every connectivity consumer for nothing.
      final changed =
          isConnected != state.isConnected || isWifi != state.isWifi;
      // A "no network" still waiting out its grace is a change too: the state
      // still says connected, so without this the reconnect that cancels it
      // returned here, the timer fired anyway and the app stayed offline
      // with the network up.
      final pendingOffline = _offlineTimer?.isActive ?? false;
      if (!_sawFirstEvent) _sawFirstEvent = true;
      else if (!changed && !(isConnected && pendingOffline)) return;

      // A late event can arrive after the notifier was disposed (a provider rebuild
      // on sign-in or restore).
      if (!mounted) return;
      if (!isConnected) {
        // Going offline counts only if it lasts: the platform often reports "no
        // network" for a moment (on iOS often, "Gone offline" and "Back online"
        // in the same millisecond), and each
        // flip told every offline-aware part of the app to stand down.
        _offlineTimer?.cancel();
        _offlineTimer = Timer(offlineGrace, () {
          if (!mounted || !state.isConnected) return;
          state = state.copyWith(isConnected: false, isWifi: false, lastDisconnected: DateTime.now());
          ListeningPolicy.offlineMode = state.isOffline;
          print("WARN: Gone offline");
          _startRecheck();
        });
        return;
      }
      final wasPendingOffline = _offlineTimer?.isActive ?? false;
      _offlineTimer?.cancel();
      _offlineTimer = null;
      if (wasPendingOffline && state.isConnected && isWifi == state.isWifi) return; // a blip
      _stopRecheck();
      state = state.copyWith(
        isConnected: true,
        isWifi: isWifi,
        clearLastDisconnected: true,
      );
      ListeningPolicy.offlineMode = state.isOffline;
      print("Back online: ${isWifi ? 'WiFi' : 'Mobile Data'}");
    });

    // 3. Initial check. connectivity_plus v5+ returns a List<ConnectivityResult>
    //    here too.
    final results = await _connectivity.checkConnectivity();
    // Same rule as the stream above; an empty list is genuinely offline.
    // Started unawaited by the constructor, so the notifier may be disposed by now
    // (a rebuild on sign-in or restore); writing state would throw.
    if (!mounted) return;
    _applyCheck(results);
  }

  /// A direct reading (the start-up check or a recheck), not an event: it
  /// settles any pending "no network" and is applied at once.
  void _applyCheck(List<ConnectivityResult> results) {
    final connected = anyConnected(results);
    if (connected) {
      _offlineTimer?.cancel();
      _offlineTimer = null;
      _stopRecheck();
    } else {
      _startRecheck();
    }
    if (connected == state.isConnected && anyWifi(results) == state.isWifi) return;
    final wasOffline = !state.isConnected;
    final wifi = anyWifi(results);
    state = state.copyWith(
      isConnected: connected,
      isWifi: wifi,
      lastDisconnected: connected ? null : DateTime.now(),
      clearLastDisconnected: connected,
    );
    ListeningPolicy.offlineMode = state.isOffline;
    if (wasOffline && connected) {
      print("Back online: ${wifi ? 'WiFi' : 'Mobile Data'}");
    }
  }

  /// Lightweight DNS check used only when the OS connectivity plugin reports
  /// `none` while Manual Offline Mode is off. Windows NCSI (after Modern
  /// Standby or with a VPN/Tailscale) and macOS NWPathMonitor after long sleep
  /// can stay stuck at `none` even when real internet traffic flows.
  @visibleForTesting
  static Future<bool> Function() reachabilityProbe = _defaultReachabilityProbe;

  static Future<bool> _defaultReachabilityProbe() async {
    try {
      final addrs = await InternetAddress.lookup('music.youtube.com')
          .timeout(const Duration(seconds: 2));
      return addrs.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  Future<bool>? _recheckInFlight;

  /// Re-reads the platform connectivity state now and, if the plugin still
  /// claims offline while Manual Offline Mode is off, verifies with a real DNS
  /// lookup. Call on app resume and before refusing an explicit uncached play.
  Future<bool> recheckNow() {
    if (state.isInOfflineMode) return Future.value(false);
    final pending = _recheckInFlight;
    if (pending != null) return pending;
    final fut = _recheckNowInner().whenComplete(() => _recheckInFlight = null);
    _recheckInFlight = fut;
    return fut;
  }

  Future<bool> _recheckNowInner() async {
    if (!mounted || state.isInOfflineMode) return false;
    try {
      final results = await _connectivity.checkConnectivity();
      if (!mounted) return false;
      _applyCheck(results);
    } catch (_) {}
    if (!mounted || state.isInOfflineMode) return false;
    if (!state.isConnected) {
      await _verifyReachableIfOffline();
    }
    return mounted && state.hasInternet;
  }

  Future<void> _verifyReachableIfOffline() async {
    if (!mounted || state.isConnected || state.isInOfflineMode) return;
    final reachable = await reachabilityProbe();
    if (!mounted || !reachable || state.isInOfflineMode || state.isConnected) {
      return;
    }
    _offlineTimer?.cancel();
    _offlineTimer = null;
    _stopRecheck();
    // On desktop an unmetered link is the norm; on mobile preserve whatever
    // metered state we last knew so data-saver rules aren't weakened.
    final wifi =
        (Platform.isMacOS || Platform.isWindows || Platform.isLinux) ? true : state.isWifi;
    state = state.copyWith(
      isConnected: true,
      isWifi: wifi,
      clearLastDisconnected: true,
    );
    ListeningPolicy.offlineMode = state.isOffline;
    print("Back online: verified via DNS (OS connectivity reported none)");
  }

  /// While offline the network is read again every [recheckEvery]. The
  /// platform's events are the main signal, but if the one saying it came
  /// back is missed (sleep, a VPN changing routes), this ends the offline
  /// state instead of it lasting until the next network change.
  static const Duration recheckEvery = Duration(seconds: 20);
  Timer? _recheckTimer;
  Timer? _fastVerifyTimer;

  void _startRecheck() {
    if (state.isInOfflineMode) return;
    if (_recheckTimer?.isActive ?? false) return;
    // Fast one-shot DNS check 1.5s after entering offline: cures bogus Windows
    // NCSI / VPN / macOS NWPathMonitor `none` flips before the offline banner
    // settles, while still honoring genuine disconnects and Manual Offline Mode.
    _fastVerifyTimer?.cancel();
    if (!state.isInOfflineMode) {
      _fastVerifyTimer = Timer(const Duration(milliseconds: 1500), () {
        if (!mounted || state.isConnected || state.isInOfflineMode) return;
        unawaited(_verifyReachableIfOffline());
      });
    }
    _recheckTimer = Timer.periodic(recheckEvery, (_) async {
      final results = await _connectivity.checkConnectivity();
      if (!mounted) return;
      _applyCheck(results);
      if (!state.isConnected && !state.isInOfflineMode) {
        await _verifyReachableIfOffline();
      }
    });
  }

  void _stopRecheck() {
    _fastVerifyTimer?.cancel();
    _fastVerifyTimer = null;
    _recheckTimer?.cancel();
    _recheckTimer = null;
  }

  /// Online if any reported interface is live (see the note in the listener).
  @visibleForTesting
  static bool anyConnected(List<ConnectivityResult> results) =>
      results.any((r) => r != ConnectivityResult.none);

  /// Unmetered (Wi-Fi or wired Ethernet) if either is among the active
  /// interfaces — it need not be the first entry (e.g. a VPN on top of Wi-Fi
  /// or a desktop PC/Mac on Ethernet).
  @visibleForTesting
  static bool anyWifi(List<ConnectivityResult> results) =>
      results.contains(ConnectivityResult.wifi) ||
      results.contains(ConnectivityResult.ethernet);

  Future<void> setDataSaverMode(DataSaverMode mode) async {
    state = state.copyWith(dataSaverMode: mode);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('data_saver_mode', mode.index);
    print("Data Saver Mode: ${mode.name}");
  }

  static const String kOfflineMode = 'auvy_offline_mode';

  /// Offline mode is saved: it's an explicit choice about data use, so a restart
  /// mustn't clear it. Settings → Data & Storage shows the state.
  Future<void> toggleOfflineMode() async {
    final next = !state.isInOfflineMode;
    DevicePresenceService.setOfflineMode(next);
    state = state.copyWith(isInOfflineMode: next);
    ListeningPolicy.offlineMode = state.isOffline;
    if (next) {
      _fastVerifyTimer?.cancel();
      _fastVerifyTimer = null;
      _stopRecheck();
    } else if (!state.isConnected) {
      unawaited(recheckNow());
    }
    print("Offline Mode: ${next ? 'ON' : 'OFF'}");
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(kOfflineMode, next);
  }

  @override
  void dispose() {
    _connectivitySub?.cancel();
    _offlineTimer?.cancel();
    _fastVerifyTimer?.cancel();
    _recheckTimer?.cancel();
    super.dispose();
  }

  /// Re-reads the saved Data Saver mode and offline switch after a restore,
  /// without rebuilding the notifier: a rebuild re-subscribes to the platform,
  /// which reports "no network" for a moment first.
  Future<void> reloadFromStorage() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    final mode = prefs.getInt('data_saver_mode') ?? 0;
    final offline = prefs.getBool(kOfflineMode) ?? false;
    DevicePresenceService.setOfflineMode(offline);
    state = state.copyWith(
      dataSaverMode: DataSaverMode.values[mode.clamp(0, DataSaverMode.values.length - 1)],
      isInOfflineMode: offline,
    );
    ListeningPolicy.offlineMode = state.isOffline;
  }
}

final connectivityProvider = StateNotifierProvider<ConnectivityNotifier, ConnectivityState>(
  (ref) => ConnectivityNotifier(),
);