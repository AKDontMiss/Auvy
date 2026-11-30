#!/usr/bin/env bash
# Makes Auvy's Mac signing identity, once per release machine.
#
# Mac releases are not signed through Apple (that needs the paid Developer
# Program). They are signed with this self-signed certificate instead, for two
# reasons:
#   • Continuity. macOS ties the keychain items an app saves (the sign-in) to its
#     signature's designated requirement. Signed by this certificate, every
#     release has the same one, so an update keeps reading the sign-in with no
#     password prompt. An ad-hoc signature changes with every build.
#   • No identity. The certificate is named "Auvy" and carries nothing else: no
#     team, no email, unlike an Apple Development certificate.
#
# The private key lives only in its own keychain on this Mac
# (~/Library/Keychains/auvy-mac-release.keychain-db), locked with a random
# password kept in the login keychain. Nothing is written to the repo. Back the
# keychain file up somewhere private: a release signed with a NEW key makes every
# Mac ask for the login password once to let Auvy read its saved sign-in.
#
#   ./tool/make_mac_signing_identity.sh          # makes it (refuses if it exists)
#   ./tool/make_mac_signing_identity.sh --check  # says whether it is usable
set -euo pipefail

KC="$HOME/Library/Keychains/auvy-mac-release.keychain-db"
PW_SERVICE="auvy-mac-release-keychain"
CN="Auvy"

kc_password() { security find-generic-password -s "$PW_SERVICE" -a auvy -w 2>/dev/null; }

if [[ "${1:-}" == "--check" ]]; then
  [[ -f "$KC" ]] || { echo "no signing keychain at $KC" >&2; exit 1; }
  pw=$(kc_password) || { echo "no password for it in the login keychain ($PW_SERVICE)" >&2; exit 1; }
  security unlock-keychain -p "$pw" "$KC"
  security find-certificate -c "$CN" "$KC" >/dev/null || { echo "no '$CN' certificate in it" >&2; exit 1; }
  echo "ok: '$CN' signing identity in $KC"
  exit 0
fi

if [[ -f "$KC" ]]; then
  echo "REFUSING — $KC already exists. A new key would cost every Mac a keychain prompt; keep the old one." >&2
  exit 1
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
chmod 700 "$WORK"

cat > "$WORK/cert.cnf" <<'EOF'
[req]
distinguished_name = dn
prompt = no
x509_extensions = ext
[dn]
CN = Auvy
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF

# RSA 3072 (codesign's legacy keychain path is happiest with RSA), 20 years.
openssl req -x509 -newkey rsa:3072 -sha256 -days 7300 -nodes \
  -keyout "$WORK/key.pem" -out "$WORK/cert.pem" -config "$WORK/cert.cnf" 2>/dev/null

P12_PW=$(openssl rand -hex 24)
# The older PKCS#12 ciphers: macOS's importer cannot read OpenSSL 3's default
# (AES + PBKDF2) and reports it as a wrong password.
LEGACY=()
openssl pkcs12 -help 2>&1 | grep -q -- '-legacy' && LEGACY=(-legacy)
openssl pkcs12 -export ${LEGACY[@]+"${LEGACY[@]}"} -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -name "$CN" \
  -passout "pass:$P12_PW" -out "$WORK/id.p12" 2>/dev/null
rm -f "$WORK/key.pem"

KC_PW=$(openssl rand -hex 32)
security add-generic-password -s "$PW_SERVICE" -a auvy -w "$KC_PW" -U \
  -T /usr/bin/security >/dev/null
security create-keychain -p "$KC_PW" "$KC"
# Locks itself after 10 minutes and on sleep.
security set-keychain-settings -l -u -t 600 "$KC"
security unlock-keychain -p "$KC_PW" "$KC"
# Only codesign may use the key.
security import "$WORK/id.p12" -k "$KC" -P "$P12_PW" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k "$KC_PW" "$KC" >/dev/null

echo "made the '$CN' signing identity in $KC"
echo "certificate SHA-256: $(openssl x509 -in "$WORK/cert.pem" -noout -fingerprint -sha256 | cut -d= -f2)"
echo "Back up $KC (and keep it private)."
