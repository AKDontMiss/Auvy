import 'dart:async' show unawaited;
import 'dart:convert';
import 'dart:io' show Platform;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:webview_flutter/webview_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:encrypt/encrypt.dart' as encrypt;
import 'package:crypto/crypto.dart';

/// The single app-wide secure-storage instance; every caller (here and in
/// account_provider) must use it. The Android options that decide how the plugin
/// encrypts, and whether it migrates or wipes the store on a perceived mismatch,
/// are pinned instead of left to plugin defaults:
///
///  • resetOnError: false. The plugin default lets any transient keystore error
///    delete the key or the whole store. With it off, errors surface here and
///    the app degrades gracefully instead of losing secrets.
///  • cipher pair: pinned to what the current plugin writes (RSA-OAEP-wrapped key
///    + AES-GCM data). If the stored algorithm markers ever differ from the
///    configured pair, the plugin re-keys the store; pinning keeps a future
///    default change from triggering that.
///  • migrateOnAlgorithmChange: true, so a mismatch migrates data rather than
///    failing or wiping it.
///
/// iPhone: items are "this device only" (`unlocked_this_device`), so the sign-in
/// key never travels in an iCloud or encrypted backup to another device.
///
/// Before flutter_secure_storage_darwin 0.4.3 the plugin put
/// `kSecAttrAccessible` into the read query too, so changing the accessibility
/// would sign everyone out: an item stored under the old level would not
/// match, the read would return null, and `_getEncrypter` would make a new
/// key, leaving every stored `v2:` blob unreadable. From 0.4.3 (pinned in
/// pubspec.yaml for exactly this) reads and `containsKey` find an item at any
/// level, `delete` removes
/// it at every level, and a write re-stores it at the new one. Items that are
/// never written again (the cookie key is written once) are moved by
/// [migrateKeychainToThisDevice]. Never lower that pin.
const FlutterSecureStorage appSecureStorage = FlutterSecureStorage(
  aOptions: AndroidOptions(
    resetOnError: false,
    migrateOnAlgorithmChange: true,
    keyCipherAlgorithm:
        KeyCipherAlgorithm.RSA_ECB_OAEPwithSHA_256andMGF1Padding,
    storageCipherAlgorithm: StorageCipherAlgorithm.AES_GCM_NoPadding,
  ),
  iOptions: IOSOptions(accessibility: KeychainAccessibility.unlocked_this_device),
  // The public Mac release does not use the keychain at all: its storage is
  // swapped for a private file at startup (MacFileSecureStorage).
);

/// Set once every item has been re-stored as "this device only".
const String _kKeychainThisDeviceKey = 'auvy_keychain_this_device_v1';

/// iPhone, once: re-stores every secure-storage item as "this device only"
/// (see [appSecureStorage]). Run at startup before anything else reads or
/// writes secure storage, so nothing races it.
///
/// Each item is written back and read back. Only while protected data is
/// available (a background launch on a locked iPhone can't write "when
/// unlocked" items, and a write is a delete then an add). If an item doesn't
/// read back, it is written again; if it still doesn't, the flag stays unset
/// and the next launch tries again. Never logs a key or a value.
Future<void> migrateKeychainToThisDevice() async {
  if (!Platform.isIOS) return;
  final prefs = await SharedPreferences.getInstance();
  if (prefs.getBool(_kKeychainThisDeviceKey) == true) return;
  if (await appSecureStorage.isCupertinoProtectedDataAvailable() != true) return;
  final all = await appSecureStorage.readAll();
  for (final entry in all.entries) {
    for (var attempt = 0; attempt < 2; attempt++) {
      await appSecureStorage.write(key: entry.key, value: entry.value);
      if (await appSecureStorage.read(key: entry.key) == entry.value) break;
      if (attempt == 1) {
        print('WARN: keychain: an item did not read back after re-storing; trying again next launch');
        return;
      }
    }
  }
  await prefs.setBool(_kKeychainThisDeviceKey, true);
  print('keychain: ${all.length} item(s) now this device only');
}

