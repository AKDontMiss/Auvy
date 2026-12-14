#!/usr/bin/env bash
# Build and package an iPhone release: the IPA and its source.json.
#
# Built from a clean checkout of the current commit in a neutral folder, for two
# reasons: a release is exactly what is committed (no stray local edits), and
# the app names no folder on this machine. Flutter compiles the project's own
# location into the app (the generated plugin registrant's path), so building
# in place would ship the home folder's name; package_sideload_ipa.sh refuses
# that.
#
# Usage:
#   ./tool/release_ios.sh 1.3.0      # -> build/sideload/app-release.ipa + source.json
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:?usage: $0 <version>   (must match pubspec.yaml)}"

if [[ -n "$(git status --porcelain)" ]]; then
  echo "REFUSING — commit or stash your changes first: a release is built from the committed code" >&2
  exit 1
fi

umask 077
WT=$(mktemp -d /tmp/auvy-ios-release.XXXXXX)
chmod 700 "$WT"
git worktree prune   # forgets a checkout whose folder was deleted by hand
git worktree add --detach "$WT" HEAD >/dev/null
trap 'git worktree remove --force "$WT" >/dev/null 2>&1 || true; rm -rf "$WT"' EXIT
echo "building $(git rev-parse --short HEAD) in $WT"

# What git doesn't carry: the build's keys.
if [[ -f .env ]]; then
  cp .env "$WT/.env"
  chmod 600 "$WT/.env"
fi

# Built unsigned: the packaging signs every bundle ad hoc anyway (no team, no
# certificate), so a release needs no Apple account at all. Signing the build
# with the project's team would also fail: the ids the app ships under
# (com.auvy.app and its widget) can't be registered to that team.
# The packaging's leak check reads tool/.identity.local, which git doesn't
# carry either: it is pointed at this checkout's copy rather than copied.
( cd "$WT" && ./tool/build_ios.sh release --no-codesign \
    && AUVY_IDENTITY_FILE="$PWD/tool/.identity.local" ./tool/package_sideload_ipa.sh "$VERSION" )

mkdir -p build/sideload
cp "$WT/build/sideload/app-release.ipa" "$WT/build/sideload/source.json" build/sideload/
echo
echo "ready in build/sideload/: app-release.ipa and source.json (version $VERSION)"
