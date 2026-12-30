import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:image/image.dart' as img;
import 'package:logging/logging.dart' as logging;
import 'package:mcp_dart/mcp_dart.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as path_pkg;
import 'package:vm_service/vm_service.dart';

import 'src/action_chain.dart';
import 'src/explore_plan.dart';
import 'src/action_matrix.dart';
import 'src/android_device.dart';
import 'src/app_root.dart';
import 'src/app_launcher.dart';
import 'src/arg_coercion.dart';
import 'src/batch_nudge.dart';
import 'src/build_mode.dart';
import 'src/call_log.dart';
import 'src/code_freshness.dart';
import 'src/cpu_profile.dart';
import 'src/debug_log_merge.dart';
import 'src/design_review.dart';
import 'src/effect_policy.dart';
import 'src/error_details.dart';
import 'src/fleet_compare.dart';
import 'src/fleet_manager.dart';
import 'src/frame_timeline.dart';
import 'src/generated/guidance.g.dart';
import 'src/gesture.dart';
import 'src/golden_test_source.dart';
import 'src/hang_diagnosis.dart';
import 'src/headless.dart';
import 'src/guard_compiler.dart';
import 'src/flow_impact.dart';
import 'src/source_span.dart';
import 'src/design_reference.dart';
import 'src/failure_guard.dart';
import 'src/ios_device.dart';
import 'src/launch_failure.dart';
import 'src/http_detail.dart';
import 'src/image_budget.dart';
import 'src/interactive_elements.dart';
import 'src/memory_leaks.dart';
import 'src/native_crash.dart';
import 'src/operation_scheduler.dart';
import 'src/state_history.dart';
import 'src/device_runtime_context.dart';
import 'src/error_freshness.dart';
import 'src/param_aliases.dart';
import 'src/permission_hint.dart';
import 'src/phone_state.dart';
import 'src/plugin_tools.dart';
import 'src/progress.dart';
import 'src/redaction.dart';
import 'src/reload_failure.dart';
import 'src/reload_probe.dart';
import 'src/scenario.dart';
import 'src/signing_team.dart';
import 'src/screen_memory.dart';
import 'src/session_trace.dart';
import 'src/screenshot_diff.dart';
import 'src/sdk_protocol.dart';
import 'src/self_heal_manager.dart';
import 'src/sql_hints.dart';
import 'src/start_command.dart';
import 'src/structured_results.dart';
import 'src/test_writer.dart';
import 'src/task_flow.dart';
import 'src/tool_annotations.dart';
import 'src/truncation.dart';
import 'src/tool_profiles.dart';
import 'src/verification.dart';
import 'src/verification_checkpoint.dart';
import 'src/vm_discovery.dart';
import 'src/vm_watch.dart';
import 'src/web_limits.dart';
import 'src/window_size.dart';
import 'src/writer_lease.dart';
import 'src/zero_code.dart';

export 'src/cli.dart' show runFlutterPilotServer;
export 'src/generated/guidance.g.dart' show serverInstructions, guidePrompt;

part 'src/agent_session.dart';
part 'src/constants.dart';
part 'src/failure_diagnosis.dart';
part 'src/flows.dart';
part 'src/flow_guard.dart';
part 'src/explore.dart';
part 'src/explore_flows.dart';
part 'src/explore_probe.dart';
part 'src/prompts.dart';
part 'src/resources.dart';
part 'src/tools/app_inspection_tools.dart';
part 'src/tools/devtools_tools.dart';
part 'src/tools/launch_tools.dart';
part 'src/tools/native_automation_tools.dart';
part 'src/tools/navigation_tools.dart';
part 'src/tools/screenshot_tools.dart';
part 'src/tools/self_heal_tools.dart';
part 'src/tools/state_management_tools.dart';
part 'src/tools/testing_tools.dart';
part 'src/tools/test_generation_tools.dart';
part 'src/tools/scenario_tools.dart';
part 'src/tools/verification_tools.dart';
part 'src/tools/plugin_integration_tools.dart';
part 'src/tools/ui_automation_tools.dart';

final _log = logging.Logger('FlutterPilotServer');

/// Zone key run_on_devices sets to send each call to one device.
const _pinnedDevice = #flutterpilotPinnedDevice;

/// A tool's argument gate: its arguments brought to the schema's types, or the
/// refusal an agent should see.
typedef _ArgGate =
    ({Map<String, dynamic> args, String? problem}) Function(
      Map<String, dynamic> args, {
      bool schemaOnly,
    });

/// Base class exposing the members that tool mixins need.
abstract class _FlutterPilotServerBase {
  // Only set on a private, in-process server with a prebuilt bundle.
  HeadlessShell? _flow;

  bool get staticTools;

  /// Which tools are listed (`--tools core|all`).
  ToolProfile get toolProfile;

  /// Whether the pilot families advertise an MCP `outputSchema` (task 07).
  bool get advertiseOutputSchemas;

  /// Whether [name] is listed at all under the active profile, before asking
  /// whether it works for the app.
  bool profileListsTool(String name) =>
      toolProfile == ToolProfile.all || coreTools.contains(name);

  /// The refusal for a step that names a tool the profile hides, or null.
  /// A hidden-but-callable tool would be confusing: refuse it.
  String? stepProfileRefusal(String tool) => profileListsTool(tool)
      ? null
      : '"$tool" is not listed in the core profile; start the server with '
            '--tools all to use it.';

  /// Every registered tool by name, for showing only the usable ones.
  final Map<String, RegisteredTool> _allTools = {};

  /// The tools currently listed: enabled by the last visibility pass (and,
  /// under `--tools core`, inside [coreTools]).
  Iterable<String> get listedToolNames =>
      _allTools.entries.where((e) => e.value.enabled).map((e) => e.key);

  /// Every tool's callback by name, for tools that run another tool
  /// (profile_action).
  final Map<String, ToolFunction> _toolCallbacks = {};

  /// Every tool's argument gate by name (see [_tool]), for tests: it refuses
  /// an unknown name, a missing required argument, or a value that does not
  /// fit the schema, without running the callback.
  final Map<String, _ArgGate> _toolArgGates = {};

  /// What changed on disk since the connected app loaded it (edited Dart
  /// files, a changed pubspec.lock), as one line, or null when the app runs
  /// what is there or its folder can't be told (web, a remote device).
  Future<String?> _staleCodeNote({String? respondingIsolate}) async {
    final context = _activeContext;
    final vm = context?.service;
    if (context == null || vm == null) return null;
    try {
      return await () async {
        final source = await context.freshnessSource.resolve(
          vm,
          generation: context.connectionGeneration,
          respondingIsolate: respondingIsolate,
        );
        if (source == null) return null;
        // Check the disk and the latest reload even on a metadata cache hit.
        var loaded = source.isolateStarted;
        final reloaded = context.lastReload;
        if (reloaded != null && reloaded.isAfter(loaded)) loaded = reloaded;
        final changed = codeFreshness(
          source.root,
          codeLoaded: loaded,
          appStarted: source.appStarted,
        );
        return CodeFreshness(
          dart: await _notLoaded(
            vm,
            source.isolateId,
            source.root,
            changed.dart,
          ),
          relaunch: changed.relaunch,
        ).note(hotReload: context.buildMode != BuildMode.profile);
      }().timeout(const Duration(seconds: 4));
    } catch (_) {
      return null;
    }
  }

  /// Of [files] (relative to [root], newer than the last reload this server
  /// saw), those whose text differs from what the VM has loaded. Times alone
  /// would call a file stale that was reloaded from the terminal, or before
  /// this server connected. A file the app doesn't load (not imported yet)
  /// is left out: importing it edits a file that is.
  Future<List<String>> _notLoaded(
    VmService vm,
    String isolateId,
    String root,
    List<String> files,
  ) async {
    if (files.isEmpty) return files;
    // A file's verdict holds while it is unchanged and nothing was reloaded
    // since: edit-then-summary loops asked the VM for every script of the
    // app (thousands, in a big one) and each edited file's text on every
    // get_app_summary.
    final stamp = _activeContext?.lastReload?.millisecondsSinceEpoch ?? 0;
    final stale = <String>[];
    final unknown = <String>[];
    final mtimes = <String, int>{};
    for (final f in files) {
      final key = '$isolateId|$root/$f';
      final mtime = File('$root/$f').lastModifiedSync().millisecondsSinceEpoch;
      mtimes[f] = mtime;
      final known = _staleVerdicts[key];
      if (known != null && known.mtime == mtime && known.stamp == stamp) {
        if (known.stale) stale.add(f);
      } else {
        unknown.add(f);
      }
    }
    if (unknown.isEmpty) return stale;
    final loaded = {
      for (final script
          in (await vm.getScripts(isolateId)).scripts ?? const <ScriptRef>[])
        if (script.uri != null && script.id != null) script.uri!: script.id!,
    };
    final fileUris = [for (final f in unknown) Uri.file('$root/$f').toString()];
    final packageUris =
        (await vm.lookupPackageUris(isolateId, fileUris)).uris ??
        const <String?>[];
    final scripts = await Future.wait([
      for (var i = 0; i < unknown.length; i++)
        if (loaded[i < packageUris.length ? packageUris[i] : null] ??
                loaded[fileUris[i]]
            case final id?)
          vm.getObject(isolateId, id)
        else
          Future<Obj?>.value(),
    ]);
    for (var i = 0; i < unknown.length; i++) {
      final script = scripts[i];
      var differs = false;
      if (script != null) {
        differs =
            script is Script &&
            script.source != null &&
            script.source != File('$root/${unknown[i]}').readAsStringSync();
      }
      _staleVerdicts['$isolateId|$root/${unknown[i]}'] = (
        mtime: mtimes[unknown[i]]!,
        stamp: stamp,
        stale: differs,
      );
      if (differs) stale.add(unknown[i]);
    }
    return stale;
  }

  /// The app's folder and its entrypoint as a package import.
  Future<({String root, String mainImport})?> _appEntrypoint(
    VmService vm,
    String isolateId,
  ) async {
    final uri = appRootLibrary(await vm.getIsolate(isolateId));
    if (uri == null) return null;
    if (uri.startsWith('package:')) {
      final resolved = (await vm.lookupResolvedPackageUris(isolateId, [
        uri,
      ])).uris?.first;
      final path = resolved == null ? null : Uri.parse(resolved).path;
      final lib = path?.lastIndexOf('/lib/') ?? -1;
      if (path == null || lib < 0) return null;
      return (root: fileSystemPath(path.substring(0, lib)), mainImport: uri);
    }
    if (!uri.startsWith('file:')) return null;
    final path = Uri.parse(uri).path;
    final lib = path.lastIndexOf('/lib/');
    final root = lib < 0 ? null : fileSystemPath(path.substring(0, lib));
    final pubspec = File('$root/pubspec.yaml');
    if (root == null || !pubspec.existsSync()) {
      // Started from outside lib/: a tool/ entrypoint or a headless run.
      final file = Uri.parse(uri).toFilePath();
      final folder = projectRootOfFile(file);
      if (folder == null) return null;
      return (root: fileSystemPath(folder), mainImport: uri);
    }
    final name = RegExp(
      r'^name:\s*([A-Za-z0-9_]+)',
      multiLine: true,
    ).firstMatch(pubspec.readAsStringSync())?.group(1);
    if (name == null) return null;
    return (root: root, mainImport: 'package:$name/${path.substring(lib + 5)}');
  }

  /// The isolate running the Flutter UI: the one with `ext.flutter.*`.
  Future<String?> _uiIsolateId(VmService vm, String? cached) async {
    if (cached != null) return cached;
    String? first;
    for (final ref in (await vm.getVM()).isolates ?? const <IsolateRef>[]) {
      final id = ref.id;
      if (id == null) continue;
      final List<String> rpcs;
      try {
        rpcs = (await vm.getIsolate(id)).extensionRPCs ?? const [];
      } on SentinelException {
        continue; // It ended since getVM listed it (a hot restart).
      }
      first ??= id;
      if (rpcs.any((r) => r.startsWith('ext.flutter.'))) return id;
    }
    return first;
  }

  /// [_notLoaded]'s verdict per file: its modification time and the reload
  /// it was judged against.
  final _staleVerdicts = <String, ({int mtime, int stamp, bool stale})>{};

  /// Says once when the agent drives the app one call at a time.
  final _batchNudge = BatchNudge();

  /// Where each tool call is noted for `flutterpilot stats`; null when
  /// turned off or outside a Dart project.
  CallLog? get _callLog;
  bool get traceCalls;

  /// Where the connected app runs, to find its crash report if it dies.
  CrashTarget? _crashTarget;

  /// Started when the connection drops; cleared when an app connects.
  NativeCrashWatch? _nativeCrash;

  /// Between verify_feature(criteria) and verify_feature(finish): every
  /// action and check is evidence for the current criterion.
  Verification? _verification;
  final _sessionElapsed = Stopwatch();
  bool _reportedFirstPass = false;
  VerificationCheckpoint? _checkpoint;
  _DevicePin? _verificationPin;
  final _writers = WriterLeases();
  bool get observer;
  bool get reloadOnly;
  bool _verificationBusy = false;
  int _activeWrites = 0;
  bool _switching = false;

  /// Between generate_test(start) and generate_test(name): mocks are
  /// recorded too.
  bool _recordingTest = false;
  TaskFlow _taskFlow = TaskFlow();
  _DevicePin? _taskDevice;

  /// Adds a step only the server sees (a mocked response) to the recording.
  Future<void> _noteTestStep(Map<String, dynamic> step) async {
    if (!_recordingTest) return;
    await _callExtensionRaw('ext.flutterpilot.testRecording', {
      'action': 'note',
      'step': jsonEncode(step),
    });
  }

  /// The route and what is tappable once the screen has settled, for a tool
  /// that waited or navigated (as tap_widget's response ends): field
  /// sessions followed 51 of 199 wait_for calls with get_app_summary. Empty
  /// for an app whose SDK predates `screenNow`.
  Future<String> _screenAfter({bool route = true}) async =>
      (await _screenAfterData(route: route)).text;

