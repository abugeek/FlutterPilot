import 'dart:convert';
import 'dart:io';

import 'package:clock/clock.dart';

import 'ai_overlay_manager.dart';
import 'explore_screen.dart';
import 'network_simulation_io.dart';
import 'restart_store.dart';

/// Installed before the binding or the app creates its first HTTP client.
void startHeadlessFlow(File file, void Function() start) {
  final seed = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  final time = seed.remove('clock') as String?;
  if (seed.remove('windowSize') case final String size) {
    ExploreScreen.prepare(size);
  }
  // A disposable shell has no observer for the tap ripple. Its ticker
  // and dismissal timer would make an idle app look busy after every tap.
  AiOverlayManager.enabled = false;
  RestartStore.save(seed);
  guardFlowHttp(
    () {
      if (time == null) {
        start();
      } else {
        withClock(Clock.fixed(DateTime.parse(time)), start);
      }
    },
    (uri) {
      File('${file.path}.unmocked').writeAsStringSync(uri.host);
      throw const SocketException('Headless flow needs an HTTP mock');
    },
  );
}
