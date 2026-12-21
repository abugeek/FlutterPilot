# Build and review a Flutter feature

The goal is a feature that works the first time the user tries it. Let the
agent run as many local checks and corrections as it needs before handoff.
A screenshot, a green test and a fast frame each answer a different question.

Use a debug build with `fp_sdk` and the server from this checkout (protocol 3).
Rebuild the server and relaunch the app after updating the SDK. Start with
`get_app_summary(setup: true)`. Choose tools offered for that app. Clients with
MCP prompts can request `build_feature` and pass the brief as `feature`.

## A brief you can give any coding agent

> Build a saved-items screen using this app's existing theme and navigation.
> The user can find an item, remove it, undo the removal and see the restored
> item after reopening. Show a useful empty state and a recoverable load error.
> Match the visual hierarchy of the existing library view. Check a long title,
> large text, a narrow phone and a wide window. Exercise success and failure
> with test data. Inspect the rendered result, correct it and report what you
> verified, including any limits.

## A single development loop

1. **Study a reference.** Inspect a trusted neighboring screen with
   `audit_screen_health(designQuality: true, preview: true)`. Read the app's
   theme and shared components. For a new app, anchor the design in a concrete
   audience, task, content sample and reference. Decide what should stand out,
   where groups align, and which action matters most. Explain why each surface,
   color or type role helps the user. A repeated card, badge or gradient should
   earn its place.
2. **Build real states.** Include long content, no content, loading, failure,
   retry and relevant keyboard states. Keep the primary action reachable.
   Use `hot_reload(waitFor: "Saved items", review: true)` to receive a
   screenshot, measured values and a health audit with the reload result.
   Read the image for composition and hierarchy. Follow the source locations
   or use `inspect_widget(key: ..., layout: true, style: true)` to locate a cause.
3. **Prove behavior.** Use test data. Batch known steps and check the
   resulting state. For example, on a fixture with one saved item and these
   controls, call `execute_action_chain` with the following arguments.

   ```json
   {
     "steps": [
       {"tool":"tap_widget","arguments":{"key":"Remove item"}},
       {"tool":"wait_for","arguments":{"key":"Undo"}},
       {"tool":"assert_widget","arguments":{"text":"No saved items"}},
       {"tool":"tap_widget","arguments":{"key":"Undo"}},
       {"tool":"assert_widget","arguments":{"text":"Field guide"}}
     ],
     "review": true
   }
   ```

   Reopen to test persistence separately. Use `verify_feature` when available
   for evidence per criterion. Check failure and recovery too. An incomplete
   review never requires repeating a purchase, submission or deletion. Request
   a fresh audit of the current screen.
4. **Stress the design.** On Windows or macOS desktop, pass this to
   `audit_screen_health`. Replace the example scales with approved project values.

   ```json
   {
     "viewports": ["320x640", "phone", "tablet", "desktop"],
     "preview": true,
     "designSpec": {
       "spacing": [6, 12, 18, 24, 36],
       "fontSizes": [14, 16, 22, 32],
       "radii": [6, 12],
       "colors": ["#202124", "#0C6354", "#80FFFFFF"]
     }
   }
   ```

   Repeat key widths at `set_app_settings(textScale: 2)` and in the supported
   themes. For a form, focus the input and run
   `audit_screen_health(keyboardInset: 340)` separately. Restore the original
   settings. Confirm important layouts on actual target devices. A resized
   Windows window keeps Windows fonts, platform behavior and accessibility
   thresholds.
5. **Check speed and regressions.** Run `profile_action` on the critical
   interaction in a profile build on representative hardware. Repeat with
   warm data and compare build and raster times. Check cold starts separately.
   Fix shared causes, run the affected flow and tests again, and only then save
   an approved `compare_screenshot` baseline. Use matching platforms, fonts,
   content, scale and theme for future comparisons.

## How to read the result

- **Behavior and coverage.** The action result stays intact. When requested
  after a successful action, `review.incomplete` and `review.findings` describe
  the follow-up. On a direct audit, check `incomplete`, `restored` and
  `findings`. An `ok` status means the requested checks ran. A complete check
  can still find problems. Matrix counts sum observations across sizes.
  The SDK reports the actual window. MediaQuery-only simulations are partial.
- **Project rules.** `designSpec` enables design checks. Each provided list
  replaces the default hint for that dimension. Unlisted dimensions retain
  advisory defaults. Use 1–128 values per supplied list. Positive dimensions
  are measured in logical pixels, text in unscaled font sizes. Colors use
  exact `#RRGGBB` or Flutter `#AARRGGBB` values. `designMismatches` counts
  distinct source/property/value groups. Repeated rows share an entry.
  Missing measurements for a requested group make the review incomplete.
