part of '../fp_server.dart';

typedef _Step = Map<String, dynamic>;
typedef _Path = List<_Step>;

_Step _step(String tool, [Map<String, dynamic> args = const {}]) => {
  'tool': tool,
  'arguments': args,
};

// A flow-only assertion. It checks the postcondition again, never the old
// file:line (fixes move code). No arbitrary tool dispatch from saved files.
enum _Kind { hang, exception, overflow, blank, trapped, loading, inert }

void _validateProbe(List steps) {
  final kind = chainStep(steps.last)?.arguments['kind'];
  if (chainStep(steps.last)?.arguments.length != 1 ||
      !_Kind.values.any((k) => k.name == kind)) {
    throw const FormatException('Unknown assert_recovered check.');
  }
  for (final raw in steps.take(steps.length - 1)) {
    final step = chainStep(raw);
    if (step == null) throw const FormatException('Invalid exploration step.');
    _extension(step);
  }
}

(String, Map<String, dynamic>) _extension(ChainStep step) {
  final a = step.arguments;
  if (step.tool == 'gesture_widget' &&
      a.length == 3 &&
      a['key'] is String &&
      a['gesture'] == 'swipe' &&
      const {'left', 'right', 'up', 'down'}.contains(a['direction'])) {
    return ('swipeWidget', {'key': a['key'], 'direction': a['direction']});
  }
  if (a.length != (step.tool == 'enter_text' ? 2 : 1)) {
    throw FormatException('Unexpected arguments for ${step.tool}.');
  }
  return switch (step.tool) {
    'tap_widget' when a['key'] is String => ('tapWidget', {'key': a['key']}),
    'enter_text' when a['key'] is String && a['text'] is String => (
      'enterText',
      {'key': a['key'], 'text': a['text']},
    ),
    'press_key' when a['key'] == 'back' => ('pressBack', {}),
    'press_key' when a['key'] == 'enter' => ('pressKey', {'key': 'enter'}),
    'scroll_into_view'
        when a['fraction'] is num && a['fraction'] >= 0 && a['fraction'] <= 1 =>
      ('scrollToFraction', {'fraction': '${a["fraction"]}'}),
    'set_app_settings' when a['textScale'] == 2 => (
      'setTextScaleFactor',
      {'scale': '2'},
    ),
    'set_app_settings' when a['windowSize'] == '844x390' => (
      'crawlScreen',
      {'explore': 'true', 'size': '844x390'},
    ),
    'simulate_network'
        when const ['offline', 'slow_3g'].contains(a['condition']) =>
      ('simulateNetwork', {'condition': a['condition']}),
    _ => throw FormatException('Invalid explore step: ${step.tool}'),
  };
}

class _Issue {
  _Issue(this.kind, this.location, this.message);
  final _Kind kind;
  final String location;
  final String message;
  String get id =>
      '${kind.name}:$location${kind == _Kind.exception ? ":${message.split(':').first}" : ""}';
  @override
  String toString() => '${kind.name} $location — $message';
}

String? _location(Object? source) =>
    RegExp(r'\blib/[^():\s]+\.dart:\d+').firstMatch('$source')?[0];

String? _frame(String package, Object? stack) {
  final match = RegExp(
    '${RegExp.escape(package)}'
    r'([^():\s]+\.dart:\d+)',
  ).firstMatch('$stack');
  return match == null ? _location(stack) : 'lib/${match[1]}';
}

class _Observation {
  Map<String, dynamic>? screen;
  final issues = <String, _Issue>{};
  String? error;
  String? image;
  List<String> content = const [];
  String? marker;
  bool get unmocked => marker != null;
  void add(_Kind kind, String? at, String message) {
    if (at == null) {
      error ??= 'Cannot locate ${kind.name}: ${_brief(message)}';
      return;
    }
    final issue = _Issue(kind, at, _brief(message));
    issues[issue.id] = issue;
  }
}

bool _solid(String png) {
  final image = img.decodePng(base64Decode(png));
  if (image == null || image.width < 100 || image.height < 100) return false;
  final pixel = image.getPixel(0, 0);
  // The debug banner is part of the shell's screenshot.
  return image.every(
    (p) =>
        (p.x > image.width * .7 && p.y < image.height * .15) ||
        (p.r == pixel.r && p.g == pixel.g && p.b == pixel.b),
  );
}

