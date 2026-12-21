import Cocoa
import FlutterMacOS
import WebKit

/// The Mac side of `com.auvy.app/cookies`: signing in, and the cookies that
/// prove it. The same contract as the iPhone (ios/Runner/AuvyCookies.swift) and
/// Windows (windows/runner/auvy_login.cpp):
///
///   openLogin      -> Bool    did a session get established
///   getCookies     -> String  "k=v; k=v" for a url, INCLUDING HttpOnly cookies
///   lastLoginEmail -> String? the account picked (cosmetic; nil here)
///   clearCookies   -> Bool
///
/// `SID`, `__Secure-1PSID` and `__Secure-3PSID` are HttpOnly, so
/// `document.cookie` can't see them; `WKHTTPCookieStore` can. WKWebView
/// presents as Safari, so Google accepts the sign-in as it is.
final class AuvyCookies: NSObject {

    static let channelName = "com.auvy.app/cookies"

    /// Hands the flow back to `music.youtube.com` once Google is done with it.
    private static let continueParam =
        "continue=https%3A%2F%2Fwww.youtube.com%2Fsignin%3Faction_handle_signin%3Dtrue"
        + "%26next%3Dhttps%253A%252F%252Fmusic.youtube.com%252F"
    private static let loginURL =
        "https://accounts.google.com/ServiceLogin?ltmpl=music&service=youtube&passive=true&"
        + continueParam

    /// The cookie names that mean a session really exists, matched EXACTLY:
    /// `SAPISID` and `SSID` exist before the real session does.
    static let sessionCookieNames: Set<String> = ["SID", "__Secure-1PSID", "__Secure-3PSID"]

    private let channel: FlutterMethodChannel
    private weak var window: NSWindow?
    private var login: AuvyLoginWindow?

    init(messenger: FlutterBinaryMessenger, window: NSWindow) {
        channel = FlutterMethodChannel(name: AuvyCookies.channelName, binaryMessenger: messenger)
        self.window = window
        super.init()
        channel.setMethodCallHandler { [weak self] call, result in
            self?.handle(call, result: result)
        }
    }

    private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        let args = call.arguments as? [String: Any] ?? [:]
        switch call.method {
        case "getCookies":
            readCookies(urlString: args["url"] as? String ?? "", result: result)
        case "openLogin":
            presentLogin(result: result)
        case "lastLoginEmail":
            result(nil)
        case "clearCookies":
            clearCookies(result: result)
        case "isIgnoringBatteryOptimizations":
            // A computer has no battery-optimisation exemption to ask for; true
            // stops the app prompting for one.
            result(true)
        case "requestIgnoreBatteryOptimizations":
            result(nil)
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    /// Every non-expired cookie the store holds for `urlString` (HTTPS YouTube
    /// hosts only), as "k=v; k=v".
    private func readCookies(urlString: String, result: @escaping FlutterResult) {
        guard let url = URL(string: urlString),
              url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil,
              let rawHost = url.host?.lowercased(),
              rawHost == "youtube.com" || rawHost.hasSuffix(".youtube.com") else {
            result(""); return
        }
        let now = Date()
        WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
            let matching = cookies.filter { cookie in
                if let exp = cookie.expiresDate, exp < now { return false }
                return AuvyCookies.cookie(cookie, appliesTo: rawHost)
            }
            result(matching.map { "\($0.name)=\($0.value)" }.joined(separator: "; "))
        }
    }

    /// An exact host, or a `.example.com` domain cookie the host sits under:
    /// the `.youtube.com` cookies that carry the session apply to
    /// `music.youtube.com`.
    private static func cookie(_ cookie: HTTPCookie, appliesTo host: String) -> Bool {
        let domain = cookie.domain.lowercased()
        let host = host.lowercased()
        if domain.hasPrefix(".") {
            return host == String(domain.dropFirst()) || host.hasSuffix(domain)
        }
        return host == domain
    }

    private func clearCookies(result: @escaping FlutterResult) {
        let store = WKWebsiteDataStore.default()
        store.removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
            modifiedSince: .distantPast
        ) {
            store.httpCookieStore.getAllCookies { cookies in
                let group = DispatchGroup()
                for cookie in cookies {
                    group.enter()
                    store.httpCookieStore.delete(cookie) { group.leave() }
                }
                group.notify(queue: .main) { result(true) }
            }
        }
    }

    private func presentLogin(result: @escaping FlutterResult) {
        if let open = login {
            // One sign-in at a time: bring the open one forward.
            open.window?.makeKeyAndOrderFront(nil)
            result(false)
            return
        }
        let controller = AuvyLoginWindow(url: AuvyCookies.loginURL) { [weak self] signedIn in
            self?.login = nil
            result(signedIn)
        }
        login = controller
        if let parent = window, parent.isVisible, let sheet = controller.window {
            parent.beginSheet(sheet)
        } else {
            controller.showWindow(nil)
        }
    }
}

/// The sign-in sheet: a WKWebView that watches for the session to appear, and
/// a Cancel button.
final class AuvyLoginWindow: NSWindowController, NSWindowDelegate, WKNavigationDelegate {

