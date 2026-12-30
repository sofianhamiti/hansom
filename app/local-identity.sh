#!/bin/sh
# Print the SHA-1 of this Mac's own signing certificate, making it on first use.
# macOS ties Screen Recording and Accessibility to the signature: with an
# ad-hoc one, which changes with every build, each build would lose them.
# It has its own keychain and never leaves this Mac. Remove it with:
#   security delete-keychain ~/Library/Keychains/hansom-signing.keychain-db
#   rm "$HOME/Library/Application Support/Hansom/signing-keychain.pass"
set -eu
NAME="Hansom Local Signing"
KC="$HOME/Library/Keychains/hansom-signing.keychain-db"
SUPPORT="$HOME/Library/Application Support/Hansom"
PASSFILE="$SUPPORT/signing-keychain.pass"
identity() { security find-certificate -c "$NAME" -Z "$KC" 2>/dev/null | awk '/SHA-1/{print $3; exit}'; }

if [ -f "$KC" ] && [ -f "$PASSFILE" ]; then
  security unlock-keychain -p "$(cat "$PASSFILE")" "$KC"
  id="$(identity)"
  if [ -n "$id" ]; then echo "$id"; exit 0; fi
fi
[ ! -f "$KC" ] || { echo "error: $KC exists but its password file or certificate is missing; delete it to start over" >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
printf '%s\n' '[req]' 'distinguished_name=dn' 'x509_extensions=ext' 'prompt=no' '[dn]' "CN=$NAME" '[ext]' 'basicConstraints=critical,CA:false' \
  'keyUsage=critical,digitalSignature' 'extendedKeyUsage=critical,codeSigning' > "$WORK/cs.cnf"
openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$WORK/cs.cnf" -keyout "$WORK/key.pem" -out "$WORK/cert.pem" 2>/dev/null
P12PASS="$(openssl rand -hex 16)"
# OpenSSL 3 needs -legacy for a file that `security import` can read; LibreSSL has no such flag.
p12() { openssl pkcs12 -export "$@" -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -name "$NAME" -out "$WORK/id.p12" -passout "pass:$P12PASS"; }
p12 -legacy 2>/dev/null || p12

mkdir -p "$SUPPORT"
( umask 077; openssl rand -hex 24 > "$PASSFILE" )
KCPASS="$(cat "$PASSFILE")"
security create-keychain -p "$KCPASS" "$KC"
security set-keychain-settings "$KC"  # it never locks by itself
security unlock-keychain -p "$KCPASS" "$KC"
security import "$WORK/id.p12" -k "$KC" -P "$P12PASS" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k "$KCPASS" "$KC" >/dev/null  # no question when codesign uses the key
identity
