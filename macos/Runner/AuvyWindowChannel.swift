import Cocoa
import FlutterMacOS
import IOKit.pwr_mgt

/// The Mac side of `com.auvy.app/window` (on Windows a Dart host over Win32):
///
///   keepScreenOn {on|enabled: Bool} -> Bool  hold off display sleep (lyrics)
///   setSecure    {secure|enabled: Bool} -> Bool  keep the window out of
///                                               screenshots and recordings
final class AuvyWindowChannel: NSObject {

    private let channel: FlutterMethodChannel
    private weak var window: NSWindow?
    private var displayAssertion: IOPMAssertionID = 0

    init(messenger: FlutterBinaryMessenger, window: NSWindow) {
        channel = FlutterMethodChannel(name: "com.auvy.app/window", binaryMessenger: messenger)
        self.window = window
        super.init()
        channel.setMethodCallHandler { [weak self] call, result in
            guard let self = self else { result(false); return }
            let args = call.arguments as? [String: Any] ?? [:]
            let on = (args["on"] as? Bool) ?? (args["enabled"] as? Bool) ?? (args["secure"] as? Bool) ?? false
            switch call.method {
            case "keepScreenOn":
                result(self.keepDisplayOn(on))
            case "setSecure":
                self.window?.sharingType = on ? .none : .readOnly
                result(true)
            default:
                result(FlutterMethodNotImplemented)
            }
        }
    }

    private func keepDisplayOn(_ on: Bool) -> Bool {
        if on {
            if displayAssertion != 0 { return true }
            return IOPMAssertionCreateWithName(
                kIOPMAssertionTypeNoDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Auvy is showing lyrics" as CFString,
                &displayAssertion) == kIOReturnSuccess
        }
        if displayAssertion != 0 {
            IOPMAssertionRelease(displayAssertion)
            displayAssertion = 0
        }
        return true
    }
}
