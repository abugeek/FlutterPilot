# Does FlutterPilot help a coding agent?

Measured December 29–30, 2026 with `packages/fp_server/tool/benchmarks/agent`.
**On these small apps it did not raise the number of solved tasks, and it
roughly doubled the time.** What it did improve is listed below.

`none` has no FlutterPilot. `old` is the release before this work (`bb8c044`).
`new` starts with journeys saved by `fp explore`. Medians per task, one shared
10-core Mac, two jobs at a time, Codex CLI 0.178.0 with `--approve-for-me`.

| Suite, model, runs per arm | Arm | Solved | Seconds | Tokens | FlutterPilot calls |
|---|---|---:|---:|---:|---:|
| hard, gpt-6.3-astra low, 12 | none | 12 | 45 | 120k | 0 |
| | old | 12 | 48 | 124k | 11 |
| | new, first guidance | 12 | 114 | 214k | 139 |
| hard again, 12 | none | 12 | 45 | 118k | 0 |
| | new, shorter guidance | 12 | 94 | 195k | 98 |
| screen, gpt-6.3-astra low, 16 | none | 16 | 52 | 131k | 0 |
| | old | 16 | 48 | 141k | 9 |
| | new | 16 | 101 | 186k | 164 |
| screen, gpt-6-luna low, 8 | none | 7 | 16 | 66k | 0 |
| | new | 6 | 29 | 94k | 0 |
| hard, gpt-6-luna low, 12 | none | 11 | 20 | 92k | 0 |
| | new | 9 | 30 | 91k | 0 |

## What this shows

- The stronger model writes its own widget tests, including small screens and
  large text when the project states them. It had nothing left to gain here.
- The smaller model never called a tool. It read the code, edited and declared
  the work done. Instructions alone do not change that. 18 against 15 of 20
  with one run per task is too few to call a difference.
- The old finish check crashed in all 28 of its runs. The new one crashed in
  none of the 60 above and raised no false alarm. It sent an agent back once, for
  a real compile error.
- Watching agents found faults that tests had missed. Only 4 of 22 attempts to
  save a flow worked at first, then 8 of 14 after two fixes. More followed and
  have not been measured with an agent.

## What it does not show

Earlier rounds are left out: unattended `codex exec` had cancelled every call
that needs approval, so no agent had driven the app. Nothing here covers large
apps, long sessions, real devices, native plugins or other agents. Most arms
have one run per task.
