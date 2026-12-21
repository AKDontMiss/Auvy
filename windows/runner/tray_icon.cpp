#include "tray_icon.h"

#include <shellapi.h>
#include <shlobj.h>
#include <windowsx.h>

#include "resource.h"

namespace {

// The icon's messages arrive at the main window as this.
constexpr UINT kTrayMessage = WM_APP + 40;
constexpr UINT kIconId = 1;

enum MenuCommand : UINT {
  kPlayPause = 1,
  kNext,
  kPrevious,
  kShow,
  kQuit,
};

std::wstring Wide(const std::string& s) {
  if (s.empty()) return {};
  const int n = ::MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), nullptr, 0);
  std::wstring w(static_cast<size_t>(n), L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), w.data(), n);
  return w;
}

// A menu item shows "&" as an underline unless it is doubled.
std::wstring MenuText(const std::wstring& s) {
  std::wstring out;
  for (const wchar_t c : s) {
    if (c == L'&') out += L'&';
    out += c;
  }
  return out;
}

std::wstring Shorten(const std::wstring& s, size_t most) {
  return s.size() <= most ? s : s.substr(0, most - 1) + L"\u2026";  // an ellipsis
}

DWORD WindowsBuild() {
  using RtlGetVersionFn = LONG(WINAPI*)(PRTL_OSVERSIONINFOW);
  const auto get = reinterpret_cast<RtlGetVersionFn>(
      ::GetProcAddress(::GetModuleHandleW(L"ntdll.dll"), "RtlGetVersion"));
  RTL_OSVERSIONINFOW info{};
  info.dwOSVersionInfoSize = sizeof(info);
  return get != nullptr && get(&info) == 0 ? info.dwBuildNumber : 0;
}

// The icon's menu follows Windows' dark mode only when the process opts in,
// through uxtheme's SetPreferredAppMode: exported by ordinal 135 (Windows 10
// 1903 and later) and not in the SDK, so looked up, and skipped on older
// Windows, where that ordinal means something else.
void FollowSystemThemeInMenus() {
  if (WindowsBuild() < 18362) return;
  HMODULE uxtheme = ::LoadLibraryExW(L"uxtheme.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
  if (uxtheme == nullptr) return;
  using SetPreferredAppModeFn = int(WINAPI*)(int);
  using FlushMenuThemesFn = void(WINAPI*)();
  const auto set_mode = reinterpret_cast<SetPreferredAppModeFn>(
      ::GetProcAddress(uxtheme, MAKEINTRESOURCEA(135)));
  const auto flush = reinterpret_cast<FlushMenuThemesFn>(
      ::GetProcAddress(uxtheme, MAKEINTRESOURCEA(136)));
  constexpr int kAllowDark = 1;  // dark when Windows' apps are set to dark
  if (set_mode != nullptr) set_mode(kAllowDark);
  if (flush != nullptr) flush();
  ::FreeLibrary(uxtheme);
}

// Marks that the first-hide notification was shown, in the app's own data
// folder (the uninstaller's data removal takes it too).
std::wstring HintMarker() {
  PWSTR roaming = nullptr;
  std::wstring path;
  if (SUCCEEDED(::SHGetKnownFolderPath(FOLDERID_RoamingAppData, 0, nullptr, &roaming))) {
    path = std::wstring(roaming) + L"\\Auvy\\Auvy\\tray_hint_shown";
  }
  ::CoTaskMemFree(roaming);
  return path;
}

}  // namespace

TrayIcon::TrayIcon(HWND window, Actions actions)
    : window_(window), actions_(std::move(actions)) {
  FollowSystemThemeInMenus();
  // Explorer announces a restart with this; the icon has to be added again.
  taskbar_created_ = ::RegisterWindowMessageW(L"TaskbarCreated");
  icon_ = static_cast<HICON>(::LoadImageW(::GetModuleHandleW(nullptr),
                                          MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON,
                                          ::GetSystemMetrics(SM_CXSMICON),
                                          ::GetSystemMetrics(SM_CYSMICON), LR_DEFAULTCOLOR));
  balloon_icon_ = static_cast<HICON>(::LoadImageW(::GetModuleHandleW(nullptr),
                                                  MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON,
                                                  ::GetSystemMetrics(SM_CXICON),
                                                  ::GetSystemMetrics(SM_CYICON), LR_DEFAULTCOLOR));
  Add();
}

