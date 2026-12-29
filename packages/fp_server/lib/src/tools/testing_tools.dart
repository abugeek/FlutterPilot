part of '../../fp_server.dart';

/// Tools for app-specific custom tools and assertions about what is on
/// screen.
mixin _TestingToolsMixin on _FlutterPilotServerBase {
  static const _channelMocksNotInstalled =
      'This app created its binding before FlutterPilot started, so its '
      'plugin calls can\'t be answered or listed. Make '
      'FlutterPilot.initialize() the first line of main(), before '
      'WidgetsFlutterBinding.ensureInitialized(), then hot restart. '
      'Events (event:) work without it.';

  /// The plugin channels the app has a handler on (not Flutter's own).
  static List<String> _listeners(Map<String, dynamic> data) => [
    for (final c in (data['listeners'] as List? ?? const [])) '$c',
  ];

  void _registerTestingTools() {
    _tool(
      'call_custom_tool',
      description:
          'Runs a tool the app registered with '
          'FlutterPilot.registerCustomTool(). Without name, lists them.',
      inputSchema: ToolInputSchema(
        properties: {
          'name': JsonSchema.string(),
          'params': JsonSchema.object(),
        },
      ),
      callback: (p, e) async {
        // Only a missing registration can be resolved by listing names.
        // Never invoke a custom handler a second time on error.
        final result = p['name'] == null
            ? null
            : await _callExtensionRaw('ext.flutterpilot.callCustomTool', p);
        if (result != null && result.errorMessage != 'Tool not found') {
          return result.toCallToolResult();
        }
        final list = await _callExtensionRaw(
          'ext.flutterpilot.listCustomTools',
          {},
        );
        if (list.isError) return (result ?? list).toCallToolResult();
        final tools = list.data?['tools'] as List? ?? const [];
        final names = tools.isEmpty
            ? 'The app registers no custom tools.'
            : 'Custom tools: ${tools.join(', ')}';
        return CallToolResult(
          isError: result != null,
          content: [
            TextContent(
              text: result == null ? names : 'Tool not found. $names',
            ),
          ],
        );
      },
    );

    _tool(
      'mock_platform_channel',
      description:
          'Mocks native platform MethodChannels (method + result/error) '
          'or EventChannels (event). clear:true resets; omit lists.',
      inputSchema: ToolInputSchema(
        properties: {
          'channel': JsonSchema.string(
            description: 'Channel name, e.g. "plus/battery".',
          ),
          'method': JsonSchema.string(
            description: 'Method name, e.g. "getBatteryLevel".',
          ),
          'result': JsonSchema.fromJson({
            'description': 'Result JSON (null for void; {"\$bytes": "<b64>"}).',
          }),
          'error': JsonSchema.string(
            description: 'Fail with PlatformException code.',
          ),
          'errorMessage': JsonSchema.string(description: 'With error.'),
          'event': JsonSchema.fromJson({
            'description': 'Event to deliver on EventChannel: any JSON.',
          }),
          'clear': JsonSchema.boolean(
            description: 'Remove mocks of channel or all.',
          ),
        },
      ),
      callback: (p, e) async {
        final channel = p['channel']?.toString();
        final method = p['method']?.toString();
        final action = p['clear'] == true
            ? 'clear'
            : p.containsKey('event')
            ? 'emit'
            : channel != null
            ? 'mock'
            : 'list';
        if (action != 'list' && action != 'clear' && channel == null) {
          return CallToolResult(
            isError: true,
            content: [TextContent(text: 'Pass the channel name.')],
          );
        }
        if (action == 'mock' &&
            method == null &&
            !p.containsKey('result') &&
            p['error'] == null) {
          return CallToolResult(
            isError: true,
            content: [
              TextContent(
                text:
                    'Pass method and result (or error) to answer calls on '
                    '$channel, or event to deliver one. No argument lists '
                    'the calls the app made.',
              ),
            ],
          );
        }
        // What the app looked like before: a mock set too late is no use.
        final before = action == 'mock'
            ? await _callExtensionRaw('ext.flutterpilot.platformChannel', {})
            : null;
        if (before != null &&
            !before.isError &&
            before.data?['installed'] != true) {
          return CallToolResult(
            isError: true,
            content: [TextContent(text: _channelMocksNotInstalled)],
          );
        }
        final res =
            await _callExtensionRaw('ext.flutterpilot.platformChannel', {
              'action': action,
              'channel': ?channel,
              'method': ?method,
              if (action == 'mock' && p['error'] == null)
                'result': jsonEncode(p['result']),
              if (action == 'emit') 'event': jsonEncode(p['event']),
              if (p['error'] != null) 'errorCode': p['error'].toString(),
              if (p['errorMessage'] != null)
                'errorMessage': p['errorMessage'].toString(),
            });
        if (res.isError) return res.toCallToolResult();
        final data = res.data ?? const {};
        final installed = data['installed'] == true;
        final calls = [
          for (final c in (data['calls'] as List? ?? const []))
            (c as Map).cast<String, Object?>(),
        ];
        final lines = <String>[];
        switch (action) {
          case 'mock':
            final called = calls.any(
              (c) =>
                  c['channel'] == channel &&
                  (method == null || c['method'] == method),
            );
            lines.add(
              'Mocked $channel${method == null ? '' : ' $method'}: '
              '${p['error'] != null ? 'throws PlatformException(${p['error']})' : 'returns ${jsonEncode(p['result'])}'}.'
              '${called ? '' : ' The app has not called it since it started: check the name against the calls it made (no argument).'}',
            );
            await _noteTestStep({
              'type': 'skipped',
              'what': 'mock_platform_channel $channel ${method ?? ''}'.trim(),
            });
          case 'emit':
            lines.add(switch (data['listening']) {
              true => 'Delivered the event to $channel.',
              false =>
                'Nothing in the app listens to $channel yet: the event '
                    'waits for the first listener.'
                    '${_listeners(data).isEmpty ? '' : ' Listened to now: ${_listeners(data).join(', ')}.'}',
              _ =>
                'Sent the event to $channel. Whether the app listens to it '
                    'can\'t be told: FlutterPilot.initialize() is not the '
                    'first line of its main().',
            });
            await _noteTestStep({
              'type': 'skipped',
              'what': 'mock_platform_channel event on $channel',
            });
          case 'clear':
            lines.add('Removed ${data['cleared']} mock(s).');
          default:
            if (!installed) lines.add(_channelMocksNotInstalled);
        }
        if (action == 'list' || action == 'clear') {
          final mocks = data['mocks'] as List? ?? const [];
          lines.add(
            mocks.isEmpty
                ? 'No mocks.'
                : 'Mocks:\n${mocks.map((m) {
                    m as Map;
                    return '- ${m['channel']}${m['method'] == null ? '' : ' ${m['method']}'} → ${m['errorCode'] != null ? 'PlatformException(${m['errorCode']})' : jsonEncode(m['result'])}';
                  }).join('\n')}',
          );
        }
        if (action == 'list' && installed) {
          lines.add(
            calls.isEmpty
                ? 'The app has made no plugin calls since it started.'
                : 'Calls the app made (channel method — outcome):\n'
                      '${calls.map((c) => '- ${c['channel']}${c['method'] == null ? '' : ' ${c['method']}'}'
                          '${(c['times'] as int? ?? 1) > 1 ? ' ×${c['times']}' : ''} — '
                          '${c['outcome'] == 'no plugin' ? 'no plugin on this platform (MissingPluginException)' : c['outcome']}'
                          '${'${c['arguments']}'.isEmpty ? '' : ' ${c['arguments']}'}').join('\n')}',
          );
          if (_listeners(data).isNotEmpty) {
            lines.add(
              'Channels the app listens to (event): '
              '${_listeners(data).join(', ')}',
            );
          }
        }
        return CallToolResult(content: [TextContent(text: lines.join('\n'))]);
      },
    );

    _tool(
      'assert_widget',
      description:
          'Instant screen check. Mismatch returns an error. Use text, key, key+enabled, type+count or asserts.',
      inputSchema: ToolInputSchema(
        properties: {
          'text': JsonSchema.string(
            description:
                'Expected text. With key, check the field value or directly keyed Text.',
          ),
          'exact': JsonSchema.boolean(description: 'Exact text match.'),
          'visibility': JsonSchema.string(
            description: 'present, visible (default), actionable',
          ),
          'key': JsonSchema.string(description: 'Key, selector or label.'),
          'enabled': JsonSchema.boolean(
            description: 'Expect enabled/disabled.',
          ),
          'type': JsonSchema.string(
            description: 'Widget type (e.g. ListTile).',
          ),
          'count': JsonSchema.integer(description: 'Expected count of type.'),
          'asserts': JsonSchema.array(
            items: JsonSchema.object(),
            description: 'Batch of single checks, used alone.',
          ),
        },
      ),
      callback: (p, e) async {
        const nothingToCheck =
            'Say what to check: text, key (optionally with enabled), '
            'or type with count.';

        String? failureKind;
        var diagnosis = '';
        Future<_ExtensionResult> checkCall(
          String extension,
          Map<String, dynamic> args,
        ) async {
          failureKind = null;
          final result = await _callExtensionRaw(extension, {
            ...args,
            'explainFailure': 'true',
          });
          if (result.errorCategory != ErrorCategory.extensionError) {
            return result;
          }
          final details = assertionErrorDetails(result.errorMessage);
          if (details == null) return result;
          failureKind = details.kind;
          if (_flow == null && diagnosis.isEmpty) {
            diagnosis = await _why(args: args, kind: failureKind);
          }
          final note = switch (details.kind) {
            'loading' =>
              ' A progress indicator is visible. Wait for the expected result before editing.',
            'keyboardCovered'
                when !details.message.contains('keyboard covers') =>
              ' The on-screen keyboard covers the target.',
            _ => '',
          };
          return _ExtensionResult.error(
            '${details.message}$note',
            result.errorCategory,
          );
        }

        Future<
          ({_ExtensionResult res, String check, String? expected, int? found})
        >
        evalCheck(Map<String, dynamic> checkParams) async {
          final target = widgetTarget(checkParams);
          final mode = checkParams['visibility']?.toString();
          if (checkParams['text'] != null && target != null) {
            final res =
                await checkCall('ext.flutterpilot.assertWidgetVisible', {
                  'key': target.toString(),
                  'text': checkParams['text'].toString(),
                  'exact': (checkParams['exact'] == true).toString(),
                  'visibility': ?mode,
                });
            return (
              res: res,
              check: 'key',
              expected: target.toString(),
              found: 1,
            );
          }
          if (checkParams['text'] != null) {
            final expected = checkParams['text'].toString();
            final res = await checkCall('ext.flutterpilot.assertTextVisible', {
              'text': expected,
              'visibility': ?mode,
              if (checkParams['exact'] != null)
                'exact': checkParams['exact'].toString(),
              if (checkParams['autoScroll'] == true) 'autoScroll': 'true',
            });
            return (res: res, check: 'text', expected: expected, found: 1);
          } else if (checkParams['type'] != null &&
              checkParams['count'] != null) {
            final expected = '${checkParams['count']} ${checkParams['type']}';
            final res = await checkCall('ext.flutterpilot.assertWidgetCount', {
              'type': checkParams['type'].toString(),
              'count': checkParams['count'].toString(),
            });
            return (
              res: res,
              check: 'count',
              expected: expected,
              found: (res.data?['count'] as num?)?.toInt(),
            );
          } else if (target != null && checkParams['enabled'] != null) {
            final enabled = checkParams['enabled'] == true;
            final expected = target.toString();
            final res = await checkCall(
              enabled
                  ? 'ext.flutterpilot.assertWidgetEnabled'
                  : 'ext.flutterpilot.assertWidgetDisabled',
              {'key': expected},
            );
            return (
              res: res,
              check: enabled ? 'enabled' : 'disabled',
              expected: expected,
              found: 1,
            );
          } else if (target != null) {
            final expected = target.toString();
            final res =
                await checkCall('ext.flutterpilot.assertWidgetVisible', {
                  'key': expected,
                  'visibility': ?mode,
                  if (checkParams['autoScroll'] == true) 'autoScroll': 'true',
                });
            return (res: res, check: 'key', expected: expected, found: 1);
          }
          return (
            res: _ExtensionResult.error(
              nothingToCheck,
              ErrorCategory.validation,
            ),
            check: 'none',
            expected: null,
            found: null,
          );
        }

        if (p['asserts'] is List && (p['asserts'] as List).isNotEmpty) {
          final batch = (p['asserts'] as List).whereType<Map>().toList();
          final results = <Map<String, dynamic>>[];
          final outBuffer = StringBuffer();
          var allPassed = true;
          var passedCount = 0;

          for (var i = 0; i < batch.length; i++) {
            final item = Map<String, dynamic>.from(batch[i]);
            final eval = await evalCheck(item);
            final ok = !eval.res.isError;
            if (ok) {
              passedCount++;
              outBuffer.writeln(
                '✓ [${i + 1}/${batch.length}] Passed: ${eval.expected ?? eval.check}',
              );
            } else {
              allPassed = false;
              outBuffer.writeln(
                '✗ [${i + 1}/${batch.length}] Failed: ${eval.res.errorMessage ?? 'assertion failed'}',
              );
            }
            results.add({
              'index': i,
              'passed': ok,
              'check': eval.check,
              if (eval.expected != null) 'expected': eval.expected,
              if (!ok) 'reason': eval.res.errorMessage,
              if (!ok && eval.check != 'none') 'failureKind': ?failureKind,
            });
          }

          return withVerdict(
            CallToolResult(
              isError: !allPassed,
              content: [
                TextContent(text: '${outBuffer.toString().trim()}$diagnosis'),
              ],
            ),
            assertWidgetVerdict(
              check: 'batch',
              passed: allPassed,
              total: batch.length,
              passedCount: passedCount,
              results: results,
            ),
          );
        }

        final eval = await evalCheck(p);
        if (eval.check == 'none') {
          return withVerdict(
            CallToolResult(
              isError: true,
              content: [TextContent(text: nothingToCheck)],
            ),
            assertWidgetVerdict(
              check: 'none',
              passed: false,
              reason: nothingToCheck,
            ),
          );
        }
        return withVerdict(
          diagnosis.isEmpty
              ? eval.res.toCallToolResult()
              : _ExtensionResult.error(
                  '${eval.res.errorMessage}$diagnosis',
                  eval.res.errorCategory,
                ).toCallToolResult(),
          assertWidgetVerdict(
            check: eval.check,
            expected: eval.expected,
            passed: !eval.res.isError,
            failureKind: failureKind,
            found: eval.res.isError ? null : eval.found,
            reason: eval.res.isError ? eval.res.errorMessage : null,
          ),
        );
      },
    );
  }
}
