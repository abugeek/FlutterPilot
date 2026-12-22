"""Run a paired, one-handoff Flutter feature benchmark. Python 3.12+, Git."""

import argparse
import hashlib
import random
import secrets
import sqlite3
import subprocess
import sys
from pathlib import Path

from cases import APPS, ARMS, brief, challenge, evaluate, persisted_notes, worksheet
from workspace import (
    clean_png,
    digest,
    encode,
    export_pin,
    invoke,
    local_git,
    preflight,
    read,
    require,
    snapshot,
    write,
)


def assignments(seed):
    """Randomize each three-arm block. Counterbalance position within every app."""
    rng = random.Random(seed)
    orders = {app: rng.sample(list(ARMS), len(ARMS)) for app in APPS}
    rows = []
    for repeat in range(3):
        for app in rng.sample(list(APPS), len(APPS)):
            arms = orders[app]
            for arm in arms[repeat:] + arms[:repeat]:
                rows.append(
                    {
                        "id": secrets.token_hex(6),
                        "app": app,
                        "arm": arm,
                        "repeat": repeat + 1,
                        "blind": secrets.token_hex(8),
                        "probeKey": secrets.token_hex(8),
                    }
                )
    return rows


def signature():
    here = Path(__file__).parent
    return {
        name: digest(here / name)
        for name in ("bench.py", "cases.py", "workspace.py", "report.py")
    }


def config(path, keys):
    data = read(path)
    require(isinstance(data, dict), "Expected a JSON adapter configuration")
    require(
        isinstance(data.get("label"), str) and data["label"].strip(),
        "Specify label with the frozen adapter and model versions",
    )
    require(
        isinstance(data.get("commands"), dict) and set(data["commands"]) == set(keys),
        f"Configure exactly {list(keys)}",
    )
    for argv in data["commands"].values():
        require(
            isinstance(argv, list)
            and argv
            and all(type(v) is str and v for v in argv)
            and Path(argv[0]).is_absolute(),
            "Supply an absolute executable and argv",
        )
    return data


def command_hashes(data):
    return sorted(
        {
            hashlib.sha256(encode(argv).encode()).hexdigest()
            for argv in data["commands"].values()
        }
    )


def freeze(out, name, data):
    target = out / f"{name}.json"
    if target.exists():
        require(read(target) == data, f"{name} changed during this study")
    else:
        write(target, data)


def init(args):
    out, repos = args.out, args.repos
    require(not out.exists(), "Use a new output directory")
    for protected in [
        Path(__file__).resolve().parents[2],
        *[(repos / a).resolve() for a in APPS],
    ]:
        require(not out.is_relative_to(protected), f"Write outside {protected}")
    pins = preflight(repos)
    setup = config(args.prepare, APPS) if args.prepare else None
    out.mkdir(parents=True)
    (out / "trials").mkdir()
    (out / "baseline").mkdir()
    for app, info in pins.items():
        root = out / "baseline" / app
        export_pin(repos / app, info["pin"], root)
        if setup:
            result, _ = invoke(
                setup["commands"][app],
                root,
                {"app": app, **info},
                out / f"prepare-{app}",
                args.seconds,
            )
            require(
                result["status"] == "ok", f"Failed to prepare {app}. See private logs"
            )
        manifest = snapshot(root)
        require(
            "pubspec.yaml" in manifest and APPS[app][1] in manifest,
            f"Invalid prepared project {app}",
        )
        write(out / f"{app}.json", manifest)
        info["prepared"] = digest(out / f"{app}.json")
    seed = args.seed if args.seed is not None else secrets.randbits(32)
    study = {
        "seed": seed,
        "salt": secrets.token_hex(16),
        "version": signature(),
        "pins": pins,
        "setup": digest(args.prepare) if setup else None,
        "budget": {"seconds": args.seconds, "tokens": args.tokens},
        "assignments": assignments(seed),
    }
    write(out / "study.json", study)
    return {"pins": pins, "seed": seed, "schedule": schedule(out, study)}


def schedule(out, study):
    rows = []
    for row in study["assignments"]:
        path = out / "trials" / row["id"]
        status = "pending"
        if path.exists():
            status = (
                read(path / "run.json")["status"]
                if (path / "run.json").exists()
                else "interrupted"
            )
        if (path / "check.json").exists():
            status = read(path / "check.json")["status"]
        rows.append(
            {k: row[k] for k in ("id", "app", "repeat", "arm")} | {"status": status}
        )
    return rows


