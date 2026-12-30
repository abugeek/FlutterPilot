import 'dart:async';
import 'dart:convert';
import 'dart:developer';
import 'dart:developer' as developer show registerExtension;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
// ignore: deprecated_member_use
import 'package:flutter/cupertino.dart'
    show
        CupertinoButton,
        CupertinoCheckbox,
        CupertinoSlider,
        CupertinoSwitch,
        CupertinoTextField;
// ignore: deprecated_member_use
import 'package:flutter/material.dart'
    show
        BackButton,
        ButtonStyleButton,
        Checkbox,
        CheckboxListTile,
        CloseButton,
        DrawerButton,
        EndDrawerButton,
        IconButton,
        ListTile,
        RangeSlider,
        RefreshIndicatorState,
        Slider,
        Switch,
        SwitchListTile,
        TextField,
        TextFormField;
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'src/explore_screen.dart';
import 'src/keep_awake.dart';
import 'src/app_nap_stub.dart'
    if (dart.library.ffi) 'src/app_nap_ffi.dart'
    as app_nap;

import 'src/accessibility_auditor.dart';
import 'src/ai_overlay_manager.dart';
import 'src/app_settings_override.dart';
import 'src/review_condition.dart';
import 'src/error_inspector.dart';
import 'src/interaction_manager.dart';
import 'src/navigation_tracker.dart';
import 'src/network_simulation.dart';
import 'src/platform_channel_mocks.dart';
import 'src/redaction.dart';
import 'src/restart_store.dart';
import 'src/ring_buffer.dart';
import 'src/frame_budget_profiler.dart';
import 'src/grid_capacity.dart';
import 'src/hit_test_utils.dart';
import 'src/keyboard_simulator.dart';
import 'src/layout_explorer.dart';
import 'src/screen_capture.dart';
import 'src/primary_view.dart';
import 'src/scroll_jump.dart';
import 'src/scroll_simulator.dart';
import 'src/set_of_mark.dart';
import 'src/app_crawler.dart';
import 'src/design_token_auditor.dart';
import 'src/rebuild_profiler.dart';
import 'src/settle_tracker.dart';
import 'src/soft_keyboard.dart';
import 'src/form_inspector.dart';
import 'src/source_locator.dart';
import 'src/state_history.dart';
import 'src/style_explorer.dart';
import 'src/test_recorder.dart';
import 'src/ui_health_auditor.dart';
import 'src/wait_error_watch.dart';
import 'src/widget_inspector.dart';

export 'src/app_crawler.dart';
export 'src/app_settings_override.dart';
export 'src/design_token_auditor.dart';
export 'src/error_inspector.dart';
export 'src/frame_budget_profiler.dart';
export 'src/hit_test_utils.dart';
export 'src/interaction_manager.dart';
export 'src/keyboard_simulator.dart';
export 'src/navigation_tracker.dart';
export 'src/network_simulation.dart';
export 'src/platform_channel_mocks.dart';
export 'src/rebuild_profiler.dart';
export 'src/ring_buffer.dart';
export 'src/scroll_simulator.dart';
export 'src/set_of_mark.dart';
export 'src/settle_tracker.dart';
export 'src/soft_keyboard.dart';
export 'src/sql_snapshot.dart';
export 'src/ui_health_auditor.dart';
export 'src/widget_inspector.dart';
import 'src/type_names.dart';
import 'src/onstage.dart';

part 'src/extensions/widget_extensions.dart';

part 'src/extensions/navigation_extensions.dart';
part 'src/extensions/state_extensions.dart';
part 'src/extensions/diagnostics_extensions.dart';
part 'src/extensions/recording_extensions.dart';

/// Per-request, mutually exclusive stage durations. No selectors, field values
/// or screen content, and no watch or timing map unless requested.
class _ActionTrace {
  static _ActionTrace? start(Map<String, String> p, String first) =>
      p['trace'] == 'true' ? _ActionTrace(first) : null;
  _ActionTrace(this._stage);
  final _clock = Stopwatch()..start();
  final _durations = <String, int>{};
  String? _stage;
  int _last = 0;

  void stage(String? next) {
    final now = _clock.elapsedMicroseconds;
    if (_stage case final key?) {
      _durations[key] = (_durations[key] ?? 0) + now - _last;
    }
    _last = now;
    _stage = next;
  }

  Map<String, int> finish() {
    stage(null);
    return _durations;
  }
}

/// Shadows `dart:developer`'s registerExtension for every ext.flutterpilot.*
/// handler in this library: each call first makes sure the screen is fresh.
///
/// When the OS reports the app hidden (window covered, minimized, on another
/// Space), Flutter disables frames: nothing builds, lays out or paints, and
/// every inspection would silently see a stale screen.
///
/// Registering the same [method] again replaces its handler instead of
/// throwing, so a plugin's reset() + register() (or a second initialize())
/// works and serves the new instance.
void registerExtension(String method, ServiceExtensionHandler handler) {
  final isNew = !_extensionHandlers.containsKey(method);
  _extensionHandlers[method] = handler;
  if (!isNew) return;
  developer.registerExtension(method, (m, p) async {
    _applyProjectRoot(p['projectRoot']);
    KeepAwake.touch();
    await _ensureFreshFrame();
    return _extensionHandlers[method]!(m, p);
  });
}

final _extensionHandlers = <String, ServiceExtensionHandler>{};

String? _projectRoot;

/// The server sends the app's root directory with every call. Registering it
/// as a pub root lets [debugIsWidgetLocalCreation] tell app widgets from
/// framework/package ones (DevTools' "summary tree" rule).
void _applyProjectRoot(String? root) {
  if (root == null || root.isEmpty || root == _projectRoot) return;
  _projectRoot = root;
  // Creation locations are `file:` URI paths (`/D:/app`). An older server
  // sends a Windows path as it is (`D:\app`), which matches none of them.
  // ignore: invalid_use_of_protected_member
  WidgetInspectorService.instance.addPubRootDirectories([pubRootFor(root)]);
}

DateTime _agentActiveUntil = DateTime(0);
DateTime _agentBusyUntil = DateTime(0);
Timer? _forcedFrames;
int _pumpTicks = 0;

