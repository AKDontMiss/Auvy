#include "auvy_login.h"

#include <dwmapi.h>
#include <flutter/standard_method_codec.h>
#include <flutter_windows.h>
#include <shellapi.h>
#include <shlobj.h>

#include <algorithm>
#include <cctype>
#include <set>
#include <string>
#include <vector>

#include "resource.h"
#include "utils.h"

using Microsoft::WRL::Callback;
using Microsoft::WRL::ComPtr;

AuvyLogin* AuvyLogin::instance_ = nullptr;

namespace {

constexpr wchar_t kWindowClass[] = L"AUVY_LOGIN_WINDOW";
constexpr UINT_PTR kPollTimer = 1;
// Closes the window on a later turn of the message loop (see Finish).
constexpr UINT kCloseMessage = WM_APP + 1;

// Hands the flow back to music.youtube.com once Google is done with it (the
// same continue URL as both phones).
constexpr wchar_t kContinue[] =
    L"continue=https%3A%2F%2Fwww.youtube.com%2Fsignin%3Faction_handle_signin%3Dtrue"
    L"%26next%3Dhttps%253A%252F%252Fmusic.youtube.com%252F";

std::wstring LoginUrl() {
  return std::wstring(
             L"https://accounts.google.com/ServiceLogin?ltmpl=music&service=youtube&passive=true&") +
         kContinue;
}

// With a Google session already in the jar (an earlier Auvy sign-in), the
// account chooser signs in with one click: no email, no password.
std::wstring ChooserUrl() {
  return std::wstring(L"https://accounts.google.com/AccountChooser?service=youtube&") + kContinue;
}

const std::set<std::string> kSessionNames = {"SID", "__Secure-1PSID", "__Secure-3PSID"};

// Firefox on Windows, the last rung of the user-agent ladder (see
// CheckForSession). The first rung is WebView2's own (current Edge), the
// second the same with the Edge marker removed (current Chrome).
constexpr wchar_t kFirefoxUserAgent[] =
    L"Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:128.0) Gecko/20100101 Firefox/128.0";
constexpr size_t kUserAgentCount = 3;

// The sign-in window's WebView2 profile, in the app's own data folder (the
// folder path_provider's application support directory names).
std::wstring ProfileDir() {
  PWSTR roaming = nullptr;
  std::wstring dir;
  if (SUCCEEDED(::SHGetKnownFolderPath(FOLDERID_RoamingAppData, 0, nullptr, &roaming))) {
    dir = std::wstring(roaming) + L"\\Auvy\\Auvy\\webview";
  }
  ::CoTaskMemFree(roaming);
  return dir;
}

// Set by clearCookies when no window is open: the next sign-in starts from an
// empty jar.
std::wstring ClearMarker() { return ProfileDir() + L".clear"; }

std::string Lower(std::string s) {
  std::transform(s.begin(), s.end(), s.begin(),
                 [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
  return s;
}

std::string HostOf(const std::string& url) {
  const auto scheme = url.find("://");
  if (scheme == std::string::npos) return "";
  if (Lower(url.substr(0, scheme)) != "https") return "";
  const auto start = scheme + 3;
  const auto auth_end = url.find_first_of("/?#\\", start);
  const std::string authority = url.substr(
      start, auth_end == std::string::npos ? std::string::npos : auth_end - start);
  // Reject embedded userinfo (e.g. https://music.youtube.com:443@evil.example/).
  if (authority.empty() || authority.find('@') != std::string::npos) return "";
  const auto port = authority.find(':');
  return Lower(port == std::string::npos ? authority : authority.substr(0, port));
}

bool IsGoogleRejectedUrl(const std::string& url, const std::string& host) {
  if (host != "accounts.google.com") return false;
  const auto scheme = url.find("://");
  if (scheme == std::string::npos) return false;
  const auto path_start = url.find('/', scheme + 3);
  if (path_start == std::string::npos) return false;
  const auto path_end = url.find_first_of("?#", path_start);
  const std::string path = url.substr(
      path_start, path_end == std::string::npos ? std::string::npos : path_end - path_start);
  return path.rfind("/v3/signin/rejected", 0) == 0;
}

bool IsYouTubeHost(const std::string& host) {
  const std::string suffix = ".youtube.com";
  return host == "youtube.com" ||
         (host.size() > suffix.size() &&
          host.compare(host.size() - suffix.size(), suffix.size(), suffix) == 0);
}

bool EndsWithLabel(const std::string& host, const std::string& domain) {
  return host == domain ||
         (host.size() > domain.size() + 1 &&
          host.compare(host.size() - domain.size(), domain.size(), domain) == 0 &&
          host[host.size() - domain.size() - 1] == '.');
}

bool AllLetters(const std::string& s, size_t min, size_t max) {
  if (s.size() < min || s.size() > max) return false;
  return std::all_of(s.begin(), s.end(), [](unsigned char c) { return c >= 'a' && c <= 'z'; });
}

// Google's and YouTube's own hosts (from HostOf, so https only): where
// sign-in happens. The same list as Android's LoginActivity.isSignInHost and
// the phones' AuvyCookies.
bool IsSignInHost(const std::string& host) {
  if (host.empty()) return false;
  for (const char* d : {"youtube.com", "gstatic.com", "googleusercontent.com", "googleapis.com",
                        "ggpht.com", "google.com", "withgoogle.com", "googlesource.com"}) {
    if (EndsWithLabel(host, d)) return true;
  }
  // Country sites: google.de, accounts.google.co.uk.
  std::vector<std::string> labels;
  size_t start = 0;
  for (size_t dot; (dot = host.find('.', start)) != std::string::npos; start = dot + 1) {
    labels.push_back(host.substr(start, dot - start));
  }
  labels.push_back(host.substr(start));
  const size_t n = labels.size();
  if (n >= 2 && labels[n - 2] == "google" && AllLetters(labels[n - 1], 2, 3)) return true;
  return n >= 3 && labels[n - 3] == "google" && AllLetters(labels[n - 2], 2, 3) &&
         AllLetters(labels[n - 1], 2, 2);
}

// A page in the sign-in window that isn't a sign-in page opens in the browser
// instead (a help or privacy link), as on the phones.
void OpenInBrowser(LPCWSTR uri) {
  const std::string target = Lower(Utf8FromUtf16(uri));
  if (target.rfind("https://", 0) == 0 || target.rfind("http://", 0) == 0) {
    ::ShellExecuteW(nullptr, L"open", uri, nullptr, nullptr, SW_SHOWNORMAL);
  }
}

std::string TakeString(LPWSTR value) {
  std::string out = value ? Utf8FromUtf16(value) : "";
  ::CoTaskMemFree(value);
  return out;
}

// "k=v; k=v" for every cookie in [list], and whether it holds a session cookie.
std::string JoinCookies(ICoreWebView2CookieList* list, bool* has_session) {
  *has_session = false;
  std::string joined;
  UINT count = 0;
  if (!list || FAILED(list->get_Count(&count))) return joined;
  for (UINT i = 0; i < count; ++i) {
    ComPtr<ICoreWebView2Cookie> cookie;
    if (FAILED(list->GetValueAtIndex(i, &cookie)) || !cookie) continue;
    LPWSTR name = nullptr;
    LPWSTR value = nullptr;
    if (FAILED(cookie->get_Name(&name))) continue;
    const std::string n = TakeString(name);
    if (FAILED(cookie->get_Value(&value))) continue;
    const std::string v = TakeString(value);
    if (kSessionNames.count(n)) *has_session = true;
    if (!joined.empty()) joined += "; ";
    joined += n + "=" + v;
  }
  return joined;
}

}  // namespace

AuvyLogin::AuvyLogin(flutter::BinaryMessenger* messenger, HWND owner) : owner_(owner) {
  instance_ = this;
  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "com.auvy.app/cookies", &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    Handle(call, std::move(result));
  });
  notes_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "com.auvy.app/native_player", &flutter::StandardMethodCodec::GetInstance());
}

