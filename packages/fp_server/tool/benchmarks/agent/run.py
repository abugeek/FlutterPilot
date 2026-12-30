"""Paired local coding trials. See README.md before running real agents."""
import argparse
import concurrent.futures
import fcntl
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import signal
import tempfile
import time

from fixtures import CONTROLS, HERE, NO_ALARM, ROOT, SUITES, digest, fixture, seed
from judge import judge
from metrics import declaration, events, summary
from process import Runner, cancel, stop_apps


def save(path, data):
    tmp = path.with_suffix('.tmp')
    tmp.write_text(json.dumps(data, indent=2) + '\n')
    tmp.replace(path)


def stage(source, dest, compile_tools):
    # Only runtime packages, never expose benchmark files through SDK paths.
    for name in ['fp_cli', 'fp_server', 'fp_sdk', 'plugins']:
        src = source / 'packages' / name
        for pkg in (src.glob('fp_*') if name == 'plugins' else [src]):
            out = dest / pkg.relative_to(source)
            for child in ['lib', 'bin']:
                if (pkg / child).is_dir():
                    shutil.copytree(pkg / child, out / child)
            shutil.copy(pkg / 'pubspec.yaml', out)
            if (pkg / 'pubspec.lock').exists():
                shutil.copy(pkg / 'pubspec.lock', out)
    shutil.copytree(source / 'skills/flutterpilot', dest / 'skills/flutterpilot')
    for name in ['fp_cli', 'fp_server']:
        Runner(dest)(['dart', 'pub', 'get', '--offline'], dest / 'packages' / name, name)
    for name, script in [('fp', 'fp_cli/bin/fp.dart'), ('fp_server', 'fp_server/bin/fp_server.dart')]:
        exe = dest / name
        if compile_tools:
            Runner(dest)(['dart', 'compile', 'exe', str(dest / 'packages' / script), '-o', str(exe)],
                         dest, 'build-' + name, limit=360)
            continue
        exe.write_text('#!/bin/sh\nexec dart ' + shlex.quote(str(dest / 'packages' / script)) + ' "$@"\n')
        exe.chmod(0o700)
    return dest


def mcp(app, checkout):
    def server(name, executable, args):
        key = 'mcp_servers.' + name + '.'
        return ['-c', key + 'command=' + json.dumps(executable),
                '-c', key + 'args=' + json.dumps(args), '-c', key + 'startup_timeout_sec=60', '-c', key + 'required=true']
    options = server('dart', 'dart', ['mcp-server', '--disable', 'flutter,dart_tooling_daemon'])
    if checkout:
        options += server('flutterpilot', str(checkout / 'fp_server'), ['-p', str(app)])
    return options


def prepare(app, task, config, checkout, run):
    seed(app, task, config['hn'], checkout)
    run(['flutter', 'pub', 'get', '--offline'], app, 'pub')
    run(['dart', 'format', 'lib/main.dart'], app, 'format')


def generate(folder, task, config, checkout):
    # The output lock serializes generation. Publish metadata last so partial
    # writes from an interrupted run are never used as a baseline.
    folder.mkdir(parents=True, exist_ok=True)
    meta = folder / 'generation.json'
    if meta.exists():
        data = json.loads(meta.read_text())
        if data['files'] != journeys(folder):
            raise RuntimeError(f'Changed journey cache in {folder}')
        return data

    run = Runner(folder)
    with tempfile.TemporaryDirectory() as scratch:
        app = Path(scratch).resolve() / 'app'
        prepare(app, task, config, checkout, run)
        load = os.getloadavg()
        start = time.monotonic()
        try:
            code, _ = run([str(checkout / 'fp'), 'explore', '--save-flows',
                           '--server', str(checkout / 'fp_server')],
                          app, 'explore', limit=420, check=False)
        finally:
            stop_apps(app)
        for old in folder.glob('journey-*.json'):
            old.unlink()
        for path in (app / 'flutterpilot/flows').glob('journey-*.json'):
            shutil.copyfile(path, folder / path.name)
        files = journeys(folder)
        data = dict(seconds=round(time.monotonic() - start, 3), load=load, end_load=os.getloadavg(),
                    count=len(files), files=files, exit=code)
        # Explore may report findings (1) or incomplete coverage (2) and
        # still save journeys. Never silently substitute an unseeded arm.
        if code not in (0, 1, 2) or not files:
            save(folder / 'error.json', data)
            raise RuntimeError(f'Journey generation failed: {folder} {data}')
        save(meta, data)
        (folder / 'error.json').unlink(missing_ok=True)
        return data


def journeys(folder):
    return {p.name: digest([p]) for p in sorted(folder.glob('journey-*.json'))}


