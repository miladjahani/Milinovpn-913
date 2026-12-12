#!/usr/bin/env bash
# Creates the one persistent release keystore and prints the four repository secrets the
# Release workflow needs (KEYSTORE_BASE64, KEYSTORE_PASSWORD, KEY_ALIAS, KEY_PASSWORD).
#
# Run it once, on your own machine, next to nothing that gets committed:
#   bash scripts/make_signing_keystore.sh
# Keep the .p12 and the two passwords in two offline backups. Every later release must use
# the same key: a new key makes Android refuse the update and forces users to uninstall.
set -euo pipefail

alias_name=${1:-miliconfig}
out=${2:-release.p12}

if [ -e "$out" ]; then
  echo "$out already exists. Keep it and do not create a second key; back it up instead." >&2
  exit 1
fi
if ! command -v keytool >/dev/null 2>&1; then
  echo "keytool was not found. Install a JDK (for example Temurin 21) and run this again." >&2
  exit 1
fi

# 24 letters and digits: no shell or YAML metacharacters.
password=$(LC_ALL=C tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 24)

keytool -genkeypair -v -keystore "$out" -storetype PKCS12 -alias "$alias_name" \
  -keyalg RSA -keysize 4096 -validity 10000 \
  -storepass "$password" -keypass "$password" \
  -dname "CN=MiliConfig, OU=Android, O=MiliConfig, L=Tehran, C=IR"

# One line, no wrapping: the workflow decodes it with base64 --decode.
base64 "$out" | tr -d '\n' > "$out.b64"

cat <<EOF

Add these four secrets under Settings → Secrets and variables → Actions:

  KEYSTORE_BASE64    = the whole contents of $out.b64
  KEYSTORE_PASSWORD  = $password
  KEY_ALIAS          = $alias_name
  KEY_PASSWORD       = $password

Keep $out and these passwords in two offline backups.
Never commit $out, $out.b64, or android/key.properties.
EOF
