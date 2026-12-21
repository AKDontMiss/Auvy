
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'dart:io' show HttpClient, Platform;

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart' show IOClient;
import 'package:auvy/providers/data_usage_provider.dart';
import 'package:auvy/core/net/app_token.dart';
import 'package:auvy/core/backend_config.dart';

class HttpPool {
  static final HttpPool _instance = HttpPool._internal();
  factory HttpPool() => _instance;
  
  final _RecyclableIOClient _transport;

  /// Wrapped in the tracking client from the start, so requests made before the
  /// UI attaches the data tracker (the launch access check, the cloud restore,
  /// the first catalogue fetches) are counted too; the wrapper holds its counts
  /// and flushes them on attach. The reference never changes, so a cached
  /// `getClient()` is always the tracked client.
  late final DataTrackingHttpClient _sharedClient;
  bool _isTrackerAttached = false;

  HttpPool._internal() : _transport = _RecyclableIOClient() {
    _sharedClient = DataTrackingHttpClient(_transport);
  }

  /// Drops idle pooled TCP sockets and creates a fresh [HttpClient] without
  /// replacing the outer client reference held by callers. Call after system
  /// sleep/wake or network path changes so stale keep-alive sockets cannot
  /// hang stream resolution or catalog requests.
  void resetConnections() {
    _transport.reset();
  }

  /// Called from the UI once Riverpod is ready. Idempotent.
  void attachDataTracker(DataUsageNotifier notifier) {
    if (!_isTrackerAttached) {
      _sharedClient.attachTracker(notifier);
      _isTrackerAttached = true;
      print("Network Data Tracker successfully attached to HttpPool!");
    }
  }

  /// The token wrapper sits OUTSIDE the data tracker, so bytes are still
  /// counted exactly as before and the header is added before they are.
  late final http.Client _tokenClient = _WorkerTokenClient(_sharedClient);

  http.Client getClient() => _tokenClient;

  /// The pool's own tracking client, for tests: a test that builds its own client
  /// proves the tracker works, not that this pool uses it.
  @visibleForTesting
  DataTrackingHttpClient get trackingClientForTest => _sharedClient;

  /// The token wrapper around an arbitrary client, for tests.
  ///
  /// Exposed because the rule it enforces — Worker yes, everyone else no — is
  /// a SECURITY boundary, and one that is invisible at every call site. A test
  /// has to be able to see what actually went onto the wire.
  @visibleForTesting
  static http.Client wrapForTest(http.Client inner) => _WorkerTokenClient(inner);

  /// The host the wrapper matches on, so a test asserts against the real value
  /// rather than restating it.
  @visibleForTesting
  static String get workerHostForTest => BackendConfig.workerHost;

}

/// Attaches the gate token to Worker requests and to nothing else.
///
/// Matching on the host avoids two failures: forgetting to send the token (it
/// once lived in a helper nothing called, so it was never sent), and sending it
/// too widely (this client also talks to YouTube, Last.fm and image hosts, which
/// must not receive an identifier for this install).
class _WorkerTokenClient extends http.BaseClient {
  _WorkerTokenClient(this._inner);

  final http.Client _inner;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    // Exact HTTPS host + standard port match, not `contains`: never send the
    // install gate token over cleartext HTTP, non-443 ports, or a lookalike host.
    if (request.url.scheme == 'https' &&
        (!request.url.hasPort || request.url.port == 443) &&
        request.url.host.toLowerCase() == BackendConfig.workerHost.toLowerCase()) {
      request.headers.addAll(AuvyAppToken.header);
    }
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}

/// Delegates to a replaceable [IOClient] so pooled keep-alive sockets can be
/// recycled after sleep/wake or network transitions while preserving object
/// identity for callers holding [HttpPool.getClient].
class _RecyclableIOClient extends http.BaseClient {
  IOClient _inner = _create();
  DateTime _lastSendAt = DateTime.now();

  /// Any idle/sleep gap of at least this duration recycles the underlying
  /// [HttpClient] before sending, even when the OS emitted no lifecycle event
  /// (e.g. a desktop window left unfocused or open across system sleep).
  static const Duration _idleRecycleGap = Duration(minutes: 2);

  static IOClient _create() => IOClient(
        // autoUncompress OFF so the tracker can see the COMPRESSED body and
        // report the data actually used. DataTrackingHttpClient inflates it
        // again straight afterwards, so every caller still receives plain
        // bytes — see the note there for the 9.4x measurement that prompted
        // this.
        HttpClient()
          ..autoUncompress = false
          ..connectionTimeout = const Duration(seconds: 12)
          // On Windows opening a connection blocks the thread that also runs
          // the app (its socket setup is a synchronous system call, slowed
          // further by firewall and antivirus hooks), so idle connections are
          // kept for longer than the default 15 s to be reused.
          ..idleTimeout = Platform.isWindows
              ? const Duration(seconds: 90)
              : const Duration(seconds: 15),
      );

  void reset() {
    _lastSendAt = DateTime.now();
    final old = _inner;
    _inner = _create();
    try {
      old.close();
    } catch (_) {}
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final now = DateTime.now();
    if (now.difference(_lastSendAt) >= _idleRecycleGap) {
      reset();
    } else {
      _lastSendAt = now;
    }
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}