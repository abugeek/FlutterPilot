import 'dart:math';
import 'dart:typed_data';

import 'package:fp_server/src/screenshot_diff.dart';
import 'package:image/image.dart' as img;
import 'package:test/test.dart';

void main() {
  test(
    'a crop uses capture pixels and never falls back to the full screen',
    () {
      final image = img.Image(width: 585, height: 1266);
      image.setPixelRgb(232, 102, 255, 0, 0);
      final button = screenshotBox('save', {
        'x': 155,
        'y': 68,
        'w': 81,
        'h': 48,
      }, 1.5)!;
      final crop = cropScreenshot(image, button)!;
      expect(crop.width, 122);
      expect(crop.height, 72);
      expect(crop.getPixel(0, 0).r, 255);
      expect(screenshotBox('missing', null, 1.5), isNull);
      final outside = screenshotBox('row', {
        'x': 0,
        'y': 900,
        'w': 70,
        'h': 42,
      }, 1.5)!;
      expect(cropScreenshot(image, outside), isNull);
    },
  );

  test('visual waits compare decoded pixels and treat resizing as change', () {
    final image = img.Image(width: 8, height: 8, numChannels: 4);
    final baseline = ScreenshotFrame(img.encodePng(image));
    final reencoded = ScreenshotFrame(img.encodePng(image, level: 0));
    expect(baseline.matches(reencoded), isFalse);
    expect(baseline.samePixels(reencoded), isTrue);
    image.setPixelRgba(2, 3, 0, 0, 0, 1);
    expect(baseline.samePixels(ScreenshotFrame(img.encodePng(image))), isFalse);
    final resized = img.Image(width: 9, height: 8, numChannels: 4);
    expect(
      baseline.samePixels(ScreenshotFrame(img.encodePng(resized))),
      isFalse,
    );
    expect(baseline.samePixels(ScreenshotFrame(Uint8List(4))), isNull);
  });

  test('only the most recent named baseline fits in spare budget', () {
    final cache = BaselinePixels();
    final bytes = img.encodePng(img.Image(width: 8, height: 8, numChannels: 4));
    final first = ScreenshotFrame(bytes);
    final second = ScreenshotFrame(bytes);
    final decoded = cache.read(first, availableBytes: 256)!;
    expect(cache.read(first, availableBytes: 256), same(decoded));
    expect(cache.read(second, availableBytes: 256), isNot(same(decoded)));
    final again = cache.read(first, availableBytes: 256)!;
    expect(again, isNot(same(decoded)));
    cache.reset();
    expect(cache.read(first, availableBytes: 256), isNot(same(again)));
    final uncached = cache.read(first, availableBytes: 255);
    expect(uncached, isNotNull);
    expect(cache.read(first, availableBytes: 255), isNot(same(uncached)));
  });

  test('identical compressed frames require a valid decode', () {
    final bytes = img.encodePng(img.Image(width: 4, height: 6));
    final frame = ScreenshotFrame(bytes);
    expect(frame.matches(ScreenshotFrame(Uint8List.fromList(bytes))), isTrue);
    expect(frame.matches(ScreenshotFrame(Uint8List.fromList(bytes))), isTrue);
    final changed = Uint8List.fromList(bytes)..last ^= 1;
    expect(frame.matches(ScreenshotFrame(changed)), isFalse);
    final invalid = ScreenshotFrame(Uint8List.fromList([1, 2, 3]));
    expect(frame.matches(invalid), isFalse);
    expect(invalid.matches(invalid), isFalse);
    expect(invalid.decode(), isNull);
  });

  test('different encodings and sizes can have identical pixels', () {
    final first = img.Image(width: 8, height: 8, numChannels: 3);
    final second = img.Image(
      width: 4,
      height: 6,
      numChannels: 4,
      format: img.Format.uint16,
    );
    for (final pixel in second) {
      pixel.a = 65535;
    }
    expect(second.getPixel(0, 0).a, 65535);
    final result = diffScreenshots(
      first,
      second,
      ignoreStatusBar: false,
      masks: [],
    );
    expect(result.pixels, 0);
    expect(result.percent, 0);
    expect(result.bounds, isNull);
    expect(result.highlight, isNull);
  });

  test(
    'alpha counts, status bar and inclusive masks do not, highlights match',
    () {
      final first = img.Image(width: 10, height: 20, numChannels: 4);
      final second = first.clone()
        ..setPixelRgba(0, 0, 255, 0, 0, 255)
        ..setPixelRgba(2, 5, 255, 0, 0, 255)
        ..setPixelRgba(6, 8, 0, 0, 0, 1)
        ..setPixelRgba(9, 9, 0, 1, 0, 0);
      final result = diffScreenshots(
        first,
        second,
        ignoreStatusBar: true,
        masks: [(left: 1.0, right: 2.0, top: 2.0, bottom: 5.0, key: 'ignore')],
      );
      expect(result.pixels, 2);
      expect(result.percent, closeTo(200 / 190, 1e-9));
      expect(result.bounds, {'x': 6, 'y': 8, 'width': 4, 'height': 2});
      expect(result.region, 'middle-right');
      expect(result.highlight!.getPixel(6, 8).toList(), [255, 0, 128, 255]);
      expect(result.highlight!.getPixel(2, 5).toList(), [255, 0, 0, 255]);
      expect(first.getPixel(6, 8).toList(), [0, 0, 0, 0]);
    },
  );

  test(
    'packed comparisons agree with a per-channel reference on odd sizes',
    () {
      final random = Random(17);
      for (final channels in [3, 4]) {
        for (var n = 0; n < 20; n++) {
          final w = 1 + random.nextInt(50), h = 1 + random.nextInt(50);
          final first = img.Image(width: w, height: h, numChannels: channels);
          final second = first.clone();
          var expected = 0;
          for (var y = 0; y < h; y++) {
            for (var x = 0; x < w; x++) {
              if (random.nextBool()) continue;
              final p = second.getPixel(x, y);
              p[random.nextInt(channels)] = random.nextInt(256);
              final ref = first.getPixel(x, y);
              if (p.r != ref.r ||
                  p.g != ref.g ||
                  p.b != ref.b ||
                  p.a != ref.a) {
                expected++;
              }
            }
          }
          final result = diffScreenshots(
            first,
            second,
            ignoreStatusBar: false,
            masks: [],
          );
          expect(result.pixels, expected);
          expect(result.percent, closeTo(100 * expected / (w * h), 1e-9));
        }
      }
    },
  );
}
