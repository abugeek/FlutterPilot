import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// mcp_dart validates image data with a regular expression that overflows
/// the stack above ~3 MB of base64, turning the whole call into "Internal
/// server error". Images are also paid for in tokens: keep them well below.
const int maxImageBase64Chars = 2000000;

/// [base64Png] scaled down until it fits [maxChars], or unchanged when it
/// already fits or isn't a PNG.
String fitBase64Png(String base64Png, {int maxChars = maxImageBase64Chars}) {
  if (base64Png.length <= maxChars) return base64Png;
  final image = img.decodePng(base64Decode(base64Png));
  if (image == null) return base64Png;
  var factor = sqrt(maxChars / base64Png.length) * 0.9;
  while (true) {
    final resized = base64Encode(
      img.encodePng(
        img.copyResize(
          image,
          width: max(1, (image.width * factor).round()),
          interpolation: img.Interpolation.average,
        ),
      ),
    );
    if (resized.length <= maxChars || factor < 0.05) return resized;
    factor *= 0.7;
  }
}

/// Encode the audit's existing readback here, off the app's UI isolate.
/// Older SDKs returned a PNG from a second capture.
({String png, bool capped})? auditPreview(Object? pixels) {
  if (pixels is String) {
    return pixels.isEmpty ? null : (png: pixels, capped: false);
  }
  if (pixels case {
    'width': int width,
    'height': int height,
    'scale': num scale,
  }) {
    if (width <= 0 ||
        width > 4096 ||
        height <= 0 ||
        height > 4096 ||
        width * height > 2097152 ||
        scale <= 0 ||
        !scale.isFinite) {
      return null;
    }
    try {
      final bytes = switch (pixels) {
        {'zlib': String data} => zlib.decode(base64Decode(data)) as Uint8List,
        {'rgba': String data} => base64Decode(data),
        _ => null,
      };
      if (bytes == null || bytes.length != width * height * 4) return null;
      final source = img.Image.fromBytes(
        width: width,
        height: height,
        bytes: bytes.buffer,
        numChannels: 4,
      );
      final ratio = min(
        scale.toDouble(),
        min(4096 / max(width, height), sqrt(2000000 / (width * height))),
      );
      final preview = ratio == 1
          ? source
          : img.copyResize(
              source,
              width: (width * ratio).ceil(),
              height: (height * ratio).ceil(),
              interpolation: img.Interpolation.average,
            );
      return (
        png: base64Encode(img.encodePng(preview, level: 1)),
        capped: ratio < scale,
      );
    } on FormatException {
      return null;
    }
  }
  return null;
}
