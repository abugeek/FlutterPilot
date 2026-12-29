import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:vm_service/vm_service.dart';

import 'guard_inputs.dart';

String _digest(Object value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

/// Everything except the implementations of explicitly typed ordinary
/// functions and methods. Keep constructors, initializers, defaults, fields,
/// directives and even the gaps between declarations byte-for-byte. A new
/// override can change dispatch in a file which had no hits at all.
class _Bodies {
  _Bodies(this.source);
  final String source;
  final spans = <(int, int)>[];

  String digest(List<int> omit) {
    final parts = <String>[];
    var start = 0;
    for (final i in omit) {
      final (from, end) = spans[i];
      parts.add(source.substring(start, from));
      start = end;
    }
    return _digest([...parts, source.substring(start)]);
  }
}

_Bodies? _parse(String name, String source) {
  if (RegExp(
        r'theme|rout|navigator|generated|\.[^.\/]+\.dart$',
        caseSensitive: false,
      ).hasMatch(name) ||
      RegExp(
        r'GENERATED CODE|DO NOT MODIFY|\b(ThemeData|MaterialApp|CupertinoApp|GoRoute|RouterConfig|pragma)\b',
      ).hasMatch(source)) {
    return null;
  }
  final parsed = parseString(content: source, throwIfDiagnostics: false);
  if (parsed.errors.isNotEmpty) return null;
  final bodies = _Bodies(source);
  void omit(FunctionBody body) {
    if (body is BlockFunctionBody) {
      bodies.spans.add((body.block.offset, body.block.end));
    }
    if (body is ExpressionFunctionBody) {
      bodies.spans.add((body.expression.offset, body.expression.end));
    }
  }

  for (final declaration in parsed.unit.declarations) {
    if (declaration is FunctionDeclaration &&
        declaration.returnType != null &&
        declaration.name.lexeme != 'main') {
      omit(declaration.functionExpression.body);
    } else if (declaration is ClassDeclaration &&
        declaration.mixinKeyword == null &&
        declaration.withClause == null) {
      for (final method
          in declaration.body.members.whereType<MethodDeclaration>()) {
        if (method.returnType != null) omit(method.body);
      }
    }
  }
  return bodies.spans.isEmpty ? null : bodies;
}

/// Positive evidence only. A missing script, range or isolate is never
/// evidence of non-execution. Even compiled ranges without hits count as used.
class FlowCoverage {
  final hits = <String>{};
  final _isolates = <Map<String, List<SourceReportRange>>>[];

  void include(SourceReport report, String prefix) {
    final byFile = <String, List<SourceReportRange>>{};
    if (report.ranges?.isNotEmpty != true) {
      throw const FormatException('Missing source ranges');
    }
    _isolates.add(byFile);
    for (final range in report.ranges!) {
      final uri = report.scripts![range.scriptIndex!].uri!;
      if (!uri.startsWith(prefix) || range.error != null) {
        throw const FormatException('Unexpected source report');
      }
      final file = 'lib/${uri.substring(prefix.length)}';
      if (range.coverage?.hits?.isNotEmpty == true) hits.add(file);
      (byFile[file] ??= []).add(range);
    }
  }

  bool _unused(String file, int start, int end) {
    for (final isolate in _isolates) {
      var covered = false;
      for (final range in isolate[file] ?? const <SourceReportRange>[]) {
        final from = range.startPos!, to = range.endPos!;
        if (range.compiled != false ||
            range.coverage?.hits?.isNotEmpty == true) {
          if (from < 0 || (from < end && to >= start)) return false;
        } else if (from >= 0 && from <= start && to >= end - 1) {
          covered = true;
        }
      }
      if (!covered) return false;
    }
    return _isolates.isNotEmpty;
  }
}

/// Each pass depends on the build inputs, the declarations of every app
/// library and every body except those proven uncompiled on all isolates.
/// Keep these dependencies separate from the priority hints.
class FlowImpact {
  FlowImpact(this.inputs) {
    try {
      final envelope = jsonDecode(_file.readAsStringSync()) as Map;
      final data = envelope['data'] as Map;
      if (!inputs.cacheable || envelope['digest'] != _digest(data)) return;
      final prior = (data['dart'] as Map).cast<String, String>();
      changed.addAll(inputs.since(prior).map(relative));
      for (final entry in (data['hits'] as Map).entries) {
        hits[entry.key] = (entry.value as List).cast<String>().toSet();
      }
      if (data['build'] != build || data['fixtures'] != fixtures) return;
      for (final entry in (data['passes'] as Map).entries) {
        final pass = (entry.value as Map).cast<String, dynamic>();
        if (changed.every((file) {
          final proof = pass[file];
          if (proof is! Map) return false;
          final bodies = _bodies(file);
          return bodies != null &&
              bodies.digest((proof['omit'] as List).cast<int>()) ==
                  proof['digest'];
        })) {
          _passed[entry.key] = pass;
        }
      }
    } catch (_) {
      _passed.clear();
    }
  }

  final GuardInputs inputs;
  final changed = <String>{};
  final hits = <String, Set<String>>{};
  final _passed = <String, Map<String, dynamic>>{};
  final _parsed = <String, _Bodies?>{};

  late final build = _digest([Platform.version, SplayTreeMap.of(inputs.files)]);
  late final fixtures = _digest(SplayTreeMap.of(inputs.scenarios));
  late final _file = File(
    '${inputs.root.path}/.dart_tool/flutterpilot/impact.json',
  );

  String relative(String file) =>
      p.split(p.relative(file, from: inputs.root.path)).join('/');

  _Bodies? _bodies(String file) => _parsed.putIfAbsent(file, () {
    if (!file.startsWith('lib/')) return null;
    final path = p.joinAll([inputs.root.path, ...p.url.split(file)]);
    if (!inputs.dart.containsKey(path)) return null;
    final source = File(path).readAsStringSync();
    if (base64Encode(sha256.convert(utf8.encode(source)).bytes) !=
        inputs.dart[path]) {
      return null;
    }
    return _parse(file, source);
  });

  bool unaffected(String name) => _passed.containsKey(name);

  /// Revoke previous verdicts before starting a replay. A killed guard
  /// cannot publish the failures it has seen at the end of the batch.
  void begin(Iterable<String> names) {
    var revoked = false;
    for (final name in names) {
      if (_passed.remove(name) != null) revoked = true;
    }
    if (revoked) save();
  }

  void record(String name, FlowCoverage? coverage) {
    _passed.remove(name);
    if (coverage == null || coverage.hits.isEmpty) return;
    hits[name] = coverage.hits;
    final pass = <String, dynamic>{};
    for (final file in coverage._isolates.first.keys) {
      final bodies = _bodies(file);
      if (bodies == null) continue;
      final omit = [
        for (final (i, (start, end)) in bodies.spans.indexed)
          if (coverage._unused(file, start, end)) i,
      ];
      if (omit.isNotEmpty) {
        pass[file] = {'omit': omit, 'digest': bodies.digest(omit)};
      }
    }
    _passed[name] = pass;
  }

  // Keep one reference kernel. The assets, SDK, command and resolution
  // must still match. A failure or a partial batch must not overwrite it.
  late final _base = File('${_file.parent.path}/impact.base.json');
  late final _kernel = File('${_file.parent.path}/impact.base.dill');

  void rememberBuild(File kernel) {
    if (!inputs.cacheable) return;
    final temp = kernel.copySync('${_kernel.path}.$pid.tmp');
    final data = {
      'build': build,
      'dart': inputs.dart,
      'kernel': guardDigest(temp),
    };
    temp.renameSync(_kernel.path);
    File(
      '${_base.path}.$pid.tmp',
    ).writeAsStringSync(jsonEncode({'data': data, 'digest': _digest(data)}));
    File('${_base.path}.$pid.tmp').renameSync(_base.path);
  }

  /// Copy, then check the copy. Never execute a path read from metadata.
  File? reference(Directory snapshot) {
    if (!inputs.cacheable) return null;
    try {
      final envelope = jsonDecode(_base.readAsStringSync()) as Map;
      final data = envelope['data'] as Map;
      if (envelope['digest'] != _digest(data)) return null;
      final files = inputs.since((data['dart'] as Map).cast<String, String>());
      changed
        ..clear()
        ..addAll(files.map(relative));
      if (files.isEmpty || data['build'] != build) return null;
      final copy = _kernel.copySync('${snapshot.path}/reference.dill');
      if (guardDigest(copy) == data['kernel']) return copy;
    } catch (_) {
      // No comparable build. Current findings are still observations.
    }
    return null;
  }

  void save() {
    if (!inputs.cacheable) return;
    final data = {
      'build': build,
      'fixtures': fixtures,
      'dart': inputs.dart,
      'passes': _passed,
      'hits': hits.map((name, files) => MapEntry(name, files.toList())),
    };
    final temp = File('${_file.path}.$pid.tmp');
    temp.writeAsStringSync(jsonEncode({'digest': _digest(data), 'data': data}));
    temp.renameSync(_file.path);
  }
}
