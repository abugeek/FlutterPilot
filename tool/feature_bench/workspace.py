"""Local-only source preparation, process protocol and evidence capture."""

import hashlib
import json
import os
import shutil
import signal
import struct
import subprocess
import tarfile
import tempfile
import time
import zlib
from pathlib import Path

from cases import APPS


def require(ok, message):
    if not ok:
        raise ValueError(message)


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def encode(value):
    return json.dumps(value, ensure_ascii=False, indent=2, allow_nan=False) + "\n"


def read(path):
    def reject(value):
        raise ValueError(f"Invalid JSON number {value}")

    return json.loads(path.read_text("utf-8"), parse_constant=reject)


def write(path, value):
    with path.open("x", encoding="utf-8") as stream:
        stream.write(encode(value))


def git(repo, *args, stdout=subprocess.PIPE):
    # Prevent partial clone auto-fetch. No checkout or worktree operations in a clone.
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    return subprocess.run(
        [
            "git",
            "--no-replace-objects",
            "-c",
            "protocol.allow=never",
            "-C",
            str(repo),
            *args,
        ],
        check=True,
        stdout=stdout,
        env={**env, "GIT_NO_LAZY_FETCH": "1", "GIT_TERMINAL_PROMPT": "0"},
    ).stdout


def preflight(repos):
    summary = {}
    for app, (pin, focus, _) in APPS.items():
        repo = repos / app
        require(
            git(repo, "rev-parse", f"{pin}^{{commit}}").decode().strip() == pin,
            f"Missing pin for {app}",
        )
        listing = git(repo, "ls-tree", "-lr", "-z", pin)
        paths = {}
        for line in listing.rstrip(b"\0").split(b"\0"):
            details, path = line.split(b"\t", 1)
            mode, kind, _, size = details.split()
            require(
                mode in (b"100644", b"100755") and kind == b"blob",
                f"Unsupported link or submodule in {app}",
            )
            paths[path.decode()] = int(size)
        require(
            {"pubspec.yaml", "lib/main.dart", focus} <= paths.keys(),
            f"Unexpected project structure in {app}",
        )
        # Walk every object, including on shallow clones. ls-tree alone can miss blobs.
        git(repo, "archive", "--format=tar", pin, stdout=subprocess.DEVNULL)
        summary[app] = {"pin": pin, "files": len(paths), "bytes": sum(paths.values())}
    return summary


def export_pin(repo, pin, destination):
    destination.mkdir()
    with tempfile.TemporaryFile() as stream:
        git(repo, "archive", "--format=tar", pin, stdout=stream)
        stream.seek(0)
        with tarfile.open(fileobj=stream, mode="r:") as archive:
            for entry in archive:
                require(entry.isfile() or entry.isdir(), "Links are unsupported")
                archive.extract(entry, destination, filter="data")


def snapshot(root, destination=None):
    """Keep candidate source, including untracked files. Never follow app links."""
    skip = {".git", ".dart_tool", ".plugin_symlinks", "ephemeral", ".gradle", "Pods"}
    hashes = {}
    require(
        root.is_dir() and not root.is_symlink() and not root.is_junction(),
        "Missing or linked source root",
    )
    if destination:
        destination.mkdir()

    def fail(error):
        raise error

    for directory, dirs, files in root.walk(on_error=fail):
        dirs[:] = [
            name
            for name in dirs
            if name not in skip and not (directory == root and name == "build")
        ]
        for name in dirs + files:
            path = directory / name
            require(
                not path.is_symlink() and not path.is_junction(),
                f"Linked source path {path}",
            )
        for name in files:
            path = directory / name
            require(path.is_file(), f"Unsupported file {path}")
            rel = path.relative_to(root)
            if destination:
                target = destination / rel
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(path, target)
                path = target
            hashes[rel.as_posix()] = digest(path)
    return hashes