TrayIcon::~TrayIcon() {
  NOTIFYICONDATAW data{};
  data.cbSize = sizeof(data);
  data.hWnd = window_;
  data.uID = kIconId;
  ::Shell_NotifyIconW(NIM_DELETE, &data);
  if (icon_ != nullptr) ::DestroyIcon(icon_);
  if (balloon_icon_ != nullptr) ::DestroyIcon(balloon_icon_);
}

void TrayIcon::Add() {
  NOTIFYICONDATAW data{};
  data.cbSize = sizeof(data);
  data.hWnd = window_;
  data.uID = kIconId;
  data.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP | NIF_SHOWTIP;
  data.uCallbackMessage = kTrayMessage;
  data.hIcon = icon_;
  wcsncpy_s(data.szTip, Tip().c_str(), _TRUNCATE);
  // Fails while Explorer isn't running yet (signing in); TaskbarCreated
  // follows when it is, and adds it then.
  ::Shell_NotifyIconW(NIM_ADD, &data);
  data.uVersion = NOTIFYICON_VERSION_4;
  ::Shell_NotifyIconW(NIM_SETVERSION, &data);
}

std::wstring TrayIcon::Tip() const {
  if (!now_.has_song) return L"Auvy";
  std::wstring tip = Wide(now_.title);
  if (!now_.artist.empty()) tip += L" \u2013 " + Wide(now_.artist);  // an en dash
  return tip.empty() ? L"Auvy" : tip;
}

void TrayIcon::SetNowPlaying(const NowPlaying& now) {
  now_ = now;
  NOTIFYICONDATAW data{};
  data.cbSize = sizeof(data);
  data.hWnd = window_;
  data.uID = kIconId;
  data.uFlags = NIF_TIP | NIF_SHOWTIP;
  wcsncpy_s(data.szTip, Tip().c_str(), _TRUNCATE);
  ::Shell_NotifyIconW(NIM_MODIFY, &data);
}

void TrayIcon::HintOnFirstHide() {
  const std::wstring marker = HintMarker();
  if (marker.empty() || ::GetFileAttributesW(marker.c_str()) != INVALID_FILE_ATTRIBUTES) return;
  const auto sep = marker.find_last_of(L'\\');
  if (sep != std::wstring::npos) {
    ::SHCreateDirectoryExW(nullptr, marker.substr(0, sep).c_str(), nullptr);
  }
  // Shown only once it can be remembered, so it never repeats on every close.
  HANDLE file = ::CreateFileW(marker.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_NEW,
                              FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) return;
  ::CloseHandle(file);

  NOTIFYICONDATAW data{};
  data.cbSize = sizeof(data);
  data.hWnd = window_;
  data.uID = kIconId;
  data.uFlags = NIF_INFO;
  data.dwInfoFlags = (balloon_icon_ != nullptr ? (NIIF_USER | NIIF_LARGE_ICON) : NIIF_NONE) |
                     NIIF_RESPECT_QUIET_TIME;
  data.hBalloonIcon = balloon_icon_;
  alert_showing_ = false;
  wcsncpy_s(data.szInfoTitle, L"Auvy is still running", _TRUNCATE);
  wcsncpy_s(data.szInfo,
            L"Closing the window keeps Auvy here, so the music keeps playing. "
            L"To quit, right-click the Auvy icon and choose Quit Auvy.",
            _TRUNCATE);
  ::Shell_NotifyIconW(NIM_MODIFY, &data);
}

void TrayIcon::Notify(const std::string& title_utf8, const std::string& body_utf8) {
  const std::wstring title = Wide(title_utf8);
  const std::wstring body = Wide(body_utf8);
  if (title.empty()) return;
  NOTIFYICONDATAW data{};
  data.cbSize = sizeof(data);
  data.hWnd = window_;
  data.uID = kIconId;
  data.uFlags = NIF_INFO;
  data.dwInfoFlags = (balloon_icon_ != nullptr ? (NIIF_USER | NIIF_LARGE_ICON) : NIIF_NONE) |
                     NIIF_RESPECT_QUIET_TIME;
  data.hBalloonIcon = balloon_icon_;
  wcsncpy_s(data.szInfoTitle, title.c_str(), _TRUNCATE);
  wcsncpy_s(data.szInfo, body.c_str(), _TRUNCATE);
  alert_showing_ = ::Shell_NotifyIconW(NIM_MODIFY, &data) != FALSE;
}

