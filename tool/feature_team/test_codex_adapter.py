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
        name = "abcdefgh01234567.png"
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
            self.assertEqual(run.call_args.args[0][1:4], ["session", "artifact", name])
            path.write_text("wrong format")
            with self.assertRaises(ValueError):
                adapter.previews(request, options(True))


if __name__ == "__main__":
    unittest.main()
