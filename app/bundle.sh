#!/bin/sh
# Put Hansom.app together from a built harness:  bundle.sh OUT_DIR HARNESS
# Signed with a certificate of this Mac, so macOS keeps its permissions across builds.
# HANSOM_SIGNING=adhoc signs without it (tests): every build loses the permissions.
# HANSOM_SWIFT_FLAGS: more flags for swift build.
set -eu
OUT="$(cd "$1" && pwd)"
HARNESS="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"
cd "$(dirname "$0")"
APP="$OUT/Hansom.app"

swift build ${HANSOM_SWIFT_FLAGS:-} -c release --product Hansom -Xswiftc -Osize
BIN="$(swift build ${HANSOM_SWIFT_FLAGS:-} -c release --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# Without Xcode it is marked as made for macOS 14, and macOS would draw it in the look of then.
vtool -set-build-version macos 14.0 26.0 -replace -output "$APP/Contents/MacOS/Hansom" "$BIN/Hansom" 2>/dev/null
strip -rSTx "$APP/Contents/MacOS/Hansom"  # names only a debugger reads: half of its size
cp "$HARNESS" "$APP/Contents/Resources/hansom-harness"
cp Resources/Hansom-Info.plist "$APP/Contents/Info.plist"
cp Resources/Hansom.icns "$APP/Contents/Resources/"
cp Resources/prices.json "$APP/Contents/Resources/"
printf 'APPL????' > "$APP/Contents/PkgInfo"

if [ "${HANSOM_SIGNING:-local}" = adhoc ]; then
  sign() { codesign --force --options runtime --timestamp=none --sign - "$@"; }
else
  KC="$HOME/Library/Keychains/hansom-signing.keychain-db"
  keychains() { security list-keychains -d user | sed -e 's/^[[:space:]]*"//' -e 's/"[[:space:]]*$//'; }
  # The search list from the paths on stdin.
  set_keychains() {
    set --
    while IFS= read -r kc; do [ -n "$kc" ] && set -- "$@" "$kc"; done
    security list-keychains -d user -s "$@"
  }
  # codesign only looks in keychains on that list: ours is on it while signing.
  # Read before local-identity.sh, which adds its keychain when it makes it.
  OLD="$(keychains)"
  trap 'printf "%s\n" "$OLD" | set_keychains' EXIT
  ID="$(./local-identity.sh)" STAMP=--timestamp=none
  # A release: HANSOM_IDENTITY names the Developer ID certificate in that keychain. Apple wants a time stamp.
  [ -z "${HANSOM_IDENTITY:-}" ] || { ID="$HANSOM_IDENTITY"; STAMP=--timestamp; }
  printf '%s\n%s\n' "$OLD" "$KC" | set_keychains
  sign() { codesign --force --options runtime $STAMP --keychain "$KC" --sign "$ID" "$@"; }
fi
sign --identifier local.hansom.harness "$APP/Contents/Resources/hansom-harness"
sign --entitlements Resources/Hansom.entitlements "$APP"
codesign --verify --strict --deep "$APP"