/// One independent attempt, including during minimization and fp flows.
/// The SDK guard is installed before main. Never discover or adopt an app.
class _Probe {
  _Probe(this.app, this.seed, this.steps, {this.capture = false});
  final _FlowRun app;
  final Map<String, dynamic> seed;
  final _Path steps;
  final bool capture;
  final result = _Observation();
  FlutterPilotServer get server => app.server;
  late final package = 'package:${headlessAppName(app.build.root)}/';

  Future<Map<String, dynamic>> _call(
    String name, [
    Map<String, dynamic> args = const {},
  ]) async {
    final r = await server
        ._callExtensionRaw('ext.flutterpilot.$name', args)
        .timeout(const Duration(seconds: 4));
    if (r.isError && isNoAnswer(r.errorMessage ?? '')) {
      throw TimeoutException(r.errorMessage);
    }
    if (r.isError || r.data == null) {
      throw StateError(r.errorMessage ?? 'Missing $name result');
    }
    return r.data!;
  }

  Future<Map<String, dynamic>> _screen() async {
    final screen = await _call('crawlScreen', {'explore': 'true'});
    if (screen['shape'] == null) {
      throw StateError('Update fp_sdk for fp explore.');
    }
    return screen;
  }

  Future<String> _image() async =>
      (await _call('captureScreenshot', {'scale': '0.5'}))['data'] as String;

  Future<_Observation> run(Duration remaining, {String? windowSize}) async {
    try {
      await _drive(
        windowSize ??
            '${headlessDefaultSize.width}x${headlessDefaultSize.height}',
      ).timeout(remaining);
    } catch (e) {
      // A finder failure can include the entire visible list of app data.
      result.error = _brief('$e'.split('HINT:').first);
    } finally {
      try {
        result.marker = await app.close(
          passed: result.error == null && result.issues.isEmpty,
        );
      } catch (e) {
        result.error = 'Cleanup: ${_brief(e)}';
      }
    }
    return result;
  }

