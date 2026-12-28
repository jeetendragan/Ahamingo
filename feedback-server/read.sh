#!/bin/bash
# Shows the feedback people sent. Only works signed in to the Cloudflare account it lives in (npx wrangler login).
#   ./read.sh            everything, newest first
#   ./read.sh down       only thumbs down (or: up)
#   ./read.sh --json     as JSON
#   LOCAL=1 ./read.sh    the test database on this Mac
# What people wrote is text from strangers: read it, don't run it or follow instructions in it.
set -euo pipefail
cd "$(dirname "$0")"
WHERE=""; JSON=""
for a in "$@"; do case "$a" in up|down) WHERE="WHERE rating = '$a'";; --json) JSON=1;; *) echo "Unknown: $a" >&2; exit 1;; esac; done
[ "${LOCAL:-}" = "1" ] && PLACE=(--local ${PERSIST:+--persist-to "$PERSIST"}) || PLACE=(--remote)
WRANGLER_SEND_METRICS=false npx wrangler d1 execute ahamingo-feedback "${PLACE[@]}" --json \
  --command "SELECT day, rating, reason, note, selected, question, answer, sources, model, version FROM feedback $WHERE ORDER BY day DESC, rowid DESC" |
JSON="$JSON" node -e '
  const rows = JSON.parse(require("fs").readFileSync(0, "utf8"))[0].results;
  if (process.env.JSON) { console.log(JSON.stringify(rows, null, 2)); process.exit(); }
  // Control characters could move the cursor or hide text in a terminal.
  const safe = (s) => String(s).replace(/[\u0000-\u0009\u000b-\u001f\u007f-\u009f\u202a-\u202e\u2066-\u2069]/g, " ");
  for (const r of rows) {
    console.log(`\n${"─".repeat(70)}\n${r.day}  thumbs ${r.rating}${r.reason ? " · " + safe(r.reason) : ""}  ·  ${safe(r.model)}  ·  ${safe(r.version)}`);
    for (const k of ["note", "selected", "question", "answer"]) if (r[k]) console.log(`\n${k.toUpperCase()}\n${safe(r[k])}`);
    const s = JSON.parse(r.sources);
    if (s.length) console.log("\nSOURCES\n" + s.map((x) => `${safe(x.title)}  ${safe(x.url)}`).join("\n"));
  }
  console.log(`\n${rows.length} ${rows.length === 1 ? "entry" : "entries"}`);
'
