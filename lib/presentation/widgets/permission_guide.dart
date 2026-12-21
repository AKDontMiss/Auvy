import 'dart:async' show unawaited;
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:record/record.dart';

import 'package:auvy/presentation/widgets/animated_toast.dart';

/// A permission a feature needs from the system.
enum AuvyPermission { microphone, notifications, musicFiles }

/// Asks for a permission at the moment a feature needs it, never up front, and
/// only with the system's own prompt: Auvy draws no permission screen of its
/// own. When the system won't ask again (refused earlier), a short message
/// says where to turn it on, so the feature doesn't fail without a word.
class PermissionGuide {
  PermissionGuide._();

  /// The system prompt on screen, if any. Toasts wait for it: a toast is
  /// drawn above the prompt and would cover its buttons.
  static Future<Object?>? prompting;

  /// True when [permission] is granted, showing the system prompt if it can
  /// still be asked. The prompt's wording is the app's usage description;
  /// [why] and [accent] describe the call site for readers of the code.
  static Future<bool> ensure(
    BuildContext context,
    AuvyPermission permission, {
    required String why,
    required Color accent,
  }) async {
    final desktop = Platform.isMacOS || Platform.isWindows || Platform.isLinux;
    if (desktop) {
      if (permission != AuvyPermission.microphone) return true;
      // Windows doesn't prompt a desktop app for the microphone; macOS shows
      // its own prompt the first time.
      if (!Platform.isMacOS) return true;
      final recorder = AudioRecorder();
      try {
        if (await recorder.hasPermission()) return true;
      } finally {
        unawaited(recorder.dispose());
      }
      _sayWhereToTurnOn(permission);
      return false;
    }

    final ps = _handlersFor(permission);
    final statuses = [for (final p in ps) await p.status];
    if (statuses.any(_ok)) return true;

    // Refused before: iOS never asks again (reported as permanently denied),
    // and Android stops asking after a second refusal.
    if (statuses.every((s) => s.isPermanentlyDenied)) {
      _sayWhereToTurnOn(permission);
      return false;
    }

    final asking = ps.request();
    prompting = asking;
    try {
      final after = await asking;
      return after.values.any(_ok);
    } finally {
      if (identical(prompting, asking)) prompting = null;
    }
  }

  /// Whether [permission] is granted, without asking.
  static Future<bool> granted(AuvyPermission permission) async {
    if (Platform.isMacOS || Platform.isWindows || Platform.isLinux) return true;
    for (final p in _handlersFor(permission)) {
      if (_ok(await p.status)) return true;
    }
    return false;
  }

  /// Music files are one permission on Android 13+ (audio) and another
  /// before it (storage); either one is enough.
  static List<Permission> _handlersFor(AuvyPermission p) => switch (p) {
        AuvyPermission.microphone => [Permission.microphone],
        AuvyPermission.notifications => [Permission.notification],
        AuvyPermission.musicFiles => [Permission.audio, Permission.storage],
      };

  static bool _ok(PermissionStatus s) => s.isGranted || s.isLimited || s.isProvisional;

  static void _sayWhereToTurnOn(AuvyPermission p) {
    final what = switch (p) {
      AuvyPermission.microphone => 'Microphone',
      AuvyPermission.notifications => 'Notifications',
      AuvyPermission.musicFiles => 'Music and audio',
    };
    final where = Platform.isMacOS
        ? 'System Settings → Privacy & Security → $what'
        : Platform.isIOS
            ? 'Settings → Auvy'
            : 'Settings → Apps → Auvy → Permissions';
    AnimatedToast.message('$what is off for Auvy. Turn it on in $where.', long: true);
  }
}
