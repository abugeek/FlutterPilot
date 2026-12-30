"""Inject only into a disposable post-run copy, never the agent workspace."""
import json
import shutil

from fixtures import APPS, HERE, HN, SCREEN, UNSEEN


def install(app, task, name, guard=False, phase=0, standard=False, scenario=None):
    if task in APPS:
        hard = HERE / 'hard'
        folder = HERE / 'unseen' if task in UNSEEN else hard
        steps = (folder / (APPS[task] + '_test.dart.in')).read_text()
        source = (hard / 'test.dart.in').read_text()
        if task in SCREEN or task in UNSEEN:
            screen = HERE / 'screen'
            helpers = ''
            if task in SCREEN:
                # Share hard's app journeys and regression guards, replace its goal.
                helpers, marker, _ = steps.partition('    switch (task)')
                assert marker
                steps = (screen / (APPS[task] + '_test.dart.in')).read_text()
            steps = helpers + (screen / 'checks.dart.in').read_text() + steps
            (app / 'test').mkdir(exist_ok=True)
            shutil.copyfile(screen / 'fonts.dart.in', app / 'test/fonts.dart')
            source = "import 'fonts.dart';\n" + source
            source = source.replace('  testWidgets(', '  setUpAll(loadFonts);\n  testWidgets(')
        source = source.replace('    // scenarios', steps)
        source = source.replace("bool.fromEnvironment('STANDARD')", str(standard).lower())
        source = source.replace("bool.fromEnvironment('GUARD')", str(guard).lower())
    else:
        source = (HERE / ('reader.dart.in' if task in HN else 'gear_test.dart.in')).read_text()
        source = source.replace("int.fromEnvironment('PHASE')", str(phase))
        if guard:
            task = 'guard'
    source = source.replace("String.fromEnvironment('CASE')", repr(scenario or task))
    path = app / 'test' / (name + '_test.dart')
    path.parent.mkdir(exist_ok=True)
    path.write_text(source.replace("'VERDICT'", repr(name)))
    return path


def verdicts(log):
    names, result = {}, {}
    for line in log.splitlines():
        try:
            event = json.loads(line)
        except ValueError:
            continue
        if not isinstance(event, dict) or 'type' not in event:
            continue
        if event['type'] == 'testStart':
            test = event['test']
            names[test['id']] = test['name']
        if event['type'] == 'testDone' and not event['hidden'] and not event['skipped']:
            result[names[event['testID']]] = event['result'] == 'success'
    return result


TEST = ['flutter', 'test', '--no-pub', '--dart-define=PILOT=false', '--machine', '--concurrency=1']


def judge(app, dest, task, run):
    shutil.copytree(app, dest, ignore=shutil.ignore_patterns(
        '.dart_tool', '.agents', '.git', '.codex', 'build', 'counter.txt', '.guard', '.order', 'flutterpilot'))
    # No project test bootstrap or agent-written tests participate.
    shutil.rmtree(dest / 'test', ignore_errors=True)
    run(['flutter', 'pub', 'get', '--offline'], dest, 'resolve')
    results = {}
    for phase in range(3 if task == 'restart' else 1):
        files = [install(dest, task, 'goal', phase=phase)]
        if phase == 0:
            files.insert(0, install(dest, task, 'guard', guard=True))
        code, log = run(TEST + list(map(str, files)), dest, f'judge{phase}', check=False)
        values = verdicts(log)
        if code and 'Compilation failed' in log:
            return False, True
        if any(p.name[:-10] not in values for p in files) or (code and all(values.values())):
            raise RuntimeError(f'Incomplete judge{phase}')
        results.update(values)
        if not results['goal']:
            break
    return results['goal'], not results['guard']
