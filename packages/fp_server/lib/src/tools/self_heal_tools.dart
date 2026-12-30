part of '../../fp_server.dart';

/// Tools for self-heal status, reproduction tests, diagnostics, and hot reload/restart.
mixin _SelfHealToolsMixin on _FlutterPilotServerBase {
  void _registerSelfHealTools() {
    _tool(
      'hot_reload',
      description: 'Reload Dart edits, keep state, check settle/errors.',
      inputSchema: ToolInputSchema(
        properties: {
          'screenshot': JsonSchema.boolean(),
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
            description: 'Default 2000 ms.',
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
    final generation = context.connectionGeneration;
    bool sameConnection() =>
        identical(context, _activeContext) &&
        identical(context.service, vmService) &&
        generation == context.connectionGeneration;
    CallToolResult changed(String message) =>
        CallToolResult(isError: true, content: [TextContent(text: message)]);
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
      // A hot restart of an app stuck in a loop made flutter_tools wait its
      // full two minutes, then blamed a compile error.
      final ping = await SessionTrace.time(
        'ping',
        () => probeReload(
          vmService,
          cachedSdkIsolate: context.hasSdk == true
              ? context.cachedMainIsolateId
              : null,
        ),
      );
      final isolateId = ping.isolateId;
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
      if (!sameConnection()) {
        return changed('Connection changed before reload. Nothing sent.');
      }
      if (ping.discovered != null && context.cachedMainIsolateId != isolateId) {
        context.resetMainIsolate();
        context.cachedMainIsolateId = isolateId;
      }
      before = await SessionTrace.time(
        'beforeReload',
        () => _beforeReload(vmService, context, ping),
      );
      if (!sameConnection() ||
          (ping.sdk == true && context.cachedMainIsolateId != isolateId)) {
        return changed('App changed before reload. Nothing sent.');
      }
      final hadSdk = ping.sdk ?? context.hasSdk ?? false;
      // The first bad frame can arrive before flutter_tools returns.
      final reloadStarted = DateTime.now();
      await SessionTrace.time(
        'flutter',
        () => vmService
            .callMethod(method, isolateId: isolateId)
            .timeout(const Duration(minutes: 2)),
      );
      const uncertain =
          'Connection changed during reload. Inspect the running app before retrying.';
      if (!sameConnection()) return changed(uncertain);
      if (service == 'hotRestart') context.resetMainIsolate();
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
          !await SessionTrace.time(
            'restartReady',
            () => _waitForRestartedApp(
              vmService,
              sdk: hadSdk,
              previousIsolate: context.isWeb ? null : isolateId,
            ),
          )) {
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
          await SessionTrace.time(
            'resize',
            () => _resizeHeadless(context, context.headlessSize!),
          );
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
        final settle = await SessionTrace.time(
          'reloadSettle',
          () => _callExtensionRaw('ext.flutterpilot.waitForAnimation', {
            'timeoutMs':
                (p['quickSettle'] == true && timeoutMs > 400 ? 400 : timeoutMs)
                    .toString(),
          }),
        );
        final waited = waitFor != null && waitFor.isNotEmpty
            ? await SessionTrace.time(
                'reloadWidget',
                () => _callExtensionRaw('ext.flutterpilot.waitForWidget', {
                  'key': waitFor,
                  'timeoutMs': timeoutMs.toString(),
                }),
              )
            : null;
        // None of these reads depends on another.
        final (errorRes, stackRes, unseen) = await SessionTrace.time(
          'verify',
          () => (
            _callExtensionRaw('ext.flutterpilot.getErrors', {}),
            _callExtensionRaw('ext.flutterpilot.getNavigationStack', {}),
            SessionTrace.time(
              'editedFiles',
              () => _editedButNotOnScreen(before, context),
            ),
          ).wait,
        );
        if (!sameConnection()) return changed(uncertain);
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
          final errors = errorsVerdict(since: split.since, before: const []);
          final why = await _why(error: (errors['errors'] as List).first);
          if (!sameConnection()) return changed(uncertain);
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
                    '${isOverflow ? 'LAYOUT OVERFLOW DETECTED' : 'ERRORS DETECTED'}:$why\n\n$errText',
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
        final looping = settle.data?['screenStill'] == true;
        final settled =
            !settle.isError && (settle.data?['status'] == 'settled' || looping);
        final errorsRead = !errorRes.isError && errData['errors'] is List;
        final verified = settled && errorsRead;
        return CallToolResult(
          content: [
            TextContent(
              text:
                  'Applied $modeLabel on route "$route". '
                  '${errorsRead ? '0 new errors' : 'Error check unavailable'}. '
                  '${looping
                      ? 'UI settled, apart from a running animation.'
                      : settled
                      ? 'UI settled.'
                      : 'UI settlement unconfirmed. Check wait_for or a specific widget.'}'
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
      final diagnostics = before != null && mayBeCompileError(details)
          ? await SessionTrace.time(
              'diagnostics',
              () => _compileErrors(before!),
            )
          : null;
      return CallToolResult(
        content: [
          TextContent(
            text: reloadFailureText(
              service,
              details,
              compileErrors: diagnostics?.compiler ?? '',
              syntaxErrors: diagnostics?.syntax ?? '',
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
    ReloadProbe ping,
  ) async {
    try {
      final source = await context.freshnessSource.resolve(
        vm,
        generation: context.connectionGeneration,
        respondingIsolate: ping.sdk == null ? null : ping.isolateId,
        discovered: ping.discovered,
      );
      if (source == null) return null;
      return (
        root: source.root,
        logs: {
          for (final log in reloadLogs(
            Directory(source.root),
            uri: context.uri,
            device: _fleetManager.activeDeviceId,
          ))
            log.path: log.lengthSync(),
        },
        since: context.lastReload ?? source.isolateStarted,
      );
    } catch (_) {}
    return null;
  }

  /// The compiler's errors for a reload that just failed: from the
  /// `flutter run` when available. Otherwise try a read-only parse
  /// before the slower analyzer. Keep disk-only syntax findings distinct.
  Future<({String compiler, String syntax})> _compileErrors(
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
              return (compiler: errors, syntax: '');
            }
          } catch (_) {}
        }
        if (i < 5) {
          await Future<void>.delayed(const Duration(milliseconds: 150));
        }
      }
    }
    final syntax = await SessionTrace.time(
      'syntax',
      () => syntaxErrorsOnDisk(before.root, before.since, runProgram),
    );
    if (syntax.isNotEmpty) return (compiler: '', syntax: syntax);
    // Only when the supervised log had nothing: analyze the edited files once.
    final analyzed = await SessionTrace.time(
      'analyzer',
      () => analyzerFallbackErrors(
        root: before.root,
        since: before.since,
        runner: runProgram,
      ),
    );
    return (compiler: analyzed, syntax: '');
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
    String? previousIsolate,
    _GuardShell? guard,
  }) async {
    final deadline = DateTime.now().add(_restartWait);
    while (DateTime.now().isBefore(deadline)) {
      // A replay already failed if the SDK reported an exception in main.
      // Return to get_errors even when runApp was never reached.
      if (guard?.startupError == true) {
        throw StateError('App threw during startup.');
      }
      try {
        for (final ref in (await vm.getVM()).isolates ?? const <IsolateRef>[]) {
          if (ref.id == previousIsolate) continue;
          final isolate = await SessionTrace.time(
            'getIsolate',
            () => vm.getIsolate(ref.id!),
          );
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
