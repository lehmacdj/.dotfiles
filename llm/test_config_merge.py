#!/usr/bin/env python3
"""Unit and integration tests for 3-way config merging."""

import json
import os
from pathlib import Path
import stat
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest

LLM_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(LLM_DIR))

from config_merge import (  # noqa: E402
    default_state_path,
    load_mcp_servers,
    sync,
    values_equal,
)


class ValuesEqualTests(unittest.TestCase):
    def test_bool_and_int_are_distinct(self):
        self.assertFalse(values_equal(True, 1))
        self.assertFalse(values_equal(False, 0))
        self.assertFalse(values_equal([True], [1]))
        self.assertFalse(values_equal({"a": True}, {"a": 1}))
        self.assertTrue(values_equal(True, True))
        self.assertTrue(values_equal(1, 1))


class SyncTests(unittest.TestCase):
    def test_adds_updates_and_preserves_local_keys(self):
        target = {"local": "keep", "model": "old"}
        sync(target, {}, {"model": "new", "vim": True})
        self.assertEqual(target, {"local": "keep", "model": "new", "vim": True})

    def test_deletes_removed_scalar_when_unchanged(self):
        target = {"local": "keep", "model": "X"}
        sync(target, {"model": "X"}, {})
        self.assertEqual(target, {"local": "keep"})

    def test_preserves_local_edit_when_dotfiles_deletes_key(self):
        target = {"local": "keep", "model": "Y"}
        sync(target, {"model": "X"}, {})
        self.assertEqual(target, {"local": "keep", "model": "Y"})

    def test_prunes_empty_parent_table_only_when_empty(self):
        target = {
            "only_dotfiles": {"a": 1},
            "shared": {"a": 1, "local": 2},
            "edited": {"a": 99},
        }
        previous = {
            "only_dotfiles": {"a": 1},
            "shared": {"a": 1},
            "edited": {"a": 1},
        }
        sync(target, previous, {})
        self.assertEqual(
            target,
            {"shared": {"local": 2}, "edited": {"a": 99}},
        )

    def test_merge_lists_adds_and_removes_items_preserving_local(self):
        target = {
            "permissions": {
                "allow": [
                    "command(subagent)",
                    "unsandboxed(subagent)",
                    "command(local)",
                ]
            }
        }
        previous = {
            "permissions": {
                "allow": ["command(subagent)", "unsandboxed(subagent)"]
            }
        }
        desired = {
            "permissions": {"allow": ["command(subagent)", "command(new)"]}
        }
        sync(target, previous, desired, merge_lists=True)
        self.assertEqual(
            target,
            {
                "permissions": {
                    "allow": [
                        "command(subagent)",
                        "command(local)",
                        "command(new)",
                    ]
                }
            },
        )

    def test_merge_lists_deleting_entire_key_preserves_local_items(self):
        target = {
            "permissions": {
                "allow": ["command(subagent)", "command(local)"],
            }
        }
        previous = {"permissions": {"allow": ["command(subagent)"]}}
        sync(target, previous, {}, merge_lists=True)
        self.assertEqual(target, {"permissions": {"allow": ["command(local)"]}})

    def test_merge_lists_deleting_entire_key_prunes_when_no_local_items(self):
        target = {"permissions": {"allow": ["command(subagent)"]}}
        previous = {"permissions": {"allow": ["command(subagent)"]}}
        sync(target, previous, {}, merge_lists=True)
        self.assertEqual(target, {})

    def test_skipped_commits_across_machines(self):
        # Machine B last applied t0; dotfiles moved t0 -> t1 (+c) -> t2
        # (-b, -c, +d).
        target_b = {"allow": ["a", "b", "localB"]}
        previous_b = {"allow": ["a", "b"]}
        desired_t2 = {"allow": ["a", "d"]}
        sync(target_b, previous_b, desired_t2, merge_lists=True)
        self.assertEqual(target_b, {"allow": ["a", "localB", "d"]})

    def test_replace_lists_mode_respects_local_edit_on_delete(self):
        target = {"status_line": ["custom"]}
        sync(target, {"status_line": ["a", "b"]}, {}, merge_lists=False)
        self.assertEqual(target, {"status_line": ["custom"]})

        target2 = {"status_line": ["a", "b"]}
        sync(target2, {"status_line": ["a", "b"]}, {}, merge_lists=False)
        self.assertEqual(target2, {})

    def test_default_state_path_uses_xdg_state_home(self):
        old = os.environ.get("XDG_STATE_HOME")
        try:
            os.environ["XDG_STATE_HOME"] = "/tmp/custom-state"
            self.assertEqual(
                default_state_path(Path("/repo/llm/agy-settings.json")),
                Path("/tmp/custom-state/dotfiles/agy-settings.json"),
            )
        finally:
            if old is None:
                os.environ.pop("XDG_STATE_HOME", None)
            else:
                os.environ["XDG_STATE_HOME"] = old


