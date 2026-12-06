import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart' show MethodChannel, MissingPluginException;
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';

/// Set by tool/release_macos.sh: this Mac build is a public release, signed
/// with Auvy's own certificate rather than through a paid Apple team.
const bool kMacPublicRelease = bool.fromEnvironment('AUVY_MAC_RELEASE');

/// The public Mac release's secure storage: one private file in Auvy's own
/// folder (~/Library/Application Support/com.auvy.app), readable only by the
/// signed-in Mac user.
///
/// Why not the keychain: without a paid Apple team the app has no keychain
/// access group, so the data-protection keychain refuses it (-34018), and the
/// login keychain ties each item to the exact build of an app with no team id,
/// so every update would ask for the Mac password once per item. A password
/// prompt on every update is worse than useless: it teaches people to type
/// their password into prompts.
///
/// What protects it: the file is owner-only (0600) in an owner-only folder
/// (0700) inside ~/Library (itself owner-only), and FileVault encrypts it at
/// rest. Another program running as the same user could read it, the same as
/// the Windows app's storage (DPAPI is per user). Firebase Auth's session uses
/// the same arrangement in the release (tool/macos_release/).
///
/// Installed in place of the keychain plugin by [install]; every existing call
/// through `FlutterSecureStorage` lands here unchanged.
class MacFileSecureStorage extends FlutterSecureStoragePlatform {
  MacFileSecureStorage(this._folder);

  /// The folder the file lives in (Auvy's Application Support folder).
  final String _folder;

  static const String _fileName = 'secure_store.json';

  Map<String, String>? _cache;
  Future<void> _queue = Future.value();

  static void install(String folder) {
    FlutterSecureStoragePlatform.instance = MacFileSecureStorage(folder);
  }

  File get _file => File('$_folder/$_fileName');

  /// Runs [op] after every earlier one, so two writes can never interleave a
  /// read-modify-write and lose one of them.
  Future<T> _serial<T>(Future<T> Function() op) {
    final next = _queue.then((_) => op());
    _queue = next.then((_) {}, onError: (_) {});
    return next;
  }

  Future<Map<String, String>> _load() async {
    final cached = _cache;
    if (cached != null) return cached;
    var map = <String, String>{};
    try {
      if (await _file.exists()) {
        final decoded = jsonDecode(await _file.readAsString());
        if (decoded is Map) {
          map = {
            for (final e in decoded.entries)
              if (e.key is String && e.value is String) e.key as String: e.value as String,
          };
        }
      }
    } catch (_) {
      // Unreadable: start empty (the app signs in again) rather than crash.
      // Never log the contents.
      map = {};
    }
    return _cache = map;
  }

  static const MethodChannel _windowChannel = MethodChannel('com.auvy.app/window');

  Future<void> _save(Map<String, String> map) async {
    final encoded = jsonEncode(map);
    // Prefer the native macOS runner helper: atomic O_CREAT|O_EXCL|O_NOFOLLOW
    // mode 0600 write with random temp filename + Time Machine exclusion.
    if (Platform.isMacOS) {
      try {
        final ok = await _windowChannel.invokeMethod<bool>('writeSecureStore', {
          'folder': _folder,
          'fileName': _fileName,
          'content': encoded,
        });
        if (ok == true) {
          _cache = map;
          return;
        }
      } on MissingPluginException {
        // Headless unit test without native runner — fall back below.
      } catch (_) {
        // ServicesBinding not initialized in pure Dart test — fall back below.
      }
    }
    final dir = Directory(_folder);
    if (!await dir.exists()) await dir.create(recursive: true);
    await _chmod('700', dir.path);
    final rng = Random.secure();
    final nonce = List.generate(8, (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
    final tmp = File('${_file.path}.$nonce.tmp');
    // Unlink any pre-existing temp entry (including a symlink) before creating
    // a fresh owner-only file, and remove it on error so partial secrets never
    // remain on disk.
    try {
      if (await FileSystemEntity.type(tmp.path, followLinks: false) !=
          FileSystemEntityType.notFound) {
        await tmp.delete();
      }
      // Created empty and made owner-only BEFORE the secrets go in, so they are
      // never in a file anyone else could read, even for a moment.
      await tmp.writeAsString('', flush: true);
      await _chmod('600', tmp.path);
      await tmp.writeAsString(encoded, flush: true);
      await tmp.rename(_file.path);
    } catch (_) {
      try {
        if (await FileSystemEntity.type(tmp.path, followLinks: false) !=
            FileSystemEntityType.notFound) {
          await tmp.delete();
        }
      } catch (_) {}
      rethrow;
    }
    _cache = map;
  }

  static Future<void> _chmod(String mode, String path) async {
    final r = await Process.run('/bin/chmod', [mode, path]);
    if (r.exitCode != 0) {
      throw FileSystemException('could not restrict permissions', path);
    }
  }

  @override
  Future<void> write({
    required String key,
    required String value,
    required Map<String, String> options,
  }) =>
      _serial(() async {
        final map = Map<String, String>.of(await _load());
        map[key] = value;
        await _save(map);
      });

  @override
  Future<String?> read({
    required String key,
    required Map<String, String> options,
  }) =>
      _serial(() async => (await _load())[key]);

  @override
  Future<bool> containsKey({
    required String key,
    required Map<String, String> options,
  }) =>
      _serial(() async => (await _load()).containsKey(key));

  @override
  Future<void> delete({
    required String key,
    required Map<String, String> options,
  }) =>
      _serial(() async {
        final current = await _load();
        if (!current.containsKey(key)) return;
        final map = Map<String, String>.of(current)..remove(key);
        await _save(map);
      });

  @override
  Future<Map<String, String>> readAll({
    required Map<String, String> options,
  }) =>
      _serial(() async => Map<String, String>.of(await _load()));

  @override
  Future<void> deleteAll({
    required Map<String, String> options,
  }) =>
      _serial(() async {
        await _save(<String, String>{});
      });
}
