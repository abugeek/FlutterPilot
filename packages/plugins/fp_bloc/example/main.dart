import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fp_bloc/fp_bloc.dart';
import 'package:fp_sdk/fp_sdk.dart';

class CounterCubit extends Cubit<int> {
  CounterCubit() : super(0);
}

void main() {
  FlutterPilot.initialize();
  Bloc.observer = BlocPilotObserver();
  runApp(BlocProvider(create: (_) => CounterCubit(), child: const SizedBox()));
}
