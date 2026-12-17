import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:auvy/core/utils/local_path.dart';

/// Repairs stored file paths after the iOS app container moves.
///
/// iOS changes the container UUID on reinstalls and updates
/// (`/var/mobile/Containers/Data/Application/<UUID>/...`), so absolute paths saved
/// earlier stop resolving even though the files moved with the app. This keeps
/// the part after the UUID and re-bases it on the current container.
class ContainerPathResolver {
  static String? _currentContainerRoot;
  static String? _currentDocumentsDir;
  static String? _currentSupportDir;

  static final RegExp _uuidRe = RegExp(
    r'.*/(?:Containers/Data/Application|Application)/[A-Fa-f0-9-]+/(.*)',
    caseSensitive: false,
  );
  static final RegExp _slashRe = RegExp(r'[\\/]');

  /// Memoised resolutions (bounded) so `AuvyImage.build()` does not repeat
  /// synchronous `existsSync()` + regex scans on every rebuild for old or
  /// missing container paths.
  static const int _maxCacheEntries = 500;
  static const int _missingTtlMs = 15000;
  static final Map<String, String> _resolvedCache = {};
  static final Map<String, int> _missingAt = {};

  static void forgetPath(String path) {
    _resolvedCache.remove(path);
    _missingAt.remove(path);
  }

  static void _clearCache() {
    _resolvedCache.clear();
    _missingAt.clear();
  }

  static void _rememberResolved(String from, String to) {
    if (_resolvedCache.length >= _maxCacheEntries && !_resolvedCache.containsKey(from)) {
      _resolvedCache.clear();
    }
    _missingAt.remove(from);
    _resolvedCache[from] = to;
  }

  static void _rememberMissing(String path, int now) {
    if (_missingAt.length >= _maxCacheEntries && !_missingAt.containsKey(path)) {
      _missingAt.clear();
    }
    _missingAt[path] = now;
  }

  @visibleForTesting
  static void resetForTesting() {
    _currentContainerRoot = null;
    _currentDocumentsDir = null;
    _currentSupportDir = null;
    _clearCache();
  }

  @visibleForTesting
  static bool isCachedForTest(String path) =>
      _resolvedCache.containsKey(path) || _missingAt.containsKey(path);

  /// Sets the directories directly (used by tests).
  static void setDirectories({
    required String documentsDir,
    String? supportDir,
  }) {
    _currentDocumentsDir = documentsDir;
    final docDir = Directory(documentsDir);
    // On iOS: /var/mobile/Containers/Data/Application/<UUID>/Documents
    // Its parent is /var/mobile/Containers/Data/Application/<UUID>
    _currentContainerRoot = docDir.parent.path;
    _currentSupportDir = supportDir;
    _clearCache();
  }

  /// Resolves the directories once, if not already set.
  static Future<void> ensureInitialized() async {
    if (_currentContainerRoot != null) return;
    try {
      final doc = await getApplicationDocumentsDirectory();
      _currentDocumentsDir = doc.path;
      _currentContainerRoot = doc.parent.path;
      if (Platform.isIOS) {
        final supp = await getApplicationSupportDirectory();
        _currentSupportDir = supp.path;
      }
      _clearCache();
    } catch (_) {}
  }

  /// Returns [path] re-based onto the current container when it points at an old
  /// one. Paths that exist, or are not container paths, are returned unchanged.
  static String rebaseIfNeeded(String path) {
    if (path.isEmpty ||
        path.startsWith('http') ||
        path.startsWith('assets/') ||
        isUncOrDevicePath(path)) {
      return path;
    }

    final cached = _resolvedCache[path];
    if (cached != null) return cached;

    final now = DateTime.now().millisecondsSinceEpoch;
    final missedAt = _missingAt[path];
    if (missedAt != null && now - missedAt < _missingTtlMs) {
      return path;
    }

    try {
      if (File(path).existsSync()) {
        _rememberResolved(path, path);
        return path;
      }
    } catch (_) {
      return path;
    }

    final root = _currentContainerRoot;

    // 1. Old sandbox UUID (device, /private/var, or simulator paths).
    if (root != null) {
      final match = _uuidRe.firstMatch(path);

      if (match != null) {
        final rel = match.group(1)!;
        if (!rel.contains('\x00') && !rel.split(_slashRe).contains('..')) {
          final candidate = p.normalize(p.join(root, rel));
          if (p.isWithin(p.normalize(root), candidate)) {
            try {
              if (File(candidate).existsSync()) {
                _rememberResolved(path, candidate);
                return candidate;
              }
            } catch (_) {}
          }
        }
      }
    }

    // 2. Known app folders, matched by name. Both folders live in Application
    //    Support on iOS but used to be in Documents, so check both.
    for (final folder in const ['artwork_overrides', 'audio_cache']) {
      final marker = '/$folder/';
      if (!path.contains(marker)) continue;
      final fileName = path.split(marker).last;
      if (fileName.isEmpty ||
          fileName.contains('\x00') ||
          fileName.split(_slashRe).contains('..')) {
        continue;
      }
      for (final base in [_currentSupportDir, _currentDocumentsDir]) {
        if (base == null) continue;
        final folderRoot = p.normalize(p.join(base, folder));
        final candidate = p.normalize(p.join(folderRoot, fileName));
        if (!p.isWithin(folderRoot, candidate)) continue;
        try {
          if (File(candidate).existsSync()) {
            _rememberResolved(path, candidate);
            return candidate;
          }
        } catch (_) {}
      }
    }

    _rememberMissing(path, now);
    return path;
  }
}
