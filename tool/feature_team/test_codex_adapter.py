import argparse
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import codex_adapter as adapter


def options(images=False):
    return argparse.Namespace(
        codex="codex", fp="fp", model=None, session="default", attach_previews=images
    )


class TeamTest(unittest.TestCase):
    @patch("codex_adapter.subprocess.run")
    def test_each_role_uses_matching_strict_schema_and_read_only(self, run):
        for role in adapter.ROLES:
            expected = {"builder": {"edits": []}, "planner": {"criteria": []}}.get(
                role, {"passed": True, "findings": []}
            )

            def execute(argv, **kw):
                self.assertEqual(argv[:4], ["codex", "exec", "--sandbox", "read-only"])
                for flag in ["--ephemeral", "--no-subagents", "--ignore-user-config"]:
                    self.assertIn(flag, argv)
                self.assertNotIn("--image", argv)
                self.assertNotIn("untrusted text", argv)
                self.assertIn(b"untrusted text", kw["input"])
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
