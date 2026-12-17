# Developing Auvy

A guide for anyone who wants to read, build or change the code. For what the
app does, see the [README](../README.md); for installing it on an iPhone, see
[INSTALL.md](INSTALL.md).

---

## The big picture

Auvy is a Flutter app with a small native layer and a server-side helper. This
repository is the app's source release: what it takes to build, run and modify
the app. The server side (a Cloudflare Worker and the Firestore setup) is not
part of it.

| Part | Language | Lives in | Job |
| --- | --- | --- | --- |
| App | Dart (Flutter, Riverpod) | `lib/` | UI, library, search, recommendations, queue logic, backup |
| Android player | Kotlin (media3/ExoPlayer) | `android/app/src/main/kotlin/` | Playback (each song fetched whole in byte ranges, then played from the file, as on iOS), audio focus, song-recognition capture, alarm, widgets, Quick Settings tile, shortcuts, shared links |
| iOS player | Swift (AVFoundation) | `ios/Runner/` | The same platform channels as Android, plus Siri and Shortcuts (see [ios/README.md](../ios/README.md)) |
| iOS widgets | Swift (WidgetKit) | `ios/AuvyWidget/`, `ios/Shared/` | Home-screen, lock-screen and Control Center widgets; the data they share with the app |
| Computer platform layer | Dart (media_kit/libmpv, FFI) | `lib/core/desktop/` | Answers the phones' platform channels on Windows and the Mac, with the same methods: the player, the range fetcher, storage, window and system calls |
| Windows runner | C++ (Win32, WebView2, C++/WinRT) | `windows/runner/` | The window, the sign-in window, Windows' media panel and media keys, crash reports |
| Mac runner | Swift (AppKit, WKWebView) | `macos/Runner/` | The window, the sign-in sheet, keep-awake, notifications, secure-file writes, and the in-place DMG updater (`AuvyMacUpdater`). Now Playing and media keys come from audio_service's own Mac support |
| Computer layout | Dart (Flutter) | `lib/presentation/desktop/` | The shell used on a wide computer window, in Flow's wide layout: sidebar, now-playing bar, the Up next pane, track tables, menus. Pages marked `DesktopWidePage` take the window and lay their rows out in columns (`DesktopShell.rows`) |
| Worker | JavaScript (Cloudflare Workers) | not in this repository | Verifies sign-ins, gates access, holds the API keys, proxies metadata |
| Backup store | Firestore | your Firebase project | Encrypted, chunked library backups and Listen Together rooms |

Two design points explain most of the structure:

- **Audio never goes through the Worker.** Dart resolves a stream URL and the
  native player fetches the bytes itself, in small ranges, to a file it then
  plays, re-resolving when a URL expires.
- **The app ships no API keys.** Anything that needs a key goes through the
  Worker, which holds it as a secret.

## Where things are

```
lib/
  main.dart          app start-up, the print interceptor, the headless entry point
  core/              low-level helpers: backend config, native player bridge,
                     navigation, networking, caches; desktop/ answers the
                     platform channels on Windows and the Mac
  data/              plain models (Song, Album, podcasts, radio, …)
  logic/             the player's behaviour, split into extensions of
                     PlayerNotifier: playback, queue, smart (autoplay and
                     recovery) and system (native events, sessions); plus the
                     audio cache, song-recognition fingerprinting and
                     autoplay's station (station_planner.dart, after Flow)
  providers/         Riverpod state: player, library, account, home feed, …
  services/          talking to the outside world: catalogue API, lyrics,
                     cloud sync, updater, podcasts, radio, …
  presentation/      pages/ (one file per screen), widgets/, and desktop/
                     (the computer layout)
android/             the Kotlin player and Android integration
ios/                 the Swift player and iOS integration
windows/             the Windows runner (C++) and the native libraries' notices
macos/               the Mac runner (Swift)
tool/                build, packaging and installer scripts
```

