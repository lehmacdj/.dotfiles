"""Render the Codex footer from its experimental MCP statusline snapshot."""

import json
from pathlib import Path
import re
import subprocess
import sys


URI = "ui://dotfiles-statusline/footer"
STATE_KEY = "com.openai/codex-statusline-state"
FORMAT_PATH = Path(__file__).resolve().parent.parent / "bin" / "format-path"
TOOL = {
    "name": "statusline",
    "title": "Dotfiles status line",
    "description": "Display context, directory, quota, and model in the footer.",
    "inputSchema": {"type": "object", "properties": {}},
    "_meta": {
        "openai/ui": {"entrypoints": [{"type": "statusline", "resourceUri": URI}]}
    },
}


def text(value, **style):
    return {
        "type": "text",
        "props": style,
        "children": ["".join(char for char in value if char.isprintable())],
    }


def usage(value, percent):
    if percent >= 90:
        return text(value, color="red")
    if percent >= 70:
        return text(value, color="yellow")
    return text(value)


def directory(cwd):
    # Use the same formatter as Claude and translate its ANSI styles to UI nodes.
    styles = {
        "\x1b[0m": {},
        "\x1b[1m": {"weight": "bold"},
        "\x1b[34m": {"color": "blue"},
        "\x1b[35m": {"color": "magenta"},
    }
    try:
        formatted = subprocess.check_output(
            [str(FORMAT_PATH), "--color=ansi", cwd],
            encoding="utf-8", errors="replace", timeout=0.2,
        )
    except (OSError, subprocess.SubprocessError):
        return text(cwd)

    children = []
    style = {}
    for part in re.split(r"(\x1b\[[0-9;]*m)", formatted.rstrip("\n")):
        if part in styles:
            style = {} if part == "\x1b[0m" else style | styles[part]
        elif part:
            children.append(text(part, **style))
    return {"type": "row", "props": {"gap": 0}, "children": children}


def render(state):
    thread = state.get("thread", {})
    context = thread.get("usage", {}).get("context", {})
    parts = []
    percent = context.get("used_percentage")
    size = context.get("context_window_size")
    tokens = context.get("used_tokens")
    if percent is not None:
        percent = round(percent)
        label = f"Context {percent}%"
        if size and tokens is not None:
            label = f"{(tokens + 500) // 1000}k/{(size + 500) // 1000}k {percent}%"
        parts.append(usage(label, percent))

    if cwd := thread.get("workspace", {}).get("cwd"):
        parts.append(directory(cwd))

    snapshots = state.get("account", {}).get("rate_limits", [])
    limits = next((item for item in snapshots if item["limit_id"] == "codex"), {})
    windows = {}
    for key, default_minutes in (("primary_limit", 300), ("secondary_limit", 10080)):
        if window := limits.get(key):
            windows[window.get("window_minutes") or default_minutes] = window
    for minutes, label in ((300, "5h"), (10080, "7d")):
        if window := windows.get(minutes):
            percent = round(window["used_percent"])
            parts.append(usage(f"{label} {percent}% used", percent))

    model = thread.get("model", {})
    labels = [model.get("display_name") or "Codex", model.get("reasoning_level")]
    if tier := model.get("service_tier_display_name"):
        labels.append(tier.lower())
    parts.append(text(" ".join(filter(None, labels))))

    children = [parts[0]]
    for part in parts[1:]:
        children.extend(["|", part])
    if session_id := thread.get("id"):
        version = state.get("app", {}).get("cli_version", "")
        # Older Codex versions reject the entire tree if it contains a spacer.
        release = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)(?:\+.+)?", version)
        separator = "|"
        if release and tuple(map(int, release.groups())) >= (0, 175, 0):
            separator = {"type": "spacer"}
        children.extend([separator, text(session_id, color="status-metadata")])
    return {"type": "row", "props": {"gap": 1, "wrap": "wrap"}, "children": children}


def respond(method, params):
    if method == "initialize":
        return {
            "protocolVersion": "2025-06-18",
            "capabilities": {"tools": {}, "resources": {}},
            "serverInfo": {"name": "dotfiles-statusline", "version": "1.0"},
        }
    if method == "ping":
        return {}
    if method == "tools/list":
        return {"tools": [TOOL]}
    if method == "resources/list":
        return {"resources": [{"uri": URI, "name": "Footer"}]}
    if method == "resources/templates/list":
        return {"resourceTemplates": []}
    if method == "tools/call":
        if params.get("name") != TOOL["name"]:
            raise ValueError("Unknown statusline tool")
        return {"content": [{"type": "text", "text": f"Footer resource is {URI}"}]}
    if method == "resources/read":
        if params.get("uri") != URI:
            raise ValueError("Unknown footer resource")
        state = params.get("_meta", {}).get(STATE_KEY, {})
        return {"contents": [{
            "uri": URI,
            "mimeType": "application/json",
            "text": json.dumps(render(state)),
        }]}
    raise NotImplementedError(method)


def main():
    for line in sys.stdin.buffer:
        reply = {"jsonrpc": "2.0", "id": None}
        try:
            request = json.loads(line)
            if not isinstance(request, dict) or not isinstance(request.get("method"), str):
                reply["error"] = {"code": -32600, "message": "Invalid request"}
            elif "id" not in request:
                continue
            else:
                reply["id"] = request["id"]
                reply["result"] = respond(request["method"], request.get("params", {}))
        except json.JSONDecodeError:
            reply["error"] = {"code": -32700, "message": "Invalid JSON"}
        except NotImplementedError:
            reply["error"] = {"code": -32601, "message": "Unsupported MCP method"}
        except (TypeError, ValueError, KeyError, AttributeError) as error:
            reply["error"] = {"code": -32602, "message": f"Invalid footer request: {error}"}
        print(json.dumps(reply), flush=True)


if __name__ == "__main__":
    main()
