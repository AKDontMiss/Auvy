import 'dart:io' show Platform;

/// Paths on this device, on every platform the app runs on.
///
/// The app's path checks were written for Android and iOS, where an absolute
/// path starts with '/' and '/' separates its parts. On Windows an absolute
/// path starts with a drive letter (`C:\`) or `\\` (a network share), and
/// either slash separates, so a test for a leading '/' read every Windows path
/// as a web address. On the phones both functions answer exactly as the old
/// checks did.
// Only local drive-letter paths (e.g. C:\...) count as local Windows paths.
// UNC / network shares (\\server\share) and device paths (\\.\, \\?\) are
// intentionally excluded so untrusted metadata can never trigger outbound SMB
// authentication (Net-NTLMv2 leak).
final RegExp _windowsDriveAbsolute = RegExp(r'^[A-Za-z]:[\\/]');
final RegExp _uncOrDevicePath = RegExp(r'^(\\\\|//)');
final RegExp _anySlash = RegExp(r'[\\/]');

/// Whether [path] is a Windows UNC share (`\\host\share`) or device path.
bool isUncOrDevicePath(String path) => _uncOrDevicePath.hasMatch(path);

/// Whether [path] is a local absolute path on this device (excludes UNC shares).
bool isLocalAbsolutePath(String path) {
  if (path.isEmpty || isUncOrDevicePath(path)) return false;
  if (path.startsWith('/')) return true;
  return Platform.isWindows && _windowsDriveAbsolute.hasMatch(path);
}

/// The last part of [path]: its file name.
String localFileName(String path) =>
    Platform.isWindows ? path.split(_anySlash).last : path.split('/').last;