    private let startURL: String
    private var completion: ((Bool) -> Void)?
    private let webView: WKWebView
    /// Dart is answered exactly once, though several callbacks check.
    private var finished = false
    private var polls = 0

    init(url: String, completion: @escaping (Bool) -> Void) {
        startURL = url
        self.completion = completion
        let config = WKWebViewConfiguration()
        // The DEFAULT store: the cookies this flow establishes have to still be
        // there when Dart reads them afterwards.
        config.websiteDataStore = WKWebsiteDataStore.default()
        webView = WKWebView(frame: .zero, configuration: config)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 720),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered, defer: false)
        window.title = "Sign in"
        // Protect Google password/2FA screens from screen capture, matching
        // Android's LoginActivity FLAG_SECURE.
        window.sharingType = .none
        super.init(window: window)

        let content = NSView()
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelPressed))
        cancel.keyEquivalent = "\u{1b}"
        for v in [webView, cancel] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: content.topAnchor),
            webView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: cancel.topAnchor, constant: -10),
            cancel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            cancel.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
        ])
        window.contentView = content
        window.delegate = self
        webView.navigationDelegate = self
        prepareJarThenLoad()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Google's cookies are cleared before a new attempt (a rejected one leaves
    /// flagged state that blocks later sign-ins), unless a Google session
    /// survives, which lets the account chooser finish in one click.
    private static func matchesDomain(_ raw: String, _ base: String) -> Bool {
        let d = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return d == base || d.hasSuffix(".\(base)")
    }

    private func prepareJarThenLoad() {
        let store = WKWebsiteDataStore.default().httpCookieStore
        store.getAllCookies { [weak self] cookies in
            guard let self = self else { return }
            let googleSession = cookies.contains {
                Self.matchesDomain($0.domain, "google.com")
                    && AuvyCookies.sessionCookieNames.contains($0.name)
            }
            if googleSession { self.load(); return }
            let stale = cookies.filter { cookie in
                return Self.matchesDomain(cookie.domain, "google.com")
                    || Self.matchesDomain(cookie.domain, "youtube.com")
                    || Self.matchesDomain(cookie.domain, "googleusercontent.com")
            }
            let group = DispatchGroup()
            for cookie in stale {
                group.enter()
                store.delete(cookie) { group.leave() }
            }
            group.notify(queue: .main) { self.load() }
        }
    }

    private func load() {
        if let url = URL(string: startURL) { webView.load(URLRequest(url: url)) }
        schedulePoll()
    }

    /// Cookies reach the store asynchronously, and some flows park on a
    /// youtube page without navigating again, so the session is also polled.
    private func schedulePoll() {
        guard !finished, polls < 600 else { return }
        polls += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self = self, !self.finished else { return }
            self.checkForSession(self.webView.url)
            self.schedulePoll()
        }
    }

    @objc private func cancelPressed() { finish(false) }

    func windowWillClose(_ notification: Notification) { finish(false) }

    /// Google's and YouTube's own hosts, over https: where sign-in happens.
    /// The same list as Android's LoginActivity.isSignInHost.
    static func isSignInHost(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil,
              let host = url.host?.lowercased() else { return false }
        let suffixes = ["youtube.com", "gstatic.com", "googleusercontent.com", "googleapis.com",
                        "ggpht.com", "google.com", "withgoogle.com", "googlesource.com"]
        if suffixes.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return true }
        // Country sites (accounts.google.co.uk, google.de …).
        return host.range(of: "(^|\\.)google\\.[a-z]{2,3}(\\.[a-z]{2})?$", options: .regularExpression) != nil
    }

    /// The sign-in view stays on sign-in pages: a help, privacy or other link
    /// in Google's pages opens in the browser instead of inside the view that
    /// holds the session (Android does the same).
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url,
              navigationAction.targetFrame?.isMainFrame ?? true else {
            decisionHandler(.allow) // frames inside a sign-in page
            return
        }
        if Self.isSignInHost(url) || url.absoluteString == "about:blank" {
            decisionHandler(.allow)
            return
        }
        decisionHandler(.cancel)
        if let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" {
            NSWorkspace.shared.open(url)
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        checkForSession(webView.url)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        checkForSession(webView.url)
    }

    private func checkForSession(_ url: URL?) {
        guard !finished,
              url?.scheme?.lowercased() == "https",
              let host = url?.host,
              Self.matchesDomain(host, "youtube.com") else { return }
        WKWebsiteDataStore.default().httpCookieStore.getAllCookies { [weak self] cookies in
            guard let self = self, !self.finished else { return }
            let signedIn = cookies.contains {
                Self.matchesDomain($0.domain, "youtube.com")
                    && AuvyCookies.sessionCookieNames.contains($0.name)
            }
            if signedIn { self.finish(true) }
        }
    }

    private func finish(_ signedIn: Bool) {
        guard !finished else { return }
        finished = true
        let done = completion
        completion = nil
        if let sheet = window, let parent = sheet.sheetParent {
            parent.endSheet(sheet)
        } else {
            window?.close()
        }
        done?(signedIn)
    }
}
