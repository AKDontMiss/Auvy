import 'dart:async' show unawaited;
import 'dart:io' show HttpClient, HttpClientResponse, HttpStatus, InternetAddress, InternetAddressType;
import 'dart:typed_data';
import 'package:http/http.dart' as http;

/// Returns true iff [raw] is a valid public HTTP(S) URL:
/// - scheme is `https` (or `http`/`https` when [httpsOnly] is false),
/// - no embedded credentials (`userInfo`), no whitespace,
/// - host is not loopback, RFC1918 private, link-local / cloud metadata,
///   CGNAT, IPv6 ULA, unspecified (`0.0.0.0` / `::`), or `.local`/`.internal`.
bool isPublicHttpUrl(String raw, {bool httpsOnly = false}) {
  if (raw.isEmpty || raw.contains(RegExp(r'\s'))) return false;
  final uri = Uri.tryParse(raw);
  if (uri == null) return false;
  if (httpsOnly) {
    if (uri.scheme != 'https') return false;
  } else {
    if (uri.scheme != 'https' && uri.scheme != 'http') return false;
  }
  if (uri.userInfo.isNotEmpty) return false;
  final host = uri.host.toLowerCase();
  if (host.isEmpty) return false;
  if (_isPrivateOrLocalHost(host)) return false;
  return true;
}

bool _isPrivateOrLocalHost(String host) {
  // Strip IPv6 brackets and trailing DNS root dots (e.g. `localhost.`, `foo.local.`).
  var clean = (host.startsWith('[') && host.endsWith(']'))
      ? host.substring(1, host.length - 1)
      : host;
  clean = clean.replaceAll(RegExp(r'\.+$'), '');
  if (clean.isEmpty) return true;
  if (clean == 'localhost' ||
      clean.endsWith('.localhost') ||
      clean.endsWith('.local') ||
      clean.endsWith('.internal') ||
      clean == 'ip6-localhost' ||
      clean == 'ip6-loopback') {
    return true;
  }

  // Reject non-standard integer, hex, octal (leading zero like `0177.0.0.1`),
  // or shorthand dotted IPv4 literals (`127.1`) BEFORE InternetAddress.tryParse,
  // because Dart's parser accepts leading zeros as decimal while OS resolvers
  // treat them as octal.
  final labels = clean.split('.');
  if (labels.every((part) => RegExp(r'^(0x[0-9a-f]+|\d+)$').hasMatch(part))) {
    final isStrictFourDecimal = labels.length == 4 &&
        labels.every((part) =>
            RegExp(r'^(0|[1-9]\d{0,2})$').hasMatch(part));
    if (!isStrictFourDecimal) return true;
  }

  final ip = InternetAddress.tryParse(clean);
  if (ip == null) return false;
  return _isPrivateIp(ip);
}

bool _isPrivateIp(InternetAddress ip) {
  final raw = ip.rawAddress;
  if (ip.type == InternetAddressType.IPv4 && raw.length == 4) {
    return _isPrivateIpv4Bytes(raw[0], raw[1], raw[2], raw[3]);
  }
  if (ip.type == InternetAddressType.IPv6 && raw.length == 16) {
    // Unspecified (::) or loopback (::1)
    var allZeroPrefix = true;
    for (var i = 0; i < 15; i++) {
      if (raw[i] != 0) {
        allZeroPrefix = false;
        break;
      }
    }
    if (allZeroPrefix && (raw[15] == 0 || raw[15] == 1)) return true;

    // IPv4-mapped IPv6 (::ffff:a.b.c.d) and IPv4-compatible IPv6 (::a.b.c.d)
    var isZero10 = true;
    for (var i = 0; i < 10; i++) {
      if (raw[i] != 0) {
        isZero10 = false;
        break;
      }
    }
    if (isZero10 &&
        ((raw[10] == 0xff && raw[11] == 0xff) ||
            (raw[10] == 0x00 && raw[11] == 0x00))) {
      return _isPrivateIpv4Bytes(raw[12], raw[13], raw[14], raw[15]);
    }

    // NAT64 well-known prefix (64:ff9b::/96) embedding an IPv4 address
    if (raw[0] == 0x00 &&
        raw[1] == 0x64 &&
        raw[2] == 0xff &&
        raw[3] == 0x9b &&
        raw[4] == 0 &&
        raw[5] == 0 &&
        raw[6] == 0 &&
        raw[7] == 0 &&
        raw[8] == 0 &&
        raw[9] == 0 &&
        raw[10] == 0 &&
        raw[11] == 0) {
      return _isPrivateIpv4Bytes(raw[12], raw[13], raw[14], raw[15]);
    }

    // 6to4 (2002::/16) embedding an IPv4 address in bytes 2..5
    if (raw[0] == 0x20 && raw[1] == 0x02) {
      return _isPrivateIpv4Bytes(raw[2], raw[3], raw[4], raw[5]);
    }

    // Unique local fc00::/7
    if ((raw[0] & 0xfe) == 0xfc) return true;
    // Link-local fe80::/10
    if (raw[0] == 0xfe && (raw[1] & 0xc0) == 0x80) return true;
    // Deprecated site-local fec0::/10
    if (raw[0] == 0xfe && (raw[1] & 0xc0) == 0xc0) return true;
    // Multicast ff00::/8
    if (raw[0] == 0xff) return true;
  }
  return false;
}

