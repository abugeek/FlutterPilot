import 'package:flutter/cupertino.dart'; // ignore: deprecated_member_use
import 'package:flutter/gestures.dart' show HitTestResult;
import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'ai_overlay_manager.dart';
import 'form_inspector.dart';
import 'hit_test_utils.dart';
import 'source_locator.dart';
import 'type_names.dart';
import 'primary_view.dart';
import 'onstage.dart';

extension on Element {
  /// On-screen children, minus FlutterPilot's own overlay (the AI tap badge).
  void visitScreenChildren(ElementVisitor visitor) => visitOnstageChildren((c) {
    if (c.widget is! AiOverlayMarker && !isSecondaryView(c.widget)) {
      visitor(c);
    }
  });
}

/// Provides high-performance, single-pass introspection and semantic element querying into the live Flutter widget tree.
/// All screen queries traverse with [Element.debugVisitOnstageChildren] (what
/// flutter_test's finders do by default): routes covered by an opaque route
/// and hidden IndexedStack tabs are skipped, so finders, assertions and trees
/// only ever see what is actually on screen. Available in all build modes.
class PilotWidgetInspector {
  /// Default maximum depth for widget tree traversal.
  static const int defaultMaxDepth = 250;

  static Map<String, dynamic>? lastCapturedTree;

  static final _cleanKeyPattern = RegExp(r"\[<'(.*)'>\]|\[<(.*)>\]|\['(.*)'\]");
  static final _indexPattern = RegExp(r':nth-child\((\d+)\)|\[index=(\d+)\]');
  static final _selectorPattern = RegExp(r'^([a-zA-Z0-9_]+)\[(.*)\]$');
  static final _whitespacePattern = RegExp(r'\s+');

  /// Whether the last [findElement] match was already verified hittable.
  static bool lastMatchHittable = false;

  /// Extracts the inner string from a key, stripping [<'...'>] wrappers.
  static String? extractCleanKey(Key? key) => _extractCleanKey(key);
  static String? _extractCleanKey(Key? key, [String? rawKey]) {
    if (key == null) return null;
    if (key is ValueKey) {
      return key.value.toString();
    }
    final raw = rawKey ?? key.toString();
    final match = _cleanKeyPattern.firstMatch(raw);
    if (match != null) {
      return match.group(1) ?? match.group(2) ?? match.group(3) ?? raw;
    }
    return raw;
  }

  /// Extracts the Semantics identifier (Flutter 3.19+) if present.
  static String? _extractIdentifier(Widget widget) {
    if (widget is Semantics) {
      final id = widget.properties.identifier;
      if (id != null && id.isNotEmpty) return id;
    }
    return null;
  }

  /// Captures the widget tree as a nested JSON-compatible map with optional semantic compaction.
  /// If [rootQuery] (key or semantic selector) or [rootElement] is provided, scopes the capture
  /// to that specific subtree, saving up to 90% of token consumption.
  static Map<String, dynamic> captureWidgetTree({
    int? maxDepth,
    bool compact = true,
    String? rootQuery,
    Element? rootElement,
  }) {
    Element? targetRoot = rootElement;
    if (targetRoot == null &&
        rootQuery != null &&
        rootQuery.trim().isNotEmpty) {
      targetRoot = findElement(rootQuery);
      if (targetRoot == null) {
        return {
          'error': 'Scoped root widget not found for query: "$rootQuery"',
        };
      }
    }
    targetRoot ??= WidgetsBinding.instance.rootElement;
    if (targetRoot == null) return {'error': 'No root element found'};
    final depth = maxDepth ?? defaultMaxDepth;
    if (compact) {
      final nodes = _summaryNodes(targetRoot, 0, depth);
      return nodes.length == 1
          ? nodes.first
          : {'type': 'Root', 'children': nodes};
    }
    return _elementToJson(targetRoot, 0, depth, compact: false) ??
        {'type': 'Empty'};
  }

  /// [tree] as get_widget_tree returns it: bounds as `rect: [x, y, w, h]`,
  /// left out where they equal the parent's (wrappers that fill it), and no
  /// selector on a Text (it only repeats the text). Diffs compare the tree
  /// as captured, not this.
  static Map<String, dynamic> treeForOutput(
    Map<String, dynamic> tree, [
    List<int>? parentRect,
  ]) {
    final layout = tree['layout'];
    final rect = layout is Map
        ? [
            for (final k in const ['x', 'y', 'w', 'h']) layout[k] as int,
          ]
        : null;
    final sameAsParent =
        rect != null &&
        parentRect != null &&
        rect.indexed.every((e) => parentRect[e.$1] == e.$2);
    final out = <String, dynamic>{};
    for (final MapEntry(:key, :value) in tree.entries) {
      switch (key) {
        case 'layout':
          if (!sameAsParent) out['rect'] = rect;
        case 'selector' when tree['type'] == 'Text' && tree['text'] != null:
          break;
        case 'children':
          out[key] = [
            for (final c in value as List)
              treeForOutput(c as Map<String, dynamic>, rect ?? parentRect),
          ];
        default:
          out[key] = value;
      }
    }
    return out;
  }

  /// Summary tree, like DevTools: keeps widgets created by the app's own code,
  /// keyed widgets and Text; flattens framework/package internals into their
  /// parent. Depth counts kept nodes only, so app widgets are always reached.
  static List<Map<String, dynamic>> _summaryNodes(
    Element element,
    int depth,
    int maxDepth,
  ) {
    final widget = element.widget;
    final local = debugIsWidgetLocalCreation(widget);
    final key = widget.key;
    // Framework widgets carry internal keys (LayoutId slots, branch proxies);
    // only surface keys the app wrote or plain String/num ValueKeys.
    final userKey =
        key != null &&
        key is! GlobalKey &&
        (local || (key is ValueKey && key.value is String));
    final keyStr = userKey ? _extractCleanKey(key) : null;
    final keep = keyStr != null || widget is Text || local;

    final childDepth = keep ? depth + 1 : depth;
    final children = <Map<String, dynamic>>[];
    if (childDepth <= maxDepth) {
      element.visitScreenChildren(
        (c) => children.addAll(_summaryNodes(c, childDepth, maxDepth)),
      );
    }
    if (!keep) return children;

    final typeName = typeNameOf(widget);
    var text = '';
    if (widget is Text) {
      text = widget.data ?? widget.textSpan?.toPlainText() ?? '';
    } else if (widget is EditableText) {
      text = widget.obscureText
          ? '•' * widget.controller.text.length
          : widget.controller.text;
    } else if (_isButtonOrClickable(typeName) && children.isEmpty) {
      text = _extractDescendantText(element);
    }
    final ro = element.renderObject;
    final selector = _computeSemanticSelector(
      element,
      typeName: typeName,
      knownText:
          (widget is Text ||
              (_isButtonOrClickable(typeName) && children.isEmpty))
          ? text
          : null,
    );
    final value =
        (widget is Text ||
            widget is RichText ||
            widget is Icon ||
            widget is Image ||
            (widget is SizedBox && widget.child == null))
        ? null
        : _controlValue(element);
    return [
      {
        'type': typeName,
        'key': ?keyStr,
        'selector': ?selector,
        if (text.isNotEmpty) 'text': text,
        'value': ?value,
        if (ro is RenderBox && ro.attached && ro.hasSize && widget is! Text)
          'layout': () {
            final pos = ro.localToGlobal(Offset.zero);
            return {
              'x': pos.dx.round(),
              'y': pos.dy.round(),
              'w': ro.size.width.round(),
              'h': ro.size.height.round(),
            };
          }(),
        if (children.isNotEmpty) 'children': children,
        if (childDepth > maxDepth) 'truncated': true,
      },
    ];
  }

  static bool _semanticToggle(Widget widget) =>
      widget is Semantics &&
      (widget.properties.checked != null || widget.properties.toggled != null);

  /// Resolve a row to its actual control, including custom painted toggles.
  /// Prefer the inner control to its own Semantics wrapper. A row with two
  /// separate toggles needs a more specific selector.
  static Element? toggleUnder(Element element) {
    Element? found;
    var ambiguous = false;
    void visit(Element e) {
      if (ambiguous) return;
      final widget = e.widget;
      final type = baseTypeNameOf(widget);
      if (!_toggleNames.contains(type) || type.endsWith('Slider')) {
        final previous = found;
        e.visitScreenChildren(visit);
        if (found != previous || !_semanticToggle(widget)) return;
      }
      if (found != null) ambiguous = true;
      found = e;
    }

    visit(element);
    return ambiguous ? null : found;
  }

