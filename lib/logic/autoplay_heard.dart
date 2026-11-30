import 'package:shared_preferences/shared_preferences.dart';

/// The songs that played only because autoplay picked them, so Home's
/// "Listen again" can leave them out: it shows what the listener came back
/// to, and a suggestion heard once in the background is not that. A song
/// leaves the set when the listener chooses it (PlayerNotifier.playSong);
/// Home also keeps one that is liked or played again.
///
/// Kept in prefs under the `intel_` prefix, so an account switch wipes it
/// with the rest of the taste data. The newest [_cap] are kept.
class AutoplayHeard {
  AutoplayHeard._();

  static const String _key = 'intel_autoplay_heard';
  static const int _cap = 300;

  /// Oldest first, for trimming to [_cap].
  static final List<String> _order = [];
  static final Set<String> _ids = {};
  static Future<void>? _loading;

  /// Reads the saved set once. Safe to call repeatedly.
  static Future<void> load() => _loading ??= _read();

  static Future<void> _read() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList(_key) ?? const [];
      // Marks made before the read finished come after the saved ones.
      final pending = [..._order];
      _order
        ..clear()
        ..addAll(saved.where((id) => !pending.contains(id)))
        ..addAll(pending);
      _ids
        ..clear()
        ..addAll(_order);
    } catch (_) {}
  }

  static bool contains(String id) => _ids.contains(id);

  static void mark(String id) {
    if (id.isEmpty || _ids.contains(id)) return;
    _ids.add(id);
    _order.add(id);
    while (_order.length > _cap) {
      _ids.remove(_order.removeAt(0));
    }
    _save();
  }

  static void clear(String id) {
    if (!_ids.remove(id)) return;
    _order.remove(id);
    _save();
  }

  /// Forgets everything in memory, for an account switch (prefs are wiped by
  /// the account's own wipe) and for tests.
  static void reset() {
    _ids.clear();
    _order.clear();
    _loading = null;
  }

  static Future<void> _save() async {
    await load();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_key, List.of(_order));
    } catch (_) {}
  }
}