  /// As [_screenAfter], and the route the app is on, for a tool that returns
  /// it in a structured result.
  Future<({String text, String? route})> _screenAfterData({
    bool route = true,
  }) async {
    final res = await _callExtensionRaw('ext.flutterpilot.screenNow', {});
    if (res.isError) return (text: '', route: null);
    final current = (res.data?['postActionState'] as Map?)?['route']
        ?.toString();
    final named = route && current != null && current != 'Unknown';
    return (
      text:
          '${named ? '\nRoute: $current.' : ''}'
          '${_screenNow(res.data, memory: _activeContext?.screenMemory)}',
      route: current == null || current == 'Unknown' ? null : current,
    );
  }

  /// A review observes the completed action. It must never replay it or turn
  /// a failed screenshot into a failed tap (and a potentially unsafe retry).
  ToolFunction _withReview(ToolFunction run) => (args, extra) async {
    final screenshot = args['screenshot'] == true;
    final review = args['review'] == true;
    final context = _activeContext;
    final generation = context?.connectionGeneration;
    final result = await run(
      args.containsKey('screenshot')
          ? (Map.of(args)..remove('screenshot'))
          : args,
      extra,
    );
    if (!review && !screenshot) return result;
    // Never photograph a refused plan or an unavailable app. A failed
    // step or an evaluated wait can show what appeared instead.
    if (result.isError) {
      final summary = result.structuredContent;
      if ((summary?['failedStep'] == null && summary?['met'] != false) ||
          summary?['status'] == 'refused' ||
          summary?['status'] == 'unavailable') {
        return result;
      }
    }
    if (!review || result.isError) {
      bool sameApp() =>
          identical(context, _activeContext) &&
          generation == context?.connectionGeneration;
      try {
        if (sameApp() && await _hiddenPhoneRefusal() == null) {
          final shot = await _toolCallbacks['capture_screenshot']!({
            if (review) 'scale': 0.25,
          }, extra);
          final image = shot.content.whereType<ImageContent>().firstOrNull;
          if (sameApp() &&
              !shot.isError &&
              image != null &&
              (!review || image.data.length <= 256 * 1024)) {
            return keepingStructured(
              result,
              content: [
                ...result.content,
                image,
                if (!review) TextContent(text: 'Screen (0.5×)'),
              ],
            );
          }
        }
      } on Object {
        // Keep the original verdict even when the app disappears.
      }
      return keepingStructured(
        result,
        content: [
          ...result.content,
          TextContent(
            text:
                'Screenshot unavailable. Check capture_screenshot separately without repeating the action.',
          ),
        ],
      );
    }
    final content = [...result.content];
    Map<String, dynamic>? audit;
    try {
      if (_activeContext?.hasSdk == false) {
        content.add(
          TextContent(
            text: 'Design checks need fp_sdk. Showing the screen only.',
          ),
        );
        final shot = await _toolCallbacks['capture_screenshot']!({}, extra);
        content.addAll(shot.content);
      } else {
        final review = await SessionTrace.time(
          'review',
          () async => _toolCallbacks['audit_screen_health']!({
            'designQuality': true,
            'preview': true,
          }, extra),
        );
        audit = review.structuredContent;
        if (review.isError == true || audit?['incomplete'] != false) {
          content.add(TextContent(text: 'Screen review incomplete.'));
        }
        content.addAll(review.content);
      }
    } catch (error) {
      content.add(TextContent(text: 'Screen review unavailable. $error'));
    }
    return withVerdict(keepingStructured(result, content: content), {
      ...?result.structuredContent,
      'review': {
        'incomplete': audit?['incomplete'] != false,
        'findings': ?audit?['findings'],
      },
    });
  };

  /// Registers a tool. An unexpected exception becomes an error that names
  /// the tool and the cause — mcp_dart would replace it with a bare
  /// "Tool execution failed." and log the reason where the agent can't see it.
  RegisteredTool _tool(
    String name, {
    String? description,
    ToolInputSchema? inputSchema,
    required ToolFunction callback,
  }) {
    // An argument the tool doesn't have was dropped without a word:
    // get_network_logs(clear: true) answered with the logs and cleared
    // nothing (field test #280). Checked here so the tools that run other
    // tools (profile_action, run_on_devices, a leak-check cycle) refuse too.
    final properties = inputSchema?.properties?.keys ?? const <String>[];
    // Read once, at registration: the schema knows what each argument should
    // be, so a string sent for an array or a number for a string is brought to
    // its type here instead of throwing a cast error deep in a tool, which an
    // agent reads as "the app is busy, retry" (task 02).
    final argTypes = argTypesFromSchema(inputSchema?.toJson());
    final requiredArgs = inputSchema?.required ?? const <String>[];
    final known = knownToolArguments([
      ...properties,
      'deviceId', // refused with its own message in _registerTool
    ]);
    // The argument gate: an unknown name, a missing required argument, or a
    // value that cannot be brought to its schema type. Split out of [checked]
    // so the fuzz test (task 02 §D) can check every tool's arguments without
    // running its callback — some callbacks launch a build.
    ({Map<String, dynamic> args, String? problem}) gate(
      Map<String, dynamic> args, {
      bool schemaOnly = false,
    }) {
      args = withGuessedNames(args, properties);
      // Resolve aliases before type checks and before a chain picks its
      // in-app path. A missed selector on focus would dismiss the field.
      final aliases = switch (name) {
        'gesture_widget' => const {'target': 'key', 'selector': 'key'},
        'wait_for' => const {
          'expected': 'expectedValue',
          'expect': 'expectedValue',
        },
        'enter_text' => const {'clear_first': 'clearFirst'},
        _ => const <String, String>{},
      };
      for (final MapEntry(key: alias, value: key) in aliases.entries) {
        if (args[alias] == null) continue;
        if (args[key] != null && args[key] != args[alias]) {
          return (args: args, problem: 'Use one of $key and $alias.');
        }
        args = Map.of(args)
          ..[key] = args[alias]
          ..remove(alias);
      }
      final unknown = [
        for (final given in args.keys)
          if (!known.contains(given)) given,
      ];
      if (unknown.isNotEmpty) {
        return (
          args: args,
          problem:
              '$name has no ${unknown.map((a) => '"$a"').join(', ')} '
              'parameter${unknown.length == 1 ? '' : 's'}; nothing was '
              'done. ${properties.isEmpty ? 'It takes no arguments.' : 'It takes: ${properties.join(', ')}.'}',
        );
      }
      final checked = coerceArguments(
        name,
        args,
        argTypes,
        required: requiredArgs,
      );
      // Schema coercion is testable without a device. The second pass is
      // context-dependent and required for direct and nested dispatch.
      if (schemaOnly || checked.problem != null) return checked;
      if (name == 'gesture_widget') {
        final problem = gestureRequestError(checked.args);
        if (problem != null) return (args: checked.args, problem: problem);
      }
      final err = validateSdkArguments(
        name,
        checked.args,
        _activeContext?.sdkProtocol,
      );
      return (args: checked.args, problem: err);
    }

    Future<CallToolResult> checked(
      Map<String, dynamic> args,
      RequestHandlerExtra extra,
    ) async {
      final (args: coerced, problem: problem) = gate(args);
      if (problem != null) {
        final result = CallToolResult(
          isError: true,
          content: [TextContent(text: problem)],
        );
        if (name != 'wait_for') return result;
        return withVerdict(
          result,
          waitForVerdict(
            condition: 'none',
            met: false,
            waitedMs: 0,
            timeoutMs: 0,
            status: 'refused',
          ),
        );
      }
      // History must see the same argument names and types as dispatch.
      // Nested callbacks must not replace the outer call's arguments.
      _SessionCall.current?.arguments ??= coerced;
      return callback(withFormerNames(coerced), extra);
    }

    _toolCallbacks[name] = checked;
    _toolArgGates[name] = gate;
    return _allTools[name] = _registerTool(
      name,
      description: description,
      inputSchema: inputSchema,
      annotations: toolAnnotations(name),
      callback: checked,
    );
  }

  /// The connection is open, but nothing comes back over it.
  static CallToolResult _vmSilent(String tool) => CallToolResult(
    isError: true,
    content: [
      TextContent(
        text:
            'No answer from the app within the time limit: its VM service is '
            'connected but silent, which a busy or paused app is not. The '
            'device is frozen or cut off, or this computer is out of memory. '
            'Whether $tool reached the app is not known.',
      ),
    ],
  );

  /// A tool that got no answer from the app says what the app's UI isolate
  /// is doing instead (spinning in Dart code and where, paused in the
  /// debugger, blocked outside Dart, or idle).
  Future<CallToolResult> _withHangDiagnosis(CallToolResult result) async {
    final text = result.content
        .whereType<TextContent>()
        .map((c) => c.text)
        .join('\n');
    final context = _activeContext;
    final vm = context?.service;
    if (!isNoAnswer(text) ||
        vm == null ||
        context!.isWeb ||
        text.contains('connected but silent')) {
      return result;
    }
    try {
      final why = await () async {
        final isolates = (await vm.getVM()).isolates ?? const <IsolateRef>[];
        for (final ref in isolates) {
          final Isolate isolate;
          try {
            isolate = await vm
                .getIsolate(ref.id!)
                .timeout(const Duration(seconds: 2));
          } on TimeoutException {
            // Only the VM answered: this isolate takes no messages. The
            // Flutter UI isolate is the one named "main".
            if (ref.name == 'main' || isolates.length == 1) {
              return blockedOutsideDart;
            }
            continue;
          }
          final rpcs = isolate.extensionRPCs ?? const <String>[];
          if (!rpcs.any((r) => r.startsWith('ext.flutter.'))) continue;
          final root = appRootLibrary(isolate) ?? '';
          final package = RegExp(r'^package:[^/]+/').stringMatch(root);
          return diagnoseNoAnswer(
            vm,
            isolate,
            appUriPrefixes: [?package, 'file:'],
          );
        }
        return null;
      }().timeout(const Duration(seconds: 12));
      if (why == null) return result;
      return keepingStructured(
        result,
        isError: true,
        content: [
          ...result.content,
          TextContent(text: why),
        ],
      );
    } catch (_) {
      // The VM itself not answering is what the error already says.
      return result;
    }
  }

  /// A tool failing because the app is gone says why, when the OS
  /// recorded a native crash (ROADMAP §5.8).
  Future<CallToolResult> _withNativeCrash(CallToolResult result) async {
    final crash = await _nativeCrash?.current();
    if (crash == null) return result;
    return keepingStructured(
      result,
      isError: true,
      content: [
        ...result.content,
        TextContent(
          text:
              '${crash.describe()}\nFix the cause, then start the app again '
              '(flutter run); FlutterPilot reconnects by itself.',
        ),
      ],
    );
  }

  /// The pilot family's MCP `outputSchema`, or null when [name] is not one
  /// (task 07). The map is rendered from [structuredContracts], so the wire
  /// schema and the developer-side validator cannot drift.
  JsonObject? _pilotOutputSchema(String name) {
    final schema = structuredOutputSchemas[name];
    return schema == null ? null : JsonObject.fromJson(schema);
  }

  RegisteredTool _registerTool(
    String name, {
    String? description,
    ToolInputSchema? inputSchema,
    ToolAnnotations? annotations,
    required ToolFunction callback,
  }) => server.registerTool(
    name,
    description: description,
    inputSchema: inputSchema,
    annotations: annotations,
    // Task 07: the pilot families advertise a schema only behind the opt-in
    // flag; every other tool keeps the local-only contract.
    outputSchema: advertiseOutputSchemas ? _pilotOutputSchema(name) : null,
    callback: (args, extra) => SessionTrace.run(traceCalls, () async {
      // Only some tools used to take a per-call device, and most ignored it:
      // answering from another device than the one asked for is worse than
      // refusing.
      if (args.containsKey('deviceId')) {
        return CallToolResult(
          isError: true,
          content: [
            TextContent(
              text:
                  'Tools have no deviceId parameter: call '
                  'switch_device(id: "${args['deviceId']}") first; every tool '
                  'then targets that device.',
            ),
          ],
        );
      }
      if (traceCalls && !_sessionElapsed.isRunning) _sessionElapsed.start();
      final started = DateTime.now();
      String resultText(CallToolResult r) =>
          r.content.whereType<TextContent>().map((c) => c.text).join('\n');
      void log(CallToolResult result, [String? precomputedText]) {
        final text = precomputedText ?? resultText(result);
        final first = SessionTrace.passed && !_reportedFirstPass;
        if (first) _reportedFirstPass = true;
        _callLog?.record(
          name,
          ms: DateTime.now().difference(started).inMilliseconds,
          isError: result.isError == true,
          chars: text.length,
          error: text,
          bytes: traceCalls ? utf8.encode(text).length : null,
          repeat: SessionTrace.repeated,
          firstVerifiedMs: first ? _sessionElapsed.elapsedMilliseconds : null,
          timings: SessionTrace.current,
          platform: traceCalls ? _activeContext?.operatingSystem : null,
        );
      }

      try {
        if (rasterTools.contains(name)) {
          if (await _hiddenPhoneRefusal() case final refusal?) {
            log(refusal);
            return refusal;
          }
        }
        var result =
            await whileVmAnswers(
              name,
              _runSessionTool(name, args, extra, callback),
              ping: () => _activeContext?.isWeb == true
                  ? null
                  : _activeContext?.service?.getVM(),
            ) ??
            _vmSilent(name);
        var text = resultText(result);
        if (result.isError) {
          final isSilentOrDropped =
              isNoAnswer(text) ||
              text.contains('connection to the app dropped') ||
              text.contains('No active Flutter app connection') ||
              text.contains('Service has disappeared') ||
              text.contains('No running Flutter app found');
          if (isSilentOrDropped) {
            result = await _withPhoneState(result);
            if (_nativeCrash != null) result = await _withNativeCrash(result);
            result = await _withHangDiagnosis(result);
            text = resultText(result);
          }
        }
        log(result, text);
        final notes = [
          ?_activeContext?.lateErrors.after(name, text),
          ?_batchNudge.after(name, isError: result.isError, args: args),
        ];
        if (notes.isNotEmpty) {
          result = keepingStructured(
            result,
            content: [
              ...result.content,
              for (final note in notes) TextContent(text: note),
            ],
          );
        }
        // After the tip, so it is part of the text a structured-only client
        // shows; before the image scaling, which keeps the structured result.
        if (!advertiseOutputSchemas) result = withTextInStructured(result);
        final images = result.content.whereType<ImageContent>();
        if (!images.any((i) => i.data.length > maxImageBase64Chars)) {
          return result;
        }
        return keepingStructured(
          result,
          content: [
            for (final c in result.content)
              c is ImageContent
                  ? ImageContent(
                      data: fitBase64Png(c.data),
                      mimeType: c.mimeType,
                    )
                  : c,
            TextContent(text: '(Image scaled down to fit the size limit.)'),
          ],
        );
      } on TimeoutException {
        final result = await _withPhoneState(_vmSilent(name));
        log(result);
        return result;
      } catch (e) {
        log(
          CallToolResult(
            isError: true,
            content: [TextContent(text: '$name threw ${e.runtimeType}')],
          ),
        );
        // A type or format error is the arguments not matching the schema, not
        // a busy app: "retry" sends the agent round the same broken call
        // (task 02). coerceArguments catches these first, so this is the
        // safety net.
        final text = e is TypeError || e is FormatException
            ? "$name: the arguments do not match its schema. Call tools/list "
                  "to see $name's parameters; nothing was done."
            : '$name failed: $e. If the app was busy or reloading, retry; '
                  'call get_app_summary to check its state.';
        return CallToolResult(
          isError: true,
          content: [TextContent(text: text)],
        );
      }
    }),
  );

