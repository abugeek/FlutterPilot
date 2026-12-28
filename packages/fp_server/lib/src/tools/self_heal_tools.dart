part of '../../fp_server.dart';

/// Tools for self-heal status, reproduction tests, diagnostics, and hot reload/restart.
mixin _SelfHealToolsMixin on _FlutterPilotServerBase {
  void _registerSelfHealTools() {
    _tool(
      'hot_reload',
      description:
          'Reload Dart edits, preserving state. Check settlement and errors.',
      inputSchema: ToolInputSchema(
        properties: {
          'review': JsonSchema.boolean(
            description: 'Screenshot and design audit.',
          ),
          'restart': JsonSchema.boolean(
            description: 'Restart and reset state.',
          ),
          'waitForSettled': JsonSchema.boolean(
            description: 'Verify settlement and errors (default true).',
          ),
          'waitFor': JsonSchema.string(
            description: 'Wait for widget key/text.',
          ),
          'settleTimeoutMs': JsonSchema.integer(
            description: 'Screen settle timeout in ms (default 2000).',
          ),
        },
      ),
      callback: _withReview(
        (p, e) => _activeContext?.buildMode == BuildMode.profile
            ? Future.value(
                CallToolResult(
                  isError: true,
                  content: [
                    TextContent(
                      text:
                          'This is a profile build: compiled ahead of time, so '
                          'no hot reload or restart. Rebuild with "flutter run '
                          '--profile" after editing, or use a debug build '
                          '("flutter run") to iterate.',
                    ),
                  ],
                ),
              )
            : p['restart'] == true
            ? _callFlutterToolsService(
                p,
                'hotRestart',
                'Hot restart complete. App state is reset; use get_app_summary to re-orient.',
              )
            : _callFlutterToolsService(
                p,
                'reloadSources',
                'Hot reload applied. HINT: call get_errors to confirm the error is gone.',
              ),
      ),
    );
  }

  /// Calls a service that flutter_tools registers on the VM service
  /// (`reloadSources`, `hotRestart`). Only flutter_tools can recompile the
  /// edited sources; the VM's own reloadSources would reload the old kernel.
  Future<CallToolResult> _callFlutterToolsService(
    Map<String, dynamic> p,
    String service,
    String successText,
  ) async {
    final context = await _deviceContextForParameters(p);
    final vmService = context?.service;
    if (context == null || vmService == null) {
      return CallToolResult(
        content: [TextContent(text: 'Not connected')],
        isError: true,
      );
    }
    // Registrations are replayed asynchronously right after connecting.
    for (
      var i = 0;
      i < 20 && !context.registeredServices.containsKey(service);
      i++
    ) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    final method = context.registeredServices[service];
    if (method == null) {
      return CallToolResult(
        content: [
          TextContent(
            text:
                'No "$service" service on this VM service. Hot reload/restart only work when the app was launched '
                'by `flutter run` (or an IDE debug session) and FlutterPilot is connected to the URI it printed. '
                'Otherwise ask the user to press r / R in their flutter run terminal.',
          ),
        ],
        isError: true,
      );
    }
    ({String root, Map<String, int> logs, DateTime since})? before;
    try {
      // These reads do not depend on each other: started together, and the
      // ping below decides whether the others matter.
      final beforeFuture = _beforeReload(vmService, context);
      final sdkFuture = context.hasSdk == null || service == 'hotRestart'
          ? _hasSdkExtensions(vmService).catchError((_) => false)
          : Future.value(context.hasSdk!);
      final vmFuture = vmService.getVM();
      // A hot restart of an app stuck in a loop made flutter_tools wait its
      // full two minutes, then blamed a compile error. Ask the UI isolate
      // something first: no answer means it cannot take a reload now.
      final (ping, vm) = await (_uiAnswers(vmService), vmFuture).wait;
      final isolateId = vm.isolates?.firstOrNull?.id;
      if (!ping.ready) {
        return CallToolResult(
          isError: true,
          content: [
            TextContent(
              text:
                  'No answer from the app within 5 s, so it cannot take a '
                  'hot ${service == 'hotRestart' ? 'restart' : 'reload'} '
                  'now; nothing was reloaded.',
            ),
          ],
        );
      }
      before = await beforeFuture;
      final hadSdk = await sdkFuture;
      // The first bad frame can arrive before flutter_tools returns.
      final reloadStarted = DateTime.now();
      await vmService
          .callMethod(method, isolateId: isolateId)
          .timeout(const Duration(minutes: 2));
      _selfHealManager.reset();
      context.lastReload = reloadStarted;
      context.reloadCursor = ping.cursor;
      final waitFor = p['waitFor']?.toString();
      final verifySettled =
          hadSdk &&
          (p['waitForSettled'] != false ||
              p['settleTimeoutMs'] != null ||
              (waitFor != null && waitFor.isNotEmpty));
      if (service == 'hotRestart' &&
          !await _waitForRestartedApp(vmService, sdk: hadSdk)) {
        return CallToolResult(
          content: [
            TextContent(
              text:
                  '$successText\nThe restart worked, but the app is still '
                  'starting: no first frame'
                  '${hadSdk ? ' or FlutterPilot registration' : ''} after '
                  '${_restartWait.inSeconds} s (a main() that awaits a lot '
                  'before runApp). Do not run the app again: call '
                  'wait_for or get_app_summary in a moment; get_debug_logs '
                  'shows what main() is waiting on if it never comes up.',
            ),
          ],
        );
      }
      if (service == 'hotRestart' && context.headlessSize != null) {
        try {
          await _resizeHeadless(context, context.headlessSize!);
        } catch (_) {
          // The restart itself worked; the summary shows the viewport.
        }
      }
      if (service == 'reloadSources' &&
          !verifySettled &&
          p['waitForSettled'] != false) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      if (verifySettled) {
        final timeoutMs = (p['settleTimeoutMs'] as num?)?.toInt() ?? 2000;
        final settle = await _callExtensionRaw(
          'ext.flutterpilot.waitForAnimation',
          {
            'timeoutMs':
                (p['quickSettle'] == true && timeoutMs > 400 ? 400 : timeoutMs)
                    .toString(),
          },
        );
        final waited = waitFor != null && waitFor.isNotEmpty
            ? await _callExtensionRaw('ext.flutterpilot.waitForWidget', {
                'key': waitFor,
                'timeoutMs': timeoutMs.toString(),
              })
            : null;
        // None of these reads depends on another.
        final (errorRes, stackRes, unseen) = await (
          _callExtensionRaw('ext.flutterpilot.getErrors', {}),
          _callExtensionRaw('ext.flutterpilot.getNavigationStack', {}),
          _editedButNotOnScreen(before, context),
        ).wait;
        final errData = errorRes.data ?? const <String, dynamic>{};
        final split = errorsByReload(
          ((errData['errors'] as List?) ?? const [])
              .whereType<Map<String, dynamic>>()
              .toList(),
          context.lastReload,
          cursor: context.reloadCursor,
        );
        final route = stackRes.data?['current'] ?? 'unknown';
        final modeLabel = service == 'hotRestart'
            ? 'hot restart'
            : 'hot reload';
        if (split.since.isNotEmpty) {
          final errText = split.since
              .map(
                (err) =>
                    '--- Error ---\n${err['exception']}\n'
                    '${err['widget'] != null ? 'Widget: ${err['widget']}\n' : ''}'
                    '${err['stackTrace'] ?? ''}',
              )
              .join('\n\n');
          final isOverflow = split.since.any(
            (err) =>
                err['exception']?.toString().contains(
                  'RenderFlex overflowed',
                ) ==
                true,
          );
          return CallToolResult(
            isError: true,
            content: [
              TextContent(
                text:
                    'Applied $modeLabel on route "$route" — '
                    '${isOverflow ? 'LAYOUT OVERFLOW DETECTED' : 'ERRORS DETECTED'}:\n\n$errText',
              ),
            ],
            structuredContent: {
              'status': isOverflow ? 'overflow' : 'error',
              'route': route,
              'errorCount': split.since.length,
            },
          );
        }
        if (waited != null &&
            (waited.isError || waited.data?['status'] != 'found')) {
          return CallToolResult(
            isError: true,
            content: [
              TextContent(
                text:
                    'Applied $modeLabel on "$route". Expected widget "$waitFor" was not confirmed. ${waited.errorMessage ?? ''}',
              ),
            ],
          );
        }
        final settled = !settle.isError && settle.data?['status'] == 'settled';
        final errorsRead = !errorRes.isError && errData['errors'] is List;
        final verified = settled && errorsRead;
        return CallToolResult(
          content: [
            TextContent(
              text:
                  'Applied $modeLabel on route "$route". '
                  '${errorsRead ? '0 new errors' : 'Error check unavailable'}. '
                  '${settled ? 'UI settled.' : 'UI settlement unconfirmed. Check wait_for or a specific widget.'}'
                  '${notOnScreenNote(unseen)}',
            ),
          ],
          structuredContent: {
            'status': verified ? 'clean' : 'unverified',
            'route': route,
            if (errorsRead) 'errorCount': 0,
            if (unseen.isNotEmpty) 'notOnScreen': unseen,
          },
        );
      }
      if (!hadSdk && waitFor != null && waitFor.isNotEmpty) {
        return CallToolResult(
          isError: true,
          content: [
            TextContent(
              text: '$successText Cannot verify "$waitFor" without fp_sdk.',
            ),
          ],
        );
      }
      return CallToolResult(content: [TextContent(text: successText)]);
    } catch (err) {
      final details = err is RPCError
          ? '${err.message} ${err.details ?? ''}'
          : '$err';
      return CallToolResult(
        content: [
          TextContent(
            text: reloadFailureText(
              service,
              details,
              compileErrors: before != null && mayBeCompileError(details)
                  ? await _compileErrors(before)
                  : '',
            ),
          ),
        ],
        isError: true,
      );
    }
  }

  /// The edited files that draw widgets, none of them on this screen. A
  /// reload without errors says nothing about those.
  Future<List<String>> _editedButNotOnScreen(
    ({String root, Map<String, int> logs, DateTime since})? before,
    DeviceRuntimeContext context,
  ) async {
    // `fp check` starts a server per run, which cannot know what was looked
    // at before it.
    if (before == null || reloadOnly) return const [];
    final files = widgetFilesIn(
      dartFilesChangedSince(before.root, before.since),
      before.root,
    );
    if (files.isEmpty) return const [];
    final res = await _callExtensionRaw('ext.flutterpilot.notOnScreen', {
      'files': jsonEncode(files),
    });
    // An older fp_sdk has no such extension: say nothing.
    return (res.data?['files'] as List?)?.cast<String>() ?? const [];
  }

  /// Where to look for compiler errors if the reload about to run fails:
  /// the app's folder, how long launch_app's logs of `flutter run` are now,
  /// and since when an edited file is news. Null when the app's folder
  /// can't be told.
  Future<({String root, Map<String, int> logs, DateTime since})?> _beforeReload(
    VmService vm,
    DeviceRuntimeContext context,
  ) async {
    try {
      for (final ref in (await vm.getVM()).isolates ?? const <IsolateRef>[]) {
        final isolate = await vm.getIsolate(ref.id!);
        var uri = appRootLibrary(isolate);
        if (uri != null && uri.startsWith('package:')) {
          uri = (await vm.lookupResolvedPackageUris(ref.id!, [
            uri,
          ])).uris?.first;
        }
        if (uri == null || !uri.startsWith('file:')) continue;
        final root = projectRootOfFile(Uri.parse(uri).toFilePath());
        if (root == null) continue;
        final started = isolate.startTime;
        return (
          root: root,
          logs: {
            for (final log in runningLaunchLogs(
              Directory(root),
              device: _fleetManager.activeDeviceId,
            ))
              log.path: log.lengthSync(),
          },
          since:
              context.lastReload ??
              (started == null
                  ? DateTime.now().subtract(const Duration(hours: 1))
                  : DateTime.fromMillisecondsSinceEpoch(started)),
        );
      }
    } catch (_) {}
    return null;
  }

  /// The compiler's errors for a reload that just failed: from the
  /// `flutter run` output when launch_app started the app, else from
  /// `dart analyze` on the Dart files edited since the last good reload.
  Future<String> _compileErrors(
    ({String root, Map<String, int> logs, DateTime since}) before,
  ) async {
    if (before.logs.isNotEmpty) {
      final clock = Stopwatch()..start();
      // The supervisor copies flutter run's output a moment after it prints.
      for (var i = 0; i < 6; i++) {
        for (final MapEntry(key: path, value: offset) in before.logs.entries) {
          try {
            // Only what was printed since: the build's own output before it
            // can be megabytes.
            final file = File(path).openSync();
            final List<int> printed;
            try {
              final length = file.lengthSync();
              final from = offset.clamp(0, length);
              file.setPositionSync(from);
              printed = file.readSync(length - from);
            } finally {
              file.closeSync();
            }
            final errors = compileErrorsIn(
              utf8.decode(printed, allowMalformed: true),
            );
            if (errors.isNotEmpty) {
              reportCompileFallback(
                CompileFallbackEvent(
                  outcome: 'log-errors',
                  durationMs: clock.elapsedMilliseconds,
                  files: 0,
                  fromLog: true,
                ),
              );
              return errors;
            }
          } catch (_) {}
        }
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
    }
    // Only when the supervised log had nothing: analyze the edited files once.
    return analyzerFallbackErrors(
      root: before.root,
      since: before.since,
      runner: runProgram,
    );
  }

  /// Whether the Flutter UI isolate answers a service extension within 5 s.
  /// True when there is nothing to ask yet (an app still starting).
  static Future<({bool ready, ErrorCursor? cursor})> _uiAnswers(
    VmService vm,
  ) async {
    try {
      for (final ref in (await vm.getVM()).isolates ?? const <IsolateRef>[]) {
        final rpcs = (await vm.getIsolate(ref.id!)).extensionRPCs ?? const [];
        final sdk = rpcs.contains('ext.flutterpilot.ping');
        if (!sdk && !rpcs.contains('ext.flutter.didSendFirstFrameEvent')) {
          continue;
        }
        final pong = await vm
            .callServiceExtension(
              sdk
                  ? 'ext.flutterpilot.ping'
                  : 'ext.flutter.didSendFirstFrameEvent',
              isolateId: ref.id,
            )
            .timeout(const Duration(seconds: 5));
        return (
          ready: true,
          cursor: parseErrorCursor(pong.json?['errorCursor']),
        );
      }
      return (ready: true, cursor: null);
    } on TimeoutException {
      return (ready: false, cursor: null);
    } catch (_) {
      return (ready: true, cursor: null);
    }
  }

  static Future<bool> _hasSdkExtensions(VmService vm) async {
    for (final ref in (await vm.getVM()).isolates ?? const <IsolateRef>[]) {
      final isolate = await vm.getIsolate(ref.id!);
      if (isolate.extensionRPCs?.any(
            (e) => e.startsWith('ext.flutterpilot.'),
          ) ??
          false) {
        return true;
      }
    }
    return false;
  }

  /// How long a restarted app gets to draw its first frame: a real app's
  /// main() (Firebase, a database, a session) took over 10 s, and the "not
  /// yet" answer read as a failed restart.
  static const _restartWait = Duration(seconds: 30);

  /// A hot restart returns before the new isolate has run main(): until it
  /// has drawn its first frame (and, with the SDK, registered FlutterPilot's
  /// extensions), every tool would fail as "not registered". Waits up to
  /// [_restartWait]; false if it never got there.
  static Future<bool> _waitForRestartedApp(
    VmService vm, {
    required bool sdk,
  }) async {
    final deadline = DateTime.now().add(_restartWait);
    while (DateTime.now().isBefore(deadline)) {
      try {
        for (final ref in (await vm.getVM()).isolates ?? const <IsolateRef>[]) {
          final isolate = await vm.getIsolate(ref.id!);
          final rpcs = isolate.extensionRPCs ?? const <String>[];
          if (sdk && !rpcs.any((e) => e.startsWith('ext.flutterpilot.'))) {
            continue;
          }
          if (!rpcs.contains('ext.flutter.didSendFirstFrameEvent')) continue;
          final res = await vm.callServiceExtension(
            'ext.flutter.didSendFirstFrameEvent',
            isolateId: ref.id,
          );
          if (res.json?['enabled'] == 'true') return true;
        }
      } catch (_) {
        // The old isolate may vanish mid-poll; try again.
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    return false;
  }
}