  /// The state of a switch, checkbox or slider at [element] or, for an app
  /// widget wrapping one (a SwitchListTile), the first one inside it: a
  /// toggle changes nothing else a diff could see.
  static Object? controlValue(Element element) {
    // Read a custom control's state at the control itself. Propagating
    // Semantics into _controlValue also marks every nearby wrapper changed.
    final widget = element.widget;
    if (widget is Semantics && _semanticToggle(widget)) {
      final props = widget.properties;
      return props.mixed == true ? null : props.checked ?? props.toggled;
    }
    return _controlValue(element);
  }

  static Object? _controlValue(Element element) {
    Object? valueOf(Widget w) => switch (w) {
      Switch s => s.value,
      SwitchListTile s => s.value,
      CupertinoSwitch s => s.value,
      Checkbox c => c.value,
      CheckboxListTile c => c.value,
      Slider s => s.value,
      _ => null,
    };
    var value = valueOf(element.widget);
    if (value != null) return value;
    var budget = 12;
    void visit(Element e) {
      if (value != null || --budget < 0) return;
      value = valueOf(e.widget);
      if (value == null) e.visitChildren(visit);
    }

    element.visitChildren(visit);
    return value;
  }

  /// High-performance Hierarchical & Positional Element Matcher (O(N)).
  ///
  /// Supports:
  /// - Exact keys: `"login_btn"`
  /// - Semantic selectors: `"Button['Submit']"`
  /// - Chained selectors: `"Card['order_1'] -> Button['Cancel']"`
  /// - Positional selectors: `"ListTile:nth-child(2)"` or `"Button[index=1]"`
  /// Set when the last [findElement] refused an ambiguous query.
  static String? lastAmbiguity;

  /// Whether the last [findElement] matched only part of a text ("Item 3"
  /// in "Item 399"), not a key, a whole text or a type.
  static bool lastMatchPartial = false;

  /// With [partial] false, text only matches whole: a lazy list being
  /// searched for "Item 3" must not stop at "Item 399".
  static Element? findElement(
    String query, {
    Element? under,
    bool partial = true,
    bool Function(Element)? accept,
    bool unique = false,
    bool forTap = false,
  }) {
    lastAmbiguity = null;
    lastMatchPartial = false;
    final cleanQuery = query.trim();
    if (cleanQuery.isEmpty) return null;

    // Intermediate scroll pages can search just the list that changed.
    // Chains and positional selectors still need the whole screen.
    final root =
        under != null &&
            !cleanQuery.contains('->') &&
            !_indexPattern.hasMatch(cleanQuery)
        ? under
        : WidgetsBinding.instance.rootElement;
    if (root == null) return null;

    // 2. Chained Hierarchy Evaluation ("Parent -> Child")
    if (cleanQuery.contains('->')) {
      final parts = cleanQuery
          .split('->')
          .map((p) => p.trim())
          .where((p) => p.isNotEmpty)
          .toList();
      Element? currentScope = root;
      for (final (index, part) in parts.indexed) {
        if (currentScope == null) return null;
        currentScope = _findSingleElementUnder(
          currentScope,
          part,
          partial,
          accept: index == parts.length - 1 ? accept : null,
          unique: unique,
          forTap: forTap,
        );
      }
      return currentScope;
    }

    return _findSingleElementUnder(
      root,
      cleanQuery,
      partial,
      accept: accept,
      unique: unique,
      forTap: forTap,
    );
  }

