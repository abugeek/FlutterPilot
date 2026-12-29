import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:fp_sdk/src/explore_screen.dart';

void main() {
  testWidgets('collect visible copy and application drag targets only', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              Text('Order details'),
              TextButton(onPressed: () {}, child: Text('Cancel')),
              TextField(decoration: InputDecoration(labelText: 'Private')),
              Offstage(child: Text('Hidden')),
              GestureDetector(
                key: const ValueKey('slider'),
                behavior: HitTestBehavior.opaque,
                onHorizontalDragEnd: (_) {},
                child: const SizedBox(width: 120, height: 50),
              ),
            ],
          ),
        ),
      ),
    );
    final screen = ExploreScreen.inspect(loading: false);
    expect(screen['labels'], ['Order details']);
    expect(screen['gestures'], [
      {'key': 'slider', 'direction': 'left'},
      {'key': 'slider', 'direction': 'right'},
    ]);
  });
}