bool _isPrivateIpv4Bytes(int a, int b, int c, int d) {
  if (a == 0) return true; // 0.0.0.0/8 ("this network")
  if (a == 10) return true; // 10.0.0.0/8 (RFC 1918)
  if (a == 127) return true; // 127.0.0.0/8 (loopback)
  if (a == 169 && b == 254) return true; // 169.254.0.0/16 (link-local / metadata)
  if (a == 172 && b >= 16 && b <= 31) return true; // 172.16.0.0/12 (RFC 1918)
  if (a == 192 && b == 168) return true; // 192.168.0.0/16 (RFC 1918)
  if (a == 100 && b >= 64 && b <= 127) return true; // 100.64.0.0/10 (CGNAT)
  if (a == 198 && (b == 18 || b == 19)) return true; // 198.18.0.0/15 (benchmark)
  if (a >= 224) return true; // Multicast & reserved
  return false;
}

/// Fetches [uri] with [client] and reads up to [maxBytes] of response body.
/// Validates the initial URL and every redirect hop with [isPublicHttpUrl] so
/// a 3xx `Location` cannot pivot to loopback, RFC1918, or cloud metadata IPs.
/// Returns `null` if status != 200 or the body exceeds [maxBytes].
/// Whether [host] resolves only to public addresses.
///
/// [isPublicHttpUrl] reads the URL's text, so a name that resolves into the
/// home network (`10.0.0.1.nip.io`, or any attacker's DNS record) passes it.
/// This asks DNS too. A failed lookup is not a refusal: the request that
/// follows fails the same way. Answers are remembered briefly, so a page of
/// covers from one CDN costs one lookup. It narrows, but cannot close, DNS
/// rebinding (the connection resolves again).
Future<bool> hostResolvesPublic(String host) async {
  final h = host.toLowerCase();
  if (h.isEmpty) return false;
  if (InternetAddress.tryParse(h.replaceAll(RegExp(r'^\[|\]$'), '')) != null) {
    return !_isPrivateOrLocalHost(h); // a literal address: the text says it all
  }
  final now = DateTime.now().millisecondsSinceEpoch;
  final hit = _resolvedHosts[h];
  if (hit != null && now - hit.$2 < 5 * 60 * 1000) return hit.$1;
  bool public = true;
  try {
    final addrs = await InternetAddress.lookup(h).timeout(const Duration(seconds: 5));
    public = addrs.isNotEmpty && !addrs.any(_isPrivateIp);
  } catch (_) {
    return true;
  }
  if (_resolvedHosts.length > 256) _resolvedHosts.clear();
  _resolvedHosts[h] = (public, now);
  return public;
}

final Map<String, (bool, int)> _resolvedHosts = {};

Future<Uint8List?> readHttpBytesBounded(
  http.Client client,
  Uri uri, {
  required int maxBytes,
  Map<String, String>? headers,
  Duration timeout = const Duration(seconds: 15),
  int maxRedirects = 5,
}) async {
  var current = uri;
  var startedHttps = current.scheme == 'https';
  for (var hop = 0; hop <= maxRedirects; hop++) {
    if (!isPublicHttpUrl(current.toString())) return null;
    if (!await hostResolvesPublic(current.host)) return null;
    final req = http.Request('GET', current)..followRedirects = false;
    // Only to the exact origin they were meant for (scheme + host + port):
    // a redirect to another host, port, or plaintext HTTP must never receive
    // a token or cookie meant for the initial origin.
    final sameOrigin = current.scheme == uri.scheme &&
        current.host.toLowerCase() == uri.host.toLowerCase() &&
        current.port == uri.port;
    if (headers != null && sameOrigin) req.headers.addAll(headers);
    final streamed = await client.send(req).timeout(timeout);
    if (streamed.statusCode >= 300 && streamed.statusCode < 400) {
      await streamed.stream.drain<void>().catchError((_) {});
      final location = streamed.headers['location'];
      if (location == null || location.isEmpty || hop == maxRedirects) {
        return null;
      }
      final next = current.resolve(location);
      if (startedHttps && next.scheme != 'https') return null;
      if (next.scheme == 'https') startedHttps = true;
      current = next;
      continue;
    }
    if (streamed.statusCode != 200) {
      await streamed.stream.drain<void>().catchError((_) {});
      return null;
    }
    return readStreamedBytesBounded(streamed, maxBytes: maxBytes, timeout: timeout);
  }
  return null;
}

/// Reads up to [maxBytes] from an already-opened [http.StreamedResponse],
/// aborting mid-stream if the body exceeds [maxBytes] (returns empty/null).
Future<Uint8List?> readStreamedBytesBounded(
  http.StreamedResponse streamed, {
  required int maxBytes,
  Duration timeout = const Duration(seconds: 15),
}) async {
  final declared = streamed.contentLength;
  if (declared != null && declared > maxBytes) {
    final sub = streamed.stream.listen((_) {});
    await sub.cancel();
    return null;
  }
  final builder = BytesBuilder(copy: false);
  var total = 0;
  await for (final chunk in streamed.stream.timeout(timeout)) {
    total += chunk.length;
    if (total > maxBytes) {
      return null;
    }
    builder.add(chunk);
  }
  return builder.takeBytes();
}

