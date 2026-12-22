import 'package:analyzer/dart/analysis/features.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/diagnostic/diagnostic.dart';
import 'package:pub_semver/pub_semver.dart';
import 'package:yaml/yaml.dart';

/// The package language version follows the SDK lower bound. For instance,
/// parsing a Dart 3.11 project using latest syntax rejects valid parameters.
FeatureSet? appLanguageFeatures(String manifest) {
  try {
    final doc = loadYaml(manifest);
    final sdk = doc['environment']?['sdk'];
    if (sdk is! String) return null;
    final range = VersionConstraint.parse(sdk);
    final version = range is VersionRange ? range.min : null;
    if (version == null) return null;
    return FeatureSet.fromEnableFlags2(
      sdkLanguageVersion: Version(version.major, version.minor, 0),
      flags: const [],
    );
  } on Object {
    // An incomplete manifest still allows checking with the default parser.
    return null;
  }
}

/// Only fixed messages, parser codes and validated relative paths leave here.
/// A parser's diagnostic text can contain arbitrary fragments of app source.
class ProposalRejected implements Exception {
  ProposalRejected(this.issues);
  final List<Map<String, dynamic>> issues;
  String get reason {
    final issue = issues.first;
    return 'Proposal rejected before writing at ${issue['location']}. ${issue['fix']}';
  }
}

typedef _Risk = ({String kind, String code, int offset, String fix});

/// Check the fully composed edit, never intermediate hunks. Compare occurrences
/// within this file so moving an existing issue down a line doesn't block work.
List<Map<String, dynamic>> checkDartChange(
  String path,
  String? before,
  String after, {
  List<Map<String, dynamic>>? reloadHints,
  FeatureSet? features,
}) {
  ParseStringResult parse(String text) => parseString(
    content: text,
    featureSet: features,
    throwIfDiagnostics: false,
  );
  final next = parse(after);
  ParseStringResult? original;
  if (before != null &&
      reloadHints != null &&
      reloadHints.length < 5 &&
      (after.contains('initState') ||
          before.contains('initState') ||
          after.contains('main'))) {
    original = parse(before);
    _reloadHints(path, original.unit, next, reloadHints);
  }
  final risks = _risks(next).iterator;
  if (!risks.moveNext()) return const [];
  final old = <String, int>{};
  if (before != null) {
    for (final risk in _risks(original ?? parse(before))) {
      old.update(risk.code, (n) => n + 1, ifAbsent: () => 1);
    }
  }
  final issues = <Map<String, dynamic>>[];
  do {
    final risk = risks.current;
    final count = old[risk.code] ?? 0;
    if (count > 0) {
      old[risk.code] = count - 1;
      continue;
    }
    final loc = next.lineInfo.getLocation(risk.offset.clamp(0, after.length));
    issues.add({
      'kind': risk.kind,
      'code': risk.code,
      'location': '$path:${loc.lineNumber}:${loc.columnNumber}',
      'fix': risk.fix,
    });
  } while (issues.length < 5 && risks.moveNext());
  return issues;
}

// A running State may have been created before this edit. Warn without
// forcing a restart, dismissing a dialog, or replaying a user's actions.
void _reloadHints(
  String path,
  CompilationUnit old,
  ParseStringResult next,
  List<Map<String, dynamic>> hints,
) {
  Map<String, ({AstNode owner, FunctionBody? body})> hooks(
    CompilationUnit unit,
  ) {
    final result = <String, ({AstNode owner, FunctionBody? body})>{};
    for (final d in unit.declarations) {
      if (d is FunctionDeclaration && d.name.lexeme == 'main') {
        result['main'] = (owner: d, body: d.functionExpression.body);
      } else if (d is ClassDeclaration &&
          d.extendsClause?.superclass.name.lexeme == 'State') {
        final init = d.body.members
            .whereType<MethodDeclaration>()
            .where((m) => m.name.lexeme == 'initState')
            .firstOrNull;
        result['state:${d.namePart.typeName.lexeme}'] = (
          owner: init ?? d,
          body: init?.body,
        );
      }
    }
    return result;
  }

  final prior = hooks(old);
  for (final entry in hooks(next.unit).entries) {
    final initial = prior[entry.key], current = entry.value;
    if (initial == null || initial.body?.toSource() == current.body?.toSource())
      continue;
    final loc = next.lineInfo.getLocation(current.owner.offset);
    final main = entry.key == 'main';
    final owner = current.owner;
    final declaration = owner is ClassDeclaration
        ? owner
        : owner.thisOrAncestorOfType<ClassDeclaration>();
    final args =
        declaration?.extendsClause?.superclass.typeArguments?.arguments;
    final widget = args?.length == 1 ? args!.first : null;
    hints.add({
      'hook': main ? 'main' : 'initState',
      if (!main && widget is NamedType) 'widgetType': widget.name.lexeme,
      'location': '$path:${loc.lineNumber}:${loc.columnNumber}',
      'hint': main
          ? 'Hot reload does not rerun main. Verify startup changes after a restart.'
          : 'Hot reload keeps mounted State. Reopen the screen safely to run initState, or use a build-time listener for live controls.',
    });
    if (hints.length >= 5) break;
  }
}

