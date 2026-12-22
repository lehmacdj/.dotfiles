#!/usr/bin/env python3
"""Run kitty's delayed_key.py kitten in Rex, then send its keys to a pane.

Usage: delayed_key.py BLOCK_ID
"""

import importlib.util
import os
import subprocess
import sys
import types


def load_kitten():
    # The kitten imports kitty.boss for a type annotation only.
    boss = types.ModuleType("kitty.boss")
    boss.Boss = object
    sys.modules["kitty"] = types.ModuleType("kitty")
    sys.modules["kitty.boss"] = boss

    dotfiles = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
    path = os.path.join(dotfiles, "kitty.symconfig", "delayed_key.py")
    spec = importlib.util.spec_from_file_location("delayed_key_kitten", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def main() -> int:
    keys = load_kitten().main(["delayed_key", r"\r"])
    if keys == "CANCELLED":
        return 0
    if keys.startswith("ERROR"):
        print(f"\n{keys}")
        input("Press enter to close. ")
        return 1
    rex = os.path.join(os.environ.get("REX_BIN_DIR", ""), "rex")
    return subprocess.run([rex, "send", "-b", sys.argv[1], keys]).returncode


if __name__ == "__main__":
    sys.exit(main())