/// Whether the forced-frame pump (16 ms ticks) renders on this [tick]: every
/// tick (60 Hz) while an agent call is recent ([busy]); every 3rd (~20 Hz)
/// while only an animation is ticking; every 6th (~10 Hz) otherwise. A
/// hidden app waiting for the agent's next call still shows late results (a
/// response, a debounced setState) within 100 ms.
///
/// An animation used to get every tick for the whole 30 s after a call: a
/// screen with a spinner or a shimmer (most real ones) then rebuilt 60 times
/// a second for nobody, which measured 124-134% CPU on a real app's hidden
/// window. Animations run on the clock, so fewer frames don't slow them.
@visibleForTesting
bool pumpRendersTick(int tick, {required bool busy, required bool animating}) =>
    busy || tick % (animating ? 3 : 6) == 0;

Future<void> _ensureFreshFrame() async {
  final binding = SchedulerBinding.instance;
  final now = DateTime.now();
  final wasSlow = now.isAfter(_agentBusyUntil);
  _agentActiveUntil = now.add(const Duration(seconds: 30));
  _agentBusyUntil = now.add(const Duration(seconds: 2));
  // Keep frames flowing while the agent works so taps settle and animations run.
  final alreadyPumping = _forcedFrames != null;
  if (!alreadyPumping) app_nap.beginActivity();
  _forcedFrames ??= Timer.periodic(const Duration(milliseconds: 16), (t) {
    final now = DateTime.now();
    if (now.isAfter(_agentActiveUntil)) {
      t.cancel();
      _forcedFrames = null;
      app_nap.endActivity();
    } else if (!binding.framesEnabled &&
        binding.schedulerPhase == SchedulerPhase.idle &&
        pumpRendersTick(
          ++_pumpTicks,
          busy: now.isBefore(_agentBusyUntil),
          // Tickers still register frame callbacks while frames are off.
          animating: binding.transientCallbackCount > 0,
        )) {
      binding.scheduleForcedFrame();
    }
  });
  // While pumping fast, the screen is at most one frame old: no need to wait.
  WaitActivity.ignore(_forcedFrames!);
  if (binding.framesEnabled || (alreadyPumping && !wasSlow)) return;
  binding.scheduleForcedFrame();
  await binding.endOfFrame.timeout(
    const Duration(milliseconds: 250),
    onTimeout: () {},
  );
}

/// The core class for the FlutterPilot SDK — an AI-native runtime
/// introspection toolkit for Flutter applications.
///
/// FlutterPilot exposes Dart VM [service extensions] that allow external
/// tools (AI agents, IDEs, CLI) to inspect widget trees, capture
/// screenshots, simulate user interactions, manage navigation, record
/// sessions, and more — all at runtime over the VM service protocol.
///
/// ## Quick start
///
/// ```dart
/// void main() {
///   FlutterPilot.initialize();
///   runApp(const MyApp());
/// }
/// ```
///
/// Add the [NavigationTracker] observer to enable route tracking:
///
/// ```dart
/// MaterialApp(
///   navigatorObservers: [NavigationTracker()],
/// )
/// ```
///
/// **Important:** This SDK relies on Dart service extensions and should
/// only be included in **debug / profile** builds. It is a no-op when
/// called after the first [initialize] invocation.
///
/// ## Service extensions
///
/// All registered extensions use the `ext.flutterpilot.*` namespace.
/// See the individual extension registrations inside
/// [_registerServiceExtensions] for the full protocol reference.
///
/// ## Extending FlutterPilot
///
/// * Register custom tools with [registerCustomTool].
/// * Register state-management setters with [registerStateSetter].
class FlutterPilot {
  FlutterPilot._();

  static bool _initialized = false;

  /// The contract with the FlutterPilot server, as a number both carry (see
  /// the server's sdk_protocol.dart): raised together whenever the server
  /// starts relying on something new here.
  static const protocol = 6;

  /// Set by the app to describe work in progress that should survive (or not)
  /// navigation: `() => 'cart: 3 items, customer Acme'`, null when there is
  /// none. Every action response then ends with "Draft: ..." so a check can
  /// see whether a draft carried over. Keep it cheap and free of secrets.
  static String? Function()? draftSummary;

  static String? _draft() {
    try {
      final text = draftSummary?.call();
      return text == null || text.isEmpty ? null : text;
    } catch (_) {
      return null;
    }
  }

  /// Whether the SDK has been initialized via [initialize].
  ///
  /// Plugins should check this before registering service extensions to ensure
  /// the core SDK is ready.
  static bool get isInitialized => _initialized;

  /// Registers machine-readable metadata for an SDK integration/plugin.
  ///
  /// Plugins should call this once during registration so agents can discover
  /// the exact extension surface without relying on hard-coded tool lists.
  static void registerCapability(
    String id, {
    required String version,
    required List<String> extensions,
    bool mutating = false,
  }) {
    _capabilities[id] = {
      'id': id,
      'version': version,
      'extensions': List<String>.unmodifiable(extensions),
      'mutating': mutating,
    };
  }

  /// Returns a snapshot of registered integration capabilities.
  static List<Map<String, dynamic>> get capabilities => _capabilities.values
      .map((value) => Map<String, dynamic>.from(value))
      .toList();

  static final Map<String, Function> _customTools = {};
  static final Map<String, Map<String, dynamic>> _capabilities = {};
  static final Map<String, Future<dynamic> Function(String name, dynamic value)>
  _stateSetters = {};
  static final Map<String, String? Function(String name)> _stateReaders = {};
  // Held to keep the semantics tree alive once enabled.
  static SemanticsHandle? _semanticsHandle;

  /// No longer used: `set_app_settings(locale:)` changes the device locale
  /// the app sees, with no wiring. Nothing sets this any more.
  @Deprecated(
    'set_app_settings(locale:) needs no wiring now. Remove the '
    'ValueListenableBuilder and the locale: it passes to MaterialApp.',
  )
  static final ValueNotifier<ui.Locale?> localeNotifier = ValueNotifier(null);

  /// No longer used: `set_app_settings(textScale:)` changes the device text
  /// scale the app sees, with no wiring. Nothing sets this any more.
  @Deprecated(
    'set_app_settings(textScale:) needs no wiring now. Remove the '
    'ValueListenableBuilder and the MaterialApp builder: that reads it.',
  )
  static final ValueNotifier<double?> textScaleNotifier = ValueNotifier(null);

