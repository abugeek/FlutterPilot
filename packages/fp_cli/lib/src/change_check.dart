import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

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

  /// Content matters even on a checkout that restores old timestamps.
  String lastEdit() {
    final files = <String, String>{};
    final assetFolders = <String>{};
    void add(File file) {
      if (file.existsSync()) {
        files[file.path] =
            '${file.lastModifiedSync().microsecondsSinceEpoch}:${sha256.convert(file.readAsBytesSync())}';
      }
    }

    void scan(String folder, [String suffix = '']) {
      final dir = Directory(folder);
      if (!dir.existsSync()) return;
      for (final f in dir.listSync(recursive: true, followLinks: false)) {
        if (f is Link) {
          // No reliable stamp for a linked tree. Ask the guard.
          files[f.path] = DateTime.now().microsecondsSinceEpoch.toString();
        } else if (f is File && f.path.endsWith(suffix)) {
          add(f);
        }
      }
    }

    try {
      final config = _packageConfig();
      add(config);
      add(File(p.join(project, '.dart_tool', 'package_graph.json')));
      add(File(p.join(project, '.flutter-plugins-dependencies')));
      for (final root in [project, ..._localPackages(config)]) {
        scan(p.join(root, 'lib'), '.dart');
        final spec = File(p.join(root, 'pubspec.yaml'));
        add(spec);
        add(File(p.join(root, 'pubspec.lock')));
        if (!spec.existsSync()) continue;
        final flutter = loadYaml(spec.readAsStringSync())?['flutter'];
        if (flutter is! Map) continue;
        for (final asset in [
          ...?flutter['assets'] as List?,
          ...?flutter['shaders'] as List?,
          for (final family in flutter['fonts'] as List? ?? [])
            ...family['fonts'] as List,
        ]) {
          final name = asset is Map ? asset['path'] ?? asset['asset'] : asset;
          if (name is! String) throw const FormatException('Unknown asset');
          final path = p.join(root, name);
          if (Directory(path).existsSync()) {
            scan(path);
          } else {
            final file = File(path);
            add(file);
            // A single image entry implicitly includes resolution variants.
            if (assetFolders.add(file.parent.path) &&
                file.parent.existsSync()) {
              for (final entry in file.parent.listSync(followLinks: false)) {
                if (RegExp(r'\d+(\.\d*)?x$').hasMatch(p.basename(entry.path))) {
                  scan(entry.path);
                }
              }
            }
          }
        }
      }
      for (final name in ['flows', 'scenarios']) {
        scan(p.join(project, 'flutterpilot', name), '.json');
      }
      final launch = File(p.join(project, 'flutterpilot', 'launch.json'));
      if (launch.existsSync()) {
        add(launch);
        // A target such as test/dev.dart can import siblings and parts.
        // Cover both -t path and --target=path outside the usual lib scan.
        try {
          if (jsonDecode(launch.readAsStringSync()) case {
            'command': final List args,
          }) {
            for (final arg in args.whereType<String>()) {
              if (!arg.endsWith('.dart')) continue;
              final path = p.normalize(
                p.join(project, arg.replaceFirst(RegExp(r'^--target='), '')),
              );
              if (!p.isWithin(project, path)) continue;
              final parts = p.split(p.relative(path, from: project));
              if (parts.first == 'lib') continue;
              if (parts.length == 1) {
                if (File(path).existsSync()) add(File(path));
              } else {
                scan(p.join(project, parts.first), '.dart');
              }
            }
          }
        } on FormatException {
          // The launch itself reports a malformed command.
        }
      }
    } catch (_) {
      // A concurrent deletion or malformed input is not a clean turn.
      return 'unknown-${DateTime.now().microsecondsSinceEpoch}';
    }
    return sha256
        .convert(
          utf8.encode(
            jsonEncode([
              for (final k in files.keys.toList()..sort()) [k, files[k]],
            ]),
          ),
        )
        .toString();
  }

  File _packageConfig() {
    for (var dir = Directory(project).absolute; ; dir = dir.parent) {
      final config = File(
        p.join(dir.path, '.dart_tool', 'package_config.json'),
      );
      if (config.existsSync() || dir.path == dir.parent.path) return config;
    }
  }

  Iterable<String> _localPackages(File config) sync* {
    if (!config.existsSync()) return;
    final data = jsonDecode(config.readAsStringSync()) as Map;
    final external = [
      for (final key in ['pubCache', 'flutterRoot'])
        if (data[key] case final String uri)
          Directory.fromUri(Uri.parse(uri)).path,
    ];
    for (final package in data['packages'] as List) {
      final uri = package['rootUri'] as String;
      if (external.isEmpty && !uri.startsWith('../')) continue;
      final path = p.normalize(config.uri.resolve(uri).toFilePath());
      if (!p.equals(project, path) &&
          !external.any((e) => p.isWithin(e, path))) {
        yield path;
      }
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
