import 'dart:async';

enum CircuitState { closed, open, halfOpen }

/// Stops the app from hammering a failing dependency (e.g. stream resolution).
///
/// Flow: after [failureThreshold] consecutive failures the breaker **opens** and
/// rejects calls instantly for [cooldown]. Once the cooldown elapses it goes
/// **half-open** and lets a single probe through: success → **closed** (normal),
/// failure → **open** again. This prevents pointless retry storms when YouTube
/// is rate-limiting or a video is unplayable.
class CircuitBreaker {
  CircuitBreaker({
    this.failureThreshold = 4,
    this.cooldown = const Duration(seconds: 30),
    this.name = 'circuit',
  });

  final int failureThreshold;
  final Duration cooldown;
  final String name;

  CircuitState _state = CircuitState.closed;
  int _failures = 0;
  DateTime? _openedAt;
  bool _halfOpenInFlight = false;

  CircuitState get state => _state;
  bool get isOpen => _state == CircuitState.open && !_cooldownElapsed;

  bool get _cooldownElapsed =>
      _openedAt != null && DateTime.now().difference(_openedAt!) >= cooldown;

  /// Runs [action] unless the circuit is open and still cooling down. When the
  /// circuit is open (or a single half-open probe is already in flight),
  /// [onOpen] is invoked if provided, otherwise a [CircuitOpenException] is thrown.
  ///
  /// [countsAsSuccess] lets callers distinguish an abandoned/skipped call (which
  /// returns null without proving the dependency is healthy) from a real success.
  Future<T> run<T>(
    Future<T> Function() action, {
    T Function()? onOpen,
    bool Function(T result)? countsAsSuccess,
  }) async {
    var isProbe = false;
    if (_state == CircuitState.open) {
      if (_cooldownElapsed && !_halfOpenInFlight) {
        _state = CircuitState.halfOpen;
        _halfOpenInFlight = true;
        isProbe = true;
      } else if (onOpen != null) {
        return onOpen();
      } else {
        throw CircuitOpenException(name);
      }
    } else if (_state == CircuitState.halfOpen) {
      if (_halfOpenInFlight) {
        if (onOpen != null) return onOpen();
        throw CircuitOpenException(name);
      }
      _halfOpenInFlight = true;
      isProbe = true;
    }

    try {
      final result = await action();
      final succeeded = countsAsSuccess == null || countsAsSuccess(result);
      if (succeeded) {
        _onSuccess();
      } else if (isProbe) {
        // Probe was abandoned without an answer; reopen cooldown-free so the
        // next real request gets the probe slot.
        _state = CircuitState.open;
      }
      return result;
    } catch (_) {
      _onFailure();
      rethrow;
    } finally {
      if (isProbe) _halfOpenInFlight = false;
    }
  }

  void _onSuccess() {
    _failures = 0;
    _state = CircuitState.closed;
    _openedAt = null;
    _halfOpenInFlight = false;
  }

  void _onFailure() {
    _failures++;
    if (_state == CircuitState.halfOpen || _failures >= failureThreshold) {
      _state = CircuitState.open;
      _openedAt = DateTime.now();
    }
    _halfOpenInFlight = false;
  }

  void reset() {
    _failures = 0;
    _state = CircuitState.closed;
    _openedAt = null;
    _halfOpenInFlight = false;
  }
}

class CircuitOpenException implements Exception {
  CircuitOpenException(this.name);
  final String name;
  @override
  String toString() => 'CircuitOpenException($name): circuit is open';
}
