#!/usr/bin/env bash
# Keep Auvy alive on an iPhone signed with a free Apple ID, from this Mac.
#
# A free team's provisioning profile lasts 7 days, and Xcode keeps reusing a
# cached profile until it has run out. This script renews it early: it sets the
# cached Auvy profiles aside, builds against the connected iPhone (which also
# re-registers the device, since free teams lose their device list), and
# installs the result in place, so the app's data stays. It works over USB or
# over Wi-Fi once the iPhone has been paired with this Mac.
#
#   ./tool/ios_refresh.sh adopt [<commit>]   put <commit> (default HEAD) on the
#                                            iPhone and keep that build alive
#   ./tool/ios_refresh.sh refresh [--force]  renew when under $AUVY_REFRESH_DAYS
#                                            days are left (default 4)
#   ./tool/ios_refresh.sh status             days left for Auvy and SideStore
#   ./tool/ios_refresh.sh install-agent      run "refresh" every 4 hours and at
#                                            login (a LaunchAgent)
#   ./tool/ios_refresh.sh remove-agent
#
# Everything it keeps (the source snapshot, the build, the log) lives in
# ~/Library/Application Support/AuvyPhoneRefresh, outside the repository. The
# signing team comes from tool/.identity.local (team=), the iPhone from
# $AUVY_PHONE or the first paired iPhone found.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
STATE="$HOME/Library/Application Support/AuvyPhoneRefresh"
SRC="$STATE/src"
DD="$STATE/derived"
LOG="$HOME/Library/Logs/AuvyPhoneRefresh.log"
LABEL="app.auvy.phone-refresh"
AGENT="$HOME/Library/LaunchAgents/$LABEL.plist"
PROFILES="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
THRESHOLD_DAYS="${AUVY_REFRESH_DAYS:-4}"
mkdir -p "$STATE" "$(dirname "$LOG")"

log() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" | tee -a "$LOG" >&2; }
notify() { osascript -e "display notification \"$1\" with title \"Auvy on iPhone\"" >/dev/null 2>&1 || true; }
die() { log "ERROR: $*"; notify "$*"; exit 1; }

team() {
  local t
  t=$(grep -E '^team=' "$REPO/tool/.identity.local" 2>/dev/null | head -1 | cut -d= -f2 | tr -d '\r[:space:]')
  [[ -n "$t" ]] || die "no team= in tool/.identity.local"
  printf '%s' "$t"
}

# The iPhone to work on: $AUVY_PHONE, or the first paired iPhone that is
# reachable now (USB or Wi-Fi). Prints nothing when none is.
phone() {
  local json
  json="$(mktemp)"
  xcrun devicectl list devices --json-output "$json" >/dev/null 2>&1 || { rm -f "$json"; return 0; }
  python3 - "$json" "${AUVY_PHONE:-}" <<'PY'
import json, sys
want = sys.argv[2]
for d in json.load(open(sys.argv[1]))["result"]["devices"]:
    hw, cp = d.get("hardwareProperties", {}), d.get("connectionProperties", {})
    if hw.get("deviceType") != "iPhone" or cp.get("pairingState") != "paired":
        continue
    if want and hw.get("udid") != want:
        continue
    if cp.get("tunnelState") in ("connected", "disconnected") and d.get("deviceProperties", {}).get("bootState") == "booted":
        print(hw.get("udid")); break
PY
  rm -f "$json"
}

# The first reachable iPhone, confirmed by asking it something cheap: a paired
# iPhone away from this Mac's network is still listed, but doesn't answer.
reachable_phone() {
  local udid
  udid="$(phone)"
  [[ -n "$udid" ]] || return 0
  xcrun devicectl device info lockState --device "$udid" --timeout 30 >/dev/null 2>&1 && printf '%s' "$udid"
  return 0
}

