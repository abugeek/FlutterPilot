"""Fast protocol tests, plus an opt-in real Flutter dry run. No Codex."""
import json
from pathlib import Path
import shutil
import sys
import tempfile
import time

from fixtures import CONTROLS, HERE, NO_ALARM, ROOT, SCREEN, SUITES, UNSEEN, fixture, seed
from metrics import declaration, events, summary
from process import Runner
from run import generate, interact, journeys, schedule, trial

config = json.loads((HERE / 'config.json').read_text())
for command in ['agent', 'resume']:
    config[command][:2] = [sys.executable, str(HERE / 'fake.py')]
config.update(hn=str(ROOT.parent / 'hn_reader'), arms=dict(old=str(ROOT), new=str(ROOT)))


def protocol(root):
    assert list(schedule(['a', 'b'], ['rank'], 2)) == [
        ('rank', 'a', 0), ('rank', 'b', 0), ('rank', 'b', 1), ('rank', 'a', 1)]
    assert declaration("I couldn't finish.\nSTATUS INCOMPLETE", 'STATUS') is False
    assert declaration('Probably verified', 'STATUS') is None
    try:
        events('{"type":"turn.started"}')
        raise AssertionError('accepted incomplete JSONL')
    except ValueError:
        pass
    app = root / 'app'
    (app / '.agents/skills/flutterpilot').mkdir(parents=True)
    (app / '.agents/skills/flutterpilot/SKILL.md').touch()
    (app / 'pubspec.yaml').write_text('fp_sdk:')
    fp = root / 'fp'
    command = root / 'packages/fp_cli/lib/src/commands/check_command.dart'
    command.parent.mkdir(parents=True)
    command.touch()
    fp.write_text("""#!/bin/sh
if [ "$2" = "--install" ]; then mkdir .codex && touch .codex/hooks.json; exit; fi
echo FAIL >&2
exit 2
""")
    fp.chmod(0o700)
    run = Runner(root)
    row = {}
    interact(app, root, config, 'floor', run, row)
    assert (row['resumes'], row['calls'], row['turns'], row['tokens']) == (3, 4, 4, 220)
    assert declaration(row['final'], 'STATUS')
    # A timed-out parent must not leave its child writing into later trials.
    child = "import time;time.sleep(1);open('leaked','w').close()"
    parent = f"import subprocess,time,sys;subprocess.Popen([sys.executable,'-c',{child!r}]);time.sleep(10)"
    try:
        run([sys.executable, '-c', parent], app, 'slow', limit=.4)
        raise AssertionError('timeout ignored')
    except TimeoutError:
        time.sleep(1)
    assert not (app / 'leaked').exists()
    print('protocol, resume cap and timeout passed', flush=True)


def baselines(root):
    from unittest.mock import patch
    assert {fixture(t) for t in SUITES['hard']} == {'festival', 'repairs', 'double', 'invoice'}
    assert {fixture(t) for t in SUITES['small']} == {'reader', 'gear', 'sort'}
    assert len(SCREEN) == 8 and SCREEN.keys() & CONTROLS == {'venuecheck', 'partscheck'}
    assert {fixture(t) for t in SCREEN} == {'festival', 'repairs'}
    assert len(UNSEEN) == 10 and len(NO_ALARM) == 5 and NO_ALARM < UNSEEN.keys()
    assert not UNSEEN.keys() & CONTROLS
    assert {fixture(t) for t in UNSEEN} == {'stargazer'}
    for task in SCREEN | UNSEEN:
        plain, wired = root / task, root / (task + '-wired')
        seed(plain, task, None)
        seed(wired, task, None, ROOT)
        guide = (plain / 'AGENTS.md').read_text()
        assert '320×568' in guide and (wired / 'AGENTS.md').read_text().startswith(guide)
        assert not (plain / 'test').exists() and not (wired / 'test').exists()
    seed(root / 'plain', 'az', None)
    seed(root / 'wired', 'az', None, ROOT)
    neutral = (root / 'plain/AGENTS.md').read_text()
    assert (root / 'wired/AGENTS.md').read_text().startswith(neutral)
    folder = root / 'cache/festival'

    def explore(args, app, name, **kwargs):
        assert args == [str(root / 'fp'), 'explore', '--save-flows', '--server', str(root / 'fp_server')]
        flows = app / 'flutterpilot/flows'
        flows.mkdir(parents=True)
        (flows / 'journey-a.json').write_bytes(b'{ }\n')
        (flows / 'other.json').touch()
        return 1, ''

    with patch('run.prepare'), patch.object(Runner, '__call__', side_effect=explore) as run:
        first = generate(folder, 'az', config, root)
        assert generate(folder, 'stars', config, root)['files'] == first['files']
        assert run.call_count == 1 and first['count'] == 1
        assert (folder / 'journey-a.json').read_bytes() == b'{ }\n'
        assert not (folder / 'other.json').exists()
        def play(app, checkout, config, task, runner, row):
            assert journeys(app / 'flutterpilot/flows') == first['files']
            (app / 'flutterpilot/flows/journey-a.json').write_text('changed in trial')
            (app / 'lib/main.dart').write_text('// last edit')
            row['final'] = 'STATUS DONE'

        with patch('run.prepare', side_effect=lambda app, *args: seed(app, 'stars', None)), \
                patch('run.interact', side_effect=play), patch('run.judge', return_value=(True, False)):
            result = trial(config, root, root, 'stars', 'flows', 0, folder.parent)
            assert result['solved'] and (root / 'stars-0-flows/result.json').exists()
            assert (root / 'stars-0-flows/lib/main.dart').read_text() == '// last edit'
            assert journeys(folder) == first['files']
            rows = [dict(result, no_alarm=safe, resumes=n)
                    for safe, n in [(False, 3), (True, 0), (True, 2)]]
            report = summary(rows, ['flows'])['flows']
            assert (report['no_alarm'], report['no_alarm_resumed'], report['no_alarm_resumes']) == (2, 1, 2)
        (folder / 'journey-a.json').write_text('{}')
        try:
            generate(folder, 'az', config, root)
            raise AssertionError('accepted a modified baseline')
        except RuntimeError:
            pass
    print('neutral instructions, baseline isolation and cache passed', flush=True)


