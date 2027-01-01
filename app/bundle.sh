#!/bin/bash
# Put Hansom.app together from a built harness:  bundle.sh OUT_DIR HARNESS
# Signed with a certificate of this Mac, so macOS keeps its permissions across builds.
# HANSOM_SIGNING=adhoc signs without it (tests): every build loses the permissions.
# HANSOM_SWIFT_FLAGS: more flags for swift build.
set -eu
OUT="$(cd "$1" && pwd)"
HARNESS="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"
cd "$(dirname "$0")"
APP="$OUT/Hansom.app"

# The optional flags are whitespace-separated. Read them once without expanding globs.
flags="${HANSOM_SWIFT_FLAGS:-}"
read -r -a swift_build <<< "build ${flags//$'\n'/ }"
swift "${swift_build[@]}" -c release --product Hansom -Xswiftc -Osize
BIN="$(swift "${swift_build[@]}" -c release --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# Without Xcode it is marked as made for macOS 14, and macOS would draw it in the look of then.
vtool -set-build-version macos 14.0 26.0 -replace -output "$APP/Contents/MacOS/Hansom" "$BIN/Hansom" 2>/dev/null
strip -rSTx "$APP/Contents/MacOS/Hansom"  # names only a debugger reads: half of its size
cp "$HARNESS" "$APP/Contents/Resources/hansom-harness"
cp Resources/Hansom-Info.plist "$APP/Contents/Info.plist"
cp Resources/Hansom.icns "$APP/Contents/Resources/"
cp Resources/prices.json "$APP/Contents/Resources/"
# Ship only the reviewed guide text from each skill directory.
for kind in apps workflows; do
  for guide in "../skills/$kind/"*/SKILL.md; do
    [ -f "$guide" ] && [ ! -L "$guide" ] && [ ! -L "${guide%/*}" ] || continue
    dest="$APP/Contents/Resources/${guide#../}"
    mkdir -p "${dest%/*}"
    cp "$guide" "$dest"
  done
done
# Without what only an app in a sandbox needs, and without the half for Intel.
mkdir -p "$APP/Contents/Frameworks"
ditto --arch arm64 "$BIN/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
rm -rf "$SPARKLE/Versions/B/XPCServices" "$SPARKLE/XPCServices" "$SPARKLE/Versions/B/Headers" "$SPARKLE/Headers" "$SPARKLE/Versions/B/PrivateHeaders" "$SPARKLE/PrivateHeaders" "$SPARKLE/Versions/B/Modules" "$SPARKLE/Modules"
for one in FluidAudio artifacts/app/Sparkle; do cp ".build/$one/LICENSE" "$APP/Contents/Resources/${one##*/} license.txt"; done
# A build of one's own is not replaced by ours: it has another signature, and macOS would ask for everything again.
[ -n "${HANSOM_IDENTITY:-}" ] || for key in SUFeedURL SUPublicEDKey; do /usr/libexec/PlistBuddy -c "Delete :$key" "$APP/Contents/Info.plist"; done
printf 'APPL????' > "$APP/Contents/PkgInfo"

if [ "${HANSOM_SIGNING:-local}" = adhoc ]; then
  sign() { codesign --force --timestamp=none --sign - "$@"; }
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
  ID="$(./local-identity.sh)"
  stamp=(--timestamp=none)
  # A release: HANSOM_IDENTITY names the Developer ID certificate in that keychain. Apple wants a time stamp.
  [ -z "${HANSOM_IDENTITY:-}" ] || { ID="$HANSOM_IDENTITY"; stamp=(--timestamp --options runtime); }
  printf '%s\n%s\n' "$OLD" "$KC" | set_keychains
  # Now and then macOS does not find Apple's certificates at once.
  sign() {
    for wait in 2 5 10 20; do
      codesign --force "${stamp[@]}" --keychain "$KC" --sign "$ID" "$@" && return
      sleep "$wait"
    done
    return 1
  }
fi
for part in Autoupdate Updater.app; do sign "$SPARKLE/Versions/B/$part"; done
sign "$SPARKLE"
sign --identifier local.hansom.harness "$APP/Contents/Resources/hansom-harness"
sign --entitlements Resources/Hansom.entitlements "$APP"
codesign --verify --strict --deep "$APP"