# Days left on the newest profile on the iPhone whose name ends in <bundle id>
# (fractional; -1 when there is none).
days_left() {
  local udid="$1" id="$2" dir
  dir="$(mktemp -d)"
  ideviceprovision -u "$udid" copy "$dir" >/dev/null 2>&1 \
    || ideviceprovision -n -u "$udid" copy "$dir" >/dev/null 2>&1 || true
  python3 - "$dir" "$id" <<'PY'
import glob, plistlib, subprocess, sys, datetime
best = None
for f in glob.glob(sys.argv[1] + "/*.mobileprovision"):
    raw = subprocess.run(["security", "cms", "-D", "-i", f], capture_output=True).stdout
    try:
        p = plistlib.loads(raw)
    except Exception:
        continue
    if p.get("Name", "").endswith(": " + sys.argv[2]):
        e = p["ExpirationDate"].replace(tzinfo=datetime.timezone.utc)
        best = e if best is None or e > best else best
if best is None:
    print(-1)
else:
    print(round((best - datetime.datetime.now(datetime.timezone.utc)).total_seconds() / 86400, 2))
PY
  rm -rf "$dir"
}

auvy_running() {
  local udid="$1" json
  json="$(mktemp)"
  xcrun devicectl device info processes --device "$udid" --json-output "$json" >/dev/null 2>&1 || { rm -f "$json"; return 1; }
  grep -q '/Runner.app/Runner"' "$json" && { rm -f "$json"; return 0; }
  rm -f "$json"; return 1
}

# Copy <commit> out of the repository into the snapshot, with the bundle ids,
# widget id and App Group SideStore uses for this team, and run the regular
# build once so Flutter's generated files and the pods exist.
snapshot() {
  local commit="$1" t
  t="$(team)"
  log "snapshot $(git -C "$REPO" rev-parse --short "$commit")"
  rm -rf "$SRC"; mkdir -p "$SRC"
  git -C "$REPO" archive "$commit" | tar -x -C "$SRC"
  cp "$REPO/.env" "$SRC/.env" 2>/dev/null || log "warning: no .env"
  cp "$REPO/tool/.identity.local" "$SRC/tool/.identity.local"
  sed -i '' -E \
    -e "s/PRODUCT_BUNDLE_IDENTIFIER = com\.auvy\.app;/PRODUCT_BUNDLE_IDENTIFIER = com.auvy.app.$t;/" \
    -e "s/PRODUCT_BUNDLE_IDENTIFIER = com\.auvy\.app\.widget;/PRODUCT_BUNDLE_IDENTIFIER = com.auvy.app.$t.widget;/" \
    "$SRC/ios/Runner.xcodeproj/project.pbxproj"
  sed -i '' "s/group\.com\.auvy\.app</group.com.auvy.app.$t</" \
    "$SRC/ios/Runner/Runner.entitlements" "$SRC/ios/AuvyWidget/AuvyWidget.entitlements"
  grep -q "com.auvy.app.$t;" "$SRC/ios/Runner.xcodeproj/project.pbxproj" || die "bundle id swap failed"
  git -C "$REPO" rev-parse "$commit" > "$STATE/commit"
  # The regular build prepares Generated.xcconfig, the pods and the Dart
  # bundle. Its signing step may fail when the cached profile has lapsed; the
  # device build below is the one that counts.
  (cd "$SRC" && ./tool/build_ios.sh release >> "$LOG" 2>&1) || log "prepare build ended with an error (continuing)"
}

