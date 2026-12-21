#include "media_session.h"

#include <flutter/standard_method_codec.h>

// C++/WinRT and the interop header, kept out of the runner's warning level.
#pragma warning(push, 0)
#include <systemmediatransportcontrolsinterop.h>
#include <winrt/base.h>
#include <winrt/Windows.Foundation.h>
// IVector's Clear/Append (the track's Genres) are defined here, not in
// Windows.Foundation.h; without it MSVC fails with C3779.
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Media.h>
#include <winrt/Windows.Storage.h>
#include <winrt/Windows.Storage.Streams.h>
#pragma warning(pop)

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <mutex>

namespace wf = winrt::Windows::Foundation;
namespace wm = winrt::Windows::Media;
namespace ws = winrt::Windows::Storage;
namespace wss = winrt::Windows::Storage::Streams;

namespace {

constexpr UINT kButtonMessage = WM_APP + 10;
constexpr UINT kSeekMessage = WM_APP + 11;
constexpr UINT kRepeatMessage = WM_APP + 12;
constexpr UINT kShuffleMessage = WM_APP + 13;
constexpr wchar_t kRelayClass[] = L"AUVY_MEDIA_SESSION_RELAY";

winrt::hstring Wide(const std::string& s) {
  if (s.empty()) return {};
  const int n = ::MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), nullptr, 0);
  if (n <= 0) return {};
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

double Float(const flutter::EncodableMap& map, const char* key, double fallback) {
  const auto* v = Field(map, key);
  if (v == nullptr) return fallback;
  if (const auto* d = std::get_if<double>(v)) return *d;
  if (const auto* i = std::get_if<int32_t>(v)) return static_cast<double>(*i);
  if (const auto* l = std::get_if<int64_t>(v)) return static_cast<double>(*l);
  return fallback;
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
  winrt::event_token repeat_token{};
  winrt::event_token shuffle_token{};
  // The artwork last set, so play/pause doesn't fetch it again, and a counter
  // so a slow file lookup can't overwrite a newer song's artwork.
  std::mutex display_mutex;
  std::string art;
  std::atomic<uint64_t> art_generation{0};
  bool playback_power_active = false;
  bool display_power_active = false;
  bool eco_qos_disabled = false;
  EXECUTION_STATE last_exec_state = 0;
};

namespace {

// Opt out of Windows 11 EcoQoS (Power Throttling) while playing and combine
// active playback (ES_SYSTEM_REQUIRED) with Lyrics keep-screen-on
// (ES_DISPLAY_REQUIRED) into a single SetThreadExecutionState call so pausing
// never drops display-on and closing Lyrics never drops idle-sleep protection.
void ApplyPowerPolicy(bool playing, bool display_on, bool& eco_qos_disabled,
                      EXECUTION_STATE& last_exec_state) {
  if (playing != eco_qos_disabled) {
    eco_qos_disabled = playing;
    PROCESS_POWER_THROTTLING_STATE throttling{};
    throttling.Version = PROCESS_POWER_THROTTLING_CURRENT_VERSION;
    throttling.ControlMask = playing ? PROCESS_POWER_THROTTLING_EXECUTION_SPEED : 0;
    throttling.StateMask = 0;
    ::SetProcessInformation(::GetCurrentProcess(), ProcessPowerThrottling,
                            &throttling, sizeof(throttling));
  }
  EXECUTION_STATE flags = ES_CONTINUOUS;
  if (playing || display_on) flags |= ES_SYSTEM_REQUIRED;
  if (display_on) flags |= ES_DISPLAY_REQUIRED;
  if (flags != last_exec_state) {
    last_exec_state = flags;
    ::SetThreadExecutionState(flags);
  }
}

}  // namespace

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
    smtc.IsFastForwardEnabled(false);
    smtc.IsRewindEnabled(false);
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
    state_->repeat_token = smtc.AutoRepeatModeChangeRequested(
        [relay](const auto&, const wm::AutoRepeatModeChangeRequestedEventArgs& e) {
          ::PostMessageW(relay, kRepeatMessage, static_cast<WPARAM>(e.RequestedAutoRepeatMode()), 0);
        });
    state_->shuffle_token = smtc.ShuffleEnabledChangeRequested(
        [relay](const auto&, const wm::ShuffleEnabledChangeRequestedEventArgs& e) {
          ::PostMessageW(relay, kShuffleMessage, e.RequestedShuffleEnabled() ? 1 : 0, 0);
        });
    state_->smtc = smtc;
  } catch (const winrt::hresult_error&) {
    state_->smtc = nullptr;
  }
}

