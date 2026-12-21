import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/widgets.dart';
import 'package:fp_firebase/fp_firebase.dart';
import 'package:fp_sdk/fp_sdk.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Configure Firebase for your app before running this example.
  await Firebase.initializeApp();
  FlutterPilot.initialize();
  FirebasePilotInspector.register(auth: FirebaseAuth.instance);
  runApp(const SizedBox());
}
