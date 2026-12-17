import Cocoa
import FlutterMacOS
import UserNotifications

/// The Mac side of `com.auvy.app/tray` (on Windows the notification-area
/// icon, windows/runner/tray_icon.cpp): release alerts while Auvy runs.
///
///   notify {title, body} -> Bool   a notification in Notification Centre
///   openAlert (to Dart)            the user clicked one
///
/// Permission is asked once, the first time there is something to show.
final class AuvyAlerts: NSObject, UNUserNotificationCenterDelegate {

    private let channel: FlutterMethodChannel
    private let center = UNUserNotificationCenter.current()

    init(messenger: FlutterBinaryMessenger) {
        channel = FlutterMethodChannel(name: "com.auvy.app/tray", binaryMessenger: messenger)
        super.init()
        center.delegate = self
        channel.setMethodCallHandler { [weak self] call, result in
            guard let self = self else { result(false); return }
            switch call.method {
            case "permission":
                self.center.getNotificationSettings { settings in
                    let status: String
                    switch settings.authorizationStatus {
                    case .authorized, .provisional: status = "granted"
                    case .denied: status = "denied"
                    default: status = "undecided"
                    }
                    DispatchQueue.main.async { result(status) }
                }
            case "requestPermission":
                self.center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                    DispatchQueue.main.async { result(granted) }
                }
            case "notify":
                let args = call.arguments as? [String: Any] ?? [:]
                self.show(title: args["title"] as? String ?? "",
                          body: args["body"] as? String ?? "",
                          result: result)
            default:
                result(FlutterMethodNotImplemented)
            }
        }
    }

    private func show(title: String, body: String, result: @escaping FlutterResult) {
        center.getNotificationSettings { [weak self] settings in
            guard let self = self,
                  settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
                DispatchQueue.main.async { result(false) }
                return
            }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            // One alert at a time: a newer one replaces the one showing.
            let request = UNNotificationRequest(
                identifier: "auvy.release", content: content, trigger: nil)
            self.center.add(request) { error in
                DispatchQueue.main.async { result(error == nil) }
            }
        }
    }

    // Only present a banner when Auvy isn't the active foreground window (like
    // every other macOS app; in-app badge covers it while Auvy is focused).
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        if NSApp.isActive {
            completionHandler([])
        } else {
            completionHandler([.banner, .sound])
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            for window in NSApp.windows where window is MainFlutterWindow {
                if window.isMiniaturized { window.deminiaturize(nil) }
                window.makeKeyAndOrderFront(nil)
            }
            self.channel.invokeMethod("openAlert", arguments: nil)
            completionHandler()
        }
    }
}
