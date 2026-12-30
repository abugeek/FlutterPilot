part of '../../fp_sdk.dart';

typedef _Screen = ({String? route, Map<String, dynamic> tree});

/// Widget interaction and inspection service extensions.
///
/// Registers the following `ext.flutterpilot.*` service extensions:
/// - `tapWidget` — Tap a widget by key or semantic selector
/// - `enterText` — Enter text in a text field by key or semantic selector
/// - `scrollIntoView` — Scroll a widget into the visible viewport
/// - `doubleTapWidget` — Double-tap a widget by key or selector
/// - `longPressWidget` — Long-press a widget by key or selector
/// - `swipeWidget` — Swipe from a widget center in a direction
/// - `dragWidget` — Drag from one widget to another
/// - `clearTextField` — Clear a text field by key or selector
/// - `focusWidget` — Focus a widget by key or selector
/// - `toggleCheckbox` — Toggle a Checkbox/Switch/Radio
/// - `setSliderValue` — Set a Slider's value
/// - `getWidgetProperties` — Read semantic properties of a widget
/// - `inspectWidget` — The app source file:line that creates a widget;
///   with `layout`, constraints and sizes up its ancestors
/// - `getWidgetTree` — Capture the full widget tree as JSON
/// - `assertWidgetVisible` — Assert a widget exists and has layout
/// - `assertTextVisible` — Assert text is visible on screen
/// - `assertWidgetCount` — Assert count of widgets of a type
/// - `assertWidgetEnabled` — Assert a widget is enabled
/// - `assertWidgetDisabled` — Assert a widget is disabled
/// - `unfocusAll` — Remove focus from all widgets
extension _WidgetExtensions on FlutterPilot {
  static final KeyboardSimulator _keyboardSimulator = KeyboardSimulator();

  /// Tapping a widget behind a barrier or outside a clip would hit a
  /// different control and still appear to succeed.
  static ServiceExtensionResponse? _refuseIfCovered(
    Element element,
    String target,
  ) {
    if (HitTestUtils.isElementHittable(element)) return null;
    return ServiceExtensionResponse.error(
      ServiceExtensionResponse.extensionError,
      _coveredMessage(target, element),
    );
  }

  static ServiceExtensionResponse? _keyboardAt(double y) {
    final top = SoftKeyboard.topY;
    if (top == null || y < top) return null;
    return ServiceExtensionResponse.error(
      ServiceExtensionResponse.extensionError,
      'The on-screen keyboard covers this point. Tap the control by key '
      'to close the keyboard and resolve its position again.',
    );
  }

  static String _coveredMessage(String target, Element element) =>
      '"$target" is not tappable: ${HitTestUtils.missedHit(element)}.';

  static String _disabledMessage(String target) {
    // Usually the reason: the form it submits does not validate.
    final problems = FormInspector.problemsOnScreen();
    return '"$target" is disabled and cannot be tapped.'
        '${problems.isEmpty ? '' : ' Fields on screen that do not validate: ${problems.join('; ')}.'}';
  }

  static bool? _checkWidgetDisabled(Widget widget) {
    if (widget is Semantics) {
      final props = widget.properties;
      if (props.enabled != null &&
          (props.button == true || props.onTap != null)) {
        return props.enabled == false;
      }
    }

    if (widget is ButtonStyleButton) {
      return !widget.enabled;
    }
    // With no onPressed these IconButtons do their default action (pop the route, open
    // the drawer), so a null onPressed does not mean disabled.
    if (widget is CloseButton ||
        widget is BackButton ||
        widget is DrawerButton ||
        widget is EndDrawerButton) {
      return false;
    }
    if (widget is IconButton) {
      return widget.onPressed == null;
    }
    if (widget is CupertinoButton) {
      return !widget.enabled;
    }
    if (widget is Checkbox) return widget.onChanged == null;
    if (widget is CheckboxListTile) return widget.onChanged == null;
    if (widget is Switch) return widget.onChanged == null;
    if (widget is SwitchListTile) return widget.onChanged == null;
    if (widget is Slider) return widget.onChanged == null;
    if (widget is RangeSlider) return widget.onChanged == null;
    if (widget is CupertinoSwitch) return widget.onChanged == null;
    if (widget is CupertinoCheckbox) return widget.onChanged == null;
    if (widget is CupertinoSlider) return widget.onChanged == null;
    if (widget is ListTile && !widget.enabled) return true;
    if (widget is CupertinoTextField && !widget.enabled) return true;

    final type = baseTypeNameOf(widget);
    if (type.endsWith('Button')) {
      final dynamic dyn = widget;
      try {
        final enabled = dyn.enabled;
        if (enabled is bool) return !enabled;
      } catch (_) {}
      try {
        final onPressed = dyn.onPressed;
        var hasOther = false;
        try {
          hasOther = dyn.onLongPress != null;
        } catch (_) {}
        try {
          hasOther = hasOther || dyn.onTap != null;
        } catch (_) {}
        if (onPressed == null && !hasOther) return true;
        if (onPressed != null || hasOther) return false;
      } catch (_) {}
    }

    if (widget is TextField && widget.enabled == false) {
      return true;
    }
    if (widget is TextFormField && widget.enabled == false) {
      return true;
    }

    return null;
  }

  static bool _isElementDisabled(Element element) {
    final selfCheck = _checkWidgetDisabled(element.widget);
    if (selfCheck != null) return selfCheck;

    bool? foundState;
    element.visitAncestorElements((ancestor) {
      final w = ancestor.widget;
      if (w is ModalRoute || w is Navigator) return false;

      final check = _checkWidgetDisabled(w);
      if (check != null) {
        foundState = check;
        return false;
      }
      return true;
    });

    return foundState == true;
  }

  static const _visibilityModes = {'present', 'visible', 'actionable'};

  static bool _matchesVisibility(Element element, String mode) =>
      switch (mode) {
        'present' => true, // Still excludes hidden tabs and offstage routes.
        'visible' => HitTestUtils.isElementVisible(element),
        'actionable' =>
          HitTestUtils.isElementVisible(element) &&
              HitTestUtils.isElementHittable(element) &&
              _acts(element),
        _ => false,
      };

  static bool _acts(Element element) {
    final control = PilotWidgetInspector.isActionTarget(element)
        ? element
        : PilotWidgetInspector.innerControl(element);
    return control != null && !_isElementDisabled(control);
  }

  static Element? _findTarget(
    String target,
    String mode, {
    bool exact = false,
    bool unique = false,
  }) => PilotWidgetInspector.findElement(
    target,
    partial: !exact,
    unique: unique,
    accept: (e) => _matchesVisibility(e, mode),
  );

  static bool _hasText(String text, String mode, bool exact) =>
      PilotWidgetInspector.hasVisibleText(
        text,
        exact: exact,
        accept: (e) => _matchesVisibility(e, mode),
      );

  // Capture evidence synchronously at the failed check. Waiting for the
  // post-action screen can miss both short spinners and keyboard transitions.
  static String _missingKind(String target, String mode) {
    if (PilotWidgetInspector.lastAmbiguity != null) return 'ambiguous';
    // Text normally builds a RichText using the same RenderParagraph.
    // Count that paragraph once for diagnostics only. Two separate labels
    // must remain ambiguous, and action selection must never change.
    final labels = <RenderObject>{};
    final present = PilotWidgetInspector.findElement(
      target,
      partial: false,
      unique: true,
      accept: (e) {
        if (e.widget is! Text && e.widget is! RichText) return true;
        final box = e.renderObject;
        return box == null || labels.add(box);
      },
    );
    if (present == null) {
      return PilotWidgetInspector.lastAmbiguity != null
          ? 'ambiguous'
          : 'notFound';
    }
    if (mode != 'present' &&
        HitTestUtils.behindKeyboard(
          present,
          actionable: mode == 'actionable',
        )) {
      return 'keyboardCovered';
    }
    return mode == 'actionable' && HitTestUtils.isElementVisible(present)
        ? 'notActionable'
        : 'notVisible';
  }

  // A text assertion can match a label or an editable value. Inspect
  // those same candidates, without resolving text as a widget key.
  static String _missingTextKind(String text, String mode, bool exact) {
    if (mode != 'present' &&
        SoftKeyboard.isVisible &&
        PilotWidgetInspector.hasVisibleText(
          text,
          exact: exact,
          accept: (e) =>
              HitTestUtils.behindKeyboard(e, actionable: mode == 'actionable'),
        )) {
      return 'keyboardCovered';
    }
    return 'textNotVisible';
  }

  static String _observedKind(String kind) => switch (kind) {
    // An indeterminate indicator may animate for the life of a screen.
    // Keep concrete target evidence even while one is visible.
    'valueMismatch' ||
    'countMismatch' ||
    'enabledMismatch' => FlutterPilot._progressShowing() ? 'loading' : kind,
    _ => kind,
  };

  // Keep the extension error channel, including with older servers. A
  // requested envelope carries an enum separately from app-controlled text.
  static ServiceExtensionResponse _failedCheck(
    Map<String, String> parameters,
    String message,
    String kind,
  ) => ServiceExtensionResponse.error(
    ServiceExtensionResponse.extensionError,
    parameters['explainFailure'] == 'true'
        ? json.encode({
            'fpAssertion': 1,
            'failureKind': _observedKind(kind),
            'message': message,
          })
        : message,
  );

  // Verify the selected value only. Never use matching text elsewhere on
  // screen, and never echo expected or actual data in an error.
  static String? _valueMismatch(
    Element element,
    String target,
    String expected,
    String mode,
    bool exact,
  ) {
    // Static labels require the exact key on the Text itself. A parent's
    // descendants or a label-based finder must not prove a field value.
    final widget = element.widget;
    if (widget is Text &&
        widget.key is ValueKey<String> &&
        (widget.key! as ValueKey<String>).value == target &&
        widget.data != null) {
      final value = widget.data!;
      return (exact ? value == expected : value.contains(expected))
          ? null
          : 'Label value did not match.';
    }
    final fields = PilotWidgetInspector.fieldsUnder(element);
    if (fields.length != 1) {
      return 'Expected one text field, found ${fields.length}.';
    }
    final field = fields.single;
    if (field.widget.obscureText) return 'Cannot verify an obscured field.';
    if (!_matchesVisibility(field.context as Element, mode)) {
      return 'The text field is not $mode.';
    }
    final value = field.widget.controller.text;
    return (exact ? value == expected : value.contains(expected))
        ? null
        : 'Field value did not match.';
  }

  /// Set by [_tapTarget] when it closed the on-screen keyboard to reach its
  /// target; the tap response says so.
  static String? _tapNote;

