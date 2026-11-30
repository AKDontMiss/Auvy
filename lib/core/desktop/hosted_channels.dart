import 'dart:async';

import 'package:auvy/logic/stall_watchdog.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Platform channels answered by Dart code instead of a native layer.
///
/// On Android and iOS every `com.auvy.app/*` channel is answered by Kotlin or
/// Swift. On Windows the same channels are answered by [ChannelHost]s written
/// in Dart (lib/core/desktop/), behind the same method names and argument
/// shapes, so the rest of the app talks to them exactly as it talks to the
/// phones' native layers and needs no platform branches.
///
/// The switch happens in the binary messenger: [HostedChannelsBinding] wraps
/// the engine's messenger, and a message on a hosted channel is decoded and
/// handed to its host instead of the engine. Every other channel (the plugins')
/// goes to the engine as before.
abstract class ChannelHost {
  /// The channel this host answers, e.g. `com.auvy.app/native_player`.
  String get name;

  /// Answers one call. Return [HostedChannels.notImplemented] for a method this
  /// host doesn't have (the caller sees MissingPluginException, as from a
  /// native side without it); throw a [PlatformException] for an error.
  Future<Object?> handle(MethodCall call);
}

class HostedChannels {
  HostedChannels._();

  /// The answer for a method a host doesn't implement.
  static const Object notImplemented = _NotImplemented();

  static const MethodCodec _codec = StandardMethodCodec();
  static final Map<String, ChannelHost> _hosts = {};
  static final Map<String, MessageHandler> _appHandlers = {};

  /// Makes [host] answer its channel from now on.
  static void register(ChannelHost host) => _hosts[host.name] = host;

  static bool isHosted(String channel) => _hosts.containsKey(channel);

  /// Calls [method] on the app's handler for [channel], as a native side calls
  /// into Dart, and returns the handler's answer. Null when the app hasn't
  /// installed a handler yet (the call is dropped, as it would be natively).
  ///
  /// Delivered on a later event-loop turn, never inside the call that caused
  /// it, so events reach the app in order and after the reply to that call,
  /// as platform messages do.
  static Future<Object?> send(String channel, String method,
      [Object? arguments]) async {
    await Future<void>.delayed(Duration.zero);
    final handler = _appHandlers[channel];
    if (handler == null) return null;
    final reply =
        await handler(_codec.encodeMethodCall(MethodCall(method, arguments)));
    if (reply == null) return null;
    return _codec.decodeEnvelope(reply);
  }

  static Future<ByteData?> _dispatch(ChannelHost host, ByteData? message) async {
    final MethodCall call;
    try {
      call = _codec.decodeMethodCall(message);
    } catch (e) {
      return _codec.encodeErrorEnvelope(code: 'bad_call', message: '$e');
    }
    try {
      final result = await host.handle(call);
      if (identical(result, notImplemented)) return null;
      return _codec.encodeSuccessEnvelope(result);
    } on PlatformException catch (e) {
      return _codec.encodeErrorEnvelope(
          code: e.code, message: e.message, details: e.details);
    } catch (e) {
      return _codec.encodeErrorEnvelope(code: 'error', message: '$e');
    }
  }
}

class _NotImplemented {
  const _NotImplemented();
}

/// The app's binding on desktop: the engine's messenger, with hosted channels
/// answered in Dart. Created before anything else touches the binding.
class HostedChannelsBinding extends WidgetsFlutterBinding {
  static WidgetsBinding ensureInitialized() {
    try {
      return WidgetsBinding.instance;
    } catch (_) {
      HostedChannelsBinding();
      return WidgetsBinding.instance;
    }
  }

  @override
  BinaryMessenger createBinaryMessenger() =>
      _HostedMessenger(super.createBinaryMessenger());

}

class _HostedMessenger extends BinaryMessenger {
  _HostedMessenger(this._engine);

  final BinaryMessenger _engine;

  @override
  // ignore: deprecated_member_use
  Future<void> handlePlatformMessage(String channel, ByteData? data,
          PlatformMessageResponseCallback? callback) =>
      // ignore: deprecated_member_use
      _engine.handlePlatformMessage(channel, data, callback);

  @override
  Future<ByteData?>? send(String channel, ByteData? message) {
    final host = HostedChannels._hosts[channel];
    if (host == null) {
      final reply = _engine.send(channel, message);
      if (!_timed || reply == null) return reply;
      final sw = Stopwatch()..start();
      return reply.whenComplete(() {
        final ms = sw.elapsedMilliseconds;
        if (ms >= _slowMs) _reportSlow(channel, message, ms);
      });
    }
    return HostedChannels._dispatch(host, message);
  }

  /// Diagnostic builds time every plugin call. On Windows the plugins answer on
  /// the thread that also runs Dart, so a plugin that blocks before replying
  /// freezes the whole app for as long as its reply takes; the stall report
  /// then names the call.
  static const bool _timed = bool.fromEnvironment('AUVY_DEBUG_LOG', defaultValue: false);
  static const int _slowMs = 150;

  static void _reportSlow(String channel, ByteData? message, int ms) {
    var label = channel;
    if (message != null) {
      for (final codec in const [StandardMethodCodec(), JSONMethodCodec()]) {
        try {
          label = '$channel.${codec.decodeMethodCall(message).method}';
          break;
        } catch (_) {}
      }
    }
    debugPrint('slow plugin reply: $label ${ms}ms');
    StallWatchdog.note('plugin $label', ms);
  }

  @override
  void setMessageHandler(String channel, MessageHandler? handler) {
    if (handler == null) {
      HostedChannels._appHandlers.remove(channel);
    } else {
      HostedChannels._appHandlers[channel] = handler;
    }
    _engine.setMessageHandler(channel, handler);
  }
}