# Set aside this team's cached Auvy profiles, so Xcode fetches new ones.
forget_profiles() {
  local t f name
  t="$(team)"
  mkdir -p "$STATE/old-profiles"
  shopt -s nullglob
  for f in "$PROFILES"/*.mobileprovision "$PROFILES"/*.provisionprofile; do
    name=$(security cms -D -i "$f" 2>/dev/null | plutil -extract Name raw -o - - 2>/dev/null || true)
    case "$name" in
      *": com.auvy.app.$t"|*": com.auvy.app.$t.widget") mv "$f" "$STATE/old-profiles/" ;;
    esac
  done
  shopt -u nullglob
}

renew_and_install() {
  local udid="$1" app expires
  [[ -d "$SRC/ios" ]] || die "nothing adopted yet: run ./tool/ios_refresh.sh adopt"
  forget_profiles
  log "building against $udid"
  (cd "$SRC/ios" && xcrun xcodebuild -workspace Runner.xcworkspace -scheme Runner \
      -configuration Release -destination "id=$udid" \
      -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
      -derivedDataPath "$DD" build >> "$LOG" 2>&1) || die "signing build failed (see $LOG)"
  app="$DD/Build/Products/Release-iphoneos/Runner.app"
  expires=$(security cms -D -i "$app/embedded.mobileprovision" | plutil -extract ExpirationDate raw -o - -)
  log "signed until $expires; installing"
  local tries=0
  until xcrun devicectl device install app --device "$udid" "$app" >> "$LOG" 2>&1; do
    tries=$((tries + 1))
    [[ $tries -ge 3 ]] && die "install failed (is the iPhone locked?)"
    sleep 20
  done
  log "installed; Auvy runs until $expires"
  notify "Renewed. Auvy runs until $(date -j -f '%Y-%m-%dT%H:%M:%SZ' "$expires" '+%a %d %b' 2>/dev/null || echo "$expires")."
}

cmd="${1:-refresh}"
case "$cmd" in
  adopt)
    commit="${2:-HEAD}"
    udid="$(reachable_phone)"; [[ -n "$udid" ]] || die "no paired iPhone reachable"
    snapshot "$commit"
    renew_and_install "$udid"
    ;;
  refresh)
    udid="$(reachable_phone)"
    if [[ -z "$udid" ]]; then log "no iPhone reachable; nothing to do"; exit 0; fi
    t="$(team)"
    left="$(days_left "$udid" "com.auvy.app.$t")"
    log "Auvy: $left day(s) left"
    if [[ "${2:-}" != "--force" ]] && python3 -c "import sys; sys.exit(0 if float('$left') >= $THRESHOLD_DAYS else 1)"; then
      exit 0
    fi
    # Installing restarts the app. While there is a day or more to spare, wait
    # for a moment when Auvy isn't running.
    if [[ "${2:-}" != "--force" ]] && auvy_running "$udid" \
        && python3 -c "import sys; sys.exit(0 if float('$left') >= 1 else 1)"; then
      log "Auvy is running; trying again later"
      exit 0
    fi
    renew_and_install "$udid"
    ;;
  status)
    udid="$(reachable_phone)"; [[ -n "$udid" ]] || { echo "no paired iPhone reachable"; exit 1; }
    t="$(team)"
    echo "Auvy:      $(days_left "$udid" "com.auvy.app.$t") day(s) left"
    echo "SideStore: $(days_left "$udid" "com.SideStore.SideStore.$t") day(s) left"
    if [[ -f "$STATE/commit" ]]; then
      echo "Kept alive: $(git -C "$REPO" log --oneline -1 "$(cat "$STATE/commit")" 2>/dev/null || cat "$STATE/commit")"
    fi
    ;;
  install-agent)
    flutter_bin="$(dirname "$(command -v flutter)")"
    cat > "$AGENT" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array>
    <string>/bin/bash</string><string>$REPO/tool/ios_refresh.sh</string><string>refresh</string>
  </array>
  <key>EnvironmentVariables</key><dict>
    <key>PATH</key><string>$flutter_bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
  </dict>
  <key>StartInterval</key><integer>14400</integer>
  <key>RunAtLoad</key><true/>
  <key>StandardOutPath</key><string>/dev/null</string>
  <key>StandardErrorPath</key><string>/dev/null</string>
</dict></plist>
PLIST
    launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
    launchctl bootstrap "gui/$(id -u)" "$AGENT"
    echo "installed: $AGENT (every 4 hours and at login; log: $LOG)"
    ;;
  remove-agent)
    launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
    rm -f "$AGENT"
    echo "removed"
    ;;
  *) echo "usage: $0 adopt [<commit>] | refresh [--force] | status | install-agent | remove-agent" >&2; exit 2 ;;
esac