  static Element? _findSingleElementUnder(
    Element root,
    String query,
    bool partial, {
    bool Function(Element)? accept,
    required bool unique,
    required bool forTap,
  }) {
    final cleanQuery = query.trim();
    if (cleanQuery.isEmpty) return null;

    // Check positional indexing (e.g. ListTile:nth-child(2) or Button[index=1])
    int? targetIndex;
    var queryToSearch = cleanQuery;
    final indexMatch = _indexPattern.firstMatch(cleanQuery);
    if (indexMatch != null) {
      final idxStr = indexMatch.group(1) ?? indexMatch.group(2);
      targetIndex = int.tryParse(idxStr ?? '');
      queryToSearch = cleanQuery.replaceFirst(indexMatch.group(0)!, '').trim();
    }

    // Parse selector pattern if present (e.g. Type['value'])
    String? typeTarget;
    String? valueTarget;
    final match = _selectorPattern.firstMatch(queryToSearch);
    if (match != null) {
      typeTarget = match.group(1)!;
      var rawVal = match.group(2)!.trim();
      if ((rawVal.startsWith("'") && rawVal.endsWith("'")) ||
          (rawVal.startsWith('"') && rawVal.endsWith('"'))) {
        rawVal = rawVal.substring(1, rawVal.length - 1);
      }
      valueTarget = rawVal;
    }

    final queryLower = queryToSearch.toLowerCase();
    final valueLower = valueTarget?.toLowerCase();
    final matches = <Element>[];
    final bestElements = <Element>[];
    Element? bestMatch;
    int bestPriority = -1; // Higher is better
    bool bestHittable = false;
    bool foundExact = false;

    void evaluateElement(Element element) {
      if (foundExact) return;

      final widget = element.widget;
      final typeName = typeNameOf(widget);
      final rawKeyObj = widget.key;
      final widgetKey = rawKeyObj?.toString();
      final cleanKey = rawKeyObj == null
          ? null
          : _extractCleanKey(rawKeyObj, widgetKey);
      final id = _extractIdentifier(widget);
      // Hit-testing is the expensive part: only do it for elements that match.
      bool? hittable;
      bool isHittable() => hittable ??= HitTestUtils.isElementHittable(element);

      // Visible (hittable) elements win ties, so a widget on the route or
      // dialog underneath never beats the one the user actually sees.
      // Filter matched candidates, never entire subtrees. A hidden duplicate
      // must not mask a visible match elsewhere in the list.
      bool? accepted;
      bool allowed() =>
          targetIndex != null || (accepted ??= accept?.call(element) ?? true);
      void consider(int priority) {
        if (!allowed()) return;
        final hit = isHittable();
        final effective = priority + (hit ? 5 : 0);
        if (effective > bestPriority) {
          bestMatch = element;
          bestPriority = effective;
          bestHittable = hit;
          bestElements
            ..clear()
            ..add(element);
        } else if (effective == bestPriority) {
          bestElements.add(element);
        }
        matches.add(element);
      }

      // Priority 100: Exact Key Match or Semantics Identifier Match
      if (widgetKey != null || cleanKey != null || id != null) {
        final keyMatches =
            widgetKey == queryToSearch ||
            widgetKey == "['$queryToSearch']" ||
            widgetKey == "[<'$queryToSearch'>]" ||
            (cleanKey != null && cleanKey == queryToSearch);
        final idMatches = id != null && id == queryToSearch;

        if ((keyMatches || idMatches) && allowed()) {
          consider(keyMatches ? 100 : 98);
          if (!unique && targetIndex == null && isHittable()) {
            foundExact = true;
            return;
          }
        }
      }

      // Priority 96 / 90: Structured Semantic Selector (e.g.
      // ElevatedButton['Sign In']): the exact value beats a substring even
      // when the substring match is the visible one (+5).
      if (typeTarget != null &&
          (targetIndex != null || unique || bestPriority < 96 + 5)) {
        if (_isMatchingType(typeName, typeTarget)) {
          if (valueTarget == null || valueTarget.isEmpty) {
            consider(90);
          } else {
            final label = _describeDescendants(element);
            final text = label.text.toLowerCase();
            final value = valueLower!;
            final ownLabel = tooltipMessage(widget)?.toLowerCase();
            // A selector's value can name a widget by the key the app wrote
            // (TextField['checkout_name']), not only by its visible label.
            final keyMatches =
                (cleanKey != null && cleanKey.toLowerCase() == value) ||
                (id != null && id.toLowerCase() == value);

            if (keyMatches) {
              consider(97); // Higher than label match (96) so exact key wins
            } else if (ownLabel == value ||
                (text == value && !label.glyphOnly)) {
              consider(96);
            } else if (text == value) {
              // Only an icon's name: IconButton['settings'] on a button
              // without a tooltip, beaten by a real label.
              consider(93);
            } else if (partial && text.contains(value)) {
              consider(90);
            }
          }
        }
      }

      // Priority 80: Clickable Button Text Match
      if (_isButtonOrClickable(typeName) &&
          (targetIndex != null ||
              bestPriority < 80 + 5 ||
              (forTap && bestPriority == 80 + 5))) {
        final label = _describeDescendants(element);
        final text = label.text.toLowerCase();
        if (label.glyphOnly) {
          // Only an icon's name ("menu" for Icons.menu): a weak label, so
          // any real text or tooltip that matches wins over it.
          if (text == queryLower) consider(67);
        } else if (text == queryLower) {
          consider(80);
        } else if (partial &&
            text.contains(queryLower) &&
            // A wrapper around other controls (a tap-to-dismiss detector
            // over the whole page) holds every label on screen: tapping its
            // centre would press whatever happens to be there.
            !_wrapsOtherControls(element)) {
          consider(69);
        }
      }

      // Priority 75: a text field's label / hint / placeholder. The label is a
      // sibling of the input, so resolving to the label Text would leave
      // enter_text without a field and make tap_widget report it covered.
      // By type name as well: an app built on the separate material_ui /
      // cupertino_ui packages has its own TextField class, which `is` from
      // flutter/material does not match.
      if ((targetIndex != null || unique || bestPriority < 75 + 5) &&
          (widget is TextField ||
              widget is CupertinoTextField ||
              typeName == 'TextField' ||
              typeName == 'CupertinoTextField')) {
        final names = widget is TextField
            ? fieldNames(widget.decoration)
            : widget is CupertinoTextField
            ? [widget.placeholder]
            : _otherLibraryFieldNames(widget);
        if (names.any((n) => n != null && n.toLowerCase() == queryLower) ||
            // The name the tappable list gives the field: every text it
            // shows, which also covers a label or hint passed as a widget.
            _sameWords(_describeDescendants(element).text, queryLower)) {
          consider(75);
        }
      }

      // Priority 70 / 60: Text / RichText / EditableText Direct Match
      if (targetIndex != null || bestPriority < 70 + 5) {
        if (widget is Text && widget.data != null) {
          final lower = widget.data!.toLowerCase();
          if (lower == queryLower) {
            consider(70);
          } else if (partial &&
              (targetIndex != null || bestPriority < 60 + 5) &&
              lower.contains(queryLower)) {
            consider(60);
          }
        } else if (widget is RichText) {
          final lower = widget.text.toPlainText().toLowerCase();
          if (lower == queryLower) {
            consider(70);
          } else if (partial &&
              (targetIndex != null || bestPriority < 60 + 5) &&
              lower.contains(queryLower)) {
            consider(60);
          }
        } else if (partial &&
            widget is EditableText &&
            !widget.obscureText &&
            (targetIndex != null || bestPriority < 60 + 5)) {
          if (widget.controller.text.toLowerCase().contains(queryLower)) {
            consider(60);
          }
        }
      }

      // Priority 50: Tooltip / Semantics
      final tooltip = tooltipMessage(widget);
      if ((targetIndex != null || bestPriority < 57 + 5) && tooltip != null) {
        final message = tooltip.toLowerCase();
        if (message == queryLower) {
          consider(57);
        } else if (partial &&
            (targetIndex != null || bestPriority < 50 + 5) &&
            message.contains(queryLower)) {
          consider(50);
        }
      }

      // Its screen reader label: Checkbox(semanticLabel:) builds one, as
      // do Image and Semantics(label:) around a custom control.
      // An exact checkbox label beats a tappable enclosing card, whose
      // descendant text also contains the checkbox label.
      if (widget is Semantics &&
          (targetIndex != null || bestPriority < 86 + 5)) {
        final label = widget.properties.label?.toLowerCase();
        if (label == queryLower) {
          consider(_semanticToggle(widget) ? 86 : 57);
        } else if (partial &&
            (targetIndex != null || bestPriority < 50 + 5) &&
            (label?.contains(queryLower) ?? false)) {
          consider(50);
        }
      }

      // Priority 40: Type Exact Match
      if ((targetIndex != null || bestPriority < 40 + 5) &&
          typeName.toLowerCase() == queryLower) {
        consider(40);
      }

      // Continue single-pass traversal if not already resolved by exact key
      if (!foundExact) {
        element.visitScreenChildren(evaluateElement);
      }
    }

    evaluateElement(root);

    if (targetIndex != null) {
      if (targetIndex >= 0 && targetIndex < matches.length) {
        final selected = matches[targetIndex];
        lastMatchHittable = false;
        return accept == null || accept(selected) ? selected : null;
      }
      lastMatchHittable = false;
      return null;
    }

    // Substring-only tiers (90 Type['value'], 69 button text, 60 text,
    // 50 tooltip, ±5 boost):
    // several different texts contain the query, so any pick is a guess.
    final raw = bestPriority >= 5 && bestMatch != null && bestHittable
        ? bestPriority - 5
        : bestPriority;
    if (forTap && raw == 80 && bestHittable && bestElements.length > 1) {
      // A single Material button also builds an InkWell and a gesture
      // detector with the same label. Count separate branches only.
      final candidates = bestElements.toSet();
      final buttons = candidates.where((element) {
        var nested = false;
        element.visitAncestorElements((parent) {
          nested = candidates.contains(parent);
          return !nested;
        });
        return !nested;
      }).toList();
      if (buttons.length > 1) {
        final keys = buttons
            .map((e) => extractCleanKey(e.widget.key))
            .whereType<String>()
            .take(5)
            .join(', ');
        lastAmbiguity =
            '"$cleanQuery" matches ${buttons.length} controls. '
            'Use a unique key${keys.isEmpty ? '' : ' ($keys)'}.';
        lastMatchHittable = false;
        return null;
      }
    }
    if (unique && bestElements.toSet().length > 1) {
      lastAmbiguity =
          '"$cleanQuery" matches multiple widgets. Use a unique key.';
      lastMatchHittable = false;
      return null;
    }
    final substringOnly = raw == 90 || raw == 69 || raw == 60 || raw == 50;
    // Even several substring hits can be hiding an exact off-screen row.
    lastMatchPartial = substringOnly && bestMatch != null;
    final bestTexts = substringOnly
        ? {for (final e in bestElements) _labelOf(e)}
        : const <String>{};
    if (bestTexts.length > 1) {
      lastAmbiguity =
          '"$cleanQuery" matches several widgets: '
          '${bestTexts.take(5).map((t) => '"$t"').join(', ')}. '
          'Use the exact text, a key, or a Type[\'text\'] selector.';
      lastMatchHittable = false;
      return null;
    }
    lastMatchHittable = bestMatch != null && bestHittable;
    return bestMatch;
  }

  /// Fast Bigram Dice similarity calculator with early length cutoff and substring ratio check.
  static double calculateSimilarity(String s1, String s2) {
    final a = s1.trim().toLowerCase();
    final b = s2.trim().toLowerCase();
    if (a == b) return 1.0;
    if (a.isEmpty || b.isEmpty) return 0.0;

    final minLen = a.length < b.length ? a.length : b.length;
    final maxLen = a.length > b.length ? a.length : b.length;

    // If one contains the other and they are close in length (>= 60% overlap ratio)
    if ((a.contains(b) || b.contains(a)) && (minLen / maxLen >= 0.6)) {
      return 0.85;
    }

    // Fast length pre-filter: if difference is too large, similarity cannot exceed 0.65
    final lenDiff = (a.length - b.length).abs();
    if (lenDiff > 10 || (minLen / maxLen < 0.3)) return 0.0;

    final Set<String> bigramsA = {};
    for (int i = 0; i < a.length - 1; i++) {
      bigramsA.add(a.substring(i, i + 2));
    }
    final Set<String> bigramsB = {};
    for (int i = 0; i < b.length - 1; i++) {
      bigramsB.add(b.substring(i, i + 2));
    }
    if (bigramsA.isEmpty || bigramsB.isEmpty) return 0.0;
    final intersection = bigramsA.intersection(bigramsB).length;
    return (2.0 * intersection) / (bigramsA.length + bigramsB.length);
  }

