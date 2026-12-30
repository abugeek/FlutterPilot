import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:flutterpilot_cli/src/app_wiring.dart';
import 'package:test/test.dart';

void main() {
  /// Everything `init` does to a main.dart; the result must parse.
  ({String main, List<String> wired}) wire(
    String main,
    Set<String> plugins, {
    String? sources,
  }) {
    final out = wirePlugins(
      withNavigationTracker(withInitialize(main)!),
      plugins: plugins,
      sources: sources ?? main,
    );
    final parsed = parseString(content: out.main, throwIfDiagnostics: false);
    expect(parsed.errors, isEmpty, reason: out.main);
    return out;
  }

  test('code in comments and strings is not code', () {
    const main = '''
// void main() { MaterialApp( }
const help = 'MaterialApp(home: x)';
void main() {
  runApp(MaterialApp(home: App()));
}
''';
    final out = wire(main, {}).main;
    expect(out, startsWith(main.split('void main() {\n').first));
    expect(out, contains('runApp(MaterialApp(\n'));
  });

  test('the binding may be kept in a variable', () {
    final out = wire(
      '''
void main() async {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  binding.deferFirstFrame();
  runApp(App());
}
''',
      {'fp_dio'},
    ).main;
    expect(
      out,
      contains(
        '  FlutterPilot.initialize();\n'
        '  final binding = WidgetsFlutterBinding.ensureInitialized();\n'
        '  DioPilotInterceptor.register();\n'
        '  binding.deferFirstFrame();',
      ),
    );
  });

  test('a binding made in runZonedGuarded stays in its zone', () {
    final out = wire('''
void main() {
  runZonedGuarded(() {
    WidgetsFlutterBinding.ensureInitialized();
    runApp(App());
  }, report);
}
''', {}).main;
    expect(
      out,
      contains(
        'runZonedGuarded(() {\n'
        '    FlutterPilot.initialize();\n'
        '    WidgetsFlutterBinding',
      ),
    );
  });

  test('an async arrow main', () {
    final out = wire('Future<void> main() async => boot();', {}).main;
    expect(out, contains('main() async {\n  FlutterPilot.initialize();'));
    expect(out, contains('  boot();\n}'));
  });

  test('a const observer list is no longer const', () {
    final out = wire(
      'void main() => runApp(MaterialApp(navigatorObservers: const [], home: A()));',
      {},
    ).main;
    expect(out, contains('navigatorObservers: [NavigationTracker(), ]'));
  });

  group('riverpod', () {
    test('a const ProviderScope passes its const to the child', () {
      final out = wire(
        'void main() { runApp(const ProviderScope(child: App())); }',
        {'fp_riverpod'},
      );
      expect(out.wired, ['fp_riverpod']);
      expect(
        out.main,
        contains(
          'runApp(ProviderScope(observers: [RiverpodPilotObserver()], '
          'child: const App()))',
        ),
      );
      expect(
        out.main,
        contains("import 'package:fp_riverpod/fp_riverpod.dart';"),
      );
    });

    test("the app's own observers are left to it", () {
      final out = wire(
        'void main() { runApp(ProviderScope(observers: [Log()], child: App())); }',
        {'fp_riverpod'},
      );
      expect(out.wired, isEmpty);
    });
  });

  group('bloc', () {
    test('is set after the binding, with its imports', () {
      final out = wire('void main() { runApp(App()); }', {'fp_bloc'});
      expect(out.main, contains('Bloc.observer = BlocPilotObserver();'));
      expect(out.main, contains('package:flutter_bloc/flutter_bloc.dart'));
      expect(out.main, contains('package:fp_bloc/fp_bloc.dart'));
    });

    test("the app's own observer, in any file, is kept", () {
      final out = wire('void main() { runApp(App()); }', {
        'fp_bloc',
      }, sources: 'void setup() { Bloc.observer = AppObserver(); }');
      expect(out.wired, isEmpty);
      expect(out.main, isNot(contains('BlocPilotObserver')));
    });
  });

  test('plugins that need an object of the app are left to it', () {
    final out = wire('void main() { runApp(App()); }', {
      'fp_drift',
      'fp_gorouter',
      'fp_supabase',
    });
    expect(out.wired, isEmpty);
  });
}
