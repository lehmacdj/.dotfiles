#!/usr/bin/env python3
"""Merge portable JSON preferences into a target config file in place."""

import argparse
import json
from pathlib import Path
import sys

from config_merge import default_state_path, sync, write_atomic


def _load_json_object(path, *, missing_ok=False):
    if not path.exists():
        if missing_ok:
            return b"", {}
        sys.exit(f"{path} does not exist")
    raw = path.read_bytes()
    data = json.loads(raw.decode("utf-8")) if raw.strip() else {}
    if not isinstance(data, dict):
        sys.exit(f"{path} does not contain a JSON object")
    return raw, data


def main(argv=None):
    parser = argparse.ArgumentParser(
        description="Merge portable JSON preferences into a target config file."
    )
    parser.add_argument(
        "preferences", type=Path, help="Source preferences JSON"
    )
    parser.add_argument("target", type=Path, help="Target config JSON")
    parser.add_argument(
        "--state",
        type=Path,
        help="Path to the per-machine last-applied snapshot",
    )
    args = parser.parse_args(argv)

    source = args.preferences
    target = args.target
    state_path = args.state or default_state_path(source)

    _, preferences = _load_json_object(source)
    _, previous = _load_json_object(state_path, missing_ok=True)
    state_bytes = (json.dumps(preferences, indent=2) + "\n").encode("utf-8")

    was_symlink = target.is_symlink()
    original, config = _load_json_object(target, missing_ok=True)

    sync(config, previous, preferences, merge_lists=True)
    updated = (json.dumps(config, indent=2) + "\n").encode("utf-8")

    if updated != original or was_symlink:
        try:
            write_atomic(
                target,
                updated,
                expected_original=original,
                mode=0o600,
            )
        except RuntimeError as exc:
            sys.exit(str(exc))

    current_state = state_path.read_bytes() if state_path.exists() else b""
    if current_state != state_bytes:
        write_atomic(state_path, state_bytes, mode=0o600)


if __name__ == "__main__":
    main()
