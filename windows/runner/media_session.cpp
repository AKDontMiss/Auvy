#include "media_session.h"

#include <flutter/standard_method_codec.h>

// C++/WinRT and the interop header, kept out of the runner's warning level.
#pragma warning(push, 0)
#include <systemmediatransportcontrolsinterop.h>
#include <winrt/base.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Media.h>
#include <winrt/Windows.Storage.h>
#include <winrt/Windows.Storage.Streams.h>
#pragma warning(pop)

#include <atomic>
#include <chrono>
#include <cstdint>
#include <mutex>

namespace wf = winrt::Windows::Foundation;
namespace wm = winrt::Windows::Media;
namespace ws = winrt::Windows::Storage;
namespace wss = winrt::Windows::Storage::Streams;

namespace {

constexpr UINT kButtonMessage = WM_APP + 10;
constexpr UINT kSeekMessage = WM_APP + 11;
constexpr wchar_t kRelayClass[] = L"AUVY_MEDIA_SESSION_RELAY";

winrt::hstring Wide(const std::string& s) {
  if (s.empty()) return {};
  const int n = ::MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), nullptr, 0);
  std::wstring w(static_cast<size_t>(n), L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), w.data(), n);
  return winrt::hstring(w);
}

const flutter::EncodableValue* Field(const flutter::EncodableMap& map, const char* key) {
  const auto it = map.find(flutter::EncodableValue(key));
  return it == map.end() ? nullptr : &it->second;
}

std::string Text(const flutter::EncodableMap& map, const char* key) {
  const auto* v = Field(map, key);
  if (v == nullptr) return {};
  if (const auto* s = std::get_if<std::string>(v)) return *s;
  return {};
}

int64_t Number(const flutter::EncodableMap& map, const char* key) {
  const auto* v = Field(map, key);
  if (v == nullptr) return 0;
  if (const auto* i = std::get_if<int32_t>(v)) return *i;
  if (const auto* l = std::get_if<int64_t>(v)) return *l;
  if (const auto* d = std::get_if<double>(v)) return static_cast<int64_t>(*d);
  return 0;
}

bool Flag(const flutter::EncodableMap& map, const char* key, bool fallback) {
  const auto* v = Field(map, key);
  if (v == nullptr) return fallback;
  if (const auto* b = std::get_if<bool>(v)) return *b;
  return fallback;
}

wf::TimeSpan Ms(int64_t ms) { return std::chrono::milliseconds(ms); }

const char* ButtonName(wm::SystemMediaTransportControlsButton button) {
  switch (button) {
    case wm::SystemMediaTransportControlsButton::Play: return "play";
    case wm::SystemMediaTransportControlsButton::Pause: return "pause";
    case wm::SystemMediaTransportControlsButton::Next: return "next";
    case wm::SystemMediaTransportControlsButton::Previous: return "previous";
    case wm::SystemMediaTransportControlsButton::Stop: return "stop";
    default: return nullptr;
  }
}

}  // namespace

struct MediaSession::State {
  wm::SystemMediaTransportControls smtc{nullptr};
  winrt::event_token button_token{};
  winrt::event_token seek_token{};
  // The artwork last set, so play/pause doesn't fetch it again, and a counter
  // so a slow file lookup can't overwrite a newer song's artwork.
  std::mutex display_mutex;
  std::string art;
  std::atomic<uint64_t> art_generation{0};
};