  /// Collects top visible actionable targets (buttons, inputs, key names) on screen.
  /// Used to provide actionable suggestions to AI agents when an element is not found.
  static List<String> getAvailableActionableTargets({int limit = 12}) {
    final root = WidgetsBinding.instance.rootElement;
    if (root == null) return [];

    // What can be tapped first, by the name tap_widget accepts; then other
    // widgets the app keyed (a card to scope a search to).
    final suggestions = <String>{
      for (final e in getInteractiveElements())
        (e['key'] ?? e['text'] ?? e['type']) as String,
    };
    void collect(Element element) {
      if (suggestions.length >= limit) return;
      final key = _userKey(element);
      if (key != null && key.isNotEmpty) suggestions.add(key);
      element.visitScreenChildren(collect);
    }

    if (suggestions.length < limit) collect(root);
    return suggestions.take(limit).toList();
  }

  /// Finds an [Element] by Key string.
  /// What a Material text field can be called: its label, its hint, and the
  /// two together in either order, which is how get_interactive_elements
  /// and get_app_summary show an empty field that has both ("0.00 Liters").
  static List<String?> fieldNames(InputDecoration? decoration) {
    final label = decoration?.labelText;
    final hint = decoration?.hintText;
    return [
      label,
      hint,
      if (label != null && hint != null) ...['$hint $label', '$label $hint'],
    ];
  }

  /// [fieldNames] for a TextField of the separate material_ui / cupertino_ui
  /// packages: other classes with the same fields.
  static List<String?> _otherLibraryFieldNames(Widget field) {
    try {
      final dynamic f = field;
      if (isNamed(field, 'CupertinoTextField')) {
        return [f.placeholder as String?];
      }
      final dynamic decoration = f.decoration;
      final label = decoration?.labelText as String?;
      final hint = decoration?.hintText as String?;
      return [
        label,
        hint,
        if (label != null && hint != null) ...['$hint $label', '$label $hint'],
      ];
    } catch (_) {
      return const [];
    }
  }

  /// Text assertions include field values (also used by SelectableText).
  /// Keep them separate from action selectors and never match a secret.
  static bool hasVisibleText(
    String expected, {
    required bool exact,
    bool Function(Element) accept = HitTestUtils.isElementVisible,
  }) {
    var found = false;
    void visit(Element element) {
      if (found) return;
      final text = switch (element.widget) {
        Text(:final data) => data,
        RichText(:final text) => text.toPlainText(),
        EditableText(:final controller, obscureText: false) => controller.text,
        _ => null,
      };
      if (text != null &&
          (exact ? text == expected : text.contains(expected)) &&
          accept(element)) {
        found = true;
        return;
      }
      element.visitScreenChildren(visit);
    }

    final root = WidgetsBinding.instance.rootElement;
    if (root != null) visit(root);
    return found;
  }

  /// The on-stage text inputs at or under [element]. One means [element]
  /// names a field; several mean it is a container and typing into "its"
  /// field would be a guess.
  static List<EditableTextState> fieldsUnder(Element element) {
    final fields = <EditableTextState>[];
    void find(Element e) {
      if (e is StatefulElement && e.state is EditableTextState) {
        fields.add(e.state as EditableTextState);
        return;
      }
      e.visitOnstageChildren(find);
    }

    find(element);
    return fields;
  }

  static Element? findElementByKey(String keyString) {
    final root = WidgetsBinding.instance.rootElement;
    if (root == null) return null;
    Element? found;
    void search(Element element) {
      if (found != null) return;
      final widgetKey = element.widget.key?.toString();
      if (widgetKey == keyString ||
          widgetKey == "['$keyString']" ||
          widgetKey == "[<'$keyString'>]") {
        found = element;
        return;
      }
      element.visitScreenChildren(search);
    }

    search(root);
    return found;
  }

  /// Recursively counts all elements.
  static int countElements(Element element) {
    int count = 1;
    element.visitScreenChildren((child) {
      count += countElements(child);
    });
    return count;
  }

  static bool _isButtonOrClickable(String typeName) {
    // IconButtonTheme, ElevatedButtonTheme… only style their buttons.
    if (typeName.endsWith('Theme')) return false;
    return typeName.contains('Button') ||
        typeName == 'InkWell' ||
        typeName == 'GestureDetector' ||
        // The tappable list names a tab "Inventory Tab 3 of 5".
        typeName == 'NavigationDestination' ||
        typeName.contains('ListTile') ||
        typeName.contains('ActionChip') ||
        typeName.contains('IconButton');
  }

  /// Whether two or more separate controls lie under [element]: then it is
  /// a container, not the control a label names. One is not enough: a
  /// button is itself built from nested clickable widgets (IconButton over
  /// an InkWell).
  static bool _wrapsOtherControls(Element element) {
    var leaves = 0;
    // Returns whether a control was found at or under [e].
    bool visit(Element e) {
      if (leaves >= 2) return true;
      var inner = false;
      e.visitOnstageChildren((child) {
        if (visit(child)) inner = true;
      });
      final type = baseTypeNameOf(e.widget);
      final control = _isButtonOrClickable(type) || e.widget is EditableText;
      if (control && !inner) leaves++;
      return control || inner;
    }

    element.visitOnstageChildren(visit);
    return leaves >= 2;
  }

  static bool _isMatchingType(String elementTypeName, String targetType) {
    if (elementTypeName == targetType) return true;
    if (targetType == 'Button') return _isButtonOrClickable(elementTypeName);
    if (targetType == 'TextField' &&
        (elementTypeName == 'TextField' ||
            elementTypeName == 'TextFormField' ||
            elementTypeName == 'EditableText' ||
            elementTypeName == 'CupertinoTextField')) {
      return true;
    }
    // A list tile carries the key the app wrote while the control it builds
    // does not (CheckboxListTile holds Key('accept_terms'), its inner Checkbox
    // has none), so Checkbox['accept_terms'] must reach the tile.
    if ((targetType == 'Checkbox' && elementTypeName == 'CheckboxListTile') ||
        (targetType == 'Switch' && elementTypeName == 'SwitchListTile') ||
        (targetType == 'Radio' && elementTypeName == 'RadioListTile')) {
      return true;
    }
    return elementTypeName.endsWith(targetType);
  }

  static const Map<int, String> _commonIconNames = {
    0xe57f: 'settings',
    0xe567: 'search',
    0xf012d: 'search',
    0xe3dc: 'menu',
    0xe16a: 'close',
    0xe047: 'add',
    0xe156: 'check',
    0xe1bb: 'delete',
    0xe21a: 'edit',
    0xe092: 'arrow_back',
    0xe095: 'arrow_forward',
    0xe514: 'refresh',
    0xe3e3: 'more_vert',
    0xe3e1: 'more_horiz',
    0xe25b: 'favorite',
    0xe25c: 'favorite_border',
    0xe318: 'home',
    0xe491: 'person',
    0xe580: 'share',
    0xe44f: 'notifications',
    0xe59c: 'shopping_cart',
    0xe6c5: 'visibility',
    0xe6c6: 'visibility_off',
    0xe52f: 'send',
    0xe33c: 'info',
    0xe306: 'help',
    0xe5f9: 'star',
    0xe2c7: 'filter_list',
    0xe158: 'check_box',
    0xe159: 'check_box_outline_blank',
    0xe3ab: 'lock',
    0xe3ac: 'lock_open',
    0xe3a8: 'location_on',
    0xe199: 'content_copy',
    0xe204: 'done',
    0xe205: 'done_all',
  };

  static String _resolveIconName(IconData icon) {
    final known = _commonIconNames[icon.codePoint];
    if (known != null) return known;
    return 'Icon#${icon.codePoint.toRadixString(16)}';
  }

  static String _extractDescendantText(
    Element element, {
    Set<Element> skip = const {},
  }) => _describeDescendants(element, skip: skip).text;

  /// The same words in any order, ignoring case: a field's hint and label
  /// come out in tree order, which is not always the order they read in.
  static bool _sameWords(String a, String b) {
    List<String> words(String s) =>
        s
            .toLowerCase()
            .split(_whitespacePattern)
            .where((w) => w.isNotEmpty)
            .toList()
          ..sort();
    final x = words(a);
    final y = words(b);
    if (x.isEmpty || x.length != y.length) return false;
    for (var i = 0; i < x.length; i++) {
      if (x[i] != y[i]) return false;
    }
    return true;
  }

