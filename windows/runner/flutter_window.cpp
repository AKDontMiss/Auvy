#include "flutter_window.h"

#include <flutter/standard_method_codec.h>
#include <flutter_windows.h>

#include <algorithm>
#include <cstring>
#include <optional>

#include "app_messages.h"
#include "crash_report.h"
#include "flutter/generated_plugin_registrant.h"

namespace {

// The main window's timer that draws one more frame after a resize.
constexpr UINT_PTR kRedrawAfterResizeTimer = 0xA0F1;

// How long a sign-out or shutdown waits for the app to save. Windows ends the
// process once WM_ENDSESSION returns, and after about five seconds lists Auvy
// as an app stopping the shutdown; this stays under that.
constexpr ULONGLONG kSessionEndSaveMs = 4500;

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  // Again after the engine and the plugins are up: one of them replaces the
  // process's crash handler at start-up, which left the first install unused.
  InstallCrashReport();
  login_ = std::make_unique<AuvyLogin>(flutter_controller_->engine()->messenger(), GetHandle());
  media_session_ =
      std::make_unique<MediaSession>(flutter_controller_->engine()->messenger(), GetHandle());
  TrayIcon::Actions tray_actions;
  tray_actions.button = [this](const char* button) {
    if (media_session_) media_session_->Press(button);
  };
  tray_actions.show = [this]() { ShowFromTray(); };
  tray_actions.quit = [this]() { Quit(); };
  tray_actions.open_alert = [this]() {
    ShowFromTray();
    if (tray_channel_) tray_channel_->InvokeMethod("openAlert", nullptr);
  };
  tray_ = std::make_unique<TrayIcon>(GetHandle(), std::move(tray_actions));
  tray_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "com.auvy.app/tray",
      &flutter::StandardMethodCodec::GetInstance());
  tray_channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() != "notify") {
      result->NotImplemented();
      return;
    }
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    const auto text = [args](const char* key) -> std::string {
      if (args == nullptr) return {};
      const auto it = args->find(flutter::EncodableValue(key));
      if (it == args->end()) return {};
      const auto* s = std::get_if<std::string>(&it->second);
      return s ? *s : std::string();
    };
    if (tray_) tray_->Notify(text("title"), text("body"));
    result->Success(flutter::EncodableValue(tray_ != nullptr));
  });
  media_session_->SetListener([this](const NowPlaying& now) {
    if (tray_) tray_->SetNowPlaying(now);
  });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  if (media_session_) media_session_->SetListener(nullptr);
  if (tray_channel_) tray_channel_->SetMethodCallHandler(nullptr);
  tray_channel_ = nullptr;
  tray_ = nullptr;
  media_session_ = nullptr;
  login_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void FlutterWindow::HideToTray() {
  ::ShowWindow(GetHandle(), SW_HIDE);
  if (tray_) tray_->HintOnFirstHide();
}

void FlutterWindow::ShowFromTray() {
  const HWND hwnd = GetHandle();
  if (hwnd == nullptr) return;
  ::ShowWindow(hwnd, ::IsIconic(hwnd) ? SW_RESTORE : SW_SHOW);
  ::SetForegroundWindow(hwnd);
  // A window shown again may hold its last frame from before it was hidden
  // until the app draws; draw one now.
  if (flutter_controller_) flutter_controller_->ForceRedraw();
}

// Closes for real: the close goes to Flutter as any close did before the
// icon, and the window is destroyed once the app agrees.
void FlutterWindow::Quit() {
  quitting_ = true;
  quit_requested_ = true;
  // The engine asks the app to exit, and so runs its save (position, library,
  // taste), only when the closing window is the process's last top-level
  // window. An open sign-in window is another one, so quitting with it open
  // skipped the save. It closes first: its close is posted ahead of this one.
  if (login_) login_->Cancel();
  ::PostMessageW(GetHandle(), WM_CLOSE, 0, 0);
}