Iterable<_Risk> _risks(ParseStringResult parsed) sync* {
  var malformed = false;
  for (final error in parsed.errors) {
    if (error.severity != Severity.error) continue;
    malformed = true;
    final code = error.diagnosticCode.lowerCaseName;
    yield (
      kind: 'syntax',
      code: code,
      offset: error.offset,
      fix: 'Correct the Dart syntax ($code) in the proposed source.',
    );
  }
  if (malformed) return;
  final unit = parsed.unit;
  final imports = {
    for (final d in unit.directives.whereType<ImportDirective>())
      if (const {
        'package:flutter/material.dart',
        'package:flutter/widgets.dart',
        'package:flutter/cupertino.dart',
      }.contains(d.uri.stringValue))
        d.prefix?.name,
  };
  if (imports.isEmpty) return;
  final local = {
    for (final d in unit.declarations)
      if (d is ClassDeclaration)
        d.namePart.typeName.lexeme
      else if (d is FunctionDeclaration)
        d.name.lexeme,
  };
  final widgets = _Widgets(imports, local);
  final pending = <AstNode>[unit];
  while (pending.isNotEmpty) {
    final node = pending.removeLast();
    if (node is ArgumentList) {
      final risk = widgets.risk(node);
      if (risk != null) yield risk;
    }
    pending.addAll(node.childEntities.whereType<AstNode>().toList().reversed);
  }
}

typedef _Parent = ({String name, ArgumentList args, String slot});

/// Unresolved Dart parses a call without 'const' or 'new' as a method
/// invocation. Only follow known Flutter calls and literal containment edges.
/// A callback, helper method or custom wrapper ends the proof.
class _Widgets {
  _Widgets(this.imports, this.local);
  final Set<String?> imports;
  final Set<String> local;

  String? _name(ArgumentList args) {
    final invocation = args.parent;
    String? prefix;
    String name;
    if (invocation is InstanceCreationExpression) {
      final type = invocation.constructorName.type;
      prefix = type.importPrefix?.name.lexeme;
      name = type.name.lexeme;
    } else if (invocation is MethodInvocation && !invocation.isCascaded) {
      final target = invocation.target;
      name = invocation.methodName.name;
      if (target is SimpleIdentifier) {
        if (imports.contains(target.name)) {
          prefix = target.name;
        } else {
          name = target.name;
        }
      } else if (target is PrefixedIdentifier) {
        prefix = target.prefix.name;
        name = target.identifier.name;
      } else if (target != null) {
        return null;
      }
    } else {
      return null;
    }
    return imports.contains(prefix) && (prefix != null || !local.contains(name))
        ? name
        : null;
  }

  _Parent? _parent(ArgumentList args) {
    AstNode? edge = args.parent?.parent;
    while (edge is ParenthesizedExpression) {
      edge = edge.parent;
    }
    if (edge is ListLiteral) edge = edge.parent;
    if (edge is! NamedArgument) return null;
    final list = edge.parent;
    if (list is! ArgumentList) return null;
    final name = _name(list);
    return name == null
        ? null
        : (name: name, args: list, slot: edge.name.lexeme);
  }

  static Expression? _arg(ArgumentList args, String name) {
    for (final arg in args.arguments.whereType<NamedArgument>()) {
      if (arg.name.lexeme == name) return arg.argumentExpression;
    }
    return null;
  }