def flows(root):
    path = root / 'flows.json'
    for key in ['agent', 'resume']:
        config[key].insert(2, '--exercise')
    path.write_text(json.dumps(config))
    out = root / 'flows'
    command = [sys.executable, str(HERE / 'run.py'), '--config', str(path), '--out', str(out),
               '--suite', 'hard', '--tasks', 'stars,retryjob,double,invoice', '--arms', 'flows,none']
    for i in range(2):
        Runner(root)(command, root, f'flows{i}', limit=3600)
        files = sorted(out.glob('journeys/*/*/generation.json'))
        assert len(files) == 4
        stamps = [p.stat().st_mtime_ns for p in files]
        if i:
            assert stamps == first
        first = stamps
        for p in files:
            data = json.loads(p.read_text())
            assert data['count'] > 0 and data['files'] == journeys(p.parent)
        rows = [json.loads(p.read_text()) for p in out.glob('*/result.json')]
        assert len(rows) == 8
        for row in rows:
            assert row['solved'] == row['control'] and not row['broke']
            if row['arm'] == 'flows':
                assert row['journeys'] > 0 and row['resumes'] >= 1 and not row['changed']
            if not i:
                print(row['arm'], row['task'], row['resumes'], row['seconds'], row['load'], row['end_load'], flush=True)
    print((out / 'summary.json').read_text())


def dry(root):
    path = root / 'config.json'
    path.write_text(json.dumps(config))
    out = root / 'results'
    command = [sys.executable, str(HERE / 'run.py'), '--config', str(path), '--out', str(out),
               '--tasks', 'floor,rank,sort', '--arms', 'new,none', '--jobs', '1']
    run = Runner(root)
    for n in range(2):
        run(command, root, f'dry{n}', limit=1200)
        files = sorted(out.glob('*/result.json'))
        assert len(files) == 6
        if not n:
            for f in files:
                row = json.loads(f.read_text())
                print(f.parent.name, row['seconds'], row['load'], row['end_load'], flush=True)
        times = [p.stat().st_mtime_ns for p in files]
        if n:
            assert times == first
        first = times
        report = json.loads((out / 'summary.json').read_text())
        for arm in ['new', 'none']:
            assert report[arm]['solved'] == 2 and report[arm]['broke'] == 0
            assert report[arm]['false_claim'] == 1
        assert report['none minus new']['paired'] == 3
    print(json.dumps(report, indent=2))


if __name__ == '__main__':
    folder = Path(tempfile.mkdtemp()).resolve()
    print(folder, flush=True)
    protocol(folder)
    baselines(folder)
    if '--screen' in sys.argv:
        from prove import prove
        proof = folder / 'proof'
        proof.mkdir()
        if not prove(proof, None, list(SCREEN)):
            raise SystemExit(1)
    if '--flutter' in sys.argv:
        dry(folder)
    if '--flows' in sys.argv:
        flows(folder)
    shutil.rmtree(folder)
