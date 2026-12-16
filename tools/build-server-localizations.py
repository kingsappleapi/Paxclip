#!/usr/bin/env python3
"""Build or inspect the bundled Simplified Chinese catalog for Paxclip Server.

Usage:
    python tools/build-server-localizations.py scan
    python tools/build-server-localizations.py missing
    python tools/build-server-localizations.py catalog

The server is shipped as a single Python file, so the generated catalog is
embedded between the BEGIN/END markers inside ClipmanServerLinux/clipman_server.py.
"""

from __future__ import annotations

import argparse
import ast
import json
import os
import sys

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SERVER = os.path.join(REPO, "ClipmanServerLinux", "clipman_server.py")
PACK = os.path.join(REPO, "locales", "zh-CN.json")
BEGIN = "# --- BEGIN GENERATED LOCALIZATION CATALOG ---"
END = "# --- END GENERATED LOCALIZATION CATALOG ---"


def scan_server_keys(path: str = SERVER) -> set[str]:
    text = open(path, encoding="utf-8").read()
    tree = ast.parse(text, filename=path)
    keys: set[str] = set()
    for node in ast.walk(tree):
        if not isinstance(node, ast.Call) or not node.args:
            continue
        func = node.func
        if not isinstance(func, ast.Attribute) or func.attr not in {"t", "format"}:
            continue
        if not isinstance(func.value, ast.Name) or func.value.id != "L":
            continue
        first = node.args[0]
        if isinstance(first, ast.Constant) and isinstance(first.value, str):
            keys.add(first.value)
    return keys


def read_generated_catalog(path: str = SERVER) -> dict[str, dict[str, str]]:
    text = open(path, encoding="utf-8").read()
    start = text.find(BEGIN)
    end = text.find(END)
    if start < 0 or end < 0 or end < start:
        return {}
    block = text[start + len(BEGIN):end].strip()
    tree = ast.parse(block)
    if not tree.body or not isinstance(tree.body[0], (ast.Assign, ast.AnnAssign)):
        return {}
    node = tree.body[0]
    value = node.value
    if value is None:
        return {}
    data = ast.literal_eval(value)
    if not isinstance(data, dict):
        return {}
    return {
        str(language): {str(key): str(text) for key, text in entries.items()}
        for language, entries in data.items()
        if isinstance(entries, dict)
    }


def render_catalog(catalogs: dict[str, dict[str, str]]) -> str:
    lines = [BEGIN, "LOCALIZATION_CATALOG: Dict[str, Dict[str, str]] = {"]
    for index, language in enumerate(sorted(catalogs)):
        lines.append(f"    {json.dumps(language, ensure_ascii=False)}: {{")
        entries = catalogs[language]
        keys = sorted(entries)
        for entry_index, key in enumerate(keys):
            comma = "," if entry_index + 1 < len(keys) else ""
            lines.append(
                f"        {json.dumps(key, ensure_ascii=False)}: "
                f"{json.dumps(entries[key], ensure_ascii=False)}{comma}"
            )
        closing = "," if index + 1 < len(catalogs) else ""
        lines.append(f"    }}{closing}")
    lines.append("}")
    lines.append(END)
    return "\n".join(lines)


def write_catalog(catalogs: dict[str, dict[str, str]], path: str = SERVER) -> None:
    text = open(path, encoding="utf-8").read()
    start = text.find(BEGIN)
    end = text.find(END)
    if start < 0 or end < 0 or end < start:
        raise SystemExit(f"Localization catalog markers were not found in {path}")
    end += len(END)
    updated = text[:start] + render_catalog(catalogs) + text[end:]
    with open(path, "w", encoding="utf-8", newline="\n") as handle:
        handle.write(updated)


def load_pack(path: str = PACK) -> dict[str, str]:
    if not os.path.exists(path):
        return {}
    data = json.load(open(path, encoding="utf-8"))
    return {str(key): str(value) for key, value in data.items() if isinstance(value, str)}


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("command", choices=["scan", "missing", "catalog"])
    parser.add_argument("--language", default="zh-CN")
    args = parser.parse_args()

    keys = scan_server_keys()
    if args.command == "scan":
        print(f"Server keys: {len(keys)}")
        for key in sorted(keys, key=str.lower):
            print(f"  {json.dumps(key, ensure_ascii=False)}")
        return 0

    pack = load_pack()
    missing = sorted((key for key in keys if key not in pack), key=str.lower)
    if args.command == "missing":
        print(f"Server keys: {len(keys)}")
        print(f"Missing translations in {args.language}: {len(missing)}")
        for key in missing:
            print(f"  {json.dumps(key, ensure_ascii=False)}")
        return 0

    catalogs = read_generated_catalog()
    catalogs[args.language] = {key: pack[key] for key in sorted(keys) if key in pack}
    write_catalog(catalogs)
    print(f"  {args.language}: {len(catalogs[args.language])} entries")
    print(f"Wrote {os.path.relpath(SERVER, REPO)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())