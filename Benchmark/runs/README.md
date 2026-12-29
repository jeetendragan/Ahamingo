# Benchmark runs

Every run is kept here with its answers and grades, and is never changed afterwards. `record.py` adds a run and makes this table.
What the cases are and how they're graded is in the [benchmark's README](../README.md).

| Run | App | Model | Search | Judge | Answers | Right | Facts | False details | Found nothing | Full card |
|---|---|---|---|---|---|---|---|---|---|---|
| [2026-12-29-1.0.3-wikipedia-again](2026-12-29-1.0.3-wikipedia-again/run.json) | 1.0.3 | gemma4:26b | Wikipedia only | gemma4:26b | 150 (50 cases) | 95% | 81% | - | 8 | 8.1 s |
| [2026-12-29-1.0.3-google](2026-12-29-1.0.3-google/run.json) | 1.0.3 | gemma4:26b | Google only | gemma4:26b | 150 (50 cases) | 88% | 75% | 3 | 0 | 8.2 s |
| [2026-12-28-backup-search-yahoo](2026-12-28-backup-search-yahoo/run.json) | 1.0.1 | gemma4:26b | Yahoo only | gemma4:26b | 147 (49 cases) | 95% | 79% | 6 | 0 | 6.4 s |
| [2026-12-28-1.0.3-yahoo](2026-12-28-1.0.3-yahoo/run.json) | 1.0.3 | gemma4:26b | Yahoo only | gemma4:26b | 150 (50 cases) | 93% | 79% | 0 | 0 | 7.2 s |
| [2026-12-28-1.0.3-wikipedia](2026-12-28-1.0.3-wikipedia/run.json) | 1.0.3 (before its last change) | gemma4:26b | Wikipedia only | gemma4:26b | 147 (49 cases) | 93% | 81% | - | 8 | 6.0 s |
| [2026-12-28-1.0.1-yahoo](2026-12-28-1.0.1-yahoo/run.json) | 1.0.1 | gemma4:26b | Yahoo only | gemma4:26b | 150 (50 cases) | 93% | 77% | 8 | 0 | 7.0 s |
| [2026-12-27-backup-search-wikipedia](2026-12-27-backup-search-wikipedia/run.json) | 1.0.1 | gemma4:26b | Wikipedia only | gemma4:26b | 147 (49 cases) | 94% | 82% | 4 | 8 | 6.6 s |
| [2026-12-13-qwen3-vl-8b](2026-12-13-qwen3-vl-8b/run.json) | before 1.0 | qwen3-vl:8b | Web (SearXNG) | cli:sonnet | 53 (53 cases) | 87% | 79% | 14 | 0 | 9.2 s |
| [2026-12-13-qwen3-vl-4b](2026-12-13-qwen3-vl-4b/run.json) | before 1.0 | qwen3-vl:4b | Web (SearXNG) | cli:sonnet | 53 (53 cases) | 79% | 73% | 20 | 0 | 7.5 s |
| [2026-12-13-gemma4-26b](2026-12-13-gemma4-26b/run.json) | before 1.0 | gemma4:26b | Web (SearXNG) | cli:sonnet | 53 (53 cases) | 89% | 85% | 2 | 0 | 6.5 s |
| [2026-12-13-claude-haiku](2026-12-13-claude-haiku/run.json) | before 1.0 | Claude Haiku | Claude's own | cli:sonnet | 53 (53 cases) | 89% | 86% | 5 | - | 17.7 s |

- **Right:** says what the thing is and makes none of the case's listed wrong claims. **Facts:** how many of the facts a good card should have were stated.
- **False details:** answers with something false or made up, found by Claude: Sonnet as the judge, with a web check, or reading the claims with numbers, dates and awards. "-" means they weren't checked, not that there were none.
- **Found nothing:** cases where the search came back empty ("-": not reported).
- Only compare runs with the same judge. `gemma4:26b` is a small local model, and in some runs it grades its own answers, so small differences mean little. `cli:sonnet` is Claude Sonnet, a stricter judge.
- Times are on an M5 Pro with 64 GB, with the model already loaded.
- The search results a run read aren't here, since they're other sites' text. Each answer lists the addresses.
