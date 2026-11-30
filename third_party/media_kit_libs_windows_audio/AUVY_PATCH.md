# media_kit_libs_windows_audio 1.0.9, patched for Auvy

Upstream: https://pub.dev/packages/media_kit_libs_windows_audio (MIT, see
LICENSE). Used through `dependency_overrides` in Auvy's pubspec.yaml. Windows
only: the phones play through their own native players.

## Why

The package's whole job is to download a libmpv archive and ship its
`libmpv-2.dll` with the app; media_kit loads that DLL at run time. Upstream
pins `mpv-dev-x86_64-20230924-git-652a1dd.7z`, an audio-only build of
libmpv and FFmpeg from September 2023, and media-kit no longer publishes new
ones. FFmpeg's demuxers and decoders read untrusted data (radio and podcast
streams from any host), and FFmpeg has had many security fixes since.

## The change (windows/CMakeLists.txt only)

- **A current LGPL libmpv**: the newest `mpv-dev-lgpl-x86_64` archive from
  https://github.com/zhongfly/mpv-winbuild (built with shinchiro's
  mpv-winbuild-cmake). Plain x86_64, not `-v3`, which needs AVX2.
- **The Vulkan loader**: that libmpv imports `vulkan-1.dll` (a normal import,
  not delay-loaded). Graphics drivers install it, but without one the DLL would
  not load at all, so `vulkan-1.dll` from the LunarG Vulkan Runtime components
  ships next to it. Auvy never uses Vulkan.
- **Pinned by SHA-256, cached outside the build**: each archive is fetched once
  into `%LOCALAPPDATA%\Auvy\build-cache\libmpv` (or `$AUVY_BUILD_CACHE\libmpv`)
  and checked against its pin on every configure. The builders keep only about
  a month of releases, so the cache is what keeps old pins buildable;
  `release_windows.ps1`'s clean worktree finds it too. A missing or mismatching
  archive stops the build; there is no fallback to anything else.
- **Unpacked into a folder named after the pin** (`libmpv-<sha prefix>`):
  upstream unpacked into a fixed folder only when it was empty, so a new pin
  would have kept bundling the previous DLL without an error.

What runs: `windows_player.dart` sets `vid=no`, `audio-display=no` and
`ytdl=no` before anything loads, so the full build's video decoders and cover
art stay closed and no web address is handed to an external downloader.

## Checked for the 2026-11-04 pin

- SHA-256 `c346985595b02278e0f7ff83a49382178523f9297dd4fe4a90bfca3aedba4404`,
  equal to the `digest` GitHub publishes for the asset.
- Licence, from the build recipe (the DLL is linked with LTO and does not
  embed FFmpeg's configure line or licence string; the one `--prefix=` line
  in it is libvpx's, not FFmpeg's): zhongfly/mpv-winbuild's
  `compile-lgpl-libmpv.patch` removes `--enable-gpl` and the GPL-only
  libraries (x264, x265, rubberband, dvdnav…) and sets mpv `-Dgpl=false`;
  the base `packages/ffmpeg.cmake` keeps `--enable-version3` (for OpenSSL)
  and has no `--enable-nonfree`. So FFmpeg is LGPL version 3 or later, mpv
  LGPL 2.1 or later. The binary agrees: no x264 or x265 encoder in it.
- Versions: mpv `v0.41.0-1437-gfba63421a`, FFmpeg `N-128405-g2546b6f06`.
- Layout: `libmpv-2.dll` (97 MB) at the root, `include/mpv/`.
- Vulkan Runtime 1.4.328.1 components, SHA-256
  `293efbb2c11e60429df7770f40e3c5c811a7fa42af81de0cc41e8718ddb2b373`.
- Licence notices: `windows/licenses/libmpv.txt` and `Vulkan loader.txt`.

## Refreshing (about monthly; the point is a current FFmpeg)

1. Take the newest `mpv-dev-lgpl-x86_64-<date>-git-<hash>.7z` release asset.
2. Download it into the cache folder; its SHA-256 must equal the release's
   published digest.
3. Check the licence in the builder's recipe at that release (the LGPL patch
   still removes `--enable-gpl` and the GPL-only libraries; no
   `--enable-nonfree`; whether `--enable-version3` is set), that the DLL has
   no x264/x265 encoder in it, the mpv and FFmpeg versions, and
   `dumpbin /dependents` for any new import.
4. Put the name, URL and SHA-256 in windows/CMakeLists.txt and the version in
   `windows/licenses/libmpv.txt`, build, and play: a fetched song, a gapless
   change, seek, pause and resume, volume, media keys, a radio station, a
   podcast, an output-device switch. Then the audio effects, which need
   FFmpeg's libavfilter (`equalizer`, `asetrate`, `aresample`, `atempo`,
   `astats`): the equaliser audibly changes the sound, a key shift keeps the
   speed and the lyrics in time, and the cover glow follows the music. A
   build without them makes every file refuse to open until the effects
   switch themselves off; the activity log then says "audio effects failed
   to build".

## Upgrading the package

Copy the new release here (without `example/`), carry the CMake change over,
and keep the pins.
