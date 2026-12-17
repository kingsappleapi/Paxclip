#!/usr/bin/env python3
"""Audit the Simplified Chinese language pack against the clients' UI strings.

Usage:
    python tools/check-localization.py            # report missing keys
    python tools/check-localization.py --strict   # exit 1 when anything is missing
    python tools/check-localization.py --only macos

The English sentence is the translation key, so this script extracts every string
the clients look up at runtime:

* Windows: ``Localization.T(...)`` and control/table/menu literals;
* macOS: ``NSLocalizedString`` plus ``Localization.t`` / ``Localization.format``;
* iOS: SwiftUI literals (``Text(...)``, ``Button(...)``, ...) and
  ``Localization.t`` / ``Localization.format``;
* Android: ``Localization.t`` / ``Localization.format`` calls, plus the Android string
  resources (``res/values/strings.xml`` against ``res/values-zh-rCN/strings.xml``);
* Linux GTK: ``L10N.t`` / ``L10N.format`` calls, widget labels/titles/placeholders and
  dialog buttons handled by ``Localization.apply`` at runtime.

It then reports the sentences the pack does not cover, translations whose
``{0}``-style placeholders disagree with the key, and stale generated catalogs
(``Localizable.strings`` on Apple platforms and ``LocalizationCatalog.kt`` on Android).
Brand names and units are expected to be absent by design.
"""

from __future__ import annotations

import argparse
import glob
import importlib.util
import json
import os
import re
import sys

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TOOLS = os.path.dirname(os.path.abspath(__file__))

# Strings that are deliberately identical in every language.
IGNORED = {"GB", "MB", "KB"}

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

PLACEHOLDER = re.compile(r"\{(\d+)\}")
PRINTF_PLACEHOLDER = re.compile(r"%(?:%|[-+# 0']*\d*(?:\.\d+)?[diouxXeEfFgGcrsavbqtw])")
# One ``"key" = "value";`` line of a generated Localizable.strings file.
STRINGS_ENTRY = re.compile(r'^"((?:\\.|[^"\\])*)"\s*=\s*"((?:\\.|[^"\\])*)"\s*;')

PLATFORM_NAMES = {
    "windows": "windows (C#)",
    "macos": "macos (Swift)",
    "ios": "ios (Swift)",
    "android": "android (Kotlin)",
    "linux": "linux (GTK)",
}

RESOURCE_ROOTS = {
    "macos": [os.path.join(REPO, "ClipmanMac", "Sources", "Clipman", "Resources")],
    "ios": [
        os.path.join(REPO, "ClipmanIOS", "ClipmanIOS", "Resources"),
        os.path.join(REPO, "ClipmanIOS", "ClipmanShareExtension", "Resources"),
    ],
}

LINUX_SOURCE = os.path.join(REPO, "ClipmanLinux", "clipman.py")
LINUX_PATTERNS = [
    r'L10N\.(?:t|format)\(\s*"((?:[^"\\]|\\.)*)"',
    r'\blabel\s*=\s*"((?:[^"\\]|\\.)*)"',
    r'\btitle\s*=\s*"((?:[^"\\]|\\.)*)"',
    r'\bplaceholder_text\s*=\s*"((?:[^"\\]|\\.)*)"',
    r'\badd_button\(\s*"((?:[^"\\]|\\.)*)"',
    r'\bset_name\(\s*"((?:[^"\\]|\\.)*)"',
    r'\bset_status\(\s*"((?:[^"\\]|\\.)*)"',
    r'\bshow_error\(\s*"((?:[^"\\]|\\.)*)"',
    r'\.set_text\(\s*"((?:[^"\\]|\\.)*)"',
]

ANDROID_RES = os.path.join(REPO, "ClipmanAndroid", "app", "src", "main", "res")
ANDROID_CATALOG = os.path.join(
    REPO, "ClipmanAndroid", "app", "src", "main", "java", "me", "onj", "clipman", "LocalizationCatalog.kt"
)
ANDROID_STRING = re.compile(r'<string\s+name="([^"]+)"[^>]*>(.*?)</string>', re.DOTALL)


