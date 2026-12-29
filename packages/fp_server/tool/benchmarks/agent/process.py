"""POSIX subprocess lifetime. Never signal a PID just because a file names it."""
import fcntl
import json
import os
import re
import urllib.parse
import urllib.request
import signal
import struct
import subprocess
import sys
import threading
import time

cancel = threading.Event()


def group(pid, sig):
    try:
        os.killpg(pid, sig)
        return True
    except PermissionError:
        if sig != 0:
            raise
        return True
    except ProcessLookupError:
        return False


def stop_group(pid, proc=None):
    if group(pid, signal.SIGTERM):
        for _ in range(20):
            if proc is not None:
                proc.poll()
            if not group(pid, 0):
                return
            time.sleep(.05)
        group(pid, signal.SIGKILL)


def flutter_exit(file):
    # Some Mac sandboxes cannot signal a detached child. Flutter exits before
    # it can reply, so the supervisor releasing its lease is the confirmation.
    urls = re.findall(r'http://127\.0\.0\.1:\d+/[^/\s]+/', file.with_suffix('.log').read_text())
    def rpc(name, **params):
        url = urls[-1] + name + '?' + urllib.parse.urlencode(params)
        with urllib.request.urlopen(url, timeout=3) as response:
            return json.load(response)['result']
    for isolate in rpc('getVM')['isolates']:
        args = dict(isolateId=isolate['id'])
        uri = rpc('getIsolate', **args)['rootLib']['uri']
        if uri == (file.parent / 'flutterpilot/headless_main.dart').resolve().as_uri():
            try:
                rpc('ext.flutter.exit', **args)
            except OSError:
                pass
            return
    raise RuntimeError('No matching VM for this app')


def stop_apps(app):
    # launch_app deliberately starts a new session. Check the supervisor's
    # kernel lock on this private inode, even if the file was left stale.
    for file in (app / '.dart_tool').glob('flutterpilot_run.headless*.pid'):
        try:
            with file.open('rb') as stream:
                raw = stream.read(64).split()
                if len(raw) != 2 or raw[0] != b'locked':
                    raise RuntimeError('Unsupported supervisor lease')
                pid = int(raw[1])
                mac = sys.platform == 'darwin'
                fmt = 'qqihh' if mac else 'hhqqi4x'
                args = (0, 0, 0, fcntl.F_RDLCK, 0) if mac else (fcntl.F_RDLCK, 0, 0, 0, 0)
                lock = fcntl.fcntl(stream, fcntl.F_GETLK, struct.pack(fmt, *args))
                owner = struct.unpack(fmt, lock)[2 if mac else 4]
                if owner != pid or pid <= 1:
                    continue
                try:
                    os.kill(pid, signal.SIGTERM)
                except PermissionError:
                    flutter_exit(file)
                for _ in range(100):
                    if not file.exists():
                        break
                    time.sleep(.1)
                else:
                    if os.getpgid(pid) == pid:
                        stop_group(pid)
                    else:
                        raise RuntimeError('Headless supervisor failed to exit')
        except (FileNotFoundError, ProcessLookupError):
            pass


class Runner:
    def __init__(self, folder):
        self.folder = folder
        self.env = os.environ.copy()
        self.deadline = None

    def __call__(self, args, cwd, name, *, check=True, stdin='', limit=180):
        deadline = min(time.monotonic() + limit, self.deadline or float('inf'))
        if (cancel.is_set() and name != 'stop') or deadline <= time.monotonic():
            raise TimeoutError(name)
        out = self.folder / (name + '.log')
        err = self.folder / (name + '.err')
        with out.open('w') as stdout, err.open('w') as stderr:
            proc = subprocess.Popen(args, cwd=cwd, env=self.env, start_new_session=True,
                                    stdin=subprocess.PIPE, stdout=stdout, stderr=stderr, text=True)
            try:
                proc.stdin.write(stdin)
                proc.stdin.close()
                while proc.poll() is None:
                    if (cancel.is_set() and name != 'stop') or time.monotonic() >= deadline:
                        raise TimeoutError(name)
                    try:
                        proc.wait(timeout=.15)
                    except subprocess.TimeoutExpired:
                        pass
            finally:
                stop_group(proc.pid, proc)
                proc.wait()
        if check and proc.returncode:
            raise RuntimeError(f'{name} exited {proc.returncode}')
        return proc.returncode, out.read_text(errors='replace')
