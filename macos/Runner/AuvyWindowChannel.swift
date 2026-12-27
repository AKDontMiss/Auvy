import Cocoa
import CryptoKit
import Darwin
import FlutterMacOS
import IOKit.pwr_mgt
import Security

/// The Mac side of `com.auvy.app/window` (on Windows a Dart host over Win32):
///
///   keepScreenOn     {on|enabled: Bool} -> Bool   hold off display sleep (lyrics)
///   setSecure        {secure|enabled: Bool} -> Bool  keep window out of captures
///   writeSecureStore {folder, fileName, content} -> Bool  atomic 0600 write +
///                                                         Time Machine exclusion
final class AuvyWindowChannel: NSObject {

    private static var active: AuvyWindowChannel?
    private static var pendingUrls: [String] = []
    private static var dartReadyForUrls = false

    static func deliverExternalUrl(_ url: String) {
        guard !url.isEmpty, url.count <= 4096 else { return }
        DispatchQueue.main.async {
            if let current = active, dartReadyForUrls {
                current.channel.invokeMethod("openUrl", arguments: url)
            } else {
                if pendingUrls.count >= 8 { pendingUrls.removeFirst() }
                pendingUrls.append(url)
            }
        }
    }

    private let channel: FlutterMethodChannel
    private weak var window: NSWindow?
    private var displayAssertion: IOPMAssertionID = 0

    init(messenger: FlutterBinaryMessenger, window: NSWindow) {
        channel = FlutterMethodChannel(name: "com.auvy.app/window", binaryMessenger: messenger)
        self.window = window
        super.init()
        AuvyWindowChannel.active = self
        channel.setMethodCallHandler { [weak self] call, result in
            guard let self = self else { result(false); return }
            let args = call.arguments as? [String: Any] ?? [:]
            let on = (args["on"] as? Bool) ?? (args["enabled"] as? Bool) ?? (args["secure"] as? Bool) ?? false
            switch call.method {
            case "takePendingUrls":
                AuvyWindowChannel.dartReadyForUrls = true
                let urls = AuvyWindowChannel.pendingUrls
                AuvyWindowChannel.pendingUrls.removeAll()
                result(urls)
            case "keepScreenOn":
                result(self.keepDisplayOn(on))
            case "setSecure":
                self.window?.sharingType = on ? .none : .readOnly
                result(true)
            case "writeSecureStore":
                let folder = args["folder"] as? String ?? ""
                let fileName = args["fileName"] as? String ?? ""
                let content = args["content"] as? String ?? ""
                result(self.writeSecureStore(folder: folder, fileName: fileName, content: content))
            default:
                result(FlutterMethodNotImplemented)
            }
        }
    }

    deinit {
        if AuvyWindowChannel.active === self {
            AuvyWindowChannel.active = nil
            AuvyWindowChannel.dartReadyForUrls = false
        }
        _ = keepDisplayOn(false)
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

    /// Atomic owner-only write matching AuthKeychainStorageReal.swift: creates a
    /// random sibling temp file via O_CREAT|O_EXCL|O_NOFOLLOW with mode 0600,
    /// excludes it from Time Machine backups, and atomically renames it over the
    /// target inside an owner-only (0700) directory.
    private func writeSecureStore(folder: String, fileName: String, content: String) -> Bool {
        guard !folder.isEmpty,
              !fileName.isEmpty,
              !fileName.contains("/"),
              !fileName.contains("..") else { return false }
        let dirURL = URL(fileURLWithPath: folder, isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: dirURL, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dirURL.path)
        } catch {
            return false
        }
        let targetURL = dirURL.appendingPathComponent(fileName, isDirectory: false)
        let tmpURL = dirURL.appendingPathComponent(".\(fileName).\(UUID().uuidString).tmp", isDirectory: false)
        let data = Data(content.utf8)

        let fd = open(tmpURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600))
        guard fd >= 0 else { return false }
        var ok = true
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if n < 0 {
                    if errno == EINTR { continue }
                    ok = false
                    break
                }
                if n == 0 { ok = false; break }
                written += n
            }
        }
        if ok && fsync(fd) != 0 { ok = false }
        Darwin.close(fd)
        guard ok else {
            try? FileManager.default.removeItem(at: tmpURL)
            return false
        }
        var res = URLResourceValues()
        res.isExcludedFromBackup = true
        var mutableTmp = tmpURL
        try? mutableTmp.setResourceValues(res)
        if Darwin.rename(tmpURL.path, targetURL.path) != 0 {
            try? FileManager.default.removeItem(at: tmpURL)
            return false
        }
        var mutableTarget = targetURL
        try? mutableTarget.setResourceValues(res)
        return true
    }
}

