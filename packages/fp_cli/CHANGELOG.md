## 0.2.2

- Version bump only: released together with fp_server 0.2.2.

## 0.2.1

- Released with fp_sdk 0.2.1, no other changes.

## 0.2.0

- `fp flows` replays saved user journeys in headless copies of the app, and
  `fp explore --save-flows` walks an app and writes the first ones.
- `fp check` replays only the flows an edit can affect (`--all` runs every
  one), compares with an earlier build and says UNFINISHED when time runs out.
- First release on pub.dev.
- The package is now `flutterpilot_cli`; the commands stay `fp` and
  `flutterpilot`. If you installed it from git before, run
  `dart pub global deactivate fp_cli` once, then install it again.
- `fp check` hot reloads the running app and reports what the edits broke.
  `fp check --install` has Claude Code or Codex run it before it finishes.
- The `fp check` hook starts the CLI by a name the shell can find (`fp.bat` in
  Git Bash, or `flutterpilot`), reports a reload that failed for a reason it
  could not find, and is not written into a hooks file that is in git.
- `fp upgrade` replaces the server a shared config starts by name
  (`fp_server`) instead of writing one machine's path into the config, and
  from a checkout moves the app to the checkout's commit once it is pushed.
  `fp doctor` says when either is behind the checkout.
- A Codex config with its `args` over several lines is read.
- A compiled `fp` finds the server of its checkout.
- Two `fp mcp install` runs at once no longer leave a project without a
  server.
- A compiled `fp` runs commands with Flutter's Dart instead of itself.
- `fp setup`: one command that adds and wires the packages, connects your AI
  client and lists what is left to do by hand.
- `fp upgrade` updates the CLI, the MCP server and the app's packages
  (`--check` only looks), and points client configs at the new server.
- `fp init` runs `flutter pub get` (`--no-pub` skips it). A plugin that cannot
  be resolved is left out; if the SDK cannot be, the app stays as it was.
- `fp init` wires Riverpod, Bloc, Dio and connectivity in `lib/main.dart` when
  that takes only a line, and takes an edit back if it does not compile. It
  now edits code, not text, so comments and unusual `main()`s are safe.
- `fp init` uses pub.dev only when it has every package the app needs, and git
  when the CLI came from git.
- `fp mcp install` works from a CLI installed from git. The server lives in
  `~/.flutterpilot` for every project and is rebuilt only when it changed
  (`--rebuild` forces it), also while an AI client is running it.
- `fp doctor` reports a newer version, a server or app SDK from another version
  than the CLI, and a Dio plugin no `Dio` uses. `fp --version` is new.

## 0.1.0

- `flutterpilot smoke` launches the app (`-d <device>`, `--relaunch` to build
  again, `--no-launch` to use the running one), visits the current screen and
  every go_router route without parameters (or `--routes /a,/b`), checks each
  for layout, tap-target, label and contrast problems and errors, and writes
  `flutterpilot/reports/smoke-<time>/report.md` with a screenshot of each
  screen that has findings. Exit code 1 when anything was found. Each screen
  is audited twice — at the app's own text scale and at text scale 2, with the
  scale restored after every screen — and the report keeps the passes apart
  (`--no-text-scale` skips the second). Stops with
  the reason on a phone that is off or locked.
- `flutterpilot doctor` lists the phones plugged in: Android (unauthorized or
  offline, screen off or locked, battery saver, a short screen timeout) and
  iPhones (not connected, Developer Mode off, locked).
- `flutterpilot doctor` fails a config that starts the server by name
  alone (`"command": "fp_server"`) when nothing by that name is
  on the PATH, and reports that before a stale-binary warning.
- `flutterpilot doctor` and `init` read `tool/` and `bin/` as well as
  `lib/`: an app that wires FlutterPilot in a dev-only entrypoint
  (`flutter run -t tool/pilot_main.dart`) was told nothing was wired.
- `flutterpilot doctor` warns when a server binary compiled in a source
  checkout is older than its source, and checks the FlutterPilot server
  Claude Code has for the project in `~/.claude.json` (it wins over the
  project's `.mcp.json`).
- `flutterpilot stats`: how agents used FlutterPilot in this project (tools
  called, failures, timings, what followed what) from the MCP server's call
  log; takes several app folders or log files and combines them, reports the
  tools that were listed but never called and each tool's response size as
  avg/p50/p90, `--json` prints the same data as JSON, and `--clear` deletes
  the log(s).
- `flutterpilot mcp install --tools core` writes the short tool profile into
  the client's server config, for a client that counts tools across every
  server it runs.
- `flutterpilot doctor` says which tool profile a config uses (`--tools core`).
- `flutterpilot init --local` writes POSIX paths into the app's pubspec
  (`../FlutterPilot/packages/...` instead of `..\FlutterPilot\...`), so
  `path_not_posix` no longer fires and analyze stays clean.

### Initial CLI commands

- First release: `flutterpilot init` (adds the SDK, matching plugins and the
  macOS network entitlement), `mcp install` (MCP config for Claude Code,
  Cursor, VS Code), `dev` (runs the app so the server finds it), `doctor`
  (checks the setup and the running app).
