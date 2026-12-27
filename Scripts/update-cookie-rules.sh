#!/bin/bash
# Fetches the newest cookie pop-up rules (DuckDuckGo's autoconsent, from npm) into Resources/Autoconsent.
# Sites change their pop-ups, so run this before a release, then `--cookie-test` (see CookiePopups.swift).
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$PWD/Resources/Autoconsent"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
(cd "$TMP" && npm pack --silent @duckduckgo/autoconsent >/dev/null && tar xzf ./*.tgz)
VERSION="$(plutil -extract version raw "$TMP/package/package.json")"
cp "$TMP/package/dist/autoconsent.playwright.js" "$OUT/autoconsent.js"
cp "$TMP/package/rules/compact-rules.json" "$OUT/rules.json"
cp "$TMP/package/LICENSE" "$OUT/LICENSE"
sed -i '' "1s/.*/# Autoconsent $VERSION/" "$OUT/README.md"
echo "Now at $VERSION"
