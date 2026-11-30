import 'package:flutter/animation.dart';
import 'package:flutter/painting.dart';

/// The app's shared design values, for the phones and the computer alike:
/// three text roles from one graphite ramp, hairlines and surface steps, one
/// easing curve, and the type steps. The chrome stays neutral so the covers
/// and the accent carry the colour; the accent marks only the selection, the
/// primary control and the song playing.
///
/// A screen that both layouts show reads its values from here rather than
/// typing its own, so a change lands on both at once.
class AuvyTokens {
  AuvyTokens._();

  // ── Text roles ───────────────────────────────────────────────────────
  // Secondary and muted stay readable over the player's backdrop (a cover
  // under a scrim), not only over black: on lighter covers the dimmer greys
  // this ramp had washed out.
  static const Color textPrimary = Color(0xFFEDEDED);
  static const Color textSecondary = Color(0xFFB8B8BD);
  static const Color textMuted = Color(0xFF9C9CA2);

  // ── Surfaces ─────────────────────────────────────────────────────────
  /// Borders and dividers: the primary text at 8%.
  static const Color hairline = Color(0x14EDEDED);

  /// A row under the pointer.
  static const Color hover = Color(0x0DFFFFFF);

  /// The selected or playing row, or a quiet control's fill: one surface
  /// step up.
  static const Color raised = Color(0x14FFFFFF);

  /// A card on a page: one surface step up with a hairline edge. Neutral, so
  /// the covers and the accent stay the colour on the screen.
  static BoxDecoration card({double radius = 16}) => BoxDecoration(
        color: raised,
        borderRadius: BorderRadius.all(Radius.circular(radius)),
        border: Border.all(color: hairline),
      );

  // ── Washes ───────────────────────────────────────────────────────────
  /// How strongly a page's header takes on the accent at the top (album,
  /// artist, playlist, section pages). None: pages sit on one flat backdrop,
  /// as Flow's do.
  static const double headerWash = 0.0;

  /// The accent in the app's backdrop: faint on the phones, fainter on a
  /// computer's large window, where a strong wash outshines the covers.
  static const double backdropTint = 0.10;
  static const double backdropTintWide = 0.06;

  // ── Motion ───────────────────────────────────────────────────────────
  /// The one curve for everything that moves.
  static const Curve ease = Cubic(0.22, 1, 0.36, 1);

  /// Hover, press and toggles.
  static const Duration quick = Duration(milliseconds: 150);

  /// Menus and popovers.
  static const Duration menu = Duration(milliseconds: 190);

  // ── Type ─────────────────────────────────────────────────────────────
  // Sizes from one scale, weights 400 to 600, sentence case, no tracking.
  // A screen that needs a size takes one of these rather than typing its own.

  /// A glyph-sized badge inside an icon (the A–B loop mark).
  static const double fontMicro = 8;

  /// Small badges and counters in a pill.
  static const double fontXxs = 10;
  static const double fontXs = 12;
  static const double fontSm = 13;
  static const double fontMd = 14;
  static const double fontLg = 16;
  static const double fontXl = 18;
  static const double font2xl = 20;
  static const double font3xl = 24;
  static const double font4xl = 28;

  /// Big figures (a count shown as the point of a card).
  static const double fontDisplay = 36;

  /// A page's title in its top bar ("Library", "Settings", "History"):
  /// Flow's, 22 at regular weight.
  static const TextStyle pageTitle =
      TextStyle(color: textPrimary, fontSize: 22, fontWeight: FontWeight.w400);

  /// Home's name line under the greeting: smaller than a page title, since
  /// the greeting is not a heading.
  static const TextStyle greetingName =
      TextStyle(color: textPrimary, fontSize: font3xl, fontWeight: FontWeight.w600);

  /// The quiet line that opens Home ("Good evening · Tuesday").
  static const TextStyle greeting =
      TextStyle(color: textSecondary, fontSize: fontMd, fontWeight: FontWeight.w500);

  /// A section's title on a page ("Quick picks").
  static const TextStyle sectionTitle =
      TextStyle(color: textPrimary, fontSize: font2xl, fontWeight: FontWeight.w600);

  /// A cover tile's title, beside or under the art.
  static const TextStyle tileTitle = TextStyle(
      color: textPrimary, fontSize: fontSm, fontWeight: FontWeight.w600, height: 1.15);

  /// A quiet text action beside a section's title ("See all").
  static const TextStyle textAction =
      TextStyle(color: textSecondary, fontSize: fontMd, fontWeight: FontWeight.w500);

  /// A small label under a title or a glyph ("Album", "Podcasts").
  static const TextStyle caption =
      TextStyle(color: textMuted, fontSize: fontXs, fontWeight: FontWeight.w500);

  /// The song's title in the player, on the phones and the computer alike.
  static const TextStyle playerTitle =
      TextStyle(color: textPrimary, fontSize: font3xl, fontWeight: FontWeight.w600);

  /// A sheet's own title ("Chapters", "Sleep timer").
  static const TextStyle sheetTitle =
      TextStyle(color: textPrimary, fontSize: fontXl, fontWeight: FontWeight.w600);

  /// Where the music comes from, above the player ("Playing from Jus Vibe").
  /// Primary, since it sits on the cover's backdrop where it is lightest.
  static const TextStyle playingFrom =
      TextStyle(color: textPrimary, fontSize: fontSm, fontWeight: FontWeight.w500);

  /// A panel's or page's own title.
  static const TextStyle panelTitle =
      TextStyle(color: textPrimary, fontSize: fontLg, fontWeight: FontWeight.w600);

  /// A group's name above its rows ("Pinned", "Now playing").
  static const TextStyle sectionLabel =
      TextStyle(color: textMuted, fontSize: fontSm, fontWeight: FontWeight.w500);

  /// A row's main line.
  static const TextStyle rowTitle =
      TextStyle(color: textPrimary, fontSize: fontMd, fontWeight: FontWeight.w500);

  /// A row's second line.
  static const TextStyle rowMeta =
      TextStyle(color: textSecondary, fontSize: fontXs, fontWeight: FontWeight.w400);

  /// A sentence standing on its own, like an empty state's message.
  static const TextStyle message =
      TextStyle(color: textSecondary, fontSize: fontLg, fontWeight: FontWeight.w400);

  /// Lengths, counts and other figures: muted and tabular, so columns align.
  static const TextStyle figure = TextStyle(
    color: textMuted,
    fontSize: fontXs,
    fontFeatures: [FontFeature.tabularFigures()],
  );
}
