# /// script
# dependencies = ["tomlkit>=0.13,<1"]
# ///
import argparse
from collections.abc import MutableMapping
from pathlib import Path
import sys

import tomlkit

from config_merge import (
    default_state_path,
    load_mcp_servers,
    sync,
    write_atomic,
)


def _resolve_statusline_path(preferences, base_dir):
    mcp_servers = preferences.get("mcp_servers")
    if not isinstance(mcp_servers, MutableMapping):
        return
    statusline = mcp_servers.get("dotfiles-statusline")
    if not isinstance(statusline, MutableMapping):
        return
    args = statusline.get("args")
    if isinstance(args, list) and len(args) > 1 and isinstance(args[1], str):
        args[1] = str(base_dir / args[1])


def _codex_mcp_server(name, server):
    """Convert a Claude/Antigravity mcpServers entry to Codex's shape."""
    renames = {
        "command": "command",
        "args": "args",
        "env": "env",
        "url": "url",
        "headers": "http_headers",
    }
    unknown = set(server) - set(renames) - {"type"}
    if unknown:
        sys.exit(
            f"MCP server {name!r} uses keys Codex can't express: "
            + ", ".join(sorted(unknown))
        )
    return {renames[k]: v for k, v in server.items() if k in renames}


def _add_shared_mcp_servers(preferences, path):
    shared = load_mcp_servers(path)
    if not shared:
        return
    if "mcp_servers" not in preferences:
        preferences["mcp_servers"] = tomlkit.table()
    tables = preferences["mcp_servers"]
    for name, server in shared.items():
        if name in tables:
            sys.exit(f"MCP server {name!r} is defined in both {path} and codex")
        tables[name] = _codex_mcp_server(name, server)


def main(argv=None):
    parser = argparse.ArgumentParser(
        description="Merge portable Codex TOML preferences into config.toml."
    )
    parser.add_argument("target", type=Path, help="Target Codex config.toml")
    parser.add_argument(
        "--source",
        type=Path,
        default=Path(__file__).resolve().with_name("codex.toml"),
        help="Source preferences TOML",
    )
    parser.add_argument(
        "--mcp-servers",
        type=Path,
        default=Path(__file__).resolve().with_name("mcp-servers.json"),
        help="MCP servers shared with Claude Code and Antigravity",
    )
    parser.add_argument(
        "--state",
        type=Path,
        help="Path to the per-machine last-applied snapshot",
    )
    args = parser.parse_args(argv)

    # Codex writes trust records and app state to the same file as preferences.
    # Merge individual keys so those records and any local comments survive.
    source = args.source.resolve()
    state_path = args.state or default_state_path(source)

    preferences = tomlkit.loads(source.read_text(encoding="utf-8"))
    _resolve_statusline_path(preferences, source.parent)
    _add_shared_mcp_servers(preferences, args.mcp_servers)
    state_bytes = tomlkit.dumps(preferences).encode("utf-8")

    previous = (
        tomlkit.loads(state_path.read_text(encoding="utf-8"))
        if state_path.exists()
        else {}
    )

    path = args.target.resolve()
    original = path.read_bytes() if path.exists() else b""
    config = tomlkit.loads(original.decode("utf-8"))

    sync(config, previous, preferences, merge_lists=False)
    updated = tomlkit.dumps(config).encode("utf-8")

    if updated != original:
        try:
            write_atomic(path, updated, expected_original=original)
        except RuntimeError as exc:
            sys.exit(str(exc))

    current_state = state_path.read_bytes() if state_path.exists() else b""
    if current_state != state_bytes:
        write_atomic(state_path, state_bytes, mode=0o600)


if __name__ == "__main__":
    main()
