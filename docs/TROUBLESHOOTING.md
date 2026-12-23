# FlutterPilot Troubleshooting Guide

Comprehensive troubleshooting for common FlutterPilot issues.

## Table of Contents
- [Installation Issues](#installation-issues)
- [Connection Issues](#connection-issues)
- [Tool Execution Issues](#tool-execution-issues)
- [Performance Issues](#performance-issues)
- [Plugin Issues](#plugin-issues)
- [Platform-Specific Issues](#platform-specific-issues)
- [Advanced Debugging](#advanced-debugging)
- [FAQ](#faq)

---

## Installation Issues

Run `fp doctor` in your app first: it checks the setup and prints the fix for
each problem. [SETUP.md](./SETUP.md) has the install steps.

### `fp` is not found after installing

Pub's folder is not on your `PATH`: add `$HOME/.pub-cache/bin` (macOS, Linux)
or `%LOCALAPPDATA%\Pub\Cache\bin` (Windows) and open a new terminal.

### "could not find package fp_cli" (or fp_server, fp_supabase) at pub.dev

It is not published there yet. Install the CLI from git as in
[SETUP.md](./SETUP.md), then run `fp setup`: it takes the app's packages from
git as well.

### `fp setup` left a plugin out, or `flutter pub get` fails

The plugin needs a version of a package that your app does not allow; the
message from pub names it. FlutterPilot works without the plugin. To get it,
raise that package in `pubspec.yaml` and run `fp setup` again.

### The app does not compile after an update

Run `fp upgrade` in the app, so that the SDK and all plugins come from the same
version, then relaunch (a hot restart does not load new packages).

---

## Connection Issues

### The agent has no FlutterPilot tools

1. `fp doctor` says whether a client is configured and its server exists;
   `fp mcp install` fixes both.
2. Restart the AI client in the app's folder. Clients read the config at start.
3. A client that never refreshes its tool list needs
   `fp mcp install --static-tools`.

### The server does not find the app

The app must run in debug or profile mode: release builds have no VM service.
It is found by itself, whether the agent, `flutter run`, `fp dev` or an IDE
started it. `fp doctor` says what it finds, and which phones are asleep, locked
or not connected. To name one app yourself, pass the URI that `flutter run`
prints to the server with `--uri`.

---

### "Extension not found in any isolate"

**Problem**: Server calls extension but gets "not found" error.

**Causes**:
- Plugin not initialized (e.g., `Bloc.observer = BlocPilotObserver()` missing)
- FlutterPilot.initialize() not called first
- App crashed
- Wrong isolate targeted

**Check Plugin Registration**:

```dart
// ❌ WRONG
void main() {
  FlutterPilot.initialize();
  runApp(MyApp());  // Missing Bloc.observer!
}

// ✅ CORRECT
void main() {
  FlutterPilot.initialize();
  Bloc.observer = BlocPilotObserver();  // Must add this
  runApp(MyApp());
}
```

**Verify with get_app_summary(setup: true)**:

```bash
# Server has a diagnostic tool:
# "get_app_summary(setup: true)" shows which plugins loaded
# If you don't see your plugin, init is wrong
```

**Check Initialization Order**:

```dart
void main() {
  // 1. Initialize FlutterPilot FIRST
  FlutterPilot.initialize();
  
  // 2. Then register observers
  Bloc.observer = BlocPilotObserver();
  
  // 3. Then run app
  runApp(MyApp());
}
```

---

### "Timeout waiting for VM service response"

**Problem**: Server calls extension but times out.

**Causes**:
- App is hanging/frozen
- Extension handler is slow (>15 seconds)
- Network latency (slow WiFi)
- Too many isolates (rare)

**Solutions**:

```bash
# Check if app is responsive
# Try capturing a screenshot (simple operation)
# If screenshot times out, app is likely frozen

# Option 1: Restart app
flutter run  # Kill + restart

# Option 2: If app is slow, use longer timeout
# (requires source modification in server)

# Option 3: Check for infinite loops in app code
# Common causes:
# - Bloc.add() in build()
# - Widget.didChangeDependencies() with setState()
# - RenderObject laying out in paint()
```

---

## Tool Execution Issues

### "Tool not found: get_widget_tree"

**Problem**: Server responds with "Tool not registered".

**Causes**:
- Typo in tool name
- Tool requires plugin not loaded
- Using old tool name (deprecated)

**Solutions**:

1. **Check tool name spelling**:
   ```bash
   # Correct: get_widget_tree
   # Wrong: getWidgetTree, get_widget_tree_widget, etc.
   ```

2. **List available tools**:
   ```bash
   # Server tool: "call_custom_tool()" shows all registered tools
   ```

3. **Check plugin requirements**:
   ```bash
   # Some tools need plugins:
   # get_state → requires fp_bloc
   # get_state → requires fp_riverpod
   # get_network_logs → requires fp_dio
   ```

---

### "Tool returned error: validation failed"

**Problem**: Tool executes but returns validation error.

**Example**:
```json
{
  "error": "[validation] Expected key 'submitButton' but widget not found"
}
```

**Causes**:
- Widget key doesn't exist
- Typo in key name
- Widget not mounted (off-screen, hidden)
- Key type mismatch (ValueKey vs ObjectKey)

**Solutions**:

```dart
// First, verify widget exists:
// 1. Capture screenshot to see UI
// 2. Call get_widget_tree to inspect hierarchy
// 3. Look for your widget and its key

// Make sure key matches exactly:
FloatingActionButton(
  key: const ValueKey('submitBtn'),  // ← Exactly 'submitBtn'
  onPressed: () {},
)

// If widget is dynamically created, verify:
// - It's actually built (not hidden in if statement)
// - It's in the current route/page
// - No typos in key name
```

---

### "Tool returned: {error: extension method took too long}"

**Problem**: Tool execution exceeded 15-second timeout.

**Causes**:
- Widget tree is extremely deep (10,000+ nodes)
- Device is slow
- Another tool is running simultaneously
- Extension handler has slow operation

**Solutions**:

1. **Limit widget tree depth**:
   ```bash
   # Use maxDepth parameter (if available):
   get_widget_tree maxDepth=20  # Only first 20 levels
   ```

2. **Simplify widget tree** in app:
   ```dart
   // ❌ Bad: deeply nested
   Scaffold(
     body: Column(
       children: [
         Row(children: [...]),
         Column(children: [
           Row(children: [
             Column(children: [...])  // 4 levels deep
           ])
         ])
       ],
     ),
   )

   // ✅ Better: extract widgets
   Scaffold(
     body: Column(
       children: [
         MyHeaderRow(),  // Extract
         MyDetailColumn(),  // Extract
       ],
     ),
   )
   ```

3. **Restart app** to clear old state

---

### "Image/screenshot is blank or corrupted"

**Problem**: `capture_screenshot` returns unreadable data.

**Causes**:
- App is still initializing (splash screen)
- Widget rendering failed
- GPU/rendering issue
- Data corruption in transit

**Solutions**:

```bash
# 1. Wait for app to fully load
# 2. Trigger some UI (navigate, scroll) to ensure rendering
# 3. Try screenshot again

# 3. If still corrupted, check:
# - Console for rendering errors
# - Device has enough GPU memory
# - No extreme widget transformations
```

---

## Performance Issues

### "App is very slow after initializing FlutterPilot"

**Problem**: Frame rate drops, jank visible.

**Causes**:
- Debugger is attached (common, expected)
- FlutterPilot overhead is real (~2% on normal apps)
- Plugin is tracking too much state
- Buffer size is too large

**Solutions**:

```bash
# 1. Check if debugger is attached:
flutter run  # With debugger: "Debugger and DevTools are available..."

# 2. If debugger is attached, that's the main cause
# Release mode won't have this:
flutter run --release  # But then no hot reload

# 3. For production perf test:
flutter build apk --release
# Then measure performance

# 4. If truly slow, check plugins are minimal:
# Only load plugins you actually use
```

---

### "Memory usage grows over time"

**Problem**: App RAM increases every minute.

**Causes**:
- Screenshot baseline cache unbounded (fixed in round 5)
- Plugin state maps growing without limit (fixed in round 5)
- Buffers not being trimmed
- Event listeners not unregistered

**Check Plugin State**:

```bash
# Server tool: get_app_summary(setup: true)
# Shows buffer usage and plugin state size
# If any is huge (>100MB), that's the leak
```

**Solutions**:

```dart
// Ensure plugins are initializing correctly:
void main() {
  FlutterPilot.initialize();
  
  // Add plugins AFTER FlutterPilot.initialize()
  Bloc.observer = BlocPilotObserver();  // ← After init
  
  runApp(MyApp());
}

// If memory still grows:
// 1. Check app code for event listener leaks
// 2. Verify dispose() methods are called
// 3. Profile with Android Studio Profiler / Xcode Instruments
```

---

### "Hot reload is slow"

**Problem**: After code change, `flutter run` takes >5 seconds to reload.

**Causes**:
- Large widget tree (not FlutterPilot's fault)
- Plugins resetting state (expected)
- VM service overloaded

**Expected Behavior**:

Hot reload with FlutterPilot plugins:
1. Code recompiled (~1-2 seconds)
2. Plugins reset state (~0.5 seconds)
3. Widget tree rebuilt (~1-3 seconds depending on size)

**Normal total**: 2-6 seconds. If >10 seconds, check app size.

---

## Plugin Issues

### "Plugin X says 'SDK not initialized'"

**Problem**: Warning log appears but plugin doesn't work.

**Cause**: `FlutterPilot.initialize()` called after plugin observer registered.

**Wrong**:
```dart
void main() {
  Bloc.observer = BlocPilotObserver();  // Too early!
  FlutterPilot.initialize();
  runApp(MyApp());
}
```

**Correct**:
```dart
void main() {
  FlutterPilot.initialize();  // First
  Bloc.observer = BlocPilotObserver();  // Second
  runApp(MyApp());
}
```

---

### "Bloc state is empty / not tracked"

**Problem**: `get_state` returns no blocs.

**Causes**:
- Bloc.observer not set
- Bloc not used yet (empty map)
- Bloc.observer set in wrong place

**Debug Steps**:

```dart
// Verify observer is set:
void main() {
  FlutterPilot.initialize();
  
  debugPrint('Observer before: ${Bloc.observer}');
  Bloc.observer = BlocPilotObserver();
  debugPrint('Observer after: ${Bloc.observer}');  // Should not be null
  
  runApp(MyApp());
}

// Create a test bloc to verify tracking:
class CounterBloc extends Bloc<CounterEvent, int> {
  CounterBloc() : super(0) {
    on<IncrementEvent>((event, emit) => emit(state + 1));
  }
}

// In widget:
BlocProvider(
  create: (_) => CounterBloc(),
  child: MyWidget(),
)
```

---

### "Multiple Bloc instances overwrite state"

**Problem**: Two instances of same Bloc type show only one in `get_state`.

**Cause**: Bloc plugin keys by type name only. Two instances collide.

**Known Issue** (tracked in GitHub #XX):
```dart
// ❌ Both instances lose separately
final bloc1 = MyBloc();
final bloc2 = MyBloc();  // ← bloc2 overwrites bloc1
```

**Workaround** (current limitation):
- Use different Bloc types
- Or wait for fix in next release

**Monitoring**:
- Follow issue #XX for progress
- Use `get_widget_tree` as alternative to inspect state

---

### "Riverpod state not syncing"

**Problem**: `get_state` doesn't show current values.

**Cause**: ProviderScope observer not set, or multiple ProviderScopes.

**Setup (Important)**:

```dart
void main() {
  FlutterPilot.initialize();
  
  runApp(
    ProviderScope(
      observers: [RiverpodPilotObserver()],  // ← Required
      child: MyApp(),
    ),
  );
}
```

**Multi-Container Issue**:

```dart
// ❌ Multiple ProviderScopes cause sync issues
Scaffold(
  body: ProviderScope(  // Scope 1
    child: PageOne(),
  ),
  drawer: ProviderScope(  // Scope 2 ← Collides with Scope 1
    child: PageTwo(),
  ),
)

// ✅ Single root ProviderScope
void main() {
  runApp(
    ProviderScope(
      observers: [RiverpodPilotObserver()],
      child: MyApp(),  // All pages inside single scope
    ),
  );
}
```

---

### "HTTP mocks from DioPilot not working"

**Problem**: `mock_http_response` succeeds but requests still hit real endpoints.

**Cause**: Dio instance not using DioPilotInterceptor.

**Setup**:

```dart
import 'package:fp_dio/fp_dio.dart';

// At app root:
final dio = Dio();

void main() {
  FlutterPilot.initialize();
  
  // ← Critical: add interceptor
  dio.interceptors.add(DioPilotInterceptor());
  
  // Then use this dio instance everywhere
  runApp(MyApp());
}

// In HTTP calls:
try {
  final response = await dio.get('https://api.example.com/users');
  // If mock was added, returns mock response
} catch (e) {
  // If no mock, makes real request
}
```

**Verify Interceptor**:
```bash
# Use get_network_logs tool
# Should see your mock interceptor in the request log
```

---

### "SharedPreferences returns sensitive data"

**Problem**: API keys visible in `get_shared_preferences`.

**Important**: This is expected behavior. SharedPreferences is **not encrypted**.

**Recommendation**:
```dart
// Store sensitive data securely:
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

const storage = FlutterSecureStorage();
await storage.write(key: 'api_key', value: '...');

// FlutterPilot cannot access encrypted storage (by design)
// This is correct security behavior
```

---

## Platform-Specific Issues

### iOS: "Xcode build failed"

**Problem**: `flutter run -d ios` fails with build error.

**Common Causes**:

1. **CocoaPods cache**:
   ```bash
   cd ios
   rm -rf Pods
   rm Podfile.lock
   cd ..
   flutter pub get
   flutter run -d ios
   ```

2. **Xcode version mismatch**:
   ```bash
   xcode-select --install
   xcode-select -p  # Should show: /Applications/Xcode.app/...
   ```

3. **Min iOS version too low**:
   ```bash
   # Edit ios/Podfile:
   # platform :ios, '11.0'  ← Should be >= 11.0
   ```

---

### Android: "Gradle build failed"

**Problem**: `flutter run -d android` fails.

**Solutions**:

```bash
# 1. Clean
flutter clean

# 2. Get dependencies
flutter pub get

# 3. Try building again
flutter run -d android

# 4. If still fails, check gradle cache
rm -rf ~/.gradle/caches
flutter pub get
flutter run -d android
```

---

### Android: "Target SDK version mismatch"

**Problem**: Build fails with "targetSdk 33 but app requires 34".

**Fix** (`android/app/build.gradle`):
```gradle
android {
  compileSdk = 34  // Update to latest
  
  defaultConfig {
    targetSdk = 34  // Update to match
    minSdk = 21  // FlutterPilot supports 21+
  }
}
```

---

### Web

`flutter run -d chrome` works through the Dart Tooling Daemon: inspecting,
driving, state plugins and hot restart. The `native_*` tools and the CPU, memory and
HTTP profiles do not work there.

---

## FAQ

### Q: Will FlutterPilot slow down my production app?

**A**: No. In a release build `FlutterPilot.initialize()` and the plugins return at once and record nothing.

### Q: Can I use FlutterPilot with my iOS app on macOS?

**A**: Yes: in the iOS simulator, on a phone, and as a macOS desktop app.

### Q: Does FlutterPilot work with Flutter Web?

**A**: Yes, in debug mode. See [Web](#web).

### Q: Can I use FlutterPilot in a production app for telemetry?

**A**: Not recommended. It's designed for development. For production, use standard analytics instead.

### Q: How do I reset plugin state without restarting?

**A**: Hot reload will reset all plugin state. Use `flutter run` and hot reload (R) to trigger.

### Q: Can I mock multiple endpoints at once?

**A**: Yes, call `mock_http_response` multiple times, once per urlPattern.

### Q: What if my widget key is null?

**A**: That is fine. Tools also find widgets by visible text, tooltip, or type and label, such as `ElevatedButton['Log In']`.

### Q: Will FlutterPilot work with custom State Managers I wrote?

**A**: Only if you create a FlutterPilot plugin for it. See [PLUGINS.md](../docs/PLUGINS.md) for guide.

---

## Still Having Issues?

1. **Check [docs/](../docs/)** for more detailed guides
2. **Search [GitHub Issues](https://github.com/abugeek/FlutterPilot/issues)**
3. **Open a new issue** with:
   - Error message (exact)
   - Minimal reproducible example
   - Platform (iOS/Android/Web/macOS/Windows)
   - FlutterPilot version
   - Flutter/Dart version (`flutter --version`)
