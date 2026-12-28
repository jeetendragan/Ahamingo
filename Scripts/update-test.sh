#!/bin/bash
# Real updates with separate test copies and a pretend feed on this Mac: nothing installed, no windows, no internet.
#   HOOKS=1 NO_INSTALL=1 ./build.sh && Scripts/update-test.sh
# Copies have their own bundle ID, so their settings and permissions are apart from the real app's.
set -euo pipefail
cd "$(dirname "$0")/.."
SRC="$PWD/build.noindex/Ahamingo.app"
ID="com.jeet.ContextLens.updatetest"
SIGN="Context Lens Dev"
T="$(mktemp -d)"; T="$(cd "$T" && pwd -P)"
PORT=8947
trap 'kill $SERVER 2>/dev/null; wait $SERVER 2>/dev/null || true; rm -rf "$T"' EXIT
/usr/libexec/PlistBuddy -c "Print :AcchaBuild" "$SRC/Contents/Info.plist" | grep -q "TEST BUILD" || { echo "Build with HOOKS=1 first."; exit 1; }

copy() { # <folder> <version> <build> <identity>
  mkdir -p "$1"; ditto "$SRC" "$1/Ahamingo.app"
  local p="$1/Ahamingo.app/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $2" -c "Set :CFBundleVersion $3" -c "Set :CFBundleIdentifier $ID" -c "Delete :NSServices" "$p"
  codesign --force --options runtime --entitlements Resources/Accha.entitlements --sign "$4" "$1/Ahamingo.app" 2>/dev/null
}
swiftc -O Scripts/sign-update.swift -o "$T/sign"
KEY="$("$T/sign" new)"; PUB="$("$T/sign" public <<<"$KEY")"; OTHER="$("$T/sign" new)"
mkdir "$T/www"; echo "Test" > "$T/notes"
copy "$T/new" 9.0.1 901 "$SIGN"; copy "$T/adhoc" 9.0.1 901 -; copy "$T/older" 8.0.0 800 "$SIGN"
for n in new adhoc older; do ditto -c -k --norsrc --keepParent "$T/$n/Ahamingo.app" "$T/www/$n.zip"; done
python3 -m http.server $PORT --bind 127.0.0.1 --directory "$T/www" >"$T/log" 2>&1 & SERVER=$!
feed() { "$T/sign" make "$T/www/$2.zip" "http://127.0.0.1:$PORT/$2.zip" "$T/notes" <<<"$3" > "$T/www/$1.json"; }
feed good new "$KEY"; feed stranger new "$OTHER"; feed adhoc adhoc "$KEY"; feed older older "$KEY"
# A damaged zip under an honest update.json, and an old release dressed up as a new one.
cp "$T/www/new.zip" "$T/www/damaged.zip"; feed damaged damaged "$KEY"; printf 'x' | dd of="$T/www/damaged.zip" bs=1 seek=5000 conv=notrunc 2>/dev/null

FAIL=0
run() { # <name> <what the log must end with> <version left in place>
  local d="$T/run-$1"; copy "$d" 9.0.0 900 "$SIGN"
  [ "${4:-}" = "locked" ] && chmod 555 "$d"
  touch "$d.txt"
  open -g -n "$d/Ahamingo.app" --args --update-test "http://127.0.0.1:$PORT/$1.json" "$PUB" "$d.txt"
  for _ in $(seq 60); do grep -qE "running|refused|nothing" "$d.txt" && break; sleep 0.25; done
  sleep 0.5; chmod 755 "$d"
  local left; left="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$d/Ahamingo.app/Contents/Info.plist")"
  if tail -1 "$d.txt" | grep -q "$2" && [ "$left" = "$3" ] && codesign --verify --deep --strict "$d/Ahamingo.app" 2>/dev/null
  then echo "ok    ${5:-$1}: $(tail -1 "$d.txt"), $left in place"; else FAIL=1; echo "FAIL  ${5:-$1}: $(tr '\n' '|' < "$d.txt") $left in place"; fi
}
run good "running 9.0.1" 9.0.1
run stranger "refused badSignature" 9.0.0
run damaged "refused badDownload" 9.0.0
run adhoc "refused badApp" 9.0.0
run older "found nothing" 9.0.0
cp "$T/www/good.json" "$T/www/locked.json"; run locked "refused cantReplace" 9.0.0 locked
echo "What the server saw:"; cut -d'"' -f2 "$T/log" | sort | uniq -c
exit $FAIL