  /// A widget's own label for ambiguity messages: a Tooltip's message,
  /// otherwise the text under it.
  static String _labelOf(Element element) {
    final w = element.widget;
    return tooltipMessage(w) ?? _extractDescendantText(element);
  }

  /// The text under [element], leaving out the subtrees in [skip];
  /// `glyphOnly` when it is only icon names.
  static ({String text, bool glyphOnly}) _describeDescendants(
    Element element, {
    Set<Element> skip = const {},
  }) {
    // Ordered and de-duplicated: widgets like NavigationDestination render
    // their label twice (text + tooltip).
    final parts = <String>{};
    // Glyph names ("delete", "add") only label icon-only widgets; next to a
    // tooltip or text they'd just repeat it ("Delete delete").
    final iconNames = <String>{};
    void add(String? t) {
      final v = t?.trim();
      if (v != null && v.isNotEmpty) parts.add(v);
    }

    // [fromApp]: below a widget the app created. Semantics labels count
    // only there (Checkbox(semanticLabel:), Semantics(label:) in app code),
    // not the framework's own ("Dismiss" on a drawer's scrim).
    void extract(Element e, [bool fromApp = false]) {
      if (skip.contains(e)) return;
      final w = e.widget;
      fromApp = fromApp || debugIsWidgetLocalCreation(w);
      if (w is Text) {
        add(w.data ?? w.textSpan?.toPlainText());
        return;
      } else if (w is RichText) {
        add(w.text.toPlainText());
        return;
      } else if (w is Semantics && fromApp) {
        add(w.properties.label);
      } else if (tooltipMessage(w) case final message?) {
        add(message);
      } else if (w is IconButton) {
        add(w.tooltip);
      } else if (w is Icon) {
        // Only meaningful names; unknown glyphs would just add "Icon#e5d2" noise.
        if (w.semanticLabel != null) {
          add(w.semanticLabel);
        } else if (w.icon != null) {
          final name = _resolveIconName(w.icon!);
          if (!name.startsWith('Icon#')) iconNames.add(name);
        }
        return; // its child RichText is just the private-use glyph character
      }
      e.visitScreenChildren((c) => extract(c, fromApp));
    }

    extract(element);
    return parts.isEmpty
        ? (text: iconNames.join(' '), glyphOnly: iconNames.isNotEmpty)
        : (text: parts.join(' '), glyphOnly: false);
  }

  static String? _computeSemanticSelector(
    Element element, {
    String? typeName,
    String? knownText,
  }) {
    final widget = element.widget;
    final type = typeName ?? typeNameOf(widget);

    if (_isButtonOrClickable(type)) {
      final text = knownText ?? _extractDescendantText(element);
      if (text.isNotEmpty) {
        final cleanText = text.length > 25
            ? '${text.substring(0, 25)}...'
            : text;
        return "$type['$cleanText']";
      }
      return type;
    }

    if (type == 'TextField' ||
        type == 'TextFormField' ||
        type == 'EditableText') {
      final text = _extractDescendantText(element);
      if (text.isNotEmpty) {
        return "$type['$text']";
      }
      return type;
    }

    if (widget is Text) {
      final text =
          (knownText ?? widget.data ?? widget.textSpan?.toPlainText() ?? '')
              .trim();
      if (text.isNotEmpty) {
        final cleanText = text.length > 25
            ? '${text.substring(0, 25)}...'
            : text;
        return "Text['$cleanText']";
      }
      return null;
    }

    final msg = tooltipMessage(widget);
    if (msg != null && msg.isNotEmpty) {
      return "Tooltip['$msg']";
    }

    return null;
  }

  static bool _isTransparentLayoutWrapper(String type) {
    return type == 'Padding' ||
        type == 'SizedBox' ||
        type == 'ColoredBox' ||
        type == 'DecoratedBox' ||
        type == 'ConstrainedBox' ||
        type == 'Align' ||
        type == 'Center' ||
        type == 'RepaintBoundary' ||
        type == 'Semantics' ||
        type == 'DefaultTextStyle' ||
        type == 'MediaQuery' ||
        type == 'Theme' ||
        type == 'InheritedTheme' ||
        type == 'FocusScope' ||
        type == 'Actions' ||
        type == 'Shortcuts';
  }

  static Map<String, dynamic>? _elementToJson(
    Element element,
    int currentDepth,
    int maxDepth, {
    bool compact = true,
  }) {
    final widget = element.widget;
    final typeName = typeNameOf(widget);
    final keyStr = widget.key?.toString();

    // Early Depth Exit: immediately short-circuit if maxDepth reached
    if (currentDepth >= maxDepth) {
      return {'type': typeName, 'key': ?keyStr, 'truncated': true};
    }

    final List<Map<String, dynamic>> children = [];
    element.visitScreenChildren((child) {
      final childJson = _elementToJson(
        child,
        currentDepth + 1,
        maxDepth,
        compact: compact,
      );
      if (childJson != null) children.add(childJson);
    });

    // Scoped Direct Text Extraction: avoid deep descendant walk on layout wrappers
    String text = '';
    if (widget is Text) {
      text = widget.data ?? '';
    } else if (widget is RichText) {
      text = widget.text.toPlainText();
    } else if (tooltipMessage(widget) case final message?) {
      text = message;
    } else if (widget is EditableText) {
      text = widget.obscureText
          ? '•' * widget.controller.text.length
          : widget.controller.text;
    } else if (_isButtonOrClickable(typeName)) {
      text = _extractDescendantText(element);
    }

    final selector = _computeSemanticSelector(
      element,
      typeName: typeName,
      knownText: (widget is Text || _isButtonOrClickable(typeName))
          ? text
          : null,
    );

    // If compact mode is enabled, collapse intermediate single-child layout wrappers without keys
    if (compact && keyStr == null && _isTransparentLayoutWrapper(typeName)) {
      if (children.length == 1) {
        return children.first;
      } else if (children.isEmpty && text.isEmpty) {
        return null; // Prune empty leaf wrappers
      }
    }

    Map<String, dynamic>? layout;
    final ro = element.renderObject;
    if (ro is RenderBox && ro.hasSize) {
      final pos = ro.localToGlobal(Offset.zero);
      layout = {
        'x': pos.dx.round(),
        'y': pos.dy.round(),
        'w': ro.size.width.round(),
        'h': ro.size.height.round(),
      };
    }

    final result = <String, dynamic>{
      'type': typeName,
      'key': ?keyStr,
      'selector': ?selector,
      if (text.isNotEmpty) 'text': text,
      'layout': ?layout,
      if (children.isNotEmpty) 'children': children,
    };

    return result;
  }

  /// Maximum sample entries kept per added/removed/modified list in
  /// [diffWidgetTrees]. Counts are always exact; only the listed examples
  /// are capped, so a bulk list rebuild (e.g. 500 rows) reports its size
  /// instead of returning hundreds of unbounded strings.
  static const int defaultDiffSampleLimit = 8;

