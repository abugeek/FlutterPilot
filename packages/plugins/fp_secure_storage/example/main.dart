import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:fp_sdk/fp_sdk.dart';
import 'package:fp_secure_storage/fp_secure_storage.dart';

void main() {
  FlutterPilot.initialize();
  const storage = FlutterSecureStorage();
  SecureStoragePilotInspector.register(storage);
  runApp(const SizedBox());
}