def load_apple_tools():
    """Import the Apple generator next to this script so both tools share one scanner."""
    path = os.path.join(TOOLS, "build-apple-localizations.py")
    spec = importlib.util.spec_from_file_location("build_apple_localizations", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def load_android_tools():
    """Import the Android generator next to this script so both tools share one scanner."""
    path = os.path.join(TOOLS, "build-android-localizations.py")
    spec = importlib.util.spec_from_file_location("build_android_localizations", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def read_android_catalog(path: str) -> dict[str, dict[str, str]]:
    """Parse the generated Kotlin catalog; ``{}`` when the file does not exist."""
    if not os.path.exists(path):
        return {}
    languages: dict[str, dict[str, str]] = {}
    current: dict[str, str] | None = None
    language_line = re.compile(r'^"((?:\\.|[^"\\])*)"\s+to\s+mapOf\($')
    entry_line = re.compile(r'^"((?:\\.|[^"\\])*)"\s+to\s+"((?:\\.|[^"\\])*)"\s*,$')
    for raw in open(path, encoding="utf-8"):
        line = raw.strip()
        if line.startswith("//") or line.startswith("internal val") or line.startswith("package"):
            continue
        match = language_line.match(line)
        if match:
            current = {}
            languages[unescape(match.group(1))] = current
            continue
        match = entry_line.match(line)
        if match and current is not None:
            current[unescape(match.group(1))] = unescape(match.group(2))
    return languages


def read_android_resource_names(path: str) -> list[str]:
    if not os.path.exists(path):
        return []
    text = open(path, encoding="utf-8").read()
    return [match.group(1) for match in ANDROID_STRING.finditer(text)]


def unescape(raw: str) -> str | None:
    try:
        return json.loads('"' + raw + '"')
    except Exception:
        return None


def unescape_strings(value: str) -> str:
    """Convert the \\n / \\t / \\" escapes of a .strings file back to real characters."""
    out = []
    i = 0
    while i < len(value):
        ch = value[i]
        if ch == "\\" and i + 1 < len(value):
            nxt = value[i + 1]
            mapping = {"n": "\n", "t": "\t", "r": "\r", '"': '"', "\\": "\\"}
            out.append(mapping.get(nxt, nxt))
            i += 2
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def placeholder_set(text: str) -> set[str]:
    return {f"{{{index}}}" for index in PLACEHOLDER.findall(text)} | set(
        PRINTF_PLACEHOLDER.findall(text)
    )


def collect_windows() -> dict[str, set[str]]:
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


def collect_linux() -> dict[str, set[str]]:
    found: dict[str, set[str]] = {}
    if not os.path.exists(LINUX_SOURCE):
        return found
    text = open(LINUX_SOURCE, encoding="utf-8").read()
    for pattern in LINUX_PATTERNS:
        for match in re.finditer(pattern, text):
            value = unescape(match.group(1))
            if value is None or len(value.strip()) < 2:
                continue
            found.setdefault(value, set()).add("clipman.py")
    return found


def read_catalog(path: str) -> dict[str, str] | None:
    """Parse a generated Localizable.strings file; ``None`` when it does not exist."""
    if not os.path.exists(path):
        return None
    entries: dict[str, str] = {}
    with open(path, encoding="utf-8") as handle:
        for line in handle:
            match = STRINGS_ENTRY.match(line.strip())
            if match:
                entries[unescape_strings(match.group(1))] = unescape_strings(match.group(2))
    return entries


def load_pack(pack_path: str) -> dict[str, str]:
    if not os.path.exists(pack_path):
        return {}
    data = json.load(open(pack_path, encoding="utf-8"))
    return {str(k): str(v) for k, v in data.items() if isinstance(v, str)}


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--strict", action="store_true")
    parser.add_argument("--language", default="zh-CN")
    parser.add_argument(
        "--only",
        choices=["windows", "macos", "ios", "android", "linux"],
        default=None,
    )
    args = parser.parse_args()

    pack_path = os.path.join(REPO, "locales", args.language + ".json")
    if not os.path.exists(pack_path):
        print(f"Language pack not found: {pack_path}")
        return 1
    pack = load_pack(pack_path)

    apple = load_apple_tools()
    android = load_android_tools()
    sources = {
        "windows": collect_windows(),
        "macos": {key: {"ClipmanMac"} for key in apple.scan_macos_keys()},
        "ios": {key: {"ClipmanIOS"} for key in apple.scan_ios_keys()},
        "android": {key: {"ClipmanAndroid"} for key in android.scan_android_keys()},
        "linux": collect_linux(),
    }

    platforms = (
        [args.only]
        if args.only
        else ["windows", "macos", "ios", "android", "linux"]
    )
    active = {platform: sources[platform] for platform in platforms}

    missing: dict[str, list[str]] = {}
    for platform, table in active.items():
        missing[platform] = sorted(
            (key for key in table if key not in pack and key not in IGNORED),
            key=str.lower,
        )

    # Translations must keep the placeholders the English key uses.
    placeholder_mismatches = sorted(
        (
            f"{json.dumps(key, ensure_ascii=False)} -> {json.dumps(value, ensure_ascii=False)}"
            for key, value in pack.items()
            if placeholder_set(key) != placeholder_set(value)
        ),
        key=str.lower,
    )

    # Generated catalogs must stay in sync with the sources that use them.
    catalog_gaps: list[str] = []
    language_folder = apple.apple_language(args.language)
    for platform in platforms:
        if platform in ("windows", "linux"):
            continue
        label = PLATFORM_NAMES[platform]
        if platform == "android":
            catalogs = read_android_catalog(ANDROID_CATALOG)
            if not catalogs:
                catalog_gaps.append(f"{label}: LocalizationCatalog.kt is missing")
                continue
            catalog = catalogs.get(args.language, {})
            expected = {key for key in sources[platform] if key in pack}
            for key in sorted(expected - set(catalog)):
                catalog_gaps.append(f"{label}: catalog is missing {json.dumps(key, ensure_ascii=False)}")
            for key in sorted(set(catalog) - expected):
                catalog_gaps.append(f"{label}: catalog holds stale {json.dumps(key, ensure_ascii=False)}")
            source_names = set(read_android_resource_names(os.path.join(ANDROID_RES, "values", "strings.xml")))
            translated_names = set(
                read_android_resource_names(os.path.join(ANDROID_RES, "values-zh-rCN", "strings.xml"))
            )
            for name in sorted(source_names - translated_names):
                catalog_gaps.append(f"{label}: res/values-zh-rCN/strings.xml is missing {name}")
            for name in sorted(translated_names - source_names):
                catalog_gaps.append(f"{label}: res/values-zh-rCN/strings.xml holds stale {name}")
            continue
        expected = {key for key in sources[platform] if key in pack}
        for resource_root in RESOURCE_ROOTS[platform]:
            catalog = read_catalog(
                os.path.join(resource_root, f"{language_folder}.lproj", "Localizable.strings")
            )
            if catalog is None:
                catalog_gaps.append(f"{label}: {language_folder}.lproj/Localizable.strings is missing")
                continue
            for key in sorted(expected - set(catalog)):
                catalog_gaps.append(f"{label}: catalog is missing {json.dumps(key, ensure_ascii=False)}")
            for key in sorted(set(catalog) - set(pack)):
                catalog_gaps.append(f"{label}: catalog holds stale {json.dumps(key, ensure_ascii=False)}")

    labels = {platform: PLATFORM_NAMES[platform] for platform in platforms}
    counts = ", ".join(f"{labels[platform]}: {len(active[platform])}" for platform in platforms)
    print(f"Strings found           {counts}")
    print(f"Translations present:   {len(pack)}")
    print(f"Missing translations:   {sum(len(items) for items in missing.values())}")
    print(f"Placeholder mismatches: {len(placeholder_mismatches)}")
    print(f"Catalog gaps:           {len(catalog_gaps)}")

    problems = False
    for platform in platforms:
        items = missing[platform]
        if not items:
            continue
        problems = True
        print(f"\nUntranslated strings in {labels[platform]} (English is shown instead):")
        for key in items:
            where = ", ".join(sorted(active[platform][key]))
            print(f"  - {json.dumps(key, ensure_ascii=False)}   [{where}]")

    if placeholder_mismatches:
        problems = True
        print("\nTranslations whose placeholders disagree with the key:")
        for item in placeholder_mismatches:
            print(f"  - {item}")

    if catalog_gaps:
        problems = True
        print("\nGenerated catalogs are out of date (add the translations and regenerate with")
        print("python3 tools/build-apple-localizations.py catalog or")
        print("python3 tools/build-android-localizations.py catalog):")
        for item in catalog_gaps:
            print(f"  - {item}")

    if not problems:
        print("\nAll UI strings are translated.")
        return 0
    return 1 if args.strict else 0


if __name__ == "__main__":
    sys.exit(main())
