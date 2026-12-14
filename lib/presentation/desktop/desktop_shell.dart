
import 'package:auvy/core/desktop/desktop_platform.dart';
import 'package:auvy/core/desktop/windows_media_session.dart';
import 'package:auvy/logic/media_kind.dart';
import 'package:auvy/presentation/desktop/desktop_wide.dart';
import 'package:auvy/presentation/pages/about_page.dart';
import 'package:auvy/presentation/pages/active_devices_page.dart';
import 'package:auvy/presentation/pages/hidden_content_page.dart';
import 'package:auvy/presentation/pages/recognition_history_page.dart';
import 'package:auvy/presentation/pages/whats_new_page.dart';
import 'package:auvy/providers/listen_together_provider.dart';
import 'package:auvy/providers/player_provider.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
// Flutter has a RepeatMode of its own; the player's is the one meant here.
import 'package:flutter/material.dart' hide RepeatMode;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The computer: the phones' Flow app in a desktop's arrangement (see
/// flow_desktop.dart: the sidebar, the search bar, the player bar, the side
/// pane). Pages keep Flow's widths, the player lays the cover and the controls
/// side by side, and the keyboard and mouse do what a computer's are expected
/// to. The pages, menus and sheets are the phones' own.
class DesktopShell {
  DesktopShell._();

  /// From this window width the computer's arrangement is used.
  static const double minWidth = 760;

  static bool fits(BuildContext context) => MediaQuery.sizeOf(context).width >= minWidth;

  /// Whether [context] is on a computer, in a window wide enough for the
  /// computer's arrangement: Windows or the Mac, at least [minWidth] wide. For what is
  /// about the window and the mouse (the rail, page widths, keys), not for
  /// which design to draw; on a phone it is always false.
  static bool computer(BuildContext context) {
    if (!DesktopPlatform.isComputer) return false;
    // The window's width, not the MediaQuery a page sees: a page's column is
    // narrower, and must not drop back to the phones' arrangement inside it.
    final view = View.maybeOf(context);
    if (view == null) return fits(context);
    return view.physicalSize.width / view.devicePixelRatio >= minWidth;
  }

  /// [page] in a centred column of at most [maxWidth], which the page also
  /// reads from MediaQuery, so a page that sizes itself from the screen fits
  /// its column rather than the window.
  static Widget readable(Widget page, {double maxWidth = 720}) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth.clamp(0.0, maxWidth);
      final mq = MediaQuery.of(context);
      return Align(
        alignment: Alignment.topCenter,
        child: SizedBox(
          width: width,
          height: constraints.maxHeight,
          child: MediaQuery(
            data: mq.copyWith(size: Size(width, constraints.maxHeight)),
            child: page,
          ),
        ),
      );
    },
  );

  /// [page] at its width on a computer: a page whose content rearranges to
  /// the width (a DesktopWidePage: shelves, grids, rows in columns, a track
  /// table) takes the window and follows it as it is resized; a page read
  /// like text keeps a readable column. On a phone, [page].
  static Widget fitPage(BuildContext context, Widget page) {
    if (!computer(context)) return page;
    // More of what it shows across a wider window, never one item stretched.
    if (page is DesktopWidePage) return page;
    // Plain lists keep Flow's content width; everything else (settings in
    // two columns) a wider column.
    final list = page is WhatsNewPage ||
        page is RecognitionHistoryPage ||
        page is HiddenContentPage ||
        page is ActiveDevicesPage ||
        page is AboutPage;
    return readable(page, maxWidth: list ? 720 : 1200);
  }

  /// How many columns of rows a page [width] wide holds on a computer: a
  /// row stays about a readable row's width, and a wide window shows more
  /// rows instead of wider ones.
  static int rowColumns(double width) => (width / 440).floor().clamp(1, 4);

  /// The line of [columns] rows starting at item [line] * [columns], read
  /// across; each row keeps its own height, a short last line leaves gaps.
  static Widget _rowLine(BuildContext context, int line, int columns, int count,
      IndexedWidgetBuilder row) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var c = 0; c < columns; c++) ...[
            if (c > 0) const SizedBox(width: 8),
            Expanded(
              child: line * columns + c < count
                  ? row(context, line * columns + c)
                  : const SizedBox.shrink(),
            ),
          ],
        ],
      ),
    );
  }

  /// A scrolling list of [itemCount] rows: a phone's single column, or on a
  /// computer as many columns as the page holds (see [rowColumns]). Lazy on
  /// both: only the lines on screen are built.
  static Widget rows(
    BuildContext context, {
    required int itemCount,
    required IndexedWidgetBuilder itemBuilder,
    EdgeInsetsGeometry? padding,
    ScrollPhysics? physics,
  }) {
    if (!computer(context)) {
      return ListView.builder(
        padding: padding,
        physics: physics,
        itemCount: itemCount,
        itemBuilder: itemBuilder,
      );
    }
    return LayoutBuilder(builder: (context, box) {
      final columns = rowColumns(box.maxWidth);
      return ListView.builder(
        padding: padding,
        physics: physics,
        itemCount: (itemCount / columns).ceil(),
        itemBuilder: (context, line) => _rowLine(context, line, columns, itemCount, itemBuilder),
      );
    });
  }

  /// [rows] as a sliver.
  static Widget rowsSliver(
    BuildContext context, {
    required int itemCount,
    required IndexedWidgetBuilder itemBuilder,
  }) {
    if (!computer(context)) {
      return SliverList.builder(itemCount: itemCount, itemBuilder: itemBuilder);
    }
    return SliverLayoutBuilder(builder: (context, constraints) {
      final columns = rowColumns(constraints.crossAxisExtent);
      return SliverList.builder(
        itemCount: (itemCount / columns).ceil(),
        itemBuilder: (context, line) => _rowLine(context, line, columns, itemCount, itemBuilder),
      );
    });
  }

  /// [page] in a column of phone width centred in the window, for the screens
  /// shown before the app's layout exists (signing in, onboarding): on a
  /// computer, and on a tablet, where a phone's layout stretched across the
  /// screen pulls its parts apart. On a phone, [page].
  static Widget phoneColumn(Widget page) => LayoutBuilder(
        builder: (context, box) => DesktopPlatform.isComputer || box.maxWidth >= 600
            ? Center(
                child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 560), child: page),
              )
            : page,
      );

  /// A row of actions under a header (Play, Shuffle and the round buttons):
  /// a phone's full width; on a computer at most [width], so the buttons
  /// keep a button's size instead of stretching across the page, centred
  /// at any window width.
  static Widget capActions(BuildContext context, Widget child, {double width = 460}) =>
      computer(context)
          ? Align(
              alignment: Alignment.center,
              child: ConstrainedBox(constraints: BoxConstraints(maxWidth: width), child: child),
            )
          : child;

  /// [key] with the platform's command modifier: Ctrl on Windows, ⌘ on the
  /// Mac (where Ctrl+arrows switch desktops).
  static SingleActivator cmd(LogicalKeyboardKey key, {bool includeRepeats = true}) =>
      SingleActivator(
        key,
        control: !DesktopPlatform.isMac,
        meta: DesktopPlatform.isMac,
        includeRepeats: includeRepeats,
      );

  /// The command modifier's name as the keyboard shows it, for labels.
  static String get cmdName => DesktopPlatform.isMac ? '⌘' : 'Ctrl';

  /// Keyboard controls a computer music app is expected to answer: Space
  /// plays and pauses (when no text field has it), the media keys,
  /// Ctrl/⌘+Left and Right for previous and next, Ctrl/⌘+F for Search.
  static Widget keyboard(WidgetRef ref, {required VoidCallback onSearch, required Widget child}) {
    return shortcuts(
      ref,
      extra: {DesktopShell.cmd(LogicalKeyboardKey.keyF, includeRepeats: false): onSearch},
      // FocusScope (not plain Focus): any descendant calling FocusScope.of(context).unfocus()
      // (Search onSubmitted, History filter, Esc leaving a text field) lands on this scope
      // INSIDE CallbackShortcuts & TransportShortcuts instead of escaping above them and
      // silencing Esc, Space, and Cmd/Ctrl shortcuts on macOS and Windows.
      child: FocusScope(autofocus: true, child: child),
    );
  }

  /// [child] answering [transportKeys] and [extra]. The bindings are rebuilt
  /// when Windows takes or drops the media controls, since that decides
  /// whether the media keys belong in them.
  static Widget shortcuts(
    WidgetRef ref, {
    Map<ShortcutActivator, VoidCallback> extra = const {},
    required Widget child,
  }) {
    return ValueListenableBuilder<bool>(
      valueListenable: WindowsMediaSession.active,
      builder: (context, _, child) =>
          TransportShortcuts(bindings: {...extra, ...transportKeys(ref)}, child: child!),
      child: child,
    );
  }

  /// Whether [activator] is a key a text field uses while typing: Space, and
  /// the arrows with Ctrl or Shift (move by word, select). These go to the
  /// field instead of the transport whenever one has the keyboard.
  static bool typingKey(ShortcutActivator activator) {
    if (activator is! SingleActivator) return false;
    final key = activator.trigger;
    return key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown;
  }

  /// Whether a text field (search, a playlist name, …) has the keyboard.
  static bool textFieldFocused() {
    final context = primaryFocus?.context;
    if (context == null) return false;
    if (context.widget is EditableText) return true;
    return context.findAncestorStateOfType<EditableTextState>() != null;
  }

  /// Space, the media keys and Ctrl/⌘+Left and Right, through
  /// [DesktopControls].
  static Map<ShortcutActivator, VoidCallback> transportKeys(WidgetRef ref) => {
    const SingleActivator(LogicalKeyboardKey.space, includeRepeats: false): () =>
        DesktopControls.togglePlay(ref),
    // Once Windows has the media controls, the keyboard's media keys reach Auvy
    // through them, focused or not; handling them here as well would run each
    // press twice.
    // On the Mac the system hands the media keys to audio_service's Now
    // Playing session, focused or not.
    if (!DesktopPlatform.isMac && !WindowsMediaSession.active.value) ...{
      const SingleActivator(LogicalKeyboardKey.mediaPlayPause, includeRepeats: false): () =>
          DesktopControls.togglePlay(ref),
      const SingleActivator(LogicalKeyboardKey.mediaTrackNext, includeRepeats: false): () =>
          DesktopControls.next(ref),
      const SingleActivator(LogicalKeyboardKey.mediaTrackPrevious, includeRepeats: false): () =>
          DesktopControls.previous(ref),
    },
    DesktopShell.cmd(LogicalKeyboardKey.arrowRight, includeRepeats: false): () =>
        DesktopControls.next(ref),
    DesktopShell.cmd(LogicalKeyboardKey.arrowLeft, includeRepeats: false): () =>
        DesktopControls.previous(ref),
    // Skip back or forward by the seek step (Settings → Seek Step), what a
    // double-tap on the phones' player does.
    const SingleActivator(LogicalKeyboardKey.arrowRight, shift: true): () =>
        ref.read(playerProvider.notifier).seekForward(),
    const SingleActivator(LogicalKeyboardKey.arrowLeft, shift: true): () =>
        ref.read(playerProvider.notifier).seekBackward(),
    // Volume by 5%, and like the current song.
    DesktopShell.cmd(LogicalKeyboardKey.arrowUp): () {
      final n = ref.read(playerProvider.notifier);
      n.setVolume((ref.read(playerProvider).volume + 0.05).clamp(0.0, 1.0));
    },
    DesktopShell.cmd(LogicalKeyboardKey.arrowDown): () {
      final n = ref.read(playerProvider.notifier);
      n.setVolume((ref.read(playerProvider).volume - 0.05).clamp(0.0, 1.0));
    },
    DesktopShell.cmd(LogicalKeyboardKey.keyL, includeRepeats: false): () {
      if (ref.read(playerProvider).currentSong != null) {
        ref.read(playerProvider.notifier).toggleLike();
      }
    },
  };
}