  /// Compares two widget tree snapshots and returns a minimal delta list
  /// containing only added, removed, or updated nodes (95% token savings).
  ///
  /// [sampleLimit] bounds how many example entries are included per
  /// category; `addedCount`/`removedCount`/`modifiedCount` always reflect
  /// the true totals even when the sample lists are truncated.
  static Map<String, dynamic> diffWidgetTrees(
    Map<String, dynamic> oldTree,
    Map<String, dynamic> newTree, {
    int sampleLimit = defaultDiffSampleLimit,
  }) {
    final added = <String>[];
    final removed = <String>[];
    final modified = <String>[];
    final moved = <String>[];

    final oldNodes = _flattenTree(oldTree);
    final newNodes = _flattenTree(newTree);

    for (final entry in newNodes.entries) {
      final oldNode = oldNodes[entry.key];
      if (oldNode == null) {
        added.add(entry.value.description);
      } else if (oldNode.description != entry.value.description) {
        modified.add(
          '${entry.value.label}: changed from "${oldNode.description}" to "${entry.value.description}"',
        );
      } else if (oldNode.layout != null && entry.value.layout != null) {
        final o = oldNode.layout!;
        final n = entry.value.layout!;
        final dx = n['x']! - o['x']!;
        final dy = n['y']! - o['y']!;
        final dw = n['w']! - o['w']!;
        final dh = n['h']! - o['h']!;
        if (dx != 0 || dy != 0 || dw != 0 || dh != 0) {
          final deltas = <String>[
            if (dx != 0) 'dx: ${dx > 0 ? '+$dx' : dx}px',
            if (dy != 0) 'dy: ${dy > 0 ? '+$dy' : dy}px',
            if (dw != 0) 'dw: ${dw > 0 ? '+$dw' : dw}px',
            if (dh != 0) 'dh: ${dh > 0 ? '+$dh' : dh}px',
          ];
          moved.add('${entry.value.label} shifted (${deltas.join(', ')})');
        }
      }
    }

    for (final entry in oldNodes.entries) {
      if (!newNodes.containsKey(entry.key)) {
        removed.add(entry.value.description);
      }
    }

    final totalChanges =
        added.length + removed.length + modified.length + moved.length;
    final truncated =
        added.length > sampleLimit ||
        removed.length > sampleLimit ||
        modified.length > sampleLimit ||
        moved.length > sampleLimit;

    return {
      'hasChanges': totalChanges > 0,
      'addedCount': added.length,
      'removedCount': removed.length,
      'modifiedCount': modified.length,
      'movedCount': moved.length,
      'added': added.take(sampleLimit).toList(),
      'removed': removed.take(sampleLimit).toList(),
      'modified': modified.take(sampleLimit).toList(),
      'moved': moved.take(sampleLimit).toList(),
      'truncated': truncated,
      if (truncated)
        'note':
            '$totalChanges total node changes — likely a bulk rebuild or scroll. '
            'Showing up to $sampleLimit samples per category; call get_widget_tree '
            'for full detail if the samples are not enough to confirm the change.',
    };
  }

  static Map<
    String,
    ({String label, String description, Map<String, int>? layout})
  >
  _flattenTree(Map<String, dynamic> node) {
    final result =
        <
          String,
          ({String label, String description, Map<String, int>? layout})
        >{};
    void traverse(Map<String, dynamic> current, String path) {
      final type = current['type']?.toString() ?? 'Widget';
      final key = current['key']?.toString();
      final text = current['text']?.toString();
      final selector = current['selector']?.toString();
      final value = current['value'];
      final rawLayout = current['layout'] as Map<String, dynamic>?;
      final layout = rawLayout != null
          ? {
              'x': (rawLayout['x'] as num?)?.toInt() ?? 0,
              'y': (rawLayout['y'] as num?)?.toInt() ?? 0,
              'w': (rawLayout['w'] as num?)?.toInt() ?? 0,
              'h': (rawLayout['h'] as num?)?.toInt() ?? 0,
            }
          : null;

      // Keys and semantic selectors are not guaranteed to be unique. Keep the
      // structural path in the identity so repeated list rows do not overwrite
      // one another in the diff map — but keep that path out of the
      // human-readable label; it's meaningless to a caller.
      final semanticIdentity = key ?? selector ?? type;
      final nodeIdentifier = '$path:$semanticIdentity';
      final nodeDescription =
          '$type${key != null ? '($key)' : ''}${text != null && text.isNotEmpty ? '["$text"]' : ''}'
          '${value != null ? ' = $value' : ''}';
      result[nodeIdentifier] = (
        label: semanticIdentity,
        description: nodeDescription,
        layout: layout,
      );

      final children = current['children'] as List?;
      if (children != null) {
        for (int i = 0; i < children.length; i++) {
          final child = children[i];
          if (child is Map<String, dynamic>) {
            traverse(child, '$path/$i');
          }
        }
      }
    }

    traverse(node, '0');
    return result;
  }

  /// Returns a concise, high-signal list of all interactive or text elements
  /// that are currently visible and hittable on screen.
  static List<Map<String, dynamic>> getInteractiveElements({
    bool includeSource = true,
  }) {
    final root = WidgetsBinding.instance.rootElement;
    if (root == null) return [];

    // Find real gesture handlers, remembering the nearest widget from the
    // app's own code (ListTile, ChoiceChip, NavigationDestination...) and
    // the framework widgets in between.
    final hits = <({Element primitive, Element? owner, List<Element> chain})>[];
    final path = <Element>[];
    // Only the outermost tap handler per owner counts: an InkWell's inner
    // GestureDetector is the same control.
    void visit(Element element, Element? owner, int ownerDepth, bool inHit) {
      final widget = element.widget;
      if (debugIsWidgetLocalCreation(widget)) {
        owner = element;
        ownerDepth = path.length;
        inHit = false;
      }
      path.add(element);
      if (!inHit &&
          _isGesturePrimitive(widget) &&
          HitTestUtils.isElementHittable(element)) {
        hits.add((
          primitive: element,
          owner: owner,
          chain: path.sublist(owner == null ? 0 : ownerDepth + 1),
        ));
        // A drag surface can hold separate tap controls (the drawer's scrim).
        inHit = !_isDragOnly(widget);
      }
      element.visitScreenChildren((c) => visit(c, owner, ownerDepth, inHit));
      path.removeLast();
    }

    visit(root, null, 0, false);

    final perOwner = <Element, int>{};
    for (final h in hits) {
      if (h.owner != null) perOwner[h.owner!] = (perOwner[h.owner!] ?? 0) + 1;
    }

    // Report each handler under the app widget that owns it, so labels and
    // keys are the ones the developer wrote — unless that widget is a
    // container (Scaffold, AppBar, TabBar) holding several handlers or a
    // small control of its own: then under that control (DrawerButton) or
    // the handler itself, so the label isn't every text in the container.
    final targets = <Element>[];
    // Membership checks go here, not to the list: nested checks ask once
    // per element under every target, quadratic on a long list.
    final targetSet = <Element>{};
    for (final h in hits) {
      final owner = h.owner;
      Element? target;
      if (owner != null &&
          perOwner[owner] == 1 &&
          // An app widget above an Overlay (MaterialApp) only hosts what
          // is shown there — text selection handles, menus — it isn't it.
          !h.chain.any((e) => e.widget is Overlay) &&
          (_coversMostOf(h.primitive, owner) ||
              (!_isDragOnly(h.primitive.widget) &&
                  !h.chain.any(_isNamedControl)))) {
        target = owner;
      } else {
        target = h.chain.firstWhere(_isNamedControl, orElse: () => h.primitive);
        // Framework drag surfaces (drawer edge, scroll views) aren't targets.
        if (target == h.primitive && _isDragOnly(target.widget)) continue;
      }
      if (targetSet.add(target)) targets.add(target);
    }

    final elements = <Map<String, dynamic>>[];
    final byRect = <String, int>{};
    final scrollRects = <ScrollableState, Rect?>{};
    for (final target in targets) {
      final ro = target.renderObject;
      if (ro is! RenderBox || !ro.hasSize) continue;
      final key = _userKey(target);
      // Single pass: extract descendant text while skipping any nested target
      // subtrees and noting whether any nested target existed.
      final extracted = _extractTextSkippingTargets(target, targetSet);
      // A handler around the whole screen with the screen's controls inside
      // it (tap outside to dismiss the keyboard, an idle timer) is not one
      // of them: listed, it came first with every loose text on the screen
      // as its label ("Tab 1 of 8 Tab 2 of 8 … TODAY'S REVENUE …").
      if (key == null && extracted.hasNested && _coversTheView(ro)) continue;
      final isBuiltinToggle = _isToggle(target.widget);
      final semanticToggle = isBuiltinToggle
          ? null
          : _wrapperSemanticsToggle(target);
      final isToggle = isBuiltinToggle || semanticToggle != null;
      var text = extracted.text;
      if (text.isEmpty) text = _wrapperSemanticsLabel(target) ?? '';
      if (text.isEmpty && isToggle) text = _nearbyLabel(target);
      if (key == null && text.isEmpty && extracted.hasNested) continue;
      // A framework handler with no key or text can't be addressed anyway.
      if (key == null &&
          text.isEmpty &&
          !debugIsWidgetLocalCreation(target.widget) &&
          !_isNamedControl(target)) {
        continue;
      }
      final pos = ro.localToGlobal(Offset.zero);
      final rect =
          '${pos.dx.round()},${pos.dy.round()},${ro.size.width.round()},${ro.size.height.round()}';
      final reportedType =
          semanticToggle != null && target.widget is GestureDetector
          ? semanticToggle.kind
          : typeNameOf(target.widget);
      final entry = <String, dynamic>{
        'type': reportedType,
        'key': ?key,
        if (text.isNotEmpty) 'text': text,
        if (isToggle)
          'state': ?(isBuiltinToggle
              ? toggleState(target.widget)
              : semanticToggle?.state),
        // A field's validation error, when one is shown.
        'fieldError': ?FormInspector.of(target, checkPending: false)?.shown,
        if (includeSource) 'source': ?_source(target),
        // Part of it is scrolled out of its list: scrolling shows it.
        if (_cutByScroll(target, ro, pos, scrollRects)) 'scrollClipped': true,
        'bounds': {
          'x': pos.dx.round(),
          'y': pos.dy.round(),
          'width': ro.size.width.round(),
          'height': ro.size.height.round(),
        },
      };
      final existing = byRect[rect];
      if (existing == null) {
        byRect[rect] = elements.length;
        elements.add(entry);
      } else if (key != null && elements[existing]['key'] == null) {
        elements[existing] = entry; // prefer the keyed widget
      }
    }
    return elements;
  }

