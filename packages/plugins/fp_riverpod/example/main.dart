import 'package:flutter/widgets.dart';
import 'package:fp_riverpod/fp_riverpod.dart';
import 'package:fp_sdk/fp_sdk.dart';
import 'package:riverpod/riverpod.dart';

final greetingProvider = Provider<String>((ref) => 'Ready');

void main() {
  FlutterPilot.initialize();
  final container = ProviderContainer(observers: [RiverpodPilotObserver()]);
  container.read(greetingProvider);
  runApp(const SizedBox());
}
