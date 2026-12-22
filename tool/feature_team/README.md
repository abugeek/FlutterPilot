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