  McpServer get server;
  String get vmServiceUri;
  bool get allowDestructive;
  bool get allowRemoteConnections;
  String? get remoteAccessToken;
  VmService? get _vmService;
  bool get _isReconnecting;
  Queue<Map<String, dynamic>> get _eventBuffer;
  Queue<Map<String, dynamic>> get _debugLogBuffer;
  Future<void> get _nextDebugLog;
  void _clearDebugLogBuffer();
  Map<String, ScreenshotFrame> get _screenshotBaselines;
  int get _screenshotBaselineBytes;
  set _screenshotBaselineBytes(int value);
  SelfHealManager get _selfHealManager;
  FleetManager get _fleetManager;

  Future<bool> _connectWithUri([String? targetUri]);

  /// The VM service URI of the current connection (unredacted).
  String? get _connectedUri;

  /// Runtime state of the active device, once connected.
  DeviceRuntimeContext? get _activeContext;

  /// Recomputes which tools are listed (after the fleet changes).
  Future<void> _refreshToolVisibility();

  /// Emits `notifications/resources/updated` for [uri] when the client has
  /// subscribed to it, and does nothing otherwise (task 27).
  Future<void> notifyResourceUpdated(String uri);
  void _notifyResourceListChanged();

  /// The app attached or detached: the summary and the device fleet changed.
  void _notifyAppConnectionChanged() {
    unawaited(notifyResourceUpdated('flutterpilot://app/summary'));
    unawaited(notifyResourceUpdated('flutterpilot://devices'));
  }

  /// The app navigated: the summary, the widget tree and the current route
  /// changed.
  void _notifyRouteChanged() {
    unawaited(notifyResourceUpdated('flutterpilot://app/summary'));
    unawaited(notifyResourceUpdated('flutterpilot://app/widget-tree'));
    unawaited(notifyResourceUpdated('flutterpilot://app/routes/current'));
  }

  /// A new uncaught error or overflow: the error list and the summary changed.
  void _notifyErrorsChanged() {
    unawaited(notifyResourceUpdated('flutterpilot://app/errors'));
    unawaited(notifyResourceUpdated('flutterpilot://app/summary'));
  }

  /// A hot reload or restart: the app rebuilt its state, so the summary, the
  /// errors and the widget tree changed.
  void _notifyAppReloaded() {
    unawaited(notifyResourceUpdated('flutterpilot://app/summary'));
    unawaited(notifyResourceUpdated('flutterpilot://app/errors'));
    unawaited(notifyResourceUpdated('flutterpilot://app/widget-tree'));
  }

  bool _isAllowedConnectionUri(String rawUri);

  /// A device was registered under a new name: its runtime state follows.
  Future<void> _renameDeviceContext(String from, String to);

  /// Each registered device's connection state, by fleet name.
  Map<String, DeviceRuntimeContext> get _deviceContexts;

  Future<VmService?> _vmServiceForParameters(Map<String, dynamic> parameters);

  Future<DeviceRuntimeContext?> _deviceContextForParameters(
    Map<String, dynamic> parameters,
  );

  Future<_ExtensionResult> _callExtensionRaw(
    String extension,
    Map<String, dynamic> parameters,
  );

  void _registerAppTool({
    required String name,
    required String description,
    required String extension,
    Map<String, JsonSchema>? properties,
    List<String>? required,
    String Function(Map<String, dynamic> json)? formatResult,
    String Function(Map<String, dynamic> json, Map<String, dynamic> params)?
    formatResultWithParams,
  });

  /// Whether [name] is a Riverpod provider or a Bloc/Cubit ("riverpod" or
  /// "bloc"): the one whose plugin lists it, else the plugin the app has.
  Future<String> _stateTypeOf(String name) async {
    String? available;
    final lower = name.toLowerCase();
    for (final (type, ext) in [
      ('riverpod', 'ext.flutterpilot.getRiverpodStates'),
      ('bloc', 'ext.flutterpilot.getBlocStates'),
    ]) {
      final res = await _callExtensionRaw(ext, {});
      if (res.isError) continue;
      available ??= type;
      final states = res.data?['states'];
      if (states is Map) {
        if (states.containsKey(name)) return type;
        for (final k in states.keys) {
          if (k.toString().toLowerCase().contains(lower)) return type;
        }
      }
    }
    return available ?? 'riverpod';
  }

  /// The server and app setup as JSON (get_app_summary(setup: true)).
  Future<String> _setupReport();

  /// Awake/locked state of the physical phone the app runs on, or null.
  // ignore: unused_element_parameter
  Future<PhoneState?> _phoneState({bool fresh = false});

  Future<CallToolResult> _withPhoneState(CallToolResult result);

  /// How to get past a system dialog nothing here can tap, or null.
  Future<String?> _permissionDialogHint();

  /// Makes the Android `adb forward` to the VM service again if it was
  /// dropped (unplugged cable, adb restarted); true when it did.
  // ignore: unused_element
  Future<bool> _restoreAdbForward();

  /// The VM service URI of an Android app whose `flutter run` is gone, from
  /// logcat, with its port forwarded; null if it cannot be found.
  // ignore: unused_element
  Future<String?> _adoptAndroidApp();

  /// An error result when [name] would draw the screen of a phone that is
  /// off or locked, else null.
  Future<CallToolResult?> _hiddenPhoneRefusal();

  Future<void> _resizeHeadless(
    DeviceRuntimeContext context,
    ({int width, int height}) size,
  );

  /// Resizes the desktop app window to `WIDTHxHEIGHT` via the host OS.
  Future<({String line, bool failed})> _setWindowSize(
    Map<String, dynamic> p,
    String value,
  );

  /// Removes the adb forward this server made, if any.
  // ignore: unused_element
  Future<void> _removeOwnForwards();

  /// The physical iPhone and bundle id behind the connection, if it is one.
  // ignore: unused_element
  ({String device, String bundleId})? get _iosDeviceApp;

  /// How the last lost connection was restored, said once in the summary.
  String? _connectionNote;

  /// Returns an MCP error for an operation that mutates app data when the
  /// server was not explicitly started with --allow-destructive.
  CallToolResult _destructiveOperationDenied();
}

