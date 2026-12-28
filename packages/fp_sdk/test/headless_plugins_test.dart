import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fp_sdk/src/headless_plugins.dart';
import 'package:fp_sdk/src/platform_channel_mocks.dart';

void main() {
  const pigeon = StandardMessageCodec();
  const methods = StandardMethodCodec();
  const prefs = 'dev.flutter.pigeon.shared_preferences_foundation.';
  const secure = 'plugins.it_nomads.com/flutter_secure_storage';
  late Directory dir;

  Object? pref(String method, List<Object?> args) =>
      (pigeon.decodeMessage(
                PlatformChannelMocks.standIn!(
                  '$prefs$method',
                  pigeon.encodeMessage(args),
                ),
              )
              as List)
          .single;
  ByteData? call(String channel, String method, [Object? args]) =>
      PlatformChannelMocks.standIn!(
        channel,
        methods.encodeMethodCall(MethodCall(method, args)),
      );

  setUp(() {
    dir = Directory.systemTemp.createTempSync('fp_headless_');
    HeadlessPlugins.install(dir.path);
  });
  tearDown(() {
    PlatformChannelMocks.standIn = null;
    dir.deleteSync(recursive: true);
  });

  test('preferences are kept across a restart, by prefix and allow list', () {
    pref('LegacyUserDefaultsApi.setBool', ['flutter.dark', true]);
    pref('LegacyUserDefaultsApi.setValue', ['flutter.name', 'Ann']);
    pref('UserDefaultsApi.set', ['async', 1.5, null]);
    HeadlessPlugins.install(dir.path);
    expect(pref('LegacyUserDefaultsApi.getAll', ['flutter.', null]), {
      'flutter.dark': true,
      'flutter.name': 'Ann',
    });
    expect(
      pref('UserDefaultsApi.getKeys', [
        ['async'],
        null,
      ]),
      ['async'],
    );
    expect(
      pref('LegacyUserDefaultsApi.clear', [
        'flutter.',
        ['flutter.dark'],
      ]),
      true,
    );
    expect(pref('UserDefaultsApi.getValue', ['flutter.dark', null]), isNull);
    expect(pref('UserDefaultsApi.getValue', ['flutter.name', null]), 'Ann');
  });

  test('secure storage', () {
    call(secure, 'write', {'key': 'token', 'value': 'abc'});
    HeadlessPlugins.install(dir.path);
    expect(
      methods.decodeEnvelope(call(secure, 'read', {'key': 'token'})!),
      'abc',
    );
    call(secure, 'delete', {'key': 'token'});
    expect(methods.decodeEnvelope(call(secure, 'readAll')!), isEmpty);
  });

  test('a channel it does not know stays unanswered', () {
    expect(call('some.plugin/camera', 'takePicture'), isNull);
    expect(call('flutter/platform', 'listen'), isNull);
    expect(
      methods.decodeEnvelope(call('some.plugin/events', 'listen')!),
      isNull,
    );
  });
}
