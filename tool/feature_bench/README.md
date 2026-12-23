# One-handoff Flutter feature benchmark

Measure how often an agent delivers a working, polished feature before human
correction. One study has **27 assignments**. Each app has one fixed brief.
Each brief runs three times under each of three tool configurations.

| Public pin | Work requested |
| --- | --- |
| [ConverterNOW](https://github.com/ferraridamiano/ConverterNOW/tree/0b5da2bea1756beab13eb5c852307cac3f8b15ab) | Responsive history, persistence, restoration and removal |
| [Streak](https://github.com/InlitX/streak/tree/77ce29413bf8b9d0d65eb83ffd08acb8d642fa01) | Habit editor, validation, cancellation and completion history |
| [Notive](https://github.com/crindalwalt/project_notive/tree/8423e8d7c877bbca374ff9f0a36dc65b3859f95f) | Responsive editing, rich text selection and saved changes |

The arms are ordinary Flutter/Dart tools (`plain`), those tools with the current
FlutterPilot MCP server (`mcp`), and the autonomous workflow (`autonomous`).
The last arm uses `fp feature context --focus lib/…`, `fp session start` and
`fp feature run plan.json --json`. The public task in [cases.py](cases.py) stays
identical within each app. Tool instructions differ. One assignment permits
self-testing and iteration within a single timed handoff. The evaluator never
sends findings back for repairs.

## Run locally

Use Python 3.12+ and Git. The harness uses the standard library, reads local Git
objects and has no built-in model client, download step or network transport.
Only explicitly configured adapters can launch external agents. The offline
test suite creates tiny synthetic repos, stub processes, generated test PNGs
and SQLite fixtures. Running it gives **no evidence of Flutter or agent quality**.

```powershell
python -B -m unittest discover -s tool/feature_bench -p test_bench.py -v
$bench = 'tool/feature_bench/bench.py'
$repos = 'D:/projects/flutter/fp_public_lab_20261222'
$out = 'D:/fp-study-01'
python -B $bench preflight --repos $repos
python -B $bench init --repos $repos --out $out --seconds 1800 --tokens 100000 --seed 41
python -B $bench list --out $out
```

Provide local clones named `converter`, `streak` and `notive` beneath `--repos`.
Preflight verifies the full commit IDs, app entry points, focus files, object
types and readable archive streams. Initialization extracts each exact pin once
with `git archive`. Local edits, untracked files, Git credentials and remotes
from the clones stay out of the trials. Use a short, fresh output path outside
all repositories with room for 27 sets of app sources, build outputs and evidence.
Check the [public app setup notes](../../docs/public-app-trials.md) first. An
archive may still need generated assets, a cached Flutter toolchain or baseline
compatibility fixes. For example, the Notive pin has a fresh-install schema issue.

To prepare a shared baseline, add `--prepare D:/bench/prepare.json` to `init`.
Use the verifier configuration shape below. Each command runs once inside its
exported app with the app name and pin metadata on stdin. Exit zero and print
`{}` on stdout. Record and review all baseline changes. Use identical offline
dependency preparation and platform fixes in every arm. Keep the requested
feature work for the agent. The harness hashes the resulting source, configuration
and harness code. Restore the frozen versions to continue a study.

The schedule randomizes app order per round. Each arm appears in each ordinal
position once per app. A private salt generates matching challenge data for all
three arms within an app and repeat. The seed reproduces the order. Save
`study.json` to preserve the hidden probes and opaque IDs.

## Supply an agent adapter

An operator controls the tool permissions and model. Create a private JSON file
with absolute argv vectors. The label should identify the model version, agent
build, reasoning settings, Flutter SDK, device and FlutterPilot revision. The
paths below stand for an operator-supplied trusted local wrapper.

```json
{
  "label": "model-version / agent-version / Flutter-SDK / device / FP-SHA",
  "mode": "experiment",
  "commands": {
    "plain": ["D:/bench/agent.exe", "--profile", "plain"],
    "mcp": ["D:/bench/agent.exe", "--profile", "mcp"],
    "autonomous": ["D:/bench/agent.exe", "--profile", "autonomous"]
  }
}
```

Use `"mode": "simulation"` for fake runs. Select each ID from `list` in the
assigned order. There is no implicit launch of the next agent.

```powershell
$id = 'replace-with-trial-id'
python -B $bench run --out $out --id $id --adapter D:/bench/agent.json
```

The wrapper starts in a fresh app copy with its own local Git history. Read one
UTF-8 JSON object from stdin. It contains `app`, `task`, `arm`, `instructions`,
`budget` (`seconds` and `tokens`) and `repeat`. Give the agent the task and
instructions. Collect provider usage and tool counts from the wrapper or runtime
trace. Keep the raw transcript private. Write logs to stderr. Emit one JSON
object on stdout, at most 1 MiB, then exit zero. A valid MCP example follows.

```json
{
  "status": "submitted",
  "tokens": {"input": 17500, "output": 3800},
  "humanCorrections": 0,
  "toolCalls": 42,
  "mcpCalls": 12,
  "featureRuns": 0
}
```

* Use `aborted` for an unfinished handoff. Include counts even for failures when
  available. Input includes cached tokens once. Output includes reasoning tokens
  once. Include every request, retry, worker and tool round trip. Enforce the
  token cap in the wrapper. The harness measures wall time, terminates timed-out
  processes and checks reported token usage against the cap afterward.
* Count any human hint, correction or edit after start in `humanCorrections`.
  `mcpCalls` counts direct FlutterPilot MCP calls. `featureRuns` counts attempts
  to execute `fp feature run`. Plain must have zero for both, MCP needs at least
  one direct call and zero feature runs, and autonomous needs a feature run.
  `toolCalls` tracks all agent tool requests. Unknown usage stays unknown.
* Hold model, settings, initial app data, available Flutter SDK, warm caches,
  device, instructions outside the tool profile and budget fixed. Use fresh
  agent memory and isolated emulator or desktop application storage every time.
  Shut down sessions, detached children and the app before the wrapper exits.
  Record any setup or teardown failure. Freeze the wrapper binaries yourself.
  Config hashes cover the JSON, not external executable contents.
* The harness isolates **source copies only**. The wrapper inherits the local
  environment and permissions. For real blinded work expose only the candidate
  directory to the agent in a separate OS account, VM or container. Enforce the
  arm's tool list there. Hide evaluator code, study data, sibling trials, shell
  credentials and logs. Restrict network access according to your authorization.
  Treat generated apps as untrusted code. Keep private artifacts local.

The first launch reserves the ID, including failures and interruptions. Each
submission gets a separate source snapshot including new files. Build caches,
Git metadata and platform plugin links are excluded. The source hashes and
changed paths are recorded under `trials/<id>`. The harness rejects later
snapshot changes. No agent reply, screenshot or claim can award a pass.

## Obtain independent observations

Choose one evaluation method for the whole study. Both methods use separate
candidate copies and the same probes. Start with clean app storage and no user
records. Give evaluators no arm information. Collect evidence after handoff and
before any repairs. Use a separate device profile from the agent.

### Manual capture, no verifier code required

```powershell
$probe = "D:/fp-probes/$id"
python -B $bench probe --out $out --id $id --export $probe
```

Read `request.json`, build and test the exported `app`, then follow
`probe.steps` using `probe.inputs`. Fill `observations.json` from observed
values. Capture PNGs in the probe folder and, for Notive, both SQLite snapshots.
Run once when evidence collection is complete.

```powershell
python -B $bench check --out $out --id $id --observations $probe
```

### Automated capture with a trusted external driver

Supply a separate configuration using argv vectors per app. A driver reads the
probe request on stdin, drives the clean candidate in its working directory,
writes evidence under the supplied absolute `captures` path, and emits the
filled `observationFields` object directly to stdout. The driver has a separate
timeout of 1,800 seconds by default. This time is outside the agent budget.

```json
{
  "label": "independent-device-driver-v1",
  "commands": {
    "converter": ["D:/bench/observe.exe", "converter"],
    "streak": ["D:/bench/observe.exe", "streak"],
    "notive": ["D:/bench/observe.exe", "notive"]
  }
}
```

```powershell
python -B $bench check --out $out --id $id --verifier D:/bench/verifier.json
```

### Observation contract

Record `buildExit` and `testExit` from the frozen build and test commands and
`runtimeErrors` from the full interaction. They must each be numeric zero.
Inspect new regression coverage and verify it runs. Preserve baseline tests.

* **ConverterNOW** — record `initialCount`. Each conversion is
  `[inputNumber, inputUnit, outputNumber, outputUnit]` using `m`, `km`, `°C` and
  `°F`. Use numeric readings without locale separators. `reopened` and `remaining`
  are lists in displayed order. `restored` is one row read from the live converter.
  The scorer computes kilometres and Fahrenheit from the hidden inputs.
* **Streak** — record `afterBlankCount`, `createdId`, `afterCancel` (saved name),
  `reopenedId`, `recordCount`, `name`, `description` and `completionsToday`.
  Read persisted IDs as strings and counts as numbers. Same-day completion,
  unchanged identity, cancellation, no duplicate and the updated fields all matter.
* **Notive** — record the selected text as `selection`. After the initial save,
  capture `created.db`. After the edited note survives a fresh launch, capture
  `reopened.db`. Use closed, checkpointed SQLite copies or SQLite backups.
  The bundled verifier opens both read-only, selects the single `notes` row and
  compares ID, title, full Unicode text and bold range. It understands the pin's
  plain text and Quill JSON deltas (`ops` or an operation list). Plain text alone
  cannot prove formatting. Other storage formats require a predeclared extension
  before starting a study.
* **All views** — each `actual` is the measured
  `[logicalWidth, logicalHeight, textScale, keyboardInset]`. The probe specifies
  requested values for `phone`, `wide`, `large` and, for editors, `typing`.
  A clamped size fails. Record counts of Flutter `overflows`, `unreachable`
  required controls after normal scrolling and `unlabeled` feature controls.
  Capture the populated feature at each setting as `phone.png`, `wide.png`,
  `large.png` and where requested `typing.png`, cropped to the app surface at
  logical resolution. CRCs and dimensions are checked. Human review determines
  whether the right UI is shown. Reject blank or unrelated captures.

## Blind design review and scoring

```powershell
python -B $bench review --out $out --export D:/fp-review-01
python -B $bench score --out $out --ratings D:/fp-review-01/ratings.json
```

Share only the review export with the reviewer. It has random labels,
metadata-stripped screenshots, briefs and empty forms. Check visible content for
accidental identifiers. Supply the same reference screens from each original
app to calibrate design fit. Rate design fit, spacing/layout, readability and
interaction clarity from 1 to 5. Use 1 for broken, 2 for major issues, 3 for
noticeable revision needed, 4 for release-ready and 5 for exceptional. Give a
specific reason in `notes`. Fully blank forms remain unreviewed. Partial ratings
are rejected. Run `score` without ratings for a provisional report.

Strict acceptance requires a timely submitted change to app Dart code, added or
updated regression coverage, retained test files, known in-budget usage, observed
arm compliance, zero human corrections, all independent checks and every review
dimension at least 4. A changed test path is only a coverage proxy. Trusted
evaluators must inspect behavior and test quality. Assignment counts remain
nine per arm even on timeout, missing evidence, failure or pending work.
Failure reasons can overlap. `verified` counts successful independent checks
before budget and review gates. `accepted` applies every gate.

Median and nearest-rank p95 use known attempted measurements. Sums and cost per
accepted change include failed attempts and stay null when any attempted cost
is missing. Agent wall time runs from wrapper launch through exit. Keep setup,
evaluation and design review separate. Report unfinished counts and the adapter
mode alongside every comparison. With three repeats per task these are
descriptive measurements. They cannot establish general market performance.
