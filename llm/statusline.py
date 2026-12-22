"""Status line shared by Claude Code, Antigravity (agy), and Codex.

Each tool feeds its own JSON to an adapter, which fills in a Status. Layout,
number formats, and colors are decided once, in segments(). The results are
drawn as ANSI text here, and as UI nodes for Codex in codex-statusline.py.

Usage: statusline.py claude|agy < payload.json
"""

from dataclasses import dataclass
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from typing import Optional

FORMAT_PATH = Path(__file__).resolve().parent.parent / "bin" / "format-path"
RESET = "\x1b[0m"
SEPARATOR = " | "


@dataclass
class Status:
    """What a tool reported. None (or 0 for window) means unknown."""

    cwd: Optional[str] = None
    used_tokens: Optional[int] = None
    window: int = 0
    used_percent: Optional[float] = None
    five_hour_percent: Optional[float] = None
    seven_day_percent: Optional[float] = None
    model: Optional[str] = None
    session_id: Optional[str] = None


@dataclass
class Span:
    """Text in one style. The color and weight names are Codex's."""

    text: str
    color: Optional[str] = None
    weight: Optional[str] = None

    def __post_init__(self):
        self.text = "".join(char for char in self.text if char.isprintable())


ANSI = {
    "bold": "\x1b[1m",
    "dim": "\x1b[2m",
    "red": "\x1b[31m",
    "yellow": "\x1b[33m",
    "blue": "\x1b[34m",
    "magenta": "\x1b[35m",
}


# --- layout -----------------------------------------------------------------

def infer_window(tokens, percent, maximum):
    """Recover the auto-compact window from the tokens and percentage used.

    Claude Code and agy measure used_percentage against the auto-compact window
    (400k by default on Claude's 1M models), where the session really ends up
    compacting, but only report the model maximum (context_window_size):
    https://code.claude.com/docs/en/statusline#context-window-fields
    Reading the settings instead would mean copying each tool's precedence of
    env vars, flags, commands and per-model defaults, which change.

    A whole percentage is probably rounded, so it only narrows the window to a
    range. Take the most likely size in that range: the model maximum, else the
    nearest multiple of 100k, 10k or 1k. Cost: multiples of 100k can be off
    below about 4% used, and others for longer (250k until about 20% used).
    Returns 0 when the window is unknown (no response yet).
    """
    if tokens <= 0 or percent <= 0:
        return 0
    estimate = tokens * 100 / percent
    if percent != int(percent):
        return round(estimate)
    low = tokens * 100 / (percent + 0.5)
    high = tokens * 100 / (percent - 0.5)
    steps = (100_000, 10_000, 1_000)
    for size in (maximum, *(round(estimate / step) * step for step in steps)):
        if low <= size <= high:
            return size
    return round(estimate)


def thousands(tokens):
    return f"{(tokens + 500) // 1000}k"


def usage(percent, label):
    """A label with {} for the percentage, colored as it nears the limit."""
    percent = round(percent)
    color = "red" if percent >= 90 else "yellow" if percent >= 70 else None
    return [Span(label.format(f"{percent}%"), color=color)]


def directory(cwd):
    """Style the path with the formatter that the shell prompt also uses."""
    try:
        formatted = subprocess.check_output(
            [str(FORMAT_PATH), "--color=ansi", cwd],
            encoding="utf-8", errors="replace", timeout=0.5,
        )
    except (OSError, subprocess.SubprocessError):
        return [Span(cwd)]

    names = {code: name for name, code in ANSI.items()}
    spans = []
    style = {}
    for part in re.split(r"(\x1b\[[0-9;]*m)", formatted.rstrip("\n")):
        if part == RESET:
            style = {}
        elif part in names:
            name = names[part]
            key = "weight" if name in ("bold", "dim") else "color"
            style = {**style, key: name}
        elif part:
            spans.append(Span(part, **style))
    return spans


def segments(status):
    """The status line's parts in order, each a list of spans.

    The session id is left to the renderers, which push it to the right.
    """
    parts = []
    if status.used_percent is not None:
        label = "Context {}"
        if status.used_tokens is not None:
            label = thousands(status.used_tokens)
            if status.window:
                label += f"/{thousands(status.window)}"
            label += " {}"
        parts.append(usage(status.used_percent, label))
    if status.cwd:
        parts.append(directory(status.cwd))
    if status.five_hour_percent is not None:
        parts.append(usage(status.five_hour_percent, "5h {} used"))
    if status.seven_day_percent is not None:
        parts.append(usage(status.seven_day_percent, "7d {} used"))
    if status.model:
        parts.append([Span(status.model)])
    return parts


