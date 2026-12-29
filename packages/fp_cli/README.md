# fp_cli

The FlutterPilot command-line interface sets up Flutter apps for AI-assisted
inspection and testing, installs the local MCP server in supported clients,
and checks the app's runtime setup.

## Install

```bash
dart pub global activate --source git https://github.com/abugeek/FlutterPilot.git --git-path packages/fp_cli
```

Once the package is on pub.dev, `dart pub global activate fp_cli` does the
same. Both add the `fp` and `flutterpilot` commands. Dart's global executable
directory must be on your `PATH`.

## Set up a Flutter project

Run this from the app directory:

```bash
fp setup
```

It runs the next two commands and then lists what is left to do by hand.

`fp init` detects supported app dependencies, adds `fp_sdk` and matching
plugins, runs `flutter pub get`, adds `FlutterPilot.initialize()` to `main()`
and wires the plugins that need only a line there. If the packages cannot be
resolved, the app is left as it was. They come from pub.dev, or from git when
the CLI did or when pub.dev lacks one.

`fp mcp install` configures the project's local stdio MCP server for clients
such as Claude Code, Cursor, VS Code, Codex, Gemini CLI, Antigravity, Zed,
opencode, Junie, Kiro, and Roo Code. It preserves other MCP server entries.

Use the smaller tool profile with `fp mcp install --tools core`. For clients
that do not refresh tools when the app connects, add `--static-tools`.

## Update

`fp upgrade`, run in an app, updates the CLI, rebuilds the MCP server and moves
the app's FlutterPilot packages. `fp upgrade --check` only looks.

## Other commands

- `fp dev` runs `flutter run` and writes the VM service URI for discovery. It
  does not start the MCP server.
- `fp doctor` checks for a newer version, SDK and plugin wiring, MCP
  configuration, and connected devices.
- `fp check` runs saved flows headlessly and hot reloads a live app if
  available. `fp check --stop` releases the warm workers.
  `fp check --install` has Claude Code or Codex run it before finishing
  and continue if the changes broke the app.
- `fp smoke` checks app routes for layout, accessibility, and runtime errors.
- `fp flows --workers 2` runs saved JSON action chains in isolated headless
  apps. Use `fp session --record-flow NAME` with `call` or `plan` to record
  test data. See [saved flows](../../docs/flows.md).
- `fp stats` summarizes local FlutterPilot tool-call logs.
- `fp migrate` migrates legacy `flutterpilot_*` packages and configuration.

Run `fp --help` or `fp <command> --help` for all commands and options.

## License

MIT. See the [license](https://github.com/abugeek/FlutterPilot/blob/main/LICENSE).
