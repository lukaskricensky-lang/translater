#!/usr/bin/env bash
# Creates (once) a trusted self-signed "Translater Local Signing" certificate in your
# login keychain, re-signs Translater.app with it so Accessibility & Screen Recording
# permissions stay tied to a stable certificate instead of changing on every build,
# resets stale ad-hoc TCC approvals, and relaunches Translater.
set -euo pipefail

CERT_NAME="Translater Local Signing"
BUNDLE_ID="com.translater.mac"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOGIN_KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

step() { printf '\n\033[1;34m▸ %s\033[0m\n' "$*"; }

if [[ ! -f "$LOGIN_KEYCHAIN" ]]; then
  LOGIN_KEYCHAIN="$(security default-keychain -d user | tr -d ' "')"
fi

if security find-identity -v -p codesigning 2>/dev/null | grep -Fq "\"$CERT_NAME\""; then
  step "Reusing existing '$CERT_NAME' code-signing identity"
else
  step "Generating 10-year self-signed '$CERT_NAME' certificate"
  WORK="$(mktemp -d)"
  trap 'rm -rf "$WORK"' EXIT

  cat > "$WORK/openssl.cnf" <<EOF
[req]
distinguished_name = req_dn
x509_extensions = v3_codesign
prompt = no

[req_dn]
CN = $CERT_NAME
O = Translater Local

[v3_codesign]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF

  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout "$WORK/key.pem" -out "$WORK/cert.pem" \
    -days 3650 -sha256 -config "$WORK/openssl.cnf" 2>/dev/null

  P12_PASS="$(/usr/bin/openssl rand -hex 16)"
  /usr/bin/openssl pkcs12 -export \
    -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
    -out "$WORK/identity.p12" -name "$CERT_NAME" -passout "pass:$P12_PASS"

  step "Importing identity into $LOGIN_KEYCHAIN"
  security import "$WORK/identity.p12" -k "$LOGIN_KEYCHAIN" -P "$P12_PASS" \
    -T /usr/bin/codesign -T /usr/bin/security

  step "Trusting '$CERT_NAME' for code signing (approve the macOS prompt once)"
  security add-trusted-cert -r trustRoot -p codeSign -k "$LOGIN_KEYCHAIN" "$WORK/cert.pem"

  security find-identity -v -p codesigning | grep -Fq "\"$CERT_NAME\"" \
    || { echo "error: '$CERT_NAME' not found in valid code-signing identities" >&2; exit 1; }
fi

step "Stopping running Translater instance"
pkill -TERM -x TranslaterMac 2>/dev/null || true
sleep 1
if pgrep -x TranslaterMac >/dev/null 2>&1; then
  pkill -KILL -x TranslaterMac 2>/dev/null || true
  sleep 0.5
fi

sign_bundle() {
  local app_path="$1"
  [[ -d "$app_path" ]] || return 0
  step "Signing $app_path with '$CERT_NAME'"
  if [[ -f "$app_path/Contents/Resources/backend/translater-backend" ]]; then
    codesign --force --sign "$CERT_NAME" "$app_path/Contents/Resources/backend/translater-backend"
  fi
  codesign --force --deep --sign "$CERT_NAME" --identifier "$BUNDLE_ID" "$app_path"
  codesign --verify --deep --strict --verbose=2 "$app_path"
}

sign_bundle "/Applications/Translater.app"
sign_bundle "$ROOT/dist/Translater.app"

if [[ -d "/Applications/Translater.app" ]]; then
  step "Verifying stable certificate requirement (no cdhash)"
  codesign -dv -r- /Applications/Translater.app 2>&1 | grep -E "Authority=|designated =>" || true
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f /Applications/Translater.app >/dev/null 2>&1 || true
fi

step "Clearing stale ad-hoc Accessibility & Screen Recording entries"
tccutil reset Accessibility "$BUNDLE_ID" 2>/dev/null || true
tccutil reset ScreenCapture "$BUNDLE_ID" 2>/dev/null || true

if [[ -d "/Applications/Translater.app" ]]; then
  step "Launching /Applications/Translater.app"
  open /Applications/Translater.app
fi

echo
echo "Done! Grant Accessibility and Screen Recording once in Translater — future rebuilds will preserve the '$CERT_NAME' signature."
