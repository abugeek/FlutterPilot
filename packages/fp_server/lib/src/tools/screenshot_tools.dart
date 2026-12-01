part of '../../fp_server.dart';

/// Tools for capturing screenshots, comparing baselines, and inspecting
/// the widget tree, widget properties, and semantics tree.
mixin _ScreenshotToolsMixin on _FlutterPilotServerBase {
  static Uint8List? _lastScreenshotBytes;

  /// The scale a baseline and the frame compared against it are captured at
  /// when the call names none. Saving at full resolution and then comparing
  /// against a downscaled frame resamples the baseline and reports a few
  /// percent of false difference on every comparison, so the two must agree.
  static const double _defaultScreenshotScale = 0.5;

  static List<dynamic> _collapseRepeatedElements(
    List elements, {
    int threshold = 4,
  }) {
    if (elements.length <= threshold) return elements;
    final result = <dynamic>[];
    var i = 0;
    while (i < elements.length) {
      final current = elements[i];
      final currentType = current is Map ? current['type'] : null;

      var j = i + 1;
      while (j < elements.length &&
          elements[j] is Map &&
          elements[j]['type'] == currentType) {
        j++;
      }
      final streak = j - i;
      if (streak > threshold && currentType != null) {
        result.add(elements[i]);
        result.add(elements[i + 1]);
        final collapsedCount = streak - 3;
        result.add({
          'type': currentType,
          'collapsed': true,
          'collapsedCount': collapsedCount,
          'note':
              '$collapsedCount more $currentType elements omitted; pass collapse:false to show all',
        });
        result.add(elements[j - 1]);
        i = j;
      } else {
        result.add(current);
        i++;
      }
    }
    return result;
  }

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
      _lastScreenshotBytes = decoded;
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
    _screenshotBaselines[baselineKey] = decoded;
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
    if (await _staleCodeNote() case final stale?) {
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
    final displayed = _collapseRepeatedElements(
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
      ),
    );
  }

  void _registerScreenshotTools() {
    _tool(
      'capture_screenshot',
      description:
          'Screenshot of the app screen (or specific widget with key). '
          'Supports scale, format, and labeled Set-of-Mark.',
      inputSchema: ToolInputSchema(
        properties: {
          'key': JsonSchema.string(
            description: 'Optional widget key to crop screenshot to.',
          ),
          'format': JsonSchema.string(
            enumValues: ['png', 'jpeg', 'webp'],
            description: 'Image encoding format (default: png).',
          ),
          'scale': JsonSchema.number(description: '0.2–1.0 (default 0.5).'),
          'labeled': JsonSchema.boolean(
            description: 'Overlay numbered badges on interactive elements.',
          ),
          'quality': JsonSchema.integer(
            description:
                'JPEG compression quality 10-100 (default: 80 for jpeg).',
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

        final res = await _callExtensionRaw(
          'ext.flutterpilot.captureScreenshot',
          {
            if (scale < 1.0) 'scale': scale.toString(),
            if (labeled) 'labeled': 'true',
          },
        );
        if (res.isError) return res.toCallToolResult();
        final rawBase64 = res.data?['data'] as String?;
        if (rawBase64 == null) {
          return CallToolResult(
            content: [TextContent(text: 'Screenshot returned no image data')],
            isError: true,
          );
        }
        Uint8List? rawBytes;
        try {
          rawBytes = base64Decode(rawBase64);
          _lastScreenshotBytes = rawBytes;
        } catch (_) {}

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
              final bytesToDecode = rawBytes ?? base64Decode(rawBase64);
              final decoded = img.decodeImage(bytesToDecode);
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
            final bytesToDecode = rawBytes ?? base64Decode(rawBase64);
            final decoded = img.decodeImage(bytesToDecode);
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
              text:
                  'Screenshot captured ($mimeType, scale: ${scale}x).$marksText',
            ),
          ],
        );
      },
    );

    _tool(
      'compare_screenshot',
      description:
          'Visual diff vs baseline or previous frame. Supports key cropping '
          'and changed bounds.',
      inputSchema: ToolInputSchema(
        properties: {
          'name': JsonSchema.string(description: 'Baseline name.'),
          'key': JsonSchema.string(
            description: 'Widget key to crop comparison to.',
          ),
          'comparePrevious': JsonSchema.boolean(
            description: 'Compare against previous frame.',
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
          if (_screenshotBaselines[_baselineKey(name)] == null) {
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

        if (comparePrevious && _lastScreenshotBytes == null) {
          _lastScreenshotBytes = currentBytes;
          return CallToolResult(
            content: [
              TextContent(
                text:
                    'Visual comparison PASSED — diff: 0.00% (initial frame captured as previous baseline)',
              ),
            ],
            structuredContent: {
              'passed': true,
              'diffPercent': 0.0,
              'diffPixels': 0,
            },
          );
        }
        final Uint8List baseline = comparePrevious
            ? _lastScreenshotBytes!
            : _screenshotBaselines[_baselineKey(name!)]!;

        // Decode both images format-agnostically (PNG, JPEG, etc.) and compare pixel-by-pixel.
        var baselineImg = img.decodeImage(baseline);
        var currentImg = img.decodeImage(currentBytes);

        if (baselineImg == null || currentImg == null) {
          return CallToolResult(
            content: [
              TextContent(
                text: 'Failed to decode screenshot images for comparison',
              ),
            ],
            isError: true,
          );
        }

        final cropKey = p['key']?.toString();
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
              if (baselineImg.width != currentImg.width ||
                  baselineImg.height != currentImg.height) {
                baselineImg = img.copyResize(
                  baselineImg,
                  width: currentImg.width,
                  height: currentImg.height,
                );
              }
            }
          }
        }

        if (baselineImg.width != currentImg.width ||
            baselineImg.height != currentImg.height) {
          baselineImg = img.copyResize(
            baselineImg,
            width: currentImg.width,
            height: currentImg.height,
          );
        }

        double diffPercent = 0.0;
        int diffPixels = 0;
        img.Image? diffImg;
        int minX = currentImg.width;
        int maxX = 0;
        int minY = currentImg.height;
        int maxY = 0;

        final ignoreStatusBar = p['ignoreStatusBar'] == true;
        final statusBarHeight = ignoreStatusBar
            ? (currentImg.height * 0.06).round()
            : 0;

        final rawKeys = p['ignoreKeys'];
        final ignoreKeys = rawKeys is List
            ? rawKeys.map((k) => k.toString()).toList()
            : const <String>[];
        final maskedBoxes =
            <
              ({
                double left,
                double top,
                double right,
                double bottom,
                String key,
              })
            >[];
        for (final k in ignoreKeys) {
          final info = await _callExtensionRaw(
            'ext.flutterpilot.inspectWidget',
            {'key': k},
          );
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

        var total = currentImg.width * (currentImg.height - statusBarHeight);
        diffImg = currentImg.convert(format: img.Format.uint8, numChannels: 4);

        // PNGs may decode as RGB/RGBA and 8- or 16-bit; compare as 8-bit RGBA.
        final baseBytes = baselineImg
            .convert(format: img.Format.uint8, numChannels: 4)
            .toUint8List();
        final currBytes = currentImg
            .convert(format: img.Format.uint8, numChannels: 4)
            .toUint8List();
        for (
          var i = 0;
          i + 3 < baseBytes.length && i + 3 < currBytes.length;
          i += 4
        ) {
          final py = (i ~/ 4) ~/ currentImg.width;
          if (py < statusBarHeight) continue;
          final px = (i ~/ 4) % currentImg.width;

          // Check if pixel falls inside any masked key bounding box
          var isMasked = false;
          for (final box in maskedBoxes) {
            if (px >= box.left &&
                px <= box.right &&
                py >= box.top &&
                py <= box.bottom) {
              isMasked = true;
              break;
            }
          }
          if (isMasked) continue;

          if (baseBytes[i] != currBytes[i] ||
              baseBytes[i + 1] != currBytes[i + 1] ||
              baseBytes[i + 2] != currBytes[i + 2] ||
              baseBytes[i + 3] != currBytes[i + 3]) {
            diffPixels++;
            if (px < minX) minX = px;
            if (px > maxX) maxX = px;
            if (py < minY) minY = py;
            if (py > maxY) maxY = py;

            diffImg.setPixelRgba(px, py, 255, 0, 128, 255);
          }
        }
        diffPercent = total > 0 ? (diffPixels / total) * 100.0 : 0.0;

        _lastScreenshotBytes = currentBytes;

        final passed = diffPercent <= threshold;
        final diffStr = diffPercent.toStringAsFixed(2);
        final maskNote = maskedBoxes.isEmpty
            ? ''
            : ' (masked: ${maskedBoxes.map((b) => b.key).join(", ")})';

        Map<String, dynamic>? changedBounds;
        String? region;
        if (diffPixels > 0 && maxX >= minX && maxY >= minY) {
          final w = maxX - minX + 1;
          final h = maxY - minY + 1;
          final midX = (minX + maxX) ~/ 2;
          final midY = (minY + maxY) ~/ 2;
          final vert = midY < currentImg.height * 0.33
              ? 'top'
              : (midY > currentImg.height * 0.66 ? 'bottom' : 'middle');
          final horiz = midX < currentImg.width * 0.33
              ? 'left'
              : (midX > currentImg.width * 0.66 ? 'right' : 'center');
          region = '$vert-$horiz';
          changedBounds = {'x': minX, 'y': minY, 'width': w, 'height': h};
        }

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
          final diffPngBytes = Uint8List.fromList(img.encodePng(diffImg));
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
      description:
          'App widgets on screen with keys, text, selectors and bounds. '
          'diff:true returns changes since last call.',
      inputSchema: ToolInputSchema(
        properties: {
          'diff': JsonSchema.boolean(
            description: 'Return structural tree diff since last call.',
          ),
          'rootKey': JsonSchema.string(description: 'Subtree key or selector.'),
          'subtree': JsonSchema.string(description: 'Subtree root key.'),
          'query': JsonSchema.string(
            description: 'Filter tree nodes matching key, type, or text.',
          ),
          'maxDepth': JsonSchema.integer(description: 'Default 50.'),
          'compact': JsonSchema.boolean(
            description: 'false keeps unkeyed layout wrappers (default true).',
          ),
          'collapse': JsonSchema.boolean(
            description: 'Collapse repeated sibling widgets.',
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
      description:
          'Interactive controls currently on screen with type, label, key, '
          'and bounds. query filters by key/label.',
      inputSchema: ToolInputSchema(
        properties: {
          'types': JsonSchema.array(
            items: JsonSchema.string(),
            description:
                'Optional filter for widget types (e.g. ["ElevatedButton"]).',
          ),
          'query': JsonSchema.string(
            description: 'Optional filter matching key, label, or text.',
          ),
          'collapse': JsonSchema.boolean(
            description:
                'Collapse repeated list items to save tokens (default true).',
          ),
        },
      ),
      callback: (p, e) async {
        final callParams = <String, dynamic>{
          if (p['types'] != null) 'types': p['types'],
        };
        final res = await _callExtensionRaw(
          'ext.flutterpilot.getInteractiveElements',
          callParams,
        );
        if (res.isError) return res.toCallToolResult();
        final rawElements = (res.data?['elements'] as List?) ?? const [];
        final shouldCollapse = p['collapse'] != false;
        var elements = shouldCollapse
            ? _collapseRepeatedElements(rawElements)
            : rawElements;
        final query = p['query']?.toString().toLowerCase();
        if (query != null && query.isNotEmpty) {
          elements = elements.where((el) {
            if (el is! Map) return false;
            final key = el['key']?.toString().toLowerCase() ?? '';
            final text = el['text']?.toString().toLowerCase() ?? '';
            final label = el['label']?.toString().toLowerCase() ?? '';
            final type = el['type']?.toString().toLowerCase() ?? '';
            return key.contains(query) ||
                text.contains(query) ||
                label.contains(query) ||
                type.contains(query);
          }).toList();
        }
        return CallToolResult(
          content: [
            TextContent(
              text: jsonEncode({
                'count': elements.length,
                'total': res.data?['count'] ?? rawElements.length,
                'elements': elements,
                if (elements.length < rawElements.length) 'collapsed': true,
                'scope': 'on screen only',
                'note':
                    'Controls below or beside the viewport (lazy lists, a '
                    'long form) are not listed. scroll_into_view(key) brings '
                    'one on screen; this list is then complete for what shows.',
              }),
            ),
          ],
        );
      },
    );

    _tool(
      'get_app_summary',
      description:
          'Running app summary: route, viewport, focus, tappable elements, '
          'errors, health, and logs.',
      inputSchema: ToolInputSchema(
        properties: {
          'setup': JsonSchema.boolean(
            description:
                'Also server/app setup: connection, registered plugins, SDK capabilities.',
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
          'Widget state: type, text, isEnabled, isChecked, isFocused, '
          'bounds, slider values, and validation errors.',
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
          'Returns widget source file:line, AST, bounds, ancestors, layout, '
          'style, or properties.',
      inputSchema: ToolInputSchema(
        properties: {
          'key': JsonSchema.string(
            description: 'Key, selector or visible text.',
          ),
          'x': JsonSchema.number(description: 'X in logical px, with y.'),
          'y': JsonSchema.number(description: 'Y in logical px.'),
          'layout': JsonSchema.boolean(
            description:
                'Include ancestor constraints/sizes and overflow cause.',
          ),
          'style': JsonSchema.boolean(
            description:
                'Include text style, padding, fills, borders, and radii.',
          ),
          'properties': JsonSchema.boolean(
            description: 'Include semantic properties (isEnabled, text, etc.).',
          ),
          'ast': JsonSchema.boolean(
            description: 'Include constructor AST snippet and offsets.',
          ),
          'file': JsonSchema.string(description: 'Source file for AST lookup.'),
          'line': JsonSchema.integer(
            description: '1-based line for AST lookup.',
          ),
          'column': JsonSchema.integer(
            description: '1-based column for AST lookup.',
          ),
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

        final inspectFuture =
            _callExtensionRaw('ext.flutterpilot.inspectWidget', {
              if (target != null) 'key': target.toString(),
              if (p['x'] != null) 'x': p['x'].toString(),
              if (p['y'] != null) 'y': p['y'].toString(),
              if (p['layout'] == true) 'layout': 'true',
              if (p['style'] == true) 'style': 'true',
            });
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
          'Screen reader semantics tree (VoiceOver/TalkBack): label, value, '
          'hint, role flags, and rect. Supports query filter and maxDepth.',
      inputSchema: ToolInputSchema(
        properties: {
          'query': JsonSchema.string(
            description:
                'Substring filter for node label, hint, value, or identifier.',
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
