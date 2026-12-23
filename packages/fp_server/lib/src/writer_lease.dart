import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:vm_service/vm_service.dart' show VM;

/// Native getVM can report two adjacent millisecond start times for one VM.
/// The service isolate lives across app hot restarts and forwarded ports.
/// Never key a lock on the UI isolate, which is replaced by a hot restart.
String vmInstanceKey(VM vm, String uri) {
  final service = vm.systemIsolates
      ?.where((i) => i.name == 'vm-service')
      .firstOrNull
      ?.id;
  if (service != null && service.isNotEmpty && (vm.pid ?? 0) > 0) {
    final identity = '${vm.operatingSystem}/${vm.pid}/service/$service';
    return sha256.convert(utf8.encode(identity)).toString();
  }
  return appInstanceKey(
    uri: uri,
    process: vm.pid,
    started: vm.startTime,
    platform: vm.operatingSystem,
  );
}

/// Fallback for peers without a service isolate ID. DWDS can lack both
/// the native process ID and start time.
String appInstanceKey({
  required String uri,
  int? process,
  int? started,
  String? platform,
}) {
  final endpoint = Uri.parse(uri);
  final local =
      endpoint.host == 'localhost' ||
      InternetAddress.tryParse(endpoint.host)?.isLoopback == true;
  final identity =
      process != null && process > 0 && started != null && started > 0
      ? '$platform/$process/$started'
      : '${local ? 'loopback' : endpoint.host}:${endpoint.port}';
  return sha256.convert(utf8.encode(identity)).toString();
}

/// A kernel lock excludes other server processes and dies with its process.
/// The in-isolate registry also excludes separate servers hosted in one
/// isolate (POSIX file locks are per-process). The lock file holds no data.
class WriterLeases {
  WriterLeases({Directory? directory, this.idle = const Duration(minutes: 2)})
    : directory =
          directory ??
          Directory('${Directory.systemTemp.path}/flutterpilot-writers');

  final Directory directory;
  final Duration idle;
  final _held = <String, _Lease>{};
  static final _local = <String>{};
  bool _closed = false;

  bool owns(String key) => _held.containsKey(key);

  bool acquire(String key) {
    if (_closed) return false;
    final existing = _held[key];
    if (existing != null) {
      _renew(key, existing);
      return true;
    }
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(key)) {
      throw ArgumentError('Invalid app instance key.');
    }
    directory.createSync(recursive: true);
    final file = File('${directory.path}/$key.lock');
    if (!_local.add(file.absolute.path)) return false;
    RandomAccessFile? handle;
    try {
      handle = file.openSync(mode: FileMode.append);
      handle.lockSync(FileLock.exclusive, 0, 1);
    } on FileSystemException {
      handle?.closeSync();
      _local.remove(file.absolute.path);
      return false;
    }
    final lease = _held[key] = _Lease(handle, file.absolute.path);
    _renew(key, lease);
    return true;
  }

  void _renew(String key, _Lease lease) {
    lease.timer?.cancel();
    if (lease.inUse == 0) lease.timer = Timer(idle, () => release(key));
  }

  /// Keep ownership while a tool is running, including across its awaits.
  bool enter(String key) {
    if (!acquire(key)) return false;
    final lease = _held[key]!;
    lease.timer?.cancel();
    lease.inUse++;
    return true;
  }

  void leave(String key) {
    final lease = _held[key];
    if (lease == null) return;
    lease.inUse--;
    _renew(key, lease);
  }

  bool release(String key) {
    final lease = _held[key];
    if (lease == null) return true;
    if (lease.inUse > 0 && !_closed) return false;
    _held.remove(key);
    lease.timer?.cancel();
    lease.handle.closeSync();
    _local.remove(lease.path);
    // Never unlink the underlying file. A contender may already hold it.
    return true;
  }

  void close() {
    _closed = true;
    for (final key in _held.keys.toList()) {
      release(key);
    }
  }
}

class _Lease {
  _Lease(this.handle, this.path);
  final RandomAccessFile handle;
  final String path;
  int inUse = 0;
  Timer? timer;
}
