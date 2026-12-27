#!/usr/bin/env python3
"""judge.py <cases.json> <results.json> [more results…] [--judge MODEL] [--runs N]

Grades each lookup card against its case's ground truth: which "must" facts it states, which "wrong" claims it makes,
and any other claim the judge is sure is false. MODEL is an Ollama model (default gemma4:26b, free and local) or
cli:<model> (e.g. cli:sonnet) to grade with Claude through the claude command line tool, on the Claude subscription.

Grades are saved next to each results file as <name>-judged.json, keyed by judge, case and the card's text, so a
card is graded once per judge. With several results files it prints a table to compare them, also by subject and app.
"""
import hashlib, json, os, re, subprocess, sys, urllib.request
from collections import defaultdict
from statistics import median

args = sys.argv[1:]
def opt(name, default):
    if name in args:
        i = args.index(name); v = args[i + 1]; del args[i:i + 2]; return v
    return default
JUDGE = opt("--judge", "gemma4:26b")
RUNS = int(opt("--runs", "99"))
OLLAMA = os.environ.get("OLLAMA_URL", "http://127.0.0.1:11434")
cases_file, result_files = args[0], args[1:]
cases = {c["id"]: c for c in json.load(open(cases_file))["lookups"] if c.get("must")}

SYSTEM = """You grade answers written by a lookup tool. A user pointed at something on their screen and the tool wrote a short card about it.
You get what they pointed at, the card, a numbered list of facts the card must state, and a numbered list of wrong claims.
For each must-fact: stated is true when the card says it or something that clearly means the same, even in other words or with less detail. A card that says nothing about it, or only hints, gets false.
For each wrong claim: made is true only when the card actually makes that claim.
other_errors: other statements in the card that you are sure are false. Leave it empty when unsure. Don't count missing details, style or length.
Reply with JSON only."""

SCHEMA = {"type": "object", "required": ["must", "wrong", "other_errors"], "properties": {
    "must": {"type": "array", "items": {"type": "object", "required": ["n", "stated"], "properties": {"n": {"type": "integer"}, "stated": {"type": "boolean"}}}},
    "wrong": {"type": "array", "items": {"type": "object", "required": ["n", "made"], "properties": {"n": {"type": "integer"}, "made": {"type": "boolean"}}}},
    "other_errors": {"type": "array", "items": {"type": "string"}}}}

def question(c, card):
    target = c.get("selection") or c.get("word") or ""
    must = "\n".join(f"{i + 1}. {m}" for i, m in enumerate(c["must"]))
    wrong = "\n".join(f"{i + 1}. {w}" for i, w in enumerate(c["wrong"])) or "(none)"
    where = " · ".join(x for x in (c.get("app", "Safari"), c.get("window"), c.get("url")) if x)
    return (f"Pointed at: \"{target}\"\nIn: \"{c.get('sentence', '')}\"\nWhere: {where}\n\n"
            f"Card:\n\"\"\"\n{card.strip()}\n\"\"\"\n\nMust-facts:\n{must}\n\nWrong claims:\n{wrong}")

def ask(prompt):
    if JUDGE.startswith("cli:"):
        env = {k: v for k, v in os.environ.items() if not k.startswith("ANTHROPIC")}
        out = subprocess.run(["claude", "-p", "--model", JUDGE[4:], "--system-prompt", SYSTEM, "--tools", "",
                              "--strict-mcp-config", "--setting-sources", "project", "--no-session-persistence",
                              "--json-schema", json.dumps(SCHEMA), "--output-format", "json"],
                             input=prompt, capture_output=True, text=True, env=env, cwd="/tmp", timeout=300)
        o = json.loads(out.stdout)
        if o.get("is_error"): raise RuntimeError(o.get("result"))
        return o.get("structured_output") or json.loads(re.search(r"\{.*\}", o["result"], re.S).group(0))
    body = {"model": JUDGE, "stream": False, "think": False, "format": SCHEMA, "keep_alive": "30m",
            "options": {"temperature": 0, "num_ctx": 8192},
            "messages": [{"role": "system", "content": SYSTEM}, {"role": "user", "content": prompt}]}
    req = urllib.request.Request(f"{OLLAMA}/api/chat", json.dumps(body).encode(), {"content-type": "application/json"})
    for _ in range(3):   # a few models now and then reply with nothing, or only think
        with urllib.request.urlopen(req, timeout=600) as r:
            m = json.loads(r.read())["message"]
        found = re.search(r"\{.*\}", m.get("content") or m.get("thinking") or "", re.S)
        if found:
            try: return json.loads(found.group(0))
            except json.JSONDecodeError: pass
    raise RuntimeError(f"{JUDGE} gave no grade")

VERIFY = """A grader flagged statements in a short answer as false. Its knowledge may be out of date: today is in December 2026,
and recent news, deals, rates and releases may be real. Check each flagged statement with web search when it could be recent
or you aren't certain. Reply with JSON only: {"false": [the numbers of the statements that really are false]}."""

