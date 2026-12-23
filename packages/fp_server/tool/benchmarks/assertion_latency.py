"""Compare successful and failed read-only chains in a warm fp session.

Run on a stable SDK screen. Print only validated metrics, never app text.
"""

import argparse
import json
import statistics
import subprocess
import time


def call(args, tool, body):
    started = time.perf_counter_ns()
    reply = subprocess.run(
        [args.fp, "session", "call", tool, "-", "--json", "--name", args.name,
         "-p", args.app],
        input=json.dumps(body).encode(), capture_output=True, timeout=60,
    )
    elapsed = round((time.perf_counter_ns() - started) / 1_000_000, 2)
    try:
        data = json.loads(reply.stdout)
    except (ValueError, UnicodeError):
        raise SystemExit("Expected a JSON session reply. Check the CLI and session.") from None
    if not isinstance(data, dict) or not isinstance(data.get("result"), dict):
        raise SystemExit("Missing structured evidence. Check the app and writer session.")
    return data, elapsed, len(reply.stdout)


def screen(args):
    data, _, _ = call(args, "get_app_summary", {})
    result = data["result"]
    if data.get("ok") is not True or result.get("connected") is not True:
        raise SystemExit("A connected writer session is required.")
    if args.covered and not result.get("keyboard"):
        raise SystemExit("Open the real device keyboard before using --covered.")
    return {key: result.get(key) for key in ("device", "route", "keyboard", "errorCount")}


def measure(args, key, kind):
    body = {"steps": [{"tool": "assert_widget", "arguments": {"key": key}}]}
    data, wall, size = call(args, "execute_action_chain", body)
    result = data["result"]
    passed = kind is None
    if not (
        data.get("ok") is passed and result.get("passed") is passed
        and result.get("totalSteps") == 1
        and result.get("completedSteps") == int(passed)
        and result.get("failedStep") == (None if passed else 1)
        and result.get("failureKind") == kind and result.get("status") is None
        and type(data.get("ms")) in (int, float) and data["ms"] >= 0
    ):
        raise SystemExit(f"Expected {kind or 'a pass'}. Check the selectors and SDK version.")
    return wall, data["ms"], size


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fp", default="fp", help="Path to a compiled FlutterPilot CLI")
    parser.add_argument("--app", default=".")
    parser.add_argument("--name", default="default")
    parser.add_argument("--visible", required=True, help="Key of a visible widget")
    parser.add_argument("--missing", default="fp.missing.negative.control")
    parser.add_argument("--covered", help="Key of a widget hidden by the keyboard")
    parser.add_argument("--trials", type=int, default=15)
    args = parser.parse_args()
    if not 1 <= args.trials <= 500:
        parser.error("Use 1 to 500 trials.")
    checks = [("visible", args.visible, None), ("missing", args.missing, "notFound")]
    if args.covered:
        checks.insert(0, ("covered", args.covered, "keyboardCovered"))
    start = screen(args)
    samples = {name: [] for name, _, _ in checks}
    for offset in range(args.trials + 2):
        first = offset % len(checks)
        for name, key, kind in checks[first:] + checks[:first]:
            row = measure(args, key, kind)
            if offset >= 2:
                samples[name].append(row)
    if start != screen(args):
        raise SystemExit("Device, route, keyboard or error count changed. Discarding timings.")
    fields = ("wallMs", "workerMs", "bytes")
    medians = {
        name: dict(zip(fields, map(statistics.median, zip(*rows))))
        for name, rows in samples.items()
    }
    print(json.dumps({"trials": args.trials, "median": medians}, indent=2))


if __name__ == "__main__":
    main()
