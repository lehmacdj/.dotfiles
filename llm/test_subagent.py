#!/usr/bin/env python3
"""Unit and integration tests for bin/subagent using a fake ACP adapter."""

from __future__ import annotations

import argparse
import ast
import contextlib
import fcntl
import importlib.machinery
import importlib.util
import io
import json
import os
from pathlib import Path
import re
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

REPO_ROOT = Path(__file__).resolve().parent.parent
SUBAGENT_BIN = REPO_ROOT / "bin" / "subagent"


def load_subagent_module():
    """Import bin/subagent, for what cannot be tested through the CLI."""
    loader = importlib.machinery.SourceFileLoader(
        "subagent_cli", str(SUBAGENT_BIN)
    )
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    sys.modules[loader.name] = module  # dataclasses look it up
    # Keep __pycache__ out of bin/, which is on PATH.
    with mock.patch.object(sys, "dont_write_bytecode", True):
        loader.exec_module(module)
    return module


subagent = load_subagent_module()


FAKE_ACP_SCRIPT = r'''#!/usr/bin/env python3
"""Configurable fake ACP stdio server for testing bin/subagent."""
import json
import os
import select
import signal
import sys
import time

PROVIDER = os.environ.get("FAKE_PROVIDER", "claude")
TRACE_FILE = os.environ.get("FAKE_TRACE_FILE")
STEERING_SUPPORTED = os.environ.get("FAKE_STEERING", "1") == "1"
STEERING_OUTCOME = os.environ.get("FAKE_STEER_OUTCOME", "injected")
FORCE_MODE = os.environ.get("FAKE_FORCE_MODE")
CONFIG_ONLY_MODES = os.environ.get("FAKE_CONFIG_ONLY_MODES", "0") == "1"
CONFLICT_MODE = os.environ.get("FAKE_CONFLICT_MODE")
REPLAY_ON_LOAD = os.environ.get("FAKE_REPLAY_ON_LOAD", "0") == "1"

CATALOGS = {
    "claude": {
        "default_model": "opus",
        "models": [
            {"value": "default", "name": "Default (recommended)", "description": "Opus 5.5"},
            {"value": "opus", "name": "Opus 5.5"},
            {"value": "sonnet", "name": "Sonnet 5.5"},
            {"value": "haiku", "name": "Haiku 5.5"},
        ],
        "effort_id": "effort",
        "default_effort": "medium",
        "modes": ["default", "acceptEdits", "plan", "auto"],
        "default_mode": "auto",
    },
    "codex": {
        "default_model": "gpt-6.2-astra",
        "models": [
            {"value": "gpt-6.2-sol", "name": "6.2 Sol"},
            {"value": "gpt-6.2-astra", "name": "6.2 Astra"},
            {"value": "gpt-6-astra", "name": "6 Astra"},
        ],
        "effort_id": "reasoning_effort",
        "default_effort": "high",
        "modes": ["read-only", "workspace-write", "agent", "agent-full-access"],
        "default_mode": "agent",
    },
    "agy": {
        "default_model": "gemini-4-neon",
        "models": [
            {"value": "gemini-4-neon", "name": "Gemini 4 Neon"},
            {"value": "gemini-4-carbon", "name": "Gemini 4 Carbon"},
            {"value": "gemini-pro-orchestrator-neon", "name": "Orchestrator (Neon)"},
            {"value": "claude-opus-5-5", "name": "Claude Opus 5.5"},
        ],
        "effort_id": "thought_level",
        "default_effort": "high",
        "modes": ["default", "accept-edits", "auto", "plan"],
        "default_mode": "default",
    },
}

cfg = CATALOGS[PROVIDER]
current_model = cfg["default_model"]
current_effort = cfg["default_effort"]
current_mode = FORCE_MODE or cfg["default_mode"]
session_id = f"native-{PROVIDER}-{os.getpid()}"
steered_messages = []
pid_val = os.getpid()


def trace(event):
    if not TRACE_FILE:
        return
    with open(TRACE_FILE, "a", encoding="utf-8") as fh:
        fh.write(json.dumps({"pid": pid_val, "provider": PROVIDER, **event}) + "\n")


def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()


def session_state_body():
    body = {
        "sessionId": session_id,
        "configOptions": [
            {
                "id": "model",
                "name": "Model",
                "category": "model",
                "type": "select",
                "currentValue": current_model,
                "options": cfg["models"],
            },
            {
                "id": cfg["effort_id"],
                "name": "Effort",
                "category": "thought_level",
                "type": "select",
                "currentValue": current_effort,
                "options": [
                    {"value": "low", "name": "Low"},
                    {"value": "medium", "name": "Medium"},
                    {"value": "high", "name": "High"},
                ],
            },
            {
                "id": "mode",
                "name": "Mode",
                "category": "mode",
                "type": "select",
                "currentValue": current_mode,
                "options": [{"value": m, "name": m} for m in cfg["modes"]],
            },
        ],
    }
    if not CONFIG_ONLY_MODES:
        body["modes"] = {
            "currentModeId": CONFLICT_MODE or current_mode,
            "availableModes": [{"id": m, "name": m} for m in cfg["modes"]],
        }
    return body


def read_nonblocking(timeout_sec):
    ready, _, _ = select.select([sys.stdin], [], [], timeout_sec)
    if not ready:
        return None
    line = sys.stdin.readline()
    if not line:
        sys.exit(0)
    return json.loads(line)


def wait_for_permission(req_id_num, kind, name, title, raw_input):
    send({
        "jsonrpc": "2.0",
        "id": req_id_num,
        "method": "session/request_permission",
        "params": {
            "sessionId": session_id,
            "toolCall": {
                "toolCallId": f"tc-{req_id_num}",
                "kind": kind,
                "name": name,
                "title": title,
                "rawInput": raw_input,
            },
            "options": [
                {"kind": "allow_once", "optionId": "opt-allow"},
                {"kind": "reject_once", "optionId": "opt-reject"},
            ],
        },
    })
    while True:
        msg = read_nonblocking(10.0)
        if msg is None:
            return "cancelled", False
        if msg.get("method") == "session/cancel":
            return "cancelled", True
        if msg.get("id") == req_id_num and "result" in msg:
            outcome = (msg["result"] or {}).get("outcome") or {}
            if outcome.get("outcome") == "cancelled":
                return "cancelled", True
            if outcome.get("outcome") == "selected" and outcome.get("optionId") == "opt-allow":
                return "allowed", False
            return "denied", False


def run_prompt(req_id, prompt_text):
    global steered_messages
    steered_messages = []
    trace({"method": "session/prompt", "prompt": prompt_text, "mode": current_mode, "model": current_model})

    if "LEAK_CHILD" in prompt_text:
        import subprocess as _sp
        # Spawn a descendant inheriting stdout, then exit the leader immediately.
        _sp.Popen(
            [sys.executable, "-c", "import time; time.sleep(30)"],
            stdin=_sp.DEVNULL,
            stderr=_sp.DEVNULL,
        )
        sys.exit(2)

    if "HANG" in prompt_text:
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        time.sleep(60)

    if "PARTIAL_FAIL" in prompt_text:
        send({
            "jsonrpc": "2.0",
            "method": "session/update",
            "params": {
                "sessionId": session_id,
                "update": {
                    "sessionUpdate": "agent_message_chunk",
                    "content": {"type": "text", "text": "half an answer"},
                },
            },
        })
        sys.exit(2)

    if "PERM_OVERLAP" in prompt_text:
        for rid, fname in ((9101, "a.py"), (9102, "b.py")):
            send({
                "jsonrpc": "2.0",
                "id": rid,
                "method": "session/request_permission",
                "params": {
                    "sessionId": session_id,
                    "toolCall": {
                        "toolCallId": f"tc-{rid}",
                        "kind": "edit",
                        "name": "Edit",
                        "title": f"Edit {fname}",
                        "rawInput": {"file_path": fname},
                    },
                    "options": [
                        {"kind": "allow_once", "optionId": "opt-allow"},
                        {"kind": "reject_once", "optionId": "opt-reject"},
                    ],
                },
            })
        got = {}
        while len(got) < 2:
            msg = read_nonblocking(10.0)
            if msg is None:
                break
            if msg.get("id") in (9101, 9102) and "result" in msg:
                outcome = (msg["result"] or {}).get("outcome") or {}
                got[msg["id"]] = (
                    "allowed"
                    if outcome.get("optionId") == "opt-allow"
                    else "denied"
                )
        send({
            "jsonrpc": "2.0",
            "method": "session/update",
            "params": {
                "sessionId": session_id,
                "update": {
                    "sessionUpdate": "agent_message_chunk",
                    "content": {
                        "type": "text",
                        "text": f"overlap a={got.get(9101)} b={got.get(9102)}",
                    },
                },
            },
        })
        send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "end_turn"}})
        return

    if "PERM_EDIT" in prompt_text:
        verdict, cancelled = wait_for_permission(
            9001, "edit", "Edit", "Edit foo.py", {"file_path": "foo.py"}
        )
        if cancelled:
            send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "cancelled"}})
            return
        send({
            "jsonrpc": "2.0",
            "method": "session/update",
            "params": {
                "sessionId": session_id,
                "update": {
                    "sessionUpdate": "agent_message_chunk",
                    "content": {"type": "text", "text": f"edit verdict={verdict}"},
                },
            },
        })
        send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "end_turn"}})
        return

    if "PERM_READ" in prompt_text:
        verdict, cancelled = wait_for_permission(
            9002, "read", "Read", "Read /etc/hosts", {"file_path": "/etc/hosts"}
        )
        if cancelled:
            send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "cancelled"}})
            return
        send({
            "jsonrpc": "2.0",
            "method": "session/update",
            "params": {
                "sessionId": session_id,
                "update": {
                    "sessionUpdate": "agent_message_chunk",
                    "content": {"type": "text", "text": f"read verdict={verdict}"},
                },
            },
        })
        send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "end_turn"}})
        return

    if "SLOW:" in prompt_text:
        delay = float(prompt_text.split("SLOW:", 1)[1].split()[0])
        send({
            "jsonrpc": "2.0",
            "method": "session/update",
            "params": {
                "sessionId": session_id,
                "update": {
                    "sessionUpdate": "tool_call",
                    "toolCallId": "tc-1",
                    "name": "Bash",
                    "title": "Run pytest",
                    "status": "in_progress",
                    "rawInput": {"command": "pytest -q"},
                },
            },
        })
        send({
            "jsonrpc": "2.0",
            "method": "session/update",
            "params": {
                "sessionId": session_id,
                "update": {
                    "sessionUpdate": "agent_message_chunk",
                    "content": {"type": "text", "text": "working..."},
                },
            },
        })
        active_req_id = req_id
        end = time.monotonic() + delay
        while time.monotonic() < end:
            msg = read_nonblocking(min(0.05, max(0.0, end - time.monotonic())))
            if msg is None:
                continue
            if msg.get("method") == "session/cancel":
                trace({"method": "session/cancel"})
                send({"jsonrpc": "2.0", "id": active_req_id, "result": {"stopReason": "cancelled"}})
                return
            if msg.get("method") == "_session/steering":
                s_blocks = (msg.get("params") or {}).get("prompt") or []
                s_text = " ".join(b.get("text", "") for b in s_blocks if isinstance(b, dict))
                steered_messages.append(s_text)
                trace({"method": "_session/steering", "text": s_text})
                send({"jsonrpc": "2.0", "id": msg["id"], "result": {"outcome": STEERING_OUTCOME}})
            elif msg.get("method") == "session/prompt" and PROVIDER == "agy":
                # Replicate agy acp prompt-handoff steering: resolve old id immediately,
                # continue the running turn under the new request id.
                s_blocks = (msg.get("params") or {}).get("prompt") or []
                s_text = " ".join(b.get("text", "") for b in s_blocks if isinstance(b, dict))
                steered_messages.append(s_text)
                trace({"method": "session/prompt(steer)", "text": s_text})
                send({"jsonrpc": "2.0", "id": active_req_id, "result": {"stopReason": "end_turn"}})
                active_req_id = msg["id"]
        send({
            "jsonrpc": "2.0",
            "method": "session/update",
            "params": {
                "sessionId": session_id,
                "update": {
                    "sessionUpdate": "tool_call_update",
                    "toolCallId": "tc-1",
                    "status": "completed",
                },
            },
        })
        suffix = f" steered={steered_messages}" if steered_messages else ""
        send({
            "jsonrpc": "2.0",
            "method": "session/update",
            "params": {
                "sessionId": session_id,
                "update": {
                    "sessionUpdate": "agent_message_chunk",
                    "content": {
                        "type": "text",
                        "text": f"done:{prompt_text} model={current_model} mode={current_mode}{suffix}",
                    },
                },
            },
        })
        send({"jsonrpc": "2.0", "id": active_req_id, "result": {"stopReason": "end_turn"}})
        return

    if "EDIT_FILE" in prompt_text:
        send({
            "jsonrpc": "2.0",
            "method": "session/update",
            "params": {
                "sessionId": session_id,
                "update": {
                    "sessionUpdate": "tool_call",
                    "toolCallId": "tc-edit-1",
                    "kind": "edit",
                    "name": "Edit",
                    "title": "Edit src/app.py",
                    "status": "in_progress",
                    "rawInput": {"file_path": "src/app.py", "old_string": "a", "new_string": "b"},
                    "locations": [{"path": "src/app.py"}],
                },
            },
        })
        send({
            "jsonrpc": "2.0",
            "method": "session/update",
            "params": {
                "sessionId": session_id,
                "update": {
                    "sessionUpdate": "tool_call_update",
                    "toolCallId": "tc-edit-1",
                    "status": "completed",
                },
            },
        })
        send({
            "jsonrpc": "2.0",
            "method": "session/update",
            "params": {
                "sessionId": session_id,
                "update": {
                    "sessionUpdate": "usage_update",
                    "used": 12345,
                    "size": 1000000,
                    "cost": {"amount": 0.0125, "currency": "USD"},
                },
            },
        })
        send({
            "jsonrpc": "2.0",
            "method": "session/update",
            "params": {
                "sessionId": session_id,
                "update": {
                    "sessionUpdate": "agent_message_chunk",
                    "content": {"type": "text", "text": "edited src/app.py"},
                },
            },
        })
        send({
            "jsonrpc": "2.0",
            "id": req_id,
            "result": {
                "stopReason": "end_turn",
                "usage": {
                    "inputTokens": 10000,
                    "outputTokens": 2345,
                    "cachedReadTokens": 500,
                    "totalTokens": 12345,
                },
            },
        })
        return

    send({
        "jsonrpc": "2.0",
        "method": "session/update",
        "params": {
            "sessionId": session_id,
            "update": {
                "sessionUpdate": "agent_message_chunk",
                "content": {
                    "type": "text",
                    "text": f"reply:{prompt_text} pid={pid_val} model={current_model} mode={current_mode}",
                },
            },
        },
    })
    send({
        "jsonrpc": "2.0",
        "id": req_id,
        "result": {
            "stopReason": "end_turn",
            "usage": {"inputTokens": 100, "outputTokens": 20, "totalTokens": 120},
        },
    })


for raw in sys.stdin:
    raw = raw.strip()
    if not raw:
        continue
    msg = json.loads(raw)
    method = msg.get("method")
    req_id = msg.get("id")
    params = msg.get("params") or {}

    if method == "initialize":
        meta = {"steering": {"supported": STEERING_SUPPORTED}} if STEERING_SUPPORTED else {}
        send({
            "jsonrpc": "2.0",
            "id": req_id,
            "result": {
                "protocolVersion": 1,
                "agentInfo": {"name": f"fake-{PROVIDER}-acp", "version": "1.2.3"},
                "agentCapabilities": {
                    "promptCapabilities": {"image": True},
                    "mcpCapabilities": {"http": True},
                },
                "_meta": meta,
            },
        })
    elif method == "session/new":
        trace({"method": "session/new", "_meta": params.get("_meta")})
        send({"jsonrpc": "2.0", "id": req_id, "result": session_state_body()})
    elif method == "session/resume":
        if REPLAY_ON_LOAD:
            send({"jsonrpc": "2.0", "id": req_id, "error": {"code": -32601, "message": "use session/load"}})
        else:
            session_id = str(params.get("sessionId") or session_id)
            trace({"method": method, "sessionId": session_id, "_meta": params.get("_meta")})
            send({"jsonrpc": "2.0", "id": req_id, "result": session_state_body()})
    elif method == "session/load":
        session_id = str(params.get("sessionId") or session_id)
        trace({"method": method, "sessionId": session_id, "_meta": params.get("_meta")})
        if REPLAY_ON_LOAD:
            send({
                "jsonrpc": "2.0",
                "method": "session/update",
                "params": {
                    "sessionId": session_id,
                    "update": {
                        "sessionUpdate": "agent_message_chunk",
                        "content": {"type": "text", "text": "STALE_REPLAY_TEXT"},
                    },
                },
            })
        send({"jsonrpc": "2.0", "id": req_id, "result": session_state_body()})
    elif method == "session/set_mode":
        mode_id = str(params.get("modeId") or "")
        current_mode = mode_id
        trace({"method": "session/set_mode", "modeId": mode_id, "effective": current_mode})
        send({"jsonrpc": "2.0", "id": req_id, "result": {}})
    elif method == "session/set_config_option":
        cid = params.get("configId")
        val = str(params.get("value") or "")
        if cid == "model":
            current_model = val
        elif cid == cfg["effort_id"]:
            current_effort = val
        elif cid == "mode":
            current_mode = val
        trace({"method": "session/set_config_option", "configId": cid, "value": val, "effective_mode": current_mode})
        send({"jsonrpc": "2.0", "id": req_id, "result": session_state_body()})
    elif method == "session/prompt":
        blocks = params.get("prompt") or []
        prompt_text = " ".join(b.get("text", "") for b in blocks if isinstance(b, dict))
        run_prompt(req_id, prompt_text)
    elif method == "_session/steering":
        send({"jsonrpc": "2.0", "id": req_id, "result": {"outcome": "promptRequired", "reason": "noRunningTurn"}})
'''


