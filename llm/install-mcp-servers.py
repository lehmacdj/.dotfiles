#!/usr/bin/env python3
"""Merge the shared MCP servers into a Claude Code or Antigravity config."""

import argparse
import json
from pathlib import Path
import sys

from config_merge import (
    load_json_object,
    load_mcp_servers,
    sync,
    write_atomic,
)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "target",
        type=Path,
        help="Config JSON holding a top-level mcpServers object",
    )
    parser.add_argument(
        "--state",
        type=Path,
        required=True,
        help="Per-target last-applied snapshot (one per target, so removals "
        "reach every target)",
    )
    parser.add_argument(
        "--source",
        type=Path,
        default=Path(__file__).resolve().with_name("mcp-servers.json"),
        help="Shared MCP servers",
    )
    args = parser.parse_args(argv)

    preferences = {"mcpServers": load_mcp_servers(args.source)}
    _, previous = load_json_object(args.state, missing_ok=True)
    state_bytes = (json.dumps(preferences, indent=2) + "\n").encode("utf-8")

    original, config = load_json_object(args.target, missing_ok=True)
    # Replace lists whole: command arguments are ordered.
    sync(config, previous, preferences, merge_lists=False)
    updated = (json.dumps(config, indent=2) + "\n").encode("utf-8")

    if updated != original:
        try:
            write_atomic(
                args.target,
                updated,
                expected_original=original,
                mode=0o600,
            )
        except RuntimeError as exc:
            sys.exit(str(exc))

    current_state = args.state.read_bytes() if args.state.exists() else b""
    if current_state != state_bytes:
        write_atomic(args.state, state_bytes, mode=0o600)


if __name__ == "__main__":
    main()