bool TrayIcon::HandleMessage(UINT message, WPARAM wparam, LPARAM lparam) {
  if (taskbar_created_ != 0 && message == taskbar_created_) {
    Add();
    return true;
  }
  if (message != kTrayMessage) return false;
  switch (LOWORD(lparam)) {
    case NIN_SELECT:
    case NIN_KEYSELECT:
      if (actions_.show) actions_.show();
      break;
    case WM_CONTEXTMENU:
      ShowMenu(GET_X_LPARAM(wparam), GET_Y_LPARAM(wparam));
      break;
    case NIN_BALLOONUSERCLICK:
      if (alert_showing_) {
        alert_showing_ = false;
        if (actions_.open_alert) actions_.open_alert();
      }
      break;
    case NIN_BALLOONTIMEOUT:
      // Keep alert_showing_ true after the transient toast fades into Windows
      // Notification Center so clicking it there still opens What's New.
      break;
    default:
      break;
  }
  return true;
}

void TrayIcon::ShowMenu(int x, int y) {
  HMENU menu = ::CreatePopupMenu();
  if (menu == nullptr) return;
  const auto enabled = [](bool on) { return on ? MF_STRING : (MF_STRING | MF_GRAYED); };
  if (now_.has_song) {
    // The song, as a heading: not a command.
    ::AppendMenuW(menu, MF_STRING | MF_GRAYED, 0, MenuText(Shorten(Tip(), 48)).c_str());
    ::AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  }
  // What the Play/Pause item says is what it does: the song can start or stop
  // while the menu is open (a media key, the song ending), and reading the
  // state again after the click then did the opposite of the label.
  const bool shown_playing = now_.playing;
  ::AppendMenuW(menu, enabled(now_.has_song), kPlayPause, shown_playing ? L"Pause" : L"Play");
  ::AppendMenuW(menu, enabled(now_.has_song && now_.can_next), kNext, L"Next");
  ::AppendMenuW(menu, enabled(now_.has_song && now_.can_previous), kPrevious, L"Previous");
  ::AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  ::AppendMenuW(menu, MF_STRING, kShow, L"Show Auvy");
  ::AppendMenuW(menu, MF_STRING, kQuit, L"Quit Auvy");
  ::SetMenuDefaultItem(menu, kShow, FALSE);

  // A tray menu only closes on a click elsewhere when its window is in front,
  // and the WM_NULL after it lets a second right-click open it again.
  // TrackPopupMenuEx runs a nested Win32 modal loop during which the main
  // window (and this TrayIcon) can be destroyed; check `alive` before touching
  // any member afterwards.
  std::weak_ptr<bool> alive = alive_;
  HWND hwnd = window_;
  ::SetForegroundWindow(hwnd);
  const UINT align = ::GetSystemMetrics(SM_MENUDROPALIGNMENT) ? TPM_RIGHTALIGN : TPM_LEFTALIGN;
  const UINT command = ::TrackPopupMenuEx(
      menu, TPM_RIGHTBUTTON | TPM_RETURNCMD | TPM_NONOTIFY | TPM_BOTTOMALIGN | align, x, y,
      hwnd, nullptr);
  ::DestroyMenu(menu);
  if (alive.expired()) return;
  ::PostMessageW(hwnd, WM_NULL, 0, 0);

  switch (command) {
    case kPlayPause:
      if (actions_.button) actions_.button(shown_playing ? "pause" : "play");
      break;
    case kNext:
      if (actions_.button) actions_.button("next");
      break;
    case kPrevious:
      if (actions_.button) actions_.button("previous");
      break;
    case kShow:
      if (actions_.show) actions_.show();
      break;
    case kQuit:
      if (actions_.quit) actions_.quit();
      break;
    default:
      break;
  }
}
