part of '../../fp_sdk.dart';

/// Diagnostics and inspection service extensions.
///
/// Registers the following `ext.flutterpilot.*` service extensions:
/// - `getSummary` — High-level app snapshot
/// - `ping` — Health-check endpoint
/// - `getCapabilities` — Registered SDK/plugin capability metadata
/// - `getErrors` — Buffered error list
/// - `getSemanticsTree` — Accessibility semantics tree
/// - `captureScreenshot` — Base64-encoded PNG screenshot
/// - `clearDebugLogs` — Clear the console capture buffer
/// - `pumpFrames` — Wait for N animation frames
/// - `profiling` — Quiet the AI overlay during a profile; frame budget
/// The AI overlay setting while profile_action has it off.
bool? _overlayBeforeProfiling;

/// Kept alive once get_semantics_tree is first used.
SemanticsHandle? _semanticsHandle;

/// One node of get_semantics_tree's answer, with its children down to
/// [maxDepth].
@visibleForTesting
Map<String, dynamic> debugSemanticsNodeToMap(
  SemanticsNode node, {
  int maxDepth = 50,
  int depth = 0,
}) {
  final children = <Map<String, dynamic>>[];
  if (depth < maxDepth) {
    node.visitChildren((child) {
      children.add(
        debugSemanticsNodeToMap(child, maxDepth: maxDepth, depth: depth + 1),
      );
      return true;
    });
  }
  // ignore: deprecated_member_use
  bool f(SemanticsFlag flag) => node.hasFlag(flag);
  // Only what is set: most nodes have no text and no flags, and nine
  // `false`s per node were most of the response.
  return {
    'id': node.id,
    if (node.label.isNotEmpty) 'label': node.label,
    if (node.value.isNotEmpty) 'value': node.value,
    if (node.hint.isNotEmpty) 'hint': node.hint,
    if (node.tooltip.isNotEmpty) 'tooltip': node.tooltip,
    if (f(SemanticsFlag.isButton)) 'isButton': true,
    if (f(SemanticsFlag.isTextField)) 'isTextField': true,
    if (f(SemanticsFlag.hasCheckedState))
      'isChecked': f(SemanticsFlag.isChecked),
    if (f(SemanticsFlag.hasEnabledState) && !f(SemanticsFlag.isEnabled))
      'isEnabled': false,
    if (f(SemanticsFlag.isFocused)) 'isFocused': true,
    if (f(SemanticsFlag.isImage)) 'isImage': true,
    if (f(SemanticsFlag.isSlider)) 'isSlider': true,
    if (f(SemanticsFlag.isLink)) 'isLink': true,
    if (f(SemanticsFlag.isLiveRegion)) 'isLiveRegion': true,
    'rect': {
      'l': node.rect.left.toStringAsFixed(1),
      't': node.rect.top.toStringAsFixed(1),
      'r': node.rect.right.toStringAsFixed(1),
      'b': node.rect.bottom.toStringAsFixed(1),
    },
    if (children.isNotEmpty) 'children': children,
  };
}