class SubagentTestBase(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="sa-")
        self.root = Path(self._tmp.name)
        self.state_dir = self.root / "state"
        self.data_dir = self.root / "data"
        self.work_dir = self.root / "work"
        self.bin_dir = self.root / "bin"
        self.trace_file = self.root / "trace.jsonl"
        for d in (self.state_dir, self.data_dir, self.work_dir, self.bin_dir):
            d.mkdir(parents=True, exist_ok=True)

        self.fake_acp = self.bin_dir / "fake_acp.py"
        self.fake_acp.write_text(FAKE_ACP_SCRIPT, encoding="utf-8")
        self.fake_acp.chmod(0o755)

        self.wrappers: dict[str, Path] = {}
        for provider, steering in (("claude", "1"), ("codex", "1"), ("agy", "0")):
            wrapper = self.bin_dir / f"acp-{provider}"
            wrapper.write_text(
                f"#!/bin/sh\n"
                f"export FAKE_PROVIDER={provider}\n"
                f"export FAKE_STEERING={steering}\n"
                f"export FAKE_TRACE_FILE={self.trace_file}\n"
                f'exec "{sys.executable}" "{self.fake_acp}" "$@"\n',
                encoding="utf-8",
            )
            wrapper.chmod(0o755)
            self.wrappers[provider] = wrapper

    def tearDown(self) -> None:
        try:
            self.run_cli(["stop", "--all", "--force"], check=False)
        except Exception:
            pass
        self._tmp.cleanup()

    def base_env(self, extra: dict[str, str] | None = None) -> dict[str, str]:
        env = os.environ.copy()
        env["SUBAGENT_STATE_DIR"] = str(self.state_dir)
        env["SUBAGENT_DATA_DIR"] = str(self.data_dir)
        env["SUBAGENT_ACP_BIN_CLAUDE"] = str(self.wrappers["claude"])
        env["SUBAGENT_ACP_BIN_CODEX"] = str(self.wrappers["codex"])
        env["SUBAGENT_ACP_BIN_AGY"] = str(self.wrappers["agy"])
        env["SUBAGENT_IDLE_TIMEOUT"] = "60"
        if extra:
            env.update(extra)
        return env

    def run_cli(
        self,
        args: list[str],
        *,
        stdin_text: str | None = None,
        extra_env: dict[str, str] | None = None,
        check: bool = False,
        timeout: float = 30.0,
    ) -> subprocess.CompletedProcess[str]:
        proc = subprocess.run(
            [sys.executable, str(SUBAGENT_BIN), *args],
            cwd=str(self.work_dir),
            env=self.base_env(extra_env),
            input=stdin_text,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            timeout=timeout,
        )
        if check and proc.returncode != 0:
            self.fail(
                f"subagent {args} failed rc={proc.returncode}\n"
                f"stdout:\n{proc.stdout}\nstderr:\n{proc.stderr}"
            )
        return proc

    def wait_until(self, condition, timeout: float = 5.0) -> None:
        deadline = time.monotonic() + timeout
        while not condition():
            if time.monotonic() >= deadline:
                self.fail("condition not met in time")
            time.sleep(0.05)

    def statuses(self) -> dict[str, str]:
        listed = self.run_cli(["list", "--json"], check=True)
        return {r["name"]: r["status"] for r in json.loads(listed.stdout)}

    def read_traces(self) -> list[dict]:
        if not self.trace_file.exists():
            return []
        return [
            json.loads(line)
            for line in self.trace_file.read_text(encoding="utf-8").splitlines()
            if line.strip()
        ]