  /// Finds [target] (waiting for the screen to settle, then scrolling to it)
  /// and taps it. Shared by tap_widget and execute_action_chain so both
  /// resolve targets the same way. [error] is set unless status is 'ok'.
  ///
  /// With [appearWithin], a target that is not there yet is waited for: the
  /// step before it in a chain may have opened a page that is still loading.
  ///
  /// [beforeTap] runs once the target is in view, right before the pointer.
  static Future<({String status, String? error})> _tapTarget(
    String target, {
    Map<String, String>? guard,
    _ActionTrace? trace,
    Duration appearWithin = Duration.zero,
    VoidCallback? beforeTap,
  }) async {
    trace?.stage('lookup');
    Element? lookup() => PilotWidgetInspector.findElement(target, forTap: true);
    var element = lookup();
    bool? cachedHittable =
        element != null && PilotWidgetInspector.lastMatchHittable ? true : null;
    bool isHittable(Element el) =>
        cachedHittable ??= HitTestUtils.isElementHittable(el);
    void resetElement(Element? next) {
      element = next;
      cachedHittable = next != null && PilotWidgetInspector.lastMatchHittable
          ? true
          : null;
    }

    // References never auto-scroll, dismiss a keyboard or resolve by label.
    // Once verified, the control receives its pointer before any await.
    if (guard != null &&
        (element == null ||
            PilotWidgetInspector.extractCleanKey(element!.widget.key) !=
                target ||
            !isHittable(element!) ||
            !_matchesGuard(target, guard))) {
      return (status: 'stale', error: _staleRef);
    }
    var scrolled = false;
    final scan = ScrollSimulator();
    // A partial text match on screen ("Item 3" in "Item 399") is used only
    // when no list holds an exact one.
    // The keyboard is not a fading barrier. For an exact match under it,
    // skip the barrier timeout and list search and resolve it again below.
    bool coveredByKeyboard() =>
        element != null &&
        !PilotWidgetInspector.lastMatchPartial &&
        SoftKeyboard.covers(element!);
    bool look() =>
        element == null ||
        PilotWidgetInspector.lastMatchPartial ||
        (!coveredByKeyboard() && !isHittable(element!));
    if (look()) {
      await FlutterPilot._waitForScreenSettled();
      resetElement(lookup());
      if (element != null &&
          !PilotWidgetInspector.lastMatchPartial &&
          !isHittable(element!) &&
          HitTestUtils.pointerBlock(element!) != null) {
        return (status: 'covered', error: _coveredMessage(target, element!));
      }
      if (element != null && !coveredByKeyboard() && !isHittable(element!)) {
        // A dismissing drawer/dialog barrier may still be fading out after
        // text positions stopped moving; wait briefly for it to clear.
        final deadline = DateTime.now().add(const Duration(milliseconds: 400));
        while (DateTime.now().isBefore(deadline) && !isHittable(element!)) {
          await InteractionManager.nextFrameOrPoll(
            const Duration(milliseconds: 40),
          );
          resetElement(lookup());
          if (element == null) break;
        }
      }
      // Refuse duplicate whole labels. For partial matches the exact row
      // may still be off screen ("Row 3" when "Row 398" and "Row 399" show).
      if (element == null &&
          PilotWidgetInspector.lastAmbiguity != null &&
          !PilotWidgetInspector.lastMatchPartial) {
        return (status: 'ambiguous', error: PilotWidgetInspector.lastAmbiguity);
      }
      if (element == null || PilotWidgetInspector.lastMatchPartial) {
        scrolled = await scan.search(target);
        resetElement(lookup());
        if (scan.blocked case final reason?) {
          return (
            status: 'covered',
            error: '"$target" is not tappable: $reason. ${scan.report}',
          );
        }
        if (!scan.allowPartial && PilotWidgetInspector.lastMatchPartial) {
          return (
            status: 'notFound',
            error: 'Exact match for "$target" unconfirmed. ${scan.report}',
          );
        }
      }
    }
    if (element == null && scan.allowPartial) {
      resetElement(await _awaitTarget(target, appearWithin, forTap: true));
    }
    if (element == null) {
      return (
        status: 'notFound',
        error: _makeWidgetNotFoundMessage(target, scan),
      );
    }

    RenderObject? ro = element!.renderObject;
    if (!coveredByKeyboard() &&
        (ro is! RenderBox ||
            !ro.hasSize ||
            !ro.attached ||
            !isHittable(element!))) {
      try {
        await Scrollable.ensureVisible(
          element!,
          duration: const Duration(milliseconds: 150),
          alignment: 0.5,
        );
        await InteractionManager.pumpAndSettleAdaptive();
        cachedHittable = null;
        ro = element!.renderObject;
        scrolled = true;
      } catch (_) {}
    }
    _tapNote = scan.report.isEmpty ? null : scan.report;
    // Under the on-screen keyboard: close it, as a user would, and look again.
    if ((ro is! RenderBox ||
            !ro.hasSize ||
            !ro.attached ||
            !isHittable(element!)) &&
        await SoftKeyboard.hide()) {
      _tapNote =
          'Closed the on-screen keyboard first: it covered "$target" '
          '(the field keeps focus).';
      final next = lookup();
      if (next == null && PilotWidgetInspector.lastAmbiguity != null) {
        return (status: 'ambiguous', error: PilotWidgetInspector.lastAmbiguity);
      }
      resetElement(next ?? element);
      if (!isHittable(element!)) {
        try {
          await Scrollable.ensureVisible(
            element!,
            duration: const Duration(milliseconds: 150),
            alignment: 0.5,
          );
          await InteractionManager.pumpAndSettleAdaptive();
          cachedHittable = null;
        } catch (_) {}
      }
      ro = element!.renderObject;
    }
    if (ro is! RenderBox || !ro.hasSize || !ro.attached) {
      return (status: 'noLayout', error: 'No layout for target: $target');
    }
    if (!isHittable(element!)) {
      return (status: 'covered', error: _coveredMessage(target, element!));
    }
    if (_isElementDisabled(element!)) {
      return (status: 'disabled', error: _disabledMessage(target));
    }
    if (scrolled) TestRecorder.addScroll(element!);
    TestRecorder.add('tap', element: element, data: {'target': target});
    if (beforeTap != null) {
      trace?.stage('diff');
      beforeTap();
    }
    trace?.stage('dispatch');
    await InteractionManager.tapAt(
      ro.localToGlobal(ro.size.center(Offset.zero)),
      label: target,
      onDispatched: trace == null ? null : () => trace.stage('settle'),
    );
    return (status: 'ok', error: null);
  }

  /// Double-taps or long-presses [target]. Shared by doubleTapWidget,
  /// longPressWidget, and executeActionChain.
  static Future<({String status, String? error, Map<String, dynamic>? after})>
  _performPointGesture(
    String target, {
    required String kind,
    Duration duration = const Duration(milliseconds: 600),
    Duration appearWithin = Duration.zero,
    bool collectAfter = true,
  }) async {
    var element = PilotWidgetInspector.findElement(target, forTap: true);
    element ??= await _awaitTarget(target, appearWithin, forTap: true);
    if (element == null) {
      return (
        status: 'notFound',
        error: _makeWidgetNotFoundMessage(target),
        after: null,
      );
    }
    final ro = element.renderObject;
    if (ro is! RenderBox || !ro.hasSize) {
      return (
        status: 'noLayout',
        error: 'No layout for widget: $target',
        after: null,
      );
    }
    if (!HitTestUtils.isElementHittable(element)) {
      return (
        status: 'covered',
        error: _coveredMessage(target, element),
        after: null,
      );
    }
    if (_isElementDisabled(element)) {
      return (status: 'disabled', error: _disabledMessage(target), after: null);
    }
    final pos = ro.localToGlobal(ro.size.center(Offset.zero));
    TestRecorder.add(kind, element: element);
    final routeBefore = collectAfter ? NavigationTracker.currentRoute : '';
    final treeBefore = collectAfter
        ? PilotWidgetInspector.captureWidgetTree()
        : const <String, dynamic>{};
    if (kind == 'doubleTap') {
      await InteractionManager.doubleTapAt(pos, label: target);
    } else {
      await InteractionManager.longPressAt(
        pos,
        duration: duration,
        label: target,
      );
    }
    if (!collectAfter) return (status: 'ok', error: null, after: null);
    final after = await _afterAction(
      routeBefore: routeBefore,
      treeBefore: treeBefore,
    );
    return (status: 'ok', error: null, after: after);
  }

  /// Swipes [target] in [direction] by [distance] logical pixels. Shared by
  /// swipeWidget and executeActionChain.
  static Future<
    ({
      String status,
      String? error,
      bool pullToRefresh,
      Map<String, dynamic>? after,
    })
  >
  _performSwipe(
    String target,
    String direction,
    double distance, {
    Duration appearWithin = Duration.zero,
    bool collectAfter = true,
  }) async {
    var element = PilotWidgetInspector.findElement(target);
    element ??= await _awaitTarget(target, appearWithin);
    if (element == null) {
      return (
        status: 'notFound',
        error: _makeWidgetNotFoundMessage(target),
        pullToRefresh: false,
        after: null,
      );
    }
    final ro = element.renderObject;
    if (ro is! RenderBox || !ro.hasSize) {
      return (
        status: 'noLayout',
        error: 'No layout for widget: $target',
        pullToRefresh: false,
        after: null,
      );
    }
    var start = ro.localToGlobal(ro.size.center(Offset.zero));
    // Pull to refresh: down in a RefreshIndicator whose list is at its top.
    final indicator = direction == 'down'
        ? element.findAncestorStateOfType<RefreshIndicatorState>()
        : null;
    final atTop = Scrollable.maybeOf(element)?.position.extentBefore == 0;
    final pullToRefresh = indicator != null && atTop;
    if (pullToRefresh && indicator.mounted) {
      final box = indicator.context.findRenderObject() as RenderBox?;
      if (box != null && box.hasSize) {
        start = Offset(start.dx, box.localToGlobal(Offset.zero).dy + 8);
        if (box.size.height * 0.85 > distance) {
          distance = box.size.height * 0.85;
        }
      }
    }
    final Offset end;
    switch (direction) {
      case 'up':
        end = start.translate(0, -distance);
      case 'down':
        end = start.translate(0, distance);
      case 'left':
        end = start.translate(-distance, 0);
      case 'right':
        end = start.translate(distance, 0);
      default:
        return (
          status: 'invalidParams',
          error: 'direction must be up|down|left|right',
          pullToRefresh: false,
          after: null,
        );
    }
    TestRecorder.add(
      'drag',
      element: element,
      data: {'dx': end.dx - start.dx, 'dy': end.dy - start.dy},
    );
    final routeBefore = collectAfter ? NavigationTracker.currentRoute : '';
    final treeBefore = collectAfter
        ? PilotWidgetInspector.captureWidgetTree()
        : const <String, dynamic>{};
    await InteractionManager.swipeFromTo(start, end);
    if (pullToRefresh) await _waitForRefresh();
    if (!collectAfter) {
      return (
        status: 'ok',
        error: null,
        pullToRefresh: pullToRefresh,
        after: null,
      );
    }
    final after = await _afterAction(
      routeBefore: routeBefore,
      treeBefore: treeBefore,
      watchQuiet: false,
    );
    return (
      status: 'ok',
      error: null,
      pullToRefresh: pullToRefresh,
      after: after,
    );
  }

  /// Types [text] into the field [target] resolves to (or the focused field
  /// when [target] is null/empty/'focused'), focusing it like a user would so
  /// a following press_key (Enter, Tab) reaches it. Shared by enter_text and
  /// execute_action_chain.
  static Future<({String status, String? error})> _enterTextInto(
    String? target,
    String text, {
    Duration appearWithin = Duration.zero,
    bool verifiedEdit = false,
    void Function(bool)? onRecordable,
    _ActionTrace? trace,
  }) async {
    trace?.stage('lookup');
    EditableTextState? field;
    final useFocused = target == null || target.isEmpty || target == 'focused';
    if (useFocused) {
      field = KeyboardSimulator.focusedEditable();
      if (field == null) {
        final root = WidgetsBinding.instance.rootElement;
        if (root != null) {
          final fields = PilotWidgetInspector.fieldsUnder(root);
          if (fields.length == 1) {
            field = fields.first;
          }
        }
      }
    } else {
      final scan = ScrollSimulator();
      var element = PilotWidgetInspector.findElement(target, forTap: true);
      if (element == null) {
        await FlutterPilot._waitForScreenSettled();
        element = PilotWidgetInspector.findElement(target, forTap: true);
      }
      if (element == null &&
          PilotWidgetInspector.lastAmbiguity != null &&
          !PilotWidgetInspector.lastMatchPartial) {
        return (status: 'ambiguous', error: PilotWidgetInspector.lastAmbiguity);
      }
      if (element == null || PilotWidgetInspector.lastMatchPartial) {
        await scan.search(target);
        element = PilotWidgetInspector.findElement(
          target,
          partial: scan.allowPartial,
          forTap: true,
        );
      }
      if (scan.allowPartial) {
        element ??= await _awaitTarget(target, appearWithin, forTap: true);
      }
      if (element == null) {
        return (
          status: 'notFound',
          error: _makeWidgetNotFoundMessage(target, scan),
        );
      }
      final fields = PilotWidgetInspector.fieldsUnder(element);
      // The target resolved to something that holds several fields (a form,
      // or a page-wide tappable whose label contains every text on it):
      // typing into the first one would be a guess.
      if (fields.length > 1) {
        return (
          status: 'ambiguousField',
          error:
              '"$target" matches a ${element.widget.runtimeType} that holds '
              '${fields.length} text fields, not one field. Name the field '
              'by its label or hint, or use a selector such as '
              "TextField['Email'].",
        );
      }
      field = fields.firstOrNull;
    }
    final state = field;
    if (state == null) {
      return (
        status: 'noTextField',
        error:
            'Could not find text input field for "${target ?? 'focused element'}".'
            '${_fieldsOnScreenHint()}',
      );
    }
    // TextField also sets EditableText.readOnly when disabled. Writing
    // the controller directly bypasses both protections.
    if (state.widget.readOnly) {
      return (
        status: 'readOnly',
        error: '"${target ?? 'Focused field'}" is disabled or read-only.',
      );
    }
    var sensitive =
        TestRecorder.privateField(state, target) ||
        Redaction.text(text) != text;
    _lastFieldObscured = sensitive;
    // A focused field in an exact edit + check batch doesn't need to
    // acquire focus again. Never trim the two frames *after* the edit:
    // dependent fields can be rebuilt by the first frame's callbacks.
    final ready =
        verifiedEdit &&
        !useFocused &&
        !_lastFieldObscured &&
        state.widget.focusNode.hasPrimaryFocus &&
        !PilotWidgetInspector.lastMatchPartial &&
        FlutterPilot._keyboardStable &&
        WidgetsBinding.instance.schedulerPhase == SchedulerPhase.idle &&
        !WidgetsBinding.instance.hasScheduledFrame &&
        HitTestUtils.isElementVisible(state.context as Element) &&
        FlutterPilot._routesSettled();
    if (!ready) {
      trace?.stage('dispatch');
      ReviewCondition.noteFieldFocus(state.widget.focusNode);
      state.widget.focusNode.requestFocus();
      trace?.stage('settle');
      await InteractionManager.pumpAndSettleAdaptive();
      if (!state.mounted) {
        return (status: 'notFound', error: 'Field was removed while focusing.');
      }
      if (state.widget.readOnly) {
        return (
          status: 'readOnly',
          error: 'Field became read-only while focusing.',
        );
      }
    }
    trace?.stage('dispatch');
    sensitive |= TestRecorder.privateField(state, target);
    final typed = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    try {
      state.userUpdateTextEditingValue(typed, SelectionChangedCause.keyboard);
    } catch (_) {
      state.updateEditingValue(typed);
    }
    // Writing the controller directly would bypass input formatters and
    // overwrite changes made by the app's onChanged handler.
    WidgetsBinding.instance.scheduleFrame();
    trace?.stage('settle');
    await InteractionManager.pumpAndSettleAdaptive();
    // On desktop and web a field that gains focus selects all its text, and
    // that lands after the value above: leave the cursor at the end, as
    // after typing (a following press_key backspace deletes one character).
    if (state.mounted) {
      if (state.textEditingValue.text != text) {
        return (
          status: 'valueChanged',
          error:
              'Field did not keep the requested text. Check input formatters or validation.',
        );
      }
      if (state.textEditingValue.selection != typed.selection) {
        state.updateEditingValue(
          state.textEditingValue.copyWith(selection: typed.selection),
        );
      }
    }
    sensitive |= TestRecorder.privateField(state, target);
    _lastFieldObscured = sensitive;
    onRecordable?.call(!sensitive);
    if (TestRecorder.active && state.mounted) {
      TestRecorder.add(
        'enterText',
        element: state.context as Element,
        field: true,
        data: TestRecorder.typed(text, obscured: sensitive),
      );
    }
    return (status: 'ok', error: null);
  }

