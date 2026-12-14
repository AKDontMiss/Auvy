import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

/// Windows' preferences, written off the UI thread.
///
/// shared_preferences_windows rewrites its whole file synchronously on every
/// change, on the thread that also draws the window. Closing a file just
/// written is slow on Windows (the antivirus scans it), and the player saves
/// its state constantly, so every play, pause and seek froze the app for
/// hundreds of milliseconds.
///
/// This store keeps the same file (`shared_preferences.json` in Application
/// Support) in the same format, a flat JSON map of every key, so it reads what
/// the plugin wrote and the plugin could read it back. Changes apply in memory
/// at once; the file is written asynchronously, a burst of changes coalesced
/// into one write, to a temporary file renamed over the old one, so a crash
/// mid-write leaves the previous file whole. [flush] writes anything pending;
/// the app calls it as the window closes.
class WindowsPrefsStore extends SharedPreferencesStorePlatform {
  static const String _defaultPrefix = 'flutter.';
  static const Duration _coalesce = Duration(milliseconds: 200);

  Map<String, Object>? _cache;
  Future<Map<String, Object>>? _loading;
  File? _file;
  Timer? _writeTimer;
  Future<void>? _writing;
  bool _dirty = false;

  Future<File> _target() async =>
      _file ??= File('${(await getApplicationSupportDirectory()).path}'
          '${Platform.pathSeparator}shared_preferences.json');

  Future<Map<String, Object>> _prefs() async {
    final cached = _cache;
    if (cached != null) return cached;
    return _loading ??= () async {
      final map = <String, Object>{};
      try {
        final file = await _target();
        if (await file.exists()) {
          final text = await file.readAsString();
          if (text.isNotEmpty) {
            final data = json.decode(text);
            if (data is Map) map.addAll(data.cast<String, Object>());
          }
        }
      } catch (e) {
        print('WARN: prefs: could not read the preferences file ($e)');
      }
      return _cache = map;
    }();
  }

  void _scheduleWrite() {
    _dirty = true;
    _writeTimer?.cancel();
    _writeTimer = Timer(_coalesce, () => unawaited(_write()));
  }

  int _writeFailures = 0;

  /// One write at a time; changes made during a write are written after it.
  Future<void> _write() async {
    final running = _writing;
    if (running != null) {
      await running;
      if (_dirty) return _write();
      return;
    }
    if (!_dirty) return;
    _dirty = false;
    var failed = false;
    final done = () async {
      try {
        final file = await _target();
        await file.parent.create(recursive: true);
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsString(json.encode(_cache ?? const {}), flush: true);
        await tmp.rename(file.path);
        _writeFailures = 0;
      } catch (e) {
        _dirty = true;
        failed = true;
        _writeFailures++;
        print('WARN: prefs: could not write the preferences file ($e)');
      }
    }();
    _writing = done;
    await done;
    _writing = null;
    // Retry transient Windows Defender / AV file locks with bounded backoff.
    if (failed && _dirty && _writeFailures <= 3) {
      _writeTimer?.cancel();
      _writeTimer = Timer(
        Duration(milliseconds: 500 * _writeFailures),
        () => unawaited(_write()),
      );
    }
  }

  /// Writes any change still waiting.
  Future<void> flush() async {
    _writeTimer?.cancel();
    _writeTimer = null;
    await _write();
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    (await _prefs())[key] = value;
    _scheduleWrite();
    return true;
  }

  @override
  Future<bool> remove(String key) async {
    (await _prefs()).remove(key);
    _scheduleWrite();
    return true;
  }

  @override
  Future<bool> clear() =>
      clearWithParameters(ClearParameters(filter: PreferencesFilter(prefix: _defaultPrefix)));

  @override
  Future<bool> clearWithPrefix(String prefix) =>
      clearWithParameters(ClearParameters(filter: PreferencesFilter(prefix: prefix)));

  @override
  Future<bool> clearWithParameters(ClearParameters parameters) async {
    final filter = parameters.filter;
    (await _prefs()).removeWhere((key, _) =>
        key.startsWith(filter.prefix) &&
        (filter.allowList == null || filter.allowList!.contains(key)));
    _scheduleWrite();
    return true;
  }

  @override
  Future<Map<String, Object>> getAll() =>
      getAllWithParameters(GetAllParameters(filter: PreferencesFilter(prefix: _defaultPrefix)));

  @override
  Future<Map<String, Object>> getAllWithPrefix(String prefix) =>
      getAllWithParameters(GetAllParameters(filter: PreferencesFilter(prefix: prefix)));

  @override
  Future<Map<String, Object>> getAllWithParameters(GetAllParameters parameters) async {
    final filter = parameters.filter;
    final out = Map<String, Object>.from(await _prefs());
    out.removeWhere((key, _) =>
        !(key.startsWith(filter.prefix) && (filter.allowList?.contains(key) ?? true)));
    return out;
  }
}
