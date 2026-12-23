import 'package:analyzer/dart/analysis/features.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/diagnostic/diagnostic.dart';
import 'package:pub_semver/pub_semver.dart';
import 'package:yaml/yaml.dart';

part 'feature_layout.dart';
part 'style_literal.dart';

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
  List<Map<String, dynamic>>? layoutHints,
  Map<String, dynamic>? designSpec,
  int? viewportWidth,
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
  final predict = layoutHints != null;
  Iterable<_Risk> find(ParseStringResult tree) => _risks(
    tree,
    predict: predict,
    designSpec: designSpec,
    viewportWidth: viewportWidth,
  );
  // A changed numeric budget or token deserves fresh advice even when
  // the number of hints is unchanged. Keep literal app strings out of keys.
  String identity(_Risk r) =>
      _hints.contains(r.kind) ? '${r.kind}/${r.code}/${r.fix}' : r.code;
  final risks = find(next).iterator;
  if (!risks.moveNext()) return const [];
  final old = <String, int>{};
  if (before != null) {
    for (final risk in find(original ?? parse(before))) {
      old.update(identity(risk), (n) => n + 1, ifAbsent: () => 1);
    }
  }
  final issues = <Map<String, dynamic>>[];
  do {
    final risk = risks.current;
    final key = identity(risk);
    final count = old[key] ?? 0;
    if (count > 0) {
      old[key] = count - 1;
      continue;
    }
    final loc = next.lineInfo.getLocation(risk.offset.clamp(0, after.length));
    final item = <String, dynamic>{
      'kind': risk.kind,
      'code': risk.code,
      'location': '$path:${loc.lineNumber}:${loc.columnNumber}',
      'fix': risk.fix,
    };
    if (_hints.contains(risk.kind)) {
      if (layoutHints != null) _addHint(layoutHints, item);
    } else {
      issues.add(item);
    }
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

/// Existing layout candidates for the first edit. Keep these advisory even
/// when the same pattern would block a newly introduced regression.
Map<String, dynamic> inspectFeatureSource(
  String path,
  String source, {
  int? width,
  int? availableHeight,
  Map<String, dynamic>? designSpec,
  FeatureSet? features,
}) {
  final tree = parseString(
    content: source,
    featureSet: features,
    throwIfDiagnostics: false,
  );
  if (tree.errors.any((e) => e.severity == Severity.error)) {
    return {'unavailable': 'Focus file has syntax errors.'};
  }
  final widgets = _flutterWidgets(tree.unit, includeMaterialUi: true);
  if (widgets == null) return {};
  final layout = _Layout(widgets, designSpec, width, availableHeight);
  final kinds = <String>{};
  final seen = <String>{};
  final issues = <Map<String, dynamic>>[];
  final actions = <Map<String, dynamic>>[];
  final pending = <AstNode>[tree.unit];
  while (pending.isNotEmpty) {
    final node = pending.removeLast();
    pending.addAll(node.childEntities.whereType<AstNode>().toList().reversed);
    if (node is! ArgumentList) continue;
    final name = widgets._name(node);
    if (name == null) continue;
    final kind = switch (name) {
      'Dialog' ||
      'AlertDialog' ||
      'SimpleDialog' ||
      'CupertinoAlertDialog' => 'dialog',
      'SliverGrid' || 'GridView' => 'grid',
      'ListView' || 'SliverList' || 'ReorderableListView' => 'list',
      'TextField' || 'TextFormField' || 'CupertinoTextField' => 'form',
      'FutureBuilder' || 'StreamBuilder' || 'RefreshIndicator' => 'async',
      'Navigator' || 'NavigationBar' || 'BottomNavigationBar' => 'navigation',
      _ => null,
    };
    if (kind != null) kinds.add(kind);
    final risk = widgets.risk(node, name);
    final action = layout.actionHint(node, name);
    final hintOnly =
        name == 'InputDecoration' &&
        _Widgets._arg(node, 'hintText') != null &&
        _Widgets._arg(node, 'label') == null &&
        _Widgets._arg(node, 'labelText') == null;
    for (final item in [
      if (hintOnly)
        _Layout._hint(
          node,
          'fieldLabel',
          'InputDecoration.hintText',
          'Hint without a persistent label. Check surrounding Semantics before adding a localized label.',
        ),
      if (risk != null) risk,
      if (action != null) action,
      ...layout.hints(node, name),
    ]) {
      final bucket = item == action ? actions : issues;
      if (item.code == 'action.iconPadding' && seen.contains(item.code)) {
        final prior = actions.firstWhere((hint) => hint['code'] == item.code);
        final lines = (prior['alsoAtLines'] ??= <int>[]) as List<int>;
        if (lines.length < 3)
          lines.add(tree.lineInfo.getLocation(item.offset).lineNumber);
        continue;
      }
      if (bucket.length >= 3 || !seen.add(item.code)) continue;
      final loc = tree.lineInfo.getLocation(item.offset);
      bucket.add({
        'kind': item.kind,
        'code': item.code,
        'location': '$path:${loc.lineNumber}:${loc.columnNumber}',
        'fix': item.fix,
      });
    }
  }
  return {
    if (kinds.isNotEmpty) 'surfaces': kinds.toList(),
    if (issues.isNotEmpty) 'predictions': issues,
    if (actions.isNotEmpty) 'actions': actions,
  };
}

Iterable<_Risk> _risks(
  ParseStringResult parsed, {
  required bool predict,
  int? viewportWidth,
  Map<String, dynamic>? designSpec,
}) sync* {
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
  final widgets = _flutterWidgets(unit);
  if (widgets == null) return;
  final layout = _Layout(widgets, designSpec, viewportWidth);
  final pending = <AstNode>[unit];
  while (pending.isNotEmpty) {
    final node = pending.removeLast();
    if (node is ArgumentList) {
      final name = widgets._name(node);
      if (name != null) {
        final risk = widgets.risk(node, name);
        if (risk != null) yield risk;
        if (predict) yield* layout.hints(node, name);
      }
    }
    pending.addAll(node.childEntities.whereType<AstNode>().toList().reversed);
  }
}

_Widgets? _flutterWidgets(
  CompilationUnit unit, {
  bool includeMaterialUi = false,
}) {
  final imports = [
    for (final d in unit.directives.whereType<ImportDirective>())
      if (const {
            'package:flutter/material.dart',
            'package:flutter/widgets.dart',
            'package:flutter/cupertino.dart',
          }.contains(d.uri.stringValue) ||
          (includeMaterialUi &&
              d.uri.stringValue == 'package:material_ui/material_ui.dart'))
        d,
  ];
  if (imports.isEmpty) return null;
  final local = {
    for (final d in unit.declarations)
      if (d is ClassDeclaration)
        d.namePart.typeName.lexeme
      else if (d is FunctionDeclaration)
        d.name.lexeme
      else if (d is GenericTypeAlias)
        d.name.lexeme,
  };
  return _Widgets(imports, local, {
    for (final d in unit.directives.whereType<ImportDirective>())
      if (d.prefix != null) d.prefix!.name,
  });
}

typedef _Parent = ({String name, ArgumentList args, String slot});

/// Unresolved Dart parses a call without 'const' or 'new' as a method
/// invocation. Only follow known Flutter calls and literal containment edges.
/// A callback, helper method or custom wrapper ends the proof.
class _Widgets {
  _Widgets(this.libraries, this.local, this.prefixes)
    : imports = {for (final d in libraries) d.prefix?.name};
  final List<ImportDirective> libraries;
  late final bool _filtered = libraries.any((d) => d.combinators.isNotEmpty);
  final Set<String?> imports;
  final Set<String> local;
  final Set<String> prefixes;

  String? _name(ArgumentList args) {
    final invocation = args.parent;
    String? prefix;
    String name;
    if (invocation is InstanceCreationExpression) {
      final type = invocation.constructorName.type;
      prefix = type.importPrefix?.name.lexeme;
      name = type.name.lexeme;
      // With no resolution, Dart may parse const EdgeInsets.all as an
      // import prefix and type. An actual import prefix takes precedence.
      if (prefix != null &&
          !prefixes.contains(prefix) &&
          invocation.constructorName.name == null) {
        name = prefix;
        prefix = null;
      }
    } else if (invocation is MethodInvocation && !invocation.isCascaded) {
      final target = invocation.target;
      name = invocation.methodName.name;
      if (target is SimpleIdentifier) {
        if (prefixes.contains(target.name)) {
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
    if (!imports.contains(prefix) || (prefix == null && local.contains(name)))
      return null;
    if (!_filtered) return name;
    for (final d in libraries) {
      if (prefix != d.prefix?.name) continue;
      if (d.combinators.every(
        (c) => switch (c) {
          ShowCombinator() => c.shownNames.any((n) => n.name == name),
          HideCombinator() => c.hiddenNames.every((n) => n.name != name),
        },
      ))
        return name;
    }
    return null;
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

  _Risk? risk(ArgumentList args, String name) {
    final offset = args.parent!.offset;
    if (const {
      'LayoutBuilder',
      'ListView',
      'GridView',
      'CustomScrollView',
      'PageView',
    }.contains(name)) {
      return _intrinsic(args, name, offset) ??
          (name == 'LayoutBuilder'
              ? null
              : _unboundedViewport(args, name, offset));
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

  // Non-flex children get an unbounded main axis. A regular viewport
  // needs finite bounds on both axes. shrinkWrap only relaxes its own axis.
  _Risk? _unboundedViewport(ArgumentList args, String name, int offset) {
    final parent = _parent(args);
    if (parent == null ||
        parent.slot != 'children' ||
        !const {'Column', 'Row'}.contains(parent.name))
      return null;
    final width = parent.name == 'Row';
    final shrink = _arg(args, 'shrinkWrap');
    if (name != 'PageView' &&
        shrink != null &&
        !(shrink is BooleanLiteral && !shrink.value)) {
      final direction =
          _arg(args, 'scrollDirection')?.toSource() ?? 'Axis.vertical';
      if (direction != (width ? 'Axis.vertical' : 'Axis.horizontal'))
        return null;
    }
    final extent = width ? 'width' : 'height';
    return (
      kind: 'unboundedViewport',
      code: '${parent.name}.$name',
      offset: offset,
      fix:
          '${parent.name} gives a non-flex $name unbounded $extent. Give it a finite $extent or use Expanded if the ${parent.name} has bounded $extent.',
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