def local_git(directory):
    """Provide a usable local diff without a remote or a shared git directory."""
    flags = [
        "-c",
        "core.hooksPath=NUL" if os.name == "nt" else "core.hooksPath=/dev/null",
        "-c",
        "core.autocrlf=false",
        "-c",
        "user.name=Benchmark",
        "-c",
        "user.email=bench@localhost",
        "-c",
        "commit.gpgSign=false",
    ]
    git(directory, *flags, "init", "-q", "--template=")
    git(directory, *flags, "add", "-f", ".")
    git(directory, *flags, "commit", "-qm", "Prepared baseline")


def invoke(argv, cwd, request, output, seconds):
    """Trusted adapter. Reserve stdout for the result and keep private logs locally."""
    require(
        isinstance(argv, list)
        and argv
        and all(type(v) is str and v for v in argv)
        and Path(argv[0]).is_absolute(),
        "Expected an absolute executable and argv",
    )
    output.mkdir()
    request_path = output / "request.json"
    write(request_path, request)
    reply = output / "reply.json"
    settings = {} if os.name == "nt" else {"start_new_session": True}
    started = time.monotonic()
    code = None
    status = "ok"
    with (
        request_path.open("rb") as source,
        reply.open("wb") as dest,
        (output / "stderr.log").open("wb") as errors,
    ):
        try:
            child = subprocess.Popen(
                argv,
                stdin=source,
                stdout=dest,
                stderr=errors,
                cwd=cwd,
                shell=False,
                **settings,
            )
            try:
                code = child.wait(timeout=seconds)
                if code:
                    status = "process_error"
            except (subprocess.TimeoutExpired, KeyboardInterrupt) as exc:
                if os.name == "nt":
                    subprocess.run(
                        ["taskkill.exe", "/F", "/T", "/PID", str(child.pid)],
                        stdout=errors,
                        stderr=errors,
                        check=False,
                    )
                else:
                    try:
                        os.killpg(child.pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                child.kill()
                child.wait()
                if isinstance(exc, KeyboardInterrupt):
                    raise
                status = "timeout"
        except OSError as exc:
            errors.write(str(exc).encode())
            status = "launch_error"
    elapsed = round((time.monotonic() - started) * 1000)
    try:
        require(reply.stat().st_size <= 1024 * 1024, "Oversized result")
        payload = read(reply)
        require(isinstance(payload, dict), "Expected a JSON object")
    except (ValueError, RecursionError):
        payload = {}
        if status == "ok":
            status = "invalid_reply"
    return {"status": status, "exit": code, "ms": elapsed}, payload


def clean_png(path, width, height):
    """Strip metadata before blind review. Validate framing, CRCs and logical size."""
    require(
        not path.is_symlink() and path.is_file() and path.stat().st_size <= 12 << 20,
        "Missing or oversized screen",
    )
    data = path.read_bytes()
    require(data[:8] == b"\x89PNG\r\n\x1a\n", "Expected PNG")
    result = bytearray(data[:8])
    position = 8
    pixels = False
    while position + 12 <= len(data):
        size, kind = struct.unpack_from(">I4s", data, position)
        end = position + size + 12
        require(end <= len(data), "Truncated PNG")
        require(
            zlib.crc32(data[position + 4 : end - 4])
            == int.from_bytes(data[end - 4 : end], "big"),
            "Bad PNG CRC",
        )
        if position == 8:
            require(
                kind == b"IHDR"
                and size == 13
                and struct.unpack_from(">II", data, position + 8) == (width, height),
                "Wrong screenshot dimensions",
            )
        if kind in (b"IHDR", b"PLTE", b"tRNS", b"IDAT", b"IEND"):
            result.extend(data[position:end])
        if kind == b"IDAT" and size:
            pixels = True
        if kind == b"IEND":
            require(pixels and size == 0 and end == len(data), "Missing PNG pixels")
            return result
        position = end
    raise ValueError("Unfinished PNG")