  static double _lastFps = 0;
  static int _frameCount = 0;
  static DateTime _lastFpsUpdate = DateTime.now();

  // -- Debug console capture -------------------------------------------------
  static DebugPrintCallback? _originalDebugPrint;
  static const int _consoleBufferMax = 500;
  static const int _consoleBufferMaxBytes = 1024 * 1024;
  static final RingBuffer<Map<String, dynamic>> _consoleBuffer = RingBuffer(
    _consoleBufferMax,
  );
  static final RingBuffer<int> _consoleBufferEntryBytes = RingBuffer(
    _consoleBufferMax,
  );
  static int _consoleBufferBytes = 0;

  /// Returns a copy of the captured console log buffer (up to 500 entries).
  /// Each entry has keys: `timestamp`, `level`, `logger`, `message`.
  static List<Map<String, dynamic>> get consoleBuffer =>
      List.unmodifiable(_consoleBuffer.toList());

  /// Returns a consolidated snapshot of the running application.
  ///
  /// Combines:
  /// - Current route and navigation stack depth
  /// - All visible and hittable interactive widgets
  /// - Currently focused element and text value
  /// - Recent unhandled errors
  /// - Recent console logs
  /// - FPS and screen mutation counter
  /// - Device viewport dimensions
  static Map<String, dynamic> getAppSnapshot() {
    final navStack = NavigationTracker.stack;
    final currentRoute = navStack.isNotEmpty
        ? (navStack.last ?? NavigationTracker.unknown)
        : NavigationTracker.unknown;
    final interactiveElements = PilotWidgetInspector.getInteractiveElements();

    Map<String, dynamic>? focusedInfo;
    final primaryFocus = FocusManager.instance.primaryFocus;
    if (primaryFocus != null && primaryFocus.context is Element) {
      final element = primaryFocus.context! as Element;
      // Name it by the app's own widget (the TextField), not the Focus
      // wrapper that holds focus.
      var widget = element.widget;
      element.visitAncestorElements((a) {
        if (!debugIsWidgetLocalCreation(a.widget)) return true;
        widget = a.widget;
        return false;
      });
      final key = PilotWidgetInspector.extractCleanKey(widget.key);
      String? textValue;
      if (element is StatefulElement && element.state is EditableTextState) {
        textValue = (element.state as EditableTextState).textEditingValue.text;
      }
      focusedInfo = {
        'type': typeNameOf(widget),
        'key': ?key,
        'text': ?textValue,
        'hasFocus': true,
      };
    }

    final recentErrors = ErrorInspector.errors;
    final logs = _consoleBuffer.toList();
    final recentLogs = logs.length > 15 ? logs.sublist(logs.length - 15) : logs;

    final view = primaryView;
    final physicalSize = view?.physicalSize ?? ui.Size.zero;
    final devicePixelRatio = view?.devicePixelRatio ?? 1.0;
    final logicalWidth = physicalSize.width / devicePixelRatio;
    final logicalHeight = physicalSize.height / devicePixelRatio;

    final frameProfile = FrameBudgetProfiler.getProfile();
    final jankPct = (frameProfile['jankPercentage'] as num?)?.toDouble() ?? 0.0;
    final avgDuration =
        (frameProfile['avgFrameDurationMs'] as num?)?.toDouble() ?? 16.6;

    return {
      'timestamp': DateTime.now().toIso8601String(),
      'route': {
        'current': currentRoute,
        'stackDepth': navStack.length,
        'history': navStack.whereType<String>().toList(),
      },
      if (AppSettingsOverride.instance.windowSize case final size?)
        'viewportOverride': {'width': size.width, 'height': size.height},
      'keyboard': ?SoftKeyboard.geometry,
      'viewport': {
        'width': logicalWidth.round(),
        'height': logicalHeight.round(),
        'devicePixelRatio': devicePixelRatio,
      },
      'lifecycle': WidgetsBinding.instance.lifecycleState?.name,
      // Only the certain case: a window hidden since launch may never
      // report a rasterized frame while FlutterPilot's forced ones draw.
      'starting': ?notOnScreenYet(firstFrame: false),
      'interactiveElements': interactiveElements,
      'focusedElement': focusedInfo,
      'performance': {
        'fps': _lastFps,
        'frameCount': _frameCount,
        'jankPercentage': jankPct,
        'jankSampleCount': frameProfile['sampleCount'] ?? 0,
        'avgFrameDurationMs': avgDuration,
        if (frameProfile['diagnosis'] != null)
          'diagnosis': frameProfile['diagnosis'],
      },
      'recentErrors': recentErrors.length > 5
          ? recentErrors.sublist(recentErrors.length - 5)
          : recentErrors,
      'errorCount': ErrorInspector.capturedCount,
      'lastError': ?recentErrors.lastOrNull?['exception'],
      'health': () {
        if (WidgetsBinding.instance.rootElement == null) return null;
        try {
          final h = UiHealthAuditor.audit(
            summary: true,
            interactiveElements: interactiveElements,
          );
          return {
            'isHealthy': h['isHealthy'] ?? true,
            'overflowCount': h['overflowCount'] ?? 0,
            'accessibilityIssueCount': h['accessibilityIssueCount'] ?? 0,
            'crampedCount': h['crampedScrollableViewCount'] ?? 0,
            'clippedTextCount': h['clippedTextCount'] ?? 0,
            'clippedElementCount': h['clippedElementCount'] ?? 0,
            'overflows': h['overflows'] ?? [],
            'clippedElements': h['clippedElements'] ?? [],
          };
        } catch (_) {
          return null;
        }
      }(),
      'recentLogs': recentLogs,
    };
  }

  /// Why there is nothing to look at yet, or null once the app has drawn:
  /// main() has not reached runApp (it awaits Firebase, a database, a
  /// session), or the first frame is still to come. Field sessions read
  /// "No RenderView" and an empty summary as a dead display or a hung app.
  static String? notOnScreenYet({bool firstFrame = true}) {
    final binding = WidgetsBinding.instance;
    if (binding.rootElement == null) {
      if (ErrorInspector.capturedCount > 0) {
        return 'No app widget tree yet. Errors were captured before runApp. '
            'Check get_errors before waiting.';
      }
      return 'No app widget tree yet. main() may still be waiting. '
          'get_debug_logs shows how far it got. '
          'wait_for(key: ...) waits for the first screen.';
    }
    if (firstFrame && !binding.firstFrameRasterized) {
      return 'The first frame has not been drawn yet; try again in a moment '
          '(wait_for(frames: 5)).';
    }
    return null;
  }

