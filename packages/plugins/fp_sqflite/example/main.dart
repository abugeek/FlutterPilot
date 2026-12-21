import 'package:flutter/widgets.dart';
import 'package:fp_sdk/fp_sdk.dart';
import 'package:fp_sqflite/fp_sqflite.dart';
import 'package:sqflite/sqflite.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterPilot.initialize();
  final directory = await getDatabasesPath();
  final database = await openDatabase(
    '$directory/flutterpilot_example.db',
    version: 1,
  );
  SqflitePilotInspector.registerDatabase('app', database);
  runApp(const SizedBox());
}
