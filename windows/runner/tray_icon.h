#ifndef RUNNER_TRAY_ICON_H_
#define RUNNER_TRAY_ICON_H_

#include <windows.h>

#include <functional>
#include <memory>
#include <string>

#include "media_session.h"

// Auvy's icon in the notification area, there for as long as Auvy runs.
// Closing the window hides it here and the music keeps playing, as in other
// music apps; the icon brings the window back (a click), and its menu plays,
// pauses, skips, shows the window and quits. The tooltip and the menu's first
// line name the song, from what the media panel is given (MediaSession).
//
// The main window passes every message to HandleMessage first.
class TrayIcon {
 public:
  struct Actions {
    // "play", "pause", "next" or "previous", as a media key would send.
    std::function<void(const char*)> button;
    std::function<void()> show;
    std::function<void()> quit;
    // A release alert (Notify) was clicked.
    std::function<void()> open_alert;
  };

  TrayIcon(HWND window, Actions actions);
  ~TrayIcon();

  TrayIcon(const TrayIcon&) = delete;
  TrayIcon& operator=(const TrayIcon&) = delete;

  void SetNowPlaying(const NowPlaying& now);

  // The first time the window is ever hidden here, a notification says that
  // Auvy is still running and where to quit it. Once per Windows user.
  void HintOnFirstHide();

  // A notification from the icon, as the phones post one for a new release:
  // shown while Auvy runs, its window open or hidden here. Clicking it calls
  // Actions::open_alert. Quiet hours and Do Not Disturb hold it back.
  void Notify(const std::string& title_utf8, const std::string& body_utf8);

  // True when the message was the icon's (handled).
  bool HandleMessage(UINT message, WPARAM wparam, LPARAM lparam);

 private:
  void Add();
  void ShowMenu(int x, int y);
  std::wstring Tip() const;

  HWND window_;
  Actions actions_;
  HICON icon_ = nullptr;
  HICON balloon_icon_ = nullptr;
  UINT taskbar_created_ = 0;
  NowPlaying now_;
  // The notification showing is an alert (Notify), not the first-hide hint,
  // so only an alert's click opens anything.
  bool alert_showing_ = false;
  // Lifetime sentinel checked after nested modal loops (TrackPopupMenuEx) so
  // destroying TrayIcon while the menu is open cannot use-after-free.
  std::shared_ptr<bool> alive_ = std::make_shared<bool>(true);
};

#endif  // RUNNER_TRAY_ICON_H_
