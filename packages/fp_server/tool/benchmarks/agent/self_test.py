"""Fast protocol tests, plus an opt-in real Flutter dry run. No Codex."""
import json
from pathlib import Path
import shutil
import sys
import tempfile
import time

from fixtures import HERE, ROOT
from metrics import declaration, events
from process import Runner
from run import interact, schedule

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
    if '--flutter' in sys.argv:
        dry(folder)
    shutil.rmtree(folder)
