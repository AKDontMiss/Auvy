#ifndef RUNNER_AUVY_LOGIN_H_
#define RUNNER_AUVY_LOGIN_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>
#include <wrl.h>

#include <WebView2.h>

#include <cstdint>
#include <memory>
#include <string>

// The Windows side of `com.auvy.app/cookies`: signing in to YouTube, and the
// cookies that prove it. The counterpart of LoginActivity.kt and
// AuvyCookies.swift, step for step:
//
//   openLogin      -> bool    did a session get established
//   getCookies     -> string  "k=v; k=v" for a url, HttpOnly cookies included
//   lastLoginEmail -> null    (no account chooser to read it from)
//   clearCookies   -> bool
//
// Sign-in is Google's own page in a plain WebView2 window with nothing between
// the page and its navigations (Auvy never sees the password). The session is
// done once a youtube.com page is reached and the cookies for
// https://music.youtube.com carry SID, __Secure-1PSID or __Secure-3PSID,
// matched by exact name: SAPISID and SSID exist before the real session does.
class AuvyLogin {
 public:
  AuvyLogin(flutter::BinaryMessenger* messenger, HWND owner);
  ~AuvyLogin();

  AuvyLogin(const AuvyLogin&) = delete;
  AuvyLogin& operator=(const AuvyLogin&) = delete;

  // Auvy is quitting: an open sign-in ends unsigned and its window closes on
  // the next turn of the message loop, ahead of anything posted after this.
  void Cancel();

 private:
  using Result = std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>;

  void Handle(const flutter::MethodCall<flutter::EncodableValue>& call, Result result);
  void OpenLogin(Result result);
  void CreateWebView();
  void PrepareJarThenLoad();
  void Navigate(const std::wstring& url);
  void CheckForSession();
  void Finish(bool signed_in, const std::string& why);
  void CloseWindow();
  void Resize();
  void Note(const std::string& message);

  static LRESULT CALLBACK WndProc(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam);

  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  // Diagnostics go out on the player channel, whose Dart handler records
  // `onNativeNote` lines in the activity log, as the phones' native notes do.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> notes_;
  HWND owner_;

  HWND window_ = nullptr;
  Microsoft::WRL::ComPtr<ICoreWebView2Environment> environment_;
  Microsoft::WRL::ComPtr<ICoreWebView2Controller> controller_;
  Microsoft::WRL::ComPtr<ICoreWebView2> webview_;
  Microsoft::WRL::ComPtr<ICoreWebView2CookieManager> cookies_;

  // The one pending openLogin, answered exactly once.
  Result pending_;
  bool finished_ = true;
  bool checking_ = false;
  // Monotonic login-attempt token incremented on every OpenLogin/CloseWindow so
  // stale WebView2 async callbacks from a cancelled attempt never hijack a new
  // login window or fail it.
  uint64_t attempt_id_ = 0;
  // Which user agent of the ladder this attempt uses (see kUserAgents).
  size_t ua_index_ = 0;
  // The cookies captured when the session appeared, for getCookies.
  std::string session_cookies_;
  // The host the window was last on, so the log gets a line per host.
  std::string last_host_;
  // Lifetime sentinel captured as weak_ptr by async WebView2 COM callbacks so
  // destroying AuvyLogin while a callback is in flight cannot use-after-free.
  std::shared_ptr<bool> alive_ = std::make_shared<bool>(true);

  static AuvyLogin* instance_;
};

#endif  // RUNNER_AUVY_LOGIN_H_
