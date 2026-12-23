import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// Compute the outer size from Flutter's logical client area. The native
/// frame includes the title bar and invisible resize borders.
({int width, int height})? outerSize({
  required int width,
  required int height,
  required int dpi,
  required int borderWidth,
  required int borderHeight,
}) {
  if (dpi <= 0 ||
      borderWidth < 0 ||
      borderHeight < 0 ||
      width <= 0 ||
      height <= 0) {
    return null;
  }
  return (
    width: (width * dpi / 96).round() + borderWidth,
    height: (height * dpi / 96).round() + borderHeight,
  );
}

/// An unavailable binding, unusual window or rejected request falls through
/// to the existing shell path. Flutter confirms the actual viewport afterwards.
bool tryResizeWindowsViewport(int pid, int width, int height) {
  if (!Platform.isWindows || sizeOf<IntPtr>() != 8 || pid <= 0) return false;
  try {
    return _api.resize(pid, width, height);
  } on ArgumentError {
    return false;
  } on UnsupportedError {
    return false;
  }
}

final _api = _User32();
final _dll = DynamicLibrary.open('user32.dll');

typedef _ReadRect = Int32 Function(IntPtr, Pointer<Int32>);
typedef _RectCall = int Function(int, Pointer<Int32>);

class _User32 {
  final find = _dll
      .lookupFunction<
        IntPtr Function(IntPtr, IntPtr, IntPtr, IntPtr),
        int Function(int, int, int, int)
      >('FindWindowExW');
  final owner = _dll
      .lookupFunction<
        Uint32 Function(IntPtr, Pointer<Uint32>),
        int Function(int, Pointer<Uint32>)
      >('GetWindowThreadProcessId');
  final style = _dll
      .lookupFunction<Int32 Function(IntPtr, Int32), int Function(int, int)>(
        'GetWindowLongW',
      );
  final sendMessageTimeout = _dll
      .lookupFunction<
        IntPtr Function(
          IntPtr,
          Uint32,
          IntPtr,
          IntPtr,
          Uint32,
          Uint32,
          Pointer<IntPtr>,
        ),
        int Function(int, int, int, int, int, int, Pointer<IntPtr>)
      >('SendMessageTimeoutW');
  final showWindow = _dll
      .lookupFunction<Int32 Function(IntPtr, Int32), int Function(int, int)>(
        'ShowWindow',
      );
  final dpi = _dll.lookupFunction<Uint32 Function(IntPtr), int Function(int)>(
    'GetDpiForWindow',
  );
  final awareness = _dll
      .lookupFunction<IntPtr Function(IntPtr), int Function(int)>(
        'SetThreadDpiAwarenessContext',
      );
  final windowRect = _dll.lookupFunction<_ReadRect, _RectCall>('GetWindowRect');
  final clientRect = _dll.lookupFunction<_ReadRect, _RectCall>('GetClientRect');
  final position = _dll
      .lookupFunction<
        Int32 Function(IntPtr, IntPtr, Int32, Int32, Int32, Int32, Uint32),
        int Function(int, int, int, int, int, int, int)
      >('SetWindowPos');

  final _hwndByPid = <int, int>{};

  static const _requiredStyle = 0x10000000 | 0x00040000; // visible, thick frame
  static const _minOrMaxStyle = 0x01000000 | 0x20000000; // maximize | minimize
  static const _swRestore = 9;

  int _findWindow(int pid, Pointer<Uint32> process) {
    final cached = _hwndByPid[pid];
    if (cached != null &&
        owner(cached, process) != 0 &&
        process.value == pid &&
        (style(cached, -16) & _requiredStyle) == _requiredStyle) {
      return cached;
    }
    int window = 0;
    for (var i = 0; i < 2048; i++) {
      window = find(0, window, 0, 0);
      if (window == 0) {
        _hwndByPid.remove(pid);
        return 0;
      }
      if (owner(window, process) == 0 || process.value != pid) continue;
      final flags = style(window, -16); // GWL_STYLE
      if (flags & _requiredStyle != _requiredStyle) continue;
      if (_hwndByPid.length >= 64) _hwndByPid.clear();
      _hwndByPid[pid] = window;
      return window;
    }
    return 0;
  }

  bool resize(int pid, int width, int height) => using((arena) {
    final process = arena<Uint32>();
    final window = _findWindow(pid, process);
    if (window == 0) return false;
    // Restore a minimized or maximized window here, not through a 2-4 s
    // PowerShell Add-Type. ShowWindow waits for the window's own thread: when
    // that doesn't answer (the app sits at a breakpoint) leave it to the
    // shell path, which cannot block this server. A window minimized while
    // maximized comes back maximized, so it takes two.
    for (var i = 0; style(window, -16) & _minOrMaxStyle != 0; i++) {
      // WM_NULL, SMTO_ABORTIFHUNG
      if (i == 2 ||
          sendMessageTimeout(window, 0, 0, 0, 2, 200, arena<IntPtr>()) == 0) {
        return false;
      }
      showWindow(window, _swRestore);
    }
    final outer = arena<Int32>(4);
    final client = arena<Int32>(4);
    // GetWindowRect is DPI-virtualized. Use per-monitor awareness for
    // this synchronous section only. Never yield with a changed context.
    final previous = awareness(-4);
    if (previous == 0) return false;
    try {
      if (windowRect(window, outer) == 0 || clientRect(window, client) == 0) {
        return false;
      }
      final size = outerSize(
        width: width,
        height: height,
        dpi: dpi(window),
        borderWidth: outer[2] - outer[0] - client[2],
        borderHeight: outer[3] - outer[1] - client[3],
      );
      if (size == null || owner(window, process) == 0 || process.value != pid) {
        _hwndByPid.remove(pid);
        return false;
      }
      // ASYNCWINDOWPOS | NOACTIVATE | NOZORDER | NOMOVE
      return position(window, 0, 0, 0, size.width, size.height, 0x4016) != 0;
    } finally {
      awareness(previous);
    }
  });
}
