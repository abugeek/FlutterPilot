import 'package:flutterpilot_cli/src/feature_checks.dart';
import 'package:test/test.dart';

const head = "import 'package:flutter/material.dart';\nWidget view() =>\n  ";
String code(String widget) => '$head$widget;\n';
String? repair(
  String old,
  String now,
  String property,
  String expected,
  String actual, {
  int line = 3,
  int column = 3,
}) => restoreStyleLiteral(
  old,
  now,
  line: line,
  column: column,
  property: property,
  expected: expected,
  actual: actual,
);

void main() {
  for (final (property, widget, old, now, expected, actual) in [
    (
      'type',
      "Text('A',style:const TextStyle(fontSize:18.0))",
      '18.0',
      '12',
      '18sp/400',
      '12sp/400',
    ),
    (
      'type',
      "Text('A',style:TextStyle(fontWeight:FontWeight.w500))",
      'w500',
      'w600',
      '14sp/500',
      '14sp/600',
    ),
    ('spacing', 'Row(spacing:12,children:[child])', '12', '4', '12dp', '4dp'),
    ('runSpacing', 'Wrap(spacing:4,runSpacing:12)', '12', '8', '12dp', '8dp'),
    (
      'radius',
      'Container(decoration:BoxDecoration(borderRadius:BorderRadius.circular(12)))',
      '12',
      '6',
      '12dp',
      '6dp',
    ),
    (
      'radius',
      'Card(shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(6)))',
      '6',
      '10',
      '6dp',
      '10dp',
    ),
    ('gap', 'const SizedBox(width:12)', '12', '8', '12dp', '8dp'),
    (
      'padding',
      'Padding(padding:const EdgeInsets.all(4),child:box)',
      '4',
      '12',
      '[4,4,4,4]',
      '[12,12,12,12]',
    ),
    (
      'margin',
      'Card(margin:EdgeInsets.symmetric(vertical:4,horizontal:8))',
      '4',
      '10',
      '[8,4,8,4]',
      '[8,10,8,10]',
    ),
    (
      'padding',
      'Container(padding:EdgeInsets.only(top:10))',
      '10',
      '3',
      '[0,10,0,0]',
      '[0,3,0,0]',
    ),
  ]) {
    test('restores $property on $widget, retaining edits elsewhere', () {
      final oldSource = code(widget);
      final edited = code(widget.replaceFirst(old, now)) + 'int next=1;\n';
      expect(
        repair(oldSource, edited, property, expected, actual),
        oldSource + 'int next=1;\n',
      );
    });
  }

  test(
    'skips other slots, arithmetic, references, ambiguous and wrong locations',
    () {
      final original = code("Text('A',style:TextStyle(fontSize:18))");
      final current = original.replaceFirst('18', '12');
      for (final text in [
        current.replaceFirst('12', '6+6'),
        current.replaceFirst('12', 'size'),
        current.replaceFirst("'A'", "'B'"),
        current.replaceFirst('fontSize', 'letterSpacing'),
        current.replaceFirst('TextStyle', 'Other'),
        current.replaceFirst("dart';", "dart' hide Text;"),
        current.replaceFirst('12', '12,'),
        current + 'class Text {}',
        current + '(',
      ]) {
        expect(
          repair(original, text, 'type', '18sp/400', '12sp/400'),
          isNull,
          reason: text,
        );
      }
      for (final (line, column) in [
        (0, 3),
        (2, 3),
        (3, 4),
        (3, 0),
        (3000, 1),
      ]) {
        expect(
          repair(
            original,
            current,
            'type',
            '18sp/400',
            '12sp/400',
            line: line,
            column: column,
          ),
          isNull,
        );
      }
      for (final (expected, actual) in [
        ('16sp/400', '12sp/400'),
        ('18sp/400', '11sp/400'),
        ('18sp/400', '12sp/500'),
        ('18sp/400', 'invalid'),
        ('0); arbitraryCall();', '12sp/400'),
      ]) {
        expect(repair(original, current, 'type', expected, actual), isNull);
      }
    },
  );

  test(
    'never edits colors, dynamic insets, two-axis boxes or multiple arguments',
    () {
      expect(
        repair(
          code('Container(color:Color(0xff000000))'),
          code('Container(color:Color(0xffffffff))'),
          'fill',
          '#FF000000',
          '#FFFFFFFF',
        ),
        isNull,
      );
      expect(
        repair(
          code('SizedBox(width:8,height:10)'),
          code('SizedBox(width:12,height:10)'),
          'gap',
          '8dp',
          '12dp',
        ),
        isNull,
      );
      expect(
        repair(
          code('Padding(padding:EdgeInsets.only(top:8,left:g))'),
          code('Padding(padding:EdgeInsets.only(top:12,left:g))'),
          'padding',
          '[4,8,0,0]',
          '[4,12,0,0]',
        ),
        isNull,
      );
      expect(
        repair(
          code('Container(margin:EdgeInsets.only(top:8,left:3))'),
          code('Container(margin:EdgeInsets.only(top:12,left:4))'),
          'margin',
          '[3,8,0,0]',
          '[4,12,0,0]',
        ),
        isNull,
      );
    },
  );
}
