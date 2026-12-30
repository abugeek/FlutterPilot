# Set up FlutterPilot

You need Flutter with Dart 3.11 or newer (`flutter --version`) and `git`.

## 1. Install the CLI

```bash
dart pub global activate flutterpilot_cli
```

For the latest unreleased code, install from git instead:

```bash
dart pub global activate --source git https://github.com/abugeek/FlutterPilot.git --git-path packages/fp_cli
```

If your shell then says `fp` is not found, add pub's folder to your `PATH`
(the install prints it): `$HOME/.pub-cache/bin` on macOS and Linux,
`%LOCALAPPDATA%\Pub\Cache\bin` on Windows.

## 2. Set up your app

```bash
cd path/to/your_flutter_app
fp setup
```

That one command:

1. adds `fp_sdk` and a plugin for each supported package the app uses, and
   runs `flutter pub get`;
2. adds the startup lines to `lib/main.dart`, and wires the plugins that need
   only a line there;
3. builds the MCP server and connects your AI client: the ones this project
   has settings for, else Claude Code (`-c cursor -c vscode` picks others);
4. lists what only you can wire, with the exact line for each.

If the packages cannot be resolved, the app is left as it was. A plugin that
does not fit your package versions is left out, and the rest is set up. You
can run `fp setup` again at any time: it changes only what is missing.

`fp init` does the app part alone and `fp mcp install` the client part.

## 3. Use it

Restart your AI client in the app's folder and ask it something like
"Launch the app and tell me what is on the screen." The agent can start the
app itself; it also finds one you started with `flutter run`, `fp dev` or your
IDE. There is no URI to copy.

## Plugins

| Your app uses | Plugin | Wired by `fp setup` |
|---|---|---|
| Riverpod | `fp_riverpod` | yes, when `lib/main.dart` has a `ProviderScope` without `observers` |
| Bloc | `fp_bloc` | yes, unless the app sets `Bloc.observer` itself |
| Dio | `fp_dio` | partly: add `dio.interceptors.add(DioPilotInterceptor());` to each `Dio` you create |
| connectivity_plus | `fp_connectivity` | yes |
| Drift | `fp_drift` | `DriftPilotInspector.registerDatabase('main', db);` |
| sqflite | `fp_sqflite` | `SqflitePilotInspector.registerDatabase('main', db);` |
| Hive | `fp_hive` | `HivePilotInspector.registerBox(box);` |
| shared_preferences | `fp_shared_preferences` | `SharedPrefsPilotInspector.register(await SharedPreferences.getInstance());` |
| go_router | `fp_gorouter` | `GoRouterPilotInspector.register(router);` |
| Supabase | `fp_supabase` | `SupabasePilotInspector.register(Supabase.instance.client);` |
| Firebase Auth, Firestore | `fp_firebase` | `FirebasePilotInspector.register(auth: FirebaseAuth.instance, firestore: FirebaseFirestore.instance);` |
| flutter_secure_storage | `fp_secure_storage` | `SecureStoragePilotInspector.register(storage);` |

Where the table shows a line, add it where that object is created, with
`import 'package:<plugin>/<plugin>.dart';`.

In a release build `FlutterPilot.initialize()` and the plugins return at once:
they record nothing and no tool can connect.

## Update

```bash
fp upgrade
```

Run it in your app. It updates the CLI, rebuilds the server and moves the
app's FlutterPilot packages, then says what changed. Afterwards restart your
AI client and relaunch the app. In your other apps, run it again: only their
packages are left to move. `fp upgrade --check` only looks, and `fp doctor`
also tells you when something newer is out.

A config that starts the server by name (`fp_server`, so a team can share the
file) stays as it is: the program of that name on your `PATH` is replaced.

From before `fp upgrade` existed: repeat step 1, then `fp upgrade`.

## Without changing the app

`fp mcp install` alone is enough to inspect any debug build: widget tree,
screenshots, errors, logs, hot reload and profiles. Taps, text entry and
assertions need the SDK.

## Check every change

`fp check` hot reloads the running app and reports compile errors, new
exceptions and overflows. To have Claude Code or Codex do this by itself:

```bash
fp check --install
```

It then runs whenever the agent is about to finish. If the changes broke the
running app, the agent gets the error and goes on working. It says nothing when all
is well, when no Dart file changed or when the app is not running. The hook
goes to `.claude/settings.local.json` or `.codex/hooks.json`, for the agents
this project uses (`-c claude` or `-c codex` picks one); `fp check --uninstall`
removes it. Codex runs a new hook only after you trust it: type `/hooks` there.

An unattended `codex exec` has nobody to ask, so it cancels every tool call
that needs approval: `get_app_summary` works while `launch_app`, taps and
`hot_reload` fail with "interactive approval is unavailable in exec mode".
Run `codex exec --approve-for-me` to have Codex review those calls inside its
workspace sandbox (tried with codex-cli 0.178.0).

## Work on FlutterPilot itself

```bash
dart pub global activate --source path <checkout>/packages/fp_cli
fp setup --local <checkout>
```

The app then uses the checkout's packages. `git pull` updates them.

## Something not working?

`fp doctor` checks the versions, the wiring, the client's config, the
connected phones and the running app, and prints the fix for each problem. See
also [Troubleshooting](./TROUBLESHOOTING.md).
