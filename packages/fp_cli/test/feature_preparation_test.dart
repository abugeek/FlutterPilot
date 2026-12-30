import 'dart:convert';
import 'dart:io';
import 'package:flutterpilot_cli/src/feature_checks.dart';
import 'package:flutterpilot_cli/src/feature_preparation.dart';
import 'package:flutterpilot_cli/src/feature_probe.dart';
import 'package:flutterpilot_cli/src/project_intelligence.dart';
import 'package:test/test.dart';

FeaturePlan _plan({
  String focus = 'lib/main.dart',
  FeatureJson visual = const {},
}) => FeaturePlan({
  'id': 'compose',
  'brief': 'Add offline retry to the dialog',
  'focus': focus,
  'visual': visual,
  'cases': [
    {
      'name': 'create',
      'steps': [
        {
          'tool': 'enter_text',
          'arguments': {'key': 'draft', 'text': 'not-shared'},
        },
        {
          'tool': 'assert_widget',
          'arguments': {'key': 'save', 'enabled': false},
        },
      ],
      'retry': {
        'steps': [
          {
            'tool': 'navigate_to',
            'arguments': {'route': '/not-shared'},
          },
          {
            'tool': 'wait_for',
            'arguments': {'key': 'result'},
          },
          {
            'tool': 'assert_widget',
            'arguments': {'key': 'result', 'text': 'not-shared'},
          },
        ],
      },
    },
  ],
});

