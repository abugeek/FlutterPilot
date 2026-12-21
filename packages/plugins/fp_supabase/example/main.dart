import 'package:flutter/widgets.dart';
import 'package:fp_sdk/fp_sdk.dart';
import 'package:fp_supabase/fp_supabase.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Use your project's URL and public publishable key here.
  await Supabase.initialize(
    url: 'https://example.supabase.co',
    publishableKey: 'sb_publishable_example',
  );
  FlutterPilot.initialize();
  SupabasePilotInspector.register(Supabase.instance.client);
  runApp(const SizedBox());
}
