#!/usr/bin/env bash
# Builds the Android APK with the settings from .env, the way build_ios.sh and
# build_macos.sh do for Apple's platforms.
#
#   ./tool/build_android.sh                      # release APK
#   ./tool/build_android.sh profile              # optimised like release, logs kept
#   ./tool/build_android.sh release AUVY_DEBUG_LOG=true   # extra defines
#
# Every line of .env is passed as a --dart-define, so nothing ends up in an
# asset. Without .env the APK still builds, but can't reach its backend: cloud
# backup, update checks and artist metadata quietly return nothing.
#
# For a published APK use ./tool/release_android.sh <version>, which builds the
# committed code in a neutral folder and checks the signature.
set -euo pipefail
cd "$(dirname "$0")/.."

MODE="${1:-release}"
shift || true
[[ "$MODE" == release || "$MODE" == profile ]] || { echo "usage: $0 [release|profile] [NAME=value…]" >&2; exit 1; }

DEFINES=()
if [[ -f .env ]]; then
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    [[ -z "${line// }" || "$line" == \#* ]] && continue
    name="${line%%=*}"; value="${line#*=}"
    # Surrounding quotes are .env syntax, not part of the value.
    if [[ ${#value} -ge 2 && ( ( "$value" == \"*\" ) || ( "$value" == \'*\' ) ) ]]; then
      value="${value:1:${#value}-2}"
    fi
    if [[ -z "$value" ]]; then echo "  $name is empty in .env - skipping"; continue; fi
    if [[ "$name" =~ SECRET|PASSWORD|PRIVATE|TOKEN|API_KEY ]]; then
      echo "REFUSING — '$name' looks like a secret, and every define is readable inside the APK. Keep it on the Worker." >&2
      exit 1
    fi
    DEFINES+=("--dart-define=$name=$value")
    echo "  $name supplied (${#value} chars)"
  done < .env
else
  echo "WARNING: no .env — the app will build but cannot reach its backend." >&2
fi
for extra in "$@"; do
  [[ -z "$extra" ]] && continue
  DEFINES+=("--dart-define=$extra")
  echo "  extra define: ${extra%%=*}"
done

# The Rust library compiles its crates' source paths into its panic messages;
# remapped so the APK names no folder under this user's home.
export CARGO_ENCODED_RUSTFLAGS="--remap-path-prefix=$HOME=~"
[[ -d "$HOME/.cargo/bin" ]] && export PATH="$HOME/.cargo/bin:$PATH"

flutter pub get >/dev/null
echo
echo "Building $MODE APK..."
# ARM only: the published APK is for phones (use a debug build on x86 emulators).
flutter build apk "--$MODE" --target-platform android-arm,android-arm64 ${DEFINES[@]+"${DEFINES[@]}"}
APK="build/app/outputs/flutter-apk/app-$MODE.apk"
[[ -f "$APK" ]] && echo && echo "Built $APK ($(( $(stat -f %z "$APK") / 1048576 )) MB)"
