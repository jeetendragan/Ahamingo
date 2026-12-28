#!/bin/bash
# Two real updates to click through by hand, with nothing from the internet:
#   test 1  ->  test 2  ->  the public version that was installed before.
#   TRIAL=1 NO_INSTALL=1 ./build.sh && Scripts/update-trial.sh <public Ahamingo.app> <folder>
# Makes <folder>/Ahamingo.app (test 1) and the two waiting updates beside it. Installs nothing.
# The key is made here and thrown away: no public copy trusts it.
set -euo pipefail
cd "$(dirname "$0")/.."
PUBLIC="$1"; mkdir -p "$2"; OUT="$(cd "$2" && pwd -P)"
SRC="$PWD/build.noindex/Ahamingo.app"
P=/usr/libexec/PlistBuddy
$P -c "Print :AcchaBuild" "$SRC/Contents/Info.plist" | grep -q "UPDATE TRIAL" || { echo "Build with TRIAL=1 first."; exit 1; }
V="$($P -c "Print :CFBundleShortVersionString" "$PUBLIC/Contents/Info.plist")"; B="$($P -c "Print :CFBundleVersion" "$PUBLIC/Contents/Info.plist")"
ID="$($P -c "Print :CFBundleIdentifier" "$PUBLIC/Contents/Info.plist")"
[ "$B" -ge 3 ] || { echo "The public build number has to be 3 or more."; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
swiftc -O Scripts/sign-update.swift -o "$T/sign"
KEY="$("$T/sign" new)"; PUB="$("$T/sign" public <<<"$KEY")"
make() { # <n> <build> <feed it reads>
  mkdir "$T/$1"; ditto "$SRC" "$T/$1/Ahamingo.app"
  $P -c "Set :CFBundleShortVersionString $V test $1" -c "Set :CFBundleVersion $2" -c "Set :CFBundleIdentifier $ID" \
     -c "Add :TrialFeed string $OUT/$3" -c "Add :TrialKey string $PUB" "$T/$1/Ahamingo.app/Contents/Info.plist"
  codesign --force --options runtime --entitlements Resources/Accha.entitlements --sign "Context Lens Dev" "$T/$1/Ahamingo.app" 2>/dev/null
}
make 1 $((B - 2)) to-test-2.json
make 2 $((B - 1)) to-public.json
printf 'This is a test update. No public copy can see it.\nAfter it, a second update puts you back on the normal %s.\n' "$V" > "$T/n2"
printf 'This puts you back on the normal %s and ends the test.\n' "$V" > "$T/n3"
ditto -c -k --norsrc --keepParent "$T/2/Ahamingo.app" "$OUT/test-2.zip"
mkdir "$T/p"; ditto "$PUBLIC" "$T/p/Ahamingo.app"; ditto -c -k --norsrc --keepParent "$T/p/Ahamingo.app" "$OUT/public.zip"
url() { python3 -c 'import pathlib,sys; print(pathlib.Path(sys.argv[1]).as_uri())' "$1"; }
"$T/sign" make "$OUT/test-2.zip" "$(url "$OUT/test-2.zip")" "$T/n2" <<<"$KEY" > "$OUT/to-test-2.json"
"$T/sign" make "$OUT/public.zip" "$(url "$OUT/public.zip")" "$T/n3" <<<"$KEY" > "$OUT/to-public.json"
[ -e "$OUT/Ahamingo.app" ] && { echo "$OUT/Ahamingo.app is already there."; exit 1; }
ditto "$T/1/Ahamingo.app" "$OUT/Ahamingo.app"
echo "Ready: $OUT/Ahamingo.app ($V test 1)"