extension _DiagnosticsExtensions on FlutterPilot {
  static void register() {
    // -- ext.flutterpilot.simulateNetwork -------------------------------------
    // Every dart:io request (package:http, Dio, HttpClient) goes through
    // NetworkSimulation, set here.
    registerExtension('ext.flutterpilot.simulateNetwork', (
      method,
      parameters,
    ) async {
      if (parameters['restore'] == 'true' ||
          parameters['condition'] == 'normal') {
        NetworkSimulation.reset();
        return ServiceExtensionResponse.result(
          json.encode({
            'status': 'success',
            'condition': 'normal',
            'restored': true,
          }),
        );
      }
      final delayMs = int.tryParse(parameters['delayMs'] ?? '');
      final errorRate = double.tryParse(parameters['errorRate'] ?? '') ?? 0.0;
      final statusCode = int.tryParse(parameters['statusCode'] ?? '');
      final condition =
          parameters['condition'] ??
          (delayMs == null && errorRate == 0.0 ? null : 'normal');
      final preset = NetworkSimulation.presets[condition];
      if (condition != null &&
          condition != 'normal' &&
          condition != 'offline' &&
          preset == null) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          'condition must be: normal | slow_3g | fast_4g | offline',
        );
      }
      final ms = (delayMs ?? preset)?.clamp(0, 60000);
      NetworkSimulation.set(
        offline: condition == 'offline',
        latency: ms == null ? null : Duration(milliseconds: ms),
        errorRate: errorRate,
        statusCode: statusCode,
      );
      return ServiceExtensionResponse.result(
        json.encode({
          'status': 'success',
          'condition': condition ?? 'chaos',
          'latencyMs': ?ms,
          if (errorRate > 0) 'errorRate': errorRate,
          'statusCode': ?statusCode,
          'covers': NetworkSimulation.intercepting
              ? 'package:http, dart:io, Dio'
              : 'Dio only (dart:io clients are not wrapped on this platform)',
        }),
      );
    });

    // -- ext.flutterpilot.getAppSnapshot --------------------------------------
    registerExtension('ext.flutterpilot.getAppSnapshot', (
      method,
      parameters,
    ) async {
      final snapshot = FlutterPilot.getAppSnapshot();
      return ServiceExtensionResponse.result(json.encode(snapshot));
    });

    // -- ext.flutterpilot.protocol --------------------------------------------
    // Lets the server say when this SDK is older or newer than it is.
    registerExtension('ext.flutterpilot.protocol', (method, parameters) async {
      return ServiceExtensionResponse.result(
        json.encode({'protocol': FlutterPilot.protocol}),
      );
    });

    // -- ext.flutterpilot.getSummary ------------------------------------------
    registerExtension('ext.flutterpilot.getSummary', (
      method,
      parameters,
    ) async {
      final root = WidgetsBinding.instance.rootElement;
      // A read after a failed assertion. Don't scroll, consume errors,
      // replace the tree-diff baseline or return editable values.
      if (parameters['failure'] == 'true') {
        final visible = <Map<String, Object?>>[];
        void visit(Element e) {
          final w = e.widget;
          if (visible.length >= 80 ||
              w is AiOverlayMarker ||
              w is EditableText ||
              w is TextField ||
              w is CupertinoTextField ||
              HitTestUtils.isRouteBelowTop(w)) {
            return;
          }
          final key = w.key;
          final text = w is Text ? w.data : null;
          if ((text != null || key is ValueKey<String>) &&
              HitTestUtils.isElementVisible(e)) {
            visible.add({
              if (text != null && text.length <= 120) 'text': text,
              if (key is ValueKey<String> && key.value.length <= 120)
                'key': key.value,
              if (key is ValueKey<String> &&
                  _WidgetExtensions._checkWidgetDisabled(w) == true)
                'disabled': true,
              if (SourceLocator.available && debugIsWidgetLocalCreation(w))
                'source': ?SourceLocator.locationOf(e),
            });
          }
          e.visitOnstageChildren(visit);
        }

        if (root != null) visit(root);
        return ServiceExtensionResponse.result(
          json.encode({
            'visible': visible,
            'loading': FlutterPilot._progressShowing(),
            'route': NavigationTracker.currentRoute,
          }),
        );
      }
      return ServiceExtensionResponse.result(
        json.encode({
          'status': 'ok',
          'currentRoute': NavigationTracker.currentRoute,
          'errorCount': ErrorInspector.errors.length,
          'isRecording': TestRecorder.active,
          'widgetCount': root != null
              ? PilotWidgetInspector.countElements(root)
              : 0,
        }),
      );
    });

    // -- ext.flutterpilot.ping ------------------------------------------------
    registerExtension('ext.flutterpilot.ping', (method, parameters) async {
      // The same numbers as getAppSnapshot's, without walking the tree: the
      // server polls this while a window resizes.
      final view = primaryView;
      final dpr = view?.devicePixelRatio ?? 0;
      return ServiceExtensionResponse.result(
        json.encode({
          'status': 'ok',
          'errorCursor': ErrorInspector.cursor,
          if (WidgetsBinding.instance.rootElement == null)
            'startupError': ?ErrorInspector.errors.lastOrNull?['exception'],
          'version': '0.0.1',
          // Native (idb) coordinates are points: physical pixels / this.
          'devicePixelRatio': WidgetsBinding
              .instance
              .platformDispatcher
              .views
              .firstOrNull
              ?.devicePixelRatio,
          if (view != null && dpr > 0)
            'viewport': {
              'width': (view.physicalSize.width / dpr).round(),
              'height': (view.physicalSize.height / dpr).round(),
            },
        }),
      );
    });

    // -- ext.flutterpilot.getCapabilities ------------------------------------
    registerExtension('ext.flutterpilot.getCapabilities', (
      method,
      parameters,
    ) async {
      return ServiceExtensionResponse.result(
        json.encode({
          'protocolVersion': '1',
          'capabilities': FlutterPilot.capabilities,
        }),
      );
    });

    // -- ext.flutterpilot.getErrors -------------------------------------------
    registerExtension('ext.flutterpilot.getErrors', (method, parameters) async {
      if (parameters['clear'] == 'true') {
        ErrorInspector.clear();
        return ServiceExtensionResponse.result(
          json.encode({'errors': const [], 'cleared': true}),
        );
      }
      // An agent has read them: the next action must not call them new.
      if (parameters['read'] == 'true') FlutterPilot.errorsRead();
      return ServiceExtensionResponse.result(
        json.encode({'errors': ErrorInspector.errors}),
      );
    });

    // -- ext.flutterpilot.getSemanticsTree ------------------------------------
    registerExtension('ext.flutterpilot.getSemanticsTree', (
      method,
      parameters,
    ) async {
      FlutterPilot._semanticsHandle ??= SemanticsBinding.instance
          .ensureSemantics();
      WidgetsBinding.instance.scheduleFrame();
      await WidgetsBinding.instance.endOfFrame;

      final maxDepth = int.tryParse(parameters['maxDepth'] ?? '') ?? 50;

      // Flutter only builds semantics while an accessibility client asks for
      // them (none on desktop / without a screen reader). Turn them on once.
      if (_semanticsHandle == null) {
        _semanticsHandle = SemanticsBinding.instance.ensureSemantics();
        WidgetsBinding.instance.scheduleFrame();
        await WidgetsBinding.instance.endOfFrame;
      }
      SemanticsNode? root;
      try {
        // Semantics live on each view's PipelineOwner, not the root one.
        for (final view in RendererBinding.instance.renderViews) {
          root ??= view.owner?.semanticsOwner?.rootSemanticsNode;
        }
      } catch (_) {
        // rootPipelineOwner is an internal Flutter API — may not be available
        // in all Flutter versions. Fall back gracefully.
      }
      if (root == null) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.extensionError,
          'Semantics tree not yet available — try again after one more frame',
        );
      }
      return ServiceExtensionResponse.result(
        json.encode({
          'tree': debugSemanticsNodeToMap(root, maxDepth: maxDepth),
        }),
      );
    });

    // -- ext.flutterpilot.captureScreenshot -----------------------------------
    registerExtension('ext.flutterpilot.captureScreenshot', (
      method,
      parameters,
    ) async {
      try {
        final trace = _ActionTrace.start(parameters, 'capture');
        final scale = double.tryParse(parameters['scale'] ?? '') ?? 1.0;
        final labeled = parameters['labeled'] == 'true';
        var shot = await FlutterPilot._captureScreenshotData(
          scale: scale,
          labeled: labeled,
          trace: trace,
        );
        // A screenshot asked for right after launch or a hot restart: give
        // the app up to 3 s to draw before saying why there is none.
        for (var i = 0; i < 30 && shot == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          if (FlutterPilot.notOnScreenYet() == null) {
            shot = await FlutterPilot._captureScreenshotData(
              scale: scale,
              labeled: labeled,
              trace: trace,
            );
          }
        }
        if (shot == null) {
          return ServiceExtensionResponse.error(
            ServiceExtensionResponse.extensionError,
            'No screenshot: ${FlutterPilot.notOnScreenYet() ?? 'the app has no view to draw into (window closed?).'}',
          );
        }
        return ServiceExtensionResponse.result(
          json.encode({
            'data': base64Encode(shot.bytes),
            'pixelRatio': shot.pixelRatio,
            if (trace != null) 'timingsUs': trace.finish(),
            if (labeled) 'marks': shot.marks,
          }),
        );
      } catch (e) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.extensionError,
          'Error: $e',
        );
      }
    });

    // -- ext.flutterpilot.clearDebugLogs --------------------------------------
    registerExtension('ext.flutterpilot.clearDebugLogs', (
      method,
      parameters,
    ) async {
      FlutterPilot._clearConsoleBuffer();
      return ServiceExtensionResponse.result(json.encode({'cleared': true}));
    });

    // -- ext.flutterpilot.pumpFrames ------------------------------------------
    registerExtension('ext.flutterpilot.pumpFrames', (
      method,
      parameters,
    ) async {
      final count = int.tryParse(parameters['count'] ?? '1') ?? 1;
      for (var i = 0; i < count.clamp(1, 120); i++) {
        WidgetsBinding.instance.scheduleFrame();
        await WidgetsBinding.instance.endOfFrame;
      }
      return ServiceExtensionResponse.result(
        json.encode({'status': 'success', 'frames': count}),
      );
    });

    // -- ext.flutterpilot.getFrameBudgetProfile ------------------------------
    registerExtension('ext.flutterpilot.getFrameBudgetProfile', (
      method,
      parameters,
    ) async {
      if (parameters['reset'] == 'true') {
        FrameBudgetProfiler.clear();
      }
      final profile = FrameBudgetProfiler.getProfile();
      return ServiceExtensionResponse.result(json.encode(profile));
    });

    // -- ext.flutterpilot.profiling -------------------------------------------
    // profile_action brackets its window with enabled:true/false: the AI tap
    // overlay animates on every frame, and its rebuilds are not the app's.
    registerExtension('ext.flutterpilot.profiling', (method, parameters) async {
      if (parameters['enabled'] == 'true') {
        _overlayBeforeProfiling ??= AiOverlayManager.enabled;
        AiOverlayManager.enabled = false;
        AiOverlayManager.clearNow();
      } else if (_overlayBeforeProfiling != null) {
        AiOverlayManager.enabled = _overlayBeforeProfiling!;
        _overlayBeforeProfiling = null;
      }
      return ServiceExtensionResponse.result(
        json.encode({
          'frameBudgetMs': FrameBudgetProfiler.frameBudgetMs,
          'appVisible': FrameBudgetProfiler.appVisible,
        }),
      );
    });

    // -- ext.flutterpilot.getRebuildStats -------------------------------------
    registerExtension('ext.flutterpilot.getRebuildStats', (
      method,
      parameters,
    ) async {
      final reset = parameters['reset'] == 'true';
      if (reset) {
        RebuildProfiler.reset();
      }
      final filter = parameters['filter'];
      final minCount = int.tryParse(parameters['minCount'] ?? '') ?? 1;
      final stats = RebuildProfiler.getStats(
        filter: filter,
        minCount: minCount,
      );
      return ServiceExtensionResponse.result(json.encode(stats));
    });
  }
}