  /// Toggles the Checkbox, Switch or Radio under [target] (or sets it to
  /// [value] when provided, reporting [alreadySet] when no tap was needed).
  static Future<({String status, String? error, bool alreadySet, bool? value})>
  _toggleTarget(String target, {bool? value, VoidCallback? beforeTap}) async {
    final element = PilotWidgetInspector.findElement(target, forTap: true);
    if (element == null) {
      return (
        status: 'notFound',
        error: _makeWidgetNotFoundMessage(target),
        alreadySet: false,
        value: null,
      );
    }
    final toggle = PilotWidgetInspector.toggleUnder(element);
    if (toggle == null) {
      return (
        status: 'notFound',
        error:
            'Expected one checkbox, switch or radio under "$target". '
            'Use the control label or key from get_interactive_elements.',
        alreadySet: false,
        value: null,
      );
    }
    if (value != null && PilotWidgetInspector.controlValue(toggle) == value) {
      return (status: 'ok', error: null, alreadySet: true, value: value);
    }
    if (_isElementDisabled(toggle)) {
      return (
        status: 'disabled',
        error: _disabledMessage(target),
        alreadySet: false,
        value: null,
      );
    }
    final box = toggle.renderObject;
    if (box is! RenderBox || !box.hasSize) {
      return (
        status: 'noLayout',
        error: 'Widget "$target" has no renderable box',
        alreadySet: false,
        value: null,
      );
    }
    if (!HitTestUtils.isElementHittable(toggle)) {
      return (
        status: 'covered',
        error: _coveredMessage(target, toggle),
        alreadySet: false,
        value: null,
      );
    }
    final center = box.localToGlobal(box.size.center(Offset.zero));
    beforeTap?.call();
    TestRecorder.add('tap', element: toggle, data: {'target': target});
    await InteractionManager.tapAt(center, label: target);
    if (value != null && toggle.mounted) {
      final actual = PilotWidgetInspector.controlValue(toggle);
      if (actual is bool && actual != value) {
        return (
          status: 'valueChanged',
          error: '"$target" is still $actual after tapping. Expected $value.',
          alreadySet: false,
          value: actual,
        );
      }
    }
    return (status: 'ok', error: null, alreadySet: false, value: value);
  }

  /// How long a chain step waits for a target the step before it may still
  /// be bringing on screen (a page that loads its content after opening).
  static const _chainStepAppearWithin = Duration(seconds: 3);

  /// Looks for [target] every frame until it is found or [within] has passed.
  static Future<Element?> _awaitTarget(
    String target,
    Duration within, {
    String? visibility,
    bool forTap = false,
    WaitErrorWatch? errors,
  }) async {
    Element? lookup() => visibility == null
        ? PilotWidgetInspector.findElement(target, forTap: forTap)
        : _findTarget(target, visibility);
    if (visibility != null) {
      final ready = lookup();
      if (ready != null) return ready;
    }
    if (within <= Duration.zero ||
        WidgetsBinding.instance.runtimeType.toString().contains('Test')) {
      return null;
    }
    final watch = Stopwatch()..start();
    while (watch.elapsed < within) {
      WidgetsBinding.instance.scheduleFrame();
      await SchedulerBinding.instance.endOfFrame.timeout(
        const Duration(milliseconds: 50),
        onTimeout: () {},
      );
      final element = lookup();
      if (element != null) return element;
      if (errors?.reason() != null) return null;
    }
    return null;
  }

  /// Whether the field the last [_enterTextInto] typed into hides its text.
  static bool _lastFieldObscured = false;

  /// What to echo back for text just typed: never a password.
  static String _echoText(String text) =>
      _lastFieldObscured ? '•' * text.length : text;

  /// Lists only show what is on screen; a control below the fold in a lazy
  /// list is not built yet, so "not found" may mean "not scrolled to".
  static const _offScreenHint =
      '\nIf it is below the fold, in a lazy list or on another page of a '
      'PageView it is not built yet: '
      'scroll_into_view(key: <exact text or key>) or gesture_widget(swipe) '
      'on the list, then retry.';

  static final _fieldType = RegExp(r'Text(Form)?Field|SearchBar|Editable');

  /// The text fields on screen, by the name enter_text takes, so a missed
  /// name is fixed on the next call (field logs: agents tapped around instead).
  static String _fieldsOnScreenHint() {
    final names = [
      for (final e in PilotWidgetInspector.getInteractiveElements())
        if (_fieldType.hasMatch(e['type'] as String))
          (e['key'] ?? e['text'] ?? e['type']) as String,
    ];
    if (names.isEmpty) return '\nNo text field is on screen.$_offScreenHint';
    return '\nText fields on screen:\n'
        '${names.map((n) => ' • "$n"').join('\n')}$_offScreenHint';
  }

  static String _makeWidgetNotFoundMessage(
    String target, [
    ScrollSimulator? scan,
  ]) {
    final ambiguity = PilotWidgetInspector.lastAmbiguity;
    if (ambiguity != null && ambiguity.contains('"${target.trim()}"')) {
      return ambiguity;
    }
    if (scan?.blocked case final reason?) {
      return '"$target" is not tappable: $reason. ${scan!.report}'.trim();
    }
    final report = scan?.report ?? '';
    if (report.isNotEmpty) {
      return 'Widget not found matching: "$target". $report';
    }
    final suggestions = PilotWidgetInspector.getAvailableActionableTargets();
    String didYouMean = '';
    if (suggestions.isNotEmpty) {
      double bestSim = 0.0;
      String? bestTarget;
      for (final s in suggestions) {
        final sim = PilotWidgetInspector.calculateSimilarity(target, s);
        if (sim > bestSim) {
          bestSim = sim;
          bestTarget = s;
        }
      }
      if (bestSim >= 0.55 && bestTarget != null) {
        didYouMean = 'Did you mean "$bestTarget"?\n';
      }
    }
    if (suggestions.isNotEmpty) {
      return 'Widget not found matching: "$target".\n'
          '$didYouMean'
          'HINT: Visible actionable targets on current screen:\n'
          '${suggestions.map((s) => ' • "$s"').join('\n')}\n'
          'Or call get_widget_tree() / get_interactive_elements() to inspect the UI hierarchy.'
          '$_offScreenHint';
    }
    return 'Widget not found matching: "$target". HINT: Call get_interactive_elements() or get_widget_tree() to inspect available widgets.'
        '$_offScreenHint';
  }

  /// After a pull to refresh, waits (up to [timeout]) until no progress
  /// indicator shows: the refresh's result is what the caller pulled for.
  /// With Android's clamping physics the indicator first animates into
  /// place and only then calls onRefresh, so a screen read right after the
  /// release still showed the old list (the response said "loading").
  static Future<void> _waitForRefresh({
    Duration timeout = const Duration(seconds: 5),
  }) async {
    if (WidgetsBinding.instance.runtimeType.toString().contains('Test')) {
      return;
    }
    final watch = Stopwatch()..start();
    var quietFrames = 0;
    while (watch.elapsed < timeout && quietFrames < 3) {
      await SchedulerBinding.instance.endOfFrame.timeout(
        const Duration(milliseconds: 50),
        onTimeout: () {},
      );
      quietFrames = FlutterPilot._progressShowing() ? 0 : quietFrames + 1;
    }
  }

  static _Screen _screenNow() => (
    route: NavigationTracker.currentRoute,
    tree: PilotWidgetInspector.captureWidgetTree(),
  );

  /// How long an action that changed nothing is watched for a late effect.
  static const _quietWatch = Duration(milliseconds: 300);

