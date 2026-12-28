import 'dart:async';

/// Tools that hold the VM up themselves (a heap walk stops it), or that start
/// another one.
const _mayHoldTheVm = {'get_memory_details', 'launch_app', 'generate_test'};

/// The answer of [call], or null once the VM service has stopped answering
/// meanwhile. A phone or emulator that freezes keeps its connection open, so
/// every request to it would wait forever.
///
/// [ping] asks the VM service something it answers also while the app is busy
/// or paused; null when there is no connection to ask.
Future<T?> whileVmAnswers<T extends Object>(
  String tool,
  Future<T> call, {
  required Future<Object?>? Function() ping,
  Duration every = const Duration(seconds: 4),
  Duration patience = const Duration(seconds: 6),
}) async {
  if (_mayHoldTheVm.contains(tool)) return call;
  return _whileResponding(call, ping: ping, every: every, patience: patience);
}

/// Unlike getVM, a service extension runs on the isolate event loop.
/// A long async wait can answer it. A synchronous loop cannot.
Future<T?> whileIsolateAnswers<T extends Object>(
  Future<T> call, {
  required Future<Object?> Function() ping,
  required Future<bool> Function() rendering,
  Duration every = const Duration(seconds: 2),
  Duration patience = const Duration(milliseconds: 800),
}) => _whileResponding(
  call,
  ping: ping,
  every: every,
  patience: patience,
  rendering: rendering,
);

Future<T?> _whileResponding<T extends Object>(
  Future<T> call, {
  required Future<Object?>? Function() ping,
  required Duration every,
  required Duration patience,
  Future<bool> Function()? rendering,
}) async {
  var done = false;
  final result = Completer<T?>();
  call.then(
    (value) {
      done = true;
      if (!result.isCompleted) result.complete(value);
    },
    onError: (Object e, StackTrace s) {
      done = true;
      if (!result.isCompleted) result.completeError(e, s);
    },
  );
  unawaited(() async {
    var silent = 0;
    while (!done) {
      if (silent == 0) await Future<void>.delayed(every);
      if (done) return;
      try {
        await ping()?.timeout(patience);
        silent = 0;
      } on TimeoutException {
        if (++silent < 2) continue;
        if (!done && rendering != null) {
          try {
            if (await rendering().timeout(patience)) {
              silent = 0;
              continue;
            }
          } catch (_) {
            // Even the debugger could not inspect the isolate.
          }
        }
        if (!result.isCompleted) result.complete(null);
        return;
      } catch (_) {
        // The connection closed: the call hears of that by itself.
        silent = 0;
      }
    }
  }());
  return result.future;
}
