"""Compare equivalent verified edits on a disposable ConverterNOW Length page.

Requires a local server executable and a running instrumented app. This
deliberately edits the meters field, with a negative control at the end.
Only aggregate measurements go to stdout. No VM URL, app text or paths.
"""
import argparse
import itertools
import json
from pathlib import Path
import queue
import subprocess
import threading
import time


def compact(obj):
    return json.dumps(obj, ensure_ascii=False, separators=(",", ":"))


class Client:
    def __init__(self, proc):
        self.proc = proc
        self.ids = itertools.count(1)
        self.inbox = queue.Queue(maxsize=32)
        threading.Thread(target=self.read_loop, daemon=True).start()
        self.request("initialize", {
            "protocolVersion": "2025-11-25", "capabilities": {},
            "clientInfo": {"name": "conversion-benchmark", "version": "1"},
        })
        self.send({"method": "notifications/initialized"})

    def read_loop(self):
        for line in self.proc.stdout:
            self.inbox.put(line)
        self.inbox.put(None)

    def send(self, msg):
        msg["jsonrpc"] = "2.0"
        self.proc.stdin.write((compact(msg) + "\n").encode())
        self.proc.stdin.flush()

    def request(self, method, params):
        tag = next(self.ids)
        self.send({"id": tag, "method": method, "params": params})
        deadline = time.monotonic() + 60
        while time.monotonic() < deadline:
            try:
                line = self.inbox.get(timeout=max(0, deadline - time.monotonic()))
            except queue.Empty:
                break
            if not line:
                raise RuntimeError("MCP server stopped.")
            msg = json.loads(line)
            if msg.get("id") == tag and "method" not in msg:
                if "error" in msg:
                    raise RuntimeError(f"{method} failed.")
                return msg["result"]
        raise TimeoutError("MCP timeout. Inspect the app before retrying.")

    def call(self, name, args, *, fail=False):
        result = self.request("tools/call", {"name": name, "arguments": args})
        if bool(result.get("isError")) != fail:
            raise RuntimeError(f"Unexpected {name} outcome. Check the app and SDK.")
        return result


def text(result):
    return "\n".join(c["text"] for c in result["content"] if c["type"] == "text")


def steps(row):
    return [
        {"tool": "enter_text", "arguments": {
            "key": "LENGTH.meters", "text": row["m"]}},
        {"tool": "assert_widget", "arguments": {
            "key": "LENGTH.kilometers", "text": row["km"], "exact": True}},
    ]


def plan(rows):
    return {"steps": steps({"m": "{{m}}", "km": "{{km}}"}), "rows": rows}


def verify_field(client, unit, value):
    result = client.call("get_widget_properties", {"key": "LENGTH." + unit})
    if json.loads(text(result)).get("text") != value:
        raise RuntimeError(f"Unexpected {unit} value. Stopping.")


def benchmark(client, tokenizer):
    summary = client.call("get_app_summary", {"setup": True})
    if "/conversions/length" not in text(summary):
        raise RuntimeError("Open the English ConverterNOW Length page first.")
    for unit in ("meters", "kilometers"):
        client.call("get_widget_properties", {"key": "LENGTH." + unit})
    rows = [{"m": str(n), "km": str(n / 1000)}
            for n in itertools.islice(itertools.cycle([1500, 2500, 3500]), 50)]
    trials = []
    for matrix in (True, False, False, True):
        calls = [plan(rows)] if matrix else [{"steps": steps(r)} for r in rows]
        results = []
        elapsed = 0
        for args in calls:
            start = time.perf_counter_ns()
            result = client.call("execute_action_chain", args)
            elapsed += time.perf_counter_ns() - start
            facts = result["structuredContent"]
            if facts.get("passed") is not True or (
                matrix and facts.get("completedRows") != len(rows)
            ):
                raise RuntimeError("Unverified edits.")
            results.append(result)
        verify_field(client, "kilometers", rows[-1]["km"])
        entry = {"calls": len(results), "elapsedMs": round(elapsed / 1e6, 1),
                 "textBytes": sum(len(text(r).encode()) for r in results)}
        if tokenizer:
            for key, render in (("textTokens", text), ("resultTokens", compact)):
                entry[key] = sum(len(tokenizer.encode_ordinary(render(r))) for r in results)
        trials.append(entry)
    bad = rows[:8]
    bad[3] = {**bad[3], "km": "wrong"}
    failure = client.call("execute_action_chain", plan(bad), fail=True)
    facts = failure["structuredContent"]
    if facts.get("completedRows") != 3 or facts.get("failedStep") != 8:
        raise RuntimeError("Expected a failure on row four, step two.")
    verify_field(client, "meters", bad[3]["m"])
    return {"editsPerRun": len(rows), "trials": trials, "stoppedAtRow": 4}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--server", type=Path, required=True)
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--uri-file", type=Path)
    parser.add_argument("--tokens", action="store_true")
    args = parser.parse_args()
    tokenizer = None
    if args.tokens:
        import tiktoken
        tokenizer = tiktoken.get_encoding("o200k_base")
    command = [str(args.server.resolve()), "-p", str(args.app.resolve()), "--no-call-log"]
    if args.uri_file:
        command += ["-u", args.uri_file.read_text().strip()]
    with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL) as proc:
        try:
            print(json.dumps(benchmark(Client(proc), tokenizer), indent=2))
        finally:
            proc.stdin.close()
            try:
                proc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                proc.kill()


if __name__ == "__main__":
    main()
