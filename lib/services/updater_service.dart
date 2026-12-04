import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:auvy/core/utils/safe_network.dart';
import 'package:auvy/logic/session_cookie_manager.dart';
import 'package:http/http.dart' as http;
import 'package:auvy/services/http_pool.dart';
import 'package:auvy/services/listening_policy.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:auvy/presentation/widgets/animated_toast.dart';
import 'package:auvy/services/update_state.dart';
import 'package:auvy/core/backend_config.dart';
import 'package:auvy/services/event_log.dart';
import 'package:url_launcher/url_launcher.dart';

class UpdaterService {
  // The release owner and repo are configured in one place only, on the Worker
  // (its RELEASE_OWNER / RELEASE_REPO), which answers /release/latest.



  /// Update checks go through the Worker rather than api.github.com. The releases
  /// repo is public, but unauthenticated GitHub API calls are limited to 60 an
  /// hour per IP (shared by everyone behind one carrier NAT), while the Worker's
  /// token allows 5,000 and its answer is cached for everybody.
  ///
  /// `/release/latest` returns the same shape as GitHub's API, with each asset's
  /// `browser_download_url` pointing at `/release/asset/{id}`, which redirects to
  /// GitHub's short-lived signed URL. The bytes go straight from GitHub to the
  /// device.
  static String get updateHost => BackendConfig.workerHost;

  /// Security: the only hosts an update may be downloaded from. The download URL
  /// comes from a remote JSON response, so without this check a tampered response
  /// could point the installer at an arbitrary APK (the app holds
  /// REQUEST_INSTALL_PACKAGES). GitHub serves release assets from these hosts and
  /// redirects between them.
  ///
  /// A getter, not a `const` set, because [updateHost] comes from a
  /// `--dart-define` (see BackendConfig) and isn't a compile-time constant.
  static Set<String> get _releaseHosts => {
        'github.com',
        'api.github.com',
        'objects.githubusercontent.com',
        'release-assets.githubusercontent.com',
        'codeload.github.com',
        // The Worker's asset route, which redirects to one of the GitHub hosts above.
        // Taken from the same config as [updateHost], so a fork's build trusts its own
        // Worker rather than upstream's.
        updateHost,
      };

  static const MethodChannel _apkCheck = MethodChannel('com.auvy.app/updater');

  /// Null when the downloaded APK at [path] is this app, signed with the
  /// installed app's own key (asked of Android, see MainActivity.apkProblem);
  /// otherwise why it must not be installed. Android only refuses a different
  /// key for the same package, so an APK of another app would otherwise install
  /// under Auvy's "install unknown apps" permission. A check that can't run
  /// refuses: nothing is installed unverified.
  static Future<String?> apkProblem(String path) async {
    try {
      return await _apkCheck.invokeMethod<String>('checkApk', {'path': path});
    } catch (_) {
      return 'it could not be checked';
    }
  }

