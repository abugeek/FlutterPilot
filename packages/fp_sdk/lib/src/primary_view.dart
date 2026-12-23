import 'dart:ui' show FlutterView;

import 'package:flutter/widgets.dart';

/// Use the same surface for coordinates, settings, pixels and findings.
/// Desktop apps can mount a companion window alongside the main Navigator.
/// With multiple views and no default, a conditional audit must decline.
FlutterView? get primaryView {
  final dispatcher = WidgetsBinding.instance.platformDispatcher;
  return dispatcher.implicitView ?? dispatcher.views.singleOrNull;
}

bool isSecondaryView(Widget widget) {
  if (widget is! View) return false;
  final id = primaryView?.viewId;
  return id != null && widget.view.viewId != id;
}
