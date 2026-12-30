part of '../../fp_sdk.dart';

/// Navigation service extensions.
///
/// Registers the following `ext.flutterpilot.*` service extensions:
/// - `navigateTo` — Push a named route
/// - `pressBack` — Pop the current route
/// - `getNavigationStack` — Return the route stack
/// - `waitForRoute` — Poll until a route is active
/// - `waitForWidget` — Poll until a widget appears
/// - `waitForAnimation` — Wait for animations to settle
/// - `simulateDeepLink` — Simulate a deep link URL open
/// - `setOrientation` — Switch device orientation
extension _NavigationExtensions on FlutterPilot {
  static NavigatorState? _resolveNavigatorState() {
    final nav = NavigationTracker.navigatorState;
    if (nav != null && nav.mounted) return nav;

    final root = WidgetsBinding.instance.rootElement;
    if (root == null) return null;

    NavigatorState? found;
    void visit(Element element) {
      if (found != null) return;
      if (element is StatefulElement && element.state is NavigatorState) {
        final state = element.state as NavigatorState;
        if (state.mounted) {
          found = state;
          return;
        }
      }
      element.visitChildren(visit);
    }

    visit(root);
    return found;
  }

  static void register() {
    // -- ext.flutterpilot.navigateTo ------------------------------------------
    registerExtension('ext.flutterpilot.navigateTo', (
      method,
      parameters,
    ) async {
      final route = parameters['route'];
      if (route == null) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          'Missing required parameter: route',
        );
      }
      try {
        TestRecorder.add('skipped', data: {'what': 'navigate_to $route'});
        await _pushRoute(route);
        return ServiceExtensionResponse.result(
          json.encode({'status': 'success', 'route': route}),
        );
      } catch (e) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.extensionError,
          'Navigation failed: $e',
        );
      }
    });

    // -- ext.flutterpilot.pressBack -------------------------------------------
    registerExtension('ext.flutterpilot.pressBack', (method, parameters) async {
      try {
        final routeBefore = NavigationTracker.currentRoute;
        // Android system Back dismisses the IME before route navigation.
        // Explicit route pops (including restoration) keep their own semantics.
        if (parameters['dismissKeyboard'] == 'true' && SoftKeyboard.isVisible) {
          if (!await SoftKeyboard.hide()) {
            return ServiceExtensionResponse.error(
              ServiceExtensionResponse.extensionError,
              'The on-screen keyboard did not close. Stayed on the current route.',
            );
          }
          return ServiceExtensionResponse.result(
            json.encode({
              'status': 'success',
              'popped': false,
              'keyboardDismissed': true,
              'postActionState': await FlutterPilot.getPostActionState(
                previousRoute: routeBefore,
              ),
            }),
          );
        }
        bool popped = false;
        if (NavigationTracker.customPopHandler != null) {
          popped = await NavigationTracker.customPopHandler!();
        }
        if (!popped) {
          final nav = _resolveNavigatorState();
          if (nav != null && nav.mounted) popped = await nav.maybePop();
        }
        if (!popped &&
            NavigationTracker.stack.length <= 1 &&
            parameters['allowExit'] != 'true') {
          // At the root the OS back path calls SystemNavigator.pop(), which
          // closes the app. Don't do that to an agent by accident.
          return ServiceExtensionResponse.result(
            json.encode({
              'status': 'success',
              'popped': false,
              'note':
                  'Already at the root route; back would exit the app. '
                  'Pass allowExit=true to do that.',
            }),
          );
        }
        if (!popped) {
          // Router-based apps without a plugin (auto_route, custom delegates):
          // ask the root Router directly. Unlike WidgetsBinding.handlePopRoute,
          // this never falls through to SystemNavigator.pop (quitting the app).
          popped = await _rootRouterDelegate()?.popRoute() ?? false;
        }
        if (!popped && parameters['allowExit'] == 'true') {
          // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
          popped = await WidgetsBinding.instance.handlePopRoute();
        }
        if (popped) TestRecorder.add('back');
        return ServiceExtensionResponse.result(
          json.encode({
            'status': 'success',
            'popped': popped,
            // Waits out the pop transition, so the agent sees the screen
            // it landed on, not the one sliding away.
            'postActionState': await FlutterPilot.getPostActionState(
              previousRoute: routeBefore,
            ),
          }),
        );
      } catch (e) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.extensionError,
          'Pop failed: $e',
        );
      }
    });

    // -- ext.flutterpilot.getNavigationStack ----------------------------------
    registerExtension('ext.flutterpilot.getNavigationStack', (
      method,
      parameters,
    ) async {
      return ServiceExtensionResponse.result(
        json.encode({
          'stack': NavigationTracker.stack,
          'current': NavigationTracker.currentRoute,
        }),
      );
    });

    // -- ext.flutterpilot.waitForRoute ----------------------------------------
    registerExtension('ext.flutterpilot.waitForRoute', (
      method,
      parameters,
    ) async {
      final route = parameters['route'];
      // 5000 is the default the server's `wait_for` copies (its `timeoutOf`
      // fallback in packages/fp_server/lib/src/tools/
      // ui_automation_tools.dart, which points back here): change one, change
      // the other.
      final timeoutMs = int.tryParse(parameters['timeoutMs'] ?? '5000') ?? 5000;
      if (route == null) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          'Missing route',
        );
      }
      final deadline = DateTime.now().add(Duration(milliseconds: timeoutMs));
      final errors = WaitErrorWatch(
        busy: FlutterPilot._waitBusy,
        enabled: parameters['stopOnError'] == 'true',
      );
      while (DateTime.now().isBefore(deadline)) {
        final current = NavigationTracker.currentRoute;
        if (current == route) {
          return ServiceExtensionResponse.result(
            json.encode({'status': 'reached', 'route': route}),
          );
        }
        if (errors.reason() case final why?) {
          return ServiceExtensionResponse.error(
            ServiceExtensionResponse.extensionError,
            why,
          );
        }
        await Future.delayed(const Duration(milliseconds: 100));
      }
      final current = NavigationTracker.currentRoute;
      return ServiceExtensionResponse.error(
        ServiceExtensionResponse.extensionError,
        'Timeout: route "$route" not reached within ${timeoutMs}ms (currently on "$current")',
      );
    });

    // -- ext.flutterpilot.waitForWidget ---------------------------------------
    registerExtension('ext.flutterpilot.waitForWidget', (
      method,
      parameters,
    ) async {
      final key = parameters['key'];
      // 5000 is the default the server copies for `tap_widget`'s `waitFor:`
      // (packages/fp_server/lib/src/tools/ui_automation_tools.dart,
      // which points back here): change one, change the other.
      final timeoutMs = int.tryParse(parameters['timeoutMs'] ?? '5000') ?? 5000;
      if (key == null) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          'Missing key',
        );
      }
      final deadline = DateTime.now().add(Duration(milliseconds: timeoutMs));
      Duration pollInterval = const Duration(milliseconds: 50);
      while (DateTime.now().isBefore(deadline)) {
        final element = _WidgetExtensions._findTarget(
          key,
          parameters['visibility'] ?? 'visible',
        );
        if (element != null) {
          TestRecorder.add('waitFor', element: element);
          return ServiceExtensionResponse.result(
            json.encode({
              'status': 'found',
              'key': key,
              'postActionState': await FlutterPilot.getPostActionState(
                previousRoute: parameters['previousRoute'],
              ),
            }),
          );
        }
        await Future.delayed(pollInterval);
        // Increase poll interval up to 200ms to reduce CPU
        if (pollInterval.inMilliseconds < 200) {
          pollInterval = Duration(
            milliseconds: (pollInterval.inMilliseconds * 1.5).round(),
          );
        }
      }
      return ServiceExtensionResponse.error(
        ServiceExtensionResponse.extensionError,
        'Timeout: widget "$key" not found within ${timeoutMs}ms',
      );
    });

    // -- ext.flutterpilot.notOnScreen -----------------------------------------
    // Which of the files just edited draw nothing on this screen, so that
    // "0 new errors" is not taken for a check of them.
    registerExtension('ext.flutterpilot.notOnScreen', (
      method,
      parameters,
    ) async {
      final files = jsonDecode(parameters['files'] ?? '[]') as List;
      return ServiceExtensionResponse.result(
        json.encode({
          if (SourceLocator.available)
            'files': SourceLocator.notOnScreen(files.cast<String>()),
        }),
      );
    });

    // -- ext.flutterpilot.screenNow -------------------------------------------
    // What an action's response says about the screen (route, tappable
    // elements, new errors, still loading), for the tools that only wait or
    // navigate: without it each was followed by a get_app_summary.
    registerExtension('ext.flutterpilot.screenNow', (method, parameters) async {
      return ServiceExtensionResponse.result(
        json.encode({
          'postActionState': await FlutterPilot.getPostActionState(),
        }),
      );
    });

    // -- ext.flutterpilot.waitForAnimation ------------------------------------
    registerExtension('ext.flutterpilot.waitForAnimation', (
      method,
      parameters,
    ) async {
      // 3000 is the default the server's `wait_for` copies for the timeoutMs it
      // sends (its `timeoutOf` fallback in
      // packages/fp_server/lib/src/tools/ui_automation_tools.dart,
      // which points back here); the server reads the `status` below for its
      // `timedOut` rather than that number.
      final timeoutMs = int.tryParse(parameters['timeoutMs'] ?? '3000') ?? 3000;
      final deadline = DateTime.now().add(Duration(milliseconds: timeoutMs));
      var stableFrames = 0;
      while (DateTime.now().isBefore(deadline)) {
        final scheduler = SchedulerBinding.instance;
        final busy =
            scheduler.hasScheduledFrame || scheduler.transientCallbackCount > 0;
        if (busy) {
          stableFrames = 0;
        } else {
          stableFrames++;
          if (stableFrames >= 2) {
            await WidgetsBinding.instance.endOfFrame;
            return ServiceExtensionResponse.result(
              json.encode({'status': 'settled', 'stableFrames': stableFrames}),
            );
          }
        }
        await Future.delayed(const Duration(milliseconds: 16));
      }
      return ServiceExtensionResponse.result(
        json.encode({
          'status': 'timeout',
          // A spinner, or the cursor that iOS fades in a focused field,
          // never stops. The screen around it can still be done moving.
          'screenStill': await FlutterPilot._waitForScreenSettled(
            timeout: const Duration(milliseconds: 500),
          ),
          'note': 'Animation may still be running',
          'transientCallbackCount':
              SchedulerBinding.instance.transientCallbackCount,
        }),
      );
    });

    // -- ext.flutterpilot.simulateDeepLink ------------------------------------
    registerExtension('ext.flutterpilot.simulateDeepLink', (
      method,
      parameters,
    ) async {
      final url = parameters['url'];
      if (url == null) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          'Missing required parameter: url',
        );
      }
      try {
        await _pushRoute(url, deepLink: true);
        TestRecorder.add('skipped', data: {'what': 'navigate_to $url'});
        return ServiceExtensionResponse.result(
          json.encode({'status': 'success', 'url': url}),
        );
      } catch (e) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.extensionError,
          'Deep link failed: $e',
        );
      }
    });

    // -- ext.flutterpilot.setOrientation --------------------------------------
    registerExtension('ext.flutterpilot.setOrientation', (
      method,
      parameters,
    ) async {
      final orientation = parameters['orientation'];
      final List<DeviceOrientation> preferred;
      switch (orientation) {
        case 'portrait':
          preferred = [
            DeviceOrientation.portraitUp,
            DeviceOrientation.portraitDown,
          ];
        case 'landscape':
          preferred = [
            DeviceOrientation.landscapeLeft,
            DeviceOrientation.landscapeRight,
          ];
        case 'all':
          preferred = DeviceOrientation.values;
        default:
          return ServiceExtensionResponse.error(
            ServiceExtensionResponse.invalidParams,
            'orientation must be: portrait | landscape | all',
          );
      }
      final platform = defaultTargetPlatform;
      final isDesktop =
          platform == TargetPlatform.macOS ||
          platform == TargetPlatform.linux ||
          platform == TargetPlatform.windows;
      await SystemChrome.setPreferredOrientations(preferred);
      if (!isDesktop) {
        final view =
            WidgetsBinding.instance.platformDispatcher.views.firstOrNull;
        final deadline = DateTime.now().add(const Duration(seconds: 2));
        while (DateTime.now().isBefore(deadline)) {
          await InteractionManager.pumpAndSettleAdaptive();
          if (view != null) {
            final isLandscape =
                view.physicalSize.width > view.physicalSize.height;
            if (orientation == 'landscape' && isLandscape) break;
            if (orientation == 'portrait' && !isLandscape) break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }
      return ServiceExtensionResponse.result(
        json.encode({
          'status': isDesktop ? 'skipped' : 'success',
          'orientation': orientation,
          'note': isDesktop
              ? 'Not applicable on desktop; window size is controlled by the OS.'
              : null,
        }),
      );
    });
  }
}