  /// True only for an https URL on a GitHub release host, and on github.com's
  /// own hosts only under this app's repository ([BackendConfig.releaseRepo]):
  /// any repository's releases are on the same hosts. GitHub's storage hosts
  /// serve signed, numbered paths that name no repository; what reaches the
  /// installer is checked for this app's package and signing key as well.
  static bool isTrustedReleaseUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.scheme != 'https') return false;
    // Reject credential smuggling (`https://user@host/...`) and non-443 ports.
    if (uri.userInfo.isNotEmpty) return false;
    if (uri.hasPort && uri.port != 443) return false;
    final host = uri.host.toLowerCase();
    if (!_releaseHosts.any((h) => host == h || host.endsWith('.$h'))) return false;
    // Reject raw or percent-encoded dot-segments and backslashes so a path
    // like `/AKDontMiss/Auvy/%2e%2e/other/repo/...` cannot escape the repo prefix.
    final rawLower = url.toLowerCase();
    if (rawLower.contains('%2e') || rawLower.contains('%5c') || uri.path.contains(r'\')) {
      return false;
    }
    if (uri.pathSegments.any((seg) => seg == '..' || seg == '.')) return false;
    final repo = '/${BackendConfig.releaseRepo.toLowerCase()}/';
    final path = uri.path.toLowerCase();
    if (host == 'api.github.com') return path.startsWith('/repos$repo');
    if (host == 'github.com' || host.endsWith('.github.com')) return path.startsWith(repo);
    return true;
  }

  /// A trusted host and actually an APK: the bar for anything handed to the
  /// installer. A trusted host alone isn't enough, because the fallback
  /// `html_url` is on github.com too but is a web page.
  static bool isApkDownloadUrl(String url) {
    if (!isTrustedReleaseUrl(url)) return false;
    // Path only — the signed GitHub URL carries a long query string, and the
    // Worker's asset route keeps the filename as the last path segment for
    // exactly this check.
    return Uri.parse(url).path.toLowerCase().endsWith('.apk');
  }

  /// A trusted host and a sideload source: the iOS counterpart of
  /// [isApkDownloadUrl].
  ///
  /// iOS can't hand a package to an installer, so iOS builds update through a
  /// sideload source: SideStore and AltStore read a small JSON file listing the
  /// app's versions and download URLs. The user adds the source once, and later
  /// releases appear there as updates, signed on-device with their own free Apple
  /// ID.
  ///
  /// The source is published as a release asset named `source.json` next to the
  /// `.apk`, so no extra config or Worker route is needed. A release without it
  /// degrades to "update available, here are the notes".
  ///
  /// Updates can't be silent: iOS always asks the user to confirm an install.
  static bool isSideloadSourceUrl(String url) {
    if (!isTrustedReleaseUrl(url)) return false;
    // Path only, for the same reason as the APK check: a signed asset URL
    // carries a long query string.
    return Uri.parse(url).path.toLowerCase().endsWith('source.json');
  }

  /// A trusted host and the Mac's disk image (`Auvy-<version>-mac.dmg`, made by
  /// tool/release_macos.sh).
  ///
  /// The Mac app never downloads or replaces itself: the image is opened in the
  /// browser, so it arrives quarantined and macOS checks its signature when the
  /// person opens it, as it does any download. An update cannot skip that.
  static bool isMacDiskImageUrl(String url) {
    if (!isTrustedReleaseUrl(url)) return false;
    return Uri.parse(url).path.toLowerCase().endsWith('-mac.dmg');
  }

  /// The asset this PLATFORM can actually act on.
  static bool isInstallableAssetUrl(String url) => Platform.isIOS
      ? isSideloadSourceUrl(url)
      : Platform.isMacOS
          ? isMacDiskImageUrl(url)
          : isApkDownloadUrl(url);

  /// Hands a sideload source to SideStore, then AltStore, then the browser.
  /// `canLaunchUrl` on a custom scheme is false when that app isn't installed, so
  /// this falls back to opening the source over https, which at least shows what
  /// to add. Returns what actually happened so the caller can report it truthfully.
  /// Hands the verified APK inside `cache/updates/` to Android's package
  /// installer through Auvy's own scoped FileProvider (replacing `open_filex`,
  /// which merged a `<root-path>` FileProvider and media permissions).
  /// Returns null on success or a human-readable error message.
  static Future<String?> installApk(String path) async {
    try {
      return await _apkCheck.invokeMethod<String>('installApk', {'path': path});
    } catch (e) {
      return e.runtimeType.toString();
    }
  }

  /// Maximum allowed update metadata JSON (1 MB) and APK binary (250 MB).
  static const int _maxReleaseMetaBytes = 1024 * 1024;
  static const int _maxApkBytes = 250 * 1024 * 1024;

  static Future<String> openSideloadSource(String sourceUrl) async {
    if (!isSideloadSourceUrl(sourceUrl)) return 'refused';
    for (final scheme in const ['sidestore', 'altstore']) {
      // ENCODED: a signed asset URL carries its own `?` and `&`, which would
      // otherwise end SideStore's `url` parameter at the first one.
      final deep = Uri.parse(
          '$scheme://source?url=${Uri.encodeComponent(sourceUrl)}');
      try {
        if (await canLaunchUrl(deep)) {
          final ok = await launchUrl(deep, mode: LaunchMode.externalApplication);
          if (ok) {
            logEvent('update: handed the source to $scheme');
            return scheme;
          }
        }
      } catch (_) {
        // Try the next one — a refusing scheme handler is not a failure yet.
      }
    }
    try {
      final ok = await launchUrl(Uri.parse(sourceUrl),
          mode: LaunchMode.externalApplication);
      logEvent('update: no sideload app installed — '
          '${ok ? "opened the source in a browser" : "could not open the source"}');
      return ok ? 'browser' : 'failed';
    } catch (e) {
      logEvent('update: could not open the sideload source (${e.runtimeType})');
      return 'failed';
    }
  }

  /// [manualCheck]: user tapped "Check for Updates" in Settings — shows status
  /// toasts and, if an update exists, the full update dialog.
  /// [reminderMode]: silent background check (gated by the Settings toggle) —
  /// shows a DISMISSIBLE banner if an update exists, never a blocking popup.
  static Future<void> checkForUpdates(BuildContext context, Color themeColor,
      {bool manualCheck = false, bool reminderMode = false}) async {
    // Android installs an `.apk` asset through the system installer; iOS opens the
    // release's `source.json` in SideStore/AltStore (see [isSideloadSourceUrl]);
    // the Mac opens its `.dmg` in the browser (see [isMacDiskImageUrl]).
    // Other platforms have no update path.
    if (!Platform.isAndroid && !Platform.isIOS && !Platform.isMacOS) {
      if (manualCheck) {
        AnimatedToast.show(context,
            text: "In-app updates are not available on this platform",
            icon: Icons.info_outline,
            color: themeColor);
      }
      return;
    }
    if (ListeningPolicy.offlineMode) {
      if (manualCheck && context.mounted) {
        AnimatedToast.show(context,
            text: "You're in Offline Mode — turn it off to check for updates",
            icon: Icons.wifi_off_rounded,
            color: themeColor);
      }
      return;
    }
    if (manualCheck) {
      AnimatedToast.show(context, text: "Checking for updates...", icon: Icons.sync, color: themeColor);
    }

    try {
      // A manual check bypasses the edge cache. The Worker caches this response so a
      // launch stampede costs one GitHub call, which is right for the automatic check
      // but wrong for the button, which people tap because they expect something new.
      // The Worker rate-limits the bypass, so repeated taps can't hammer GitHub.
      final req = http.Request(
        'GET',
        Uri.parse('https://$updateHost/release/latest'
            '${manualCheck ? '?fresh=1' : ''}'),
      )
        ..followRedirects = false
        ..headers['User-Agent'] = 'Auvy-App';
      final streamed = await HttpPool()
          .getClient()
          .send(req)
          .timeout(const Duration(seconds: 10));

      if (streamed.statusCode == 200) {
        final rawBytes = await readStreamedBytesBounded(streamed, maxBytes: _maxReleaseMetaBytes);
        if (rawBytes == null) {
          if (manualCheck && context.mounted) {
            AnimatedToast.show(context, text: "Update metadata response too large.", icon: Icons.error_outline, color: Colors.red);
          }
          return;
        }
        final data = jsonDecode(utf8.decode(rawBytes, allowMalformed: true));

        final tagName = data['tag_name'] as String?;
        if (tagName == null) {
          if (manualCheck && context.mounted) {
            AnimatedToast.show(context, text: "No releases found on GitHub yet.", icon: Icons.info_outline, color: Colors.orange);
          }
          return;
        }

        // An anchored replaceFirst, so only a leading 'v' is removed (`v1.2.3-preview`
        // must not become `1.2.3-preiew`).
        final latestVersion = tagName.trim().replaceFirst(RegExp(r'^[vV]'), '');
        final changelog = data['body'] ?? "Minor bug fixes and improvements.";

        String releaseUrl = data['html_url'] ?? '';
        final assets = data['assets'] as List? ?? [];
        // The asset name looked for here and the one the validator accepts come from
        // the same place, so they can't drift apart.
        final wantedSuffix = Platform.isIOS
            ? 'source.json'
            : Platform.isMacOS
                ? '-mac.dmg'
                : '.apk';
        for (final asset in assets) {
          final name = (asset['name'] as String? ?? '').toLowerCase();
          if (!name.endsWith(wantedSuffix)) continue;
          final candidate = asset['browser_download_url'] as String? ?? '';
          // Only accept an asset URL that really points at GitHub (see
          // [isTrustedReleaseUrl]); anything else falls back to opening the release page.
          // `continue`, not `break`, so one bad URL doesn't hide a good asset later in the
          // list.
          if (isInstallableAssetUrl(candidate)) {
            releaseUrl = candidate;
            break;
          }
        }
        // Not isTrustedReleaseUrl: html_url passes that and is a web page.
        if (!isInstallableAssetUrl(releaseUrl)) releaseUrl = '';

        final packageInfo = await PackageInfo.fromPlatform();
        //`packageInfo.version` is the version NAME only ("1.2.3"); the build
        // number lives separately in `buildNumber`. Recomposing them is required
        // for the build-number tiebreaker in [_isNewerVersion] — without it the
        // local build always read as 0, so ANY remote tag carrying a `+build`
        // would have looked newer and prompted forever.
        final currentVersion = packageInfo.buildNumber.isEmpty
            ? packageInfo.version
            : '${packageInfo.version}+${packageInfo.buildNumber}';

        // Record the check regardless of outcome — Settings shows "Checked N
        // minutes ago" from this, and it must be truthful even when there's
        // nothing new.
        await UpdateState.markChecked();
        await UpdateState.setLastSeenTag(latestVersion);

        if (_isNewerVersion(currentVersion, latestVersion)) {
          if (!context.mounted) return;
          // Reminder mode: a non-blocking banner, NOT a popup.
          if (reminderMode) {
            // Announce a given release only once (skipped versions too), so the banner
            // doesn't nag on every launch.
            if (!await UpdateState.shouldAnnounce(latestVersion)) return;
            await UpdateState.setLastNotifiedTag(latestVersion);
            if (!context.mounted) return;
            _showUpdateBanner(context, currentVersion, latestVersion, releaseUrl, changelog, themeColor);
            return;
          }
          if (manualCheck) {
            AnimatedToast.show(context, text: "Update found!", icon: Icons.download_rounded, color: themeColor);
          }
          _showUpdateDialog(context, currentVersion, latestVersion, releaseUrl, changelog, themeColor);
        } else {
          if (!context.mounted) return;
          if (manualCheck) {
            AnimatedToast.show(context, text: "You are already on the latest version.", icon: Icons.check_circle, color: Colors.green);
          }
        }
      } else if (streamed.statusCode == 404) {
        await streamed.stream.drain<void>().catchError((_) {});
        // The releases repo is public, so a 404 here means no release has been
        // published yet.
        if (manualCheck && context.mounted) {
          AnimatedToast.show(context,
              text: "No releases published yet.",
              icon: Icons.inbox_rounded,
              color: Colors.orange);
        }
      } else if (streamed.statusCode == 403 || streamed.statusCode == 429) {
        await streamed.stream.drain<void>().catchError((_) {});
        // Do NOT auto-retry: the previous `await delay(5s); return checkForUpdates(...)`
        // self-recursed forever while the page was open, hammering GitHub's
        // unauthenticated API (60 req/hr) and keeping it rate-limited. Just
        // inform the user; they can tap check again later.
        if (manualCheck && context.mounted) {
          AnimatedToast.show(context, text: "Rate limited. Try again in a few minutes.", icon: Icons.timer_outlined, color: Colors.orange);
        }
      } else {
        await streamed.stream.drain<void>().catchError((_) {});
        if (!context.mounted) return;
        if (manualCheck) {
          AnimatedToast.show(context, text: "Could not fetch updates (HTTP ${streamed.statusCode}).", icon: Icons.error_outline, color: Colors.red);
        }
      }
    } catch (e) {
      print("Update check failed: $e");
      if (!context.mounted) return;
      if (manualCheck) {
        AnimatedToast.show(context, text: "Network error. Could not check for updates.", icon: Icons.wifi_off, color: Colors.red);
      }
    }
  }

  /// Numeric-prefix version compare (modelled on HYDRV's
  /// `ReleaseVersionComparator`). Each segment contributes its leading digits and
  /// anything else is ignored, so tags like `1.2.4-beta`, `v1.2.4+2040` or
  /// `1.2.4 (hotfix)` still compare correctly instead of reporting no update.
  /// Whether [latest] is a newer version than [current] (see [_isNewerVersion]).
  static bool isNewerThan(String current, String latest) =>
      _isNewerVersion(current, latest);

  static bool _isNewerVersion(String current, String latest) {
    final c = _versionParts(current);
    final l = _versionParts(latest);
    if (l.isEmpty) return false; // unparseable remote tag → never prompt

    for (var i = 0; i < 3; i++) {
      final cv = i < c.length ? c[i] : 0;
      final lv = i < l.length ? l[i] : 0;
      if (lv > cv) return true;
      if (lv < cv) return false;
    }

    // Same version name: use the build number as a tiebreaker. Only when the three
    // numeric segments tie, so 1.2.3+2033 never outranks 1.2.4+9, but a build-only
    // release (1.2.3+2034 over 1.2.3+2033) is still detected.
    final cb = _buildNumber(current);
    final lb = _buildNumber(latest);
    return lb > cb;
  }

  /// Digits after `+` in a version string, or 0 when absent/non-numeric.
  static int _buildNumber(String raw) {
    final plus = raw.indexOf('+');
    if (plus < 0 || plus == raw.length - 1) return 0;
    final digits = RegExp(r'^\d+').firstMatch(raw.substring(plus + 1).trim());
    return digits == null ? 0 : int.parse(digits.group(0)!);
  }

  /// `"v1.2.4-beta+2040"` → `[1, 2, 4]`. Build metadata after `+` is dropped:
  /// it is not part of precedence, and comparing it would make 1.2.3+2033 look
  /// newer than 1.2.4+9.
  static List<int> _versionParts(String raw) {
    final trimmed = raw.trim().replaceFirst(RegExp(r'^[vV]'), '').split('+').first;
    final parts = <int>[];
    for (final seg in trimmed.split('.')) {
      final digits = RegExp(r'^\d+').firstMatch(seg.trim())?.group(0);
      if (digits == null) break; // stop at the first non-numeric segment
      parts.add(int.parse(digits));
    }
    return parts;
  }

  // Release-notes cleanup
  // GitHub release bodies are written in Markdown; showing them raw filled the
  // notes box with literal ##, **, and - noise. Convert to structured lines:
  // headers become section labels, list items become bullet rows, and inline
  // markers (bold/italic/code/links/images) are stripped to plain text.

  static List<UpdateNoteLine> parseReleaseNotes(String raw) {
    final lines =
        raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
    final out = <UpdateNoteLine>[];
    for (final line in lines) {
      final t = line.trim();
      if (t.isEmpty) continue;
      // Separators / HTML comments are pure noise.
      if (t == '---' || t == '***' || t == '___' || t.startsWith('<!--')) continue;

      final header = RegExp(r'^#{1,6}\s+(.*)$').firstMatch(t);
      if (header != null) {
        final text = _stripInline(header.group(1)!);
        if (text.isNotEmpty) out.add(UpdateNoteLine(text, isHeader: true));
        continue;
      }
      final bullet = RegExp(r'^[-*+]\s+(.*)$').firstMatch(t);
      if (bullet != null) {
        final text = _stripInline(bullet.group(1)!);
        if (text.isNotEmpty) out.add(UpdateNoteLine(text, isBullet: true));
        continue;
      }
      final numbered = RegExp(r'^\d+[.)]\s+(.*)$').firstMatch(t);
      if (numbered != null) {
        final text = _stripInline(numbered.group(1)!);
        if (text.isNotEmpty) out.add(UpdateNoteLine(text, isBullet: true));
        continue;
      }
      final text = _stripInline(t);
      if (text.isNotEmpty) out.add(UpdateNoteLine(text));
    }
    return out;
  }

  static String _stripInline(String s) {
    var t = s;
    // Images → their alt text; links → their label.
    t = t.replaceAllMapped(RegExp(r'!\[([^\]]*)\]\([^)]*\)'), (m) => m.group(1) ?? '');
    t = t.replaceAllMapped(RegExp(r'\[([^\]]+)\]\([^)]*\)'), (m) => m.group(1)!);
    // Bold / italic / strikethrough / inline code markers.
    t = t.replaceAll(RegExp(r'\*\*|__|~~'), '');
    t = t.replaceAllMapped(RegExp(r'(?<![\w*_])[*_]([^*_]+)[*_](?![\w*_])'), (m) => m.group(1)!);
    t = t.replaceAll('`', '');
    return t.trim();
  }

  /// Non-blocking, dismissible "update available" reminder (the toggleable
  /// notification-style nudge) — shown at the top instead of a popup. Tapping
  /// "VIEW" opens the full update dialog; "DISMISS" just hides it.
  static void _showUpdateBanner(BuildContext context, String currentVersion,
      String newVersion, String url, String changelog, Color themeColor) {
    final messenger = ScaffoldMessenger.of(context);
    messenger.clearMaterialBanners();
    Widget pill(String label, VoidCallback onTap,
        {bool filled = false, Color? textColor}) {
      return GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: filled ? themeColor : Colors.white.withOpacity(0.06),
            borderRadius: BorderRadius.circular(20),
            border:
                filled ? null : Border.all(color: Colors.white.withOpacity(0.10)),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: filled ? Colors.black : (textColor ?? Colors.white70),
              fontSize: 12.5,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.2,
            ),
          ),
        ),
      );
    }

    messenger.showMaterialBanner(
      MaterialBanner(
        // The stock MaterialBanner is reduced to a transparent shell and the
        // announcement is drawn as Auvy's own rounded card below, matching the rest of the
        // app. `actions` can't be empty, so it gets a zero-size child and the real
        // buttons live inside the card.
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        shadowColor: Colors.transparent,
        dividerColor: Colors.transparent,
        elevation: 0,
        padding: EdgeInsets.zero,
        content: Container(
          margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          padding: const EdgeInsets.fromLTRB(14, 13, 14, 13),
          decoration: BoxDecoration(
            color: const Color(0xFF17171C),
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: Colors.white.withOpacity(0.08)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withOpacity(0.55),
                blurRadius: 30,
                offset: const Offset(0, 12),
              ),
              // The same accent bloom the full update dialog carries, so the
              // nudge and the dialog it opens read as one thing.
              BoxShadow(
                color: themeColor.withOpacity(0.10),
                blurRadius: 30,
                spreadRadius: -10,
                offset: const Offset(0, -8),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: themeColor.withOpacity(0.14),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: themeColor.withOpacity(0.25)),
                    ),
                    child: Icon(Icons.system_update_rounded,
                        color: themeColor, size: 20),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Update available',
                          style: TextStyle(
                              color: Colors.white,
                              fontSize: 14.5,
                              fontWeight: FontWeight.w800),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Version $newVersion — you have $currentVersion',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: Colors.white.withOpacity(0.72),
                              fontSize: 12,
                              fontWeight: FontWeight.w600),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 13),
              Row(
                children: [
                  // SKIP is stronger than dismiss: it records the tag so this
                  // release is never announced again. Without it the only way to
                  // silence a version you don't want was to turn update checks
                  // off entirely.
                  pill('Skip', () {
                    messenger.hideCurrentMaterialBanner();
                    UpdateState.setSkippedTag(newVersion);
                  }, textColor: Colors.white38),
                  const SizedBox(width: 8),
                  pill('Later', () => messenger.hideCurrentMaterialBanner()),
                  const Spacer(),
                  pill('What changed', () {
                    messenger.hideCurrentMaterialBanner();
                    _showUpdateDialog(context, currentVersion, newVersion, url,
                        changelog, themeColor);
                  }, filled: true),
                ],
              ),
            ],
          ),
        ),
        actions: const [SizedBox.shrink()],
      ),
    );
  }
  static void _showUpdateDialog(BuildContext context, String currentVersion,
      String newVersion, String url, String changelog, Color themeColor) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _UpdateDialog(
        currentVersion: currentVersion,
        newVersion: newVersion,
        downloadUrl: url,
        changelog: changelog,
        themeColor: themeColor,
      ),
    );
  }
}

