#!/usr/bin/env python3
"""Audit the Simplified Chinese language pack against the Windows UI strings.

Usage:
    python tools/check-localization.py            # report missing keys
    python tools/check-localization.py --strict   # exit 1 when anything is missing

The English sentence is the translation key, so this script extracts every string that the
Windows client either wraps in Localization.T(...) or sets as a control label, then reports the
ones the pack does not cover. Brand names and units are expected to be absent by design.
"""

from __future__ import annotations

import argparse
import glob
import json
import os
import re
import sys

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# Strings that are deliberately identical in every language.
IGNORED = {"ClipVault", "ClipVault ", "GB"}

PATTERNS = [
    r'Localization\.T\(\s*"((?:[^"\\]|\\.)*)"',
    r'(?<![\w.])Text\s*=\s*"((?:[^"\\]|\\.)*)"',
    r'AccessibleName\s*=\s*"((?:[^"\\]|\\.)*)"',
    r'AccessibleDescription\s*=\s*"((?:[^"\\]|\\.)*)"',
    r'new\s+TabPage\(\s*"((?:[^"\\]|\\.)*)"',
    r'new\s+ToolStripMenuItem\(\s*"((?:[^"\\]|\\.)*)"',
    r'DropDownItems\.Add\(\s*"((?:[^"\\]|\\.)*)"',
    r'\.Items\.Add\(\s*"((?:[^"\\]|\\.)*)"',
    r'Columns\.Add\(\s*"((?:[^"\\]|\\.)*)"',
    r'NewCheckBox\(\s*"((?:[^"\\]|\\.)*)"',
    r'NewCheck\(\s*"((?:[^"\\]|\\.)*)"',
    r'NewNote\(\s*"((?:[^"\\]|\\.)*)"',
    r'NewButton\(\s*"((?:[^"\\]|\\.)*)"',
    r'NewRow\(\s*\w+\s*,\s*"((?:[^"\\]|\\.)*)"',
    r'AddRow\(\s*\w+\s*,\s*"((?:[^"\\]|\\.)*)"',
    r'AddFullRow\(\s*\w+\s*,\s*"((?:[^"\\]|\\.)*)"',
    r'AddLabeledRow\(\s*\w+\s*,\s*"((?:[^"\\]|\\.)*)"',
    r'NewComboBox\(\s*"((?:[^"\\]|\\.)*)"',
]


def unescape(raw: str) -> str | None:
    try:
        return json.loads('"' + raw + '"')
    except Exception:
        return None


def collect() -> dict[str, set[str]]:
    found: dict[str, set[str]] = {}
    for path in sorted(glob.glob(os.path.join(REPO, "src", "*.cs"))):
        text = open(path, encoding="utf-8").read()
        for pattern in PATTERNS:
            for match in re.finditer(pattern, text):
                value = unescape(match.group(1))
                if value is None or len(value.strip()) < 2:
                    continue
                found.setdefault(value, set()).add(os.path.basename(path))
    return found


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--strict", action="store_true")
    parser.add_argument("--language", default="zh-CN")
    args = parser.parse_args()

    pack_path = os.path.join(REPO, "locales", args.language + ".json")
    if not os.path.exists(pack_path):
        print(f"Language pack not found: {pack_path}")
        return 1
    pack = json.load(open(pack_path, encoding="utf-8"))

    found = collect()
    missing = sorted(
        (key for key in found if key not in pack and key not in IGNORED),
        key=str.lower,
    )

    print(f"UI strings found:      {len(found)}")
    print(f"Translations present:  {len(pack)}")
    print(f"Missing translations:  {len(missing)}")

    if missing:
        print("\nUntranslated strings (English is shown instead):")
        for key in missing:
            where = ", ".join(sorted(found[key]))
            print(f"  - {json.dumps(key, ensure_ascii=False)}   [{where}]")
        return 1 if args.strict else 0

    print("\nAll UI strings are translated.")
    return 0


if __name__ == "__main__":
    sys.exit(main())