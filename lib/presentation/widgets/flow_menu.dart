import 'package:flutter/material.dart';
import 'package:auvy/presentation/widgets/flow_sheet_route.dart';
import 'package:auvy/presentation/desktop/desktop_hover.dart';
import 'package:auvy/presentation/desktop/desktop_shell.dart';
import 'package:auvy/presentation/desktop/desktop_popup.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/services/haptic_service.dart';

/// Flow's menu ("quick actions"), the one structure every menu in the app is
/// built from on a phone: a sheet that opens part-way and drags down to close,
/// a header naming what the menu is about, a joined row of its main actions,
/// then titled groups of rows (Playback, Go to, Recommendations, More…).
///
/// Measured from Flow's QuickActionsSheet, FlowListRows and the Material 3
/// list and button defaults it uses: the sheet in surfaceContainerLow; rows
/// in surfaceContainerHigh, 16 at the group's outer corners and 4 between
/// rows, 2 apart; 16 inside a row and 14 above and below; a 22 icon in
/// onSurfaceVariant, the title 16 in onSurface, the supporting line 14; group
/// titles 14 semibold in the primary tone; primary actions 56 tall, icon over
/// label, joined with 2 between them.

ColorScheme _scheme(WidgetRef ref) => AccentTones.of(ref.watch(themeProvider)).scheme;

/// Shows a menu built from these pieces.
/// A phone: a bottom sheet (or an icon-anchored expanding popover when
/// [anchored] / [fromTop] is true).
/// A computer: a compact native-style context menu expanding beside the click
/// that opened it.
Future<T?> showFlowMenu<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  bool useRootNavigator = true,
  bool anchored = false,
  bool fromTop = false,
  Offset? anchor,
}) {
  final isAnchored = anchored || fromTop;
  if (DesktopShell.computer(context)) {
    return showDesktopPopup<T>(context,
        width: 288,
        atPointer: true,
        anchor: anchor,
        builder: (sheet) => FlowMenuSheet(child: builder(sheet)));
  }
  return showFlowSheet<T>(
    context: context,
    useRootNavigator: useRootNavigator,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    halfOpen: !isAnchored,
    anchored: isAnchored,
    anchor: anchor,
    maxWidth: isAnchored ? 320 : null,
    builder: (sheet) => FlowMenuSheet(child: builder(sheet)),
  );
}

/// The sheet itself: the drag handle, then [child].
class FlowMenuSheet extends ConsumerWidget {
  const FlowMenuSheet({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = _scheme(ref);
    // In a computer's popup: compact desktop context menu surface, no drag handle.
    if (DesktopPopupScope.of(context)) {
      final surface = Color.alphaBlend(
        Colors.black.withValues(alpha: 0.34),
        scheme.surfaceContainerHigh,
      );
      return ColoredBox(
        color: surface,
        child: ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: child,
          ),
        ),
      );
    }
    final inPopover = FlowPopoverScope.of(context);
    if (inPopover) {
      // Icon-anchored popover: outer FlowPopoverRoute already applies the
      // rounded card clip, border, shadow, and max-height constraint.
      return ColoredBox(
        color: scheme.surfaceContainerLow,
        child: SingleChildScrollView(
          physics: const ClampingScrollPhysics(),
          padding: const EdgeInsets.only(top: 12, bottom: 12),
          child: child,
        ),
      );
    }
    // As tall as the menu, not a set share of the screen: a short menu sits
    // compactly with no gap, a long one stops at nine tenths and scrolls.
    // Clamping physics, so a menu that fits doesn't scroll at all and the
    // sheet's own drag closes it from anywhere on it.
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.9),
      child: ClipRRect(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        child: ColoredBox(
          color: scheme.surfaceContainerLow,
          child: SingleChildScrollView(
            physics: const ClampingScrollPhysics(),
            child: SafeArea(
              top: false,
              bottom: true,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Material's drag handle: 32 by 4, 22 above and below.
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 22),
                    child: Center(
                      child: Container(
                        width: 32,
                        height: 4,
                        decoration: BoxDecoration(
                          color: scheme.onSurfaceVariant.withValues(alpha: 0.4),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                  ),
                  child,
                  const SizedBox(height: 16),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// What the menu is about: its artwork, title (two lines at most) and who
/// made it.
class FlowMenuHeader extends ConsumerWidget {
  const FlowMenuHeader({super.key, required this.title, this.subtitle, this.artwork, this.trailing});
  final String title;
  final String? subtitle;
  final Widget? artwork;
  final Widget? trailing;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = _scheme(ref);
    if (DesktopPopupScope.of(context)) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 10, 8),
            child: Row(
              children: [
                if (artwork != null) ...[
                  ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: SizedBox.square(dimension: 38, child: artwork),
                  ),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: scheme.onSurface,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            height: 1.2,
                          ),
                        ),
                        if (subtitle != null && subtitle!.isNotEmpty) ...[
                          const SizedBox(height: 1),
                          Text(
                            subtitle!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 11.5),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                if (trailing != null) trailing!,
              ],
            ),
          ),
          Divider(height: 1, thickness: 1, color: Colors.white.withValues(alpha: 0.08)),
        ],
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
      child: Row(
        children: [
          if (artwork != null) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox.square(dimension: 56, child: artwork),
            ),
            const SizedBox(width: 12),
          ],
          Expanded(
            child: Semantics(
              header: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: scheme.onSurface, fontSize: 16, fontWeight: FontWeight.w500, height: 1.25),
                  ),
                  if (subtitle != null && subtitle!.isNotEmpty)
                    Text(
                      subtitle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 14),
                    ),
                ],
              ),
            ),
          ),
          if (trailing != null) trailing!,
        ],
      ),
    );
  }
}

