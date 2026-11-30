#!/usr/bin/env bash
# Build or run Auvy for the Mac with the keys from .env and Firebase's settings,
# the way build_windows.ps1 does for Windows. Without them the app builds and
# cannot reach its backend (no .env) or the cloud backup (no Firebase).
#
#   ./tool/build_macos.sh [release|profile|debug|run] [--flutter-flag…] [NAME=value…]
#   (default: release; "run" starts a debug run on this Mac)
#
# Firebase's settings come from ios/Runner/GoogleService-Info.plist: the Mac
# runs the same Apple SDK as the iPhone, under the same bundle id, and has no
# config file of its own (see DesktopPlatform.firebaseOptions).
set -euo pipefail
cd "$(dirname "$0")/.."

MODE="${1:-release}"
shift || true
DEFINES=()

if [[ -f .env ]]; then
  re='SECRET|PASSWORD|PRIVATE|TOKEN|API_KEY'
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    [[ -z "${line// }" || "$line" == \#* ]] && continue
    name="${line%%=*}"
    if [[ "$name" =~ $re ]]; then
      echo "REFUSING — '$name' looks like a secret, and every define is readable inside the app. Keep it on the Worker." >&2
      exit 1
    fi
    DEFINES+=("--dart-define=$line")
  done < .env
  echo "Loaded ${#DEFINES[@]} key(s) from .env"
else
  echo "WARNING: no .env — the app will build but cannot reach its backend." >&2
fi

PLIST=ios/Runner/GoogleService-Info.plist
if [[ -f "$PLIST" ]]; then
  read_key() { /usr/libexec/PlistBuddy -c "Print :$1" "$PLIST" 2>/dev/null || true; }
  DEFINES+=(
    "--dart-define=AUVY_FIREBASE_KEY=$(read_key API_KEY)"
    "--dart-define=AUVY_FIREBASE_APP_ID=$(read_key GOOGLE_APP_ID)"
    "--dart-define=AUVY_FIREBASE_SENDER_ID=$(read_key GCM_SENDER_ID)"
    "--dart-define=AUVY_FIREBASE_PROJECT_ID=$(read_key PROJECT_ID)"
    "--dart-define=AUVY_FIREBASE_BUCKET=$(read_key STORAGE_BUCKET)"
  )
  echo "Firebase settings supplied from $PLIST"
else
  echo "No $PLIST — building WITHOUT cloud backup." >&2
fi

# Signing.
#
# A public release (AUVY_MAC_RELEASE=1, set by tool/release_macos.sh) is built
# unsigned under the plain bundle id com.auvy.app with no team, and signed
# afterwards with Auvy's own certificate. AUVY_MAC_RELEASE also tells the app to
# keep its secure storage in a private file, not the keychain
# (see MacFileSecureStorage).
#
# Otherwise: the team in tool/.identity.local (team=, never committed), and the
# bundle id the iPhone's copy already has with that team, so no new App ID is
# registered. Written to the gitignored AppInfo.local.xcconfig that
# AppInfo.xcconfig includes.
if [[ "${AUVY_MAC_RELEASE:-}" == 1 ]]; then
  cat > macos/Runner/Configs/AppInfo.local.xcconfig <<EOF
// Written by tool/build_macos.sh for a public release; not committed.
PRODUCT_BUNDLE_IDENTIFIER = com.auvy.app
DEVELOPMENT_TEAM =
CODE_SIGN_IDENTITY = -
CODE_SIGNING_ALLOWED = NO
CODE_SIGNING_REQUIRED = NO
EOF
  DEFINES+=("--dart-define=AUVY_MAC_RELEASE=true")
else
  TEAM=""
  [[ -f tool/.identity.local ]] && TEAM=$(grep '^team=' tool/.identity.local | head -1 | cut -d= -f2 | tr -d '\r ')
  if [[ -z "$TEAM" ]]; then
    echo "No team= in tool/.identity.local — the Mac app must be team-signed (its keychain items need it)." >&2
    echo "For a public release use ./tool/release_macos.sh <version>." >&2
    exit 1
  fi
  cat > macos/Runner/Configs/AppInfo.local.xcconfig <<EOF
// Written by tool/build_macos.sh; not committed.
DEVELOPMENT_TEAM = $TEAM
PRODUCT_BUNDLE_IDENTIFIER = com.auvy.app.$TEAM
CODE_SIGN_IDENTITY = Apple Development
CODE_SIGN_STYLE = Automatic
EOF
fi

FLAGS=()
for extra in "$@"; do
  [[ -z "$extra" ]] && continue
  if [[ "$extra" == --* ]]; then FLAGS+=("$extra"); else DEFINES+=("--dart-define=$extra"); fi
done

# Cargokit builds metadata_god's Rust core from source.
[[ -d "$HOME/.cargo/bin" ]] && export PATH="$HOME/.cargo/bin:$PATH"
# The Rust library compiles its crates' source paths into its panic messages;
# remapped so the app names no folder under this user's home.
export RUSTFLAGS="${RUSTFLAGS:+$RUSTFLAGS }--remap-path-prefix=$HOME=~"

if [[ "$MODE" == run ]]; then
  exec flutter run -d macos "${DEFINES[@]}" ${FLAGS[@]+"${FLAGS[@]}"}
fi
flutter build macos "--$MODE" "${DEFINES[@]}" ${FLAGS[@]+"${FLAGS[@]}"}
