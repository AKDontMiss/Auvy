/// Counts writes of the stored library made behind the library notifier (a
/// cloud restore, a backup file restore). The notifier remembers the count it
/// loaded at; a save from an older load would write the library it held
/// before the restore over the restored one, so it is refused and the
/// restored copy is loaded instead.
class LibraryBlobGen {
  LibraryBlobGen._();

  static int _value = 0;
  static int get value => _value;

  /// Call right after writing `auvy_library_data` from outside the notifier.
  static void bump() => _value++;
}