  /// Extracts instant post-action state for telemetry and feedback.
  static int _errorsReported = 0;

  /// The errors so far were shown in another answer than an action's.
  static void errorsRead() => _errorsReported = ErrorInspector.capturedCount;

  static Map<String, dynamic> _collectNewErrors(Map<String, dynamic> post) {
    final count = ErrorInspector.countSince(_errorsReported);
    errorsRead();
    post['newErrorCount'] = (post['newErrorCount'] as int? ?? 0) + count;
    if (count > 0) {
      post['lastError'] = ErrorInspector.errors.lastOrNull?['exception'];
    }
    return post;
  }

  static Future<Map<String, dynamic>> getPostActionState({
    String? previousRoute,
    Duration? settleTimeout,
    bool quickSettle = false,
  }) async {
    final settled = await _waitForScreenSettled(
      timeout:
          settleTimeout ??
          (quickSettle
              ? const Duration(milliseconds: 400)
              : const Duration(seconds: 2)),
      quickSettle: quickSettle,
    );
    final currentRoute = NavigationTracker.currentRoute;
    String? focusedKey;
    final primaryFocus = FocusManager.instance.primaryFocus;
    if (primaryFocus != null && primaryFocus.context is Element) {
      focusedKey = PilotWidgetInspector.extractCleanKey(
        primaryFocus.context!.widget.key,
      );
    }
    final interactive = PilotWidgetInspector.getInteractiveElements(
      includeSource: false,
    );

    final health = () {
      try {
        return UiHealthAuditor.postActionHealth(
          interactiveElements: interactive,
        );
      } catch (_) {
        return null;
      }
    }();
    final overflows = health?.overflows ?? const <Map<String, dynamic>>[];
    final clippedElements =
        health?.clippedElements ?? const <Map<String, dynamic>>[];
    final loading = health?.loading ?? _progressShowing();

    return _collectNewErrors({
      'route': currentRoute,
      if (previousRoute != null) 'routeChanged': previousRoute != currentRoute,
      'previousRoute': previousRoute,
      'focusedElement': focusedKey,
      'keyboard': ?SoftKeyboard.geometry,
      'interactiveElementsCount': interactive.length,
      // 25, not 10: with 10, agents called get_interactive_elements after
      // 233 of 1794 taps (field-test log) to see the rest of a busy screen. The
      // server sends a repeat as a difference, so the cost stays low.
      'visibleInteractiveElements': [
        for (final e in interactive.take(25))
          // A toggle says what it is and its value: "Switch (off): Keep
          // screen on", not a bare "GestureDetector".
          '${e['state'] != null ? '${e['type']} (${e['state']}): ' : ''}'
              '${e['key'] != null && e['text'] != null ? '${e['text']} [${e['key']}]' : (e['text'] ?? e['key'] ?? e['type'])}',
      ],
      if (overflows.isNotEmpty) 'overflows': overflows,
      if (clippedElements.isNotEmpty) 'clippedElements': clippedElements,
      'draft': ?_draft(),
      if (!settled) 'stillMoving': true,
      if (loading) 'loading': true,
    });
  }

  /// A progress bar with a value is a gauge (a tank level, an upload at
  /// 40 %), not "still loading".
  static bool _isIndeterminate(Widget widget) {
    try {
      return (widget as dynamic).value == null;
    } catch (_) {
      return true;
    }
  }

  static bool _waitBusy() {
    final scheduler = SchedulerBinding.instance;
    return WaitActivity.busy ||
        scheduler.hasScheduledFrame ||
        scheduler.transientCallbackCount > 0 ||
        scheduler.schedulerPhase != SchedulerPhase.idle ||
        _progressShowing();
  }

  /// Whether a progress indicator is on screen: the action started work
  /// (a request) whose result isn't there yet.
  @visibleForTesting
  static bool debugProgressShowing() => _progressShowing();

  static bool _progressShowing() {
    final root = WidgetsBinding.instance.rootElement;
    if (root == null) return false;
    var found = false;
    void visit(Element e) {
      if (found) return;
      final type = typeNameOf(e.widget);
      // A pull-to-refresh spinner has a value while it snaps into place,
      // before it starts spinning: it always means a refresh is under way.
      if (type == 'CupertinoActivityIndicator' ||
          type == 'RefreshProgressIndicator' ||
          (type.endsWith('ProgressIndicator') && _isIndeterminate(e.widget))) {
        found = true;
        return;
      }
      e.visitOnstageChildren(visit);
    }

    visit(root);
    return found;
  }

  /// Waits (up to [timeout]) until the screen an action led to has settled:
  /// no on-screen route (page, dialog, popup menu, in any navigator incl.
  /// go_router's) is mid-transition, and the on-screen text holds still
  /// from one frame to the next — which also covers what isn't a route: a
  /// drawer sliding in, a tab switch, an expanding tile. Text, not the
  /// tappable elements: those leave the list while they slide (a scrolling
  /// tab view ignores pointers, a drawer starts off-screen); spinners carry
  /// no text, and looping text is ignored ([SettleTracker]). Returns false
  /// when the screen was still moving at [timeout].
  static final _loopingText = Expando<bool>();

  static double? _lastKeyboardTop;
  static final _keyboardChange = Stopwatch();

  static bool get _keyboardStable =>
      SoftKeyboard.topY == _lastKeyboardTop &&
      (!_keyboardChange.isRunning || _keyboardChange.elapsedMilliseconds >= 64);

  static bool get _isTestBinding =>
      typeNameOf(WidgetsBinding.instance).contains('Test');

