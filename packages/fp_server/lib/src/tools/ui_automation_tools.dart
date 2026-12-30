part of '../../fp_server.dart';

/// Renders the capped `widgetDiff` block (see
/// `PilotWidgetInspector.diffWidgetTrees`) into a short summary line plus a
/// handful of sample changes. Empty string when nothing changed.
String _widgetDiffSummary(Map<String, dynamic>? widgetDiff) {
  if (widgetDiff == null || widgetDiff['hasChanges'] != true) return '';
  final added = widgetDiff['addedCount'] ?? 0;
  final removed = widgetDiff['removedCount'] ?? 0;
  final modified = widgetDiff['modifiedCount'] ?? 0;
  final moved = widgetDiff['movedCount'] ?? 0;
  final counts =
      '+$added / -$removed / ~$modified${moved > 0 ? ' / ↕$moved shifted' : ''}';
  final buffer = StringBuffer(' Widget tree: $counts.');
  final samples = <String>[
    ...(widgetDiff['added'] as List? ?? const []).map((s) => '+ $s'),
    ...(widgetDiff['modified'] as List? ?? const []).map((s) => '~ $s'),
    ...(widgetDiff['removed'] as List? ?? const []).map((s) => '- $s'),
    ...(widgetDiff['moved'] as List? ?? const []).map((s) => '↕ $s'),
  ];
  if (samples.isNotEmpty) {
    buffer.write('\n  ${samples.take(5).join('\n  ')}');
  }
  if (widgetDiff['note'] case final String note) {
    // The counts are in the line above; the SDK's note repeats them and how
    // to read on, 190 characters on every tap that rebuilds a list.
    buffer.write(
      note.contains('total node changes')
          ? '\n  (a bulk rebuild: these are samples)'
          : '\n  ($note)',
    );
  }
  return buffer.toString();
}

/// Formats the `delta` block (route change + widget-tree diff) that
/// mutating SDK extensions attach to their response into a postcondition
/// summary, so the agent gets "did this do anything" for free instead of
/// needing a follow-up get_widget_tree/capture_screenshot round-trip.
/// Only falls back to suggesting a screenshot when truly nothing
/// observable changed — no route change and no widget-tree diff.
/// " Route unchanged (/home)." — but never claims "unchanged" for a route
/// the app can't name (no page in a Navigator): a navigation may have
/// happened unseen.
String _unchangedRoute(Object? route) => route == null || route == 'Unknown'
    ? ' Route unknown (no page in a Navigator), so a navigation would not '
          'show here: read the widget diff.'
    : ' Route unchanged ($route).';

/// The Flutter image does not include the OS keyboard that hides these pixels.
String? _keyboardNote(Object? keyboard) {
  if (keyboard case {'height': final int height, 'top': final int top}) {
    return 'Keyboard covers the bottom ${height}dp (y >= $top).';
  }
  return null;
}

/// What the screen shows once the action settled: the tappable elements,
/// new errors, and whether it was still moving when read.
String _screenNow(Map<String, dynamic>? data, {ScreenMemory? memory}) {
  final post = data?['postActionState'] as Map<String, dynamic>?;
  final buffer = StringBuffer();
  if (_keyboardNote(post?['keyboard']) case final note?) {
    buffer.write('\n$note');
  }
  final elements = post?['visibleInteractiveElements'] as List?;
  if (elements == null || elements.isEmpty) {
    memory?.reset();
  } else {
    final count = (post!['interactiveElementsCount'] as num?)?.toInt();
    final shown = [for (final e in elements) '$e'];
    buffer.write(
      '\n${(memory ?? ScreenMemory()).tappable(shown, count ?? shown.length)}',
    );
  }
  final draft = post?['draft'];
  if (draft is String && draft.isNotEmpty) {
    buffer.write('\nDraft: ${Redaction.text(draft)}');
  }
  if (post?['stillMoving'] == true) {
    buffer.write(
      '\nThe screen was still moving 2 s after the action (a looping '
      'animation?), so the above may be mid-motion.',
    );
  }
  if (post?['loading'] == true) {
    buffer.write(
      '\nA progress indicator is visible. It may loop independently of the result.',
    );
  }
  final overflows = post?['overflows'] as List?;
  if (overflows != null && overflows.isNotEmpty) {
    for (final ov in overflows) {
      if (ov is Map) {
        final type = ov['type'] ?? 'Widget';
        final px = ov['pixels'] != null ? ' by ${ov['pixels']}px' : '';
        final side = ov['side'] ?? 'edge';
        final src = ov['source'] != null ? ' [${ov['source']}]' : '';
        buffer.write(
          '\n⚠️ Layout Overflow: $type overflowed$px on the $side$src',
        );
      }
    }
  }
  final clipped = post?['clippedElements'] as List?;
  if (clipped != null && clipped.isNotEmpty) {
    for (final cl in clipped.take(2)) {
      if (cl is Map) {
        final target = cl['target'] ?? cl['type'] ?? 'Element';
        final issue = cl['issue'] ?? 'partially clipped by viewport edge';
        final src = cl['source'] != null ? ' [${cl['source']}]' : '';
        buffer.write('\n⚠️ Clipped Action: "$target" $issue$src');
      }
    }
  }
  final newErrors = post?['newErrorCount'];
  if (newErrors is int && newErrors > 0) {
    final lastErr = post?['lastError']?.toString();
    if (lastErr != null && lastErr.isNotEmpty) {
      final shortErr = lastErr.length > 100
          ? '${lastErr.substring(0, 100)}…'
          : lastErr;
      buffer.write('\n⚠️ $newErrors new error(s): $shortErr');
    } else {
      buffer.write('\n⚠️ $newErrors new error(s) — call get_errors.');
    }
  }
  return buffer.toString();
}

/// Said when an action changed nothing, even after being watched for a
/// late effect ([delta] `quietMs`); empty otherwise.
String _quietNote(Map<String, dynamic>? delta) {
  final ms = delta?['quietMs'];
  if (ms is! int) return '';
  return ' Nothing changed in the ${(ms / 1000).toStringAsFixed(1)} s after '
      'it either; if it starts slow work (a request), wait_for the result.';
}

String _formatActionDelta(
  Map<String, dynamic>? data, {
  required String verb,
  ScreenMemory? memory,
}) {
  final delta = data?['delta'] as Map<String, dynamic>?;
  if (delta == null) return '$verb.';
  final navigated = delta['navigated'] == true;
  final diffText = _widgetDiffSummary(
    delta['widgetDiff'] as Map<String, dynamic>?,
  );

  final buffer = StringBuffer(verb);
  if (navigated) {
    buffer.write(
      '. Route changed: ${delta['fromRoute']} → ${delta['toRoute']}.',
    );
  } else {
    buffer.write('.${_unchangedRoute(delta['toRoute'] ?? delta['fromRoute'])}');
  }
  buffer.write(diffText);
  buffer.write(_quietNote(delta));
  if (!navigated && diffText.isEmpty && delta['quietMs'] == null) {
    buffer.write(
      ' No widget-tree change either; for a purely visual one (a color, an '
      'animation frame), capture_screenshot.',
    );
  }
  buffer.write(_screenNow(data, memory: memory));
  return buffer.toString();
}

