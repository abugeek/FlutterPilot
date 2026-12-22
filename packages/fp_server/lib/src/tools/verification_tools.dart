part of '../../fp_server.dart';

/// Verifying a feature against acceptance criteria, with evidence
/// (ROADMAP §8): the agent drives and checks as usual; this attributes each
/// call to a criterion and writes a pass/fail report.
mixin _VerificationToolsMixin
    on
        _FlutterPilotServerBase,
        _DevtoolsToolsMixin,
        _TestGenerationToolsMixin,
        _ScenarioToolsMixin {
  Directory? _reportDir;

  /// Where each criterion's network and error lists started.
  Set<Object?> _requestIdsBefore = {};
  String _lastErrorBefore = '';

  void _registerVerificationTools() {
    _tool(
      'verify_feature',
      description:
          'Verifies a feature against criteria and writes report.md. Pass '
          'feature + criteria (with optional asserts), or select criterion N '
          'then finish: true.',
      inputSchema: ToolInputSchema(
        properties: {
          'feature': JsonSchema.string(description: 'What is verified.'),
          'criteria': JsonSchema.array(
            items: JsonSchema.string(),
            description: 'Acceptance criteria, one sentence each.',
          ),
          'scenario': JsonSchema.string(
            description: 'With criteria: load this scenario first.',
          ),
          'criterion': JsonSchema.integer(
            description:
                'The criterion (1-based) the next calls are evidence for; '
                'picking one again starts its evidence over.',
          ),
          'assert': JsonSchema.object(
            description: 'Assertion map for the selected criterion.',
          ),
          'asserts': JsonSchema.array(
            items: JsonSchema.object(),
            description: 'List of assertion maps matching criteria.',
          ),
          'finish': JsonSchema.boolean(
            description: 'Close the last criterion and write the report.',
          ),
        },
      ),
      callback: (params, extra) async {
        // Validate the entire plan before loading a scenario, replacing a
        // verification or clearing any evidence in _selectCriterion.
        final criteria = params['criteria'] as List?;
        final asserts = params['asserts'] as List?;
        final single = params['assert'] as Map<String, dynamic>?;
        if (criteria != null && params['criterion'] != null) {
          return _verifyError('Pass criteria or criterion separately.');
        }
        if (single != null && params['criterion'] == null) {
          return _verifyError('assert needs a criterion.');
        }
        if (asserts != null &&
            (criteria == null || asserts.length != criteria.length)) {
          return _verifyError(
            'Pass one entry in asserts per item in criteria.',
          );
        }
        if (criteria != null &&
            criteria.any((c) => c is! String || c.trim().isEmpty)) {
          return _verifyError('Each criterion must be a non-empty string.');
        }
        final checks = <Map<String, dynamic>>[];
        final raw = asserts ?? [?single];
        for (final (i, check) in raw.indexed) {
          final path = asserts == null ? 'assert' : 'asserts[$i]';
          final checked = _inlineAssertion(check, path);
          if (checked.problem != null) return _verifyError(checked.problem!);
          checks.add(checked.args);
        }
        if (criteria != null) {
          final startResult = await _startVerification(
            params['feature']?.toString() ?? 'Feature',
            [for (final c in criteria) (c as String).trim()],
            params['scenario']?.toString(),
            extra,
          );
          if (startResult.isError || checks.isEmpty) return startResult;
          final v = _verification!;
          for (final (i, check) in checks.indexed) {
            await _selectCriterion(v, i + 1, extra);
            await _runInlineAssertion(v, check, extra);
          }
          if (params['finish'] != false) return _finishVerification(v, extra);
        }
        final v = _verification;
        if (v == null) {
          return _verifyError(
            'No verification running: start with feature and criteria.',
          );
        }
        if (params['criterion'] != null) {
          final n = int.tryParse('${params['criterion']}');
          if (n == null || n < 1 || n > v.criteria.length) {
            return _verifyError('criterion is 1–${v.criteria.length}.');
          }
          final selectRes = await _selectCriterion(v, n, extra);
          if (single == null) return selectRes;
          final result = await _runInlineAssertion(v, checks.single, extra);
          return CallToolResult(
            isError: result.failed,
            content: [
              ...selectRes.content,
              TextContent(text: 'Assert: ${result.text}'),
            ],
          );
        }
        if (params['finish'] == true) return _finishVerification(v, extra);
        return CallToolResult(
          content: [
            TextContent(
              text: [
                'Verifying ${v.feature}'
                    '${v.current == null ? '' : ', criterion ${v.current!.index}'}:',
                for (final c in v.criteria)
                  '${c.index}. ${c.text} — ${c.verdict.label} so far',
              ].join('\n'),
            ),
          ],
        );
      },
    );
  }

  /// Reuse assert_widget's argument gate. Its arguments are optional in
  /// isolation, but each criterion must specify one unambiguous check.
  ({Map<String, dynamic> args, String? problem}) _inlineAssertion(
    Map<String, dynamic> check,
    String path, {
    bool allowBatch = true,
  }) {
    final (args: args, problem: problem) = _toolArgGates['assert_widget']!(
      check,
    );
    if (problem != null) return (args: args, problem: '$path: $problem');
    final batch = args['asserts'];
    if (allowBatch && args.length == 1 && batch is List && batch.isNotEmpty) {
      final items = <Map<String, dynamic>>[];
      for (final (i, item) in batch.indexed) {
        final child = _inlineAssertion(
          item,
          '$path.asserts[$i]',
          allowBatch: false,
        );
        if (child.problem != null) return child;
        items.add(child.args);
      }
      return (args: {'asserts': items}, problem: null);
    }
    bool nonEmpty(Object? value) => value is String && value.trim().isNotEmpty;
    final valid =
        (nonEmpty(args['text']) &&
            args.keys.every(const {'text', 'exact'}.contains)) ||
        (nonEmpty(args['type']) &&
            args['count'] is int &&
            args['count'] >= 0 &&
            args.length == 2) ||
        (nonEmpty(args['key'] ?? args['target']) &&
            args.length == (args.containsKey('enabled') ? 2 : 1));
    return (
      args: args,
      problem: valid
          ? null
          : '$path needs text, key (optionally with enabled), or type with count.',
    );
  }

  /// Nested callbacks bypass the top-level MCP handler that normally records
  /// evidence. Attribute this check to the criterion we just selected.
  Future<({String text, bool failed})> _runInlineAssertion(
    Verification v,
    Map<String, dynamic> args,
    RequestHandlerExtra extra,
  ) async {
    final result = await _toolCallbacks['assert_widget']!(args, extra);
    final text = result.content
        .whereType<TextContent>()
        .map((c) => c.text)
        .join('\n');
    final failed =
        result.isError || result.structuredContent?['passed'] == false;
    v.record(
      'assert_widget',
      args,
      text,
      isError: failed,
      structured: result.structuredContent,
    );
    return (text: text, failed: failed);
  }

  /// A refusal before a verdict exists (no running verification, bad
  /// criterion, no app). It still carries the verdict's shape with an empty
  /// `criteria` list and `status: "refused"`, so a program does not read a
  /// bare error as a feature with no criteria (task 07).
  CallToolResult _verifyError(String s) => CallToolResult(
    isError: true,
    content: [TextContent(text: s)],
    structuredContent: {
      if (_verification != null) 'feature': _verification!.feature,
      'criteria': <Map<String, dynamic>>[],
      'status': 'refused',
      'reason': Redaction.text(s),
    },
  );

  Future<CallToolResult> _startVerification(
    String feature,
    List<String> criteria,
    String? scenario,
    RequestHandlerExtra? extra,
  ) async {
    if (criteria.isEmpty) return _verifyError('Pass at least one criterion.');
    final root = await _scenarioRoot();
    if (root == null) {
      return _verifyError(
        "No running app, or its folder can't be told from its root library.",
      );
    }
    var loaded = '';
    if (scenario != null) {
      final load = _toolCallbacks['scenario'];
      if (load == null || extra == null) {
        return _verifyError('Scenarios are not available.');
      }
      final res = await load({'load': scenario}, extra);
      final text = res.content.whereType<TextContent>().map((c) => c.text);
      if (res.isError == true) {
        return _verifyError('Could not load scenario: ${text.join(' ')}');
      }
      loaded = '${text.join(' ')}\n';
    }
    final started = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final slug = feature
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    // Two retries (or two agents) can finish the same feature in one minute.
    // Reserve a distinct directory before writing any screenshot.
    final reports = Directory('$root/flutterpilot/reports')
      ..createSync(recursive: true);
    _reportDir = reports.createTempSync(
      '${slug.isEmpty ? 'feature' : slug}-${started.year}${two(started.month)}'
      '${two(started.day)}-${two(started.hour)}${two(started.minute)}-',
    );
    // The requests each criterion makes come from dart:io's profile.
    await _enableHttpProfiling(const {});
    _verification = Verification(feature, criteria, started: started);
    return CallToolResult(
      content: [
        TextContent(
          text:
              '${loaded}Verifying $feature:\n'
              '${[for (var i = 0; i < criteria.length; i++) '${i + 1}. ${criteria[i]}'].join('\n')}\n'
              'Call verify_feature(criterion: 1), do the flow, check the '
              'outcome (assert_widget, wait_for, compare_screenshot); then the '
              'next criterion; verify_feature(finish: true) writes the report.',
        ),
      ],
    );
  }

  Future<CallToolResult> _selectCriterion(
    Verification v,
    int n,
    RequestHandlerExtra? extra,
  ) async {
    final previous = v.current;
    if (previous != null && previous.index != n) {
      await _closeCriterion(previous, extra);
    }
    final c = v.criteria[n - 1]..reset();
    _requestIdsBefore = {for (final r in await _httpRequests()) r['id']};
    _lastErrorBefore = (await _appErrors())
        .map((e) => '${e['timestamp']}')
        .fold('', (a, b) => b.compareTo(a) > 0 ? b : a);
    v.current = c;
    return CallToolResult(
      content: [
        TextContent(
          text:
              '${previous != null && previous.index != n ? 'Criterion ${previous.index}: ${previous.verdict.label} (${previous.reason})\n' : ''}'
              'Criterion $n: ${c.text}\nWhat you do and check now counts '
              'for it.',
        ),
      ],
    );
  }

  /// The evidence only the app has: the screen, requests and errors.
  Future<void> _closeCriterion(
    CriterionEvidence c,
    RequestHandlerExtra? extra,
  ) async {
    for (final r in await _httpRequests()) {
      if (_requestIdsBefore.contains(r['id'])) continue;
      final status = (r['response'] as Map?)?['statusCode'];
      final ms = durationMs(r);
      c.requests.add(
        '${r['method']} ${Redaction.text('${r['uri']}')} → '
        '${status ?? 'no response'}'
        '${ms == null ? '' : ' ($ms ms)'}',
      );
    }
    for (final e in await _appErrors()) {
      if ('${e['timestamp']}'.compareTo(_lastErrorBefore) <= 0) continue;
      final exception = '${e['exception']}'.split('\n').first;
      final text =
          '$exception${e['widget'] == null ? '' : ' (${e['widget']})'}';
      // What the SDK reports as a warning rather than a crash.
      if (exception.contains('RenderFlex overflowed') ||
          e['library'] == 'rendering library') {
        if (!c.warnings.contains(text)) c.warnings.add(text);
      } else {
        c.errors.add(text);
      }
    }
    final shoot = _toolCallbacks['capture_screenshot'];
    final dir = _reportDir;
    if (shoot != null && extra != null && dir != null) {
      try {
        final res = await shoot(const {}, extra);
        final image = res.content.whereType<ImageContent>().firstOrNull;
        if (image != null) {
          dir.createSync(recursive: true);
          File(
            '${dir.path}/criterion-${c.index}.png',
          ).writeAsBytesSync(base64Decode(image.data));
          c.screenshot = 'criterion-${c.index}.png';
        }
      } catch (_) {
        // A report without a picture is still a report.
      }
    }
  }

  Future<List<Map<String, dynamic>>> _httpRequests() async {
    final res = await _callExtensionRaw('ext.dart.io.getHttpProfile', {});
    return [
      for (final r in (res.data?['requests'] as List? ?? const []))
        if (r is Map<String, dynamic>) r,
    ];
  }

  Future<List<Map<String, dynamic>>> _appErrors() async {
    final res = await _callExtensionRaw('ext.flutterpilot.getErrors', {});
    return [
      for (final e in (res.data?['errors'] as List? ?? const []))
        if (e is Map<String, dynamic>) e,
    ];
  }

  Future<CallToolResult> _finishVerification(
    Verification v,
    RequestHandlerExtra? extra,
  ) async {
    final current = v.current;
    if (current != null) await _closeCriterion(current, extra);
    v.current = null;
    final dir = _reportDir!..createSync(recursive: true);
    final context = await _deviceContextForParameters(const {});
    final report = File('${dir.path}/report.md')
      ..writeAsStringSync(
        v.toMarkdown(
          app: context?.operatingSystem == null
              ? null
              : 'on ${context!.operatingSystem}',
        ),
      );
    final result = verifyFeatureResult(v, report.path);
    if (identical(v, _verification)) _verification = null;
    return CallToolResult(
      content: [TextContent(text: result.text)],
      structuredContent: result.structured,
    );
  }
}
