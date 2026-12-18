import 'package:flutter/material.dart';
import 'package:auvy/presentation/desktop/desktop_hover.dart';
import 'package:auvy/presentation/desktop/desktop_shell.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/services/haptic_service.dart';
import 'package:auvy/presentation/desktop/desktop_tokens.dart';
import 'package:auvy/presentation/widgets/dynamic_background.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';

/// The accent's colour scheme, for Flow's settings look on a phone.
ColorScheme _scheme(WidgetRef ref) => AccentTones.of(ref.watch(themeProvider)).scheme;

/// The page's own colour (what shows between a group's rows).
Color _pageColor(WidgetRef ref) =>
    ref.watch(pureBlackProvider) ? Colors.black : AccentTones.of(ref.watch(themeProvider)).page;

// Shared Settings row widgets, so sub-pages (Privacy, Theme, Stream sources) can
// live in their own files. `settings_page.dart` keeps its `_ToggleRow` /
// `_NavRow` / … names as aliases onto these.

/// Hairline between rows inside a card. Indented past the icon chip so the rule
/// starts at the text, the way iOS Settings does it.
class SettingsDivider extends ConsumerWidget {
  const SettingsDivider();
  @override
  Widget build(BuildContext context, WidgetRef ref) => SizedBox(
          height: 2,
          width: double.infinity,
          child: CustomPaint(painter: _SegmentGap(_pageColor(ref))),
        );
}

/// The 2 gap between two segments, and the 4 rounding of the corners on
/// either side of it, painted in the page's colour over the card.
class _SegmentGap extends CustomPainter {
  _SegmentGap(this.color);
  final Color color;
  static const double r = 4;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    canvas.drawRect(Offset.zero & size, paint);
    final w = size.width, h = size.height;
    // Each corner: the square's corner minus the quarter circle inside it.
    void corner(double x, double y, double cx, double cy) {
      final square = Path()..addRect(Rect.fromLTWH(x, y, r, r));
      final round = Path()..addOval(Rect.fromCircle(center: Offset(cx, cy), radius: r));
      canvas.drawPath(Path.combine(PathOperation.difference, square, round), paint);
    }
    corner(0, -r, r, -r); // above, left
    corner(w - r, -r, w - r, -r); // above, right
    corner(0, h, r, h + r); // below, left
    corner(w - r, h, w - r, h + r); // below, right
  }

  @override
  bool shouldRepaint(_SegmentGap old) => old.color != color;
}

/// The card that holds a group of settings rows: a rounded block on the
/// computer; on a phone one step above the page, its rows split by thin gaps.
class SettingsCard extends ConsumerWidget {
  final Widget child;
  final EdgeInsetsGeometry? margin;
  const SettingsCard({super.key, required this.child, this.margin});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Flow's segmented group: surfaceContainerHigh, 16 at the outer corners.
    return Container(
      margin: margin,
      width: double.infinity,
      decoration: BoxDecoration(
        color: _scheme(ref).surfaceContainerHigh,
        borderRadius: BorderRadius.circular(16),
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }
}

/// The tinted rounded-square icon that leads every settings row.
class SettingsIconChip extends ConsumerWidget {
  final IconData icon;
  final Color tint;
  const SettingsIconChip({super.key, required this.icon, required this.tint});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    {
      // A bare glyph on a phone, as Flow's settings rows lead with.
      return SizedBox(
        width: 34,
        height: 34,
        child: Icon(icon, color: _scheme(ref).onSurfaceVariant, size: 24),
      );
    }
  }
}

class SettingsToggleRow extends ConsumerWidget {
  final IconData icon;
  final Color tint;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  /// Set when this device cannot do what the setting does: the row is dimmed,
  /// says why in place of its subtitle, and its switch stays off and cannot be
  /// turned on, so it never claims an effect that is not happening.
  final String? unavailableReason;

