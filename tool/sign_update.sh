#!/usr/bin/env bash
# Signs desktop update files for the release, writing <file>.sig next to each.
#
#   ./tool/sign_update.sh ~/Documents/Auvy\ 1.5.3/Auvy-Setup-1.5.3.exe [more files…]
#
# Upload every .sig with its file: the Windows app refuses to install an update
# without a valid signature (see tool/make_update_signing_key.sh).
#
# Each signature is checked against the public key compiled into the app
# (lib/services/update_signature.dart) before this finishes, so a release can't
# go out signed with a key the app doesn't accept.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."

[[ $# -gt 0 ]] || { echo "usage: $0 <file>…" >&2; exit 1; }
KEY="$HOME/Library/Application Support/AuvyRelease/update-signing-key.pem"
[[ -f "$KEY" ]] || { echo "REFUSING — no signing key (tool/make_update_signing_key.sh)" >&2; exit 1; }
OPENSSL=$(command -v /opt/homebrew/bin/openssl || command -v openssl)

# The value may sit on the line after the name (dart format wraps it).
PINNED=$(tr -d '\n' < lib/services/update_signature.dart \
  | sed -nE "s/.*const String kUpdateSigningPublicKeyHex =[[:space:]]*'([0-9a-f]*)';.*/\1/p")
[[ ${#PINNED} -eq 130 ]] || { echo "REFUSING — no pinned public key found in lib/services/update_signature.dart" >&2; exit 1; }

export AUVY_UPDATE_PASS
AUVY_UPDATE_PASS=$(security find-generic-password -s auvy-update-signing -a auvy -w) \
  || { echo "REFUSING — the key's passphrase is not in the login keychain" >&2; exit 1; }
# Empty when macOS is still asking whether this may read it: allow it, then
# run again (otherwise OpenSSL would try to prompt on its own).
[[ -n "$AUVY_UPDATE_PASS" ]] || { echo "REFUSING — the keychain gave no passphrase (allow access to 'auvy-update-signing', then run again)" >&2; exit 1; }
MINE=$("$OPENSSL" pkey -in "$KEY" -passin env:AUVY_UPDATE_PASS -pubout -outform DER | tail -c 65 | xxd -p -c 65)
[[ "$MINE" == "$PINNED" ]] || { unset AUVY_UPDATE_PASS; echo "REFUSING — this key is not the one the app pins" >&2; exit 1; }

TMP=$(mktemp -d); trap 'rm -rf "$TMP"; unset AUVY_UPDATE_PASS' EXIT
"$OPENSSL" pkey -in "$KEY" -passin env:AUVY_UPDATE_PASS -pubout -out "$TMP/pub.pem"

for f in "$@"; do
  [[ -f "$f" ]] || { echo "REFUSING — $f not found" >&2; exit 1; }
  # pkeyutl, not `dgst -sign`: OpenSSL 4's dgst ignores -passin for an
  # encrypted key and tries to prompt. Same signature: ECDSA over SHA-256.
  "$OPENSSL" pkeyutl -sign -inkey "$KEY" -passin env:AUVY_UPDATE_PASS \
    -rawin -digest sha256 -in "$f" -out "$TMP/sig.der"
  "$OPENSSL" dgst -sha256 -verify "$TMP/pub.pem" -signature "$TMP/sig.der" "$f" >/dev/null \
    || { echo "REFUSING — the signature of $f did not verify" >&2; exit 1; }
  base64 < "$TMP/sig.der" | tr -d '\n' > "$f.sig"
  echo "signed: $(basename "$f") -> $(basename "$f").sig"
done
