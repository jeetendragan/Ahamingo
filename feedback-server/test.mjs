// Runs the real worker and a throwaway database on this Mac, and tries everything it should take or turn away.
// Nothing here talks to Cloudflare. All feedback is made up.   npm test
import { spawn, execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { request as rawRequest } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { LIMITS } from "./worker.js";

const env = { ...process.env, WRANGLER_SEND_METRICS: "false", CI: "1" };
const state = mkdtempSync(join(tmpdir(), "ahamingo-feedback-"));
const loose = "wrangler.loose.tmp.jsonc";   // the same, with room for many requests a minute
writeFileSync(loose, readFileSync("wrangler.jsonc", "utf8").replace('"limit": 5', '"limit": 100000'));
let failed = 0, servers = [];
const ok = (name, yes, got) => { console.log(`${yes ? "✓" : "✗"} ${name}${yes ? "" : `  got ${JSON.stringify(got)}`}`); if (!yes) failed++; };
const sql = (q) => JSON.parse(execFileSync("npx", ["wrangler", "d1", "execute", "ahamingo-feedback", "--local", "--persist-to", state, "--json", "--command", q], { env, stdio: ["ignore", "pipe", "ignore"] }))[0].results;

async function serve(config, port, dir = state) {
  const p = spawn("npx", ["wrangler", "dev", "-c", config, "--port", String(port), "--persist-to", dir, "--test-scheduled", "--show-interactive-dev-session=false"], { env, detached: true });
  servers.push(p);
  let out = "";
  p.stdout.on("data", (d) => (out += d)); p.stderr.on("data", (d) => (out += d));
  for (let i = 0; i < 120; i++) {
    try { await fetch(`http://127.0.0.1:${port}/`); return `http://127.0.0.1:${port}`; } catch { await new Promise((r) => setTimeout(r, 250)); }
  }
  throw new Error("the worker didn't start:\n" + out);
}

const good = (over = {}) => ({
  rating: "down", reason: "Wrong facts", note: "It opened in 1931.", selected: "the Marlowe Bridge", question: "When did it open?",
  answer: "It opened in 1913.", sources: [{ url: "https://example.org/marlowe", title: "Marlowe Bridge" }], model: "gemma4:26b", version: "1.0.1", ...over,
});
const post = (base, body, headers = {}) => fetch(base + "/v1/feedback", {
  method: "POST", headers: { "Content-Type": "application/json", ...headers }, body: typeof body === "string" ? body : JSON.stringify(body),
});

try {
  execFileSync("npx", ["wrangler", "d1", "migrations", "apply", "ahamingo-feedback", "--local", "--persist-to", state], { env, stdio: "ignore" });
  const base = await serve(loose, 8941);
  const status = async (body, headers) => (await post(base, body, headers)).status;
  const count = () => sql("SELECT count(*) n FROM feedback")[0].n;

  console.log("\nTaking feedback in");
  const first = await post(base, good());
  const said = await first.text();
  ok("good feedback is stored", first.status === 201, first.status);
  ok("the reply repeats nothing back", said === '{"ok":true}', said);
  let rows = sql("SELECT * FROM feedback");
  ok("one row, as sent", rows.length === 1 && rows[0].note === "It opened in 1931." && rows[0].selected === "the Marlowe Bridge" && rows[0].answer === "It opened in 1913.", rows);
  ok("only the day is kept, no time or address", /^\d{4}-\d\d-\d\d$/.test(rows[0].day) && Object.keys(rows[0]).join() === "id,day,rating,reason,note,selected,question,answer,sources,model,version,bytes", rows[0]);
  ok("the same thing again keeps one row", (await status(good())) === 201 && count() === 1, count());
  const { selected, question, reason, note, ...bare } = good({ rating: "up" });
  ok("just a thumb and the answer", (await status(bare)) === 201, "");
  ok("a thumb with everything else removed", (await status({ rating: "down", sources: [], model: "gemma4:26b", version: "1.0.1" })) === 201, "");
  ok("removed text isn't stored", sql("SELECT selected, question, note FROM feedback WHERE rating='up'")[0].selected === null, "");
  ok("emoji and accents survive", (await status(good({ note: "Zoltán 🦩 日本" }))) === 201 && sql("SELECT note FROM feedback WHERE note LIKE 'Zolt%'")[0]?.note === "Zoltán 🦩 日本", "");
  ok("SQL in a note is only text", (await status(good({ note: "'); DROP TABLE feedback;--" }))) === 201 && count() === 5, count());
  ok("the longest feedback the app allows", (await status(good({ note: "日".repeat(2000), selected: "日".repeat(2000), question: "日".repeat(4000), answer: "日".repeat(20000),
    sources: Array.from({ length: 20 }, () => ({ url: "https://example.org/" + "a".repeat(980), title: "日".repeat(300) })) }))) === 201, "");

  console.log("\nTurning junk away");
  const before = count();
  const bad = {
    "not JSON": "hello", "a list": [], "null": "null", "empty": "", "unknown rating": good({ rating: "meh" }),
    "an extra field": good({ email: "someone@example.org" }), "an extra field in a source": good({ sources: [{ url: "https://a.org", title: "", x: 1 }] }),
    "a note too long": good({ note: "x".repeat(2001) }), "an answer too long": good({ answer: "x".repeat(20001) }), "a number as text": good({ note: 5 }),
    "too many sources": good({ sources: Array.from({ length: 21 }, () => ({ url: "https://a.org", title: "" })) }),
    "a source that isn't a web page": good({ sources: [{ url: "javascript:alert(1)", title: "" }] }), "a strange model name": good({ model: "<script>" }),
    "a __proto__ key": '{"__proto__":{"rating":"up"},"answer":"x"}',
  };
  for (const [name, body] of Object.entries(bad)) { const s = await status(body); ok(name, s === 400, s); }
  ok("too large", (await status(good({ answer: "x".repeat(300_000) }))) === 413, "");
  // No Content-Length to go by: sent in pieces that never end by themselves.
  const chunked = await new Promise((done) => {
    const r = rawRequest(base + "/v1/feedback", { method: "POST", headers: { "Content-Type": "application/json", "Transfer-Encoding": "chunked" } }, (a) => { done(a.statusCode); a.resume(); });
    r.on("error", () => done("closed"));
    for (let i = 0; i < 40; i++) r.write("x".repeat(10_000));
    r.end();
  });
  ok("too large, without saying so", chunked === 413 || chunked === "closed", chunked);
  ok("a form from a web page", (await status("rating=up", { "Content-Type": "application/x-www-form-urlencoded" })) === 415, "");
  ok("another web page's script", (await status(good({ note: "from a page" }), { Origin: "https://example.org" })) === 403, "");
  ok("none of it was stored", count() === before, count());

  console.log("\nReading from outside");
  const secret = "Marlowe";
  for (const [method, path] of [["GET", "/v1/feedback"], ["HEAD", "/v1/feedback"], ["PUT", "/v1/feedback"], ["DELETE", "/v1/feedback"], ["PATCH", "/v1/feedback"], ["OPTIONS", "/v1/feedback"],
    ["GET", "/"], ["GET", "/v1/feedback/"], ["GET", "/v1/feedback/" + rows[0].id], ["GET", "/v1/feedback?id=" + rows[0].id], ["GET", "/v1"], ["GET", "/admin"], ["GET", "/export"], ["POST", "/v1/feedback/list"],
    ["GET", "/../v1/feedback"], ["GET", "/wrangler.jsonc"], ["GET", "/worker.js"], ["GET", "/.wrangler/state"]]) {
    const r = await fetch(base + path, { method }); const t = await r.text();
    ok(`${method} ${path} gives nothing`, (r.status === 404 || r.status === 405) && !t.includes(secret), [r.status, t.slice(0, 80)]);
  }
  const pre = await fetch(base + "/v1/feedback", { method: "OPTIONS", headers: { Origin: "https://example.org", "Access-Control-Request-Method": "POST" } });
  ok("web pages get no permission to call it", !pre.headers.get("Access-Control-Allow-Origin"), "");

  console.log("\nFloods and age");
  const today = new Date().toISOString().slice(0, 10), day = (n) => new Date(Date.now() - n * 864e5).toISOString().slice(0, 10);
  sql(`UPDATE usage SET count = ${LIMITS.perDay - 1} WHERE day = '${today}'`);
  const burst = await Promise.all(Array.from({ length: 12 }, (_, i) => status(good({ note: "burst " + i }))));
  ok("the last free place goes to exactly one of 12 at once", burst.filter((s) => s === 201).length === 1 && burst.filter((s) => s === 503).length === 11, burst);
  ok("a retry of something stored still says yes when full", (await status(good())) === 201, "");
  sql(`UPDATE usage SET count = 0, bytes = ${LIMITS.bytesPerDay - 100} WHERE day = '${today}'`);
  ok("full by size", (await status(good({ note: "by size" }))) === 503, "");
  const put = (d) => `INSERT INTO feedback VALUES ('${d}','${d}','up',NULL,NULL,NULL,NULL,'old','[]','m','1',10)`;
  sql([put(day(200)), put(day(LIMITS.keepDays + 1)), put(day(LIMITS.keepDays))].join(";"));
  await fetch(base + "/__scheduled?cron=17+4+*+*+*");
  const left = sql("SELECT day FROM feedback WHERE answer = 'old'").map((r) => r.day);
  ok(`the daily clean-up deletes what's older than ${LIMITS.keepDays} days, and only that`, left.join() === day(LIMITS.keepDays), left);
  ok("the counts of old days go too", sql(`SELECT count(*) n FROM usage WHERE day < '${day(LIMITS.keepDays)}'`)[0].n === 0, "");

  console.log("\nOne sender, with the real limit");
  // Its own folder: the limiter's counts are kept there too.
  const fresh = join(state, "strict");
  execFileSync("npx", ["wrangler", "d1", "migrations", "apply", "ahamingo-feedback", "--local", "--persist-to", fresh], { env, stdio: "ignore" });
  const strict = await serve("wrangler.jsonc", 8942, fresh);
  const got = [];
  for (let i = 0; i < 8; i++) got.push((await post(strict, good({ note: "fast " + i }))).status);
  ok("five a minute, then no", got.join() === "201,201,201,201,201,429,429,429", got);
} catch (e) {
  console.error(e); failed++;
} finally {
  for (const p of servers) try { process.kill(-p.pid); } catch {}
  rmSync(state, { recursive: true, force: true });
  rmSync(loose, { force: true });
}
console.log(failed ? `\n${failed} failed` : "\nAll passed");
process.exit(failed ? 1 : 0);
