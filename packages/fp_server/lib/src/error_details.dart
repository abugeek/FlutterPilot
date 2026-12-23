final _frame = RegExp(r'^#\d+\s');

/// An uncaught error in one of the app's extensions arrives with its whole
/// stack: 500 frames of a widget tree walk is 65 KB. Keeps the message and
/// the first [frames] frames outside the framework.
String shortErrorDetails(String details, {int frames = 5}) {
  final out = <String>[];
  var kept = 0, dropped = 0;
  for (final line in details.split('\n')) {
    if (!_frame.hasMatch(line)) {
      out.add(line);
    } else if (kept < frames &&
        !line.contains('(package:flutter/') &&
        !line.contains('(dart:')) {
      kept++;
      out.add(line);
    } else {
      dropped++;
    }
  }
  final text = out.join('\n').trimRight();
  return dropped == 0 ? text : '$text\n($dropped more stack frames)';
}
