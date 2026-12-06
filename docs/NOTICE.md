# Notices and attribution

Auvy is licensed under the **GNU General Public License v3.0**. See [LICENSE](../LICENSE).

## Copyright

Copyright © 2026 Akram Ahmed.

Auvy is free software: you can redistribute it and/or modify it under the terms of
the GNU General Public License as published by the Free Software Foundation, either
version 3 of the License, or (at your option) any later version.

It is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY;
without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
PURPOSE. See [LICENSE](../LICENSE) for the full terms.

Portions are copyright their respective authors: see [Derived code](#derived-code)
below, and the per-file headers those files carry.

## Additional terms under GPL-3.0 §7

The following supplement the GPL, using the two categories §7 permits. They are
**not** further restrictions: they add nothing to what you may do with this code,
only to what you must keep while doing it. Everything the GPL grants (using,
studying, modifying, redistributing, running your own build against your own
infrastructure) is granted here without exception.

**Under §7(b): preservation of author attributions.** If you convey this work, or
a work containing part of it, you must preserve:

* the copyright notice above, in the source you distribute; and
* an attribution to *Auvy — © 2026 Akram Ahmed, GPL-3.0* in the Appropriate Legal
  Notices your work displays. In this program those notices are the About screen
  and the licence page it opens; in yours, wherever you show equivalent notices.

Preserving is all that is asked. You are free to add your own notices beside it,
and nothing here obliges you to advertise, endorse, or credit in a README, a store
listing, or any marketing material.

**Under §7(c): no misrepresentation of origin.** A modified version must be marked
in a reasonable way as different from the original, and must not present itself as
Auvy or imply that it comes from, or is endorsed by, this project or its author. In
practice: change the application name, the package identifier and the launcher
icon. GPL-3.0 grants copyright permissions and says nothing about trademarks (see
[Trademarks](#trademarks)), so the name and marks are not licensed with the code.

**Why these two and no others.** §7 lists exactly which additional terms may
accompany the GPL, and any term outside that list is a further restriction a
recipient is entitled to strip out. That would make it worse than useless,
because it would misrepresent what this licence actually requires. Attribution
preservation and origin non-misrepresentation are on the list. A term such as "you
may not remove the account-approval gate" is not, and is deliberately absent: the
gate is enforced by a server this licence does not cover, which is architecture
rather than a licence condition.

If you received this work with any term not permitted by §7, you may remove it.

## Why GPL-3.0

Auvy contains code derived from GPL-3.0 projects, so it is GPL-3.0 too. That is not
a formality: GPL-3.0 is a copyleft licence, and a work containing derived code must
be released under the same terms, with its complete corresponding source offered to
everyone who receives the binary.

This was chosen deliberately over the alternatives (removing the affected feature,
or replacing it with a paid commercial service), because it keeps the feature, costs
nothing, and is honest about where the code came from.

## Derived code

### Song recognition: `lib/logic/recognition/audio_fingerprint.dart`

A Dart port of the Shazam audio-fingerprinting implementation, with this lineage:

| Project | Author | Licence |
| --- | --- | --- |
| [SongRec](https://github.com/marin-m/SongRec) | marin-m | GPL-3.0 |
| [Metrolist](https://github.com/MetrolistGroup/Metrolist) (`ShazamSignatureGenerator.kt`) | Metrolist Group | GPL-3.0 |
| [MusicRecognizer](https://github.com/aleksey-saenko/MusicRecognizer) | aleksey-saenko | GPL-3.0 |

Auvy's file is a line-for-line port of Metrolist's Kotlin, which in turn ports
SongRec's C++/Rust. Translating code into another language does not escape
copyright (a port is a derivative work), so this is the reason Auvy is GPL-3.0,
and these authors are the reason the feature exists at all.

**If this file is ever removed, Auvy's licence obligation does not automatically
change.** Check whether anything else derived remains before relicensing.

### Approaches and mechanisms

Auvy's development involved reading other open-source YouTube Music clients:
**Metrolist**, and the [InnerTune](https://github.com/z-huang/InnerTune) /
[OuterTune](https://github.com/DD3Boh/OuterTune) lineage it credits as its own
upstream, all GPL-3.0. Some of Auvy's approaches were arrived at with those in
view: the play-cache promotion model, the "cache what you finished" rule,
YouTube-recommendation autoplay seeding, and using a plain WebView for sign-in.

Those are **ideas and protocol facts, not copied code.** Only expression is
copyrightable; a mechanism, an API sequence, or the knowledge that a particular
InnerTube client returns un-throttled URLs is not. They are credited here
regardless, because the debt is real even where the law does not require the
notice.

### Design: Flow

Auvy's interface follows [Flow](https://github.com/Flow-Tube/Flow)
(© 2025-2026 A-EDev, GPL-3.0) throughout, on the phones and the computer:
the page layouts, menus and sheets, the player and its pull-up queue, the
floating mini player, the settings and hub pages, the wide desktop player with
its Up next and Lyrics pane, and the motion between screens. Animation
timings, spring constants and sizes were read from Flow's Kotlin/Compose
source and reproduced in Flutter.

Autoplay's station follows Flow's radio planner and radio ranking
(`MusicRadioPlanner`, `MusicBrainRanker`): a station refills from its seed
and the songs placed closest to it rather than from its latest pick, holds
at most two songs per artist, aims for about a third new artists and never
plays one artist twice running. Those rules and numbers come from Flow's
source; Auvy's version is `lib/logic/station_planner.dart`.

No Flow source file was copied: Flow is written in Kotlin and Auvy in Dart,
and what was taken is its design and those values. Flow is credited here, in
the README and on the app's licence page because the debt is plain to anyone
who has used both, whatever the law requires. Its licence matches Auvy's.

### How derivation was checked

Parts of Auvy that resemble Metrolist were compared file by file against the
upstream sources, looking at what survives a translation between languages:
algorithmic constants, identifier names and string literals.

| Auvy file | Shared algorithmic constants | Finding |
| --- | --- | --- |
| `audio_fingerprint.dart` | **47 of 48** | Genuine port |
| song recognition service | 1 (`44100`) | Independent |
| theme / privacy / stream-sources screens | 0–6 of 38 | Independent |
| WebView sign-in | 0 | Independent |
| in-app changelog | 2 (`200`, `0.5`) | Independent |
| screenshot blocking | 0 | Independent |

No shared string literals in any case but the fingerprinter. That is the one
real derivation, and its attribution stays: above, in the file's own header, and
in the app's About screen. Rewriting it would not change that, because those 48
constants *are* the Shazam signature format, so any working implementation
shares them.

## Bundled third-party libraries

Auvy's third-party direct dependencies are open-source packages under MIT, BSD and
Apache-2.0 licences (all permissive, none copyleft). Their notices, and those of
the packages they depend on, are shown in the app under **Settings → Info →
About → Open-source licences**, generated from package metadata so the list can't go stale. The
same page carries the native SDKs each platform links, which package metadata
doesn't cover: Firebase everywhere; AndroidX, Media3 (ExoPlayer), Material
Components, Guava and Kotlin on Android; gRPC, Abseil, BoringSSL, LevelDB,
nanopb and Google's other support libraries on iPhone and Mac; and the Apache
License 2.0 text most of them are under.

Three packages are vendored under `third_party/` with small changes, each
keeping its own licence and explaining the change in an `AUVY_PATCH.md`:
[audio_service](https://github.com/ryanheise/audio_service) by Ryan Heise (MIT),
[media_kit_libs_windows_audio](https://github.com/media-kit/media-kit) by Hitesh
Kumar Saini (MIT) and [metadata_god](https://github.com/KRTirtho/metadata_god)
by Kingkor Roy Tirtho (MIT).

One native library is bundled too, in the iPhone build only:
[libwebp](https://chromium.googlesource.com/webm/libwebp) (Copyright (c) 2010,
Google Inc., BSD-3-Clause), used to store custom covers as WebP because iOS can
read WebP but not write it. Its notice is registered on the same licence page.

### Windows

The Windows build bundles native code of its own. Its setup installs a
`licenses` folder beside the app holding Auvy's licence and every notice below;
libmpv's and WebView2's are also on the app's licence page.

| Component | Licence | How it ships |
| --- | --- | --- |
| [mpv](https://mpv.io) v0.41.0, built with `-Dgpl=false` | LGPL-2.1-or-later | In `libmpv-2.dll`, a separate library that can be replaced |
| [FFmpeg](https://ffmpeg.org) N-128405-g2546b6f06, built with `--enable-version3` and without `--enable-gpl` or `--enable-nonfree` | LGPL-3.0-or-later | In `libmpv-2.dll` |
| Vulkan loader, from the LunarG Vulkan Runtime 1.4.328.1 | MIT and Apache-2.0 | `vulkan-1.dll` beside the exe, because `libmpv-2.dll` imports it (Auvy never uses Vulkan) |
| [Firebase C++ SDK](https://github.com/firebase/firebase-cpp-sdk) | Apache-2.0, with the third-party components listed in its `NOTICES` | Linked into `auvy.exe` by the FlutterFire plugins |
| [WebView2 SDK](https://www.nuget.org/packages/Microsoft.Web.WebView2) loader | Microsoft's BSD-style licence | Linked into `auvy.exe` for the sign-in window |
| Microsoft Visual C++ runtime (`msvcp140.dll`, `vcruntime140*.dll`) | Microsoft's redistribution terms for Visual Studio | Beside the exe, so Auvy starts without the separate redistributable |

`libmpv-2.dll` is the unmodified `mpv-dev-lgpl-x86_64-20261104-git-fba63421a8`
release of [mpv-winbuild](https://github.com/zhongfly/mpv-winbuild) (built with
[mpv-winbuild-cmake](https://github.com/shinchiro/mpv-winbuild-cmake)), pinned
by its SHA-256. Taken together its contents are under the GNU LGPL version 3,
which is compatible with Auvy's GPL-3.0; those repositories publish the
complete corresponding source and build scripts. Why it replaced the package's
2023 build is in `third_party/media_kit_libs_windows_audio/AUVY_PATCH.md`. The
Visual C++ runtime is a System Library in the sense of GPL-3.0 §1: it
accompanies the compiler, so it is not part of Auvy's corresponding source.

### Mac

The Mac build bundles these inside `Auvy.app/Contents/Frameworks`, and carries
their licences in `Auvy.app/Contents/Resources/licenses`: Auvy's GPL, the LGPL,
libmpv's notice, the Apache License, and the licence file of every Swift
package linked into the app, copied from the ones the build used. libmpv's
notice is also on the app's licence page.

| Component | Licence | How it ships |
| --- | --- | --- |
| [mpv](https://mpv.io) and [FFmpeg](https://ffmpeg.org), the "default" (decoders only, no GPL code) flavour | LGPL | `Mpv`, `Avcodec`, `Avformat`, `Avutil`, `Avfilter`, `Swresample` and `Swscale` frameworks, separate libraries that can be replaced |
| [mbedTLS](https://github.com/Mbed-TLS/mbedtls) | Apache-2.0 | `Mbedtls`, `Mbedcrypto`, `Mbedx509` frameworks, for libmpv's secure connections |
| [Firebase Apple SDK](https://github.com/firebase/firebase-ios-sdk) and its gRPC, Abseil, BoringSSL, LevelDB and nanopb | Apache-2.0 and BSD-style | Linked into the app by the FlutterFire plugins |

The libmpv frameworks are the unmodified "libmpv-xcframeworks v0.6.0
macos-universal-audio-default" release of
[libmpv-darwin-build](https://github.com/media-kit/libmpv-darwin-build), which
publishes their complete corresponding source and build scripts.

**One modified Firebase file.** The published Mac app isn't signed through
Apple, so it can't use the keychain the way Firebase Auth expects without
asking for the user's password after every update. Its build replaces Firebase
Auth's `AuthKeychainStorageReal.swift` with
`tool/macos_release/AuthKeychainStorageReal.swift`, which keeps the same items
in a private file. The file says it was changed and keeps Google's Apache-2.0
notice; nothing else in Firebase is modified.

### Android

Some Android icons (the widget, shortcut and Android Auto tab icons in
`android/app/src/main/res/drawable`) use path data from Google's
[Material Icons](https://github.com/google/material-design-icons), under the
Apache License 2.0.

## Cover artwork

The optional playlist covers offered in the app are community artwork published on
Reddit by its author, who permitted free use for non-commercial and hobby
purposes. Auvy's use fits that: it is not sold, carries no advertising and has no
in-app purchases. The images are served at runtime rather than bundled, and are not
included in this source distribution; a fork should supply its own.

Auvy fetches no artwork from any third-party image search service; the cover
library is a fixed, licensed set.

**GPL-3.0 does not cover artwork.** It is a software licence; images carry their
own terms, and an unlicensed image is no more usable in a GPL project than in a
closed one.

## Trademarks

Service names (YouTube, Spotify, Last.fm, ListenBrainz, Shazam) are
trademarks of their respective owners and are used **descriptively**, to say what
Auvy interoperates with. Auvy is not affiliated with, endorsed by, or sponsored by
any of them.

**Their logos are deliberately not bundled.** GPL-3.0 grants copyright
permissions and says nothing about trademarks, and another project shipping a mark does
not license it for this one. The one exception is the GitHub mark on the About
screen's link to this repository, used as GitHub's logo guidelines allow for
linking to a project on GitHub.

## What Auvy is

An independent, unofficial client. It reaches music services through interfaces
those services do not publish for third-party apps, which may stop working at any
time and may affect the account used to sign in. Provided as is, without warranty.
Not for sale.
