/// The edits `init` makes to an app's `main.dart`. They work on the syntax
/// tree, not on text: an app that keeps the binding in a variable, or has
/// `MaterialApp` in a comment, must come out compiling.
library;

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

typedef _Edit = ({int offset, int end, String text});

String _apply(String source, List<_Edit> edits) {
  final ordered = [...edits]..sort((a, b) => b.offset.compareTo(a.offset));
  for (final e in ordered) {
    source = source.replaceRange(e.offset, e.end, e.text);
  }
  return source;
}

/// A call or constructor of [name], however it parses without types.
class _Call {
  _Call(this.node, this.name, this.arguments);
  final Expression node;
  final String name;
  final ArgumentList arguments;

  NamedArgument? named(String label) => arguments.arguments
      .whereType<NamedArgument>()
      .where((a) => a.name.lexeme == label)
      .firstOrNull;

  /// Its own `const`, if written.
  int? get constOffset => switch (node) {
    InstanceCreationExpression(:final keyword?)
        when keyword.lexeme == 'const' =>
      keyword.offset,
    _ => null,
  };

  /// Inside a `const` expression: it can take no observer.
  bool get inConst {
    for (AstNode? n = node.parent; n != null; n = n.parent) {
      if (n is InstanceCreationExpression && n.keyword?.lexeme == 'const' ||
          n is TypedLiteral && n.constKeyword != null ||
          n is VariableDeclarationList && n.isConst) {
        return true;
      }
    }
    return false;
  }
}

class _Calls extends RecursiveAstVisitor<void> {
  final all = <_Call>[];

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final target = node.target;
    all.add(
      _Call(
        node,
        '${target == null ? '' : '$target.'}${node.methodName.name}',
        node.argumentList,
      ),
    );
    super.visitMethodInvocation(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    all.add(_Call(node, '${node.constructorName}', node.argumentList));
    super.visitInstanceCreationExpression(node);
  }
}

CompilationUnit _parse(String source) =>
    parseString(content: source, throwIfDiagnostics: false).unit;

List<_Call> _callsIn(AstNode node) {
  final visitor = _Calls();
  node.accept(visitor);
  return visitor.all;
}

String _indentAt(String source, int offset) {
  final line = source.lastIndexOf('\n', offset == 0 ? 0 : offset - 1) + 1;
  return RegExp(r'[ \t]*').matchAsPrefix(source, line)![0]!;
}

const _initialize = 'FlutterPilot.initialize();';
const _binding = 'WidgetsFlutterBinding.ensureInitialized';

/// [content] with `FlutterPilot.initialize()` first in `main()`; the same
/// when it is called already, null when there is no `main()` to add it to.
///
/// FlutterPilot goes before the app's own binding call: the binding it
/// creates (debug and profile builds) is what lets mock_platform_channel
/// answer plugin calls.
String? withInitialize(String content) {
  if (content.contains('FlutterPilot.initialize')) return content;
  final unit = _parse(content);
  final main = unit.declarations
      .whereType<FunctionDeclaration>()
      .where((f) => f.name.lexeme == 'main')
      .firstOrNull;
  if (main == null) return null;
  final body = main.functionExpression.body;
  final binding = _callsIn(body).where((c) => c.name == _binding).firstOrNull;
  if (binding != null) {
    final statement = binding.node.thisOrAncestorOfType<Statement>();
    if (statement != null) {
      final indent = _indentAt(content, statement.offset);
      return _apply(content, [
        (
          offset: statement.offset,
          end: statement.offset,
          text: '$_initialize\n${indent.isEmpty ? '  ' : indent}',
        ),
      ]);
    }
  }
  const lines = '\n  $_initialize\n  $_binding();';
  switch (body) {
    case BlockFunctionBody(:final block):
      final at = block.leftBracket.end;
      return _apply(content, [(offset: at, end: at, text: lines)]);
    case ExpressionFunctionBody(:final functionDefinition, :final expression):
      final call = content.substring(expression.offset, expression.end);
      return _apply(content, [
        (
          offset: functionDefinition.offset,
          end: body.end,
          text: '{$lines\n  $call;\n}',
        ),
      ]);
    default:
      return null;
  }
}

/// [content] with `NavigationTracker()` among the observers of its first
/// `MaterialApp`/`CupertinoApp` (not `.router`, which takes none).
String withNavigationTracker(String content) {
  if (content.contains('NavigationTracker')) return content;
  for (final app in _callsIn(_parse(content))) {
    if (app.name != 'MaterialApp' && app.name != 'CupertinoApp') continue;
    if (app.inConst) continue;
    final edits = <_Edit>[
      if (app.constOffset case final at?)
        (offset: at, end: app.node.offset + 'const '.length, text: ''),
    ];
    switch (app.named('navigatorObservers')?.argumentExpression) {
      case null:
        final at = app.arguments.leftParenthesis.end;
        edits.add((
          offset: at,
          end: at,
          text: '\n      navigatorObservers: [NavigationTracker()],',
        ));
      case final ListLiteral list:
        final at = list.leftBracket.end;
        edits.add((offset: at, end: at, text: 'NavigationTracker(), '));
        if (list.constKeyword case final keyword?) {
          edits.add((
            offset: keyword.offset,
            end: list.leftBracket.offset,
            text: '',
          ));
        }
      default:
        continue; // a variable: the app's own list, left to its owner
    }
    return _apply(content, edits);
  }
  return content;
}

