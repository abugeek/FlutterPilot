import 'dart:convert';
import 'dart:io';

import 'package:flutterpilot_cli/src/project_intelligence.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory root;
  void write(String relative, String source) {
    final file = File(p.join(root.path, relative));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(source);
  }

  setUp(() {
    final tmp = Directory.systemTemp.createTempSync('fp-index-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    root = Directory(p.join(tmp.path, 'packages', 'fixture'))
      ..createSync(recursive: true);
    write('pubspec.yaml', 'name: "fixture"\n');
  });

  group('source conventions', () {
    const header = "import 'package:flutter/material.dart';\n";
    const file = 'lib/forms/name.dart';
    String screen(List<String> items) =>
        header +
        'Widget view() => Column(children:[\n' +
        items.join(',\n') +
        '\n]);';
    String label([String size = '14', String gap = '8']) =>
        "Column(children: const <Widget>[Text('private label',style:TextStyle(fontSize:$size,fontWeight: FontWeight.w500)),SizedBox(height:$gap), TextField()])";
    Future<List> styles({String? focus = file, Map? spec}) async {
      final r = await projectIntelligence(
        root,
        changes: [],
        focus: focus,
        designSpec: spec,
      );
      return r['design']['conventions'] ?? [];
    }

    Map values(List rows) => {
      for (final row in rows) row['role']: row['value'],
    };

    test(
      'separates section labels from their following gaps and normalizes numbers',
      () async {
        write(file, screen([label(), label('14.0', '8.0'), label()]));
        final found = await styles();
        expect(values(found), {
          'Column.firstText': '14sp w500',
          'Column.afterFirstText': '8dp',
        });
        for (final row in found) {
          expect(row['matches'], 3);
          expect(row['observed'], 3);
          expect(row['files'], 1);
          expect(row['scope'], 'file');
          expect(row['at'], '$file:3');
        }
        expect(jsonEncode(found), isNot(contains('private label')));
        expect(
          values(
            await styles(
              spec: {
                'fontSizes': [16],
              },
            ),
          ),
          {'Column.afterFirstText': '8dp'},
        );
        expect(
          await styles(
            spec: {
              'fontSizes': [16],
              'spacing': [16],
            },
          ),
          isEmpty,
        );
      },
    );

    test(
      'borrows from distinct sibling files for a new screen without claiming test coverage',
      () async {
        const tile =
            "Row(children:[Text('private',style:Theme.of(context).textTheme.headlineSmall),Spacer()])";
        write('lib/forms/a.dart', screen([tile, tile, tile]));
        expect(await styles(), isEmpty);
        write('lib/forms/b.dart', screen([tile]));
        final r = await projectIntelligence(root, changes: [], focus: file);
        final found = r['design']['conventions'].single;
        expect(found['scope'], 'folder');
        expect(found['value'], 'textTheme.headlineSmall');
        expect(found['files'], 2);
        expect(found['matches'], 4);
        expect(r['impact']['unknown'], isTrue);
        expect(await styles(focus: 'OtherSymbol'), isEmpty);
        expect(await styles(focus: '../forms/name.dart'), isEmpty);
      },
    );

    test(
      'dynamic values count against agreement and sparse local disagreements veto broader advice',
      () async {
        const gap = 'Row(spacing:8,children:[])';
        const custom = 'Row(spacing:width < 10 ? 8 : 16,children:[])';
        for (final name in ['a', 'b', 'c']) {
          write('lib/forms/$name.dart', screen([gap, gap, gap]));
        }
        expect((await styles(focus: null)).single['scope'], 'app');
        write(file, screen([custom]));
        expect(await styles(), isEmpty);
        write(file, screen([gap, gap, custom]));
        expect(await styles(), isEmpty);
        write(file, screen([gap, gap, gap, custom]));
        final found = (await styles()).single;
        expect(found['matches'], 3);
        expect(found['observed'], 4);
        expect(found['scope'], 'file');
      },
    );

    test(
      'extracts direct roles only, including theme colors and inset order',
      () async {
        const field = """TextField(decoration: InputDecoration(
        contentPadding: const EdgeInsets.symmetric(vertical:12,horizontal:16),
        fillColor: Theme.of(context).colorScheme.surfaceContainerHigh,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8))),
        style: textTheme.bodyMedium)""";
        write(file, screen(List.filled(3, field)));
        expect(values(await styles()), {
          'InputDecoration.contentPaddingLTRB': '[16,12,16,12]',
          'InputDecoration.fillColor': 'colorScheme.surfaceContainerHigh',
          'InputDecoration.border.radius': '8dp',
          'TextField.style': 'textTheme.bodyMedium',
        });
        expect(
          values(
            await styles(
              spec: {
                'colors': ['#123456'],
                'radii': [4],
              },
            ),
          ).keys,
          unorderedEquals([
            'InputDecoration.contentPaddingLTRB',
            'TextField.style',
          ]),
        );
      },
    );

    test(
      'ignores nested content, dynamic values, shadowing and generated or malformed inputs',
      () async {
        const cases = [
          "Row(children:[Text('v',style: textTheme.password), SizedBox(width:8,child:i)])",
          "ListTile(title:build(style:TextStyle(fontSize:14)))",
          "Icon(i,color:colorScheme.accessToken)",
          "Padding(padding:EdgeInsets.all(8+offset),child:t)",
          "Wrap(spacing: computed)",
          "Text('Icon(size:24)') /* Row(spacing:8) */",
        ];
        write(file, screen([...cases, ...cases, ...cases]));
        expect(await styles(), isEmpty);
        final repeated = screen(List.filled(3, 'Row(spacing:8)'));
        write(file, '$repeated\nclass Row {}');
        expect(await styles(), isEmpty);
        write(file, '$repeated\n(');
        expect(await styles(), isEmpty);
        write(file, repeated.replaceAll(header, ''));
        expect(await styles(), isEmpty);
        write('lib/forms/m.g.dart', repeated);
        write('lib/forms/n.freezed.dart', repeated);
        expect(await styles(), isEmpty);
      },
    );

    test('keeps location and payload bounded and deterministic', () async {
      const widget =
          """ListTile(title:Text('a',style:textTheme.labelSmall),subtitle:Text('b',style:textTheme.bodySmall),
          contentPadding:EdgeInsets.all(16),leading:Icon(i,size:16,color:colorScheme.primary),
          trailing:Container(padding:EdgeInsets.only(left:4),decoration:BoxDecoration(borderRadius:BorderRadius.circular(12))))""";
      write(file, screen(List.filled(3, widget)));
      final rules = await styles();
      expect(rules, hasLength(5));
      expect(jsonEncode(rules).length, lessThanOrEqualTo(851));
      expect(await styles(), rules);
    });

    test(
      'ranks nearby components and their examples ahead of unrelated high counts',
      () async {
        const names = ['BadgeTile', 'ChartTile', 'FormTile'];
        write(
          'lib/widgets.dart',
          names
              .map((name) => 'class $name extends StatelessWidget {}')
              .join('\n'),
        );
        write(
          'lib/charts/chart.dart',
          screen([
            ...List.filled(18, 'ChartTile()'),
            'BadgeTile()',
            'FormTile()',
          ]),
        );
        write('lib/forms/other.dart', screen(['BadgeTile()']));
        write(file, screen(['FormTile()']));
        final global = await projectIntelligence(root, changes: []);
        expect(global['design']['components'].first['name'], 'ChartTile');
        final local = await projectIntelligence(root, changes: [], focus: file);
        final tiles = local['design']['components'] as List;
        expect(tiles.map((e) => e['name']), [
          'FormTile',
          'BadgeTile',
          'ChartTile',
        ]);
        expect(tiles.first['examples'].first, '$file:3');
        expect(tiles.first['scope'], 'file');
        expect(tiles[1]['scope'], 'folder');
        expect(tiles[1]['examples'].first, 'lib/forms/other.dart:3');
        expect(tiles.last['uses'], 18);
      },
    );
  });

  test(
    'distinguishes app UI library imports from tests and comments',
    () async {
      write('lib/main.dart', """
import 'package:material_ui/material_ui.dart';
// import 'package:flutter/material.dart';
void main() => runApp(MaterialApp());
""");
      write('test/demo_test.dart', "import 'package:flutter/material.dart';");
      final result = await projectIntelligence(root, changes: []);
      final libraries = result['design']['libraries'];
      expect(libraries.single['name'], 'package:material_ui/material_ui.dart');
      expect(result['warnings'].join(), contains('localization'));
    },
  );

  test(
    'follows local imports and barrel exports, including nested routes and tests',
    () async {
      write('lib/theme/style.dart', """
class AppSpacing {
  static const double medium=16;
  static const apiKey='not a token';
}
class AppPalette {
  static const accent=Color(0xffabcdef);
}
""");
      write('lib/widgets/chip.dart', """
import '../theme/style.dart';
class BrandChip extends StatelessWidget {
 const BrandChip();
 Widget build(context)=>Padding(padding: EdgeInsets.all(AppSpacing.medium),
   child: Text('private message',style:TextStyle(color: AppPalette.accent,fontSize:14)));
}
""");
      write('lib/widgets.dart', "export 'widgets/chip.dart';");
      write('lib/features/cart/cart_page.dart', """
import 'package:fixture/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
class CartPage extends ConsumerWidget {
 Widget build(context,ref) {
   ref.watch(cartProvider);
   return Column(children:[BrandChip(),BrandChip()]);
 }
}
""");
      write('lib/main.dart', """
import 'package:go_router/go_router.dart';
import 'features/cart/cart_page.dart';
void main()=>runApp(MaterialApp.router(routerConfig:GoRouter(routes:[
  GoRoute(path:'/shop',builder:(c,s)=>const ShopPage(),routes:[
    GoRoute(path:'cart/:id',builder:(c,s)=>const CartPage()),
  ]),
])));
""");
      write(
        'test/cart_test.dart',
        "import 'package:fixture/features/cart/cart_page.dart';",
      );
      write(
        'integration_test/shop_test.dart',
        "import 'package:fixture/main.dart';",
      );
      write(
        'test/unrelated_test.dart',
        "import 'package:elsewhere/widgets.dart';",
      );
      final data = await projectIntelligence(
        root,
        changes: [],
        focus: 'AppSpacing.medium',
      );
      final architecture = data['architecture'],
          design = data['design'],
          impact = data['impact'];
      expect(data['partial'], isFalse);
      expect(architecture['entrypoints'], ['lib/main.dart:3']);
      expect(architecture['features'], {'cart': 1});
      expect(architecture['state'].single['name'], 'Riverpod');
      expect(architecture['statePatterns']['ref.watch'], 1);
      expect(architecture['navigation'].single['name'], 'go_router');
      expect(architecture['routes'].last['path'], '/shop/cart/:id');
      expect(architecture['routes'].last['screen'], 'CartPage');
      expect(design['components'].single['name'], 'BrandChip');
      expect(design['components'].single['uses'], 2);
      expect(design['components'].single['examples'], [
        'lib/features/cart/cart_page.dart:6',
      ]);
      expect(design['tokens'].first['value'], '#FFABCDEF');
      expect(design['tokens'].last['value'], 16);
      expect(design['tokens'].last['uses'], 1);
      expect(design['observed']['fontSizes'].single['value'], 14);
      expect(impact['tests'], [
        'test/cart_test.dart',
        'integration_test/shop_test.dart',
      ]);
      expect(impact['screens'], ['lib/features/cart/cart_page.dart']);
      expect(impact['routes'], ['/shop/cart/:id']);
      expect(impact['reasons']['test/cart_test.dart'], contains('4 hops'));
      expect(jsonEncode(data), isNot(contains(root.path)));
      expect(jsonEncode(data), isNot(contains('private message')));
      expect(jsonEncode(data), isNot(contains('not a token')));
    },
  );

  test(
    'does not index comments, interpolations, generated classes, unsafe route literals or arbitrary strings',
    () async {
      write(
        'lib/fake.g.dart',
        'class GeneratedScreen extends StatelessWidget {}',
      );
      write('lib/pages.dart', r"""
/* class FakePage extends StatefulWidget {}
 /* nested */
 import 'package:provider/provider.dart';
*/
final script=r'''import 'package:go_router/go_router.dart';
 GoRoute(path:'/hidden',builder:(_)=>SecretPage())''';
final title='${lookup("class HiddenPage extends StatelessWidget {}")}';
class RealPage extends StatefulWidget {}
final routes = [
 GoRoute(path:'/orders?api_key=private-value',builder:(c,s)=>RealPage()),
 GoRoute(path:'/$dynamic',builder:(c,s)=>RealPage()),
];
""");
      final data = await projectIntelligence(root, changes: ['lib/pages.dart']);
      expect(data['architecture']['files'], 1);
      expect(data['architecture']['routes'], isEmpty);
      expect(data['architecture']['state'], isEmpty);
      expect(data['architecture']['navigation'], isEmpty);
      expect(data['impact']['screens'], ['lib/pages.dart']);
      expect(data['partial'], isTrue);
      final encoded = jsonEncode(data);
      for (final hidden in [
        'hidden',
        'private-value',
        'api_key',
        'dynamic/',
        'SecretPage',
        'GeneratedScreen',
      ]) {
        expect(encoded, isNot(contains(hidden)));
      }
      final blocked = await projectIntelligence(
        root,
        changes: ['../../private-value.dart'],
        focus: '../../private-value.dart',
      );
      expect(jsonEncode(blocked), isNot(contains('private-value')));
    },
  );

  test(
    'parts, deleted files, import cycles and named Material routes are linked',
    () async {
      write('lib/data.dart', "part 'removed.dart'; import 'pages.dart';");
      write('lib/pages.dart', """
import 'data.dart';
class HomeScreen extends StatelessWidget {}
final app=MaterialApp(routes:{'/home':(context)=>const HomeScreen()});
""");
      write('test/view_test.dart', "import '../lib/pages.dart';");
      final data = await projectIntelligence(
        root,
        changes: [r'lib\removed.dart'],
      );
      expect(data['impact']['tests'], ['test/view_test.dart']);
      expect(data['impact']['routes'], ['/home']);
      expect(data['impact']['screens'], ['lib/pages.dart']);
      expect(
        data['impact']['reasons']['test/view_test.dart'],
        contains('3 hops'),
      );
    },
  );

  test(
    'unresolved focus, dense input and oversize files are flagged; duplicate widgets are not double counted',
    () async {
      write('lib/giant.dart', 'a' * (400 * 1024));
      write('lib/dense.dart', '();' * 30000);
      write('lib/first.dart', 'class AppBarButton extends StatelessWidget {}');
      write('lib/second.dart', 'class AppBarButton extends StatelessWidget {}');
      write('lib/main.dart', 'void main() => runApp(AppBarButton());');
      final data = await projectIntelligence(
        root,
        changes: [],
        focus: 'MissingPage',
      );
      expect(data['partial'], isTrue);
      expect(data['impact']['status'], 'unknown');
      expect(data['design']['components'], isEmpty);
      expect(data['warnings'].join(' '), contains('Oversize'));
      expect(data['warnings'].join(' '), contains('dense'));
      expect(data['warnings'].join(' '), contains('focus'));
      final focus = await projectIntelligence(root, changes: [], focus: 'main');
      expect(focus['impact']['focus'], ['lib/main.dart']);
    },
  );

  test(
    'Git changes are app-relative and include staged, unstaged, deleted and untracked files',
    () async {
      final repo = root.parent.parent;
      Future<void> git(List<String> args) async {
        final result = await Process.run(
          'git',
          args,
          workingDirectory: repo.path,
        );
        expect(result.exitCode, 0, reason: result.stderr.toString());
      }

      await git(['init', '-q']);
      write('lib/main.dart', "import 'removed.dart';");
      write('lib/removed.dart', 'class Old {}');
      await git(['add', '.']);
      write('lib/main.dart', "import 'removed.dart'; class Fresh {}");
      write('lib/new.dart', 'class NewPage extends StatelessWidget {}');
      write('lib/staged.dart', 'class Staged {}');
      await git(['add', 'packages/fixture/lib/staged.dart']);
      File(p.join(root.path, 'lib', 'removed.dart')).deleteSync();
      File(
        p.join(repo.path, 'outside.dart'),
      ).writeAsStringSync('private outside');
      final data = await projectIntelligence(root);
      expect(
        data['impact']['changed'],
        unorderedEquals([
          'lib/main.dart',
          'lib/new.dart',
          'lib/removed.dart',
          'lib/staged.dart',
        ]),
      );
      expect(data['impact']['screens'], ['lib/new.dart']);
      expect(jsonEncode(data), isNot(contains('outside.dart')));
      final explicit = await projectIntelligence(root, changes: []);
      expect(explicit['impact']['changed'], isEmpty);
    },
  );

  test(
    'missing git and a matching test filename are distinguished from import coverage',
    () async {
      write('.git', 'gitdir: missing');
      write('lib/cart.dart', 'class Cart {}');
      write('test/cart_test.dart', 'void main() {}');
      final result = await projectIntelligence(root, focus: 'Cart');
      expect(result['partial'], isTrue);
      expect(result['impact']['unknown'], isTrue);
      expect(result['impact']['tests'], ['test/cart_test.dart']);
      expect(
        result['impact']['reasons']['test/cart_test.dart'],
        contains('filename only'),
      );
      expect(result['warnings'].join(' '), contains('Git status unavailable'));
    },
  );

  test(
    'test gates stay conservative when edits are uncovered or impact is truncated',
    () async {
      write('lib/shop.dart', 'class ShopScreen extends StatelessWidget {}');
      write('lib/cart.dart', 'class Cart {}');
      write('test/catalog_test.dart', "import '../lib/shop.dart';");
      final result = await projectIntelligence(
        root,
        changes: ['lib/cart.dart', 'lib/shop.dart'],
      );
      expect(result['impact']['unknown'], isTrue);
      expect(result['impact']['tests'], ['test/catalog_test.dart']);
      for (var i = 0; i < 12; i++) {
        write('test/shop_${i}_test.dart', "import '../lib/shop.dart';");
      }
      final fanout = await projectIntelligence(
        root,
        changes: ['lib/shop.dart'],
      );
      expect(fanout['impact']['partial'], isTrue);
      expect(fanout['impact']['testCount'], 13);
      expect(fanout['impact']['tests'], hasLength(8));
      final assets = await projectIntelligence(
        root,
        changes: ['assets/brand.png'],
      );
      expect(assets['impact']['partial'], isTrue);
      expect(assets['impact']['status'], 'unknown');
    },
  );

  test(
    'runtime-dependent home and nested route segments are not invented',
    () async {
      write('lib/main.dart', """
class HomePage extends StatelessWidget {}
final direct=MaterialApp(home:const HomePage());
final conditional=MaterialApp(home:ready ? const HomePage() : LoginScreen());
final dynamicChildren=GoRoute(path:'/orders',routes:[
  GoRoute(path:dynamicSegment,routes:[
    GoRoute(path:'details',builder:(c,s)=>HomePage()),
  ]),
]);
""");
      final result = await projectIntelligence(
        root,
        changes: [],
        focus: 'HomePage',
      );
      expect(result['impact']['routes'], contains('/'));
      expect(result['impact']['routes'], isNot(contains('/orders/details')));
      expect(result['warnings'].join(' '), contains('Dynamic home'));
      expect(result['impact']['partial'], isTrue);
    },
  );
}
