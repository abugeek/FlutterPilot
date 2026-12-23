import 'dart:convert';
import 'dart:developer';
import 'package:flutter/foundation.dart';
import 'package:riverpod/riverpod.dart';
import 'package:fp_sdk/fp_sdk.dart';

/// A [ProviderObserver] that tracks Riverpod provider changes for FlutterPilot.
///
/// Registers a `riverpod` state setter with [FlutterPilot] and exposes a
/// `ext.flutterpilot.getRiverpodStates` service extension for reading current
/// provider states.
///
/// ## Setup
/// ```dart
/// void main() {
///   FlutterPilot.initialize();
///   runApp(ProviderScope(
///     observers: [RiverpodPilotObserver()],
///     child: const MyApp(),
///   ));
/// }
/// ```
base class RiverpodPilotObserver extends ProviderObserver {
  static final Map<String, dynamic> _states = {};
  static final Map<String, dynamic> _providers = {};
  static final Map<String, ProviderContainer> _containers = {};
  static bool _initialized = false;
  static const int _maxEntries = 100;

  RiverpodPilotObserver() {
    register();
  }

  /// Explicitly registers Riverpod capabilities with FlutterPilot.
  static void register() {
    if (kReleaseMode) return; // nothing can ask for it there
    if (!_initialized) {
      _initialized = true;
      _registerExtension();
    }
  }

  static String? _resolveProviderKey(String query) {
    if (_providers.containsKey(query)) return query;
    final qLower = query.toLowerCase();
    final exactCaseInsensitive = _providers.keys
        .where((k) => k.toLowerCase() == qLower)
        .toList();
    if (exactCaseInsensitive.isNotEmpty) return exactCaseInsensitive.first;
    final matches = _providers.keys
        .where((k) => k.toLowerCase().contains(qLower))
        .toList();
    if (matches.length == 1) return matches.first;
    return null;
  }

  static void _registerExtension() {
    FlutterPilot.registerCapability(
      'riverpod',
      version: '1',
      extensions: ['ext.flutterpilot.getRiverpodStates'],
    );
    if (!FlutterPilot.isInitialized) {
      debugPrint(
        'FlutterPilot: RiverpodPilotObserver registered before '
        'FlutterPilot.initialize(). Call FlutterPilot.initialize() first.',
      );
    }

    FlutterPilot.registerStateSetter('riverpod', (name, value) async {
      final resolvedName = _resolveProviderKey(name);
      if (resolvedName == null) {
        final matches = _providers.keys
            .where((k) => k.toLowerCase().contains(name.toLowerCase()))
            .toList();
        if (matches.length > 1) {
          throw Exception(
            'Multiple providers match "$name": ${matches.join(', ')}. Please specify the exact name.',
          );
        }
        final available = _providers.keys.take(5).join(', ');
        throw Exception(
          'Provider "$name" not found or not yet active. Available candidates: ${available.isEmpty ? 'none' : available}',
        );
      }

      final container = _containers[resolvedName];
      if (container == null) {
        throw Exception(
          'No ProviderContainer found for "$resolvedName". Is the app running?',
        );
      }

      final provider = _providers[resolvedName];
      if (provider == null) {
        throw Exception(
          'Provider "$resolvedName" not found or not yet active.',
        );
      }

      dynamic parsedValue = value;
      if (value is String) {
        try {
          parsedValue = json.decode(value);
        } catch (_) {
          parsedValue = value;
        }
      }

      try {
        final dynamic dynamicProvider = provider;
        final dynamic notifier = container.read(dynamicProvider.notifier);

        final Object? current = notifier.state;
        if (current is double && parsedValue is int) {
          parsedValue = parsedValue.toDouble();
        }
        try {
          notifier.state = parsedValue;
        } on TypeError {
          // An enum or class can't be built from a JSON value (no
          // reflection in Flutter), so say what to do instead.
          throw Exception(
            '$resolvedName holds a ${current.runtimeType} ($current); a JSON '
            'value (${parsedValue.runtimeType}) can\'t be converted to it. '
            'set_state works for bool/num/String/List/Map states — for '
            '${current is Enum ? 'an enum' : 'a class'} state, drive the UI '
            '(the widget that changes it) instead.',
          );
        } catch (e) {
          throw Exception(
            'Provider "$resolvedName" (type: ${notifier.runtimeType}) does not support direct state injection: $e',
          );
        }
        return {
          'status': 'success',
          'name': resolvedName,
          'newValue': parsedValue,
        };
      } catch (e) {
        if (e is Exception) rethrow;
        throw Exception('Failed to set state for "$resolvedName": $e');
      }
    });

    FlutterPilot.registerStateReader('riverpod', (name) {
      final resolvedName = _resolveProviderKey(name) ?? name;
      final entry = _states[resolvedName];
      if (entry == null) return null;
      return entry['value']?.toString();
    });

    registerExtension('ext.flutterpilot.getRiverpodStates', (
      method,
      parameters,
    ) async {
      return ServiceExtensionResponse.result(json.encode({'states': _states}));
    });
  }

  static void _cleanStaleEntries() {
    if (_states.length >= _maxEntries) {
      final staleKeys = _states.keys
          .where((k) => !_providers.containsKey(k))
          .toList();
      for (final k in staleKeys) {
        _states.remove(k);
      }
    }
  }

  /// Clears all tracked state. Call on hot-restart to prevent stale data.
  static void reset() {
    _states.clear();
    _providers.clear();
    _containers.clear();
    _initialized = false;
  }

  static String _providerKey(ProviderObserverContext context) {
    final customName = context.provider.name;
    if (customName != null && customName.isNotEmpty) {
      return customName;
    }
    return context.provider.runtimeType.toString();
  }

  static Map<String, dynamic> _formatStateValue(Object? value) {
    final entry = <String, dynamic>{
      'value': value?.toString() ?? 'null',
      'type': value.runtimeType.toString(),
      'timestamp': DateTime.now().toIso8601String(),
    };
    if (value is AsyncValue) {
      entry['async'] = {
        'isLoading': value.isLoading,
        'hasValue': value.hasValue,
        'hasError': value.hasError,
        'value': value.hasValue ? (value as dynamic).value?.toString() : null,
        'error': value.hasError ? (value as dynamic).error?.toString() : null,
      };
    }
    return entry;
  }

  @override
  void didUpdateProvider(
    ProviderObserverContext context,
    Object? previousValue,
    Object? newValue,
  ) {
    if (kReleaseMode) return;
    final name = _providerKey(context);
    final typeName = context.provider.runtimeType.toString();
    _providers[name] = context.provider;
    _containers[name] = context.container;
    if (name != typeName) {
      _providers[typeName] = context.provider;
      _containers[typeName] = context.container;
    }

    _states[name] = _formatStateValue(newValue);
    _cleanStaleEntries();
    FlutterPilot.logStateChange('riverpod', name, newValue);
  }

  @override
  void didAddProvider(ProviderObserverContext context, Object? value) {
    if (kReleaseMode) return;
    final name = _providerKey(context);
    final typeName = context.provider.runtimeType.toString();
    _providers[name] = context.provider;
    _containers[name] = context.container;
    if (name != typeName) {
      _providers[typeName] = context.provider;
      _containers[typeName] = context.container;
    }

    _states[name] = _formatStateValue(value);
    FlutterPilot.logStateChange('riverpod', name, value);
  }

  @override
  void didDisposeProvider(ProviderObserverContext context) {
    if (kReleaseMode) return;
    final name = _providerKey(context);
    final typeName = context.provider.runtimeType.toString();
    _states.remove(name);
    _providers.remove(name);
    _containers.remove(name);
    if (name != typeName) {
      _states.remove(typeName);
      _providers.remove(typeName);
      _containers.remove(typeName);
    }
    FlutterPilot.logStateDisposed('riverpod', name);
  }
}
