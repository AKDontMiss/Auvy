import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/services/haptic_service.dart';

/// Floating "Undo" pill shown at the top of the app (below the status bar)
/// after a destructive action so it never crowds or covers the mini-player.
/// One at a time: showing a new one finalizes the previous one first (its
/// onExpire runs immediately), so deferred work like disk cleanup is never
/// skipped.
class UndoToast {
  UndoToast._();

  static OverlayEntry? _entry;
  static Timer? _timer;
  static VoidCallback? _pendingExpire;
  static GlobalKey<_UndoPillState>? _pillKey;

  /// [onExpire] runs when the window closes without an undo; put the
  /// irreversible part of the delete (file wipes) there, never before show().
  /// [icon] is the leading glyph (defaults to a delete icon; pass e.g.
  /// Icons.playlist_remove_rounded to match the action).
  static void show(
    BuildContext context, {
    required String text,
    required VoidCallback onUndo,
    VoidCallback? onExpire,
    IconData icon = Icons.delete_outline_rounded,
    Duration duration = const Duration(seconds: 4),
    // The button: "Undo" unless the pill offers something else (the copied
    // link's "Open").
    String actionLabel = 'Undo',
    IconData actionIcon = Icons.undo_rounded,
  }) {
    final overlay = Overlay.of(context, rootOverlay: true);
    final container = ProviderScope.containerOf(context, listen: false);
    
    // Commit any existing toast before showing the new one.
    _finalizeExisting();

    // Float cleanly below the status bar (top of the app, matching
    // ConnectionBanner) so destructive-action undo pills never crowd the
    // mini-player or bottom tab bar.
    final media = MediaQuery.of(overlay.context);
    final double top = media.padding.top + 10.0;

    _pendingExpire = onExpire;
    _pillKey = GlobalKey<_UndoPillState>();
    
    var settled = false;
    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) => _UndoPill(
        key: _pillKey,
        text: text,
        icon: icon,
        actionLabel: actionLabel,
        actionIcon: actionIcon,
        duration: duration,
        top: top,
        accent: container.read(themeProvider),
        onUndo: () {
          if (settled || _entry != entry) return;
          settled = true;
          _timer?.cancel();
          _pendingExpire = null;
          HapticService.light();
          onUndo();
          _dismiss();
        },
        onDismissed: () {
          if (settled || _entry != entry) return;
          settled = true;
          _timer?.cancel();
          final expire = _pendingExpire;
          _pendingExpire = null;
          expire?.call();
          _dismiss();
        },
      ),
    );
    
    _entry = entry;
    overlay.insert(entry);
    
    _timer = Timer(duration, () {
      if (settled || _entry != entry) return;
      settled = true;
      final expire = _pendingExpire;
      _pendingExpire = null;
      expire?.call();
      _dismiss();
    });
  }

  static void _finalizeExisting() {
    _timer?.cancel();
    _timer = null;
    
    final expire = _pendingExpire;
    _pendingExpire = null;
    expire?.call();
    
    if (_entry?.mounted == true) {
      _entry?.remove();
    }
    _entry = null;
    _pillKey = null;
  }

  static void _dismiss() {
    final entryToRemove = _entry;
    final keyToRemove = _pillKey;
    
    if (entryToRemove != null && keyToRemove?.currentState != null) {
      keyToRemove!.currentState!.reverse().then((_) {
        // Only remove it if it hasn't been replaced by a newer toast while animating
        // out.
        if (entryToRemove.mounted) {
          entryToRemove.remove();
        }
        if (_entry == entryToRemove) {
          _entry = null;
          _pillKey = null;
        }
      });
    } else {
      if (entryToRemove?.mounted == true) {
        entryToRemove?.remove();
      }
      if (_entry == entryToRemove) {
        _entry = null;
        _pillKey = null;
      }
    }
  }
}

