import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {

  /// Held for the process's lifetime. The player owns the AVAudioSession, so
  /// letting it deallocate would silence the app.
  private var player: AuvyPlayer?
  private var cookies: AuvyCookies?
  private var systemChannels: AuvySystemChannels?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Install the notification delegate and action categories BEFORE
    // didFinishLaunchingWithOptions returns so background taps (e.g.
    // "I've refreshed" or What's New) are never missed by iOS.
    AuvyNotificationDelegate.installIfNeeded()
    AuvySystemChannels.registerSigningCategory()
    // What's New's check with Auvy closed. iOS needs the handler registered
    // before launch finishes, including a launch made only to run it.
    AuvyWhatsNewBackground.register()
    // The icon's long-press menu: Liked Songs, Weekly Discovery, Top 50, Search.
    AuvyCommands.installQuickActions()
    // Ensure legacy Bluetooth head units and wired remotes route transport events cleanly.
    application.beginReceivingRemoteControlEvents()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  /// Swiped away (or otherwise closed by iOS while running): the music stops
  /// with the app, so the widgets and Control Center must stop saying it plays.
  override func applicationWillTerminate(_ application: UIApplication) {
    AuvyNowPlayingStore.markStopped()
    super.applicationWillTerminate(application)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    // `native_player` is hand-rolled rather than a pub plugin, exactly as it is on
    // Android — and registering it is what tells Dart this engine HAS A SCREEN.
    // main() probes the channel before runApp and refuses to start the app when it
    // is missing, so without this line the app launches to a white screen.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "AuvyPlayer") {
      let messenger = registrar.messenger()
      player = AuvyPlayer(messenger: messenger)
      // Sign-in, and the cookies that prove it — see AuvyCookies.
      cookies = AuvyCookies(messenger: messenger)
      // Haptics, toast, region, window, icon, backup, folder, output, and honest
      // answers for the Android-only ones. See AuvySystemChannels.
      systemChannels = AuvySystemChannels(messenger: messenger)
      // Siri, Shortcuts, the widgets, Control Center, quick actions and auvy://
      // links. A scene plugin too, so quick actions and links reach it.
      AuvyCommands.shared.attach(messenger: messenger)
      registrar.addSceneDelegate(AuvyCommands.shared)
    }
  }
}
