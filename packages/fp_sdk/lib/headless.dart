/// The entrypoint `launch_app(device: "headless")` wraps an app's `main` in.
/// Nothing here is for app code to import.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'fp_sdk.dart';
import 'src/headless_plugins.dart';
import 'src/headless_flow.dart';
import 'src/wait_error_watch.dart';

/// Where this run keeps its files. From the environment and not compiled in,
/// so that every headless run of an app shares one build.
String get headlessDataDir =>
    Platform.environment['FLUTTERPILOT_DATA_DIR'] ??
    '${Directory.systemTemp.path}/flutterpilot_headless_$pid';

/// Runs [appMain] on Flutter's headless test shell (`flutter_tester`), which
/// has no native plugins: [HeadlessPlugins] stands in for the common ones and
/// keeps what they store in [headlessDataDir].
///
/// The shell exits on an uncaught error where a phone goes on, so errors are
/// reported here instead.
void runHeadless(Function appMain) {
  void start() => runZonedGuarded(
    () async {
      HeadlessPlugins.install(headlessDataDir);
      FlutterPilot.initialize();
      final result = appMain is Function(List<String>)
          ? appMain(const <String>[])
          : appMain();
      if (result is Future) await result;
    },
    (error, stack) => FlutterError.reportError(
      FlutterErrorDetails(
        exception: error,
        stack: stack,
        library: 'uncaught in the app',
      ),
    ),
    zoneSpecification: WaitActivity.zone,
  );

  final flow = Platform.environment['FLUTTERPILOT_FLOW'];
  if (flow == null) {
    start();
  } else {
    startHeadlessFlow(File(flow), start);
  }
}