/// Navigates to [route]: a router plugin's handler first, then pushNamed for
/// apps using [NavigationTracker];
/// Router-based apps (go_router, auto_route) and deep links go through
/// [WidgetsBinding.handlePushRoute] — the same entry point the OS uses.
Future<void> _pushRoute(String route, {bool deepLink = false}) async {
  if (!deepLink && NavigationTracker.customNavigateHandler != null) {
    if (await NavigationTracker.customNavigateHandler!(route)) {
      await _pumpAndSettleRoute();
      return;
    }
  }
  final nav = NavigationTracker.navigatorState;
  if (!deepLink && nav != null && nav.mounted) {
    nav.pushNamed(route);
    await _pumpAndSettleRoute();
    return;
  }
  // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
  await WidgetsBinding.instance.handlePushRoute(route);
  await _pumpAndSettleRoute();
}

Future<void> _pumpAndSettleRoute() async {
  WidgetsBinding.instance.scheduleFrame();
  try {
    await WidgetsBinding.instance.endOfFrame;
  } catch (_) {}
  await FlutterPilot._waitForScreenSettled();
}

RouterDelegate<Object?>? _rootRouterDelegate() {
  RouterDelegate<Object?>? found;
  void visit(Element e) {
    if (found != null) return;
    final w = e.widget;
    if (w is Router) {
      found = w.routerDelegate;
      return;
    }
    e.visitChildren(visit);
  }

  final root = WidgetsBinding.instance.rootElement;
  if (root != null) visit(root);
  return found;
}
