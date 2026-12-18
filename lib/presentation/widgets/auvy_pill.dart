import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/services/haptic_service.dart';
import 'package:auvy/presentation/desktop/desktop_hover.dart';
import 'package:auvy/presentation/theme/accent_tones.dart';

/// The app's one selectable pill: Home's moods, the library filters, the hub
/// filters, What's New, and the option rows in settings and the player menu.
/// Selected is the accent with dark text; unselected a faint fill. One widget,
/// so every pill in the app looks and behaves the same.
class AuvyPill extends ConsumerWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final IconData? icon;

  /// A small arrow: the pill opens a choice rather than toggling.
  final bool dropdown;

  /// Defaults to the app's theme colour.
  final Color? accent;
  const AuvyPill({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.icon,
    this.dropdown = false,
    this.accent,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final Color tint = accent ?? ref.watch(themeProvider);
    return _flowChip(tint);
  }

  /// Flow's filter chip: outlined with tight corners; selected, filled with
  /// the accent's container colour behind a tick.
  Widget _flowChip(Color tint) {
    final tones = AccentTones.of(tint);
    final fg = selected ? tones.onSecondaryContainer : Colors.white;
    return Semantics(
      button: true,
      selected: selected,
      // On a computer, hovered: filled lightly (selected: a lighter tone),
      // with the hand pointer.
      child: DesktopHover(builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          HapticService.selection();
          onTap();
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          height: 34,
          padding: EdgeInsets.only(left: selected || icon != null ? 8 : 14, right: dropdown ? 6 : 14),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected
                ? (hovered
                    ? Color.alphaBlend(Colors.white.withValues(alpha: 0.12), tones.secondaryContainer)
                    : tones.secondaryContainer)
                : (hovered ? Colors.white.withValues(alpha: 0.10) : Colors.transparent),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
                color: selected
                    ? Colors.transparent
                    : Colors.white.withValues(alpha: hovered ? 0.40 : 0.24)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (selected) ...[
                Icon(Icons.check_rounded, size: 18, color: fg),
                const SizedBox(width: 6),
              ] else if (icon != null) ...[
                Icon(icon, size: 18, color: Colors.white70),
                const SizedBox(width: 6),
              ],
              Text(label,
                  style: TextStyle(
                    color: fg,
                    fontWeight: FontWeight.w500,
                    fontSize: 14,
                  )),
              if (dropdown)
                Icon(Icons.arrow_drop_down_rounded, color: fg, size: 20),
            ],
          ),
        ),
      )),
    );
  }

}