class CoreAndFeedbackTests(SubagentTestBase):
    def test_model_in_header_and_json_and_warm_send(self) -> None:
        res = self.run_cli(
            ["spawn", "-w", "agy", "--name", "n1", "hello"], check=True
        )
        header = res.stdout.splitlines()[0]
        self.assertIn("provider=agy", header)
        self.assertIn("model=gemini-4-neon", header)
        self.assertIn("turn=1", header)
        self.assertIn("reply:hello", res.stdout)

        res2 = self.run_cli(
            ["send", "--wait", "n1", "--json", "followup"], check=True
        )
        data = json.loads(res2.stdout)
        self.assertEqual(data["provider"], "agy")
        self.assertEqual(data["model"], "gemini-4-neon")
        self.assertEqual(data["model_name"], "Gemini 4 Neon")
        self.assertEqual(data["effort"], "high")
        self.assertEqual(data["turn"], 2)
        self.assertTrue(data["ok"])
        self.assertEqual(data["usage"]["total_tokens"], 120)

        # Same warm ACP child PID handled both turns.
        prompts = [t for t in self.read_traces() if t.get("method") == "session/prompt"]
        self.assertEqual(len(prompts), 2)
        self.assertEqual(prompts[0]["pid"], prompts[1]["pid"])

    def test_prompt_from_dash_f_stdin_and_conflict(self) -> None:
        res = self.run_cli(
            ["spawn", "-w", "claude", "-f", "-"],
            stdin_text="from stdin",
            check=True,
        )
        self.assertIn("reply:from stdin", res.stdout)

        bad = self.run_cli(
            ["spawn", "claude", "inline", "-f", "-"], stdin_text="stdin"
        )
        self.assertNotEqual(bad.returncode, 0)
        self.assertIn("not both", bad.stderr)

    def test_providers_capabilities_and_model_aliases(self) -> None:
        res = self.run_cli(["providers", "--json"], check=True)
        catalog = json.loads(res.stdout)
        self.assertEqual(catalog["agy"]["default_model"], "gemini-4-neon")
        self.assertEqual(catalog["codex"]["default_model"], "gpt-6.2-astra")
        self.assertEqual(catalog["claude"]["default_model"], "opus")
        self.assertTrue(catalog["claude"]["steering"])
        self.assertTrue(catalog["codex"]["steering"])
        self.assertTrue(catalog["agy"]["steering"])

        # Ground-truth capabilities exposed in providers --json.
        claude_caps = catalog["claude"]["capabilities"]
        self.assertEqual(claude_caps["default_mode"], "auto")
        self.assertEqual(claude_caps["agent_info"]["name"], "fake-claude-acp")
        self.assertEqual(claude_caps["mcp_capabilities"], {"http": True})
        self.assertEqual(claude_caps["prompt_capabilities"], {"image": True})
        self.assertIsInstance(claude_caps["configured_mcp_servers"], list)
        if sys.platform == "darwin":
            self.assertIn("accessibility", claude_caps["host_tcc"])
            self.assertIn("screen_recording", claude_caps["host_tcc"])

        # Text output is clean and readable.
        txt = self.run_cli(["providers"], check=True)
        self.assertIn("gemini-4-neon", txt.stdout)
        self.assertIn("gpt-6.2-astra", txt.stdout)
        if sys.platform == "darwin":
            self.assertIn("host_tcc:", txt.stdout)

        # Alias resolution: neon -> agy/gemini-4-neon, opus -> claude/opus, sol -> codex/gpt-6.2-sol
        r_neon = self.run_cli(
            ["spawn", "-w", "neon", "--json", "hi neon"], check=True
        )
        d_neon = json.loads(r_neon.stdout)
        self.assertEqual(d_neon["provider"], "agy")
        self.assertEqual(d_neon["model"], "gemini-4-neon")

        r_opus = self.run_cli(
            ["spawn", "-w", "opus", "--json", "hi opus"], check=True
        )
        d_opus = json.loads(r_opus.stdout)
        self.assertEqual(d_opus["provider"], "claude")
        self.assertEqual(d_opus["model"], "opus")

        r_sol = self.run_cli(
            ["spawn", "-w", "sol", "--json", "hi sol"], check=True
        )
        d_sol = json.loads(r_sol.stdout)
        self.assertEqual(d_sol["provider"], "codex")
        self.assertEqual(d_sol["model"], "gpt-6.2-sol")

        # Short --model override within a provider also resolves.
        r_carbon = self.run_cli(
            ["spawn", "-w", "agy", "--model", "carbon", "--json", "hi carbon"],
            check=True,
        )
        self.assertEqual(json.loads(r_carbon.stdout)["model"], "gemini-4-carbon")

        # Combining alias and --model fails.
        bad = self.run_cli(["spawn", "neon", "--model", "x", "hi"])
        self.assertNotEqual(bad.returncode, 0)

        # Unknown target suggests subagent providers.
        unk = self.run_cli(["spawn", "nonexistent-model-xyz", "hi"])
        self.assertNotEqual(unk.returncode, 0)
        self.assertIn("subagent providers", unk.stderr)

    def test_codex_mode_verification_edge_cases(self) -> None:
        r_full = self.run_cli(
            ["spawn", "-w", "codex", "hi"],
            extra_env={"FAKE_FORCE_MODE": "agent-full-access"},
        )
        self.assertNotEqual(r_full.returncode, 0)
        self.assertIn("full access", r_full.stderr)
        # Failed turn-1 spawn before session creation cleans up session state.
        ls_after = self.run_cli(["list", "--json"], check=True)
        self.assertEqual(json.loads(ls_after.stdout), [])

        # Config-only mode response (no legacy modes block) works cleanly.
        r_cfg = self.run_cli(
            ["spawn", "-w", "codex", "--json", "cfg only"],
            extra_env={"FAKE_CONFIG_ONLY_MODES": "1"},
            check=True,
        )
        self.assertEqual(json.loads(r_cfg.stdout)["mode"], "agent")

        # Conflicting modes vs configOptions is rejected before sending prompt.
        r_conf = self.run_cli(
            ["spawn", "-w", "codex", "conflict"],
            extra_env={"FAKE_CONFLICT_MODE": "agent-full-access"},
        )
        self.assertNotEqual(r_conf.returncode, 0)
        self.assertIn("conflicting modes", r_conf.stderr)


