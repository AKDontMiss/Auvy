import 'package:flutter/material.dart';

/// The height [text] takes in [style] across [width], at most [maxLines]
/// lines, with the device's text scale. A collection page's header uses it to
/// size itself to its title, so a one-line title leaves no empty band above
/// the cover (Flow's pages sit right under their top bar).
double measuredTextHeight(BuildContext context, String text, TextStyle style,
    {required double width, int maxLines = 1}) {
  final painter = TextPainter(
    // Merged into the theme's body style, which a Text widget on a page
    // inherits (a Scaffold's Material sets it): a bare style lays out in the
    // engine's own default font, whose lines on the Mac are taller than the
    // theme's, and a header sized from it clipped its last line.
    text: TextSpan(
        text: text,
        style: (Theme.of(context).textTheme.bodyMedium ?? const TextStyle()).merge(style)),
    maxLines: maxLines,
    textDirection: TextDirection.ltr,
    textScaler: MediaQuery.textScalerOf(context),
  )..layout(maxWidth: width);
  final h = painter.height;
  painter.dispose();
  return h;
}
