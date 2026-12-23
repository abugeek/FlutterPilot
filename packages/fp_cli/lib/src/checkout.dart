/// What a FlutterPilot checkout says about the versions in use: this CLI may
/// run from one, and then no version number tells old from new.
library;

import 'dart:io';

class Checkout {
  const Checkout(this.path);

  /// Any folder inside the checkout.
  final String path;

  Future<String?> _git(List<String> args) async {
    try {
      final result = await Process.run('git', ['-C', path, ...args]);
      return result.exitCode == 0 ? '${result.stdout}'.trim() : null;
    } on ProcessException {
      return null;
    }
  }

  /// The commit checked out, and whether a remote has it: pub can only take
  /// packages from there. Null when git can't say.
  Future<({String commit, bool pushed})?> head() async {
    final commit = await _git(['rev-parse', 'HEAD']);
    if (commit == null || commit.isEmpty) return null;
    final remotes = await _git(['branch', '-r', '--contains', commit]);
    return (commit: commit, pushed: remotes != null && remotes.isNotEmpty);
  }

  /// How many commits changed the app's packages after [commit]; null when
  /// [commit] is not behind this checkout (another branch, a newer one) or
  /// is not known to it.
  Future<int?> changesSince(String commit) async {
    if (await _git(['merge-base', '--is-ancestor', commit, 'HEAD']) == null) {
      return null;
    }
    final top = await _git(['rev-parse', '--show-toplevel']);
    if (top == null) return null;
    final count = await Checkout(top)._git([
      'rev-list',
      '--count',
      '$commit..HEAD',
      '--',
      'packages/fp_sdk/lib',
      'packages/plugins',
    ]);
    return int.tryParse(count ?? '');
  }
}
