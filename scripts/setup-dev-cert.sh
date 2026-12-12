#!/usr/bin/env bash
# One-time setup: create a self-signed code-signing identity in your login keychain
# so local builds have a *stable* signature.
#
# Why: macOS ties Accessibility / Microphone / System Audio grants to the app's
# signature. Ad-hoc signing (`codesign -s -`) produces a new signature on every
# build, so every rebuild silently invalidated those grants. Signed with this
# identity, the grants survive rebuilds — grant them once and you're done.
#
# This identity is for local development only. Release builds still use the team's
# Developer ID certificate via scripts/make-pkg.sh.
#
# Usage:  ./scripts/setup-dev-cert.sh            (idempotent — safe to re-run)
# Remove: security delete-identity -c "VocalFlow Local Dev"
set -euo pipefail

NAME="${DEV_CERT_NAME:-VocalFlow Local Dev}"
KEYCHAIN="${HOME}/Library/Keychains/login.keychain-db"
OPENSSL=/usr/bin/openssl   # system LibreSSL writes PKCS#12 files `security import` can read

if security find-identity -p codesigning "${KEYCHAIN}" | grep -q "\"${NAME}\""; then
    echo "✓ Code-signing identity \"${NAME}\" already exists — nothing to do."
    exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT   # never leave the private key lying around

cat > "${TMP}/cert.cnf" <<EOF
[ req ]
distinguished_name = dn
x509_extensions    = ext
prompt             = no
[ dn ]
CN = ${NAME}
[ ext ]
basicConstraints     = critical, CA:false
keyUsage             = critical, digitalSignature
extendedKeyUsage     = critical, codeSigning
subjectKeyIdentifier = hash
EOF

echo "Creating self-signed code-signing certificate \"${NAME}\" (valid 10 years)..."
"${OPENSSL}" req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -config "${TMP}/cert.cnf" -keyout "${TMP}/key.pem" -out "${TMP}/cert.pem" 2>/dev/null

P12_PASS="$("${OPENSSL}" rand -hex 16)"   # throwaway: only protects the temp .p12
export P12_PASS
"${OPENSSL}" pkcs12 -export -name "${NAME}" -inkey "${TMP}/key.pem" -in "${TMP}/cert.pem" \
    -out "${TMP}/identity.p12" -passout env:P12_PASS

echo "Importing into your login keychain (codesign is allowed to use the key)..."
security import "${TMP}/identity.p12" -k "${KEYCHAIN}" -P "${P12_PASS}" -T /usr/bin/codesign >/dev/null

if security find-identity -p codesigning "${KEYCHAIN}" | grep -q "\"${NAME}\""; then
    echo "✓ Done. ./build.sh will now sign with \"${NAME}\"."
    echo "  The first build after this needs Accessibility / Microphone / System Audio granted"
    echo "  one last time; after that the grants survive rebuilds."
    echo "  If macOS asks whether codesign may use the key, enter your login password and"
    echo "  choose \"Always Allow\"."
else
    echo "✗ Import finished but the identity isn't visible to codesign." >&2
    exit 1
fi