class MergeJsonScriptTests(unittest.TestCase):
    def _run(self, source, target, state):
        return subprocess.run(
            [
                sys.executable,
                str(LLM_DIR / "merge-json-config.py"),
                "--state",
                str(state),
                str(source),
                str(target),
            ],
            check=True,
            capture_output=True,
            text=True,
        )

    def test_end_to_end_delete_and_preserve_local_edit(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = root / "agy-settings.json"
            target = root / "settings.json"
            state = root / "state" / "agy-settings.json"

            # Initial live config has local state and already matches one key.
            target.write_text(
                json.dumps(
                    {
                        "trustedWorkspaces": ["/Users/devin/repo"],
                        "model": "M1",
                        "permissions": {"allow": ["command(local)"]},
                    },
                    indent=2,
                )
                + "\n"
            )
            source.write_text(
                json.dumps(
                    {
                        "model": "M1",
                        "vimInsertFirst": True,
                        "permissions": {
                            "allow": [
                                "command(subagent)",
                                "unsandboxed(subagent)",
                            ]
                        },
                    },
                    indent=2,
                )
                + "\n"
            )

            self._run(source, target, state)
            self.assertTrue(state.exists())
            self.assertEqual(stat.S_IMODE(target.stat().st_mode), 0o600)

            # Simulate user changing model locally in the TUI.
            live = json.loads(target.read_text())
            live["model"] = "M2"
            target.write_text(json.dumps(live, indent=2) + "\n")

            # Remove model, vimInsertFirst, and unsandboxed(subagent).
            source.write_text(
                json.dumps(
                    {"permissions": {"allow": ["command(subagent)"]}},
                    indent=2,
                )
                + "\n"
            )
            self._run(source, target, state)

            final = json.loads(target.read_text())
            self.assertEqual(
                final,
                {
                    "trustedWorkspaces": ["/Users/devin/repo"],
                    "model": "M2",
                    "permissions": {
                        "allow": ["command(local)", "command(subagent)"]
                    },
                },
            )

    def test_writes_state_even_when_target_already_matches(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = root / "gemini-config.json"
            target = root / "config.json"
            state = root / "state.json"

            data = (
                json.dumps({"plugins": {"swarm": {"enabled": True}}}, indent=2)
                + "\n"
            )
            source.write_text(data)
            target.write_text(data)

            self._run(source, target, state)
            self.assertTrue(state.exists())
            self.assertEqual(json.loads(state.read_text()), json.loads(data))

    def test_replaces_symlink_target_with_regular_file(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = root / "gemini-config.json"
            target = root / "config.json"
            state = root / "state.json"

            source.write_text('{"a": 1}\n')
            target.symlink_to(source)

            self._run(source, target, state)
            self.assertFalse(target.is_symlink())
            self.assertEqual(json.loads(target.read_text()), {"a": 1})


class McpServersTests(unittest.TestCase):
    SHARED = {
        "mcpServers": {
            "everywhere": {"command": "a", "args": ["-x", "1", "-y", "1"]},
            "mac": {"command": "xcrun", "platforms": ["darwin"]},
        }
    }

    def _write_shared(self, root, data=None):
        path = root / "mcp-servers.json"
        path.write_text(json.dumps(self.SHARED if data is None else data))
        return path

    def test_platforms_filter_and_are_stripped(self):
        with TemporaryDirectory() as tmp:
            path = self._write_shared(Path(tmp))
            self.assertEqual(
                load_mcp_servers(path, platform="linux"),
                {"everywhere": self.SHARED["mcpServers"]["everywhere"]},
            )
            self.assertEqual(
                load_mcp_servers(path, platform="darwin")["mac"],
                {"command": "xcrun"},
            )

    def _install(self, source, target, state):
        subprocess.run(
            [
                sys.executable,
                str(LLM_DIR / "install-mcp-servers.py"),
                "--source",
                str(source),
                "--state",
                str(state),
                str(target),
            ],
            check=True,
            capture_output=True,
            text=True,
        )

    def test_json_targets_keep_order_local_servers_and_remove_deleted(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = self._write_shared(root)
            target = root / "claude.json"
            state = root / "state.json"
            target.write_text(json.dumps({
                "numStartups": 3,
                "mcpServers": {"local": {"command": "mine"}},
            }))

            self._install(source, target, state)
            servers = json.loads(target.read_text())["mcpServers"]
            self.assertEqual(
                servers["everywhere"]["args"], ["-x", "1", "-y", "1"]
            )
            self.assertEqual(servers["local"], {"command": "mine"})
            self.assertEqual(
                "mac" in servers, sys.platform == "darwin"
            )

            self._write_shared(root, {"mcpServers": {}})
            self._install(source, target, state)
            final = json.loads(target.read_text())
            self.assertEqual(final["numStartups"], 3)
            self.assertEqual(
                final["mcpServers"], {"local": {"command": "mine"}}
            )


class InstallCodexScriptTests(unittest.TestCase):
    def _run(self, source, target, state, mcp_servers=None):
        if mcp_servers is None:
            mcp_servers = Path(source).with_name("mcp-servers.json")
            if not mcp_servers.exists():
                mcp_servers.write_text("{}")
        return subprocess.run(
            [
                "uv",
                "run",
                "--offline",
                "--script",
                str(LLM_DIR / "install-codex-config.py"),
                "--source",
                str(source),
                "--mcp-servers",
                str(mcp_servers),
                "--state",
                str(state),
                str(target),
            ],
            check=True,
            capture_output=True,
            text=True,
        )

    def test_end_to_end_toml_deletions_and_local_preservation(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = root / "codex.toml"
            target = root / "config.toml"
            state = root / "state" / "codex.toml"

            target.write_text(
                '# Local comment\n'
                'notify = ["echo", "done"]\n\n'
                '[projects."/Users/devin/repo"]\n'
                'trust_level = "trusted"\n\n'
                '[mcp_servers.xcode]\n'
                'command = "xcrun"\n\n'
                '[tui]\n'
                'screen_reader_detection_done = true\n'
            )
            source.write_text(
                'model = "gpt-old"\n'
                'approvals_reviewer = "auto_review"\n\n'
                '[tui]\n'
                'vim_mode_default = true\n'
                'status_line_provider = '
                '{ server = "dotfiles-statusline", tool = "statusline" }\n'
                'status_line = ["a", "b"]\n\n'
                '[mcp_servers.dotfiles-statusline]\n'
                'command = "python3"\n'
                'args = ["-u", "codex-statusline.py"]\n'
            )

            self._run(source, target, state)
            self.assertTrue(state.exists())
            first = target.read_text()
            self.assertIn("# Local comment", first)
            self.assertIn(str(root / "codex-statusline.py"), first)

            # User switches model locally in the TUI.
            target.write_text(
                first.replace('model = "gpt-old"', 'model = "gpt-local"')
            )

            # Remove model, approvals_reviewer, [tui], and dotfiles-statusline.
            source.write_text('personality = "friendly"\n')
            self._run(source, target, state)

            final = target.read_text()
            self.assertIn("# Local comment", final)
            self.assertIn('notify = ["echo", "done"]', final)
            self.assertIn('trust_level = "trusted"', final)
            self.assertIn('[mcp_servers.xcode]', final)
            self.assertIn('screen_reader_detection_done = true', final)
            self.assertIn('model = "gpt-local"', final)
            self.assertIn('personality = "friendly"', final)
            self.assertNotIn("approvals_reviewer", final)
            self.assertNotIn("vim_mode_default", final)
            self.assertNotIn("status_line", final)
            self.assertNotIn("dotfiles-statusline", final)


    def test_shared_mcp_servers_are_converted(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = root / "codex.toml"
            source.write_text('model = "m"\n')
            (root / "mcp-servers.json").write_text(json.dumps({
                "mcpServers": {
                    "web": {
                        "type": "http",
                        "url": "https://example.invalid/mcp",
                        "headers": {"A": "b"},
                    },
                    "elsewhere": {"command": "x", "platforms": ["none"]},
                }
            }))
            target = root / "config.toml"
            self._run(source, target, root / "state.toml")
            text = target.read_text()
            self.assertIn("[mcp_servers.web]", text)
            self.assertIn('url = "https://example.invalid/mcp"', text)
            self.assertIn("[mcp_servers.web.http_headers]", text)
            self.assertNotIn("type", text)
            self.assertNotIn("elsewhere", text)


if __name__ == "__main__":
    unittest.main()