  Future<void> _drive(String size) async {
    await app.start(seed, size);
    var screen = await _screen();
    final seen = <String>{};
    Map? before;
    String? prior;
    String? button;
    for (final raw in steps) {
      final step = chainStep(raw)!;
      final (method, args) = _extension(step);
      before = screen;
      seen.addAll((screen['labels'] as List? ?? []).whereType<String>());
      final last = identical(raw, steps.last);
      // Only an explicit forward affordance promises navigation. Unchanged
      // Save, Share, Copy, etc. can have perfectly valid invisible effects.
      if (last && method == 'tapWidget') {
        final control = (screen['controls'] as List)
            .whereType<Map>()
            .where(
              (c) =>
                  (c['key'] ?? c['text']) == args['key'] &&
                  '${c["type"]}'.endsWith('Button') &&
                  RegExp(
                    r'^(next|continue|proceed)$',
                    caseSensitive: false,
                  ).hasMatch('${c["text"]}'),
            )
            .singleOrNull;
        button = _location(control?['source']);
        // Let ink and tab transitions from the previous step settle before
        // comparing pixels. Never infer inactivity from the route alone.
        if (button != null) {
          await Future<void>.delayed(const Duration(milliseconds: 450));
          screen = before = await _screen();
        }
      }
      if (last && (capture || button != null)) prior = await _image();
      try {
        await _call(method, args);
        if (last) await Future<void>.delayed(const Duration(milliseconds: 300));
        screen = await _screen();
      } on TimeoutException {
        final vm = server._vmService!;
        final id = await server._uiIsolateId(
          vm,
          server._activeContext?.cachedMainIsolateId,
        );
        if (id == null || !last) rethrow;
        final why = await diagnoseNoAnswer(
          vm,
          await vm.getIsolate(id),
          appUriPrefixes: [package],
        ).timeout(const Duration(seconds: 3));
        if (!why.contains('busy in Dart code') ||
            _frame(package, why) == null) {
          rethrow;
        }
        result.add(
          _Kind.hang,
          _frame(package, why),
          'No UI response for ≥3s, interrupted in app code (pre-action image)',
        );
        result.image = prior;
        return;
      }
    }

    if (steps.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      screen = await _screen();
    }
    final controls = screen['controls'] as List;
    final back =
        steps.lastOrNull?['tool'] == 'press_key' &&
        chainStep(steps.last)?.arguments['key'] == 'back';
    final empty =
        controls.isEmpty &&
        screen['content'] == false &&
        screen['page'] != null;
    final loading =
        screen['loading'] == true &&
        screen['progress'] != null &&
        controls.every((c) => c['type'] == 'BackButton');
    final trapped = back && controls.isEmpty && screen['depth'] > 1;
    bool same(Map? a, Map b) =>
        a != null &&
        a['route'] == b['route'] &&
        a['depth'] == b['depth'] &&
        a['changes'] == b['changes'] &&
        jsonEncode(a['shape']) == jsonEncode(b['shape']) &&
        jsonEncode(a['controls']) == jsonEncode(b['controls']);
    if ((screen['errors'] as List).isEmpty &&
        (loading ||
            empty ||
            ((trapped || button != null) && same(before, screen)))) {
      final initial = screen;
      final wait = Stopwatch()..start();
      do {
        await Future<void>.delayed(
          Duration(milliseconds: loading ? 500 : 2000),
        );
        screen = await _screen();
      } while (loading &&
          wait.elapsed.inSeconds < 10 &&
          screen['loading'] == true &&
          same(initial, screen));
      if (same(initial, screen) && (screen['errors'] as List).isEmpty) {
        if (loading && screen['loading'] == true) {
          result.add(
            _Kind.loading,
            _location(screen['progress']),
            'Indeterminate loading unchanged for 10s',
          );
        } else if (empty &&
            screen['content'] == false &&
            _solid(await _image())) {
          result.add(
            _Kind.blank,
            _location(screen['page']),
            'Solid, empty page for 2s',
          );
        } else if (trapped && same(before, screen)) {
          result.add(
            _Kind.trapped,
            _location(screen['page']),
            'Back left a stacked page with no controls unchanged',
          );
        } else if (button != null &&
            same(before, screen) &&
            prior == await _image()) {
          result.add(
            _Kind.inert,
            button,
            'Forward button left pixels, route and observed state unchanged for 2s',
          );
        }
      }
    }
    result.screen = screen;
    if (before != null && before['labels'] != null) {
      result.content = journeyContent(seen, screen);
    }
    for (final e in (screen['errors'] as List).whereType<Map>()) {
      final message = '${e["exception"]}'.split('\n').first;
      final overflow = message.contains('RenderFlex overflowed');
      if (e['library'] == 'image resource service' ||
          message.contains('MissingPluginException')) {
        result.error ??= 'Unsupported in this shell: ${_brief(message)}';
        continue;
      }
      final at = overflow
          ? _location(e['widget'])
          : _frame(package, e['stackTrace']);
      result.add(overflow ? _Kind.overflow : _Kind.exception, at, message);
    }
    if (capture && result.issues.isNotEmpty) result.image = await _image();
  }
}

Future<bool> _replayProbe(
  _FlowRun app,
  HeadlessFlow flow,
  int index,
  String reportName,
  void Function(String) emit,
) async {
  final steps = flow.steps.take(flow.steps.length - 1).cast<_Step>().toList();
  final result = await _Probe(
    app,
    flow.seed,
    steps,
    capture: true,
  ).run(const Duration(seconds: 60), windowSize: flow.windowSize);
  final build = app.build;
  final errors = [
    ?result.error,
    if (result.unmocked) 'Unmocked HTTP',
    ...result.issues.values.map((i) => i.toString()),
  ];
  if (result.image case final png?) {
    final file = File(
      '${build.root.path}/flutterpilot/reports/$reportName/$index.png',
    );
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(base64Decode(png));
    errors.add(path_pkg.relative(file.path, from: build.root.path));
  }
  emit(
    '${errors.isEmpty ? "PASS" : "FAIL"} ${flow.name} ${errors.join(" | ")}',
  );
  return errors.isEmpty;
}
