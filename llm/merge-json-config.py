#!/usr/bin/env python3
"""Merge portable JSON preferences into a target config file in place."""

import json
import os
from pathlib import Path
import sys
from tempfile import NamedTemporaryFile


def merge(target, preferences):
    for key, value in preferences.items():
        if isinstance(value, dict) and isinstance(target.get(key), dict):
            merge(target[key], value)
        elif isinstance(value, list) and isinstance(target.get(key), list):
            for item in value:
                if item not in target[key]:
                    target[key].append(item)
        elif target.get(key) != value:
            target[key] = value


def main():
    if len(sys.argv) != 3:
        sys.exit(f"Usage: {sys.argv[0]} <preferences.json> <target.json>")

    source = Path(sys.argv[1])
    target = Path(sys.argv[2])
    preferences = json.loads(source.read_text(encoding="utf-8"))

    target.parent.mkdir(parents=True, exist_ok=True)
    was_symlink = target.is_symlink()
    original = target.read_bytes() if target.exists() else b""
    config = json.loads(original.decode("utf-8")) if original.strip() else {}
    if not isinstance(config, dict):
        sys.exit(f"{target} does not contain a JSON object")

    merge(config, preferences)
    updated = (json.dumps(config, indent=2) + "\n").encode("utf-8")

    if updated == original and not was_symlink:
        return

    with NamedTemporaryFile(dir=target.parent, delete=False) as output:
        temp = Path(output.name)
        try:
            os.fchmod(output.fileno(), 0o600)
            output.write(updated)
            output.flush()
            current = target.read_bytes() if target.exists() else b""
            if current != original:
                sys.exit(
                    f"{target} changed during installation. Run ./install again."
                )
            temp.replace(target)
        finally:
            temp.unlink(missing_ok=True)


if __name__ == "__main__":
    main()
