# audio_service 0.18.19, patched for Auvy

Upstream: https://pub.dev/packages/audio_service (MIT, see LICENSE). Used
through `dependency_overrides` in Auvy's pubspec.yaml.

## The one change

`android/src/main/java/com/ryanheise/audioservice/AudioService.java`, the
media browser service (section marked "Auvy patch: who may browse the
library").

The service is exported, as Android requires of a media browser, and upstream
answers every app that connects with the whole library: playlists, recently
played, the library's sections. Any app installed on the phone could list
them. Patched, only trusted callers browse:

- this app, the system (uid 1000) and root;
- apps preinstalled on the device (FLAG_SYSTEM / FLAG_UPDATED_SYSTEM_APP):
  the system's media controls, Bluetooth, the maker's media panel;
- the media hosts in `TRUSTED_PACKAGES` (Android Auto, Wear OS, Assistant,
  Maps, Waze, Android Automotive), and only when the package name belongs to
  the calling uid.

Any other app is refused (`onGetRoot` returns `null`). An empty root would not
do, because a connection that completes hands the app the media session: the
queue, the metadata, and play-by-id, which lists any folder by playing it. Media
buttons (MediaButtonReceiver) and the system's own controls
(MediaSessionManager) don't connect here, so they keep working.

Every folder, item and search request checks its caller again, because a
browser can ask for any id, not only the root's. And the session's library
commands (play/prepare by id, search or uri, rating, queue edits, custom
actions such as the like toggle) check the controller that sent them
(`controllerMayUseLibrary`), for a session reached another way; transport
controls stay open to all. Below Android 9 the platform doesn't name the
controller, so there those commands are allowed, as upstream does.

## The build file

`android/build.gradle.kts` uses the app's androidx.media and androidx.core
versions (see `android/app/build.gradle.kts`) and compiles against the SDK
that androidx.core requires (37 for 1.19); Android Gradle plugin 9 refuses a
library compiled against less. The lines are marked "Auvy".

## Upgrading audio_service

Copy the new release here (without `example/` and `test/`), carry the marked
section over into its `AudioService.java`, reapply the build file lines above,
and run
`test/media_browser_trust_test.dart`, which fails if the check is missing.
