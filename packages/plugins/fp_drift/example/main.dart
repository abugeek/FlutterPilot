import 'package:drift/drift.dart';
import 'package:fp_drift/fp_drift.dart';

/// Call after creating the app's generated Drift database.
void registerAppDatabase(GeneratedDatabase database) {
  DriftPilotInspector.registerDatabase('app', database);
}
