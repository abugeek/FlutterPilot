import 'dart:async';

import 'package:vm_service/vm_service.dart';

import 'error_freshness.dart';
import 'session_trace.dart';

typedef ReloadProbe = ({
  String? isolateId,
  bool ready,
  (VM, Isolate)? discovered,
  bool? sdk,
  ErrorCursor? cursor,
});

/// Ping the isolate that served the last tool. A reply proves both liveness
/// and SDK registration without fetching all the app's libraries. On restart
/// or an old SDK, rediscover the UI isolate before dispatching the write.
Future<ReloadProbe> probeReload(
  VmService vm, {
  String? cachedSdkIsolate,
}) async {
  const ping = 'ext.flutterpilot.ping';
  const frame = 'ext.flutter.didSendFirstFrameEvent';
  Future<ReloadProbe> ask(
    String id,
    String method,
    bool sdk, [
    (VM, Isolate)? discovered,
  ]) async {
    try {
      final pong = await vm
          .callServiceExtension(method, isolateId: id)
          .timeout(const Duration(seconds: 5));
      return (
        isolateId: id,
        ready: true,
        discovered: discovered,
        sdk: sdk,
        cursor: parseErrorCursor(pong.json?['errorCursor']),
      );
    } on TimeoutException {
      return (
        isolateId: id,
        ready: false,
        discovered: null,
        sdk: sdk,
        cursor: null,
      );
    }
  }

  if (cachedSdkIsolate != null) {
    try {
      return await ask(cachedSdkIsolate, ping, true);
    } on RPCError {
      // Extension missing or the cached isolate has exited.
    } on SentinelException {
      // Collected during a restart.
    }
  }
  final info = await vm.getVM();
  final isolates = info.isolates ?? const <IsolateRef>[];
  for (final ref in isolates) {
    final id = ref.id;
    if (id == null) continue;
    try {
      final isolate = await SessionTrace.time(
        'getIsolate',
        () => vm.getIsolate(id),
      );
      final rpcs = isolate.extensionRPCs ?? const [];
      if (rpcs.contains(ping)) {
        return await ask(id, ping, true, (info, isolate));
      }
      if (rpcs.contains(frame)) {
        return await ask(
          id,
          frame,
          rpcs.any((e) => e.startsWith('ext.flutterpilot.')),
          (info, isolate),
        );
      }
    } on SentinelException {
      continue;
    }
  }
  // An app still starting may have nothing to ask yet.
  return (
    isolateId: isolates.firstOrNull?.id,
    ready: true,
    discovered: null,
    sdk: null,
    cursor: null,
  );
}
