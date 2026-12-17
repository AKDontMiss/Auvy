#ifndef RUNNER_MEDIA_SESSION_H_
#define RUNNER_MEDIA_SESSION_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <functional>
#include <memory>
#include <string>
#include <vector>

// What the media panel was last given, for the notification-area icon.
struct NowPlaying {
  std::string title;
  std::string artist;
  bool playing = false;
  bool has_song = false;
  bool can_next = true;
  bool can_previous = true;
};

// The Windows side of `com.auvy.app/media_session`: Auvy as a media app to
// Windows, the counterpart of the phones' media session (Android's
// notification and lock screen, iOS's Now Playing). Through the System Media
// Transport Controls it puts the song in Windows' media panel (the taskbar's
// and the volume flyout's), with its cover, title, artist, play state and
// position, and takes that panel's buttons and the keyboard's media keys.
//
//   update {title, artist, album, artUrl or artPath, durationMs, positionMs,
//           playing, canNext, canPrevious}
//   clear
//
// Buttons come back to Dart as `button` with "play", "pause", "next",
// "previous" or "stop", and a seek from the panel as `seek` with milliseconds.
class MediaSession {
 public:
  MediaSession(flutter::BinaryMessenger* messenger, HWND window);
  ~MediaSession();

  MediaSession(const MediaSession&) = delete;
  MediaSession& operator=(const MediaSession&) = delete;

  // Told of every update and clear (the notification-area icon).
  void SetListener(std::function<void(const NowPlaying&)> listener);

  // Sends a button to Dart as a press in the media panel would: "play",
  // "pause", "next" or "previous". On the window thread.
  void Press(const char* button);

  // Forwards an external auvy:// deep link received from a second instance.
  void SendOpenUrl(const std::string& url);

 private:
  struct State;

  void Handle(const flutter::MethodCall<flutter::EncodableValue>& call,
              std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  void Update(const flutter::EncodableMap& args);
  void Clear();
  void Deliver(UINT message, WPARAM wparam, LPARAM lparam);

  static LRESULT CALLBACK WndProc(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam);

  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  // A message-only window: Windows raises the panel's events on a worker
  // thread, and the channel may only be used on the window thread, so each
  // event is posted here and sent on from there.
  HWND relay_ = nullptr;
  // Shared so a cover lookup still running at shutdown can tell it is gone.
  std::shared_ptr<State> state_;
  std::function<void(const NowPlaying&)> listener_;
  std::vector<std::string> pending_urls_;
  bool dart_ready_for_urls_ = false;
};

#endif  // RUNNER_MEDIA_SESSION_H_
