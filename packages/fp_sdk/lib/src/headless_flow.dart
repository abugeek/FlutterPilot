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
  final template = seed.remove('exploreTemplate') == true;
  final requests = <String>{};
  RestartStore.save(seed);
  guardFlowHttp(
    () {
      if (time == null) {
        start();
      } else {
        withClock(Clock.fixed(DateTime.parse(time)), start);
      }
    },
    (method, uri) {
      final marker = File('${file.path}.unmocked');
      if (template) {
        // A URL, including its host and path, can identify the user.
        const verbs = {'GET', 'HEAD', 'PUT', 'POST', 'DELETE', 'PATCH'};
        final verb = verbs.contains(method) ? method : 'OTHER';
        if (requests.length < 16) {
          requests.add(
            '$verb ${uri.pathSegments.length.clamp(0, 99)}${uri.hasQuery ? "?" : ""}',
          );
        }
        marker.writeAsStringSync(requests.join(','));
      } else {
        marker.writeAsStringSync(uri.host);
      }
      throw const SocketException('Headless flow needs an HTTP mock');
    },
  );
}
