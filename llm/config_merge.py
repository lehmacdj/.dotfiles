"""Three-way merge helpers for portable config overlays.

Merges dotfiles preferences into live config files that also hold local app
state, using a per-machine "last applied" snapshot to detect deletions:

- Keys present in ``desired`` are written to ``target`` (recursively for
  mappings; set-merged for lists when ``merge_lists=True``).
- Keys present in ``previous`` but absent from ``desired`` are deleted from
  ``target`` only when the live value still matches ``previous``, preserving
  local edits. Empty parent tables created by those deletions are pruned.
"""

from collections.abc import Mapping, MutableMapping
import json
import os
from pathlib import Path
import sys
from tempfile import NamedTemporaryFile


def values_equal(a, b):
    """Compare JSON/TOML values, keeping bool distinct from int."""
    if isinstance(a, bool) or isinstance(b, bool):
        return isinstance(a, bool) and isinstance(b, bool) and a == b
    if isinstance(a, Mapping) and isinstance(b, Mapping):
        return len(a) == len(b) and all(
            k in b and values_equal(v, b[k]) for k, v in a.items()
        )
    if isinstance(a, list) and isinstance(b, list):
        return len(a) == len(b) and all(
            values_equal(x, y) for x, y in zip(a, b)
        )
    return a == b


def _contains(items, needle):
    return any(values_equal(item, needle) for item in items)


def sync(target, previous, desired, *, merge_lists=False):
    """Apply ``desired`` onto ``target`` using ``previous`` as the base."""
    if not isinstance(target, MutableMapping):
        raise TypeError("target must be a mutable mapping")

    # 1. Apply keys currently in desired.
    for key, d_val in desired.items():
        p_val = previous.get(key) if isinstance(previous, Mapping) else None
        has_target = key in target
        t_val = target.get(key)

        if isinstance(d_val, Mapping):
            if has_target and isinstance(t_val, MutableMapping):
                prev_child = p_val if isinstance(p_val, Mapping) else {}
                sync(t_val, prev_child, d_val, merge_lists=merge_lists)
            else:
                target[key] = d_val
        elif merge_lists and isinstance(d_val, list):
            if has_target and isinstance(t_val, list):
                p_list = p_val if isinstance(p_val, list) else []
                removed = [
                    item for item in p_list if not _contains(d_val, item)
                ]
                updated = [
                    item for item in t_val if not _contains(removed, item)
                ]
                for item in d_val:
                    if not _contains(updated, item):
                        updated.append(item)
                if not values_equal(t_val, updated):
                    target[key] = updated
            else:
                target[key] = list(d_val)
        elif not has_target or not values_equal(t_val, d_val):
            target[key] = d_val

    # 2. Remove keys that were in previous but are no longer in desired.
    if not isinstance(previous, Mapping):
        return

    for key, p_val in previous.items():
        if key in desired or key not in target:
            continue
        t_val = target[key]

        if isinstance(p_val, Mapping) and isinstance(t_val, MutableMapping):
            sync(t_val, p_val, {}, merge_lists=merge_lists)
            if len(t_val) == 0:
                del target[key]
        elif (
            merge_lists
            and isinstance(p_val, list)
            and isinstance(t_val, list)
        ):
            remaining = [
                item for item in t_val if not _contains(p_val, item)
            ]
            if len(remaining) == 0:
                del target[key]
            elif len(remaining) != len(t_val):
                target[key] = remaining
        elif values_equal(t_val, p_val):
            del target[key]


def load_json_object(path, *, missing_ok=False):
    """Return the raw bytes and parsed object of a JSON file."""
    path = Path(path)
    if not path.exists():
        if missing_ok:
            return b"", {}
        sys.exit(f"{path} does not exist")
    raw = path.read_bytes()
    data = json.loads(raw.decode("utf-8")) if raw.strip() else {}
    if not isinstance(data, dict):
        sys.exit(f"{path} does not contain a JSON object")
    return raw, data


def load_mcp_servers(path, platform=sys.platform):
    """Return the shared MCP servers that apply to ``platform``.

    Entries use the Claude Code / Antigravity "mcpServers" shape plus an
    optional "platforms" list of sys.platform values (such as "darwin") that
    limits where the server is installed; that key is stripped.
    """
    _, data = load_json_object(path)
    servers = {}
    for name, server in data.get("mcpServers", {}).items():
        server = dict(server)
        platforms = server.pop("platforms", None)
        if platforms is None or platform in platforms:
            servers[name] = server
    return servers


def default_state_path(source):
    """Return the per-machine last-applied snapshot path for ``source``."""
    state_home = os.environ.get("XDG_STATE_HOME")
    base = Path(state_home) if state_home else Path.home() / ".local" / "state"
    return base / "dotfiles" / Path(source).name


def write_atomic(path, data, *, expected_original=None, mode=None):
    """Atomically write ``data`` to ``path``, optionally checking for races."""
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    with NamedTemporaryFile(dir=path.parent, delete=False) as output:
        temp = Path(output.name)
        try:
            if mode is not None:
                os.fchmod(output.fileno(), mode)
            output.write(data)
            output.flush()
            if expected_original is not None:
                current = path.read_bytes() if path.exists() else b""
                if current != expected_original:
                    raise RuntimeError(
                        f"{path} changed during installation. "
                        "Run ./install again."
                    )
            temp.replace(path)
        finally:
            temp.unlink(missing_ok=True)
