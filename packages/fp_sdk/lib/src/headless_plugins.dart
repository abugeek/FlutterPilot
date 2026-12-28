import 'dart:io';

import 'package:flutter/services.dart';

import 'platform_channel_mocks.dart';

/// Answers the plugin channels most apps need before their first frame, for
/// a headless run where no native side exists. A mock set with
/// `mock_platform_channel` wins; a channel not covered here stays unanswered
/// ("no plugin"), as it is listed by that tool.
class HeadlessPlugins {
  HeadlessPlugins._(this._file);

  static const _prefs = 'dev.flutter.pigeon.shared_preferences_foundation.';
  static const _secure = 'plugins.it_nomads.com/flutter_secure_storage';
  static const _codec = StandardMethodCodec();
  static const _pigeon = _PigeonCodec();

  final File _file;

  /// `prefs` and `secure`: each a key-value store, kept in [_file] so they
  /// outlive a hot restart, as on a device.
  final _stores = <String, Map<String, Object?>>{'prefs': {}, 'secure': {}};

  static void install(String dataDir) {
    final self = HeadlessPlugins._(File('$dataDir/plugins.bin'));
    PlatformChannelMocks.standIn = self._answer;
    try {
      final bytes = self._file.readAsBytesSync();
      final saved = _pigeon.decodeMessage(ByteData.sublistView(bytes)) as Map;
      for (final name in self._stores.keys) {
        self._stores[name] = (saved[name] as Map).cast<String, Object?>();
      }
    } on FileSystemException {
      // The first run.
    }
  }

  /// The reply in the native side's place, or null when [channel] is not
  /// covered.
  ByteData? _answer(String channel, ByteData? message) {
    if (message == null) return null;
    if (channel.startsWith(_prefs)) {
      final args = _pigeon.decodeMessage(message);
      final method = channel.substring(_prefs.length);
      return _pigeon.encodeMessage([
        _preferences(method, args is List ? args : const []),
      ]);
    }
    if (channel.startsWith('flutter/')) return null;
    final MethodCall call;
    try {
      call = _codec.decodeMethodCall(message);
    } catch (_) {
      return null;
    }
    if (channel == _secure) return _secureStorage(call);
    return switch ((channel, call.method)) {
      ('dev.fluttercommunity.plus/connectivity', 'check') => _ok(['wifi']),
      ('dev.fluttercommunity.plus/package_info', 'getAll') => _ok({
        'appName': 'headless',
        'packageName': 'headless',
        'version': '1.0.0',
        'buildNumber': '1',
        'buildSignature': '',
      }),
      // An EventChannel's stream: it opens and stays quiet until
      // mock_platform_channel(event: ...) delivers something.
      (_, 'listen' || 'cancel') => _ok(null),
      _ => null,
    };
  }

  ByteData _ok(Object? result) => _codec.encodeSuccessEnvelope(result);

  ByteData? _secureStorage(MethodCall call) {
    final store = _stores['secure']!;
    final args = call.arguments is Map ? call.arguments as Map : const {};
    final key = args['key'];
    switch (call.method) {
      case 'read':
        return _ok(store[key]);
      case 'readAll':
        return _ok(store);
      case 'containsKey':
        return _ok(store.containsKey(key));
      case 'isProtectedDataAvailable':
        return _ok(true);
      case 'write':
        store['$key'] = args['value'];
      case 'delete':
        store.remove(key);
      case 'deleteAll':
        store.clear();
      default:
        return null;
    }
    _save();
    return _ok(null);
  }

  /// Both APIs of shared_preferences_foundation: `LegacyUserDefaultsApi`
  /// (a key prefix and an allow list) and `UserDefaultsApi` (an allow list).
  Object? _preferences(String method, List<Object?> args) {
    final store = _stores['prefs']!;
    Iterable<String> matching(String prefix, Object? allowed) =>
        store.keys.where(
          (key) =>
              key.startsWith(prefix) &&
              (allowed is! List || allowed.contains(key)),
        );
    switch (method.split('.').take(2).join('.')) {
      case 'LegacyUserDefaultsApi.getAll':
        return {
          for (final key in matching(args[0] as String, args[1]))
            key: store[key],
        };
      case 'LegacyUserDefaultsApi.clear':
        matching(args[0] as String, args[1]).toList().forEach(store.remove);
        _save();
        return true;
      case 'UserDefaultsApi.getAll':
        return {for (final key in matching('', args[0])) key: store[key]};
      case 'UserDefaultsApi.getKeys':
        return matching('', args[0]).toList();
      case 'UserDefaultsApi.getValue':
        return store[args[0]];
      case 'UserDefaultsApi.clear':
        matching('', args[0]).toList().forEach(store.remove);
      case 'LegacyUserDefaultsApi.remove':
        store.remove(args[0]);
      default:
        // setBool, setDouble, setValue, set.
        store[args[0] as String] = args[1];
    }
    _save();
    return null;
  }

  void _save() {
    final data = _pigeon.encodeMessage(_stores)!;
    _file.parent.createSync(recursive: true);
    _file.writeAsBytesSync(Uint8List.sublistView(data));
  }
}

/// Pigeon's codec: the standard one, with custom types from 129 up (here
/// only an options object, whose fields do not matter).
class _PigeonCodec extends StandardMessageCodec {
  const _PigeonCodec();

  @override
  Object? readValueOfType(int type, ReadBuffer buffer) =>
      type >= 129 ? readValue(buffer) : super.readValueOfType(type, buffer);
}
