import 'dart:io' show Platform;

/// Paths on this device, on every platform the app runs on.
///
/// The app's path checks were written for Android and iOS, where an absolute
/// path starts with '/' and '/' separates its parts. On Windows an absolute
/// path starts with a drive letter (`C:\`) or `\\` (a network share), and
/// either slash separates, so a test for a leading '/' read every Windows path
/// as a web address. On the phones both functions answer exactly as the old
/// checks did.
final RegExp _windowsAbsolute = RegExp(r'^([A-Za-z]:[\\/]|\\\\)');
final RegExp _anySlash = RegExp(r'[\\/]');

/// Whether [path] is an absolute path on this device.
bool isLocalAbsolutePath(String path) =>
    path.startsWith('/') || (Platform.isWindows && _windowsAbsolute.hasMatch(path));

/// The last part of [path]: its file name.
String localFileName(String path) =>
    Platform.isWindows ? path.split(_anySlash).last : path.split('/').last;