  _Risk? risk(ArgumentList args) {
    final name = _name(args);
    if (name == null) return null;
    final offset = args.parent!.offset;
    if (const {
      'LayoutBuilder',
      'ListView',
      'GridView',
      'CustomScrollView',
      'PageView',
    }.contains(name)) {
      return _intrinsic(args, name, offset);
    }
    if (name != 'Expanded' && name != 'Spacer') return null;
    final flex = _parent(args);
    if (flex == null ||
        flex.slot != 'children' ||
        !const {'Column', 'Row'}.contains(flex.name))
      return null;
    final scroll = _parent(flex.args);
    if (scroll == null ||
        !(scroll.name == 'SingleChildScrollView' && scroll.slot == 'child' ||
            scroll.name == 'ListView' && scroll.slot == 'children'))
      return null;
    if (scroll.name == 'ListView' &&
        const [
          'itemExtent',
          'itemExtentBuilder',
          'prototypeItem',
        ].any((key) => _arg(scroll.args, key) != null))
      return null;
    final axis = _arg(scroll.args, 'scrollDirection');
    if (axis != null && axis is! PrefixedIdentifier) return null;
    final direction = axis == null ? 'Axis.vertical' : axis.toSource();
    final vertical = flex.name == 'Column';
    if (direction != (vertical ? 'Axis.vertical' : 'Axis.horizontal'))
      return null;
    final dimension = vertical ? 'height' : 'width';
    return (
      kind: 'unboundedFlex',
      code: '${scroll.name}.${flex.name}.$name',
      offset: offset,
      fix:
          '$name cannot divide unbounded $dimension in a ${flex.name} inside ${scroll.name}. Remove the flex child or give the ${flex.name} a finite $dimension.',
    );
  }

  _Risk? _intrinsic(ArgumentList args, String name, int offset) {
    var width = false, height = false;
    for (var depth = 0; depth < 16; depth++) {
      final parent = _parent(args);
      if (parent == null) return null;
      final host = parent.name, slot = parent.slot;
      args = parent.args;
      if ((host == 'AlertDialog' &&
              const {'title', 'content', 'icon', 'actions'}.contains(slot)) ||
          (host == 'SimpleDialog' &&
              const {'title', 'children'}.contains(slot)) ||
          ((host == 'IntrinsicWidth' || host == 'IntrinsicHeight') &&
              slot == 'child')) {
        final vertical = host == 'IntrinsicHeight';
        if (vertical ? height : width) return null;
        if (_arg(args, 'constraints') != null) return null;
        final outer = _parent(args);
        if (outer != null &&
            outer.slot == 'child' &&
            (outer.name == 'ConstrainedBox' ||
                (outer.name == 'SizedBox' || outer.name == 'Container') &&
                    _arg(outer.args, vertical ? 'height' : 'width') != null))
          return null;
        final fix = name == 'LayoutBuilder'
            ? 'Move LayoutBuilder outside $host or supply tight dimensions between them.'
            : 'Wrap $name in a SizedBox with finite width and height.';
        return (
          kind: 'intrinsicSize',
          code: '$host.$name',
          offset: offset,
          fix:
              '$host requests intrinsic ${vertical ? 'height' : 'width'} from $name. $fix',
        );
      }
      if (slot == 'children' && (host == 'Column' || host == 'Row')) continue;
      if (slot != 'child') return null;
      if (host == 'SizedBox' || host == 'Container') {
        if (_arg(args, 'constraints') != null) return null;
        // Unknown expressions may already constrain this axis.
        bool sized(String key) {
          final value = _arg(args, key);
          return value != null && value is! NullLiteral;
        }

        width |= sized('width');
        height |= sized('height');
        if (width && height) return null;
        if (host == 'SizedBox' &&
            args.beginToken.previous?.lexeme != 'SizedBox')
          return null;
      } else if (!const {
        'Padding',
        'Center',
        'Align',
        'SingleChildScrollView',
        'Flexible',
        'Expanded',
        'SafeArea',
        'Semantics',
        'DecoratedBox',
      }.contains(host)) {
        return null;
      }
    }
    return null;
  }
}