  static Future<bool> _waitForScreenSettled({
    Duration timeout = const Duration(seconds: 2),
    bool quickSettle = false,
  }) async {
    if (_isTestBinding) {
      return true;
    }
    final topNow = SoftKeyboard.topY;
    if (topNow != _lastKeyboardTop) {
      _lastKeyboardTop = topNow;
      _keyboardChange
        ..reset()
        ..start();
    }
    // Fast-path: if no frames are scheduled, no animations are ticking, the
    // keyboard inset is stable, and no route is mid-transition, the screen is
    // already settled — avoid an unconditional extra frame + 2 text scans.
    // Only while frames are enabled: a hidden window never reports a
    // scheduled frame, however much of its tree is waiting to rebuild.
    final scheduler = SchedulerBinding.instance;
    if (scheduler.framesEnabled &&
        scheduler.schedulerPhase == SchedulerPhase.idle &&
        !scheduler.hasScheduledFrame &&
        scheduler.transientCallbackCount == 0 &&
        (!_keyboardChange.isRunning ||
            _keyboardChange.elapsedMilliseconds >= 64) &&
        _routesSettled()) {
      return true;
    }
    final effectiveTimeout = quickSettle
        ? const Duration(milliseconds: 400)
        : timeout;
    final deadline = DateTime.now().add(effectiveTimeout);
    final tracker = SettleTracker(looping: _loopingText);
    while (DateTime.now().isBefore(deadline)) {
      // A keyboard can animate across stationary labels. Require stable
      // system insets too before advertising the resulting tap targets.
      final top = SoftKeyboard.topY;
      if (top != _lastKeyboardTop) {
        _lastKeyboardTop = top;
        _keyboardChange
          ..reset()
          ..start();
      }
      // Two Flutter frames can see the same intermediate Android inset.
      // Charge the extra settling time only after the inset actually changes.
      if ((_keyboardChange.isRunning &&
              _keyboardChange.elapsedMilliseconds < 64) ||
          !_routesSettled()) {
        tracker.reset();
      } else if (tracker.add(
        debugTextPositions(),
        DateTime.now(),
        routesSettled: true,
      )) {
        return true;
      }
      await scheduler.endOfFrame.timeout(
        const Duration(milliseconds: 50),
        onTimeout: () {},
      );
    }
    return false;
  }

  /// Calls a registered `ext.flutterpilot.*` handler directly, as the
  /// server would through the VM service.
  @visibleForTesting
  static Future<ServiceExtensionResponse> debugCallExtension(
    String method, [
    Map<String, String> params = const {},
  ]) => _extensionHandlers[method]!(method, params);

  /// Where each piece of on-screen text is (its render object → global
  /// position): pages covered by an opaque one are not on screen.
  @visibleForTesting
  static Map<Object, Offset> debugTextPositions() {
    final out = <Object, Offset>{};
    void visit(RenderObject o) {
      if (out.length > 400) return;
      if (o is RenderOffstage && o.offstage) return;
      if (o is RenderParagraph && o.attached && o.hasSize) {
        try {
          out[o] = o.localToGlobal(Offset.zero);
        } on FlutterError catch (_) {
          // A build error left it outside the tree: not on screen.
        }
      }
      // An Overlay keeps the pages under an opaque one laid out but not
      // painted; only its onstage children are on screen.
      if (typeNameOf(o).startsWith('_RenderThea')) {
        o.visitChildrenForSemantics(visit);
      } else {
        o.visitChildren(visit);
      }
    }

    for (final view in RendererBinding.instance.renderViews) {
      visit(view);
    }
    return out;
  }

  @visibleForTesting
  static bool debugRoutesSettled() => _routesSettled();

  // A tab can replace its subtree instantly, then spend several frames
  // completely transparent (e.g. a fade-through interval). Stationary text
  // alone would report a settled screen with no visible controls. Only
  // wait for an incoming, screen-sized fade, never a spinner or idle opacity.
  static bool _enteringPane(Element element, FadeTransition fade) {
    if (fade.opacity.status != AnimationStatus.forward ||
        fade.opacity.value >= 0.5) {
      return false;
    }
    final box = element.renderObject;
    final view = primaryView;
    if (view == null || box is! RenderBox || !box.attached || !box.hasSize) {
      return false;
    }
    final size = view.physicalSize / view.devicePixelRatio;
    final rect = MatrixUtils.transformRect(
      box.getTransformTo(null),
      Offset.zero & box.size,
    ).intersect(Offset.zero & size);
    return rect.isFinite &&
        !rect.isEmpty &&
        rect.width * rect.height >= size.width * size.height * 0.25;
  }

  static bool _routesSettled() {
    final root = WidgetsBinding.instance.rootElement;
    if (root == null) return true;
    bool moving(Animation<double>? a) =>
        a != null &&
        (a.status == AnimationStatus.forward ||
            a.status == AnimationStatus.reverse);
    var settled = true;
    void visit(Element e) {
      if (!settled || isSecondaryView(e.widget)) return;
      if (e.widget case final FadeTransition fade) {
        if (_enteringPane(e, fade)) {
          settled = false;
          return;
        }
      }
      // Every route builds a private _ModalScope whose public `route` field
      // is the ModalRoute. Do not wait for arbitrary animations.
      if (typeNameOf(e.widget).startsWith('_ModalScope<')) {
        final route = (e.widget as dynamic).route;
        if (route is ModalRoute &&
            (moving(route.animation) || moving(route.secondaryAnimation))) {
          settled = false;
          return;
        }
      }
      e.visitOnstageChildren(visit);
    }

    visit(root);
    return settled;
  }

  /// Initializes the FlutterPilot SDK.
  ///
  /// This is the main entry point and **must be called before `runApp`**.
  /// It wires up internal modules ([ErrorInspector], [NavigationTracker],
  /// [InteractionManager]), registers all `ext.flutterpilot.*` service
  /// extensions, and starts the FPS counter.
  ///
  /// Calling [initialize] more than once is safe — subsequent calls are
  /// silently ignored.
  ///
  /// ```dart
  /// void main() {
  ///   FlutterPilot.initialize();
  ///   runApp(const MyApp());
  /// }
  /// ```
  static void initialize() {
    // No VM service in release builds; skip the debugPrint/frame hooks too.
    if (kReleaseMode || _initialized) return;
    _initialized = true;
    RestartStore.load();
    // Before anything creates the binding: FlutterPilot's own lets
    // mock_platform_channel answer the app's plugin calls.
    PlatformChannelMocks.install();
    NetworkSimulation.install();
    final channelMocks = RestartStore.take('channelMocks');
    if (channelMocks is List) {
      for (final m in channelMocks.whereType<Map>()) {
        PlatformChannelMocks.mock(
          '${m['channel']}',
          method: m['method'] as String?,
          result: m['result'],
          errorCode: m['errorCode'] as String?,
          errorMessage: m['errorMessage'] as String?,
        );
      }
    }

    _setupModules();
    registerServiceExtensions();
    // A detailed layout report an agent can call on any app without waiting
    // for a server release: cramped lists and clipped labels throw nothing,
    // so the audit's counts alone do not say where to look.
    registerCustomTool('layout_report', (params) => UiHealthAuditor.audit());
    _setupFpsCounter();
    _setupDebugPrintCapture();
    FrameBudgetProfiler.initialize();
    _setupLifecycleEvents();
    debugPrint('FlutterPilot initialized 🚀');
  }

