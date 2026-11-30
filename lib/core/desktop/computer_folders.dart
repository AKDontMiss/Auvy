import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:path_provider_windows/path_provider_windows.dart';

/// Where Auvy keeps things on a computer (Windows and the Mac).
///
/// path_provider's "documents" is the user's own Documents folder there, not an
/// app-private one as on the phones, so the app's private data (the audio cache,
/// cover overrides, internal files) goes under Application Support instead, and
/// the files meant to be found go where people look for them: downloads in
/// Music/Auvy (as Android's Music/Auvy), backups and diagnostics in
/// Downloads/Auvy.
class ComputerFolders {
  ComputerFolders._();

  static final PathProviderWindows _known = PathProviderWindows();

  /// FOLDERID_Music.
  static const String _musicFolderId = '{4BD8D571-6D19-48D3-BE97-422220080E43}';

  static String get _home =>
      Platform.environment[Platform.isWindows ? 'USERPROFILE' : 'HOME'] ?? '';

  /// The user's Music folder (on Windows wherever it was moved to, e.g. into
  /// OneDrive).
  static Future<Directory> music() async {
    if (!Platform.isWindows) return Directory('$_home/Music');
    String? path;
    try {
      path = await _known.getPath(_musicFolderId);
    } catch (_) {}
    return Directory(path ?? '$_home\\Music');
  }

  /// Downloaded songs: Music/Auvy.
  static Future<Directory> downloads() async =>
      Directory('${(await music()).path}${Platform.pathSeparator}Auvy');

  /// The user's Downloads folder.
  static Future<Directory> userDownloads() async =>
      (await getDownloadsDirectory()) ??
      Directory('$_home${Platform.pathSeparator}Downloads');

  /// App-private data, the counterpart of the phones' private Documents.
  static Future<Directory> private() => getApplicationSupportDirectory();

  /// App-private caches: %LOCALAPPDATA%\Auvy\Auvy on Windows, Library/Caches
  /// on the Mac. Local, not Roaming like [private]: a roaming Windows profile
  /// copies Roaming to every PC the user signs in to, and a cache of hundreds
  /// of MB has no place there.
  static Future<Directory> cache() => getApplicationCacheDirectory();
}
