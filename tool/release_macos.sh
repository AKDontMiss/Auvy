#!/usr/bin/env bash
# Builds, signs and packages a public Mac release: Auvy-<version>-mac.dmg.
#
#   ./tool/release_macos.sh 1.5.0      # -> build/mac_release/Auvy-1.5.0-mac.dmg (+ .sha256)
#
# Not signed through Apple (no paid Developer Program), so the first launch asks
# for System Settings → Privacy & Security → Open Anyway. Signed instead with
# Auvy's own certificate (tool/make_mac_signing_identity.sh), under the hardened
# runtime, so every release has the same identity and keeps its saved sign-in.
#
# What it guarantees, or refuses to finish:
#   • Built from a clean checkout of the current commit in a neutral folder, so
#     the release is exactly what is committed and names no folder on this Mac.
#   • The version asked for is the one in pubspec.yaml and in the app.
#   • Every binary is universal (Apple Silicon and Intel).
#   • Signed by "Auvy" only: no team id, no Apple certificate, no provisioning
#     profile, no debugging entitlement, no keychain access group.
#   • Nothing in the app names this Mac's home folder, the team, the git email
#     or any block= pattern from tool/.identity.local.
#   • Nothing touches the keychain: the app's secure storage and Firebase Auth's
#     session live in private files (see patch_firebase, MacFileSecureStorage).
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$(pwd)
VERSION="${1:?usage: $0 <version>   (must match pubspec.yaml)}"

die() { echo "REFUSING — $*" >&2; exit 1; }

PUB_VERSION=$(grep -E '^version:' pubspec.yaml | head -1 | awk '{print $2}' | cut -d+ -f1)
[[ "$PUB_VERSION" == "$VERSION" ]] || die "asked for $VERSION but pubspec.yaml says $PUB_VERSION"
[[ -z "$(git status --porcelain)" ]] || die "commit or stash your changes first: a release is built from the committed code"

# ── The signing identity ─────────────────────────────────────────────────────
./tool/make_mac_signing_identity.sh --check >/dev/null \
  || die "no signing identity; run ./tool/make_mac_signing_identity.sh once (and keep its keychain backed up)"
KC="$HOME/Library/Keychains/auvy-mac-release.keychain-db"
security unlock-keychain -p "$(security find-generic-password -s auvy-mac-release-keychain -a auvy -w)" "$KC"
IDENTITY="Auvy"

# What must never appear in the app: read here, never written anywhere.
#
# The block= patterns keep things out of the PUBLIC SOURCE (export_public_source).
# Some of them are values the app is built to carry: the .env defines (the
# Worker's address; build_macos.sh refuses anything secret-looking there) and
# Firebase's client settings (API key, project and app ids, which every Firebase
# app ships and the phone apps already carry; access is guarded by the rules).
# A block pattern inside one of those values is expected in the app; every other
# one, the team, the git email and this Mac's home folder are not.
SHIPPED=""
if [[ -f .env ]]; then
  SHIPPED+=$(sed -e 's/\r$//' -e '/^[[:space:]]*#/d' -e '/=/!d' -e 's/^[^=]*=//' .env)$'\n'
fi
if [[ -f ios/Runner/GoogleService-Info.plist ]]; then
  SHIPPED+=$(plutil -convert json -o - ios/Runner/GoogleService-Info.plist \
    | python3 -c 'import json,sys; print("\n".join(str(v) for v in json.load(sys.stdin).values()))')
fi
LEAKS=("$HOME/")
SKIPPED=0
if [[ -f tool/.identity.local ]]; then
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    case "$line" in
      team=*) v="${line#*=}"; v="${v// /}"; [[ -n "$v" ]] && LEAKS+=("$v") ;;
      block=*)
        v="${line#*=}"; v="${v// /}"
        [[ -z "$v" ]] && continue
        if grep -qF -- "$v" <<<"$SHIPPED"; then SKIPPED=$((SKIPPED + 1)); else LEAKS+=("$v"); fi ;;
    esac
  done < tool/.identity.local
fi
EMAIL=$(git config user.email || true)
[[ -n "$EMAIL" ]] && LEAKS+=("$EMAIL")