  /// Tells the server when the app goes to the background or comes back:
  /// iOS suspends a backgrounded app, and calls to it would hang until then.
  static void _setupLifecycleEvents() {
    WidgetsFlutterBinding.ensureInitialized();
    AppLifecycleListener(
      onStateChange: (state) =>
          postEvent('ext.flutterpilot.lifecycle', {'state': state.name}),
    );
  }

  static void _setupModules() {
    // Navigation
    NavigationTracker.onStateChange = (source, name, value) {
      logStateChange(source, name, value);
    };

    // Errors
    ErrorInspector.initialize();
    ErrorInspector.onErrorCaptured = (details) {
      final exception = details.exceptionAsString();
      postEvent('ext.flutterpilot.error', {
        'exception': exception,
        // Layout overflows are bugs to fix, not crashes: don't mark the app
        // unstable for them (the server's self-heal honours this).
        'severity':
            exception.contains('RenderFlex overflowed') ||
                details.library == 'rendering library'
            ? 'warning'
            : 'error',
      });
    };
  }

  static bool _fpsCounterRunning = false;

  static void _setupFpsCounter() {
    if (_fpsCounterRunning) return;
    _fpsCounterRunning = true;
    SchedulerBinding.instance.addPostFrameCallback(_onFrame);
  }

  static void _onFrame(Duration timestamp) {
    if (!_fpsCounterRunning) return;
    _frameCount++;
    final now = DateTime.now();
    final diff = now.difference(_lastFpsUpdate).inMilliseconds;
    if (diff >= 1000) {
      _lastFps = (_frameCount * 1000) / diff;
      _frameCount = 0;
      _lastFpsUpdate = now;
    }
    SchedulerBinding.instance.addPostFrameCallback(_onFrame);
  }

  /// Stops the FPS counter and clears internal state.
  ///
  /// Call this during teardown or hot-restart cleanup to prevent
  /// stale frame callbacks from accumulating.
  static void dispose() {
    TestRecorder.dispose();
    FrameBudgetProfiler.clear();
    _fpsCounterRunning = false;
    _frameCount = 0;
    _lastFps = 0;
  }

  // Intercepts debugPrint so that every message is captured in FlutterPilot's
  // internal diagnostic buffer without duplicating console output.
  static void _setupDebugPrintCapture() {
    _originalDebugPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {
      final line = message ?? '';
      _originalDebugPrint!(line, wrapWidth: wrapWidth);
      _captureConsoleLine(line, level: 'info', logger: 'debugPrint');
    };
  }

  static void _captureConsoleLine(
    String message, {
    String level = 'info',
    String logger = '',
  }) {
    final safeMessage = _redactDiagnosticText(message);
    final timestamp = DateTime.now().toIso8601String();
    final entry = {
      'timestamp': timestamp,
      'level': level,
      'logger': logger,
      'message': safeMessage,
    };
    // Approximate UTF-8 serialized JSON byte size without running jsonEncode
    // on every debugPrint (68 bytes covers fixed JSON keys/punctuation).
    final entryBytes =
        68 +
        timestamp.length +
        level.length +
        logger.length +
        utf8.encode(safeMessage).length;
    if (_consoleBuffer.length == _consoleBufferMax &&
        _consoleBufferEntryBytes.isNotEmpty) {
      _consoleBufferBytes -= _consoleBufferEntryBytes.removeFirst();
    }
    _consoleBufferBytes += entryBytes;
    _consoleBuffer.add(entry);
    _consoleBufferEntryBytes.add(entryBytes);
    while (_consoleBufferBytes > _consoleBufferMaxBytes &&
        _consoleBuffer.isNotEmpty) {
      _consoleBuffer.removeFirst();
      _consoleBufferBytes -= _consoleBufferEntryBytes.removeFirst();
    }
  }

  static void _clearConsoleBuffer() {
    _consoleBuffer.clear();
    _consoleBufferEntryBytes.clear();
    _consoleBufferBytes = 0;
  }

  /// Registers a custom tool that can be invoked remotely via the
  /// `ext.flutterpilot.callCustomTool` service extension.
  ///
  /// [name] is the unique identifier used to call the tool.
  /// [callback] receives the service-extension parameters map and may
  /// return a JSON-encodable result.
  ///
  /// ```dart
  /// FlutterPilot.registerCustomTool('resetOnboarding', (params) async {
  ///   await prefs.setBool('onboarded', false);
  ///   return {'cleared': true};
  /// });
  /// ```
  ///
  /// Registered tools are listed by `ext.flutterpilot.listCustomTools`.
  static void registerCustomTool(String name, Function callback) {
    _customTools[name] = callback;
  }

  /// What the server left under [key] for after a hot restart (e.g. a
  /// scenario's mocked responses, for the Dio plugin); null, or once only.
  static Object? takeRestartData(String key) => RestartStore.take(key);

  /// Registers a state setter for a specific state-management [type].
  ///
  /// The setter is invoked by the `ext.flutterpilot.setState` service
  /// extension. [type] identifies the state-management system (e.g.,
  /// `'riverpod'`, `'bloc'`, `'provider'`). [setter] receives a state
  /// [name] and a decoded JSON [value], and should apply the state change.
  ///
  /// ```dart
  /// FlutterPilot.registerStateSetter('riverpod', (name, value) async {
  ///   final provider = lookupProviderByName(name);
  ///   container.read(provider.notifier).state = value;
  ///   return container.read(provider);
  /// });
  /// ```
  static void registerStateSetter(
    String type,
    Future<dynamic> Function(String name, dynamic value) setter,
  ) {
    _stateSetters[type] = setter;
  }

