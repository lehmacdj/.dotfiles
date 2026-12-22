"""Render the Codex footer from its experimental MCP statusline snapshot.

The layout is shared with Claude Code and agy: see statusline.py.
"""

import json
import re
import sys

from statusline import Status, segments


URI = "ui://dotfiles-statusline/footer"
STATE_KEY = "com.openai/codex-statusline-state"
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
    return {"type": "text", "props": style, "children": [value]}


def node(spans):
    children = [
        text(span.text, **{
            name: value
            for name, value in (("color", span.color), ("weight", span.weight))
            if value
        })
        for span in spans
    ]
    if len(children) == 1:
        return children[0]
    return {"type": "row", "props": {"gap": 0}, "children": children}


def from_codex(state):
    thread = state.get("thread", {})
    context = thread.get("usage", {}).get("context", {})

    snapshots = state.get("account", {}).get("rate_limits", [])
    limits = next((item for item in snapshots if item["limit_id"] == "codex"), {})
    used = {}
    for key, default_minutes in (("primary_limit", 300), ("secondary_limit", 10080)):
        if window := limits.get(key):
            minutes = window.get("window_minutes") or default_minutes
            used[minutes] = window["used_percent"]

    model = thread.get("model", {})
    labels = [model.get("display_name") or "Codex", model.get("reasoning_level")]
    if tier := model.get("service_tier_display_name"):
        labels.append(tier.lower())

    return Status(
        cwd=thread.get("workspace", {}).get("cwd"),
        used_tokens=context.get("used_tokens"),
        # Unlike the other tools, Codex reports the window it really uses (95%
        # of the session's window), not the model maximum. Its percentage
        # leaves out a fixed 12k baseline, so it is lower than tokens / window.
        window=context.get("context_window_size") or 0,
        used_percent=context.get("used_percentage"),
        five_hour_percent=used.get(300),
        seven_day_percent=used.get(10080),
        model=" ".join(filter(None, labels)),
        session_id=thread.get("id"),
    )


def render(state):
    status = from_codex(state)
    children = []
    for part in segments(status):
        children.extend(["|", node(part)] if children else [node(part)])
    if status.session_id:
        version = state.get("app", {}).get("cli_version", "")
        # Older Codex versions reject the entire tree if it contains a spacer.
        release = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)(?:\+.+)?", version)
        separator = "|"
        if release and tuple(map(int, release.groups())) >= (0, 175, 0):
            separator = {"type": "spacer"}
        session = text(status.session_id, color="status-metadata")
        children.extend([separator, session])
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