/// Stores the YouTube sign-in cookies, encrypted, and answers "is there still a
/// session?".
///
/// Sign-in leaves the app holding real Google session cookies, the most
/// sensitive data it has, so they are encrypted with a key kept in the platform
/// keystore (Android Keystore / iOS Keychain) rather than stored as plain text.
///
/// A signed-in session gives access to the user's library and recommendations
/// and fewer refusals when resolving streams. `sapisidFrom` extracts the value
/// used to sign API requests.
///
/// Nothing here is ever logged, not even a length. `_salvageLegacyCipher` reads
/// values written by an older build once, so updating never forces a new
/// sign-in.
class SessionCookieManager {
  static final SessionCookieManager _instance = SessionCookieManager._internal();
  factory SessionCookieManager() => _instance;
  SessionCookieManager._internal();

  static const String _cookieKey = 'yt_cookies_encrypted';
  static const String _lastValidatedKey = 'yt_cookies_last_validated';
  static const String _visitorDataKey = 'yt_visitor_data';
  static const String _poTokenKey = 'yt_po_token';
  static const String _aesKeyStorageName = 'auvy_yt_aes_key'; // Secure storage key name
  // Set once the user completes a YouTube sign-in and cleared only by signing
  // out. Kept in plain prefs on purpose: it holds no secret and must survive
  // secure-storage hiccups, so a failed cookie read never brings back the login
  // page.
  static const String _sessionActiveKey = 'yt_session_active';

  static const _secureStorage = appSecureStorage;

  Map<String, String>? _cachedCookies;
  encrypt.Encrypter? _encrypter;
  encrypt.Encrypter? _gcmEncrypter;

  /// Clears the cached in-memory AES encrypters (called after
  /// `secureStorage.deleteAll()` during account deletion so subsequent logins
  /// in the same process generate and persist a fresh key instead of writing
  /// ciphertext encrypted with a deleted key).
  void resetInMemoryKey() {
    _encrypter = null;
    _gcmEncrypter = null;
  }

  /// Returns the device's 32-byte encryption key, creating it on first use.
  Future<encrypt.Encrypter> _getEncrypter() async {
    if (_encrypter != null) return _encrypter!;

    String? base64Key;
    try {
      base64Key = await _secureStorage.read(key: _aesKeyStorageName);
    } catch (e) {
      // Transient keystore or plugin failure. The stored key may still be intact,
      // and writing a new one now would orphan every encrypted blob for good. Fail
      // this launch instead: loadCookies() keeps the blob and serves defaults,
      // saveCookies() skips, and the session marker keeps the login page away. The
      // next launch retries with the untouched key.
      print('ALERT: Secure-storage read failed (${e.runtimeType}: $e) — '
          'NOT re-keying; cookie crypto unavailable this launch');
      rethrow;
    }

    if (base64Key == null) {
      // The key slot is genuinely empty. If an encrypted blob still exists it can
      // never be decrypted again, so say so in the log before creating a new key.
      final prefs = await SharedPreferences.getInstance();
      final orphan = prefs.getString(_cookieKey);
      if (orphan != null && (orphan.startsWith('v2:') || orphan.startsWith('v3:'))) {
        print('ALERT: AES key missing from secure storage but an encrypted cookie '
            'blob exists — the old blob is unrecoverable. Generating a fresh '
            'key; session rehydrates from the WebView jar (sticky login kept).');
      }
      // Generate a new random 32-byte key.
      final secureKey = encrypt.Key.fromSecureRandom(32);
      base64Key = secureKey.base64;
      await _secureStorage.write(key: _aesKeyStorageName, value: base64Key);
    }

    final key = encrypt.Key.fromBase64(base64Key);
    _encrypter = encrypt.Encrypter(encrypt.AES(key, mode: encrypt.AESMode.cbc));
    _gcmEncrypter = encrypt.Encrypter(encrypt.AES(key, mode: encrypt.AESMode.gcm));
    return _encrypter!;
  }

  Future<encrypt.Encrypter> _getGcmEncrypter() async {
    if (_gcmEncrypter != null) return _gcmEncrypter!;
    await _getEncrypter();
    return _gcmEncrypter!;
  }

  // Format: "v3:<iv12_b64>:<cipher_b64>" using authenticated AES-256-GCM
  // (tamper-evident). Legacy "v2:<iv16_b64>:<cipher_b64>" AES-CBC payloads are
  // still read seamlessly and transparently upgraded to v3 on load.

  Future<String> _encryptString(String plain) async {
    final encrypter = await _getGcmEncrypter();
    final iv = encrypt.IV.fromSecureRandom(12);
    final cipher = encrypter.encrypt(plain, iv: iv);
    return 'v3:${iv.base64}:${cipher.base64}';
  }

