import 'dart:convert';
import 'dart:io';

import 'package:fp_server/src/image_budget.dart';
import 'package:image/image.dart' as img;
import 'package:test/test.dart';

void main() {
  test('a 1x readback becomes a half-scale PNG, including on web', () {
    final rgba = [
      for (var i = 0; i < 8; i++) ...[210, 30, 10, 255],
    ];
    for (final data in [
      {'zlib': base64Encode(zlib.encode(rgba))},
      {'rgba': base64Encode(rgba)},
    ]) {
      final png = auditPreview({
        ...data,
        'width': 4,
        'height': 2,
        'scale': 0.5,
      })!.png;
      final image = img.decodePng(base64Decode(png))!;
      expect([image.width, image.height], [2, 1]);
      expect(image.getPixel(0, 0).r, 210);
      expect(auditPreview(png)?.png, png);
    }
    expect(
      auditPreview({'width': 2, 'height': 2, 'scale': 1, 'rgba': ''}),
      isNull,
    );
  });
}
