# Faster, more reliable Flutter agent sessions

Field research on 2026-12-22 · Windows x64 · [test apps and revisions](public-app-trials.md) · [Android evidence](android-field-trials.md)

**Keep a warm MCP server.** Spend the next engineering cycle making it safe
to interrupt, easy to resume and selective about what it returns. A new
transport would leave most of the measured cost in place. A small CLI that
reuses the same running app and session is worth prototyping for shell agents.

## Implementation update

The [session guide](session-workflows.md) covers the implemented workflows,
new paired benchmarks and limits. The measurements and ranked backlog below
describe the earlier baseline. The new implementation includes the subscription
stream, persistent CLI, resumable verification and exact field checks.
The blinded first-handoff experiment remains a separate research task.

## What we measured

We used the public ConverterNOW checkout on its Length page. On the same
screen, the connected server exposed 48 tools. The project has 67 registered
tools across all configurations. All counts below describe this experiment.

| Route to the same exact visible-text assertion | Median | p95 |
|---|---:|---:|
| Persistent MCP stdio, original dependencies | 1.30 ms | 1.92 ms |
| Persistent MCP stdio, updated dependencies | 1.22 ms | 1.97 ms |
| Original server through the bridge, warm Python process | 2.83 ms | 23.20 ms |
| Same bridge, one fresh curl process per call | 11.78 ms | 12.73 ms |

The bridge already calls MCP. These last two rows add localhost HTTP and
client overhead. They do not estimate the cost of a hypothetical native CLI.
The original server took 5.73 ms for a warm summary and 107.12 ms to start,
initialize and return a connected summary, with an explicit VM URI. The
updated build took 5.55 ms for a warm summary. The small differences between
dependency versions do not establish a meaningful speedup.

### 100 edits on a real app

Each edit cycled among 1500, 2500 and 3500 meters. We checked exact visible
text and independently read the expected 1.5, 2.5 or 3.5 from the kilometers
field. All 100 measured edits passed. We alternated the two paths, with
separate persistent MCP sessions driving one app **sequentially**.

| 50 edits per path | Calls | Text tokens returned | Median per edit | p95 | Total time |
|---|---:|---:|---:|---:|---:|
| Enter, summary, assert, read field | 200 | 35,932 | 105.3 ms | 132.1 ms | 5.44 s |
| Chain enter + assert, read field | 100 | 8,782 | 104.4 ms | 121.0 ms | 5.25 s |

**Half the calls and 75.6% less returned text.** This combines batching with
omitting a redundant summary. It does not isolate batching by itself. The
median app interaction still occupied about 104 ms. With an agent, each
avoided round trip can also save model latency and input tokens. Those
savings depend on the host and were not measured here.

### Context costs and long runs

| Catalog projected into the model context | Names | Tokens | Tradeoff |
|---|---:|---:|---|
| Default on this app | 48 | 7,345 | All applicable capabilities |
| Existing `--tools core` | 25 | 4,220 | Omits compact control discovery and feature verification |
| Hypothetical first 12 tools | 12 | 2,044 | 72% smaller than default. Needs discovery for the rest |

The 12 are `get_app_summary`, `get_errors`, `hot_reload`,
`get_interactive_elements`, `inspect_widget`, `capture_screenshot`,
`execute_action_chain`, `wait_for`, `audit_screen_health`, `assert_widget`,
`tap_widget` and `enter_text`. This is a sizing experiment, not a supported
flag or a recommended permanent whitelist. It would miss launch and recovery
workflows. Evaluate tool selection and task success before cutting the list.