  /// What an action led to, read once the screen it led to has settled: the
  /// `postActionState` and the `delta` (route change and a capped
  /// widget-tree diff) every mutating extension returns, so the caller
  /// rarely needs a follow-up get_widget_tree or capture_screenshot.
  ///
  /// With [watchQuiet], an action that changed nothing is watched a little
  /// longer: navigation after a short request or a debounced setState lands
  /// after the screen first settles, and would otherwise read as a tap that
  /// did nothing. `quietMs` says how long it was watched.
  ///
  /// [lastTap] is the screen right before the last tap of an action with
  /// several parts: typing or scrolling before it is not that tap's effect.
  static Future<Map<String, dynamic>> _afterAction({
    required String? routeBefore,
    required Map<String, dynamic> treeBefore,
    _Screen? lastTap,
    bool watchQuiet = true,
    _ActionTrace? trace,
    Duration? settleTimeout,
    bool quickSettle = false,
  }) async {
    trace?.stage('settle');
    var post = await FlutterPilot.getPostActionState(
      previousRoute: routeBefore,
      settleTimeout: settleTimeout,
      quickSettle: quickSettle,
    );
    trace?.stage('diff');
    final from = lastTap ?? (route: routeBefore, tree: treeBefore);
    var tree = PilotWidgetInspector.captureWidgetTree();
    bool quiet() =>
        NavigationTracker.currentRoute == from.route &&
        PilotWidgetInspector.diffWidgetTrees(from.tree, tree)['hasChanges'] !=
            true;
    int? quietMs;
    final isTest = FlutterPilot._isTestBinding;
    final effectiveQuietWatch = quickSettle
        ? const Duration(milliseconds: 100)
        : _quietWatch;
    if (watchQuiet && !isTest && quiet()) {
      trace?.stage('quiet');
      final watch = Stopwatch()..start();
      var frameDirty = false;
      void armFrameHook() {
        SchedulerBinding.instance.addPostFrameCallback((_) {
          frameDirty = true;
        });
      }

      armFrameHook();
      while (watch.elapsed < effectiveQuietWatch && quiet()) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        final routeChanged = NavigationTracker.currentRoute != from.route;
        if (!frameDirty && !routeChanged) {
          continue;
        }
        frameDirty = false;
        armFrameHook();
        trace?.stage('diff');
        tree = PilotWidgetInspector.captureWidgetTree();
        trace?.stage('quiet');
      }
      if (quiet()) {
        quietMs = watch.elapsedMilliseconds;
        // A timer can throw without changing the route or scheduling a frame.
        FlutterPilot._collectNewErrors(post);
      } else {
        // It did something after all: read the screen it led to.
        final previous = post;
        trace?.stage('settle');
        post = await FlutterPilot.getPostActionState(
          previousRoute: routeBefore,
          settleTimeout: settleTimeout,
          quickSettle: quickSettle,
        );
        post['newErrorCount'] =
            (previous['newErrorCount'] as int) + (post['newErrorCount'] as int);
        if (previous.containsKey('lastError')) {
          post['lastError'] ??= previous['lastError'];
        }
        trace?.stage('diff');
        tree = PilotWidgetInspector.captureWidgetTree();
      }
    }
    final routeAfter = NavigationTracker.currentRoute;
    final diff = PilotWidgetInspector.diffWidgetTrees(treeBefore, tree);
    if (routeBefore != routeAfter || diff['hasChanges'] == true) quietMs = null;
    return {
      if (trace != null) 'timingsUs': trace.finish(),
      'postActionState': post,
      'delta': {
        'navigated': routeBefore != routeAfter,
        'fromRoute': routeBefore,
        'toRoute': routeAfter,
        'widgetDiff': diff,
        'quietMs': ?quietMs,
      },
    };
  }

  static const _staleRef =
      'Stale control reference. Refresh get_interactive_elements.';

  static bool _matchesGuard(String key, Map<String, String> params) {
    if (params['guardRoute'] != NavigationTracker.currentRoute) return false;
    final matches = PilotWidgetInspector.getInteractiveElements()
        .where((row) => row['key'] == key)
        .toList();
    return matches.length == 1 &&
        jsonEncode(matches.single) == params['guardRow'];
  }

  static void register() {
    // -- ext.flutterpilot.tapWidget -------------------------------------------
    registerExtension('ext.flutterpilot.tapWidget', (method, parameters) async {
      final trace = _ActionTrace.start(parameters, 'lookup');
      final guarded = parameters.containsKey('guardRow');
      if (guarded &&
          (parameters['key'] == null ||
              const [
                'x',
                'y',
                'mark',
                'semanticsId',
              ].any(parameters.containsKey))) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.extensionError,
          _staleRef,
        );
      }
      final quickSettle = parameters['quickSettle'] == 'true';
      final timeoutMs = int.tryParse(parameters['settleTimeoutMs'] ?? '');
      final settleTimeout = timeoutMs != null
          ? Duration(milliseconds: timeoutMs)
          : null;

      final xVal = double.tryParse(parameters['x'] ?? '');
      final yVal = double.tryParse(parameters['y'] ?? '');
      if (xVal != null && yVal != null) {
        if (_keyboardAt(yVal) case final refusal?) return refusal;
        final routeBefore = NavigationTracker.currentRoute;
        trace?.stage('diff');
        final treeBefore = PilotWidgetInspector.captureWidgetTree();
        TestRecorder.addTapAt(Offset(xVal, yVal));
        trace?.stage('dispatch');
        await InteractionManager.tapAt(
          Offset(xVal, yVal),
          onDispatched: trace == null ? null : () => trace.stage('settle'),
          label: '(${xVal.round()}, ${yVal.round()})',
        );
        final after = await _afterAction(
          trace: trace,
          routeBefore: routeBefore,
          treeBefore: treeBefore,
          settleTimeout: settleTimeout,
          quickSettle: quickSettle,
        );
        return ServiceExtensionResponse.result(
          json.encode({
            'status': 'success',
            'coordinates': {'x': xVal, 'y': yVal},
            ...after,
          }),
        );
      }

      int? mark = int.tryParse(parameters['mark'] ?? '');
      int? semanticsId = int.tryParse(parameters['semanticsId'] ?? '');
      var rawTarget =
          parameters['key'] ??
          parameters['target'] ??
          parameters['identifier'] ??
          parameters['text'] ??
          parameters['type'];

      Map<String, dynamic>? marked;
      int? markIndex;
      if (!guarded && mark == null && rawTarget != null) {
        final markMatch = RegExp(
          r'^(?:#|mark:?)(\d+)$',
          caseSensitive: false,
        ).firstMatch(rawTarget.toString().trim());
        if (markMatch != null) {
          mark = int.tryParse(markMatch.group(1)!);
        }
      }

      if (mark != null) {
        markIndex = mark;
        final found = SetOfMark.lookup(mark);
        if (found.mark == null) {
          return ServiceExtensionResponse.error(
            ServiceExtensionResponse.extensionError,
            found.error!,
          );
        }
        marked = found.mark;
      }
      // A mark with a key taps through the key, with all its checks
      // (disabled, ambiguous); one without taps its spot.
      if (marked != null && marked['key'] != null) {
        rawTarget = marked['key'].toString();
      } else if (marked != null) {
        final mark = markIndex;
        final center = marked['center'] as Map<String, dynamic>?;
        if (center != null) {
          final x = (center['x'] as num).toDouble();
          final y = (center['y'] as num).toDouble();
          if (_keyboardAt(y) case final refusal?) return refusal;
          final routeBefore = NavigationTracker.currentRoute;
          trace?.stage('diff');
          final treeBefore = PilotWidgetInspector.captureWidgetTree();
          TestRecorder.addTapAt(Offset(x, y));
          trace?.stage('dispatch');
          await InteractionManager.tapAt(
            Offset(x, y),
            onDispatched: trace == null ? null : () => trace.stage('settle'),
            label: 'mark #$mark (${marked['type']})',
          );
          final after = await _afterAction(
            trace: trace,
            routeBefore: routeBefore,
            treeBefore: treeBefore,
            settleTimeout: settleTimeout,
            quickSettle: quickSettle,
          );
          return ServiceExtensionResponse.result(
            json.encode({
              'status': 'success',
              'mark': mark,
              'target': SetOfMark.describe(marked),
              'coordinates': {'x': x, 'y': y},
              ...after,
            }),
          );
        }
      }

      if (!guarded && semanticsId == null && rawTarget != null) {
        final semMatch = RegExp(
          r'^(?:semantics:|Semantics#|id:)(\d+)$',
          caseSensitive: false,
        ).firstMatch(rawTarget.toString().trim());
        if (semMatch != null) {
          semanticsId = int.tryParse(semMatch.group(1)!);
        }
      }

      if (semanticsId != null) {
        FlutterPilot._semanticsHandle ??= SemanticsBinding.instance
            .ensureSemantics();
        SemanticsNode? root;
        try {
          root = RendererBinding
              .instance
              .rootPipelineOwner
              .semanticsOwner
              ?.rootSemanticsNode;
        } catch (_) {}

        SemanticsNode? targetNode;
        if (root != null) {
          void search(SemanticsNode node) {
            if (targetNode != null) return;
            if (node.id == semanticsId) {
              targetNode = node;
              return;
            }
            node.visitChildren((child) {
              search(child);
              return targetNode == null;
            });
          }

          search(root);
        }

        if (targetNode != null) {
          // flagsCollection replaces the deprecated SemanticsNode.hasFlag;
          // isEnabled == isFalse means "has enabled state and is disabled".
          if (targetNode!.flagsCollection.isEnabled == ui.Tristate.isFalse) {
            return ServiceExtensionResponse.error(
              ServiceExtensionResponse.extensionError,
              'Semantics #$semanticsId is disabled and cannot be tapped.',
            );
          }
          Matrix4 transform = Matrix4.identity();
          SemanticsNode? curr = targetNode;
          while (curr != null) {
            if (curr.transform != null) {
              transform = curr.transform!.multiplied(transform);
            }
            curr = curr.parent;
          }
          final globalRect = MatrixUtils.transformRect(
            transform,
            targetNode!.rect,
          );
          final center = globalRect.center;
          if (_keyboardAt(center.dy) case final refusal?) return refusal;
          final routeBefore = NavigationTracker.currentRoute;
          trace?.stage('diff');
          final treeBefore = PilotWidgetInspector.captureWidgetTree();
          TestRecorder.addTapAt(center);
          trace?.stage('dispatch');
          await InteractionManager.tapAt(
            center,
            onDispatched: trace == null ? null : () => trace.stage('settle'),
            label: 'Semantics #$semanticsId',
          );
          final after = await _afterAction(
            trace: trace,
            routeBefore: routeBefore,
            treeBefore: treeBefore,
            settleTimeout: settleTimeout,
            quickSettle: quickSettle,
          );
          return ServiceExtensionResponse.result(
            json.encode({
              'status': 'success',
              'semanticsId': semanticsId,
              'coordinates': {'x': center.dx, 'y': center.dy},
              ...after,
            }),
          );
        } else {
          return ServiceExtensionResponse.error(
            ServiceExtensionResponse.extensionError,
            'SemanticsNode with id $semanticsId not found in the current semantics tree.',
          );
        }
      }

      final target = rawTarget;

      if (target == null || target.isEmpty) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          'Missing key, target, identifier, text, semanticsId, or coordinates (x, y)',
        );
      }

      late _Screen before;
      final tapped = await _tapTarget(
        target,
        trace: trace,
        guard: guarded ? parameters : null,
        beforeTap: () => before = _screenNow(),
      );
      if (tapped.status != 'ok') {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.extensionError,
          tapped.error!,
        );
      }
      final after = await _afterAction(
        trace: trace,
        routeBefore: before.route,
        treeBefore: before.tree,
        settleTimeout: settleTimeout,
        quickSettle: quickSettle,
      );
      return ServiceExtensionResponse.result(
        json.encode({
          'status': 'success',
          'target': target,
          'note': ?_tapNote,
          ...after,
        }),
      );
    });

    // -- ext.flutterpilot.secondaryTapWidget ----------------------------------
    registerExtension('ext.flutterpilot.secondaryTapWidget', (
      method,
      parameters,
    ) async {
      final xVal = double.tryParse(parameters['x'] ?? '');
      final yVal = double.tryParse(parameters['y'] ?? '');
      if (xVal != null && yVal != null) {
        await InteractionManager.secondaryTapAt(
          Offset(xVal, yVal),
          label: 'Right Click (${xVal.round()}, ${yVal.round()})',
        );
        return ServiceExtensionResponse.result(
          json.encode({
            'status': 'success',
            'coordinates': {'x': xVal, 'y': yVal},
          }),
        );
      }

      final target =
          parameters['key'] ??
          parameters['target'] ??
          parameters['identifier'] ??
          parameters['text'];

      if (target == null || target.isEmpty) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          'Missing key, target, identifier, or coordinates',
        );
      }

      var element = PilotWidgetInspector.findElement(target, forTap: true);
      final scan = ScrollSimulator();
      if (element == null ||
          !HitTestUtils.isElementHittable(element) ||
          PilotWidgetInspector.lastMatchPartial) {
        await scan.search(target);
        element = PilotWidgetInspector.findElement(
          target,
          partial: scan.allowPartial,
          forTap: true,
        );
      }

      if (element == null) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.extensionError,
          _makeWidgetNotFoundMessage(target, scan),
        );
      }
      final ro = element.renderObject;
      if (ro is RenderBox && ro.hasSize && ro.attached) {
        final pos = ro.localToGlobal(ro.size.center(Offset.zero));
        final covered = _refuseIfCovered(element, target);
        if (covered != null) return covered;
        final routeBefore = NavigationTracker.currentRoute;
        final treeBefore = PilotWidgetInspector.captureWidgetTree();
        TestRecorder.add('secondaryTap', element: element);
        await InteractionManager.secondaryTapAt(
          pos,
          label: 'Right Click: $target',
        );
        final after = await _afterAction(
          routeBefore: routeBefore,
          treeBefore: treeBefore,
        );
        return ServiceExtensionResponse.result(
          json.encode({'status': 'success', 'target': target, ...after}),
        );
      }

      return ServiceExtensionResponse.error(
        ServiceExtensionResponse.extensionError,
        'No layout for target: $target',
      );
    });

    // -- ext.flutterpilot.enterText -------------------------------------------
    registerExtension('ext.flutterpilot.enterText', (method, parameters) async {
      // No target means the focused field (never "search for the text").
      int? mark = int.tryParse(parameters['mark'] ?? '');
      var target =
          parameters['key'] ?? parameters['target'] ?? parameters['identifier'];
      if (mark == null && target != null) {
        final markMatch = RegExp(
          r'^(?:#|mark:?)(\d+)$',
          caseSensitive: false,
        ).firstMatch(target.toString().trim());
        if (markMatch != null) {
          mark = int.tryParse(markMatch.group(1)!);
        }
      }
      if (mark != null) {
        final found = SetOfMark.lookup(mark);
        final marked = found.mark;
        if (marked == null) {
          return ServiceExtensionResponse.error(
            ServiceExtensionResponse.extensionError,
            found.error!,
          );
        }
        // By key when it has one; otherwise tap it so it is the focused
        // field, which is what no target means.
        target = marked['key']?.toString();
        if (target == null) {
          final center = marked['center'] as Map<String, dynamic>;
          await InteractionManager.tapAt(
            Offset(
              (center['x'] as num).toDouble(),
              (center['y'] as num).toDouble(),
            ),
            label: 'mark #$mark',
          );
        }
      }
      final text = parameters['text'] ?? parameters['value'];
      if (text == null) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          'Missing text parameter',
        );
      }

      final trace = _ActionTrace.start(parameters, 'diff');
      final routeBefore = NavigationTracker.currentRoute;
      final treeBefore = PilotWidgetInspector.captureWidgetTree();
      var recordable = false;
      final entered = await _enterTextInto(
        parameters['focused_element'] == 'true' ? null : target,
        text,
        trace: trace,
        onRecordable: (safe) => recordable = safe,
      );
      if (entered.status != 'ok') {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.extensionError,
          entered.error!,
        );
      }
      final after = await _afterAction(
        trace: trace,
        routeBefore: routeBefore,
        treeBefore: treeBefore,
        watchQuiet: false,
      );
      return ServiceExtensionResponse.result(
        json.encode({
          'status': 'success',
          'text': _echoText(text),
          'recordableText': recordable,
          ...after,
        }),
      );
    });

    // -- ext.flutterpilot.pressKey --------------------------------------------
    registerExtension('ext.flutterpilot.pressKey', (method, parameters) async {
      final key = parameters['key'];
      if (key == null || key.isEmpty) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          'Missing key parameter (e.g. "enter", "tab", "backspace", "escape", "a")',
        );
      }
      final modifiersStr = parameters['modifiers'] ?? '';
      final modifiers = modifiersStr
          .split(',')
          .map((m) => m.trim())
          .where((m) => m.isNotEmpty)
          .toSet();

      // Name the widget the key goes to by the app's own widget (e.g. the
      // TextField), not the Focus wrapper that actually holds focus.
      Widget? focused;
      final focusContext = FocusManager.instance.primaryFocus?.context;
      if (focusContext is Element) {
        focused = focusContext.widget;
        focusContext.visitAncestorElements((a) {
          if (!debugIsWidgetLocalCreation(a.widget)) return true;
          focused = a.widget;
          return false;
        });
      }
      final routeBefore = NavigationTracker.currentRoute;
      // Enter often submits: say what that changed, like a tap does.
      final treeBefore = PilotWidgetInspector.captureWidgetTree();
      try {
        final editable = KeyboardSimulator.focusedEditable();
        final hideKey =
            key.runes.length == 1 &&
            editable != null &&
            TestRecorder.privateField(editable, null);
        final field = await _keyboardSimulator.pressKey(
          key,
          modifiers: modifiers,
        );
        await InteractionManager.pumpAndSettleAdaptive();
        TestRecorder.add(
          'pressKey',
          data: {
            if (!hideKey) 'key': key,
            'modifiers': modifiers.toList(),
            'inField': field != null,
          },
        );
        // Enter often submits, and a submit may navigate after a request:
        // watch a quiet Enter a little longer. Tab and arrows stay fast.
        final lower = key.toLowerCase();
        final after = await _afterAction(
          routeBefore: routeBefore,
          treeBefore: treeBefore,
          watchQuiet: lower == 'enter' || lower == 'numpadenter',
        );
        return ServiceExtensionResponse.result(
          json.encode({
            'status': 'success',
            'key': key,
            'modifiers': modifiers.toList(),
            // Tells the agent where the key went (or that nothing had focus).
            'target': focused == null
                ? 'no focused widget'
                : (PilotWidgetInspector.extractCleanKey(focused!.key) ??
                      typeNameOf(focused!)),
            'field': ?field,
            ...after,
          }),
        );
      } catch (e) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          e.toString(),
        );
      }
    });

    // -- ext.flutterpilot.getInteractiveElements ------------------------------
    registerExtension('ext.flutterpilot.getInteractiveElements', (
      method,
      parameters,
    ) async {
      final elements = PilotWidgetInspector.getInteractiveElements();
      return ServiceExtensionResponse.result(
        json.encode({
          'status': 'success',
          'route': NavigationTracker.currentRoute,
          'count': elements.length,
          'elements': elements,
        }),
      );
    });

    // -- ext.flutterpilot.pinchZoomWidget -------------------------------------
    registerExtension('ext.flutterpilot.pinchZoomWidget', (
      method,
      parameters,
    ) async {
      final scaleStr = parameters['scale'];
      final scale = double.tryParse(scaleStr ?? '');
      if (scale == null || scale <= 0) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          'scale must be a positive number (e.g. 1.5 to zoom in, 0.5 to zoom out)',
        );
      }

      Offset center;
      final xVal = double.tryParse(parameters['x'] ?? '');
      final yVal = double.tryParse(parameters['y'] ?? '');
      if (xVal != null && yVal != null) {
        center = Offset(xVal, yVal);
      } else {
        final target = parameters['key'] ?? parameters['target'];
        if (target != null && target.isNotEmpty) {
          final element = PilotWidgetInspector.findElement(target);
          if (element == null) {
            return ServiceExtensionResponse.error(
              ServiceExtensionResponse.extensionError,
              _makeWidgetNotFoundMessage(target),
            );
          }
          final ro = element.renderObject;
          if (ro is! RenderBox || !ro.hasSize) {
            return ServiceExtensionResponse.error(
              ServiceExtensionResponse.extensionError,
              'No layout for target: $target',
            );
          }
          center = ro.localToGlobal(ro.size.center(Offset.zero));
        } else {
          final view = WidgetsBinding.instance.platformDispatcher.implicitView;
          final size = view?.physicalSize ?? Size.zero;
          final ratio = view?.devicePixelRatio ?? 1.0;
          center = Offset(size.width / ratio / 2, size.height / ratio / 2);
        }
      }

      final routeBefore = NavigationTracker.currentRoute;
      final treeBefore = PilotWidgetInspector.captureWidgetTree();
      await InteractionManager.pinchZoomAt(center, scale: scale);
      final after = await _afterAction(
        routeBefore: routeBefore,
        treeBefore: treeBefore,
        watchQuiet: false,
      );
      return ServiceExtensionResponse.result(
        json.encode({
          'status': 'success',
          'scale': scale,
          'center': {'x': center.dx, 'y': center.dy},
          ...after,
        }),
      );
    });

    // -- ext.flutterpilot.scrollIntoView --------------------------------------
    registerExtension('ext.flutterpilot.scrollIntoView', (
      method,
      parameters,
    ) async {
      final target =
          parameters['key'] ??
          parameters['target'] ??
          parameters['identifier'] ??
          parameters['text'];
      if (target == null || target.isEmpty) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          'scroll_into_view needs key (a key, selector or visible text); '
          'target is accepted as the same thing.',
        );
      }
      // No exact match in any list: a partial one already on screen will do.
      final scan = ScrollSimulator();
      await scan.search(target, pages: true);
      if (scan.blocked case final reason?) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.extensionError,
          '"$target" is not tappable: $reason. ${scan.report}',
        );
      }
      final shown = PilotWidgetInspector.findElement(
        target,
        partial: scan.allowPartial,
      );
      if (shown == null || !HitTestUtils.isElementHittable(shown)) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.extensionError,
          shown != null
              ? _coveredMessage(target, shown)
              : _makeWidgetNotFoundMessage(target, scan),
        );
      }
      TestRecorder.addScroll(shown);
      return ServiceExtensionResponse.result(
        json.encode({
          'status': 'success',
          'target': target,
          if (scan.report.isNotEmpty) 'scroll': scan.report,
        }),
      );
    });

    // -- ext.flutterpilot.scrollToFraction ------------------------------------
    // What a scrollbar thumb drag does: jump the list's position, so a list
    // that lays out every row on the way (no fixed extent) shows its cost.
    registerExtension('ext.flutterpilot.scrollToFraction', (
      method,
      parameters,
    ) async {
      final fraction = double.tryParse(parameters['fraction'] ?? '');
      if (fraction == null || fraction < 0 || fraction > 1) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          'fraction must be a number from 0 (top) to 1 (end).',
        );
      }
      final scrollable = scrollableFor(parameters['key']);
      if (scrollable == null) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.extensionError,
          parameters['key'] == null
              ? 'No scrollable list on screen.'
              : 'No scrollable at or around "${parameters['key']}".',
        );
      }
      final fixedExtent = hasFixedExtentList(scrollable);
      final result = await jumpToFraction(scrollable.position, fraction);
      return ServiceExtensionResponse.result(
        json.encode({
          'status': 'success',
          'fixedExtent': fixedExtent,
          ...result,
        }),
      );
    });

    // -- ext.flutterpilot.doubleTapWidget -------------------------------------
    registerExtension('ext.flutterpilot.doubleTapWidget', (
      method,
      parameters,
    ) async {
      final target = parameters['key'] ?? parameters['target'];
      if (target == null) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          'Missing target',
        );
      }
      final res = await _performPointGesture(target, kind: 'doubleTap');
      if (res.status != 'ok') {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.extensionError,
          res.error!,
        );
      }
      return ServiceExtensionResponse.result(
        json.encode({'status': 'success', ...?res.after}),
      );
    });

    // -- ext.flutterpilot.longPressWidget -------------------------------------
    registerExtension('ext.flutterpilot.longPressWidget', (
      method,
      parameters,
    ) async {
      final target = parameters['key'] ?? parameters['target'];
      final ms = int.tryParse(parameters['durationMs'] ?? '600') ?? 600;
      if (target == null) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          'Missing target',
        );
      }
      final res = await _performPointGesture(
        target,
        kind: 'longPress',
        duration: Duration(milliseconds: ms),
      );
      if (res.status != 'ok') {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.extensionError,
          res.error!,
        );
      }
      return ServiceExtensionResponse.result(
        json.encode({'status': 'success', ...?res.after}),
      );
    });

    // -- ext.flutterpilot.swipeWidget -----------------------------------------
    registerExtension('ext.flutterpilot.swipeWidget', (
      method,
      parameters,
    ) async {
      final target = parameters['key'] ?? parameters['target'];
      final direction = parameters['direction'] ?? 'up';
      final distance =
          double.tryParse(parameters['distance'] ?? '200') ?? 200.0;
      if (target == null) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          'Missing target',
        );
      }
      final res = await _performSwipe(target, direction, distance);
      if (res.status != 'ok') {
        return ServiceExtensionResponse.error(
          res.status == 'invalidParams'
              ? ServiceExtensionResponse.invalidParams
              : ServiceExtensionResponse.extensionError,
          res.error!,
        );
      }
      return ServiceExtensionResponse.result(
        json.encode({
          'status': 'success',
          if (res.pullToRefresh) 'pullToRefresh': true,
          ...?res.after,
        }),
      );
    });

    // -- ext.flutterpilot.dragWidget ------------------------------------------
    registerExtension('ext.flutterpilot.dragWidget', (
      method,
      parameters,
    ) async {
      final fromTarget = parameters['fromKey'] ?? parameters['from'];
      final toTarget = parameters['toKey'] ?? parameters['to'];
      if (fromTarget == null || toTarget == null) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          'Missing from or to target',
        );
      }
      final fromEl = PilotWidgetInspector.findElement(fromTarget);
      final toEl = PilotWidgetInspector.findElement(toTarget);
      if (fromEl == null) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.extensionError,
          _makeWidgetNotFoundMessage(fromTarget),
        );
      }
      if (toEl == null) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.extensionError,
          _makeWidgetNotFoundMessage(toTarget),
        );
      }
      final fromRo = fromEl.renderObject;
      final toRo = toEl.renderObject;
      if (fromRo is! RenderBox ||
          !fromRo.hasSize ||
          toRo is! RenderBox ||
          !toRo.hasSize) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.extensionError,
          'No layout for one or both widgets',
        );
      }
      final from = fromRo.localToGlobal(fromRo.size.center(Offset.zero));
      final to = toRo.localToGlobal(toRo.size.center(Offset.zero));
      TestRecorder.add(
        'drag',
        element: fromEl,
        data: {'dx': to.dx - from.dx, 'dy': to.dy - from.dy},
      );
      final routeBefore = NavigationTracker.currentRoute;
      final treeBefore = PilotWidgetInspector.captureWidgetTree();
      await InteractionManager.dragFromTo(from, to);
      final after = await _afterAction(
        routeBefore: routeBefore,
        treeBefore: treeBefore,
        watchQuiet: false,
      );
      return ServiceExtensionResponse.result(
        json.encode({'status': 'success', ...after}),
      );
    });

    // -- ext.flutterpilot.clearTextField --------------------------------------
    registerExtension('ext.flutterpilot.clearTextField', (
      method,
      parameters,
    ) async {
      final target = parameters['key'] ?? parameters['target'];
      if (target == null) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          'Missing required parameter: key or target',
        );
      }
      final result = await _enterTextInto(target, '');
      return result.status == 'ok'
          ? ServiceExtensionResponse.result(json.encode({'status': 'success'}))
          : ServiceExtensionResponse.error(
              ServiceExtensionResponse.extensionError,
              result.error!,
            );
    });

    // -- ext.flutterpilot.focusWidget -----------------------------------------
    registerExtension('ext.flutterpilot.focusWidget', (
      method,
      parameters,
    ) async {
      final target = parameters['key'] ?? parameters['target'];
      if (target == null) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          'Missing required parameter: key or target',
        );
      }
      final element = PilotWidgetInspector.findElement(target);
      if (element == null) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.extensionError,
          _makeWidgetNotFoundMessage(target),
        );
      }
      final renderObject = element.renderObject;
      if (renderObject is! RenderBox) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.extensionError,
          'Widget "$target" has no renderable box',
        );
      }
      final offset = renderObject.localToGlobal(Offset.zero);
      final center =
          offset +
          Offset(renderObject.size.width / 2, renderObject.size.height / 2);
      final covered = _refuseIfCovered(element, target);
      if (covered != null) return covered;
      await InteractionManager.tapAt(center, label: target);
      return ServiceExtensionResponse.result(
        json.encode({'status': 'success'}),
      );
    });

    // -- ext.flutterpilot.toggleCheckbox --------------------------------------
    registerExtension('ext.flutterpilot.toggleCheckbox', (
      method,
      parameters,
    ) async {
      final target = parameters['key'] ?? parameters['target'];
      if (target == null) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          'Missing required parameter: key or target',
        );
      }
      final desired = parameters['value'] != null
          ? parameters['value'] == 'true'
          : null;
      String? routeBefore;
      Map<String, dynamic> treeBefore = const {};
      final r = await _toggleTarget(
        target,
        value: desired,
        beforeTap: () {
          routeBefore = NavigationTracker.currentRoute;
          treeBefore = PilotWidgetInspector.captureWidgetTree();
        },
      );
      if (r.status != 'ok') {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.extensionError,
          r.error ?? 'Toggle failed',
        );
      }
      if (r.alreadySet) {
        return ServiceExtensionResponse.result(
          json.encode({
            'status': 'success',
            'alreadySet': true,
            'value': r.value,
          }),
        );
      }
      final after = await _afterAction(
        routeBefore: routeBefore,
        treeBefore: treeBefore,
      );
      return ServiceExtensionResponse.result(
        json.encode({'status': 'success', ...after}),
      );
    });

    // -- ext.flutterpilot.setSliderValue --------------------------------------
    registerExtension('ext.flutterpilot.setSliderValue', (
      method,
      parameters,
    ) async {
      final target = parameters['key'] ?? parameters['target'];
      final valueStr = parameters['value'];
      if (target == null || valueStr == null) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          'Missing required parameters: target, value',
        );
      }
      final targetValue = double.tryParse(valueStr);
      if (targetValue == null) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          'value must be a numeric string',
        );
      }
      final element = PilotWidgetInspector.findElement(target);
      if (element == null) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.extensionError,
          _makeWidgetNotFoundMessage(target),
        );
      }
      Element? sliderElement;
      void findSlider(Element e) {
        if (sliderElement != null) return;
        if (PilotWidgetInspector.isNamed(e.widget, 'Slider')) {
          sliderElement = e;
          return;
        }
        e.visitOnstageChildren(findSlider);
      }

      findSlider(element);
      if (sliderElement == null) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.extensionError,
          'No Slider found under target: $target',
        );
      }
      final renderBox = sliderElement!.renderObject;
      if (renderBox is! RenderBox) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.extensionError,
          'Slider not rendered',
        );
      }
      // dynamic: material_ui's Slider is another class with the same fields.
      final dynamic slider = sliderElement!.widget;
      final double min = slider.min as double;
      final double max = slider.max as double;
      if (max <= min) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.extensionError,
          'Slider min ($min) >= max ($max)',
        );
      }
      final clamped = targetValue.clamp(min, max);
      final fraction = (clamped - min) / (max - min);
      const trackPadding = 24.0;
      final trackWidth = renderBox.size.width - trackPadding * 2;
      if (trackWidth <= 0) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.extensionError,
          json.encode({'error': 'Slider too narrow for tap simulation.'}),
        );
      }
      final globalOffset = renderBox.localToGlobal(Offset.zero);
      final tapX = globalOffset.dx + trackPadding + fraction * trackWidth;
      final tapY = globalOffset.dy + renderBox.size.height / 2;
      await InteractionManager.tapAt(Offset(tapX, tapY), label: target);
      TestRecorder.add('skipped', data: {'what': 'slider $target to $clamped'});
      return ServiceExtensionResponse.result(
        json.encode({
          'status': 'success',
          'value': clamped,
          'fraction': fraction,
        }),
      );
    });

    // -- ext.flutterpilot.getWidgetProperties ---------------------------------
    registerExtension('ext.flutterpilot.getWidgetProperties', (
      method,
      parameters,
    ) async {
      final target = parameters['key'] ?? parameters['target'];
      if (target == null) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          'Missing required parameter: key or target',
        );
      }
      final element = PilotWidgetInspector.findElement(target);
      if (element == null) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.extensionError,
          _makeWidgetNotFoundMessage(target),
        );
      }
      final props = <String, dynamic>{
        'type': typeNameOf(element.widget),
        'target': target,
      };
      FlutterPilot._extractWidgetProps(element, props);
      return ServiceExtensionResponse.result(json.encode(props));
    });

    // -- ext.flutterpilot.inspectWidget ---------------------------------------
    registerExtension('ext.flutterpilot.inspectWidget', (
      method,
      parameters,
    ) async {
      // layout:true answers without source locations too (profile builds).
      final layout = parameters['layout'] == 'true';
      final style = parameters['style'] == 'true';
      if (!SourceLocator.available && !layout && !style) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.extensionError,
          'This build records no source locations: they exist only in debug '
          'builds with widget creation tracking (the default for '
          '"flutter run"; not in profile/release or with '
          '--no-track-widget-creation). Relaunch with "flutter run" in debug '
          'mode. layout:true still works.',
        );
      }
      final target = parameters['key'] ?? parameters['target'];
      final x = double.tryParse(parameters['x'] ?? '');
      final y = double.tryParse(parameters['y'] ?? '');
      final Element? element;
      if (target != null && target.trim().isNotEmpty) {
        final scan = ScrollSimulator();
        var found = PilotWidgetInspector.findElement(target);
        if (found == null && parameters['autoScroll'] != 'false') {
          await scan.search(target);
          found = PilotWidgetInspector.findElement(target);
        }
        element = found;
        if (element == null) {
          return ServiceExtensionResponse.error(
            ServiceExtensionResponse.extensionError,
            _makeWidgetNotFoundMessage(target, scan),
          );
        }
      } else if (x != null && y != null) {
        element = SourceLocator.elementAt(Offset(x, y));
        if (element == null) {
          return ServiceExtensionResponse.error(
            ServiceExtensionResponse.extensionError,
            'Nothing is drawn at ($x, $y) (outside the window, or only the '
            'app background). Coordinates are logical pixels from the top '
            'left, as in capture_screenshot.',
          );
        }
      } else {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          'Pass key (a key, selector or visible text) or both x and y.',
        );
      }
      final result = SourceLocator.describe(element);
      if (!SourceLocator.available) {
        // Profile builds still know which widgets the app creates, not
        // where.
        result['note'] =
            'Profile build: the app widgets, but no file:line (a debug '
            'build, "flutter run", adds it).';
      }
      if (layout) result.addAll(LayoutExplorer.describe(element));
      if (style) result.addAll(StyleExplorer.describe(element));
      if (result['source'] == null && !layout && !style) {
        result['error'] =
            'No widget created by the app\'s own code draws this: it and '
            'everything above it come from the framework or packages.';
      }
      return ServiceExtensionResponse.result(json.encode(result));
    });

    // -- ext.flutterpilot.getWidgetTree ---------------------------------------
    registerExtension('ext.flutterpilot.getWidgetTree', (
      method,
      parameters,
    ) async {
      try {
        final maxDepth = int.tryParse(parameters['maxDepth'] ?? '');
        final compact = parameters['compact'] != 'false';
        final rootQuery =
            parameters['rootKey'] ??
            parameters['rootSelector'] ??
            parameters['root'];
        final tree = PilotWidgetInspector.captureWidgetTree(
          maxDepth: maxDepth,
          compact: compact,
          rootQuery: rootQuery,
        );
        PilotWidgetInspector.lastCapturedTree = tree;
        return ServiceExtensionResponse.result(
          json.encode({'tree': PilotWidgetInspector.treeForOutput(tree)}),
        );
      } catch (e) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.extensionError,
          'Error: $e',
        );
      }
    });

    // -- ext.flutterpilot.getWidgetTreeDiff -----------------------------------
    registerExtension('ext.flutterpilot.getWidgetTreeDiff', (
      method,
      parameters,
    ) async {
      try {
        final maxDepth = int.tryParse(parameters['maxDepth'] ?? '');
        final compact = parameters['compact'] != 'false';
        final currentTree = PilotWidgetInspector.captureWidgetTree(
          maxDepth: maxDepth,
          compact: compact,
        );
        final oldTree =
            PilotWidgetInspector.lastCapturedTree ?? {'type': 'Empty'};
        final diff = PilotWidgetInspector.diffWidgetTrees(oldTree, currentTree);
        PilotWidgetInspector.lastCapturedTree = currentTree;
        return ServiceExtensionResponse.result(json.encode({'diff': diff}));
      } catch (e) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.extensionError,
          'Error: $e',
        );
      }
    });

    // -- ext.flutterpilot.assertWidgetVisible ---------------------------------
    registerExtension('ext.flutterpilot.assertWidgetVisible', (
      method,
      parameters,
    ) async {
      final target = parameters['key'] ?? parameters['target'];
      if (target == null) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          'Missing key or target',
        );
      }
      final trace = _ActionTrace.start(parameters, 'lookup');
      final mode = parameters['visibility'] ?? 'visible';
      final text = parameters['text'];
      final exact = parameters['exact'] == 'true';
      Element? find() => _findTarget(
        target,
        mode,
        exact: text != null || exact,
        unique: text != null,
      );
      var element = find();
      if (element == null && parameters['autoScroll'] == 'true') {
        await ScrollSimulator.scrollUntilVisible(target, pages: true);
        element = find();
      }
      if (element == null) {
        final ambiguity = PilotWidgetInspector.lastAmbiguity;
        final kind = _missingKind(target, mode);
        final reason =
            ambiguity ??
            switch (kind) {
              'keyboardCovered' => 'the on-screen keyboard covers "$target".',
              'notFound' => 'widget "$target" not found in tree',
              _ => 'widget "$target" is not $mode.',
            };
        return _failedCheck(parameters, 'ASSERTION FAILED: $reason', kind);
      }
      if (text != null) {
        final mismatch = _valueMismatch(element, target, text, mode, exact);
        if (mismatch != null) {
          return _failedCheck(
            parameters,
            'ASSERTION FAILED: $mismatch',
            'valueMismatch',
          );
        }
        return ServiceExtensionResponse.result(
          json.encode({
            'status': 'passed',
            'target': target,
            'fieldValueMatched': true,
            if (trace != null) 'timingsUs': trace.finish(),
          }),
        );
      }
      TestRecorder.add('expectVisible', element: element);
      return ServiceExtensionResponse.result(
        json.encode({
          'status': 'passed',
          if (trace != null) 'timingsUs': trace.finish(),
          'target': target,
        }),
      );
    });

    // -- ext.flutterpilot.assertTextVisible -----------------------------------
    registerExtension('ext.flutterpilot.assertTextVisible', (
      method,
      parameters,
    ) async {
      final text = parameters['text'];
      final exact = parameters['exact'] == 'true';
      if (text == null) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          'Missing text',
        );
      }
      final trace = _ActionTrace.start(parameters, 'lookup');
      final mode = parameters['visibility'] ?? 'visible';
      var found = _hasText(text, mode, exact);
      if (!found && parameters['autoScroll'] == 'true') {
        await ScrollSimulator.scrollUntilVisible(text, pages: true);
        found = _hasText(text, mode, exact);
      }
      if (found) {
        TestRecorder.add('expectText', data: {'text': text, 'exact': exact});
        return ServiceExtensionResponse.result(
          json.encode({
            'status': 'passed',
            if (trace != null) 'timingsUs': trace.finish(),
            'text': text,
          }),
        );
      }
      return _failedCheck(
        parameters,
        'ASSERTION FAILED: text "$text" not visible on screen',
        _missingTextKind(text, mode, exact),
      );
    });

    // -- ext.flutterpilot.assertWidgetCount -----------------------------------
    registerExtension('ext.flutterpilot.assertWidgetCount', (
      method,
      parameters,
    ) async {
      final type = parameters['type'];
      final expectedStr = parameters['count'];
      if (type == null || expectedStr == null) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          'Missing type or count',
        );
      }
      final expected = int.tryParse(expectedStr);
      if (expected == null) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          'count must be an integer',
        );
      }
      final trace = _ActionTrace.start(parameters, 'lookup');
      final mode = parameters['visibility'] ?? 'visible';
      int actual = 0;
      void countWidgets(Element e) {
        if (typeNameOf(e.widget) == type && _matchesVisibility(e, mode)) {
          actual++;
        }
        e.visitOnstageChildren(countWidgets);
      }

      final root = WidgetsBinding.instance.rootElement;
      if (root != null) countWidgets(root);
      if (actual == expected) {
        TestRecorder.add(
          'expectCount',
          data: {'widgetType': type, 'count': actual},
        );
        return ServiceExtensionResponse.result(
          json.encode({
            'status': 'passed',
            if (trace != null) 'timingsUs': trace.finish(),
            'type': type,
            'count': actual,
          }),
        );
      }
      return _failedCheck(
        parameters,
        'ASSERTION FAILED: expected $expected "$type" widgets but found $actual',
        'countMismatch',
      );
    });

    // -- ext.flutterpilot.assertWidgetEnabled / assertWidgetDisabled ----------
    registerExtension('ext.flutterpilot.assertWidgetEnabled', (
      method,
      parameters,
    ) async {
      final target = parameters['key'] ?? parameters['target'];
      if (target == null) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          'Missing required parameter: key or target',
        );
      }
      final element = _findTarget(
        target,
        parameters['visibility'] ?? 'visible',
      );
      if (element == null) {
        final message = _makeWidgetNotFoundMessage(target);
        return _failedCheck(
          parameters,
          message,
          _missingKind(target, parameters['visibility'] ?? 'visible'),
        );
      }
      return FlutterPilot._assertWidgetState(
        element,
        target,
        parameters: parameters,
        shouldBeEnabled: true,
      );
    });

    registerExtension('ext.flutterpilot.assertWidgetDisabled', (
      method,
      parameters,
    ) async {
      final target = parameters['key'] ?? parameters['target'];
      if (target == null) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          'Missing required parameter: key or target',
        );
      }
      final element = _findTarget(
        target,
        parameters['visibility'] ?? 'visible',
      );
      if (element == null) {
        final message = _makeWidgetNotFoundMessage(target);
        return _failedCheck(
          parameters,
          message,
          _missingKind(target, parameters['visibility'] ?? 'visible'),
        );
      }
      return FlutterPilot._assertWidgetState(
        element,
        target,
        parameters: parameters,
        shouldBeEnabled: false,
      );
    });

    // -- ext.flutterpilot.unfocusAll ------------------------------------------
    registerExtension('ext.flutterpilot.unfocusAll', (
      method,
      parameters,
    ) async {
      FocusManager.instance.primaryFocus?.unfocus();
      return ServiceExtensionResponse.result(
        json.encode({'status': 'success'}),
      );
    });

    // -- ext.flutterpilot.waitForCondition ------------------------------------
    registerExtension('ext.flutterpilot.waitForCondition', (
      method,
      parameters,
    ) async {
      final selector =
          parameters['selector'] ?? parameters['target'] ?? parameters['key'];
      final mode = parameters['visibility'] ?? 'visible';
      final labels = parameters['anyOfJson'];
      final legacy = parameters['anyOf'];
      final List<String> targets;
      if (labels != null) {
        try {
          final raw = jsonDecode(labels);
          if (raw is! List ||
              raw.isEmpty ||
              raw.any((item) => item is! String || item.trim().isEmpty)) {
            throw const FormatException();
          }
          targets = raw.cast<String>();
        } on FormatException {
          return ServiceExtensionResponse.error(
            ServiceExtensionResponse.invalidParams,
            'anyOfJson must be an array of non-empty strings.',
          );
        }
      } else if (legacy != null && legacy.isNotEmpty) {
        targets = legacy.split(',').map((s) => s.trim()).toList();
      } else {
        targets = [?selector];
      }
      if (!_visibilityModes.contains(mode)) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          'visibility must be present, visible or actionable.',
        );
      }
      final failureKey = parameters['failureKey'];
      // 3000 is the default the server's `wait_for` copies (its `timeoutOf`
      // fallback in packages/fp_server/lib/src/tools/
      // ui_automation_tools.dart, which points back here): change one, change
      // the other.
      final timeoutMs = int.tryParse(parameters['timeoutMs'] ?? '3000') ?? 3000;
      final deadline = DateTime.now().add(Duration(milliseconds: timeoutMs));

      if (targets.isEmpty && failureKey == null) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          'Missing selector/target parameter',
        );
      }

      // gone: true waits for the widget to leave the screen (a sync banner,
      // a spinner label); matching what is already there is no wait at all.
      final gone = parameters['gone'] == 'true';
      final errors = WaitErrorWatch(
        busy: FlutterPilot._waitBusy,
        enabled: parameters['stopOnError'] == 'true',
      );
      while (DateTime.now().isBefore(deadline)) {
        if (failureKey != null) {
          final failEl = _findTarget(failureKey, 'visible');
          if (failEl != null) {
            final elapsed =
                timeoutMs - deadline.difference(DateTime.now()).inMilliseconds;
            return ServiceExtensionResponse.error(
              ServiceExtensionResponse.extensionError,
              'Aborted: Failure condition "$failureKey" appeared on screen after ${elapsed}ms',
            );
          }
        }
        for (final target in targets) {
          final element = _findTarget(target, mode);
          if (gone ? element == null : element != null) {
            return ServiceExtensionResponse.result(
              json.encode({
                'status': 'matched',
                'selector': target,
                'elapsedMs':
                    timeoutMs -
                    deadline.difference(DateTime.now()).inMilliseconds,
              }),
            );
          }
        }
        if (errors.reason() case final why?) {
          return ServiceExtensionResponse.error(
            ServiceExtensionResponse.extensionError,
            why,
          );
        }
        await Future.delayed(const Duration(milliseconds: 50));
      }

      return ServiceExtensionResponse.error(
        ServiceExtensionResponse.extensionError,
        gone
            ? 'Timeout: Element matching "${targets.join(', ')}" was still on screen '
                  'after ${timeoutMs}ms'
            : 'Timeout: Element matching "${targets.join(', ')}" did not appear within ${timeoutMs}ms',
      );
    });

    // -- ext.flutterpilot.fillForm --------------------------------------------
    registerExtension('ext.flutterpilot.fillForm', (method, parameters) async {
      final fieldsJson = parameters['fields'];
      final submitWith = parameters['submitWith'];
      if (fieldsJson == null) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          'Missing fields map',
        );
      }

      try {
        final dynamic decoded = json.decode(fieldsJson);
        final Map<String, dynamic> fields = decoded is Map
            ? Map<String, dynamic>.from(decoded)
            : <String, dynamic>{};

        final routeBefore = NavigationTracker.currentRoute;
        final treeBefore = PilotWidgetInspector.captureWidgetTree();
        int filledCount = 0;
        // Fields that did not resolve or could not take their value. The server
        // turns the first into fill_form's structured `failedField`.
        final failedFields = <String>[];
        String? failure;
        for (final entry in fields.entries) {
          final target = entry.key;
          final value = entry.value;
          // Use the same controls and guards as the individual actions.
          // Tapping the centre of a row can invert an already correct value
          // or activate the row instead of its checkbox.
          final error = value is bool
              ? (await _toggleTarget(target, value: value)).error
              : (await _enterTextInto(target, value.toString())).error;
          if (error == null) {
            filledCount++;
          } else {
            failedFields.add(target);
            failure ??= error;
          }
        }

        bool submitted = false;
        _Screen? lastTap;
        if (failure == null && submitWith != null && submitWith.isNotEmpty) {
          final tap = await _tapTarget(
            submitWith,
            beforeTap: () => lastTap = _screenNow(),
          );
          submitted = tap.status == 'ok';
          failure = tap.error;
        }

        final after = await _afterAction(
          routeBefore: routeBefore,
          treeBefore: treeBefore,
          lastTap: lastTap,
          watchQuiet: submitted,
        );
        final validationErrors = FormInspector.problemsOnScreen();
        return ServiceExtensionResponse.result(
          json.encode({
            'status': 'success',
            'fieldsFilled': filledCount,
            'totalFields': fields.length,
            'submitted': submitted,
            'failedFields': failedFields,
            'failure': ?failure,
            if (validationErrors.isNotEmpty)
              'validationErrors': validationErrors,
            ...after,
          }),
        );
      } catch (e) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.extensionError,
          'Form filling failed: $e',
        );
      }
    });

    // -- ext.flutterpilot.auditScreenHealth -----------------------------------
    registerExtension('ext.flutterpilot.auditScreenHealth', (
      method,
      parameters,
    ) async {
      final condition = parameters['condition'];
      Future<Map<String, dynamic>> measure() async {
        final designQuality = parameters['designQuality'] == 'true';
        // Sample and locate the anchor in this layout before yielding
        // back to the app for the next capture or the settings restore.
        final wantPreview = parameters['conditionPreview'] == 'true';
        final a11y = await AccessibilityAuditor.audit(preview: wantPreview);
        final auditReport = UiHealthAuditor.audit(
          designQuality: designQuality,
          conventions: parameters['conventions'] == 'true',
          designSpec: parameters['designSpec'] == null
              ? const {}
              : jsonDecode(parameters['designSpec']!) as Map<String, dynamic>,
        );
        if (designQuality) {
          auditReport['frames'] = FrameBudgetProfiler.getProfile();
          auditReport['build'] = kProfileMode ? 'profile' : 'debug';
        }
        auditReport.addAll(a11y);
        auditReport['isHealthy'] =
            auditReport['isHealthy'] == true &&
            (a11y['unlabeled'] as List).isEmpty &&
            (a11y['lowContrast'] as List).isEmpty &&
            (a11y['readingOrderJumps'] as List).isEmpty;
        // Check the screen identity inside the same temporary layout as
        // the geometry. A responsive breakpoint may replace a whole pane.
        final anchor = parameters['anchor'];
        if (anchor != null) {
          final target = _findTarget(
            anchor,
            'visible',
            exact: true,
            unique: true,
          );
          auditReport['anchorVisible'] = target != null;
          if (target != null && condition != null && designQuality) {
            final grid = gridCapacity(target);
            if (grid != null) auditReport['grid'] = grid;
          }
        }
        await Future<void>.delayed(Duration.zero);
        return auditReport;
      }

      final report = condition == null
          ? await measure()
          : await ReviewCondition.run(condition, measure);
      return ServiceExtensionResponse.result(json.encode(report));
    });

    // -- ext.flutterpilot.auditDesignTokens -----------------------------------
    registerExtension('ext.flutterpilot.auditDesignTokens', (
      method,
      parameters,
    ) async {
      final result = DesignTokenAuditor.audit();
      return ServiceExtensionResponse.result(json.encode(result));
    });

    // -- ext.flutterpilot.crawlScreen -----------------------------------------
    registerExtension('ext.flutterpilot.crawlScreen', (
      method,
      parameters,
    ) async {
      final result = switch (parameters) {
        {'size': final String size} when ExploreScreen.enabled =>
          await ExploreScreen.resize(size),
        {'explore': 'true'} when ExploreScreen.enabled => ExploreScreen.inspect(
          loading: FlutterPilot._progressShowing(),
        ),
        _ => AppCrawler.inspectScreenForCrawl(),
      };
      return ServiceExtensionResponse.result(json.encode(result));
    });

    // -- ext.flutterpilot.executeActionChain ----------------------------------
    registerExtension('ext.flutterpilot.executeActionChain', (
      method,
      parameters,
    ) async {
      final actionsJson = parameters['actions'];
      if (actionsJson == null) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          'Missing actions array',
        );
      }

      try {
        final decoded = json.decode(actionsJson);
        if (decoded is! List) {
          return ServiceExtensionResponse.error(
            ServiceExtensionResponse.invalidParams,
            'actions must be a JSON array',
          );
        }

        final trace = _ActionTrace.start(parameters, 'diff');
        final routeBefore = NavigationTracker.currentRoute;
        final exactEdit = InteractionManager.exactEditPairs(decoded);
        final treeBefore = PilotWidgetInspector.captureWidgetTree();
        int executedCount = 0;
        var approvedEdits = 0, edits = 0;
        final steps = <Map<String, dynamic>>[];
        String? failure, failureKind;
        _Screen? lastTap;
        for (var i = 0; i < decoded.length; i++) {
          final item = decoded[i];
          final action = item is Map ? item['action']?.toString() : null;
          final target = item is Map
              ? (item['target'] ?? item['key'])?.toString()
              : null;
          // A later step usually depends on an earlier one (tap "Next", then
          // type on the next page): after a failure, don't act blindly.
          if (failure != null) {
            steps.add({'index': i, 'action': action, 'status': 'skipped'});
            continue;
          }
          ({String status, String? error}) r;
          trace?.stage(null);
          // The next step may target the page that just replaced this one.
          // Gate the lookup on an active transition rather than replaying an
          // action or retrying an assertion after an actual failure. Exact
          // field edit/check batches retain their frame-free fast path.
          if (i > 0 &&
              (!exactEdit || NavigationTracker.currentRoute != routeBefore) &&
              SchedulerBinding.instance.hasScheduledFrame &&
              !FlutterPilot._routesSettled()) {
            trace?.stage('settle');
            await FlutterPilot._waitForScreenSettled();
            trace?.stage(null);
          }
          _tapNote = null;
          switch (action) {
            case 'tap' || 'tap_widget' || 'tapWidget' when target != null:
              r = await _tapTarget(
                target,
                trace: trace,
                appearWithin: i == 0 ? Duration.zero : _chainStepAppearWithin,
                beforeTap: i < decoded.length - 1
                    ? null
                    : () => lastTap = _screenNow(),
              );
            case 'enter_text' || 'enterText' || 'type':
              edits++;
              r = await _enterTextInto(
                target,
                item['text']?.toString() ?? '',
                trace: trace,
                onRecordable: (safe) {
                  if (safe) approvedEdits++;
                },
                verifiedEdit:
                    exactEdit && NavigationTracker.currentRoute == routeBefore,
                appearWithin: i == 0 ? Duration.zero : _chainStepAppearWithin,
              );
            case 'scroll_into_view' || 'scrollIntoView' when target != null:
              final scan = ScrollSimulator();
              final ok = await scan.search(target, pages: true);
              r = ok
                  ? (status: 'ok', error: null)
                  : (
                      status: 'notFound',
                      error:
                          'Could not scroll "$target" into view. ${scan.blocked ?? ""} ${scan.report}'
                              .trim(),
                    );
            case 'assert_widget' || 'assertWidget' when target != null:
              trace?.stage('lookup');
              final exact = item['exact'] == 'true' || item['exact'] == true;
              final mode = item['visibility']?.toString() ?? 'visible';
              final matchText =
                  item['matchText'] == 'true' || item['matchText'] == true;
              final text = item['text']?.toString();
              String? problem;
              if (matchText) {
                if (!_hasText(target, mode, exact)) {
                  failureKind = _missingTextKind(target, mode, exact);
                  problem = failureKind == 'keyboardCovered'
                      ? 'The on-screen keyboard covers the matching text.'
                      : 'Text is not $mode on screen.';
                }
              } else {
                final element = _findTarget(
                  target,
                  mode,
                  exact: exact || text != null,
                  unique: text != null,
                );
                if (element == null) {
                  final ambiguity = PilotWidgetInspector.lastAmbiguity;
                  failureKind = _missingKind(target, mode);
                  problem =
                      ambiguity ??
                      (failureKind == 'keyboardCovered'
                          ? 'The on-screen keyboard covers "$target".'
                          : 'Widget "$target" is not $mode on screen.');
                } else if (text != null) {
                  problem = _valueMismatch(element, target, text, mode, exact);
                  if (problem != null) failureKind = 'valueMismatch';
                }
              }
              r = problem == null
                  ? (status: 'ok', error: null)
                  : (status: 'assertionFailed', error: problem);
            case 'wait_for' || 'waitFor' when target != null:
              final ms =
                  int.tryParse(item['timeoutMs']?.toString() ?? '3000') ?? 3000;
              final errors = WaitErrorWatch(
                enabled: true,
                busy: FlutterPilot._waitBusy,
                fresh: parameters['failOnError'] == 'true',
              );
              final found = await _awaitTarget(
                target,
                Duration(milliseconds: ms),
                errors: errors,
                visibility: item['visibility']?.toString() ?? 'visible',
              );
              r = found != null
                  ? (status: 'ok', error: null)
                  : (
                      status: errors.stopped == null ? 'timeout' : 'appError',
                      error: errors.stopped == null
                          ? 'Widget "$target" did not appear within ${ms}ms.'
                          : 'Widget "$target": ${errors.stopped}',
                    );
            case 'clear_text' || 'clearTextField' when target != null:
              r = await _enterTextInto(target, '');
            case 'press_key' || 'pressKey' when target != null:
              try {
                await _keyboardSimulator.pressKey(target);
                await InteractionManager.pumpAndSettleAdaptive();
                r = (status: 'ok', error: null);
              } catch (e) {
                r = (status: 'failed', error: 'press_key "$target" failed: $e');
              }
            case 'navigate_to' || 'navigateTo' when target != null:
              try {
                await _pushRoute(target);
                await InteractionManager.pumpAndSettleAdaptive();
                r = (status: 'ok', error: null);
              } catch (e) {
                r = (
                  status: 'navigationFailed',
                  error: 'Navigation to "$target" failed: $e',
                );
              }
            case 'toggle_checkbox' || 'toggleCheckbox' when target != null:
              final rawVal = item['value'];
              final desired = rawVal == null
                  ? null
                  : (rawVal == true || rawVal.toString() == 'true');
              final toggled = await _toggleTarget(target, value: desired);
              r = (status: toggled.status, error: toggled.error);
              if (toggled.alreadySet) {
                _tapNote = 'already ${toggled.value} (no-op)';
              }
            case 'wait_for_route' || 'waitForRoute' when target != null:
              final ms =
                  int.tryParse(item['timeoutMs']?.toString() ?? '5000') ?? 5000;
              final deadline = DateTime.now().add(Duration(milliseconds: ms));
              final errors = WaitErrorWatch(
                enabled: true,
                busy: FlutterPilot._waitBusy,
                fresh: parameters['failOnError'] == 'true',
              );
              var reached = NavigationTracker.currentRoute == target;
              while (!reached && DateTime.now().isBefore(deadline)) {
                await InteractionManager.nextFrameOrPoll(
                  const Duration(milliseconds: 50),
                );
                reached = NavigationTracker.currentRoute == target;
                if (!reached && errors.reason() != null) break;
              }
              r = reached
                  ? (status: 'ok', error: null)
                  : (
                      status: errors.stopped == null ? 'timeout' : 'appError',
                      error:
                          errors.stopped ??
                          'Timeout: route "$target" not reached within ${ms}ms '
                              '(currently on "${NavigationTracker.currentRoute}")',
                    );
            case 'double_tap' || 'doubleTap' when target != null:
              final g = await _performPointGesture(
                target,
                kind: 'doubleTap',
                appearWithin: i == 0 ? Duration.zero : _chainStepAppearWithin,
                collectAfter: false,
              );
              r = (status: g.status, error: g.error);
            case 'long_press' || 'longPress' when target != null:
              final ms =
                  int.tryParse(item['durationMs']?.toString() ?? '600') ?? 600;
              final g = await _performPointGesture(
                target,
                kind: 'longPress',
                duration: Duration(milliseconds: ms),
                appearWithin: i == 0 ? Duration.zero : _chainStepAppearWithin,
                collectAfter: false,
              );
              r = (status: g.status, error: g.error);
            case 'swipe' when target != null:
              final direction = item['direction']?.toString() ?? 'up';
              final distance =
                  double.tryParse(item['distance']?.toString() ?? '200') ??
                  200.0;
              final s = await _performSwipe(
                target,
                direction,
                distance,
                appearWithin: i == 0 ? Duration.zero : _chainStepAppearWithin,
                collectAfter: false,
              );
              r = (status: s.status, error: s.error);
            default:
              r = (
                status: 'unsupportedAction',
                error:
                    'unsupported action "$action". Use "tap", "double_tap", '
                    '"long_press", "swipe", "enter_text", "press_key", '
                    '"navigate_to", "toggle_checkbox", "wait_for_route", '
                    '"scroll_into_view", "assert_widget", "wait_for", or '
                    '"clear_text".',
              );
          }
          // Flows always start in a fresh isolate. Stop at the first
          // observed error instead of waiting on a screen it may prevent.
          if (r.status == 'ok' &&
              parameters['failOnError'] == 'true' &&
              ErrorInspector.capturedCount != 0) {
            r = (status: 'appError', error: 'App error detected by this step.');
          }
          if (r.status == 'ok') {
            executedCount++;
          } else {
            // The raw error only: the server names the step and the canonical
            // tool from the chain, so both chain paths read the same
            // (`describeChain`).
            failure = r.error;
            if (failureKind != null) failureKind = _observedKind(failureKind);
          }
          steps.add({
            'index': i,
            'action': action,
            'target': target,
            'status': r.status,
            'note': ?_tapNote,
          });
        }

        // Match standalone text entry. A verified edit still settles and
        // reports its diff, but has no tap or submit to watch for late navigation.
        final verifiedEdit =
            failure == null &&
            steps.isNotEmpty &&
            const {
              'assert_widget',
              'assertWidget',
            }.contains(steps.last['action']) &&
            steps.every(
              (step) => const {
                'enter_text',
                'enterText',
                'type',
                'assert_widget',
                'assertWidget',
              }.contains(step['action']),
            );
        // Reads cannot dispatch a delayed navigation. Still settle, diff
        // and check errors. Count only executed steps, including a failure:
        // a skipped tap does not need a watch, a preceding one does.
        final readOnly = steps.every(
          (step) =>
              step['status'] == 'skipped' ||
              const {
                'assert_widget',
                'assertWidget',
                'wait_for',
                'waitFor',
                'wait_for_route',
                'waitForRoute',
              }.contains(step['action']),
        );
        final after = await _afterAction(
          routeBefore: routeBefore,
          treeBefore: treeBefore,
          lastTap: lastTap,
          watchQuiet: !verifiedEdit && !readOnly,
          trace: trace,
        );
        return ServiceExtensionResponse.result(
          json.encode({
            'status': 'success',
            if (edits > 0) 'recordableText': edits == approvedEdits,
            'executedCount': executedCount,
            'totalActions': decoded.length,
            'steps': steps,
            'failure': ?failure,
            'failureKind': ?failureKind,
            ...after,
          }),
        );
      } catch (e) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.extensionError,
          'Action chain execution failed: $e',
        );
      }
    });
  }
}