  /// Controls another control lies over in part: a tap there reaches the
  /// other one. A small button placed on a card, content that scrolls out
  /// from under the button and pages below a menu or drawer are not reported.
  static List<Map<String, dynamic>> coveredControls() {
    final root = WidgetsBinding.instance.rootElement;
    if (root == null) return const [];
    final controls =
        <({Element element, Element owner, RenderBox box, Rect rect})>[];
    void visit(Element e, Element owner) {
      if (HitTestUtils.isRouteBelowTop(e.widget)) return;
      if (debugIsWidgetLocalCreation(e.widget)) owner = e;
      final ro = e.renderObject;
      if (_isGesturePrimitive(e.widget) &&
          !_isDragOnly(e.widget) &&
          ro is RenderBox &&
          isLaidOut(ro) &&
          !_coversTheView(ro)) {
        final rect = HitTestUtils.visibleBounds(e);
        // An InkWell and the detector inside it are one control.
        if (rect != null && controls.lastOrNull?.rect != rect) {
          controls.add((element: e, owner: owner, box: ro, rect: rect));
        }
      }
      e.visitScreenChildren((c) => visit(c, owner));
    }

    visit(root, root);
    // In reading order, only those that start above the end of this one.
    controls.sort((a, b) => a.rect.top.compareTo(b.rect.top));
    final found = <Map<String, dynamic>>[];
    for (var i = 0; i < controls.length; i++) {
      for (var j = i + 1; j < controls.length; j++) {
        if (controls[j].rect.top >= controls[i].rect.bottom) break;
        final overlap = controls[i].rect.intersect(controls[j].rect);
        if (overlap.width < 4 || overlap.height < 4) continue;
        final hit = _hitAt(overlap.center);
        final first = hit.contains(controls[i].box);
        if (first == hit.contains(controls[j].box)) continue;
        final top = controls[first ? i : j], under = controls[first ? j : i];
        final share =
            overlap.width *
            overlap.height /
            (under.rect.width * under.rect.height);
        if (share < 0.25 && !overlap.contains(under.rect.center)) continue;
        if (_scrollsAway(under.element) || !_reachable(under)) continue;
        found.add({
          'target': _controlName(under.element, under.owner),
          'coveredBy': _controlName(top.element, top.owner),
          'percent': (share * 100).round(),
          'source': ?_source(under.owner),
          'coveredBySource': ?_source(top.owner),
        });
      }
    }
    return found;
  }

  static String _controlName(Element element, Element owner) {
    final text = _extractDescendantText(element);
    return text.isEmpty ? typeNameOf(owner.widget) : text;
  }

  static Set<Object> _hitAt(Offset position) {
    final view = primaryView;
    if (view == null) return const {};
    final result = HitTestResult();
    try {
      WidgetsBinding.instance.hitTestInView(result, position, view.viewId);
    } catch (_) {
      // A box a layout error left without a size asserts when it is asked.
      return const {};
    }
    return {for (final entry in result.path) entry.target};
  }

  /// Whether some part of it still takes a tap: nothing of a page under an
  /// open drawer or menu does.
  static bool _reachable(
    ({Element element, Element owner, RenderBox box, Rect rect}) c,
  ) {
    final r = c.rect.deflate(2);
    return [
      r.topLeft,
      r.topRight,
      r.bottomLeft,
      r.bottomRight,
      r.centerLeft,
      r.centerRight,
      r.center,
    ].any((p) => _hitAt(p).contains(c.box));
  }

  static bool _scrollsAway(Element element) {
    for (
      var s = Scrollable.maybeOf(element);
      s != null;
      s = Scrollable.maybeOf(s.context)
    ) {
      final position = s.position;
      if (!position.hasContentDimensions ||
          position.maxScrollExtent > position.minScrollExtent) {
        return true;
      }
    }
    return false;
  }

  /// Single-pass equivalent of `findNested` + `_extractDescendantText(skip: nested)`.
  static ({String text, bool hasNested}) _extractTextSkippingTargets(
    Element target,
    Set<Element> targetSet,
  ) {
    final parts = <String>{};
    final iconNames = <String>{};
    var hasNested = false;
    void add(String? t) {
      final v = t?.trim();
      if (v != null && v.isNotEmpty) parts.add(v);
    }

    void extract(Element e, bool fromApp) {
      if (!identical(e, target) && targetSet.contains(e)) {
        hasNested = true;
        return;
      }
      final w = e.widget;
      fromApp = fromApp || debugIsWidgetLocalCreation(w);
      if (w is Text) {
        add(w.data ?? w.textSpan?.toPlainText());
        return;
      } else if (w is RichText) {
        add(w.text.toPlainText());
        return;
      } else if (w is Semantics && fromApp) {
        add(w.properties.label);
      } else if (tooltipMessage(w) case final message?) {
        add(message);
      } else if (w is IconButton) {
        add(w.tooltip);
      } else if (w is Icon) {
        if (w.semanticLabel != null) {
          add(w.semanticLabel);
        } else if (w.icon != null) {
          final name = _resolveIconName(w.icon!);
          if (!name.startsWith('Icon#')) iconNames.add(name);
        }
        return;
      }
      e.visitScreenChildren((c) => extract(c, fromApp));
    }

    extract(target, false);
    final text = parts.isEmpty ? iconNames.join(' ') : parts.join(' ');
    return (text: text, hasNested: hasNested);
  }

  /// Whether a scrollable around [element] cuts [box] at its scrolling edge.
  static bool _cutByScroll(
    Element element,
    RenderBox box,
    Offset pos,
    Map<ScrollableState, Rect?> scrollRects,
  ) {
    final r = pos & box.size;
    for (
      var s = Scrollable.maybeOf(element);
      s != null;
      s = Scrollable.maybeOf(s.context)
    ) {
      final state = s;
      final v = scrollRects.putIfAbsent(state, () {
        final vp = state.context.findRenderObject();
        if (vp is! RenderBox || !vp.hasSize) return null;
        return vp.localToGlobal(Offset.zero) & vp.size;
      });
      if (v == null) continue;
      final cut = s.position.axis == Axis.vertical
          ? r.top < v.top - 0.5 || r.bottom > v.bottom + 0.5
          : r.left < v.left - 0.5 || r.right > v.right + 0.5;
      if (cut) return true;
    }
    return false;
  }

  static String? _source(Element element) {
    if (!SourceLocator.available) return null;
    try {
      return SourceLocator.locationOf(element);
    } catch (_) {
      return null;
    }
  }

  /// Whether [box] takes up (nearly) all of the view it is in.
  static bool _coversTheView(RenderBox box) {
    final view = WidgetsBinding.instance.renderViews.firstOrNull;
    if (view == null) return false;
    final screen = view.size;
    if (screen.isEmpty) return false;
    return box.size.width * box.size.height >=
        0.9 * screen.width * screen.height;
  }