  /// Registers a state reader for a state-management type (e.g. `'riverpod'`,
  /// `'bloc'`). The [reader] receives a state [name] and returns the current
  /// value as a string, or null if not found.
  ///
  /// Used by `ext.flutterpilot.waitForState` to poll state without coupling
  /// the core SDK to any specific state-management library.
  ///
  /// ```dart
  /// FlutterPilot.registerStateReader('riverpod', (name) {
  ///   return RiverpodPilotObserver.currentValueString(name);
  /// });
  /// ```
  static void registerStateReader(
    String type,
    String? Function(String name) reader,
  ) {
    _stateReaders[type] = reader;
  }

  /// Logs a state change event when session recording is active.
  ///
  /// Called internally by [NavigationTracker] and can also be called
  /// directly from application code to log custom state transitions.
  ///
  /// [source] identifies the origin (e.g., `'navigation'`, `'riverpod'`).
  /// [name] is the event name (e.g., `'push'`). [value] is the payload.
  static void logStateChange(String source, String name, dynamic value) =>
      StateHistory.record(source, name, value);

  /// Records that the state [name] of [source] no longer exists (a disposed
  /// provider, a closed bloc), for `get_state(history: true)`.
  static void logStateDisposed(String source, String name) =>
      StateHistory.disposed(source, name);

  // ---------------------------------------------------------------------------
  // Service extensions
  //
  // Each extension is registered under the `ext.flutterpilot.*` namespace and
  // can be called via the Dart VM service protocol (e.g., from DevTools, the
  // FlutterPilot CLI, or any JSON-RPC client connected to the VM service).
  //
  // Parameters are passed as `Map<String, String>` — numeric values should be
  // sent as string representations and are parsed internally.
  // ---------------------------------------------------------------------------

  static void registerServiceExtensions() {
    // Register extension groups from part files.
    _WidgetExtensions.register();
    _NavigationExtensions.register();
    _StateExtensions.register();
    _DiagnosticsExtensions.register();
    _RecordingExtensions.register();
  }

  /// Shared helper for assertWidgetEnabled / assertWidgetDisabled to
  /// eliminate code duplication.
  static ServiceExtensionResponse _assertWidgetState(
    Element element,
    String key, {
    required bool shouldBeEnabled,
    required Map<String, String> parameters,
  }) {
    final props = <String, dynamic>{};
    _extractWidgetProps(element, props);
    final isEnabled = props['isEnabled'] as bool? ?? true;
    if (isEnabled != shouldBeEnabled) {
      return _WidgetExtensions._failedCheck(
        parameters,
        json.encode({
          'error':
              'Widget "$key" is ${isEnabled ? 'enabled' : 'disabled'}, '
              'expected ${shouldBeEnabled ? 'enabled' : 'disabled'}.',
        }),
        'enabledMismatch',
      );
    }
    TestRecorder.add(
      'expectEnabled',
      element: element,
      data: {'enabled': isEnabled},
    );
    return ServiceExtensionResponse.result(
      json.encode({'status': 'passed', 'key': key, 'isEnabled': isEnabled}),
    );
  }

  /// Extracts semantic properties from [element] into [props].
  ///
  /// Reads widget-type-specific properties via dynamic dispatch:
  /// - [Text.data] → `text`
  /// - [EditableTextState.controller.text] → `text`, `isFocused`
  /// - [Checkbox.value] / [Switch.value] → `isChecked`
  /// - [Slider.value] / [Slider.min] / [Slider.max] → `value`, `min`, `max`
  /// - `onPressed` / `onTap` / `onChanged` → `isEnabled`
  /// - [RenderBox] global bounds → `bounds`
  static void _extractWidgetProps(Element element, Map<String, dynamic> props) {
    final widget = element.widget;

    // Fast typed paths for common Flutter framework widgets to avoid throwing
    // dynamic NoSuchMethodErrors and expensive widget.toString() calls.
    var handledTyped = true;
    switch (widget) {
      case Text():
        if (widget.data != null) props['text'] = widget.data;
      case TextField():
        props['isEnabled'] = (widget.enabled ?? true) && !widget.readOnly;
        if (widget.readOnly) props['readOnly'] = true;
      case TextFormField():
        props['isEnabled'] = widget.enabled;
      case EditableText():
        props['isEnabled'] = !widget.readOnly;
        if (widget.readOnly) props['readOnly'] = true;
      case ButtonStyleButton():
        props['isEnabled'] = widget.enabled;
      case IconButton():
        props['isEnabled'] = widget.onPressed != null;
      case CupertinoButton():
        props['isEnabled'] = widget.enabled;
      case Checkbox():
        if (widget.value != null) props['isChecked'] = widget.value;
        props['isEnabled'] = widget.onChanged != null;
      case Switch():
        props['isChecked'] = widget.value;
        props['isEnabled'] = widget.onChanged != null;
      case CupertinoCheckbox():
        if (widget.value != null) props['isChecked'] = widget.value;
        props['isEnabled'] = widget.onChanged != null;
      case CupertinoSwitch():
        props['isChecked'] = widget.value;
        props['isEnabled'] = widget.onChanged != null;
      case Slider():
        props['value'] = widget.value;
        props['min'] = widget.min;
        props['max'] = widget.max;
        props['isEnabled'] = widget.onChanged != null;
      case CupertinoSlider():
        props['value'] = widget.value;
        props['min'] = widget.min;
        props['max'] = widget.max;
        props['isEnabled'] = widget.onChanged != null;
      case ListTile():
        props['isEnabled'] = widget.enabled;
      case GestureDetector():
        props['isEnabled'] = widget.onTap != null;
      default:
        handledTyped = false;
    }

    if (!handledTyped) {
      final dyn = widget as dynamic;
      final base = baseTypeNameOf(widget);
      // TextField / TextFormField / EditableText from other Material libraries
      try {
        bool? explicitEnabled;
        try {
          explicitEnabled = dyn.enabled as bool?;
        } catch (_) {}
        bool? readOnly;
        try {
          readOnly = dyn.readOnly as bool?;
        } catch (_) {}
        final isEditableKind =
            base == 'TextField' ||
            base == 'TextFormField' ||
            base == 'EditableText';
        if (isEditableKind || explicitEnabled != null || readOnly != null) {
          props['isEnabled'] = (explicitEnabled ?? true) && !(readOnly == true);
          if (readOnly == true) props['readOnly'] = true;
        }
      } catch (_) {}

      try {
        final t = dyn.data;
        if (t is String) props['text'] = t;
      } catch (_) {}

      if (!props.containsKey('isEnabled')) {
        try {
          props['isEnabled'] = (dyn.onPressed as Object?) != null;
        } catch (_) {}
      }
      if (!props.containsKey('isEnabled')) {
        try {
          props['isEnabled'] = (dyn.onTap as Object?) != null;
        } catch (_) {}
      }
      try {
        final v = dyn.value;
        if (v is bool) props['isChecked'] = v;
        if (!props.containsKey('isEnabled')) {
          props['isEnabled'] = (dyn.onChanged as Object?) != null;
        }
      } catch (_) {}
      try {
        final v = dyn.value;
        if (v is double) {
          props['value'] = v;
          props['isEnabled'] = (dyn.onChanged as Object?) != null;
        }
      } catch (_) {}
      try {
        final mn = dyn.min;
        if (mn is double) props['min'] = mn;
      } catch (_) {}
      try {
        final mx = dyn.max;
        if (mx is double) props['max'] = mx;
      } catch (_) {}
    }

    // EditableText — current controller text and focus state
    bool foundEditable = false;
    void visitForEditable(Element e) {
      if (foundEditable) return;
      if (e is StatefulElement && e.state is EditableTextState) {
        try {
          final state = e.state as EditableTextState;
          props['text'] = state.widget.obscureText
              ? '•' * state.widget.controller.text.length
              : state.widget.controller.text;
          props['isFocused'] = state.widget.focusNode.hasFocus;
          if (!props.containsKey('isEnabled')) props['isEnabled'] = true;
          foundEditable = true;
        } catch (_) {}
        return;
      }
      e.visitOnstageChildren(visitForEditable);
    }

    visitForEditable(element);

    // A form field's validation error: shown, or what its validator says
    // about the current value before the form shows it.
    final problem = FormInspector.of(element);
    // Not "error": the server reads that key as the call failing.
    if (problem?.shown != null) props['fieldError'] = problem!.shown;
    if (problem?.pending != null) props['invalid'] = problem!.pending;

    // Focus state fallback
    if (!props.containsKey('isFocused')) {
      props['isFocused'] =
          FocusManager.instance.primaryFocus?.context == element;
    }

    // Screen-space bounding box
    final renderObject = element.renderObject;
    if (renderObject is RenderBox && renderObject.hasSize) {
      final offset = renderObject.localToGlobal(Offset.zero);
      props['bounds'] = {
        'x': offset.dx.toStringAsFixed(1),
        'y': offset.dy.toStringAsFixed(1),
        'width': renderObject.size.width.toStringAsFixed(1),
        'height': renderObject.size.height.toStringAsFixed(1),
      };
    }
  }

