part of '../../fp_server.dart';

/// Tools for capturing screenshots, comparing baselines, and inspecting
/// the widget tree, widget properties, and semantics tree.
mixin _ScreenshotToolsMixin on _FlutterPilotServerBase {
  final _baselinePixels = BaselinePixels();

  /// The scale a baseline and the frame compared against it are captured at
  /// when the call names none. Saving at full resolution and then comparing
  /// against a downscaled frame resamples the baseline and reports a few
  /// percent of false difference on every comparison, so the two must agree.
  static const double _defaultScreenshotScale = 0.5;

  static Map<String, dynamic> _collapseWidgetTreeNode(
    Map<String, dynamic> node, {
    int threshold = 4,
  }) {
    final result = Map<String, dynamic>.from(node);
    final children = result['children'];
    if (children is List && children.isNotEmpty) {
      final collapsedChildren = <dynamic>[];
      var i = 0;
      while (i < children.length) {
        final current = children[i];
        final currentType = current is Map
            ? (current['type'] ?? current['widget'])
            : null;
        var j = i + 1;
        while (j < children.length &&
            children[j] is Map &&
            (children[j]['type'] ?? children[j]['widget']) == currentType) {
          j++;
        }
        final streak = j - i;
        if (streak > threshold && currentType != null) {
          final first = current is Map
              ? _collapseWidgetTreeNode(
                  Map<String, dynamic>.from(current),
                  threshold: threshold,
                )
              : current;
          final second = children[i + 1] is Map
              ? _collapseWidgetTreeNode(
                  Map<String, dynamic>.from(children[i + 1] as Map),
                  threshold: threshold,
                )
              : children[i + 1];
          final last = children[j - 1] is Map
              ? _collapseWidgetTreeNode(
                  Map<String, dynamic>.from(children[j - 1] as Map),
                  threshold: threshold,
                )
              : children[j - 1];
          final collapsedCount = streak - 3;
          collapsedChildren.add(first);
          collapsedChildren.add(second);
          collapsedChildren.add({
            'type': currentType,
            'collapsed': true,
            'collapsedCount': collapsedCount,
            'note':
                '$collapsedCount more $currentType widgets omitted; pass collapse:false to show all',
          });
          collapsedChildren.add(last);
          i = j;
        } else {
          final processed = current is Map
              ? _collapseWidgetTreeNode(
                  Map<String, dynamic>.from(current),
                  threshold: threshold,
                )
              : current;
          collapsedChildren.add(processed);
          i++;
        }
      }
      result['children'] = collapsedChildren;
    }
    return result;
  }

  static Map<String, dynamic>? _filterWidgetTreeNode(
    Map<String, dynamic> node,
    String query,
  ) {
    final q = query.toLowerCase();
    final type = (node['type'] ?? node['widget'] ?? '')
        .toString()
        .toLowerCase();
    final key = (node['key'] ?? '').toString().toLowerCase();
    final text = (node['text'] ?? '').toString().toLowerCase();
    final selector = (node['selector'] ?? '').toString().toLowerCase();
    final isMatch =
        type.contains(q) ||
        key.contains(q) ||
        text.contains(q) ||
        selector.contains(q);

    final rawChildren = node['children'];
    final filteredChildren = <dynamic>[];
    if (rawChildren is List) {
      for (final child in rawChildren) {
        if (child is Map) {
          final filteredChild = _filterWidgetTreeNode(
            Map<String, dynamic>.from(child),
            q,
          );
          if (filteredChild != null) {
            filteredChildren.add(filteredChild);
          }
        }
      }
    }

    if (isMatch || filteredChildren.isNotEmpty) {
      final copy = Map<String, dynamic>.from(node);
      if (rawChildren is List) {
        copy['children'] = filteredChildren;
      }
      return copy;
    }
    return null;
  }

  CallToolResult _invalidScreenshot() => CallToolResult(
    content: [
      TextContent(text: 'Failed to decode screenshot images for comparison'),
    ],
    isError: true,
  );

  String _baselineKey(String name) =>
      '${_fleetManager.activeDeviceId ?? 'default'}::$name';

  Future<CallToolResult> _saveBaseline(Map<String, dynamic> p) async {
    final name = p['name']?.toString();
    if (name == null || name.isEmpty) {
      return CallToolResult(
        content: [TextContent(text: 'name is required')],
        isError: true,
      );
    }
    final scale = ((p['scale'] as num?)?.toDouble() ?? _defaultScreenshotScale)
        .clamp(0.2, 1.0);
    final res = await _callExtensionRaw('ext.flutterpilot.captureScreenshot', {
      if (scale < 1.0) 'scale': scale.toString(),
    });
    if (res.isError) return res.toCallToolResult();
    final base64Str = res.data?['data'] as String?;
    if (base64Str == null) {
      return CallToolResult(
        content: [TextContent(text: 'Screenshot returned no data')],
        isError: true,
      );
    }
    Uint8List decoded;
    try {
      decoded = base64Decode(base64Str);
      final cropKey = p['key']?.toString();
      if (cropKey != null && cropKey.isNotEmpty) {
        final info = await _callExtensionRaw('ext.flutterpilot.inspectWidget', {
          'key': cropKey,
        });
        final b = info.data?['widget']?['bounds'] as Map?;
        if (b != null) {
          final decodedImg = img.decodeImage(decoded);
          if (decodedImg != null) {
            final x = (((b['x'] as num).toDouble()) * scale).round().clamp(
              0,
              decodedImg.width,
            );
            final y = (((b['y'] as num).toDouble()) * scale).round().clamp(
              0,
              decodedImg.height,
            );
            final w = (((b['w'] as num).toDouble()) * scale).round().clamp(
              1,
              decodedImg.width - x,
            );
            final h = (((b['h'] as num).toDouble()) * scale).round().clamp(
              1,
              decodedImg.height - y,
            );
            final cropped = img.copyCrop(
              decodedImg,
              x: x,
              y: y,
              width: w,
              height: h,
            );
            decoded = Uint8List.fromList(img.encodePng(cropped));
          }
        }
      }
    } on FormatException {
      return CallToolResult(
        content: [TextContent(text: 'Invalid base64 screenshot data')],
        isError: true,
      );
    }
    if (decoded.length > _Constants.maxScreenshotBaselineBytes) {
      return CallToolResult(
        content: [
          TextContent(
            text:
                'Screenshot baseline is too large (${decoded.length} bytes). '
                'Maximum is ${_Constants.maxScreenshotBaselineBytes} bytes.',
          ),
        ],
        isError: true,
      );
    }
    final baselineKey = _baselineKey(name);
    _baselinePixels.reset();
    final previous = _screenshotBaselines.remove(baselineKey);
    _screenshotBaselineBytes -= previous?.length ?? 0;
    // Evict oldest baselines until both count and total byte budgets fit.
    while (_screenshotBaselines.length >= _Constants.maxScreenshotBaselines ||
        _screenshotBaselineBytes + decoded.length >
            _Constants.maxScreenshotBaselineBytes) {
      final firstKey = _screenshotBaselines.keys.firstOrNull;
      if (firstKey == null) break;
      final removed = _screenshotBaselines.remove(firstKey);
      _screenshotBaselineBytes -= removed?.length ?? 0;
    }
    final frame = ScreenshotFrame(decoded);
    _screenshotBaselines[baselineKey] = frame;
    _activeContext?.previousScreenshot = frame;
    _screenshotBaselineBytes += decoded.length;
    return CallToolResult(
      content: [
        TextContent(
          text:
              'Baseline "$name" saved for device "${_fleetManager.activeDeviceId ?? 'default'}" '
              '(${_screenshotBaselines[baselineKey]!.length} bytes). '
              'Compare against it later with compare_screenshot(name).',
        ),
      ],
    );
  }

  /// get_app_summary: from the SDK's snapshot, or without the SDK from the
  /// inspector.
  Future<CallToolResult> _appSummary({String? query}) async {
    final queryStr = query?.toLowerCase();
    final res = await _callExtensionRaw('ext.flutterpilot.getAppSnapshot', {});
    if (res.isError) {
      // A second request to the same silent isolate only delays its stack.
      if (res.errorCategory == ErrorCategory.timeout) {
        return res.toCallToolResult();
      }
      // No SDK in the app (zero-code mode): summary from the inspector.
      final basic = await _callExtensionRaw('ext.flutterpilot.getSummary', {});
      if (basic.isError || basic.data?['sdkMode'] != 'zero-code') {
        return withVerdict(
          res.toCallToolResult(),
          appSummaryVerdict(connected: false),
        );
      }
      final profile = _activeContext?.buildMode == BuildMode.profile;
      final stale = await _staleCodeNote();
      final deviceState = await _phoneState();
      final device = deviceState?.problem;
      // Zero-code keeps its own error records; split them the same way.
      final zeroCodeErrors = errorsByReload(
        ((basic.data?['errors'] as List?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .toList(),
        _activeContext?.lastReload,
      );
      return withVerdict(
        CallToolResult(
          content: [
            TextContent(
              text:
                  '${stale == null ? '' : '• Code: $stale\n'}'
                  '${device == null ? '' : '• Device: $device. ${deviceState!.fix}\n'}'
                  '${zeroCodeSummary(basic.data!, lastReload: _activeContext?.lastReload, query: query)}'
                  '${profile ? '\n• Build: profile. Release-like timings; no hot reload, widget inspector or debug overlays.' : ''}',
            ),
          ],
        ),
        appSummaryVerdict(
          connected: true,
          device: _fleetManager.activeDeviceId,
          platform: _activeContext?.operatingSystem,
          errorCount: zeroCodeErrors.since.length,
          buildMode: _activeContext?.buildMode?.name,
        ),
      );
    }
    final data = res.data ?? {};
    final route = data['route']?['current'] ?? '/';
    final depth = data['route']?['stackDepth'] ?? 1;
    final elements = (data['interactiveElements'] as List?) ?? [];
    final errors = (data['recentErrors'] as List?) ?? [];
    final logs = (data['recentLogs'] as List?) ?? [];
    final perf = data['performance'] ?? {};
    final jankPct = (perf['jankPercentage'] as num?)?.toDouble() ?? 0.0;
    final avgMs = (perf['avgFrameDurationMs'] as num?)?.toDouble();
    final diagnosis = perf['diagnosis']?.toString();
    final focused = data['focusedElement'];
    final vp = data['viewport'] ?? {};

    final summary = StringBuffer();
    final protocol = _activeContext?.sdkProtocol;
    if (protocol != null) {
      if (protocolNote(protocol) case final note?) {
        summary.writeln('• Versions: $note');
      }
    }
    final stale = await _staleCodeNote(
      respondingIsolate: _activeContext?.cachedMainIsolateId,
    );
    if (stale != null) {
      summary.writeln('• Code: $stale');
    }
    if (await _phoneState() case final state? when state.problem != null) {
      summary.writeln('• Device: ${state.problem}. ${state.fix}');
    }
    if (_connectionNote case final note?) {
      _connectionNote = null;
      summary.writeln('• Connection: $note');
    }
    if (data['starting'] case final String why) {
      summary.writeln('• Starting: $why');
    }
    summary.writeln('• Route: $route (Depth: $depth)');
    summary.writeln(
      '• Viewport: ${vp['width']}x${vp['height']} (dpr: ${vp['devicePixelRatio']})',
    );
    final keyboard = data['keyboard'];
    if (_keyboardNote(keyboard) case final note?) summary.writeln('• $note');
    final profile = _activeContext?.buildMode == BuildMode.profile;
    if (profile) {
      summary.writeln(
        '• Build: profile. Release-like timings for profile_action and '
        'profile_frame_budget; no hot reload or source locations (a '
        'debug build has them).',
      );
    }
    final lifecycle = data['lifecycle'];
    final os = _activeContext?.operatingSystem;
    // On a desktop, 'inactive' is a visible, unfocused window: nothing to
    // report. On a phone it means something covers the app.
    if (lifecycle == 'inactive' && (os == 'ios' || os == 'android')) {
      summary.writeln(
        '• App inactive: something of the OS covers it (a system alert '
        'such as a permission request, the app switcher, Control '
        'Center); the tappable elements below may be hidden.'
        '${_allTools['native_describe_screen']?.enabled == true ? ' native_describe_screen shows what is on top.' : ''}',
      );
      if (await _permissionDialogHint() case final hint?) {
        summary.writeln(hint);
      }
    } else if (lifecycle != null &&
        lifecycle != 'resumed' &&
        lifecycle != 'inactive') {
      summary.writeln(
        '• App window: $lifecycle (not visible). FlutterPilot keeps it '
        'rendering for inspection; frame timings are not profiled.',
      );
    }
    final focusedType = focused?['type']?.toString() ?? '';
    if (focused != null && !focusedType.startsWith('_')) {
      summary.writeln(
        '• Focused: $focusedType${focused['key'] != null ? ' [${focused['key']}]' : ''}',
      );
    }
    // FPS is meaningless for an idle Flutter app; only report real jank,
    // and not from a handful of startup frames.
    final jankSamples = (perf['jankSampleCount'] as num?)?.toInt() ?? 0;
    // Not in a debug build: it runs several times slower than release,
    // so most frames are "over budget" there and the line would read as
    // a problem on every call. profile_frame_budget still answers.
    if (profile && jankPct >= 5.0 && jankSamples >= 30) {
      summary.writeln(
        '• ⚠️ Jank: ${jankPct.toStringAsFixed(1)}% of recent frames over budget'
        '${avgMs != null ? ' (avg ${avgMs.toStringAsFixed(1)}ms)' : ''}. '
        '${diagnosis ?? ''} Call profile_frame_budget for details.',
      );
    }
    // The reload's fix may already have landed: an error from before it is not
    // an uncaught exception of the code now running (field test #334). Same
    // rule as get_errors, marked the same way.
    final errorSplit = errorsByReload(
      errors.whereType<Map<String, dynamic>>().toList(),
      _activeContext?.lastReload,
      cursor: _activeContext?.reloadCursor,
    );
    summary.writeln(
      '• Uncaught Errors (${errorSplit.since.length}): ${errorSplit.since.isEmpty ? "None" : errorSplit.since.map((err) => err['exception']).join("; ")}',
    );
    if (errorSplit.before.isNotEmpty) {
      summary.writeln(
        '• ${beforeReloadNote(errorSplit.before.length)}: '
        '${errorSplit.before.map((err) => err['exception']).join("; ")}. '
        'get_errors(report: true) has the crash report when one was built.',
      );
    }
    final health = data['health'];
    if (health is Map) {
      final isHealthy = health['isHealthy'] == true;
      final overflowsList = (health['overflows'] as List?) ?? const [];
      final clippedList = (health['clippedElements'] as List?) ?? const [];
      final overflows =
          (health['overflowCount'] as num?)?.toInt() ?? overflowsList.length;
      final a11y = (health['accessibilityIssueCount'] as num?)?.toInt() ?? 0;
      if (isHealthy && overflowsList.isEmpty && clippedList.isEmpty) {
        summary.writeln(
          '• Health: ✓ Clean (no overflows or small tap targets)',
        );
      } else {
        if (overflowsList.isNotEmpty) {
          for (final ov in overflowsList) {
            if (ov is Map) {
              final type = ov['type'] ?? 'Widget';
              final px = ov['pixels'] != null ? ' by ${ov['pixels']}px' : '';
              final side = ov['side'] ?? 'edge';
              final src = ov['source'] != null ? ' [${ov['source']}]' : '';
              summary.writeln(
                '• ⚠️ Layout Overflow: $type overflowed$px on the $side$src',
              );
            }
          }
        } else if (overflows > 0) {
          summary.writeln(
            '• ⚠️ Layout Overflow: $overflows layout overflow(s)',
          );
        }
        if (clippedList.isNotEmpty) {
          for (final cl in clippedList.take(3)) {
            if (cl is Map) {
              final target = cl['target'] ?? cl['type'] ?? 'Element';
              final issue = cl['issue'] ?? 'partially clipped by screen edge';
              final src = cl['source'] != null ? ' [${cl['source']}]' : '';
              summary.writeln('• ⚠️ Clipped Action: "$target" $issue$src');
            }
          }
        }
        if (a11y > 0) {
          summary.writeln('• Health: ⚠️ $a11y small tap target(s)');
        }
      }
    }
    final filteredElements = queryStr != null && queryStr.isNotEmpty
        ? elements.where((el) {
            if (el is! Map) return false;
            final label = el['text']?.toString().toLowerCase() ?? '';
            final key = (el['key'] ?? el['identifier'] ?? '')
                .toString()
                .toLowerCase();
            final type = el['type']?.toString().toLowerCase() ?? '';
            return label.contains(queryStr) ||
                key.contains(queryStr) ||
                type.contains(queryStr);
          }).toList()
        : elements;
    final filteredLogs = queryStr != null && queryStr.isNotEmpty
        ? logs.where((l) {
            if (l is! Map) return false;
            final msg = l['message']?.toString().toLowerCase() ?? '';
            final lvl = l['level']?.toString().toLowerCase() ?? '';
            return msg.contains(queryStr) || lvl.contains(queryStr);
          }).toList()
        : logs;

    summary.writeln(
      '• Tappable Elements (${filteredElements.length}${query != null ? ' matching "$query"' : ''}):',
    );
    final displayed = collapseRepeatedElements(
      filteredElements.take(15).toList(),
      threshold: 3,
    );
    for (final el in displayed) {
      if (el is Map && el['collapsed'] == true) {
        summary.writeln(
          '  - ... (${el['collapsedCount']} more [${el['type']}] items) ...',
        );
        continue;
      }
      final label = el['text']?.toString() ?? '';
      final key = (el['key'] ?? el['identifier'] ?? '').toString();
      final type = el['type']?.toString() ?? 'Widget';
      final bounds = el['bounds'] != null
          ? ' (${(el['bounds']['x'] as num).round()}, ${(el['bounds']['y'] as num).round()})'
          : '';
      final keyInfo = key.isNotEmpty && key != label ? ' [key: $key]' : '';
      final error = el['fieldError'] == null
          ? ''
          : ' ⚠ error: ${el['fieldError']}';
      summary.writeln(
        '  - [$type] "${label.isNotEmpty ? label : key}"$bounds$keyInfo'
        '$error',
      );
    }
    final elementNote = truncationNote(
      shown: filteredElements.length > 15 ? 15 : filteredElements.length,
      total: filteredElements.length,
      what: 'tappable elements (first kept)',
      how: 'get_interactive_elements lists them all.',
    );
    if (elementNote != null) summary.writeln('  $elementNote');
    if (filteredLogs.isNotEmpty) {
      summary.writeln(
        '• Recent Console Logs (${filteredLogs.length}${query != null ? ' matching "$query"' : ''}):',
      );
      for (final log in filteredLogs.take(5)) {
        summary.writeln('  [${log['level'] ?? 'info'}] ${log['message']}');
      }
      final logNote = truncationNote(
        shown: filteredLogs.length > 5 ? 5 : filteredLogs.length,
        total: filteredLogs.length,
        what: 'recent console logs (newest kept)',
        how:
            'get_debug_logs(level, query, sinceSeconds, logger, limit) has '
            'the rest.',
      );
      if (logNote != null) summary.writeln('  $logNote');
    }

    return withVerdict(
      CallToolResult(content: [TextContent(text: summary.toString().trim())]),
      appSummaryVerdict(
        connected: true,
        device: _fleetManager.activeDeviceId,
        platform: _activeContext?.operatingSystem,
        route: route.toString(),
        errorCount: errorSplit.since.length,
        buildMode: _activeContext?.buildMode?.name,
        keyboard: keyboard is Map<String, dynamic> ? keyboard : null,
      ),
    );
  }

  void _registerScreenshotTools() {
    _tool(
      'capture_screenshot',
      description: 'Capture screen/widget. labeled adds Set-of-Mark.',
      inputSchema: ToolInputSchema(
        properties: {
          'waitForChangeMs': JsonSchema.integer(
            description: 'Wait for changed pixels vs last full PNG (0–10000).',
          ),
          'key': JsonSchema.string(description: 'Crop to this widget.'),
          'format': JsonSchema.string(
            enumValues: ['png', 'jpeg', 'webp'],
            description: 'Default png.',
          ),
          'scale': JsonSchema.number(description: '0.2–1.0 (default 0.5).'),
          'labeled': JsonSchema.boolean(
            description: 'Number interactive elements.',
          ),
          'quality': JsonSchema.integer(
            description: 'JPEG 10-100 (default 80).',
          ),
        },
      ),
      callback: (p, e) async {
        final scale =
            ((p['scale'] as num?)?.toDouble() ?? _defaultScreenshotScale).clamp(
              0.2,
              1.0,
            );
        final format = p['format']?.toString().toLowerCase() ?? 'png';
        final quality = (p['quality'] as num?)?.toInt().clamp(10, 100) ?? 80;
        final labeled = p['labeled'] == true;

        final wait = p['waitForChangeMs'] as int?;
        final plain = !labeled && p['key'] == null && format == 'png';
        final context = _activeContext;
        final generation = context?.connectionGeneration;
        final previous = context?.previousScreenshot;
        CallToolResult error(String text) =>
            CallToolResult(isError: true, content: [TextContent(text: text)]);
        if (wait != null &&
            (wait < 0 ||
                wait > 10000 ||
                !plain ||
                previous?.fullScreenScale != scale)) {
          return error(
            'waitForChangeMs needs 0–10000 ms and two full, unlabeled PNGs at the same scale. Call capture_screenshot(scale: $scale) first.',
          );
        }

        final timer = Stopwatch()..start();
        var samples = 0;
        late _ExtensionResult res;
        late String rawBase64;
        late Uint8List rawBytes;
        bool changedContext() =>
            !identical(context, _activeContext) ||
            generation != context?.connectionGeneration ||
            (wait != null && !identical(previous, context?.previousScreenshot));
        while (true) {
          if (e.signal.aborted) return error('Screenshot cancelled.');
          if (wait != null) {
            if (changedContext()) {
              return error(
                'Screenshot baseline changed during wait. Capture again.',
              );
            }
            // Always sample once, but don't start another expensive capture
            // after the deadline. An in-flight capture can finish later.
            if (samples > 0 && timer.elapsedMilliseconds >= wait) {
              return CallToolResult(
                isError: wait > 0,
                content: [
                  TextContent(
                    text:
                        '${wait > 0 ? "Timed out. " : ""}No pixel change sampled at $scale× (samples: $samples, ${timer.elapsedMilliseconds} ms).',
                  ),
                ],
              );
            }
          }
          res = await _callExtensionRaw('ext.flutterpilot.captureScreenshot', {
            if (scale < 1.0) 'scale': scale.toString(),
            if (labeled) 'labeled': 'true',
          });
          if (res.isError) return res.toCallToolResult();
          final data = res.data?['data'];
          if (data is! String || data.isEmpty) {
            return error('Screenshot returned no image data');
          }
          if (e.signal.aborted) return error('Screenshot cancelled.');
          if ((wait != null || context != null) && changedContext()) {
            return error(
              'Screenshot baseline changed during capture. Capture again.',
            );
          }
          rawBase64 = data;
          try {
            rawBytes = base64Decode(data);
          } on FormatException {
            return _invalidScreenshot();
          }
          final frame = ScreenshotFrame(
            rawBytes,
            fullScreenScale: plain ? scale : null,
          );
          samples++;
          final same = wait == null ? false : previous!.samePixels(frame);
          if (same == null) return _invalidScreenshot();
          if (!same) {
            _activeContext?.previousScreenshot = frame;
            break;
          }
          final left = wait - timer.elapsedMilliseconds;
          if (left > 0) {
            await Future<void>.delayed(Duration(milliseconds: min(left, 200)));
          }
        }

        String finalBase64 = rawBase64;
        String mimeType = 'image/png';

        final cropKey = p['key']?.toString();
        if (cropKey != null && cropKey.isNotEmpty) {
          final info = await _callExtensionRaw(
            'ext.flutterpilot.inspectWidget',
            {'key': cropKey},
          );
          final b = info.data?['widget']?['bounds'] as Map?;
          if (b != null) {
            try {
              final decoded = img.decodeImage(rawBytes);
              if (decoded != null) {
                final x = (((b['x'] as num).toDouble()) * scale).round().clamp(
                  0,
                  decoded.width,
                );
                final y = (((b['y'] as num).toDouble()) * scale).round().clamp(
                  0,
                  decoded.height,
                );
                final w = (((b['w'] as num).toDouble()) * scale).round().clamp(
                  1,
                  decoded.width - x,
                );
                final h = (((b['h'] as num).toDouble()) * scale).round().clamp(
                  1,
                  decoded.height - y,
                );
                final cropped = img.copyCrop(
                  decoded,
                  x: x,
                  y: y,
                  width: w,
                  height: h,
                );
                final bytes = format == 'jpeg'
                    ? img.encodeJpg(cropped, quality: quality)
                    : img.encodePng(cropped);
                finalBase64 = base64Encode(bytes);
                mimeType = format == 'jpeg' ? 'image/jpeg' : 'image/png';
              }
            } catch (_) {}
          }
        } else if (format == 'jpeg') {
          try {
            final decoded = img.decodeImage(rawBytes);
            if (decoded != null) {
              final compressed = img.encodeJpg(decoded, quality: quality);
              finalBase64 = base64Encode(compressed);
              mimeType = 'image/jpeg';
            }
          } catch (_) {
            // Fallback to original
          }
        }

        final marks = (res.data?['marks'] as List?) ?? const [];
        final marksListStr = marks
            .map((m) {
              final markId = m['mark'];
              final type = m['type'];
              final key = m['key'];
              final text = m['text'];
              final label = key ?? text ?? type;
              return '[$markId] $type "$label"${key != null ? ' (key: "$key")' : ''}';
            })
            .join('\n');
        final marksText = marks.isEmpty
            ? ''
            : '\n\nSet-of-Mark (SoM) Elements (${marks.length}):\n$marksListStr\n\nInteract with: tap_widget(mark: <number>) or enter_text(mark: <number>, text: "...")';

        return CallToolResult(
          content: [
            ImageContent(data: finalBase64, mimeType: mimeType),
            TextContent(
              text: wait == null
                  ? 'Screenshot captured ($mimeType, scale: ${scale}x).$marksText'
                  : 'Pixels or dimensions changed at $scale× (samples: $samples, ${timer.elapsedMilliseconds} ms).',
            ),
          ],
        );
      },
    );

    _tool(
      'compare_screenshot',
      description:
          'Visual diff with changed bounds against a baseline or previous frame.',
      inputSchema: ToolInputSchema(
        properties: {
          'name': JsonSchema.string(description: 'Baseline name.'),
          'key': JsonSchema.string(description: 'Crop to widget.'),
          'comparePrevious': JsonSchema.boolean(
            description:
                'Compare to the previous frame. The first call without one only captures a baseline.',
          ),
          'save': JsonSchema.boolean(
            description: 'Save current screen as baseline.',
          ),
          'threshold': JsonSchema.number(
            description: 'Allowed diff % before failing (default 1.0).',
          ),
          'scale': JsonSchema.number(description: '0.2–1.0 (default 0.5).'),
          'ignoreStatusBar': JsonSchema.boolean(
            description: 'Ignore status bar.',
          ),
          'ignoreKeys': JsonSchema.array(
            items: JsonSchema.string(),
            description: 'Widget keys to mask out during diffing.',
          ),
        },
      ),
      callback: (p, e) async {
        final comparePrevious = p['comparePrevious'] == true;
        final name = p['name']?.toString();
        if (p['save'] == true) {
          if (name == null || name.isEmpty) {
            return CallToolResult(
              content: [
                TextContent(text: 'name is required to save a baseline'),
              ],
              isError: true,
            );
          }
          return _saveBaseline(p);
        }
        String? baselineKey;
        ScreenshotFrame? namedBaseline;
        if (!comparePrevious) {
          if (name == null || name.isEmpty) {
            return CallToolResult(
              content: [
                TextContent(
                  text: 'name is required unless comparePrevious: true',
                ),
              ],
              isError: true,
            );
          }
          baselineKey = _baselineKey(name);
          namedBaseline = _screenshotBaselines[baselineKey];
          if (namedBaseline == null) {
            return CallToolResult(
              content: [
                TextContent(
                  text:
                      'No baseline named "$name". '
                      'Save one first with compare_screenshot(name: "$name", save: true).',
                ),
              ],
              isError: true,
            );
          }
        }

        final scale =
            ((p['scale'] as num?)?.toDouble() ?? _defaultScreenshotScale).clamp(
              0.2,
              1.0,
            );
        final res = await _callExtensionRaw(
          'ext.flutterpilot.captureScreenshot',
          {if (scale < 1.0) 'scale': scale.toString()},
        );
        if (res.isError) return res.toCallToolResult();
        final base64Str = res.data?['data'] as String?;
        if (base64Str == null) {
          return CallToolResult(
            content: [TextContent(text: 'Screenshot returned no data')],
            isError: true,
          );
        }
        final Uint8List currentBytes;
        try {
          currentBytes = base64Decode(base64Str);
        } on FormatException {
          return CallToolResult(
            content: [TextContent(text: 'Invalid base64 screenshot data')],
            isError: true,
          );
        }
        final threshold = ((p['threshold'] as num?)?.toDouble() ?? 1.0).clamp(
          0.0,
          100.0,
        );

        final current = ScreenshotFrame(currentBytes);
        final context = _activeContext;
        final previous = context?.previousScreenshot;
        if (comparePrevious && previous == null) {
          if (current.decode() == null) return _invalidScreenshot();
          context?.previousScreenshot = current;
          return CallToolResult(
            content: [
              TextContent(
                text:
                    'Visual comparison skipped. Initial baseline captured. '
                    'Call compare_screenshot(comparePrevious: true) again to compare.',
              ),
            ],
            structuredContent: {'baselineCaptured': true},
          );
        }
        final baseline = namedBaseline ?? previous!;
        final cropKey = p['key']?.toString();
        final ignoreStatusBar = p['ignoreStatusBar'] == true;
        final rawKeys = p['ignoreKeys'];
        final ignoreKeys = rawKeys is List
            ? rawKeys.map((k) => k.toString()).toList()
            : const <String>[];
        final maskedBoxes = <ScreenshotMask>[];
        final masks = await Future.wait([
          for (final k in ignoreKeys)
            _callExtensionRaw('ext.flutterpilot.inspectWidget', {'key': k}),
        ]);
        for (final (i, info) in masks.indexed) {
          final k = ignoreKeys[i];
          final b = info.data?['widget']?['bounds'] as Map?;
          if (b != null) {
            final x = (b['x'] as num).toDouble() * scale;
            final y = (b['y'] as num).toDouble() * scale;
            final w = (b['w'] as num).toDouble() * scale;
            final h = (b['h'] as num).toDouble() * scale;
            maskedBoxes.add((
              left: x,
              top: y,
              right: x + w,
              bottom: y + h,
              key: k,
            ));
          }
        }

        final ScreenshotDiff diff;
        if ((cropKey == null || cropKey.isEmpty) && baseline.matches(current)) {
          diff = const ScreenshotDiff();
          context?.previousScreenshot = baseline;
        } else {
          // A parallel save could have replaced or evicted this frame while
          // the capture or mask lookup ran. Only retain a live baseline.
          final cacheable =
              baselineKey != null &&
              cropKey == null &&
              identical(_screenshotBaselines[baselineKey], baseline);
          var baselineImg = cacheable
              ? _baselinePixels.read(
                  baseline,
                  availableBytes:
                      _Constants.maxScreenshotBaselineBytes -
                      _screenshotBaselineBytes,
                )
              : baseline.decode();
          var currentImg = current.decode();
          if (baselineImg == null || currentImg == null) {
            return _invalidScreenshot();
          }
          if (cropKey != null && cropKey.isNotEmpty) {
            final info = await _callExtensionRaw(
              'ext.flutterpilot.inspectWidget',
              {'key': cropKey},
            );
            final b = info.data?['widget']?['bounds'] as Map?;
            if (b != null) {
              final x = (((b['x'] as num).toDouble()) * scale).round().clamp(
                0,
                currentImg.width,
              );
              final y = (((b['y'] as num).toDouble()) * scale).round().clamp(
                0,
                currentImg.height,
              );
              final w = (((b['w'] as num).toDouble()) * scale).round().clamp(
                1,
                currentImg.width - x,
              );
              final h = (((b['h'] as num).toDouble()) * scale).round().clamp(
                1,
                currentImg.height - y,
              );
              currentImg = img.copyCrop(
                currentImg,
                x: x,
                y: y,
                width: w,
                height: h,
              );
              if (baselineImg.width != currentImg.width ||
                  baselineImg.height != currentImg.height) {
                if (baselineImg.width > w && baselineImg.height > h) {
                  baselineImg = img.copyCrop(
                    baselineImg,
                    x: x.clamp(0, baselineImg.width - 1),
                    y: y.clamp(0, baselineImg.height - 1),
                    width: w.clamp(1, baselineImg.width - x),
                    height: h.clamp(1, baselineImg.height - y),
                  );
                }
              }
            }
          }

          diff = diffScreenshots(
            baselineImg,
            currentImg,
            ignoreStatusBar: ignoreStatusBar,
            masks: maskedBoxes,
          );
          context?.previousScreenshot = current;
        }
        final diffPercent = diff.percent;
        final diffPixels = diff.pixels;
        final changedBounds = diff.bounds;
        final region = diff.region;
        final passed = diffPercent <= threshold;
        final diffStr = diffPercent.toStringAsFixed(2);
        final maskNote = maskedBoxes.isEmpty
            ? ''
            : ' (masked: ${maskedBoxes.map((b) => b.key).join(", ")})';

        final buf = StringBuffer();
        if (passed) {
          buf.write(
            'Visual comparison PASSED — diff: $diffStr% (threshold: $threshold%)$maskNote',
          );
        } else {
          buf.write(
            'Visual comparison FAILED — diff: $diffStr% exceeds threshold $threshold%$maskNote',
          );
        }
        if (changedBounds != null) {
          buf.write(
            '\nChanged region: ${changedBounds['width']}x${changedBounds['height']} '
            'at (${changedBounds['x']}, ${changedBounds['y']}) ($region of screen).',
          );
        }

        final contentList = <Content>[TextContent(text: buf.toString())];

        if (!passed) {
          final diffPngBytes = img.encodePng(diff.highlight!);
          contentList.insert(
            0,
            ImageContent(
              data: base64Encode(diffPngBytes),
              mimeType: 'image/png',
            ),
          );
        }

        return CallToolResult(
          content: contentList,
          isError: !passed,
          structuredContent: {
            'passed': passed,
            'diffPercent': diffPercent,
            'diffPixels': diffPixels,
            if (ignoreStatusBar) 'ignoreStatusBar': true,
            'changedBounds': ?changedBounds,
            'region': ?region,
          },
        );
      },
    );

    _tool(
      'get_widget_tree',
      description: 'On-screen widgets with keys, text, selectors and bounds.',
      inputSchema: ToolInputSchema(
        properties: {
          'diff': JsonSchema.boolean(description: 'Changes since last call.'),
          'rootKey': JsonSchema.string(description: 'Subtree key or selector.'),
          'subtree': JsonSchema.string(description: 'Subtree root key.'),
          'query': JsonSchema.string(
            description: 'Key, type or text substring.',
          ),
          'maxDepth': JsonSchema.integer(description: 'Default 50.'),
          'compact': JsonSchema.boolean(
            description: 'false keeps unkeyed layout wrappers (default true).',
          ),
          'collapse': JsonSchema.boolean(
            description: 'Group repeated siblings.',
          ),
        },
      ),
      callback: (p, e) async {
        final maxDepth = (p['maxDepth'] as num?)?.toInt().clamp(1, 200) ?? 50;
        final compact = p['compact'] != false;
        final shouldCollapse = p['collapse'] != false;
        if (p['diff'] == true) {
          final res = await _callExtensionRaw(
            'ext.flutterpilot.getWidgetTreeDiff',
            {'maxDepth': maxDepth.toString(), 'compact': compact.toString()},
          );
          if (res.isError) return res.toCallToolResult();
          return CallToolResult(
            content: [
              TextContent(
                text: 'Tree diff: ${jsonEncode(res.data?['diff'] ?? {})}',
              ),
            ],
          );
        }
        final rootKey = (p['rootKey'] ?? p['subtree']) as String?;
        final params = <String, String>{
          'maxDepth': maxDepth.toString(),
          'compact': compact.toString(),
        };
        if (rootKey != null && rootKey.isNotEmpty) {
          params['rootKey'] = rootKey;
        }
        final res = await _callExtensionRaw(
          'ext.flutterpilot.getWidgetTree',
          params,
        );
        if (res.isError) return res.toCallToolResult();
        var data = res.data != null
            ? Map<String, dynamic>.from(res.data!)
            : null;
        final query = p['query']?.toString();
        if (query != null && query.isNotEmpty && data != null) {
          if (data['tree'] is Map) {
            final filtered = _filterWidgetTreeNode(
              Map<String, dynamic>.from(data['tree'] as Map),
              query,
            );
            data['tree'] =
                filtered ??
                <String, dynamic>{
                  'type': 'Empty',
                  'note': 'No nodes matching "$query"',
                };
          } else if (data['children'] is List) {
            data =
                _filterWidgetTreeNode(data, query) ??
                <String, dynamic>{
                  'type': 'Empty',
                  'note': 'No nodes matching "$query"',
                };
          }
        }
        if (shouldCollapse && data != null) {
          if (data['tree'] is Map) {
            data['tree'] = _collapseWidgetTreeNode(
              Map<String, dynamic>.from(data['tree'] as Map),
            );
          } else if (data['children'] is List) {
            data = _collapseWidgetTreeNode(data);
          }
        }
        return CallToolResult(
          content: [
            TextContent(
              text:
                  '${jsonEncode(data ?? res.data)}\n\n'
                  '${res.data?['sdkMode'] == 'zero-code' ? 'Zero-code mode: widgets off screen (covered routes, hidden IndexedStack children) are left out.' : 'HINT: You can now use tap_widget(key) or enter_text(key) using the keys found in this tree.'}',
            ),
          ],
        );
      },
    );

    _tool(
      'get_interactive_elements',
      description: 'On-screen controls with labels, keys, state and bounds.',
      inputSchema: ToolInputSchema(
        properties: {
          'types': JsonSchema.array(
            items: JsonSchema.string(),
            description: 'Widget types, e.g. ListTile.',
          ),
          'query': JsonSchema.string(
            description: 'Key, label or type substring.',
          ),
          'collapse': JsonSchema.boolean(description: 'false shows all rows.'),
          'compact': JsonSchema.boolean(description: 'Omit bounds and source.'),
          'since': JsonSchema.string(
            description: 'Use start or a cursor for keyed deltas.',
          ),
          'diff': JsonSchema.boolean(
            description:
                'Return just unchanged and count for an identical repeat.',
          ),
        },
      ),
      callback: (p, e) async {
        final context = _activeContext;
        final res = await _callExtensionRaw(
          'ext.flutterpilot.getInteractiveElements',
          {},
        );
        if (res.isError) return res.toCallToolResult();
        // Filtering here also works against older SDKs that ignore types.
        final memory = identical(context, _activeContext)
            ? context?.interactiveElements
            : null;
        memory?.failedTap.reset();
        if (p['since'] case final String since) {
          if (memory == null ||
              (context?.sdkProtocol ?? 0) < 4 ||
              p['query'] != null ||
              p['types'] != null ||
              p['diff'] == true) {
            return CallToolResult(
              isError: true,
              content: [
                TextContent(
                  text:
                      'Use since on an SDK 4+ app without query, types or diff.',
                ),
              ],
            );
          }
          final state = memory.cursor.read(
            (res.data?['elements'] as List?) ?? const [],
            res.data?['route']?.toString() ?? '',
            since,
            compact: p['compact'] == true,
          );
          return CallToolResult(
            content: [TextContent(text: jsonEncode(state))],
          );
        }
        final text = (memory ?? InteractiveElements()).render(
          (res.data?['elements'] as List?) ?? const [],
          types: (p['types'] as List?)?.cast<String>() ?? const [],
          query: p['query']?.toString() ?? '',
          collapse: p['collapse'] != false,
          compact: p['compact'] == true,
          diff: p['diff'] == true,
        );
        return CallToolResult(content: [TextContent(text: text)]);
      },
    );

    _tool(
      'get_app_summary',
      description: 'Route, viewport, focus, controls, errors, health and logs.',
      inputSchema: ToolInputSchema(
        properties: {
          'setup': JsonSchema.boolean(
            description: 'Include connection, plugins and SDK capabilities.',
          ),
          'query': JsonSchema.string(
            description: 'Filter tappable elements and logs by substring.',
          ),
        },
      ),
      callback: (p, e) async {
        final summary = await _appSummary(query: p['query']?.toString());
        if (p['setup'] != true) return summary;
        // Also when there is no summary: the setup says why.
        return keepingStructured(
          summary,
          isError: summary.isError,
          content: [
            ...summary.content,
            TextContent(text: 'Setup: ${await _setupReport()}'),
          ],
        );
      },
    );

    _tool(
      'get_widget_properties',
      description:
          'Widget text, bounds, focus, enabled/checked state, value and errors.',
      inputSchema: ToolInputSchema(
        properties: {
          'key': JsonSchema.string(
            description: 'Key or selector of the widget.',
          ),
          'keys': JsonSchema.array(
            items: JsonSchema.string(),
            description: 'Batch of keys or selectors to inspect together.',
          ),
        },
      ),
      callback: (p, e) async {
        final rawKeys = p['keys'];
        if (rawKeys is List && rawKeys.isNotEmpty) {
          final entries = await Future.wait([
            for (final k in rawKeys)
              () async {
                final keyStr = k.toString();
                final res = await _callExtensionRaw(
                  'ext.flutterpilot.getWidgetProperties',
                  {'key': keyStr},
                );
                return MapEntry<String, dynamic>(
                  keyStr,
                  res.isError
                      ? {'error': res.errorMessage ?? 'Widget not found'}
                      : res.data,
                );
              }(),
          ]);
          final results = Map<String, dynamic>.fromEntries(entries);
          return CallToolResult(
            content: [TextContent(text: jsonEncode(results))],
            structuredContent: results,
          );
        }
        final res = await _callExtensionRaw(
          'ext.flutterpilot.getWidgetProperties',
          {'key': (p['key'] ?? p['target']).toString()},
        );
        return res.toCallToolResult();
      },
    );

    _tool(
      'inspect_widget',
      description:
          'Source file:line, bounds, ancestors, layout, '
          'style, or properties.',
      inputSchema: ToolInputSchema(
        properties: {
          'key': JsonSchema.string(
            description: 'Key, selector or visible text.',
          ),
          'x': JsonSchema.number(description: 'Logical x,y.'),
          'y': JsonSchema.number(),
          'layout': JsonSchema.boolean(
            description: 'Constraints and overflow cause.',
          ),
          'style': JsonSchema.boolean(
            description: 'Text, padding, fills, borders, radii.',
          ),
          'properties': JsonSchema.boolean(description: 'Enabled, text, etc.'),
          'ast': JsonSchema.boolean(description: 'Constructor and offsets.'),
          'reference': JsonSchema.boolean(
            description: 'App component, style, state and width clues.',
          ),
          'file': JsonSchema.string(description: 'Source file for AST lookup.'),
          'line': JsonSchema.integer(),
          'column': JsonSchema.integer(),
        },
      ),
      callback: (p, e) async {
        CallToolResult fail(String s) =>
            CallToolResult(isError: true, content: [TextContent(text: s)]);
        final target = p['key'] ?? p['target'];
        final wantAst = p['ast'] == true || p['file'] != null;

        Future<String?> resolveAppRoot() async {
          final vm = (await _deviceContextForParameters(p))?.service;
          final isolateId = vm == null ? null : await _uiIsolateId(vm, null);
          return isolateId == null
              ? null
              : (await _appEntrypoint(vm!, isolateId))?.root;
        }

        if (wantAst &&
            p['reference'] != true &&
            p['layout'] != true &&
            p['style'] != true &&
            p['properties'] != true) {
          var file = p['file']?.toString();
          var line = (p['line'] as num?)?.toInt();
          var column = (p['column'] as num?)?.toInt();
          String? type;
          var isStaticFallback = false;
          if (file == null) {
            if (target == null) return fail('Give key, or file and line.');
            final keyStr = target.toString();
            final res =
                await _callExtensionRaw('ext.flutterpilot.inspectWidget', {
                  'key': keyStr,
                  if (p['x'] != null) 'x': p['x'].toString(),
                  if (p['y'] != null) 'y': p['y'].toString(),
                });
            final source = !res.isError && res.data?['source'] is Map
                ? res.data!['source'] as Map
                : null;
            final loc = source?['loc']?.toString();
            final m = loc == null
                ? null
                : RegExp(r'^(.*):(\d+):(\d+)$').firstMatch(loc);
            if (m != null) {
              type = source?['type']?.toString();
              file = m[1]!;
              line = int.parse(m[2]!);
              column = int.parse(m[3]!);
            } else {
              final appRoot = await resolveAppRoot() ?? Directory.current.path;
              final searchDir = Directory(path_pkg.join(appRoot, 'lib'));
              final match = await findWidgetConstructorInProject(
                searchDir,
                keyStr,
              );
              if (match != null) {
                file = path_pkg.relative(match.file, from: appRoot);
                line = match.line;
                column = match.column;
                type = match.type;
                isStaticFallback = true;
              } else {
                if (res.isError) return res.toCallToolResult();
                return fail(
                  'No source location for "$keyStr": it is not created by '
                  "the app's code, or this is not a debug build.",
                );
              }
            }
          }
          if (line == null) return fail('Give line with file.');
          var diskPath = file;
          if (diskPath.startsWith('file://')) {
            diskPath = Uri.parse(diskPath).toFilePath();
          }
          if (!path_pkg.isAbsolute(diskPath)) {
            final appRoot = await resolveAppRoot() ?? Directory.current.path;
            diskPath = path_pkg.join(appRoot, diskPath);
          }
          final f = File(diskPath);
          if (!f.existsSync()) return fail('Not found on disk: $diskPath');
          final sourceText = f.readAsStringSync();
          final span = constructorSpanAt(sourceText, line, column ?? 1);
          if (span == null) {
            return fail(
              'No widget constructor call starts at $file:$line:${column ?? 1}'
              '${column == null ? ' (give the column where it starts)' : ''}.',
            );
          }
          var snippet = sourceText.substring(span.offset, span.end);
          final lines = snippet.split('\n');
          final cut = lines.length > 80;
          if (cut) snippet = '${lines.take(80).join('\n')}\n…';
          final endLine = line + lines.length - 1;
          final args = span.namedArgs.isEmpty
              ? 'none'
              : span.namedArgs.join(', ');
          return CallToolResult(
            content: [
              TextContent(
                text:
                    '${type ?? 'Call'} at $file:$line-$endLine '
                    '(offset ${span.offset}–${span.end}). Named arguments: '
                    '$args.${cut ? ' Showing 80 of ${lines.length} lines.' : ''}'
                    '${isStaticFallback ? ' (resolved via offline AST fallback: unmounted/off-screen)' : ''}'
                    '\n```dart\n$snippet\n```',
              ),
            ],
            structuredContent: {
              'file': file,
              'line': line,
              'endLine': endLine,
              'offset': span.offset,
              'end': span.end,
              'namedArgs': span.namedArgs,
              'widget': ?type,
            },
          );
        }

        final inspectFuture = _callExtensionRaw(
          'ext.flutterpilot.inspectWidget',
          {
            if (target != null) 'key': target.toString(),
            if (p['x'] != null) 'x': p['x'].toString(),
            if (p['y'] != null) 'y': p['y'].toString(),
            if (p['layout'] == true || p['reference'] == true) 'layout': 'true',
            if (p['style'] == true || p['reference'] == true) 'style': 'true',
          },
        );
        final propsFuture = (p['properties'] == true && target != null)
            ? _callExtensionRaw('ext.flutterpilot.getWidgetProperties', {
                'key': target.toString(),
              })
            : null;
        final res = await inspectFuture;
        final propRes = propsFuture == null ? null : await propsFuture;
        if (res.isError) return res.toCallToolResult();
        final data = Map<String, dynamic>.of(res.data ?? const {});
        final error = data.remove('error');
        if (propRes != null && !propRes.isError && propRes.data != null) {
          data['properties'] = propRes.data;
        }
        if (p['reference'] == true) {
          final root = await resolveAppRoot();
          data['reference'] = root == null
              ? {'note': 'App sources unavailable.'}
              : DesignReference.cached(root).describe(data);
          if (p['layout'] != true) data.remove('layout');
        }
        if (p['ast'] == true) {
          final source = data['source'] is Map ? data['source'] as Map : null;
          final loc = source?['loc']?.toString();
          final m = loc == null
              ? null
              : RegExp(r'^(.*):(\d+):(\d+)$').firstMatch(loc);
          if (m != null) {
            final appRoot = await resolveAppRoot() ?? Directory.current.path;
            final rel = m[1]!;
            final line = int.parse(m[2]!);
            final column = int.parse(m[3]!);
            final diskPath = path_pkg.isAbsolute(rel)
                ? rel
                : path_pkg.join(appRoot, rel);
            final f = File(diskPath);
            if (f.existsSync()) {
              final span = constructorSpanAt(
                f.readAsStringSync(),
                line,
                column,
              );
              if (span != null) {
                final snippet = f.readAsStringSync().substring(
                  span.offset,
                  span.end,
                );
                final snippetLines = snippet.split('\n');
                data['ast'] = {
                  'file': rel,
                  'line': line,
                  'endLine': line + snippetLines.length - 1,
                  'offset': span.offset,
                  'end': span.end,
                  'namedArgs': span.namedArgs,
                  'snippet': snippetLines.length > 80
                      ? '${snippetLines.take(80).join('\n')}\n…'
                      : snippet,
                };
              }
            }
          }
        }
        return CallToolResult(
          content: [
            TextContent(
              text: error == null
                  ? jsonEncode(data)
                  : '$error\n${jsonEncode(data)}',
            ),
          ],
          isError: error != null,
        );
      },
    );

    _tool(
      'get_semantics_tree',
      description:
          'Screen reader tree with labels, values, hints, roles and bounds.',
      inputSchema: ToolInputSchema(
        properties: {
          'query': JsonSchema.string(
            description: 'Label, hint, value or ID substring.',
          ),
          'maxDepth': JsonSchema.integer(description: 'Default 50.'),
        },
      ),
      callback: (p, e) async {
        final maxDepth = (p['maxDepth'] as num?)?.toInt().clamp(1, 200) ?? 50;
        final res = await _callExtensionRaw(
          'ext.flutterpilot.getSemanticsTree',
          {'maxDepth': maxDepth.toString()},
        );
        if (res.isError) return res.toCallToolResult();
        final query = p['query']?.toString().toLowerCase();
        if (query != null && query.isNotEmpty && res.data != null) {
          Map<String, dynamic>? filterNode(Map<String, dynamic> node) {
            final label = node['label']?.toString().toLowerCase() ?? '';
            final hint = node['hint']?.toString().toLowerCase() ?? '';
            final val = node['value']?.toString().toLowerCase() ?? '';
            final ident = node['identifier']?.toString().toLowerCase() ?? '';
            final matchedSelf =
                label.contains(query) ||
                hint.contains(query) ||
                val.contains(query) ||
                ident.contains(query);
            final children =
                (node['children'] as List?)
                    ?.whereType<Map<String, dynamic>>()
                    .map(filterNode)
                    .whereType<Map<String, dynamic>>()
                    .toList() ??
                [];
            if (matchedSelf || children.isNotEmpty) {
              return {...node, if (children.isNotEmpty) 'children': children};
            }
            return null;
          }

          final filtered = filterNode(res.data!);
          return CallToolResult(
            content: [TextContent(text: jsonEncode(filtered ?? {}))],
          );
        }
        return CallToolResult(
          content: [TextContent(text: jsonEncode(res.data))],
        );
      },
    );
  }
}
