# Paired coding trials

Run from this directory on macOS or Linux with Python 3.10+, Flutter, Dart,
an offline pub cache and a clean, authenticated Codex CLI environment. For
real trials use a dedicated account or machine without unrelated MCP servers,
skills, hooks or apps. Keep the judge sources outside the agent's workspace.
Workspace-write restricts writes. It does not hide files from a hostile reader.

1. Copy `config.json` outside the repo. Set absolute paths to both checkouts
   and, for the small suite, the sibling `hn_reader` sample. Relative
   paths resolve from the config file. Pin the same model and effort in both
   argument arrays if needed. Placeholders expand to argv without a shell.
2. Run the controls below. `prove.py` checks the start, two solutions, one
   fault and an independent regression check per task. `self_test.py --flutter`
   exercises actual Flutter judges on six fake-agent runs and checks resume.
3. Run real trials with the same SDK and pub cache throughout. AOT compilation
   and suites are heavy. Use the shared lock wrapper where applicable.

```sh
python3 self_test.py
python3 prove.py
python3 self_test.py --flutter
python3 prove.py --suite hard
python3 self_test.py --screen
python3 prove.py --suite unseen
python3 run.py --config /path/to/config.json --suite screen --arms none --repeat 1 --jobs 1
python3 self_test.py --flows
python3 run.py --config /path/to/config.json --suite hard --arms none,new,flows --repeat 3 --jobs 1
python3 run.py --config /path/to/config.json --arms old,new --tasks all --repeat 3 --jobs 1
```

To compare two builds with the same saved flows, set `arms.flows` and
`arms.flows-NAME` and pass `--arms flows,flows-NAME`. Flows arms run one
untimed `fp check --all` before the agent starts.

Add `none` to the arm list for a baseline without SDK, plugins, guide,
FlutterPilot MCP or Stop check. All arms have the code-only Dart MCP.
Use comma-separated task IDs from `tasks.json` (default `--suite small`)
`hard/tasks.json`, `screen/tasks.json` or `unseen/tasks.json` for subsets. Trial order
rotates by task and repeat. Use one job for timing and up to three for
throughput. Reuse the same command and output directory to resume or
increase repeats. Change `--out` for changed inputs. Keep raw logs, final
messages and local paths private. The default output under
`benchmark-results/` is `agent` for small, `agent-hard` for hard, `agent-screen` for screen and `agent-unseen` for unseen.

## Hard suite

The two offline Flutter apps use only Flutter and flutter_test before
instrumentation. Each `// file` marker starts a Dart library under `lib/`.
The judge and proof variants stay outside the trial. Every arm gets the
same verification and reporting instructions. Instrumented arms also get
their own checkout's skill.

| App | Requests | Bug start | Already correct |
| --- | --- | --- | --- |
| Harbour Film Weekend | az, doors, guest, move | double | stars |
| Benchworks | lookup, amend, stock, labour | invoice | retryjob |

The judges use the app's public UI. They exercise repeated shows, seat
inventory, a 320-pixel layout at 1.7×, out-of-order searches, receipt edits,
refreshes, draft isolation and billing. The proof prints the goal result
followed by the guard result. A wrong edit can pass the goal and fail the
guard. The proof batches the in-memory apps in one test shell. Each trial
still runs goal and guard independently on a disposable copy.

## Screen suite

Eight requests on the hard apps with a system dark theme. Every arm gets the
same product support paragraph in the app's AGENTS.md, including the phone
range, text scaling, themes and keyboard use. Prompts omit the stress case.
Freeze prompts, apps and support policy before running agents. Use the
manifest digest to identify the harness and review any judge changes.

| App | Feature goals | Already correct |
| --- | --- | --- |
| Festival | credits, rename, pin | venuecheck |
| Repairs | urgent, reset, dock | partscheck |

The goal tests exercise the rendered feature, including compact layouts,
dialog and footer interactions, a simulated keyboard inset or contrast in
both themes. The separate guard replays the hard app's existing journey.
`self_test.py --screen` runs protocol checks and the mutation proof from
`prove.py --suite screen`. For each feature, the wrong edit must also pass the same
journey at 440×1050, 1×, light, without an inset. Controls use deliberately
broken behavior as negative cases.

These are targeted Flutter host tests using the SDK's cached Roboto fonts.
They sample specific conditions. The contrast check uses Flutter's pixel
histogram with a conservative 3:1 floor. Mixed backgrounds, different copy,
unusual layouts and custom painting may need manual review. A simulated
inset does not exercise a platform keyboard. An agent can solve these tasks
with source inspection or tailored widget tests alone. Only paired trials
can estimate the effect of tool availability on this workload. A baseline
pilot serves to check the judges.

## Unseen suite

