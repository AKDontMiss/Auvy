import 'dart:async';
import 'dart:io' show SecureSocket;

import 'package:flutter/foundation.dart' show visibleForTesting;

/// Guards Windows `Firebase.initializeApp()` against blocking the Win32 UI
/// thread when `securetoken.googleapis.com:443` is unreachable.
///
/// On Windows, `firebase_core`'s `InitializeApp` synchronously calls
/// `FirebaseAuthPlugin::GetPluginConstantsForFirebaseApp` →
/// `firebase::auth::Auth::GetAuth(app)` on the platform (UI) thread. When a
/// persisted user has an expired ID token (>1 hour old), Firebase C++ SDK's
/// `TransportCurl` fires an HTTPS POST to `securetoken.googleapis.com` and
/// blocks the UI thread on a semaphore (`WaitForSingleObjectEx(INFINITE)`)
/// until `libcurl`'s default 300-second connect timeout expires — leaving Auvy
/// with a frozen blank window for 5 full minutes whenever outbound traffic is
/// blocked (offline, captive portal, or firewall such as Bitdefender).
///
/// Running a fast async TLS handshake probe off the UI thread first lets Auvy
/// launch immediately when Firebase Auth cannot be reached, and automatically
/// retries once connectivity returns.
class WindowsFirebasePreflight {
  WindowsFirebasePreflight._();

  static const String host = 'securetoken.googleapis.com';
  static const int port = 443;
  static const Duration probeTimeout = Duration(seconds: 4);

  /// Backoff schedule (in seconds) between deferred initialization retries.
  static List<int> backoffSeconds = const [
    30,
    60,
    120,
    120,
    120,
    120,
    120,
    120,
    120,
    120,
  ];

  /// Override in unit tests to simulate unreachable / recovering networks.
  static Future<bool> Function() probe = _defaultProbe;

  static bool _inFlight = false;
  static bool _initialized = false;
  static Timer? _retryTimer;
  static int _attempts = 0;
  static Future<bool> Function()? _pendingInit;
  static void Function()? _onReady;

  static bool get isDeferred => !_initialized && _pendingInit != null;

  /// Registers a callback invoked if a deferred Windows Firebase initialization
  /// later succeeds (e.g., so [AccountNotifier] can activate cloud backup).
  static void setOnDeferredReady(void Function()? callback) {
    _onReady = callback;
  }

  static Future<bool> _defaultProbe() async {
    SecureSocket? socket;
    try {
      socket = await SecureSocket.connect(host, port, timeout: probeTimeout);
      return true;
    } catch (e) {
      print('Firebase deferred on Windows — $host:$port unreachable ($e); '
          'staying responsive offline and retrying when online');
      return false;
    } finally {
      try {
        socket?.destroy();
      } catch (_) {}
    }
  }

  /// Runs [initFn] only if the async TLS pre-flight to `securetoken.googleapis.com`
  /// succeeds. Returns `true` when Firebase initialized, `false` when deferred.
  static Future<bool> runGuarded(Future<bool> Function() initFn) async {
    if (_initialized || _inFlight) return _initialized;
    _pendingInit = initFn;
    _inFlight = true;
    try {
      final reachable = await probe();
      if (!reachable) {
        _scheduleRetry();
        return false;
      }
      final ok = await initFn();
      if (ok) {
        _initialized = true;
        _retryTimer?.cancel();
        _retryTimer = null;
        _attempts = 0;
        return true;
      }
      _scheduleRetry();
      return false;
    } finally {
      _inFlight = false;
    }
  }

  /// Triggers an immediate retry if Windows Firebase initialization was
  /// deferred at launch (for example, when connectivity returns).
  static void retryNow() {
    if (_initialized || _inFlight || _pendingInit == null) return;
    _retryTimer?.cancel();
    _retryTimer = null;
    _attempts = 0;
    final fn = _pendingInit!;
    unawaited(runGuarded(fn).then((ok) {
      if (ok) _onReady?.call();
    }));
  }

  static void _scheduleRetry() {
    if (_initialized || _retryTimer != null) return;
    if (_attempts >= backoffSeconds.length) return;
    final delaySec = backoffSeconds[_attempts++];
    _retryTimer = Timer(Duration(seconds: delaySec), () {
      _retryTimer = null;
      if (_initialized || _inFlight || _pendingInit == null) return;
      final fn = _pendingInit!;
      unawaited(runGuarded(fn).then((ok) {
        if (ok) _onReady?.call();
      }));
    });
  }

  @visibleForTesting
  static void resetForTesting() {
    _retryTimer?.cancel();
    _retryTimer = null;
    _inFlight = false;
    _initialized = false;
    _attempts = 0;
    _pendingInit = null;
    _onReady = null;
    probe = _defaultProbe;
    backoffSeconds = const [30, 60, 120, 120, 120, 120, 120, 120, 120, 120];
  }
}
