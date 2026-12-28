# Ahamingo benchmark

How well does a model explain something you point at on your screen? Each case gives the model what Ahamingo would see, such as a selection, the text around it and a screenshot, and checks the card it writes.

Every case is made up: the sentences were written for this test and the screenshots were drawn by `shots.swift`. One case is based on a public web page, reworded.

## Results

Every run since then, with its answers and grades, is in [runs](runs/), in one table over time. The first full comparison:

53 lookup cases, the first answer of each model, graded by Claude Sonnet (`judge.py --judge cli:sonnet --runs 1`) on 13 December 2026:

| Model | Good cards | Must-facts stated | Other false statements | Clean cards | Full card, median |
|---|---|---|---|---|---|
| gemma4:26b | 89% | 85% | 4% | 87% | 6.5 s |
| Claude Haiku (through the CLI) | 89% | 86% | 9% | 83% | (CLI, not comparable) |
| qwen3-vl:8b | 87% | 79% | 26% | 66% | 9.2 s |
| qwen3-vl:4b | 79% | 73% | 38% | 55% | 7.5 s |

A good card says what the thing is and makes none of the case's listed wrong claims; a clean card also has no other false statement that Sonnet confirmed with a web search. Times are on an M5 Pro with 64 GB, model already loaded, web search on. Claude's time includes starting the CLI.

The older table, from the first 20 cases and score.py's word checks, missed most of these errors: it gave qwen3-vl:8b 57 of 60.

## Ground truth and the grader

Each lookup case also has:

- `must`: the facts a good card has to state, in plain words. The first one says what the thing is.
- `wrong`: claims that make a card wrong, such as the planet when the page is about Mercury the bank.
- `subject`: the kind of thing (person, company, investor, place, restaurant, product, event, work, jargon, acronym, passage, unknown), and `app` the app it's in, so scores can be split by both.

`judge.py` grades the cards against them with a model and saves the grades in `results/<name>-judged.json`, so each card is graded once per judge:

```bash
python3 Benchmark/judge.py Benchmark/cases.json Benchmark/results/*b.json Benchmark/results/claude-*.json
```

A **good card** says what the thing is and makes none of the listed wrong claims. The table also gives the share of must-facts stated, and how often the judge flagged some other error (check those by hand: a small judge flags true things too). The default judge is `gemma4:26b`, free and local. `--judge cli:sonnet` grades with Claude through the `claude` command line tool instead, on a Claude subscription, which is how to check the local judge.

Answers from Claude can come the same way: give `--eval` a model named `cli:sonnet` or `cli:haiku`. It runs the app's own prompt with only web search allowed. The app itself always uses the API.

## Keep a run

`record.py` files a graded run under `runs/` with its date, app version, model, where it searched, scores, answers and grades, and updates the table there. A recorded run is never changed, so the scores can be followed from version to version:

```bash
python3 Benchmark/judge.py Benchmark/cases.json my-answers.json
python3 Benchmark/record.py Benchmark/cases.json my-answers.json my-run --version 1.0.2 --search "Web (SearXNG)"
```

Cases that can't be scored fairly any more are left out with `--skip case="why"`, and the run says so.

## Run it on another model

You need a Mac and [Ollama](https://ollama.com), with the model already downloaded. From the project folder:

```bash
swift build -c release
.build/release/ContextLens --eval Benchmark/cases.json Benchmark/results/my-model.json my-model:8b 3
python3 Benchmark/score.py Benchmark/cases.json Benchmark/results/my-model.json
```

The `3` is how many times to ask each case, since models answer differently each time. Answers already in the results file are kept and only missing ones are asked, so a run can be stopped and continued, and a paid model is paid for once. Changing a case asks it again.

Models named `claude-…` use the Claude key saved in the app, and cost money.

To compare models, give `score.py` several results files.

## Add a case

Cases are in `cases.json`. A lookup has:

- `word` or `selection`: what's pointed at, with the `sentence` around it. `page`, `window`, `url` and `app` are optional.
- `title`, `facts`, `not`: patterns the heading must match, the card must mention, and the card must not mention.
- `rows`: for several things selected at once, the ones that each need their own line.
- `picture`: true if the model gets only the screenshot.

Don't use real messages, names of private people, or screenshots of your own screen.