/// FlutterPilot MCP Server — bridges AI agents to a running Flutter app.
class FlutterPilotServer extends _FlutterPilotServerBase
    with
        _AppInspectionToolsMixin,
        _UiAutomationToolsMixin,
        _NativeAutomationToolsMixin,
        _NavigationToolsMixin,
        _ScreenshotToolsMixin,
        _SelfHealToolsMixin,
        _LaunchToolsMixin,
        _StateManagementToolsMixin,
        _TestingToolsMixin,
        _DevtoolsToolsMixin,
        _TestGenerationToolsMixin,
        _ScenarioToolsMixin,
        _VerificationToolsMixin,
        _PluginIntegrationToolsMixin,
        _ResourcesMixin,
        _PromptsMixin {
  @override
  final McpServer server;
  @override
  final bool observer;

  /// Only hot_reload may change the app, beside whichever agent holds the
  /// writer lease: what pressing `r` in the terminal does (`fp check`).
  @override
  final bool reloadOnly;
  String? _vmServiceUri;
  @override
  String get vmServiceUri => _redactVmServiceUri(_vmServiceUri ?? '');
  @override
  final bool allowDestructive;
  @override
  final bool allowRemoteConnections;
  @override
  final String? remoteAccessToken;

  /// `-p`: the only place to look for the app when given.
  final Directory? _explicitProjectRoot;

  /// The MCP client's workspace folders (`roots/list`), searched with the
  /// working directory when no `-p` was given.
  List<Directory> _clientRoots = const [];

  Directory get _projectRoot => _explicitProjectRoot ?? Directory.current;

  /// `--no-call-log` (or FLUTTERPILOT_NO_CALL_LOG) turns the log off.
  final bool callLog;
  @override
  final bool traceCalls;

  @override
  late final CallLog? _callLog = callLog
      ? CallLog.inProject(_projectRoot)
      : null;

  @override
  List<Directory> get _discoveryRoots => _explicitProjectRoot != null
      ? [_explicitProjectRoot]
      : [Directory.current, ..._clientRoots];
  @override
  VmService? _vmService;
  @override
  final Queue<Map<String, dynamic>> _eventBuffer = Queue();
  final Queue<int> _eventSizes = Queue(); // of each entry of _eventBuffer
  int _eventBufferBytes = 0;
  @override
  final Queue<Map<String, dynamic>> _debugLogBuffer = Queue();
  final Queue<int> _debugLogSizes = Queue(); // of each of _debugLogBuffer
  int _debugLogBufferBytes = 0;

  Completer<void>? _logArrival;

  /// Completes when the next console line arrives.
  @override
  Future<void> get _nextDebugLog => (_logArrival ??= Completer<void>()).future;
  @override
  late final SelfHealManager _selfHealManager;
  @override
  late final FleetManager _fleetManager = FleetManager();
  @override
  final Map<String, ScreenshotFrame> _screenshotBaselines = {};
  @override
  int _screenshotBaselineBytes = 0;

  // Reconnection state
  @override
  bool _isReconnecting = false;
  bool _disposed = false;

  /// True from [start] until the first VM-service connection attempt settles.
  ///
  /// [start] now brings the MCP transport up before discovery (task 09), so
  /// for a short window there may be no app *yet* — not none. While this is
  /// true an app-scoped call answers "connecting" (a retryable
  /// [ErrorCategory.reconnecting]) instead of a premature "no app found",
  /// which a client could read as a dead app rather than a starting one.
  bool _initialConnectPending = false;
  Future<void>? _initialConnectFuture;

  /// Test-only: replaces [start]'s background VM-service connection, so a test
  /// can hold the first connection pending and observe the "connecting" answer
  /// (task 09). Null in production.
  @visibleForTesting
  final Future<void> Function()? debugInitialConnect;
  Timer? _reconnectTimer;
  Duration _currentBackoff = const Duration(seconds: 1);
  static const Duration _minBackoff = Duration(seconds: 1);
  static const Duration _maxBackoff = Duration(seconds: 30);
  static final Random _random = Random();
  int _connectionGeneration = 0;
  int _nextOperationId = 0;
  @override
  final Map<String, DeviceRuntimeContext> _deviceContexts = {};

  /// Lists every tool from the start and never changes the list
  /// (`--static-tools`): for MCP clients that don't fetch it again after
  /// `tools/list_changed` and would keep a stale one. A tool that can't
  /// work on the connected app says why when called. The docs generator
  /// sets FLUTTERPILOT_LIST_ALL_TOOLS for the same list.
  @override
  final bool staticTools;

  /// Which tools are listed (`--tools core|all`): a client that counts tools
  /// across servers asks for [ToolProfile.core] and gets [coreTools].
  @override
  final ToolProfile toolProfile;

  /// Whether the task-07 pilot families advertise an MCP `outputSchema`
  /// (`--output-schemas`, off by default).
  ///
  /// Off because the spec gates advertisement on a demonstrated client benefit
  /// (§11) and none exists here — not for budget reasons: the model-facing
  /// projection the budgets measure does not move, while the client wire list
  /// grows by the measured 1,256 B for both schemas. Reversible: one flag.
  @override
  final bool advertiseOutputSchemas;

  FlutterPilotServer({
    String? vmServiceUri,
    this.observer = false,
    this.reloadOnly = false,
    this.allowDestructive = false,
    this.allowRemoteConnections = false,
    this.remoteAccessToken,
    Directory? projectRoot,
    bool staticTools = false,
    this.toolProfile = ToolProfile.all,
    bool callLog = true,
    this.traceCalls = false,
    this.debugInitialConnect,
    this.advertiseOutputSchemas = false,
  }) : callLog =
           callLog && Platform.environment['FLUTTERPILOT_NO_CALL_LOG'] == null,
       staticTools =
           staticTools ||
           Platform.environment['FLUTTERPILOT_LIST_ALL_TOOLS'] != null,
       _vmServiceUri = vmServiceUri,
       _explicitProjectRoot = projectRoot,
       server = McpServer(
         Implementation(name: 'FlutterPilot', version: '0.2.2'),
         options: McpServerOptions(
           capabilities: ServerCapabilities(
             tools: ServerCapabilitiesTools(listChanged: true),
             // Standard MCP resources (task 16): list_changed tells clients to
             // re-read after a connect/disconnect; subscribe is declared so a
             // client may subscribe to a resource it attaches.
             resources: ServerCapabilitiesResources(
               listChanged: true,
               subscribe: true,
             ),
           ),
           instructions: serverInstructions,
         ),
       ) {
    _selfHealManager = SelfHealManager(server: server);
    _registerTools();
    _registerPrompts();
    _registerResources();
    server.server.oninitialized = () => unawaited(_refreshClientRoots());
    server.server.setNotificationHandler<JsonRpcRootsListChangedNotification>(
      Method.notificationsRootsListChanged,
      (_) => _refreshClientRoots(),
      (params, meta) => JsonRpcRootsListChangedNotification.fromJson({
        'jsonrpc': jsonRpcVersion,
        'method': Method.notificationsRootsListChanged,
        'params': ?params,
      }),
    );
  }

  /// Reads the client's workspace folders and, if no app is connected yet,
  /// looks for one there — so the server finds the app without `-p` even
  /// when the client starts it outside the project.
  Future<void> _refreshClientRoots() async {
    if (_explicitProjectRoot != null ||
        server.server.getClientCapabilities()?.roots == null) {
      return;
    }
    try {
      final result = await server.server.listRoots();
      _clientRoots = [
        for (final root in result.roots)
          if (Uri.tryParse(root.uri) case final uri? when uri.scheme == 'file')
            Directory.fromUri(uri),
      ];
      _log.info(
        'Workspace roots: ${_clientRoots.map((d) => d.path).join(', ')}',
      );
    } catch (e) {
      _log.fine('roots/list failed: $e');
      return;
    }
    if (_vmService == null && (_vmServiceUri?.isEmpty ?? true)) {
      try {
        await _connectToVmService();
      } catch (e) {
        _log.fine('Connect after roots/list failed: $e');
      }
    }
  }

  /// Starts the MCP transport, then connects to the app in the background.
  ///
  /// The order matters (task 09): `initialize` and `tools/list` are what a
  /// client waits on before it can do anything, and awaiting a blocking VM
  /// discovery used to delay them by the whole connection attempt (measured
  /// ~2.1 s against an unreachable endpoint). The transport now comes first
  /// and the connection runs behind it; until it settles, an app-scoped call
  /// answers "connecting" rather than a premature "no app"
  /// ([_initialConnectPending]).
  ///
  /// [transport] is for tests (an in-process pipe); production uses stdio.
  Future<void> start({Transport? transport}) async {
    _initialConnectPending = true;
    await server.connect(transport ?? StdioServerTransport());
    _recordListedTools();
    _log.info('FlutterPilot MCP Server started 🚀');
    _initialConnectFuture = _initialConnect();
    unawaited(_initialConnectFuture);
  }

  /// The background first connection. A failure is logged, never fatal: the
  /// server is already serving and its tools explain a missing app.
  Future<void> _initialConnect() async {
    try {
      await (debugInitialConnect ?? _connectToVmService).call();
    } catch (e) {
      _log.warning('Initial VM Service connection skipped: $e');
    } finally {
      _initialConnectPending = false;
    }
  }

  // ---------------------------------------------------------------------------
  // VM Service connection & reconnection
  // ---------------------------------------------------------------------------

  @override
  String? get _connectedUri => _vmService == null ? null : _vmServiceUri;

  @override
  DeviceRuntimeContext? get _activeContext =>
      _deviceContexts[Zone.current[_pinnedDevice] as String? ??
          _fleetManager.activeDeviceId ??
          'default'];

  @override
  Future<void> _renameDeviceContext(String from, String to) async {
    final context = _deviceContexts.remove(from);
    if (context == null) return;
    await _deviceContexts.remove(to)?.dispose();
    _deviceContexts[to] = context..deviceId = to;
  }

  @override
  Future<bool> _connectWithUri([String? targetUri]) async {
    if (targetUri != null && targetUri.isNotEmpty) {
      targetUri = normalizeVmServiceUri(targetUri) ?? targetUri;
      if (!_isAllowedConnectionUri(targetUri)) {
        _log.warning(
          'Blocked remote VM Service URI; enable allowRemoteConnections to connect.',
        );
        return false;
      }
      _vmServiceUri = targetUri;
    }
    if (_vmServiceUri == null || _vmServiceUri!.isEmpty) {
      _log.info('Auto-discovering running Flutter app...');
      final discovered = await VmDiscoveryService.discover(
        roots: _discoveryRoots,
      );
      if (discovered != null) {
        _vmServiceUri = discovered;
        _log.info('Discovered VM Service: $_vmServiceUri');
      } else {
        return false;
      }
    }
    try {
      await _connectToVmService();
      return _vmService != null;
    } catch (e) {
      _log.warning('Failed to connect to VM Service: $e');
      return false;
    }
  }

  Future<void>? _connecting;

  @override
  Future<void>? _sdkExtensionsReady;

  /// Right after launch (notably on web, via DWDS) the app may not have
  /// registered FlutterPilot's extensions yet. Wait for them once per
  /// connection, at most 5 s, instead of misreporting "Zero-Code mode" or
  /// "not registered" for the first calls. Only apps without the SDK that
  /// just started pay the wait: an isolate running for over 10 s has
  /// registered everything it will.
  /// Returns whether the SDK is installed, or null when the check failed.
  static Future<bool?> _waitForSdkExtensions(VmService vm) async {
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (DateTime.now().isBefore(deadline)) {
      try {
        final isolates = (await vm.getVM()).isolates ?? const <IsolateRef>[];
        var settled = isolates.isNotEmpty;
        for (final ref in isolates) {
          final isolate = await vm.getIsolate(ref.id!);
          final rpcs = isolate.extensionRPCs ?? const <String>[];
          if (rpcs.any((e) => e.startsWith('ext.flutterpilot.'))) {
            return true;
          }
          var firstFrame = false;
          if (rpcs.contains('ext.flutter.didSendFirstFrameEvent')) {
            try {
              final res = await vm
                  .callServiceExtension(
                    'ext.flutter.didSendFirstFrameEvent',
                    isolateId: ref.id!,
                  )
                  .timeout(const Duration(seconds: 2));
              firstFrame = res.json?['enabled'] == 'true';
            } catch (_) {}
          }
          final started = isolate.startTime;
          settled &=
              firstFrame ||
              (started != null &&
                  DateTime.now().millisecondsSinceEpoch - started > 3000);
        }
        if (settled) return false;
      } catch (_) {
        return null; // Connection trouble is reported by the call itself.
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    return false;
  }

  /// The protocol number of the app's SDK: 1 when it has no
  /// `ext.flutterpilot.protocol` (an SDK from before the number), null when
  /// it could not be asked.
  static Future<int?> _readSdkProtocol(VmService vm) async {
    try {
      for (final ref in (await vm.getVM()).isolates ?? const <IsolateRef>[]) {
        final rpcs = (await vm.getIsolate(ref.id!)).extensionRPCs ?? const [];
        if (!rpcs.any((r) => r.startsWith('ext.flutterpilot.'))) continue;
        if (!rpcs.contains('ext.flutterpilot.protocol')) {
          // Protocol 2 shipped a few commits before the number did: an SDK
          // with its extension is at 2.
          return rpcs.contains('ext.flutterpilot.screenNow') ? 2 : 1;
        }
        final res = await vm
            .callServiceExtension(
              'ext.flutterpilot.protocol',
              isolateId: ref.id,
            )
            .timeout(const Duration(seconds: 3));
        return (res.json?['protocol'] as num?)?.toInt() ?? 1;
      }
    } catch (_) {}
    return null;
  }

  /// Tool calls and the reconnect timer can both trigger a connect; share one
  /// attempt so they never race into two live connections.
  Future<void> _connectToVmService() => _connecting ??= _doConnectToVmService()
      .whenComplete(() => _connecting = null);

  Future<void> _doConnectToVmService() async {
    if (_disposed) return;
    if (_vmServiceUri == null || _vmServiceUri!.isEmpty) {
      final discovered = await VmDiscoveryService.discover(
        roots: _discoveryRoots,
      );
      if (discovered != null) {
        _vmServiceUri = discovered;
      } else {
        _log.info(
          'No running Flutter app found yet. ${VmDiscoveryService.howToStart}',
        );
        return;
      }
    }
    // Discovery and CLI flags may yield the http:// form flutter run prints.
    _vmServiceUri = normalizeVmServiceUri(_vmServiceUri!) ?? _vmServiceUri;
    if (!_isAllowedConnectionUri(_vmServiceUri!)) {
      _log.warning(
        'Blocked remote VM Service URI; enable allowRemoteConnections to connect.',
      );
      return;
    }
    _log.info(
      'Connecting to VM Service: ${_redactVmServiceUri(_vmServiceUri!)}',
    );

    try {
      _vmService = await connectVmService(_vmServiceUri!);
    } catch (_) {
      if (_flow != null) rethrow; // Never adopt another app in a worker.
      // The phone's forward on this Mac may just be gone (cable replugged,
      // adb restarted) while the app still runs: make it again.
      var restored = false;
      if (await _restoreAdbForward()) {
        try {
          _vmService = await connectVmService(_vmServiceUri!);
          _connectionNote =
              'The connection to the phone had dropped (the adb forward was '
              'gone); it was made again and the app kept its state.';
          restored = true;
        } catch (_) {}
      }
      if (!restored) {
        if (await _adoptAndroidApp() case final adopted?) {
          try {
            final adoptedService = await connectVmService(adopted);
            _vmService = adoptedService;
            _vmServiceUri = adopted;
            _connectionNote =
                '`flutter run` was gone (hot reload and launch_app need it: '
                'start the app again for those), but the app kept running; '
                'FlutterPilot connected to it directly.';
            restored = true;
          } catch (_) {}
        }
      }
      if (!restored) {
        // The app was most likely restarted on a new port: rediscover it
        // instead of retrying a dead URI forever.
        final found = await VmDiscoveryService.discover(roots: _discoveryRoots);
        final discovered = found == null ? null : normalizeVmServiceUri(found);
        final owner = discovered == null
            ? null
            : _fleetManager.idForUri(discovered);
        if (discovered == null ||
            discovered == _vmServiceUri ||
            !_isAllowedConnectionUri(discovered) ||
            // Another registered device's app, not this one restarted.
            (owner != null && owner != _fleetManager.activeDeviceId)) {
          rethrow;
        }
        _log.info('App restarted; rediscovered VM Service.');
        _vmServiceUri = discovered;
        _vmService = await connectVmService(discovered);
      }
    }
    if (_disposed) {
      // The transport now comes up before the first connection (task 09), so a
      // shutdown can land while that attempt is still in flight. Do not adopt —
      // and do not leak — a connection nobody will use.
      final orphan = _vmService;
      _vmService = null;
      _vmServiceUri = null;
      await orphan?.dispose();
      return;
    }
    _log.info(
      'Connected to VM Service at ${_redactVmServiceUri(_vmServiceUri!)}',
    );
    _connectionGeneration++;
    // Also refreshes the entry after the app restarted on a new port, so
    // list_connected_devices / switch_device never hold a dead URI.
    _fleetManager.registerDevice(
      _fleetManager.activeDeviceId ?? 'default',
      _vmServiceUri!,
    );
    final activeDevice = _fleetManager.activeDeviceId ?? 'default';
    final activeContext =
        _deviceContexts[activeDevice] ??
        DeviceRuntimeContext(deviceId: activeDevice, uri: _vmServiceUri!);
    if (activeContext.service != null &&
        !identical(activeContext.service, _vmService)) {
      await activeContext.dispose();
    }
    activeContext.uri = _vmServiceUri!;
    activeContext.resetIdentity();
    _deviceContexts[activeDevice] = activeContext;
    activeContext.service = _vmService;
    activeContext.resetMainIsolate();
    activeContext.connectionGeneration = _connectionGeneration;
    activeContext.hasSdk = null;
    activeContext.lifecycle = null;
    activeContext.zeroCodeErrors.clear();
    final checkedService = _vmService!;
    // A guard owns a debug shell on a known platform. Its app cannot
    // register the SDK until launch_app opens the gate. Avoid polling it
    // here and fetching the library list again for platform discovery.
    if (_flow is _GuardShell) {
      activeContext.operatingSystem = headless;
      activeContext.buildMode = BuildMode.debug;
      await _setupEventStreaming(activeContext);
      return;
    }
    _sdkExtensionsReady = _waitForSdkExtensions(checkedService).then((
      found,
    ) async {
      if (!identical(activeContext.service, checkedService)) return;
      activeContext.hasSdk = found;
      if (found != null) _refreshToolVisibility();
      if (found != true) return;
      final protocol = await _readSdkProtocol(checkedService);
      if (identical(activeContext.service, checkedService)) {
        activeContext.sdkProtocol = protocol;
      }
    });
    try {
      _nativeCrash = null;
      final vm = await _vmService!.getVM();
      final platform = await appPlatform(_vmService!, vm);
      activeContext.operatingSystem = platform;
      activeContext.identify(vm);
      activeContext.targetCPU = vm.targetCPU;
      try {
        activeContext.buildMode = buildModeFromFlags(
          (await _vmService!.getFlagList()).flags ?? const [],
        );
        _scheduleToolVisibility();
      } catch (_) {}
      await _updateNativeToolVisibility(platform, pid: vm.pid);
      _crashTarget = vm.pid == null || platform == null
          ? null
          : CrashTarget(
              pid: vm.pid!,
              operatingSystem: platform,
              since: DateTime.now(),
              simulatorUdid: _simulatorApp?.udid,
              iosDevice: _iosDeviceApp?.device,
              adbSerial: vm.operatingSystem == 'android'
                  ? await _androidSerial(null)
                  : null,
            );
    } catch (_) {
      // Visibility is best-effort; the tools still explain themselves.
    }

    _currentBackoff = _minBackoff;
    _reconnectTimer?.cancel();
    _isReconnecting = false;

    // ignore: unawaited_futures
    final connectedService = _vmService!;
    connectedService.onDone
        .then((_) {
          // A replaced connection closing is expected; only react to the live one.
          if (_disposed || !identical(_vmService, connectedService)) return;
          _log.warning('VM Service connection lost');
          _scheduleReconnect();
        })
        .catchError((Object e) {
          if (_disposed || !identical(_vmService, connectedService)) return;
          _log.warning('Error in VM Service done handler: $e');
          _scheduleReconnect();
        });

    await _setupEventStreaming(activeContext);
    // A resource attached before this connection may now answer: tell clients
    // to re-read (task 16).
    _notifyResourceListChanged();
    // A subscriber is pushed the new state instead of polling (task 27).
    _notifyAppConnectionChanged();
  }

  @override
  bool _isAllowedConnectionUri(String rawUri) {
    final uri = Uri.tryParse(rawUri);
    final host = uri?.host.toLowerCase();
    final local =
        host == 'localhost' ||
        host == '127.0.0.1' ||
        host == '::1' ||
        host == '[::1]';
    if (local) return true;
    if (!allowRemoteConnections || uri == null) return false;
    // Dart VM service authentication is carried in the URI path token.
    // Refuse remote endpoints without one, even when remote access is enabled.
    final hasVmToken = uri.pathSegments.any((segment) => segment.isNotEmpty);
    if (!hasVmToken) return false;
    if (remoteAccessToken == null || remoteAccessToken!.isEmpty) return true;
    return uri.pathSegments
        .map(Uri.decodeComponent)
        .contains(remoteAccessToken);
  }

  static String _redactVmServiceUri(String rawUri) {
    final uri = Uri.tryParse(rawUri);
    if (uri == null || uri.pathSegments.isEmpty) return rawUri;
    return uri.replace(path: '/<redacted>').toString();
  }

  void _scheduleReconnect() {
    // However the loss was noticed (the socket closing, or a call failing
    // first), find out whether the app crashed; once per connection.
    final target = _crashTarget;
    if (target != null && _nativeCrash == null && !_disposed) {
      _nativeCrash = NativeCrashWatch(target);
    }
    if (_isReconnecting || _disposed) return;
    _isReconnecting = true;
    _vmService = null;
    final activeContext =
        _deviceContexts[_fleetManager.activeDeviceId ?? 'default'];
    if (activeContext != null) {
      activeContext.cachedMainIsolateId = null;
      activeContext.service = null;
      activeContext.connectionGeneration++;
    }
    // The app-scoped resources fall back to their "not connected" message now
    // (task 16).
    _notifyResourceListChanged();
    // Subscribers are pushed that fallback (task 27).
    _notifyAppConnectionChanged();
    _attemptReconnect();
  }

  void _attemptReconnect() {
    if (_disposed || _flow != null) return;

    final jitter =
        (_currentBackoff.inMilliseconds * 0.25 * (2 * _random.nextDouble() - 1))
            .round();
    final delay = Duration(
      milliseconds: _currentBackoff.inMilliseconds + jitter,
    );

    _log.info(
      'Reconnecting to VM Service in ${delay.inMilliseconds}ms '
      '(backoff: ${_currentBackoff.inSeconds}s)',
    );

    _reconnectTimer = Timer(delay, () async {
      if (_disposed) return;
      try {
        await _connectToVmService();
        _isReconnecting = false;
        _log.info('VM Service reconnected successfully');
      } catch (e) {
        _log.warning('Reconnection attempt failed', e);
        _currentBackoff = Duration(
          milliseconds: (_currentBackoff.inMilliseconds * 2).clamp(
            _minBackoff.inMilliseconds,
            _maxBackoff.inMilliseconds,
          ),
        );
        _attemptReconnect();
      }
    });
  }

  // ---------------------------------------------------------------------------
  // Event streaming
  // ---------------------------------------------------------------------------

  Future<void> _setupEventStreaming(DeviceRuntimeContext context) async {
    final service = context.service;
    if (service == null) return;

    await context.extensionEvents?.cancel();
    context.extensionEvents = null;
    await context.loggingEvents?.cancel();
    context.loggingEvents = null;
    await context.stdoutEvents?.cancel();
    context.stdoutEvents = null;
    await context.serviceEvents?.cancel();
    context.serviceEvents = null;
    await context.isolateEvents?.cancel();
    context.isolateEvents = null;
    await context.debugEvents?.cancel();
    context.debugEvents = null;
    context.registeredServices.clear();

    // The VM service replays ServiceRegistered for already-registered services
    // (flutter_tools' reloadSources/hotRestart) right after subscribing, so
    // attach the listener before streamListen or those events are dropped.
    try {
      context.serviceEvents = service.onServiceEvent.listen((Event event) {
        final name = event.service;
        if (name == null) return;
        if (event.kind == EventKind.kServiceRegistered &&
            event.method != null) {
          context.registeredServices[name] = event.method!;
        } else if (event.kind == EventKind.kServiceUnregistered) {
          context.registeredServices.remove(name);
        }
      });
      await service.streamListen(EventStreams.kService);
    } catch (e) {
      _log.fine('Could not subscribe to Service stream: $e');
    }

    // The SDK's extensions can register after the connect-time check (slow
    // web startup, or a restart after "flutterpilot init"): list its tools then.
    try {
      context.isolateEvents = service.onIsolateEvent.listen((Event event) {
        if (!identical(context.service, service)) return;
        // Hot restart starts a new isolate; the SDK's error buffer resets
        // with it, so the zero-code one does too.
        if (event.kind == EventKind.kIsolateStart) {
          context.zeroCodeErrors.clear();
          context.freshnessSource.reset();
        }
        // A restart from the terminal or the IDE ends the isolate calls go to;
        // the next one looks up its successor.
        if (event.kind == EventKind.kIsolateExit) {
          if (_flow case final _GuardShell shell) shell.lostIsolate = true;
          final gone = event.isolate?.id;
          if (gone != null && gone == context.cachedMainIsolateId) {
            context.resetMainIsolate();
          }
          _appRootByIsolate[service]?.remove(gone);
        }
        // A reload from the terminal or the IDE counts like one of ours.
        if (event.kind == EventKind.kIsolateReload) {
          context.lastReload = DateTime.now();
        }
        // Either way the app's state was rebuilt: push it to subscribers
        // (task 27).
        if (event.kind == EventKind.kIsolateStart ||
            event.kind == EventKind.kIsolateReload) {
          context.interactiveElements.reset();
          _notifyAppReloaded();
        }
        // Plugins register when the app sets them up (after Firebase init,
        // a first Dio, ...): list their tools then.
        if (event.kind == EventKind.kServiceExtensionAdded &&
            (event.extensionRPC?.startsWith('ext.flutterpilot.') ?? false)) {
          context.hasSdk = true;
          if (_flow case final _GuardShell shell) {
            if (event.isolate?.id == shell.mainId && !shell.sdk.isCompleted) {
              shell.sdk.complete();
            }
          }
          if (identical(context, _activeContext)) _scheduleToolVisibility();
        }
      });
      await service.streamListen(EventStreams.kIsolate);
      if (_flow case final _GuardShell shell) shell.listening = true;
    } catch (e) {
      _log.fine('Could not subscribe to Isolate stream: $e');
    }

    // An app stopped at a breakpoint answers nothing: every call would wait
    // out its timeout before saying so. Remember the pause as it happens.
    try {
      context.debugEvents = service.onDebugEvent.listen((Event event) {
        switch (event.kind) {
          case EventKind.kPauseBreakpoint ||
              EventKind.kPauseException ||
              EventKind.kPauseStart ||
              EventKind.kPauseExit ||
              EventKind.kPausePostRequest:
            context.pausedIsolateId = event.isolate?.id;
            context.pauses.add(null);
          case EventKind.kResume:
            if (event.isolate?.id == context.pausedIsolateId) {
              context.pausedIsolateId = null;
            }
        }
      });
      await service.streamListen(EventStreams.kDebug);
    } catch (e) {
      _log.fine('Could not subscribe to Debug stream: $e');
    }

    try {
      await service.streamListen(EventStreams.kExtension);
      context.extensionEvents = service.onExtensionEvent.listen(
        (Event event) async {
          try {
            final timestamp = DateTime.now().toIso8601String();
            if (event.extensionKind == 'ext.flutterpilot.error') {
              final data = event.extensionData?.data;
              final exception =
                  data?['exception']?.toString() ?? 'Unknown Exception';
              final severity = data?['severity']?.toString() ?? 'error';
              _appendEvent({
                'type': 'error',
                'timestamp': timestamp,
                'data': data,
              }, deviceId: context.deviceId);
              if (severity != 'warning') {
                context.lateErrors.add(exception);
                if (_flow case final _GuardShell shell) {
                  shell.startupError = true;
                }
              }
              // Subscribers get the new error list and summary pushed (task 27).
              _notifyErrorsChanged();

              // Disposable flow shells read the error buffer directly.
              // They have no MCP client to receive a proactive alert.
              if (_flow != null) return;
              await _selfHealManager.handleCrash(
                exception: exception,
                severity: severity,
                deviceId: context.deviceId,
              );
            } else if (event.extensionKind == 'Flutter.Error' &&
                context.hasSdk != true) {
              // Without the SDK, Flutter's structured errors are the only
              // error source (on by default in debug builds, except web).
              final data = event.extensionData?.data;
              if (data == null) return;
              final error = errorFromFlutterErrorEvent(data, DateTime.now());
              context.zeroCodeErrors.add(error);
              if (context.zeroCodeErrors.length > 50) {
                context.zeroCodeErrors.removeAt(0);
              }
              if (context.hasSdk == false) {
                context.lateErrors.add('${error['exception']}');
                _appendEvent({
                  'type': 'error',
                  'timestamp': timestamp,
                  'data': error,
                }, deviceId: context.deviceId);
              }
              // A zero-code error is an app update too (task 27).
              _notifyErrorsChanged();
            } else if (event.extensionKind == 'ext.flutterpilot.lifecycle') {
              context.lifecycle = event.extensionData?.data['state']
                  ?.toString();
            }
          } catch (e) {
            _log.warning('Error processing extension event: $e');
          }
        },
        onError: (Object error) {
          _log.warning('Extension event stream error', error);
        },
        onDone: () {
          if (!identical(context.service, service)) return;
          _log.info('Extension event stream closed');
          context.service = null;
          context.connectionGeneration++;
          if (context.deviceId == _fleetManager.activeDeviceId) {
            _vmService = null;
          }
          if (!_disposed && context.deviceId == _fleetManager.activeDeviceId) {
            _scheduleReconnect();
          }
        },
      );
    } catch (e) {
      _log.warning('Could not subscribe to extension stream', e);
    }

    try {
      await service.streamListen(EventStreams.kLogging);
      context.loggingEvents = service.onLoggingEvent.listen(
        (Event event) {
          final record = event.logRecord;
          if (record == null) return;
          _appendDebugLog(
            message: record.message?.valueAsString ?? '',
            level: _levelToString(record.level ?? 0),
            logger: record.loggerName?.valueAsString ?? '',
            timestamp: DateTime.now().toIso8601String(),
            deviceId: context.deviceId,
          );
        },
        onError: (Object error) {
          _log.fine('Logging stream error: $error');
        },
      );
    } catch (e) {
      _log.fine(
        'Could not subscribe to Logging stream (may not be available): $e',
      );
    }

    try {
      await service.streamListen(EventStreams.kStdout);
      context.stdoutEvents = service.onStdoutEvent.listen(
        (Event event) {
          final bytes = event.bytes;
          if (bytes == null || bytes.isEmpty) return;
          final raw = utf8
              .decode(base64.decode(bytes), allowMalformed: true)
              .trim();
          if (raw.isEmpty) return;
          _appendDebugLog(
            message: raw,
            level: 'info',
            logger: 'stdout',
            timestamp: DateTime.now().toIso8601String(),
            deviceId: context.deviceId,
          );
        },
        onError: (Object error) {
          _log.fine('Stdout stream error: $error');
        },
      );
    } catch (e) {
      _log.fine(
        'Could not subscribe to Stdout stream (may not be available): $e',
      );
    }
  }

  void _appendDebugLog({
    required String message,
    required String level,
    required String logger,
    required String timestamp,
    String? deviceId,
  }) {
    final device = deviceId ?? _fleetManager.activeDeviceId ?? 'default';
    // The line before it from the same source, as printed: a masked line
    // still ends in the name of what it leaves to this one.
    final previous = _debugLogBuffer.lastOrNull;
    final entry = <String, dynamic>{
      'deviceId': device,
      'timestamp': timestamp,
      'level': level,
      'logger': logger,
      // App output may print credentials (security review).
      'message': Redaction.line(
        message,
        previous:
            previous?['logger'] == logger && previous?['deviceId'] == device
            ? previous!['message'] as String
            : null,
      ),
    };
    final size = _entryBytes(entry);
    _debugLogBuffer.add(entry);
    _debugLogSizes.add(size);
    _debugLogBufferBytes += size;
    _trimDebugLogBuffer();
    _logArrival?.complete();
    _logArrival = null;
  }

  void _appendEvent(Map<String, dynamic> entry, {String? deviceId}) {
    final deviceEntry = <String, dynamic>{
      'deviceId': deviceId ?? _fleetManager.activeDeviceId ?? 'default',
      ...entry,
    };
    final size = _entryBytes(deviceEntry);
    _eventBuffer.add(deviceEntry);
    _eventSizes.add(size);
    _eventBufferBytes += size;
    while (_eventBuffer.length > _Constants.eventBufferMax ||
        _eventBufferBytes > _Constants.eventBufferMaxBytes) {
      _eventBuffer.removeFirst();
      _eventBufferBytes -= _eventSizes.removeFirst();
    }
  }

  void _trimDebugLogBuffer() {
    while (_debugLogBuffer.length > _Constants.debugLogBufferMax ||
        _debugLogBufferBytes > _Constants.debugLogBufferMaxBytes) {
      _debugLogBuffer.removeFirst();
      _debugLogBufferBytes -= _debugLogSizes.removeFirst();
    }
  }

  static int _entryBytes(Map<String, dynamic> entry) =>
      utf8.encode(jsonEncode(entry)).length;

  @override
  void _clearDebugLogBuffer() {
    _debugLogBuffer.clear();
    _debugLogSizes.clear();
    _debugLogBufferBytes = 0;
  }

  static String _levelToString(int level) {
    if (level >= 1000) return 'error';
    if (level >= 900) return 'warning';
    if (level >= 800) return 'info';
    return 'debug';
  }

  // ---------------------------------------------------------------------------
  // Tool registration — delegates to category mixins
  // ---------------------------------------------------------------------------

  void _registerTools() {
    _registerAppInspectionTools();
    _registerUiAutomationTools();
    _registerNativeAutomationTools();
    // Hidden until a connection shows they can work (iOS + idb/xcrun).
    if (!staticTools) {
      for (final tool in _nativeTools.values) {
        tool.disable();
      }
      _allTools['run_on_devices']?.disable();
    }
    _registerNavigationTools();
    _registerScreenshotTools();
    _registerSelfHealTools();
    _registerLaunchTools();
    _registerStateManagementTools();
    _registerTestingTools();
    _registerDevtoolsTools();
    _registerTestGenerationTools();
    _registerScenarioTools();
    _registerVerificationTools();
    _registerPluginIntegrationTools();
    // A client with a tool limit (--tools core) never sees the rest, from the
    // first tools/list: updateToolVisibility would be too late. This also
    // covers --static-tools + --tools core, which lists exactly coreTools.
    if (toolProfile == ToolProfile.core) {
      for (final MapEntry(key: name, value: tool) in _allTools.entries) {
        if (!coreTools.contains(name)) tool.disable();
      }
    }
  }

  /// Names of every registered tool, listed or not.
  Iterable<String> get registeredToolNames => _allTools.keys;

  /// Every registered tool's description, by name.
  Map<String, String> get toolDescriptions => {
    for (final MapEntry(key: name, value: tool) in _allTools.entries)
      name: tool.description ?? '',
  };

  /// What `tools/list` sends for [names] (default: every registered tool):
  /// the text an agent pays for before it calls anything.
  List<Map<String, dynamic>> toolListJson([Iterable<String>? names]) {
    final wanted = names?.toSet();
    return [
      for (final MapEntry(key: name, value: tool) in _allTools.entries)
        if (wanted?.contains(name) ?? true)
          Tool(
            name: name,
            description: tool.description,
            inputSchema: tool.inputSchema ?? const ToolInputSchema(),
            // Present only when advertised (task 07's opt-in pilot): the
            // measure must carry it, or `tools/list` growth would be invisible
            // to the budgets and the report.
            outputSchema: tool.outputSchema,
            annotations: tool.annotations,
          ).toJson(),
    ];
  }

  /// The capabilities the server advertises in `initialize`, for tests: task
  /// 16 declares `resources: {listChanged: true, subscribe: true}` here.
  Map<String, dynamic> serverCapabilitiesJson() =>
      server.server.getCapabilities().toJson();

  /// The argument gate alone, for tests (task 02 §D): null when [args] are
  /// acceptable to [name]'s schema, else the refusal an agent would see.
  String? checkArgumentsForTest(String name, Map<String, dynamic> args) {
    final gate = _toolArgGates[name];
    if (gate == null) {
      throw ArgumentError.value(name, 'name', 'is not a registered tool');
    }
    return gate(args, schemaOnly: true).problem;
  }

  /// Runs a tool's checked callback directly — the unknown-argument check,
  /// argument coercion, then the tool's own callback — with no transport and
  /// no app (task 02 §D). Kept off the MCP surface: a test has no other way to
  /// reach the checks that run before a callback.
  Future<CallToolResult> callToolForTest(
    String name,
    Map<String, dynamic> args, {
    RequestHandlerExtra? extra,
  }) {
    final callback = _toolCallbacks[name];
    if (callback == null) {
      throw ArgumentError.value(name, 'name', 'is not a registered tool');
    }
    return Future.sync(() => callback(args, extra ?? _localExtra));
  }

  /// Appends a debug log entry for testing `get_debug_logs` without a live VM.
  @visibleForTesting
  void recordDebugLogForTest({
    required String level,
    required String message,
    String logger = 'stdout',
    String timestamp = '2026-10-17T12:00:00.000Z',
  }) => _appendDebugLog(
    level: level,
    message: message,
    logger: logger,
    timestamp: timestamp,
  );

  /// Calls from tests and flow workers have no client transport.
  static final RequestHandlerExtra _localExtra = RequestHandlerExtra(
    signal: BasicAbortController().signal,
    requestId: 0,
    sendNotification: (_, {relatedTask}) async {},
    sendRequest: <T extends BaseResultData>(_, resultFactory, _) async =>
        resultFactory(const {}),
  );

  /// The registered devices (tests add some without running apps).
  FleetManager get fleet => _fleetManager;

  /// The last listed set written to the call log, to write one line per change
  /// rather than one per check (startup and the first connection can see the
  /// same set).
  String? _listedRecorded;

  /// Writes the set of tools this session offers to the call log, so stats can
  /// name what was listed but never called (task 03 §B). Called at startup and
  /// on every change; the log's privacy promise covers it (names only).
  void _recordListedTools() {
    final names = listedToolNames.toList()..sort();
    final key = names.join('\n');
    if (key == _listedRecorded) return;
    _listedRecorded = key;
    _callLog?.recordListed(names);
  }

  Timer? _visibilityTimer;

  /// Extensions arrive in bursts (~70 at startup, again after a hot
  /// restart): recompute once they settle.
  void _scheduleToolVisibility() {
    _visibilityTimer?.cancel();
    _visibilityTimer = Timer(
      const Duration(milliseconds: 300),
      _refreshToolVisibility,
    );
  }

  /// Reads which extensions the active app has registered and lists the tools
  /// that can work with them.
  @override
  Future<void> _refreshToolVisibility() async {
    final context = _activeContext;
    final vm = context?.service;
    if (context == null || vm == null || context.hasSdk == null) return;
    try {
      final rpcs = <String>{};
      for (final ref in (await vm.getVM()).isolates ?? const <IsolateRef>[]) {
        rpcs.addAll((await vm.getIsolate(ref.id!)).extensionRPCs ?? const []);
      }
      if (!identical(context, _activeContext)) return;
      updateToolVisibility(
        hasSdk: context.hasSdk,
        extensions: rpcs,
        buildMode: context.buildMode,
        isWeb: context.isWeb,
      );
    } catch (_) {
      // Keep the current list; calls explain themselves.
    }
  }

  /// Lists only the tools that can work: without fp_sdk in the app
  /// (zero-code mode) that is [zeroCodeTools]; with it, a plugin's tools once
  /// the app registers that plugin ([pluginToolExtensions]). Before the check
  /// ([hasSdk] null) everything. Profile builds drop [debugOnlyTools], web
  /// apps [webUnsupportedTools]; run_on_devices waits for a second
  /// registered device. Native tools keep their own rule. Sends one
  /// tools/list_changed instead of one per tool.
  void updateToolVisibility({
    required bool? hasSdk,
    Set<String> extensions = const {},
    BuildMode? buildMode,
    bool isWeb = false,
  }) {
    if (staticTools) return;
    var changed = false;
    for (final MapEntry(key: name, value: tool) in _allTools.entries) {
      if (_nativeTools.containsKey(name)) continue;
      final needs = pluginToolExtensions[name];
      final usable = switch (hasSdk) {
        // Comparing devices needs two of them.
        _ when name == 'run_on_devices' && _fleetManager.deviceIds.length < 2 =>
          false,
        // AOT: no hot reload, nor what is built on it.
        _
            when buildMode == BuildMode.profile &&
                debugOnlyTools.contains(name) =>
          false,
        _ when isWeb && webUnsupportedTools.contains(name) => false,
        false => zeroCodeTools.contains(name),
        true when needs != null => needs.any(extensions.contains),
        _ => true,
      };
      // A tool outside the profile is never listed, even when it would work.
      final listed = usable && profileListsTool(name);
      if (tool.enabled == listed) continue;
      changed = true;
      try {
        // Set the flag without mcp_dart's per-tool list_changed notification.
        (tool as dynamic).enabled = listed;
      } catch (_) {
        listed ? tool.enable() : tool.disable();
      }
    }
    if (changed) {
      _notifyToolListChanged();
      _recordListedTools();
    }
  }

  // ---------------------------------------------------------------------------
  // Prompts
  // ---------------------------------------------------------------------------
  // Registered by _PromptsMixin (src/prompts.dart): flutterpilot_guide plus
  // the four curated workflow prompts (task 17).

  // ---------------------------------------------------------------------------
  // Core helpers
  // ---------------------------------------------------------------------------

  @override
  void _registerAppTool({
    required String name,
    required String description,
    required String extension,
    Map<String, JsonSchema>? properties,
    List<String>? required,
    String Function(Map<String, dynamic> json)? formatResult,
    String Function(Map<String, dynamic> json, Map<String, dynamic> params)?
    formatResultWithParams,
  }) {
    _tool(
      name,
      description: description,
      inputSchema: ToolInputSchema(
        properties: {...?properties},
        required: required,
      ),
      callback: (p, e) async {
        final res = await _callExtensionRaw(extension, p);
        if (res.isError) return res.toCallToolResult();
        final text = formatResultWithParams != null
            ? formatResultWithParams(res.data!, p)
            : (formatResult != null
                  ? formatResult(res.data!)
                  : jsonEncode(res.data));
        return CallToolResult(
          content: [TextContent(text: _boundToolText(text))],
        );
      },
    );
  }

  static String _boundToolText(String text) {
    // A UTF-16 code unit is at most three bytes of UTF-8.
    if (text.length * 3 <= _Constants.maxToolResponseBytes) return text;
    final bytes = utf8.encode(text);
    if (bytes.length <= _Constants.maxToolResponseBytes) return text;
    return '${utf8.decode(bytes.take(_Constants.maxToolResponseBytes).toList(), allowMalformed: true)}\n[response truncated]';
  }

  @override
  CallToolResult _destructiveOperationDenied() => CallToolResult(
    content: [
      TextContent(
        text:
            'Destructive operation blocked. Restart FlutterPilot with --allow-destructive to enable app data mutation.',
      ),
    ],
    isError: true,
  );

  @override
  Future<_ExtensionResult> _callExtensionRaw(
    String extension,
    Map<String, dynamic> parameters,
  ) async {
    parameters = normalizeToolParams(parameters);
    if (extension.startsWith('ext.flutterpilot.')) await _sdkExtensionsReady;
    final context = await _deviceContextForParameters(parameters);
    final deviceId =
        context?.deviceId ?? _fleetManager.activeDeviceId ?? 'default';
    if (context == null || context.service == null) {
      // The first connection is still settling (task 09): answer "connecting",
      // not "no app" — the app may be mid-startup and discovery is running, so
      // "no app" would read as a dead app and cancel a working launch.
      if (_initialConnectPending) {
        return _ExtensionResult.error(
          'FlutterPilot is still connecting to the app; retry in a moment.',
          ErrorCategory.reconnecting,
        );
      }
      return _ExtensionResult.error(
        _fleetManager.deviceIds.length > 1
            ? 'Device "$deviceId" is not running (app stopped, or restarted '
                  'on a new port). If it restarted, call register_device(id: '
                  '"$deviceId", uri: <new URI>); list_connected_devices shows '
                  'the others.'
            : 'No running Flutter app found. ${nextLaunch(_discoveryRoots)}',
        ErrorCategory.connectionLost,
      );
    }
    if (const {
      'tapWidget',
      'secondaryTapWidget',
      'longPressWidget',
      'doubleTapWidget',
      'scrollIntoView',
      'scrollToFraction',
      'swipeWidget',
      'dragWidget',
      'navigateTo',
      'navigateBack',
      'setAppSettings',
      'pressKey',
      'executeActionChain',
    }.contains(extension.split('.').last)) {
      context.interactiveElements.cursor.reset();
    }
    // Stopped in a debugger (seen as it happened, confirmed now): say so at
    // once instead of after the timeout.
    if (context.pausedIsolateId case final pausedId?) {
      String? paused;
      try {
        paused = pausedInDebugger(
          await context.service!
              .getIsolate(pausedId)
              .timeout(const Duration(seconds: 2)),
        );
      } catch (_) {}
      if (paused == null) {
        context.pausedIsolateId = null;
      } else {
        return _ExtensionResult.error(
          'Nothing was done: $paused',
          ErrorCategory.timeout,
        );
      }
    }
    // iOS suspends a backgrounded app: every call would hang until it's back.
    if (context.lifecycle == 'paused' && context.operatingSystem == 'ios') {
      return _ExtensionResult.error(
        'The app is in the background, and iOS suspends it: nothing can '
        'reach it until it is in the foreground again. On the simulator call '
        'native_open_app; on a phone, open the app.',
        ErrorCategory.appInBackground,
      );
    }
    context.connectionGeneration = context.connectionGeneration == 0
        ? _connectionGeneration
        : context.connectionGeneration;
    final tracing =
        SessionTrace.current != null && (context.sdkProtocol ?? 0) >= 4;
    final result = await _callExtensionScheduled(
      extension,
      tracing && SessionTrace.profiled.contains(extension)
          ? {...parameters, 'trace': 'true'}
          : parameters,
      context,
    );
    if (tracing && result.data?['timingsUs'] is Map) {
      SessionTrace.collect(result.data?['timingsUs']);
      // Timing detail belongs in the opt-in metrics log. Preserve the normal
      // response size and shape for the model.
      return _ExtensionResult.success(
        Map.of(result.data!)..remove('timingsUs'),
      );
    }
    return result;
  }

  @override
  Future<DeviceRuntimeContext?> _deviceContextForParameters(
    Map<String, dynamic> parameters,
  ) async {
    final pinned = Zone.current[_pinnedDevice] as String?;
    if (pinned != null && pinned != _fleetManager.activeDeviceId) {
      return _pinnedContext(pinned);
    }
    final deviceId = _fleetManager.activeDeviceId ?? 'default';
    if (_vmService == null && _initialConnectPending) {
      if (debugInitialConnect == null && _initialConnectFuture != null) {
        await _initialConnectFuture!.timeout(
          // Told to retry, an agent spends a whole turn; connecting to a
          // running app takes a fraction of this.
          const Duration(seconds: 3),
          onTimeout: () {},
        );
      }
      if (_vmService == null && _initialConnectPending) return null;
    }
    if (_vmService == null && _flow == null) await _connectWithUri();
    if (_vmService == null) return _deviceContexts[deviceId];
    return (_deviceContexts[deviceId] ??= DeviceRuntimeContext(
      deviceId: deviceId,
      uri: _vmServiceUri ?? '',
    ))..service ??= _vmService;
  }

  /// A registered device other than the active one, on its own
  /// connection (run_on_devices drives several at once); the active
  /// device's connection and event streams are left alone.
  Future<DeviceRuntimeContext?> _pinnedContext(String id) async {
    final uri = _fleetManager.uriFor(id);
    if (uri == null) return null;
    final context = _deviceContexts[id] ??= DeviceRuntimeContext(
      deviceId: id,
      uri: uri,
    );
    if (context.service != null && context.uri == uri) return context;
    await context.dispose();
    context.uri = uri;
    VmService? service;
    try {
      service = await connectVmService(
        uri,
      ).timeout(_Constants.vmServiceTimeout);
      final vm = await service.getVM();
      context
        ..identify(vm)
        ..operatingSystem = await appPlatform(service, vm)
        ..targetCPU = vm.targetCPU
        ..connectionGeneration = _connectionGeneration
        ..hasSdk = await _waitForSdkExtensions(service);
      try {
        context.buildMode = buildModeFromFlags(
          (await service.getFlagList()).flags ?? const [],
        );
      } catch (_) {}
      context.service = service;
    } catch (_) {
      // No service: the call says the device is not running.
      await service?.dispose();
    }
    return context;
  }

  @override
  Future<VmService?> _vmServiceForParameters(
    Map<String, dynamic> parameters,
  ) async => (await _deviceContextForParameters(parameters))?.service;

  Future<_ExtensionResult> _callExtensionScheduled(
    String extension,
    Map<String, dynamic> parameters,
    DeviceRuntimeContext context,
  ) async {
    final operationId = 'op-${++_nextOperationId}';
    final policy = extensionPolicyOf(extension, parameters);
    final mutating = policy.mutating;
    final generation = context.connectionGeneration;
    final scheduler = context.scheduler;

    _log.fine(
      '[$operationId] ${mutating ? 'mutation' : 'read'} $extension '
      '(device=${context.deviceId}, generation=$generation)',
    );

    final deadline = allowingWait(_operationDeadline, parameters);
    final call = _SessionCall.current;
    final budget = OperationDeadline(
      deadline,
      cancelled: () => _disposed || call?.cancelled == true,
    );
    final scheduled = scheduler.schedule(
      mutating: mutating,
      deadline: budget,
      operation: () async {
        SessionTrace.add('queue', budget.clock.elapsed);
        if (generation != context.connectionGeneration && generation != 0) {
          return _ExtensionResult.error(
            'The app connection changed while this call waited. Retry '
            'against the current device.',
            ErrorCategory.staleOperation,
          );
        }
        final result = await _callExtensionImmediate(
          extension,
          parameters,
          context: context,
          budget: budget,
        );
        if (generation != context.connectionGeneration && !result.isError) {
          return _ExtensionResult.error(
            'The app connection changed while this call ran. Inspect the '
            'app before retrying. A change may still apply.',
            ErrorCategory.staleOperation,
          );
        }
        return result;
      },
    );
    // A call whose own action runs into a breakpoint would wait out the
    // whole deadline: end it when the pause is seen (and confirmed).
    final stopped = Completer<_ExtensionResult>();
    final pauses = context.pauses.stream.listen((_) async {
      String? paused;
      try {
        paused = pausedInDebugger(
          await context.service!
              .getIsolate(context.pausedIsolateId!)
              .timeout(const Duration(seconds: 2)),
        );
      } catch (_) {}
      if (paused != null && !stopped.isCompleted) {
        stopped.complete(
          _ExtensionResult.error(
            'This call did not finish: $paused What it did up to there '
            'has happened.',
            ErrorCategory.timeout,
          ),
        );
      }
    });
    try {
      final result = await Future.any([scheduled, stopped.future]);
      if (mutating &&
          budget.dispatched &&
          const {
            ErrorCategory.timeout,
            ErrorCategory.connectionLost,
            ErrorCategory.deadlineExceeded,
            ErrorCategory.staleOperation,
          }.contains(result.errorCategory)) {
        call?.unknown = true;
      }
      return result;
    } on OperationCancelled {
      if (mutating && budget.dispatched) call?.unknown = true;
      return _ExtensionResult.error(
        budget.dispatched
            ? 'Interrupted after dispatch. Check the app before retrying.'
            : 'Cancelled or connection changed before dispatch. Nothing was sent.',
        ErrorCategory.staleOperation,
      );
    } on TimeoutException {
      if (mutating && budget.dispatched) call?.unknown = true;
      return _ExtensionResult.error(
        budget.dispatched
            ? 'No answer from the app within ${deadline.inSeconds} s. '
                  'Check the app state before retrying: a change may still apply.'
            : 'Expired before dispatch. Nothing was sent.',
        ErrorCategory.deadlineExceeded,
      );
    } finally {
      budget.close();
      await pauses.cancel();
    }
  }

  static const _operationDeadline = Duration(seconds: 30);

  /// [base], or longer when the call itself waits up to `timeoutMs`: a
  /// `wait_for(timeoutMs: 20000)` was cut off at 15 s, retried, and reported
  /// "No answer from the app" instead of what it waited for (16 times in
  /// the field-test call log).
  @visibleForTesting
  static Duration allowingWait(Duration base, Map<String, dynamic> parameters) {
    final ms = int.tryParse('${parameters['timeoutMs'] ?? ''}');
    if (ms == null) return base;
    final needed = Duration(milliseconds: ms) + const Duration(seconds: 5);
    return needed > base ? needed : base;
  }

  void _markContextConnectionLost(DeviceRuntimeContext? context) {
    if (context == null) {
      _scheduleReconnect();
      return;
    }
    context.service = null;
    context.cachedMainIsolateId = null;
    context.connectionGeneration++;
    if (context.deviceId == _fleetManager.activeDeviceId) {
      _vmService = null;
      _scheduleReconnect();
    }
  }

  final _appRootByIsolate = Expando<Map<String, String>>();

  /// Tells the SDK where the app's own code lives, so it can tell app widgets
  /// from framework/package widgets (the DevTools "summary tree" rule). Taken
  /// from the isolate's root library, not from where this server was started.
  Future<Map<String, String>> _withAppRoot(
    VmService vm,
    String isolateId,
    String extension,
    Map<String, String> args,
  ) async {
    if (!extension.startsWith('ext.flutterpilot.')) return args;
    final roots = _appRootByIsolate[vm] ??= {};
    var root = roots[isolateId];
    if (root == null) {
      var resolved = creationLocationRoot(_projectRoot.absolute.path);
      try {
        var uri = appRootLibrary(await vm.getIsolate(isolateId));
        if (uri != null && uri.startsWith('package:')) {
          uri = (await vm.lookupResolvedPackageUris(isolateId, [
            uri,
          ])).uris?.first;
        }
        if (uri != null && uri.startsWith('file:')) {
          final path = Uri.parse(uri).path;
          final lib = path.lastIndexOf('/lib/');
          if (lib > 0) {
            resolved = path.substring(0, lib);
          } else if (projectRootOfFile(Uri.parse(uri).toFilePath())
              case final folder?) {
            // A tool/ entrypoint.
            resolved = creationLocationRoot(folder);
          }
        }
      } catch (_) {}
      root = roots[isolateId] = resolved;
    }
    return {...args, 'projectRoot': root};
  }

  /// Runs [extension] once; if the VM service connection drops mid-call
  /// (slow simulators do this), reconnects. A pure read may be sent again
  /// (its policy says [ExtensionPolicy.replaySafe]); an action, a diagnostic
  /// clear, or an unknown extension is not — it may already have run — and
  /// the caller reports the uncertainty instead. The decision is
  /// argument-aware (`effect_policy.dart`), so `get_state(history: true)` is
  /// replayed but `get_state(clear: true)` is not.
  Future<_ExtensionResult> _callExtensionImmediate(
    String extension,
    Map<String, dynamic> parameters, {
    required DeviceRuntimeContext context,
    required OperationDeadline budget,
  }) async {
    final policy = extensionPolicyOf(extension, parameters);
    final outcome = await runWithReplay<_ExtensionResult>(
      policy: policy,
      callOnce: () => _callExtensionImmediateOnce(
        extension,
        parameters,
        context: context,
        budget: budget,
      ),
      lostResponse: _connectionDropped,
      reconnect: () async {
        _markContextConnectionLost(context);
        if (_flow != null) return;
        try {
          if (context.deviceId == _fleetManager.activeDeviceId) {
            await _connectToVmService();
          } else {
            await _pinnedContext(context.deviceId);
          }
        } catch (_) {}
      },
      canReplay: () => context.service != null,
    );
    if (!outcome.uncertain) return outcome.result;
    return _ExtensionResult.error(
      'The connection to the app dropped during this call (reconnected: '
      '${context.service != null}). ${policy.known ? 'The action' : 'The operation'} '
      'may or may not have run — check with get_app_summary before retrying.',
      ErrorCategory.connectionLost,
    );
  }

  /// A response that never arrived because the socket was disposed underneath
  /// the call. These two VM Service messages are what `vm_service` raises when
  /// the connection is torn down mid-request.
  static bool _connectionDropped(_ExtensionResult result) {
    final message = result.errorMessage ?? '';
    return message.contains('Service connection disposed') ||
        message.contains('Service has disappeared');
  }

  Future<_ExtensionResult> _callExtensionImmediateOnce(
    String extension,
    Map<String, dynamic> parameters, {
    required DeviceRuntimeContext context,
    required OperationDeadline budget,
  }) async {
    budget.check();
    final vmService = context.service;
    String? cachedIsolateId = context.cachedMainIsolateId;
    // The isolate that just said it has no such extension.
    String? without;
    void cacheIsolate(String? isolateId) {
      if (identical(context.service, vmService)) {
        context.cachedMainIsolateId = isolateId;
      }
      cachedIsolateId = isolateId;
    }

    if (vmService == null) {
      if (_isReconnecting) {
        return _ExtensionResult.error(
          'VM Service is reconnecting. Please retry shortly.',
          ErrorCategory.reconnecting,
        );
      }
      return _ExtensionResult.error(
        'No active Flutter app connection. Start your app with "flutter run" or call connect_app(uri: "...") to connect.',
        ErrorCategory.connectionLost,
      );
    }
    final stringArgs = parameters is Map<String, String>
        ? parameters
        : {for (final e in parameters.entries) e.key: e.value.toString()};
    // An action is sent once: when the app is slow to answer (a first text
    // entry on a CI simulator took 18 s), sending it again would tap or type
    // twice. It gets the whole operation deadline instead. A replay-safe
    // observation is asked again after the shorter timeout.
    final replaySafe = extensionPolicyOf(extension, parameters).replaySafe;
    final callTimeout = allowingWait(
      replaySafe ? _Constants.extensionCallTimeout : _operationDeadline,
      parameters,
    );
    final actionTimedOut = _ExtensionResult.error(
      'No answer from the app within ${callTimeout.inSeconds} s. The action '
      'may or may not have run — check with get_app_summary before retrying.',
      ErrorCategory.timeout,
    );
    // The isolate ended before it answered. An action is not sent to the new
    // one: it was meant for the screen from before the restart.
    final restarted = _ExtensionResult.error(
      'The app restarted (a hot restart from the terminal or IDE?), so this '
      'action was not confirmed. Check the screen with get_app_summary, then '
      'call it again.',
      ErrorCategory.connectionLost,
    );

    _ExtensionResult unresponsive() => _ExtensionResult.error(
      'No answer from the app within ${budget.clock.elapsed.inSeconds} s. '
      'The UI isolate also missed two pings. Check the app before retrying: '
      'a change may still apply.',
      ErrorCategory.timeout,
    );

    Future<Response?> send(String id) async {
      final args = await _withAppRoot(vmService, id, extension, stringArgs);
      budget.check();
      final call = _SessionCall.current;
      final pin = call?.pins[context.deviceId];
      if (!identical(context.service, vmService) ||
          (pin != null && !pin.matches(context)) ||
          (call?.requiresPin == true && pin == null)) {
        throw const OperationCancelled();
      }
      budget.dispatched = true;
      if (!replaySafe) call?.sent = true;
      final watch = Stopwatch()..start();
      try {
        final response = vmService
            .callServiceExtension(extension, isolateId: id, args: args)
            .timeout(callTimeout);
        if (context.isWeb || !extension.startsWith('ext.flutterpilot.')) {
          return await response;
        }
        return await whileIsolateAnswers(
          response,
          rendering: () async => flutterRendering(
            (await vmService.getStack(id, limit: 8)).frames ?? const [],
            appRootLibrary(await vmService.getIsolate(id)),
          ),
          ping: () => vmService.callServiceExtension(
            'ext.flutterpilot.ping',
            isolateId: id,
          ),
        );
      } finally {
        SessionTrace.add('vm', watch.elapsed);
      }
    }

    // Fast-path: use cached isolate ID if available
    if (cachedIsolateId != null) {
      try {
        final response = await send(cachedIsolateId!);
        if (response == null) return unresponsive();
        if (response.json != null) {
          if (response.json!['error'] != null) {
            return _ExtensionResult.error(
              'Error: ${response.json!['error']}',
              ErrorCategory.extensionError,
            );
          }
          return _ExtensionResult.success(response.json!);
        }
        if (!replaySafe) return actionTimedOut;
      } on RPCError catch (e) {
        if (e.code == -32601) {
          final fallback = await _handleZeroCodeFallback(
            extension,
            parameters,
            cachedIsolateId!,
            context: context,
          );
          if (fallback != null) return fallback;
          without = cachedIsolateId;
        } else if (e.code == 105 ||
            (replaySafe && e.message.contains('Isolate'))) {
          cacheIsolate(null);
        } else {
          return _ExtensionResult.error(
            shortErrorDetails(
              e.data?['details'] as String? ?? 'Extension error: ${e.message}',
            ),
            ErrorCategory.extensionError,
          );
        }
      } on OperationCancelled {
        rethrow;
      } on TimeoutException {
        budget.check();
        if (!replaySafe) return actionTimedOut;
        // Fall back to full isolate refresh
      } on SentinelException {
        cacheIsolate(null);
        if (!replaySafe && budget.dispatched) return restarted;
      } catch (e) {
        if (!replaySafe && budget.dispatched) {
          return _ExtensionResult.error(
            'No confirmation from the app: $e. Inspect the app before retrying.',
            ErrorCategory.connectionLost,
          );
        }
        _log.fine(
          'Unexpected error calling extension on cached isolate, clearing cache: $e',
        );
        cacheIsolate(null);
      }
    }

    try {
      budget.check();
      final vm = await vmService.getVM().timeout(_Constants.vmServiceTimeout);
      for (final isolateRef in vm.isolates ?? []) {
        if (isolateRef.id == null || isolateRef.id == without) continue;
        try {
          final response = await send(isolateRef.id!);
          if (response == null) return unresponsive();
          if (response.json != null) {
            if (response.json!['error'] != null) {
              return _ExtensionResult.error(
                'Error: ${response.json!['error']}',
                ErrorCategory.extensionError,
              );
            }
            cacheIsolate(isolateRef.id);
            return _ExtensionResult.success(response.json!);
          }
          if (!replaySafe) return actionTimedOut;
        } on RPCError catch (e) {
          if (e.code == -32601) {
            final fallback = await _handleZeroCodeFallback(
              extension,
              parameters,
              isolateRef.id!,
              context: context,
            );
            if (fallback != null) return fallback;
            continue;
          }
          return _ExtensionResult.error(
            shortErrorDetails(
              e.data?['details'] as String? ?? 'Extension error: ${e.message}',
            ),
            ErrorCategory.extensionError,
          );
        } on TimeoutException {
          if (!replaySafe) return actionTimedOut;
          return _ExtensionResult.error(
            'Extension call timed out. The app may be unresponsive.',
            ErrorCategory.timeout,
          );
        } on SentinelException {
          if (!replaySafe && budget.dispatched) return restarted;
        }
      }
      if (extension.startsWith('ext.dart.io.') && context.isWeb) {
        return _ExtensionResult.error(
          'Extension "$extension" is not available on web: web apps use browser networking rather than dart:io.',
          ErrorCategory.extensionError,
        );
      }
      return _ExtensionResult.error(
        'Extension "$extension" is not registered in the running Flutter app. '
        'Plugin extensions register only once the app runs the plugin\'s setup code '
        '(e.g. the first `Dio()` with DioPilotInterceptor is created). If the package is lazily '
        'created, trigger that code path first, or wire the plugin in main(). '
        'If the plugin is not installed at all, run "flutterpilot init".',
        ErrorCategory.extensionError,
      );
    } on TimeoutException {
      return _ExtensionResult.error(
        'VM Service timed out. The app may be unresponsive.',
        ErrorCategory.timeout,
      );
    } on StateError catch (e) {
      _log.warning('VM Service connection error during call', e);
      _markContextConnectionLost(context);
      return _ExtensionResult.error(
        'VM Service connection lost. Reconnecting...',
        ErrorCategory.connectionLost,
      );
    } on WebSocketException catch (e) {
      _log.warning('WebSocket error during VM Service call', e);
      _markContextConnectionLost(context);
      return _ExtensionResult.error(
        'VM Service connection lost. Reconnecting...',
        ErrorCategory.connectionLost,
      );
    } on IOException catch (e) {
      _log.warning('IO error during VM Service call', e);
      _markContextConnectionLost(context);
      return _ExtensionResult.error(
        'VM Service connection lost. Reconnecting...',
        ErrorCategory.connectionLost,
      );
    }
  }

  /// The app has no handler for [extension]. Without fp_sdk
  /// (zero-code mode) answer what Flutter's own inspector can, and say
  /// plainly that the rest needs the SDK. Returns null when the SDK is
  /// installed: then the missing extension belongs to a plugin.
  Future<_ExtensionResult?> _handleZeroCodeFallback(
    String extension,
    Map<String, dynamic> parameters,
    String isolateId, {
    DeviceRuntimeContext? context,
  }) async {
    context ??= _deviceContexts[_fleetManager.activeDeviceId ?? 'default'];
    final vmService = context == null ? _vmService : context.service;
    if (vmService == null || !extension.startsWith('ext.flutterpilot.')) {
      return null;
    }
    var hasSdk = context?.hasSdk;
    if (hasSdk == null) {
      final rpcs = (await vmService.getIsolate(isolateId)).extensionRPCs;
      hasSdk = rpcs?.any((e) => e.startsWith('ext.flutterpilot.')) ?? false;
    }
    if (hasSdk) return null;

    var usedInspector = false;
    Future<Map<String, dynamic>?> inspectorRoot() async {
      usedInspector = true;
      final res = await vmService.callServiceExtension(
        'ext.flutter.inspector.getRootWidgetTree',
        isolateId: isolateId,
        args: {
          'groupName': _inspectorGroup,
          'isSummaryTree': 'false',
          'withPreviews': 'true',
        },
      );
      return (res.json?['result'] as Map?)?.cast<String, dynamic>();
    }

    Future<List<Map>> properties(String id) async {
      final res = await vmService.callServiceExtension(
        'ext.flutter.inspector.getProperties',
        isolateId: isolateId,
        args: {'objectGroup': _inspectorGroup, 'arg': id},
      );
      return (res.json?['result'] as List? ?? const [])
          .whereType<Map>()
          .toList();
    }

    Map? property(List<Map> props, String name) =>
        props.where((p) => p['name'] == name).firstOrNull;

    /// What keeps children off screen: skipped overlay entries (covered
    /// routes) per `_Theater`, the painted child per IndexedStack.
    Future<({Map<String, int> skip, Map<String, int> index})> offstage(
      Map<String, dynamic> root,
    ) async {
      final hosts = offstageHosts(root);
      final skip = await Future.wait(
        hosts.theaters.map((id) async {
          final count = property(await properties(id), 'skipCount');
          return MapEntry(id, int.tryParse('${count?['description']}') ?? 0);
        }),
      );
      final index = await Future.wait(
        hosts.indexedStacks.map((id) async {
          final ro = property(await properties(id), 'renderObject');
          final roId = ro?['valueId']?.toString();
          if (roId == null) return null;
          final i = property(await properties(roId), 'index');
          final value = int.tryParse('${i?['description']}');
          return value == null ? null : MapEntry(id, value);
        }),
      );
      return (
        skip: Map.fromEntries(skip),
        index: Map.fromEntries(index.nonNulls),
      );
    }

    try {
      switch (extension) {
        case 'ext.flutterpilot.getWidgetTree':
        case 'ext.flutterpilot.getSummary':
          final root = await inspectorRoot();
          if (root == null) {
            return _ExtensionResult.error(
              'The Flutter inspector returned no widget tree (the first frame '
              'may not be built yet). Retry in a moment.',
              ErrorCategory.extensionError,
            );
          }
          final maxDepth = int.tryParse('${parameters['maxDepth']}') ?? 50;
          final hidden = await offstage(root);
          final tree = summaryTreeFromInspector(
            root,
            maxDepth: maxDepth,
            skipCounts: hidden.skip,
            stackIndexes: hidden.index,
          );
          if (extension == 'ext.flutterpilot.getWidgetTree') {
            return _ExtensionResult.success({
              'sdkMode': 'zero-code',
              'tree': tree,
            });
          }
          final vmFuture = vmService.getVM();
          final memoryFuture = vmService.getMemoryUsage(isolateId);
          final vm = await vmFuture;
          final memory = await memoryFuture;
          final content = screenContent(tree);
          return _ExtensionResult.success({
            'sdkMode': 'zero-code',
            'flutterVersion': vm.version ?? 'unknown',
            'heapUsageMb': ((memory.heapUsage ?? 0) / (1024 * 1024)).round(),
            'texts': content.texts,
            'keys': content.keys,
            'errors': context?.zeroCodeErrors ?? const [],
          });
        case 'ext.flutterpilot.captureScreenshot':
          usedInspector = true;
          final rootWidget = await vmService.callServiceExtension(
            'ext.flutter.inspector.getRootWidget',
            isolateId: isolateId,
            args: {'objectGroup': _inspectorGroup},
          );
          final id = (rootWidget.json?['result'] as Map?)?['valueId'];
          if (id == null) {
            return _ExtensionResult.error(
              'The Flutter inspector returned no widget tree (the first frame '
              'may not be built yet). Retry in a moment.',
              ErrorCategory.extensionError,
            );
          }
          // Like the SDK: logical pixels x scale.
          final pixelRatio = double.tryParse('${parameters['scale']}') ?? 1.0;
          final pair = await Future.wait([
            vmService.callServiceExtension(
              'ext.flutter.inspector.getLayoutExplorerNode',
              isolateId: isolateId,
              args: {
                'groupName': _inspectorGroup,
                'id': id,
                'subtreeDepth': '0',
              },
            ),
            vmService.callServiceExtension(
              'ext.flutter.inspector.screenshot',
              isolateId: isolateId,
              args: {
                'id': id,
                'width': '100000',
                'height': '100000',
                'maxPixelRatio': '$pixelRatio',
              },
            ),
          ]);
          final layout = pair[0];
          final size = (layout.json?['result'] as Map?)?['size'] as Map?;
          final res = pair[1];
          final data = res.json?['result'];
          if (data is! String) {
            return _ExtensionResult.error(
              'The Flutter inspector returned no screenshot (the first frame '
              'may not be built yet). Retry in a moment.',
              ErrorCategory.extensionError,
            );
          }
          final width = double.tryParse('${size?['width']}');
          final height = double.tryParse('${size?['height']}');
          return _ExtensionResult.success({
            'data': width == null || height == null
                ? data
                : cropToScreen(data, width, height, pixelRatio),
          });
        case 'ext.flutterpilot.getErrors':
          return _ExtensionResult.success({
            'sdkMode': 'zero-code',
            'errors': context?.zeroCodeErrors ?? const [],
          });
      }
    } catch (e) {
      return _ExtensionResult.error(
        'Zero-code mode (no fp_sdk): the Flutter inspector call '
        'failed: $e',
        ErrorCategory.extensionError,
      );
    } finally {
      if (usedInspector) {
        unawaited(
          vmService
              .callServiceExtension(
                'ext.flutter.inspector.disposeGroup',
                isolateId: isolateId,
                args: {'objectGroup': _inspectorGroup},
              )
              .then<void>((_) {}, onError: (_) {}),
        );
      }
    }
    return _ExtensionResult.error(
      zeroCodeUnavailable('This tool'),
      ErrorCategory.toolNotFound,
    );
  }

  static const _inspectorGroup = 'flutterpilot-zero-code';

  // ---------------------------------------------------------------------------
  // Lifecycle
  // ---------------------------------------------------------------------------

  Future<void> stop() async {
    _closeSubscriptions();
    _disposed = true;
    _writers.close();
    _isReconnecting = false;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _visibilityTimer?.cancel();
    await _removeOwnForwards();
    for (final context in _deviceContexts.values) {
      await context.dispose();
    }
    _deviceContexts.clear();
    _vmService = null;
  }
}

// ---------------------------------------------------------------------------
// Internal DTO for VM extension call results
// ---------------------------------------------------------------------------

/// Category of error returned by a tool call, enabling AI agents to decide
/// whether to retry, call a different tool, or report the failure.
enum ErrorCategory {
  /// The VM Service connection is not available.
  connectionLost,

  /// The app is backgrounded and suspended by the OS (iOS).
  appInBackground,

  /// The VM Service is currently reconnecting — retry shortly.
  reconnecting,

  /// The extension call timed out (app may be unresponsive).
  timeout,

  /// The requested extension was not found in any isolate.
  toolNotFound,

  /// The extension returned an application-level error.
  extensionError,

  /// Input validation failed (missing/invalid parameters).
  validation,

  /// The operation was queued for an older device connection or isolate.
  staleOperation,

  /// The server-side operation deadline elapsed before completion.
  deadlineExceeded,
}

class _ExtensionResult {
  final Map<String, dynamic>? data;
  final String? errorMessage;
  final bool isError;
  final ErrorCategory? errorCategory;
  _ExtensionResult.success(this.data)
    : errorMessage = null,
      isError = false,
      errorCategory = null;
  _ExtensionResult.error(this.errorMessage, [this.errorCategory])
    : data = null,
      isError = true;

  CallToolResult toCallToolResult() {
    final message = isError
        ? (errorCategory != null
              ? '[${errorCategory!.name}] ${errorMessage ?? 'Unknown error'}'
              : (errorMessage ?? 'Unknown error'))
        : jsonEncode(data ?? {});
    return CallToolResult(
      content: [TextContent(text: FlutterPilotServer._boundToolText(message))],
      isError: isError,
    );
  }
}
