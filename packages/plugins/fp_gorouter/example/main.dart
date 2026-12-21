import 'package:flutter/widgets.dart';
import 'package:fp_gorouter/fp_gorouter.dart';
import 'package:fp_sdk/fp_sdk.dart';
import 'package:go_router/go_router.dart';

final router = GoRouter(
  routes: [
    GoRoute(path: '/', builder: (context, state) => const Text('Home')),
    GoRoute(
      path: '/details',
      builder: (context, state) => const Text('Details'),
    ),
  ],
);

void main() {
  FlutterPilot.initialize();
  GoRouterPilotInspector.register(router);
  runApp(
    WidgetsApp.router(color: const Color(0xFF6750A4), routerConfig: router),
  );
}
