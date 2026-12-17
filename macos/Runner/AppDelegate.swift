import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  /// Closing the window keeps the music playing, as the Music app does (and as
  /// Windows keeps Auvy in the notification area); the Dock icon brings the
  /// window back, and Quit ends it.
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return false
  }

  override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !flag {
      for window in sender.windows where window is MainFlutterWindow {
        if window.isMiniaturized { window.deminiaturize(self) }
        window.makeKeyAndOrderFront(self)
      }
    }
    return true
  }

  override func application(_ application: NSApplication, open urls: [URL]) {
    for url in urls where url.scheme?.lowercased() == "auvy" {
      AuvyWindowChannel.deliverExternalUrl(url.absoluteString)
    }
    for window in application.windows where window is MainFlutterWindow {
      if window.isMiniaturized { window.deminiaturize(self) }
      window.makeKeyAndOrderFront(self)
    }
    application.activate(ignoringOtherApps: true)
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
