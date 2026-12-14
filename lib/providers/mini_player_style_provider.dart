import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Styles the mini-player can take. A provider rather than a `ListeningPolicy`
/// static (where other appearance settings live) because the mini-player is on
/// screen while this is changed and must rebuild immediately. Saved by name, like
/// [SliderStyle], so a retired style's stored name falls back to [flow].
enum MiniPlayerStyle { flow, card, cover, fill }

/// Where a style draws playback progress.
enum MiniProgress {
  /// Hairline along the bottom edge.
  bottomLine,

  /// A ring around the play button: a pill's round ends would clip an edge
  /// line, and the ring puts progress where the thumb already is.
  ring,

  /// The whole surface fills from the left as the song plays.
  fill,

  /// A ring around the round cover (Flow's mini player).
  artRing,
}

/// What the surface is made of.
enum MiniSurface {
  /// Matte black with an accent-tinted edge and shadow, so it reads as lit.
  lit,

  /// The colour of the playing song's cover, darkened until white text reads.
  cover,

  /// Matte black with a grey edge and a plain shadow.
  plain,

  /// One surface step above the page in the accent's tone, with a soft
  /// shadow (Flow's mini player).
  tonal,
}

/// What each style is: its proportions, surface, controls and where progress
/// goes. One widget tree driven by this data, rather than four copies that
/// would drift apart.
class MiniPlayerMetrics {
  final double height;
  final double horizontalMargin;
  final double radius;
  final double artwork;

  /// Cover corner radius, before the user's cover corners setting scales it.
  final double artworkRadius;

  /// Corner radius comes from the height, making a true capsule.
  final bool pill;

  final MiniSurface surface;
  final MiniProgress progress;

  /// Heart button.
  final bool showLike;

  /// A next button beside play. Swiping still skips in every style.
  final bool showNext;

  /// The cover runs flush to the bar's left edge at full height instead of
  /// sitting inset as a small tile (Cover colour).
  final bool artFlush;

  const MiniPlayerMetrics({
    required this.height,
    required this.horizontalMargin,
    required this.radius,
    required this.artwork,
    required this.artworkRadius,
    required this.surface,
    required this.progress,
    this.pill = false,
    this.showLike = true,
    this.showNext = false,
    this.artFlush = false,
  });

  static MiniPlayerMetrics of(MiniPlayerStyle s) => switch (s) {
        // FLOW, the default (Flow's mini player): a round bar in the accent's
        // tone, the cover round inside a progress ring, a filled play button
        // and next.
        MiniPlayerStyle.flow => const MiniPlayerMetrics(
            height: 64,
            horizontalMargin: 12,
            radius: 32,
            artwork: 52,
            artworkRadius: 26,
            pill: true,
            surface: MiniSurface.tonal,
            progress: MiniProgress.artRing,
            showLike: false,
            showNext: true),
        // CARD: a raised panel, lighter than the page, washed with the accent
        // and lit from beneath. Inset cover, heart and play, hairline progress.
        MiniPlayerStyle.card => const MiniPlayerMetrics(
            height: 66,
            horizontalMargin: 14,
            radius: 20,
            artwork: 46,
            artworkRadius: 10,
            surface: MiniSurface.lit,
            progress: MiniProgress.bottomLine),
        // COVER COLOUR: the artwork runs flush down the left edge and bleeds
        // into a surface of its own colour; progress rings the play button.
        // Changes with every song.
        MiniPlayerStyle.cover => const MiniPlayerMetrics(
            height: 64,
            horizontalMargin: 12,
            radius: 16,
            artwork: 64,
            artworkRadius: 0,
            surface: MiniSurface.cover,
            progress: MiniProgress.ring,
            showLike: false,
            showNext: true,
            artFlush: true),
        // PROGRESS FILL: a slim, flat strip that fills with the accent as the
        // song plays, a bright edge marking where it is.
        MiniPlayerStyle.fill => const MiniPlayerMetrics(
            height: 56,
            horizontalMargin: 10,
            radius: 12,
            artwork: 40,
            artworkRadius: 8,
            surface: MiniSurface.plain,
            progress: MiniProgress.fill,
            showLike: false,
            showNext: true),
      };
}

extension MiniPlayerStyleLabel on MiniPlayerStyle {
  String get label => switch (this) {
        MiniPlayerStyle.flow => 'Flow',
        MiniPlayerStyle.card => 'Card',
        MiniPlayerStyle.cover => 'Cover colour',
        MiniPlayerStyle.fill => 'Fill',
      };

  String get blurb => switch (this) {
        MiniPlayerStyle.flow => 'Round, with the progress around the cover',
        MiniPlayerStyle.card => 'A raised panel with a glow in your accent',
        MiniPlayerStyle.cover => "The cover bleeds into its own colour",
        MiniPlayerStyle.fill => 'A slim strip that fills up as the song plays',
      };
}

class MiniPlayerStyleNotifier extends StateNotifier<MiniPlayerStyle> {
  MiniPlayerStyleNotifier() : super(MiniPlayerStyle.flow) {
    _load();
  }

  static const String _kName = 'mini_player_style_name';
  static const String _kFlowDefault = 'mini_player_flow_default_applied';

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final name = prefs.getString(_kName);
    if (name == null) return;
    // The constructor starts this and does not await it, so the notifier
    // can be disposed while this is still suspended — a provider rebuild
    // on sign-in or restore does exactly that. Writing state then throws
    // "Tried to use X after `dispose` was called" out of an async gap,
    // where nothing is there to catch it.
    if (!mounted) return;
    // "capsule" was replaced by Flow's bar, which is what it had become.
    if (name == 'capsule') {
      state = MiniPlayerStyle.flow;
      return;
    }
    // Flow's bar replaced Card as the standard: a Card saved before that
    // moves to it once. Picking Card again afterwards sticks.
    if (name == 'card' && prefs.getBool(_kFlowDefault) != true) {
      await prefs.setBool(_kFlowDefault, true);
      if (!mounted) return;
      state = MiniPlayerStyle.flow;
      await prefs.setString(_kName, MiniPlayerStyle.flow.name);
      return;
    }
    state = MiniPlayerStyle.values
        .firstWhere((s) => s.name == name, orElse: () => MiniPlayerStyle.flow);
  }

  Future<void> setStyle(MiniPlayerStyle s) async {
    state = s;
    final prefs = await SharedPreferences.getInstance();
    // A choice made after the switch to Flow's bar is the listener's own.
    await prefs.setBool(_kFlowDefault, true);
    await prefs.setString(_kName, s.name);
  }
}

final miniPlayerStyleProvider =
    StateNotifierProvider<MiniPlayerStyleNotifier, MiniPlayerStyle>((ref) {
  return MiniPlayerStyleNotifier();
});