AuvyLogin::~AuvyLogin() {
  if (pending_) {
    pending_->Success(flutter::EncodableValue(false));
    pending_.reset();
  }
  CloseWindow();
  if (channel_) channel_->SetMethodCallHandler(nullptr);
  instance_ = nullptr;
}

void AuvyLogin::Handle(const flutter::MethodCall<flutter::EncodableValue>& call, Result result) {
  const std::string& method = call.method_name();
  if (method == "openLogin") {
    OpenLogin(std::move(result));
    return;
  }
  if (method == "getCookies") {
    std::string url;
    if (const auto* args = std::get_if<flutter::EncodableMap>(call.arguments())) {
      const auto it = args->find(flutter::EncodableValue("url"));
      if (it != args->end()) {
        if (const auto* s = std::get_if<std::string>(&it->second)) url = *s;
      }
    }
    // The session cookies captured at sign-in live on .youtube.com; any other
    // site gets nothing.
    result->Success(flutter::EncodableValue(
        IsYouTubeHost(HostOf(url)) ? session_cookies_ : std::string()));
    return;
  }
  if (method == "lastLoginEmail") {
    // Android reads the account its system chooser returned; Windows has none
    // an app may ask. Cosmetic only: the Worker derives identity from the
    // cookies it verifies itself.
    result->Success();
    return;
  }
  if (method == "clearCookies") {
    if (!session_cookies_.empty()) {
      ::SecureZeroMemory(&session_cookies_[0], session_cookies_.size());
      session_cookies_.clear();
    }
    if (cookies_) {
      cookies_->DeleteAllCookies();
    } else {
      // Remove persisted WebView2 cookie/storage DB files immediately on disk
      // so live Google session cookies & autofill don't linger after logout.
      const std::wstring profile = ProfileDir();
      if (!profile.empty()) {
        const std::wstring candidates[] = {
            profile + L"\\EBWebView\\Default\\Network\\Cookies",
            profile + L"\\EBWebView\\Default\\Network\\Cookies-journal",
            profile + L"\\EBWebView\\Default\\Network\\Cookies-wal",
            profile + L"\\EBWebView\\Default\\Network\\Cookies-shm",
            profile + L"\\EBWebView\\Default\\Cookies",
            profile + L"\\EBWebView\\Default\\Cookies-journal",
            profile + L"\\EBWebView\\Default\\Web Data",
            profile + L"\\EBWebView\\Default\\Web Data-journal",
            profile + L"\\EBWebView\\Default\\History",
            profile + L"\\EBWebView\\Default\\History-journal",
        };
        for (const auto& path : candidates) {
          ::DeleteFileW(path.c_str());
        }
        const std::wstring marker_path = ClearMarker();
        if (!marker_path.empty()) {
          HANDLE marker = ::CreateFileW(marker_path.c_str(), GENERIC_WRITE, 0, nullptr,
                                        CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
          if (marker != INVALID_HANDLE_VALUE) ::CloseHandle(marker);
        }
      }
    }
    result->Success(flutter::EncodableValue(true));
    return;
  }
  if (method == "isIgnoringBatteryOptimizations") {
    // A computer has no battery-optimisation exemption to ask for; true stops
    // the app prompting for one.
    result->Success(flutter::EncodableValue(true));
    return;
  }
  if (method == "requestIgnoreBatteryOptimizations") {
    result->Success();
    return;
  }
  result->NotImplemented();
}

void AuvyLogin::OpenLogin(Result result) {
  if (window_) {
    // One sign-in at a time: bring the open one forward.
    ::SetForegroundWindow(window_);
    result->Success(flutter::EncodableValue(false));
    return;
  }
  pending_ = std::move(result);
  finished_ = false;
  checking_ = false;
  ++attempt_id_;
  ua_index_ = 0;
  session_cookies_.clear();
  last_host_.clear();

  HINSTANCE instance = ::GetModuleHandle(nullptr);
  static bool registered = false;
  if (!registered) {
    WNDCLASSEXW wc = {};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = AuvyLogin::WndProc;
    wc.hInstance = instance;
    wc.hCursor = ::LoadCursor(nullptr, IDC_ARROW);
    wc.hIcon = ::LoadIcon(instance, MAKEINTRESOURCE(IDI_APP_ICON));
    wc.hbrBackground = reinterpret_cast<HBRUSH>(::GetStockObject(BLACK_BRUSH));
    wc.lpszClassName = kWindowClass;
    registered = ::RegisterClassExW(&wc) != 0;
  }

  // 520x720 logical pixels, centred over Auvy's window.
  RECT owner = {};
  ::GetWindowRect(owner_, &owner);
  const double scale = FlutterDesktopGetDpiForMonitor(
                           ::MonitorFromWindow(owner_, MONITOR_DEFAULTTONEAREST)) /
                       96.0;
  const int width = static_cast<int>(520 * scale);
  const int height = static_cast<int>(720 * scale);
  const int x = owner.left + ((owner.right - owner.left) - width) / 2;
  const int y = (std::max)(0L, owner.top + ((owner.bottom - owner.top) - height) / 2);

  window_ = ::CreateWindowExW(0, kWindowClass, L"Sign in to YouTube Music",
                              WS_OVERLAPPEDWINDOW | WS_VISIBLE, x, y, width, height, owner_,
                              nullptr, instance, nullptr);
  if (!window_) {
    Finish(false, "the window could not be created");
    return;
  }
  const BOOL dark = TRUE;
  ::DwmSetWindowAttribute(window_, 20 /* DWMWA_USE_IMMERSIVE_DARK_MODE */, &dark, sizeof(dark));
  // Protect Google password/2FA screens from screen capture, matching Android's FLAG_SECURE.
  ::SetWindowDisplayAffinity(window_, 0x11 /* WDA_EXCLUDEFROMCAPTURE */);
  CreateWebView();
}

void AuvyLogin::CreateWebView() {
  std::weak_ptr<bool> weak_alive = alive_;
  const uint64_t attempt = attempt_id_;
  HWND target_window = window_;
  const HRESULT hr = ::CreateCoreWebView2EnvironmentWithOptions(
      nullptr, ProfileDir().c_str(), nullptr,
      Callback<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler>(
          [this, weak_alive, attempt, target_window](HRESULT result,
                                                     ICoreWebView2Environment* environment) -> HRESULT {
            if (weak_alive.expired() || attempt != attempt_id_ || window_ != target_window) {
              return S_OK;
            }
            if (FAILED(result) || !environment || !window_) {
              Finish(false, "WebView2 could not start");
              return S_OK;
            }
            environment_ = environment;
            environment_->CreateCoreWebView2Controller(
                window_,
                Callback<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler>(
                    [this, weak_alive, attempt, target_window](
                        HRESULT result, ICoreWebView2Controller* controller) -> HRESULT {
                      if (weak_alive.expired() || attempt != attempt_id_ ||
                          window_ != target_window) {
                        if (controller) controller->Close();
                        return S_OK;
                      }
                      if (FAILED(result) || !controller || !window_) {
                        Finish(false, "WebView2 could not open a view");
                        return S_OK;
                      }
                      controller_ = controller;
                      controller_->get_CoreWebView2(&webview_);
                      Resize();

                      ComPtr<ICoreWebView2Settings> settings;
                      if (SUCCEEDED(webview_->get_Settings(&settings))) {
                        settings->put_IsStatusBarEnabled(FALSE);
                        settings->put_AreDevToolsEnabled(FALSE);
                      }
                      ComPtr<ICoreWebView2_2> webview2;
                      if (SUCCEEDED(webview_.As(&webview2))) {
                        webview2->get_CookieManager(&cookies_);
                      }
                      if (!cookies_) {
                        Finish(false, "WebView2 has no cookie manager");
                        return S_OK;
                      }

                      // A page that opens a window opens it here instead, only for https URLs.
                      webview_->add_NewWindowRequested(
                          Callback<ICoreWebView2NewWindowRequestedEventHandler>(
                              [](ICoreWebView2* sender,
                                 ICoreWebView2NewWindowRequestedEventArgs* args) -> HRESULT {
                                LPWSTR uri = nullptr;
                                if (SUCCEEDED(args->get_Uri(&uri)) && uri) {
                                  if (IsSignInHost(HostOf(Utf8FromUtf16(uri)))) {
                                    sender->Navigate(uri);
                                  } else {
                                    OpenInBrowser(uri);
                                  }
                                }
                                ::CoTaskMemFree(uri);
                                args->put_Handled(TRUE);
                                return S_OK;
                              })
                              .Get(),
                          nullptr);
                      // The window stays on sign-in pages; anything else opens
                      // in the browser, outside the view holding the session.
                      webview_->add_NavigationStarting(
                          Callback<ICoreWebView2NavigationStartingEventHandler>(
                              [](ICoreWebView2*, ICoreWebView2NavigationStartingEventArgs* args)
                                  -> HRESULT {
                                LPWSTR uri = nullptr;
                                if (SUCCEEDED(args->get_Uri(&uri)) && uri) {
                                  const std::string target = Utf8FromUtf16(uri);
                                  if (!IsSignInHost(HostOf(target)) && target != "about:blank") {
                                    args->put_Cancel(TRUE);
                                    OpenInBrowser(uri);
                                  }
                                }
                                ::CoTaskMemFree(uri);
                                return S_OK;
                              })
                              .Get(),
                          nullptr);
                      // Checked on every page change, as the phones do; the
                      // poll below covers a cookie that lands after the last
                      // navigation (some flows park on a youtube page).
                      webview_->add_SourceChanged(
                          Callback<ICoreWebView2SourceChangedEventHandler>(
                              [this, weak_alive](ICoreWebView2*, ICoreWebView2SourceChangedEventArgs*)
                                  -> HRESULT {
                                if (weak_alive.expired()) return S_OK;
                                CheckForSession();
                                return S_OK;
                              })
                              .Get(),
                          nullptr);
                      webview_->add_NavigationCompleted(
                          Callback<ICoreWebView2NavigationCompletedEventHandler>(
                              [this, weak_alive](ICoreWebView2*, ICoreWebView2NavigationCompletedEventArgs*)
                                  -> HRESULT {
                                if (weak_alive.expired()) return S_OK;
                                CheckForSession();
                                return S_OK;
                              })
                              .Get(),
                          nullptr);
                      ::SetTimer(window_, kPollTimer, 1000, nullptr);
                      PrepareJarThenLoad();
                      return S_OK;
                    })
                    .Get());
            return S_OK;
          })
          .Get());
  if (FAILED(hr)) Finish(false, "the WebView2 runtime is not installed");
}

// Clear Google's cookies before a fresh attempt: a rejected attempt (a wrong
// password) leaves state in cookies that blocks later sign-ins. A surviving
// session is kept, so signing in again is one click on the account chooser.
void AuvyLogin::PrepareJarThenLoad() {
  std::weak_ptr<bool> weak_alive = alive_;
  const uint64_t attempt = attempt_id_;
  cookies_->GetCookies(
      L"https://accounts.google.com",
      Callback<ICoreWebView2GetCookiesCompletedHandler>(
          [this, weak_alive, attempt](HRESULT result, ICoreWebView2CookieList* list) -> HRESULT {
            if (weak_alive.expired() || finished_ || attempt != attempt_id_) return S_OK;
            bool session = false;
            if (SUCCEEDED(result)) JoinCookies(list, &session);
            const std::wstring marker = ClearMarker();
            if (::GetFileAttributesW(marker.c_str()) != INVALID_FILE_ATTRIBUTES) {
              session = false;
              ::DeleteFileW(marker.c_str());
            }
            if (session) {
              Note("sign-in: a Google session is in the jar, starting at the account chooser");
              Navigate(ChooserUrl());
            } else {
              cookies_->DeleteAllCookies();
              Note("sign-in: starting from a clean jar");
              Navigate(LoginUrl());
            }
            return S_OK;
          })
          .Get());
}

void AuvyLogin::Navigate(const std::wstring& url) {
  if (webview_) webview_->Navigate(url.c_str());
}

void AuvyLogin::CheckForSession() {
  if (finished_ || !webview_ || !cookies_ || checking_) return;
  LPWSTR source = nullptr;
  webview_->get_Source(&source);
  const std::string url = TakeString(source);
  const std::string host = HostOf(url);
  if (host != last_host_) {
    // The host only: the query carries the account's email on some steps.
    last_host_ = host;
    Note("sign-in: on " + (host.empty() ? std::string("(no page)") : host));
  }

  // Google refuses some browser profiles by redirecting here after the email
  // step. Start over, from a clean jar, with the next user agent (as
  // LoginActivity does).
  if (IsGoogleRejectedUrl(url, host) &&
      ua_index_ + 1 < kUserAgentCount) {
    ++ua_index_;
    ComPtr<ICoreWebView2Settings> settings;
    ComPtr<ICoreWebView2Settings2> settings2;
    if (SUCCEEDED(webview_->get_Settings(&settings)) && SUCCEEDED(settings.As(&settings2))) {
      if (ua_index_ == 1) {
        LPWSTR current = nullptr;
        settings2->get_UserAgent(&current);
        std::wstring ua = current ? current : L"";
        ::CoTaskMemFree(current);
        const auto edge = ua.find(L" Edg/");
        if (edge != std::wstring::npos) ua.erase(edge);
        settings2->put_UserAgent(ua.c_str());
      } else {
        settings2->put_UserAgent(kFirefoxUserAgent);
      }
    }
    Note("sign-in: Google refused this browser profile, retrying with profile " +
         std::to_string(ua_index_ + 1));
    cookies_->DeleteAllCookies();
    Navigate(LoginUrl());
    return;
  }

  // The hand-off sets the session on .youtube.com and sometimes stops on
  // www.youtube.com rather than music.youtube.com, so any youtube.com page is a
  // checkpoint. Read for music.youtube.com: the .youtube.com cookies are
  // returned for it, and it is exactly what the app reads.
  if (!IsYouTubeHost(host)) return;
  checking_ = true;
  std::weak_ptr<bool> weak_alive = alive_;
  const uint64_t attempt = attempt_id_;
  cookies_->GetCookies(
      L"https://music.youtube.com",
      Callback<ICoreWebView2GetCookiesCompletedHandler>(
          [this, weak_alive, attempt](HRESULT result, ICoreWebView2CookieList* list) -> HRESULT {
            if (weak_alive.expired() || attempt != attempt_id_) return S_OK;
            checking_ = false;
            if (finished_ || FAILED(result)) return S_OK;
            bool session = false;
            const std::string joined = JoinCookies(list, &session);
            if (session) {
              session_cookies_ = joined;
              Finish(true, "YouTube session cookies are set");
            }
            return S_OK;
          })
          .Get());
}

void AuvyLogin::Finish(bool signed_in, const std::string& why) {
  if (finished_) return;
  finished_ = true;
  Note(std::string("sign-in: ") + (signed_in ? "session found" : "no session") + " (" + why +
       ")");
  if (pending_) {
    pending_->Success(flutter::EncodableValue(signed_in));
    pending_.reset();
  }
  // Finish is often reached from inside a WebView2 callback (the cookie read
  // that found the session); closing the WebView there frees the object still
  // running that callback, and WebView2 crashes. The window closes on the next
  // turn of the message loop instead.
  if (window_) {
    ::KillTimer(window_, kPollTimer);
    ::PostMessage(window_, kCloseMessage, 0, 0);
  } else {
    CloseWindow();
  }
}

void AuvyLogin::Cancel() {
  // Finish posts the window's close; a window already finishing has its close
  // posted already.
  if (window_) Finish(false, "Auvy is quitting");
}

void AuvyLogin::CloseWindow() {
  ++attempt_id_;
  if (window_) ::KillTimer(window_, kPollTimer);
  if (controller_) controller_->Close();
  cookies_.Reset();
  webview_.Reset();
  controller_.Reset();
  environment_.Reset();
  if (window_) {
    HWND window = window_;
    window_ = nullptr;
    ::DestroyWindow(window);
    if (owner_) ::SetForegroundWindow(owner_);
  }
}

void AuvyLogin::Resize() {
  if (!controller_ || !window_) return;
  RECT bounds = {};
  ::GetClientRect(window_, &bounds);
  controller_->put_Bounds(bounds);
}

void AuvyLogin::Note(const std::string& message) {
  if (!notes_) return;
  notes_->InvokeMethod("onNativeNote",
                       std::make_unique<flutter::EncodableValue>(flutter::EncodableMap{
                           {flutter::EncodableValue("msg"), flutter::EncodableValue(message)},
                       }));
}

LRESULT CALLBACK AuvyLogin::WndProc(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam) {
  AuvyLogin* self = instance_;
  if (self && hwnd == self->window_) {
    switch (message) {
      case WM_SIZE:
        self->Resize();
        return 0;
      case WM_TIMER:
        if (wparam == kPollTimer) self->CheckForSession();
        return 0;
      case kCloseMessage:
        self->CloseWindow();
        return 0;
      case WM_CLOSE:
        self->Finish(false, "window closed");
        return 0;
      case WM_DESTROY:
        // Destroyed from outside Finish (the app is closing).
        self->window_ = nullptr;
        self->Finish(false, "window destroyed");
        return 0;
    }
  }
  return ::DefWindowProc(hwnd, message, wparam, lparam);
}