# ── A clean checkout in a neutral private folder ─────────────────────────────
umask 077
WT=$(mktemp -d /tmp/auvy-mac-release.XXXXXX)
PUB_TMP=$(mktemp -d /tmp/auvy-mac-release-pub-cache.XXXXXX)
chmod 700 "$WT" "$PUB_TMP"
git worktree prune
git worktree add --detach "$WT" HEAD >/dev/null
cleanup() {
  git -C "$ROOT" worktree remove --force "$WT" >/dev/null 2>&1 || true
  rm -rf "$WT" "$PUB_TMP"
  security lock-keychain "$KC" >/dev/null 2>&1 || true
}
trap cleanup EXIT
echo "building $(git rev-parse --short HEAD) in $WT"
if [[ -f .env ]]; then
  cp .env "$WT/.env"
  chmod 600 "$WT/.env"
fi

# ── Firebase Auth into a private file ───────────────────────────────────────
# Firebase Auth keeps its signed-in user in the keychain through one class,
# AuthKeychainStorageReal. Without a paid Apple team the data-protection
# keychain refuses the app (-34018), and the login keychain would ask for the
# Mac password after every update. The release swaps that class for
# tool/macos_release/AuthKeychainStorageReal.swift, which keeps the same items
# in a private file (as MacFileSecureStorage does for the app's own).
#
# Only over the exact file that was reviewed (FIREBASE_STORE_SHA, Firebase
# 13.1.1): an update to Firebase stops the release until the replacement is
# checked against it. Afterwards no Firebase Auth source may call the keychain.
FIREBASE_STORE_SHA=ce3a140f7c3c72c2fed70977de657819879b1b0f225a71d0e7f1e9e2b6bb70ba
REPLACEMENT="$ROOT/tool/macos_release/AuthKeychainStorageReal.swift"
patch_firebase() {
  python3 - "$1" "$FIREBASE_STORE_SHA" "$REPLACEMENT" <<'PY'
import hashlib, os, re, stat, sys, pathlib
src = pathlib.Path(sys.argv[1]) / "firebase-ios-sdk/FirebaseAuth/Sources"
want, replacement = sys.argv[2], pathlib.Path(sys.argv[3]).read_bytes()
target = src / "Swift/Storage/AuthKeychainStorageReal.swift"
have = target.read_bytes()
if have != replacement:
    if hashlib.sha256(have).hexdigest() != want:
        sys.exit("REFUSING — Firebase's AuthKeychainStorageReal.swift is not the reviewed version; "
                 "check tool/macos_release/AuthKeychainStorageReal.swift against it and update FIREBASE_STORE_SHA")
    # Package checkouts are read-only: writable for this one write, then back.
    mode = target.stat().st_mode
    os.chmod(target, mode | stat.S_IWUSR)
    target.write_bytes(replacement)
    os.chmod(target, mode)
calls = re.compile(r"\bSec(Item(CopyMatching|Add|Update|Delete)|Keychain\w*)\(")
left = [str(p.relative_to(src)) for p in src.rglob("*.swift") if calls.search(p.read_text())]
if left:
    sys.exit(f"REFUSING — Firebase Auth still calls the keychain in: {left}")
print("firebase auth: private file, no keychain calls")
PY
}

(
  cd "$WT"
  export AUVY_MAC_RELEASE=1
  # Its own package cache in the neutral folder: Swift and Objective-C plugins
  # compile their source paths into the app (#file, __FILE__), and the usual
  # cache is under this Mac's home folder.
  export PUB_CACHE="$PUB_TMP"
  bash ./tool/build_macos.sh release --config-only
  xcrun xcodebuild -resolvePackageDependencies -quiet \
    -workspace macos/Runner.xcworkspace -scheme Runner \
    -clonedSourcePackagesDirPath build/macos/SourcePackages
  patch_firebase build/macos/SourcePackages/checkouts
  touch build/.firebase_patched
  bash ./tool/build_macos.sh release
  # The build resolves packages again: make sure the change is still there and
  # that Firebase Auth was compiled from it.
  patch_firebase build/macos/SourcePackages/checkouts
  newest=$(find build/macos/Build/Intermediates.noindex -path '*FirebaseAuth*' -name 'AuthKeychainStorageReal.o' -newer build/.firebase_patched | wc -l)
  [[ "$newest" -ge 1 ]] || { echo "REFUSING — Firebase Auth was not recompiled with the private-file store" >&2; exit 1; }
)

