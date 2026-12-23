import 'dart:typed_data';

import 'package:fp_server/src/device_runtime_context.dart';
import 'package:fp_server/src/screenshot_diff.dart';
import 'package:test/test.dart';

void main() {
  test('keeps scheduler and isolate state independent per device', () async {
    final first = DeviceRuntimeContext(
      deviceId: 'ios',
      uri: 'ws://127.0.0.1:1/ios/ws',
    );
    final second = DeviceRuntimeContext(
      deviceId: 'android',
      uri: 'ws://127.0.0.1:2/android/ws',
    );

    first.cachedMainIsolateId = 'isolate-ios';
    second.cachedMainIsolateId = 'isolate-android';
    expect(first.cachedMainIsolateId, isNot(second.cachedMainIsolateId));
    expect(first.scheduler, isNot(same(second.scheduler)));
    first.previousScreenshot = ScreenshotFrame(Uint8List(1));
    first.interactiveElements.render([]);
    expect(second.previousScreenshot, isNull);
    expect(
      second.interactiveElements.render([], diff: true),
      contains('elements'),
    );

    await first.dispose();
    expect(first.cachedMainIsolateId, isNull);
    expect(first.previousScreenshot, isNull);
    expect(
      first.interactiveElements.render([], diff: true),
      contains('elements'),
    );
    expect(second.cachedMainIsolateId, 'isolate-android');

    await second.dispose();
  });
}
