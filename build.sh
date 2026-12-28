#!/bin/bash
# Builds Ahamingo.app into ./build.noindex and installs it to /Applications
#   ./build.sh            -> signed with "Context Lens Dev" if that identity exists, else ad-hoc signed (macOS may ask you to re-grant permissions after each rebuild)
#   SIGN_ID="My Cert" ./build.sh  -> signed with a stable identity, so permissions stick across rebuilds
set -euo pipefail
cd "$(dirname "$0")"

# HOOKS=1: a test build that Scripts/lens-debug.swift can drive. Any program can, so don't leave it installed.
FLAGS=()
if [ "${HOOKS:-}" = "1" ]; then FLAGS=(-Xswiftc -DACCHA_HOOKS); fi
# TRIAL=1: updates come from a folder on this Mac (Scripts/update-trial.sh). Never release it.
if [ "${TRIAL:-}" = "1" ]; then FLAGS+=(-Xswiftc -DACCHA_UPDATE_TRIAL); fi
swift build -c release ${FLAGS[@]+"${FLAGS[@]}"}

# NAME: what the app is called.
NAME="${NAME:-Ahamingo}"
APP="build.noindex/$NAME.app"  # .noindex: Spotlight skips it, so only /Applications shows up
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/ContextLens "$APP/Contents/MacOS/ContextLens"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp -R Resources/Autoconsent "$APP/Contents/Resources/Autoconsent"  # answers cookie pop-ups in previews (MPL-2.0)
# Which code this is, for the interaction log.
REV="$(git describe --always --dirty 2>/dev/null || echo unknown) ($(git branch --show-current 2>/dev/null || true))"
if [ "${HOOKS:-}" = "1" ]; then REV="$REV TEST BUILD"; fi
if [ "${TRIAL:-}" = "1" ]; then REV="$REV UPDATE TRIAL"; fi
/usr/libexec/PlistBuddy -c "Add :AcchaBuild string $REV" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleName $NAME" -c "Set :CFBundleDisplayName $NAME" "$APP/Contents/Info.plist"

# Prefer the stable local identity when it exists, so permissions survive rebuilds.
if [ -z "${SIGN_ID:-}" ] && security find-identity -p codesigning 2>/dev/null | grep -q '"Context Lens Dev"'; then
  SIGN_ID="Context Lens Dev"
fi

# AcchaKeys keeps the keys in the Keychain (see Keys/main.swift). macOS knows it by its exact build, so one copy is made
# and reused for as long as its source stays the same. Without a certificate it can't tell who's asking, so it's left out.
if [ -n "${SIGN_ID:-}" ]; then
  KEYS="$HOME/Library/Application Support/Context Lens/AcchaKeys-$(cat Keys/main.swift Keys/Info.plist | shasum -a 256 | cut -c1-12)-$(echo "$SIGN_ID" | shasum -a 256 | cut -c1-6).xpc"
  if ! codesign --verify --strict "$KEYS" 2>/dev/null; then
    rm -rf "$KEYS"
    mkdir -p "$KEYS/Contents/MacOS"
    cp Keys/Info.plist "$KEYS/Contents/Info.plist"
    swiftc -O -target "$(uname -m)-apple-macos14.0" Keys/main.swift -o "$KEYS/Contents/MacOS/AcchaKeys"
    codesign --force --options runtime --sign "$SIGN_ID" "$KEYS"
  fi
  mkdir -p "$APP/Contents/XPCServices"
  ditto "$KEYS" "$APP/Contents/XPCServices/AcchaKeys.xpc"
fi
# Hardened runtime: other programs can't inject code into Ahamingo or read its memory.
codesign --force --options runtime --entitlements Resources/Accha.entitlements --sign "${SIGN_ID:--}" "$APP"

# Install to /Applications so Spotlight, Finder and Login Items all find the one current copy.
DEST="/Applications/$NAME.app"
# The app's earlier names: same bundle ID, so only one copy should stay.
OLDS=("/Applications/Context Lens.app" "/Applications/Accha.app")
if [ "${NO_INSTALL:-}" != "1" ]; then
  pkill -x ContextLens 2>/dev/null || true  # either copy
  rm -rf "$DEST"
  for OLD in "${OLDS[@]}"; do
    [ -d "$OLD" ] || continue
    # Moved to the Trash (recoverable), so Spotlight and Login Items don't find two copies of one app.
    osascript -e "tell application \"Finder\" to delete POSIX file \"$OLD\"" >/dev/null 2>&1 || true
    [ -d "$OLD" ] && echo "Note: $OLD is still there. Drag it to the Trash so only Ahamingo.app is left."
  done
  ditto "$APP" "$DEST"
  echo ""
  echo "Installed: $DEST"
  echo "Run it with:  open \"$DEST\""
else
  echo ""
  echo "Built: $(pwd)/$APP"
  echo "Run it with:  open \"$APP\""
fi
