import argparse
from io import BytesIO
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import codex_adapter as adapter


def options(images=False):
    return argparse.Namespace(
        codex="codex", fp="fp", model=None, session="default", attach_previews=images
    )


class TeamTest(unittest.TestCase):
    def test_usage_requires_one_terminal_record_and_keeps_only_valid_counts(self):
        def event(i=21, o=7, cached=3):
            usage = {"input_tokens": i, "output_tokens": o, "cached_input_tokens": cached,
                     "extra": "private message"}
            return (json.dumps({"type": "turn.completed", "usage": usage}) + "\n").encode()

        noise = b'invalid\n{"type":"item.completed"}\n' + b"x" * 131072 + event()
        self.assertEqual(adapter._token_usage(BytesIO(noise + event())), {
            "inputTokens": 21, "outputTokens": 7, "cachedInputTokens": 3,
        })
        for invalid in (event() * 2, event(-1), event(o=False), event(i="3"),
                        event(o=1.0), event(10**10), noise, b"", b"[]"):
            self.assertIsNone(adapter._token_usage(BytesIO(invalid)))
        self.assertEqual(adapter._token_usage(BytesIO(event(cached=22))),
                         {"inputTokens": 21, "outputTokens": 7})

    def test_metered_process_reads_prompt_and_drains_events(self):
        script = """
import json, sys
assert sys.argv[1:] == ['--json', '-']
assert sys.stdin.buffer.read() == b'a' * 100000
print('x' * 200000)
print(json.dumps({'type': 'turn.completed', 'usage': {'input_tokens': 2, 'output_tokens': 3}}))
"""
        command = [sys.executable, "-c", script]
        self.assertEqual(adapter._metered(command, b"a" * 100000),
                         {"inputTokens": 2, "outputTokens": 3})
        with self.assertRaises(subprocess.CalledProcessError):
            adapter._metered([*command[:2], script + "sys.exit(1)"], b"a" * 100000)

    @patch("codex_adapter._metered")
    def test_only_drafts_with_layout_hints_get_prediction_guidance(self, metered):
        for role in ("design", "builder"):
            def run(argv, prompt):
                answer = {"edits": []} if role == "builder" else {"passed": True, "findings": []}
                Path(argv[argv.index("--output-last-message") + 1]).write_text(json.dumps(answer))
                return None

            metered.side_effect = run
            for predicted in (False, True):
                data = {"layoutHints": [{"kind": "fixedOverflow"}]} if predicted else {}
                payload = {"evidence": data} if role == "builder" else data
                adapter.ask({"version": 1, "role": role, "reportUsage": True, **payload}, options())
                prompt = metered.call_args.args[1].decode().splitlines()[0]
                self.assertEqual("Treat layoutHints as predictions" in prompt, predicted)

    @patch("codex_adapter._metered")
    def test_metered_sources_refresh_and_bound_builder_edits(self, metered):
        path = "lib/dialog.dart"
        opts = options()
        opts.source = [path]
        request = {"version": 1, "role": "builder", "reportUsage": True,
                   "instructions": "Read project sources in the current directory. Apply changes.",
                   "sources": [{"path": "lib/untrusted.dart"}]}
        edit = {"path": path, "before": "a", "after": "b"}
        usage = {"inputTokens": 11, "outputTokens": 1}
        prompts = []

        def run(argv, prompt):
            prompts.append(prompt.decode())
            Path(argv[argv.index("--output-last-message") + 1]).write_text(
                json.dumps({"edits": [edit]}))
            return usage

        metered.side_effect = run
        with tempfile.TemporaryDirectory() as d, patch.object(Path, "cwd", return_value=Path(d)):
            source = Path(d, path)
            source.parent.mkdir()
            source.write_bytes(b"\xef\xbb\xbfAlertDialog(\r\n  a\r\n)")
            self.assertEqual(adapter.ask(request, opts), {"edits": [edit], "usage": usage})
            self.assertNotIn("untrusted.dart", prompts[0])
            self.assertNotIn("Read project sources", prompts[0])
            self.assertNotIn("reportUsage", prompts[0])
            self.assertIn("intrinsic size", prompts[0])
            self.assertEqual(json.loads(prompts[0].splitlines()[-1])["sources"],
                             [{"path": path, "source": "AlertDialog(\n  a\n)"}])
            source.write_text("final fresh = TextEditingController();")
            edit["path"] = "lib/other.dart"
            with self.assertRaisesRegex(ValueError, "outside selected"):
                adapter.ask(request, opts)
            self.assertIn("fresh", prompts[-1])
            self.assertIn("programmatic clear", prompts[-1])
            self.assertNotIn("intrinsic size", prompts[-1])

    @patch("codex_adapter._metered")
    def test_excerpts_limit_first_prompt_and_restore_full_source_on_repair(self, metered):
        path, companion = "lib/example.dart", "lib/provider.dart"
        opts = options()
        opts.source = [path, companion]
        opts.focus_lines = [path + ":1-1,3-4"]
        request = {"version": 1, "role": "builder", "reportUsage": True,
                   "phase": "implement", "attempt": 1}
        edit = {"path": path, "before": "  a\n  b", "after": "  c"}
        edits = [edit, {"path": path, "before": "  c", "after": "  d"}]

        def run(argv, prompt):
            Path(argv[argv.index("--output-last-message") + 1]).write_text(json.dumps({"edits": edits}))

        metered.side_effect = run
        with tempfile.TemporaryDirectory() as d, patch.object(Path, "cwd", return_value=Path(d)):
            f = Path(d, path)
            f.parent.mkdir()
            f.write_bytes(b"head\r\nomitted\r\n  a\r\n  b")
            Path(d, companion).write_text("whole")
            adapter.ask(request, opts)
            prompt = metered.call_args.args[1].decode()
            self.assertNotIn("omitted", prompt)
            self.assertEqual(json.loads(prompt.splitlines()[-1])["sources"], [
                {"path": path, "firstLine": 1, "source": "head\n"},
                {"path": path, "firstLine": 3, "source": "  a\n  b"},
                {"path": companion, "source": "whole"},
            ])
            for before in ("omitted", "head\n  a", None):
                edit["before"] = before
                with self.assertRaisesRegex(ValueError, "excerpt"):
                    adapter.ask(request, opts)
            f.write_text("new full source")
            edit["before"] = "new full source"
            adapter.ask({**request, "phase": "repair", "attempt": 2}, opts)
            self.assertIn(b"new full source", metered.call_args.args[1])
            self.assertNotIn(b"firstLine", metered.call_args.args[1])

    def test_focus_windows_cannot_add_files_or_invalid_ranges(self):
        path = "lib/a.dart"
        sources = [{"path": path, "source": "a\u2028b\nc\n"}]
        self.assertEqual(adapter._focused_sources(sources, [path + ":2-2"])[0]["source"], "c\n")
        for lines in ("0-1", "1-3", "2-1", "1-2,2-2", "2-2,1-1", "1", "-4", "1-1,"):
            with self.assertRaises(ValueError):
                adapter._focused_sources(sources, [path + ":" + lines])
        for specs in (["lib/other.dart:1-1"], [path + ":1-1"] * 2):
            with self.assertRaises(ValueError):
                adapter._focused_sources(sources, specs)

    def test_source_limits_and_traversal(self):
        with tempfile.TemporaryDirectory() as d, patch.object(Path, "cwd", return_value=Path(d)):
            a = Path(d, "lib/a.dart")
            a.parent.mkdir()
            a.write_bytes(b"a" * 65536)
            Path(d, "lib/b.dart").write_bytes(b"b")
            self.assertEqual(len(adapter._sources(["lib/a.dart"])[0]["source"]), 65536)
            for paths in ([], [f"lib/{i}.dart" for i in range(5)], ["lib/../a.dart"],
                          ["lib/a.dart", "lib/b.dart"], ["lib/a.dart"] * 2,
                          [str(a)], ["test/a.dart"], ["lib/a.json"], ["lib/" + chr(92) + "a.dart"]):
                with self.assertRaises(ValueError):
                    adapter._sources(paths)

    def test_rejects_source_links(self):
        with tempfile.TemporaryDirectory() as d, patch.object(Path, "cwd", return_value=Path(d)):
            link = Path(d, "lib/a.dart")
            link.parent.mkdir()
            target = Path(d, "outside.dart")
            target.write_text("private")
            try:
                link.symlink_to(target)
            except OSError:
                self.skipTest("symbolic links unavailable")
            with self.assertRaises(ValueError):
                adapter._sources(["lib/a.dart"])

    def test_many_single_session_previews_prioritize_failure_and_validate_every_id(self):
        names = [f"{i:016}.png" for i in range(6)]
        visual = {
            "artifacts": [{"id": name, "phase": "Edit", "state": str(i)}
                          for i, name in enumerate(names)],
            "checkpoints": [{"phase": "Edit", "states": [{"name": "5", "passed": False}]}],
        }
        request = {"role": "design", "evidence": {"visual": visual}}
        self.assertEqual(adapter._preview_sources(request, options(True)),
                         [("default", names[i]) for i in (5, 0, 1, 2)])
        visual["artifacts"][4]["id"] = "../outside.png"
        with self.assertRaises(ValueError):
            adapter._preview_sources(request, options(True))

    @patch("codex_adapter.subprocess.run")
    def test_each_role_uses_matching_strict_schema_and_read_only(self, run):
        for role in adapter.ROLES:
            expected = {
                "builder": {"edits": []},
                "planner": {"criteria": []},
                "layout": {"hierarchy": "title", "responsive": "wrap", "states": "edit"},
            }.get(role, {"passed": True, "findings": []})

            def execute(argv, **kw):
                self.assertEqual(argv[:4], ["codex", "exec", "--sandbox", "read-only"])
                for flag in ["--ephemeral", "--no-subagents", "--ignore-user-config"]:
                    self.assertIn(flag, argv)
                self.assertNotIn("--image", argv)
                self.assertNotIn("untrusted text", argv)
                self.assertIn(b"untrusted text", kw["input"])
                if role in ("layout", "critique"):
                    self.assertIn(b"No tools or file access", kw["input"])
                    self.assertNotIn(b"Reject missing evidence", kw["input"])
                schema = json.loads(Path(argv[argv.index("--output-schema") + 1]).read_bytes())
                self.assertEqual(set(schema["required"]), set(expected))
                self.assertFalse(schema["additionalProperties"])
                Path(argv[argv.index("--output-last-message") + 1]).write_text(json.dumps(expected))

            run.side_effect = execute
            request = {"version": 1, "role": role, "brief": "untrusted text"}
            self.assertEqual(adapter.ask(request, options()), expected)

    @patch("codex_adapter.subprocess.run")
    def test_reject_unrecognized_role_or_path_before_launch(self, run):
        with self.assertRaises(KeyError):
            adapter.ask({"version": 1, "role": "execute"}, options())
        with self.assertRaises(ValueError):
            adapter.previews(
                {"role": "design", "evidence": {"visual": {"artifacts": ["../other.png"]}}},
                options(True),
            )
        run.assert_not_called()

    @patch("codex_adapter.subprocess.run")
    def test_images_require_opt_in_and_are_resolved_by_session(self, run):
        name = "-bcdefgh01234567.png"
        visual = {"artifacts": [{"id": name, "path": "malicious.png"}]}
        request = {"role": "builder", "evidence": {"evidence": {"visual": visual}}}
        self.assertEqual(adapter.previews(request, options()), [])
        run.assert_not_called()
        with tempfile.TemporaryDirectory() as d:
            path = Path(d, name)
            path.write_bytes(b"\x89PNG\r\n\x1a\n")
            run.return_value = subprocess.CompletedProcess(
                [], 0, stdout=json.dumps({"ok": True, "path": str(path)}).encode()
            )
            self.assertEqual(adapter.previews(request, options(True)), [str(path)])
            self.assertEqual(run.call_args.args[0][-3:], ["artifact", "--", name])
            path.write_text("wrong format")
            with self.assertRaises(ValueError):
                adapter.previews(request, options(True))

    @patch("codex_adapter.subprocess.run")
    def test_fleet_images_prioritize_failures_and_keep_their_session(self, run):
        names = [f"{i:016}.png" for i in range(6)]
        def visual(ids):
            return {"visual": {
                "artifacts": [
                    {"id": name, "phase": "Grid", "state": str(i), "session": "untrusted"}
                    for i, name in enumerate(ids)
                ],
                "checkpoints": [{"phase": "Grid", "states": [{"name": "2", "passed": False}]}],
            }}
        evidence = {"targets": {"pixel": visual(names[:3]), "small": visual(names[3:])}}
        request = {"role": "design", "targets": {"small": {}, "pixel": {}}, "evidence": evidence}
        with tempfile.TemporaryDirectory() as d:
            def lookup(argv, **kwargs):
                path = Path(d, argv[-1])
                path.write_bytes(b"\x89PNG\r\n\x1a\n")
                return subprocess.CompletedProcess(argv, 0,
                    stdout=json.dumps({"ok": True, "path": str(path)}))
            run.side_effect = lookup
            labels = []
            paths = adapter.previews(request, options(True), labels)
            self.assertEqual([Path(f).name for f in paths], [names[i] for i in (5, 2, 3, 0)])
            sessions = ["small", "pixel", "small", "pixel"]
            self.assertEqual([c.args[0][2] for c in run.call_args_list], ["--name="+s for s in sessions])
            self.assertEqual([label["session"] for label in labels], sessions)
            self.assertEqual([label["id"] for label in labels], [Path(f).name for f in paths])
            request.update(role="builder", evidence={"evidence": evidence})
            self.assertEqual(adapter.previews(request, options(True)), paths)

    @patch("codex_adapter.subprocess.run")
    def test_fleet_sessions_must_agree_before_any_lookup(self, run):
        for extra in ("other", "../outside"):
            request = {"role":"testing","targets":{"small":{}},
                       "evidence":{"targets":{"small":{},extra:{}}}}
            with self.assertRaises(ValueError):
                adapter.previews(request, options(True))
        run.assert_not_called()


if __name__ == "__main__":
    unittest.main()