- **Coverage.** The debug SDK looks at onstage app-created widgets. It samples
  padding, margins, Flex and Wrap spacing, one-axis SizedBox gaps in a Flex,
  base Text styles, explicit text/icon/fill colors and selected box, clip and
  card radii. The current-screen report shows up to ten common values per
  dimension and one Material palette. Counts include repeated occurrences.
  Per-span styles, custom painting, implicit component colors and pixels in
  images require visual inspection. A scheme match cannot establish how a
  color was authored. Four-dp hints and nearest colors are suggestions.
- **Readability.** An ellipsis may be intentional. Inspect truncation and
  overlap warnings. The floating button check intersects laid-out text runs
  with the button and confirms it receives a hit there. Scrolling may reveal
  the text. Check the last row at maximum scroll. The check does not model
  every overlay, clipping path or transform.
- **Previews.** Images are half-scale PNGs and may show private content.
  Request them explicitly on one screen or up to four viewport sizes.
  Run route sweeps, keyboard tests and token-only queries separately. The audit
  and capture are consecutive reads. Wait for a known element before checking
  asynchronous content. Use `capture_screenshot(scale: 1)` for fine detail.
- **Performance.** Frame data covers a rolling window of up to 120 recent
  samples, possibly across screens. Debug timings are estimates. A profile
  build can report frames, while source-based design checks need debug mode.
  Zero-code review provides the screenshot only.

## Evidence from the Todos example

On Windows x64 with Flutter 3.50.0, the 320×640 and 390×844 previews showed
the Add todo button over text. The first pass missed this at 320×640. The
new check located the text at `lib/screens.dart:98` and the button at line 27.
It measured 91×21 and 94×21 dp intersections at the two widths. At 2× text
the same screens showed 82×43 and 131×15 dp. The 768×1024 and 1280×800
screens had no such finding at normal text size. The original 1264×681
viewport was restored. This test evaluated the toolkit and left the example
unchanged.

On that original viewport, 30 timed rounds after three warm-ups yielded the
following local wall times. The Python caller opened a fresh localhost request
to `fp_bridge.dart` per call, alternating the order of the four cases. Both
app and server were running in development mode. Times include bridge image
writes, exclude model latency and are specific to this machine.

| Request | Median | p95 |
|---|---:|---:|
| Standard audit | 29.4 ms | 35.4 ms |
| Design audit | 31.1 ms | 37.2 ms |
| Design audit with preview | 39.8 ms | 44.6 ms |
| Design audit followed by a separate screenshot | 54.1 ms | 67.4 ms |

A separate Windows profile run exercised the Done filter via `profile_action`.
The subsequent review correctly reported missing debug source coverage and
a rolling frame sample. No phone performance or agent success rate is inferred.

## Why these checks

- [OpenAI's computer use guide](https://developers.openai.com/api/docs/guides/tools-computer-use)
  pairs short action groups with visual observations. Keep the app running
  and request the final screen where it matters.
- [Figma's design tools](https://developers.figma.com/docs/figma-mcp-server/tools-and-prompts/)
  expose variables, components and screenshots. Use approved values in the
  review and [Flutter themes](https://docs.flutter.dev/cookbook/design/themes)
  to implement the same roles. There is no Figma dependency.
- [Flutter's adaptive guidance](https://docs.flutter.dev/ui/adaptive-responsive/general)
  distinguishes window size from parent constraints. [Text enlargement guidance](https://www.w3.org/WAI/WCAG22/Understanding/resize-text.html)
  explains why overlap can appear only at larger scales.
- [Flutter's performance guidance](https://docs.flutter.dev/perf/ui-performance)
  motivates separating debug inspection from device profiling.
  [Playwright's visual testing guide](https://playwright.dev/docs/test-snapshots)
  explains screenshot variability across environments.
- [Anthropic's evaluation guide](https://www.anthropic.com/research/demystifying-evals-for-ai-agents)
  separates tasks, trials and grading. Measure first-handoff quality by running
  identical briefs with and without review on independent clean copies. Hold
  model, time limit and test data fixed. Run multiple trials for each brief.
  Grade behavior with hidden checks and ask blinded reviewers to compare
  hierarchy, visual fit and readability. Track user corrections, missing
  coverage, elapsed time, calls and token cost separately. Include an
  intentional off-grid design and a clean control to catch false positives.