/// One cleaned-up line of release notes (see UpdaterService.parseReleaseNotes).
class UpdateNoteLine {
  final String text;
  final bool isHeader;
  final bool isBullet;
  const UpdateNoteLine(this.text, {this.isHeader = false, this.isBullet = false});
}

class _UpdateDialog extends StatefulWidget {
  final String currentVersion, newVersion, downloadUrl, changelog;
  final Color themeColor;
  const _UpdateDialog({
    required this.currentVersion,
    required this.newVersion,
    required this.downloadUrl,
    required this.changelog,
    required this.themeColor,
  });
  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  double _progress = 0;
  bool _isDownloading = false;

  /// Waiting for the first bytes: Auvy's server checks the account and hands
  /// over GitHub's link, then GitHub starts sending. Shown as "Connecting…" with
  /// a moving bar, because "Downloading… 0%" there looked frozen.
  bool _connecting = false;
  int _received = 0;

  /// The file's size, or 0 when the server didn't say (megabytes are shown then).
  int _total = 0;

  /// How long the transfer may go without a byte before it counts as stalled.
  /// The response's own timeout covers only the wait for its headers.
  static const _kStallAfter = Duration(seconds: 30);
  bool _isDone = false;
  String? _apkPath;
  http.Client? _client;
  bool _cancelled = false;

