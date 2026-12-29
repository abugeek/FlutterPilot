part of '../fp_server.dart';

/// A tool may make several VM calls across awaits. Each one must still
/// address the connection on which the workflow was admitted.
class _DevicePin {
  _DevicePin(DeviceRuntimeContext device)
    : context = device,
      generation = device.connectionGeneration,
      service = device.service,
      instance = device.appInstance;

  final DeviceRuntimeContext context;
  final int generation;
  final VmService? service;
  final String instance;

  bool matches(DeviceRuntimeContext? device) =>
      identical(device, context) &&
      generation == context.connectionGeneration &&
      identical(service, context.service) &&
      instance == context.appInstance;
}

class _SessionCall {
  _SessionCall(this.extra);
  final RequestHandlerExtra extra;
  final pins = <String, _DevicePin>{};
  final leases = <String>[];
  final tentative = <String>{};
  bool requiresPin = false;
  bool unknown = false;
  bool recordableText = false;
  Map<String, dynamic>? arguments;
  List<ChainStep>? steps;
  bool sent = false;
  bool closed = false;
  bool get cancelled => closed || extra.signal.aborted;
  static _SessionCall? get current =>
      Zone.current[_SessionCall] as _SessionCall?;
}

/// The catalog advertises the strongest possible effects. An observer can
/// inspect diagnostics without clearing them or driving another screen.
bool _needsWriter(String name, Map<String, dynamic> args) {
  bool flag(String key) => args[key]?.toString().toLowerCase() == 'true';
  return switch (name) {
    'connect_app' ||
    'switch_device' ||
    'register_device' ||
    'list_connected_devices' => false,
    'get_state' || 'get_debug_logs' || 'get_http_profile' => flag('clear'),
    'get_rebuild_stats' || 'profile_frame_budget' => flag('reset'),
    'get_memory_details' => args['cycle'] != null || args['route'] != null,
    'wait_for' => args['frames'] != null,
    'scenario' => args['save'] != null || args['load'] != null,
    'verify_feature' => args.isNotEmpty,
    'audit_screen_health' =>
      args['routes'] != null ||
          args['viewports'] != null ||
          args['breakpoints'] != null ||
          args['condition'] != null ||
          args['keyboardInset'] != null ||
          args['height'] != null,
    'compare_screenshot' => flag('save'),
    'run_on_devices' => false, // Validated and acquired as a group.
    _ => toolEffects[name] != ToolEffect.reads,
  };
}

extension _AgentSession on _FlutterPilotServerBase {
  CallToolResult _sessionError(String message) =>
      CallToolResult(isError: true, content: [TextContent(text: message)]);

  static const _blocked =
      'Another agent owns this app or its writer lock is unavailable. '
      'Inspect it here, or have the writer call list_connected_devices(writer: "release").';
  static const _readOnly =
      'Observer mode cannot change the app. Use a writer session.';
  static const _resume =
      'This app has a saved verification. Call verify_feature(resume: true) '
      'and inspect the app before making changes.';

  // The MCP transport can accept a call before the startup probe has read
  // the VM identity. Never lease the temporary endpoint key in that window.
  Future<_DevicePin> _settledPin(DeviceRuntimeContext device) async {
    final service = device.service;
    if (!device.identified && service != null) {
      final vm = await service.getVM().timeout(_Constants.vmServiceTimeout);
      if (!identical(device.service, service)) {
        throw StateError('Connection changed before dispatch.');
      }
      device.identify(vm);
    }
    return _DevicePin(device);
  }

  Future<CallToolResult> _writerControl(String mode) async {
    final context = _activeContext;
    if (context == null || !context.connected) {
      return _sessionError('No connected app.');
    }
    final pin = await _settledPin(context);
    if (!pin.matches(_activeContext)) {
      return _sessionError('App changed before the writer lease check.');
    }
    final key = pin.instance;
    if (mode == 'acquire') {
      if (observer) return _sessionError(_readOnly);
      if (!_writers.acquire(key)) return _sessionError(_blocked);
    } else if (mode == 'release') {
      if (!_writers.release(key)) {
        return _sessionError(
          'A write is still running. Wait for it to finish.',
        );
      }
    }
    final status = _writers.owns(key)
        ? 'writer'
        : observer
        ? 'observer'
        : 'not held';
    return CallToolResult(
      content: [TextContent(text: 'Active app writer lease: $status.')],
      // A feature workflow spans several separate requests. Bind each
      // phase to the same app instance, even if a device ID is reused.
      structuredContent: {
        'device': context.deviceId.contains('://')
            ? 'redacted'
            : context.deviceId,
        'instance': key,
        'guardedRelaunch': true,
        'writer': status,
      },
    );
  }