class _UndoPill extends StatefulWidget {
  final String text;
  final IconData icon;
  final String actionLabel;
  final IconData actionIcon;
  final Duration duration;
  final double top;
  final Color accent;
  final VoidCallback onUndo;
  final VoidCallback onDismissed;

  const _UndoPill({
    super.key,
    required this.text,
    required this.icon,
    required this.actionLabel,
    required this.actionIcon,
    required this.duration,
    required this.top,
    required this.accent,
    required this.onUndo,
    required this.onDismissed,
  });

  @override
  State<_UndoPill> createState() => _UndoPillState();
}

class _UndoPillState extends State<_UndoPill> with TickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _fade;
  late final Animation<double> _slide;
  late final Animation<double> _scale;
  // Drains from full to empty over the undo window, so the pill shows when the
  // delete will commit.
  late final AnimationController _drain;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 320),
      reverseDuration: const Duration(milliseconds: 200),
    );
    _fade = CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic);
    _slide = CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic);
    _scale = CurvedAnimation(parent: _controller, curve: Curves.easeOutBack);
    _controller.forward();
    _drain = AnimationController(vsync: this, duration: widget.duration)
      ..forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    _drain.dispose();
    super.dispose();
  }

  Future<void> reverse() async {
    if (mounted) {
      await _controller.reverse();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: 0,
      right: 0,
      top: widget.top,
      child: Center(
        child: GestureDetector(
          onVerticalDragEnd: (details) {
            if ((details.primaryVelocity ?? 0) < -180) {
              widget.onDismissed();
            }
          },
          child: FadeTransition(
            opacity: _fade,
            child: SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0, -0.35),
                end: Offset.zero,
              ).animate(_slide),
              child: ScaleTransition(
                scale: Tween<double>(begin: 0.94, end: 1.0).animate(_scale),
                child: RepaintBoundary(
                  child: Material(
            color: Colors.transparent,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                  maxWidth: MediaQuery.of(context).size.width - 48),
              child: Container(
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  color: const Color(0xFF17171B).withOpacity(0.98),
                  borderRadius: BorderRadius.circular(26),
                  border: Border.all(color: Colors.white.withOpacity(0.09)),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withOpacity(0.55),
                      blurRadius: 24,
                      offset: const Offset(0, 10),
                    ),
                    BoxShadow(
                      color: widget.accent.withOpacity(0.10),
                      blurRadius: 32,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding:
                          const EdgeInsets.only(left: 12, right: 8, top: 7, bottom: 5),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          // Leading action glyph in a soft accent chip.
                          Container(
                            width: 30,
                            height: 30,
                            decoration: BoxDecoration(
                              color: widget.accent.withOpacity(0.14),
                              shape: BoxShape.circle,
                            ),
                            child:
                                Icon(widget.icon, color: widget.accent, size: 17),
                          ),
                          const SizedBox(width: 10),
                          Flexible(
                            child: Text(
                              widget.text,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: Colors.white.withOpacity(0.95),
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          const SizedBox(width: 14),

                          // Undo button, styled like the one in QueueSheet.
                          GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: widget.onUndo,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 14, vertical: 8),
                              decoration: BoxDecoration(
                                color: widget.accent.withOpacity(0.15),
                                borderRadius: BorderRadius.circular(16),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(widget.actionIcon,
                                      color: widget.accent, size: 16),
                                  const SizedBox(width: 6),
                                  Text(
                                    widget.actionLabel,
                                    style: TextStyle(
                                      color: widget.accent,
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    // Countdown drain isolated in its own RepaintBoundary so
                    // 120 Hz ticks never re-blur the pill's outer BoxShadows.
                    RepaintBoundary(
                      child: AnimatedBuilder(
                        animation: _drain,
                        builder: (_, __) => Align(
                          alignment: Alignment.centerLeft,
                          child: FractionallySizedBox(
                            widthFactor: (1 - _drain.value).clamp(0.0, 1.0),
                            child: Container(
                              height: 2.5,
                              color: widget.accent.withValues(alpha: 0.9),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}