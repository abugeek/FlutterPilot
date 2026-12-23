import 'dart:async';
import 'dart:ui' show FlutterView;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// The on-screen keyboard. On a phone it stays up after typing and covers
/// (or, with a resizing Scaffold, clips) the lower part of the screen: a
/// user closes it before tapping a button under it, and so does FlutterPilot.
class SoftKeyboard {
  /// Whether an on-screen keyboard takes up part of any view.
  static bool get isVisible => WidgetsBinding.instance.platformDispatcher.views
      .any((v) => v.viewInsets.bottom > 0);

  /// The OS covers this region even when the Scaffold does not resize.
  /// System insets are physical pixels. Flutter hit tests use logical pixels.
  static double? top(FlutterView? view) {
    if (view == null) return null;
    if (Zone.current[_simulated] case final double inset) {
      return view.physicalSize.height / view.devicePixelRatio - inset;
    }
    if (view.viewInsets.bottom <= 0) return null;
    return (view.physicalSize.height - view.viewInsets.bottom) /
        view.devicePixelRatio;
  }

  static final _simulated = Object();

  /// Restrict audit clips and hit tests to the simulated visible area. Never
  /// report this as a real device keyboard to other concurrent operations.
  static Future<T> measureWithInset<T>(
    double? inset,
    Future<T> Function() run,
  ) => inset == null ? run() : runZoned(run, zoneValues: {_simulated: inset});

  static FlutterView? get _view =>
      WidgetsBinding.instance.platformDispatcher.views.firstOrNull;

  static double? get topY => top(_view);

  /// Only include keyboard geometry while the system reports an inset.
  static Map<String, int>? get geometry {
    final view = _view;
    final y = top(view);
    if (view == null || y == null) return null;
    return {
      'top': y.floor(),
      'height': (view.viewInsets.bottom / view.devicePixelRatio).round(),
    };
  }

  /// A visible assertion should not match a label entirely behind the IME.
  static bool covers(Element element) {
    if (!isVisible) return false;
    final box = element.renderObject;
    if (box is! RenderBox || !box.attached || !box.hasSize) return false;
    final rootNode = box.owner?.rootNode;
    final view = rootNode is RenderView ? rootNode.flutterView : _view;
    final y = top(view);
    return y != null && box.localToGlobal(Offset.zero).dy >= y;
  }

  /// Hides the keyboard, keeping focus (what the back gesture does), and
  /// waits until the app has laid out without it. Returns whether it went.
  static Future<bool> hide({
    Duration timeout = const Duration(seconds: 2),
  }) async {
    if (!isVisible) return false;
    await SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
    final deadline = DateTime.now().add(timeout);
    while (isVisible && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    if (isVisible) return false;
    // One frame so the layout reflects the full-height screen.
    WidgetsBinding.instance.scheduleFrame();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    return true;
  }
}