  /// Abort an in-progress download (the user pressed Cancel — NOT the back
  /// button). Closes the connection and resets to the pre-download state.
  void _cancelDownload() {
    _cancelled = true;
    try { _client?.close(); } catch (_) {}
    if (mounted) setState(() { _isDownloading = false; _connecting = false; _progress = 0; });
  }

  @override
  void dispose() {
    _cancelled = true;
    try { _client?.close(); } catch (_) {}
    super.dispose();
  }

  Future<void> _startDownload() async {
    // The Mac hands the disk image to the browser (see isMacDiskImageUrl).
    if (Platform.isMacOS) {
      final ok = UpdaterService.isMacDiskImageUrl(widget.downloadUrl) &&
          await launchUrl(Uri.parse(widget.downloadUrl),
                  mode: LaunchMode.externalApplication)
              .catchError((_) => false);
      if (!mounted) return;
      Navigator.of(context).pop();
      AnimatedToast.show(context,
          text: ok
              ? 'Downloading in your browser. Open it and drag Auvy into Applications'
              : "Couldn't open the update download",
          icon: ok ? Icons.open_in_new_rounded : Icons.error_outline,
          color: ok ? widget.themeColor : Colors.orange);
      return;
    }
    // iOS downloads nothing here: only SideStore/AltStore can install the app, from
    // a source, so iOS hands over the source and the Android download/verify/install
    // code below is skipped.
    if (Platform.isIOS) {
      final result =
          await UpdaterService.openSideloadSource(widget.downloadUrl);
      if (!mounted) return;
      Navigator.of(context).pop();
      switch (result) {
        case 'sidestore':
        case 'altstore':
          AnimatedToast.show(context,
              text: 'Opened in $result — tap Update there',
              icon: Icons.open_in_new_rounded,
              color: widget.themeColor);
        case 'browser':
          // Report what actually happened (opened in SideStore, AltStore or the browser).
          AnimatedToast.show(context,
              text: 'SideStore not found — opened the source in your browser',
              icon: Icons.info_outline,
              color: Colors.orange);
        default:
          AnimatedToast.show(context,
              text: "Couldn't open the update source",
              icon: Icons.error_outline,
              color: Colors.orange);
      }
      return;
    }

    _cancelled = false;
    // SECURITY: never hand the installer a URL that isn't a GitHub release
    // asset. The URL came from a network response, and this app can install
    // packages, so it is checked again here, at the point of use.
    if (!UpdaterService.isApkDownloadUrl(widget.downloadUrl)) {
      AnimatedToast.show(context,
          text: 'This update link is not a verified Auvy release.',
          icon: Icons.gpp_bad_rounded,
          color: Colors.red);
      return;
    }
    setState(() {
      _isDownloading = true;
      _connecting = true;
      _progress = 0;
      _received = 0;
      _total = 0;
    });
    // Each step's timing goes to the activity log, so a slow update shows where
    // the time went. Hosts only: the signed GitHub link carries a token.
    final watch = Stopwatch()..start();
    try {
      // The app's private cache. External app storage (/sdcard/Android/data) was
      // writable by other apps before Android 10, so one could swap the file
      // between the download and the install tap.
      final dir = await getTemporaryDirectory();
      final updatesDir = Directory('${dir.path}/updates');
      if (!await updatesDir.exists()) {
        await updatesDir.create(recursive: true);
      }
      final path = '${updatesDir.path}/auvy_update.apk';
      // Never install over a leftover from a failed/cancelled run.
      try {
        final stale = File(path);
        if (await stale.exists()) await stale.delete();
      } catch (_) {}

      // Close the previous client before creating another, so pressing Retry after a
      // failed download doesn't leak its connection.
      try { _client?.close(); } catch (_) {}
      final client = http.Client();
      _client = client;

      // Every redirect hop is checked, not just the first. Redirects are followed by
      // hand and each Location goes through the same allowlist (the Worker's asset
      // route redirects to GitHub's storage host), so a bad hop can't lead the
      // installer to a foreign host.
      http.StreamedResponse response;
      var url = widget.downloadUrl;
      var hops = 0;
      while (true) {
        final request = http.Request('GET', Uri.parse(url))
          ..followRedirects = false;
        // Identify the app only to Auvy's own Worker: the asset route requires an
        // approved account. The cookie goes in a header, only on the first hop; the next
        // hop is a signed GitHub URL on a different host, and sending a YouTube
        // credential there would be a leak.
        if (Uri.parse(url).host == UpdaterService.updateHost) {
          final cookie = await SessionCookieManager().getCookieHeader();
          if (cookie != null && cookie.isNotEmpty) {
            request.headers['X-Auvy-Cookie'] = cookie;
          }
        }
        response = await client.send(request).timeout(
          const Duration(minutes: 2),
          onTimeout: () =>
              throw Exception('Download timed out. Check your connection.'),
        );
        final host = Uri.parse(url).host;
        logEvent("update: ${host == UpdaterService.updateHost ? "Auvy's server" : host} "
            'answered ${response.statusCode} after ${watch.elapsedMilliseconds} ms');
        if (response.statusCode < 300 || response.statusCode >= 400) break;
        // Drain the redirect's (empty) body, or the socket stays open for the
        // whole download — five leaked connections per update otherwise.
        try {
          await response.stream.drain();
        } catch (_) {}
        final next = response.headers['location'];
        if (next == null || next.isEmpty) {
          throw Exception('Update server returned a redirect with no target.');
        }
        // Relative Locations are legal; resolve before validating, or a relative
        // hop would fail the host check for the wrong reason.
        final resolved = Uri.parse(url).resolve(next).toString();
        if (!UpdaterService.isTrustedReleaseUrl(resolved)) {
          throw Exception('Update redirected to an untrusted host.');
        }
        if (++hops > 5) throw Exception('Too many update redirects.');
        url = resolved;
      }
      if (response.statusCode != 200) {
        throw Exception('Download failed (HTTP ${response.statusCode}).');
      }

      final total = response.contentLength ?? 0;
      if (total > UpdaterService._maxApkBytes) {
        throw Exception('Update package exceeds maximum allowed size.');
      }
      int received = 0;
      // Redrawn when the shown figure changes (a percent, or a megabyte when the
      // size is unknown), not on every network chunk.
      int shown = -1;
      final file = File(path);
      final sink = file.openWrite();

      try {
        final bytes = response.stream.timeout(_kStallAfter, onTimeout: (events) {
          events.addError(Exception(
              'The download stopped. Check your connection and try again.'));
        });
        await for (final chunk in bytes) {
          if (_cancelled) return; // user cancelled
          if (received == 0) {
            logEvent('update: first bytes after ${watch.elapsedMilliseconds} ms '
                '(${total > 0 ? '${(total / 1048576).toStringAsFixed(1)} MB' : 'size not given'})');
          }
          received += chunk.length;
          if (received > UpdaterService._maxApkBytes) {
            throw Exception('Update package exceeds maximum allowed size.');
          }
          sink.add(chunk);
          final figure = total > 0 ? received * 100 ~/ total : received >> 20;
          if (figure != shown && mounted) {
            shown = figure;
            setState(() {
              _connecting = false;
              _received = received;
              _total = total;
              if (total > 0) _progress = received / total;
            });
          }
        }
      } finally {
        await sink.close();
      }
      if (_cancelled) {
        try { if (await file.exists()) await file.delete(); } catch (_) {}
        return;
      }

      final fileSize = await file.length();
      if (fileSize < 1024 * 100) {
        throw Exception('Downloaded file appears corrupt (${fileSize}B)');
      }
      // Verify it really is an APK before offering to install it. An APK is a
      // ZIP, so it must start with the local-file-header magic "PK\x03\x04";
      // an HTML error page or a redirect body never will. (Android itself then
      // refuses any APK not signed with the installed app's key, which is the
      // real barrier — this just stops a pointless installer prompt on junk.)
      final head = await file.openRead(0, 4).first;
      final isZip = head.length >= 4 &&
          head[0] == 0x50 && head[1] == 0x4B && head[2] == 0x03 && head[3] == 0x04;
      if (!isZip) {
        try { await file.delete(); } catch (_) {}
        throw Exception('That download is not a valid APK');
      }

      logEvent('update: downloaded ${(fileSize / 1048576).toStringAsFixed(1)} MB '
          'in ${(watch.elapsedMilliseconds / 1000).toStringAsFixed(1)} s');
      if (mounted) setState(() { _isDone = true; _apkPath = path; });
    } catch (e) {
      if (_cancelled) return;
      print('WARN: update download failed after ${watch.elapsedMilliseconds} ms (${e.runtimeType})');
      if (mounted) {
        setState(() { _isDownloading = false; _connecting = false; _progress = 0; });
        AnimatedToast.show(
          context,
          text: 'Download failed: ${e.toString().replaceAll('Exception: ', '')}',
          icon: Icons.error,
          color: Colors.red
        );
      }
    } finally {
      // Every exit (success, error, or cancel) closes the client.
      try { _client?.close(); } catch (_) {}
      _client = null;
    }
  }

