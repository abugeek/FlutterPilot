import 'package:args/command_runner.dart';
import 'package:path/path.dart' as p;

import 'flows_command.dart';

class ExploreCommand extends Command<void> {
  @override
  String get name => 'explore';

  @override
  String get description =>
      'Explore fresh headless apps and save twice-reproduced failures for fp flows. '
      'Mocks only for SDK-managed HTTP. Use trusted test apps.';

  ExploreCommand() {
    argParser
      ..addOption(
        'project-root',
        abbr: 'p',
        defaultsTo: '.',
        help: 'Flutter app folder.',
      )
      ..addOption(
        'workers',
        abbr: 'j',
        defaultsTo: '3',
        help: 'Concurrent shells (1–3).',
      )
      ..addFlag(
        'changed',
        negatable: false,
        help:
            'Try paths affected by edits first and compare failures with the previous build (40s).',
      )
      ..addOption(
        'seconds',
        defaultsTo: '120',
        help: 'Exploration and replay budget after the build.',
      )
      ..addOption(
        'seed',
        defaultsTo: '1',
        help: 'Integer controlling action order.',
      )
      ..addFlag(
        'save-flows',
        negatable: false,
        help:
            'Save successful journeys after three fresh replays, in up to '
            'half the budget again. '
            'Use synthetic data and review the saved text before sharing.',
      )
      ..addOption(
        'scenario',
        help: 'Mocks-only scenario in flutterpilot/scenarios/.',
      )
      ..addOption(
        'device',
        abbr: 'd',
        allowed: ['headless'],
        defaultsTo: 'headless',
      )
      ..addOption('local', help: 'FlutterPilot checkout.')
      ..addOption('server', help: 'Server executable.');
  }

  @override
  Future<void> run() async {
    final args = argResults!;
    final workers = int.tryParse(args['workers'] as String) ?? 0;
    final changed = args['changed'] as bool;
    final seconds = changed && !args.wasParsed('seconds')
        ? 40
        : int.tryParse(args['seconds'] as String) ?? 0;
    final seed = int.tryParse(args['seed'] as String);
    if (args.rest.isNotEmpty ||
        workers < 1 ||
        workers > 3 ||
        seconds < 1 ||
        seed == null) {
      usageException(
        'Use --workers 1 to 3, positive --seconds and an integer --seed. Only headless is supported.',
      );
    }
    await FlowsCommand.runHeadlessCommand(
      p.normalize(p.absolute(args['project-root'] as String)),
      args,
      [
        '--flow-workers=$workers',
        '--explore-seconds=$seconds',
        if (changed) '--explore-changed',
        '--explore-seed=$seed',
        if (args['save-flows'] as bool) '--explore-save-flows',
        if (args['scenario'] case final String name) '--explore-scenario=$name',
      ],
    );
  }
}
