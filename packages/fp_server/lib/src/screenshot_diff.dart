import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Owns one compressed capture. Its encoded bytes never change.
class ScreenshotFrame {
  ScreenshotFrame(this._bytes);
  final Uint8List _bytes;
  int get length => _bytes.length;
  bool _validated = false;

  img.Image? decode() {
    try {
      final image = img.decodeImage(_bytes);
      if (image == null || !image.isValid) return null;
      _validated = true;
      return image;
    } catch (_) {
      // A truncated stream can throw instead of returning null.
      return null;
    }
  }

  /// Byte equality proves identical pixels only for a decodable baseline.
  /// Different encodings of the same pixels still need normal comparison.
  bool matches(ScreenshotFrame other) {
    if (length != other.length) return false;
    for (var i = 0; i < length; i++) {
      if (_bytes[i] != other._bytes[i]) return false;
    }
    return _validated || decode() != null;
  }
}

/// Reuse at most one named baseline across changed frames. This stays
/// inside the existing baseline byte budget. Reset before saving or
/// evicting any baseline. Crops and highlighted outputs never live here.
class BaselinePixels {
  ScreenshotFrame? _frame;
  img.Image? _pixels;

  void reset() {
    _frame = null;
    _pixels = null;
  }

  img.Image? read(ScreenshotFrame frame, {required int availableBytes}) {
    if (identical(frame, _frame) && _pixels!.lengthInBytes <= availableBytes) {
      return _pixels;
    }
    reset();
    final decoded = frame.decode();
    if (decoded != null &&
        decoded.numFrames == 1 &&
        !decoded.hasPalette &&
        decoded.lengthInBytes <= availableBytes) {
      _frame = frame;
      _pixels = decoded;
    }
    return decoded;
  }
}

typedef ScreenshotMask = ({
  double left,
  double top,
  double right,
  double bottom,
  String key,
});

class ScreenshotDiff {
  const ScreenshotDiff({
    this.pixels = 0,
    this.percent = 0,
    this.bounds,
    this.region,
    this.highlight,
  });

  final int pixels;
  final double percent;
  final Map<String, int>? bounds;
  final String? region;
  final img.Image? highlight;
}

img.Image _rgba(img.Image image) =>
    image.format == img.Format.uint8 &&
        image.numChannels == 4 &&
        !image.hasPalette
    ? image
    : image.convert(format: img.Format.uint8, numChannels: 4);

/// Takes ownership of [current] for highlighting. The original encoded
/// screenshot remains untouched for comparePrevious. RGBA words are compared
/// for equality only, so the host's endianness doesn't affect the result.
ScreenshotDiff diffScreenshots(
  img.Image baseline,
  img.Image current, {
  required bool ignoreStatusBar,
  required List<ScreenshotMask> masks,
}) {
  final width = current.width;
  final height = current.height;
  if (baseline.width != width || baseline.height != height) {
    baseline = img.copyResize(baseline, width: width, height: height);
  }
  final frame = _rgba(current);
  final before = Uint32List.sublistView(_rgba(baseline).toUint8List());
  final after = Uint32List.sublistView(frame.toUint8List());
  final start = ignoreStatusBar ? (height * 0.06).round() : 0;
  var minX = width, minY = height, maxX = 0, maxY = 0;
  var pixels = 0;
  for (var y = start; y < height; y++) {
    final offset = y * width;
    pixel:
    for (var x = 0; x < width; x++) {
      final i = offset + x;
      if (before[i] == after[i]) continue;
      for (final box in masks) {
        if (x >= box.left &&
            x <= box.right &&
            y >= box.top &&
            y <= box.bottom) {
          continue pixel;
        }
      }
      pixels++;
      if (x < minX) minX = x;
      if (x > maxX) maxX = x;
      if (y < minY) minY = y;
      if (y > maxY) maxY = y;
      frame.setPixelRgba(x, y, 255, 0, 128, 255);
    }
  }
  if (pixels == 0) return const ScreenshotDiff();
  final midX = (minX + maxX) ~/ 2;
  final midY = (minY + maxY) ~/ 2;
  final vert = midY < height * .33
      ? 'top'
      : (midY > height * .66 ? 'bottom' : 'middle');
  final horiz = midX < width * .33
      ? 'left'
      : (midX > width * .66 ? 'right' : 'center');
  return ScreenshotDiff(
    pixels: pixels,
    percent: pixels / (width * (height - start)) * 100,
    bounds: {
      'x': minX,
      'y': minY,
      'width': maxX - minX + 1,
      'height': maxY - minY + 1,
    },
    region: '$vert-$horiz',
    highlight: frame,
  );
}
