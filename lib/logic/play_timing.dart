/// Measures how long a play takes from the tap to sound, split into fetching
/// the stream link and buffering. A diagnostic only: it writes one log line
/// per play ("tap-to-sound") and changes nothing about playback.
class PlayTiming {
  PlayTiming._();

  static String? _id;
  static int _tapAt = 0;
  static int _resolvedAt = 0;

  static int get _now => DateTime.now().millisecondsSinceEpoch;

  /// A play of [id] was asked for.
  static void tapped(String id) {
    _id = id;
    _tapAt = _now;
    _resolvedAt = 0;
  }

  /// The stream link for [id] has been fetched.
  static void resolved(String id) {
    if (id == _id && _resolvedAt == 0) _resolvedAt = _now;
  }

  /// Sound started. Logs once per tap.
  static void sounding() {
    final id = _id;
    if (id == null) return;
    _id = null;
    final total = _now - _tapAt;
    final link = _resolvedAt == 0 ? null : _resolvedAt - _tapAt;
    final buffer = _resolvedAt == 0 ? null : total - link!;
    print('tap-to-sound $id: ${total}ms'
        '${link == null ? ' (no link fetched: local or cached)' : ' (link ${link}ms, buffer ${buffer}ms)'}');
  }
}
