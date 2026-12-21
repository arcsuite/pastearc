#!/usr/bin/env bash
set -euo pipefail

CERT_NAME="PasteArc Local Signing"
KEYCHAIN="${HOME}/Library/Keychains/login.keychain-db"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if ! security find-identity -v -p codesigning 2>/dev/null | grep -q "${CERT_NAME}"; then
    TMP_DIR="$(mktemp -d)"
    trap 'rm -rf "${TMP_DIR}"' EXIT

    cat > "${TMP_DIR}/cert.cfg" <<EOF
[ req ]
default_bits       = 2048
distinguished_name = req_dn
x509_extensions    = codesign_ext
prompt             = no

[ req_dn ]
CN = ${CERT_NAME}
O  = PasteArc Local Dev

[ codesign_ext ]
keyUsage         = digitalSignature
extendedKeyUsage = codeSigning
basicConstraints = CA:FALSE
EOF

    echo "1/3 Creating self-signed code-signing certificate (${CERT_NAME})..."
    openssl req -x509 -newkey rsa:2048 -nodes \
        -keyout "${TMP_DIR}/key.pem" \
        -out "${TMP_DIR}/cert.pem" \
        -days 3650 \
        -config "${TMP_DIR}/cert.cfg" 2>/dev/null

    openssl pkcs12 -export \
        -out "${TMP_DIR}/identity.p12" \
        -inkey "${TMP_DIR}/key.pem" \
        -in "${TMP_DIR}/cert.pem" \
        -passout pass:pastearc

    echo "2/3 Importing certificate into login Keychain..."
    security import "${TMP_DIR}/identity.p12" -k "${KEYCHAIN}" -P pastearc -T /usr/bin/codesign >/dev/null

    echo "3/3 Marking certificate trusted for Code Signing (Touch ID / password prompt)..."
    security add-trusted-cert -r trustRoot -p codeSign -k "${KEYCHAIN}" "${TMP_DIR}/cert.pem"
else
    echo "Code-signing identity '${CERT_NAME}' is already ready in Keychain."
fi

echo "Re-signing PasteArc.app with '${CERT_NAME}'..."
bash "${ROOT_DIR}/Scripts/bundle_app.sh"

echo "Opening macOS Accessibility settings..."
open "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
echo "Done! In Accessibility: remove old PasteArc (if listed) with '-', click '+', add PasteArc.app, and enable the toggle."
