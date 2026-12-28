// Takes in feedback from Ahamingo and does nothing else. There's deliberately no way to read, list, change or delete
// anything over the web: the only reader is the owner of the Cloudflare account (read.sh).
// The app is open source, so nothing here relies on a secret in it. What keeps junk out is the strict format, the size
// limits, a limit per sender, and a daily ceiling that keeps the database inside the free plan.

export const LIMITS = {
  body: 200_000,          // bytes in one request
  perDay: 500,            // entries in one day, from everyone together
  bytesPerDay: 5_000_000, // a month of this fits the free plan's 500 MB
  // Cloudflare keeps deleted rows restorable for 7 more days, so everything is gone within 30.
  keepDays: 22,
};
// Lengths are in UTF-16 units, as in Swift's `utf16.count`. The app's Feedback.swift has the same numbers.
const TEXT = { reason: 40, note: 2_000, selected: 2_000, question: 4_000, answer: 20_000 };
const KEYS = ["rating", "reason", "note", "selected", "question", "answer", "sources", "model", "version"];
const MAX_SOURCES = 20;

export default {
  async fetch(request, env) {
    try {
      return await receive(request, env);
    } catch {
      return reply(503, "unavailable");   // says nothing about why, and logs nothing
    }
  },
  async scheduled(event, env) {
    await clean(env, new Date(event.scheduledTime));
  },
};

async function receive(request, env) {
  const url = new URL(request.url);
  if (url.pathname !== "/v1/feedback") return reply(404, "not found");
  // Never unencrypted, except on this Mac while testing.
  if (url.protocol !== "https:" && !["127.0.0.1", "localhost"].includes(url.hostname)) return reply(403, "only https");
  if (request.method !== "POST") return reply(405, "only POST", { Allow: "POST" });
  // Browsers send Origin with a POST, the app doesn't: web pages can't make their visitors send things here.
  if (request.headers.has("Origin")) return reply(403, "not from a web page");
  if (!/^application\/json\s*(;|$)/i.test(request.headers.get("Content-Type") ?? "")) return reply(415, "send JSON");

  const { success } = await env.SENDER.limit({ key: await sender(request) });
  if (!success) return reply(429, "too fast", { "Retry-After": "60" });

  const raw = await read(request, LIMITS.body);
  if (raw === null) return reply(413, "too large");
  let entry;
  try {
    entry = check(JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(raw)));
  } catch {
    entry = null;
  }
  if (!entry) return reply(400, "not valid feedback");

  const stored = JSON.stringify(entry);
  const id = await sha256(stored), bytes = new TextEncoder().encode(stored).length;
  const day = new Date().toISOString().slice(0, 10);
  // One statement, so many at once can't slip past the ceiling together.
  const done = await env.DB.prepare(
    `INSERT INTO feedback (id, day, rating, reason, note, selected, question, answer, sources, model, version, bytes)
     SELECT ?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12
     WHERE NOT EXISTS (SELECT 1 FROM usage WHERE day = ?2 AND (count >= ?13 OR bytes + ?12 > ?14))
     ON CONFLICT (id) DO NOTHING`,
  ).bind(id, day, entry.rating, entry.reason ?? null, entry.note ?? null, entry.selected ?? null, entry.question ?? null,
    entry.answer ?? null, JSON.stringify(entry.sources), entry.model, entry.version, bytes, LIMITS.perDay, LIMITS.bytesPerDay).run();
  if (done.meta.changes === 0) {
    // Already here (a retry after a lost reply), or full for today.
    const had = await env.DB.prepare("SELECT 1 FROM feedback WHERE id = ?1").bind(id).first();
    if (!had) return reply(503, "full for today", { "Retry-After": "86400" });
  }
  return reply(201, null);
}

/** Exactly the fields the app shows before sending, each the right kind and length. Anything else: null. */
export function check(o) {
  if (typeof o !== "object" || o === null || Array.isArray(o)) return null;
  if (Object.keys(o).some((k) => !KEYS.includes(k))) return null;
  if (o.rating !== "up" && o.rating !== "down") return null;
  for (const [k, max] of Object.entries(TEXT)) {
    if (o[k] !== undefined && (typeof o[k] !== "string" || o[k].length > max || !o[k].trim())) return null;
  }
  if (typeof o.model !== "string" || !/^[\w.:/@+-]{1,100}$/.test(o.model)) return null;
  if (typeof o.version !== "string" || !/^[\w.-]{1,20}$/.test(o.version)) return null;
  if (!Array.isArray(o.sources) || o.sources.length > MAX_SOURCES) return null;
  const sources = [];
  for (const s of o.sources) {
    if (typeof s !== "object" || s === null || Object.keys(s).some((k) => k !== "url" && k !== "title")) return null;
    if (typeof s.url !== "string" || s.url.length > 1_000 || !/^https?:\/\/\S+$/.test(s.url)) return null;
    if (typeof s.title !== "string" || s.title.length > 300) return null;
    sources.push({ url: s.url, title: s.title });
  }
  const out = {};
  for (const k of KEYS) if (o[k] !== undefined) out[k] = k === "sources" ? sources : o[k];
  return out;
}

/** The body, or null once it's over the limit, whatever Content-Length claims. */
async function read(request, max) {
  if (Number(request.headers.get("Content-Length") ?? 0) > max) return null;
  if (!request.body) return new Uint8Array();
  const parts = [];
  let size = 0;
  for await (const chunk of request.body) {
    size += chunk.byteLength;
    if (size > max) return null;
    parts.push(chunk);
  }
  const all = new Uint8Array(size);
  let at = 0;
  for (const p of parts) { all.set(p, at); at += p.byteLength; }
  return all;
}

/** Tells senders apart for the limiter only. Hashed with the day, never stored or logged. */
async function sender(request) {
  return sha256(`${new Date().toISOString().slice(0, 10)} ${request.headers.get("CF-Connecting-IP") ?? "unknown"}`);
}

export async function clean(env, now) {
  const oldest = new Date(now.getTime() - LIMITS.keepDays * 86_400_000).toISOString().slice(0, 10);
  await env.DB.batch([
    env.DB.prepare("DELETE FROM feedback WHERE day < ?1").bind(oldest),
    env.DB.prepare("DELETE FROM usage WHERE day < ?1").bind(oldest),
  ]);
}

async function sha256(text) {
  const hash = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return [...new Uint8Array(hash)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

function reply(status, problem, headers = {}) {
  return new Response(JSON.stringify(problem ? { error: problem } : { ok: true }), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store", "X-Content-Type-Options": "nosniff", ...headers },
  });
}
