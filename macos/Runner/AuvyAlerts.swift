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
            guard call.method == "notify" else { result(FlutterMethodNotImplemented); return }
            let args = call.arguments as? [String: Any] ?? [:]
            self.show(title: args["title"] as? String ?? "",
                      body: args["body"] as? String ?? "",
                      result: result)
        }
    }

    private func show(title: String, body: String, result: @escaping FlutterResult) {
        center.requestAuthorization(options: [.alert, .sound]) { [weak self] granted, _ in
            guard let self = self, granted else {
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

    // Shown even while Auvy is in front, as the tray's balloon is.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        NSApp.activate(ignoringOtherApps: true)
        for window in NSApp.windows where window is MainFlutterWindow {
            window.makeKeyAndOrderFront(nil)
        }
        channel.invokeMethod("openAlert", arguments: nil)
        completionHandler()
    }
}
