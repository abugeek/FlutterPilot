import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Local rendezvous with the project's detached fp_server. The OS releases
/// both locks on exit. Never signal an app or trust a PID from disk.
class FlowGuard {
  FlowGuard(this.project);

  final String project;
  late final dir = Directory(p.join(project, '.dart_tool', 'flutterpilot'));
  File _file(String name) => File(p.join(dir.path, 'guard.$name'));

  bool get hasFlows {
    final flows = Directory(p.join(project, 'flutterpilot', 'flows'));
    return flows.existsSync() &&
        flows
            .listSync(followLinks: false)
            .any((f) => (f is File || f is Link) && f.path.endsWith('.json'));
  }

  bool get _running {
    final owner = _file('owner').openSync(mode: FileMode.append);
    try {
      owner.lockSync();
      return false;
    } on FileSystemException {
      return true;
    } finally {
      owner.closeSync();
    }
  }

  Future<void> stop() async {
    if (!dir.existsSync() || !_running) return;
    _file('stop').createSync();
    final watch = Stopwatch()..start();
    while (_running) {
      if (watch.elapsed.inSeconds > 110) throw StateError('Guard still busy.');
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  Future<bool> run(
    ({String executable, List<String> args, String? workingDirectory}) server,
    void Function(String) emit, {
    bool all = false,
  }) async {
    dir.createSync(recursive: true);
    final lock = _file('client').openSync(mode: FileMode.append);
    final id = DateTime.now().microsecondsSinceEpoch.toString();
    final events = _file(id);
    final request = _file('request');
    final payload = all ? '$id all' : id;
    try {
      lock.lockSync();
      final stop = _file('stop');
      if (stop.existsSync()) {
        await this.stop();
        stop.deleteSync();
      }
      _file('tmp').writeAsStringSync(payload);
      _file('tmp').renameSync(request.path);
      final clock = Stopwatch()..start();
      var seen = 0;
      var started = false;
      while (clock.elapsed.inSeconds < 115) {
        if (events.existsSync()) {
          final bytes = events.readAsBytesSync();
          // A frame becomes visible only once the newline was written.
          final end = bytes.lastIndexOf(10);
          if (end >= seen) {
            for (final line in const LineSplitter().convert(
              utf8.decode(bytes.sublist(seen, end + 1)),
            )) {
              final event = jsonDecode(line);
              if (event is int) return event == 0;
              emit(event as String);
            }
            seen = end + 1;
          }
        }
        if (!_running) {
          if (!started && request.existsSync()) {
            await Process.start(
              server.executable,
              [...server.args, '--flow-guard'],
              workingDirectory: server.workingDirectory,
              mode: ProcessStartMode.detached,
            );
            started = true;
          } else if (!request.existsSync() && clock.elapsed.inSeconds > 15) {
            // Until the guard claims the request it may still be starting
            // (particularly a source checkout under load).
            throw StateError(
              'Guard exited without a verdict. Check fp_server version.',
            );
          }
        }
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }
      throw TimeoutException('No flow verdict. Run fp check again.');
    } finally {
      if (request.existsSync() && request.readAsStringSync() == payload) {
        request.deleteSync();
      }
      if (events.existsSync()) events.deleteSync();
      lock.closeSync();
    }
  }
}
