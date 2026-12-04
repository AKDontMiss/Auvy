import 'package:flutter/material.dart';
import 'package:auvy/presentation/widgets/flow_sheet_route.dart';
import 'package:auvy/presentation/desktop/desktop_hover.dart';
import 'package:auvy/presentation/desktop/desktop_popup.dart';
import 'package:auvy/presentation/desktop/desktop_shell.dart';

import 'package:auvy/core/app_colors.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';
import 'package:auvy/services/haptic_service.dart';

/// A bottom sheet that behaves like Flow's: it opens part of the way up,
/// can be dragged further up to see more, and dragging it down (from
/// anywhere on it, once its content is at the top) closes it.
///
/// For a sheet shown with `isScrollControlled: true`. [child] is the sheet's
/// whole content, its handle included; it scrolls inside the sheet.
class FlowDraggableSheet extends StatefulWidget {
  const FlowDraggableSheet({
    super.key,
    required this.child,
    this.initial = 0.6,
    this.color = AppColors.modalPanel,
  });

  final Widget child;

  /// How much of the screen it opens to.
  final double initial;
  final Color color;

  @override
  State<FlowDraggableSheet> createState() => _FlowDraggableSheetState();
}

class _FlowDraggableSheetState extends State<FlowDraggableSheet> {
  bool _closing = false;

  @override
  Widget build(BuildContext context) {
    // In a computer's popup: the content on its colour, scrolling when tall.
    if (DesktopPopupScope.of(context)) {
      return ColoredBox(color: widget.color, child: SingleChildScrollView(child: widget.child));
    }
    // It opens part way and resizes itself: the route neither caps nor holds it.
    FlowSheetRoute.sheetOwnsDrag(context);
    return NotificationListener<DraggableScrollableNotification>(
      onNotification: (n) {
        // Dragged nearly off the bottom: close, once.
        if (!_closing && n.extent <= 0.12) {
          _closing = true;
          Navigator.of(context).maybePop();
        }
        return false;
      },
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: widget.initial,
        minChildSize: 0.0,
        maxChildSize: 0.95,
        snap: true,
        snapSizes: [widget.initial],
        builder: (context, controller) => ClipRRect(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
          child: ColoredBox(
            color: widget.color,
            child: SingleChildScrollView(
              controller: controller,
              child: SafeArea(top: false, child: widget.child),
            ),
          ),
        ),
      ),
    );
  }
}

/// Flow's sheet frame for a small tool (sleep timer, looper, output…): the
/// drag handle, a header with the tool's icon in the accent, its title and a
/// close button, a thin divider, the body, and the buttons pinned under a
/// second divider. Attached to the bottom edge, its top corners rounded.
///
/// Sized to its content; the body scrolls when the content is taller than
/// nine tenths of the screen, and the whole frame rises over the keyboard.
class FlowSheetScaffold extends StatelessWidget {
  const FlowSheetScaffold({
    super.key,
    required this.icon,
    required this.title,
    required this.accent,
    required this.body,
    this.subtitle,
    this.actions,
    this.color = AppColors.modalPanel,
  });

  final IconData icon;
  final String title;
  final String? subtitle;

  /// The accent's primary tone, for the header icon.
  final Color accent;
  final Widget body;

  /// The buttons under the body; none for a sheet that acts on a tap.
  final Widget? actions;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final inDesktopPopup = DesktopPopupScope.of(context);
    final inPopover = FlowPopoverScope.of(context);
    final floating = inDesktopPopup || inPopover;
    final divider = Divider(height: 1, thickness: 1, color: Colors.white.withValues(alpha: 0.10));
    final content = ColoredBox(
      color: color,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Drag handle belongs on edge-docked bottom sheets only; floating
          // icon-anchored popovers and desktop dialogs omit it.
          if (!floating)
            Padding(
              padding: const EdgeInsets.only(top: 22, bottom: 14),
              child: Center(
                child: Container(
                  width: 32,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ),
          Padding(
            padding: floating
                ? const EdgeInsets.fromLTRB(18, 14, 10, 12)
                : const EdgeInsets.fromLTRB(20, 0, 8, 8),
            child: Row(
              children: [
                Icon(icon, color: accent, size: inDesktopPopup ? 20 : 22),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: Colors.white,
                              fontSize: floating ? 17 : 20,
                              fontWeight: FontWeight.w600)),
                      if (subtitle != null && subtitle!.isNotEmpty)
                        Text(subtitle!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.7),
                                fontSize: 12,
                                fontWeight: FontWeight.w500)),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Close',
                  icon: Icon(Icons.close_rounded,
                      color: Colors.white70, size: inDesktopPopup ? 20 : 22),
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
              ],
            ),
          ),
          divider,
          Flexible(
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                floating ? 18 : 20,
                14,
                floating ? 18 : 20,
                16,
              ),
              child: body,
            ),
          ),
          if (actions != null) ...[
            divider,
            Padding(
              padding: EdgeInsets.fromLTRB(
                floating ? 18 : 20,
                12,
                floating ? 18 : 20,
                floating ? 14 : 12 + mq.padding.bottom,
              ),
              child: actions,
            ),
          ] else if (!floating)
            SizedBox(height: mq.padding.bottom),
        ],
      ),
    );
    // Floating popovers and desktop dialogs already clip at the outer route
    // card; avoiding a second nested ClipRRect saves an offscreen clip pass.
    if (floating) return content;
    return Padding(
      padding: EdgeInsets.only(bottom: mq.viewInsets.bottom),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: mq.size.height * 0.9),
        child: ClipRRect(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
          child: content,
        ),
      ),
    );
  }
}

