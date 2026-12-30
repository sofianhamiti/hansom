#!/bin/sh
# Build Hansom and put it in /Applications.
#   ./install.sh                      build, install, open
#   ./install.sh --no-open --to DIR   build into another folder (tests)
set -eu
ROOT="$(cd "$(dirname "$0")" && pwd)"
DEST=/Applications
OPEN=1
while [ $# -gt 0 ]; do
  case "$1" in
    --no-open) OPEN=0 ;;
    --to) shift; DEST="$(cd "${1:?--to needs a folder}" && pwd)" ;;
    *) echo "Use: ./install.sh [--no-open] [--to DIR]" >&2; exit 2 ;;
  esac
  shift
done

command -v swift >/dev/null || { echo "Swift is missing. Run: xcode-select --install" >&2; exit 1; }
[ ! -f "$HOME/.cargo/env" ] || . "$HOME/.cargo/env"  # Rust that was installed in this same window
command -v cargo >/dev/null || { echo "Rust is missing. Install it from https://rustup.rs" >&2; exit 1; }
APP="$DEST/Hansom.app"
if [ -e "$APP" ] && [ "$(plutil -extract CFBundleIdentifier raw "$APP/Contents/Info.plist" 2>/dev/null)" != local.hansom.app ]; then
  echo "$APP is another app with the same name. Move it away first." >&2; exit 1
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
# Run a step quietly; show its output only when it fails.
step() {
  echo "$1"; shift
  "$@" > "$WORK/log" 2>&1 || { tail -n 40 "$WORK/log" >&2; echo "This step failed." >&2; exit 1; }
}
# The speech-to-text library, at one exact version. Without its history, which is large.
SPEECH="$ROOT/app/.build/FluidAudio"
VERSION=7e73ea3099706a21cf06e478c4440d1e9cdd0830  # v0.18.8
if [ "$(git -C "$SPEECH" rev-parse HEAD 2>/dev/null)" != "$VERSION" ]; then
  mkdir -p "$SPEECH"
  git -C "$SPEECH" init -q
  step "Getting the speech library" git -C "$SPEECH" fetch -q --depth 1 https://github.com/FluidInference/FluidAudio "$VERSION"
  git -C "$SPEECH" checkout -q -f FETCH_HEAD
fi
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$ROOT/app/.build/cargo}"
cd "$ROOT/harness"
# No folder of this Mac in the app.
export RUSTFLAGS="${RUSTFLAGS:-} --remap-path-prefix=$HOME=~"
step "Building the harness (a few minutes the first time)" cargo build --release --locked
step "Building the app" "$ROOT/app/bundle.sh" "$WORK" "$CARGO_TARGET_DIR/release/hansom-harness"

if pkill -f "^$APP/Contents/MacOS/Hansom\$"; then
  echo "Closing the running Hansom"
  sleep 1
fi
echo "Installing to $APP"
# Next to the old one first: a copy that fails leaves the old one working.
rm -rf "$DEST/.Hansom.new"
ditto "$WORK/Hansom.app" "$DEST/.Hansom.new"
codesign --verify --strict --deep "$DEST/.Hansom.new"
rm -rf "$APP"
mv "$DEST/.Hansom.new" "$APP"
[ "$OPEN" = 0 ] || open "$APP"
echo "Done. Click its bow tie in the menu bar to start."
