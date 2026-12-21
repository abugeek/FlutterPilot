import 'package:flutter/widgets.dart';
import 'package:fp_sdk/fp_sdk.dart';
import 'package:fp_shared_preferences/fp_shared_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterPilot.initialize();
  final preferences = await SharedPreferences.getInstance();
  SharedPrefsPilotInspector.register(preferences);
  runApp(const SizedBox());
}
