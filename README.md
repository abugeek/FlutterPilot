# FlutterPilot

[![CI](https://github.com/abugeek/FlutterPilot/actions/workflows/ci.yml/badge.svg)](https://github.com/abugeek/FlutterPilot/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Dart](https://img.shields.io/badge/Dart-%5E3.11-0175C2?logo=dart)](https://dart.dev)

FlutterPilot is a local [Model Context Protocol (MCP)](https://modelcontextprotocol.io/)
server and Flutter SDK for AI agents. It lets agents inspect, drive, test, and
debug running Flutter apps through Flutter's Dart VM service.

## Get started

```bash
dart pub global activate --source git https://github.com/abugeek/FlutterPilot.git --git-path packages/fp_cli
cd path/to/your_flutter_app
fp setup
```

`fp setup` adds the SDK and the plugins your app needs, wires them, connects
your AI client and tells you what is left, if anything. Restart the client and
ask it to launch the app.

Later, `fp upgrade` updates everything and `fp doctor` finds what is wrong. See
[Setup](docs/SETUP.md) for the details.

Once connected, ask your agent to inspect the running app. It should start with
`get_app_summary` to learn the current screen and available capabilities.

## Choose an integration

| Need | Use |
|---|---|
| Set up FlutterPilot in an app | `fp setup` |
| Update the CLI, server and app packages | `fp upgrade` |
| Connect another AI coding agent | `fp mcp install -c <client>` |
| Check the app and MCP setup | `fp doctor` |
| Have Claude Code or Codex run [saved flows](docs/flows.md) and check a live app before finishing | `fp check --install` |
| Keep a shell agent connected or hand off verification | [Agent sessions and measured results](docs/session-workflows.md) |
| Generate acceptance checks and verify saved state after relaunch | [Plan generation and persistence checks](docs/feature-workflow.md#generate-a-plan) |
| Compare alternative layouts on a real settings page | [Check row widths, margins and decoration](docs/feature-workflow.md#compare-rows-across-a-screen) · [ConverterNOW results](docs/feature-pilot-results.md#comparing-appearance-settings-in-converternow) |
| Check a new screen’s headings, text alignment and section spacing | [Section checks](docs/feature-workflow.md#check-heading-and-paragraph-groups) · [Android trial](docs/feature-pilot-results.md#grouping-on-new-guide-screens) |
| Find spare grid space, misaligned icons and weak list headings | [Visual checks](docs/feature-workflow.md#check-grid-spacing-and-alignment) and [Android results](docs/android-field-trials.md#choosing-between-grid-repairs) |
| Match a new feature to nearby screens before editing | [Find local components and style examples](docs/feature-workflow.md#find-local-design-examples) · [Held-out views and Android measurements](docs/feature-pilot-results.md#learning-from-nearby-screens) |
| Reuse measured project styles across screens and agent sessions | [Save and recall design references](docs/feature-workflow.md#reuse-design-references-across-sessions) |
| Build and verify a feature with a local agent team | [Feature plans, design checks and bounded repairs](docs/feature-workflow.md) |
| Check a proposed edit before touching the app | [Check syntax and constraints](docs/feature-workflow.md#check-a-proposal-before-writing), [predict overflow and check design values](docs/feature-workflow.md#predict-layout-before-writing) · [Android results](docs/feature-pilot-results.md#predicting-overflow-in-notive) |
| Find out why a widget check failed before spending a repair call | [Keyboard, loading and assertion evidence](docs/feature-workflow.md#diagnose-a-failed-assertion) and [Android measurements](docs/feature-pilot-results.md#diagnosing-assertion-failures-on-android) |
| Restore an accidental style change without a second builder call | [Opt-in style correction](docs/feature-workflow.md#restore-a-measured-style-regression) and [Android results](docs/feature-pilot-results.md#correcting-a-measured-style-regression) |
| Recheck a screen that kept its old state after hot reload | [Opt in to a single reopen](docs/feature-workflow.md#recheck-an-open-screen) and [Notive on Android](docs/feature-pilot-results.md#rechecking-a-mounted-notive-dialog) |
| Measure first-pass results, repairs and model tokens | [Agent usage](docs/feature-workflow.md#measure-agent-usage) and [two Android trials](docs/feature-pilot-results.md#live-agent-trials-on-android) |
| Choose a UI repair that passes on every target device | [Compare repairs across devices](docs/feature-workflow.md#compare-repairs-across-devices) and [Android trial](docs/android-field-trials.md#joint-repair-comparison) |
| Catch layout failures before leaving each screen in a flow | [Feature checkpoints](docs/feature-workflow.md#review-each-screen-in-a-flow) and [public app results](docs/feature-pilot-results.md#checkpoints-across-a-feature) |
| Review card use, list typography and the number of grid items in view | [List rows](docs/feature-workflow.md#review-repeated-list-rows) and [grid capacity](docs/feature-workflow.md#keep-grid-items-in-view) |
| Check alignment, spacing, type and colors in repeated label/value rows | [Summary rows](docs/feature-workflow.md#check-repeated-labels-and-values) |
| Check layout risks and reuse project styles before coding | [Prepare the first edit](docs/feature-workflow.md#prepare-the-first-edit) with `fp feature brief plan.json --json` |
| Check the page behind a sheet at 2× and reduce builder input | [Opening screen checks](docs/feature-workflow.md#check-the-page-behind-a-sheet) and [source excerpts](tool/feature_team/README.md#limit-the-first-prompt-to-selected-lines) |
| Catch actions hidden by a keyboard or larger text | [Review multiple layouts in one feature run](docs/feature-workflow.md#check-the-keyboard-and-large-text) |
| Measure agent success across three public apps | [Reproducible benchmark](tool/feature_bench/README.md) |
| Check repeated field edits or difficult states | [Verified plans](docs/fixtures/conversions-plan.json) and [fixtures](docs/fixtures/README.md) |
| Inspect UI without changing the app | Connect the server without `fp_sdk`; only inspection tools are available |
| Add integrations manually | Add `fp_sdk` and only the plugins your app uses |

FlutterPilot runs as a local stdio MCP server. It is not a hosted MCP URL.
`fp mcp install` supports Claude Code, Cursor, VS Code, Codex, Gemini CLI,
Antigravity, Zed, opencode, Junie, Kiro, and Roo Code. For a smaller tool list,
use `fp mcp install --tools core`. For clients that do not refresh tools when
the app connects, use `fp mcp install --static-tools`.

## What agents can do

- Inspect screens, widgets, navigation, accessibility semantics, and runtime
  errors.
- Tap, type, scroll, navigate, and check expected UI states.
- Record a user flow as an integration test or verify acceptance criteria.
- Compare screenshots, audit screen health, and profile performance.
- Mock HTTP responses and network conditions.
- Inspect supported app state, storage, and backend SDKs.
- Connect multiple running devices and repeat a flow across them.

The server lists tools according to the connected app's capabilities. The
[generated tool reference](TOOLS.generated.md) has the current names,
parameters, and behavior. The [agent guide](skills/flutterpilot/SKILL.md)
describes reliable workflows for using them.

Current tool inventory: 67 tools; each app receives only the tools it supports.

### Build and review a feature

Request the `build_feature` MCP prompt with your feature and acceptance criteria.
Clients without prompt support can follow the [same workflow](docs/feature-review.md).
Use a matching server and debug SDK from this checkout for design checks.

1. Inspect a reference screen with
   `audit_screen_health(designQuality: true, preview: true)` before editing.
2. Call `hot_reload(review: true)` after edits. Add `review: true` to
   `execute_action_chain` to see the final screen, findings and frame timings
   alongside the step results.
3. Check approved project values with `audit_screen_health(designSpec: {"spacing":[6,12,24]})`.
   On desktop, pass `viewports: ["320x640","phone","tablet","desktop"]`
   and `preview: true` to see four layouts in one response.

Review screenshots contain visible app data. Use safe test accounts. A passed
action and a complete review have separate verdicts. Read the findings too.

### Keep inspection responses short

Use `assert_widget` to check a known target. To discover controls, try
`get_interactive_elements(compact: true)`. It keeps labels, keys, state and
validation messages, leaving out source paths and bounds. Filter with
`types: ["ListTile"]` or `query: "Settings"` before repeated rows are grouped.
Use `collapse: false` to see every match.

Repeat the same request with `diff: true` to get just `unchanged` and the
match count when the controls are identical. FlutterPilot checks the live
app on every request. Omit `diff` to retrieve the list again.
See the [runtime benchmarks](docs/performance.md) for measured costs and
instructions to repeat them on your own screen.

## Packages

FlutterPilot is 15 packages, released together. All but the CLI are on pub.dev.
Install only what you need; `fp setup` detects and adds the matching integrations.

| Package | Adds |
|---|---|
| [`fp_sdk`](packages/fp_sdk/) | In-app runtime inspection and control |
| [`fp_cli`](packages/fp_cli/) | `fp` / `flutterpilot` setup and diagnostics commands |
| [`fp_server`](packages/fp_server/) | MCP server for connecting agents to running apps |
| [`fp_riverpod`](packages/plugins/fp_riverpod/) | Riverpod state inspection and updates |
| [`fp_bloc`](packages/plugins/fp_bloc/) | Bloc/Cubit state inspection and updates |
| [`fp_dio`](packages/plugins/fp_dio/) | Dio request inspection, response mocking, and network simulation |
| [`fp_drift`](packages/plugins/fp_drift/) | Drift database inspection |
| [`fp_sqflite`](packages/plugins/fp_sqflite/) | sqflite database inspection |
| [`fp_hive`](packages/plugins/fp_hive/) | Hive and Hive CE storage inspection |
| [`fp_shared_preferences`](packages/plugins/fp_shared_preferences/) | SharedPreferences inspection |
| [`fp_gorouter`](packages/plugins/fp_gorouter/) | GoRouter route inspection and navigation |
| [`fp_connectivity`](packages/plugins/fp_connectivity/) | Connectivity state and history |
| [`fp_firebase`](packages/plugins/fp_firebase/) | Firebase Auth and Firestore inspection |
| [`fp_supabase`](packages/plugins/fp_supabase/) | Supabase auth and data inspection |
| [`fp_secure_storage`](packages/plugins/fp_secure_storage/) | Secure storage inspection with redaction |

## Development and safety

FlutterPilot is intended for development and testing, not production builds.
The SDK is inactive in release mode. The server connects to the Dart VM service,
which should only be exposed on trusted networks; remote connections are
blocked by default. Keep destructive operations disabled unless a test needs
them, and use non-production app data when enabling them.

## Documentation

- [Complete tool reference](TOOLS.generated.md)
- [Agent workflows](skills/flutterpilot/SKILL.md)
- [CLI guide](packages/fp_cli/README.md)
- [SDK guide](packages/fp_sdk/README.md)
- [MCP server guide](packages/fp_server/README.md)
- [Troubleshooting](docs/TROUBLESHOOTING.md)
- [Architecture](docs/ARCHITECTURE.md)
- [Contributing](CONTRIBUTING.md)
- [Example app](examples/flutter_pilot_example/)
- [Release process](RELEASING.md)

## License

MIT. See [LICENSE](LICENSE).