class AsyncAndControlTests(SubagentTestBase):
    def test_async_default_parallel_wait_any_and_all_and_non_destructive_timeout(
        self,
    ) -> None:
        # spawn is async by default (no --async flag needed).
        s1 = self.run_cli(
            ["spawn", "claude", "--name", "fast", "--json", "SLOW:0.35"],
            check=True,
        )
        s2 = self.run_cli(
            ["spawn", "codex", "--name", "slow", "--json", "SLOW:1.2"],
            check=True,
        )
        self.assertEqual(json.loads(s1.stdout)["status"], "running")
        self.assertEqual(json.loads(s2.stdout)["status"], "running")

        # --timeout without --wait is rejected cleanly.
        bad_to = self.run_cli(
            ["spawn", "claude", "--timeout", "5", "hello"]
        )
        self.assertNotEqual(bad_to.returncode, 0)
        self.assertIn("--timeout requires --wait", bad_to.stderr)

        # wait --timeout 0.1 on slow exits 124 and does NOT kill slow.
        wt = self.run_cli(["wait", "slow", "--timeout", "0.1", "--json"])
        self.assertEqual(wt.returncode, 124)
        wt_data = json.loads(wt.stdout)
        self.assertTrue(wt_data["timed_out"])
        self.assertEqual(len(wt_data["pending"]), 1)

        # wait --any returns fast first.
        w_any = self.run_cli(["wait", "--any", "fast", "slow", "--json"], check=True)
        any_data = json.loads(w_any.stdout)
        self.assertEqual(any_data["provider"], "claude")
        self.assertTrue(any_data["ok"])
        self.assertIn("done:SLOW:0.35", any_data["response"])

        # Now wait for both: fast returns immediately from saved state, slow finishes.
        w_all = self.run_cli(["wait", "fast", "slow", "--json"], check=True)
        all_data = json.loads(w_all.stdout)
        self.assertTrue(all_data["ok"])
        self.assertEqual(len(all_data["results"]), 2)
        self.assertIn("done:SLOW:1.2", all_data["results"][1]["response"])

        # spawn --wait --timeout exits 124 and leaves the worker running!
        sp_to = self.run_cli(
            [
                "spawn",
                "--wait",
                "--timeout",
                "0.15",
                "claude",
                "--name",
                "sp-to",
                "--json",
                "SLOW:0.7",
            ]
        )
        self.assertEqual(sp_to.returncode, 124)
        sp_to_data = json.loads(sp_to.stdout)
        self.assertTrue(sp_to_data["timed_out"])
        self.assertTrue(sp_to_data["id"].startswith("claude-"))

        # Worker is still alive and finishes cleanly when waited on.
        w_sp = self.run_cli(["wait", "sp-to", "--json"], check=True)
        self.assertTrue(json.loads(w_sp.stdout)["ok"])
        self.assertIn("done:SLOW:0.7", json.loads(w_sp.stdout)["response"])

    def test_live_activity_show_and_list_mid_turn(self) -> None:
        self.run_cli(
            ["spawn", "claude", "--name", "obs", "SLOW:1.2"],
            check=True,
        )
        # Poll briefly until tool_call activity appears.
        found_tool = False
        for _ in range(30):
            sh = self.run_cli(["show", "obs", "--activity", "--json"], check=True)
            data = json.loads(sh.stdout)
            if data.get("status") == "busy" and any(
                ev.get("kind") == "tool" for ev in data.get("activity") or []
            ):
                found_tool = True
                self.assertIn("working...", data.get("response", ""))
                self.assertTrue(data.get("last_activity"))
                self.assertIsInstance(data.get("capabilities"), dict)
                break
            time.sleep(0.05)
        self.assertTrue(found_tool, "expected live tool_call activity mid-turn")

        # Plain text show --activity and list also display live info.
        sh_txt = self.run_cli(["show", "obs", "--activity"], check=True)
        self.assertIn("activity (", sh_txt.stdout)
        self.assertIn("pytest -q", sh_txt.stdout)
        self.assertIn("partial response:", sh_txt.stdout)

        ls_txt = self.run_cli(["list"], check=True)
        self.assertIn("busy", ls_txt.stdout)

        self.run_cli(["wait", "obs"], check=True)
        # Verify tool_call_update without title/rawInput preserved pytest -q.
        sh_done = self.run_cli(["show", "obs", "--activity", "--json"], check=True)
        done_data = json.loads(sh_done.stdout)
        done_acts = done_data["activity"]
        tool_acts = [a for a in done_acts if a.get("kind") == "tool"]
        self.assertEqual(len(tool_acts), 1)
        self.assertEqual(tool_acts[0]["status"], "completed")
        self.assertIn("pytest -q", tool_acts[0]["summary"])
        self.assertEqual(done_data["tool_calls"], 1)

    def test_events_stream_filtering_and_telemetry(self) -> None:
        r = self.run_cli(
            ["spawn", "-w", "claude", "--name", "ev", "--json", "EDIT_FILE"],
            check=True,
        )
        data = json.loads(r.stdout)
        self.assertTrue(data["ok"])
        self.assertEqual(data["tool_calls"], 1)
        self.assertEqual(data["files_touched"], ["src/app.py"])
        self.assertEqual(data["usage"]["input_tokens"], 10000)
        self.assertEqual(data["usage"]["output_tokens"], 2345)
        self.assertEqual(data["usage"]["cached_read_tokens"], 500)
        self.assertEqual(data["usage"]["total_tokens"], 12345)
        self.assertEqual(data["cost"], {"amount": 0.0125, "currency": "USD"})
        self.assertEqual(data["context"], {"used": 12345, "size": 1000000})

        # show --json exposes telemetry and capabilities.
        sh = self.run_cli(["show", "ev", "--json"], check=True)
        sh_data = json.loads(sh.stdout)
        self.assertEqual(sh_data["files_touched"], ["src/app.py"])
        self.assertEqual(sh_data["tool_calls"], 1)
        self.assertEqual(sh_data["usage"]["total_tokens"], 12345)
        self.assertEqual(sh_data["cost"]["amount"], 0.0125)
        self.assertEqual(sh_data["capabilities"]["mode"], "auto")
        if sys.platform == "darwin":
            self.assertIn("host_tcc", sh_data["capabilities"])

        # events dumps structured NDJSON with monotonic seq.
        ev_res = self.run_cli(["events", "ev"], check=True)
        events = [json.loads(ln) for ln in ev_res.stdout.splitlines() if ln.strip()]
        types = [e["type"] for e in events]
        self.assertEqual(types[0], "turn_start")
        self.assertIn("tool_call", types)
        self.assertIn("tool_call_update", types)
        self.assertIn("usage", types)
        self.assertIn("message_delta", types)
        self.assertEqual(types[-1], "turn_end")
        seqs = [e["seq"] for e in events]
        self.assertEqual(seqs, sorted(seqs))
        self.assertEqual(len(set(seqs)), len(seqs))
        # tool_call event preserves structured rawInput without truncation.
        tc_ev = next(e for e in events if e["type"] == "tool_call")
        self.assertEqual(tc_ev["input"]["file_path"], "src/app.py")
        # turn_end event carries telemetry.
        end_ev = events[-1]
        self.assertEqual(end_ev["files_touched"], ["src/app.py"])
        self.assertEqual(end_ev["tool_calls"], 1)
        self.assertEqual(end_ev["usage"]["total_tokens"], 12345)

        # --since cursor returns only later events; --tail returns last N.
        mid_seq = events[2]["seq"]
        since_res = self.run_cli(["events", "ev", "--since", str(mid_seq)], check=True)
        since_evs = [json.loads(ln) for ln in since_res.stdout.splitlines() if ln.strip()]
        self.assertTrue(all(e["seq"] > mid_seq for e in since_evs))

        tail_res = self.run_cli(["events", "ev", "--tail", "2"], check=True)
        tail_evs = [json.loads(ln) for ln in tail_res.stdout.splitlines() if ln.strip()]
        self.assertEqual(len(tail_evs), 2)
        self.assertEqual(tail_evs[-1]["type"], "turn_end")

        # --timeout without --follow is rejected.
        bad_ev = self.run_cli(["events", "ev", "--timeout", "1"])
        self.assertNotEqual(bad_ev.returncode, 0)
        self.assertIn("--timeout requires --follow", bad_ev.stderr)

        # Live --follow on a running turn streams until turn_end, and --follow --timeout exits 124.
        self.run_cli(["send", "ev", "SLOW:0.8"], check=True)
        ev_to = self.run_cli(["events", "ev", "--follow", "--timeout", "0.15", "--turn", "2"])
        self.assertEqual(ev_to.returncode, 124)
        ev_follow = self.run_cli(["events", "ev", "-f", "--turn", "2"], check=True)
        f_events = [json.loads(ln) for ln in ev_follow.stdout.splitlines() if ln.strip()]
        self.assertTrue(all(e["turn"] == 2 for e in f_events))
        self.assertEqual(f_events[-1]["type"], "turn_end")
        self.assertTrue(f_events[-1]["ok"])

    def test_cancel_keeps_worker_warm_and_resumable(self) -> None:
        self.run_cli(
            ["spawn", "claude", "--name", "can", "SLOW:5.0"],
            check=True,
        )
        # Wait until prompt is actually in flight.
        for _ in range(40):
            traces = self.read_traces()
            if any(t.get("method") == "session/prompt" for t in traces):
                break
            time.sleep(0.05)

        c = self.run_cli(["cancel", "can", "--json"], check=True)
        c_data = json.loads(c.stdout)
        self.assertTrue(c_data["cancelled"])
        self.assertEqual(c_data["status"], "cancelled")
        self.assertIn("working...", c_data["response"])

        # Worker stays warm and handles a follow-up on the same ACP PID.
        sh = self.run_cli(["show", "can", "--json"], check=True)
        self.assertEqual(json.loads(sh.stdout)["status"], "warm")

        r2 = self.run_cli(["send", "-w", "can", "--json", "after cancel"], check=True)
        self.assertTrue(json.loads(r2.stdout)["ok"])
        prompts = [t for t in self.read_traces() if t.get("method") == "session/prompt"]
        self.assertEqual(len(prompts), 2)
        self.assertEqual(prompts[0]["pid"], prompts[1]["pid"])

    def test_steer_supported_and_unsupported_providers(self) -> None:
        self.run_cli(
            ["spawn", "codex", "--name", "st-x", "SLOW:0.8"],
            check=True,
        )
        for _ in range(40):
            if any(t.get("method") == "session/prompt" for t in self.read_traces()):
                break
            time.sleep(0.05)

        st = self.run_cli(
            ["steer", "st-x", "--json", "focus on auth.py"], check=True
        )
        st_data = json.loads(st.stdout)
        self.assertTrue(st_data["ok"])
        self.assertEqual(st_data["outcome"], "injected")

        w = self.run_cli(["wait", "st-x", "--json"], check=True)
        self.assertIn("focus on auth.py", json.loads(w.stdout)["response"])

        # Steering on agy uses mid-turn session/prompt handoff (chained steers too).
        self.run_cli(
            ["spawn", "agy", "--name", "st-a", "SLOW:0.8"],
            check=True,
        )
        for _ in range(40):
            if any(
                t["provider"] == "agy" and t.get("method") == "session/prompt"
                for t in self.read_traces()
            ):
                break
            time.sleep(0.05)

        st_agy1 = self.run_cli(
            ["steer", "st-a", "--json", "first steer"], check=True
        )
        self.assertTrue(json.loads(st_agy1.stdout)["ok"])
        st_agy2 = self.run_cli(
            ["steer", "st-a", "--json", "second steer"], check=True
        )
        self.assertTrue(json.loads(st_agy2.stdout)["ok"])

        w_agy = self.run_cli(["wait", "st-a", "--json"], check=True)
        resp_agy = json.loads(w_agy.stdout)["response"]
        self.assertIn("first steer", resp_agy)
        self.assertIn("second steer", resp_agy)

        # Provider without extension or prompt steering fails cleanly with ENOTSUP.
        no_steer_wrap = self.bin_dir / "acp-codex-nosteer"
        no_steer_wrap.write_text(
            f"#!/bin/sh\n"
            f"export FAKE_PROVIDER=codex\n"
            f"export FAKE_STEERING=0\n"
            f"export FAKE_TRACE_FILE={self.trace_file}\n"
            f'exec "{sys.executable}" "{self.fake_acp}" "$@"\n',
            encoding="utf-8",
        )
        no_steer_wrap.chmod(0o755)
        ns_env = {"SUBAGENT_ACP_BIN_CODEX": str(no_steer_wrap)}
        self.run_cli(
            ["spawn", "codex", "--name", "st-ns", "SLOW:0.8"],
            extra_env=ns_env,
            check=True,
        )
        for _ in range(40):
            if (
                len(
                    [
                        t
                        for t in self.read_traces()
                        if t["provider"] == "codex"
                        and t.get("method") == "session/prompt"
                    ]
                )
                >= 2
            ):
                break
            time.sleep(0.05)
        st_ns = self.run_cli(["steer", "st-ns", "--json", "try steer"])
        self.assertNotEqual(st_ns.returncode, 0)
        self.assertEqual(json.loads(st_ns.stdout)["raw_error"], "ENOTSUP")
        self.run_cli(["cancel", "st-ns"], check=True)

    def test_async_permission_allow_default_and_cancel_while_paused(self) -> None:
        self.run_cli(
            ["spawn", "claude", "--name", "aperm", "PERM_EDIT"],
            check=True,
        )
        w = self.run_cli(["wait", "aperm", "--json"])
        self.assertEqual(w.returncode, 3)
        w_data = json.loads(w.stdout)
        self.assertEqual(w_data["status"], "needs_permission")
        perm = w_data["permission"]
        op_json = json.dumps(
            {
                "cwd": perm["cwd"],
                "provider": perm["provider"],
                "request": perm["details"],
            },
            sort_keys=True,
            separators=(",", ":"),
        )
        # allow is async by default (returns running immediately), then wait gets the result.
        al = self.run_cli(
            ["allow", "aperm", perm["request_id"], op_json, "--json"],
            check=True,
        )
        self.assertEqual(json.loads(al.stdout)["status"], "running")

        w2 = self.run_cli(["wait", "aperm", "--json"], check=True)
        self.assertIn("edit verdict=allowed", json.loads(w2.stdout)["response"])

        # Cancel while paused on permission cleanly cancels the turn.
        self.run_cli(["send", "aperm", "PERM_EDIT"], check=True)
        w3 = self.run_cli(["wait", "aperm", "--json"])
        self.assertEqual(w3.returncode, 3)
        c = self.run_cli(["cancel", "aperm", "--json"], check=True)
        self.assertTrue(json.loads(c.stdout)["cancelled"])

    def test_wait_send_serializes_behind_active_and_timeout_preserves_active(self) -> None:
        self.run_cli(
            ["spawn", "claude", "--name", "ser", "SLOW:0.8"],
            check=True,
        )
        # async send (default) fails fast with EBUSY.
        busy_async = self.run_cli(["send", "ser", "too early"])
        self.assertNotEqual(busy_async.returncode, 0)
        self.assertIn("busy", busy_async.stderr)

        # send --wait --timeout expires with 124 WITHOUT killing turn 1.
        short_send = self.run_cli(
            ["send", "--wait", "--timeout", "0.15", "ser", "dropped"]
        )
        self.assertEqual(short_send.returncode, 124)

        # Turn 1 still completes cleanly!
        w1 = self.run_cli(["wait", "ser", "--json"], check=True)
        self.assertTrue(json.loads(w1.stdout)["ok"])
        self.assertIn("done:SLOW:0.8", json.loads(w1.stdout)["response"])

        # Now send --wait while another turn is running serializes and completes both.
        self.run_cli(["send", "ser", "SLOW:0.3"], check=True)
        s_next = self.run_cli(
            ["send", "-w", "ser", "--json", "queued next"], check=True
        )
        d_next = json.loads(s_next.stdout)
        self.assertTrue(d_next["ok"])
        self.assertEqual(d_next["turn"], 3)
        self.assertIn("reply:queued next", d_next["response"])

        # rm removes session, turn state, and event log files.
        self.run_cli(["rm", "ser"], check=True)
        self.assertEqual(list((self.state_dir / "turns").glob("*.json")), [])
        self.assertEqual(list((self.state_dir / "events").glob("*.jsonl")), [])

    def test_session_load_replay_does_not_contaminate_response(self) -> None:
        self.run_cli(["spawn", "-w", "claude", "--name", "rep", "turn1"], check=True)
        self.run_cli(["stop", "rep"], check=True)
        r2 = self.run_cli(
            ["send", "-w", "rep", "--json", "turn2"],
            extra_env={"FAKE_REPLAY_ON_LOAD": "1"},
            check=True,
        )
        resp = json.loads(r2.stdout)["response"]
        self.assertIn("reply:turn2", resp)
        self.assertNotIn("STALE_REPLAY_TEXT", resp)

    def test_overlapping_permissions_queued_and_expiry_enforced(self) -> None:
        self.run_cli(
            ["spawn", "claude", "--name", "ov", "PERM_OVERLAP"],
            check=True,
        )
        w1 = self.run_cli(["wait", "ov", "--json"])
        self.assertEqual(w1.returncode, 3)
        p1 = json.loads(w1.stdout)["permission"]
        self.assertIn("a.py", p1["summary"])

        # Mismatched approval must fail with EMISMATCH.
        bad = self.run_cli(
            ["allow", "-w", "ov", p1["request_id"], '{"wrong":true}', "--json"]
        )
        self.assertNotEqual(bad.returncode, 0)
        self.assertEqual(json.loads(bad.stdout)["raw_error"], "EMISMATCH")

        op1 = json.dumps(
            {
                "cwd": p1["cwd"],
                "provider": p1["provider"],
                "request": p1["details"],
            },
            sort_keys=True,
            separators=(",", ":"),
        )
        # Approving p1 with -w immediately surfaces queued p2 (exit code 3).
        a1 = self.run_cli(["allow", "-w", "ov", p1["request_id"], op1, "--json"])
        self.assertEqual(a1.returncode, 3)
        p2 = json.loads(a1.stdout)["permission"]
        self.assertIn("b.py", p2["summary"])

        # Denying p2 with -w finishes the turn with a=allowed b=denied.
        d2 = self.run_cli(["deny", "-w", "ov", "--json"], check=True)
        self.assertIn("overlap a=allowed b=denied", json.loads(d2.stdout)["response"])

        # Permission timeout expires cleanly and cannot be approved afterward.
        r_exp = self.run_cli(
            [
                "spawn",
                "claude",
                "--name",
                "exp",
                "--permission-timeout",
                "0.25",
                "--json",
                "PERM_EDIT",
            ],
            check=True,
        )
        self.assertEqual(json.loads(r_exp.stdout)["status"], "running")
        time.sleep(0.5)
        w_exp = self.run_cli(["wait", "exp", "--json"], check=True)
        self.assertIn("edit verdict=denied", json.loads(w_exp.stdout)["response"])

    def test_steer_failed_outcome_and_leaked_child(self) -> None:
        # Steer returning outcome="failed" reports ok=False and non-zero exit.
        self.run_cli(
            ["spawn", "codex", "--name", "stf", "SLOW:1.0"],
            extra_env={"FAKE_STEER_OUTCOME": "failed"},
            check=True,
        )
        for _ in range(40):
            if any(t.get("method") == "session/prompt" for t in self.read_traces()):
                break
            time.sleep(0.05)
        st = self.run_cli(["steer", "stf", "--json", "nope"])
        self.assertNotEqual(st.returncode, 0)
        self.assertFalse(json.loads(st.stdout)["ok"])
        self.run_cli(["cancel", "stf"], check=True)

        # Adapter exiting while a descendant holds stdout open fails promptly.
        t0 = time.monotonic()
        r_leak = self.run_cli(
            ["spawn", "-w", "claude", "--name", "leak", "--json", "LEAK_CHILD"],
            timeout=10.0,
        )
        elapsed = time.monotonic() - t0
        self.assertNotEqual(r_leak.returncode, 0)
        self.assertLess(elapsed, 6.0)

    def test_send_to_exiting_worker_is_delivered(self) -> None:
        r = self.run_cli(
            ["spawn", "-w", "claude", "--name", "ex", "--json", "hi"], check=True
        )
        session = json.loads(r.stdout)["id"]
        lock = self.state_dir / "locks" / f"{session}.worker.lock"
        pid = int(lock.read_text(encoding="utf-8").split()[0])
        # While the worker is suspended, send connects but gets no reply. The
        # worker then exits before it reads the request.
        os.kill(pid, signal.SIGSTOP)
        try:
            send = subprocess.Popen(
                [sys.executable, str(SUBAGENT_BIN), "send", "-w", "ex", "again"],
                cwd=str(self.work_dir),
                env=self.base_env(),
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            )
            time.sleep(1.0)
        finally:
            os.kill(pid, signal.SIGTERM)
            os.kill(pid, signal.SIGCONT)
        out, err = send.communicate(timeout=20)
        self.assertEqual(send.returncode, 0, err)
        self.assertIn("reply:again", out)
        prompts = [t.get("prompt") for t in self.read_traces()]
        self.assertEqual(prompts.count("again"), 1)

    def test_failed_turn_prints_partial_response(self) -> None:
        # A failed first turn removes the session, so there is no header.
        first = self.run_cli(["spawn", "-w", "claude", "PARTIAL_FAIL"])
        self.assertEqual(first.returncode, 1)
        self.assertEqual(first.stdout, "half an answer\n")

        self.run_cli(["spawn", "-w", "claude", "--name", "pf", "ok"], check=True)
        later = self.run_cli(["send", "-w", "pf", "PARTIAL_FAIL"])
        self.assertEqual(later.returncode, 1)
        self.assertIn("error:", later.stderr)
        self.assertIn("status=failed", later.stdout)
        self.assertIn("half an answer", later.stdout)

    def test_rm_leaves_no_session_files(self) -> None:
        r = self.run_cli(["spawn", "-w", "claude", "--json", "hi"], check=True)
        session = json.loads(r.stdout)["id"]
        self.run_cli(["rm", session], check=True)
        self.assertEqual(list(self.state_dir.rglob(f"{session}*")), [])

    def test_duration_flags_reject_senseless_values(self) -> None:
        for flag in ("--timeout", "--idle-timeout", "--permission-timeout"):
            for value in ("nan", "inf", "0", "-1", "soon"):
                with self.subTest(flag=flag, value=value):
                    r = self.run_cli(
                        ["spawn", "-w", "claude", f"{flag}={value}", "hi"]
                    )
                    self.assertEqual(r.returncode, 2)
                    self.assertIn("positive, finite number", r.stderr)
        self.assertEqual(self.statuses(), {})