/// Flow's full-width buttons: 52 tall, fully round. [filled] is the main
/// action in the accent's primary tone; otherwise the tonal one in its
/// secondary container colour.
class FlowButton extends StatelessWidget {
  const FlowButton({
    super.key,
    required this.label,
    required this.onTap,
    required this.tones,
    this.filled = false,
    this.icon,
  });

  final String label;
  final VoidCallback? onTap;
  final AccentTones tones;
  final bool filled;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    final computer = DesktopShell.computer(context);
    final bg = filled ? tones.primary : tones.scheme.secondaryContainer;
    final fg = filled ? tones.onPrimary : tones.scheme.onSecondaryContainer;
    final h = computer ? 42.0 : 52.0;
    final btn = Material(
      color: bg,
      shape: const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        hoverColor: computer ? Colors.transparent : null,
        highlightColor: computer ? Colors.transparent : null,
        onTap: onTap == null
            ? null
            : () {
                HapticService.selection();
                onTap!();
              },
        child: SizedBox(
          height: h,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 18, color: fg),
                const SizedBox(width: 8),
              ],
              Flexible(
                child: Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: fg, fontSize: 14, fontWeight: FontWeight.w600)),
              ),
            ],
          ),
        ),
      ),
    );
    return Opacity(
      opacity: enabled ? 1 : 0.38,
      child: (enabled && computer)
          ? StreamexTiltCard(
              borderRadius: BorderRadius.circular(h / 2),
              maxTiltDeg: 4,
              hoverScale: 1.025,
              restBorderAlpha: 0.0,
              hoverBorderAlpha: 0.22,
              showRestShadow: false,
              child: btn,
            )
          : btn,
    );
  }
}

/// Flow's connected button group: options side by side, a 2 gap between,
/// the group's outer ends fully round and the inner corners small. The
/// chosen one is filled in the accent's primary tone and goes fully round.
class FlowConnectedButtons<T> extends StatelessWidget {
  const FlowConnectedButtons({
    super.key,
    required this.options,
    required this.selected,
    required this.onSelected,
    required this.tones,
    this.height = 48,
  });

  final List<(T, String)> options;
  final T? selected;
  final ValueChanged<T> onSelected;
  final AccentTones tones;
  final double height;

  @override
  Widget build(BuildContext context) {
    const outer = Radius.circular(24);
    const inner = Radius.circular(8);
    return Row(
      children: [
        for (var i = 0; i < options.length; i++) ...[
          if (i > 0) const SizedBox(width: 2),
          Expanded(
            child: Builder(builder: (context) {
              final (value, label) = options[i];
              final on = value == selected;
              final radius = BorderRadius.horizontal(
                left: i == 0 ? outer : inner,
                right: i == options.length - 1 ? outer : inner,
              );
              final computer = DesktopShell.computer(context);
              final effectiveRadius = on ? BorderRadius.circular(24) : radius;
              final chip = Material(
                color: on ? tones.primary : tones.scheme.secondaryContainer,
                borderRadius: effectiveRadius,
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  hoverColor: computer ? Colors.transparent : null,
                  highlightColor: computer ? Colors.transparent : null,
                  onTap: () {
                    HapticService.selection();
                    onSelected(value);
                  },
                  child: SizedBox(
                    height: computer ? 38 : height,
                    child: Center(
                      child: Text(label,
                          maxLines: 1,
                          style: TextStyle(
                              color: on ? tones.onPrimary : tones.scheme.onSecondaryContainer,
                              fontSize: computer ? 13 : 14,
                              fontWeight: FontWeight.w600)),
                    ),
                  ),
                ),
              );
              return computer
                  ? StreamexTiltCard(
                      borderRadius: effectiveRadius,
                      maxTiltDeg: 4,
                      hoverScale: 1.025,
                      restBorderAlpha: 0.0,
                      hoverBorderAlpha: 0.22,
                      showRestShadow: false,
                      child: chip,
                    )
                  : chip;
            }),
          ),
        ],
      ],
    );
  }
}