  Future<VerificationCheckpoint?> _journal(DeviceRuntimeContext device) async {
    final service = device.service;
    if (service == null) return null;
    if (device.projectRoot == null) {
      final id = await _uiIsolateId(
        service,
        device.cachedMainIsolateId,
      ).timeout(_Constants.vmServiceTimeout);
      if (id == null) return null;
      final entry = await _appEntrypoint(
        service,
        id,
      ).timeout(_Constants.vmServiceTimeout);
      if (!identical(service, device.service) || entry == null) return null;
      device.projectRoot = entry.root;
    }
    return VerificationCheckpoint(
      Directory(device.projectRoot!),
      device.appInstance,
    );
  }

  // Validate all reachable participants and acquire every required writer
  // before the first step. Unreachable devices stay unreachable for this run.
  Future<String?> _admitFleet(List<String> ids, bool writing) async {
    if (writing && observer) return _readOnly;
    if (_verification != null) return 'Finish verification before a fleet run.';
    final call = _SessionCall.current;
    if (call == null) return null;
    call.requiresPin = true;
    final contexts = await Future.wait([
      for (final id in ids)
        runZoned(
          () => _deviceContextForParameters(const {}),
          zoneValues: {_pinnedDevice: id},
        ),
    ]);
    final instances = <String>{};
    for (final device in contexts.nonNulls.where((d) => d.connected)) {
      final pin = await _settledPin(device);
      if (!instances.add(pin.instance)) {
        return 'Two IDs point to the same app. Nothing was sent.';
      }
      call.pins[device.deviceId] = pin;
      if (!writing) continue;
      final held = _writers.owns(pin.instance);
      if (!_writers.enter(pin.instance)) return '${device.deviceId}: $_blocked';
      if (!held) call.tentative.add(pin.instance);
      call.leases.add(pin.instance);
      if ((await _journal(device))?.exists == true) {
        return '${device.deviceId}: $_resume';
      }
    }
    if (call.cancelled || call.pins.values.any((p) => !p.matches(p.context))) {
      return 'Cancelled or device changed before dispatch. Nothing was sent.';
    }
    call.tentative.clear();
    return null;
  }

