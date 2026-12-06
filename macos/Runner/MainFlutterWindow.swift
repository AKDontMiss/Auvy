import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  /// The channels the runner answers itself (the rest are Dart hosts or
  /// plugins; see lib/core/desktop/desktop_platform.dart).
  private var cookies: AuvyCookies?
  private var windowChannel: AuvyWindowChannel?
  private var alerts: AuvyAlerts?
  private var updater: AuvyMacUpdater?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController

    // A first window of a comfortable size, centred; after that macOS
    // restores the size and place the user left it at.
    self.title = "Auvy"
    self.minSize = NSSize(width: 800, height: 560)
    self.setContentSize(NSSize(width: 1280, height: 800))
    self.center()
    self.setFrameAutosaveName("AuvyMainWindow")
    // Kept when closed, so the Dock icon can bring it back (AppDelegate).
    self.isReleasedWhenClosed = false

    RegisterGeneratedPlugins(registry: flutterViewController)
    let messenger = flutterViewController.engine.binaryMessenger
    cookies = AuvyCookies(messenger: messenger, window: self)
    windowChannel = AuvyWindowChannel(messenger: messenger, window: self)
    alerts = AuvyAlerts(messenger: messenger)
    updater = AuvyMacUpdater(messenger: messenger)

    super.awakeFromNib()
  }
}
