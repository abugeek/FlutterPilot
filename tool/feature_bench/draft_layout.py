"""Offline controls for fp feature check, separate from the agent benchmark."""

import argparse
import json
from pathlib import Path
import subprocess
import tempfile


def cases():
    """Vary one constraint or design value at a time in a prefixed Flutter widget."""
    def row(a, b):
        return (f"fp.Row(children:[fp.SizedBox(width:{a},child:fp.Text('a')),"
                f"fp.SizedBox(width:{b},child:fp.Text('b'))])")

    def box(width):
        children = row(104, 100).replace("Row(", "Row(spacing:12,")
        return f"fp.SizedBox(width:{width},child:{children})"

    def text(size):
        return f"fp.Text('a',style:fp.TextStyle(fontSize:{size},height:1.25))"

    yield ("unboundedViewport", "fp.Column(children:[fp.ListView()])",
           "fp.Column(children:[fp.Expanded(child:fp.ListView())])")
    yield "fixedOverflow", box(200), box(216)
    yield "designSpec", text(15), text(16)
    yield ("tightText", f"fp.SizedBox(height:34,child:{text(16)})",
           f"fp.SizedBox(height:40,child:{text(16)})")
    yield "narrowViewport", row(208, 196), row(120, 196)


def check(fp, root, plan, edits, expected=None):
    result = subprocess.run(
        [fp, "feature", "check", "-", "--plan", plan, "-p", root, "--json"],
        input=json.dumps({"edits": edits}).encode(), capture_output=True, timeout=60,
    )
    data = json.loads(result.stdout)
    blocked = expected == "unboundedViewport"
    actual = [h["kind"] for h in data.get("issues", []) + data.get("layoutHints", [])]
    if (data.get("written") is not False or data.get("ok") != (not blocked)
            or result.returncode != int(blocked) or actual != ([expected] if expected else [])
            or (not blocked and len(data.get("checked", [])) != len(edits))):
        raise RuntimeError(f"{root.name}, starting at {edits[0]['path']}: "
                           f"expected {expected or 'no findings'}, got {actual}, exit {result.returncode}")


def scan(fp, root, plan):
    batch = []
    checked = blank = 0
    entry = None
    for file in sorted((root / "lib").rglob("*.dart")):
        if file.name.endswith((".g.dart", ".freezed.dart")):
            continue
        if file.is_symlink() or not file.resolve().is_relative_to(root):
            raise ValueError("Use regular files inside a local checkout.")
        # Preserve mixed line endings. Exact replacement never guesses the convention.
        source = file.read_bytes().decode("utf-8-sig")
        if not source.strip():
            blank += 1
            continue
        path = file.relative_to(root).as_posix()
        if path == "lib/main.dart":
            entry = source
        edit = {"path": path, "before": source, "after": source + "\n// unrelated edit\n"}
        if batch and (len(batch) == 24 or len(json.dumps(batch + [edit])) > 950000):
            check(fp, root, plan, batch)
            batch.clear()
        batch.append(edit)
        checked += 1
    if batch:
        check(fp, root, plan, batch)
    if not entry:
        raise ValueError(f"{root.name} needs a nonempty lib/main.dart")
    count = 0
    for kind, issue, control in cases():
        for expected, widget in ((kind, issue), (None, control)):
            draft = ("import 'package:flutter/material.dart' as fp;\n" + entry
                     + "\nfp.Widget proposal() => " + widget + ";\n")
            check(fp, root, plan, [{"path": "lib/main.dart", "before": entry, "after": draft}], expected)
        count += 1
    print(f"{root.name}: {checked} unrelated edits, {blank} blank files skipped, {count} pairs passed")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fp", default="fp", help="Compiled FlutterPilot executable")
    parser.add_argument("apps", type=Path, nargs="+", help="Local Flutter app checkouts")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="fp-check-") as directory:
        plan = Path(directory, "plan.json")
        plan.write_text(json.dumps({
            "id": "draft-controls", "brief": "Check draft layout predictions.",
            "cases": [{"name": "placeholder", "steps": [
                {"tool": "assert_widget", "arguments": {"text": "a"}}
            ]}],
            "visual": {"viewports": ["tablet", "phone"], "designSpec": {
                "spacing": [4, 8, 12, 16, 20], "fontSizes": [12, 14, 16, 18, 20],
                "radii": [8, 12, 16], "colors": ["#123456", "#ABCDEF"],
            }},
        }), encoding="utf-8")
        for app in args.apps:
            scan(args.fp, app.resolve(), plan)


if __name__ == "__main__":
    main()
