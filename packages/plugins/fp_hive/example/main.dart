import 'package:fp_hive/fp_hive.dart';

/// Register an opened Hive or Hive CE box after initializing it in your app.
void registerSettingsBox(Object settingsBox) {
  HivePilotInspector.registerBox(settingsBox);
}