  Future<CallToolResult> _runSessionTool(
    String name,
    Map<String, dynamic> args,
    RequestHandlerExtra extra,
    ToolFunction callback,
  ) async {
    final call = _SessionCall(extra);
    final launching = name == 'launch_app';
    final switching =
        launching ||
        const {
          'connect_app',
          'register_device',
          'switch_device',
        }.contains(name);
    final verifies = name == 'verify_feature';
    final writing =
        _needsWriter(name, args) && !(reloadOnly && name == 'hot_reload');
    final evidence =
        _verification != null &&
        (Verification.actions.contains(name) ||
            Verification.checks.contains(name));
    final exclusive = writing || evidence || name == 'run_on_devices';
    final verifying = (verifies || _verification != null) && exclusive;
    if ((observer || reloadOnly) && writing) return _sessionError(_readOnly);
    if (launching && _verification != null) {
      return _sessionError(
        'Finish verification before launching a different app.',
      );
    }
    if ((_switching && (switching || exclusive)) ||
        (switching && _activeWrites != 0)) {
      return _sessionError(
        'A device change or action is in progress. Nothing was sent.',
      );
    }
    if ((exclusive && _verificationBusy) || (verifying && _activeWrites != 0)) {
      return _sessionError(
        'A verification step is in progress. Wait for its result.',
      );
    }
    if (switching) _switching = true;
    if (verifying) _verificationBusy = true;
    if (exclusive) _activeWrites++;
    try {
      // A relaunch may stop a non-active device. Its guard is applied to
      // the actual target VM in _stopRunningApp after launch planning.
      if (exclusive && !launching && name != 'run_on_devices') {
        final device = _activeContext?.connected == true
            ? _activeContext
            : await _deviceContextForParameters(const {});
        call.requiresPin = true;
        final resuming = verifies && args['resume']?.toString() == 'true';
        if (_verificationPin != null &&
            !resuming &&
            !_verificationPin!.matches(device)) {
          return _sessionError(
            'The verified app or connection changed. Switch back and resume verification.',
          );
        }
        if (device != null && device.connected) {
          final pin = await _settledPin(device);
          final held = _writers.owns(pin.instance);
          if (!_writers.enter(pin.instance)) return _sessionError(_blocked);
          call.leases.add(pin.instance);
          if (!held) {
            // A probe which refuses a saved session must not block its owner.
            call.tentative.add(pin.instance);
          }
          call.pins[device.deviceId] = pin;
          final checkpoint = _checkpoint;
          if (checkpoint != null && !checkpoint.current && !resuming) {
            // Handoff can complete the run elsewhere. Never write back the
            // stale in-memory copy or retain a lock after refusal.
            _checkpoint = null;
            _verification = null;
            _verificationPin = null;
            if (!checkpoint.exists) {
              return _sessionError(
                'Verification finished elsewhere. Inspect the current app before continuing.',
              );
            }
            return _sessionError(_resume);
          }
          if (!resuming &&
              checkpoint == null &&
              (await _journal(device))?.exists == true) {
            return _sessionError(_resume);
          }
          if (!pin.matches(_activeContext)) {
            return _sessionError(
              'App changed while preparing the call. Nothing was sent.',
            );
          }
          if (checkpoint?.unresolved != null &&
              !(verifies && (resuming || args.containsKey('resolve'))) &&
              writing) {
            return _sessionError(
              'Write ${checkpoint!.unresolved} has an unknown outcome. '
              'Inspect the app and call verify_feature(resolve: "${checkpoint.unresolved}", outcome: "applied" or "not_applied").',
            );
          }
        }
      }
      if (call.cancelled) {
        return _sessionError('Cancelled before dispatch. Nothing was sent.');
      }
      call.tentative.clear();
      final checkpoint = _checkpoint;
      final v = _verification;
      final ticket = v != null && writing && !verifies
          ? checkpoint?.begin(v)
          : null;
      // Observe outer calls only. A chain already contains its nested steps.
      final track =
          writing ||
          switching ||
          name == 'assert_widget' ||
          name == 'wait_for' ||
          name == 'run_on_devices';
      if (switching || _taskDevice?.matches(_activeContext) == false) {
        _taskFlow = TaskFlow();
        _taskDevice = null;
      }
      final device = _activeContext;
      if (track && device != null) _taskDevice ??= _DevicePin(device);
      CallToolResult result;
      try {
        result = await runZoned(
          () => callback(args, extra),
          zoneValues: {_SessionCall: call},
        );
      } catch (_) {
        if (track) _taskFlow.drop('Unknown result from $name.');
        if (ticket != null) {
          checkpoint!.complete(v!, ticket, 'unknown');
          return _sessionError(
            'Write $ticket could not be confirmed. Inspect the app before resolving it.',
          );
        }
        rethrow;
      }
      // A name collision or other preflight refusal can be corrected
      // without driving the transaction again. No live step ran.
      final validated = call.arguments ?? args;
      final refusedSave =
          name == 'execute_action_chain' &&
          validated['saveFlow'] != null &&
          !call.sent &&
          result.structuredContent?['status'] == 'refused';
      if (track && !switching && !refusedSave) {
        final sure =
            !call.unknown &&
            !call.cancelled &&
            _taskDevice?.matches(_activeContext) == true;
        final kept = sure && result.isError
            ? TaskFlow.beforeFailedCheck(
                name,
                call.steps,
                result.structuredContent,
              )
            : null;
        if (kept != null) {
          _taskFlow.add(
            kept,
            approved: result.structuredContent?['recordableText'] == true,
          );
        } else if (!sure || result.isError) {
          _taskFlow.drop('Failed or uncertain $name.');
        } else if (name == 'hot_reload') {
          _taskFlow.reload(restart: validated['restart'].toString() == 'true');
        } else if (name == 'execute_action_chain' &&
            validated['saveFlow'] != null) {
          _taskFlow = TaskFlow();
        } else if (name == 'execute_action_chain' &&
            validated['rows'] == null) {
          final verdict = result.structuredContent;
          final steps = call.steps;
          if (steps != null &&
              verdict?['passed'] == true &&
              verdict?['completedSteps'] == steps.length &&
              verdict?['totalSteps'] == steps.length) {
            _taskFlow.add(steps, approved: verdict?['recordableText'] == true);
          } else {
            _taskFlow.drop('Incomplete chain.');
          }
        } else {
          _taskFlow.add([
            (tool: name, arguments: validated),
          ], approved: call.recordableText);
        }
      }
      if (v != null &&
          checkpoint != null &&
          !verifies &&
          exclusive &&
          identical(v, _verification)) {
        v.record(
          name,
          args,
          result.content.whereType<TextContent>().map((c) => c.text).join('\n'),
          isError: result.isError,
          structured: result.structuredContent,
        );
        if (ticket != null) {
          final unknown =
              call.unknown ||
              (call.sent &&
                  (call.cancelled ||
                      result.structuredContent?['status'] == 'unavailable'));
          checkpoint.complete(
            v,
            ticket,
            unknown
                ? 'unknown'
                : !call.sent && result.isError
                ? 'unsent'
                : 'confirmed',
          );
          if (unknown) {
            return keepingStructured(
              result,
              isError: true,
              content: [
                ...result.content,
                TextContent(
                  text:
                      'Write $ticket has an unknown outcome. Inspect the app before resolving it.',
                ),
              ],
            );
          }
        } else {
          checkpoint.save(v);
        }
      }
      return result;
    } finally {
      call.closed = true;
      for (final key in call.leases) {
        _writers.leave(key);
        if (call.tentative.contains(key)) _writers.release(key);
      }
      if (switching) _switching = false;
      if (verifying) _verificationBusy = false;
      if (exclusive) _activeWrites--;
    }
  }
}