MediaSession::~MediaSession() {
  if (state_) {
    state_->playback_power_active = false;
    state_->display_power_active = false;
    ApplyPowerPolicy(false, false, state_->eco_qos_disabled, state_->last_exec_state);
  }
  if (channel_) channel_->SetMethodCallHandler(nullptr);
  if (state_->smtc) {
    try {
      state_->smtc.ButtonPressed(state_->button_token);
      state_->smtc.PlaybackPositionChangeRequested(state_->seek_token);
      state_->smtc.AutoRepeatModeChangeRequested(state_->repeat_token);
      state_->smtc.ShuffleEnabledChangeRequested(state_->shuffle_token);
      state_->smtc.IsEnabled(false);
    } catch (const winrt::hresult_error&) {
    }
    state_->smtc = nullptr;
  }
  if (relay_) {
    ::SetWindowLongPtrW(relay_, GWLP_USERDATA, 0);
    ::DestroyWindow(relay_);
    relay_ = nullptr;
  }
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
  } else if (call.method_name() == "takePendingUrls") {
    dart_ready_for_urls_ = true;
    flutter::EncodableList urls;
    urls.reserve(pending_urls_.size());
    for (const auto& u : pending_urls_) {
      urls.emplace_back(u);
    }
    pending_urls_.clear();
    result->Success(flutter::EncodableValue(std::move(urls)));
  } else if (call.method_name() == "setKeepDisplayOn") {
    bool on = false;
    if (const auto* b = std::get_if<bool>(call.arguments())) {
      on = *b;
    } else if (const auto* map = std::get_if<flutter::EncodableMap>(call.arguments())) {
      on = Flag(*map, "on", Flag(*map, "enabled", false));
    }
    if (state_) {
      state_->display_power_active = on;
      ApplyPowerPolicy(state_->playback_power_active, state_->display_power_active,
                       state_->eco_qos_disabled, state_->last_exec_state);
    }
    result->Success(flutter::EncodableValue(true));
  } else {
    result->NotImplemented();
  }
}

void MediaSession::SetListener(std::function<void(const NowPlaying&)> listener) {
  listener_ = std::move(listener);
}

void MediaSession::SendOpenUrl(const std::string& url) {
  if (url.empty() || url.size() > 4096) return;
  if (channel_ && dart_ready_for_urls_) {
    channel_->InvokeMethod("openUrl", std::make_unique<flutter::EncodableValue>(url));
  } else {
    if (pending_urls_.size() >= 8) pending_urls_.erase(pending_urls_.begin());
    pending_urls_.push_back(url);
  }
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
      const auto artist = Wide(Text(args, "artist"));
      music.Title(Wide(Text(args, "title")));
      music.Artist(artist);
      music.AlbumArtist(artist);
      music.AlbumTitle(Wide(Text(args, "album")));
      const int64_t track_num = Number(args, "trackNumber");
      const int64_t queue_cnt = Number(args, "queueCount");
      music.TrackNumber(track_num > 0 ? static_cast<uint32_t>(track_num) : 0u);
      music.AlbumTrackCount(queue_cnt > 0 ? static_cast<uint32_t>(queue_cnt) : 0u);
      const std::string genre = Text(args, "genre");
      auto genres = music.Genres();
      genres.Clear();
      if (!genre.empty()) genres.Append(Wide(genre));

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

    const bool is_playing = Flag(args, "playing", false);
    state_->playback_power_active = is_playing;
    ApplyPowerPolicy(state_->playback_power_active, state_->display_power_active,
                     state_->eco_qos_disabled, state_->last_exec_state);
    smtc.PlaybackStatus(is_playing ? wm::MediaPlaybackStatus::Playing
                                   : wm::MediaPlaybackStatus::Paused);
    const double raw_speed = Float(args, "speed", 1.0);
    const double speed =
        std::isfinite(raw_speed) ? std::clamp(raw_speed, 0.25, 4.0) : 1.0;
    smtc.PlaybackRate(speed);
    const std::string repeat = Text(args, "repeatMode");
    smtc.AutoRepeatMode(repeat == "one"
                            ? wm::MediaPlaybackAutoRepeatMode::Track
                            : (repeat == "all" ? wm::MediaPlaybackAutoRepeatMode::List
                                               : wm::MediaPlaybackAutoRepeatMode::None));
    smtc.ShuffleEnabled(Flag(args, "shuffle", false));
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
    const int64_t pos = duration > 0 ? std::clamp<int64_t>(Number(args, "positionMs"), 0, duration) : 0;
    timeline.Position(Ms(pos));
    smtc.UpdateTimelineProperties(timeline);
  } catch (const winrt::hresult_error&) {
  }
}

void MediaSession::Clear() {
  if (state_) {
    state_->playback_power_active = false;
    ApplyPowerPolicy(state_->playback_power_active, state_->display_power_active,
                     state_->eco_qos_disabled, state_->last_exec_state);
  }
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
  } else if (message == kRepeatMessage) {
    const auto mode = static_cast<wm::MediaPlaybackAutoRepeatMode>(wparam);
    const char* name = mode == wm::MediaPlaybackAutoRepeatMode::Track
                           ? "one"
                           : (mode == wm::MediaPlaybackAutoRepeatMode::List ? "all" : "none");
    channel_->InvokeMethod("repeat", std::make_unique<flutter::EncodableValue>(std::string(name)));
  } else if (message == kShuffleMessage) {
    channel_->InvokeMethod("shuffle", std::make_unique<flutter::EncodableValue>(wparam != 0));
  }
}

LRESULT CALLBACK MediaSession::WndProc(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam) {
  if (message == kButtonMessage || message == kSeekMessage ||
      message == kRepeatMessage || message == kShuffleMessage) {
    auto* self = reinterpret_cast<MediaSession*>(::GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    if (self != nullptr) self->Deliver(message, wparam, lparam);
    return 0;
  }
  return ::DefWindowProcW(hwnd, message, wparam, lparam);
}