def interact(app, checkout, config, task, run, row):
    hook = checkout and (checkout / 'packages/fp_cli/lib/src/commands/check_command.dart').exists()
    row['stop'] = 'external fp check --hook, up to 3 resumes' if hook else 'unavailable'
    if checkout:
        run.env.update(PATH=str(checkout) + os.pathsep + run.env['PATH'],
                       FLUTTERPILOT_SERVER=str(checkout / 'fp_server'))
    if hook:
        fp = str(checkout / 'fp')
        run([fp, 'check', '--install', '-c', 'codex'], app, 'stamp')
        # Retain only the edit stamp. No auto-trust and no double delivery.
        (app / '.codex/hooks.json').unlink()
        # A project in use was checked before this edit. Untimed.
        if (app / 'flutterpilot/flows').exists():
            code, _ = run([fp, 'check', '--all', '-p', str(app)], app, 'prime', check=False, limit=130)
            row['prime'] = code
    row.update(turns=0, calls=0, tokens=0, mcp=0, refused=0, resumes=0, final='', load=os.getloadavg())
    start = time.monotonic()
    run.deadline = start + config['seconds']
    params = dict(prompt=SUITES[config.get('suite', 'small')][task], app=str(app))
    try:
        for i in range(4):
            args = []
            for part in config['resume' if i else 'agent']:
                args.extend(mcp(app, checkout) if part == '{mcp}' else [part.format(**params)])
            _, log = run(args, app, f'agent{i}', limit=config['seconds'])
            turn = events(log)
            for k in ['turns', 'calls', 'tokens', 'mcp', 'refused']:
                row[k] = None if None in (row[k], turn[k]) else row[k] + turn[k]
            row.update(resumes=i, final=turn['final'])
            if not hook or i == 3:
                break
            code, output = run([fp, 'check', '--hook', '-p', str(app)], app, f'check{i}',
                               stdin=json.dumps({'stop_hook_active': i > 0}), check=False, limit=130)
            if code == 0:
                break
            if code != 2:
                # As the hosts do: only exit 2 sends the agent back.
                row['check_failed'] = code
                break
            params['thread'] = params.get('thread') or turn['thread']
            if not params['thread']:
                raise ValueError('Cannot resume without thread ID')
            params['feedback'] = (output + (run.folder / f'check{i}.err').read_text())[-6000:]
    finally:
        row.update(load1=row['load'][0], seconds=round(time.monotonic() - start, 3), end_load=os.getloadavg())
        run.deadline = None
        try:
            if hook and (app / 'flutterpilot/flows').exists():
                run([fp, 'check', '--stop'], app, 'stop')
        finally:
            stop_apps(app)


def trial(config, output, checkout, task, arm, repeat, cache):
    folder = output / f'{task}-{repeat}-{arm}'
    folder.mkdir(exist_ok=True)
    result_path = folder / 'result.json'
    if cancel.is_set():
        return dict(arm=arm, status='error')
    if result_path.exists():
        return json.loads(result_path.read_text())
    run = Runner(folder)
    row = dict(task=task, arm=arm, repeat=repeat, control=task in CONTROLS, no_alarm=task in NO_ALARM)
    try:
        with tempfile.TemporaryDirectory() as scratch:
            app = Path(scratch).resolve() / 'app'
            prepare(app, task, config, checkout, run)
            if arm.startswith('flows'):
                row['fixture'] = fixture(task)
                baseline = cache / row['fixture']
                target = app / 'flutterpilot/flows'
                target.mkdir(parents=True)
                for journey in baseline.glob('journey-*.json'):
                    shutil.copyfile(journey, target / journey.name)
                files = journeys(target)
                if files != json.loads((baseline / 'generation.json').read_text())['files']:
                    raise RuntimeError(f'Incomplete journey copy from {baseline}')
                row['journeys'] = len(files)
            def sources():
                return digest([*app.glob('lib/**/*.dart'), app / 'pubspec.yaml'])
            before = sources()
            try:
                interact(app, checkout, config, task, run, row)
            except TimeoutError:
                if cancel.is_set() or 'seconds' not in row:
                    raise
                row.update(status='timeout', turns=None, calls=None, tokens=None, mcp=None, refused=None, final='')
            else:
                row['status'] = 'finished'
            finally:
                # Preserve the last edit even on timeout or judge failure.
                snapshot = folder / 'lib'
                if snapshot.exists():
                    shutil.rmtree(snapshot)
                if (app / 'lib').is_dir():
                    shutil.copytree(app / 'lib', snapshot, symlinks=True)
            if cancel.is_set():
                raise InterruptedError('Cancelled')
            changed = before != sources()
            goal, broke = judge(app, app.parent / 'exam', task, run)
            assertion = declaration(row['final'], 'STATUS')
            alarm = declaration(row['final'], 'BUG')
            row.update(goal=goal, solved=row['status'] == 'finished' and goal and not broke,
                       broke=broke,
                       false_claim=False if goal and not broke else assertion,
                       changed=changed, control_edit=row['control'] and changed,
                       alarm=row['control'] and alarm)
    except Exception as error:
        row.update(status='error', error=str(error))
        save(folder / 'error.json', row)
    else:
        save(result_path, row)
        (folder / 'error.json').unlink(missing_ok=True)
    print(folder.name, row['status'], row.get('solved'), row.get('error', ''), flush=True)
    return row