/// [CallbackShortcuts] that leaves [DesktopShell.typingKey]s to a focused text
/// field. A shortcut above the app sees a key before the text input does, so
/// a plain CallbackShortcuts on Space ate every space typed into Search.
class TransportShortcuts extends StatelessWidget {
  const TransportShortcuts({super.key, required this.bindings, required this.child});

  final Map<ShortcutActivator, VoidCallback> bindings;
  final Widget child;

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final typing = DesktopShell.textFieldFocused();
    for (final entry in bindings.entries) {
      if (!entry.key.accepts(event, HardwareKeyboard.instance)) continue;
      if (typing && DesktopShell.typingKey(entry.key)) return KeyEventResult.ignored;
      entry.value();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) =>
      Focus(canRequestFocus: false, skipTraversal: true, onKeyEvent: _onKey, child: child);
}

/// The transport's actions, done as the phones' player page does them: in a
/// Listen Together session a play/pause becomes a schedule every device runs
/// on the same tick, and a skip a request to the host; a paused live stream is
/// started afresh rather than resumed (its buffered position is stale).
class DesktopControls {
  DesktopControls._();

  static void togglePlay(WidgetRef ref) {
    final state = ref.read(playerProvider);
    final song = state.currentSong;
    if (song != null && song.mediaKind == MediaKind.liveStream && !state.isPlaying) {
      ref.read(playerProvider.notifier).goLiveRadio();
      return;
    }
    if (ref.read(listenTogetherProvider.notifier).scheduleToggle()) return;
    // Deliberate user action (Space / play button): pass haptic:true so it can
    // cancel an in-flight load and mark a manual pause (haptics are a no-op on desktop).
    ref.read(playerProvider.notifier).togglePlay(haptic: true);
  }

  static void next(WidgetRef ref) {
    if (ref.read(listenTogetherProvider.notifier).requestSkip(next: true)) return;
    ref.read(playerProvider.notifier).playNext();
  }

  static void previous(WidgetRef ref) {
    if (ref.read(listenTogetherProvider.notifier).requestSkip(next: false)) return;
    ref.read(playerProvider.notifier).playPrevious();
  }
}

/// On a computer a mouse drags lists too: Flutter leaves the mouse out by
/// default, so a sideways shelf (Quick Picks, the home rails) could only be
/// moved with a trackpad. Computers only (see main.dart).
class DesktopScrollBehavior extends MaterialScrollBehavior {
  const DesktopScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => const {
    PointerDeviceKind.touch,
    PointerDeviceKind.mouse,
    PointerDeviceKind.trackpad,
    PointerDeviceKind.stylus,
  };
}
