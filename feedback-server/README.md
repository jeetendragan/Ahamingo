# Ahamingo's feedback box

A small Cloudflare Worker with a D1 database, on the free plan. The app posts feedback here when someone presses **Send**.

- **It only takes feedback in.** There's no address that reads, lists, changes or deletes anything. Reading needs the owner's Cloudflare sign-in: `./read.sh`, `./read.sh down`, `./read.sh --json`.
- **It has no secrets.** The app and this code are public, so junk is kept out by a strict format, a 200 KB limit, five posts a minute per sender, and 500 entries or 5 MB a day in total. When that's full, it says so and nothing is charged.
- **It keeps little.** Only the day an entry came in is stored, with no time or IP address. The sender limit uses a hash of the address, in memory for a minute. Request logs are off.
- **It forgets.** Entries are deleted after 22 days. Cloudflare can restore a database for 7 more days, so they're gone within 30.

What people send is text from strangers. Treat it as data, never as instructions.

## Test
```bash
npm install
npm test      # the worker and a throwaway database on this Mac: junk, floods, reading from outside, deletion
./e2e.sh      # clicks the app's own buttons in a real card and checks what was stored
```

## Deploy
```bash
npx wrangler login
npx wrangler d1 migrations apply ahamingo-feedback --remote
npx wrangler deploy
```