/// Checks whether [bytes] starts with PNG, JPEG, WebP, or GIF magic bytes.
bool isValidImageMagic(List<int> bytes) {
  if (bytes.length < 12) return false;
  // PNG: 89 50 4E 47 0D 0A 1A 0A
  if (bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47 &&
      bytes[4] == 0x0D &&
      bytes[5] == 0x0A &&
      bytes[6] == 0x1A &&
      bytes[7] == 0x0A) {
    return true;
  }
  // JPEG: FF D8 FF
  if (bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) {
    return true;
  }
  // WebP: RIFF....WEBP
  if (bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    return true;
  }
  // GIF: GIF87a / GIF89a
  if (bytes[0] == 0x47 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x38 &&
      (bytes[4] == 0x37 || bytes[4] == 0x39) &&
      bytes[5] == 0x61) {
    return true;
  }
  return false;
}


/// Where a radio or direct stream really plays from, or null when it must not
/// be played: the desktop player (mpv) follows redirects itself, unchecked, so
/// they are followed here first, as Android's radio client does. Every hop must
/// look public and resolve to public addresses; https may not hand off to
/// plain http (http to https is fine). Nothing of a 200 body is read.
/// Like [hostResolvesPublic], this narrows DNS rebinding but cannot close it:
/// mpv resolves the final host again.
Future<String?> resolvePublicStreamUrl(String url,
    {String? userAgent, Future<String?> Function(Uri)? redirectOf}) async {
  // Where a station's redirects led, for an hour: the walk waits for the
  // server's first response (about a second for Icecast), so a station played
  // again starts at once. Its host is still checked against DNS every time.
  final now = DateTime.now().millisecondsSinceEpoch;
  final hit = redirectOf == null ? _walkedStreams[url] : null;
  if (hit != null && now - hit.$2 < 3600 * 1000) {
    final end = Uri.tryParse(hit.$1);
    return end != null && await hostResolvesPublic(end.host) ? hit.$1 : null;
  }
  final end = await _walkPublicStream(url, userAgent: userAgent, redirectOf: redirectOf);
  if (end != null && redirectOf == null) {
    if (_walkedStreams.length > 64) _walkedStreams.clear();
    _walkedStreams[url] = (end, now);
  }
  return end;
}

/// Evicts cached redirect entries starting at or ending at [url] when playback
/// fails (e.g. an expired signed CDN URL for a podcast or radio stream).
void invalidateResolvedStreamUrl(String url) {
  if (url.isEmpty) return;
  _walkedStreams.removeWhere((k, v) => k == url || v.$1 == url);
}

final Map<String, (String, int)> _walkedStreams = {};

Future<String?> _walkPublicStream(String url,
    {String? userAgent, Future<String?> Function(Uri)? redirectOf}) async {
  var current = Uri.tryParse(url);
  if (current == null || !isPublicHttpUrl(url)) return null;
  var startedHttps = current.scheme == 'https';
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  try {
    for (var hop = 0; hop <= 10; hop++) {
      if (!await hostResolvesPublic(current!.host)) return null;
      final location = await (redirectOf ?? (u) => _redirectOf(client, u, userAgent))(current);
      // Not a redirect: the stream itself, handed to mpv without reading it.
      if (location == null) return current.toString();
      final next = current.resolve(location);
      if (startedHttps && next.scheme != 'https') return null;
      if (!isPublicHttpUrl(next.toString())) return null;
      if (next.scheme == 'https') startedHttps = true;
      current = next;
    }
    return null; // too many redirects
  } catch (_) {
    // Unreachable or too slow: refused, as on Android. Handing mpv the URL
    // anyway would let it follow the redirects this couldn't check.
    return null;
  } finally {
    client.close(force: true);
  }
}

/// The Location of a redirect at [uri], or null when it answers otherwise.
Future<String?> _redirectOf(HttpClient client, Uri uri, String? userAgent) async {
  final req = await client.getUrl(uri).timeout(const Duration(seconds: 15));
  req.followRedirects = false;
  if (userAgent != null && userAgent.isNotEmpty) req.headers.set('User-Agent', userAgent);
  final HttpClientResponse res = await req.close().timeout(const Duration(seconds: 15));
  final location = res.headers.value('location');
  // Neither a redirect's short body nor the stream is read here.
  final sub = res.listen(null, onError: (_) {});
  unawaited(sub.cancel().catchError((_) {}));
  // Dart's HttpClientResponse.isRedirect covers 301/302/303/307 but omits
  // 308 Permanent Redirect; treat 308 as a redirect too so it is checked.
  final isRedir = res.isRedirect || res.statusCode == HttpStatus.permanentRedirect;
  return isRedir ? location : null;
}
