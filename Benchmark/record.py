#!/usr/bin/env python3
"""record.py <cases.json> <answers.json> <name> --version V --search WHERE [options]
record.py --table

Keeps a graded benchmark run for good: Benchmark/runs/<date>-<name>/ gets run.json (what was tested and its scores),
answers.json and grades.json, and the table in Benchmark/runs/README.md is made again from every run's run.json.
A run that's already there is never changed: give a new name instead.

Grade the answers first with judge.py (this reads <answers>-judged.json and asks no model). Options:
  --judge MODEL       whose grades to use (default gemma4:26b)
  --runs N            only the first N answers per case
  --skip id=reason    leave a case out of the scores, and say why (repeat for more)
  --false N           answers with false details, found by reading them (a cli: judge counts them itself)
  --search-seconds S  search time to add, when the run used saved results
  --note TEXT         anything a reader should know (repeat for more)
"""
import argparse, hashlib, json, os, re
from statistics import median

HERE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "runs")
TOP = """# Benchmark runs

Every run is kept here with its answers and grades, and is never changed afterwards. `record.py` adds a run and makes this table.
What the cases are and how they're graded is in the [benchmark's README](../README.md).

"""
END = """
- **Right:** says what the thing is and makes none of the case's listed wrong claims. **Facts:** how many of the facts a good card should have were stated.
- **False details:** answers with something false or made up, found by Claude: Sonnet as the judge, with a web check, or reading the claims with numbers, dates and awards. "-" means they weren't checked, not that there were none.
- **Found nothing:** cases where the search came back empty ("-": not reported).
- Only compare runs with the same judge. `gemma4:26b` is a small local model, and in some runs it grades its own answers, so small differences mean little. `cli:sonnet` is Claude Sonnet, a stricter judge.
- Times are on an M5 Pro with 64 GB, with the model already loaded.
- The search results a run read aren't here, since they're other sites' text. Each answer lists the addresses.
"""

def clean(text):
    """Addresses without the tracking marks search engines add to them."""
    text = re.sub(r"(?<=[?&])(?:srsltid|utm_[a-z]+|fr|gclid|fbclid|ved|ei)=[^&\s)\"]*&?", "", text)
    return re.sub(r"(https?://[^\s)\"]*?)[?&](?=[\s)\"]|$)", r"\1", text)

def table():
    runs = []
    for d in os.listdir(HERE):
        f = os.path.join(HERE, d, "run.json")
        if os.path.exists(f): runs.append((d, json.load(open(f))))
    runs.sort(key=lambda x: (x[1]["date"], x[0]), reverse=True)
    out = "| Run | App | Model | Search | Judge | Answers | Right | Facts | False details | Found nothing | Full card |\n|---|---|---|---|---|---|---|---|---|---|---|\n"
    for d, r in runs:
        s = r["scores"]
        out += (f"| [{d}]({d}/run.json) | {r['app']} | {r['model']} | {r['search']} | {r['judge']} | {s['answers']} ({s['cases']} cases) | {s['right']}% | {s['facts']}% | "
                f"{'-' if s.get('false') is None else s['false']} | {'-' if s['foundNothing'] is None else s['foundNothing']} | {s['seconds']} s |\n")
    open(os.path.join(HERE, "README.md"), "w").write(TOP + out + END)
    print(out)

def main():
    p = argparse.ArgumentParser(usage=__doc__)
    p.add_argument("files", nargs="*"); p.add_argument("--table", action="store_true")
    p.add_argument("--version"); p.add_argument("--search"); p.add_argument("--model"); p.add_argument("--judge", default="gemma4:26b")
    p.add_argument("--runs", type=int, default=99); p.add_argument("--skip", action="append", default=[]); p.add_argument("--note", action="append", default=[])
    p.add_argument("--false", type=int, dest="wrong"); p.add_argument("--search-seconds", type=float, default=0)
    a = p.parse_args()
    if a.table: return table()
    if len(a.files) != 3 or not a.version or not a.search: p.error("needs cases, answers, a name, --version and --search")
    cases = {c["id"]: c for c in json.load(open(a.files[0]))["lookups"] if c.get("must")}
    got = json.load(open(a.files[1])); grades = json.load(open(a.files[1].replace(".json", "-judged.json")))
    skip = dict(s.split("=", 1) for s in a.skip)
    answers, used, rows = [], {}, []
    for r in got["results"]:
        c = cases.get(r["id"])
        if r.get("kind") != "lookup" or not c or r.get("run", 0) >= a.runs or r.get("error"): continue
        key = hashlib.sha256(json.dumps([a.judge, c["must"], c["wrong"], r.get("text", "")]).encode()).hexdigest()[:16]
        if key not in grades: raise SystemExit(f"{r['id']} run {r.get('run', 0)} has no grade from {a.judge}: run judge.py first")
        g = used[key] = grades[key]
        answers.append({"id": r["id"], "run": r.get("run", 0), "grade": key, "seconds": round(r.get("total", 0), 1), "text": clean(r.get("linked") or r["text"]), "sources": [clean(u) for u in r.get("sources", [])]})
        if r["id"] in skip: continue
        core = all(g["must"]) if c.get("rows") else g["must"][0]
        rows.append({"id": r["id"], "right": core and not any(g["wrong"]), "facts": sum(g["must"]) / len(g["must"]), "false": bool(g.get("confirmed")), "s": r.get("total", 0), "empty": r.get("searched") and not r.get("sources")})
    date = max(r.get("date", "") for r in got["results"])
    out = os.path.join(HERE, f"{date}-{re.sub(r'[^a-z0-9.]+', '-', a.files[2].lower()).strip('-')}")
    if os.path.exists(out): raise SystemExit(f"{out} is already recorded, and runs are never changed. Use another name.")
    os.makedirs(out)
    n = len(rows)
    run = {"date": date, "app": a.version, "model": a.model or got["model"], "search": a.search, "judge": a.judge,
           "scores": {"answers": n, "cases": len({r["id"] for r in rows}), "right": round(100 * sum(r["right"] for r in rows) / n), "facts": round(100 * sum(r["facts"] for r in rows) / n),
                      "false": sum(r["false"] for r in rows) if a.judge.startswith("cli:") else a.wrong, "foundNothing": len({r["id"] for r in rows if r["empty"]}) if any(r.get("sources") for r in answers) else None,   # the CLI doesn't say
                      "seconds": round(median(r["s"] for r in rows) + a.search_seconds, 1)},
           "leftOut": skip, "notes": a.note}
    for name, what in (("run", run), ("answers", answers), ("grades", used)):
        json.dump(what, open(os.path.join(out, name + ".json"), "w"), indent=1, ensure_ascii=False)
    print(json.dumps(run["scores"])); table()

main()
