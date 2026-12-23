"""Offline tests on three disposable tiny repositories and local fake adapters."""

import json
import sqlite3
import subprocess
import struct
import sys
import unittest
import zlib
from collections import Counter
from pathlib import Path
from tempfile import TemporaryDirectory

import bench
from cases import APPS, ARMS, RUBRIC, challenge, evaluate, persisted_notes
from workspace import clean_png, encode, git, invoke, local_git, read, write


def png(width, height):
    def chunk(tag, data):
        return (
            struct.pack(">I", len(data))
            + tag
            + data
            + struct.pack(">I", zlib.crc32(tag + data))
        )

    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 0, 0, 0, 0))
        + chunk(b"tEXt", b"test\x00private")
        + chunk(b"IDAT", zlib.compress(bytes((width + 1) * height)))
        + chunk(b"IEND", b"")
    )


def fake_agent(request):
    assert "probe" not in request and "salt" not in request
    assert Path("lib/main.dart").read_text() == "PIN"
    assert not Path("untracked").exists()
    Path("lib/main.dart").write_text("feature")
    Path("test").mkdir()
    Path("test/fake_test.dart").write_text("test")
    return {
        "status": "submitted",
        "humanCorrections": 0,
        "toolCalls": 4,
        "mcpCalls": int(request["arm"] == "mcp"),
        "featureRuns": int(request["arm"] == "autonomous"),
        "tokens": {"input": 50, "output": 8},
        "allPassed": True,
    }


def fake_observations(request, folder):
    probe = request["probe"]
    data = probe["inputs"]
    observations = {"buildExit": 0, "testExit": 0, "runtimeErrors": 0, "views": {}}
    if request["app"] == "converter":
        m, c = data["metres"], data["celsius"]
        a, b = [m, "m", m / 1000, "km"], [c, "°C", 32 + c * 1.8, "°F"]
        observations.update(initialCount=0, reopened=[b, a], restored=a, remaining=[b])
    elif request["app"] == "streak":
        observations.update(
            createdId="abc",
            reopenedId="abc",
            afterBlankCount=0,
            recordCount=1,
            afterCancel=data["original"],
            name=data["name"],
            description=data["description"],
            completionsToday=1,
        )
    else:
        observations["selection"] = "Café"
        for name, title, text in [
            ("created.db", data["title"], data["body"]),
            (
                "reopened.db",
                data["nextTitle"],
                json.dumps(
                    [
                        {"insert": "Café", "attributes": {"bold": True}},
                        {"insert": data["body"][4:] + data["append"] + "\n"},
                    ]
                ),
            ),
        ]:
            db = sqlite3.connect(folder / name)
            db.execute("create table notes (id text, title text, content text)")
            db.execute("insert into notes values ('abc', ?, ?)", (title, text))
            db.commit()
            db.close()
    for name, dims in probe["views"].items():
        (folder / (name + ".png")).write_bytes(png(*dims[:2]))
        observations["views"][name] = {
            "actual": dims,
            "overflows": 0,
            "unreachable": 0,
            "unlabeled": 0,
        }
    return observations


def executable(mode):
    return [sys.executable, "-B", str(Path(__file__).resolve()), mode]


class BenchTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        temporary = TemporaryDirectory()
        cls.addClassCleanup(temporary.cleanup)
        cls.base = Path(temporary.name)
        cls.repos = cls.base / "repos"
        cls.addClassCleanup(APPS.update, APPS.copy())
        for app, (_, focus, task) in APPS.items():
            repo = cls.repos / app
            (repo / focus).parent.mkdir(parents=True)
            (repo / focus).write_text("stub")
            (repo / "lib/main.dart").write_text("PIN")
            (repo / "pubspec.yaml").write_text(f"name: {app}")
            local_git(repo)
            APPS[app] = (git(repo, "rev-parse", "HEAD").decode().strip(), focus, task)
            (repo / "lib/main.dart").write_text("DIRTY")
            (repo / "untracked").write_text("UNTRACKED")
        cls.agent = cls.base / "agent.json"
        cls.verifier = cls.base / "verifier.json"
        write(
            cls.agent,
            {
                "label": "fake",
                "mode": "simulation",
                "commands": {a: executable("agent") for a in ARMS},
            },
        )
        write(
            cls.verifier,
            {
                "label": "fake verifier",
                "commands": {app: executable("observe") for app in APPS},
            },
        )

    def study(self, name):
        out = self.base / name
        init = bench.main(
            ["init", "--repos", str(self.repos), "--out", str(out), "--seed", "8"]
        )
        listed = subprocess.run(
            [sys.executable, "-B", bench.__file__, "list", "--out", str(out)],
            check=True,
            stdout=subprocess.PIPE,
        )
        self.assertEqual(json.loads(listed.stdout), init["schedule"])
        return out, init["schedule"]

    def test_all_27_simulated(self):
        out, rows = self.study("full")
        self.assertEqual(len(rows), 27)
        self.assertEqual(len({r["id"] for r in rows}), 27)
        for app in APPS:
            filtered = [row["arm"] for row in rows if row["app"] == app]
            for index in range(3):
                self.assertEqual(Counter(filtered[index::3]), Counter(ARMS.keys()))
        for row in rows:
            args = ["--out", str(out), "--id", row["id"]]
            result = bench.main(["run", *args, "--adapter", str(self.agent)])
            self.assertEqual(result["status"], "submitted")
            checked = bench.main(["check", *args, "--verifier", str(self.verifier)])
            self.assertEqual(checked["status"], "verified", checked)
        with self.assertRaises(FileExistsError):
            bench.main(["run", *args, "--adapter", str(self.agent)])
        raw = bench.main(["score", "--out", str(out)])
        self.assertEqual(raw["adapter"]["mode"], "simulation")
        self.assertEqual(raw["arms"]["plain"]["accepted"], 0)
        blind = self.base / "blind"
        exported = bench.main(["review", "--out", str(out), "--export", str(blind)])
        self.assertEqual(exported["exported"], 27)
        ratings_file = blind / "ratings.json"
        forms = read(ratings_file)
        self.assertFalse(set(forms) & {r["id"] for r in rows})
        self.assertNotIn("mcp", encode(forms))
        for key, form in forms.items():
            self.assertNotIn(b"private", (blind / key / "phone.png").read_bytes())
            form.update(scores=dict.fromkeys(RUBRIC, 4), notes="Synthetic")
        ratings_file.write_text(encode(forms))
        report = bench.main(
            ["score", "--out", str(out), "--ratings", str(ratings_file)]
        )
        for arm in ARMS:
            group = report["arms"][arm]
            self.assertEqual(group["assigned"], 9)
            self.assertEqual(group["accepted"], 9)
            self.assertEqual(group["tokens"]["perAccepted"], 58)
            self.assertEqual(group["toolCalls"]["total"], 36)
        for app in APPS:
            self.assertEqual((self.repos / app / "lib/main.dart").read_text(), "DIRTY")
        form["scores"]["design_fit"] = 3
        ratings_file.write_text(encode(forms))
        lower = bench.main(["score", "--out", str(out), "--ratings", str(ratings_file)])
        self.assertEqual(sum(r["accepted"] for r in lower["trials"]), 26)
        self.assertEqual(
            sum("design_review" in r["reasons"] for r in lower["trials"]), 1
        )
        form["scores"]["design_fit"] = True
        ratings_file.write_text(encode(forms))
        with self.assertRaises(ValueError):
            bench.main(["score", "--out", str(out), "--ratings", str(ratings_file)])

    def test_manual_wrong_output_and_tamper(self):
        out, rows = self.study("manual")
        row = next(r for r in rows if r["app"] == "converter")
        args = ["--out", str(out), "--id", row["id"]]
        bench.main(["run", *args, "--adapter", str(self.agent)])
        result = bench.main(["score", "--out", str(out)])
        self.assertEqual(result["arms"][row["arm"]]["accepted"], 0)
        self.assertEqual(result["arms"][row["arm"]]["reasons"]["unchecked"], 1)
        dest = self.base / "manual-probe"
        bench.main(["probe", *args, "--export", str(dest)])
        request = read(dest / "request.json")
        self.assertNotIn("arm", request)
        readings = fake_observations(request, dest)
        readings["remaining"] = []
        readings["views"]["phone"]["actual"][0] = 1084
        readings["runtimeErrors"] = False
        (dest / "observations.json").write_text(encode(readings), encoding="utf-8")
        (dest / "wide.png").unlink()
        checked = bench.main(["check", *args, "--observations", str(dest)])
        self.assertEqual(checked["status"], "failed_checks")
        for key in ["remaining", "phone.actual", "runtimeErrors", "wide.png"]:
            self.assertFalse(checked["checks"][key])
        trial = out / "trials" / row["id"]
        (trial / "candidate/lib/main.dart").write_text("changed later")
        with self.assertRaisesRegex(ValueError, "Candidate changed"):
            bench.main(["probe", *args, "--export", str(self.base / "other")])
        (trial / "evidence/phone.png").write_text("tampered")
        with self.assertRaisesRegex(ValueError, "Evidence changed"):
            bench.main(["score", "--out", str(out)])

    def test_budget_and_failure_accounting(self):
        out, rows = self.study("failure")
        row = rows[0]
        adapter = self.base / "fail.json"
        argv = [
            sys.executable,
            "-c",
            'print(\'{"status":"submitted","humanCorrections":1,"tokens":{"input":200000,"output":8}}\')',
        ]
        write(
            adapter,
            {
                "label": "fake",
                "mode": "simulation",
                "commands": {a: argv for a in ARMS},
            },
        )
        bench.main(
            ["run", "--out", str(out), "--id", row["id"], "--adapter", str(adapter)]
        )
        (out / "trials" / rows[1]["id"]).mkdir()
        results = bench.main(["score", "--out", str(out)])["trials"]
        for reason in (
            "over_tokens",
            "human_correction",
            "unknown_arm_usage",
            "sourceChanged_missing",
            "testAdded_missing",
        ):
            self.assertIn(reason, results[0]["reasons"])
        self.assertEqual(results[1]["reasons"], ["interrupted"])
        self.assertEqual(results[2]["reasons"], ["pending"])
        with self.assertRaisesRegex(ValueError, "adapter changed"):
            bench.main(
                [
                    "run",
                    "--out",
                    str(out),
                    "--id",
                    rows[2]["id"],
                    "--adapter",
                    str(self.agent),
                ]
            )

    def test_verifier_separation_and_missing_storage(self):
        out, rows = self.study("storage")
        row = next(r for r in rows if r["app"] == "notive")
        args = ["--out", str(out), "--id", row["id"]]
        bench.main(["run", *args, "--adapter", str(self.agent)])
        same = self.base / "same.json"
        write(
            same, {"label": "same", "commands": {a: executable("agent") for a in APPS}}
        )
        with self.assertRaisesRegex(ValueError, "separate verifier"):
            bench.main(["check", *args, "--verifier", str(same)])
        dest = self.base / "sqlite-probe"
        bench.main(["probe", *args, "--export", str(dest)])
        request = read(dest / "request.json")
        readings = fake_observations(request, dest)
        readings.update(persisted_notes(dest))
        (dest / "observations.json").write_text(encode(readings), encoding="utf-8")
        (dest / "reopened.db").unlink()
        checked = bench.main(["check", *args, "--observations", str(dest)])
        self.assertEqual(checked["status"], "failed_checks")
        self.assertFalse(checked["checks"]["sameIdentity"])
        self.assertFalse(checked["checks"]["boldText"])

    def test_process_failure(self):
        for script, expected in [
            ("print('not JSON')", "invalid_reply"),
            ("raise SystemExit(1)", "process_error"),
            ("import time; time.sleep(20)", "timeout"),
        ]:
            info, _ = invoke(
                [sys.executable, "-c", script], self.base, {}, self.base / expected, 1
            )
            self.assertEqual(info["status"], expected)

    def test_database_identity_and_rendering(self):
        folder = self.base / "sqlite"
        folder.mkdir()
        probe = challenge("notive", "salt", 1)
        observed = fake_observations({"app": "notive", "probe": probe}, folder)
        db = sqlite3.connect(folder / "reopened.db")
        db.execute("update notes set id = 'different'")
        db.commit()
        db.close()
        observed.update(persisted_notes(folder))
        self.assertFalse(evaluate("notive", probe, observed)["sameIdentity"])
        with self.assertRaises(ValueError):
            clean_png(folder / "phone.png", 500, 500)


if __name__ == "__main__":
    if sys.argv[1:] in (["agent"], ["observe"]):
        request = json.loads(sys.stdin.buffer.read())
        if sys.argv[1] == "agent":
            reply = fake_agent(request)
        else:
            assert Path("lib/main.dart").read_text() == "feature"
            assert "arm" not in request
            reply = fake_observations(request, Path(request["captures"]))
        print(json.dumps(reply))
    else:
        unittest.main()