Good first files to read: `lib/providers/player_provider.dart` (the player's
state), `lib/core/native_audio_engine.dart` (the Dart side of the native player
channel), and `android/.../NativePlayerManager.kt` or
`ios/Runner/AuvyPlayer.swift` (the native side of it).

---

## Setting up

You need:

- **Flutter** (Dart SDK 3.10 or newer).
- **Android:** Android SDK 37 and a JDK 17. The app runs on Android 8.0+.
- **iOS:** a Mac with Xcode, CocoaPods and a Rust toolchain (see
  [ios/README.md](../ios/README.md)). The app runs on iOS 15+. `pod install`
  also brings in **libwebp**: iOS can read WebP but not write it, and custom
  covers are stored as WebP (Android writes WebP itself).
- **Windows:** 64-bit Windows 10 or 11 with Developer Mode on (Flutter links
  plugins with symlinks), Visual Studio 2022 or newer with "Desktop
  development with C++", and a Rust toolchain (`rustup`), which `metadata_god` builds with. The
  first build downloads Google's Firebase C++ SDK (several GB unpacked) and
  libmpv. For the installer, [Inno Setup 6](https://jrsoftware.org/isdl.php).
- **Mac:** Xcode and a Rust toolchain, as for iOS. The Mac app runs on macOS
  12+ and uses the iPhone's Firebase settings (`ios/Runner/GoogleService-Info.plist`),
  so there's no separate config file.

Then:

```sh
flutter pub get
```

### Configuration a fork has to supply

This repository contains no keys and points at no backend. You provide:

| What | Where | Needed for |
| --- | --- | --- |
| `.env` (copy `.env.example`) | repo root, gitignored | `AUVY_WORKER_HOST`, the host of your deployed Worker |
| `google-services.json` | `android/app/` (a `.template` is included) | Firebase on Android (cloud backup, sign-in), and on Windows: `tool/build_windows.ps1` passes its values as `AUVY_FIREBASE_*` defines |
| `GoogleService-Info.plist` | `ios/Runner/` | Firebase on iOS, and on the Mac: `tool/build_macos.sh` passes its values as `AUVY_FIREBASE_*` defines |
| Reversed client id | `ios/Runner/Info.plist` URL scheme | Google Sign-In on iOS |
| Release keystore | `android/key.properties` | Signing Android releases (without it, release builds use the debug key) |
| Your own backend | not in this repository | Sign-in approval, backup tokens, metadata proxies: a server answering the routes the app calls (see `lib/core/backend_config.dart` and the services that use it) |

**Why `.env` matters:** keys and the Worker host are passed to the compiler as
`--dart-define` values rather than bundled as files, so nothing can be unzipped
out of the app. The catch is that a plain `flutter build` still succeeds without
them; the app then can't reach its backend, and cloud backup, update checks and
artist metadata quietly return nothing. The build scripts below read `.env` for
you.

The defines the code reads:

| Name | Used for | Required? |
| --- | --- | --- |
| `AUVY_WORKER_HOST` | the whole backend (sign-in gate, backup, updates, metadata) | yes |
| `SPOTIFY_CLIENT_ID` | a fallback for importing Spotify playlists (the secret half is refused by the build scripts: a define is readable inside the app) | no |
| `AUVY_DEBUG_LOG` | also copies log lines to the system log (see Diagnostics) | rarely |
| `AUVY_FORCE_SPLASH` | always shows the splash screen | debugging only |

---

## Building

```sh
./tool/build_android.sh           # Android release APK
./tool/build_ios.sh release       # iOS (see ios/README.md)
./tool/build_windows.ps1          # Windows release (PowerShell)
./tool/build_macos.sh release     # Mac (or `run` for a debug run)
```

All four read `.env` and pass every line as a `--dart-define`. The Android APK
ends up in `build/app/outputs/flutter-apk/app-release.apk`; the Windows app is
the whole folder `build/windows/x64/runner/Release`, not just its `auvy.exe`.

On Windows, `./tool/build_windows.ps1 -Run -Mode profile` runs the app with
logs and release-like speed (judge performance there, never in a debug run),
and `./tool/install_windows.ps1` installs your release build for your user
the way the setup does (`-Uninstall` removes it). A development run and an
installed copy share `%APPDATA%\Auvy`, so only one runs at a time: a second
launch brings the running window forward and exits.

`build_macos.sh` signs with your Apple team (`team=` in the gitignored
`tool/.identity.local`), because a team-signed Mac app can use the keychain the
way the iPhone does. Firebase keeps the local backup store in one folder per
Firebase project, so only one Mac build runs at a time: quit an installed Auvy
before a development run.

For day-to-day work, `flutter run` is fine; add
`--dart-define=AUVY_WORKER_HOST=...` if you need the backend.

Notes:

- The release APK contains only the ARM ABIs (`arm64-v8a`, `armeabi-v7a`). Use a
  debug build for x86 emulators.
- Android release builds run R8. Test the actual release build after changing
  anything that uses reflection; problems only show up at runtime.

### Versioning and releases

- Bump `version:` in `pubspec.yaml` **and** `versionCode` / `versionName` in
  `android/app/build.gradle.kts`. `versionCode` must only ever increase: Android
  won't install a lower one over a higher one.
- Tag GitHub releases with the version, e.g. `v1.5.4`, and raise the version
  for every release: the in-app updater compares versions, and a tag without a
  build reads as build 0, so a rebuild under the same version is not offered.
- A release carries `app-release.apk` (Android), `app-release.ipa` (signed ad
  hoc with the App Group SideStore reads) plus `source.json` (iPhone; see
  [ios/README.md](../ios/README.md)), `app-release.exe` (Windows), and
  `app-release.dmg` (Mac), along with optional `.sha256` sidecars. Windows and
  Mac take their version from `pubspec.yaml` and auto-update silently in place
  on launch.
- Sign the Windows setup before uploading it: `./tool/sign_update.sh <setup.exe>`
  writes `<setup.exe>.sig`, which goes up next to it. The Windows app installs
  an update only when that signature is made by the release key and checks
  against the public key built into the app
  (`lib/services/update_signature.dart`); a release without it stays
  uninstalled. The key is made once with `./tool/make_update_signing_key.sh`
  (encrypted under `~/Library/Application Support/AuvyRelease`, passphrase in
  the login keychain); back both up, because a lost key means installed
  copies can no longer update themselves. The Mac app checks its own pinned
  certificate instead.
- Build published files with the release scripts, not the everyday ones:
  on a Mac, `./tool/release_ios.sh <version>` (the `.ipa` and `source.json`),
  `./tool/release_macos.sh <version>` (the `.dmg`) and
  `./tool/release_android.sh <version>` (`app-release.apk`); on Windows,
  `.\tool\release_windows.ps1 <version>` (the setup). They build the
  committed code in a neutral folder, so the app names no folder on the build
  machine, and refuse to finish if one survives. An iPhone app can only be
  built on a Mac; Apple's tools don't run anywhere else.
- The Windows setup (`tool/windows_installer.iss`, Inno Setup) installs per
  user without administrator rights, carries the Visual C++ runtime next to
  the exe, and installs a `licenses` folder with the notices of the native
  libraries (see [NOTICE.md](NOTICE.md)). Never change its `AppId`: Windows
  recognises an installed Auvy by it, for updates and uninstalling. The setup
  isn't code-signed, so SmartScreen warns about it until it has a reputation.
  Its uninstaller offers to delete `%APPDATA%\Auvy`, the folder a development
  run uses too: when trying the uninstaller on a development PC, answer **No**.
- The Mac release isn't signed through Apple (that needs the paid developer
  program). `./tool/make_mac_signing_identity.sh` makes a self-signed "Auvy"
  certificate once, in its own keychain on the release Mac; keep that keychain
  backed up, since every release must carry the same signature.
  `release_macos.sh` builds without a team, signs every part with that
  certificate under the hardened runtime
  (`macos/Runner/PublicRelease.entitlements`), and refuses to finish if a
  binary isn't universal, a team or debugging entitlement got in, or anything
  names the build machine. People open it once per version with **Open
  Anyway**.
