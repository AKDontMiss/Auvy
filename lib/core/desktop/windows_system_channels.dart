import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'package:path/path.dart' as p;

import 'package:auvy/core/desktop/hosted_channels.dart';
import 'package:auvy/core/desktop/computer_folders.dart';
import 'package:auvy/core/desktop/windows_player.dart';
import 'package:ffi/ffi.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

/// The Windows side of Auvy's small channels, the counterpart of
/// MainActivity.kt's handlers and AuvySystemChannels.swift.
///
/// Each answers what Windows can honestly do: a feature with no Windows
/// counterpart (the home-screen widget, an app icon that follows the accent,
/// system-audio capture) says so the same way the iPhone does, so the app
/// hides or explains it rather than appearing to do it.
List<ChannelHost> windowsSystemChannels() => [
      _Host('com.auvy.app/toast', (call, args) async {
        if (call.method != 'show') return HostedChannels.notImplemented;
        DesktopToast.show('${args['message'] ?? ''}', long: args['long'] == true);
        return null;
      }),
      // No haptic hardware to drive.
      _Host('com.auvy.app/haptics', (call, args) async => null),
      _Host('com.auvy.app/region', (call, args) async {
        if (call.method != 'deviceRegion') return HostedChannels.notImplemented;
        return _localeRegion();
      }),
      // On the Mac the runner answers this channel (AuvyWindowChannel.swift: a
      // display-sleep assertion, the window's sharing type).
      if (Platform.isWindows) _Host('com.auvy.app/window', (call, args) async {
        switch (call.method) {
          case 'keepScreenOn':
            final on = args['on'] == true || args['enabled'] == true;
            // Coordinate with MediaSession's SetThreadExecutionState so toggling
            // Lyrics never clears playback's ES_SYSTEM_REQUIRED (and vice versa).
            try {
              final ok = await const MethodChannel('com.auvy.app/media_session')
                  .invokeMethod<bool>('setKeepDisplayOn', {'on': on});
              if (ok != null) return ok;
            } on MissingPluginException {
              // Fallback when running in a test harness without the Win32 runner.
            } catch (_) {}
            return _Win32.keepDisplayOn(on);
          case 'setSecure':
            return _Win32.excludeFromCapture(args['secure'] == true || args['enabled'] == true);
        }
        return HostedChannels.notImplemented;
      }),
      _Host('com.auvy.app/backup', (call, args) async {
        switch (call.method) {
          case 'saveToDownloads':
            return _saveToDownloads('${args['name'] ?? ''}', args['bytes']);
          case 'pickFile':
            final file = await FileSelectorPlatform.instance.openFile(
              acceptedTypeGroups: const [
                XTypeGroup(
                  label: 'Auvy backup or playlist',
                  extensions: ['backup', 'json', 'zip', 'csv', 'tsv', 'm3u', 'm3u8'],
                ),
              ],
            );
            if (file == null) return null;
            return {'path': file.path, 'name': file.name};
        }
        return HostedChannels.notImplemented;
      }),
      _Host('com.auvy.app/folder', (call, args) async {
        switch (call.method) {
          case 'scanMedia':
            // Explorer sees new files at once; there is no media index to update.
            return null;
          case 'open':
            final asked = '${args['path'] ?? ''}';
            final allowedRoots = <String>[
              p.normalize((await ComputerFolders.downloads()).path),
              p.normalize(p.join((await ComputerFolders.userDownloads()).path, 'Auvy')),
            ];
            String canonDir(String dirPath) {
              try {
                final d = Directory(dirPath);
                if (d.existsSync()) return p.normalize(d.resolveSymbolicLinksSync());
              } catch (_) {}
              return p.normalize(dirPath);
            }
            final canonRoots = allowedRoots.map(canonDir).toList();
            String target = allowedRoots.first;
            if (asked.isNotEmpty) {
              final normAsked = p.normalize(asked);
              if (Directory(normAsked).existsSync()) {
                final realAsked = canonDir(normAsked);
                final isAllowed = canonRoots.any((root) =>
                    realAsked == root || p.isWithin(root, realAsked));
                if (isAllowed) {
                  target = realAsked;
                }
              }
            }
            await Directory(target).create(recursive: true);
            await Process.start(
              Platform.isWindows ? 'explorer.exe' : 'open',
              Platform.isWindows ? [target] : ['--', target],
            );
            return true;
        }
        return HostedChannels.notImplemented;
      }),
      _Host('com.auvy.app/output', (call, args) async {
        switch (call.method) {
          case 'carMode':
            return false;
          case 'watchOutputs':
            WindowsPlayerHost.setWatchingOutputs(args['enable'] == true);
            return null;
          case 'open':
            return launchUrl(Uri.parse(Platform.isWindows
                ? 'ms-settings:sound'
                : 'x-apple.systempreferences:com.apple.Sound-Settings.extension'));
          case 'route':
            return WindowsPlayerHost.currentRouteKind();
        }
        return HostedChannels.notImplemented;
      }),
      if (Platform.isWindows)
        _Host('com.auvy.app/updater', (call, args) async {
          if (call.method == 'verifyWindowsExe') {
            final path = '${args['path'] ?? ''}';
            if (path.isEmpty) return null;
            return _Win32.readExeVersionInfo(path);
          }
          return HostedChannels.notImplemented;
        }),
      // The window's icon is fixed; it can't follow the accent as the phones'
      // launcher icons do.
      _Host('com.auvy.app/icon', (call, args) async => false),
      // No home-screen widget on Windows.
      _Host('com.auvy.app/widget', (call, args) async => null),
      _Host('com.auvy.app/audiocapture', (call, args) async {
        if (call.method == 'capture') {
          // Another app's audio can't be recorded here, as on iPhone. NO_AUDIO
          // sends recognition to its microphone path.
          throw PlatformException(code: 'NO_AUDIO', message: 'Recognition listens through the microphone on a computer.');
        }
        return null;
      }),
      _Host('com.auvy.app/alarm', (call, args) async {
        switch (call.method) {
          case 'isSupported':
          case 'isArmed':
          case 'canScheduleExact':
          case 'canUseFullScreenIntent':
          case 'consumePendingAlarm':
          case 'cancelSnooze':
            // A closed app can't be woken at a set time to play music.
            return false;
        }
        return null;
      }),
      // Release alerts come from Auvy's notification-area icon, for as long as
      // Auvy runs (closing the window keeps it running there). After Quit
      // nothing looks for releases; What's New catches up on the next start.
      _Host('com.auvy.app/whatsnew', (call, args) async {
        _TrayAlerts.attach();
        switch (call.method) {
          case 'permission':
            if (Platform.isMacOS) return _TrayAlerts.permission();
            // Windows' own switch (Settings > Notifications, Do Not Disturb)
            // holds an alert back without telling the app.
            return 'granted';
          case 'requestPermission':
            if (Platform.isMacOS) return _TrayAlerts.requestPermission();
            return true;
          case 'openSettings':
            if (Platform.isMacOS) {
              return launchUrl(Uri.parse(
                  'x-apple.systempreferences:com.apple.Notifications-Settings.extension'));
            }
            return false;
          case 'notify':
            return _TrayAlerts.show(args['items']);
          case 'consumeOpen':
            return _TrayAlerts.consumeOpen();
        }
        return null;
      }),
      _Host('com.auvy.app/signing', (call, args) async {
        if (call.method == 'permission') return 'denied';
        return null;
      }),
      // No WebP encoder here; the app saves covers as PNG instead.
      _Host('com.auvy.app/image', (call, args) async => null),
      _Host('com.auvy.app/commands', (call, args) async {
        switch (call.method) {
          case 'ready':
            return const <Object?>[];
          case 'pinPlaylist':
          case 'openLinkSettings':
            return false;
          case 'clipboardHint':
            return null;
        }
        return null;
      }),
      _Host('auvy/engine', (call, args) async => false),
    ];

