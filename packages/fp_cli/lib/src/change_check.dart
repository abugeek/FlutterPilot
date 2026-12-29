import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// What `fp check` remembers of a project between runs: the edits it has
/// checked, so a turn without new ones costs a folder scan and no more.
class ChangeCheck {
  ChangeCheck(this.project);

  final String project;

  /// Times in a row the hook may send an agent back to work.
  static const maxBlocks = 3;

  File get _stamp =>
      File(p.join(project, '.dart_tool', 'flutterpilot_check.json'));

  Map<String, dynamic> _read() {
    try {
      return jsonDecode(_stamp.readAsStringSync()) as Map<String, dynamic>;
    } catch (_) {
      return const {};
    }
  }

  /// Fingerprint names, sizes and modification times of the Dart files of the
  /// app and its local packages, its flows and scenarios, without starting a server or reading sources.
  String lastEdit() {
    final files = <String>[];
    // Flows and their mocks decide the verdict as much as the code does: an
    // agent that edits only those after a failure must be checked again.
    for (final (folder, type) in [
      for (final root in [project, ..._localPackages()])
        (p.join(root, 'lib'), '.dart'),
      (p.join(project, 'flutterpilot', 'flows'), '.json'),
      (p.join(project, 'flutterpilot', 'scenarios'), '.json'),
    ]) {
      final dir = Directory(folder);
      if (!dir.existsSync()) continue;
      try {
        for (final f in dir.listSync(recursive: true, followLinks: false)) {
          if (!f.path.endsWith(type)) continue;
          if (f is Link && type == '.json') files.add('link:${f.path}');
          if (f is! File) continue;
          final stat = f.statSync();
          files.add(
            '${f.path}:${stat.modified.microsecondsSinceEpoch}:${stat.size}',
          );
        }
      } on FileSystemException {
        // A file deleted during the scan: what was read still counts.
      }
    }
    // The newest mtime alone misses deletions and checkouts of older files.
    return sha256.convert(utf8.encode(jsonEncode(files..sort()))).toString();
  }

  /// pub writes a path relative to the app for folder packages, and a
  /// `file:` one into its cache for the rest.
  List<String> _localPackages() {
    try {
      final config = File(p.join(project, '.dart_tool', 'package_config.json'));
      final packages =
          (jsonDecode(config.readAsStringSync()) as Map)['packages'] as List;
      return [
        for (final package in packages.whereType<Map>())
          if ('${package['rootUri']}'.startsWith('../') &&
              package['rootUri'] != '../')
            p.normalize(
              config.uri.resolve('${package['rootUri']}').toFilePath(),
            ),
      ];
    } catch (_) {
      return const [];
    }
  }

  /// Whether [edit] is not what the last run checked.
  bool isNew(String edit) => edit != _read()['checked'];

  int get blocks => _read()['blocks'] as int? ?? 0;

  void done(String edit, {int blocks = 0}) {
    _stamp.parent.createSync(recursive: true);
    _stamp.writeAsStringSync(jsonEncode({'checked': edit, 'blocks': blocks}));
  }

  /// The [settings] of Claude Code (`.claude/settings.local.json`) with
  /// `fp check` run by [hook] when it is about to finish, replacing one from
  /// before; with null, without it.
  static Map<String, dynamic> withStopHook(
    Map<String, dynamic> settings,
    Map<String, dynamic>? hook,
  ) {
    bool ours(Object? h) =>
        h is Map &&
        [
          h['command'],
          ...?(h['args'] as List?),
        ].join(' ').contains('check --hook');
    final hooks = {...?(settings['hooks'] as Map<String, dynamic>?)};
    final stop = [
      for (final group in (hooks['Stop'] as List? ?? const []))
        if (group is Map && group['hooks'] is List)
          if ((group['hooks'] as List).any(ours)) ...[
            if ((group['hooks'] as List).any((h) => !ours(h)))
              {
                ...group,
                'hooks': [
                  for (final h in group['hooks'] as List)
                    if (!ours(h)) h,
                ],
              },
          ] else
            group
        else
          group,
      if (hook != null)
        {
          'hooks': [hook],
        },
    ];
    if (stop.isEmpty) {
      hooks.remove('Stop');
    } else {
      hooks['Stop'] = stop;
    }
    return {
      for (final e in settings.entries)
        if (e.key != 'hooks') e.key: e.value,
      if (hooks.isNotEmpty) 'hooks': hooks,
    };
  }
}
