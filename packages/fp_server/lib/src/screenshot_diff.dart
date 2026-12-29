import 'dart:convert';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Owns one compressed capture. Its encoded bytes never change.
class ScreenshotFrame {
  ScreenshotFrame(Uint8List bytes, {this.fullScreenScale, this.cropKey})
    : _bytes = bytes;
  ScreenshotFrame.fromBase64(String base64)
    : _base64 = base64,
      fullScreenScale = null,
      cropKey = null;

  final String? cropKey;

  /// Only plain full-screen PNG captures can seed a visual wait.
  final double? fullScreenScale;

  /// Null means unreadable. Never resample a resize into a match or
  /// mistake an encoding difference for a pixel change.
  bool? samePixels(ScreenshotFrame other) {
    if (matches(other)) return true;
    final a = decode(), b = other.decode();
    if (a == null || b == null) return null;
    if (a.width != b.width || a.height != b.height) return false;
    return diffScreenshots(
          a,
          b,
          ignoreStatusBar: false,
          masks: const [],
        ).pixels ==
        0;
  }

  Uint8List? _bytes;
  String? _base64;
  Uint8List get bytes {
    final decoded = _bytes ??= base64Decode(_base64!);
    _base64 = null;
    return decoded;
  }

  int get length => bytes.length;
  bool _validated = false;

  img.Image? decode() {
    try {
      final image = img.decodeImage(bytes);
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
    final a = bytes;
    final b = other.bytes;
    final len = a.length;
    if (len != b.length) return false;
    final wordCount = len >> 2;
    if (wordCount > 0 &&
        (a.offsetInBytes & 3) == 0 &&
        (b.offsetInBytes & 3) == 0) {
      final wa = Uint32List.view(a.buffer, a.offsetInBytes, wordCount);
      final wb = Uint32List.view(b.buffer, b.offsetInBytes, wordCount);
      for (var i = 0; i < wordCount; i++) {
        if (wa[i] != wb[i]) return false;
      }
      for (var i = wordCount << 2; i < len; i++) {
        if (a[i] != b[i]) return false;
      }
    } else {
      for (var i = 0; i < len; i++) {
        if (a[i] != b[i]) return false;
      }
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
    if (decoded == null) return null;
    final rgba = _rgba(decoded);
    if (rgba.numFrames == 1 &&
        !rgba.hasPalette &&
        rgba.lengthInBytes <= availableBytes) {
      _frame = frame;
      _pixels = rgba;
    }
    return rgba;
  }
}

typedef ScreenshotMask = ({
  double left,
  double top,
  double right,
  double bottom,
  String key,
});

/// inspect_widget returns logical coordinates. The PNG is in capture
/// pixels (device pixel ratio times the requested scale).
ScreenshotMask? screenshotBox(String key, Object? bounds, double ratio) {
  if (bounds case {
    'x': num x,
    'y': num y,
    'w': num w,
    'h': num h,
  } when w > 0 && h > 0) {
    return (
      left: x * ratio,
      top: y * ratio,
      right: (x + w) * ratio,
      bottom: (y + h) * ratio,
      key: key,
    );
  }
  return null;
}

img.Image? cropScreenshot(img.Image frame, ScreenshotMask box) {
  final x = box.left.floor().clamp(0, frame.width);
  final y = box.top.floor().clamp(0, frame.height);
  final w = box.right.ceil().clamp(0, frame.width) - x;
  final h = box.bottom.ceil().clamp(0, frame.height) - y;
  if (w <= 0 || h <= 0) return null;
  return img.copyCrop(frame, x: x, y: y, width: w, height: h);
}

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

final int _highlightRgbaWord = () {
  final bytes = Uint8List.fromList([255, 0, 128, 255]);
  return Uint32List.view(bytes.buffer)[0];
}();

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
  final highlightWord = _highlightRgbaWord;
  if (masks.isEmpty) {
    for (var y = start; y < height; y++) {
      final offset = y * width;
      for (var x = 0; x < width; x++) {
        final i = offset + x;
        if (before[i] == after[i]) continue;
        pixels++;
        if (x < minX) minX = x;
        if (x > maxX) maxX = x;
        if (y < minY) minY = y;
        if (y > maxY) maxY = y;
        after[i] = highlightWord;
      }
    }
  } else {
    final rowMasks = <ScreenshotMask>[];
    for (var y = start; y < height; y++) {
      rowMasks.clear();
      for (final box in masks) {
        if (y >= box.top && y <= box.bottom) rowMasks.add(box);
      }
      final offset = y * width;
      pixel:
      for (var x = 0; x < width; x++) {
        final i = offset + x;
        if (before[i] == after[i]) continue;
        for (final box in rowMasks) {
          if (x >= box.left && x <= box.right) {
            continue pixel;
          }
        }
        pixels++;
        if (x < minX) minX = x;
        if (x > maxX) maxX = x;
        if (y < minY) minY = y;
        if (y > maxY) maxY = y;
        after[i] = highlightWord;
      }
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