- Without a team the Mac release can't use the keychain silently: macOS would
  ask for the user's password after every update. So it keeps secure storage in
  a private file instead (`lib/core/desktop/mac_file_secure_storage.dart`, owner
  only), and the release script swaps Firebase Auth's keychain class for a file
  store (`tool/macos_release/`), only over the Firebase version it was checked
  against.
- Never pass a secret as a `--dart-define`: everything compiled in is readable
  inside the app. The build scripts refuse names that look like one.

---

## Tests

The test suite (over 2,000 tests) lives in the private development
repository and is not part of this source release; nothing here needs it to
build, run or change the app. Run `flutter analyze` before building a change.

---

## Diagnostics

Release builds don't write to the system log (it costs real frames on hot
paths). Instead, the app can record its own activity:

**Settings → Diagnostics → Record activity log**, then export it. The export is a
redacted text file (tokens and cookie values are stripped) and it works on an
ordinary release build, with no cable. Native events that matter (audio focus
changes, refused streams, network outages) are forwarded to it with a `native:`
prefix; everything else native goes to `logcat` / the Xcode console. On iPhone
the native player's diagnostics are forwarded in full (none of them fire per
chunk), so an export from an iPhone shows the Swift side too.

`AUVY_DEBUG_LOG=true` also mirrors every line to the system log. It is
not needed for the in-app log, and it slows the app slightly, so don't use it to
measure performance.

