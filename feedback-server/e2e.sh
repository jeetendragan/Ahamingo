#!/bin/bash
# From the app's own buttons to a stored entry, all on this Mac: starts the server with an empty database, has the unit
# test press the thumb, Cancel, Remove and Send in a real card, and looks at what was stored. Made-up feedback only.
set -euo pipefail
cd "$(dirname "$0")"
export WRANGLER_SEND_METRICS=false CI=1
D="$(mktemp -d)"; PORT=8951
trap 'kill $P 2>/dev/null || true; rm -rf "$D"' EXIT
npx wrangler d1 migrations apply ahamingo-feedback --local --persist-to "$D" >/dev/null 2>&1
npx wrangler dev --port $PORT --persist-to "$D" --show-interactive-dev-session=false >"$D/log" 2>&1 & P=$!
for _ in $(seq 60); do curl -s -o /dev/null "http://127.0.0.1:$PORT/" && break; sleep 0.25; done
FEEDBACK_URL="http://127.0.0.1:$PORT/v1/feedback" ../Scripts/test.sh ${SKIP_BUILD:+--skip-build} --filter fromTheButtonToTheServer 2>&1 | grep -E "✔|✘|error|recorded" || true
LOCAL=1 PERSIST="$D" ./read.sh --json >"$D/rows.json"
cat "$D/rows.json"
node -e '
  const r = JSON.parse(require("fs").readFileSync(process.argv[1]));
  const ok = r.length === 1 && r[0].note === "E2E sent 🦩" && r[0].reason === "Wrong facts" && r[0].selected === null && r[0].answer.includes("1913");
  console.log(ok ? "✓ exactly the one that was sent, without the removed text" : "✗ not what was expected"); process.exit(ok ? 0 : 1);
' "$D/rows.json"
