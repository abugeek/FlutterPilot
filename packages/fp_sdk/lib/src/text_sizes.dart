import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Two text sizes that are wrong whatever the design: one too small to read,
/// and a heading smaller than the text under it. A heading is only what the
/// app itself marks as one (an AppBar or dialog title, `Semantics(header:)`);
/// what merely looks like a title is the designer's call.
class TextSizes {
  /// Smaller than this is hard to read at the default text size.
  static const minimum = 10.0;

  static const _limit = 20;

  final _small = <({Element element, String text, double size})>[];
  final _headings = <({Element element, String text, double size})>[];
  final _bodyChars = <double, int>{};

  void observe(Element element, RenderParagraph paragraph) {
    final size = paragraph.text.style?.fontSize;
    final text = paragraph.text.toPlainText().trim();
    // A count in a badge or a unit is a mark more than a text.
    if (size == null || size <= 0 || text.length <= 3) return;
    final entry = (element: element, text: text, size: size);
    if (size < minimum && _small.length < _limit) _small.add(entry);
    if (_isHeading(element)) {
      if (_headings.length < _limit) _headings.add(entry);
    } else {
      _bodyChars[size] = (_bodyChars[size] ?? 0) + text.length;
    }
  }

  static bool _isHeading(Element element) {
    var heading = false;
    var levels = 0;
    element.visitAncestorElements((a) {
      final widget = a.widget;
      if (widget is Semantics && widget.properties.header == true) {
        heading = true;
      }
      return !heading && ++levels < 12;
    });
    return heading;
  }

  /// The size most of the screen's text has, or null with too little of it
  /// to tell.
  double? get _body {
    double? size;
    var most = 40;
    _bodyChars.forEach((s, chars) {
      if (chars > most) (size, most) = (s, chars);
    });
    return size;
  }

  List<Map<String, dynamic>> findings(String? Function(Element) sourceOf) {
    final body = _body;
    Map<String, dynamic> row(
      ({Element element, String text, double size}) e,
      String issue,
    ) => {
      'text': e.text.length > 40 ? '${e.text.substring(0, 40)}…' : e.text,
      'issue': issue,
      'source': sourceOf(e.element),
    };
    String sp(double size) =>
        '${size.toStringAsFixed(size == size.roundToDouble() ? 0 : 1)} sp';
    return [
      if (body != null)
        for (final e in _headings)
          if (e.size < body)
            row(
              e,
              'a heading of ${sp(e.size)}, smaller than the body text of '
              '${sp(body)}',
            ),
      for (final e in _small)
        row(e, '${sp(e.size)}, under ${sp(minimum)} is hard to read'),
    ];
  }
}