  /// A key the developer can pass back to a finder: not framework-internal
  /// ones (GlobalObjectKey, UniqueKey, LayoutId slots like
  /// `_ScaffoldSlot.body`, `StandardComponentType.drawerButton`).
  static String? _userKey(Element element) {
    final key = element.widget.key;
    if (key == null || key is GlobalKey || key is UniqueKey) return null;
    if (!debugIsWidgetLocalCreation(element.widget)) {
      // Framework widgets: only a plain string could have come from the app.
      return key is ValueKey && key.value is String
          ? key.value as String
          : null;
    }
    final value = key is ValueKey
        ? key.value
        : key is ObjectKey
        ? key.value
        : null;
    if (value != null &&
        value is! String &&
        value is! num &&
        typeNameOf(value).startsWith('_')) {
      return null;
    }
    return _extractCleanKey(key);
  }

  /// The handler fills most of [owner], so it is that widget's own tap area
  /// (a Card's InkWell), not one small control inside it.
  static bool _coversMostOf(Element primitive, Element owner) {
    final p = primitive.renderObject;
    final o = owner.renderObject;
    if (p is! RenderBox || o is! RenderBox || !p.hasSize || !o.hasSize) {
      return false;
    }
    return p.size.width * p.size.height * 4 >= o.size.width * o.size.height;
  }

  /// A GestureDetector that only handles drags (drawer edge, scrollables).
  static bool _isDragOnly(Widget w) =>
      w is GestureDetector &&
      w.onTap == null &&
      w.onTapDown == null &&
      w.onTapUp == null &&
      w.onLongPress == null &&
      w.onLongPressStart == null &&
      w.onDoubleTap == null &&
      w.onSecondaryTap == null;

  /// A public framework control a handler belongs to (DrawerButton,
  /// BackButton, IconButton, ListTile, Chip...).
  static bool _isNamedControl(Element e) {
    final name = baseTypeNameOf(e.widget);
    return !name.startsWith('_') &&
        (name.endsWith('Button') ||
            name.endsWith('ListTile') ||
            name.endsWith('Chip') ||
            _toggleNames.contains(name));
  }

  /// Controls that hold a value instead of a label. They used to be listed by
  /// their inner GestureDetector, with no text or state: "GestureDetector" next
  /// to a "Keep screen on" row said nothing about the switch it was.
  static const _toggleNames = {
    'Switch',
    'Checkbox',
    'Radio',
    'Slider',
    'RangeSlider',
    'CupertinoSwitch',
    'CupertinoCheckbox',
    'CupertinoRadio',
    'CupertinoSlider',
  };

  static bool _isToggle(Widget w) => _toggleNames.contains(baseTypeNameOf(w));

  /// A toggle's value as a person would say it, or null when it can't be read.
  static String? toggleState(Widget w) {
    final name = baseTypeNameOf(w);
    try {
      final dynamic c = w;
      if (name.endsWith('Switch')) return c.value == true ? 'on' : 'off';
      if (name.endsWith('Checkbox')) {
        final Object? v = c.value;
        return v == null ? 'mixed' : (v == true ? 'checked' : 'unchecked');
      }
      if (name.endsWith('Radio')) {
        return c.groupValue == c.value ? 'selected' : 'not selected';
      }
      if (name.endsWith('Slider') && name != 'RangeSlider') {
        return '${c.value}';
      }
    } catch (_) {
      // Another widget library's control without these fields.
    }
    return null;
  }

  /// The label a `Semantics` wrapper just above [element] gives it, or null.
  ///
  /// A design-system button labels itself that way (`Semantics(label: ...,
  /// excludeSemantics: true)` around the real button). While it shows a
  /// spinner it has no text below it, and was listed as "FilledButton" though
  /// a screen reader still said "Confirm sale".
  static String? _wrapperSemanticsLabel(Element element) {
    String? label;
    var depth = 0;
    element.visitAncestorElements((a) {
      if (++depth > 12) return false;
      final ro = a.renderObject;
      if (ro is RenderBox && ro.hasSize && _coversTheView(ro)) return false;
      final w = a.widget;
      if (w is Semantics) {
        final l = w.properties.label?.trim();
        if (l != null && l.isNotEmpty) {
          label = l;
          return false;
        }
      }
      return true;
    });
    return label;
  }

  /// Toggle kind and state from an ancestor `Semantics(toggled: ...)` or
  /// `Semantics(checked: ...)` wrapper, for custom design-system toggles whose
  /// tap target is an inner `GestureDetector` (e.g. `AppSwitch`).
  static ({String kind, String state})? _wrapperSemanticsToggle(
    Element element,
  ) {
    ({String kind, String state})? result;
    var depth = 0;
    element.visitAncestorElements((a) {
      if (++depth > 14) return false;
      final ro = a.renderObject;
      if (ro is RenderBox && ro.hasSize && _coversTheView(ro)) return false;
      final w = a.widget;
      if (w is Semantics) {
        final toggled = w.properties.toggled;
        if (toggled != null) {
          result = (kind: 'Switch', state: toggled ? 'on' : 'off');
          return false;
        }
        final checked = w.properties.checked;
        if (checked != null) {
          final state = w.properties.mixed == true
              ? 'mixed'
              : (checked ? 'checked' : 'unchecked');
          result = (kind: 'Checkbox', state: state);
          return false;
        }
      }
      return true;
    });
    return result;
  }

  /// The label a toggle sits next to: the text of its nearest ancestor that
  /// has some (a settings row), leaving the toggle itself out.
  static String _nearbyLabel(Element toggle) {
    var label = '';
    var depth = 0;
    toggle.visitAncestorElements((a) {
      if (++depth > 18) return false;
      final ro = a.renderObject;
      if (ro is RenderBox && ro.hasSize && _coversTheView(ro)) return false;
      final text = _extractDescendantText(a, skip: {toggle});
      if (text.isEmpty) return true;
      label = text.length > 60 ? '${text.substring(0, 60)}…' : text;
      return false;
    });
    return label;
  }

  /// Whether [w] is the framework widget called [name]: Flutter's own or the
  /// one of the same name in the separate material_ui package, which is
  /// another class with the same fields that `is` does not match.
  static bool isNamed(Widget w, String name) => baseTypeNameOf(w) == name;

  /// A Tooltip's message (see [isNamed]), else null.
  static String? tooltipMessage(Widget w) {
    if (w is Tooltip) return w.message;
    if (!isNamed(w, 'Tooltip')) return null;
    try {
      return (w as dynamic).message as String?;
    } catch (_) {
      return null;
    }
  }

  static bool _handlesAction(Element e) {
    final w = e.widget;
    if (w is ListTile) return w.onTap != null || w.onLongPress != null;
    return _isNamedControl(e) ||
        w is EditableText ||
        w is TextField ||
        w is TextFormField ||
        w is CupertinoTextField ||
        (w is GestureDetector && !_isDragOnly(w)) ||
        (w is InkResponse && w.onTap != null) ||
        (w is Semantics && w.properties.onTap != null);
  }

  /// The control that makes up [wrapper], for an app's own widget around one
  /// (`AppButton(key: ...)`, a NavigationDrawerDestination): it fills most of
  /// it and is under its center, where a tap on [wrapper] lands.
  static Element? innerControl(Element wrapper) {
    final box = wrapper.renderObject;
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    final center = box.localToGlobal(box.size.center(Offset.zero));
    Element? found;
    void visit(Element e) {
      if (found != null) return;
      final ro = e.renderObject;
      if (_handlesAction(e) &&
          _coversMostOf(e, wrapper) &&
          ro is RenderBox &&
          ro.attached &&
          ro.size.contains(ro.globalToLocal(center))) {
        found = e;
        return;
      }
      e.visitOnstageChildren(visit);
    }

    wrapper.visitOnstageChildren(visit);
    return found;
  }

  /// A control or one of its labels. Enabled state is checked separately.
  static bool isActionTarget(Element element) {
    if (_handlesAction(element)) return true;
    var found = false;
    element.visitAncestorElements((ancestor) {
      found = _handlesAction(ancestor);
      return !found && ancestor.widget is! Navigator;
    });
    return found;
  }

  /// Widgets that actually receive taps/text/drags.
  static bool _isGesturePrimitive(Widget w) =>
      w is InkResponse ||
      w is GestureDetector ||
      w is EditableText ||
      typeNameOf(w) == 'Checkbox' ||
      typeNameOf(w) == 'Switch' ||
      typeNameOf(w) == 'Radio' ||
      typeNameOf(w) == 'Slider';
}
