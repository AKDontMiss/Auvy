import 'package:flutter/material.dart';
import 'package:auvy/presentation/widgets/settings_kit.dart';
import 'package:auvy/presentation/widgets/dynamic_background.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:auvy/providers/account_provider.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/services/haptic_service.dart';

/// Which devices this account is signed in on, and a way to sign one out.
///
/// A list rather than a one-session limit, for three reasons:
///
///   * **Auvy can't make a limit instant.** There's no push channel; a revoked
///     device keeps playing until it next talks to the Worker (on launch or
///     resume, at most every ten minutes). So this screen says "within a few
///     minutes".
///   * **It would break normal use.** A phone plus a tablet is common, and a
///     limit of one would also block Listen Together between a person's own
///     devices.
///   * **Visibility addresses the real worry** (a shared login) without
///     punishing anyone's second device.
///
/// The stored list is capped at ten only so it can't grow without bound.
class ActiveDevicesPage extends ConsumerStatefulWidget {
  const ActiveDevicesPage({super.key});

  @override
  ConsumerState<ActiveDevicesPage> createState() => _ActiveDevicesPageState();
}

class _ActiveDevicesPageState extends ConsumerState<ActiveDevicesPage> {
  /// Fetched once per visit, not watched: it costs a Worker round trip (limited to
  /// 60 a day) and is opened to see the current answer.
  Future<List<AuvyDevice>>? _future;

  /// The row being signed out, so only that row shows a spinner.
  String? _revoking;

  @override
  void initState() {
    super.initState();
    _future = ref.read(accountProvider.notifier).fetchDevices();
  }

  Future<void> _revoke(AuvyDevice d) async {
    HapticService.selection();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Sign out this device?',
            style: TextStyle(color: Colors.white, fontSize: 18)),
        // States the delay rather than implying immediacy. See the class note.
        content: Text(
          '${d.model} will be signed out of Auvy the next time it checks in — '
          'usually within a few minutes. Anything playing right now will keep '
          'playing until then.',
          style: TextStyle(color: Colors.white.withOpacity(0.7), fontSize: 14),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel', style: TextStyle(color: Colors.white54)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Sign out',
                style: TextStyle(color: Color(0xFFEF9A9A))),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _revoking = d.id);
    // The revocation and the refreshed list come back in ONE call — the Worker
    // applies it and returns the updated roster, so the screen cannot show a
    // stale list next to an action it just took.
    try {
      final updated = await ref
          .read(accountProvider.notifier)
          .fetchDevices(revokeDeviceId: d.id);
      if (!mounted) return;
      if (updated.isNotEmpty) {
        setState(() {
          _revoking = null;
          _future = Future.value(updated);
        });
      } else {
        // If Worker returned empty (e.g. transient timeout), filter locally so UI remains accurate
        final current = (await _future) ?? <AuvyDevice>[];
        if (!mounted) return;
        final filtered = current.where((x) => x.id != d.id).toList();
        setState(() {
          _revoking = null;
          _future = Future.value(filtered);
        });
      }
    } catch (_) {
      if (mounted) setState(() => _revoking = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final themeColor = ref.watch(themeProvider);
    return _flowPage(themeColor);

  }

  /// A phone: Flow's settings page. The page title, a line on what signing
  /// out does, and the devices as one segmented group.
  Widget _flowPage(Color themeColor) {
    final scheme = AccentTones.of(themeColor).scheme;
    return DynamicBackground(
      force: true,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: SafeArea(
          bottom: false,
          child: FutureBuilder<List<AuvyDevice>>(
            future: _future,
            builder: (context, snap) {
              final loading = snap.connectionState != ConnectionState.done;
              final devices = snap.data ?? const <AuvyDevice>[];
              return RefreshIndicator(
                color: scheme.primary,
                onRefresh: () async {
                  final f = ref.read(accountProvider.notifier).fetchDevices();
                  setState(() => _future = f);
                  await f;
                },
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(14, 0, 14, 120),
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: AuvyPageHeader(
                        title: 'Active devices',
                        actions: [
                          IconButton(
                            tooltip: 'Refresh',
                            icon: Icon(Icons.refresh_rounded,
                                color: scheme.onSurfaceVariant, size: 22),
                            onPressed: loading
                                ? null
                                : () {
                                    HapticService.selection();
                                    setState(() => _future = ref
                                        .read(accountProvider.notifier)
                                        .fetchDevices());
                                  },
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
                      child: Text(
                        'Auvy works on several devices at once. Signing a device out '
                        'takes effect the next time it checks in.',
                        style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 14, height: 1.4),
                      ),
                    ),
                    if (loading)
                      Padding(
                        padding: const EdgeInsets.all(32),
                        child: Center(child: CircularProgressIndicator(color: scheme.primary)),
                      )
                    else if (devices.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          'No devices to show. This needs a connection and a signed-in '
                          'account; if both look fine, pull to try again.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 14),
                        ),
                      )
                    else
                      SettingsCard(
                        child: Column(children: [
                          for (final (i, d) in devices.indexed) ...[
                            if (i > 0) const SettingsDivider(),
                            _flowDevice(d, scheme),
                          ],
                        ]),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  static IconData _deviceIcon(AuvyDevice d) {
    final os = '${d.os} ${d.model}'.toLowerCase();
    if (os.contains('mac') || os.contains('darwin')) return Icons.laptop_mac_rounded;
    if (os.contains('windows') || os.contains('win')) return Icons.desktop_windows_rounded;
    if (os.contains('linux')) return Icons.computer_rounded;
    if (os.contains('ipad') || os.contains('tablet')) return Icons.tablet_rounded;
    return Icons.smartphone_rounded;
  }

  Widget _flowDevice(AuvyDevice d, ColorScheme scheme) {
    final isNow = d.lastSeenLabel == 'Active now';
    final busy = _revoking == d.id;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      child: Row(children: [
        Icon(_deviceIcon(d),
            size: 24, color: d.isThisDevice ? scheme.primary : scheme.onSurfaceVariant),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(d.model,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: scheme.onSurface, fontSize: 16)),
              Text(
                [
                  if (d.isThisDevice) 'This device',
                  if (d.os.isNotEmpty) d.os,
                  d.lastSeenLabel,
                ].join(' · '),
                style: TextStyle(color: isNow ? scheme.primary : scheme.onSurfaceVariant, fontSize: 14),
              ),
            ],
          ),
        ),
        if (busy)
          SizedBox(
              width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: scheme.primary))
        else if (!d.isThisDevice)
          TextButton(
            onPressed: () => _revoke(d),
            child: Text('Sign out', style: TextStyle(color: scheme.error, fontWeight: FontWeight.w600)),
          ),
      ]),
    );
  }

}