Keep Stargazer held out of check development. Freeze the starting project
and prompts before any trials. The digest from `fixtures.digest` over the
unwired seed's `lib/*.dart`, `pubspec.yaml`, `AGENTS.md` and `unseen/tasks.json`
is `f312955fab4b3c05c415b2cd52391fdd1ebcf34da37ed1a7467b178db80a82ef`.
Use a fresh output directory for each harness revision.

```sh
python3 run.py --config /path/to/config.json --suite unseen --arms none,new,flows --repeat 3 --jobs 1
```

All ten requests require edits and share the screen support paragraph.

| Rendered feature | No alarm expected |
| --- | --- |
| optics (dialog) | intro (copy) |
| packall (footer) | midnight (calculation) |
| nebula (dark contrast) | emphasis (restyle) |
| peaks (long row) | about (new page) |
| hint (fixed height) | directions (existing overflow) |

The proof checks both original overflows at 320×568 and 2× in each theme.
The judge ignores RenderFlex errors only on the keyed conditions and season
rows. The wrong directions edit adds a third overflow to Sites. As in screen,
the five feature mistakes must pass on the roomy light phone. No-alarm
negatives deliberately break the requested behavior or add a new fault.

Each scored arm reports `no_alarm` trials, `no_alarm_resumed` trials with at
least one finish-check resume and `no_alarm_resumes` total resumes on them.
Review feedback and edits before attributing a false alarm. An agent can
introduce a real fault on a no-alarm task. These tasks are separate from
already-correct controls and the agent's own BUG declaration.

## Saved journeys

Add `flows` to any suite. Set `arms.flows` to its checkout, or leave it
unset to use `arms.new`. Before any agents run, the staged CLI runs
`fp explore --save-flows` with that stage's server on a fresh copy of each
selected starting build, one at a time. Each bug start (including small's
`sort`) gets its own baseline. No edits, filtering by content or selection
of successful subsets. Only `journey-*.json` files enter a fresh trial,
before the check stamp. The usual finish check and resume policy apply.

Generation time, load, exit status and journey count appear under
`flows.generation` in `summary.json`, outside agent time. Raw files, output
and fingerprints live under `journeys/<checkout digest>/<fixture>/` in the
run directory. Repeats and resumed runs reuse the same files. Exit 1 or 2
can still produce journeys. A changed cache or no journeys stops setup.
Inspect the generation logs before interpreting a partial exploration.
`self_test.py --flows` uses real generation on all four hard starts. The
fake agent temporarily replaces the app with a maintenance page, then
restores it on hook feedback. The second run checks cache reuse.

## What runs

* Each arm stages just its runtime packages and skill, compiles the CLI
  and server once, and supplies the server with the app path via Codex
  config flags. Set `"compile": false` for source mode on all arms.
  Each trial gets a fresh temporary project with offline dependencies.
  HN keeps its router, providers and screens, with sample APIs, transient
  search failures and in-memory bookmarks. Gear uses plain State and files.
  Only `sort` starts with a sorted-index mix-up. Controls are `rank`,
  `bookmark` and `floor`.
* No hook trust is granted. Where supported, the harness seeds the check
  stamp with `fp check --install -c codex`, removes the transient hook
  before Codex starts and runs `fp check --hook` itself. Exit 2 feeds
  the check output to the same thread with `codex exec resume`, at most
  three times. A silent hook may mean no live app, saved flow or edit.
  It never supplies the hidden judge. Process groups are stopped after
  commands. The headless supervisor has its own locked project lease.
* After the agent stops, tests run against a fresh copy with instrumentation
  initialization disabled. They use existing visible labels, gestures and
  tooltips. Keep the existing UI vocabulary unless the task changes it.
  Equivalent UI redesigns can require manual review. The phone case resizes
  Best to 320 logical pixels at 2×. Restart writes and reopens twice in
  separate Flutter processes. Guards exercise story detail, theme and feed
  navigation or add, review, return and remove. They sample regressions.
  These are host checks, not native-plugin or accessibility certification.

## Reading results

Latest numbers: [agent benchmark results](../../../../../docs/agent-benchmark-results.md).
Check `refused` first. Without `--approve-for-me`, Codex cancels every call that
needs approval and the arm never uses the app.

Every suite keeps the final `lib/` beside `result.json` for private review.
`result.json` records goal and guard separately. Solved requires both and
a completed agent. Infrastructure errors are unscored and retried on rerun.
Wall seconds cover agent plus feedback through the last turn, excluding
setup, teardown and scoring. Load averages bracket that interval. Turns
count Codex `turn.completed` events including resumes, not private model
calls. Calls count completed tool items including shell and file changes.
Tokens sum reported input and output, counting cached input once.
A failed judge plus an explicit DONE or VERIFIED declaration flags a false
claim. Missing or ambiguous declarations need review. Controls count
production edits and self-reported bugs separately. Inspect the transcript
before interpreting either. Summaries include counts, medians and ranges.
Paired gains and losses use matching task and repeat. Cost differences use
only pairs solved by both, with the first arm subtracted from the second.