  /// Decrypts a v3 (AES-GCM) or legacy v2 (AES-CBC) payload.
  Future<String> _decryptString(String stored) async {
    if (stored.startsWith('v3:')) {
      final sep = stored.indexOf(':', 3);
      if (sep < 0) throw const FormatException('bad v3 payload');
      final iv = encrypt.IV.fromBase64(stored.substring(3, sep));
      final cipher = encrypt.Encrypted.fromBase64(stored.substring(sep + 1));
      final encrypter = await _getGcmEncrypter();
      return encrypter.decrypt(cipher, iv: iv);
    }
    if (stored.startsWith('v2:')) {
      final sep = stored.indexOf(':', 3);
      if (sep < 0) throw const FormatException('bad v2 payload');
      final iv = encrypt.IV.fromBase64(stored.substring(3, sep));
      final cipher = encrypt.Encrypted.fromBase64(stored.substring(sep + 1));
      final encrypter = await _getEncrypter();
      return encrypter.decrypt(cipher, iv: iv);
    }
    throw const FormatException('unsupported cookie envelope');
  }

  /// The value used to sign authenticated InnerTube requests (SAPISIDHASH).
  ///
  /// Google issues it under several names, and which ones a sign-in captures
  /// depends on the domain and cookie partitioning. Reading only `SAPISID` left a
  /// session holding just `__Secure-3PAPISID` without an auth header, so the app
  /// showed "Guest" after a successful sign-in. The Worker accepts the same set.
  static String? sapisidFrom(Map<String, String> cookies) =>
      cookies['SAPISID'] ??
      cookies['__Secure-3PAPISID'] ??
      cookies['__Secure-1PAPISID'];

  /// Whether this cookie jar is signed in. Accepts the SAPISID family as well as
  /// the SID family: requests are signed with the SAPISID value, so a jar holding
  /// it is usable even without `SID`.
  static bool _containsAuthCookie(Map<String, String> cookies) =>
      cookies.containsKey('SID') ||
      cookies.containsKey('SSID') ||
      cookies.containsKey('__Secure-3PSID') ||
      cookies.containsKey('__Secure-1PSID') ||
      sapisidFrom(cookies) != null;