# --- ANSI text --------------------------------------------------------------

def ansi(spans):
    out = ""
    for span in spans:
        codes = "".join(ANSI[name] for name in (span.weight, span.color) if name)
        out += f"{codes}{span.text}{RESET}" if codes else span.text
    return out


def length(spans):
    return sum(len(span.text) for span in spans)


def render_text(status, width=0):
    """Join the segments, breaking lines between them to fit the width.

    The session id is right-aligned on the last line, or gets its own line if
    it does not fit. A width of 0 means unknown: everything goes on one line.
    """
    lines = [[]]
    for part in segments(status):
        line = lines[-1]
        if line and width and (
            length(line) + len(SEPARATOR) + length(part) > width
        ):
            lines.append(list(part))
        else:
            line += [Span(SEPARATOR), *part] if line else part

    if status.session_id:
        session = Span(status.session_id, weight="dim")
        gap = width - length(lines[-1]) - len(session.text)
        if not lines[-1]:
            lines[-1] = [session]
        elif not width:
            lines[-1] += [Span(SEPARATOR), session]
        elif gap >= 2:
            lines[-1] += [Span(" " * gap), session]
        else:
            lines.append([session])
    return "\n".join(map(ansi, lines))


# --- adapters: each returns a Status and the width to fit --------------------

def context_fields(payload):
    context = payload.get("context_window") or {}
    tokens = context.get("total_input_tokens") or 0
    percent = context.get("used_percentage") or 0
    maximum = context.get("context_window_size") or 0
    return {
        "used_tokens": tokens,
        "used_percent": percent,
        "window": infer_window(tokens, percent, maximum),
    }


def working_directory(payload):
    workspace = payload.get("workspace") or {}
    return workspace.get("current_dir") or payload.get("cwd") or "?"


def from_claude(payload):
    # Claude Code gives the width in COLUMNS, and cuts off lines that are not
    # at least 4 columns narrower:
    # https://code.claude.com/docs/en/statusline#how-status-lines-work
    columns = os.environ.get("COLUMNS", "")
    width = max(int(columns) - 4, 1) if columns.isdigit() else 0

    # Rate limits are Pro/Max only, and absent until the first response.
    limits = payload.get("rate_limits") or {}
    five_hour = limits.get("five_hour") or {}
    seven_day = limits.get("seven_day") or {}
    model = (payload.get("model") or {}).get("display_name") or "?"
    effort = (payload.get("effort") or {}).get("level")
    # No session id: a status line can't draw buttons, so the copy-session-id
    # mod (llm/mods/copy-session-id) offers it as a "copy sid" button instead.
    return Status(
        cwd=working_directory(payload),
        **context_fields(payload),
        five_hour_percent=five_hour.get("used_percentage"),
        seven_day_percent=seven_day.get("used_percentage"),
        model=f"{model} {effort}" if effort else model,
    ), width


def from_agy(payload):
    # agy meters Gemini and third-party models separately.
    model = payload.get("model") or {}
    name = model.get("display_name") or model.get("id") or ""
    pool = "3p" if re.search("claude|gpt", name, re.IGNORECASE) else "gemini"

    def quota_used(period):
        bucket = (payload.get("quota") or {}).get(f"{pool}-{period}") or {}
        remaining = bucket.get("remaining_fraction")
        if bucket.get("disabled") or remaining is None:
            return None
        return min(max((1 - remaining) * 100, 0), 100)

    # No model: agy's default status line, which is kept alongside this one
    # (stack_with_default in agy-settings.json), is left to show it.
    return Status(
        cwd=working_directory(payload),
        **context_fields(payload),
        five_hour_percent=quota_used("5h"),
        seven_day_percent=quota_used("weekly"),
        session_id=payload.get("conversation_id") or payload.get("session_id"),
    ), payload.get("terminal_width") or 0


ADAPTERS = {"claude": from_claude, "agy": from_agy}


def main():
    if len(sys.argv) != 2 or sys.argv[1] not in ADAPTERS:
        sys.exit(f"usage: statusline.py {'|'.join(ADAPTERS)} < payload.json")
    status, width = ADAPTERS[sys.argv[1]](json.load(sys.stdin.buffer))
    sys.stdout.buffer.write(render_text(status, width).encode())


if __name__ == "__main__":
    main()