/// In-place macOS updater on `com.auvy.app/updater`.
///
/// Replaces the currently running `Auvy.app` bundle atomically (no Finder drag,
/// no uninstall, no duplicate `Auvy 2.app`) ONLY AFTER verifying:
///   1. The running app is a writable `.app` bundle (not running from a read-only DMG).
///   2. The downloaded DMG mounts cleanly and contains a non-symlink `Auvy.app`
///      whose `CFBundleIdentifier` matches the running app.
///   3. `SecStaticCodeCheckValidity` succeeds with strict deep validation.
///   4. The downloaded app's leaf code-signing certificate SHA-256 matches the
///      currently running app's leaf certificate byte-for-byte (same trust bar
///      as Android's `apkProblem`).
final class AuvyMacUpdater: NSObject {

    private let channel: FlutterMethodChannel
    private var installing = false

    init(messenger: FlutterBinaryMessenger) {
        channel = FlutterMethodChannel(name: "com.auvy.app/updater", binaryMessenger: messenger)
        super.init()
        channel.setMethodCallHandler { [weak self] call, result in
            guard let self = self else { result("updater unavailable"); return }
            let args = call.arguments as? [String: Any] ?? [:]
            switch call.method {
            case "installDmg":
                guard let path = args["path"] as? String, !path.isEmpty else {
                    result("no disk image was given")
                    return
                }
                if self.installing {
                    result("an update is already installing")
                    return
                }
                self.installing = true
                DispatchQueue.global(qos: .userInitiated).async {
                    let err = self.installDmg(at: path)
                    DispatchQueue.main.async {
                        if err != nil { self.installing = false }
                        result(err)
                        if err == nil {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                NSApp.terminate(nil)
                            }
                        }
                    }
                }
            default:
                result(FlutterMethodNotImplemented)
            }
        }
    }

    private func installDmg(at dmgPath: String) -> String? {
        let fm = FileManager.default
        // Verify dmgPath is an existing, non-symlink regular file under Auvy's
        // own temp/cache updates directory.
        guard let dmgAttrs = try? fm.attributesOfItem(atPath: dmgPath),
              (dmgAttrs[.type] as? FileAttributeType) == .typeRegular else {
            return "downloaded update file was not found"
        }
        let canonDmg = URL(fileURLWithPath: dmgPath).resolvingSymlinksInPath().standardizedFileURL.path
        var allowedBases = [
            URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
                .resolvingSymlinksInPath().standardizedFileURL.path
        ]
        if let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first {
            allowedBases.append(caches.resolvingSymlinksInPath().standardizedFileURL.path)
        }
        if let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            allowedBases.append(appSupport.resolvingSymlinksInPath().standardizedFileURL.path)
        }
        let inUpdatesDir = canonDmg.hasPrefix("/") && allowedBases.contains { base in
            canonDmg.hasPrefix(base.hasSuffix("/") ? base : base + "/")
        } && canonDmg.contains("/updates/") && canonDmg.lowercased().hasSuffix(".dmg")
        guard inUpdatesDir else {
            return "update file is outside Auvy's update folder"
        }

        let currentApp = Bundle.main.bundleURL.standardizedFileURL
        guard currentApp.pathExtension == "app" else {
            return "not running from an app bundle"
        }
        let parentDir = currentApp.deletingLastPathComponent()
        if currentApp.path.hasPrefix("/Volumes/") || !fm.isWritableFile(atPath: parentDir.path) {
            return "move Auvy into Applications first, then try updating again"
        }

        // Fail closed: both current and downloaded bundles must carry the exact
        // same non-adhoc signing certificate leaf SHA-256.
        guard let currentCert = leafCertSha256(forApp: currentApp) else {
            return "in-place updates require a signed release build of Auvy"
        }

        // Private temp mount point (mode 0700).
        let mountDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("auvy-upd-mnt-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: mountDir, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
        } catch {
            return "could not prepare mount folder"
        }

        var mounted = false
        defer {
            if mounted {
                if runTool("/usr/bin/hdiutil", ["detach", mountDir.path]) != 0 {
                    _ = runTool("/usr/bin/hdiutil", ["detach", "-force", mountDir.path])
                }
            }
            try? fm.removeItem(at: mountDir)
            try? fm.removeItem(atPath: canonDmg)
        }

        // Note: Apple's `hdiutil attach` rejects `--` as an unknown option;
        // `canonDmg` is already verified above to start with `/`.
        let attachCode = runTool("/usr/bin/hdiutil", [
            "attach", "-nobrowse", "-readonly", "-noautoopen",
            "-mountpoint", mountDir.path, canonDmg,
        ])
        guard attachCode == 0 else {
            return "could not open the update disk image"
        }
        mounted = true

        // Locate Auvy.app inside the mounted DMG (reject symlinks).
        let candidate = mountDir.appendingPathComponent("Auvy.app", isDirectory: true)
        guard let attrs = try? fm.attributesOfItem(atPath: candidate.path),
              (attrs[.type] as? FileAttributeType) == .typeDirectory else {
            return "the disk image does not contain Auvy.app"
        }

        // Bundle identifier must match the installed app and version must be
        // strictly newer (blocks signed downgrade attacks reusing an older DMG).
        let expectedId = Bundle.main.bundleIdentifier ?? "com.auvy.app"
        guard let newBundle = Bundle(url: candidate),
              newBundle.bundleIdentifier == expectedId else {
            return "this update is not Auvy"
        }
        guard isStrictlyNewer(newBundle: newBundle, currentBundle: Bundle.main) else {
            return "this update is not newer than the installed version"
        }

        // Strict deep signature check + exact leaf certificate fingerprint match.
        guard verifyDeepSignature(forApp: candidate) else {
            return "the downloaded app's signature is invalid"
        }
        guard let newCert = leafCertSha256(forApp: candidate),
              constantTimeEqual(currentCert, newCert) else {
            return "the update is not signed with Auvy's certificate"
        }

        // Stage into a hidden sibling path on the same filesystem so rename is atomic.
        let token = UUID().uuidString
        let stagedApp = parentDir.appendingPathComponent(".Auvy-update-\(token).app", isDirectory: true)
        let backupApp = parentDir.appendingPathComponent(".Auvy-prev-\(token).app", isDirectory: true)
        let copyCode = runTool("/usr/bin/ditto", [candidate.path, stagedApp.path])
        guard copyCode == 0 else {
            try? fm.removeItem(at: stagedApp)
            return "could not copy the update into Applications"
        }
        // Re-verify the staged bundle's signature & certificate before spawning
        // the swapper. Dart's HttpClient does not stamp browser quarantine
        // metadata, so no attribute stripping is needed.
        guard verifyDeepSignature(forApp: stagedApp),
              let stagedCert = leafCertSha256(forApp: stagedApp),
              constantTimeEqual(currentCert, stagedCert) else {
            try? fm.removeItem(at: stagedApp)
            return "staged update failed signature verification"
        }

        // Spawn a detached swapper passing all paths strictly as positional args.
        let script = """
        pid="$1"; dst="$2"; src="$3"; bak="$4"
        i=0
        while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 120 ]; do
          sleep 0.1
          i=$((i + 1))
        done
        rm -rf "$bak"
        if mv "$dst" "$bak" && mv "$src" "$dst"; then
          rm -rf "$bak"
          open -n "$dst"
        else
          if [ -d "$bak" ] && [ ! -d "$dst" ]; then
            mv "$bak" "$dst"
          fi
          rm -rf "$src"
        fi
        """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", script, "auvy-updater",
                          String(ProcessInfo.processInfo.processIdentifier),
                          currentApp.path, stagedApp.path, backupApp.path]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
        } catch {
            try? fm.removeItem(at: stagedApp)
            return "could not start the updater helper"
        }
        return nil
    }

    private func isStrictlyNewer(newBundle: Bundle, currentBundle: Bundle) -> Bool {
        let newShort = (newBundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? ""
        let curShort = (currentBundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? ""
        let newParts = parseVersionParts(newShort)
        let curParts = parseVersionParts(curShort)
        guard !newParts.isEmpty else { return false }
        for i in 0..<3 {
            let nv = i < newParts.count ? newParts[i] : 0
            let cv = i < curParts.count ? curParts[i] : 0
            if nv > cv { return true }
            if nv < cv { return false }
        }
        let newBuild = Int((newBundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "") ?? 0
        let curBuild = Int((currentBundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "") ?? 0
        return newBuild > curBuild
    }

    private func parseVersionParts(_ raw: String) -> [Int] {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "+", maxSplits: 1).first.map(String.init) ?? ""
        let trimmed = cleaned.hasPrefix("v") || cleaned.hasPrefix("V")
            ? String(cleaned.dropFirst()) : cleaned
        var out: [Int] = []
        for seg in trimmed.split(separator: ".") {
            let digits = seg.prefix(while: { $0.isNumber })
            guard let n = Int(digits) else { return [] }
            out.append(n)
        }
        return out
    }

    private func verifyDeepSignature(forApp url: URL) -> Bool {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, SecCSFlags(), &staticCode) == errSecSuccess,
              let code = staticCode else { return false }
        let flags = SecCSFlags(rawValue:
            kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        return SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess
    }

    private func leafCertSha256(forApp url: URL) -> Data? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, SecCSFlags(), &staticCode) == errSecSuccess,
              let code = staticCode else { return nil }
        var infoCF: CFDictionary?
        let status = SecCodeCopySigningInformation(
            code, SecCSFlags(rawValue: kSecCSSigningInformation), &infoCF)
        guard status == errSecSuccess,
              let info = infoCF as? [String: Any],
              let certs = info[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let leaf = certs.first else { return nil }
        let der = SecCertificateCopyData(leaf) as Data
        return Data(SHA256.hash(data: der))
    }

    private func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count { diff |= a[i] ^ b[i] }
        return diff == 0
    }

    private func runTool(_ path: String, _ args: [String]) -> Int32 {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus
        } catch {
            return -1
        }
    }
}