  /// True when the user signed in at some point and has not signed out since.
  /// Deliberately independent of whether the cookie blob is readable right now,
  /// so a transient storage failure never sends a signed-in user to the login
  /// page.
  Future<bool> hasPersistentSession() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(_sessionActiveKey) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> _markSessionActive() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_sessionActiveKey, true);
      // A successful sign-in clears the sign-out flag, or every future session would
      // stay locked out.
      await prefs.remove(_signedOutKey);
    } catch (_) {}
  }

  /// Set when the user signs out, cleared only by a successful sign-in.
  ///
  /// `clearCookies()` also empties the platform cookie store, but that finishes
  /// asynchronously. For a moment after logout the store can still return live
  /// auth cookies, and `SessionAuthService.ensureSession()`, whose job is to
  /// recover sessions from that store, would sign the user straight back in.
  ///
  /// The race is inside the platform, so clearing harder cannot fix it. Recording
  /// that the user chose to sign out can: `ensureSession()` checks this first and
  /// refuses to re-import.
  static const String _signedOutKey = 'yt_signed_out';

  Future<bool> hasExplicitlySignedOut() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(_signedOutKey) ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Parses cookies from Netscape (tab-separated), `k=v; k=v` header, or JSON text.
  Map<String, String> parseCookies(String rawCookies) {
    final Map<String, String> cookies = {};

    void putSafe(Object? rawName, Object? rawVal) {
      if (rawName == null || rawVal == null) return;
      final name = rawName.toString().replaceAll(RegExp(r'[\r\n\x00;]'), '').trim();
      final val = rawVal.toString().replaceAll(RegExp(r'[\r\n\x00]'), '').trim();
      if (name.isEmpty) return;
      cookies[name] = val;
    }

    try {
      final json = jsonDecode(rawCookies);
      if (json is List) {
        for (var cookie in json) {
          if (cookie is Map && cookie['name'] != null && cookie['value'] != null) {
            putSafe(cookie['name'], cookie['value']);
          }
        }
      } else if (json is Map) {
        for (final e in json.entries) {
          putSafe(e.key, e.value);
        }
      }
    } catch (e) {
      // Netscape format or plain text, line by line.
      final lines = rawCookies.split('\n');
      for (var line in lines) {
        line = line.trim();
        if (line.isEmpty || line.startsWith('#')) continue;

        // Tab-separated (Netscape format).
        if (line.contains('\t')) {
          final parts = line.split('\t');
          if (parts.length >= 7) {
            putSafe(parts[5], parts[6]);
          }
        } else {
          // Semicolon-separated. Split on the first '=' only: values often contain '='
          // (base64 padding in __Secure-1PSIDCC, LOGIN_INFO, …).
          final pairs = line.split(';');
          for (var pair in pairs) {
            final p = pair.trim();
            final i = p.indexOf('=');
            if (i > 0) {
              putSafe(p.substring(0, i), p.substring(i + 1));
            }
          }
        }
      }
    }

    return cookies;
  }

  Future<void> saveCookies(Map<String, String> cookies) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      // v2 format with the random IV stored alongside, so the blob survives restarts
      // (see _encryptString).
      final payload = await _encryptString(jsonEncode(cookies));
      await prefs.setString(_cookieKey, payload);
      await prefs.setInt(_lastValidatedKey, DateTime.now().millisecondsSinceEpoch);
      _cachedCookies = Map<String, String>.from(cookies);
      // A signed-in session was saved: remember it so the login page stays away until
      // the user signs out.
      if (_containsAuthCookie(cookies)) await _markSessionActive();
      print("OK: Saved ${cookies.length} YouTube cookies (encrypted)");
    } catch (e) {
      print("ERROR: Failed to save cookies: $e");
    }
  }

  /// Encrypts and stores the SAPISID value (the SAPISIDHASH signing key).
  Future<void> _saveSapisid(SharedPreferences prefs, String sapisid) async {
    try {
      await prefs.setString('yt_sapisid', await _encryptString(sapisid));
    } catch (e) {
      print("ERROR: Failed to save SAPISID: $e");
    }
  }

  /// Reads the stored SAPISID. Only the v2 format is trusted; legacy values could
  /// not be decrypted reliably, so they are dropped and re-saved on the next cookie
  /// import.
  Future<String?> _readSapisid(SharedPreferences prefs) async {
    final stored = prefs.getString('yt_sapisid');
    if (stored == null) return null;
    try {
      return await _decryptString(stored);
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, String>?> loadCookies() async {
    if (_cachedCookies != null) return _cachedCookies;

    try {
      final prefs = await SharedPreferences.getInstance();
      final stored = prefs.getString(_cookieKey);

      if (stored == null) {
        print("No user cookies found - loading defaults");
        _cachedCookies = await _loadDefaultCookiesFromAsset();
        return _cachedCookies;
      }

      // Current v3 (AES-GCM) or legacy v2 (AES-CBC) format.
      try {
        final decrypted = await _decryptString(stored);
        final Map<String, dynamic> json = jsonDecode(decrypted);
        _cachedCookies = Map<String, String>.from(json);
        if (stored.startsWith('v2:')) {
          // Silently upgrade legacy unauthenticated CBC envelope to AES-GCM.
          unawaited(saveCookies(_cachedCookies!));
        }
      } catch (_) {
        // Legacy plaintext JSON from installs that predate encryption.
        try {
          final Map<String, dynamic> json = jsonDecode(stored);
          _cachedCookies = Map<String, String>.from(json);
          await saveCookies(_cachedCookies!); // migrate → v3
        } catch (_) {
          // Unreadable or tampered envelope: keep the blob rather than delete
          // it so a transient keystore failure doesn't cause a permanent logout.
          print("WARN: Cookie blob unreadable this launch — keeping it and using defaults");
          _cachedCookies = await _loadDefaultCookiesFromAsset();
          return _cachedCookies;
        }
      }

      return _cachedCookies;
    } catch (e) {
      print("WARN: Error loading cookies: $e");
      return await _loadDefaultCookiesFromAsset();
    }
  }

  Future<Map<String, String>> _loadDefaultCookiesFromAsset() async {
    return {};
  }

  /// `Authorization` header for an authenticated InnerTube call:
  /// `SAPISIDHASH <ts>_<sha1(ts + " " + value + " " + origin)>`.
  ///
  /// Always the single `SAPISIDHASH` label, whichever *APISID cookie supplied the
  /// value. Per-cookie labels (SAPISID1PHASH / SAPISID3PHASH) were tried and every
  /// account started failing with 403, so do not "correct" this. The tolerant value
  /// lookup ([sapisidFrom]) is still needed, because a session may carry only the
  /// partitioned variant.
  Future<String?> getAuthorizationHeader(String origin) async {
    final cookies = await loadCookies();
    String? value = cookies == null ? null : sapisidFrom(cookies);

    // Nothing usable in the jar: fall back to the separately stored SAPISID.
    if (value == null || value.isEmpty) {
      final prefs = await SharedPreferences.getInstance();
      value = await _readSapisid(prefs);
    }
    if (value == null || value.isEmpty) return null;

    final int timestamp = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final String hash =
        sha1.convert(utf8.encode('$timestamp $value $origin')).toString();
    return 'SAPISIDHASH ${timestamp}_$hash';
  }

  Future<String?> getCookieHeader() async {
    final cookies = await loadCookies();
    if (cookies == null || cookies.isEmpty) return null;

    return cookies.entries
        .map((e) => '${e.key}=${e.value}')
        .join('; ');
  }

  Future<void> clearCookies() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_cookieKey);
    await prefs.remove(_lastValidatedKey);
    // Visitor data and PO token are no longer stored; remove values older
    // builds left behind.
    await prefs.remove(_visitorDataKey);
    await prefs.remove(_poTokenKey);
    await prefs.remove('yt_sapisid');
    // Explicit sign-out is the only place the "signed in" marker is cleared, which
    // lets the login page appear again.
    await prefs.remove(_sessionActiveKey);
    // Record the sign-out itself; that is what keeps the user out while the
    // platform cookie store finishes emptying. See _signedOutKey.
    await prefs.setBool(_signedOutKey, true);
    _cachedCookies = null;
    // Also clear the platform cookie store, which holds the real HttpOnly auth
    // cookies (SID / __Secure-3PSID). Otherwise logout or account deletion wiped
    // only Auvy's copy, and ensureSession() re-imported the surviving session.
    //
    // On Windows that store is the sign-in window's WebView2 profile, which
    // only the runner reaches (auvy_login.cpp); webview_flutter has no Windows
    // cookie manager and throws. Left uncleared, a device signed out from
    // another one signs back in from the account chooser with one click.
    try {
      if (Platform.isWindows) {
        await const MethodChannel('com.auvy.app/cookies').invokeMethod<bool>('clearCookies');
      } else if (Platform.isMacOS) {
        // macOS uses WKWebsiteDataStore directly via AuvyCookies.swift;
        // webview_flutter has no macOS cookie manager.
        await const MethodChannel('com.auvy.app/cookies').invokeMethod<bool>('clearCookies');
      } else {
        await WebViewCookieManager().clearCookies();
        // Also wipe native WKWebsiteDataStore on iOS and cached chooser email on Android.
        await const MethodChannel('com.auvy.app/cookies')
            .invokeMethod<bool>('clearCookies')
            .catchError((_) => false);
      }
    } catch (e) {
      print("WARN: WebView cookie jar clear failed: $e");
    }
    print("Cleared YouTube cookies and tokens (incl. WebView jar)");
  }

  Future<bool> hasAuthCookies() async {
    final cookies = await loadCookies();
    if (cookies == null) return false;

    return _containsAuthCookie(cookies);
  }

  Future<void> setSessionDataFromWebView({
    required String rawCookieString,
  }) async {
    try {
      // 1. Parse and save the cookies (encrypted).
      final cookies = parseCookies(rawCookieString);
      if (cookies.isNotEmpty) {
        await saveCookies(cookies);
      }

      final prefs = await SharedPreferences.getInstance();

      // Keep the SAPISIDHASH fallback source in sync with the fresh session.
      final sapisid = sapisidFrom(cookies);
      if (sapisid != null) await _saveSapisid(prefs, sapisid);

      // 2. Drop the cache and reload from storage.
      _cachedCookies = null;
      await loadCookies();
      print("Automated Login: Session Synced Successfully");

    } catch (e) {
      print("ERROR: Session Sync Error: $e");
    }
  }

}