void main() {
  late Directory root;
  late File source;
  setUp(() {
    root = Directory.systemTemp.createTempSync('fp-brief-');
    File('${root.path}/pubspec.yaml').writeAsStringSync('name: demo\n');
    source = File('${root.path}/lib/main.dart')..createSync(recursive: true);
  });
  tearDown(() => root.deleteSync(recursive: true));

  Future<FeaturePreparation> prepare(FeaturePlan plan) async =>
      FeaturePreparation.build(
        root,
        plan,
        await projectIntelligence(root, focus: plan.focus, changes: []),
        app: {
          'viewport': '360x752',
          'keyboard': {'top': 410, 'height': 342},
        },
      );

  test(
    'predicts both axes and omits fixture values and source strings',
    () async {
      source.writeAsStringSync("""
      import 'package:flutter/material.dart';
      Widget build() => Scaffold(body:Column(children:[
        SizedBox(height:260),SizedBox(height:210),
        Row(children:[SizedBox(width:220),SizedBox(width:198)]),
        TextField(decoration:InputDecoration(hintText:'secret-source')),
      ]));
    """);
      final info = await prepare(_plan());
      final facts = info.advice;
      expect(facts['reviewWidthDp'], 360);
      expect(facts['currentKeyboardTopDp'], 410);
      expect(facts['transitions'], [
        'edit → disabled',
        'navigate → wait → check',
      ]);
      expect(
        facts['surfaces'],
        containsAll(['dialog', 'form', 'navigation', 'async']),
      );
      final risks = facts['existingLayoutRisks'] as List;
      expect(
        risks.map((r) => r['code']),
        containsAll([
          'Row.viewport',
          'Column.viewport',
          'InputDecoration.hintText',
        ]),
      );
      expect(risks.first['fix'], contains('470dp'));
      expect(jsonEncode(facts), isNot(contains('secret-source')));
      expect(jsonEncode(facts), isNot(contains('not-shared')));
      expect(info.context['impact'], isNot(contains('changed')));
      expect(info.context['design'], isNot(contains('observed')));
      final resized = await prepare(
        _plan(
          visual: {
            'viewports': ['tablet', '390x844'],
          },
        ),
      );
      expect(resized.advice['reviewWidthDp'], 390);
      expect(jsonEncode(resized.advice), isNot(contains('Column.viewport')));
    },
  );

  test('warns about hidden controls without copying expressions', () async {
    source.writeAsStringSync("""
      import 'package:flutter/material.dart' as ui;
      Widget view() => ui.Column(children:[
        if(secretInput) ui.IconButton(onPressed: click, icon:const ui.Icon(secretIcon)),
        ui.InkWell(onTap: click, child: const ui.SizedBox.square(dimension:40)),
        ui.Semantics(checked: selected, child: ui.GestureDetector(onTap: click)),
        ui.GestureDetector(onTap: click, child: ui.SizedBox(height:32)),
      ]);
    """);
    final advice = (await prepare(_plan())).advice;
    final risks = advice['actionRisks'] as List;
    expect(risks.map((x) => x['kind']), [
      'iconContrast',
      'tapArea',
      'toggleLabel',
    ]);
    expect(risks.first['location'], startsWith('lib/main.dart:3:'));
    expect(risks[1]['fix'], contains('40dp'));
    expect(jsonEncode(advice), isNot(contains('secret')));
  });

  test('action hints skip styled, disabled, named and shadowed controls', () {
    final facts = inspectFeatureSource('lib/page.dart', """
      import 'package:flutter/material.dart';
      class GestureDetector {}
      Widget view()=>Column(children:[
        if(used) IconButton(icon:Icon(glyph,color:color), onPressed: click),
        used ? IconButton(icon:Icon(glyph), style:style, onPressed:click) : SizedBox(),
        if(used) IconButton(icon:Icon(glyph),onPressed:null),
        IconButton(icon:Icon(glyph),onPressed:click),
        Semantics(checked: selected, label: title, child: InkWell(onTap: click)),
        InkWell(onTap: click,child:SizedBox(width:48,height:48)),
        InkWell(child:SizedBox(width:30,height:30)),
        GestureDetector(onTap: click,child:SizedBox(width:24,height:24)),
      ]);
    """);
    expect(facts, isNot(contains('actions')));
  });

  test('counts padding inside row actions including a switched icon', () {
    final analysis = inspectFeatureSource('lib/actions.dart', """
import 'package:flutter/material.dart';
Widget view() => Row(children: [
  GestureDetector(onTap:toggle,child:Padding(
    padding:const EdgeInsets.fromLTRB(2,8,10,8),
    child:AnimatedSwitcher(child:Icon(check,size:20)))),
  InkWell(onTap:remove,child:Padding(
    padding: EdgeInsets.all(10), child: Icon(removeIcon, size:16))),
]);
""");
    final fact = analysis['actions'].single;
    expect(fact['code'], 'action.iconPadding');
    expect(fact['fix'], contains('32×36dp'));
    expect(fact['alsoAtLines'], [6]);
  });

  test('skip full size, unknown geometry, scaled and disabled icons', () {
    final analysis = inspectFeatureSource('lib/actions.dart', """
import 'package:flutter/material.dart';
Widget view() => Row(children: [
  GestureDetector(onTap:go,child:Padding(padding:EdgeInsets.all(12),child:Icon(i,size:24))),
  GestureDetector(onTap:go,child:Padding(padding:insets,child:Icon(i,size:16))),
  GestureDetector(onTap:go,child:Padding(padding:EdgeInsets.all(4),child:Icon(i,size:16,applyTextScaling:true))),
  GestureDetector(onTap:null,child:Padding(padding:EdgeInsets.all(5),child:Icon(i,size:20))),
  InkWell(onTap:go,child:Padding(padding:EdgeInsets.all(5),child:CustomIcon(i,size:20))),
]);
""");
    expect(analysis.containsKey('actions'), isFalse);
  });

  test('retains repeated roles and handles missing or broken focus', () async {
    source.writeAsStringSync("""
      import 'package:flutter/material.dart';
      Widget build()=>Column(children:[
        Row(spacing:8,children:[]),Row(spacing:8,children:[]),Row(spacing:8,children:[]),
        ListView.builder(itemBuilder: tile), GridView.count(crossAxisCount: 3),
      ]);
    """);
    final info = await prepare(_plan());
    expect(info.context['design']['conventions'].single['value'], '8dp');
    expect(info.advice['surfaces'], containsAll(['list', 'grid']));
    expect(
      info.advice['existingLayoutRisks'].first['location'],
      startsWith('lib/main.dart:'),
    );
    expect(
      (await prepare(_plan(focus: '../outside.dart'))).advice,
      isNot(contains('existingLayoutRisks')),
    );
    source.writeAsStringSync('void broken( {');
    expect((await prepare(_plan())).advice, contains('sourceUnavailable'));
  });

  test(
    'custom widgets, scroll content and labeled inputs avoid false alarms',
    () {
      final facts = inspectFeatureSource('lib/view.dart', """
      import 'package:flutter/material.dart';
      class GridView {}
      Widget view()=>SingleChildScrollView(child:Column(children:[
        SizedBox(height:310),SizedBox(height:300),GridView(),
        TextField(decoration:InputDecoration(hintText:'secret',labelText:'title')),
      ]));
    """, availableHeight: 350);
      expect(facts['surfaces'], ['form']);
      expect(facts, isNot(contains('predictions')));
    },
  );
}