class NestedSessionTests(SubagentTestBase):
    def spawn_nested(self, names: list[str], *args: str) -> None:
        """Spawn a session per name, each one inside the session before it."""
        parent = ""
        for name in names:
            r = self.run_cli(
                ["spawn", "claude", "--name", name, "--json", *args],
                extra_env={"SUBAGENT_PARENT": parent},
                check=True,
            )
            parent = json.loads(r.stdout)["id"]

    def test_idle_exit_waits_for_busy_descendant(self) -> None:
        r = self.run_cli(
            ["spawn", "-w", "claude", "--name", "p", "--idle-timeout", "0.5",
             "--json", "hi"],
            check=True,
        )
        self.run_cli(
            ["spawn", "claude", "--name", "c", "SLOW:2.5"],
            extra_env={"SUBAGENT_PARENT": json.loads(r.stdout)["id"]},
            check=True,
        )
        w = self.run_cli(["wait", "c", "--json"], check=True)
        self.assertIn("done:SLOW:2.5", json.loads(w.stdout)["response"])
        # Once nothing is busy, the parent idles out and stops the child.
        self.wait_until(
            lambda: self.statuses() == {"p": "stopped", "c": "stopped"}
        )

    def test_idle_provider_crash_spares_busy_child(self) -> None:
        r = self.run_cli(
            ["spawn", "-w", "claude", "--name", "p", "--json", "hi"], check=True
        )
        parent = json.loads(r.stdout)["id"]
        self.run_cli(
            ["spawn", "claude", "--name", "c", "SLOW:2.5"],
            extra_env={"SUBAGENT_PARENT": parent},
            check=True,
        )
        lock = self.state_dir / "locks" / f"{parent}.worker.lock"
        worker, provider = map(int, lock.read_text(encoding="utf-8").split())
        os.kill(provider, signal.SIGKILL)
        w = self.run_cli(["wait", "c", "--json"], check=True)
        self.assertIn("done:SLOW:2.5", json.loads(w.stdout)["response"])
        # The same worker starts the provider again for the next turn.
        self.run_cli(["send", "-w", "p", "again"], check=True)
        pids = [int(p) for p in lock.read_text(encoding="utf-8").split()]
        self.assertEqual(pids[0], worker)
        self.assertNotEqual(pids[1], provider)

    def test_stop_refuses_mid_turn_unless_forced(self) -> None:
        # The child is busy, so its idle parent must not be stopped either.
        r = self.run_cli(
            ["spawn", "-w", "claude", "--name", "p", "--json", "hi"], check=True
        )
        spawn = subprocess.Popen(
            [sys.executable, str(SUBAGENT_BIN),
             "spawn", "-w", "claude", "--name", "c", "SLOW:20"],
            cwd=str(self.work_dir),
            env=self.base_env({"SUBAGENT_PARENT": json.loads(r.stdout)["id"]}),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        self.wait_until(
            lambda: any(
                "SLOW:20" in t.get("prompt", "") for t in self.read_traces()
            )
        )
        for target in ("c", "p", "--all"):
            refused = self.run_cli(["stop", target])
            self.assertEqual(refused.returncode, 1)
            self.assertIn("--force", refused.stderr)
        self.assertEqual(self.statuses(), {"p": "warm", "c": "busy"})

        self.run_cli(["stop", "--force", "c"], check=True)
        out, err = spawn.communicate(timeout=10)
        self.assertEqual(spawn.returncode, 1)
        self.assertIn("stopped before finishing", err)
        self.assertIn("status=failed", out)
        # The session survives and can be resumed.
        self.run_cli(["send", "-w", "c", "again"], check=True)

    def test_stop_shares_one_grace_period(self) -> None:
        # These providers ignore SIGTERM, so closing each takes
        # CHILD_STOP_GRACE.
        names = ["a", "b", "c"]
        self.spawn_nested(names, "HANG")
        self.wait_until(
            lambda: sum(
                t.get("method") == "session/prompt" for t in self.read_traces()
            ) == len(names)
        )
        start = time.monotonic()
        self.run_cli(["stop", "--force", "a"], check=True)
        self.assertLess(
            time.monotonic() - start, 2 * subagent.CHILD_STOP_GRACE
        )
        self.assertEqual(self.statuses(), dict.fromkeys(names, "stopped"))
        for pid in {t["pid"] for t in self.read_traces()}:
            with self.assertRaises(ProcessLookupError):
                os.kill(pid, 0)


class InternalsTests(SubagentTestBase):
    def setUp(self) -> None:
        super().setUp()
        patcher = mock.patch.dict(os.environ, self.base_env())
        patcher.start()
        self.addCleanup(patcher.stop)

    def hold_lock(self, path: Path, mode: int = fcntl.LOCK_EX) -> int:
        fd = os.open(path, os.O_CREAT | os.O_RDWR, 0o600)
        fcntl.flock(fd, mode)
        return fd

    def busy_session(self):
        """A session whose worker looks busy but has no socket yet."""
        record = subagent.SessionRecord.from_dict(
            {
                **dict.fromkeys(
                    f.name for f in subagent.fields(subagent.SessionRecord)
                ),
                "id": "claude-fake",
                "provider": "claude",
                "cwd": str(self.work_dir),
                "turns": 1,
            }
        )
        for path in (
            subagent.worker_lock_path(record.id),
            subagent.turn_lock_path(record.id),
        ):
            self.addCleanup(os.close, self.hold_lock(path))
        return record

    def answer_once(self, record, reply: dict, delay: float = 0.0) -> None:
        """Serve one request on the session's socket after a delay."""

        def serve() -> None:
            time.sleep(delay)
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as srv:
                # Listen before the socket appears under its real name, so that
                # whoever waits for the file can connect to it.
                path = subagent.socket_path(record.id)
                srv.bind(f"{path}.tmp")
                srv.listen(1)
                os.rename(f"{path}.tmp", path)
                conn, _ = srv.accept()
                with conn:
                    subagent.recv_json_line(conn)
                    subagent.send_json_line(conn, reply)

        thread = threading.Thread(target=serve, daemon=True)
        thread.start()
        self.addCleanup(thread.join, 5.0)

    def test_event_seq_continues_after_long_event(self) -> None:
        path = subagent.events_path("s")
        self.assertEqual(subagent._last_event_seq("s"), 0)
        subagent.append_event_line("s", {"seq": 1})
        subagent.append_event_line("s", {"seq": 2, "text": "x" * 100_000})
        self.assertEqual(subagent._last_event_seq("s"), 2)
        # A worker killed while writing leaves an incomplete line.
        with open(path, "a", encoding="utf-8") as fh:
            fh.write('{"seq": 3, "text": "' + "y" * 20_000)
        self.assertEqual(subagent._last_event_seq("s"), 2)

    def test_lock_probes_are_not_mistaken_for_holders(self) -> None:
        path = self.root / "some.lock"
        probe = self.hold_lock(path, fcntl.LOCK_SH)
        self.assertFalse(subagent._is_lock_held(path)[0])
        fd = os.open(path, os.O_RDWR)
        self.addCleanup(os.close, fd)
        self.assertFalse(subagent.flock_past_probes(fd))
        timer = threading.Timer(0.1, os.close, [probe])
        timer.start()
        self.assertTrue(subagent.flock_past_probes(fd))
        self.assertTrue(subagent._is_lock_held(path)[0])

    def test_wait_without_deadline_retries_then_gives_up(self) -> None:
        record = self.busy_session()
        with (
            mock.patch.object(subagent, "WORKER_UNREACHABLE_GRACE", 0.5),
            mock.patch.object(
                subagent, "socket_path", wraps=subagent.socket_path
            ) as attempts,
            self.assertRaisesRegex(subagent.SubagentError, "claude-fake"),
        ):
            subagent._collect_wait_results(
                [record], wait_any=False, deadline=None
            )
        self.assertLess(attempts.call_count, 10)

        self.answer_once(record, {"ok": True, "status": "completed"}, 0.3)
        results, pending, _ = subagent._collect_wait_results(
            [record], wait_any=False, deadline=None
        )
        self.assertEqual(results[record.id]["status"], "completed")
        self.assertEqual(pending, [])

    def test_worker_of_other_version_gets_readable_error(self) -> None:
        record = self.busy_session()
        self.answer_once(
            record, {"ok": False, "error": "unsupported worker request: x"}
        )
        self.wait_until(subagent.socket_path(record.id).exists)
        with self.assertRaisesRegex(
            subagent.SubagentError, "subagent stop claude-fake"
        ):
            subagent.query_worker(record.id, {"op": "x"})

    def test_socket_bind_error_names_the_socket(self) -> None:
        # Too long even for the fallback in the temp dir, which must exist to be
        # used.
        long_tmp = self.root / ("t" * 100)
        long_tmp.mkdir()
        r = self.run_cli(
            ["_worker", "--id", "x", "--provider", "claude", "--cwd", "."],
            extra_env={
                "SUBAGENT_STATE_DIR": str(self.root / ("s" * 100)),
                "TMPDIR": str(long_tmp),
            },
        )
        self.assertEqual(r.returncode, 1)
        self.assertIn(".sock", r.stderr)

    def fake_npm(self, body: str) -> dict[str, str]:
        npm = self.bin_dir / "npm"
        npm.write_text(f"#!{sys.executable}\n{body}", encoding="utf-8")
        npm.chmod(0o755)
        return {"PATH": f"{self.bin_dir}:{os.environ['PATH']}"}

    def test_update_installs_only_the_pinned_versions(self) -> None:
        log = self.root / "npm.jsonl"
        env = self.fake_npm(
            f"""
import json, pathlib, sys
args = sys.argv[1:]
with open({str(log)!r}, "a") as fh:
    fh.write(json.dumps(args) + "\\n")
modules = pathlib.Path(args[args.index("--prefix") + 1], "node_modules")
(modules / ".bin").mkdir(parents=True)
for arg in args:
    if arg.startswith("@"):
        package, version = arg.rsplit("@", 1)
        (modules / package).mkdir(parents=True)
        (modules / package / "package.json").write_text(
            json.dumps({{"version": version}})
        )
        (modules / ".bin" / package.split("/")[1]).touch()
"""
        )
        pins = {
            s.acp_bin: s.acp_version for s in subagent.npm_adapter_specs()
        }

        def update() -> dict:
            r = self.run_cli(["update", "--json"], extra_env=env, check=True)
            return json.loads(r.stdout)

        self.assertEqual(update()["current"], pins)
        self.assertEqual(update()["previous"], pins)
        calls = [json.loads(ln) for ln in log.read_text().splitlines()]
        self.assertEqual(len(calls), 1, "nothing to do the second time")
        self.assertIn("--ignore-scripts", calls[0])

        # Another installed version is replaced by the pinned one.
        for package in (self.data_dir / "acp" / "current").glob(
            "node_modules/@*/*/package.json"
        ):
            package.write_text('{"version": "999.0.0"}')
        self.assertEqual(set(update()["previous"].values()), {"999.0.0"})
        self.assertEqual(update()["current"], pins)

    def test_failed_install_falls_back_to_installed_adapter(self) -> None:
        env = self.fake_npm("raise SystemExit('offline')")
        (self.bin_dir / "claude").write_text("#!/bin/sh\n", encoding="utf-8")
        (self.bin_dir / "claude").chmod(0o755)
        env["SUBAGENT_ACP_BIN_CLAUDE"] = ""
        stderr = io.StringIO()
        with (
            mock.patch.dict(os.environ, env),
            contextlib.redirect_stderr(stderr),
        ):
            with self.assertRaisesRegex(subagent.SubagentError, "npm"):
                subagent.resolve_acp_command("claude")

            spec = subagent.PROVIDER_SPECS["claude"]
            adapter = subagent.adapter_bin_path(spec)
            adapter.parent.mkdir(parents=True)
            adapter.touch()
            [command, *_], _ = subagent.resolve_acp_command("claude")
        self.assertEqual(Path(command), adapter.resolve())
        self.assertIn("offline", stderr.getvalue())

    def test_npm_timeout_kills_its_children(self) -> None:
        pid_file = self.root / "npm-child.pid"
        env = self.fake_npm(
            f"""
import pathlib, subprocess, time
child = subprocess.Popen(["sleep", "60"])
pathlib.Path({str(pid_file)!r}).write_text(str(child.pid))
time.sleep(60)
"""
        )
        with (
            mock.patch.dict(os.environ, env),
            mock.patch.object(subagent, "ADAPTER_INSTALL_TIMEOUT", 1.0),
            self.assertRaisesRegex(subagent.SubagentError, "timed out"),
        ):
            subagent.install_acp_adapters()

        def child_gone() -> bool:
            try:
                os.kill(int(pid_file.read_text()), 0)
            except ProcessLookupError:
                return True
            return False

        self.wait_until(child_gone)
        self.assertEqual(list((self.data_dir / "acp").glob(".staging-*")), [])


class AllowlistTests(unittest.TestCase):
    # `allow` must be reviewed like the command it approves, `attach` is
    # interactive, and `update` installs software.
    NEEDS_APPROVAL = {"allow", "attach", "update"}

    def test_agent_configs_allow_the_same_subcommands(self) -> None:
        parser = subagent.build_parser()
        [subparsers] = [
            a
            for a in parser._actions
            if isinstance(a, argparse._SubParsersAction)
        ]
        expected = {
            name for name in subparsers.choices if not name.startswith("_")
        } - self.NEEDS_APPROVAL

        def matches(pattern: str, path: str) -> set[str]:
            config = json.loads((REPO_ROOT / path).read_text(encoding="utf-8"))
            return {
                m[1]
                for rule in config["permissions"]["allow"]
                if (m := re.fullmatch(pattern, rule))
            }

        # The rules are Starlark, whose syntax is a subset of Python's.
        rules = ast.parse(
            (REPO_ROOT / "llm/codex-rules/subagent.rules").read_text(
                encoding="utf-8"
            )
        )
        [rule] = [n for n in ast.walk(rules) if isinstance(n, ast.Call)]
        pattern = next(k.value for k in rule.keywords if k.arg == "pattern")
        program, codex = ast.literal_eval(pattern)
        self.assertEqual(program, "subagent")

        for config, allowed in {
            "claude": matches(
                r"Bash\(subagent (.*):\*\)", "llm/settings.json.symclaude"
            ),
            "agy": matches(
                r"command\(subagent (.*)\)", "llm/agy-settings.json"
            ),
            "codex": set(codex),
        }.items():
            with self.subTest(config=config):
                self.assertEqual(allowed, expected)


if __name__ == "__main__":
    unittest.main()
