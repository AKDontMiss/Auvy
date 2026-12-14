#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>

#include "auvy_login.h"
#include "media_session.h"
#include "tray_icon.h"
#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // `com.auvy.app/cookies`: the YouTube sign-in window and its cookies.
  std::unique_ptr<AuvyLogin> login_;

  // `com.auvy.app/media_session`: Auvy in Windows' media panel and media keys.
  std::unique_ptr<MediaSession> media_session_;

  // The notification-area icon. Closing the window hides it there; Auvy
  // quits from the icon's menu, for the setup, or when Windows signs out.
  std::unique_ptr<TrayIcon> tray_;
  bool quitting_ = false;
  // Quit was asked for (the menu, the setup), not only the session's end:
  // a sign-out that is then cancelled leaves it quitting.
  bool quit_requested_ = false;

  // `com.auvy.app/tray`: the app's release alerts, shown from the icon
  // ("notify"), and "openAlert" back when one is clicked.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> tray_channel_;

  void HideToTray();
  void ShowFromTray();
  void Quit();
  void SaveBeforeSessionEnds();
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
