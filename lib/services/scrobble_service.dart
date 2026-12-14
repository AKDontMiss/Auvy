import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:auvy/core/utils/safe_network.dart';
import 'package:auvy/data/dummy_data.dart';
import 'package:auvy/logic/media_kind.dart';
import 'package:auvy/logic/session_cookie_manager.dart' show appSecureStorage;
import 'package:auvy/services/http_pool.dart';
import 'package:auvy/services/listening_policy.dart';

/// Scrobbling to **ListenBrainz**, MusicBrainz's open listening history.
///
/// Chosen over Last.fm scrobbling because it needs only a user token: no
/// request signing and no API secret that would have to ship in the app.
///
/// Off unless a token is entered. With no token nothing is sent or recorded,
/// since this shares what you listen to with a third party.
class ScrobbleService {
  ScrobbleService._();
  static final ScrobbleService instance = ScrobbleService._();

  static const String _endpoint = 'https://api.listenbrainz.org/1/submit-listens';
  static const String _validate = 'https://api.listenbrainz.org/1/validate-token';

  /// Secure storage, not SharedPreferences: this is a credential that can write
  /// to someone's account. Same store the YouTube cookies use.
  static const String _kToken = 'auvy_listenbrainz_token';

  String? _token;
  bool _loaded = false;
  Future<void>? _loadFuture;
  int _tokenGen = 0;

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    final existing = _loadFuture;
    if (existing != null) {
      await existing;
      return;
    }
    final gen = _tokenGen;
    final load = () async {
      try {
        final stored = await appSecureStorage.read(key: _kToken);
        if (_tokenGen == gen) _token = stored;
      } catch (_) {
        if (_tokenGen == gen) _token = null;
      } finally {
        _loaded = true;
      }
    }();
    _loadFuture = load;
    try {
      await load;
    } finally {
      if (identical(_loadFuture, load)) _loadFuture = null;
    }
  }

  bool get isEnabled => (_token ?? '').isNotEmpty;

  Future<String?> readToken() async {
    await ensureLoaded();
    return _token;
  }

  Future<void> setToken(String? token) async {
    _tokenGen++;
    final t = token?.trim();
    _token = (t == null || t.isEmpty) ? null : t;
    _loaded = true;
    try {
      if (_token == null) {
        await appSecureStorage.delete(key: _kToken);
      } else {
        await appSecureStorage.write(key: _kToken, value: _token!);
      }
    } catch (_) {}
  }

  static final RegExp _ytVideoIdRe = RegExp(r'^[A-Za-z0-9_-]{11}$');

  /// Check a token before saving it, so a typo surfaces immediately instead of
  /// silently dropping every listen. [user] is the user name when the token is
  /// valid. [reached] says ListenBrainz answered: offline, a timeout or a
  /// server error is not a rejection, and must not be reported as one.
  Future<({String? user, bool reached})> validate(String token) async {
    final clean = token.trim();
    if (clean.isEmpty || clean.contains('\r') || clean.contains('\n')) {
      return (user: null, reached: true);
    }
    if (ListeningPolicy.offlineMode) return (user: null, reached: false);
    try {
      final req = http.Request('GET', Uri.parse(_validate))
        ..followRedirects = false
        ..headers['Authorization'] = 'Token $clean';
      final streamed = await HttpPool().getClient().send(req).timeout(const Duration(seconds: 8));
      if (streamed.statusCode != 200) {
        await streamed.stream.drain<void>().catchError((_) {});
        // 4xx is ListenBrainz saying no; anything else is it not answering.
        final said = streamed.statusCode >= 400 && streamed.statusCode < 500;
        return (user: null, reached: said);
      }
      final bytes = await readStreamedBytesBounded(streamed, maxBytes: 256 * 1024);
      if (bytes == null) return (user: null, reached: false);
      final j = jsonDecode(utf8.decode(bytes, allowMalformed: true)) as Map<String, dynamic>;
      if (j['valid'] == true) {
        return (user: (j['user_name'] ?? '').toString(), reached: true);
      }
      return (user: null, reached: true);
    } catch (_) {
      return (user: null, reached: false);
    }
  }

  /// A completed listen, submitted once the play has passed Auvy's listen
  /// threshold (see the position handler in player_system).
  ///
  /// `listened_at` is the START of the listen, which is what ListenBrainz
  /// expects — not the moment the threshold was crossed. Passing the crossing
  /// time would file every listen ~30s late and misorder tracks played back to
  /// back.
  Future<void> submitListen(Song song, {DateTime? startedAt}) =>
      _post(song, playingNow: false, startedAt: startedAt);

  /// Optional "playing now" ping. Not persisted by ListenBrainz — it only
  /// populates the user's now-playing panel and expires on its own.
  Future<void> submitPlayingNow(Song song) => _post(song, playingNow: true);

  /// Whether [song] carries a real artist credit rather than the UI's
  /// 'Unknown Artist' placeholder.
  static bool hasScrobbleableArtist(Song song) {
    final raw = song.artist.trim();
    final rawLower = raw.toLowerCase();
    if (raw.isNotEmpty && rawLower != 'unknown artist' && rawLower != 'unknown') {
      return true;
    }
    return song.artists.any((a) {
      final n = a.name.trim().toLowerCase();
      return n.isNotEmpty && n != 'unknown artist' && n != 'unknown';
    });
  }

  /// Builds the ListenBrainz `track_metadata` payload for [song], or null when
  /// [song] should not be scrobbled (radio, podcast, audiobook, placeholder, or
  /// untagged local file).
  static Map<String, dynamic>? buildTrackMetadata(Song song) {
    if (song.mediaKind != MediaKind.music) return null;
    if (song.id.startsWith('http') ||
        song.id.startsWith('onb_') ||
        song.id.startsWith('dummy')) {
      return null;
    }
    final title = song.title.trim();
    if (title.isEmpty || !hasScrobbleableArtist(song)) return null;
    final artist = song.displayArtist.trim();
    final isLocal = song.id.startsWith('local_');

    return <String, dynamic>{
      'artist_name': artist,
      'track_name': title,
      if (song.albumTitle.trim().isNotEmpty &&
          song.albumTitle.trim().toLowerCase() != 'podcast')
        'release_name': song.albumTitle.trim(),
      'additional_info': {
        'media_player': 'Auvy',
        'submission_client': 'Auvy',
        if (!isLocal && _ytVideoIdRe.hasMatch(song.id)) ...{
          'music_service': 'youtube.com',
          // The video id, so a listen can be traced back to what was played.
          'origin_url': 'https://music.youtube.com/watch?v=${song.id}',
        },
      },
    };
  }

  Future<void> _post(Song song, {required bool playingNow, DateTime? startedAt}) async {
    await ensureLoaded();
    final token = _token;
    if (token == null || token.isEmpty || token.contains('\r') || token.contains('\n')) return;
    if (ListeningPolicy.historyPaused || ListeningPolicy.offlineMode) return;

    // Radio streams, podcasts, audiobooks and untagged local files are filtered
    // here rather than sent to ListenBrainz.
    final meta = buildTrackMetadata(song);
    if (meta == null) return;

    final payload = <String, dynamic>{'track_metadata': meta};
    if (!playingNow) {
      payload['listened_at'] =
          (startedAt ?? DateTime.now()).millisecondsSinceEpoch ~/ 1000;
    }

    try {
      final req = http.Request('POST', Uri.parse(_endpoint))
        ..followRedirects = false
        ..headers['Authorization'] = 'Token $token'
        ..headers['Content-Type'] = 'application/json'
        ..body = jsonEncode({
          'listen_type': playingNow ? 'playing_now' : 'single',
          'payload': [payload],
        });
      final streamed = await HttpPool().getClient().send(req).timeout(const Duration(seconds: 10));
      await streamed.stream.drain<void>().catchError((_) {});
      // Deliberately no retry queue and no error surfacing. A dropped scrobble is
      // a cosmetic loss; retrying in the background would mean persisting a queue
      // of everything the user listened to, which is more data at rest than the
      // feature is worth, and failures must never interrupt playback.
    } catch (_) {}
  }
}
