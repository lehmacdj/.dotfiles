# /// script
# dependencies = ["tomlkit>=0.13,<1"]
# ///
from pathlib import Path
import sys
from tempfile import NamedTemporaryFile

import tomlkit


def merge(target, preferences):
    for key, value in preferences.items():
        if isinstance(value, dict) and isinstance(target.get(key), dict):
            merge(target[key], value)
        elif target.get(key) != value:
            target[key] = value


# Codex writes trust records and app state to the same file as preferences.
# Merge individual keys so those records and any local comments survive.
source = Path(__file__).resolve().with_name("codex.toml")
preferences = tomlkit.loads(source.read_text())
statusline = preferences["mcp_servers"]["dotfiles-statusline"]
statusline["args"][1] = str(source.parent / statusline["args"][1])
path = Path(sys.argv[1]).resolve()
original = path.read_bytes() if path.exists() else b""
config = tomlkit.loads(original.decode())
merge(config, preferences)
updated = tomlkit.dumps(config).encode()
if updated != original:
    with NamedTemporaryFile(dir=path.parent, delete=False) as output:
        temp = Path(output.name)
        try:
            output.write(updated)
            output.flush()
            if (path.read_bytes() if path.exists() else b"") != original:
                sys.exit(f"{path} changed during installation. Run ./install again.")
            temp.replace(path)
        finally:
            temp.unlink(missing_ok=True)