def number(value):
    return value if type(value) is int and value >= 0 else None


def run(args, study, row, trial):
    app, arm = row["app"], row["arm"]
    adapter = config(args.adapter, ARMS)
    require(adapter.get("mode") in ("simulation", "experiment"), "Declare adapter mode")
    freeze(
        args.out,
        "adapter",
        {
            "label": adapter["label"],
            "mode": adapter["mode"],
            "sha256": digest(args.adapter),
            "commands": command_hashes(adapter),
        },
    )
    baseline_path = args.out / f"{app}.json"
    require(
        digest(baseline_path) == study["pins"][app]["prepared"],
        "Baseline manifest changed",
    )
    baseline = read(baseline_path)
    trial.mkdir()  # Reserve exactly once, including failed or interrupted attempts.
    work = trial / "work"
    require(snapshot(args.out / "baseline" / app, work) == baseline, "Baseline changed")
    local_git(work)
    request = {
        "app": app,
        "task": brief(app),
        "arm": arm,
        "instructions": ARMS[arm].format(focus=APPS[app][1]),
        "budget": study["budget"],
        "repeat": row["repeat"],
    }
    meta, reply = invoke(
        adapter["commands"][arm],
        work,
        request,
        trial / "agent",
        study["budget"]["seconds"],
    )
    usage = reply.get("tokens")
    if not isinstance(usage, dict):
        usage = {}
    incoming, outgoing = number(usage.get("input")), number(usage.get("output"))
    incoming, outgoing = incoming or None, outgoing or None
    total = None if None in (incoming, outgoing) else incoming + outgoing
    meta.update(
        {
            "input": incoming,
            "output": outgoing,
            "tokens": total,
            "humanCorrections": number(reply.get("humanCorrections")),
            "toolCalls": number(reply.get("toolCalls")),
            "mcpCalls": number(reply.get("mcpCalls")),
            "featureRuns": number(reply.get("featureRuns")),
        }
    )
    if meta["status"] == "ok":
        meta["status"] = reply.get("status")
        if meta["status"] not in ("submitted", "aborted"):
            meta["status"] = "invalid_reply"
    if meta["status"] == "submitted":
        try:
            hashes = snapshot(work, trial / "candidate")
            write(trial / "snapshot.json", hashes)
            meta["snapshot"] = digest(trial / "snapshot.json")
            changed = sorted(
                p
                for p in baseline.keys() | hashes.keys()
                if hashes.get(p) != baseline.get(p)
            )
            write(trial / "changed.json", changed)
            meta["sourceChanged"] = any(
                p.startswith("lib/") and p.endswith(".dart") and p in hashes
                for p in changed
            )
            meta["testAdded"] = any(
                p.startswith(("test/", "integration_test/"))
                and p.endswith("_test.dart")
                and p in hashes
                for p in changed
            )
            meta["testsRetained"] = all(
                not p.startswith(("test/", "integration_test/")) or p in hashes
                for p in baseline
            )
        except (OSError, ValueError) as exc:
            meta["status"] = "snapshot_error"
            meta["reason"] = str(exc)
    write(trial / "run.json", meta)
    return meta


def request_for(study, row, trial):
    app = row["app"]
    result = read(trial / "run.json")
    require(result["status"] == "submitted", "No submission to evaluate")
    require(
        digest(trial / "snapshot.json") == result["snapshot"],
        "Snapshot manifest changed",
    )
    probe = challenge(app, study["salt"], row["repeat"])
    return {
        "app": app,
        "task": brief(app),
        "probe": probe,
        "probeKey": row["probeKey"],
        "snapshot": result["snapshot"],
        "observationFields": worksheet(app, probe),
    }


def make_probe(request, trial, dest):
    dest.mkdir(parents=True)
    hashes = snapshot(trial / "candidate", dest / "app")
    require(
        read(trial / "snapshot.json") == hashes, "Candidate changed after submission"
    )
    write(dest / "request.json", request)
    write(dest / "observations.json", request["observationFields"])