  const SettingsToggleRow({
    super.key,
    required this.icon,
    required this.tint,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
    this.unavailableReason,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final available = unavailableReason == null;
    // One element for screen readers: the switch is read with the row's title
    // and subtitle ("Offline mode, …, switch, off"), not as a bare "switch".
    final row = MergeSemantics(child: InkWell(
      onTap: available ? () => onChanged(!value) : null,
      hoverColor: DesktopShell.computer(context) ? Colors.transparent : null,
      highlightColor: DesktopShell.computer(context) ? Colors.transparent : null,
      borderRadius: BorderRadius.circular(20),
      child: Opacity(
        opacity: available ? 1 : 0.5,
        child: Padding(
        padding: EdgeInsets.symmetric(
            horizontal: 18,
            vertical: 14),
        child: Row(
          children: [
            SettingsIconChip(icon: icon, tint: tint),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: settingsTitleStyle(context)),
                  const SizedBox(height: 2),
                  Text(unavailableReason ?? subtitle, style: settingsSubtitleStyle(context)),
                ],
              ),
            ),
            Builder(builder: (context) {
                final scheme = _scheme(ref);
                return Switch(
                  value: available && value,
                  onChanged: available ? onChanged : null,
                  activeThumbColor: scheme.onPrimary,
                  activeTrackColor: scheme.primary,
                  inactiveThumbColor: scheme.outline,
                  inactiveTrackColor: scheme.surfaceContainerHighest,
                  trackOutlineColor: WidgetStateProperty.resolveWith(
                      (st) => st.contains(WidgetState.selected) ? Colors.transparent : scheme.outline),
                );
              }),
          ],
        ),
        ),
      ),
    ));
    return available
        ? StreamexRowHover(borderRadius: BorderRadius.circular(14), child: row)
        : row;
  }
}

class SettingsNavRow extends StatelessWidget {
  final IconData icon;
  final Color tint;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  /// Set when this device cannot open or do what the row leads to: the row is
  /// dimmed, says why in place of its subtitle, and does nothing when tapped.
  final String? unavailableReason;

  const SettingsNavRow({
    super.key,
    required this.icon,
    required this.tint,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.unavailableReason,
  });

  @override
  Widget build(BuildContext context) {
    final available = unavailableReason == null;
    final row = InkWell(
      onTap: available
          ? () {
              HapticService.selection();
              onTap();
            }
          : null,
      hoverColor: DesktopShell.computer(context) ? Colors.transparent : null,
      highlightColor: DesktopShell.computer(context) ? Colors.transparent : null,
      borderRadius: BorderRadius.circular(20),
      child: Opacity(
        opacity: available ? 1 : 0.5,
        child: Padding(
        padding: EdgeInsets.symmetric(
            horizontal: 18,
            vertical: 16),
        child: Row(
          children: [
            SettingsIconChip(icon: icon, tint: tint),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: settingsTitleStyle(context)),
                  const SizedBox(height: 2),
                  Text(unavailableReason ?? subtitle, style: settingsSubtitleStyle(context)),
                ],
              ),
            ),
            if (available)
              Icon(Icons.chevron_right_rounded, color: Colors.white.withOpacity(0.25)),
          ],
        ),
        ),
      ),
    );
    return available
        ? StreamexRowHover(borderRadius: BorderRadius.circular(14), child: row)
        : row;
  }
}

/// An ACTION row: same anatomy as [SettingsNavRow] but reads as a verb rather
/// than a destination, so destructive actions can be tinted without being
/// mistaken for a page you can back out of.
class SettingsActionRow extends StatelessWidget {
  final IconData icon;
  final Color tint;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  /// Paints the label in [tint] too. For irreversible actions only — used
  /// sparingly, it still means something.
  final bool destructive;

  const SettingsActionRow({
    super.key,
    required this.icon,
    required this.tint,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.destructive = false,
  });