  Widget _buildNotes() {
    final notes = UpdaterService.parseReleaseNotes(
        widget.changelog.isEmpty ? 'Performance improvements and bug fixes.' : widget.changelog);
    if (notes.isEmpty) {
      return const Text('Performance improvements and bug fixes.',
          style: TextStyle(color: Colors.white70, fontSize: 13.5, height: 1.5));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final n in notes)
          if (n.isHeader)
            Padding(
              padding: const EdgeInsets.only(top: 12, bottom: 6),
              child: Text(
                n.text.toUpperCase(),
                style: TextStyle(
                    color: widget.themeColor,
                    fontSize: 11,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 1.6),
              ),
            )
          else if (n.isBullet)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Container(
                      width: 5,
                      height: 5,
                      decoration: BoxDecoration(
                          color: widget.themeColor.withOpacity(0.8),
                          shape: BoxShape.circle),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(n.text,
                        style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 13.5,
                            height: 1.45,
                            fontWeight: FontWeight.w500)),
                  ),
                ],
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Text(n.text,
                  style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 13.5,
                      height: 1.45,
                      fontWeight: FontWeight.w500)),
            ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final tc = widget.themeColor;
    // Block the phone's back button — the dialog can only be dismissed via its
    // own LATER / Cancel buttons (so a download isn't accidentally abandoned).
    return PopScope(
      canPop: false,
      child: Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 22, vertical: 24),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.8,
          ),
          child: Container(
            padding: const EdgeInsets.fromLTRB(24, 26, 24, 22),
            decoration: BoxDecoration(
              color: const Color(0xFF17171C),
              borderRadius: BorderRadius.circular(28),
              border: Border.all(color: Colors.white.withOpacity(0.07), width: 1),
              boxShadow: [
                BoxShadow(
                    color: Colors.black.withOpacity(0.7),
                    blurRadius: 60,
                    spreadRadius: 10,
                    offset: const Offset(0, 18)),
                BoxShadow(
                    color: tc.withOpacity(0.10),
                    blurRadius: 40,
                    spreadRadius: -8,
                    offset: const Offset(0, -14)),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Header
                Row(
                  children: [
                    Container(
                      width: 52,
                      height: 52,
                      decoration: BoxDecoration(
                        color: tc.withOpacity(0.14),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: tc.withOpacity(0.25)),
                      ),
                      child: Icon(Icons.system_update_rounded, color: tc, size: 26),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('Update available',
                              style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 20,
                                  fontWeight: FontWeight.w900,
                                  letterSpacing: -0.4)),
                          const SizedBox(height: 6),
                          // Version transition pill: v1.1.2 → v1.1.3
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(
                              color: Colors.white.withOpacity(0.05),
                              borderRadius: BorderRadius.circular(9),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text('v${widget.currentVersion}',
                                    style: const TextStyle(
                                        color: Colors.white60,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700)),
                                const Padding(
                                  padding: EdgeInsets.symmetric(horizontal: 6),
                                  child: Icon(Icons.arrow_forward_rounded,
                                      color: Colors.white38, size: 12),
                                ),
                                Text('v${widget.newVersion}',
                                    style: TextStyle(
                                        color: tc,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w900)),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 22),

                // What's new
                Text("WHAT'S NEW",
                    style: TextStyle(
                        color: Colors.white.withOpacity(0.66),
                        fontSize: 10.5,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1.8)),
                const SizedBox(height: 10),
                Flexible(
                  child: Container(
                    width: double.infinity,
                    constraints: const BoxConstraints(minHeight: 120),
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                    decoration: BoxDecoration(
                      color: Colors.black.withOpacity(0.3),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: Colors.white.withOpacity(0.05)),
                    ),
                    child: SingleChildScrollView(
                      physics: const BouncingScrollPhysics(),
                      child: _buildNotes(),
                    ),
                  ),
                ),
                const SizedBox(height: 20),

                // Progress / actions
                if (_isDownloading && !_isDone) ...[
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(_connecting ? 'Connecting…' : 'Downloading…',
                          style: TextStyle(
                              color: tc, fontWeight: FontWeight.w800, fontSize: 13.5)),
                      Text(
                          _connecting
                              ? ''
                              : _total > 0
                                  ? '${(_progress * 100).toStringAsFixed(0)}%'
                                  : '${(_received / 1048576).toStringAsFixed(1)} MB',
                          style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w900,
                              fontSize: 13.5)),
                    ],
                  ),
                  const SizedBox(height: 10),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: LinearProgressIndicator(
                      // Moving, not empty, until there is a share to show.
                      value: _connecting || _total <= 0 ? null : _progress,
                      minHeight: 7,
                      backgroundColor: Colors.black45,
                      valueColor: AlwaysStoppedAnimation(tc),
                    ),
                  ),
                  const SizedBox(height: 14),
                  // Cancel the in-progress download (aborts the connection) — the
                  // only way out mid-download since the back button is blocked.
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: TextButton(
                      style: TextButton.styleFrom(
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(24),
                          side: BorderSide(color: Colors.white.withOpacity(0.1)),
                        ),
                      ),
                      onPressed: () { _cancelDownload(); Navigator.pop(context); },
                      child: const Text('Cancel',
                          style: TextStyle(
                              color: Colors.white54,
                              fontWeight: FontWeight.w800,
                              fontSize: 14)),
                    ),
                  ),
                ] else ...[
                  if (_isDone)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 14),
                      child: Row(children: [
                        Icon(Icons.check_circle_rounded, color: tc, size: 18),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text('Downloaded — ready to install.',
                              style: TextStyle(
                                  color: tc,
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700)),
                        ),
                      ]),
                    ),
                  Row(children: [
                    if (!_isDone) ...[
                      Expanded(
                        child: SizedBox(
                          height: 52,
                          child: TextButton(
                            style: TextButton.styleFrom(
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(26),
                                side: BorderSide(color: Colors.white.withOpacity(0.1)),
                              ),
                            ),
                            onPressed: () => Navigator.pop(context),
                            child: const Text('Later',
                                style: TextStyle(
                                    color: Colors.white54,
                                    fontWeight: FontWeight.w800,
                                    fontSize: 14)),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                    ],
                    Expanded(
                      flex: 2,
                      child: SizedBox(
                        height: 52,
                        child: ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: tc,
                            foregroundColor: Colors.black,
                            elevation: 0,
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(26)),
                          ),
                          onPressed: _isDownloading && !_isDone
                              ? null
                              : () async {
                                  if (_isDone && _apkPath != null) {
                                    final problem = await UpdaterService.apkProblem(_apkPath!);
                                    if (problem != null) {
                                      try { await File(_apkPath!).delete(); } catch (_) {}
                                      if (context.mounted) {
                                        setState(() { _isDone = false; _isDownloading = false; _apkPath = null; });
                                        AnimatedToast.show(context,
                                            text: 'Not installed: $problem.',
                                            icon: Icons.gpp_bad_rounded,
                                            color: Colors.red);
                                      }
                                      return;
                                    }
                                    final installErr = await UpdaterService.installApk(_apkPath!);
                                    if (installErr != null &&
                                        context.mounted) {
                                      AnimatedToast.message(
                                          'Install failed: $installErr');
                                    }
                                  } else {
                                    _startDownload();
                                  }
                                },
                          icon: Icon(
                              _isDone
                                  ? Icons.install_mobile_rounded
                                  : Icons.download_rounded,
                              size: 19),
                          // iOS neither downloads nor installs here — it hands
                          // the source to SideStore. A button labelled
                          // "Download" would promise something that does not
                          // happen on this platform.
                          label: Text(
                              Platform.isIOS
                                  ? 'Open in SideStore'
                                  : (_isDone ? 'Install now' : 'Download'),
                              style: const TextStyle(
                                  fontWeight: FontWeight.w900, fontSize: 14.5)),
                        ),
                      ),
                    ),
                  ]),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
