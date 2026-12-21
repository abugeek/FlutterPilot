import 'package:flutter/widgets.dart';
import 'package:fp_connectivity/fp_connectivity.dart';
import 'package:fp_sdk/fp_sdk.dart';

void main() {
  FlutterPilot.initialize();
  ConnectivityPilotInspector.register();
  runApp(const SizedBox());
}