// Windows is signing out or shutting down, and ends the process as soon as
// WM_ENDSESSION returns: the close Quit posts would never be handled, so the
// app never saved. Quit is run here, with the window's messages handled (the
// app's reply comes back through them), until the window is gone or the time
// is up, so a stuck save can't hold the shutdown.
void FlutterWindow::SaveBeforeSessionEnds() {
  if (GetHandle() == nullptr) return;
  // Already quitting from the menu: its close is under way; only wait for it.
  // A second close would ask the app to save a second time.
  if (!quit_requested_) Quit();
  const ULONGLONG deadline = ::GetTickCount64() + kSessionEndSaveMs;
  bool quit_seen = false;
  WPARAM quit_code = 0;
  while (!quit_seen && GetHandle() != nullptr) {
    const ULONGLONG now = ::GetTickCount64();
    if (now >= deadline) break;
    if (::MsgWaitForMultipleObjectsEx(0, nullptr, static_cast<DWORD>(deadline - now),
                                      QS_ALLINPUT, MWMO_INPUTAVAILABLE) == WAIT_TIMEOUT) {
      break;
    }
    ::MSG msg;
    while (::PeekMessageW(&msg, nullptr, 0, 0, PM_REMOVE)) {
      if (msg.message == WM_QUIT) {
        quit_seen = true;
        quit_code = msg.wParam;
        break;
      }
      ::TranslateMessage(&msg);
      ::DispatchMessageW(&msg);
    }
  }
  // The window's end posts the quit; it is the main loop's to see.
  if (quit_seen) ::PostQuitMessage(static_cast<int>(quit_code));
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // The notification-area icon, and the messages other processes send
  // (app_messages.h), before Flutter sees anything.
  if (tray_ && tray_->HandleMessage(message, wparam, lparam)) return 0;
  if (message == AuvyShowMessage()) {
    // A second launch while this Auvy is saving to quit: it waits for this
    // one to end and starts in its place (main.cpp), so the window stays
    // closed rather than coming back for a moment.
    if (quitting_) return kAuvyShowRefusedQuitting;
    ShowFromTray();
    return 0;
  }
  if (message == AuvyQuitMessage()) {
    Quit();
    return 0;
  }
  switch (message) {
    case WM_COPYDATA: {
      if (quitting_) return FALSE;
      const auto* cds = reinterpret_cast<const COPYDATASTRUCT*>(lparam);
      if (cds != nullptr && cds->dwData == kAuvyOpenUrlCopyData &&
          cds->lpData != nullptr && cds->cbData > 7 && cds->cbData <= 4096) {
        const std::string url(static_cast<const char*>(cds->lpData), cds->cbData);
        // Only accept clean auvy:// deep links with no embedded NUL bytes.
        if (url.find('\0') == std::string::npos &&
            ::_strnicmp(url.c_str(), "auvy://", 7) == 0) {
          if (media_session_) media_session_->SendOpenUrl(url);
          return TRUE;
        }
      }
      break;
    }
    case WM_CLOSE:
      // The close button, Alt+F4, the taskbar's "Close window": hide, and
      // keep playing. Only Quit (and the end of the session) closes.
      if (!quitting_) {
        HideToTray();
        return 0;
      }
      break;
    case WM_QUERYENDSESSION:
      // Windows is signing out or shutting down, or an installer asked
      // (Restart Manager): a close that follows must not just hide.
      quitting_ = true;
      break;
    case WM_ENDSESSION:
      if (!wparam) {
        quitting_ = quit_requested_;  // cancelled
      } else if (lparam & ENDSESSION_CLOSEAPP) {
        // Restart Manager asked this app alone to close, and waits for it.
        Quit();
      } else {
        // The session ends: save now, before returning lets Windows end the
        // process. The window and the engine may be gone after this.
        SaveBeforeSessionEnds();
        return 0;
      }
      break;
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      if (flutter_controller_) {
        flutter_controller_->engine()->ReloadSystemFonts();
      }
      break;
    case WM_SIZE:
      // The first frame at a new size can leave part of the window showing
      // the frame before it until the app draws again, and a paused app with
      // nothing moving may not draw again for minutes. One more frame once
      // the resizing settles puts the whole window right; during a drag the
      // timer restarts with each step, so it fires once at the end.
      ::SetTimer(hwnd, kRedrawAfterResizeTimer, 80, nullptr);
      break;
    case WM_TIMER:
      if (wparam == kRedrawAfterResizeTimer) {
        ::KillTimer(hwnd, kRedrawAfterResizeTimer);
        if (flutter_controller_) {
          flutter_controller_->ForceRedraw();
        }
        return 0;
      }
      break;
    case WM_GETMINMAXINFO: {
      // The smallest window the computer layout fits whole: the sidebar, a
      // track table, and the player bar's three zones. Below it the app used
      // to switch to the phones' column mid-drag (DesktopShell.minWidth).
      // The minimum is for the area inside the frame, which is what the app
      // measures, so the frame is added to it. Never larger than the screen's
      // work area, so a small screen can still hold the whole window. 760
      // wide still fits half of a 1920 px screen at 125%, for Snap.
      HMONITOR monitor = ::MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
      const double scale = FlutterDesktopGetDpiForMonitor(monitor) / 96.0;
      RECT outer = {}, inner = {};
      LONG frame_x = 0, frame_y = 0;
      if (::GetWindowRect(hwnd, &outer) && ::GetClientRect(hwnd, &inner)) {
        frame_x = (outer.right - outer.left) - (inner.right - inner.left);
        frame_y = (outer.bottom - outer.top) - (inner.bottom - inner.top);
      }
      LONG min_width = static_cast<LONG>(760 * scale) + frame_x;
      LONG min_height = static_cast<LONG>(600 * scale) + frame_y;
      MONITORINFO screen = {sizeof(MONITORINFO)};
      if (::GetMonitorInfo(monitor, &screen)) {
        min_width = (std::min)(min_width, screen.rcWork.right - screen.rcWork.left);
        min_height = (std::min)(min_height, screen.rcWork.bottom - screen.rcWork.top);
      }
      auto* info = reinterpret_cast<MINMAXINFO*>(lparam);
      info->ptMinTrackSize.x = min_width;
      info->ptMinTrackSize.y = min_height;
      return 0;
    }
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
