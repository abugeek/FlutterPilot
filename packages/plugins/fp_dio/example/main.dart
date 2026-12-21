import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:fp_dio/fp_dio.dart';
import 'package:fp_sdk/fp_sdk.dart';

void main() {
  FlutterPilot.initialize();
  DioPilotInterceptor.register();
  final dio = Dio();
  dio.interceptors.add(DioPilotInterceptor());
  runApp(const SizedBox());
}
