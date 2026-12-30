import 'dart:convert';
import 'dart:io';

import 'package:flutterpilot_cli/src/feature_checks.dart';
import 'package:flutterpilot_cli/src/feature_store.dart';
import 'package:test/test.dart';

const _import = "import 'package:flutter/material.dart';";
String page(String body) => '$_import\nWidget screen() => $body;';
List<Map<String, dynamic>> check(String body, {String? before}) =>
    checkDartChange(
      'lib/main.dart',
      before == null ? null : page(before),
      page(body),
    );

void main() {
  test('uses the app SDK lower bound for language-sensitive syntax', () {
    for (final sdk in ['^3.11.0', '">=3.11.0 <4.0.0"']) {
      final features = appLanguageFeatures('environment:\n  sdk: $sdk\n');
      expect(features, isNotNull);
      expect(
        checkDartChange(
          'lib/a.dart',
          null,
          'void convert(var value) {}',
          features: features,
        ),
        isEmpty,
      );
    }
    expect(appLanguageFeatures('name: app'), isNull);
    expect(appLanguageFeatures('sdk: ['), isNull);
  });

  group('viewport constraints', () {
    for (final (owner, viewport) in [
      ('Column', 'ListView()'),
      ('Row', 'GridView.builder(gridDelegate: d, itemBuilder: b)'),
      ('Row', 'ListView(shrinkWrap:true)'),
      (
        'Column',
        'CustomScrollView(shrinkWrap:true,scrollDirection:Axis.horizontal)',
      ),
      ('Column', 'PageView()'),
    ]) {
      test('$owner with $viewport', () {
        final issue = check('$owner(children:[$viewport])').single;
        expect(issue['kind'], 'unboundedViewport');
        expect(issue['fix'], contains(owner == 'Row' ? 'width' : 'height'));
      });
    }

    test(
      'recognizes named const constructors without borrowing other libraries',
      () {
        expect(
          check(
            'const Column(children:[const CustomScrollView()])',
          ).single['kind'],
          'unboundedViewport',
        );
        const other = "import 'other.dart' as ListView;\n";
        expect(
          checkDartChange(
            'lib/a.dart',
            null,
            other + page('Column(children:[const ListView.custom()])'),
          ),
          isEmpty,
        );
      },
    );

    test('allows bounded, shrink-wrapped and unknown cases', () {
      for (final source in [
        'Column(children:[ListView(shrinkWrap:true)])',
        'Row(children:[ListView(scrollDirection:Axis.horizontal,shrinkWrap:true)])',
        'Column(children:[GridView(shrinkWrap:dynamicFlag)])',
        'Column(children:[Expanded(child:PageView())])',
        'Column(children:[SizedBox(height:20,child:ListView())])',
        'Column(children:[Builder(builder:(_)=>ListView())])',
      ]) {
        expect(check(source), isEmpty, reason: source);
      }
    });

    test('respects imports with prefixes, show, hide and aliases', () {
      const code =
          "import 'package:flutter/material.dart' as m show Column,ListView;\nWidget f()=>m.Column(children:[m.ListView.builder(itemBuilder:b)]);";
      expect(
        checkDartChange('lib/a.dart', null, code).single['code'],
        'Column.ListView',
      );
      for (final source in [
        code.replaceFirst('show Column,ListView', 'show Column'),
        code.replaceFirst('show Column,ListView', 'hide ListView'),
        page('Column(children:[ListView()])') +
            '\ntypedef ListView = CustomList;',
      ]) {
        expect(checkDartChange('lib/a.dart', null, source), isEmpty);
      }
    });
  });

  group('layout predictions', () {
    const spec = {
      'spacing': [8, 16],
      'fontSizes': [16],
      'radii': [12],
      'colors': ['#123456'],
    };
    List<Map<String, dynamic>> forecast(
      String code, {
      String? before,
      Map<String, dynamic>? design,
      int? width,
    }) {
      final hints = <Map<String, dynamic>>[];
      expect(
        checkDartChange(
          'lib/example.dart',
          before == null ? null : page(before),
          page(code),
          layoutHints: hints,
          designSpec: design,
          viewportWidth: width,
        ),
        isEmpty,
      );
      return hints;
    }

    const row =
        'SizedBox(width:248,child: Padding(padding:EdgeInsets.symmetric(horizontal:8),child:Row(spacing:12,children:[SizedBox(width:132),SizedBox(width:116)])))';

    test('subtracts padding, adds gaps, and rechecks a changed budget', () {
      final hint = forecast(row).single;
      expect(hint['kind'], 'fixedOverflow');
      expect(hint['location'], startsWith('lib/example.dart:2:'));
      expect(hint['fix'], contains('260dp in 232dp of width (28dp over)'));
      expect(forecast('\n$row', before: row), isEmpty);
      expect(
        forecast(
          row.replaceFirst('spacing:12', 'spacing:16'),
          before: row,
        ).single['fix'],
        contains('32dp over'),
      );
      expect(forecast(row.replaceFirst('248', '276')), isEmpty);
      expect(
        forecast(
          row.replaceFirst('SizedBox(width:116)', 'Expanded(child:label)'),
        ),
        isEmpty,
      );
    });

    test('checks height with square children and asymmetric padding', () {
      final hint = forecast(
        'Container(height:64,padding:EdgeInsets.only(top:10,bottom:6),child:Column(children:[SizedBox.square(dimension:30),Container(height:30)]))',
      ).single;
      expect(hint['code'], 'Column.height');
      expect(hint['fix'], contains('12dp over'));
    });

    test('ignores dynamic sizes, collection logic and unknown constraints', () {
      for (final code in [
        row.replaceFirst('horizontal:8', 'horizontal:gap'),
        row.replaceFirst('248', 'width'),
        row.replaceFirst(
          'SizedBox(width:116)',
          'if (some) SizedBox(width:116)',
        ),
        row.replaceFirst('Padding(', 'Unknown('),
      ]) {
        expect(forecast(code), isEmpty, reason: code);
      }
    });

    test('flags only plausible rows for a requested screen width', () {
      const body = 'Row(children:[SizedBox(width:208),SizedBox(width:196)])';
      expect(
        forecast(
          'Scaffold(body: SafeArea(child:$body))',
          width: 390,
        ).single['kind'],
        'narrowViewport',
      );
      expect(forecast(body, width: 404), isEmpty);
      expect(forecast(body), isEmpty);
      expect(
        forecast(
          'SingleChildScrollView(scrollDirection:Axis.horizontal,child:$body)',
          width: 390,
        ),
        isEmpty,
      );
    });

    test('advises on text and fields without collecting their content', () {
      const text = "Row(children:[Text('private'),Icon(i)])";
      final hint = forecast(text).single;
      expect(hint['kind'], 'rowText');
      expect(jsonEncode(hint), isNot(contains('private')));
      expect(forecast('FittedBox(child:$text)'), isEmpty);
      expect(
        forecast(
          'SingleChildScrollView(scrollDirection:Axis.horizontal,child:$text)',
        ),
        isEmpty,
      );
      expect(
        forecast('Row(children:[TextField()])').single['kind'],
        'unboundedInput',
      );
      expect(
        forecast(
          'Row(children:[TextFormField(decoration:InputDecoration())])',
        ).single['kind'],
        'unboundedInput',
      );
      expect(
        forecast(
          'Row(children:[TextField(decoration:null),TextField(decoration:InputDecoration(constraints:c)),Expanded(child:TextField())])',
        ),
        isEmpty,
      );
    });

    test('estimates a single explicit line and skips custom scaling', () {
      const text =
          "SizedBox(height:34,child:Text('private',style:TextStyle(fontSize:16,height:1.25)))";
      expect(forecast(text).single['fix'], contains('2x is about 40dp'));
      expect(
        forecast(text.replaceFirst('34', '18')).single['fix'],
        contains('1x is about 20dp'),
      );
      expect(forecast(text.replaceFirst('34', '40')), isEmpty);
      expect(
        forecast(text.replaceFirst('style:', 'textScaler:s,style:')),
        isEmpty,
      );
    });

    test('compares distinct insets, radius, font and ARGB against the plan', () {
      const card =
          "Container(padding:const EdgeInsets.fromLTRB(9,8,9,8),decoration:BoxDecoration(color:Color(0xFF123456),borderRadius:BorderRadius.circular(13)),child:Text('private',style:TextStyle(fontSize:15,color:Color(0xff654321))))";
      final hints = forecast(card, design: spec);
      expect(hints.map((v) => v['code']), [
        'Container.padding',
        'BoxDecoration.borderRadius',
        'TextStyle.fontSize',
        'TextStyle.color',
      ]);
      expect(hints.first['fix'], contains('Nearest approved value is 8'));
      expect(jsonEncode(hints), isNot(contains('private')));
      expect(forecast(card), isEmpty);
      expect(forecast(card, design: spec, before: card), isEmpty);
      expect(
        forecast(
          'Padding(padding:EdgeInsets.all(16),child:Icon(i,color:theme.primary))',
          design: spec,
        ),
        isEmpty,
      );
    });

    test('recognizes only empty axis-sized boxes as gaps', () {
      final hints = forecast(
        'Row(children:[SizedBox(width:10),SizedBox(width:11,child:icon),SizedBox(height:12,width:12)])',
        design: spec,
      );
      expect(hints.single['code'], 'SizedBox.gap');
    });

    test(
      'prioritizes later overflows across files and still finds blockers',
      () {
        final labels = List.filled(
          7,
          "Row(children:[Text('x'),icon])",
        ).join(',');
        final hints = forecast("Column(children:[$labels])");
        expect(hints, hasLength(5));
        final issues = checkDartChange(
          'lib/other.dart',
          null,
          page('Column(children:[$row,ListView()])'),
          layoutHints: hints,
        );
        expect(hints, hasLength(5));
        expect(hints.first['kind'], 'fixedOverflow');
        expect(issues.single['kind'], 'unboundedViewport');
      },
    );
  });

  group('staged layout', () {
    for (final (code, source) in [
      (
        'AlertDialog.LayoutBuilder',
        'AlertDialog(content: LayoutBuilder(builder: f))',
      ),
      (
        'AlertDialog.GridView',
        'AlertDialog(content: Padding(padding: p,child: Column(children:[GridView.builder(gridDelegate:d,itemBuilder:b)])))',
      ),
      (
        'AlertDialog.ListView',
        'AlertDialog(content: SizedBox(height: 200,child: ListView()))',
      ),
      (
        'IntrinsicWidth.CustomScrollView',
        'IntrinsicWidth(child: const CustomScrollView())',
      ),
      (
        'IntrinsicHeight.PageView',
        'IntrinsicHeight(child: SizedBox(width: 100,child: PageView()))',
      ),
      (
        'SimpleDialog.ListView',
        'SimpleDialog(children: [ListView.separated(itemBuilder: b)])',
      ),
      (
        'SingleChildScrollView.Column.Expanded',
        'SingleChildScrollView(child: Column(children:[Expanded(child: body)]))',
      ),
      (
        'ListView.Row.Spacer',
        'ListView(scrollDirection: Axis.horizontal,children:[Row(children:[const Spacer()])])',
      ),
    ]) {
      test(code, () {
        final issue = check(source).single;
        expect(issue['code'], code);
        expect(issue['location'], startsWith('lib/main.dart:2:'));
        expect(issue['fix'], contains(code.split('.').last));
      });
    }

    test(
      'uses imported names, handles comments and skips shadowed constructors',
      () {
        const source = """import 'package:flutter/material.dart' as m;
Widget a() => m.AlertDialog(content: m.LayoutBuilder(builder: f));
Widget b() => m.AlertDialog(content: m.GridView.builder(itemBuilder:f));
""";
        expect(
          checkDartChange(
            'lib/test.dart',
            null,
            source,
          ).map((issue) => issue['code']),
          ['AlertDialog.LayoutBuilder', 'AlertDialog.GridView'],
        );
        final local = page('AlertDialog(content: LayoutBuilder(builder: f))');
        expect(
          checkDartChange(
            'lib/test.dart',
            null,
            '$local\nclass LayoutBuilder {}',
          ),
          isEmpty,
        );
        expect(
          checkDartChange(
            'lib/test.dart',
            null,
            local.replaceFirst(_import, ''),
          ),
          isEmpty,
        );
        expect(
          check(
            "Text('AlertDialog(content: LayoutBuilder())') /* ListView() */",
          ),
          isEmpty,
        );
      },
    );

    test('does not guess across bounds, scroll axes, helpers or callbacks', () {
      for (final source in [
        'AlertDialog(content: SizedBox(width: 300, height: 120, child: ListView()))',
        'AlertDialog(content: SizedBox.square(dimension: 100,child: ListView()))',
        'AlertDialog(content: SizedBox(width: w,child: LayoutBuilder(builder: b)))',
        'AlertDialog(content: ConstrainedBox(constraints: c,child: GridView.count()))',
        'AlertDialog(content: showWrapper(child: ListView()))',
        'AlertDialog(content: Builder(builder: (c) => buildPanel(LayoutBuilder(builder:f))))',
        'AlertDialog(actions:[TextButton(onPressed: () => showView(ListView()), child: label)])',
        'LayoutBuilder(builder:(c,b) => AlertDialog(content: Text("body")))',
        'SizedBox(height: 140,child: IntrinsicHeight(child: LayoutBuilder(builder: f)))',
        'SingleChildScrollView(child: SizedBox(height:200,child: Column(children:[Expanded(child:x)])))',
        'SingleChildScrollView(child: Row(children:[const Spacer()]))',
        'ListView(scrollDirection: direction,children:[Row(children:[Spacer()])])',
        'ListView(itemExtent: 200,children:[Column(children:[Spacer()])])',
      ]) {
        expect(check(source), isEmpty, reason: source);
      }
    });

    test('reports extra occurrences without blocking unrelated edits', () {
      const bad = 'AlertDialog(content: ListView())';
      expect(check('/* shifted */\n$bad', before: bad), isEmpty);
      expect(
        check('Column(children:[$bad,\n$bad])', before: bad).single['location'],
        startsWith('lib/main.dart:3:'),
      );
    });
    test('diagnostics are bounded and never quote source', () {
      final issues = checkDartChange(
        'lib/app.dart',
        null,
        'void main() {\n' + 'print("private marker")\n' * 30 + '}',
      );
      expect(issues, hasLength(5));
      expect(issues.first['kind'], 'syntax');
      expect(jsonEncode(issues), isNot(contains('private marker')));
    });
  });

  test('warn only about changed lifecycle hooks on existing classes', () {
    const original = '''
void main() => boot();
class Screen extends State<Page>{ void initState(){super.initState();} }
class Other extends State<Page>{}
''';
    final hints = <Map<String, dynamic>>[];
    checkDartChange('lib/a.dart', original, '''
void main() => start();
class Screen extends State<Page>{ void initState(){
  super.initState(); // formatting only
} }
class Other extends State<Page>{ void initState(){controller.addListener(privateAction);} }
class New extends State<Page>{ void initState(){init();} }
''', reloadHints: hints);
    expect(hints.map((h) => h['hook']), ['main', 'initState']);
    expect(hints.last['location'], startsWith('lib/a.dart:5:'));
    expect(jsonEncode(hints), isNot(contains('privateAction')));
  });

  group('offline proposal checks', () {
    late Directory root;
    late File main;
    late FeatureEdits edits;
    setUp(() {
      root = Directory.systemTemp.createTempSync('fp-draft-');
      File('${root.path}/pubspec.yaml').writeAsStringSync('name: draft\n');
      main = File('${root.path}/lib/main.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync(page('const SizedBox()'));
      edits = FeatureEdits(root);
    });
    tearDown(() => root.deleteSync(recursive: true));

    test(
      'stages all hunks first, including new files, without touching disk',
      () {
        final rev = sourceRevision(root);
        final draft = [
          {
            'path': 'lib/main.dart',
            'before': 'const SizedBox()',
            'after': 'const SizedBox(',
          },
          {
            'path': 'lib/new.dart',
            'before': null,
            'after': page('AlertDialog(content: ListView())'),
          },
          {
            'path': 'lib/main.dart',
            'before': 'SizedBox(;',
            'after': 'SizedBox(width: 42);',
          },
        ];
        expect(
          () => edits.apply(draft, rev),
          throwsA(
            isA<ProposalRejected>().having(
              (e) => e.issues.single['kind'],
              'kind',
              'intrinsicSize',
            ),
          ),
        );
        expect(edits.files, isEmpty);
        expect(sourceRevision(root), rev);
        draft[1]['after'] = page('const SizedBox()');
        expect(edits.check(draft), ['lib/main.dart', 'lib/new.dart']);
        expect(sourceRevision(root), rev);
        main.writeAsStringSync(page('Container()'));
        expect(() => edits.apply(draft, rev), throwsStateError);
      },
    );

    test(
      'CLI accepts stdin and returns only issues without a session or run history',
      () async {
        final rev = sourceRevision(root);
        final process = await Process.start(Platform.resolvedExecutable, [
          'bin/fp.dart',
          'feature',
          'check',
          '-',
          '--json',
          '-p',
          root.path,
        ]);
        process.stdin.write(
          jsonEncode({
            'edits': [
              {
                'path': 'lib/main.dart',
                'before': 'const SizedBox()',
                'after':
                    'AlertDialog(content: LayoutBuilder(builder: privateBuilder))',
              },
            ],
          }),
        );
        await process.stdin.close();
        final stdout = await utf8.decoder.bind(process.stdout).join();
        final err = await utf8.decoder.bind(process.stderr).join();
        expect(await process.exitCode, 1, reason: err);
        final result = jsonDecode(stdout);
        expect(result['ok'], false);
        expect(result['written'], false);
        expect(result['issues'].single['code'], 'AlertDialog.LayoutBuilder');
        expect(stdout, isNot(contains('privateBuilder')));
        expect(sourceRevision(root), rev);
        expect(Directory('${root.path}/.dart_tool').existsSync(), isFalse);
      },
      timeout: const Timeout(Duration(seconds: 45)),
    );
  });
}