/// One of the main actions; [checked] non-null makes it a toggle that shows
/// its state (Downloaded, say).
class FlowPrimaryAction {
  const FlowPrimaryAction({
    required this.icon,
    required this.label,
    required this.onTap,
    this.checked,
    IconData? checkedIcon,
  }) : checkedIcon = checkedIcon ?? icon;
  final IconData icon;
  final IconData checkedIcon;
  final String label;
  final VoidCallback onTap;
  final bool? checked;
}

/// The main actions as one joined group: the ends fully round, small corners
/// between, icon over label.
class FlowPrimaryActions extends ConsumerWidget {
  const FlowPrimaryActions({super.key, required this.actions});
  final List<FlowPrimaryAction> actions;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = _scheme(ref);
    if (DesktopPopupScope.of(context)) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 4),
        child: Row(
          children: [
            for (var i = 0; i < actions.length; i++) ...[
              if (i > 0) const SizedBox(width: 6),
              Expanded(
                child: Builder(
                  builder: (context) {
                    final a = actions[i];
                    final on = a.checked == true;
                    final bg = on
                        ? scheme.primary
                        : Colors.white.withValues(alpha: 0.06);
                    final fg = on ? scheme.onPrimary : scheme.onSurface;
                    final radius = BorderRadius.circular(8);
                    return StreamexTiltCard(
                      borderRadius: radius,
                      maxTiltDeg: 4,
                      hoverScale: 1.03,
                      restBorderAlpha: on ? 0.0 : 0.08,
                      hoverBorderAlpha: 0.24,
                      showRestShadow: false,
                      child: Material(
                        color: bg,
                        borderRadius: radius,
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          hoverColor: Colors.transparent,
                          highlightColor: Colors.transparent,
                          onTap: () {
                            HapticService.selection();
                            a.onTap();
                          },
                          child: SizedBox(
                            height: 40,
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(on ? a.checkedIcon : a.icon, size: 16, color: fg),
                                const SizedBox(height: 1),
                                Text(
                                  a.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: fg,
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ],
        ),
      );
    }
    const full = Radius.circular(28);
    const inner = Radius.circular(8);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Row(
        children: [
          for (var i = 0; i < actions.length; i++) ...[
            if (i > 0) const SizedBox(width: 2),
            Expanded(
              child: Builder(
                builder: (context) {
                  final a = actions[i];
                  final on = a.checked == true;
                  final bg = on ? scheme.primary : scheme.secondaryContainer;
                  final fg = on ? scheme.onPrimary : scheme.onSecondaryContainer;
                  final radius = BorderRadius.horizontal(
                    left: i == 0 ? full : inner,
                    right: i == actions.length - 1 ? full : inner,
                  );
                  return StreamexTiltCard(
                    borderRadius: radius,
                    maxTiltDeg: 5,
                    hoverScale: 1.03,
                    restBorderAlpha: 0.0,
                    hoverBorderAlpha: 0.22,
                    showRestShadow: false,
                    child: Material(
                      color: bg,
                      borderRadius: radius,
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        hoverColor: DesktopShell.computer(context) ? Colors.transparent : null,
                        highlightColor: DesktopShell.computer(context) ? Colors.transparent : null,
                        onTap: () {
                          HapticService.selection();
                          a.onTap();
                        },
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 56),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(on ? a.checkedIcon : a.icon, size: 22, color: fg),
                                const SizedBox(height: 2),
                                Text(
                                  a.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(color: fg, fontSize: 12, fontWeight: FontWeight.w500),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// One row of a [FlowMenuGroup].
class FlowMenuRow {
  const FlowMenuRow({
    required this.title,
    required this.onTap,
    this.icon,
    this.leading,
    this.supporting,
    this.destructive = false,
    this.chevron = false,
    this.trailing,
    this.selected = false,
  });
  final String title;
  final VoidCallback onTap;
  final IconData? icon;

  /// In place of [icon]: an avatar, say.
  final Widget? leading;
  final String? supporting;
  final bool destructive;
  final bool chevron;
  final Widget? trailing;

  /// Drawn in the secondary container colour (what is on, or chosen).
  final bool selected;
}

/// A titled group of rows drawn as one segmented surface. An empty group draws
/// nothing.
class FlowMenuGroup extends ConsumerWidget {
  const FlowMenuGroup({super.key, this.title, required this.rows});
  final String? title;
  final List<FlowMenuRow> rows;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (rows.isEmpty) return const SizedBox.shrink();
    final scheme = _scheme(ref);
    if (DesktopPopupScope.of(context)) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Divider(height: 1, thickness: 1, color: Colors.white.withValues(alpha: 0.07)),
          ),
          if (title != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 2, 12, 4),
              child: Text(
                title!.toUpperCase(),
                style: TextStyle(
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.78),
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.7,
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < rows.length; i++) _desktopRow(context, scheme, rows[i]),
              ],
            ),
          ),
        ],
      );
    }
    const outer = Radius.circular(16);
    const inner = Radius.circular(4);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (title != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 4),
            child: Text(
              title!,
              style: TextStyle(color: scheme.primary, fontSize: 14, fontWeight: FontWeight.w600),
            ),
          )
        else
          const SizedBox(height: 8),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < rows.length; i++) ...[
                if (i > 0) const SizedBox(height: 2),
                _row(
                  context,
                  scheme,
                  rows[i],
                  BorderRadius.vertical(top: i == 0 ? outer : inner, bottom: i == rows.length - 1 ? outer : inner),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _desktopRow(BuildContext context, ColorScheme scheme, FlowMenuRow r) {
    final fg = r.destructive
        ? scheme.error
        : (r.selected ? scheme.onSecondaryContainer : scheme.onSurface);
    final sub = r.selected ? scheme.onSecondaryContainer : scheme.onSurfaceVariant;
    final iconColor = r.destructive
        ? scheme.error
        : (r.selected ? scheme.onSecondaryContainer : scheme.onSurfaceVariant);
    final radius = BorderRadius.circular(8);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: StreamexRowHover(
        borderRadius: radius,
        child: Material(
          color: r.selected ? scheme.secondaryContainer : Colors.transparent,
          borderRadius: radius,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            hoverColor: Colors.transparent,
            highlightColor: Colors.transparent,
            onTap: () {
              HapticService.selection();
              r.onTap();
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              child: Row(
                children: [
                  if (r.leading != null) ...[
                    SizedBox.square(dimension: 20, child: FittedBox(child: r.leading!)),
                    const SizedBox(width: 10),
                  ] else if (r.icon != null) ...[
                    Icon(r.icon, size: 17, color: iconColor),
                    const SizedBox(width: 10),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          r.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: fg,
                            fontSize: 13.5,
                            fontWeight: r.selected ? FontWeight.w600 : FontWeight.w400,
                            height: 1.25,
                          ),
                        ),
                        if (r.supporting != null)
                          Text(
                            r.supporting!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: sub, fontSize: 11.5, height: 1.25),
                          ),
                      ],
                    ),
                  ),
                  if (r.trailing != null) ...[const SizedBox(width: 6), r.trailing!],
                  if (r.chevron) ...[
                    const SizedBox(width: 4),
                    Icon(Icons.chevron_right_rounded, size: 16, color: scheme.onSurfaceVariant),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _row(BuildContext context, ColorScheme scheme, FlowMenuRow r, BorderRadius radius) {
    final fg = r.destructive ? scheme.error : (r.selected ? scheme.onSecondaryContainer : scheme.onSurface);
    final sub = r.selected ? scheme.onSecondaryContainer : scheme.onSurfaceVariant;
    final iconColor = r.destructive
        ? scheme.error
        : (r.selected ? scheme.onSecondaryContainer : scheme.onSurfaceVariant);
    final isDesktop = DesktopShell.computer(context);
    return StreamexRowHover(
      borderRadius: radius,
      child: Material(
        color: r.selected ? scheme.secondaryContainer : scheme.surfaceContainerHigh,
        borderRadius: radius,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          hoverColor: isDesktop ? Colors.transparent : null,
          highlightColor: isDesktop ? Colors.transparent : null,
          onTap: () {
            HapticService.selection();
            r.onTap();
          },
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              child: Row(
                children: [
                  if (r.leading != null) ...[
                    r.leading!,
                    const SizedBox(width: 16),
                  ] else if (r.icon != null) ...[
                    Icon(r.icon, size: 22, color: iconColor),
                    const SizedBox(width: 16),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          r.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: fg, fontSize: 16, height: 1.25),
                        ),
                        if (r.supporting != null)
                          Text(
                            r.supporting!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: sub, fontSize: 14, height: 1.3),
                          ),
                      ],
                    ),
                  ),
                  if (r.trailing != null) ...[const SizedBox(width: 8), r.trailing!],
                  if (r.chevron) ...[
                    const SizedBox(width: 8),
                    Icon(Icons.chevron_right_rounded, size: 20, color: scheme.onSurfaceVariant),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
