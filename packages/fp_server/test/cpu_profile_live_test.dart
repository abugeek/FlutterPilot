import 'dart:convert';
import 'dart:io';

import 'package:fp_server/src/cpu_profile.dart';
import 'package:test/test.dart';
import 'package:vm_service/vm_service_io.dart';

/// A program with a hot function the profiler cannot miss.
const _program = '''
int spin(int n) {
  var x = n;
  for (var i = 0; i < 20000000; i++) {
    x = (x * 31 + i) & 0xffff;
  }
  return x;
}

Future<void> main() async {
  for (;;) {
    spin(3);
    await Future<void>.delayed(Duration.zero);
  }
}
''';

void main() {
  test('the compact samples say what getCpuSamples says', () async {
    final dir = Directory.systemTemp.createTempSync('fp_cpu_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/hot.dart')..writeAsStringSync(_program);
    final process = await Process.start(Platform.resolvedExecutable, [
      '--profiler',
      '--enable-vm-service=0',
      file.path,
    ]);
    addTearDown(() async {
      process.kill(ProcessSignal.sigkill);
      await process.exitCode;
    });
    final uri = await process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .map((line) => RegExp(r'http://\S+').firstMatch(line)?[0])
        .firstWhere((uri) => uri != null);
    final vm = await vmServiceConnectUri(
      '${uri!.replaceFirst('http', 'ws')}ws',
    );
    addTearDown(vm.dispose);
    final isolate = (await vm.getVM()).isolates!.first.id!;
    final start = (await vm.getVMTimelineMicros()).timestamp!;
    await Future<void>.delayed(const Duration(milliseconds: 500));
    final extent = (await vm.getVMTimelineMicros()).timestamp! - start;

    final perfetto = await vm.getPerfettoCpuSamples(
      isolate,
      timeOriginMicros: start,
      timeExtentMicros: extent,
    );
    List<String> dart(CpuCapture cpu) => [
      for (final stack in cpu.stacks)
        [
          for (final f in stack.map((i) => cpu.functions[i]))
            // Core library classes go by their public names in one of them.
            if (f.isDart) f.url!.startsWith('file:') ? f.name : f.url,
        ].join(' < '),
    ];
    final compact = CpuCapture.fromPerfetto(
      base64Decode(perfetto.samples!),
      samplePeriod: perfetto.samplePeriod!,
    );
    final full = CpuCapture.fromSamples(
      await vm.getCpuSamples(isolate, start, extent),
    );
    expect(compact.stacks, isNotEmpty);
    expect(dart(compact), unorderedEquals(dart(full)));
    final spin = compact.functions.firstWhere((f) => f.name == 'spin');
    expect(spin.line, 1);
    expect(spin.url, endsWith('/hot.dart'));
  });
}