BUILT="$WT/build/macos/Build/Products/Release/Auvy.app"
[[ -d "$BUILT" ]] || die "no app at $BUILT"

OUT="$ROOT/build/mac_release"
rm -rf "$OUT"
mkdir -p "$OUT/dmgroot"
APP="$OUT/dmgroot/Auvy.app"
ditto "$BUILT" "$APP"

# ── The licences that travel with the app ────────────────────────────────────
# As the Windows setup's `licenses` folder: Auvy's own (GPL-3.0), libmpv's
# notice and the LGPL it is under, and the licence file of every Swift package
# linked into the app, taken from the copies this build used. Inside the bundle,
# so it is sealed by the signature and travels with every copy. Dart packages'
# notices, and the native SDKs', are also on the app's own licence page.
LIC="$APP/Contents/Resources/licenses"
mkdir -p "$LIC"
cp "$WT/LICENSE" "$LIC/GPL-3.0.txt"
cp "$WT/windows/licenses/LGPL-3.0.txt" "$LIC/LGPL-3.0.txt"
cp "$WT/macos/licenses/libmpv.txt" "$LIC/libmpv.txt"
CHECKOUTS="$WT/build/macos/SourcePackages/checkouts"
cp "$CHECKOUTS/firebase-ios-sdk/LICENSE" "$LIC/Apache-2.0.txt"
# Resolved with Firebase but not linked into the app (no analytics, no ads):
# their code is not in it, so neither are their licences.
NOT_LINKED="GoogleAppMeasurement google-ads-on-device-conversion-ios-sdk"
for d in "$CHECKOUTS"/*/; do
  name=$(basename "$d")
  case " $NOT_LINKED " in *" $name "*) continue ;; esac
  lic=$(ls "$d" | grep -iE '^(licen[cs]e|copying)(\.txt|\.md)?$' | head -1 || true)
  [[ -n "$lic" ]] || die "no licence file in the Swift package $name"
  cp "$d/$lic" "$LIC/$name.txt"
done
for f in GPL-3.0.txt LGPL-3.0.txt libmpv.txt Apache-2.0.txt firebase-ios-sdk.txt grpc-binary.txt leveldb.txt nanopb.txt; do
  [[ -s "$LIC/$f" ]] || die "the licences folder is missing $f"
done
# The packages said to be unlinked really are absent from the app.
if LC_ALL=C grep -aq 'APMMeasurement\|GoogleAdsOnDeviceConversion' "$APP/Contents/MacOS/Auvy"; then
  die "analytics or ads code is linked into the app"
fi
echo "licences: $(ls "$LIC" | wc -l | tr -d ' ') files in Contents/Resources/licenses"

# ── Checks on the built app ──────────────────────────────────────────────────
PLIST="$APP/Contents/Info.plist"
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST")
APP_VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")
[[ "$BUNDLE_ID" == com.auvy.app ]] || die "bundle id is $BUNDLE_ID, not com.auvy.app"
[[ "$APP_VERSION" == "$VERSION" ]] || die "the app says $APP_VERSION, not $VERSION"
[[ -z "$(find "$APP" -name '*.provisionprofile')" ]] || die "a provisioning profile is in the app"

MACHO=()
while IFS= read -r -d '' f; do
  if file -b "$f" | grep -q 'Mach-O'; then MACHO+=("$f"); fi
done < <(find "$APP" -type f -print0)
for f in "${MACHO[@]}"; do
  archs=$(lipo -archs "$f" 2>/dev/null || true)
  [[ "$archs" == *arm64* && "$archs" == *x86_64* ]] || die "not universal ($archs): ${f#$APP/}"
done
echo "universal: ${#MACHO[@]} binaries"

# ── Signing, inside out ──────────────────────────────────────────────────────
sign() { codesign --force --sign "$IDENTITY" --keychain "$KC" --options runtime --timestamp=none "$@"; }
# Prebuilt frameworks arrive signed by their makers (Flutter's engine by its
# Developer ID); their old signatures are removed first so none of their bytes
# stay behind.
for f in "${MACHO[@]}"; do codesign --remove-signature "$f" 2>/dev/null || true; done
# Loose binaries first (anything that is not a framework's or the app's main
# executable), then frameworks deepest first, then the app with its entitlements.
for f in "${MACHO[@]}"; do
  rel="${f#$APP/}"
  [[ "$rel" == Contents/MacOS/Auvy ]] && continue
  if [[ "$rel" =~ ^(.*\.framework)/(Versions/[^/]+/)?([^/]+)$ ]]; then
    fw="${BASH_REMATCH[1]}"; name="${BASH_REMATCH[3]}"
    [[ "$name" == "$(basename "$fw" .framework)" ]] && continue
  fi
  sign "$f" >/dev/null
done
while IFS= read -r fw; do
  sign "$fw" >/dev/null
done < <(find "$APP/Contents" -type d -name '*.framework' | awk '{ print length, $0 }' | sort -rn | cut -d' ' -f2-)
sign --entitlements "$ROOT/macos/Runner/PublicRelease.entitlements" "$APP" >/dev/null

codesign --verify --deep --strict "$APP" || die "the signature does not verify"
info=$(codesign -dvv "$APP" 2>&1)
grep -q '^Authority=Auvy$' <<<"$info" || die "not signed by Auvy"
[[ $(grep -c '^Authority=' <<<"$info") -eq 1 ]] || die "an Apple certificate chain is in the signature"
grep -q '^TeamIdentifier=not set$' <<<"$info" || die "the signature names a team"
grep -q 'flags=.*runtime' <<<"$info" || die "the hardened runtime is off"
ents=$(codesign -d --entitlements - --xml "$APP" 2>/dev/null || true)
for bad in keychain-access-groups get-task-allow application-identifier team-identifier \
           allow-dyld-environment-variables allow-unsigned-executable-memory cs.debugger; do
  if grep -q "$bad" <<<"$ents"; then die "the app is entitled to $bad"; fi
done
for f in "${MACHO[@]}"; do
  i=$(codesign -dvv "$f" 2>&1)
  grep -q '^Authority=Auvy$' <<<"$i" || die "not signed by Auvy: ${f#$APP/}"
done
echo "signed: Auvy, hardened runtime, no team"

# ── Nothing that identifies the builder ──────────────────────────────────────
fail=0
for pat in "${LEAKS[@]}"; do
  if grep -rlaqF -- "$pat" "$APP"; then
    # The pattern itself is not printed: this output may be pasted somewhere.
    echo "REFUSING — the app contains an identifying string in:" >&2
    grep -rlaF -- "$pat" "$APP" | sed "s#^$APP/#  #" | head -10 >&2
    fail=1
  fi
done
if grep -rlaq 'Apple Development:\|Developer ID Application:' "$APP"; then
  echo "REFUSING — an Apple certificate name is in the app" >&2; fail=1
fi
[[ $fail -eq 0 ]] || exit 1
echo "no identifying strings ($SKIPPED block pattern(s) are values the app is built to carry)"

# ── The disk image ───────────────────────────────────────────────────────────
ln -s /Applications "$OUT/dmgroot/Applications"
DMG="$OUT/Auvy-$VERSION-mac.dmg"
hdiutil create -quiet -volname "Auvy" -srcfolder "$OUT/dmgroot" -fs HFS+ -format UDZO -ov "$DMG"
sign "$DMG" >/dev/null
codesign --verify "$DMG" || die "the disk image signature does not verify"
rm -rf "$OUT/dmgroot"
( cd "$OUT" && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256" )

echo
echo "ready: $DMG"
echo "  size   : $(stat -f %z "$DMG") bytes"
echo "  sha256 : $(cut -d' ' -f1 "$DMG.sha256")"