  @override
  Widget build(BuildContext context) {
    return StreamexRowHover(
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: () {
          HapticService.selection();
          onTap();
        },
        hoverColor: DesktopShell.computer(context) ? Colors.transparent : null,
        highlightColor: DesktopShell.computer(context) ? Colors.transparent : null,
        borderRadius: BorderRadius.circular(20),
        child: Padding(
          padding: EdgeInsets.symmetric(
              horizontal: 18,
              vertical: 16),
          child: Row(
            children: [
              SettingsIconChip(icon: icon, tint: tint),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        style: settingsTitleStyle(context)
                            .copyWith(color: destructive ? tint : Colors.white)),
                    const SizedBox(height: 2),
                    Text(subtitle, style: settingsSubtitleStyle(context)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Shared scaffold for a settings sub-page so they all look identical.
/// The page title the way the app's other pages draw it (History, What's
/// New): a back arrow and a large title in a plain row that scrolls with the
/// page. No bar and no block behind it. Settings, its sub-pages and About use
/// it so they look like the rest of the app.
class AuvyPageHeader extends StatelessWidget {
  final String title;
  final List<Widget> actions;

  const AuvyPageHeader({super.key, required this.title, this.actions = const []});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 16, 4),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Back',
            icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
            onPressed: () => Navigator.of(context).maybePop(),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Text(title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                // Size, not weight, carries a page title, on the phones and
                // the computer alike.
                style: AuvyTokens.pageTitle),
          ),
          ...actions,
        ],
      ),
    );
  }
}

/// Settings groups as a sliver: one column on a phone; on a computer's
/// window wide enough, two side by side (the groups dealt out in turn), so
/// the page shows more at once instead of one long column of wide rows.
Widget settingsColumns(BuildContext context, List<Widget> groups) {
  final shown = [for (final g in groups) if (g is! SizedBox) g];
  if (!DesktopShell.computer(context)) {
    return SliverList(delegate: SliverChildListDelegate(shown));
  }
  return SliverToBoxAdapter(
    child: LayoutBuilder(builder: (context, box) {
      if (box.maxWidth < 1000) return Column(children: shown);
      final left = [for (var i = 0; i < shown.length; i += 2) shown[i]];
      final right = [for (var i = 1; i < shown.length; i += 2) shown[i]];
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: Column(children: left)),
          Expanded(child: Column(children: right)),
        ],
      );
    }),
  );
}

class SettingsSubPage extends StatelessWidget {
  final String title;
  final List<Widget> children;

  /// Rendered above the cards, outside them. For a preview or an explanation
  /// that belongs to the whole screen rather than to any one row.
  final Widget? header;

  const SettingsSubPage({
    super.key,
    required this.title,
    required this.children,
    this.header,
  });

  /// The children as groups: a label and the card under it go together.
  List<Widget> _groups() {
    final out = <Widget>[];
    SettingsGroupLabel? label;
    for (final child in children) {
      if (child is SettingsGroupLabel) {
        label = child;
        continue;
      }
      final card = SettingsCard(margin: const EdgeInsets.only(bottom: 14), child: child);
      out.add(Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7),
        child: label == null
            ? card
            : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [label, card]),
      ));
      label = null;
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    // The same backdrop and title row as Settings itself and the app's other
    // pages, rather than a flat colour under a toolbar.
    return DynamicBackground(
      force: true,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: SafeArea(
          bottom: false,
          child: CustomScrollView(
            physics: const BouncingScrollPhysics(),
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                sliver: SliverList(
                  delegate: SliverChildListDelegate([
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: AuvyPageHeader(title: title),
                    ),
                    if (header != null)
                      Padding(padding: const EdgeInsets.only(bottom: 14), child: header),
                  ]),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(7, 0, 7, 120),
                sliver: settingsColumns(context, _groups()),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A settings row's title and subtitle. A phone uses Flow's sizes (a regular
/// weight title); the computer keeps its own.
TextStyle settingsTitleStyle(BuildContext context) => const TextStyle(color: Colors.white, fontWeight: FontWeight.w500, fontSize: AuvyTokens.fontLg);

TextStyle settingsSubtitleStyle(BuildContext context) => const TextStyle(color: AuvyTokens.textSecondary, fontSize: AuvyTokens.fontSm, height: 1.3);

/// Small caption above a card, matching the main Settings sections: sentence
/// case, on the phones and the computer alike.
class SettingsGroupLabel extends ConsumerWidget {
  final String label;
  const SettingsGroupLabel(this.label, {super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => Padding(
        padding: const EdgeInsets.fromLTRB(8, 2, 8, 8),
        child: Text(label,
            style: TextStyle(color: _scheme(ref).primary, fontSize: 14, fontWeight: FontWeight.w600)),
      );
}
