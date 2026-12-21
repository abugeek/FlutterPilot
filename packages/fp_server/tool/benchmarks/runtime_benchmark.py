"""Measure a stable screen through a dedicated fp_bridge session.

Only metrics go to stdout. The optional tokenizer measures text, excluding
the bridge header, image paths, and the separate structured result.
"""

import argparse
import http.client
import json
import math
import re
import statistics
import uuid


def call(port, name, /, **arguments):
    connection = http.client.HTTPConnection("127.0.0.1", port, timeout=60)
    try:
        connection.request(
            "POST", "/", json.dumps({"name": name, "arguments": arguments})
        )
        response = connection.getresponse()
        data = response.read().decode()
    finally:
        connection.close()
    header, _, body = data.partition("\n")
    timing = re.fullmatch(r"\((\d+)ms\)", header)
    if response.status != 200 or not timing:
        raise RuntimeError(f"{name} failed. Check the bridge and the app screen.")
    return int(timing[1]), body.partition("\n[structuredContent] ")[0].rstrip("\n")


def measure(values):
    return {
        "median": statistics.median(values),
        "p95": sorted(values)[math.ceil(0.95 * len(values)) - 1],
    }


def prepare(port, key, field_text=None):
    call(port, "get_app_summary")
    tools = json.loads(call(port, "__list")[1])["tools"]
    projection = [
        {k: t[k] for k in ("name", "description", "inputSchema")} for t in tools
    ]
    catalog = json.dumps(projection, ensure_ascii=False, separators=(",", ":"))
    if field_text is not None:
        # Real editors have blinking cursors and some apps have live clocks.
        # Check the outcome and an unchanged control list, without goldens.
        repeat = {"compact": True, "diff": True}
        return catalog, len(tools), [
            ("summary", "get_app_summary", {}),
            ("assert", "assert_widget", {"text": field_text, "exact": True}),
            ("elements", "get_interactive_elements", {}),
            ("elementsCompact", "get_interactive_elements", {"compact": True}),
            ("seedDiff", "get_interactive_elements", repeat),
            ("elementsDiff", "get_interactive_elements", repeat),
            ("design", "audit_screen_health", {"designQuality": True}),
        ]
    props = next(t for t in tools if t["name"] == "get_interactive_elements")[
        "inputSchema"
    ]["properties"]
    cases = [
        ("summary", "get_app_summary", {}),
        ("errors", "get_errors", {}),
        ("tree", "get_widget_tree", {}),
        ("treeDiff", "get_widget_tree", {"diff": True}),
        ("elements", "get_interactive_elements", {}),
    ]
    if "diff" in props:
        cases.append(("elementsDiff", "get_interactive_elements", {"diff": True}))
    if "compact" in props:
        cases.append(("elementsCompact", "get_interactive_elements", {"compact": True}))
    if key:
        cases.append(("assert", "assert_widget", {"key": key}))
    cases.append(("health", "audit_screen_health", {}))
    for scale in (0.5, 1.0):
        args = {"name": "bench_" + uuid.uuid4().hex, "scale": scale}
        call(port, "compare_screenshot", save=True, **args)
        cases.append(
            (f"compare{scale}", "compare_screenshot", dict(threshold=0, **args))
        )

    return catalog, len(tools), cases


def run_round(port, cases):
    for label, tool, params in cases:
        ms, text = call(port, tool, **params)
        if label == "elementsDiff" and json.loads(text).get("unchanged") is not True:
            raise RuntimeError("Interactive elements changed during the benchmark.")
        if (
            label == "treeDiff"
            and json.loads(text.removeprefix("Tree diff: "))["hasChanges"]
        ):
            raise RuntimeError("Widget tree changed during the benchmark.")
        yield label, ms, text


def benchmark(ports, trials, key, tokenizer, field_text=None):
    def size(text):
        result = {"utf8Bytes": len(text.encode())}
        if tokenizer:
            result["tokens"] = len(tokenizer.encode_ordinary(text))
        return result

    sessions = {name: prepare(port, key, field_text) for name, port in ports.items()}
    rows = {
        name: {case[0]: [] for case in cases}
        for name, (_, _, cases) in sessions.items()
    }
    for i in range(trials + 1):
        order = list(ports) if i % 2 else reversed(ports)
        for name in order:
            for label, ms, text in run_round(ports[name], sessions[name][2]):
                if i:
                    rows[name][label].append(dict(ms=ms, **size(text)))
    results = {}
    for name, (catalog, tool_count, _) in sessions.items():
        results[name] = {
            "catalog": dict(tools=tool_count, **size(catalog)),
            "cases": {
                k: {
                    metric: measure([row[metric] for row in samples])
                    for metric in samples[0]
                }
                for k, samples in rows[name].items()
            },
        }
    return {
        "trials": trials,
        "warmup": 1,
        "tokenizer": tokenizer.name if tokenizer else None,
        "results": results,
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument(
        "--baseline-port",
        type=int,
        help="Alternate rounds with a second bridge and app",
    )
    parser.add_argument("--trials", type=int, default=30)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--key", help="An on-screen key for assert_widget")
    mode.add_argument(
        "--field-text",
        help="Run the live app cases using this exact visible text instead of goldens",
    )
    parser.add_argument(
        "--tokens", action="store_true", help="Use optional tiktoken o200k_base"
    )
    args = parser.parse_args()
    if args.trials < 1:
        parser.error("trials must be positive")
    encoding = None
    if args.tokens:
        import tiktoken

        encoding = tiktoken.get_encoding("o200k_base")
    targets = {"candidate": args.port}
    if args.baseline_port is not None:
        if args.baseline_port == args.port:
            parser.error("The two bridge ports must differ")
        targets["baseline"] = args.baseline_port
    results = benchmark(targets, args.trials, args.key, encoding, args.field_text)
    print(json.dumps(results, indent=2))
