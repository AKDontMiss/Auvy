#!/usr/bin/env bash
# Builds the published Android APK (on a Mac or Linux; tool/build_android.sh
# does the build itself).
#
#   ./tool/release_android.sh 1.5.0     # -> build/release/app-release.apk (+ .sha256)
#
# What it guarantees, or refuses to finish:
#   • Built from a clean checkout of the current commit in a neutral folder
#     (with its own package cache), so the APK is exactly what is committed and
#     names no folder on this Mac.
#   • The version asked for is android/app/build.gradle.kts's versionName.
#   • Signed with the release keystore from android/key.properties (never the
#     debug key): the APK's certificate is compared with the keystore's, because
#     Android only installs an update signed by the same key.
#   • Nothing in the APK names this Mac's home folder or the git email.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$(pwd)
VERSION="${1:?usage: $0 <version>   (must match versionName in android/app/build.gradle.kts)}"

die() { echo "REFUSING — $*" >&2; exit 1; }

GRADLE=android/app/build.gradle.kts
BUILT=$(sed -nE 's/^[[:space:]]*versionName[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' "$GRADLE" | head -1)
CODE=$(sed -nE 's/^[[:space:]]*versionCode[[:space:]]*=[[:space:]]*([0-9]+).*/\1/p' "$GRADLE" | head -1)
[[ "$BUILT" == "$VERSION" ]] || die "asked for $VERSION but $GRADLE says $BUILT"
PUB=$(grep -E '^version:' pubspec.yaml | head -1 | awk '{print $2}')
[[ "$PUB" == "$VERSION+$CODE" ]] || die "pubspec.yaml says $PUB, the Android build $VERSION+$CODE"
[[ -z "$(git status --porcelain)" ]] || die "commit or stash your changes first: a release is built from the committed code"