On the Mac, crashes go to macOS's own reports (Console → Crash Reports, or
`~/Library/Logs/DiagnosticReports/Auvy-*.ips`).

On Windows, an unhandled native exception writes a redacted crash report to
`%LOCALAPPDATA%\Auvy\crashes` (set `AUVY_CRASH_DUMP=1` to also capture a `.dmp`
minidump). Starting Auvy with `AUVY_HANG_REPORT=1` also samples the window
thread's stack whenever one message takes longer than 300 ms, into
`%LOCALAPPDATA%\Auvy\hangs.log`.

---

## Conventions

- **Comments explain why**, in plain language, for someone reading the code for
  the first time. Keep them short and about the code as it is now; history
  belongs in commit messages.
- **Comments are neutral and timeless.** They describe the code and the
  behaviour, not who did what or when: no first person ("we", "I"), no people
  ("the owner asked"), no particular phone ("the Galaxy did…"), no dates or
  first-hand stories ("seen on 20 October…"). When a past failure explains a
  decision, state it as behaviour ("some headphones send PAUSE now and then
  with nothing playing, and each one started Auvy"). Dated observations belong
  in tests and commit messages.
- **One copy of a rule.** When two places need the same decision, they call one
  function, and a test often checks that nobody reintroduces a second copy.
- **One kit per kind of screen.** The browse hubs (Podcasts, Radio,
  Audiobooks, Moods & genres) are built from
  `lib/presentation/widgets/hub_kit.dart`: titles, rails, category tiles,
  skeletons, list pages. Every selectable pill is `AuvyPill`
  (`widgets/auvy_pill.dart`). Category tiles take their look from their
  content (covers from the category itself, a colour from `colorForName`), never
  from a hand-made list of icons per name. "Go to the show / book" for a
  podcast episode or audiobook chapter goes through `widgets/spoken_word_nav.dart`.
  A new screen reuses these instead of growing its own copy.
- **Fail soft on the device, loudly in the log.** A missing platform feature
  degrades the feature, never crashes the app, and says why in the activity log.
- **Nothing secret in logs.** Tokens, cookie values, signed URL parameters and
  account identities never reach a log readable outside the app, and the
  activity log export redacts them. The activity log does name tracks (that is
  what makes it useful), which is why it is recorded only when the user turns
  it on and leaves the phone only when they export it.