MediaSession::MediaSession(flutter::BinaryMessenger* messenger, HWND window)
    : state_(std::make_shared<State>()) {
  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "com.auvy.app/media_session", &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler(
      [this](const auto& call, auto result) { Handle(call, std::move(result)); });

  WNDCLASSW relay_class{};
  relay_class.lpfnWndProc = WndProc;
  relay_class.hInstance = ::GetModuleHandleW(nullptr);
  relay_class.lpszClassName = kRelayClass;
  ::RegisterClassW(&relay_class);
  relay_ = ::CreateWindowExW(0, kRelayClass, L"", 0, 0, 0, 0, 0, HWND_MESSAGE, nullptr,
                             relay_class.hInstance, nullptr);
  ::SetWindowLongPtrW(relay_, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(this));

  try {
    // A desktop app gets its controls through the interop interface, for its
    // own top-level window.
    auto interop = winrt::get_activation_factory<wm::SystemMediaTransportControls,
                                                 ISystemMediaTransportControlsInterop>();
    wm::SystemMediaTransportControls smtc{nullptr};
    winrt::check_hresult(interop->GetForWindow(
        window, winrt::guid_of<wm::SystemMediaTransportControls>(), winrt::put_abi(smtc)));
    smtc.IsPlayEnabled(true);
    smtc.IsPauseEnabled(true);
    smtc.IsNextEnabled(true);
    smtc.IsPreviousEnabled(true);
    smtc.IsStopEnabled(true);
    smtc.IsEnabled(false);  // until there is a song to show
    const HWND relay = relay_;
    state_->button_token = smtc.ButtonPressed(
        [relay](const auto&, const wm::SystemMediaTransportControlsButtonPressedEventArgs& e) {
          ::PostMessageW(relay, kButtonMessage, static_cast<WPARAM>(e.Button()), 0);
        });
    state_->seek_token = smtc.PlaybackPositionChangeRequested(
        [relay](const auto&, const wm::PlaybackPositionChangeRequestedEventArgs& e) {
          const auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(
                              e.RequestedPlaybackPosition())
                              .count();
          ::PostMessageW(relay, kSeekMessage, 0, static_cast<LPARAM>(ms));
        });
    state_->smtc = smtc;
  } catch (const winrt::hresult_error&) {
    state_->smtc = nullptr;
  }
}

MediaSession::~MediaSession() {
  if (channel_) channel_->SetMethodCallHandler(nullptr);
  if (state_->smtc) {
    try {
      state_->smtc.ButtonPressed(state_->button_token);
      state_->smtc.PlaybackPositionChangeRequested(state_->seek_token);
      state_->smtc.IsEnabled(false);
    } catch (const winrt::hresult_error&) {
    }
    state_->smtc = nullptr;
  }
  if (relay_) ::DestroyWindow(relay_);
}

void MediaSession::Handle(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  if (call.method_name() == "update") {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    if (args != nullptr) Update(*args);
    result->Success(flutter::EncodableValue(state_->smtc != nullptr));
  } else if (call.method_name() == "clear") {
    Clear();
    result->Success();
  } else {
    result->NotImplemented();
  }
}

void MediaSession::SetListener(std::function<void(const NowPlaying&)> listener) {
  listener_ = std::move(listener);
}

void MediaSession::Press(const char* button) {
  if (channel_ && button != nullptr) {
    channel_->InvokeMethod("button", std::make_unique<flutter::EncodableValue>(std::string(button)));
  }
}

