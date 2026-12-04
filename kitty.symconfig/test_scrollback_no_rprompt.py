"""Run with Kitty's Python:

kitty +runpy 'import runpy; runpy.run_path(
    "kitty.symconfig/test_scrollback_no_rprompt.py", run_name="__main__")'
"""

import fcntl
import os
from pathlib import Path
import pty
import re
import runpy
import select
import struct
import subprocess
import termios
import time
import types
import unittest

from kittens.runner import import_kitten_main_module
import kitty.window as kitty_window
import kitty_tests.screen as ts

_ANSI_STRIP_RE = re.compile(
    r"\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b\[[0-9;:?]*[A-Za-z]"
)


def _plain(text: str) -> str:
    return _ANSI_STRIP_RE.sub("", text)


class ScrollbackNoRpromptTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.kitten_path = Path(__file__).resolve().with_name(
            "scrollback_no_rprompt.py"
        )
        cls.dotfiles_root = cls.kitten_path.parent.parent
        cls.keybinding_mod = import_kitten_main_module(
            str(cls.kitten_path.parent), cls.kitten_path.name
        )
        cls.strip_rprompt = staticmethod(
            cls.keybinding_mod["start"].__globals__["strip_rprompt"]
        )

    def test_both_kitty_loaders(self):
        handle_result = self.keybinding_mod["end"]
        self.assertTrue(getattr(handle_result, "no_ui", False))
        self.assertNotIn("__file__", self.keybinding_mod["start"].__globals__)

        cli_ns = runpy.run_path(str(self.kitten_path))
        self.assertTrue(getattr(cli_ns["handle_result"], "no_ui", False))

    def test_screen_history_and_pagerhist(self):
        bt = ts.TestScreen()
        s = bt.create_screen(
            cols=80,
            lines=3,
            scrollback=2,
            options={"scrollback_pager_history_size": 4096},
        )
        for i in range(6):
            chunk = (
                f"\x1b]133;A\x07\x1b[1;32m\u276f\x1b[m echo {i}"
                + " " * 20
                + "\x1b[58:2:1:2:3m\x1b[1;35mmain\x1b[0m "
                + "\x1b[1;34m~/.dotfiles\x1b[0m at \x1b[1;33m0:32\x1b[0m"
                + "\x1b[59m\r\n"
                + f"\x1b]133;C\x07out {i}   \r\n\x1b]133;D;0\x07"
            )
            ts.parse_bytes(s, chunk.encode())

        raw = kitty_window.as_text(
            s, as_ansi=True, add_history=True, add_wrap_markers=True
        )
        cleaned = self.strip_rprompt(raw)
        plain_lines = [
            line for line in _plain(cleaned).split("\r\n") if line != "\r"
        ]
        expected = []
        for i in range(6):
            expected.append(f"\u276f echo {i}")
            expected.append(f"out {i}   ")
        self.assertEqual(plain_lines, expected)

    def test_narrow_resize_wrapped_command_and_rprompt(self):
        bt = ts.TestScreen()
        s = bt.create_screen(cols=80, lines=10, scrollback=20)
        ts.parse_bytes(
            s,
            (
                "\x1b]133;A\x07\x1b[1;32m\u276f\x1b[m "
                "\x1b[32mecho\x1b[39m one two three four five"
                + " " * 15
                + "\x1b[58:2:1:2:3m\x1b[1;35mmain\x1b[0m "
                "\x1b[1;34m~/.dotfiles\x1b[0m at \x1b[1;33m0:32\x1b[0m"
                "\x1b[59m\r\n\x1b]133;C\x07\x1b]133;D;0\x07"
                "\x1b]133;A\x07\x1b[1;32m\u276f\x1b[m "
                + " " * 40
                + "\x1b[58:2:1:2:3m\x1b[1;34m~\x1b[0m at \x1b[1;33m0:32\x1b[0m"
                "\x1b[59m\r\n\x1b]133;C\x07\x1b]133;D;0\x07"
            ).encode(),
        )
        s.resize(10, 20)
        raw = kitty_window.as_text(
            s, as_ansi=True, add_history=True, add_wrap_markers=True
        )
        cleaned = self.strip_rprompt(raw)
        logical = [
            plain
            for line in cleaned.split("\r\n")
            if (plain := _plain(line)) and plain != "\r"
        ]
        # Wrapped command stays across its two soft-wrapped rows (\r),
        # while the wrapped padding spaces and wrapped RPROMPT are gone.
        self.assertEqual(
            logical,
            [
                "\u276f echo one two three\r four five",
                "\u276f",
            ],
        )

    def test_current_prompt_on_last_line_preserves_trailing_cr(self):
        bt = ts.TestScreen()
        s = bt.create_screen(cols=80, lines=3, scrollback=10)
        ts.parse_bytes(
            s,
            (
                "\x1b]133;A\x07\u276f echo 1"
                + " " * 30
                + "\x1b[58:2:1:2:3m~\x1b[59m\r\n"
                "\x1b]133;C\x071\r\n\x1b]133;D;0\x07"
                "\x1b]133;A\x07\u276f "
                + " " * 30
                + "\x1b[58:2:1:2:3m~\x1b[59m"
            ).encode(),
        )
        raw = kitty_window.as_text(
            s, as_ansi=True, add_history=True, add_wrap_markers=True
        )
        cleaned = self.strip_rprompt(raw)
        self.assertTrue(cleaned.endswith("\r"))
        self.assertEqual(
            _plain(cleaned).replace("\r\n", "\n").replace("\r", "\n"),
            "\u276f echo 1\n1\n\u276f\n",
        )

    def test_ignores_unrelated_lines_and_sgr_codes(self):
        sample = (
            "\x1b[mplain 58:2:1:2:3 literal\r\n"
            "\x1b[m\x1b[4;58:2:10:20:30mcolored underline\x1b[m\r\n"
            "\x1b[m\x1b[4;58:5:1mindexed underline\x1b[m\r\n"
            "\x1b[mtrailing spaces   \r\n"
            "\x1b[m\x1b[58:2:158:2:1mnot sentinel\x1b[m\r"
        )
        self.assertEqual(self.strip_rprompt(sample), sample)

    def test_handle_result_passes_stripped_data_to_boss(self):
        raw = (
            "\x1b[m\u276f ls   \x1b[58:2:1:2:3m~ at 0:32\x1b[59m\r\n"
            "\x1b[mfile.txt\r"
        )
        captured = {}

        class FakeWindow:
            screen = types.SimpleNamespace(
                scrolled_by=0,
                lines=25,
                cursor=types.SimpleNamespace(x=0, y=1),
            )

            def as_text(self, **kwargs):
                captured["as_text_kwargs"] = kwargs
                return raw

            def pipe_data(self, text, has_wrap_markers=False):
                captured["piped_text"] = text
                converted = text.replace("\r\n", "\n").replace("\r", "\n")
                return {
                    "text": converted,
                    "input_line_number": converted.count("\n") - 24,
                }

        class FakeBoss:
            window_id_map = {7: FakeWindow()}

            def display_scrollback(
                self, window, data, input_line_number=0, report_cursor=True
            ):
                captured["displayed"] = (
                    window,
                    data,
                    input_line_number,
                    report_cursor,
                )

        boss = FakeBoss()
        self.keybinding_mod["end"]([], "", 7, boss)
        self.assertEqual(
            captured["as_text_kwargs"],
            {"as_ansi": True, "add_history": True, "add_wrap_markers": True},
        )
        window, data, line_num, report_cursor = captured["displayed"]
        self.assertIs(window, boss.window_id_map[7])
        self.assertEqual(_plain(data), "\u276f ls\nfile.txt\n")
        # Clamped to >= 1 even when total lines < screen.lines
        self.assertEqual(line_num, 1)
        self.assertTrue(report_cursor)

    def test_real_zsh_prompt_integration(self):
        # Non-kitty TERM must not emit the sentinel in RPROMPT.
        non_kitty = subprocess.run(
            [
                "zsh",
                "-f",
                "-c",
                f'DOTFILES="{self.dotfiles_root}"; '
                'source "$DOTFILES/zsh/prompt.zsh"; '
                'print -rn -- "$RPROMPT"',
            ],
            env={**os.environ, "TERM": "xterm-256color"},
            capture_output=True,
            text=True,
            check=True,
        )
        self.assertNotIn("58:2:1:2:3", non_kitty.stdout)

        # Interactive zsh under TERM=xterm-kitty with kitty shell integration.
        bt = ts.TestScreen()
        s = bt.create_screen(cols=80, lines=10, scrollback=20)
        master, slave = pty.openpty()
        fcntl.ioctl(
            slave, termios.TIOCSWINSZ, struct.pack("HHHH", 10, 80, 0, 0)
        )
        env = {
            **os.environ,
            "TERM": "xterm-kitty",
            "DOTFILES": str(self.dotfiles_root),
            "KITTY_SHELL_INTEGRATION": "enabled",
        }
        proc = subprocess.Popen(
            ["zsh", "-f", "-i"],
            stdin=slave,
            stdout=slave,
            stderr=slave,
            env=env,
            close_fds=True,
        )
        os.close(slave)

        def read_for(secs: float) -> bytes:
            end = time.time() + secs
            buf = b""
            while time.time() < end:
                r, _, _ = select.select([master], [], [], 0.05)
                if r:
                    try:
                        chunk = os.read(master, 4096)
                        if not chunk:
                            break
                        buf += chunk
                    except OSError:
                        break
            return buf

        try:
            ts.parse_bytes(s, read_for(0.3))
            cmds = [
                "source /Applications/kitty.app/Contents/Resources/kitty/"
                "shell-integration/zsh/kitty-integration\n",
                f'source "{self.dotfiles_root}/zsh/prompt.zsh"\n',
                "echo hello_scrollback_test\n",
                "exit\n",
            ]
            for cmd in cmds:
                os.write(master, cmd.encode())
                ts.parse_bytes(s, read_for(0.4))
            ts.parse_bytes(s, read_for(0.2))
        finally:
            os.close(master)
            proc.wait(timeout=5)

        raw = kitty_window.as_text(
            s, as_ansi=True, add_history=True, add_wrap_markers=True
        )
        self.assertIn("58:2:1:2:3", raw)
        cleaned = self.strip_rprompt(raw)
        self.assertNotIn("58:2:1:2:3", cleaned)
        plain_lines = [
            line.strip()
            for line in _plain(cleaned).replace("\r\n", "\n").splitlines()
            if line.strip()
        ]
        self.assertIn("hello_scrollback_test", plain_lines)
        echo_prompt_lines = [
            line for line in plain_lines if "echo hello_scrollback_test" in line
        ]
        self.assertEqual(len(echo_prompt_lines), 1)
        self.assertTrue(
            echo_prompt_lines[0].endswith("echo hello_scrollback_test"),
            f"Expected RPROMPT stripped from: {echo_prompt_lines[0]!r}",
        )


if __name__ == "__main__":
    unittest.main(argv=[__file__])