KP=android/key.properties
[[ -f "$KP" ]] || die "$KP is missing: the APK would be debug-signed and could not update the installed app"
prop() { sed -nE "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*(.*)$/\1/p" "$KP" | tail -1 | tr -d '\r'; }
STORE=$(prop storeFile); ALIAS=$(prop keyAlias)
[[ "$STORE" == /* ]] || STORE="$ROOT/android/app/$STORE"
[[ -f "$STORE" ]] || die "the keystore named in $KP was not found"
STORE=$(cd "$(dirname "$STORE")" && pwd)/$(basename "$STORE")

SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
APKSIGNER=$(ls "$SDK"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1 || true)
[[ -x "$APKSIGNER" ]] || die "apksigner not found under $SDK/build-tools"

# ── A clean checkout in a neutral private folder ─────────────────────────────
umask 077
WT=$(mktemp -d /tmp/auvy-android-release.XXXXXX)
PUB_TMP=$(mktemp -d /tmp/auvy-release-pub-cache.XXXXXX)
chmod 700 "$WT" "$PUB_TMP"
git worktree prune
git worktree add --detach "$WT" HEAD >/dev/null
cleanup() {
  ( cd "$WT/android" 2>/dev/null && ./gradlew --stop >/dev/null 2>&1 ) || true
  git -C "$ROOT" worktree remove --force "$WT" >/dev/null 2>&1 || true
  rm -rf "$WT" "$PUB_TMP"
}
trap cleanup EXIT
echo "building $(git rev-parse --short HEAD) in $WT"
if [[ -f .env ]]; then
  cp .env "$WT/.env"
  chmod 600 "$WT/.env"
fi
# key.properties with the keystore's absolute path (relative paths are resolved
# from android/app, which in the worktree has no keystore).
sed -E "s#^([[:space:]]*storeFile[[:space:]]*=).*#\1$STORE#" "$KP" > "$WT/$KP"
chmod 600 "$WT/$KP"

(
  cd "$WT"
  # Its own private package cache in the neutral folder, cleaned on exit.
  export PUB_CACHE="$PUB_TMP"
  bash ./tool/build_android.sh release
)
APK="$WT/build/app/outputs/flutter-apk/app-release.apk"
[[ -f "$APK" ]] || die "no APK was built"

# ── Signed with the release key ──────────────────────────────────────────────
signed=$("$APKSIGNER" verify --print-certs "$APK" 2>/dev/null \
  | sed -nE 's/^Signer #1 certificate SHA-256 digest: ([0-9a-f]+)$/\1/p' | head -1)
[[ -n "$signed" ]] || die "the APK's signature does not verify"
export AUVY_STOREPASS; AUVY_STOREPASS=$(prop storePassword)
keystore=$(keytool -list -v -keystore "$STORE" -alias "$ALIAS" -storepass:env AUVY_STOREPASS 2>/dev/null \
  | sed -nE 's/^[[:space:]]*SHA256: ([0-9A-F:]+)$/\1/p' | head -1 | tr -d ':' | tr 'A-F' 'a-f')
unset AUVY_STOREPASS
[[ -n "$keystore" ]] || die "could not read the release certificate from the keystore"
[[ "$signed" == "$keystore" ]] || die "the APK is not signed with the release key (it could not update an installed Auvy)"
echo "signed: the release key"

# ── Nothing that identifies the builder ──────────────────────────────────────
# Match release_macos.sh: block= patterns keep private values out of the PUBLIC
# SOURCE (export_public_source), but the built app intentionally carries .env
# defines (Worker host / OAuth client ID) and android/app/google-services.json.
# A block pattern inside one of those values is expected; every other block=,
# team=, the git email, and this machine's home folder are refused.
SHIPPED=""
if [[ -f .env ]]; then
  SHIPPED+=$(sed -e 's/\r$//' -e '/^[[:space:]]*#/d' -e '/=/!d' -e 's/^[^=]*=//' .env)$'\n'
fi
if [[ -f android/app/google-services.json ]]; then
  SHIPPED+=$(python3 -c '
import json, sys
def walk(x):
    if isinstance(x, dict):
        for v in x.values(): walk(v)
    elif isinstance(x, list):
        for v in x: walk(v)
    elif isinstance(x, str):
        print(x)
walk(json.load(open(sys.argv[1])))
' android/app/google-services.json)$'\n'
fi
LEAKS=("$HOME/")
if [[ -f tool/.identity.local ]]; then
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    case "$line" in
      team=*)
        v="${line#*=}"; v="${v// /}"
        [[ -n "$v" ]] && LEAKS+=("$v") ;;
      block=*)
        v="${line#*=}"; v="${v// /}"
        [[ -z "$v" ]] && continue
        if ! grep -qF -- "$v" <<<"$SHIPPED"; then LEAKS+=("$v"); fi ;;
    esac
  done < tool/.identity.local
fi
EMAIL=$(git config user.email || true)
[[ -n "$EMAIL" ]] && LEAKS+=("$EMAIL")
# Read inside the APK rather than unpacked: R8 gives resources short names that
# differ only in case, which a Mac's disk would treat as one file.
python3 - "$APK" "${LEAKS[@]}" <<'PY' || exit 1
import sys, zipfile
apk, needles = sys.argv[1], [n.encode() for n in sys.argv[2:]]
z = zipfile.ZipFile(apk)
hits = sorted({i.filename for i in z.infolist()
               if i.file_size and any(n in z.read(i) for n in needles)})
if hits:
    print("REFUSING — the APK contains an identifying string in:", file=sys.stderr)
    for h in hits[:10]:
        print("  " + h, file=sys.stderr)
    sys.exit(1)
PY
echo "no identifying strings"

# "No analytics, no ads" is a promise in the README: no measurement, analytics
# or ads SDK may be compiled in, even if a dependency starts pulling one along.
python3 - "$APK" <<'PY' || exit 1
import sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
bad = [b"Lcom/google/android/gms/measurement/", b"Lcom/google/firebase/analytics/",
       b"Lcom/google/android/gms/ads/", b"Lcom/google/firebase/crashlytics/"]
found = sorted({b.decode() for i in z.infolist() if i.filename.endswith(".dex")
                for b in bad if b in z.read(i)})
if found:
    print("REFUSING — analytics or ads code is in the APK: " + ", ".join(found), file=sys.stderr)
    sys.exit(1)
PY
echo "no analytics or ads code"

OUT="$ROOT/build/release"
mkdir -p "$OUT"
cp "$APK" "$OUT/app-release.apk"
( cd "$OUT" && shasum -a 256 app-release.apk > app-release.apk.sha256 )
echo
echo "ready: $OUT/app-release.apk"
echo "  version : $VERSION ($CODE)"
echo "  size    : $(stat -f %z "$OUT/app-release.apk") bytes"
echo "  sha256  : $(cut -d' ' -f1 "$OUT/app-release.apk.sha256")"
echo "  tag     : v$VERSION   <- the same release as the iPhone and Mac files"
