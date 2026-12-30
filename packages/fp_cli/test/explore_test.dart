import 'package:args/command_runner.dart';
import 'package:flutterpilot_cli/src/commands/explore_command.dart';
import 'package:test/test.dart';

void main() {
  test(
    'refuses a real device and invalid budgets before starting a server',
    () async {
      final runner = CommandRunner<void>('fp', 'Test')
        ..addCommand(ExploreCommand());
      for (final args in [
        ['-d', 'ios'],
        ['--workers', '4'],
        ['--seconds', '0'],
        ['--seed', 'bad'],
        ['headless'],
      ]) {
        await expectLater(
          runner.run(['explore', ...args]),
          throwsA(isA<UsageException>()),
        );
      }
    },
  );
}
