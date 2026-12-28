"""Manage just the Rex PermissionRequest handler in Claude Code's settings."""

import json
import os
import shlex
import stat
import sys
import tempfile
from pathlib import Path


def read(path):
    try:
        return path.read_bytes()
    except FileNotFoundError:
        return None


def replace(path, old, data):
    if data == old:
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    mode = 0o600 if old is None else stat.S_IMODE(path.stat().st_mode)
    if old is not None and not os.access(path, os.W_OK):
        raise ValueError(f"{path} is read-only")
    with tempfile.TemporaryDirectory(dir=path.parent) as work:
        tmp = Path(work) / path.name
        tmp.write_bytes(data)
        tmp.chmod(mode)
        if read(path) != old or path.is_symlink():
            raise ValueError(f"{path} changed during installation. Retry.")
        os.replace(tmp, path)


def unique_keys(pairs):
    obj = dict(pairs)
    if len(obj) != len(pairs):
        raise ValueError("duplicate keys in settings.json")
    return obj


def edit_settings(raw, script, uninstall):
    settings = json.loads(
        raw if raw is not None else b"{}", object_pairs_hook=unique_keys
    )
    if not isinstance(settings, dict) or not isinstance(
        settings.get("hooks", {}), dict
    ):
        raise TypeError("expected an object for settings.json and hooks")
    hooks = settings.setdefault("hooks", {})
    groups = hooks.setdefault("PermissionRequest", [])
    if not isinstance(groups, list):
        raise TypeError("expected an array for hooks.PermissionRequest")
    command = f"python3 -I {shlex.quote(str(script))}"
    handler = {"type": "command", "command": command, "timeout": 300}
    changed = False
    custom = False
    for group in groups[:]:
        if not isinstance(group, dict) or not isinstance(group.get("hooks"), list):
            raise TypeError("expected a hooks array in each PermissionRequest group")
        entries = group["hooks"]
        for entry in entries[:]:
            if not isinstance(entry, dict) or entry.get("command") != command:
                continue
            if entry != handler or group.keys() != {"hooks"}:
                if not uninstall:
                    raise ValueError(f"A custom hook already uses {script}")
                custom = True
                continue
            if not uninstall:
                return raw, False
            entries.remove(entry)
            changed = True
            if not entries:
                groups.remove(group)
    if uninstall:
        if not changed:
            return raw, custom
        if not groups:
            del hooks["PermissionRequest"]
        if not hooks:
            del settings["hooks"]
    else:
        groups.append({"hooks": [handler]})
    text = json.dumps(settings, indent=2, ensure_ascii=False, allow_nan=False)
    return (text + "\n").encode(), custom


def configure(action, home):
    script = home / "hooks" / "rex-agents.py"
    old = read(script)
    custom_file = script.is_symlink() or (
        old is not None and b"# rex-plugins: agents" not in old.splitlines()[:2]
    )
    if custom_file:
        if action == "install":
            raise ValueError(f"{script} is not from rex-plugins. Move it away first.")
        print(f"left {script} alone: it is not from rex-plugins", file=sys.stderr)
        if action != "uninstall":
            return
    if action == "update":
        # Do not re-enable a hook that the user removed from settings.
        if old is not None:
            replace(script, old, Path(__file__).with_name(script.name).read_bytes())
            print(f"updated Claude Code hook in {script}")
        return

    settings = (home / "settings.json").resolve()
    raw = read(settings)
    new, custom_hook = edit_settings(raw, script, action == "uninstall")
    if action == "uninstall":
        replace(settings, raw, new)
        if custom_hook:
            print(f"kept {script} for your custom hook", file=sys.stderr)
        elif old is not None and not custom_file:
            script.unlink()
        if raw != new:
            print("removed Claude Code hook")
        return

    source = Path(__file__).with_name(script.name).read_bytes()
    replace(script, old, source)
    try:
        replace(settings, raw, new)
    except (OSError, ValueError):
        if old is None and read(script) == source:
            script.unlink()
        raise
    print(f"installed Claude Code hook in {settings}")


if __name__ == "__main__":
    try:
        configure(sys.argv[1], Path(sys.argv[2]).absolute())
    except (OSError, TypeError, ValueError, RuntimeError) as error:
        sys.exit(f"rex-plugins: cannot configure Claude Code hook: {error}")
