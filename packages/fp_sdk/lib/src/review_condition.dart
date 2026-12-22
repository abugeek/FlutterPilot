import 'package:flutter/widgets.dart';

import 'app_settings_override.dart';
import 'soft_keyboard.dart';
import 'primary_view.dart';

/// Keep temporary settings in the isolate. Even if the MCP client disconnects
/// while taking a preview, the SDK still unwinds the override.
class ReviewCondition {
  static bool _active = false;
  static ({String condition, String viewport})? _measuring;

  /// Rendering errors observed during a review may originate behind a
  /// dialog. This describes when they occurred, without assigning blame.
  static ({String condition, String viewport})? get measuring => _measuring;

  static Future<Map<String, dynamic>> run(
    String name,
    Future<Map<String, dynamic>> Function() measure,
  ) async {
    if (!const {
      'current',
      'largeText',
      'keyboardOpen',
      'simulatedKeyboard',
    }.contains(name)) {
      throw ArgumentError('Unknown layout condition.');
    }
    if (_active) throw StateError('Another layout review is in progress.');
    _active = true;
    try {
      return await _measure(name, measure);
    } finally {
      _active = false;
    }
  }

  // Focus and text entry can finish before Android presents the IME. Only
  // wait on an explicit request, never refocus or type to force it open.
  static Future<void> _waitForKeyboard() async {
    final focus = FocusManager.instance.primaryFocus;
    if (SoftKeyboard.isVisible ||
        focus?.context?.findAncestorWidgetOfExactType<EditableText>() == null) {
      return;
    }
    final view = primaryView;
    if (view == null) return;
    var prior = 0.0;
    var stable = 0;
    for (var i = 0; i < 40 && focus!.hasFocus; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 40));
      final inset = view.viewInsets.bottom;
      stable = inset > 0 && inset == prior ? stable + 1 : 0;
      if (stable >= 3) return;
      prior = inset;
    }
  }

  static Future<Map<String, dynamic>> _measure(
    String name,
    Future<Map<String, dynamic>> Function() measure,
  ) async {
    final settings = AppSettingsOverride.instance;
    if (name == 'keyboardOpen' && settings.keyboardInset == null) {
      await _waitForKeyboard();
    }
    final originalScale = settings.textScale;
    final originalInset = settings.keyboardInset;
    final original = settings.effectiveMedia();
    final view = primaryView;
    if (view == null || original == null) {
      throw StateError(
        'Review requires an identifiable primary view with a Navigator MediaQuery.',
      );
    }
    final real = view.viewInsets.bottom / view.devicePixelRatio;
    final height = view.physicalSize.height / view.devicePixelRatio;
    final simulate = name == 'simulatedKeyboard';
    final large = name == 'largeText';
    final inset = simulate
        ? (height / 3).clamp(1, 340).roundToDouble()
        : original.inset;
    final scale = large ? 2.0 : original.scale;
    final result = <String, dynamic>{};
    final condition = <String, dynamic>{
      'name': name,
      'verified': false,
      'restored': false,
    };
    final unavailable =
        name == 'keyboardOpen' &&
        (real <= 0 ||
            originalInset != null ||
            (real - original.inset).abs() > 0.5);
    if (unavailable || (simulate && real > 0)) {
      return {
        'condition': {...condition, 'restored': true},
        'unavailable': unavailable
            ? 'Focus a field and confirm the real keyboard is open without an inset override.'
            : 'Close the real keyboard before simulating one.',
      };
    }
    bool matches() {
      final current = settings.effectiveMedia();
      return primaryView?.viewId == view.viewId &&
          current != null &&
          current.scale == scale &&
          (current.inset - inset).abs() <= 0.5 &&
          (view.viewInsets.bottom / view.devicePixelRatio - real).abs() <= 0.5;
    }

    final width = view.physicalSize.width / view.devicePixelRatio;
    _measuring = (
      condition: name,
      viewport: '${width.round()}x${height.round()}',
    );
    try {
      if (large) await settings.setTextScale(2);
      if (simulate) await settings.setKeyboardInset(inset);
      if (matches()) {
        result.addAll(
          await SoftKeyboard.measureWithInset(simulate ? inset : null, measure),
        );
        if (matches()) {
          condition.addAll({
            'verified': true,
            'scale': scale,
            'inset': inset,
            'deviceInset': real,
          });
        }
      }
      if (condition['verified'] != true) {
        result['unavailable'] =
            'Could not verify $name at the Navigator before and after measurement.';
        result.remove('conditionPreview');
      }
    } finally {
      _measuring = null;
      if (large) await settings.setTextScale(originalScale);
      if (simulate) await settings.setKeyboardInset(originalInset);
      condition['restored'] =
          settings.textScale == originalScale &&
          settings.keyboardInset == originalInset &&
          settings.effectiveMedia() == original;
    }
    return {...result, 'condition': condition};
  }
}