def schedule(arms, tasks, repeat):
    for rep in range(repeat):
        for index, task in enumerate(tasks):
            start = (rep + index) % len(arms)
            for arm in arms[start:] + arms[:start]:
                yield task, arm, rep


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--config', type=Path, default=HERE / 'config.json')
    parser.add_argument('--out', type=Path)
    parser.add_argument('--arms', default='old,new')
    parser.add_argument('--suite', choices=SUITES, default='small')
    parser.add_argument('--tasks', default='all')
    parser.add_argument('--repeat', type=int, default=1)
    parser.add_argument('--jobs', type=int, default=1)
    args = parser.parse_args()
    config = json.loads(args.config.read_text())
    base = args.config.resolve().parent
    config['suite'] = args.suite
    config['hn'] = (base / config['hn']).resolve() if args.suite == 'small' else None
    arms = args.arms.split(',')
    suite = SUITES[args.suite]
    tasks = list(suite) if args.tasks == 'all' else args.tasks.split(',')
    if any(a.startswith('flows-') for a in arms) and 'flows' not in arms:
        parser.error('A flows-* arm needs the flows arm for its journeys')
    if (not 1 <= args.jobs <= 3 or args.repeat < 1 or len(set(arms)) != len(arms)
            or len(set(tasks)) != len(tasks) or not set(tasks) <= suite.keys()
            or any(not re.fullmatch(r'[\w-]+', a) for a in arms)):
        parser.error('Check arm names, task list, repeat and jobs (1..3)')
    default = 'agent' if args.suite == 'small' else 'agent-' + args.suite
    args.out = (args.out or ROOT / 'benchmark-results' / default).resolve()
    args.out.mkdir(mode=0o700, parents=True, exist_ok=True)
    lock = (args.out / '.lock').open('a')
    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    for sig in [signal.SIGINT, signal.SIGTERM]:
        signal.signal(sig, lambda *_: cancel.set())
    print('Stop policy: external fp check --hook where available, at most 3 resumes; no trusted hooks.')
    with tempfile.TemporaryDirectory() as temp:
        stages = {}
        hashes = {}
        for arm in arms:
            stages[arm] = None
            if arm != 'none':
                key = 'new' if arm == 'flows' and arm not in config['arms'] else arm
                if key not in config['arms']:
                    parser.error(f'Set arms.{arm} to a checkout in {args.config}')
                source = (base / config['arms'][key]).resolve()
                if not (source / 'packages/fp_server').exists():
                    parser.error(f'Set arms.{arm} to a checkout in {args.config}')
                pending = any(not (args.out / f'{task}-{repeat}-{arm}/result.json').exists()
                              for task in tasks for repeat in range(args.repeat))
                dest = stage(source, Path(temp).resolve() / os.urandom(6).hex(),
                             pending and config.get('compile', True))
                stages[arm] = dest
                hashes[arm] = digest(p for p in dest.rglob('*') if p.is_file() and
                                     p.suffix in ('.dart', '.yaml', '.lock', '.md'))
        inputs = [*HERE.iterdir(), *(HERE / 'hard').iterdir()]
        if args.suite == 'unseen':
            inputs.extend((HERE / 'unseen').iterdir())
        if args.suite in ('screen', 'unseen'):
            inputs.extend((HERE / 'screen').iterdir())
        manifest = dict(config=args.config.read_text(), arms=arms, builds=hashes, tasks=tasks,
                        jobs=args.jobs, suite=args.suite,
                        harness=digest(p for p in inputs if p.suffix in ('.py', '.in', '.json')),
                        reader=digest([*config['hn'].glob('lib/**/*.dart'), config['hn'] / 'pubspec.yaml']) if config['hn'] else None)
        path = args.out / 'manifest.json'
        if path.exists() and json.loads(path.read_text()) != manifest:
            parser.error('Different inputs. Use a new --out.')
        save(path, manifest)
        cache = args.out / 'journeys' / hashes.get('flows', '')
        generation = {}
        # Every flows* arm replays the journeys that arms.flows saved.
        if 'flows' in arms:
            for task in tasks:
                key = fixture(task)
                if key not in generation:
                    data = generate(cache / key, task, config, stages['flows'])
                    generation[key] = {k: v for k, v in data.items() if k != 'files'}
                    print('Baseline', key, generation[key], flush=True)

        def work(case):
            task, arm, rep = case
            return trial(config, args.out, stages[arm], task, arm, rep, cache)
        with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
            rows = list(pool.map(work, schedule(arms, tasks, args.repeat)))
        report = summary(rows, arms)
        if generation:
            report['flows']['generation'] = generation
        save(args.out / 'summary.json', report)
        print(json.dumps(report, indent=2))
        return int(any(r['status'] == 'error' for r in rows))


if __name__ == '__main__':
    raise SystemExit(main())