/// Tools for tapping, typing, scrolling, swiping, and other UI interactions.
mixin _UiAutomationToolsMixin on _FlutterPilotServerBase {
  /// Tools execute_action_chain runs: the ones that drive or check the
  /// screen, each answering as when called alone — and the ones that set up
  /// what the screen is tested against (mocked responses and channels, the
  /// network, app settings). In the call log `mock_http_response` followed
  /// itself 37 times: each mock was an agent turn of its own.
  static const _chainStepTools = {
    'tap_widget',
    'enter_text',
    'press_key',
    'scroll_into_view',
    'gesture_widget',
    'toggle_checkbox',
    'fill_form',
    'navigate_to',
    'assert_widget',
    'wait_for',
    'mock_http_response',
    'mock_platform_channel',
    'simulate_network',
    'set_app_settings',
  };

  /// Every row is checked before the first mutation. Native batches keep
  /// synchronous edits together, with cancellation between batches.
  Future<CallToolResult> _runMatrix(
    ActionMatrix matrix,
    RequestHandlerExtra extra,
  ) async {
    final progress = ToolProgress(extra);
    final context = _activeContext;
    final generation = context?.connectionGeneration;
    final timer = Stopwatch()..start();
    var done = 0;
    String? problem;
    var unknown = false;
    final evidence = <Map<String, Object>>[];
    for (final batch in matrix.batches) {
      await progress.advance(
        'Verified ${done ~/ matrix.columns}/${matrix.rows} rows',
      );
      if (progress.cancelled ||
          !identical(context, _activeContext) ||
          generation != context?.connectionGeneration) {
        problem = 'Cancelled or the target changed before the next row.';
        break;
      }
      final result = await _callExtensionRaw(
        'ext.flutterpilot.executeActionChain',
        {'actions': jsonEncode(batch)},
      );
      final outcomes = result.data?['steps'];
      if (result.isError ||
          outcomes is! List ||
          outcomes.length != batch.length) {
        unknown = true;
        problem =
            'No complete reply. Inspect the current state before retrying.';
        break;
      }
      for (final (i, action) in batch.indexed) {
        final item = outcomes[i];
        final row = done ~/ matrix.columns + 1;
        final step = done % matrix.columns + 1;
        final ok = item is Map && item['index'] == i && item['status'] == 'ok';
        evidence.add({
          'row': row,
          'step': step,
          'action': action['action']!,
          'passed': ok,
        });
        if (!ok) {
          problem =
              'Row $row, step $step (${action['action']}) failed. Inspect the field before retrying.';
          break;
        }
        done++;
      }
      if (problem != null) break;
      if (result.data?['failure'] != null ||
          result.data?['executedCount'] != batch.length) {
        unknown = true;
        problem = 'Inconsistent step results. Check the app before retrying.';
        break;
      }
    }
    final passed = problem == null && done == matrix.steps.length;
    final rows = done ~/ matrix.columns;
    final message = problem ?? '$rows/${matrix.rows} rows verified.';
    // Evidence contains step numbers and tool names only, never field data.
    _verification?.record(
      'assert_widget',
      {'rows': matrix.rows},
      message,
      isError: !passed,
    );
    String? report;
    try {
      final vm = context?.service;
      final isolate = vm == null ? null : await _uiIsolateId(vm, null);
      final root = isolate == null
          ? null
          : (await _appEntrypoint(vm!, isolate))?.root;
      if (root != null) {
        final parent = Directory(path_pkg.join(root, 'flutterpilot', 'reports'))
          ..createSync(recursive: true);
        final dir = parent.createTempSync('matrix-');
        final file = File(path_pkg.join(dir.path, 'steps.json'));
        file.writeAsStringSync(
          jsonEncode({
            'passed': passed,
            'rows': matrix.rows,
            'verifiedRows': rows,
            'elapsedMs': timer.elapsedMilliseconds,
            'uncertain': unknown,
            'steps': evidence,
          }),
        );
        report = file.path;
      }
    } on Object {
      // A failed diagnostic write must never invite replay of a completed edit.
    }
    return withVerdict(
      CallToolResult(
        isError: !passed,
        content: [
          TextContent(
            text:
                '$message\n${report == null ? 'Report unavailable.' : 'Evidence: $report'}',
          ),
        ],
      ),
      {
        ...actionChainVerdict(
          passed: passed,
          completedSteps: done,
          totalSteps: matrix.steps.length,
          failedStep: passed || unknown ? null : done + 1,
          failureReason: problem,
          status: unknown ? 'unavailable' : null,
        ),
        'completedRows': rows,
        'totalRows': matrix.rows,
        'report': ?report,
      },
    );
  }

  String _formatActionFeedback(
    String actionName,
    Map<String, dynamic> params,
    _ExtensionResult res,
  ) {
    final target =
        res.data?['target'] ??
        res.data?['key'] ??
        params['key'] ??
        params['identifier'] ??
        params['text'] ??
        '';
    final postState = res.data?['postActionState'] as Map<String, dynamic>?;
    final delta = res.data?['delta'] as Map<String, dynamic>?;
    final buffer = StringBuffer();
    final targetStr = target.toString();
    buffer.write('$actionName${targetStr.isNotEmpty ? ' "$targetStr"' : ''}.');
    // E.g. it closed the on-screen keyboard to reach the target.
    final note = res.data?['note'];
    if (note is String) buffer.write(' $note');
    final route = postState?['route'] ?? delta?['toRoute'];
    final changed =
        postState?['routeChanged'] == true || delta?['navigated'] == true;
    // Tapping through to another screen is a route change: push it to
    // subscribers of the summary, the tree and the route (task 27).
    if (changed) _notifyRouteChanged();
    if (route != null) {
      buffer.write(
        changed
            ? ' Route changed: ${delta?['fromRoute'] ?? postState?['previousRoute'] ?? '?'} → $route.'
            : _unchangedRoute(route),
      );
    }
    // What appeared/disappeared, so the agent rarely needs a follow-up read.
    buffer.write(
      _widgetDiffSummary(delta?['widgetDiff'] as Map<String, dynamic>?),
    );
    final keyboardUp = postState?['keyboard'] != null;
    if (!keyboardUp && res.data?['failure'] == null) {
      buffer.write(_quietNote(delta));
    }
    buffer.write(_screenNow(res.data, memory: _activeContext?.screenMemory));
    // A permission alert is not part of the Flutter tree (and doesn't even
    // change the app's lifecycle on iOS): an action that "did nothing" may
    // have opened one.
    final diff = delta?['widgetDiff'] as Map<String, dynamic>?;
    if (actionName.toLowerCase().contains('tap') &&
        !keyboardUp &&
        !changed &&
        diff != null &&
        _widgetDiffSummary(diff).isEmpty &&
        _allTools['native_describe_screen']?.enabled == true) {
      buffer.write(
        '\nNothing changed in the app. If this opens a system alert '
        '(permissions, sign-in), native_describe_screen shows it.',
      );
    }
    return buffer.toString().trim();
  }

  /// How the app says that a wait ended without what it waited for, as
  /// against a call it did not answer.
  static final _waitEnded = RegExp('^(Timeout|Aborted|Stopped waiting)');

  Future<CallToolResult?> _awaitPostActionCondition({
    required Map<String, dynamic> params,
    required String verb,
    required _ExtensionResult actionResult,
    String? fromRoute,
  }) async {
    final waitFor = params['waitFor']?.toString();
    final failureKey = params['failureKey']?.toString();
    final rawAnyOf = params['anyOf'];
    final anyOfStr = rawAnyOf is List
        ? rawAnyOf.map((s) => s.toString()).join(',')
        : rawAnyOf?.toString();
    if (waitFor == null && failureKey == null && anyOfStr == null) return null;

    final timeout = ((params['timeoutMs'] as num?)?.toInt() ?? 5000).toString();
    final waitRes =
        await _callExtensionRaw('ext.flutterpilot.waitForCondition', {
          if (waitFor != null && waitFor.isNotEmpty) 'selector': waitFor,
          ...waitLabels(rawAnyOf, _activeContext?.sdkProtocol),
          'failureKey': ?failureKey,
          'timeoutMs': timeout,
          'previousRoute': ?fromRoute,
        });
    if (waitRes.isError) {
      // The action's own answer is from before the wait.
      final now = _waitEnded.hasMatch(waitRes.errorMessage ?? '')
          ? await _screenAfter()
          : '';
      return CallToolResult(
        isError: true,
        content: [
          TextContent(
            text:
                '${_formatActionFeedback(verb, const {}, actionResult)}\n'
                'Wait failed: ${waitRes.errorMessage}'
                '${now.isEmpty ? '' : '\nAfter the wait:$now'}',
          ),
        ],
      );
    }
    final matched = waitRes.data?['selector'] ?? waitFor;
    return CallToolResult(
      content: [
        TextContent(
          text: _formatActionFeedback(
            matched == null
                ? '$verb. Matched one of anyOf'
                : '$verb. Matched "$matched"',
            const {},
            waitRes,
          ),
        ),
      ],
    );
  }

  void _registerUiAutomationTools() {
    _tool(
      'tap_widget',
      description:
          'Tap key/text/selector (auto-scroll) or x/y. Returns route, diff and controls.',
      inputSchema: ToolInputSchema(
        properties: {
          'screenshot': JsonSchema.boolean(),
          'key': JsonSchema.string(description: 'Key, selector, text or icon.'),
          'ref': JsonSchema.string(
            description: 'cursor:index from get_interactive_elements',
          ),
          'mark': JsonSchema.integer(description: 'Set-of-Mark id.'),
          'identifier': JsonSchema.string(description: 'Semantics id.'),
          'semanticsId': JsonSchema.integer(description: 'SemanticsNode id.'),
          'text': JsonSchema.string(description: 'Visible text.'),
          'type': JsonSchema.string(),
          'x': JsonSchema.number(description: 'X in logical px.'),
          'y': JsonSchema.number(),
          'gesture': JsonSchema.string(
            enumValues: ['tap', 'double', 'long', 'secondary'],
          ),
          'durationMs': JsonSchema.integer(description: 'Long-press ms (600).'),
          'waitFor': JsonSchema.string(description: 'Await key/text.'),
          'failureKey': JsonSchema.string(),
          'anyOf': JsonSchema.array(items: JsonSchema.string()),
          'timeoutMs': JsonSchema.integer(),
          'quickSettle': JsonSchema.boolean(description: '<=400ms settle.'),
          'settleTimeoutMs': JsonSchema.integer(),
        },
      ),
      callback: _withReview((p, e) async {
        if (p['ref'] case final String ref) {
          final context = _activeContext;
          final guard = context?.interactiveElements.cursor.resolve(ref);
          if (guard == null ||
              (context?.sdkProtocol ?? 0) < 4 ||
              p.keys.any(
                (k) => !const {
                  'ref',
                  'waitFor',
                  'timeoutMs',
                  'failureKey',
                  'anyOf',
                }.contains(k),
              )) {
            return CallToolResult(
              isError: true,
              content: [
                TextContent(
                  text:
                      'Stale or conflicting ref. Refresh get_interactive_elements(since: "start") and tap by ref alone.',
                ),
              ],
            );
          }
          p = Map.of(p)
            ..remove('ref')
            ..addAll(guard);
          context!.interactiveElements.cursor.reset();
        }
        final gesture = p['gesture']?.toString() ?? 'tap';
        final target = p['target'] ?? p['key'];
        final String extension;
        final Map<String, dynamic> args;
        final String verb;
        switch (gesture) {
          case 'tap':
            extension = 'ext.flutterpilot.tapWidget';
            args = Map.of(p)
              ..remove('gesture')
              ..remove('waitFor')
              ..remove('failureKey')
              ..remove('anyOf')
              ..remove('timeoutMs');
            if (p['quickSettle'] != null) {
              args['quickSettle'] = p['quickSettle'].toString();
            }
            if (p['settleTimeoutMs'] != null) {
              args['settleTimeoutMs'] = p['settleTimeoutMs'].toString();
            }
            verb = 'Widget tapped';
          case 'secondary':
            extension = 'ext.flutterpilot.secondaryTapWidget';
            args = Map.of(p)
              ..remove('gesture')
              ..remove('waitFor')
              ..remove('failureKey')
              ..remove('anyOf')
              ..remove('timeoutMs');
            verb = 'Secondary tap';
          case 'double' || 'long':
            if (target == null) {
              return CallToolResult(
                isError: true,
                content: [
                  TextContent(
                    text:
                        'A $gesture tap needs a key (key, selector or text), not coordinates.',
                  ),
                ],
              );
            }
            extension = gesture == 'double'
                ? 'ext.flutterpilot.doubleTapWidget'
                : 'ext.flutterpilot.longPressWidget';
            args = {
              'key': target.toString(),
              if (gesture == 'long' && p['durationMs'] != null)
                'durationMs': p['durationMs'].toString(),
            };
            verb = gesture == 'double' ? 'Double-tapped' : 'Long-pressed';
          default:
            return CallToolResult(
              isError: true,
              content: [
                TextContent(
                  text:
                      'Unknown gesture "$gesture": use tap, double, long or secondary.',
                ),
              ],
            );
        }
        final retry =
            gesture == 'tap' && target != null && !p.containsKey('guardRow')
            ? _activeContext?.interactiveElements.failedTap
            : null;
        Future<String?> signature() async {
          final screen = await _callExtensionRaw(
            'ext.flutterpilot.getInteractiveElements',
            {},
          );
          return FailureGuard.signature(args, screen.data);
        }

        if (retry != null &&
            retry.mayBlockFor(args) &&
            retry.blocked(await signature())) {
          SessionTrace.noteRepeat();
          return CallToolResult(
            isError: true,
            content: [
              TextContent(
                text:
                    'Tap paused after two identical failures on this screen. Check get_interactive_elements(query: ...) for the current target, or wait_for a change.',
              ),
            ],
          );
        }
        final res = await _callExtensionRaw(extension, args);
        if (res.isError) {
          final error = res.errorMessage ?? '';
          if (retry != null &&
              (error.contains('Widget not found') ||
                  error.contains('is disabled and cannot be tapped'))) {
            if (retry.failed(await signature(), args: args)) {
              SessionTrace.noteRepeat();
            }
          } else {
            retry?.reset();
          }
          return res.toCallToolResult();
        }
        retry?.reset();
        final fromRoute =
            (res.data?['delta'] as Map<String, dynamic>?)?['fromRoute']
                ?.toString();
        final waitResult = await _awaitPostActionCondition(
          params: p,
          verb: '$verb${target != null ? ' "$target"' : ''}',
          actionResult: res,
          fromRoute: fromRoute,
        );
        if (waitResult != null) return waitResult;

        final feedback = _formatActionFeedback(verb, p, res);
        // A tap that changed nothing on a device nothing here can tap a
        // system dialog on: say what may have opened one.
        final dialog = feedback.contains('Nothing changed')
            ? await _permissionDialogHint()
            : null;
        return CallToolResult(
          content: [
            TextContent(text: dialog == null ? feedback : '$feedback\n$dialog'),
          ],
        );
      }),
    );

    _tool(
      'enter_text',
      description:
          'Types text into field by key/selector/label or focused field. '
          'Pass submit:true for Enter.',
      inputSchema: ToolInputSchema(
        properties: {
          'text': JsonSchema.string(description: 'Text ("" clears).'),
          'key': JsonSchema.string(
            description: 'Key/label (omit for focused).',
          ),
          'mark': JsonSchema.integer(description: 'Set-of-Mark id.'),
          'identifier': JsonSchema.string(description: 'Semantics id.'),
          'clearFirst': JsonSchema.boolean(
            description: 'Only true. Replaces text.',
          ),
          'submit': JsonSchema.boolean(description: 'Press Enter.'),
          'waitFor': JsonSchema.string(description: 'Await key/text.'),
          'failureKey': JsonSchema.string(),
          'anyOf': JsonSchema.array(items: JsonSchema.string()),
          'timeoutMs': JsonSchema.integer(),
        },
        required: ['text'],
      ),
      callback: (p, e) async {
        final target = widgetTarget(p);
        Future<CallToolResult> fieldError(_ExtensionResult res) async {
          final error = res.toCallToolResult();
          if (res.errorMessage?.startsWith('Widget not found matching') !=
              true) {
            return error;
          }
          final screen = await _callExtensionRaw(
            'ext.flutterpilot.getInteractiveElements',
            {},
          );
          final fields = <String>[];
          for (final row in screen.data?['elements'] as List? ?? const []) {
            if (row is! Map ||
                !const {
                  'TextField',
                  'TextFormField',
                  'CupertinoTextField',
                  'EditableText',
                }.contains(row['type'])) {
              continue;
            }
            final label = row['key'] ?? row['text'];
            if (label is String && label.isNotEmpty && label.length <= 80) {
              fields.add(jsonEncode(Redaction.text(label)));
            }
          }
          if (fields.isEmpty) return error;
          return keepingStructured(
            error,
            content: [
              ...error.content,
              TextContent(
                text:
                    'Visible field keys or labels: ${fields.take(3).join(', ')}.',
              ),
            ],
          );
        }

        if (p['text']?.toString() == '' &&
            target != null &&
            p['submit'] != true) {
          final res = await _callExtensionRaw(
            'ext.flutterpilot.clearTextField',
            {'key': target.toString()},
          );
          if (res.isError) return fieldError(res);
          final verb = 'Cleared "$target"';
          return await _awaitPostActionCondition(
                params: p,
                verb: verb,
                actionResult: res,
              ) ??
              CallToolResult(content: [TextContent(text: '$verb.')]);
        }
        final callParams = Map.of(p)
          ..remove('submit')
          ..remove('waitFor')
          ..remove('failureKey')
          ..remove('anyOf')
          ..remove('timeoutMs');
        final res = await _callExtensionRaw('ext.flutterpilot.enterText', {
          ...callParams,
          'key': ?target,
          if (target == null && p['mark'] == null) 'focused_element': true,
        });
        if (res.isError) return fieldError(res);

        _SessionCall.current?.recordableText =
            res.data?['recordableText'] == true;
        final shouldSubmit = p['submit'] == true;
        _ExtensionResult activeRes = res;
        if (shouldSubmit) {
          final pressRes = await _callExtensionRaw(
            'ext.flutterpilot.pressKey',
            {'key': 'enter'},
          );
          if (pressRes.isError) return pressRes.toCallToolResult();
          activeRes = pressRes;
        }

        final verb = 'Typed "${res.data?['text'] ?? ''}" into';
        final fromRoute =
            (activeRes.data?['delta'] as Map<String, dynamic>?)?['fromRoute']
                ?.toString();
        final waitResult = await _awaitPostActionCondition(
          params: p,
          verb:
              '$verb "${target ?? 'the focused field'}"${shouldSubmit ? ' and pressed Enter' : ''}',
          actionResult: activeRes,
          fromRoute: fromRoute,
        );
        if (waitResult != null) return waitResult;

        final feedback = _formatActionFeedback(verb, {
          'key': target ?? 'the focused field',
        }, activeRes);
        final notes = <String>[if (shouldSubmit) 'submitted with Enter'];
        final suffix = notes.isEmpty ? '' : ' (${notes.join(', ')}).';
        return CallToolResult(content: [TextContent(text: '$feedback$suffix')]);
      },
    );

    _tool(
      'press_key',
      description:
          'Presses key on focused widget (enter, tab, escape, arrows, '
          'or "back" to pop).',
      inputSchema: ToolInputSchema(
        properties: {
          'key': JsonSchema.string(
            description:
                'Key name ("enter", "back", "tab", "escape", arrow, char).',
          ),
          'modifiers': JsonSchema.array(
            items: JsonSchema.string(),
            description: 'shift, ctrl, alt, meta.',
          ),
          'count': JsonSchema.integer(description: 'Repeat count (1–20).'),
          'waitFor': JsonSchema.string(description: 'Await key/text.'),
          'failureKey': JsonSchema.string(),
          'anyOf': JsonSchema.array(items: JsonSchema.string()),
          'timeoutMs': JsonSchema.integer(),
        },
        required: ['key'],
      ),
      callback: (p, e) async {
        final count = ((p['count'] as num?)?.toInt() ?? 1).clamp(1, 20);
        if (p['key']?.toString().toLowerCase() == 'back') {
          _ExtensionResult? lastRes;
          var popped = false;
          var dismissed = false;
          for (var i = 0; i < count; i++) {
            lastRes = await _callExtensionRaw('ext.flutterpilot.pressBack', {
              if (_activeContext?.operatingSystem == 'android')
                'dismissKeyboard': 'true',
            });
            if (lastRes.isError) return lastRes.toCallToolResult();
            if (lastRes.data?['popped'] == true) popped = true;
            if (lastRes.data?['keyboardDismissed'] == true) dismissed = true;
          }
          final res = lastRes!;
          var verb = count > 1 ? 'Back pressed x$count' : 'Back pressed';
          if (dismissed) verb += ' (closed the on-screen keyboard)';
          final fromRoute =
              (res.data?['delta'] as Map<String, dynamic>?)?['fromRoute']
                  ?.toString();
          final waitResult = await _awaitPostActionCondition(
            params: p,
            verb: verb,
            actionResult: res,
            fromRoute: fromRoute,
          );
          if (waitResult != null) return waitResult;
          return CallToolResult(
            content: [
              TextContent(
                text: popped || dismissed
                    ? _formatActionFeedback(verb, const {}, res)
                    : 'Back pressed — already at root (nothing to pop).',
              ),
            ],
          );
        }
        final callParams = <String, dynamic>{'key': p['key']};
        if (p['modifiers'] != null) {
          final mods = p['modifiers'];
          callParams['modifiers'] = mods is List
              ? mods.join(',')
              : mods.toString();
        }
        _ExtensionResult? lastRes;
        for (var i = 0; i < count; i++) {
          lastRes = await _callExtensionRaw(
            'ext.flutterpilot.pressKey',
            callParams,
          );
          if (lastRes.isError) return lastRes.toCallToolResult();
        }
        final res = lastRes!;
        final verb = count > 1
            ? 'Key "${p['key']}" pressed x$count on'
            : 'Key "${p['key']}" pressed on';
        final fromRoute =
            (res.data?['delta'] as Map<String, dynamic>?)?['fromRoute']
                ?.toString();
        final waitResult = await _awaitPostActionCondition(
          params: p,
          verb: verb,
          actionResult: res,
          fromRoute: fromRoute,
        );
        if (waitResult != null) return waitResult;
        final feedback = _formatActionFeedback(verb, p, res);
        // In a text field, say what the field holds now: the diff above only
        // tracks widgets, and a cursor move changes no widget.
        final field = res.data?['field'] as Map<String, dynamic>?;
        if (field == null) {
          return CallToolResult(content: [TextContent(text: feedback)]);
        }
        final start = field['selectionStart'];
        final end = field['selectionEnd'];
        final cursor = start == end
            ? 'cursor at $start'
            : 'selected $start–$end';
        return CallToolResult(
          content: [
            TextContent(
              text:
                  '$feedback\nField: "${field['text']}" ($cursor)'
                  '${field['changed'] == true ? '' : ', unchanged'}.',
            ),
          ],
        );
      },
    );

    _tool(
      'gesture_widget',
      description: 'Swipe needs key + direction. Returns screen changes.',
      inputSchema: ToolInputSchema(
        properties: {
          'gesture': JsonSchema.string(
            enumValues: ['swipe', 'drag', 'pinch', 'focus', 'slide'],
          ),
          'key': JsonSchema.string(description: 'Omit on focus to unfocus.'),
          'direction': JsonSchema.string(
            enumValues: ['up', 'down', 'left', 'right'],
          ),
          'distance': JsonSchema.number(description: 'Logical px.'),
          'fromKey': JsonSchema.string(),
          'toKey': JsonSchema.string(),
          'scale': JsonSchema.number(description: 'Pinch factor.'),
          'identifier': JsonSchema.string(description: 'Semantics id.'),
          'x': JsonSchema.number(description: 'Pinch center x,y.'),
          'y': JsonSchema.number(),
          'value': JsonSchema.number(description: 'Slider value.'),
          'waitFor': JsonSchema.string(description: 'Await key/text.'),
          'failureKey': JsonSchema.string(),
          'anyOf': JsonSchema.array(items: JsonSchema.string()),
          'timeoutMs': JsonSchema.integer(),
        },
        required: ['gesture'],
      ),
      callback: (p, e) async {
        CallToolResult error(String text) =>
            CallToolResult(isError: true, content: [TextContent(text: text)]);
        final CallToolResult gestureResult;
        _ExtensionResult? activeRes;
        switch (p['gesture']) {
          case 'swipe':
            final res = await _callExtensionRaw(
              'ext.flutterpilot.swipeWidget',
              {
                'key': (p['key'] ?? p['target']).toString(),
                'direction': p['direction'].toString(),
                if (p['distance'] != null) 'distance': p['distance'].toString(),
              },
            );
            if (res.isError) return res.toCallToolResult();
            activeRes = res;
            gestureResult = CallToolResult(
              content: [
                TextContent(
                  text: _formatActionDelta(
                    res.data,
                    verb: res.data?['pullToRefresh'] == true
                        ? 'Pulled to refresh'
                        : 'Swipe complete',
                    memory: _activeContext?.screenMemory,
                  ),
                ),
              ],
            );
          case 'drag':
            final res = await _callExtensionRaw('ext.flutterpilot.dragWidget', {
              'fromKey': p['fromKey'] ?? p['key'],
              'toKey': p['toKey'],
            });
            if (res.isError) return res.toCallToolResult();
            activeRes = res;
            gestureResult = CallToolResult(
              content: [
                TextContent(
                  text: _formatActionDelta(
                    res.data,
                    verb: 'Drag complete',
                    memory: _activeContext?.screenMemory,
                  ),
                ),
              ],
            );
          case 'pinch':
            final res =
                await _callExtensionRaw('ext.flutterpilot.pinchZoomWidget', {
                  'scale': p['scale'],
                  if (p['key'] != null) 'key': p['key'],
                  if (p['identifier'] != null) 'identifier': p['identifier'],
                  if (p['x'] != null) 'x': p['x'],
                  if (p['y'] != null) 'y': p['y'],
                });
            if (res.isError) return res.toCallToolResult();
            activeRes = res;
            gestureResult = CallToolResult(
              content: [
                TextContent(text: _formatActionFeedback('Pinch zoom', p, res)),
              ],
            );
          case 'focus':
            final target = p['key'];
            final res = target == null
                ? await _callExtensionRaw('ext.flutterpilot.unfocusAll', {})
                : await _callExtensionRaw('ext.flutterpilot.focusWidget', {
                    'key': target,
                  });
            if (res.isError) return res.toCallToolResult();
            activeRes = res;
            gestureResult = CallToolResult(
              content: [
                TextContent(
                  text: target == null
                      ? 'Focus removed.'
                      : 'Focused "$target".',
                ),
              ],
            );
          case 'slide':
            final res =
                await _callExtensionRaw('ext.flutterpilot.setSliderValue', {
                  'key': (p['key'] ?? p['target']).toString(),
                  'value': p['value'].toString(),
                });
            if (res.isError) return res.toCallToolResult();
            activeRes = res;
            gestureResult = res.toCallToolResult();
          default:
            return error('Unknown gesture "${p['gesture']}".');
        }

        final fromRoute =
            (activeRes.data?['delta'] as Map<String, dynamic>?)?['fromRoute']
                ?.toString();
        final waitResult = await _awaitPostActionCondition(
          params: p,
          verb: 'Gesture (${p['gesture']})',
          actionResult: activeRes,
          fromRoute: fromRoute,
        );
        if (waitResult != null) return waitResult;
        return gestureResult;
      },
    );

    _tool(
      'scroll_into_view',
      description:
          'Scroll to a widget. fraction jumps and times frames in its '
          'list (default: largest visible list).',
      inputSchema: ToolInputSchema(
        properties: {
          'key': JsonSchema.string(description: 'Key, selector or text.'),
          'fraction': JsonSchema.number(
            description: 'Jump to this share of the list: 0 top, 1 end.',
          ),
          'tap': JsonSchema.boolean(description: 'Tap once visible.'),
          'waitFor': JsonSchema.string(description: 'Await key/text.'),
          'failureKey': JsonSchema.string(),
          'anyOf': JsonSchema.array(items: JsonSchema.string()),
          'timeoutMs': JsonSchema.integer(),
        },
      ),
      callback: (p, e) async {
        final key = widgetTarget(p);
        if (p['fraction'] != null) {
          final res = await _callExtensionRaw(
            'ext.flutterpilot.scrollToFraction',
            {'fraction': p['fraction'].toString(), 'key': ?key},
          );
          if (res.isError) return res.toCallToolResult();
          final d = res.data ?? const {};
          return CallToolResult(
            content: [
              TextContent(
                text:
                    'Jumped to ${p['fraction']} (offset ${d['offset']} of '
                    '${d['maxScrollExtent']}) in ${d['frames']} frame(s), '
                    'worst ${d['worstFrameMs']} ms, ${d['elapsedMs']} ms in '
                    'all. Frames: ${d['frameMs']}.'
                    '${d['fixedExtent'] == true ? ' The list has a fixed row '
                              'extent, so a slow frame here is the rows '
                              'themselves, not a walk.' : ' Several frames or a '
                              'slow one: the list has no fixed extent and lays '
                              'out every row on the way (use itemExtent / '
                              'prototypeItem).'}',
              ),
            ],
          );
        }
        final scrollArgs = Map<String, dynamic>.of(p)
          ..remove('tap')
          ..remove('waitFor')
          ..remove('failureKey')
          ..remove('anyOf')
          ..remove('timeoutMs');
        final res = await _callExtensionRaw(
          'ext.flutterpilot.scrollIntoView',
          scrollArgs,
        );
        if (res.isError) return res.toCallToolResult();
        if (p['tap'] == true) {
          final target = key ?? '';
          final tapRes = await _callExtensionRaw('ext.flutterpilot.tapWidget', {
            'key': target.toString(),
          });
          if (res.data?['scroll'] case final String offset) {
            tapRes.data?['note'] = [offset, ?tapRes.data?['note']].join(' ');
          }
          if (tapRes.isError) return tapRes.toCallToolResult();
          final fromRoute =
              (tapRes.data?['delta'] as Map<String, dynamic>?)?['fromRoute']
                  ?.toString();
          final waitResult = await _awaitPostActionCondition(
            params: p,
            verb: 'Scrolled into view and tapped "$target"',
            actionResult: tapRes,
            fromRoute: fromRoute,
          );
          if (waitResult != null) return waitResult;
          return CallToolResult(
            content: [
              TextContent(
                text: _formatActionFeedback(
                  'Scrolled into view and tapped',
                  p,
                  tapRes,
                ),
              ),
            ],
          );
        }
        final fromRoute =
            (res.data?['delta'] as Map<String, dynamic>?)?['fromRoute']
                ?.toString();
        final waitResult = await _awaitPostActionCondition(
          params: p,
          verb: 'Scrolled into view',
          actionResult: res,
          fromRoute: fromRoute,
        );
        if (waitResult != null) return waitResult;
        return res.toCallToolResult();
      },
    );

    _tool(
      'toggle_checkbox',
      description:
          'Toggles Checkbox, Switch or Radio; value sets state idempotently.',
      inputSchema: ToolInputSchema(
        properties: {
          'key': JsonSchema.string(description: 'Key, selector or row label.'),
          'value': JsonSchema.boolean(
            description: 'Target state (no-op if already set).',
          ),
          'waitFor': JsonSchema.string(description: 'Await key/text.'),
          'failureKey': JsonSchema.string(),
          'anyOf': JsonSchema.array(items: JsonSchema.string()),
          'timeoutMs': JsonSchema.integer(),
        },
      ),
      callback: (p, e) async {
        final key = widgetTarget(p);
        final res = await _callExtensionRaw('ext.flutterpilot.toggleCheckbox', {
          'key': key,
          if (p.containsKey('value')) 'value': (p['value'] == true).toString(),
        });
        if (res.isError) return res.toCallToolResult();
        final already = res.data?['alreadySet'] == true;
        final verb = already
            ? 'Toggle "$key" is already ${res.data?['value']} (no-op)'
            : 'Toggled "$key"';
        final fromRoute =
            (res.data?['delta'] as Map<String, dynamic>?)?['fromRoute']
                ?.toString();
        final waitResult = await _awaitPostActionCondition(
          params: p,
          verb: verb,
          actionResult: res,
          fromRoute: fromRoute,
        );
        if (waitResult != null) return waitResult;
        if (already) {
          return CallToolResult(content: [TextContent(text: '$verb.')]);
        }
        final feedback = _formatActionDelta(
          res.data,
          verb: 'Toggled',
          memory: _activeContext?.screenMemory,
        );
        return CallToolResult(content: [TextContent(text: feedback)]);
      },
    );

    _tool(
      'fill_form',
      description: 'Fills multiple form fields and optionally submits.',
      inputSchema: ToolInputSchema(
        properties: {
          'fields': JsonSchema.object(
            description: 'Map of field key/selector to value (string or bool).',
          ),
          'submitWith': JsonSchema.string(
            description: 'Button key/selector to tap after filling.',
          ),
          'submit': JsonSchema.boolean(description: 'Tap primary button.'),
          'waitFor': JsonSchema.string(description: 'Await key/text.'),
          'failureKey': JsonSchema.string(),
          'anyOf': JsonSchema.array(items: JsonSchema.string()),
          'timeoutMs': JsonSchema.integer(),
        },
        required: ['fields'],
      ),
      callback: (p, e) async {
        var submit = p['submitWith'] ?? p['submitTarget'];
        if (submit == null && p['submit'] == true) {
          final found = await _callExtensionRaw(
            'ext.flutterpilot.getInteractiveElements',
            {},
          );
          final primary = primaryButtons(found.data?['elements']);
          if (primary.length == 1) {
            submit = primary.single;
          } else {
            final submitPattern = RegExp(
              r'submit|save|continue|log\s*in|sign\s*in|register|next|confirm|done|send',
              caseSensitive: false,
            );
            final matching = primary
                .where((b) => submitPattern.hasMatch(b))
                .toList();
            if (matching.length == 1) {
              submit = matching.single;
            } else {
              return CallToolResult(
                isError: true,
                content: [
                  TextContent(
                    text:
                        'submit: true needs exactly one primary button on '
                        'screen; found ${primary.length}'
                        '${primary.isEmpty ? '' : ' (${primary.join(', ')})'}. '
                        'Name it in submitWith.',
                  ),
                ],
              );
            }
          }
        }
        final res = await _callExtensionRaw('ext.flutterpilot.fillForm', {
          'fields': json.encode(p['fields']),
          if (submit != null) 'submitWith': submit.toString(),
        });
        if (res.isError) {
          return withVerdict(
            res.toCallToolResult(),
            fillFormVerdict(
              submitted: false,
              filledCount: 0,
              totalFields: (p['fields'] as Map?)?.length ?? 0,
              status: 'unavailable',
            ),
          );
        }
        final filled = (res.data?['fieldsFilled'] as num?)?.toInt() ?? 0;
        final total = (res.data?['totalFields'] as num?)?.toInt() ?? 0;
        final submitted = res.data?['submitted'] == true;
        final failedField = (res.data?['failedFields'] as List?)?.firstOrNull
            ?.toString();
        final validationList = (res.data?['validationErrors'] as List?)
            ?.map((e) => e.toString())
            .toList();
        final validationNote =
            (validationList != null && validationList.isNotEmpty)
            ? '\n⚠️ Form validation issues (${validationList.length}): ${validationList.join('; ')}'
            : '';

        // Don't wait for a confirmation after a refused field or submit.
        if (filled != total || (submit != null && !submitted)) {
          final reason =
              res.data?['failure'] ??
              (failedField == null
                  ? 'Submit was not tapped.'
                  : 'Could not fill "$failedField".');
          return withVerdict(
            CallToolResult(
              isError: true,
              content: [
                TextContent(
                  text:
                      'Filled $filled/$total fields${submitted ? ' and tapped submit' : ''}. $reason',
                ),
              ],
            ),
            fillFormVerdict(
              submitted: submitted,
              filledCount: filled,
              totalFields: total,
              failedField: failedField,
              validationErrors: validationList,
            ),
          );
        }
        final waitFor = p['waitFor']?.toString();
        final failureKey = p['failureKey']?.toString();
        final rawAnyOf = p['anyOf'];
        final anyOfStr = rawAnyOf is List
            ? rawAnyOf.map((s) => s.toString()).join(',')
            : rawAnyOf?.toString();
        String? matched;
        if (waitFor != null || failureKey != null || anyOfStr != null) {
          final timeout = ((p['timeoutMs'] as num?)?.toInt() ?? 5000)
              .toString();
          final fromRoute =
              (res.data?['delta'] as Map<String, dynamic>?)?['fromRoute']
                  ?.toString();
          final waitRes =
              await _callExtensionRaw('ext.flutterpilot.waitForCondition', {
                if (waitFor != null && waitFor.isNotEmpty) 'selector': waitFor,
                ...waitLabels(rawAnyOf, _activeContext?.sdkProtocol),
                'failureKey': ?failureKey,
                'timeoutMs': timeout,
                'previousRoute': ?fromRoute,
              });
          matched = waitRes.data?['selector']?.toString() ?? waitFor;
          if (waitRes.isError) {
            return withVerdict(
              CallToolResult(
                isError: true,
                content: [
                  TextContent(
                    text:
                        'Filled $filled/$total fields${submitted ? ' and submitted' : ''}, wait failed: ${waitRes.errorMessage}$validationNote',
                  ),
                ],
              ),
              fillFormVerdict(
                submitted: submitted,
                filledCount: filled,
                totalFields: total,
                failedField: failedField,
                validationErrors: validationList,
                status: 'unavailable',
              ),
            );
          }
        }

        final delta = res.data?['delta'] as Map<String, dynamic>?;
        final navigated = delta?['navigated'] == true;
        final routeNote = navigated
            ? ' Route changed: ${delta?['fromRoute']} → ${delta?['toRoute']}.'
            : submitted
            ? _unchangedRoute(delta?['toRoute'])
            : '';
        final diffNote = _widgetDiffSummary(
          delta?['widgetDiff'] as Map<String, dynamic>?,
        );
        final waitNote = matched != null
            ? ' Matched "$matched".'
            : (anyOfStr != null ? ' Settled.' : '');
        return withVerdict(
          CallToolResult(
            content: [
              TextContent(
                text:
                    'Filled $filled/$total fields${submitted ? ' and tapped submit.' : '. Not submitted: pass submitWith (a button) or submit: true.'}'
                    '$routeNote$diffNote$waitNote$validationNote${_quietNote(delta)}${_screenNow(res.data, memory: _activeContext?.screenMemory)}',
              ),
            ],
          ),
          fillFormVerdict(
            submitted: submitted,
            filledCount: filled,
            totalFields: total,
            failedField: failedField,
            validationErrors: validationList,
          ),
        );
      },
    );

    _tool(
      'wait_for',
      description: 'Wait for one condition. Returns the screen.',
      inputSchema: ToolInputSchema(
        properties: {
          'screenshot': JsonSchema.boolean(),
          'key': JsonSchema.string(description: 'Key, selector or text.'),
          'anyOf': JsonSchema.array(
            items: JsonSchema.string(),
            description: 'Any listed key.',
          ),
          'failureKey': JsonSchema.string(
            description: 'Abort key/anyOf wait if seen.',
          ),
          'gone': JsonSchema.boolean(),
          'visibility': JsonSchema.string(
            description: 'present, visible (default), actionable',
          ),
          'route': JsonSchema.string(),
          'animations': JsonSchema.boolean(),
          'state': JsonSchema.string(description: 'Provider or bloc name.'),
          'expectedValue': JsonSchema.string(
            description: 'Expected state substring.',
          ),
          'frames': JsonSchema.integer(description: 'Frames to pump (1–120).'),
          'timeoutMs': JsonSchema.integer(
            description: 'Default 3000, route/state 5000.',
          ),
        },
      ),
      callback: _withReview((p, e) async {
        // What was waited for, then the screen as it is now: the same text as
        // always, plus the structured twin of the outcome (met, waitedMs,
        // timedOut, condition, and the route when the app reports one).
        final watch = Stopwatch()..start();
        Future<CallToolResult> waited(
          String text, {
          bool route = true,
          required String condition,
          required bool met,
          required int timeoutMs,
          int? waitedMs,
          bool? timedOut,
        }) async {
          final after = await _screenAfterData(route: route);
          return CallToolResult(
            content: [TextContent(text: '$text${after.text}')],
            structuredContent: {
              ...waitForVerdict(
                condition: condition,
                met: met,
                waitedMs: waitedMs ?? watch.elapsedMilliseconds,
                timeoutMs: timeoutMs,
                timedOut: timedOut,
              ),
              if (after.route != null) 'route': Redaction.text(after.route!),
            },
          );
        }

        // A wait that errored never met its condition; its structured result
        // says so instead of leaving that to the error alone. `status` is
        // "unavailable" when the app did not answer, so `met`/`timedOut` are
        // defaults, not a verdict. When it did answer, what is on screen
        // instead is what the agent asks for next, so it comes along.
        Future<CallToolResult> unmet(
          String condition,
          int timeoutMs,
          _ExtensionResult res,
        ) async {
          final answered = _waitEnded.hasMatch(res.errorMessage ?? '');
          final verdict = waitForVerdict(
            condition: condition,
            met: false,
            waitedMs: watch.elapsedMilliseconds,
            timeoutMs: timeoutMs,
            // Looking for the app can take longer than the wait asked for.
            timedOut: answered ? null : false,
            status: answered ? null : 'unavailable',
          );
          final result = res.toCallToolResult();
          if (!answered) return withVerdict(result, verdict);
          final after = await _screenAfterData();
          return withVerdict(
            CallToolResult(
              isError: true,
              content: [
                ...result.content,
                if (after.text.isNotEmpty) TextContent(text: after.text.trim()),
              ],
            ),
            {
              ...verdict,
              if (after.route != null) 'route': Redaction.text(after.route!),
            },
          );
        }

        final timeout = p['timeoutMs']?.toString();
        // The defaults the extensions use when `timeoutMs` is absent — 3000 for
        // the widget condition (widget_extensions.dart) and animations, 5000
        // for route (navigation_extensions.dart) and state
        // (state_extensions.dart) — so a clock-based `timedOut` means the wait
        // used its whole deadline. Each of those literals carries a comment
        // pointing back here: change one, change the other.
        int timeoutOf(int fallback) => int.tryParse(timeout ?? '') ?? fallback;
        final selector = widgetTarget(p);
        final rawAnyOf = p['anyOf'];
        final anyOfStr = rawAnyOf is List
            ? rawAnyOf.map((s) => s.toString()).join(',')
            : rawAnyOf?.toString();
        final failureKey = p['failureKey']?.toString();
        if (selector != null || anyOfStr != null || failureKey != null) {
          final t = timeoutOf(3000);
          final res =
              await _callExtensionRaw('ext.flutterpilot.waitForCondition', {
                if (selector != null) 'selector': selector.toString(),
                ...waitLabels(rawAnyOf, _activeContext?.sdkProtocol),
                'failureKey': ?failureKey,
                'timeoutMs': ?timeout,
                'stopOnError': 'true',
                if (p['gone'] == true) 'gone': 'true',
                'visibility': ?p['visibility']?.toString(),
              });
          if (res.isError) return unmet('key', t, res);
          final matched = res.data?['selector'] ?? selector ?? anyOfStr;
          return waited(
            p['gone'] == true
                ? '"$matched" is gone (${res.data?['elapsedMs'] ?? 0}ms).'
                : '"$matched" is ${p['visibility'] ?? 'on screen'} (${res.data?['elapsedMs'] ?? 0}ms).',
            condition: 'key',
            met: true,
            timeoutMs: t,
            waitedMs: (res.data?['elapsedMs'] as num?)?.toInt(),
          );
        }
        if (p['route'] != null) {
          final t = timeoutOf(5000);
          final res = await _callExtensionRaw('ext.flutterpilot.waitForRoute', {
            'route': p['route'].toString(),
            'timeoutMs': ?timeout,
            'stopOnError': 'true',
          });
          if (res.isError) return unmet('route', t, res);
          return waited(
            'On route "${p['route']}".',
            route: false,
            condition: 'route',
            met: true,
            timeoutMs: t,
          );
        }
        if (p['state'] != null) {
          final t = timeoutOf(5000);
          final res = await _callExtensionRaw('ext.flutterpilot.waitForState', {
            'type': await _stateTypeOf(p['state'].toString()),
            'name': p['state'].toString(),
            'expectedValue': p['expectedValue']?.toString() ?? '',
            'timeoutMs': ?timeout,
            'stopOnError': 'true',
          });
          if (res.isError) return unmet('state', t, res);
          final value = '${res.data?['value']}';
          return waited(
            '${p['state']} is '
            '${value.length > 200 ? '${value.substring(0, 200)}…' : value}.',
            condition: 'state',
            met: true,
            timeoutMs: t,
          );
        }
        if (p['frames'] != null) {
          final t = timeoutOf(5000);
          final count = ((p['frames'] as num).toInt()).clamp(1, 120);
          final res = await _callExtensionRaw('ext.flutterpilot.pumpFrames', {
            'count': count.toString(),
          });
          if (res.isError) return unmet('frames', t, res);
          return waited(
            'Pumped $count frames.',
            condition: 'frames',
            met: true,
            timeoutMs: t,
          );
        }
        if (p['animations'] == true) {
          final t = timeoutOf(3000);
          final res = await _callExtensionRaw(
            'ext.flutterpilot.waitForAnimation',
            {'timeoutMs': ?timeout},
          );
          if (res.isError) return unmet('animations', t, res);
          final settled = res.data?['status'] == 'settled';
          return waited(
            settled
                ? 'Animations settled.'
                : 'Animations were still running at the timeout (a looping '
                      'animation or a spinner?).',
            condition: 'animations',
            met: settled,
            timeoutMs: t,
            // The app's own answer says which of the two it is, so this one
            // is not inferred from the clock and the copied default.
            timedOut: res.data?['status'] == 'timeout',
          );
        }
        throw StateError('wait_for passed validation without a condition.');
      }),
    );

    _tool(
      'audit_screen_health',
      description: 'Audit layout, accessibility and design.',
      inputSchema: ToolInputSchema(
        properties: {
          'routes': JsonSchema.array(items: JsonSchema.string()),
          'category': JsonSchema.string(
            enumValues: ['all', 'overflow', 'a11y', 'contrast', 'tokens'],
          ),
          'query': JsonSchema.string(description: 'Widget, key, file or text.'),
          'anchor': JsonSchema.string(
            description: 'Unique visible key or exact label during condition.',
          ),
          'condition': JsonSchema.string(
            enumValues: [
              'current',
              'largeText',
              'keyboardOpen',
              'simulatedKeyboard',
            ],
          ),
          'conventions': JsonSchema.boolean(
            description: 'Style samples by component.',
          ),
          'designQuality': JsonSchema.boolean(
            description: 'Spacing, type, colors, radii, frames.',
          ),
          'designSpec': JsonSchema.object(
            description: 'Tokens (#RRGGBB or #AARRGGBB).',
            properties: {
              for (final name in ['spacing', 'fontSizes', 'radii'])
                name: JsonSchema.array(items: JsonSchema.number()),
              'colors': JsonSchema.array(items: JsonSchema.string()),
              'composition': JsonSchema.array(
                description:
                    'Two keys in order. Text pairs for summaryRows (3–6 labels/values) and sectionStack (2–6 headings/bodies). One key for primaryAction/maxWidth. dp for gaps/maxWidth.',
                items: JsonSchema.object(
                  properties: {
                    'check': JsonSchema.string(
                      enumValues: [
                        'start',
                        'top',
                        'hierarchy',
                        'fieldPair',
                        'summaryRows',
                        'sectionStack',
                        'emptyState',
                        'primaryAction',
                        'gapX',
                        'gapY',
                        'maxWidth',
                      ],
                    ),
                    'keys': JsonSchema.array(items: JsonSchema.string()),
                    'dp': JsonSchema.number(),
                    'at': JsonSchema.string(
                      description: 'Only at this viewports entry.',
                    ),
                  },
                  required: ['check', 'keys'],
                ),
              ),
            },
          ),
          'preview': JsonSchema.boolean(
            description: 'Screenshots at up to 4 sizes.',
          ),
          'breakpoints': JsonSchema.object(
            description:
                '±1 dp around {widths?,inset?,keys?,height?}. Omit widths to infer.',
          ),
          'viewports': JsonSchema.array(
            items: JsonSchema.string(),
            description: 'phone, tablet, desktop or WxH.',
          ),
          'keyboardInset': JsonSchema.number(
            description: 'Simulate keyboard height in dp.',
          ),
          'restore': JsonSchema.boolean(description: 'Default true.'),
        },
      ),
      callback: (p, e) async {
        final routes = [
          for (final r in (p['routes'] as List?) ?? const []) '$r',
        ];
        final viewports = [
          for (final v in (p['viewports'] as List?) ?? const []) '$v',
        ];
        final requestedCategory = p['category']?.toString() ?? 'all';
        final keyboard = p['keyboardInset'] != null || p['height'] != null;
        final preview = p['preview'] == true;
        final learn = p['conventions'] == true;
        final condition = p['condition']?.toString();
        final designQuality =
            condition != null ||
            learn ||
            p['designQuality'] == true ||
            p['designSpec'] != null;
        CallToolResult invalid(String message) => CallToolResult(
          isError: true,
          content: [TextContent(text: message)],
          structuredContent: auditVerdict(
            requested: routes.length,
            visited: 0,
            audited: 0,
            failed: 0,
            skipped: routes.length,
            findings: const {},
            restored: true,
            incomplete: true,
            loading: false,
            status: 'unavailable',
            reason: message,
          ),
        );
        Map<String, List<Object>>? spec;
        try {
          if (p.containsKey('designSpec')) {
            if (p['designSpec'] is! Map) {
              return invalid('Use a designSpec object.');
            }
            spec = parseDesignSpec(p['designSpec'] as Map);
            for (final rule
                in spec['composition']?.whereType<Map>() ?? const <Map>[]) {
              if (rule['at'] != null && !viewports.contains(rule['at'])) {
                return invalid(
                  'Composition at must match a requested viewport.',
                );
              }
            }
          }
        } on FormatException catch (err) {
          return invalid(err.message);
        }
        final profiles = <Map<String, dynamic>>[];
        final layoutHints = <Map<String, dynamic>>[];
        if (learn &&
            (routes.isNotEmpty ||
                viewports.length > 4 ||
                p['breakpoints'] != null)) {
          return invalid(
            'Capture conventions on one screen at up to four viewports.',
          );
        }
        if (condition != null &&
            (!const {
                  'current',
                  'largeText',
                  'keyboardOpen',
                  'simulatedKeyboard',
                }.contains(condition) ||
                routes.isNotEmpty ||
                viewports.length > 4 ||
                p['breakpoints'] != null ||
                p['restore'] == false ||
                (condition == 'keyboardOpen' && viewports.isNotEmpty))) {
          return invalid(
            'Use a condition on the current screen with restoration. keyboardOpen requires a real keyboard without resizing.',
          );
        }
        final anchor = p['anchor'];
        if (p.containsKey('anchor') &&
            (condition == null ||
                anchor is! String ||
                anchor.trim().isEmpty ||
                anchor.length > 200 ||
                RegExp(r'[\x00-\x1f]').hasMatch(anchor))) {
          return invalid(
            'Use a condition and a visible anchor of 1–200 characters.',
          );
        }
        final conditions = <Map<String, dynamic>>[];
        var conditionRestored = true;
        final composition = <Map<String, dynamic>>[];
        BreakpointPlan? plan;
        final observations = <Map<String, dynamic>>[];
        if (p['breakpoints'] case final Map options) {
          if (viewports.isNotEmpty ||
              routes.isNotEmpty ||
              keyboard ||
              p['restore'] == false) {
            return invalid(
              'Use breakpoints alone on the current screen with restore enabled.',
            );
          }
          try {
            int? inset;
            DesignReference? reference;
            if (options['widths'] == null) {
              final keys = BreakpointPlan.probeKeys(options);
              final vm = (await _deviceContextForParameters(p))?.service;
              final isolate = vm == null ? null : await _uiIsolateId(vm, null);
              final root = isolate == null
                  ? null
                  : (await _appEntrypoint(vm!, isolate))?.root;
              if (root != null) reference = DesignReference.cached(root);
              if (keys.isNotEmpty && options['inset'] == null) {
                final inspect = await _callExtensionRaw(
                  'ext.flutterpilot.inspectWidget',
                  {'key': keys.first, 'layout': 'true'},
                );
                inset = DesignReference.innerInset(inspect.data?['layout']);
              }
            }
            plan = BreakpointPlan(
              options,
              source: reference,
              observedInset: inset,
            );
            viewports.addAll(plan.viewports);
          } on FormatException catch (err) {
            return invalid(err.message);
          }
        }
        if (preview &&
            (routes.isNotEmpty ||
                keyboard ||
                viewports.length > 4 ||
                requestedCategory == 'tokens')) {
          return invalid(
            'Use preview on the current screen or up to 4 viewports, without routes, keyboardInset or category tokens.',
          );
        }
        if (designQuality && (keyboard || requestedCategory != 'all')) {
          return invalid(
            'Run design checks with category all and without keyboardInset.',
          );
        }
        if ((keyboard && (routes.isNotEmpty || viewports.isNotEmpty)) ||
            (requestedCategory == 'tokens' &&
                (routes.isNotEmpty || viewports.isNotEmpty || keyboard))) {
          return invalid(
            'Run keyboardInset or category tokens separately on the current screen.',
          );
        }
        final auditParams = {
          'anchor': ?anchor as String?,
          'condition': ?condition,
          if (preview) 'conditionPreview': 'true',
          if (designQuality) 'designQuality': 'true',
          if (learn) 'conventions': 'true',
          if (spec != null) 'designSpec': jsonEncode(spec),
        };
        final previewContent = <Content>[];
        final gaps = <String>{};
        Future<void> addPreview(String label, Map data) async {
          if (condition != null) {
            final proof = reviewMeasurement(data, condition);
            final stamp = data['condition'];
            if (stamp is! Map || stamp['restored'] != true) {
              conditionRestored = false;
              gaps.add('Unable to verify original settings after $condition.');
            }
            if (proof == null) {
              gaps.add(
                '$label: unverified $condition. Check keyboard, text scaling and SDK version.',
              );
              return;
            }
            if (anchor != null && proof['anchorVisible'] != true) {
              final reason = proof['anchorVisible'] == false
                  ? 'Screen anchor missing or ambiguous'
                  : 'Screen anchor unverified. Update fp_sdk';
              gaps.add('$label: $reason during $condition.');
            }
            conditions.add(proof);
          }
          if (!preview) return;
          final pixels = data['conditionPreview'];
          if (condition != null || pixels != null) {
            final image = auditPreview(pixels);
            final name = condition == null
                ? '$label preview'
                : '$label · $condition';
            if (image == null) {
              gaps.add('$name: no preview.');
            } else {
              final scale = image.capped ? 'size limited' : '0.5×';
              previewContent.add(TextContent(text: '$name ($scale)'));
              previewContent.add(
                ImageContent(data: image.png, mimeType: 'image/png'),
              );
            }
            return;
          }
          // Older SDKs only return an inline preview under a condition.
          final shot = await _callExtensionRaw(
            'ext.flutterpilot.captureScreenshot',
            {'scale': '0.5'},
          );
          final bytes = shot.data?['data'];
          if (shot.isError || bytes is! String || bytes.isEmpty) {
            gaps.add('$label preview unavailable. ${shot.errorMessage ?? ''}');
          } else {
            previewContent.add(TextContent(text: '$label preview (0.5×)'));
            previewContent.add(
              ImageContent(data: bytes, mimeType: 'image/png'),
            );
          }
        }

        final queryStr = p['query']?.toString().toLowerCase();
        bool matchesQuery(dynamic item) {
          if (queryStr == null || queryStr.isEmpty) return true;
          if (item is Map) {
            for (final key in const [
              'source',
              'target',
              'text',
              'details',
              'issue',
              'type',
              'widget',
              'location',
              'color',
              'closestToken',
              'radius',
              'nearest',
            ]) {
              final value = item[key];
              if (value != null &&
                  value.toString().toLowerCase().contains(queryStr)) {
                return true;
              }
            }
            return false;
          }
          return item.toString().toLowerCase().contains(queryStr);
        }

        String formatTokenAudit(
          Map<String, dynamic> data, {
          String filterType = 'all',
        }) {
          final colors = ((data['unthemedColors'] as List?) ?? const [])
              .where(matchesQuery)
              .toList();
          final radii = ((data['offGridRadii'] as List?) ?? const [])
              .where(matchesQuery)
              .toList();
          final colorCount = data['unthemedColorCount'] ?? colors.length;
          final radiusCount = data['offGridRadiusCount'] ?? radii.length;
          final buf = StringBuffer(
            'Checked ${data['checked'] ?? 0} colors and radii set in the '
            'app\'s code on this screen.',
          );
          if (colors.isEmpty && radii.isEmpty) {
            buf.write(' No matching color or radius suggestions.');
          }
          String at(Map m) =>
              m['location'] != null ? ' at ${m['location']}' : '';
          if (colors.isNotEmpty &&
              (filterType == 'all' || filterType == 'colors')) {
            buf.write('\nOutside the ColorScheme (review) ($colorCount):');
            // One line per color; an older SDK sends no count.
            final rows = colors.cast<Map>();
            final grouped = rows.where((c) => c['count'] is int).toList();
            var shown = 0;
            for (final c in grouped.isEmpty ? rows : grouped) {
              final n = c['count'] as int? ?? 1;
              shown += n;
              buf.write(
                '\n  ${c['color']}${n > 1 ? ' ×$n, first' : ''} in '
                '${c['widget']}${at(c)} (closest: ${c['closestToken']})',
              );
            }
            if (colorCount is int && colorCount > shown) {
              buf.write('\n  … ${colorCount - shown} more');
            }
          }
          if (radii.isNotEmpty &&
              (filterType == 'all' || filterType == 'radii')) {
            buf.write('\nCorner radii off the 4dp grid ($radiusCount):');
            for (final r in radii.cast<Map>()) {
              buf.write(
                '\n  ${r['radius']} in ${r['widget']}${at(r)} '
                '(nearest: ${r['nearest']})',
              );
            }
          }
          if (radiusCount is int &&
              radiusCount > radii.length &&
              radii.isNotEmpty) {
            buf.write('\n  … ${radiusCount - radii.length} more');
          }
          return buf.toString();
        }

        // One screen's findings; a sweep shows fewer per kind and leaves
        // out the reading order.
        String report(
          Map<String, dynamic> data, {
          required bool sweep,
          String? at,
        }) {
          final max = sweep ? 5 : 12;

          List<dynamic> list(String key) =>
              (data[key] as List? ?? const []).where(matchesQuery).toList();
          final overflows = list('overflows');
          final targets = list('accessibilityIssues');
          final unlabeled = list('unlabeled');
          final contrast = list('lowContrast');
          final jumps = list('readingOrderJumps');
          final order = list('readingOrder');
          final buffer = StringBuffer();
          void section(
            String title,
            List<dynamic> items,
            String Function(dynamic) line,
          ) {
            if (items.isEmpty) return;
            buffer.writeln('$title (${items.length}):');
            for (final item in items.take(max)) {
              buffer.writeln('- ${line(item)}');
            }
            if (items.length > max) {
              buffer.writeln('- … ${items.length - max} more');
            }
          }

          final category = p['category']?.toString() ?? 'all';
          if (category == 'all' || category == 'overflow') {
            section(
              'Layout failed: part of this screen is not shown or checked',
              list('layoutFailed'),
              (l) =>
                  '${l['type']} ${l['source'] ?? ''} got no size. get_errors '
                  'shows the cause.',
            );
            section('Layout overflows', overflows, (o) {
              final src = o['source'] != null ? ' at ${o['source']}' : '';
              final px = o['pixels'] != null ? ' by ${o['pixels']}px' : '';
              final side = o['side'] != null ? ' on the ${o['side']}' : '';
              final axis = o['axis'] ?? 'flex';
              final fix = o['source'] != null
                  ? (axis == 'vertical'
                        ? '\n  → Fix: wrap children in Expanded / Flexible or wrap Column in SingleChildScrollView'
                        : '\n  → Fix: wrap children in Expanded / Flexible or replace Row with Wrap')
                  : '';
              return '${o['type']}$src: overflowed$px$side${o['details'] != null && !o['details'].toString().contains('overflowed') ? ' (${o['details']})' : ''}$fix';
            });
            section(
              'Cramped scrollables',
              list('crampedScrollables'),
              (c) => "${c['type']} ${c['source'] ?? ''} ${c['details']}",
            );
            final clippedList = list('clippedElements');
            section(
              'Controls partly under another control',
              list('coveredControls'),
              (c) =>
                  '"${c['target']}" ${c['source'] ?? ''}: ${c['percent']}% is '
                  'under "${c['coveredBy']}" ${c['coveredBySource'] ?? ''}, '
                  'which takes the taps there.',
            );
            section('Clipped interactive elements', clippedList, (c) {
              final target = c['target'] ?? c['type'] ?? 'Element';
              final issue = c['issue'] ?? 'partially clipped';
              final src = c['source'] != null ? ' at ${c['source']}' : '';
              return '"$target"$src: $issue';
            });
          }
          if (category == 'all' || category == 'a11y') {
            section('Small tap targets', targets, (a) {
              final src = a['source'] != null ? ' at ${a['source']}' : '';
              final fix = a['source'] != null
                  ? '\n  → Enlarge the hit area with padding inside the control.'
                  : '';
              return '`${a['target']}` (${a['type']})$src: ${a['issue']}$fix';
            });
            // Grouped on purpose: identical controls (one list row repeating one
            // widget) are one finding. Say both numbers so a count of "1" is
            // never read as "one control".
            if (unlabeled.isNotEmpty) {
              final controls = unlabeled.fold<int>(
                0,
                (n, u) => n + _unlabeledControls('$u'),
              );
              buffer.writeln(
                'Controls without a label (${unlabeled.length} '
                'finding${unlabeled.length == 1 ? '' : 's'}, '
                '$controls control${controls == 1 ? '' : 's'}):',
              );
              for (final item in unlabeled.take(max)) {
                buffer.writeln('- $item');
                final srcMatch = RegExp(
                  r'Code:\s*([^\s,;()]+\.dart):(\d+):(\d+)',
                ).firstMatch('$item');
                if (srcMatch != null) {
                  final f = srcMatch.group(1)!;
                  final l = srcMatch.group(2)!;
                  buffer.writeln(
                    '  → Fix: apply_patch_and_verify(file: "$f", line: $l, ...) or add tooltip: \'...\' / Semantics(label: \'...\')',
                  );
                }
              }
              if (unlabeled.length > max) {
                buffer.writeln('- … ${unlabeled.length - max} more');
              }
            }
          }
          if (category == 'all' || category == 'a11y') {
            section(
              'Text that ignores the text size setting (review)',
              list('fixedText'),
              (t) => '"${t['text']}" ${t['source'] ?? ''}',
            );
            if (designQuality) {
              section(
                'Text sizes (review)',
                list('textSizes'),
                (t) => '"${t['text']}" ${t['source'] ?? ''}: ${t['issue']}',
              );
            }
          }
          if (category == 'all' || category == 'contrast') {
            section('Low contrast text', contrast, (c) => '$c');
          }
          if (category == 'all') {
            section('Reading order jumps', jumps, (j) => '$j');
            if (designQuality) {
              section(
                'Text behind a floating button (review scroll clearance)',
                list('coveredText'),
                (c) =>
                    "Text ${c['source'] ?? ''} intersects FloatingActionButton ${c['target'] ?? ''} by ${c['details']}",
              );
              if (learn) {
                final sample = conventionSample(data);
                if (sample != null) {
                  profiles.add(sample);
                  if (!sweep) buffer.writeln(conventionSummary(sample));
                } else {
                  buffer.writeln(
                    'Style samples unavailable. Update fp_sdk for convention learning.',
                  );
                }
              }
              if (spec?['composition'] != null) {
                final rows = compositionRows(data, spec, at);
                final viewport = (data['window'] ?? 'unknown')
                    .toString()
                    .split(' ')
                    .first;
                for (final row in rows.take(8)) {
                  if (row['rule'] is! int || row['check'] is! String) continue;
                  if (composition.length < 32) {
                    composition.add({
                      'viewport': viewport,
                      'rule': row['rule'],
                      'check': row['check'],
                      for (final index in ['targetIndex', 'referenceIndex'])
                        if (row[index] is int) index: row[index],
                      if (row['passed'] is bool) 'passed': row['passed'],
                      for (final field in [
                        'source',
                        'reference',
                        'actual',
                        'expected',
                        'reason',
                      ])
                        if (row[field] is String)
                          field: Redaction.text(row[field]),
                    });
                  }
                }
                section(
                  'Composition violations',
                  rows.where((row) => row['passed'] == false).toList(),
                  (row) =>
                      "Rule ${row['rule']} ${row['check']} ${row['source'] ?? ''} measured ${row['actual']}, expected ${row['expected']}",
                );
              }
              final issue = designCoverageIssue(data, spec, viewport: at);
              if (issue != null) {
                gaps.add(issue);
                buffer.writeln('Design review incomplete. $issue');
              }
              void designRows(String title, List rows, int total) {
                final matching = rows.where(matchesQuery).toList();
                section(
                  title,
                  matching,
                  (g) =>
                      '${g['widget']} ${g['source'] ?? ''} ${g['details']}'
                      '${(g['count'] ?? 1) > 1 ? ' (×${g['count']})' : ''}',
                );
                if (total > rows.length) {
                  buffer.writeln(
                    '$title has ${total - rows.length} more beyond the SDK sample.',
                  );
                }
              }

              final design = data['design'] as Map?;
              designRows(
                'Outside designSpec',
                design?['mismatches'] as List? ?? const [],
                design?['mismatchCount'] as int? ?? 0,
              );
              for (final entry in const {
                'textHeight': 'Text cut by height (review)',
                'smallNavigation': 'Undersized selection labels (review)',
                'narrowText': 'Narrow text columns (review)',
                'fieldAlignment': 'Misaligned form fields (review)',
                'panelGutters': 'Wide or uneven side margins (review)',
                'panelAlignment': 'Inconsistent row bounds (review)',
                'nestedPanels': 'Repeated nested surfaces (review)',
                'sectionSpacing': 'Unclear section boundaries (review)',
                'summaryDrift': 'Inconsistent summary rows (review)',
                'peerDrift': 'Style differs from peers (review)',
                'cardStack': 'Repeated single-action cards (review)',
                'rowAlignment': 'Misaligned list titles (review)',
                'gridSpace': 'Spare grid height (review)',
                'gridAlignment': 'Misaligned grid icons (review)',
                'weakHierarchy': 'Weak heading emphasis (review)',
                'unevenGaps': 'Uneven gaps between peers (review)',
              }.entries) {
                final rows = data[entry.key] as List? ?? const [];
                addLayoutHint(
                  layoutHints,
                  entry.key,
                  data['window'],
                  rows.where(matchesQuery),
                );
                designRows(entry.value, rows, rows.length);
              }
              designRows(
                'Spacing off the 4dp grid (review)',
                data['spacingGridIssues'] as List? ?? const [],
                data['spacingGridIssueCount'] as int? ?? 0,
              );
              if (data['spacingScale'] case final num scale) {
                buffer.writeln(
                  'Spacing is on the 4dp grid × $scale, a scale '
                  'the app applies: not listed.',
                );
              }
              if ((data['unthemedColorCount'] ?? 0) > 0 ||
                  (data['offGridRadiusCount'] ?? 0) > 0) {
                buffer.writeln(formatTokenAudit(data));
              }
            }
          }
          final clips = list('clippedText');
          if (designQuality || category == 'overflow') {
            section(
              'Truncated text (review intent)',
              clips,
              (c) => '"${c['text']}" ${c['source'] ?? ''} ${c['details']}',
            );
          }
          if (buffer.isEmpty) {
            buffer.writeln(
              category == 'all'
                  ? 'No layout overflows, small tap targets, unlabeled controls, '
                        'low-contrast text or reading order jumps.'
                  : 'No $category findings on screen.',
            );
          }
          if (!sweep && designQuality) {
            if (spec != null) {
              buffer.writeln(
                'Design spec  ${data['design']?['mismatchCount'] ?? 'unknown'} deviations in measured values.',
              );
            }
            buffer.writeln(designInventory(data));
          }
          // Ellipses can be intentional. Keep them advisory for smoke runs.
          if (!designQuality && category == 'all' && !sweep) {
            section(
              'Truncated text (review intent)',
              clips,
              (c) => '"${c['text']}" ${c['source'] ?? ''} ${c['details']}',
            );
          }
          // After the "No ..." line: a sweep counts a screen clean when its
          // report starts with it, and a skipped corner is not a finding.
          final underBanner =
              (data['contrastSkippedUnderBanner'] as num?)?.toInt() ?? 0;
          if (underBanner > 0 &&
              (category == 'all' || category == 'contrast')) {
            buffer.writeln(
              '$underBanner text${underBanner == 1 ? '' : 's'} under a Banner '
              'ribbon (DEBUG, an environment tag) not checked for contrast.',
            );
          }
          if (order.isNotEmpty && !sweep && !preview) {
            final shown = order.take(15).join(' → ');
            buffer.writeln(
              'Screen reader order (${order.length} controls): $shown'
              '${order.length > 15 ? ' → …' : ''}',
            );
          }
          if (data['semanticsNote'] != null) {
            buffer.writeln(data['semanticsNote']);
          }
          return buffer.toString().trim();
        }

        // The counts the structured result carries: one screen's findings by
        // category, and the same read across a sweep.
        Map<String, int> screenFindings(
          Map<String, dynamic> data, {
          String? at,
        }) {
          int n(String key) => ((data[key] as List?) ?? const []).length;
          return {
            'overflows': n('overflows'),
            'tapTargets': n('accessibilityIssues'),
            'unlabeled': n('unlabeled'),
            'lowContrast': n('lowContrast'),
            'readingOrderJumps': n('readingOrderJumps'),
            for (final key in [
              'crampedScrollables',
              'layoutFailed',
              'clippedElements',
              'coveredControls',
              'fixedText',
              if (designQuality) 'textSizes',
              'clippedText',
              'coveredText',
              'unevenGaps',
              'cardStack',
              'rowAlignment',
              'gridSpace',
              'gridAlignment',
              'weakHierarchy',
              'textHeight',
              'smallNavigation',
              'narrowText',
              'fieldAlignment',
              'summaryDrift',
              'panelGutters',
              'panelAlignment',
              'nestedPanels',
              'sectionSpacing',
              'peerDrift',
            ])
              if (data.containsKey(key)) key: n(key),
            if (data['composition'] is List)
              'compositionErrors': compositionRows(
                data,
                spec,
                at,
              ).where((row) => row['passed'] == false).length,
            if (data.containsKey('spacingGridIssues'))
              'offGridSpacing':
                  data['spacingGridIssueCount'] ?? n('spacingGridIssues'),
            if (data.containsKey('offGridRadiusCount'))
              'offGridRadii': data['offGridRadiusCount'],
            if (data.containsKey('unthemedColorCount'))
              'outsideScheme': data['unthemedColorCount'],
            if (data['design'] != null)
              'designMismatches': data['design']['mismatchCount'] ?? 0,
          };
        }

        void addFindings(Map<String, int> into, Map<String, int> from) {
          for (final e in from.entries) {
            into[e.key] = (into[e.key] ?? 0) + e.value;
          }
        }

        final restore = p['restore'] != false;

        if (requestedCategory == 'tokens') {
          final res = await _callExtensionRaw(
            'ext.flutterpilot.auditDesignTokens',
            {},
          );
          if (res.isError) {
            return withVerdict(
              res.toCallToolResult(),
              auditVerdict(
                requested: 0,
                visited: 0,
                audited: 0,
                failed: 1,
                skipped: 0,
                findings: const {},
                restored: true,
                incomplete: true,
                loading: false,
                status: 'unavailable',
                reason: res.errorMessage,
              ),
            );
          }
          final data = res.data ?? const <String, dynamic>{};
          if (data['unavailable'] != null) {
            final msg = '${data['unavailable']}';
            return CallToolResult(
              isError: true,
              content: [TextContent(text: msg)],
              structuredContent: auditVerdict(
                requested: 0,
                visited: 0,
                audited: 0,
                failed: 1,
                skipped: 0,
                findings: const {},
                restored: true,
                incomplete: true,
                loading: false,
                status: 'unavailable',
                reason: msg,
              ),
            );
          }
          return CallToolResult(
            content: [TextContent(text: formatTokenAudit(data))],
            structuredContent: auditVerdict(
              requested: 0,
              visited: 0,
              audited: 1,
              failed: 0,
              skipped: 0,
              findings: screenFindings(data),
              restored: true,
              incomplete: false,
              loading: false,
              status: 'ok',
            ),
          );
        }

        final kbHeight = ((p['keyboardInset'] ?? p['height']) as num?)
            ?.toDouble();
        if (kbHeight != null) {
          final setRes = await _callExtensionRaw(
            'ext.flutterpilot.setKeyboardInset',
            {'inset': kbHeight.toString()},
          );
          if (setRes.isError) {
            return withVerdict(
              setRes.toCallToolResult(),
              auditVerdict(
                requested: 0,
                visited: 0,
                audited: 0,
                failed: 1,
                skipped: 0,
                findings: const {},
                restored: true,
                incomplete: true,
                loading: false,
                status: 'unavailable',
                reason: setRes.errorMessage,
              ),
            );
          }

          try {
            await Future<void>.delayed(const Duration(milliseconds: 150));
            final results = await Future.wait([
              _callExtensionRaw(
                'ext.flutterpilot.auditScreenHealth',
                auditParams,
              ),
              _callExtensionRaw('ext.flutterpilot.getInteractiveElements', {}),
            ]);
            final audit = results[0];
            if (audit.isError) {
              return withVerdict(
                audit.toCallToolResult(),
                auditVerdict(
                  requested: 0,
                  visited: 0,
                  audited: 0,
                  failed: 1,
                  skipped: 0,
                  findings: const {},
                  restored: restore || kbHeight <= 0,
                  incomplete: true,
                  loading: false,
                  status: 'unavailable',
                  reason: audit.errorMessage,
                ),
              );
            }
            final interactive = results[1];
            final auditData = audit.data ?? const <String, dynamic>{};
            final overflows = (auditData['overflows'] as List?) ?? const [];
            final elements =
                (interactive.data?['elements'] as List?) ?? const [];
            final focusedInput = elements.firstWhere(
              (el) => el is Map && el['isFocused'] == true,
              orElse: () => null,
            );

            var focusedObscured = false;
            if (focusedInput is Map && focusedInput['bounds'] is Map) {
              final bounds = focusedInput['bounds'] as Map;
              final bottomY =
                  (bounds['y'] as num? ?? 0) + (bounds['height'] as num? ?? 0);
              final viewHeight =
                  (setRes.data?['height'] as num?)?.toDouble() ?? 844.0;
              if (bottomY > viewHeight - kbHeight) {
                focusedObscured = true;
              }
            }

            final hasOverflow = overflows.isNotEmpty;
            final pass = !hasOverflow && !focusedObscured;
            final buf = StringBuffer(
              'Simulated on-screen keyboard (${kbHeight.toInt()}dp)'
              '${restore ? ' (restored)' : ''}:\n',
            );
            if (pass) {
              buf.write(
                '✓ Screen layout is clean with keyboard open. No overflows.',
              );
            } else {
              buf.write('✗ Layout defects detected with keyboard open:');
              if (hasOverflow) {
                buf.write(
                  '\n  • RenderFlex bottom overflow (${overflows.length} issue(s)):',
                );
                for (final o in overflows) {
                  final src = o['source'] != null ? ' at ${o['source']}' : '';
                  buf.write('\n    - ${o['details'] ?? o['type']}$src');
                  if (o['source'] != null) {
                    buf.write(
                      '\n      → Inspect the constraints at ${o['source']} with the keyboard open.',
                    );
                  }
                }
                buf.write(
                  '\n  Prescription: Wrap the screen body in SingleChildScrollView or set Scaffold.resizeToAvoidBottomInset: false.',
                );
              }
              if (focusedObscured) {
                final name =
                    focusedInput['label'] ?? focusedInput['key'] ?? 'input';
                buf.write(
                  '\n  • Focused text field "$name" is obscured behind the keyboard.',
                );
                buf.write(
                  '\n  Prescription: Ensure the input is within a Scrollable or call Scrollable.ensureVisible.',
                );
              }
            }

            return CallToolResult(
              content: [TextContent(text: buf.toString())],
              structuredContent: auditVerdict(
                requested: 0,
                visited: 0,
                audited: 1,
                failed: 0,
                skipped: 0,
                findings: screenFindings(auditData),
                restored: restore || kbHeight <= 0,
                incomplete: false,
                loading: false,
                status: 'ok',
                reason: focusedObscured
                    ? 'Focused input is obscured behind simulated keyboard'
                    : null,
              ),
            );
          } finally {
            if (restore && kbHeight > 0) {
              await _callExtensionRaw('ext.flutterpilot.setKeyboardInset', {
                'inset': '0',
              });
            }
          }
        }

        if (viewports.isNotEmpty) {
          final context = await _deviceContextForParameters(p);
          final vm = context?.service;
          int? pid;
          try {
            pid = vm == null ? null : (await vm.getVM()).pid;
          } catch (_) {}
          final initialOs = pid != null && context?.operatingSystem == 'macos'
              ? await readAppWindowSize(pid)
              : null;
          final snapshot = await _callExtensionRaw(
            'ext.flutterpilot.getAppSnapshot',
            {},
          );
          if (snapshot.isError && vm == null) {
            return withVerdict(
              snapshot.toCallToolResult(),
              auditVerdict(
                requested: 0,
                visited: 0,
                audited: 0,
                failed: 1,
                skipped: 0,
                findings: const {},
                restored: true,
                incomplete: true,
                loading: false,
                status: 'unavailable',
                reason: snapshot.errorMessage,
              ),
            );
          }
          final initialViewport = snapshot.data?['viewport'];
          final initialOverride = snapshot.data?['viewportOverride'];
          final initialSize = initialViewport is Map
              ? '${initialViewport['width']}x${initialViewport['height']}'
              : null;
          // Windows resizes the client area directly. macOS resizes the
          // outer window, so restoring its client area would lose the title bar.
          final restoreSize =
              const {'windows', headless}.contains(context?.operatingSystem)
              ? initialSize
              : initialOs;
          if (restore &&
              (initialSize == null ||
                  (context?.isWeb != true &&
                      const {
                        'macos',
                        'windows',
                        headless,
                      }.contains(context?.operatingSystem) &&
                      restoreSize == null))) {
            return invalid(
              'Cannot read the initial window size for restoration. No resize attempted.',
            );
          }
          var restored = restore;

          const presets = <String, ({int width, int height})>{
            'phone': (width: 390, height: 844),
            'mobile_portrait': (width: 390, height: 844),
            'mobile_landscape': (width: 844, height: 390),
            'tablet': (width: 768, height: 1024),
            'desktop': (width: 1280, height: 800),
          };

          final matrixBuffer = StringBuffer(
            '${condition == null ? "" : "$condition · "}Responsive Viewport Matrix (${viewports.length} viewport${viewports.length == 1 ? '' : 's'}):\n',
          );
          final totals = <String, int>{};
          var audited = 0;
          var failed = 0;
          var visited = 0;
          var usedOsResize = false;
          var usedInAppResize = false;
          // With routes, every route is audited at every viewport. They used to
          // be dropped without a word: the matrix audited only the current
          // screen and reported requested: 0.
          final matrixRoutes = routes.take(40).toList();
          final routeStart = matrixRoutes.isEmpty
              ? null
              : ((await _callExtensionRaw(
                      'ext.flutterpilot.screenNow',
                      {},
                    )).data?['postActionState']
                    as Map?)?['route'];

          try {
            for (final vp in viewports) {
              if (!conditionRestored ||
                  (condition != null && gaps.isNotEmpty)) {
                break;
              }
              final sz = presets[vp.toLowerCase()] ?? parseWindowSize(vp);
              if (sz == null) {
                matrixBuffer.writeln('• $vp: Skipped (unknown dimensions)');
                failed++;
                continue;
              }
              final dim = '${sz.width}x${sz.height}';
              // A MediaQuery size override alone never proves that a Row
              // received the requested constraints. Label simulations as such.
              if (context?.isWeb != true &&
                  const {
                    'macos',
                    'windows',
                    headless,
                  }.contains(context?.operatingSystem)) {
                usedOsResize = true;
              }
              final osResized = await _setWindowSize(p, dim);
              if (osResized.failed) {
                if (context?.isWeb != true &&
                    const {
                      'macos',
                      'windows',
                      headless,
                    }.contains(context?.operatingSystem)) {
                  matrixBuffer.writeln(
                    '• $vp ($dim) resize failed. ${osResized.line}',
                  );
                  failed++;
                  continue;
                }
                usedInAppResize = true;
                final appResized = await _callExtensionRaw(
                  'ext.flutterpilot.setWindowSize',
                  {'width': '${sz.width}', 'height': '${sz.height}'},
                );
                if (appResized.isError) {
                  matrixBuffer.writeln(
                    '• $vp ($dim) resize failed. ${osResized.line}',
                  );
                  failed++;
                  continue;
                }
                gaps.add(
                  'MediaQuery simulation only. Layout constraints remain at $initialSize.',
                );
              }

              for (final route
                  in matrixRoutes.isEmpty
                      ? const <String?>[null]
                      : matrixRoutes) {
                final label = route == null
                    ? '$vp ($dim)'
                    : '$vp ($dim) $route';
                if (route != null) {
                  final went = await _callExtensionRaw(
                    'ext.flutterpilot.navigateTo',
                    {'route': route},
                  );
                  if (went.isError) {
                    matrixBuffer.writeln(
                      '• $label: Could not go there: ${went.errorMessage}',
                    );
                    failed++;
                    continue;
                  }
                  visited++;
                  await _callExtensionRaw('ext.flutterpilot.waitForAnimation', {
                    'timeoutMs': '1500',
                  });
                }
                final res = await _callExtensionRaw(
                  'ext.flutterpilot.auditScreenHealth',
                  auditParams,
                );
                if (res.isError) {
                  matrixBuffer.writeln('• $label: Audit failed');
                  if (condition != null) conditionRestored = false;
                  failed++;
                  continue;
                }
                audited++;
                final data = res.data ?? const <String, dynamic>{};
                addFindings(totals, screenFindings(data, at: vp));
                final ov = (data['overflows'] as List?) ?? const [];
                final actual = data['window']?.toString().split(' ').first;
                final exact = actual == dim && !osResized.failed;
                if (!exact) {
                  gaps.add(
                    '$label requested, actual layout ${actual ?? 'unknown'}.',
                  );
                }
                if (plan != null) {
                  final fields = <String, Map<String, num?>>{};
                  final located = await Future.wait([
                    for (final key in plan.keys)
                      _callExtensionRaw(
                        'ext.flutterpilot.getWidgetProperties',
                        {'key': key},
                      ),
                  ]);
                  for (final (i, key) in plan.keys.indexed) {
                    final found = located[i];
                    final bounds = found.data?['bounds'];
                    if (found.isError || bounds is! Map) {
                      gaps.add('$label: no bounds for $key.');
                      continue;
                    }
                    final box = {
                      for (final name in ['x', 'y', 'width', 'height'])
                        name: num.tryParse('${bounds[name]}'),
                    };
                    if (box.values.any((v) => v == null || !v.isFinite)) {
                      gaps.add('$label: invalid bounds for $key.');
                      continue;
                    }
                    fields[key] = box;
                  }
                  observations.add({
                    'requested': dim,
                    'actual': ?actual,
                    'exact': exact,
                    'bounds': [
                      for (final entry in fields.entries)
                        {'key': entry.key, ...entry.value},
                    ],
                  });
                  if (fields.isNotEmpty) {
                    matrixBuffer.writeln('$label ${jsonEncode(fields)}');
                  }
                }
                await addPreview(
                  exact ? label : '$label (actual ${actual ?? 'unknown'})',
                  data,
                );
                // Every finding, not just overflows: the matrix used to count
                // low contrast or small targets and still print "PASS".
                final priorProfiles = profiles.length;
                final findings = report(data, sweep: true, at: vp);
                final clean =
                    findings.startsWith('No ') &&
                    exact &&
                    (condition == null || gaps.isEmpty);
                matrixBuffer.writeln(
                  clean
                      ? '• $label: PASS'
                      : !exact && ov.isEmpty
                      ? '• $label: partial (actual $actual)'
                      : '• $label: ${ov.isEmpty ? 'findings' : 'FAIL (${ov.length} overflow${ov.length == 1 ? '' : 's'})'}',
                );
                if (profiles.length > priorProfiles) {
                  for (final line in conventionSummary(
                    profiles.last,
                  ).split('\n')) {
                    matrixBuffer.writeln('    $line');
                  }
                }
                if (!findings.startsWith('No ')) {
                  for (final line in findings.split('\n')) {
                    matrixBuffer.writeln('    $line');
                  }
                }
              }
            }
          } finally {
            if (restore) {
              if (usedOsResize && restoreSize != null) {
                final back = await _setWindowSize(p, restoreSize);
                restored = !back.failed;
              }
              if (usedInAppResize) {
                final back = await _callExtensionRaw(
                  'ext.flutterpilot.setWindowSize',
                  {
                    if (initialOverride is Map) ...{
                      'width': '${initialOverride['width']}',
                      'height': '${initialOverride['height']}',
                    },
                  },
                );
                restored = restored && !back.isError;
              }
              final now = await _callExtensionRaw(
                'ext.flutterpilot.getAppSnapshot',
                {},
              );
              final viewport = now.data?['viewport'];
              restored =
                  restored &&
                  viewport is Map &&
                  '${viewport['width']}x${viewport['height']}' == initialSize;
              if (restored) {
                matrixBuffer.writeln('✓ Restored initial viewport.');
              } else {
                gaps.add('Could not verify restoration of $initialSize.');
              }
              if (visited > 0) {
                if (routeStart is String && routeStart != 'Unknown') {
                  final back = await _callExtensionRaw(
                    'ext.flutterpilot.navigateTo',
                    {'route': routeStart},
                  );
                  if (!back.isError) {
                    matrixBuffer.writeln('Back on $routeStart.');
                  } else {
                    restored = false;
                    gaps.add('Could not return to $routeStart.');
                  }
                } else {
                  restored = false;
                  gaps.add('Initial route unknown.');
                }
              }
            }
          }
          for (final gap in gaps) {
            matrixBuffer.writeln(gap);
          }
          final incomplete =
              failed > 0 ||
              routes.length > matrixRoutes.length ||
              gaps.isNotEmpty;
          return CallToolResult(
            content: [
              TextContent(
                text: FlutterPilotServer._boundToolText(
                  matrixBuffer.toString().trim(),
                ),
              ),
              ...previewContent,
            ],
            structuredContent: {
              if (plan != null)
                'breakpoints': {'inset': plan.inset, 'samples': observations},
              ...auditVerdict(
                requested: routes.length,
                visited: visited,
                audited: audited,
                failed: failed,
                skipped: routes.length - matrixRoutes.length,
                findings: totals,
                restored: restored && conditionRestored,
                incomplete: incomplete,
                loading: false,
                conditions: conditions,
                layoutHints: layoutHints,
                composition: composition,
                conventions: profiles,
                reason: gaps.isEmpty ? null : gaps.join(' '),
                status: incomplete
                    ? (audited == 0 ? 'unavailable' : 'partial')
                    : 'ok',
              ),
            },
          );
        }

        if (routes.isEmpty) {
          final res = await _callExtensionRaw(
            'ext.flutterpilot.auditScreenHealth',
            auditParams,
          );
          if (res.isError) {
            // The current screen could not be read: one audit failed, nothing
            // visited, so the caller does not read an empty findings map as a
            // clean screen (task 07).
            return withVerdict(
              res.toCallToolResult(),
              auditVerdict(
                requested: 0,
                visited: 0,
                audited: 0,
                failed: 1,
                skipped: 0,
                findings: const {},
                restored: condition == null,
                incomplete: true,
                loading: false,
                status: 'unavailable',
                reason: res.errorMessage,
              ),
            );
          }
          final data = res.data ?? const <String, dynamic>{};
          final body = report(data, sweep: false);
          await addPreview('Screen', data);
          final state = conditions.firstOrNull;
          final capacity = switch (state?['grid']) {
            {'visible': int visible, 'total': int total} =>
              ' $visible/$total grid cells fully in view.',
            _ => '',
          };
          final banner =
              state != null &&
                  (anchor == null || state['anchorVisible'] == true)
              ? "$condition verified · scale ${state['scale']} · inset ${state['inset']}dp · restored.$capacity\n"
              : condition != null
              ? '${gaps.join(" ")}\n'
              : '';
          return CallToolResult(
            content: [
              TextContent(
                text:
                    condition != null &&
                        (state == null ||
                            (anchor != null && state['anchorVisible'] != true))
                    ? 'Review incomplete. ${banner.trim()}'
                    : '$banner$body',
              ),
              ...previewContent,
              if (preview &&
                  previewContent.isEmpty &&
                  (condition == null || state != null))
                TextContent(text: gaps.join('\n')),
            ],
            structuredContent: auditVerdict(
              requested: 0,
              visited: 0,
              audited: 1,
              failed: 0,
              skipped: 0,
              findings: screenFindings(data),
              restored: conditionRestored,
              incomplete: gaps.isNotEmpty,
              loading: false,
              conditions: conditions,
              layoutHints: layoutHints,
              composition: composition,
              conventions: profiles,
              status: gaps.isNotEmpty ? 'partial' : 'ok',
              reason: gaps.isEmpty ? null : gaps.join(' '),
            ),
          );
        }
        // navigate_to, get_errors and audit_screen_health per screen were
        // three calls a screen in field sessions (75 such rounds in one).
        final out = StringBuffer();
        var clean = 0;
        // What the sweep asked for and actually did, for the structured
        // result: a route that could not be reached or audited is not covered,
        // and neither is one whose screen was still loading.
        final requested = routes.length;
        final checked = routes.take(40).toList();
        final skipped = requested - checked.length;
        var visited = 0;
        var audited = 0;
        var failed = 0;
        var arrivalErrors = 0;
        var loading = false;
        final totals = <String, int>{};
        // The sweep ends where it started: found on a phone, left three
        // screens away from the list the next tap was meant for.
        final before = await _callExtensionRaw(
          'ext.flutterpilot.screenNow',
          {},
        );
        final start = (before.data?['postActionState'] as Map?)?['route'];
        final progress = ToolProgress(e, total: checked.length.toDouble());
        var stoppedEarly = 0;
        for (var i = 0; i < checked.length; i++) {
          if (progress.cancelled) {
            stoppedEarly = checked.length - i;
            break;
          }
          final route = checked[i];
          await progress.advance(
            'Auditing route ${i + 1}/${checked.length}: $route',
          );
          out.writeln('== $route ==');
          final went = await _callExtensionRaw('ext.flutterpilot.navigateTo', {
            'route': route,
          });
          if (went.isError) {
            out.writeln('Could not go there: ${went.errorMessage}');
            failed++;
            continue;
          }
          visited++;
          await _callExtensionRaw('ext.flutterpilot.waitForAnimation', {
            'timeoutMs': '1500',
          });
          final pair = await Future.wait([
            _callExtensionRaw('ext.flutterpilot.screenNow', {}),
            _callExtensionRaw(
              'ext.flutterpilot.auditScreenHealth',
              auditParams,
            ),
          ]);
          final now = pair[0];
          final post = now.data?['postActionState'] as Map?;
          final errors = (post?['newErrorCount'] as num?)?.toInt() ?? 0;
          final res = pair[1];
          if (res.isError) {
            out.writeln('Audit failed: ${res.errorMessage}');
            failed++;
            continue;
          }
          audited++;
          addFindings(totals, screenFindings(res.data ?? const {}));
          if (errors > 0) arrivalErrors += errors;
          if (post?['loading'] == true) loading = true;
          final text = report(res.data ?? const {}, sweep: true);
          final fine =
              text.startsWith('No ') && errors == 0 && post?['loading'] != true;
          if (fine) clean++;
          if (errors > 0) {
            out.writeln('$errors new error(s) on arriving: get_errors.');
          }
          if (post?['loading'] == true) {
            out.writeln('A progress indicator was still showing.');
          }
          out.writeln(fine ? 'Clean.' : text);
        }
        final totalSkipped = skipped + stoppedEarly;
        final skippedNote = skipped > 0
            ? ' $skipped more routes not checked (40 a call).'
            : stoppedEarly > 0
            ? ' $stoppedEarly route(s) not checked (cancelled).'
            : '';
        // Where it started: restored is true only when the sweep ended back on
        // it (or never left it). An unknown start cannot be claimed.
        var restored =
            start is String && start == routes.last && stoppedEarly == 0;
        var back = '';
        if (start is String && start != 'Unknown' && !restored) {
          final returned = await _callExtensionRaw(
            'ext.flutterpilot.navigateTo',
            {'route': start},
          );
          if (!returned.isError) {
            await _callExtensionRaw('ext.flutterpilot.waitForAnimation', {
              'timeoutMs': '1500',
            });
            back = '\nBack on $start.';
            restored = true;
          }
        }
        // A failed route is not clean, and neither is a screen still loading:
        // the sweep is incomplete even when every audit it reached was fine.
        final incomplete =
            totalSkipped > 0 ||
            failed > 0 ||
            arrivalErrors > 0 ||
            loading ||
            gaps.isNotEmpty;
        return CallToolResult(
          content: [
            TextContent(
              text: FlutterPilotServer._boundToolText(
                '${checked.length - stoppedEarly} routes checked, $clean clean.'
                '$skippedNote\n${out.toString().trim()}$back',
              ),
            ),
          ],
          structuredContent: auditVerdict(
            requested: requested,
            visited: visited,
            audited: audited,
            failed: failed,
            skipped: totalSkipped,
            layoutHints: layoutHints,
            composition: composition,
            conventions: profiles,
            findings: totals,
            restored: restored,
            incomplete: incomplete,
            loading: loading,
            status: incomplete ? 'partial' : 'ok',
          ),
        );
      },
    );

    _tool(
      'execute_action_chain',
      description: 'Stops on failure. screenshot includes the last screen.',
      inputSchema: ToolInputSchema(
        properties: {
          'screenshot': JsonSchema.boolean(),
          'steps': JsonSchema.array(
            items: compositeStepSchema(),
            description:
                'e.g. [{"tool":"tap_widget","arguments":{"key":"Save"}}]',
          ),
          'review': JsonSchema.boolean(
            description: 'Screenshot and design audit.',
          ),
          'rows': JsonSchema.array(
            items: JsonSchema.object(),
            description: 'Repeat field edits + checks with {{column}} text.',
          ),
          'saveFlow': JsonSchema.string(
            description: 'Save after fresh replays. End with assert_widget.',
          ),
          'includePrevious': JsonSchema.boolean(
            description: 'Include prior synthetic steps for saveFlow.',
          ),
          'scenario': JsonSchema.string(description: 'Mocks for saveFlow.'),
          'exportAsTest': JsonSchema.boolean(),
          'testName': JsonSchema.string(),
          'testFilePath': JsonSchema.string(),
        },
        required: ['steps'],
      ),
      callback: _withReview((p, e) async {
        final requested = (p['steps'] as List?)?.length ?? 0;
        CallToolResult error(String text, {int? failedStep}) => withVerdict(
          CallToolResult(isError: true, content: [TextContent(text: text)]),
          actionChainVerdict(
            passed: false,
            completedSteps: 0,
            totalSteps: requested,
            failedStep: failedStep,
            failureReason: text,
            status: 'refused',
          ),
        );
        final save = p['saveFlow'] as String?;
        final previous = p['includePrevious'] == true;
        if (previous && save == null) {
          return error('includePrevious needs saveFlow.');
        }
        if (p['scenario'] != null && save == null) {
          return error('scenario needs saveFlow.');
        }
        if (save != null && (p['rows'] != null || p['exportAsTest'] == true)) {
          return error('Save one plain chain without rows or exportAsTest.');
        }
        if (p['rows'] case final List rows) {
          if (p['exportAsTest'] == true) {
            return error('Row plans write local evidence. Omit exportAsTest.');
          }
          try {
            final matrix = ActionMatrix.prepare(
              p['steps'] as List,
              rows,
              (raw) => preflightChain(
                raw,
                allowedTools: _chainStepTools,
                isAvailable: _toolCallbacks.containsKey,
                profileRefusal: stepProfileRefusal,
                gate: (tool, args) => _toolArgGates[tool]!(args),
              ),
            );
            return await _runMatrix(matrix, e);
          } on FormatException catch (ex) {
            return error(ex.message);
          }
        }
        // Every step is validated before any runs (task 02): a malformed step
        // N means nothing was tapped or typed, on every path.
        final finish = previous && requested == 0;
        final preflight = preflightChain(
          p['steps'],
          allowedTools: _chainStepTools,
          isAvailable: _toolCallbacks.containsKey,
          profileRefusal: stepProfileRefusal,
          gate: (tool, args) => _toolArgGates[tool]!(args),
        );
        if (!finish && !preflight.ok) {
          final index = preflight.problemStep;
          if (index != null) {
            final step = (p['steps'] as List)[index - 1];
            final tool = step is Map ? step['tool'] : null;
            if (!_chainStepTools.contains(tool) &&
                _allTools[tool]?.enabled == true) {
              final hint = tool == 'capture_screenshot'
                  ? 'Use execute_action_chain(steps: [...], screenshot: true) for a final image, or call capture_screenshot separately.'
                  : 'Call $tool separately, outside steps.';
              return error(
                'steps[${index - 1}]: $hint Nothing ran.',
                failedStep: index,
              );
            }
          }
          return error(preflight.problem!, failedStep: preflight.problemStep);
        }
        final steps = finish
            ? <ChainStep>[]
            : save == null
            ? preflight.steps
            : [for (final step in preflight.steps) ...splitWait(step)];
        _SessionCall.current?.steps = steps;

        final inApp = [for (final step in steps) ?inAppChainAction(step)];
        final typing = steps.any((s) => s.tool == 'enter_text');
        final export = p['exportAsTest'] == true;
        final candidates = <File, HeadlessFlow>{};
        File? output;
        String? source;
        String? relative;
        if (save != null || export) {
          try {
            if (save != null &&
                (!RegExp(r'^[a-z0-9_-]+$').hasMatch(save) ||
                    !TaskFlow.publicLabel(save))) {
              return error('Use a lower_case flow name.');
            }
            if (((save != null || typing) && steps.length != inApp.length) ||
                steps.any((s) => !recordableStep(s))) {
              final bad = steps.firstWhere(
                (s) => !recordableStep(s) || inAppChainAction(s) == null,
              );
              // Names only: a value may be the private part.
              return error(
                'Nothing ran. Cannot save ${bad.tool}(${bad.arguments.keys.join(', ')}). Use synthetic values, stable in-app steps, simple enter_text and named control keys.',
              );
            }
            final vm = (await _deviceContextForParameters(const {}))?.service;
            final id = vm == null ? null : await _uiIsolateId(vm, null);
            final entry = id == null ? null : await _appEntrypoint(vm!, id);
            if (entry == null) return error('Cannot locate the running app.');
            if (save != null) {
              if (p['scenario'] case final String scenario
                  when !TaskFlow.publicLabel(scenario)) {
                return error('Use a public scenario name.');
              }
              if (!steps.every(TaskFlow.safe)) {
                final bad = steps.firstWhere((s) => !TaskFlow.safe(s));
                return error(
                  'Nothing ran. Cannot save ${bad.tool}(${bad.arguments.keys.join(', ')}). Use public labels and synthetic input (1–3 digits, sample, demo or test).',
                );
              }
              final history = previous ? _taskFlow : TaskFlow();
              final copy = TaskCopy(Directory('${entry.root}/lib'));
              for (final MapEntry(key: name, value: path)
                  in history.plans(save, steps).entries) {
                if (path.where((s) => !copy.allows(s)).firstOrNull
                    case final bad?) {
                  return error(
                    'Nothing ran or saved. ${bad.tool} uses "${copy.refused(bad)}", which is not text from lib/, so it may be account data. Use a key, or a label from lib/.',
                  );
                }
                final file = newProjectFile(
                  entry.root,
                  'flutterpilot/flows/$name.json',
                );
                final json = const JsonEncoder.withIndent('  ').convert({
                  'scenario': ?p['scenario'],
                  'steps': [
                    for (final s in path)
                      {'tool': s.tool, 'arguments': s.arguments},
                  ],
                });
                candidates[file] = HeadlessFlow.parse(
                  Directory(entry.root),
                  file,
                  json,
                );
              }
            } else {
              final name = sanitizeTestName(
                p['testName'] ?? 'action_chain_journey',
              );
              final path =
                  p['testFilePath'] ?? 'integration_test/${name}_test.dart';
              if (name.isEmpty || !path.endsWith('.dart')) {
                return error('Use a test name and a Dart file inside the app.');
              }
              output = newProjectFile(entry.root, path);
              relative = path_pkg.relative(output.path, from: entry.root);
              final recorded = [
                for (final step in steps) ?chainRecordingStep(step),
              ];
              if (recorded.length != steps.length) {
                return error(
                  'Cannot export every step. Use saveFlow or generate_test.',
                );
              }
              final test = writeIntegrationTest(
                name: name,
                mainImport: entry.mainImport,
                steps: recorded,
                path: relative,
              );
              if (test.skipped.isNotEmpty) {
                return error('Cannot export every step.');
              }
              source = test.source;
            }
          } catch (e) {
            return error('Cannot save: ${_brief(e)}');
          }
        }

        Future<String?> writeOutput(
          StringBuffer message, {
          required bool approved,
        }) async {
          if (output == null && candidates.isEmpty) return null;
          if (!approved) {
            return 'Nothing saved. Incomplete chain or SDK did not approve all text fields.';
          }
          if (candidates.isNotEmpty) {
            return _saveTaskFlows(
              candidates,
              message,
              () => _taskDevice?.matches(_activeContext) != false,
              ToolProgress(e),
            );
          }
          try {
            output!.createSync(recursive: true, exclusive: true);
            output.writeAsStringSync('$source\n');
            message.write(
              '\nExported journey to $relative. Not run. Key selectors use find.byKey.',
            );
            return null;
          } on FileSystemException {
            return 'Steps ran, but writing $relative failed. Inspect the file before retrying.';
          }
        }

        if (finish) {
          final message = StringBuffer();
          final refusal = await writeOutput(message, approved: true);
          if (refusal != null) return error('$message\n$refusal'.trim());
          return withVerdict(
            CallToolResult(content: [TextContent(text: message.toString())]),
            actionChainVerdict(passed: true, completedSteps: 0, totalSteps: 0),
          );
        }
        if (inApp.length == steps.length) {
          final res = await _callExtensionRaw(
            'ext.flutterpilot.executeActionChain',
            {
              'actions': json.encode(inApp),
              if (_flow != null) 'failOnError': 'true',
            },
          );
          if (res.isError) {
            return withVerdict(
              res.toCallToolResult(),
              actionChainVerdict(
                passed: false,
                completedSteps: 0,
                totalSteps: steps.length,
                status: 'unavailable',
              ),
            );
          }
          final executed = (res.data?['executedCount'] as num?)?.toInt() ?? 0;
          final total = (res.data?['totalActions'] as num?)?.toInt() ?? 0;
          final failure = res.data?['failure'] as String?;
          // One formatter for both chain paths (this in-app fast path and the
          // tool-at-a-time fallback below): the same words, the same 1-based
          // step numbers, the same "Not run:" line.
          final buffer = StringBuffer(
            failure == null
                ? 'Action chain: $executed/$total steps done.\n'
                : 'Action chain stopped after $executed/$total steps.\n'
                      'Step ${executed + 1} ${steps[executed].tool} failed: '
                      '$failure\n',
          );
          if (failure != null && executed + 1 < steps.length) {
            final notRun = steps
                .skip(executed + 1)
                .map((s) => s.tool)
                .join(', ');
            buffer.write('Not run: $notRun.\n');
          }
          final resSteps = (res.data?['steps'] as List?) ?? const [];
          for (var i = 0; i < resSteps.length; i++) {
            final step = resSteps[i];
            if (step is! Map) continue;
            final index = (step['index'] as num?)?.toInt() ?? i;
            if (index < 0 || index >= steps.length) continue;
            final stepDef = steps[index];
            final status = step['status']?.toString();
            if (Verification.checks.contains(stepDef.tool) &&
                (status == 'ok' ||
                    status == 'assertionFailed' ||
                    status == 'timeout')) {
              _verification?.record(
                stepDef.tool,
                stepDef.arguments,
                status == 'ok' ? 'ok' : (failure ?? status ?? 'failed'),
                isError: status != 'ok',
              );
            }
            final note = step['note'];
            final hasNote = note is String && note.isNotEmpty;
            if (status == 'ok' && (steps.length > 1 || hasNote)) {
              buffer.write(
                'Step ${index + 1} ${stepDef.tool}: '
                '${hasNote ? note : 'ok'}\n',
              );
            }
          }
          // A failed step needs current targets, even if a previous call
          // saw the same ones. Don't refer the caller back to a stale list.
          if (failure != null) _activeContext?.screenMemory.reset();
          buffer.write(_formatActionFeedback('Screen', const {}, res));
          final approved = !typing || res.data?['recordableText'] == true;
          final refused = failure == null
              ? await writeOutput(
                  buffer,
                  approved:
                      approved &&
                      executed == steps.length &&
                      total == steps.length,
                )
              : null;
          if (refused != null) buffer.write('\n$refused');
          return withVerdict(
            CallToolResult(
              isError: failure != null || refused != null,
              content: [TextContent(text: buffer.toString())],
            ),
            actionChainVerdict(
              passed: failure == null && refused == null,
              recordableText: typing ? approved : null,
              completedSteps: executed,
              totalSteps: total,
              failedStep: failure == null ? null : executed + 1,
              failureReason: failure ?? refused,
              failureKind:
                  failure != null && steps[executed].tool == 'assert_widget'
                  ? assertionFailureKind(res.data?['failureKind'])
                  : null,
            ),
          );
        }

        // Mixed chains batch contiguous segments of >= 2 in-app steps into
        // single RPCs instead of paying one round-trip per step.
        final progress = ToolProgress(e, total: steps.length.toDouble());
        final outcomes = <String>[];
        var failed = false;
        int? failedStep;
        String? failureKind;
        var failureScreen = '';
        var completed = 0;
        var index = 0;
        while (index < steps.length) {
          if (progress.cancelled) {
            outcomes.add('Cancelled before running ${steps[index].tool}.');
            failed = true;
            failedStep = index + 1;
            break;
          }

          final segmentInApp = <Map<String, String>>[];
          for (var j = index; j < steps.length; j++) {
            final action = inAppChainAction(steps[j]);
            if (action == null) break;
            segmentInApp.add(action);
          }
          if (segmentInApp.length >= 2) {
            final end = index + segmentInApp.length;
            await progress.advance(
              'Steps ${index + 1}-$end/${steps.length}: in-app batch',
            );
            final res = await _callExtensionRaw(
              'ext.flutterpilot.executeActionChain',
              {'actions': json.encode(segmentInApp)},
            );
            if (res.isError) {
              outcomes.add(res.errorMessage ?? 'Action batch failed.');
              failed = true;
              failedStep = index + 1;
              break;
            }
            final executed = (res.data?['executedCount'] as num?)?.toInt() ?? 0;
            final failure = res.data?['failure'] as String?;
            final resSteps = (res.data?['steps'] as List?) ?? const [];
            final isFinalSegment = end == steps.length && failure == null;
            for (var k = 0; k < executed && k < segmentInApp.length; k++) {
              final s = k < resSteps.length && resSteps[k] is Map
                  ? resSteps[k] as Map
                  : const {};
              final note = s['note']?.toString();
              var outcome = note != null && note.isNotEmpty ? note : 'ok';
              if (isFinalSegment && k == executed - 1) {
                final feedback = _formatActionFeedback(
                  'Chain finished',
                  const {},
                  res,
                );
                if (feedback.isNotEmpty) outcome = '$outcome\n$feedback';
              }
              if (Verification.checks.contains(steps[index + k].tool)) {
                _verification?.record(
                  steps[index + k].tool,
                  steps[index + k].arguments,
                  outcome,
                  isError: false,
                );
              }
              outcomes.add(outcome);
              completed++;
            }
            if (failure != null) {
              final failIdx = index + executed;
              if (failIdx < steps.length &&
                  Verification.checks.contains(steps[failIdx].tool)) {
                _verification?.record(
                  steps[failIdx].tool,
                  steps[failIdx].arguments,
                  failure,
                  isError: true,
                );
              }
              if (failIdx < steps.length &&
                  steps[failIdx].tool == 'assert_widget') {
                failureKind = assertionFailureKind(res.data?['failureKind']);
              }
              outcomes.add(failure);
              _activeContext?.screenMemory.reset();
              failureScreen =
                  '\n${_formatActionFeedback('Screen', const {}, res)}';
              failed = true;
              failedStep = failIdx + 1;
              break;
            }
            index = end;
            continue;
          }

          final step = steps[index];
          await progress.advance(
            'Step ${index + 1}/${steps.length}: ${step.tool}',
          );
          final stepArgs = Map<String, dynamic>.of(step.arguments);
          if (step.tool == 'tap_widget' &&
              index < steps.length - 1 &&
              stepArgs['waitFor'] == null &&
              stepArgs['failureKey'] == null &&
              stepArgs['anyOf'] == null) {
            stepArgs.putIfAbsent('quickSettle', () => true);
          }
          final res = await _toolCallbacks[step.tool]!(stepArgs, e);
          final text = res.content
              .whereType<TextContent>()
              .map((c) => c.text)
              .join('\n');
          failed =
              res.isError == true ||
              (step.tool == 'wait_for' &&
                  res.structuredContent?['met'] != true);
          // A check inside a chain is evidence like one called alone (the
          // chain itself is recorded as the action).
          if (Verification.checks.contains(step.tool)) {
            _verification?.record(
              step.tool,
              step.arguments,
              text,
              isError: failed,
            );
          }
          outcomes.add(text);
          if (failed) {
            if (step.tool == 'assert_widget') {
              failureKind = assertionFailureKind(
                res.structuredContent?['failureKind'],
              );
            }
            failedStep = index + 1;
            break;
          }
          // describeChain only shows the first line of intermediate calls.
          // The agent never saw their tappable lists, so the next response
          // cannot refer to one as "last listed".
          if (index + 1 < steps.length) _activeContext?.screenMemory.reset();
          completed++;
          index++;
        }
        final chainDesc = describeChain(
          [for (final step in steps) step.tool],
          outcomes,
          failed: failed,
        );
        final buffer = StringBuffer(chainDesc)..write(failureScreen);
        final refused = failed
            ? null
            : await writeOutput(
                buffer,
                approved: !typing && completed == steps.length,
              );
        if (refused != null) buffer.write('\n$refused');
        return withVerdict(
          CallToolResult(
            isError: failed || refused != null,
            content: [TextContent(text: buffer.toString())],
          ),
          actionChainVerdict(
            passed: !failed && refused == null,
            completedSteps: completed,
            totalSteps: steps.length,
            failedStep: failedStep,
            failureReason: failed ? outcomes.last : refused,
            failureKind: failureKind,
          ),
        );
      }),
    );
  }
}

/// How many controls one `audit_screen_health` unlabeled finding covers. The
/// auditor groups identical controls as `Role ×N at …` (one list row repeats
/// one widget); a finding without `×N` is a single control.
int _unlabeledControls(String finding) {
  final match = RegExp(r' ×(\d+) ').firstMatch(finding);
  return match == null ? 1 : int.parse(match.group(1)!);
}
