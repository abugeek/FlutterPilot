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

  /// Fingerprint Dart file names, sizes and modification times across the
  /// app and its local packages without starting a server or reading sources.
  String lastEdit() {
    final files = <String>[];
    for (final root in [project, ..._localPackages()]) {
      final lib = Directory(p.join(root, 'lib'));
      if (!lib.existsSync()) continue;
      try {
        for (final f in lib.listSync(recursive: true, followLinks: false)) {
          if (f is! File || !f.path.endsWith('.dart')) continue;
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
