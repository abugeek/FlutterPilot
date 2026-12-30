# Release FlutterPilot

The SDK, 12 plugins, the MCP server and the CLI are 15 packages with one
version. A published version cannot be replaced or deleted, so publish only
after every check passes.

## Prepare

1. Set the new version in all 15 `pubspec.yaml` files, the plugins' `fp_sdk`
   constraint, `packages/fp_cli/lib/src/version.dart` and the `Implementation`
   in `packages/fp_server/lib/fp_server.dart`.
2. Rename `## Unreleased` to the version in every changelog.
3. With a clean worktree, from the repository root:

```bash
dart run tool/package_test_runner.dart
dart run tool/publish_check.dart
```

The second one is a dry run for every package, in publish order. Plugin dry
runs temporarily point `fp_sdk` at this checkout.

## Publish

Merge to `main` first and publish from that commit, signed in
(`dart pub login`) with the account that owns the packages. Order: `fp_sdk`,
the plugins, `fp_server`, `flutterpilot_cli` (in `packages/fp_cli`). Wait until pub.dev lists `fp_sdk` before
the plugins. In each package folder:

```bash
dart pub publish
```

pub.dev limits how many new packages an account can add per day.

Then tag the commit (`vX.Y.Z`), create the GitHub release, and try it as a new
user in a fresh Flutter project:

```bash
dart pub global activate flutterpilot_cli
```

```bash
fp setup
```

`fp upgrade` and `fp doctor` compare versions, so people who installed from
pub.dev get a change only with a new version number. People who installed from
git get every push to `main`.
