part of '../../fp_server.dart';

/// Tools for inspecting application state, errors, events, config, and logs.
mixin _AppInspectionToolsMixin on _FlutterPilotServerBase {
  /// Tools run_on_devices runs: they reach the app only through its own
  /// device's connection.
  static const _fleetStepTools = {
    'tap_widget',
    'enter_text',
    'press_key',
    'scroll_into_view',
    'gesture_widget',
    'toggle_checkbox',
    'fill_form',
    'execute_action_chain',
    'navigate_to',
    'assert_widget',
    'wait_for',
    'mock_http_response',
    'mock_platform_channel',
    'simulate_network',
  };

  String get _activeDeviceId =>
      Zone.current[_pinnedDevice] as String? ??
      _fleetManager.activeDeviceId ??
      'default';

  List<Map<String, dynamic>> get _activeDebugLogs => _debugLogBuffer
      .where((entry) => (entry['deviceId'] ?? 'default') == _activeDeviceId)
      .toList();

  List<Map<String, dynamic>> get _activeEvents => _eventBuffer
      .where((entry) => (entry['deviceId'] ?? 'default') == _activeDeviceId)
      .toList();

  /// get_app_summary(setup: true): how the server and the app are set up,
  /// for when a tool is missing or refused.
  @override
  Future<String> _setupReport() async {
    const pluginExtensions = {
      'riverpod': 'getRiverpodStates',
      'bloc': 'getBlocStates',
      'dio': 'getNetworkLogs',
      'hive': 'getHiveContents',
      'drift': 'listDriftTables',
      'sqflite': 'listSqfliteDatabases',
      'shared_preferences': 'getSharedPreferences',
      'supabase': 'getSupabaseAuth',
      'go_router': 'getGoRouterState',
      'connectivity': 'getConnectivity',
      'firebase': 'getFirebaseAuth',
      'secure_storage': 'getSecureStorageKeys',
    };
    final vmService = await _vmServiceForParameters(const {});
    final rpcs = <String>{};
    Map<String, dynamic>? vmInfo;
    if (vmService != null) {
      try {
        final vm = await vmService.getVM();
        final isolates = <String>[];
        for (final ref in vm.isolates ?? const <IsolateRef>[]) {
          isolates.add(ref.name ?? ref.id ?? '?');
          rpcs.addAll(
            (await vmService.getIsolate(ref.id!)).extensionRPCs ?? const [],
          );
        }
        vmInfo = {
          'version': vm.version,
          'pid': vm.pid,
          'os': vm.operatingSystem,
          'isolates': isolates,
        };
      } catch (e) {
        vmInfo = {'error': '$e'};
      }
    }
    final pluginStatus = {
      for (final MapEntry(key: plugin, value: ext) in pluginExtensions.entries)
        plugin: rpcs.contains('ext.flutterpilot.$ext')
            ? 'loaded'
            : 'not_loaded',
    };
    final sdkCapabilities = await _callExtensionRaw(
      'ext.flutterpilot.getCapabilities',
      {},
    );

    final capabilities = {
      'device': ?(await _phoneState())?.summary,
      'connection': {
        'vmServiceUri': vmServiceUri,
        'connected': _vmService != null,
        'reconnecting': _isReconnecting,
        'activeDevice': _fleetManager.activeDeviceId ?? 'default',
      },
      'config': {
        'allowDestructive': allowDestructive,
        'eventBufferMax': _Constants.eventBufferMax,
        'eventBufferMaxBytes': _Constants.eventBufferMaxBytes,
        'debugLogBufferMax': _Constants.debugLogBufferMax,
        'debugLogBufferMaxBytes': _Constants.debugLogBufferMaxBytes,
        'maxScreenshotBaselines': _Constants.maxScreenshotBaselines,
        'maxScreenshotBaselineBytes': _Constants.maxScreenshotBaselineBytes,
        'maxToolResponseBytes': _Constants.maxToolResponseBytes,
      },
      'tools': {
        'profile': toolProfile.name,
        if (toolProfile == ToolProfile.core)
          'note':
              'core profile (--tools core): a client with a tool limit gets '
              '${coreTools.length} tools. Start the server with --tools all '
              'for the rest.',
        'listed': listedToolNames.length,
      },
      'plugins': pluginStatus,
      'sdkProtocol': {
        'server': sdkProtocol,
        'app': ?_activeContext?.sdkProtocol,
        'note': ?switch (_activeContext?.sdkProtocol) {
          final int app => protocolNote(app),
          _ => null,
        },
      },
      'vm': ?vmInfo,
      'sdkCapabilities': sdkCapabilities.isError
          ? <String, dynamic>{
              'status':
                  sdkCapabilities.errorMessage?.contains('zero-code') == true
                  ? 'fp_sdk not installed (zero-code mode)'
                  : 'unavailable',
            }
          : sdkCapabilities.data,
      'buffers': {
        'events': _activeEvents.length,
        'debugLogs': _activeDebugLogs.length,
        'screenshotBaselines': _screenshotBaselines.length,
      },
      'fleet': {
        'activeDevice': _fleetManager.activeDeviceId ?? 'default',
        'deviceCount': _fleetManager.listDevices()['total'],
        'parallelOperations': true,
        'routing': 'per-device-context',
      },
    };

    return jsonEncode(capabilities);
  }

  void _registerAppInspectionTools() {
    _tool(
      'connect_app',
      description:
          'Connects to running app via VM service URI, or auto-discovers '
          'from workspace if omitted.',
      inputSchema: ToolInputSchema(
        properties: {
          'uri': JsonSchema.string(
            description:
                'Optional VM Service URI (e.g. "http://127.0.0.1:12345/abcdefg=/"). If omitted, auto-discovers.',
          ),
        },
      ),
      callback: (params, extra) async {
        final uri = params['uri'] as String?;
        final success = await _connectWithUri(uri);
        if (success) {
          final connected = _connectedUri!;
          final info = await probeDevice(
            connected,
          ).then<Object>((i) => i, onError: (_) => 'Flutter app');
          return CallToolResult(
            content: [
              TextContent(
                text:
                    'Connected to $info at ${FleetManager.shortUri(connected)}.',
              ),
            ],
          );
        } else {
          return CallToolResult(
            isError: true,
            content: [
              TextContent(
                text: uri == null
                    ? 'No running Flutter app found. '
                          '${VmDiscoveryService.howToStart}'
                    : 'No Flutter app answers at '
                          '${FleetManager.shortUri(uri)} (or it is not a local '
                          'address). Is it still running in debug mode?',
              ),
            ],
          );
        }
      },
    );

    _tool(
      'list_connected_devices',
      description:
          'Lists the Flutter apps FlutterPilot knows (one per device: iOS, '
          'Android, web, desktop): platform, app, whether it runs '
          'fp_sdk, and which one is active. Every tool targets the '
          'active device.',
      inputSchema: ToolInputSchema(
        properties: {
          'writer': JsonSchema.string(
            enumValues: ['status', 'acquire', 'release'],
          ),
        },
      ),
      callback: (p, e) async {
        if (p['writer'] case final String mode) return _writerControl(mode);
        final ids = _fleetManager.deviceIds.toList();
        final probes = await Future.wait(
          ids.map(
            (id) => probeDevice(
              _fleetManager.uriFor(id)!,
              timeout: const Duration(seconds: 2),
            ).then<DeviceInfo?>((info) => info, onError: (_) => null),
          ),
        );
        return CallToolResult(
          content: [
            TextContent(
              text: _fleetManager.describe({
                for (var i = 0; i < ids.length; i++) ids[i]: probes[i],
              }),
            ),
          ],
        );
      },
    );

    _tool(
      'register_device',
      description:
          'Registers a running app in the fleet by id and VM service URI '
          'from flutter run. Re-registering updates its URI after restart.',
      inputSchema: ToolInputSchema(
        properties: {
          'id': JsonSchema.string(
            description: 'A short name, e.g. "iphone", "pixel", "web".',
          ),
          'uri': JsonSchema.string(
            description:
                'The VM service URI (http://… as flutter run prints it, or ws://…/ws).',
          ),
        },
        required: ['id', 'uri'],
      ),
      callback: (p, e) async {
        final id = p['id'].toString().trim();
        final uri = normalizeVmServiceUri(p['uri'].toString());
        CallToolResult error(String text) =>
            CallToolResult(isError: true, content: [TextContent(text: text)]);
        if (id.isEmpty) return error('id must not be empty.');
        if (uri == null) {
          return error(
            '"${p['uri']}" is not a VM service URI. flutter run prints it as '
            '"A Dart VM Service on <device> is available at: '
            'http://127.0.0.1:<port>/<token>=/".',
          );
        }
        if (!_isAllowedConnectionUri(uri)) {
          return error(
            'Refusing a remote VM service URI; restart FlutterPilot with '
            '--allow-remote to connect to other hosts.',
          );
        }
        final DeviceInfo info;
        try {
          info = await probeDevice(uri);
        } catch (_) {
          return error(
            'No Flutter app answers at ${FleetManager.shortUri(uri)}. Is it '
            'still running? Nothing was registered.',
          );
        }
        final previous = _fleetManager.registerDevice(id, uri);
        if (previous != null) await _renameDeviceContext(previous, id);
        // Lists run_on_devices before the agent can call it.
        await _refreshToolVisibility();
        // flutterpilot://devices changed (task 16): tell clients to re-read.
        _notifyResourceListChanged();
        final active = _fleetManager.activeDeviceId;
        // Connect when this is now the active device (the first one, or the
        // active one re-registered after a restart).
        if (active == id && (_vmService == null || _connectedUri != uri)) {
          await _connectWithUri(uri);
        }
        return CallToolResult(
          content: [
            TextContent(
              text:
                  'Registered "$id": $info.${previous != null ? ' (Was listed as "$previous".)' : ''} '
                  '${active == id ? 'It is the active device.' : 'Active device: "$active"; call switch_device(id: "$id") to target it.'}',
            ),
          ],
        );
      },
    );

    _tool(
      'run_on_devices',
      description:
          'Runs steps in parallel across registered devices, comparing step '
          'verdicts and final screen states.',
      inputSchema: ToolInputSchema(
        properties: {
          'steps': JsonSchema.array(
            items: compositeStepSchema(),
            description:
                'Tool calls run in order on each device, e.g. [{"tool": '
                '"tap_widget", "arguments": {"key": "Log in"}}]. '
                'Tools: ${(_fleetStepTools.toList()..sort()).join(', ')}.',
          ),
          'devices': JsonSchema.array(
            items: JsonSchema.string(),
            description:
                'Registered device names (list_connected_devices); '
                'default: all of them.',
          ),
        },
        required: ['steps'],
      ),
      callback: (p, e) async {
        // A refusal (an invalid plan, an unknown device list) carries the same
        // verdict shape, with `status: "refused"` and no devices: a program
        // can tell it apart from a sweep that ran and disagreed.
        CallToolResult error(String text) => withVerdict(
          CallToolResult(isError: true, content: [TextContent(text: text)]),
          fleetRefusalVerdict(text),
        );
        // Validate every step before any device acts: an invalid plan executes
        // zero steps everywhere.
        final preflight = preflightChain(
          p['steps'],
          allowedTools: _fleetStepTools,
          isAvailable: _toolCallbacks.containsKey,
          profileRefusal: stepProfileRefusal,
          gate: (tool, args) => _toolArgGates[tool]!(args),
          what: 'run on devices',
        );
        if (!preflight.ok) return error(preflight.problem!);
        final steps = preflight.steps;
        final ids = [
          for (final d in (p['devices'] as List?) ?? _fleetManager.deviceIds)
            d.toString(),
        ];
        if (ids.toSet().length != ids.length) {
          return error('Duplicate device IDs. List each device only once.');
        }
        final unknown = ids.where((d) => _fleetManager.uriFor(d) == null);
        if (unknown.isNotEmpty || ids.length < 2) {
          return error(
            '${unknown.isNotEmpty ? 'Not registered: ${unknown.join(', ')}. ' : ''}'
            'run_on_devices needs at least two registered devices '
            '(registered: ${_fleetManager.deviceIds.join(', ')}). Add one '
            'with register_device(id, uri).',
          );
        }
        final refusal = await _admitFleet(
          ids,
          steps.any((step) => _needsWriter(step.tool, step.arguments)),
        );
        if (refusal != null) return error(refusal);
        final progress = ToolProgress(
          e,
          total: (ids.length * steps.length).toDouble(),
        );
        final runs = await Future.wait([
          for (final id in ids)
            runZoned(() async {
              final run = DeviceRun(id);
              final call = _SessionCall.current;
              if (call != null && !call.pins.containsKey(id)) {
                return run..unreachable = 'Device is not connected.';
              }
              final before = await _callExtensionRaw(
                'ext.flutterpilot.getAppSnapshot',
                {},
              );
              if (!before.isError) run.readBaseline(before.data!);
              for (final (index, step) in steps.indexed) {
                if (progress.cancelled) {
                  run.steps.add((
                    ok: false,
                    text: 'Cancelled before running ${step.tool}.',
                    structured: null,
                  ));
                  break;
                }
                await progress.advance(
                  '$id: step ${index + 1}/${steps.length} (${step.tool})',
                );
                final res = await _toolCallbacks[step.tool]!(
                  Map.of(step.arguments),
                  e,
                );
                final text = res.content
                    .whereType<TextContent>()
                    .map((c) => c.text)
                    .join('\n');
                run.steps.add((
                  ok: res.isError != true,
                  text: text,
                  structured: res.structuredContent,
                ));
                if (res.isError == true) break;
              }
              final snapshot = await _callExtensionRaw(
                'ext.flutterpilot.getAppSnapshot',
                {},
              );
              if (snapshot.isError) {
                run.unreachable = snapshot.errorMessage ?? 'No final screen.';
              } else {
                run.readSnapshot(snapshot.data!);
              }
              return run;
            }, zoneValues: {_pinnedDevice: id}),
        ]);
        final failed = runs.any(
          (r) => r.unreachable != null || r.steps.any((s) => !s.ok),
        );
        final report = fleetReport(steps, runs);
        // A sweep that reached only some devices is "partial", not a clean
        // comparison: `same` is false for it either way, but the status names
        // why.
        final unreachable = runs.any((r) => r.unreachable != null);
        return CallToolResult(
          isError: failed,
          content: [TextContent(text: report.text)],
          structuredContent: fleetVerdict(
            runs,
            stepsRequested: steps.length,
            same: report.same,
            status: unreachable ? 'partial' : null,
          ),
        );
      },
    );

    _tool(
      'switch_device',
      description:
          'Makes a registered device the active one: every tool call after '
          'this targets it. See list_connected_devices for the names.',
      inputSchema: ToolInputSchema(
        properties: {
          'id': JsonSchema.string(
            description: 'The name of a registered device.',
          ),
        },
        required: ['id'],
      ),
      callback: (p, e) async {
        final id = p['id'].toString();
        final active = _fleetManager.activeDeviceId;
        CallToolResult error(String text) =>
            CallToolResult(isError: true, content: [TextContent(text: text)]);
        final uri = _fleetManager.uriFor(id);
        if (uri == null) {
          return error(
            'No device "$id". Registered: '
            '${_fleetManager.deviceIds.map((d) => '"$d"').join(', ')}.',
          );
        }
        final DeviceInfo info;
        try {
          info = await probeDevice(uri);
        } catch (_) {
          return error(
            'Device "$id" is not running at ${FleetManager.shortUri(uri)} '
            '(app stopped, or restarted on a new port). Still on "$active". '
            'If it restarted, call register_device(id: "$id", uri: <new URI>).',
          );
        }
        if (id == active && _vmService != null && _connectedUri == uri) {
          return CallToolResult(
            content: [TextContent(text: 'Already on "$id": $info.')],
          );
        }
        _activeContext?.interactiveElements.cursor.reset();
        _fleetManager.switchDevice(id);
        if (!await _connectWithUri(uri)) {
          if (active != null) {
            _fleetManager.switchDevice(active);
            await _connectWithUri(_fleetManager.uriFor(active));
          }
          return error(
            'Could not connect to "$id" (${FleetManager.shortUri(uri)}). '
            'Still on "$active".',
          );
        }
        return CallToolResult(
          content: [
            TextContent(
              text: 'Switched to "$id": $info. Every tool now targets it.',
            ),
          ],
        );
      },
    );

    String formatErrors(Map<String, dynamic> json) {
      final errors = json['errors'] as List?;
      if (errors == null || errors.isEmpty) {
        return json['sdkMode'] == 'zero-code'
            ? 'No errors since FlutterPilot connected. Without '
                  'fp_sdk, earlier errors are not recorded; '
                  'hot_reload re-runs layout and reports layout errors that '
                  'still occur. On web, errors only reach get_debug_logs.'
            : 'No recent errors found.';
      }

      // Deduplicate identical errors
      final deduped =
          <(String, Object?, Object?, Object?), Map<String, dynamic>>{};
      for (final item in errors) {
        if (item is Map) {
          final message = item['exception']?.toString() ?? 'unknown';
          final key = (
            message,
            item['widget'],
            item['duringReview'],
            item['viewport'],
          );
          if (!deduped.containsKey(key)) {
            deduped[key] = {
              'exception': message,
              'duringReview': item['duringReview'],
              'viewport': item['viewport'],
              'count': 1,
              'timestamp': item['timestamp'],
              'stackTrace': item['stackTrace'],
              'widget': item['widget'],
            };
          } else {
            deduped[key]!['count'] = (deduped[key]!['count'] as int) + 1;
            deduped[key]!['timestamp'] = item['timestamp'];
          }
        }
      }

      String? prescribeOverflow(String exception) {
        if (!exception.contains('RenderFlex overflowed')) return null;
        final match = RegExp(
          r'overflowed by ([\d.]+) pixels on the (bottom|right|top|left)',
        ).firstMatch(exception);
        final pixels = match?.group(1);
        final side = match?.group(2) ?? 'edge';
        final isVertical = side == 'bottom' || side == 'top';
        final isHorizontal = side == 'right' || side == 'left';
        final buf = StringBuffer(
          'Fix for the $side overflow (${pixels ?? '?'}px):\n',
        );
        if (isVertical) {
          buf.writeln(
            '  - Wrap flex child in Expanded/Flexible (if bounded Column)',
          );
          buf.writeln('  - Or wrap Column in SingleChildScrollView/ListView');
          buf.writeln('  - Or set mainAxisSize: MainAxisSize.min');
        } else if (isHorizontal) {
          buf.writeln(
            '  - Wrap expanding child (e.g. Text) in Expanded/Flexible',
          );
          buf.writeln('  - Or replace Row with Wrap');
        }
        return buf.toString().trim();
      }

      return deduped.values
          .map((e) {
            final exception = e['exception'] as String;
            final stack = e['stackTrace']?.toString();
            final sourceLoc = firstAppStackLocation(stack);
            final prescription =
                prescribeOverflowText(exception) ??
                prescribeOverflow(exception);
            final during = e['duringReview'] == null
                ? ''
                : 'During ${e["duringReview"]} review at ${e["viewport"]}.\n';
            return '--- Error (x${e['count']}) ---\n$exception\n$during'
                '${e['widget'] != null ? 'Widget: ${e['widget']}\n' : ''}'
                '${sourceLoc != null ? 'Source: $sourceLoc\n' : ''}'
                '${prescription != null ? 'Prescription: $prescription\n' : ''}'
                'Latest: ${e['timestamp']}\n${e['stackTrace'] ?? ''}';
          })
          .join('\n\n');
    }

    _tool(
      'get_errors',
      description:
          'Recent uncaught exceptions with source file:line and layout '
          'culprits. report:true returns crash report; clear:true empties buffer; '
          'query filters errors.',
      inputSchema: ToolInputSchema(
        properties: {
          'report': JsonSchema.boolean(
            description: 'Return the latest crash report instead of the list.',
          ),
          'query': JsonSchema.string(
            description: 'Substring filter for error message or stack frames.',
          ),
          'clear': JsonSchema.boolean(
            description: 'Clear the recorded error buffer.',
          ),
        },
      ),
      callback: (p, e) async {
        if (p['clear'] == true) {
          final res = await _callExtensionRaw('ext.flutterpilot.getErrors', {
            'clear': 'true',
          });
          if (res.isError) return res.toCallToolResult();
          return CallToolResult(
            content: [TextContent(text: 'Error buffer cleared.')],
          );
        }
        if (p['report'] == true) {
          final report = await _selfHealManager.getLatestReport((ext) async {
            final res = await _callExtensionRaw(ext, {});
            return res.isError ? 'N/A' : res.data;
          });
          return CallToolResult(
            content: [
              TextContent(
                text: report?.toMarkdown() ?? 'No crash reports available.',
              ),
            ],
          );
        }
        final res = await _callExtensionRaw('ext.flutterpilot.getErrors', {
          ...p,
          // An observer reads beside the agent that has yet to hear of them.
          if (!observer) 'read': 'true',
        });
        if (res.isError) {
          // The list could not be read: say so, rather than let an empty
          // default list read as a clean app (task 07).
          return withVerdict(
            res.toCallToolResult(),
            errorsVerdict(
              since: const [],
              before: const [],
              status: 'unavailable',
              reason: res.errorMessage,
            ),
          );
        }
        final data = res.data ?? const <String, dynamic>{};
        final query = p['query']?.toString().toLowerCase();
        var rawErrors = ((data['errors'] as List?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .toList();
        if (query != null && query.isNotEmpty) {
          rawErrors = rawErrors.where((err) {
            final msg = (err['message'] ?? err['error'] ?? '')
                .toString()
                .toLowerCase();
            final stack = (err['stackTrace'] ?? err['stack'] ?? '')
                .toString()
                .toLowerCase();
            final culprit = (err['culprit'] ?? '').toString().toLowerCase();
            return msg.contains(query) ||
                stack.contains(query) ||
                culprit.contains(query);
          }).toList();
        }
        final split = errorsByReload(
          rawErrors,
          _activeContext?.lastReload,
          cursor: _activeContext?.reloadCursor,
        );
        final sinceText = split.since.isEmpty && split.before.isNotEmpty
            ? 'No uncaught exceptions since the last reload.'
            : formatErrors({'errors': split.since, 'sdkMode': data['sdkMode']});
        final text = split.before.isEmpty
            ? sinceText
            : '$sinceText\n\n${beforeReloadNote(split.before.length)}:\n'
                  '${formatErrors({'errors': split.before, 'sdkMode': data['sdkMode']})}';
        return withVerdict(
          CallToolResult(
            content: [
              TextContent(
                text: FlutterPilotServer._boundToolText(
                  _selfHealManager.isUnstable
                      ? 'An uncaught exception happened since the last hot '
                            'reload (get_errors(report: true): its stack and the '
                            'app state).\n\n$text'
                      : text,
                ),
              ),
            ],
          ),
          errorsVerdict(since: split.since, before: split.before),
        );
      },
    );

    // -- get_logs / get_debug_logs --------------------------------------------
    /// The console lines the SDK buffered before this server connected (field
    /// test #329): the app snapshot carries its newest 15, merged in by
    /// [preConnectionLogs]. Empty without the SDK (zero-code apps keep no such
    /// buffer). One snapshot per call: on fp_lab_shop that takes
    /// get_debug_logs from ~1ms to ~5ms, and a per-connection cache was not
    /// worth the staleness it brings.
    Future<List<Map<String, dynamic>>> preConnectionLogsFromApp(
      List<Map<String, dynamic>> serverLogs,
    ) async {
      if (_activeContext?.hasSdk != true) return const [];
      final res = await _callExtensionRaw(
        'ext.flutterpilot.getAppSnapshot',
        {},
      );
      if (res.isError) return const [];
      return preConnectionLogs(
        sdkLogs: ((res.data?['recentLogs'] as List?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .toList(),
        serverLogs: serverLogs,
      );
    }

    Future<CallToolResult> executeGetLogs(Map<String, dynamic> params) async {
      final levelFilter = params['level'] as String?;
      final loggerFilter = params['logger'] as String?;
      final query = (params['query'] ?? params['search'])
          ?.toString()
          .toLowerCase();
      final waitFor = params['waitFor']?.toString().toLowerCase();
      final timeoutMs =
          (params['timeoutMs'] as num?)?.toInt().clamp(100, 30000) ?? 3000;
      final sinceSeconds =
          ((params['sinceSeconds'] ?? params['since_seconds']) as num?)
              ?.toInt();
      final rawLimit = (params['limit'] as int?) ?? 100;
      final limit = rawLimit.clamp(1, _Constants.debugLogBufferMax);

      if (waitFor != null && waitFor.isNotEmpty) {
        bool mentions(Map<String, dynamic> e) =>
            '${e['message'] ?? ''}'.toLowerCase().contains(waitFor) ||
            '${e['logger'] ?? ''}'.toLowerCase().contains(waitFor);
        // Lines are pushed here as the app prints them, so wake on those.
        // The app's own buffer (a whole snapshot) is only for what was
        // printed before we connected and for a platform that streams no
        // stdout: asking for it every 50 ms kept the app busy instead.
        const askApp = 250;
        final stopwatch = Stopwatch()..start();
        var asked = -askApp;
        while (true) {
          final arrival = _nextDebugLog;
          final serverEntries = _activeDebugLogs;
          if (serverEntries.any(mentions)) break;
          if (stopwatch.elapsedMilliseconds - asked >= askApp) {
            asked = stopwatch.elapsedMilliseconds;
            final earlier = await preConnectionLogsFromApp(serverEntries);
            if (earlier.any(mentions)) break;
          }
          final now = stopwatch.elapsedMilliseconds;
          if (now >= timeoutMs) break;
          await Future.any([
            // Lines come in bursts: look once per burst.
            arrival.then(
              (_) => Future<void>.delayed(const Duration(milliseconds: 5)),
            ),
            Future<void>.delayed(
              Duration(
                milliseconds: min(
                  timeoutMs - now,
                  max(1, asked + askApp - now),
                ),
              ),
            ),
          ]);
        }
      }

      final serverEntries = _activeDebugLogs;
      final preConnection = await preConnectionLogsFromApp(serverEntries);
      var entries = [...preConnection, ...serverEntries];
      if (levelFilter != null && levelFilter.isNotEmpty) {
        entries = entries.where((e) => e['level'] == levelFilter).toList();
      }
      if (loggerFilter != null && loggerFilter.isNotEmpty) {
        entries = entries
            .where(
              (e) => (e['logger'] as String?)?.contains(loggerFilter) ?? false,
            )
            .toList();
      }
      if (query != null && query.isNotEmpty) {
        entries = entries
            .where(
              (e) =>
                  (e['message']?.toString().toLowerCase().contains(query) ??
                      false) ||
                  (e['logger']?.toString().toLowerCase().contains(query) ??
                      false),
            )
            .toList();
      }
      if (sinceSeconds != null && sinceSeconds > 0) {
        final cutoff = DateTime.now().subtract(Duration(seconds: sinceSeconds));
        entries = entries.where((e) {
          final t = DateTime.tryParse(e['timestamp']?.toString() ?? '');
          return t != null && t.isAfter(cutoff);
        }).toList();
      }
      final matched = entries.length;
      if (entries.length > limit) {
        entries = entries.sublist(entries.length - limit);
      }
      if (entries.isEmpty) {
        return CallToolResult(
          content: [
            TextContent(
              text: _activeContext?.hasSdk == false
                  ? 'No console logs matching the filter. This app has no '
                        'FlutterPilot SDK, so output from before FlutterPilot '
                        'connected is not available.'
                  : 'No console logs matching the filter since FlutterPilot '
                        'connected (print, debugPrint and dart:developer log '
                        'output is captured from then on).',
            ),
          ],
        );
      }
      final compacted = <String>[];
      String? prevMessage;
      String? prevLevel;
      String? prevLogger;
      String? prevTime;
      int repeatCount = 0;

      void flushPrevious() {
        final msg = prevMessage;
        if (msg != null) {
          final loggerPrefix = (prevLogger != null && prevLogger.isNotEmpty)
              ? '($prevLogger) '
              : '';
          final repeatSuffix = repeatCount > 1
              ? ' [x$repeatCount occurrences]'
              : '';
          final clipped = msg.length > 500
              ? '${msg.substring(0, 500)}… (+${msg.length - 500} chars)'
              : msg;
          compacted.add(
            '[$prevTime] [$prevLevel] $loggerPrefix$clipped$repeatSuffix',
          );
        }
      }

      for (final e in entries) {
        final msg = e['message']?.toString() ?? '';
        final lvl = e['level']?.toString() ?? '';
        final log = e['logger']?.toString() ?? '';
        final time = e['timestamp']?.toString() ?? '';

        if (msg == prevMessage && lvl == prevLevel && log == prevLogger) {
          repeatCount++;
        } else {
          flushPrevious();
          prevMessage = msg;
          prevLevel = lvl;
          prevLogger = log;
          prevTime = time;
          repeatCount = 1;
        }
      }
      flushPrevious();

      final lines = compacted.join('\n');
      final note = truncationNote(
        shown: entries.length,
        total: matched,
        what: 'matching log entries (newest kept)',
        how:
            'Narrow with level, query, sinceSeconds or logger, or raise '
            'limit (max ${_Constants.debugLogBufferMax}).',
      );
      final zeroCode = _activeContext?.hasSdk == false
          ? '\nThis app has no FlutterPilot SDK: output from before '
                'FlutterPilot connected is not available.'
          : '';
      return CallToolResult(
        content: [
          TextContent(
            text: FlutterPilotServer._boundToolText(
              '${entries.length} log entries (${compacted.length} compacted'
              '${preConnection.isEmpty ? '' : ', ${preConnection.length} from before FlutterPilot connected'}'
              ', buffer total: ${serverEntries.length}):\n'
              '${note == null ? '' : '$note\n'}$lines$zeroCode',
            ),
          ),
        ],
      );
    }

    // -- get_debug_logs(clear: true) ---------------------------------------
    Future<CallToolResult> executeClearAllLogs(
      Map<String, dynamic> params,
    ) async {
      final serverCleared = _debugLogBuffer.length;
      _clearDebugLogBuffer();
      final res = await _callExtensionRaw(
        'ext.flutterpilot.clearDebugLogs',
        {},
      );
      if (res.isError) {
        return CallToolResult(
          content: [
            TextContent(
              text:
                  'Server buffer cleared ($serverCleared entries).'
                  '${res.errorMessage?.contains('zero-code') == true ? '' : ' In-app buffer: ${res.errorMessage}'}',
            ),
          ],
        );
      }
      return CallToolResult(
        content: [
          TextContent(
            text:
                'Log buffers cleared (server: $serverCleared entries, app: cleared).',
          ),
        ],
      );
    }

    _tool(
      'get_debug_logs',
      description:
          'Captured logs (print, debugPrint, log). Filter by query/level, '
          'or wait with waitFor; clear:true empties buffer.',
      inputSchema: ToolInputSchema(
        properties: {
          'level': JsonSchema.string(
            enumValues: ['debug', 'info', 'warning', 'warn', 'error'],
            description: 'Minimum log severity filter.',
          ),
          'query': JsonSchema.string(
            description: 'Only messages containing this.',
          ),
          'waitFor': JsonSchema.string(
            description: 'Poll until a log message containing this appears.',
          ),
          'timeoutMs': JsonSchema.integer(
            description: 'Timeout in ms for waitFor (default 3000).',
          ),
          'sinceSeconds': JsonSchema.integer(
            description: 'Only the last N seconds.',
          ),
          'limit': JsonSchema.integer(description: 'Default 100.'),
          'logger': JsonSchema.string(
            description:
                'Only this logger (partial match), e.g. "debugPrint", "stdout".',
          ),
          'clear': JsonSchema.boolean(
            description: 'Clear captured debug logs after returning.',
          ),
        },
      ),
      callback: (params, extra) {
        if (params['level'] == 'warn') params = {...params, 'level': 'warning'};
        return params['clear'] == true
            ? executeClearAllLogs(params)
            : executeGetLogs(params);
      },
    );

    _tool(
      'profile_frame_budget',
      description:
          'Frame timings and jank diagnostics (p50/p90/p99, UI/raster). '
          'reset:true clears recorded frame window.',
      inputSchema: ToolInputSchema(
        properties: {
          'reset': JsonSchema.boolean(
            description: 'Clear recorded frame timings buffer.',
          ),
        },
      ),
      callback: (p, e) async {
        final res = await _callExtensionRaw(
          'ext.flutterpilot.getFrameBudgetProfile',
          {if (p['reset'] == true) 'reset': 'true'},
        );
        if (res.isError) return res.toCallToolResult();
        return CallToolResult(
          content: [
            TextContent(
              text:
                  'Frame Budget & Jank Profile:\n${jsonEncode(res.data)}\n'
                  '${_activeContext?.buildMode == BuildMode.profile ? profileBuildNote : debugBuildNote}',
            ),
          ],
        );
      },
    );

    _tool(
      'get_rebuild_stats',
      description:
          "Rebuild counts of the app's widgets with source location. First "
          "call starts counting; second call reports counts.",
      inputSchema: ToolInputSchema(
        properties: {
          'query': JsonSchema.string(
            description: 'Widget type or key substring filter.',
          ),
          'reset': JsonSchema.boolean(
            description:
                'Reset rebuild counts and start a new observation window.',
          ),
          'minCount': JsonSchema.integer(
            description: 'Minimum rebuild count to report (default 1).',
          ),
        },
      ),
      callback: (p, e) async {
        final queryVal = (p['query'] ?? p['filter'])?.toString();
        final res =
            await _callExtensionRaw('ext.flutterpilot.getRebuildStats', {
              'filter': ?queryVal,
              if (p['reset'] != null) 'reset': p['reset'].toString(),
              if (p['minCount'] != null) 'minCount': p['minCount'].toString(),
            });
        if (res.isError) return res.toCallToolResult();
        final data = res.data ?? const <String, dynamic>{};
        if (data['unavailable'] != null) {
          return CallToolResult(
            isError: true,
            content: [TextContent(text: '${data['unavailable']}')],
          );
        }
        if (data['started'] == true) {
          return CallToolResult(
            content: [
              TextContent(
                text:
                    'Started counting rebuilds of the app\'s own widgets. Do '
                    'the action, then call get_rebuild_stats again.',
              ),
            ],
            structuredContent: data,
          );
        }
        final rows = (data['rebuilds'] as List?) ?? const [];
        final seconds = ((data['sinceMs'] as num? ?? 0) / 1000).toStringAsFixed(
          1,
        );
        final buf = StringBuffer(
          '${data['totalRebuilds'] ?? 0} rebuilds of the app\'s own widgets '
          'in the last $seconds s (${data['widgetTypes'] ?? 0} types; '
          'framework internals left out).',
        );
        if (p['reset'] == true) {
          buf.write(' Counts reset: do the action, then call again.');
        }
        for (final r in rows) {
          buf.write(
            '\n  ${r['widget']} ×${r['rebuilds']}'
            '${r['createdAt'] != null ? '  ${r['createdAt']}' : ''}',
          );
        }
        if (data['moreTypes'] != null) {
          buf.write(
            '\n  … ${data['moreTypes']} more types (minCount or filter narrows)',
          );
        }
        for (final h in (data['hints'] as List?) ?? const []) {
          buf.write('\n• $h');
        }
        return CallToolResult(
          content: [TextContent(text: buf.toString())],
          structuredContent: data,
        );
      },
    );
  }
}
