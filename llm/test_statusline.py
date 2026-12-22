#!/usr/bin/env python3
"""Tests for the status line shared by Claude Code, agy, and Codex."""

import importlib.util
import os
from pathlib import Path
import sys
import unittest
from unittest import mock

LLM_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(LLM_DIR))

import statusline  # noqa: E402
from statusline import (  # noqa: E402
    Span, Status, from_agy, from_claude, infer_window, render_text,
)

spec = importlib.util.spec_from_file_location(
    "codex_statusline", LLM_DIR / "codex-statusline.py"
)
codex_statusline = importlib.util.module_from_spec(spec)
spec.loader.exec_module(codex_statusline)

# context_window is a real payload from Claude Code 2.1.355; the rest follows
# https://code.claude.com/docs/en/statusline
CLAUDE = {
    "model": {"display_name": "Opus 5.6"},
    "effort": {"level": "medium"},
    "workspace": {"current_dir": "/tmp"},
    "context_window": {
        "total_input_tokens": 71476,
        "total_output_tokens": 831,
        "context_window_size": 1000000,
        "used_percentage": 18,
        "remaining_percentage": 82,
    },
    "rate_limits": {
        "five_hour": {"used_percentage": 71.6},
        "seven_day": {"used_percentage": 93},
    },
}
# Not captured from agy: built from the fields that the adapter reads.
AGY = {
    "conversation_id": "abc-123",
    "model": {"display_name": "Gemini"},
    "cwd": "/tmp",
    "context_window": {
        "total_input_tokens": 45000,
        "context_window_size": 1048576,
        "used_percentage": 18.0001,
    },
    "quota": {
        "gemini-5h": {"remaining_fraction": 0.75},
        "gemini-weekly": {"remaining_fraction": 0.5, "disabled": True},
        "3p-5h": {"remaining_fraction": 0.1},
    },
}
# Shape from codex-rs/tui/src/chatwidget/statusline_state in Codex 0.177.4.
CODEX = {
    "app": {"cli_version": "0.177.4"},
    "thread": {
        "id": "abc-123",
        "model": {"display_name": "gpt", "reasoning_level": "high"},
        "workspace": {"cwd": "/tmp"},
        "usage": {"context": {
            "context_window_size": 258400,
            "used_tokens": 71000,
            "used_percentage": 24,
        }},
    },
    "account": {"rate_limits": [{
        "limit_id": "codex",
        "primary_limit": {"used_percent": 12.4, "window_minutes": 300},
        "secondary_limit": {"used_percent": 95},
    }]},
}


class InferWindowTests(unittest.TestCase):
    def test_rounded_percentages(self):
        for window in (100_000, 200_000, 400_000, 500_000, 1_000_000):
            maximum = max(window, 200_000)
            for used in (5.4, 5.6, 7.49, 9.51, 18.3, 33.4, 60.5, 91.7):
                with self.subTest(window=window, used=used):
                    tokens = round(window * used / 100)
                    self.assertEqual(
                        infer_window(tokens, round(used), maximum), window
                    )

    def test_precise_percentage_is_not_snapped(self):
        self.assertEqual(infer_window(14_000, 5.6, 1_000_000), 250_000)

    def test_unknown_before_first_response(self):
        self.assertEqual(infer_window(0, 0, 1_000_000), 0)
        self.assertEqual(infer_window(900, 0, 1_000_000), 0)


class RenderTextTests(unittest.TestCase):
    def setUp(self):
        # Keep widths independent of where the tests run.
        patch = mock.patch.object(
            statusline, "directory", lambda cwd: [Span(cwd)]
        )
        patch.start()
        self.addCleanup(patch.stop)

    def test_breaks_between_segments(self):
        status = Status(cwd="/tmp", five_hour_percent=5, model="model")
        self.assertEqual(
            render_text(status, 21), "/tmp | 5h 5% used\nmodel"
        )
        self.assertEqual(
            render_text(status, 25), "/tmp | 5h 5% used | model"
        )
        self.assertEqual(render_text(status, 1), "/tmp\n5h 5% used\nmodel")

    def test_session_id_placement(self):
        status = Status(cwd="/tmp", session_id="id")
        session = "\x1b[2mid\x1b[0m"
        self.assertEqual(render_text(status), f"/tmp | {session}")
        self.assertEqual(render_text(status, 10), f"/tmp    {session}")
        self.assertEqual(render_text(status, 8), f"/tmp  {session}")
        self.assertEqual(render_text(status, 7), f"/tmp\n{session}")

    def test_control_characters_are_dropped(self):
        self.assertEqual(render_text(Status(cwd="/a\x1b[31m\nb")), "/a[31mb")


class AdapterTests(unittest.TestCase):
    path = "\x1b[1m\x1b[34m/tmp\x1b[0m"

    def test_claude(self):
        with mock.patch.dict(os.environ, {"COLUMNS": "200"}):
            status, width = from_claude(CLAUDE)
        self.assertEqual(width, 196)
        self.assertEqual(
            render_text(status, width),
            f"71k/400k 18% | {self.path} | \x1b[33m5h 72% used\x1b[0m"
            " | \x1b[31m7d 93% used\x1b[0m | Opus 5.6 medium",
        )

    def test_claude_before_first_response(self):
        with mock.patch.dict(os.environ):
            os.environ.pop("COLUMNS", None)
            status, width = from_claude({
                "cwd": "/tmp",
                "context_window": {
                    "context_window_size": 1000000, "used_percentage": None,
                },
            })
        self.assertEqual(width, 0)
        self.assertEqual(render_text(status), f"0k 0% | {self.path} | ?")

    def test_agy(self):
        status, width = from_agy(AGY)
        self.assertEqual(width, 0)
        self.assertEqual(
            render_text(status),
            f"45k/250k 18% | {self.path} | 5h 25% used"
            " | \x1b[2mabc-123\x1b[0m",
        )

    def test_agy_third_party_quota(self):
        status, _ = from_agy({**AGY, "model": {"id": "claude-x"}})
        self.assertAlmostEqual(status.five_hour_percent, 90)

    def test_codex(self):
        def text(value, **props):
            return {"type": "text", "props": props, "children": [value]}

        self.assertEqual(codex_statusline.render(CODEX), {
            "type": "row",
            "props": {"gap": 1, "wrap": "wrap"},
            "children": [
                text("71k/258k 24%"), "|",
                text("/tmp", weight="bold", color="blue"), "|",
                text("5h 12% used"), "|",
                text("7d 95% used", color="red"), "|",
                text("gpt high"),
                {"type": "spacer"},
                text("abc-123", color="status-metadata"),
            ],
        })

    def test_codex_without_usage(self):
        children = codex_statusline.render({})["children"]
        self.assertEqual([child["children"] for child in children], [["Codex"]])


if __name__ == "__main__":
    unittest.main()