  static const int _maxDiagnosticStringLength = 10000;
  static const int _maxDiagnosticCollectionItems = 500;

  static String _redactDiagnosticText(String value) {
    if (value.length > _maxDiagnosticStringLength) {
      value = '${value.substring(0, _maxDiagnosticStringLength)}…<truncated>';
    }
    return Redaction.text(value);
  }

  /// [text] with credentials masked (tokens, JWTs, `password=…`,
  /// `?api_key=…`): what plugins run app data through before an agent
  /// sees it.
  static String redactText(String text) => Redaction.text(text);

  /// Whether [sql] only reads (for plugins' `exec_sql_query`).
  static bool isReadOnlySql(String sql) => isReadOnlySqlStatement(sql);

  static dynamic _safeJsonEncode(dynamic object, [int depth = 0, String? key]) {
    if (depth > 10) return '<max depth exceeded>';
    if (key != null && Redaction.isSecret(key)) return '<redacted>';
    if (object == null || object is num || object is bool || object is String) {
      return object is String ? _redactDiagnosticText(object) : object;
    }
    if (object is Map) {
      final entries = object.entries.take(_maxDiagnosticCollectionItems);
      final result = <String, dynamic>{
        for (final entry in entries)
          entry.key.toString(): _safeJsonEncode(
            entry.value,
            depth + 1,
            entry.key.toString(),
          ),
      };
      if (object.length > _maxDiagnosticCollectionItems) {
        result['<truncated>'] = object.length - _maxDiagnosticCollectionItems;
      }
      return result;
    }
    if (object is Iterable) {
      final values = object
          .take(_maxDiagnosticCollectionItems)
          .map((e) => _safeJsonEncode(e, depth + 1))
          .toList();
      if (object.length > _maxDiagnosticCollectionItems) {
        values.add(
          '<truncated: ${object.length - _maxDiagnosticCollectionItems} items>',
        );
      }
      return values;
    }
    try {
      return _safeJsonEncode((object as dynamic).toJson(), depth + 1, key);
    } on NoSuchMethodError catch (_) {
      return _redactDiagnosticText(object.toString());
    }
  }

  static Future<
    ({Uint8List bytes, List<Map<String, dynamic>> marks, double pixelRatio})?
  >
  _captureScreenshotData({
    double scale = 1.0,
    bool labeled = false,
    _ActionTrace? trace,
  }) async {
    trace?.stage('capture');
    final basePixelRatio = primaryView?.devicePixelRatio ?? 1.0;
    final targetPixelRatio = (basePixelRatio * scale).clamp(
      0.2,
      basePixelRatio,
    );
    final captured = await ScreenCapture.image(pixelRatio: targetPixelRatio);
    if (captured == null) return null;
    var image = captured;
    try {
      var marks = <Map<String, dynamic>>[];
      if (labeled) {
        final interactive = PilotWidgetInspector.getInteractiveElements();
        final markedImage = await SetOfMark.overlayMarks(
          image,
          interactive,
          pixelRatio: targetPixelRatio,
        );
        image.dispose();
        image = markedImage;
        marks = List.of(SetOfMark.activeMarks);
      }
      trace?.stage('encode');
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null) throw StateError('PNG encoding failed.');
      return (
        bytes: Uint8List.sublistView(byteData),
        marks: marks,
        pixelRatio: targetPixelRatio,
      );
    } finally {
      image.dispose();
    }
  }
}
