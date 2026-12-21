import 'package:flutter/widgets.dart';
import 'package:fp_sdk/fp_sdk.dart';

void main() {
  FlutterPilot.initialize();
  runApp(
    WidgetsApp(
      color: Color(0xFF6750A4),
      home: const Center(child: Text('FlutterPilot is ready')),
    ),
  );
}