def check(args, study, row, trial):
    app = row["app"]
    request = request_for(study, row, trial)
    if args.verifier:
        verifier = config(args.verifier, APPS)
        identity = {"label": verifier["label"], "sha256": digest(args.verifier)}
        require(
            set(command_hashes(verifier)).isdisjoint(
                read(args.out / "adapter.json")["commands"]
            ),
            "Use a separate verifier",
        )
    else:
        identity = {"label": "manual"}
        require(
            read(args.observations / "request.json") == request,
            "Observation sheet belongs to another submission",
        )
        observed = read(args.observations / "observations.json")
        require(isinstance(observed, dict), "Expected an object of raw observations")
    freeze(args.out, "verifier", identity)
    evidence = trial / "evidence"
    evidence.mkdir()
    if args.verifier:
        bundle = trial / "evaluation"
        make_probe(request, trial, bundle)
        source = bundle / "captures"
        source.mkdir()
        result, observed = invoke(
            verifier["commands"][app],
            bundle / "app",
            {**request, "captures": str(source)},
            trial / "verifier",
            args.seconds,
        )
    else:
        source = args.observations
        result = {"status": "ok"}
    if result["status"] == "ok":
        probe = request["probe"]
        if app == "notive":
            # Never accept reported SQLite values. Require two independent snapshots.
            observed = {k: observed.get(k) for k in request["observationFields"]}
            try:
                observed.update(persisted_notes(source))
                for name in ("created.db", "reopened.db"):
                    (evidence / name).write_bytes((source / name).read_bytes())
            except (
                sqlite3.Error,
                OSError,
                ValueError,
                AttributeError,
                KeyError,
                TypeError,
            ) as exc:
                result["persistenceError"] = str(exc)
        write(evidence / "observed.json", observed)
        checks = evaluate(app, probe, observed)
        for view, (width, height, _, _) in probe["views"].items():
            name = view + ".png"
            try:
                (evidence / name).write_bytes(clean_png(source / name, width, height))
                checks[name] = True
            except (OSError, ValueError):
                checks[name] = False
        result["checks"] = checks
        result["status"] = "verified" if all(checks.values()) else "failed_checks"
        result["evidence"] = snapshot(evidence)
    write(trial / "check.json", result)
    return result


def positive(value):
    parsed = int(value)
    if parsed < 1:
        raise argparse.ArgumentTypeError("Expected positive integer")
    return parsed


def parse(argv):
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    for name in (
        "preflight",
        "init",
        "list",
        "run",
        "probe",
        "check",
        "review",
        "score",
    ):
        p = sub.add_parser(name)
        if name in ("init", "preflight"):
            p.add_argument("--repos", type=Path, required=True)
        if name != "preflight":
            p.add_argument("--out", type=lambda s: Path(s).resolve(), required=True)
        if name in ("init", "check"):
            p.add_argument("--seconds", type=positive, default=1800)
        if name == "init":
            p.add_argument("--tokens", type=positive, default=100000)
            p.add_argument("--seed", type=int)
            p.add_argument("--prepare", type=Path)
        if name in ("run", "probe", "check"):
            p.add_argument("--id", required=True)
        if name == "run":
            p.add_argument("--adapter", type=Path, required=True)
        if name == "check":
            group = p.add_mutually_exclusive_group(required=True)
            group.add_argument("--verifier", type=Path)
            group.add_argument("--observations", type=Path)
        if name in ("probe", "review"):
            p.add_argument("--export", type=lambda s: Path(s).resolve(), required=True)
        if name == "score":
            p.add_argument("--ratings", type=Path)
    return parser.parse_args(argv)


def main(argv=None):
    args = parse(argv)
    if args.command == "preflight":
        return preflight(args.repos)
    if args.command == "init":
        return init(args)
    out = args.out
    study = read(out / "study.json")
    require(
        study["version"] == signature(), "Harness changed. Restore the frozen version"
    )
    if args.command == "list":
        return schedule(out, study)
    if args.command in ("review", "score"):
        from report import review, score

        if args.command == "review":
            return review(out, study, args.export)
        return score(out, study, args.ratings)
    row = next((r for r in study["assignments"] if r["id"] == args.id), None)
    require(row is not None, "Unknown trial ID")
    trial = out / "trials" / args.id
    if args.command == "run":
        return run(args, study, row, trial)
    if args.command == "probe":
        make_probe(request_for(study, row, trial), trial, args.export)
        return {"export": str(args.export)}
    return check(args, study, row, trial)


if __name__ == "__main__":
    try:
        result = main()
        sys.stdout.buffer.write(encode(result).encode("utf-8"))
        if isinstance(result, dict) and result.get("status") not in (
            None,
            "submitted",
            "verified",
        ):
            sys.exit(1)
    except (
        ValueError,
        OSError,
        KeyError,
        TypeError,
        subprocess.CalledProcessError,
    ) as error:
        sys.exit(f"feature_bench: {error}")
