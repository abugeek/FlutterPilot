# Codex team adapter

This optional adapter connects [FlutterPilot feature roles](../../docs/feature-workflow.md)
to [Codex CLI non-interactive mode](https://developers.openai.com/codex/noninteractive/).
Use Python 3.10+ and a signed-in Codex CLI with the flags in
[codex_adapter.py](codex_adapter.py). The adapter requests read-only execution,
an ephemeral thread and a role-specific JSON schema. FlutterPilot performs
edit validation and application. No agent is started by installation.

Create a trusted team JSON file outside the app. Use absolute paths to trusted
executables, especially if the app checkout might contain an executable with the
same name. Example for a Windows installation with Python, Codex and fp on PATH:

```json
{
  "planner": ["python", "D:/src/FlutterPilot/tool/feature_team/codex_adapter.py"],
  "builder": ["python", "D:/src/FlutterPilot/tool/feature_team/codex_adapter.py"],
  "design": ["python", "D:/src/FlutterPilot/tool/feature_team/codex_adapter.py", "--attach-previews"],
  "testing": ["python", "D:/src/FlutterPilot/tool/feature_team/codex_adapter.py"]
}
```

For optional independent layout review before implementation, use the
following team shape with `fp feature run plan.json --team team.json
--apply --implement --agent-stats --json`. Replace the example paths.
Each role uses a separate ephemeral Codex session. Only the builder needs
the selected source files. The first two roles use the prepared context
and receive no preview images. Include the standard `design` role as well
if you want an independent review of the rendered result.

```json
{
  "layout": ["python", "D:/src/FlutterPilot/tool/feature_team/codex_adapter.py"],
  "critique": ["python", "D:/src/FlutterPilot/tool/feature_team/codex_adapter.py"],
  "builder": ["python", "D:/src/FlutterPilot/tool/feature_team/codex_adapter.py", "--source", "lib/pages/initial_page.dart"]
}
```

Budget two extra calls for an approved layout, four if a revision is
needed. Omitting both roles keeps the default single builder call for
the first draft. [Review protocol](../../docs/feature-workflow.md#review-the-layout-before-coding).

Use `fp feature plan brief.json --team team.json --out plan.json` for a
brief with an id and description in the `brief` field. Only the planner runs
for that command. Existing criteria are compiled locally without invoking
the planner. Review generated actions before execution. The planner never
runs as a reviewer. Remove unnecessary roles to save time and quota. Add `performance` for a
profile verification with measured evidence. Use `--model` to choose the
model and `--codex` or `--fp` to specify executables. For a single named
session, pass the same `--session NAME` here as `--name NAME` on the feature
run. For [multiple writers](../../docs/feature-workflow.md#compare-repairs-across-devices),
the workflow supplies the explicit session names. The adapter checks them
against the evidence before looking up any image. It takes one preview
per session in turn, prioritizing failed states within each session.
`attachedPreviews` lists session names and image IDs in attachment order.
With more than four writers some will have only textual evidence.
A single session with more than four previews also prioritizes failed
states, preserving their relative order and filling any free slots with
the earliest remaining images.

After you [save a design reference](../../docs/feature-workflow.md#reuse-design-references-across-sessions),
the planner, builder and reviewers can receive `designMemory` and
`designGuidance`. Up to six examples include measured values, component
roles, reference names and app source locations. Treat them as suggestions.
Use `--no-design-memory` on both `fp feature plan` and `fp feature run`
to omit them from new requests.

Each role invocation can consume model quota and transmit app source and
evidence. Review the project and use disposable data. Preview attachments
are opt-in. With `--attach-previews` the adapter resolves final audit PNGs by
session ID (up to four images and 16 MiB total). Without this option the
adapter still supplies textual evidence. The model can read local files
per its sandbox permissions. A prompt does not provide isolation. A timeout
may leave child processes on some systems. Check before retrying.

This is a role adapter, separate from the operator that instruments an
entire [benchmark assignment](../feature_bench/README.md). Run the offline
adapter contract tests from the repository root with
`python -B -m unittest discover -s tool/feature_team`.

## Choose source files

To give a builder a small, known set of files directly, append `--source`
once per file to the trusted argv. For the ConverterNOW filter trial we used

```json
{
  "builder": ["python", "D:/src/FlutterPilot/tool/feature_team/codex_adapter.py",
              "--source", "lib/pages/initial_page.dart",
              "--source", "lib/utils/utils_widgets.dart"]
}
```

Choose one to four unique UTF-8 Dart files under `lib/` using forward
slashes. Their combined size on disk must fit in 64 KiB. Links and
traversal are refused. By default the adapter sends the full contents on
each call, including repairs, and asks the model to answer without tools.
Only these paths can appear in the builder's proposed edits. This option
restricts proposals at file granularity. It cannot restrict what the model
can read or enforce method-level instructions. Send only reviewed source.
With no `--source` option, the model can inspect the project as before.

### Limit the first prompt to selected lines

For large files with a known edit site, add `--focus-lines` on the
builder command. Keep the imports, state, lifecycle, relevant callbacks,
and nearby components. For the [Notive trial](../../docs/opening-review-study.md)
we used the following arguments.

```json
{
  "builder": ["python", "D:/src/FlutterPilot/tool/feature_team/codex_adapter.py",
              "--source", "lib/widgets/common/elegant_sidebar_new.dart",
              "--source", "lib/providers/theme_provider.dart",
              "--source", "lib/widgets/common/word_style_editor.dart",
              "--focus-lines", "lib/widgets/common/elegant_sidebar_new.dart:1-82,736-799",
              "--focus-lines", "lib/widgets/common/word_style_editor.dart:1-38,130-210"]
}
```

Use at most eight ordered, non-overlapping ranges per file. Numbers
start at 1 and include both endpoints. Each path must already be a
`--source`. A file without ranges is sent whole. Invalid ranges stop
the first implementation call before model invocation. Each replacement
in a partial file must match inside one supplied excerpt. FlutterPilot
still checks the edit against the full file.

**Use only files you are comfortable sharing in full.** This is a
prompt size option. The adapter reads the full files, the 64 KiB limit
still applies, and repairs use complete current files because edits
can shift line numbers. Recheck the ranges before a new run. Missing
code can prevent the builder from fixing a related issue.

## Reuse existing components

Before drafting a screen, read `context.design.components` and
[`context.design.conventions`](../../docs/feature-workflow.md#find-local-design-examples).
Inspect the cited app code for a matching role. Respect explicit design
rules and measured styles. The source examples refer to the original
revision throughout repairs, so line numbers may have shifted.

## Corrections between builder calls

With [`--fix-style`](../../docs/feature-workflow.md#restore-a-measured-style-regression)
the CLI can spend one repair slot restoring a measured literal from the
original widget. Reviewers still see fresh evidence. Builder requests can
therefore skip an attempt number. Always read the current files before
proposing another edit.

## Handle a rejected draft

For [panel comparisons](../../docs/feature-workflow.md#compare-rows-across-a-screen),
vary the layout around the same controls. Keep the labels, text scales,
actions and assertion targets. Check `priorCandidates` for regressions.
`alreadyVisibleAtCurrentScale` counts repeated style advisories exposed
at 2×. They still contribute to the total.

A builder may receive `rejectedProposal` with issues and instructions.
The rejected draft was never applied. Use the current files for all
replacement anchors. Any `evidence` is from an earlier applied version.
Check `reloadHints` on that attempt before diagnosing a failed check on
a screen that was already mounted. See the
[proposal checks](../../docs/feature-workflow.md#check-a-proposal-before-writing).

Use [draft layout hints](../../docs/feature-workflow.md#predict-layout-before-writing)
to prioritize narrow screens, long translations and design values.
Reviewers get `layoutHints` at the top level. Repair builders get them
in `evidence.layoutHints` when the previous measured draft had hints.
Verify predictions against the live app before requesting a change.

Read the [assertion diagnosis](../../docs/feature-workflow.md#diagnose-a-failed-assertion)
on a failed case before proposing a fix. Check the reported step and its
surrounding evidence. A keyboard covering an action calls for a layout
check with the keyboard open. A missing target may mean a stale selector.
An unresolved loading signal ends the run before a repair request.

If you receive a `recheck` result, FlutterPilot already tried the
[operator-approved reopen](../../docs/feature-workflow.md#recheck-an-open-screen).
Use the latest measurements. A reviewer sees `evidence.recheck` and a
repair builder sees `evidence.evidence.recheck` on the last measured
attempt. The full original failure stays in the local run report.

## Report token usage

[`--agent-stats`](../../docs/feature-workflow.md#measure-agent-usage)
adds `"reportUsage":true` to the adapter request. A compatible adapter
may include a top-level `usage` alongside its normal result. For example,

```json
{"passed":true,"findings":[],"usage":{"inputTokens":1200,"cachedInputTokens":800,"outputTokens":90}}
```

The total here is 1,290 tokens. Cached input is a subset of input. Use
nonnegative integers up to one billion per count. Omit unknown counts.
Both input and output are required for a call to count as reported.
FlutterPilot strips the usage object before role validation and keeps only
valid counts. Returning the usual role result without usage still works.

The Codex adapter enables JSON event streaming only for metered calls.
It reads counts from a single `turn.completed` event and discards the
transcript. Ambiguous, missing or invalid totals stay unreported. The
adapter gets the actual proposal from the schema-constrained answer file.
A model cannot add its own usage fields to that answer.
