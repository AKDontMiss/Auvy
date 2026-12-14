#!/usr/bin/env bash
# Creates the key that signs Auvy's desktop updates (once, on the Mac that
# publishes releases).
#
#   ./tool/make_update_signing_key.sh          # create it (refuses if one exists)
#   ./tool/make_update_signing_key.sh --public # print the public key for the app
#
# Why: the Windows app installs updates silently. A checksum from the same
# release only proves the download is intact, not who made it, so the app also
# requires <installer>.sig, an ECDSA P-256 signature checked against the public
# key compiled into it (lib/services/update_signature.dart). Whoever controls
# the GitHub release or the Worker still cannot make a running Auvy install
# their file without this key.
#
# The private key never enters the repo: it is written AES-256 encrypted to
#   ~/Library/Application Support/AuvyRelease/update-signing-key.pem (0600)
# and its passphrase is kept in the login keychain (service
# auvy-update-signing). Back up BOTH somewhere safe: without them no future
# release can update installed Windows copies silently (people would have to
# reinstall by hand).
set -euo pipefail
umask 077

DIR="$HOME/Library/Application Support/AuvyRelease"
KEY="$DIR/update-signing-key.pem"
SERVICE=auvy-update-signing
OPENSSL=$(command -v /opt/homebrew/bin/openssl || command -v openssl)

passphrase() { security find-generic-password -s "$SERVICE" -a auvy -w 2>/dev/null; }

public_hex() {
  # The uncompressed point (04 || X || Y), as the app pins it.
  AUVY_UPDATE_PASS=$(passphrase) "$OPENSSL" pkey -in "$KEY" -passin env:AUVY_UPDATE_PASS \
    -pubout -outform DER | tail -c 65 | xxd -p -c 65
}

if [[ "${1:-}" == "--public" ]]; then
  [[ -f "$KEY" ]] || { echo "no key yet: run $0 first" >&2; exit 1; }
  public_hex
  exit 0
fi

[[ -e "$KEY" ]] && { echo "REFUSING — $KEY already exists (a new key would stop existing installs from updating)" >&2; exit 1; }
passphrase >/dev/null && { echo "REFUSING — a passphrase for $SERVICE is already in the keychain" >&2; exit 1; }

mkdir -p "$DIR"; chmod 700 "$DIR"
# 240 random bits. (Not `tr </dev/urandom | head`: head closing the pipe kills
# tr with SIGPIPE, which pipefail turns into a silent exit.)
PASS=$("$OPENSSL" rand -hex 30)
[[ ${#PASS} -eq 60 ]] || { echo "REFUSING — could not make a passphrase" >&2; exit 1; }
security add-generic-password -s "$SERVICE" -a auvy -w "$PASS" -U >/dev/null
AUVY_UPDATE_PASS="$PASS" "$OPENSSL" genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 \
  -aes-256-cbc -pass env:AUVY_UPDATE_PASS -out "$KEY"
unset PASS
chmod 600 "$KEY"
echo "created $KEY (encrypted; passphrase in the login keychain as '$SERVICE')"
echo "public key for kUpdateSigningPublicKeyHex:"
public_hex