class _Host implements ChannelHost {
  _Host(this.name, this._handle);

  @override
  final String name;
  final Future<Object?> Function(MethodCall call, Map args) _handle;

  @override
  Future<Object?> handle(MethodCall call) =>
      _handle(call, (call.arguments as Map?) ?? const {});
}

/// What's New's alerts through the runner's tray icon (`com.auvy.app/tray`,
/// windows/runner/flutter_window.cpp).
class _TrayAlerts {
  static const _channel = MethodChannel('com.auvy.app/tray');
  static bool _attached = false;
  static bool _openPending = false;

  /// Hears a click on an alert: the window is already shown, and the app
  /// opens What's New as the phones do for a tapped notification (it asks
  /// consumeOpen, then opens the page).
  static void attach() {
    if (_attached) return;
    _attached = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'openAlert') return null;
      _openPending = true;
      await HostedChannels.send('com.auvy.app/whatsnew', 'openWhatsNew');
      return null;
    });
  }

  static bool consumeOpen() {
    final open = _openPending;
    _openPending = false;
    return open;
  }

  static Future<String> permission() async {
    try {
      return await _channel.invokeMethod<String>('permission') ?? 'undecided';
    } on MissingPluginException {
      return 'undecided';
    }
  }

  static Future<bool> requestPermission() async {
    try {
      return await _channel.invokeMethod<bool>('requestPermission') ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  /// One alert for the lot: a new one replaces the one showing, so when
  /// multiple releases arrive together build a clean summary instead of
  /// attributing other artists' tracks to the first alert's title.
  static Future<bool> show(Object? items) async {
    final notes = items is List ? items.whereType<Map>().toList() : const <Map>[];
    if (notes.isEmpty) return false;
    final String title;
    final String body;
    if (notes.length == 1) {
      title = '${notes.first['title'] ?? ''}';
      body = '${notes.first['body'] ?? ''}';
    } else {
      final hasEp = notes.any((n) => '${n['title'] ?? ''}'.toLowerCase().contains('episode'));
      final allEp = notes.every((n) => '${n['title'] ?? ''}'.toLowerCase().contains('episode'));
      final what = allEp
          ? 'new episodes'
          : (hasEp ? 'new releases and episodes' : 'new releases');
      title = '${notes.length} $what';
      final snippets = <String>[];
      for (final n in notes.take(2)) {
        final b = '${n['body'] ?? ''}'.trim();
        if (b.isNotEmpty) snippets.add(b);
      }
      final extra = notes.length - snippets.length;
      body = snippets.isEmpty
          ? 'Open What\'s New in Auvy to listen'
          : extra > 0
              ? '${snippets.join(', ')} and $extra more'
              : snippets.join(' and ');
    }
    try {
      return await _channel.invokeMethod<bool>('notify', {'title': title, 'body': body}) ?? false;
    } on MissingPluginException {
      return false;
    }
  }
}

/// The country part of the Windows display language ("en_US" → "US").
String? _localeRegion() {
  final parts = Platform.localeName.split(RegExp('[-_.]'));
  for (final p in parts.skip(1)) {
    if (p.length == 2 && p.toUpperCase() == p) return p;
  }
  return null;
}

final RegExp _winReservedDeviceName = RegExp(
  r'^(?:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)',
  caseSensitive: false,
);

Future<String?> _saveToDownloads(String name, Object? bytes) async {
  if (name.isEmpty || bytes is! List<int>) return null;
  // Strip any directory components, NTFS ADS colons, control chars, and
  // Windows reserved device names so the channel only writes safe filenames
  // inside Downloads/Auvy.
  final leaf = name.split(RegExp(r'[/\\]')).last.trim();
  final safeName = leaf
      .replaceAll(RegExp(r'[:\x00-\x1f*?"<>|]'), '_')
      .trim()
      .replaceAll(RegExp(r'[.\s]+$'), '');
  if (safeName.isEmpty ||
      safeName == '.' ||
      safeName == '..' ||
      safeName.contains('..') ||
      _winReservedDeviceName.hasMatch(safeName)) {
    return null;
  }
  final dir = Directory(
      '${(await ComputerFolders.userDownloads()).path}${Platform.pathSeparator}Auvy');
  await dir.create(recursive: true);
  final file = File('${dir.path}${Platform.pathSeparator}$safeName');
  await file.writeAsBytes(bytes, flush: true);
  return file.path;
}

/// The few Win32 calls the window channel needs.
class _Win32 {
  static final DynamicLibrary _kernel32 = DynamicLibrary.open('kernel32.dll');
  static final DynamicLibrary _user32 = DynamicLibrary.open('user32.dll');

  static final int Function(int) _setThreadExecutionState = _kernel32
      .lookupFunction<Uint32 Function(Uint32), int Function(int)>('SetThreadExecutionState');

  static final int Function(Pointer<Utf16>, Pointer<Utf16>) _findWindow = _user32
      .lookupFunction<IntPtr Function(Pointer<Utf16>, Pointer<Utf16>),
          int Function(Pointer<Utf16>, Pointer<Utf16>)>('FindWindowW');

  static final int Function(int, int) _setWindowDisplayAffinity = _user32
      .lookupFunction<Int32 Function(IntPtr, Uint32), int Function(int, int)>(
          'SetWindowDisplayAffinity');

  static const int _esContinuous = 0x80000000;
  static const int _esSystemRequired = 0x00000001;
  static const int _esDisplayRequired = 0x00000002;
  static const int _wdaNone = 0x0;
  static const int _wdaExcludeFromCapture = 0x11;

  /// Keeps the display on (and the PC awake) while set.
  static bool keepDisplayOn(bool on) {
    final flags = on
        ? _esContinuous | _esSystemRequired | _esDisplayRequired
        : _esContinuous;
    return _setThreadExecutionState(flags) != 0;
  }

  /// Leaves the window out of screenshots and screen recordings (Windows 10
  /// 2004 and later). True when Windows accepted it.
  static bool excludeFromCapture(bool secure) {
    final hwnd = _mainWindow();
    if (hwnd == 0) return false;
    return _setWindowDisplayAffinity(hwnd, secure ? _wdaExcludeFromCapture : _wdaNone) != 0;
  }

  /// The Flutter runner's top-level window (its class name and window title
  /// are fixed in windows/runner/main.cpp & win32_window.cpp).
  static int _mainWindow() {
    final className = 'FLUTTER_RUNNER_WIN32_WINDOW'.toNativeUtf16();
    final windowTitle = 'Auvy'.toNativeUtf16();
    try {
      final exact = _findWindow(className, windowTitle);
      if (exact != 0) return exact;
      return _findWindow(className, nullptr);
    } finally {
      calloc.free(className);
      calloc.free(windowTitle);
    }
  }

  static final DynamicLibrary _version = DynamicLibrary.open('version.dll');
  static final int Function(Pointer<Utf16>, Pointer<Uint32>)
      _getFileVersionInfoSize = _version.lookupFunction<
          Uint32 Function(Pointer<Utf16>, Pointer<Uint32>),
          int Function(Pointer<Utf16>, Pointer<Uint32>)>(
      'GetFileVersionInfoSizeW');
  static final int Function(Pointer<Utf16>, int, int, Pointer<Void>)
      _getFileVersionInfo = _version.lookupFunction<
          Int32 Function(Pointer<Utf16>, Uint32, Uint32, Pointer<Void>),
          int Function(Pointer<Utf16>, int, int, Pointer<Void>)>(
      'GetFileVersionInfoW');
  static final int Function(
          Pointer<Void>, Pointer<Utf16>, Pointer<Pointer<Void>>, Pointer<Uint32>)
      _verQueryValue = _version.lookupFunction<
          Int32 Function(Pointer<Void>, Pointer<Utf16>, Pointer<Pointer<Void>>,
              Pointer<Uint32>),
          int Function(Pointer<Void>, Pointer<Utf16>, Pointer<Pointer<Void>>,
              Pointer<Uint32>)>('VerQueryValueW');

  /// Reads PE `VS_FIXEDFILEINFO` version and `FileDescription`/`ProductName`
  /// strings from a downloaded Windows installer via `version.dll`.
  static Map<String, String>? readExeVersionInfo(String path) {
    final nativePath = path.replaceAll('/', r'\');
    final pathPtr = nativePath.toNativeUtf16();
    final handlePtr = calloc<Uint32>();
    Pointer<Uint8>? buf;
    Pointer<Pointer<Void>>? valPtr;
    Pointer<Uint32>? lenPtr;
    try {
      final size = _getFileVersionInfoSize(pathPtr, handlePtr);
      if (size <= 0) return null;
      buf = calloc<Uint8>(size);
      if (_getFileVersionInfo(pathPtr, 0, size, buf.cast()) == 0) return null;

      String version = '';
      String description = '';
      String product = '';

      final rootKey = r'\'.toNativeUtf16();
      valPtr = calloc<Pointer<Void>>();
      lenPtr = calloc<Uint32>();
      try {
        if (_verQueryValue(buf.cast(), rootKey, valPtr, lenPtr) != 0 &&
            valPtr.value != nullptr &&
            lenPtr.value >= 16) {
          // VS_FIXEDFILEINFO: dwSignature (0), dwStrucVersion (4),
          // dwFileVersionMS (8), dwFileVersionLS (12).
          final fixed = valPtr.value.cast<Uint32>();
          if (fixed[0] == 0xFEEF04BD) {
            final ms = fixed[2];
            final ls = fixed[3];
            final major = (ms >> 16) & 0xFFFF;
            final minor = ms & 0xFFFF;
            final patch = (ls >> 16) & 0xFFFF;
            final build = ls & 0xFFFF;
            version = build > 0
                ? '$major.$minor.$patch+$build'
                : '$major.$minor.$patch';
          }
        }
      } finally {
        calloc.free(rootKey);
      }

      // Read translation table to build StringFileInfo sub-block prefix.
      var langCodepage = '040904B0';
      final transKey = r'\VarFileInfo\Translation'.toNativeUtf16();
      try {
        if (_verQueryValue(buf.cast(), transKey, valPtr, lenPtr) != 0 &&
            valPtr.value != nullptr &&
            lenPtr.value >= 4) {
          final pair = valPtr.value.cast<Uint16>();
          final lang = pair[0].toRadixString(16).padLeft(4, '0');
          final cp = pair[1].toRadixString(16).padLeft(4, '0');
          langCodepage = '$lang$cp';
        }
      } finally {
        calloc.free(transKey);
      }

      String readStr(String field) {
        final q = '\\StringFileInfo\\$langCodepage\\$field'.toNativeUtf16();
        try {
          if (_verQueryValue(buf!.cast(), q, valPtr!, lenPtr!) != 0 &&
              valPtr.value != nullptr &&
              lenPtr.value > 0) {
            final maxUnits = size ~/ 2;
            final count = lenPtr.value > maxUnits ? maxUnits : lenPtr.value;
            return valPtr.value
                .cast<Utf16>()
                .toDartString(length: count)
                .replaceAll('\u0000', '');
          }
        } finally {
          calloc.free(q);
        }
        return '';
      }

      description = readStr('FileDescription');
      product = readStr('ProductName');
      return {
        'version': version,
        'description': description,
        'product': product,
      };
    } catch (_) {
      return null;
    } finally {
      calloc.free(pathPtr);
      calloc.free(handlePtr);
      if (valPtr != null) calloc.free(valPtr);
      if (lenPtr != null) calloc.free(lenPtr);
      if (buf != null) calloc.free(buf);
    }
  }
}

/// A short message near the bottom of the window: Windows has no system toast
/// for an app's own window, so the app draws it (as iOS does).
class DesktopToast {
  DesktopToast._();

  static final ValueNotifier<({String text, int id})?> _current = ValueNotifier(null);
  static int _ids = 0;
  static Timer? _hide;

  static void show(String text, {bool long = false}) {
    if (text.trim().isEmpty) return;
    final id = ++_ids;
    _current.value = (text: text, id: id);
    _hide?.cancel();
    _hide = Timer(Duration(milliseconds: long ? 3500 : 2000), () {
      if (_current.value?.id == id) _current.value = null;
    });
  }

  /// Wraps the app so toasts draw above every page.
  static Widget layer(Widget child) => Stack(
        children: [
          child,
          Positioned(
            left: 16,
            right: 16,
            bottom: 96,
            child: IgnorePointer(
              child: ValueListenableBuilder<({String text, int id})?>(
                valueListenable: _current,
                builder: (context, toast, _) => AnimatedSwitcher(
                  duration: const Duration(milliseconds: 180),
                  child: toast == null
                      ? const SizedBox.shrink()
                      : Center(
                          key: ValueKey(toast.id),
                          child: Material(
                            color: const Color(0xEE2A2A2E),
                            borderRadius: BorderRadius.circular(20),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
                              child: Text(
                                toast.text,
                                textAlign: TextAlign.center,
                                style: const TextStyle(color: Colors.white, fontSize: 13.5),
                              ),
                            ),
                          ),
                        ),
                ),
              ),
            ),
          ),
        ],
      );
}
