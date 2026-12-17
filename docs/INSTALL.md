# Installing Auvy on iPhone, Windows and Mac

Auvy isn't on the App Store. On iPhone it's installed with **SideStore**, which
signs the app with your own Apple ID.

> Auvy plays from your own YouTube account. It isn't affiliated with, endorsed
> by, or connected to YouTube or Google.

On Android none of this is needed: the app installs and updates itself. On a
computer it's an ordinary download: see [Windows](#windows) and [Mac](#mac) at
the end.

---

## What this involves

SideStore uses the same mechanism Apple provides for developers testing their
own apps. Nothing is jailbroken, no security setting is turned off, and Auvy
runs in the same sandbox as any App Store app.

Two limits of a free Apple ID to know up front:

* **The signature lasts 7 days.** SideStore renews it, by hand or with a
  shortcut that runs by itself (see [Refreshing automatically](#refreshing-automatically)),
  which is why SideStore has to stay installed.
* **Only 3 sideloaded apps at a time**, and SideStore itself is one of them.
  Auvy's home-screen widget counts as one too, so SideStore, Auvy and its widget
  fill all three. If you sideload other apps, SideStore offers to leave app
  extensions out when installing Auvy: say yes and everything works except the
  widget (Siri, the icon's shortcuts and opening links are part of the app).

---

## One-time setup

You need a computer once, for the first step: a Mac, a 64-bit Windows PC,
Linux, or a Chromebook with Linux turned on. A borrowed one is fine. After that
the phone looks after itself.

1. **Install SideStore with iloader.** Follow SideStore's guide at
   <https://docs.sidestore.io>. It has you install **iloader** from
   <https://iloader.app> on the computer, connect the phone with a cable, sign
   in with an Apple ID and choose the stable SideStore; iloader installs
   SideStore and sets it up. That guide is the authority, and the steps change
   between versions. Only get SideStore and iloader from those two sites: they
   ask for your Apple ID, so a lookalike copy is the one way this can really go
   wrong.
2. **Install LocalDevVPN** from the App Store and turn it on whenever SideStore
   installs or refreshes something. It only connects the phone to itself; no
   traffic leaves the phone through it.
3. **Finish on the phone** as SideStore's guide describes: trust your Apple ID
   in **Settings → General → VPN & Device Management**, then open SideStore and
   sign in with the same Apple ID you used in iloader. A free one works.

> **Consider a secondary Apple ID.** Giving any app your Apple account is worth
> limiting, and a separate free account costs nothing. That's general good
> practice, not a comment on SideStore.

---

## Adding Auvy

Scan this with the iPhone's **Camera** and tap the banner that appears:
SideStore opens and adds Auvy's source.

<p><img src="images/sidestore-add-source.png" alt="QR code that opens SideStore and adds Auvy's source" width="200"></p>

Reading this on the iPhone itself? In SideStore, go to **Sources → +** and add
this URL instead:

```
https://github.com/AKDontMiss/Auvy/releases/latest/download/source.json
```

Then install Auvy from that source.

---

## Refreshing automatically

SideStore has to renew Auvy's signature at least once every 7 days, with
LocalDevVPN on and the phone on Wi-Fi. A Shortcuts automation can do it for
you, for example each time you plug the phone in at home. Set it up once.

Auvy walks you through this too: **Settings → Info → SideStore refresh →
Refresh automatically**, with buttons into the Shortcuts app and a check that
the first run reached Auvy.

**1. Make the shortcut.** In the **Shortcuts** app, tap **+** and add these
actions in this order:

1. **Set VPN**: **Connect**, **LocalDevVPN**.
2. **Wait**: 3 seconds, so the VPN is up.
3. **Refresh All Apps**: SideStore's action. It refreshes SideStore itself too,
   which matters: a SideStore that runs out needs the computer again.
4. **Set VPN**: **Disconnect**, **LocalDevVPN**.
5. **Mark Auvy as Refreshed**: Auvy's action, on iOS 16 and later. It tells
   Auvy the renewal happened, so its reminders count from now, and says how
   long Auvy is now signed for. It runs only if the refresh worked, because a
   failed step stops the shortcut. To keep it quiet, tap the arrow on it and
   turn off **Show When Run**.

Name it, for example, "Refresh SideStore", and run it once by hand to check
that it finishes.

There's no ready-made shortcut to download, because SideStore installs each
app under your own Apple ID. A shortcut made on another phone points at that
phone's SideStore and Auvy, and its two app steps wouldn't find yours.

**2. Let it run by itself.** iOS doesn't let automations be shared, so this
part is always done on your own phone. In the **Automation** tab, tap **+**
(on iOS 15 and 16, **Create Personal Automation**), choose **Charger → Is
Connected**, and pick the shortcut (on iOS 15 and 16, add **Run Shortcut** and
choose it). Let it run without asking: **Run Immediately** on iOS 17 and
later; on iOS 15 and 16, turn off **Ask Before Running** if it's offered. A
second automation at a fixed **Time of Day** is a good backup.

Good to know:

* SideStore refreshes over **Wi-Fi**; its guide calls mobile data unsuitable.
  Plugging in at home usually means Wi-Fi.
* If **Refresh All Apps** fails when the automation runs but works when you
  run the shortcut by hand, add **Open App: SideStore** just before it. It
  needs the phone unlocked, so use it with the charger automation rather than
  an overnight one.
* If a refresh takes long, SideStore may ask to be opened to finish. Open it
  once; the next run carries on.
* If SideStore or Auvy is ever reinstalled with a different Apple ID, the
  shortcut shows their steps as unknown actions. Delete those steps and add
  them again.
* Keep Auvy's notifications allowed as a safety net (**Settings → Info →
  SideStore refresh**). While the shortcut works, they never come. On iOS 15, which has
  no **Mark Auvy as Refreshed**, tap **I've refreshed** on the reminder, or
  **I refreshed by hand** on that page, after a refresh.

---

## First launch

Sign in with your YouTube (Google) account. New accounts have to be approved
before the app unlocks, so you may see a "needs to be approved" screen. Once
you've been approved, switch back to Auvy and it lets you in without signing in
again. If sign-ups are invite-only, the screen asks for the invite code you were
given instead.

---

## Updating

SideStore handles updates on iPhone through the source you added above: open
SideStore → **My Apps** (or let your 7-day refresh shortcut run) to pull the
latest version.

**Auvy doesn't install its own updates on iPhone.** No iOS app can, so iOS
relies on SideStore directly.

---

## If Auvy stops opening

The 7-day signature expired without being renewed. Open SideStore, turn on
LocalDevVPN and tap **Refresh All**. Auvy opens again, with everything still
in it.

**If SideStore won't open either,** both ran out together, and the phone can't
fix that by itself. On a computer:

1. Open **iloader**, connect the phone with a cable and sign in with the same
   Apple ID as before.
2. Install SideStore again. Choose the same Apple ID, so SideStore keeps your
   apps list and Auvy's data stays.
3. Open SideStore on the phone and tap **Refresh All**. If Auvy is missing from
   **My Apps**, add it again from the Auvy source. With cloud backup on, your
   library, history and settings come back when you sign in.

**If the install fails with 0xe8008024 ("provisioning profile is banned") or
0xe8008018 ("identity no longer valid"),** Apple has stopped accepting that
free Apple ID for sideloading. Trying again with the same one doesn't help. Sign
in to iloader and SideStore with a different free Apple ID, then add Auvy
again. With cloud backup on, signing in to Auvy brings your library, history
and settings back.

To keep it from happening:

* leave SideStore installed
* let a shortcut refresh it (see [Refreshing automatically](#refreshing-automatically)),
  or open SideStore with LocalDevVPN on and tap **Refresh All** at least once a
  week. Refreshing early never hurts.
* allow Auvy's notifications when it asks. It warns 2 days, 1 day and 3 hours
  before the signature runs out, as normal iOS notifications, even when Auvy
  is closed. If SideStore renewed Auvy without telling it, it reminds you every
  3 days to refresh until you tap **I've refreshed**.

---

## Troubleshooting

**"Unable to verify app" / "Untrusted Developer"**
The signature expired or never finished. Refresh Auvy in SideStore.

**SideStore can't reach the device**
LocalDevVPN is off. Turn it on and try again. If it is on and this started
after an iOS update or a reset, SideStore's pairing file may need replacing;
SideStore's guide explains how (it takes the computer again).

**"Maximum number of apps" when installing**
A free Apple ID can only have 3 sideloaded apps at once. Remove one in SideStore
and try again.

**"Already on the latest version" when you expect an update**
The published version isn't newer than the one you have yet.

---

## Windows

Needs 64-bit Windows 10 or 11.

### Installing

1. Open [Releases](https://github.com/AKDontMiss/Auvy/releases), and under
   **Assets** of the newest release download `app-release.exe`.
2. Run it. The installer isn't code-signed yet, so Windows SmartScreen may say
   **"Windows protected your PC"**. Click **More info**, check that the file is
   the one you downloaded, and click **Run anyway**. SmartScreen warns about
   any program it hasn't seen many people install; it is not a detection.
3. Choose whether you want a desktop shortcut, and finish. Auvy installs for
   your user account only, into `%LOCALAPPDATA%\Programs\Auvy`, with no
   administrator prompt, and adds itself to the Start menu.

To confirm a download is exactly the published file, compare its SHA-256 with
the digest GitHub shows beside it on the release page:

```powershell
Get-FileHash .\app-release.exe
```

### First launch

Sign in as on the phone (see [First launch](#first-launch)); the same approval
applies. Signing in opens YouTube Music in a Microsoft Edge **WebView2** window.
Windows 11 includes WebView2, and so do most up-to-date Windows 10 PCs; if
yours doesn't, the installer offers Microsoft's download page, or get the
"Evergreen Bootstrapper" from
<https://developer.microsoft.com/microsoft-edge/webview2/>.

With cloud backup on, the library, history and settings from your phone
arrive after signing in.

### Updating

Auvy updates automatically on Windows: when a new release is out, it downloads
and verifies the installer's cryptographic signature silently in the background,
updates in place with no wizard prompts, and restarts with an "Auvy updated"
banner. Your library, sign-in and settings stay. You can also run a newer
`app-release.exe` manually at any time.

### Uninstalling

**Settings → Apps → Installed apps → Auvy → Uninstall.** That removes the
program and its shortcuts, then asks whether to remove your Auvy data from
this PC as well:

- **No** (the default) keeps it, so a reinstall picks up where you left off.
- **Yes** signs Auvy out on this PC and deletes the library, settings, audio
  cache and crash reports it keeps here. Use it on a shared PC or one you're
  passing on.

| What | Where | Removed by **Yes** |
| --- | --- | --- |
| Library, sign-in, settings | `%APPDATA%\Auvy` | yes |
| Audio cache, crash reports | `%LOCALAPPDATA%\Auvy` | yes |
| Downloads | `Music\Auvy` | no: your files |
| Backups and exports you saved | `Downloads\Auvy` | no: your files |

To erase what Auvy's service holds about your account, use **Settings → Info →
Privacy → Terms & data** before uninstalling.

### Troubleshooting

**Sign-in shows nothing, or says WebView2 is missing**
Install the WebView2 runtime (link above) and start Auvy again.

**A setting I expected isn't there**
The wake-up alarm, widgets, system-audio recognition, and skip silence are
phone-only (and key shift / reactive cover glow aren't available on Mac), so
Settings leaves them out.

---

## Mac

Needs macOS 12 or newer, on Apple silicon or Intel.

### Installing

1. Open [Releases](https://github.com/AKDontMiss/Auvy/releases), and under
   **Assets** of the newest release download `app-release.dmg`.
2. Open it and drag **Auvy** onto **Applications**.
3. Open Auvy from Applications. The first time, macOS says it can't check
   Auvy for malicious software and won't open it. That's because Auvy isn't
   notarized by Apple, which needs a paid developer account; it isn't a
   detection. Go to **System Settings → Privacy & Security**, scroll down to
   the message about Auvy, click **Open Anyway** and confirm.

To confirm a download is exactly the published file, compare its SHA-256 with
the digest GitHub shows beside it on the release page:

```sh
shasum -a 256 ~/Downloads/app-release.dmg
```

Every release is signed with the same Auvy certificate, so macOS can tell a
later version comes from the same place, and anything changed after signing
won't open.

### First launch

Sign in as on the phone (see [First launch](#first-launch)); the same approval
applies. With cloud backup on, the library, history and settings from your
phone arrive after signing in.

Auvy never asks for your Mac password. Its sign-in is kept in a private file
that only your Mac user account can open (see the table below), not in the
keychain.

Closing the window keeps the music playing; click Auvy in the Dock to bring the
window back, or quit it from the menu bar (**Auvy → Quit**, ⌘Q).

### Updating

Auvy updates automatically on Mac: when a new release is out, it downloads the
DMG silently in the background, verifies the bundle ID, version, code signature,
and Auvy signing certificate, replaces `/Applications/Auvy.app` in place (with
no duplicate copies), and restarts with an "Auvy updated" banner. Your library,
sign-in and settings stay.

### Uninstalling

Quit Auvy and move it from Applications to the Bin. To remove your data too
(on a shared Mac, or one you're passing on), delete these as well:

| What | Where |
| --- | --- |
| Library, sign-in, settings | `~/Library/Application Support/com.auvy.app` |
| Cloud backup's local copy | `~/Library/Application Support/firestore` |
| Settings store | `~/Library/Preferences/com.auvy.app.plist` |
| Audio cache | `~/Library/Caches/com.auvy.app` |
| Downloads | `~/Music/Auvy` (your files; keep them if you like) |

In Finder, **Go → Go to Folder…** and paste a path to reach it. To erase what
Auvy's service holds about your account, use **Settings → Info → Privacy →
Terms & data** before uninstalling.

### Troubleshooting

**"Auvy is damaged and can't be opened"**
The download didn't finish or was changed. Delete it, download it again and
compare the SHA-256 as above.

**Auvy quits as soon as it opens**
Another copy of Auvy is already running (two can't share the local backup
store). Quit the other one first.

**No "Open Anyway" button**
It appears for about an hour after macOS refused to open Auvy. Open Auvy again,
then go straight to **Privacy & Security**.