One summary cost 549 tokens as text, 612 in the structured object and 1,204
for the complete serialized result. Some clients only expose the structured
object. Preserve both representations on the wire where necessary and have
the client select one. Do not count the whole payload as billed model input.
Use [deferred tool loading](https://developers.openai.com/api/docs/guides/tools-tool-search)
on hosts that support it. Test eager, deferred and core on the same briefs.

**10,000 calls on the patched server.** We cycled through an exact assertion,
a named field read, compact control diff and summary 2,500 times. All
completed. Windows working set sampled every 1,000 calls ranged from 64.46
to 64.91 MiB and open handle count from 154 to 157. First vs last block
median summary latency was 4.05 vs 3.98 ms. This short read-heavy test
doesn't cover days of use, screenshots, reconnects, writes or client memory.

### Reproduction notes

- Baseline `3ae177a`, compiled server, Flutter 3.50.0, Dart 3.14.0, Windows
  debug app, 1264 × 681 viewport, no call log for timing. The dependency-only
  build changed exactly two packages. The 10,000 reads used the later
  verification fixes as well.
- Follow the [dedicated bridge setup](../packages/fp_server/tool/benchmarks/README.md).
  Use a disposable app, call `get_app_summary` first, then set
  `LENGTH.meters` to `1500`. Require `assert_widget(text: "1.5", exact: true)`
  and read `get_widget_properties(key: "LENGTH.kilometers")`. For direct
  stdio use a persistent client initialized with MCP 2025-11-25. Use the
  same compiled executable for the bridge. Check each reply before timing
  the next request.
- The timer surrounded the client call through response parsing. Direct and
  bridge reads used 50 samples after one warmup. Cold starts used 10 after
  one warmup. The edit experiment used 50 rounds per path after one warmup
  per path, alternating which ran first. Percentiles use nearest rank.
  Token counts use o200k_base on response text or compact JSON of name,
  description and input schema for the catalog. No image or reasoning tokens.
  These are tool measurements on one workstation, with concurrent clients
  connected. No model, network inference, physical-device or one-shot
  generation benchmark was run.

## What changed on this branch

**Trust the verdict before relying on autonomous completion.** We deliberately
ran a bad verification plan through the bridge on ConverterNOW. It reported
four passes. Repeating it after the fix gave one pass, one failure and two
unverified criteria.

| Action in the criterion | Before | After |
|---|---|---|
| Exact visible value checked successfully | Pass | Pass |
| Pump one frame and do nothing else | Pass | Unverified |
| Fail an inline assertion, then pass an unrelated assertion | Pass | Fail |
| Save a screenshot baseline only | Pass | Unverified |

A separate two-entry inline batch with one visible value and one missing
sentinel went from two unverified entries to one pass and one failure.
Malformed inline plans are rejected before resetting evidence or loading a
scenario. A failed single inline assertion also signals a tool error. The first
previous-frame capture explicitly creates a baseline. A later actual comparison
can pass. Two same-name runs in the same minute wrote distinct report folders.
A completed batch can still return a successfully generated **failure report**.
Read the verdict in that report. A tool response alone cannot establish that a
check is relevant to a natural-language requirement.

The server dependency floors now match the stable versions tested here.
[mcp_dart 2.4.5](https://pub.dev/packages/mcp_dart/changelog) includes fixes
for handling large base64 payloads and bounding URI-template matching.
[vm_service 15.4.0](https://pub.dev/packages/vm_service/changelog) fixes a
specific null-result RPC hang. Previous local versions were 2.4.2 and 15.3.0.
Recompile the server after updating. An existing installed binary stays at
its old version until rebuilt.

## A compatibility issue the package upgrade did not fix

We sent real stdio requests to the baseline and the dependency-only build.
Both support legacy initialization and resource subscriptions in the tested
path. Both returned server capabilities from modern `server/discover`,
including resource subscriptions and tool-list changes. Both returned
`-32601` for `subscriptions/listen` with a tool-list filter, alone and with
a subscription to the summary resource. These probes used a disconnected
app. The missing method is a protocol dispatch gap.

The follow-up implemented the [current subscription stream](https://modelcontextprotocol.io/specification/2026-07-28/changelog)
with acknowledgement, filters, IDs, cancellation and cleanup. Legacy clients
retain resource subscriptions. The [shell bridge](../packages/fp_server/tool/fp_bridge.dart)
now requests 2025-11-25. See the [modern protocol tests](../packages/fp_server/test/modern_subscriptions_test.dart)
for separate coverage of the new stream.

## How to coordinate agents today

Give **one agent write access to each running app**. Its job is to choose
the next criterion, issue mutations, capture outcomes and reconcile timeouts.
Other agents can read source, prepare tests or review the same evidence.
Use different worktrees, datasets, build directories and devices for agents
that must each drive a UI. Multiple server processes can connect to one VM.
Their in-process queues do not coordinate with each other.

1. **Orient once.** Check the branch and dirty changes. Read the live
   summary. Compare the target app and route with the brief. Resolve stale
   code before acting. Ask for setup data when capabilities are missing.
2. **Define done.** Name observable outcomes and at least one adverse case.
   Use the [existing feature loop](feature-review.md). For a saved-items
   feature, require persistence after reopening and recovery from a failed
   save. A success toast alone is weak evidence.
3. **Split work by responsibility.** The driver owns integration and the
   device. A design reviewer identifies the nearest existing screen, component
   and style variant. A test reviewer independently tries to disprove the
   most consequential assumption. Give them bounded questions and paths,
   not duplicate apps or full transcripts. Use a single agent for small fixes.
4. **Execute known steps together.** Use `execute_action_chain` for inputs
   and exact outcomes. Use `wait_for` with a condition for async work.
   Consume the returned change once. Use compact control diffs on repeat
   reads and request a preview for visual judgments. When a write times out,
   first check the resulting state and outstanding work. Replaying a save
   blindly can duplicate it.
5. **Leave a short checkpoint at each accepted milestone.** Record the
   branch, revision and dirty paths, build/device, current criterion,
   last confirmed outcome, outstanding side effects, evidence paths and next
   safe action. Keep test values synthetic. Omit VM URLs, credentials, raw
   logs and sensitive screenshots. Today this is a manual handoff. An
   interrupted verification does not automatically resume.
6. **Resume from live evidence.** Check source and app identity, rerun the
   cheapest meaningful read, then continue from the first unresolved outcome.
   Revalidate earlier results affected by edits. A new agent can review the
   artifacts without replaying the whole journey.

A reusable handoff example for a coding agent:

> Own the running app and report. Implement only the selected criterion.
> Reuse the closest live screen and its existing theme, navigation and
> controller pattern. Name a result that would prove you wrong. Drive the
> success and failure paths, check persistence where relevant, and inspect
> the layout around the nearest breakpoint. Reconcile a timeout before
> retrying. Return the changed files, verified outcomes, evidence paths,
> unresolved effects and the next safe step.

## Ranked engineering backlog

These are proposals. Priority reflects user harm and leverage on repeated
sessions. The acceptance checks are proposed release gates.

### First, keep actions and evidence trustworthy

1. **Expire work before dispatch.** The [scheduler](../packages/fp_server/lib/src/operation_scheduler.dart)
   can run a queued mutation after its caller has timed out. A harness against
   the actual scheduler, with simulated callbacks and a 40 ms caller deadline,
   timed out the third operation before it started. Its callback still ran
   in three of three trials. This was not a live duplicate purchase. Dart
   [Future.timeout](https://api.dart.dev/dart-async/Future/timeout.html)
   leaves the original future running. Use one monotonic deadline from
   admission through dispatch, check cancellation and generation at the head
   of the queue, and report unsent vs in-flight separately. Test blocked
   predecessors, cancellation, reconnects and no late mutation.
2. **Own the device across sessions.** Add a per-app writer lease with
   expiry, explicit transfer and a read-only observer role. Bind actions and
   verification to the selected app generation. Reject duplicate fleet IDs
   before any work. In [fleet execution](../packages/fp_server/lib/src/tools/app_inspection_tools.dart),
   a repeated ID can schedule the same workflow twice. Pin OS detection and
   response memory to the selected device. Require a partial result when a
   final snapshot is missing. Test one Windows and one Android target with
   a keyboard open and two clients contending for one target.
3. **Resume without repeating writes.** Save an atomic versioned checkpoint
   beside a run's private artifacts. Include a request ID and pending,
   confirmed or unknown outcome for each mutation. On a process restart
   reconcile the last postcondition. Keep unknown payments, deletes or sends
   pending until resolved. Start from the existing `verify_feature` status
   and report instead of growing the always-loaded catalog. Kill the process
   at each transition and verify zero duplicate writes. The
   [long-running agent research](https://www.anthropic.com/research/effective-harnesses-for-long-running-agents)
   supports small milestones and progress records.
4. **Unify waits and assertions.** Distinguish present, visible and actionable
   elements. Share clipping, offstage, IME, disabled and hit-test rules.
   A widget may exist underneath another surface. Encode lists of labels as
   arrays across the SDK boundary. The current comma-separated wait path
   can split “Welcome, Sam”. Test punctuation, duplicate names, fading
   overlays and keyboard-covered titles in both single and chained calls.
   [Playwright's actionability checks](https://playwright.dev/docs/actionability)
   offer a useful independent model.
5. **Close the protocol and retention gaps.** Add modern subscriptions with
   a compatibility test for each advertised capability. Audit the secret
   lifetime in `TestRecorder.typed`. The form path can construct recorded
   input while recording is off. Guard collection, clear it when consumed
   and test disposal. Bound pending bridge requests, handle child exit
   immediately, and use distinct screenshot paths per session. Verify that
   no synthetic password survives a stopped recording in retained state.

### Then, make an agent's next action cheaper

6. **Instrument the slow path.** Give each call an optional trace of queue,
   VM transport, target lookup, gesture dispatch, frame settle, quiet watch,
   tree comparison, screenshot and encoding times. Report p50/p95 by action
   type and platform through `fp stats`. Start with the 104 ms verified-edit
   path. Test a field-only check after a rendered frame when inputs, route
   and insets are stable. Fall back on ambiguity. Preserve delayed navigation,
   route transitions and keyboard regression tests. Reject any speedup that
   increases a missed postcondition.
7. **Return deltas with a recovery point.** Assign a screen revision and
   short-lived element IDs. A known revision gets changes and a next cursor.
   A new agent or stale revision gets a full, bounded summary. Combine
   semantic identity with layout checks so a recycled list row cannot inherit
   a tap. Cache immutable app knowledge by revision. Invalidate runtime
   handles on navigation, scroll, restart and device changes. Keep an
   explicit option for a full read.
8. **Bring the loop to the app.** Extend the existing typed chain format
   with bounded data rows, per-row expected values, target-scoped assertions,
   stop conditions and one failure artifact. A conversion matrix should
   return the row count, a failure example and report path. Keep per-step
   evidence locally. Use a fixed set of supported actions, with no arbitrary
   code supplied to the app. Compare with the 100-call batched baseline and
   inject a bad row to ensure the summary never hides it.
9. **Support MCP and a thin shell client from the same engine.** Prototype
   a local `fp session` command family for session selection, action plans
   and a compact status read. Reuse a per-user, access-controlled local
   session with the same checks and approvals as MCP. Keep the development
   bridge as a test utility. Compare it with direct MCP and a one-shot CLI
   using identical scenarios, cold start included. [Playwright CLI](https://github.com/microsoft/playwright-cli)
   is a useful precedent. For transcripts and large images, send a short
   description and a local artifact handle with on-demand retrieval.
10. **Budget actions, context and retries.** Stop repeating an identical
    failed action on an unchanged screen. Return the smallest targeted
    diagnostic and a bounded failure screenshot. Count calls, bytes, repeated
    failures, p95 wait and time to first verified criterion. Store only
    redacted metrics in the existing call log. Benchmark fewer agent turns
    separately from faster tool execution.

### Give the agent app-specific Flutter knowledge

11. **Build a reference from a neighboring screen.** Link a rendered control
    to its app-owned constructor, an example call, theme accessor, state
    controller, design variant and breakpoint. Combine `inspect_widget`,
    resolved Dart symbols and design audits. Prefer the app's own
    [theme extensions](https://api.flutter.dev/flutter/material/ThemeExtension-class.html).
    In [Streak](https://github.com/InlitX/streak/blob/77ce29413bf8b9d0d65eb83ffd08acb8d642fa01/lib/features/focus/pages/focus_setup_page.dart#L308-L312)
    the side padding is 18 dp for Express and 16 otherwise. Its action button
    also changes by variant. A universal 4 dp rule would flag valid design
    intent. Suggest the matching component before writing custom UI.
12. **Derive responsive tests from real constraints.** In
    [ConverterNOW](https://github.com/ferraridamiano/ConverterNOW/blob/0b5da2bea1756beab13eb5c852307cac3f8b15ab/lib/helpers/responsive_helper.dart)
    a fixed drawer appears above 650 dp. Its grid uses the inner width.
    We resized the window and measured field bounds with the same data.

    | Window widths in dp | First field width in dp | Columns |
    |---|---|---|
    | 650 → 651 | 620 → 317 | 1 → 1, fixed drawer appears |
    | 699 → 700 | 365 → 366 | 1 → 1 |
    | 1003 → 1004 | 669 → 320 | 1 → 2 |
    | 1303 → 1304 | 469.5 → 303.3 | 2 → 3 |

    The 700 dp grid rule activates at 1004 dp because the drawer takes 304.
    All eight reads retained 1.5 km and the original window was restored.
    Probe both sides of detected changes, keeping state fixed, and group
    failures by source location. [Flutter's adaptive guidance](https://docs.flutter.dev/ui/adaptive-responsive/general)
    distinguishes screen size and parent constraints.
13. **Test difficult content and transitions.** Create deterministic empty,
    loading, success, error, retry, offline, slow and out-of-order fixtures.
    Include long localized text, keyboard, dark mode and right-to-left layout.
    Reuse [widget previews](https://docs.flutter.dev/tools/widget-previewer)
    for isolated states and run gestures and native plugins on the target.
    Cross-check warnings with [Flutter accessibility tests](https://docs.flutter.dev/ui/accessibility/accessibility-testing).
    Include real [Android nonlinear text scaling](https://docs.flutter.dev/release/breaking-changes/android-14-nonlinear-text-scaling-migration)
    in addition to simulated linear scaling.
14. **Correct the performance verdict.** The [frame profiler](../packages/fp_sdk/lib/src/frame_budget_profiler.dart)
    currently uses total span to label jank. A 9 ms build and a 10 ms raster
    can pipeline at 60 Hz even though the end-to-end span exceeds one frame.
    Report UI overruns, raster overruns, their union and latency separately.
    Avoid inferring delivered FPS from average latency. Test synthetic
    60/90/120 Hz traces and check real profile builds against
    [Flutter timing semantics](https://api.flutter.dev/flutter/scheduler/SchedulerBinding/addTimingsCallback.html).
15. **Distribute small versioned workflows.** Generate package skills from
    the same guidance as the MCP prompts. Split feature review, diagnosing
    a broken layout and recovering a session. Use [Dart's package skill format](https://dart.dev/tools/pub/package-skills)
    and validate the shipped archive. Keep installation opt-in. A model
    should only need the relevant workflow and current app evidence.

## What would count as better first-pass development?

Use the same pinned app revisions, starting data and briefs across candidates.
Start with a ConverterNOW unit conversion feature, a Streak editor variation,
a Notive narrow-screen repair and a desktop Open Dev action. Use isolated
copies per run and hidden tests. Compare current prompts with a reference-first
workflow and then with an independent reviewer. Repeat with different seeds,
at least two agent hosts, and matched time and token budgets.

Score behavior, persistence, accessibility, visual fit and performance
separately. Blind reviewers to the implementation. Ask whether each submission
fits the existing design, handles difficult states and needs user-directed
fixes. Publish first-handoff success, failures by type, duplicate writes,
unverified claims, median and p95 time, tokens per accepted feature and
recovery after forced interruption. Count failed and abandoned runs.
The goal is less work for the user. An agent can make several internal
corrections before its first handoff.
