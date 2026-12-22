# Reproducible Flutter screen checks

Use a disposable app with FlutterPilot initialized, a normal network and no
existing overrides or conflicting mocks. Open the **Length** page in the
[pinned ConverterNOW checkout](../public-app-trials.md) with English labels.
From the app directory, select your compiled server and run the fixture.

```sh
fp session start --server /path/to/fp_server
fp session status
fp session fixture /path/to/FlutterPilot/docs/fixtures/converter.json --json
fp session artifact ARTIFACT_ID
fp session stop
```

The [ConverterNOW fixture](converter.json) runs exact value checks with
larger text and a simulated keyboard. It requests a screenshot and design
findings for each phase. A complete audit may contain warnings. Inspect the
findings separately from the behavioral verdict. [Greeting](greeting.json)
uses the repository's [end-to-end fixture app](../../packages/fp_server/tool/e2e_test.dart)
with the Dio plugin. Both files accept edits to match your own app.
`fp session fixture -` reads JSON from stdin.

For the responsive Length grid, open the same page in a resizable desktop
build and run `fp feature run /path/to/FlutterPilot/docs/fixtures/length-composition.json --json`
from the app directory with a writer session. This [feature plan](length-composition.json)
checks alignment on phones and field widths on desktop. See the
[layout checks](../feature-workflow.md#check-relationships-across-layouts)
for how to adapt it.

For a flow across several screens, run
`fp feature run /path/to/FlutterPilot/docs/fixtures/category-checkpoints.json --json`
on the same desktop build. This [checkpoint plan](category-checkpoints.json)
opens the category grid, opens Length and enters 1500 meters. Expect three
successful functional cases and a failing visual review on the pinned app.
At doubled text size the grid cuts off the second line of some captions.
See [checkpoint behavior](../feature-workflow.md#review-each-screen-in-a-flow).

On Android with the software keyboard enabled, try the
[Android plan](category-android.json) from the same project. It uses the
actual viewport, verifies the keyboard after text entry and checks both
scales. To [compare independent repairs](../feature-workflow.md#compare-independent-repairs)
open the categories grid first and use the
[assertion-only plan](category-repairs.json) with an explicit trusted team.
With that screen open in two writer sessions, add `--name small --also pixel`
to [compare repairs across devices](../feature-workflow.md#compare-repairs-across-devices).
Use the Android plan again on each device after a repair to verify the conversion.

Each named case has `steps` in the `execute_action_chain` format. End
every phase with `assert_widget`. Add optional setup and a `retry` object
with its own setup and steps. A retry runs once, after the first phase's
expected state is confirmed and its setup unwound. For a failure flow,
assert the error UI first, then explicitly tap Retry in the second phase.

| Test | Setup |
|---|---|
| Empty or success | `"mocks":[{"urlPattern":"/items","statusCode":200,"body":"[]"}]` or a populated JSON body string |
| HTTP or connection error | Use `"statusCode":503` or `"error":"timeout"` or `"error":"connection"` with a URL pattern. |
| Loading or offline | Set `delayMs` on a mock or use `"network":"slow_3g"`, `"fast_4g"` or `"offline"`. |
| Out of order | Use two distinct URL substrings such as `q=ap&` and `q=apple&` with delays of 2000 and 50 ms. Enter both queries and check the latest result after the older request finishes. The app must issue both requests. |
| Layout | Set `settings` with theme (dark or light), textScale (0.5–4), keyboardInset (0–1200 dp) or a supported locale such as `ar`. Use device settings for native nonlinear text scaling. |

The input limit is 1 MiB, 12 cases, 32 steps per phase, 128 steps total
and 8 mocks per phase. The session rejects unsupported tools and stops
on the first failed phase. The worker attempts cleanup even if the shell
disconnects. It clears each mock by URL pattern, restores a normal network,
returns text scale and locale to device defaults, clears simulated keyboard
insets and restores light brightness (set top-level `"restoreTheme":"dark"`
to finish in dark mode). Only touched settings are reset. Existing values,
saved app data and routes are not snapshotted. A rejected or unconfirmed
cleanup fails the run. If the worker or device dies, inspect app state
before another run. Store only synthetic data in fixtures and screenshots.
