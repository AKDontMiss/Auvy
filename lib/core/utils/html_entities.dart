/// Turns HTML character references in feed and page text into the characters
/// they stand for: the named ones such text uses (quotes, dashes, spaces,
/// accents) and every numeric one (`&#8217;`, `&#x2019;`).
///
/// One pass over the text, so an escaped reference (`&amp;rsquo;`) comes out
/// as the literal text `&rsquo;` rather than being decoded twice. A reference
/// it does not know is left as it is.
String decodeHtmlEntities(String text) {
  if (!text.contains('&')) return text;
  return text.replaceAllMapped(_reference, (m) {
    final body = m[1]!;
    if (body.startsWith('#')) {
      final hex = body.length > 1 && (body[1] == 'x' || body[1] == 'X');
      final code = int.tryParse(body.substring(hex ? 2 : 1), radix: hex ? 16 : 10);
      // Not a character (out of range, a surrogate half or NUL): kept as text.
      if (code == null || code <= 0 || code > 0x10FFFF || (code >= 0xD800 && code <= 0xDFFF)) {
        return m[0]!;
      }
      return String.fromCharCode(code);
    }
    return _named[body] ?? m[0]!;
  });
}

final RegExp _reference = RegExp(r'&(#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[a-zA-Z][a-zA-Z0-9]{1,31});');

const Map<String, String> _named = {
  'amp': '&', 'lt': '<', 'gt': '>', 'quot': '"', 'apos': "'",
  'nbsp': ' ', 'ensp': ' ', 'emsp': ' ', 'thinsp': ' ',
  'rsquo': '’', 'lsquo': '‘', 'rdquo': '”', 'ldquo': '“',
  'sbquo': '‚', 'bdquo': '„', 'prime': '′', 'Prime': '″',
  'raquo': '»', 'laquo': '«', 'rsaquo': '›', 'lsaquo': '‹',
  'mdash': '—', 'ndash': '–', 'hellip': '…', 'middot': '·', 'bull': '•',
  'copy': '©', 'reg': '®', 'trade': '™', 'deg': '°', 'times': '×', 'divide': '÷',
  'euro': '€', 'pound': '£', 'yen': '¥', 'cent': '¢', 'sect': '§', 'para': '¶',
  'frac12': '½', 'frac14': '¼', 'frac34': '¾', 'plusmn': '±',
  'iexcl': '¡', 'iquest': '¿', 'shy': '',
  'aacute': 'á', 'Aacute': 'Á', 'agrave': 'à', 'Agrave': 'À', 'acirc': 'â', 'Acirc': 'Â',
  'auml': 'ä', 'Auml': 'Ä', 'aring': 'å', 'Aring': 'Å', 'atilde': 'ã', 'Atilde': 'Ã',
  'aelig': 'æ', 'AElig': 'Æ', 'ccedil': 'ç', 'Ccedil': 'Ç',
  'eacute': 'é', 'Eacute': 'É', 'egrave': 'è', 'Egrave': 'È', 'ecirc': 'ê', 'Ecirc': 'Ê',
  'euml': 'ë', 'Euml': 'Ë', 'iacute': 'í', 'Iacute': 'Í', 'igrave': 'ì', 'Igrave': 'Ì',
  'icirc': 'î', 'Icirc': 'Î', 'iuml': 'ï', 'Iuml': 'Ï', 'ntilde': 'ñ', 'Ntilde': 'Ñ',
  'oacute': 'ó', 'Oacute': 'Ó', 'ograve': 'ò', 'Ograve': 'Ò', 'ocirc': 'ô', 'Ocirc': 'Ô',
  'ouml': 'ö', 'Ouml': 'Ö', 'otilde': 'õ', 'Otilde': 'Õ', 'oslash': 'ø', 'Oslash': 'Ø',
  'uacute': 'ú', 'Uacute': 'Ú', 'ugrave': 'ù', 'Ugrave': 'Ù', 'ucirc': 'û', 'Ucirc': 'Û',
  'uuml': 'ü', 'Uuml': 'Ü', 'yacute': 'ý', 'Yacute': 'Ý', 'yuml': 'ÿ', 'szlig': 'ß',
};
