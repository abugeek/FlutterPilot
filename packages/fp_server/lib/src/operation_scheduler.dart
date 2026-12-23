import 'dart:async';

/// One monotonic budget covers queueing, VM discovery and dispatch. Timing
/// out a Future alone does not cancel its callback.
class OperationDeadline {
  OperationDeadline(this.limit, {this.cancelled})
    : clock = Stopwatch()..start();

  final Duration? limit;
  final bool Function()? cancelled;
  final Stopwatch clock;
  bool _closed = false;
  bool dispatched = false;

  Duration? get remaining => limit == null ? null : limit! - clock.elapsed;

  void close() => _closed = true;

  void check() {
    if (cancelled?.call() == true) throw const OperationCancelled();
    if (_closed || (remaining?.inMicroseconds ?? 1) <= 0) {
      throw TimeoutException('Operation deadline exceeded', limit);
    }
  }

  Future<T> bound<T>(Future<T> work) {
    final left = remaining;
    if (left == null) return work;
    return work.timeout(
      left.isNegative ? Duration.zero : left,
      onTimeout: () {
        close();
        throw TimeoutException('Operation deadline exceeded', limit);
      },
    );
  }
}

class OperationCancelled implements Exception {
  const OperationCancelled();
}

/// Coordinates operations sent to one running Flutter application.
///
/// Read operations may run concurrently when the device is idle. Mutating
/// operations form a FIFO chain and create a barrier for reads submitted after
/// them, preventing an observation from racing a UI/state mutation.
class OperationScheduler {
  Future<void> _mutationTail = Future<void>.value();

  /// Resets the mutation barrier chain (e.g. on context reconnect/dispose).
  void reset() {
    _mutationTail = Future<void>.value();
  }

  Future<T> schedule<T>({
    required bool mutating,
    required Future<T> Function() operation,
    Duration? timeout,
    OperationDeadline? deadline,
  }) {
    final budget = deadline ?? OperationDeadline(timeout);
    final result = _mutationTail.then((_) {
      budget.check();
      return budget.bound(operation());
    });
    if (mutating) {
      // A queued timeout must not let a third call bypass the first one.
      // Preserve the barrier even when the caller has stopped waiting.
      _mutationTail = result.then<void>(
        (_) {},
        onError: (Object _, StackTrace _) {},
      );
    }
    return budget.bound(result);
  }
}
