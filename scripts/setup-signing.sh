#!/bin/bash
set -euo pipefail

# Creates a persistent local Code Signing certificate ("PulseBar Local Dev") in your login Keychain.
# Why: Ad-hoc signing (`codesign --sign -`) binds macOS Full Disk Access (TCC) to the exact binary
# `cdhash`, which changes on EVERY rebuild or upgrade — making System Settings show a blue ON switch
# while macOS silently rejects the updated app. Signing with a stable certificate produces a constant
# Designated Requirement (`identifier "dev.gaecoli.pulsebar" and certificate leaf = H"<SHA1>"`),
# so macOS Full Disk Access persists permanently across all future rebuilds, updates, and reboots.

CERT_NAME="${1:-PulseBar Local Dev}"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -v -p codesigning "$KEYCHAIN" 2>/dev/null | grep -Fq "\"$CERT_NAME\""; then
  echo "Code signing identity '$CERT_NAME' is already installed and trusted."
  security find-identity -v -p codesigning "$KEYCHAIN" | grep -F "\"$CERT_NAME\""
  exit 0
fi

TMP_DIR=$(mktemp -d)
chmod 700 "$TMP_DIR"
cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

if security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null | grep -Fq "\"$CERT_NAME\""; then
  echo "==> Found existing '${CERT_NAME}' certificate in Keychain; requesting Code Signing trust..."
  security find-certificate -c "$CERT_NAME" -p "$KEYCHAIN" > "$TMP_DIR/cert.pem"
  security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$TMP_DIR/cert.pem"
  security find-identity -v -p codesigning "$KEYCHAIN" | grep -F "\"$CERT_NAME\""
  echo "Done! Future 'make install-menubar' builds will automatically sign with '${CERT_NAME}'."
  exit 0
fi

cat > "$TMP_DIR/cert.cnf" <<EOF
[ req ]
default_bits       = 2048
distinguished_name = req_dn
x509_extensions    = v3_code_sign
prompt             = no

[ req_dn ]
CN = ${CERT_NAME}
O  = PulseBar Local

[ v3_code_sign ]
basicConstraints       = critical, CA:false
keyUsage               = critical, digitalSignature
extendedKeyUsage       = critical, codeSigning
subjectKeyIdentifier   = hash
EOF

echo "==> Generating 10-year local code signing certificate '${CERT_NAME}'..."
openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 3650 \
  -keyout "$TMP_DIR/key.pem" \
  -out "$TMP_DIR/cert.pem" \
  -config "$TMP_DIR/cert.cnf" 2>/dev/null

PASS=$(openssl rand -hex 16)
openssl pkcs12 -export -legacy \
  -inkey "$TMP_DIR/key.pem" \
  -in "$TMP_DIR/cert.pem" \
  -out "$TMP_DIR/cert.p12" \
  -passout "pass:$PASS" 2>/dev/null || \
openssl pkcs12 -export \
  -inkey "$TMP_DIR/key.pem" \
  -in "$TMP_DIR/cert.pem" \
  -out "$TMP_DIR/cert.p12" \
  -passout "pass:$PASS" 2>/dev/null

echo "==> Importing '${CERT_NAME}' into login Keychain..."
security import "$TMP_DIR/cert.p12" \
  -k "$KEYCHAIN" \
  -P "$PASS" \
  -T /usr/bin/codesign \
  -T /usr/bin/security >/dev/null

echo "==> Trusting '${CERT_NAME}' for Code Signing (macOS will ask for Touch ID / password once)..."
security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$TMP_DIR/cert.pem"

echo "==> Verifying code signing identity..."
security find-identity -v -p codesigning "$KEYCHAIN" | grep -F "\"$CERT_NAME\""
echo "Done! Future 'make install-menubar' builds will automatically sign with '${CERT_NAME}' so TCC Full Disk Access stays permanent."
