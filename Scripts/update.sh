#!/bin/bash
# The update key, and update.json for a release. The private key stays in the login Keychain and macOS asks before each use.
#   Scripts/update.sh key                        makes the key once and prints the public half for Updater.key
#   Scripts/update.sh make <Ahamingo.zip> <notes.txt> [folder]
#       writes update.json and Ahamingo-update.zip (the same zip under a second name, so GitHub's count of Ahamingo.zip
#       stays "people who downloaded it"). Upload both with the release. notes.txt: one short line per change.
#   Scripts/update.sh backup [file.dmg]          puts the key and the certificate in one file, encrypted with a password you choose
#   Scripts/update.sh check-backup <file.dmg>    opens that file and checks both are in it and right
# Losing the key means nobody's copy can update itself any more, and everyone has to download by hand once. Keep a backup.
set -euo pipefail
cd "$(dirname "$0")/.."
# The variables are for rehearsing with throwaway ones.
SERVICE="${UPDATE_SERVICE:-Ahamingo update key}"
KEYCHAIN="${UPDATE_KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"
PUBLIC="${UPDATE_PUBLIC:-$(sed -n 's/.*static let key = "\(.*\)"/\1/p' Sources/ContextLens/Updater.swift)}"
SIGNER="${UPDATE_SIGNER:-$(sed -n 's/.*static let signer = "\(.*\)"/\1/p' Sources/ContextLens/Updater.swift)}"
REPO="https://github.com/jeetendragan/Ahamingo"
umask 077
WORK="$(mktemp -d)"; TOOL="$WORK/sign-update"
trap 'hdiutil detach -quiet "$WORK/open" 2>/dev/null || true; rm -rf "$WORK"' EXIT
swiftc -O Scripts/sign-update.swift -o "$TOOL"

# Opens a backup and checks the key and the certificate in it are the ones the app trusts.
check_backup() { # <file.dmg> <password>
  mkdir "$WORK/open"
  printf '%s\0' "$2" | hdiutil attach -quiet -stdinpass -nobrowse -readonly -mountpoint "$WORK/open" "$1" || { echo "That password doesn't open the file." >&2; exit 1; }
  [ "$("$TOOL" public < "$WORK/open/update-key.txt")" = "$PUBLIC" ] || { echo "The update key in the backup isn't the one the app trusts." >&2; exit 1; }
  export P12="$(cat "$WORK/open/certificate-password.txt")"
  local pem="$WORK/pem"; /usr/bin/openssl pkcs12 -in "$WORK/open/certificate.p12" -passin env:P12 -nodes -out "$pem" 2>/dev/null || { echo "The certificate in the backup doesn't open." >&2; exit 1; }
  [ "$(/usr/bin/openssl x509 -in "$pem" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g' | tr A-F a-f)" = "$SIGNER" ] \
    && [ "$(/usr/bin/openssl x509 -in "$pem" -noout -pubkey)" = "$(/usr/bin/openssl pkey -in "$pem" -pubout 2>/dev/null)" ] \
    || { echo "The certificate in the backup isn't the one releases are signed with." >&2; exit 1; }
  hdiutil detach -quiet "$WORK/open"
  echo "The backup opens, and the key and the certificate in it are right."
}

case "${1:-}" in
backup)
  FILE="${2:-$HOME/Desktop/Ahamingo update backup.dmg}"
  [ -e "$FILE" ] && { echo "$FILE is already there. Move it first." >&2; exit 1; }
  echo "Choose a password for the backup, 12 characters or more. Nothing shows while you type."
  read -rsp "Password: " A; echo; read -rsp "Once more: " B; echo
  [ "$A" = "$B" ] || { echo "Those two aren't the same. Nothing was saved." >&2; exit 1; }
  [ "${#A}" -ge 12 ] || { echo "That's shorter than 12 characters. Nothing was saved." >&2; exit 1; }
  echo "macOS may now ask for your Mac's password, once or twice. Click Allow, not Always Allow."
  IN="$WORK/in"; mkdir "$IN"
  security find-generic-password -s "$SERVICE" -w "$KEYCHAIN" > "$IN/update-key.txt"
  /usr/bin/openssl rand -hex 16 | tr -d '\n' > "$IN/certificate-password.txt"
  security export -k "$KEYCHAIN" -t identities -f pkcs12 -P "$(cat "$IN/certificate-password.txt")" -o "$IN/certificate.p12" >/dev/null
  cat > "$IN/How to restore.txt" <<'END'
On a new Mac:
1. Double-click certificate.p12 and give the password in certificate-password.txt.
2. In Keychain Access, choose File > New Password Item. Name: Ahamingo update key. Account: Ahamingo. Password: the line in update-key.txt.
Anyone with this file and its password can publish updates as you.
END
  printf '%s\0' "$A" | hdiutil create -quiet -volname "Ahamingo update backup" -srcfolder "$IN" -fs HFS+ -format UDZO -encryption AES-256 -stdinpass "$FILE"
  check_backup "$FILE" "$A"
  echo "Saved: $FILE"
  echo "Now put the file somewhere that isn't this Mac, and the password in your password manager."
  ;;
check-backup)
  read -rsp "The backup's password: " A; echo
  check_backup "$2" "$A"
  ;;
key)
  if security find-generic-password -s "$SERVICE" >/dev/null 2>&1; then echo "There is already an update key." >&2; exit 1; fi
  KEY="$("$TOOL" new)"
  # Through standard input, so the key never shows in the list of running programs. -T "": no program may read it unasked.
  printf 'add-generic-password -a Ahamingo -s "%s" -T "" -w "%s"\n' "$SERVICE" "$KEY" | security -i
  security find-generic-password -s "$SERVICE" >/dev/null
  echo "Public key: $("$TOOL" public <<<"$KEY")"
  ;;
make)
  ZIP="$2"; NOTES="$3"; OUT="${4:-build.noindex/release}"
  mkdir -p "$OUT/check"
  # Everything the app will check, before anyone downloads it.
  rm -rf "$OUT/check"; mkdir "$OUT/check"; ditto -x -k "$ZIP" "$OUT/check"
  APP="$OUT/check/Ahamingo.app"
  codesign --verify --deep --strict -R='identifier "com.jeet.ContextLens" and certificate leaf = H"fd91a1be72ebe622473a63eb4445e3b4ce90b270"' "$APP"
  VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")"
  if /usr/libexec/PlistBuddy -c "Print :AcchaBuild" "$APP/Contents/Info.plist" | grep -qE "TEST BUILD|UPDATE TRIAL"; then echo "That's a test build." >&2; exit 1; fi
  # Another build of AcchaKeys makes macOS ask people for their password once per saved key.
  if [ -d /Applications/Ahamingo.app ]; then
    hash() { codesign -dvvv "$1/Contents/XPCServices/AcchaKeys.xpc" 2>&1 | grep ^CDHash=; }
    [ "$(hash "$APP")" = "$(hash /Applications/Ahamingo.app)" ] || echo "Note: AcchaKeys differs from the installed app's. macOS will ask people for their password once." >&2
  fi
  rm -rf "$OUT/check"
  cp "$ZIP" "$OUT/Ahamingo-update.zip"
  security find-generic-password -s "$SERVICE" -w | "$TOOL" make "$OUT/Ahamingo-update.zip" "$REPO/releases/download/v$VERSION/Ahamingo-update.zip" "$NOTES" > "$OUT/update.json"
  echo "Ready for v$VERSION: $OUT/update.json and $OUT/Ahamingo-update.zip"
  ;;
*) sed -n '2,10p' "$0"; exit 1 ;;
esac