def verify(card, flagged):
    """Has Claude check flagged statements with web search, so true recent news doesn't count as an error."""
    env = {k: v for k, v in os.environ.items() if not k.startswith("ANTHROPIC")}
    listing = "\n".join(f"{i + 1}. {e}" for i, e in enumerate(flagged))
    out = subprocess.run(["claude", "-p", "--model", JUDGE[4:], "--system-prompt", VERIFY, "--tools", "WebSearch",
                          "--allowedTools", "WebSearch", "--strict-mcp-config", "--setting-sources", "project",
                          "--no-session-persistence", "--output-format", "json"],
                         input=f"Answer:\n\"\"\"\n{card.strip()}\n\"\"\"\n\nFlagged:\n{listing}", capture_output=True, text=True,
                         env=env, cwd="/tmp", timeout=600)
    o = json.loads(out.stdout)
    found = re.search(r"\{.*\}", o.get("result", ""), re.S)
    nums = json.loads(found.group(0)).get("false", []) if found else list(range(1, len(flagged) + 1))
    return [flagged[n - 1] for n in nums if isinstance(n, int) and 0 < n <= len(flagged)]

def grade(c, card, cache):
    key = hashlib.sha256(json.dumps([JUDGE, c["must"], c["wrong"], card]).encode()).hexdigest()[:16]
    if key not in cache:
        g = ask(question(c, card))
        stated = {m["n"]: m["stated"] for m in g.get("must", [])}
        made = {w["n"]: w["made"] for w in g.get("wrong", [])}
        cache[key] = {"judge": JUDGE, "must": [bool(stated.get(i + 1)) for i in range(len(c["must"]))],
                      "wrong": [bool(made.get(i + 1)) for i in range(len(c["wrong"]))],
                      "other_errors": g.get("other_errors", [])}
    g = cache[key]
    # A strong judge's flags are checked on the web; a local judge's are kept as they are (shown, not counted).
    if JUDGE.startswith("cli:") and g["other_errors"] and "confirmed" not in g:
        g["confirmed"] = verify(card, g["other_errors"])
    return g

def judge_file(path):
    res = json.load(open(path))
    cache_path = path.replace(".json", "-judged.json")
    cache = json.load(open(cache_path)) if os.path.exists(cache_path) else {}
    rows = []
    for r in res["results"]:
        c = cases.get(r["id"])
        if r.get("kind") != "lookup" or not c or r.get("run", 0) >= RUNS or r.get("error"): continue
        g = grade(c, r.get("text", ""), cache)
        json.dump(cache, open(cache_path, "w"), indent=1)
        cover = sum(g["must"]) / len(g["must"])
        # The first must-fact says what the thing is; with several things selected, every one of them is core.
        core = all(g["must"]) if c.get("rows") else g["must"][0]
        bad = any(g["wrong"])
        rows.append({"id": r["id"], "run": r.get("run", 0), "subject": c["subject"], "app": c.get("app", "Safari"),
                     "cover": cover, "core": core, "bad": bad, "flagged": bool(g.get("confirmed", g["other_errors"])),
                     "good": core and not bad, "total": r.get("total", 0), "grade": g})
    return res["model"], rows

def pct(xs): return f"{100 * sum(xs) / len(xs):.0f}%" if xs else "-"

results = [judge_file(f) for f in result_files]
missing = sorted(set(cases) - {r["id"] for _, rows in results for r in rows})
print(f"Judge: {JUDGE}. {len(cases)} cases with ground truth.")
if missing: print(f"No answers yet for {len(missing)}: {', '.join(missing)}")
print("\n| Model | Cards | Good cards | Must-facts stated | Made a listed wrong claim | Judge flagged other errors | Clean cards | Full card, median |\n|---|---|---|---|---|---|---|---|")
for model, rows in results:
    print(f"| {model} | {len(rows)} | {pct([r['good'] for r in rows])} | {pct([r['cover'] for r in rows])} | {pct([r['bad'] for r in rows])} | "
          f"{pct([r['flagged'] for r in rows])} | {pct([r['good'] and not r['flagged'] for r in rows])} | {median(r['total'] for r in rows):.1f} s |" if rows else f"| {model} | 0 |")
print("Good card: says what the thing is (the first must-fact, or every item when several were selected) and makes none of the listed wrong claims.")
print("Clean card: a good card in which the judge found no other false statement either. Only a strong judge (cli:sonnet) catches those reliably,")
print("and it checks each one on the web first, so recent news it didn't know about isn't counted as an error.")
for dim in ("subject", "app"):
    keys = sorted({r[dim] for _, rows in results for r in rows})
    print(f"\nGood cards by {dim}:\n| {dim} | " + " | ".join(m for m, _ in results) + " |\n|---|" + "---|" * len(results))
    for k in keys:
        print(f"| {k} | " + " | ".join(pct([r['good'] for r in rows if r[dim] == k]) for _, rows in results) + " |")
if len(result_files) == 1:
    print("\nCards graded bad:")
    for r in results[0][1]:
        if not r["good"] or r["flagged"] or r["cover"] < 0.5:
            c = cases[r["id"]]; g = r["grade"]
            miss = [m for m, ok in zip(c["must"], g["must"]) if not ok]
            said = [w for w, ok in zip(c["wrong"], g["wrong"]) if ok]
            print(f"- {r['id']} run {r['run']}: missing {miss}; wrong {said}; other {g.get('confirmed', g['other_errors'])}")