void MediaSession::Update(const flutter::EncodableMap& args) {
  // The notification-area icon follows even where the media panel is missing.
  if (listener_) {
    NowPlaying now;
    now.title = Text(args, "title");
    now.artist = Text(args, "artist");
    now.playing = Flag(args, "playing", false);
    now.has_song = true;
    now.can_next = Flag(args, "canNext", true);
    now.can_previous = Flag(args, "canPrevious", true);
    listener_(now);
  }
  auto smtc = state_->smtc;
  if (!smtc) return;
  try {
    // Only local drive-letter artwork files (never UNC shares like \\host\share
    // or remote URLs passed straight to WinRT CreateFromUri) may be loaded by
    // SMTC, preventing Windows Net-NTLMv2 SMB credential leaks and WinRT SSRF.
    const std::string path = Text(args, "artPath");
    std::wstring safe_path;
    if (!path.empty()) {
      const winrt::hstring raw_wpath = Wide(path);
      const std::wstring wpath(raw_wpath.c_str(), raw_wpath.size());
      const bool is_unc_or_device =
          wpath.size() >= 2 &&
          ((wpath[0] == L'\\' && wpath[1] == L'\\') ||
           (wpath[0] == L'/' && wpath[1] == L'/'));
      const bool is_drive =
          wpath.size() >= 3 &&
          ((wpath[0] >= L'A' && wpath[0] <= L'Z') || (wpath[0] >= L'a' && wpath[0] <= L'z')) &&
          wpath[1] == L':' && (wpath[2] == L'\\' || wpath[2] == L'/');
      if (!is_unc_or_device && is_drive) {
        wchar_t full[MAX_PATH * 4];
        const DWORD n = ::GetFullPathNameW(wpath.c_str(), MAX_PATH * 4, full, nullptr);
        if (n > 0 && n < MAX_PATH * 4 && !(full[0] == L'\\' && full[1] == L'\\')) {
          safe_path.assign(full, n);
        }
      }
    }
    const std::string art = safe_path.empty() ? std::string() : path;
    std::wstring pending_art_path;
    uint64_t pending_generation = 0;
    {
      std::lock_guard<std::mutex> lock(state_->display_mutex);
      auto updater = smtc.DisplayUpdater();
      updater.Type(wm::MediaPlaybackType::Music);
      auto music = updater.MusicProperties();
      music.Title(Wide(Text(args, "title")));
      music.Artist(Wide(Text(args, "artist")));
      music.AlbumTitle(Wide(Text(args, "album")));

      if (art != state_->art) {
        state_->art = art;
        pending_generation = ++state_->art_generation;
        // Clear the previous track's thumbnail immediately so a slow or failed
        // async file lookup never leaves stale artwork on the new song.
        updater.Thumbnail(nullptr);
        if (!safe_path.empty()) {
          pending_art_path = safe_path;
        }
      }
      updater.Update();
    }
    if (!pending_art_path.empty()) {
      // A file needs an asynchronous lookup; its result applies only if no
      // newer artwork was set meanwhile. The controls are agile, so this may
      // run on the thread the lookup completes on.
      std::weak_ptr<State> weak = state_;
      ws::StorageFile::GetFileFromPathAsync(winrt::hstring(pending_art_path))
          .Completed([weak, smtc, pending_generation](const auto& op, wf::AsyncStatus status) {
            if (status != wf::AsyncStatus::Completed) return;
            const auto state = weak.lock();
            if (!state) return;
            std::lock_guard<std::mutex> lock(state->display_mutex);
            if (state->art_generation.load() != pending_generation) return;
            try {
              auto u = smtc.DisplayUpdater();
              u.Thumbnail(wss::RandomAccessStreamReference::CreateFromFile(op.GetResults()));
              u.Update();
            } catch (const winrt::hresult_error&) {
            }
          });
    }

    smtc.PlaybackStatus(Flag(args, "playing", false) ? wm::MediaPlaybackStatus::Playing
                                                     : wm::MediaPlaybackStatus::Paused);
    smtc.IsNextEnabled(Flag(args, "canNext", true));
    smtc.IsPreviousEnabled(Flag(args, "canPrevious", true));
    smtc.IsEnabled(true);

    // Sent every time, even with no length: a live station has none, and
    // skipping the update left the previous song's seek bar and times in the
    // media panel under the station. An empty timeline (all zero) shows none.
    const int64_t length = Number(args, "durationMs");
    const int64_t duration = length > 0 ? length : 0;
    wm::SystemMediaTransportControlsTimelineProperties timeline;
    timeline.StartTime(Ms(0));
    timeline.EndTime(Ms(duration));
    timeline.MinSeekTime(Ms(0));
    timeline.MaxSeekTime(Ms(duration));
    timeline.Position(Ms(duration > 0 ? Number(args, "positionMs") : 0));
    smtc.UpdateTimelineProperties(timeline);
  } catch (const winrt::hresult_error&) {
  }
}

void MediaSession::Clear() {
  if (listener_) listener_(NowPlaying{});
  auto smtc = state_->smtc;
  if (!smtc) return;
  try {
    {
      std::lock_guard<std::mutex> lock(state_->display_mutex);
      ++state_->art_generation;
      state_->art.clear();
      auto updater = smtc.DisplayUpdater();
      updater.ClearAll();
      updater.Update();
    }
    // ClearAll leaves the timeline; the next thing shown may have none.
    smtc.UpdateTimelineProperties(wm::SystemMediaTransportControlsTimelineProperties());
    smtc.PlaybackStatus(wm::MediaPlaybackStatus::Closed);
    smtc.IsEnabled(false);
  } catch (const winrt::hresult_error&) {
  }
}

void MediaSession::Deliver(UINT message, WPARAM wparam, LPARAM lparam) {
  if (!channel_) return;
  if (message == kButtonMessage) {
    Press(ButtonName(static_cast<wm::SystemMediaTransportControlsButton>(wparam)));
  } else if (message == kSeekMessage) {
    channel_->InvokeMethod("seek",
                           std::make_unique<flutter::EncodableValue>(static_cast<int64_t>(lparam)));
  }
}

LRESULT CALLBACK MediaSession::WndProc(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam) {
  if (message == kButtonMessage || message == kSeekMessage) {
    auto* self = reinterpret_cast<MediaSession*>(::GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    if (self != nullptr) self->Deliver(message, wparam, lparam);
    return 0;
  }
  return ::DefWindowProcW(hwnd, message, wparam, lparam);
}