/// [content] with each of [imports] it lacks, before its first import.
String withImports(String content, Iterable<String> imports) {
  final missing = [
    for (final uri in imports)
      if (!content.contains("'$uri'") && !content.contains('"$uri"'))
        "import '$uri';\n",
  ].join();
  if (missing.isEmpty) return content;
  final directives = _parse(content).directives;
  final first = directives.whereType<ImportDirective>().firstOrNull;
  if (first != null) {
    // Above its comment, if it has one.
    final at = first.firstTokenAfterCommentAndMetadata.offset;
    return _apply(content, [(offset: at, end: at, text: missing)]);
  }
  final library = directives.whereType<LibraryDirective>().firstOrNull;
  return library == null
      ? '$missing\n$content'
      : _apply(content, [
          (offset: library.end, end: library.end, text: '\n\n$missing'),
        ]);
}

/// Wires the [plugins] that need nothing but a line in [main]: the ones whose
/// setup takes an object of the app's (a database, a router) are left to it.
///
/// [sources] is all of the app's code: a plugin used anywhere in it is wired
/// already. [blocPackage] is the package the app has `Bloc` from.
({String main, List<String> wired}) wirePlugins(
  String main, {
  required Set<String> plugins,
  required String sources,
  String blocPackage = 'flutter_bloc',
}) {
  final wired = <String>[];
  final statements = <String>[];
  final imports = <String>[];
  void use(String plugin) {
    wired.add(plugin);
    imports.add('package:$plugin/$plugin.dart');
  }

  if (plugins.contains('fp_riverpod') &&
      !sources.contains('RiverpodPilotObserver')) {
    final scope = _callsIn(
      _parse(main),
    ).where((c) => c.name == 'ProviderScope').firstOrNull;
    if (scope != null && !scope.inConst && scope.named('observers') == null) {
      final open = scope.arguments.leftParenthesis.end;
      final edits = <_Edit>[
        (
          offset: open,
          end: open,
          text:
              'observers: [RiverpodPilotObserver()]'
              '${scope.arguments.arguments.isEmpty ? '' : ', '}',
        ),
      ];
      if (scope.constOffset case final at?) {
        edits.add((offset: at, end: at + 'const '.length, text: ''));
        // Its child was constant through it: keep it so.
        final child = scope.named('child')?.argumentExpression;
        if (child is MethodInvocation ||
            child is InstanceCreationExpression && child.keyword == null) {
          edits.add((offset: child!.offset, end: child.offset, text: 'const '));
        }
      }
      main = _apply(main, edits);
      use('fp_riverpod');
    }
  }
  if (plugins.contains('fp_bloc') &&
      !sources.contains('BlocPilotObserver') &&
      !sources.contains('Bloc.observer')) {
    statements.add('Bloc.observer = BlocPilotObserver();');
    use('fp_bloc');
    imports.add('package:$blocPackage/$blocPackage.dart');
  }
  if (plugins.contains('fp_dio') && !sources.contains('DioPilotInterceptor')) {
    statements.add('DioPilotInterceptor.register();');
    use('fp_dio');
  }
  if (plugins.contains('fp_connectivity') &&
      !sources.contains('ConnectivityPilotInspector')) {
    statements.add('ConnectivityPilotInspector.register();');
    use('fp_connectivity');
  }
  if (statements.isNotEmpty) {
    // After the binding: plugins talk to platform channels.
    final calls = _callsIn(_parse(main));
    final after =
        calls.where((c) => c.name == _binding).firstOrNull ??
        calls.where((c) => c.name == 'FlutterPilot.initialize').firstOrNull;
    final statement = after?.node.thisOrAncestorOfType<Statement>();
    if (statement == null) {
      for (final plugin in ['fp_bloc', 'fp_dio', 'fp_connectivity']) {
        if (wired.remove(plugin)) {
          imports.remove('package:$plugin/$plugin.dart');
        }
      }
      imports.remove('package:$blocPackage/$blocPackage.dart');
    } else {
      final indent = _indentAt(main, statement.offset);
      main = _apply(main, [
        (
          offset: statement.end,
          end: statement.end,
          text: [for (final s in statements) '\n$indent$s'].join(),
        ),
      ]);
    }
  }
  return (main: withImports(main, imports), wired: wired);
}
