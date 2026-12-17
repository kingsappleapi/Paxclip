#!/usr/bin/env python3
"""Build and maintain the Apple-platform interface translations.

The Windows and Linux clients keep their translations in ``locales/<code>.json``
(English sentence is the key).  The macOS and iOS clients use the same packs, but
Apple platforms resolve strings through ``NSLocalizedString`` / ``String(localized:)``
against ``<language>.lproj/Localizable.strings`` inside the app bundle.

This tool does three things:

``migrate-mac``
    Wrap AppKit user-facing string literals in ``NSLocalizedString(...)`` so they
    become lookup keys.  Only simple literals in known UI constructor positions are
    touched; interpolated or multiline literals are reported for manual review.

``scan``
    Print the distinct keys used by the macOS and iOS sources.

``catalog``
    Regenerate ``Localizable.strings`` for every language found in ``locales/``
    into the macOS and iOS resource folders.

Usage:
    python3 tools/build-apple-localizations.py migrate-mac
    python3 tools/build-apple-localizations.py scan
    python3 tools/build-apple-localizations.py catalog
"""

from __future__ import annotations

import json
import re
import shutil
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
LOCALES = REPO / "locales"
MAC_SOURCES = REPO / "ClipmanMac" / "Sources" / "Clipman"
IOS_SOURCES = [
    REPO / "ClipmanIOS" / "ClipmanIOS",
    REPO / "ClipmanIOS" / "Shared",
    REPO / "ClipmanIOS" / "ClipmanShareExtension",
]
MAC_RESOURCE_DIR = MAC_SOURCES / "Resources"
IOS_RESOURCE_DIR = REPO / "ClipmanIOS" / "ClipmanIOS" / "Resources"
SHARE_RESOURCE_DIR = REPO / "ClipmanIOS" / "ClipmanShareExtension" / "Resources"

# Locale file names (Windows/Linux packs) mapped to Apple bundle language codes.
# ``locales/zh-CN.json`` must ship as ``zh-Hans.lproj`` so iOS/macOS resolve it.
LOCALE_TO_LANGUAGE = {
    "en": "en",
    "zh-CN": "zh-Hans",
}


def apple_language(locale: str) -> str:
    return LOCALE_TO_LANGUAGE.get(locale, locale)

# Positions where a string literal is always a user-facing AppKit title or message.
# Keep this list deliberately narrow so data, keys and format strings are untouched.
MAC_PREFIXES = [
    r"addButton\(withTitle:\s*",
    r"NSButton\((?:title:|checkboxWithTitle:|radioButtonWithTitle:)\s*",
    r"NSTextField\((?:labelWithString:|wrappingLabelWithString:)\s*",
    r"setAccessibilityLabel\(\s*",
    r"setAccessibilityTitle\(\s*",
    r"setContextHelp\(\s*",
    r"\.messageText\s*=\s*",
    r"\.informativeText\s*=\s*",
    r"\.prompt\s*=\s*",
    r"\.placeholderString\s*=\s*",
    r"\.toolTip\s*=\s*",
    r"\.accessibilityLabel\s*=\s*",
    r"\.accessibilityHint\s*=\s*",
    r"showInformationalAlert\(title:\s*",
    r"(?:window|panel)\.title\s*=\s*",
    r"\.suppressionButton\?\.title\s*=\s*",
    r"NSMenuItem\(title:\s*",
    r"mainMenuItem\(\s*",
    r"mainMenuRoot\(\s*",
    r"button\(title:\s*",
    r"addNativeItem\(\s*",
    r"addMenuItem\(\s*",
    r"addRow\(\s*",
    r"(?:statusLabel|serverAuthorityStatus|fileTransferStatusLabel|localPortLabel)\.stringValue\s*=\s*",
    r"\.title\s*=\s*",
    r"\.addItem\(withTitle:\s*",
]

# Capturing group 2 includes the surrounding quotes so the replacement can reuse them.
LITERAL = r'("(?:\\.|[^"\\])*")'
SWIFTUI_PREFIXES = [
    r"Text\(\s*",
    r"Button\(\s*",
    r"Section\(\s*",
    r"navigationTitle\(\s*",
    r"Label\(\s*",
    r"Toggle\(\s*",
    r"alert\(\s*",
    r"confirmationDialog\(\s*",
    r"Link\(\s*",
    r"TextField\(\s*",
    r"Picker\(\s*",
    r"Menu\(\s*",
    r"\.help\(\s*",
    r"\.accessibilityLabel\(\s*",
    r"\.accessibilityHint\(\s*",
    r"LocalizedStringResource\(\s*",
    r"String\(localized:\s*",
    r"IntentDescription\(\s*",
    r"dialog:\s*",
    r"shortTitle:\s*",
]


def iter_swift(root: Path):
    if root.is_file():
        yield root
        return
    for path in sorted(root.rglob("*.swift")):
        yield path


def unescape(value: str) -> str:
    """Best-effort conversion of a Swift string body into its logical value."""
    out = []
    i = 0
    while i < len(value):
        ch = value[i]
        if ch == "\\" and i + 1 < len(value):
            nxt = value[i + 1]
            mapping = {"n": "\n", "t": "\t", "r": "\r", '"': '"', "\\": "\\", "0": "\0"}
            if nxt in mapping:
                out.append(mapping[nxt])
                i += 2
                continue
            if nxt == "(":
                # Interpolation: drop the whole expression conservatively.
                depth = 1
                i += 2
                while i < len(value) and depth:
                    if value[i] == "(":
                        depth += 1
                    elif value[i] == ")":
                        depth -= 1
                    i += 1
                out.append("\u0000")
                continue
            out.append(nxt)
            i += 2
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def load_pack(locale: str) -> dict[str, str]:
    path = LOCALES / f"{locale}.json"
    if not path.exists():
        return {}
    data = json.loads(path.read_text(encoding="utf-8"))
    return {str(k): str(v) for k, v in data.items() if isinstance(v, str)}


def wrap_file(path: Path, stats: dict) -> None:
    text = path.read_text(encoding="utf-8")
    original = text
    for prefix in MAC_PREFIXES:
        pattern = re.compile("(" + prefix + ")" + LITERAL)

        def repl(match: re.Match) -> str:
            literal = match.group(2)
            body = literal[1:-1]
            if "\\(" in body or "\n" in body or body.startswith('""') or not body:
                stats["skipped"].append((path.name, prefix, literal))
                return match.group(0)
            key = unescape(body)
            stats["keys"].add(key)
            stats["wrapped"] += 1
            return match.group(1) + f"NSLocalizedString({literal}, comment: \"\")"

        text = pattern.sub(repl, text)
    if text != original:
        path.write_text(text, encoding="utf-8")


def migrate_mac() -> int:
    stats = {"wrapped": 0, "keys": set(), "skipped": []}
    for path in iter_swift(MAC_SOURCES):
        wrap_file(path, stats)
    print(f"Wrapped literals: {stats['wrapped']}")
    print(f"Distinct keys:    {len(stats['keys'])}")
    if stats["skipped"]:
        print(f"\nSkipped ({len(stats['skipped'])}) - needs manual wrapping:")
        seen = set()
        for name, prefix, literal in stats["skipped"]:
            item = (name, literal)
            if item in seen:
                continue
            seen.add(item)
            print(f"  {name}: {prefix} {literal}")
    return 0


def route_mac() -> int:
    """Funnel every ``NSLocalizedString`` call through ``Localization.t``.

    ``Localization.t`` records the English key that produced each rendered string so the
    contextual-help dictionary can still match a control after its title is translated.
    """
    pattern = re.compile(r'NSLocalizedString\(("(?:\\.|[^"\\])*"), comment: ""\)')
    changed = 0
    for path in iter_swift(MAC_SOURCES):
        if path.name == "Localization.swift":
            continue
        text = path.read_text(encoding="utf-8")
        updated = pattern.sub(lambda m: "Localization.t(" + m.group(1) + ")", text)
        if updated != text:
            path.write_text(updated, encoding="utf-8")
            changed += 1
    print(f"Routed files: {changed}")
    return 0


def scan_macos_keys() -> set[str]:
    keys = set()
    patterns = [
        re.compile(r'NSLocalizedString\(\s*"((?:\\.|[^"\\])*)"'),
        re.compile(r'Localization\.t\(\s*"((?:\\.|[^"\\])*)"'),
        re.compile(r'Localization\.format\(\s*"((?:\\.|[^"\\])*)"'),
    ]
    for path in iter_swift(MAC_SOURCES):
        text = path.read_text(encoding="utf-8")
        for pattern in patterns:
            for match in pattern.finditer(text):
                key = unescape(match.group(1))
                if key:
                    keys.add(key)
    return keys


def scan_ios_keys() -> set[str]:
    keys = set()
    combined = "|".join(SWIFTUI_PREFIXES)
    pattern = re.compile("(?:" + combined + ")" + LITERAL)
    # Runtime-assembled strings go through Localization.t / Localization.format.
    helper_patterns = [
        re.compile(r'Localization\.t\(\s*"((?:\\.|[^"\\])*)"'),
        re.compile(r'Localization\.format\(\s*"((?:\\.|[^"\\])*)"'),
    ]
    for root in IOS_SOURCES:
        for path in iter_swift(root):
            text = path.read_text(encoding="utf-8")
            for match in pattern.finditer(text):
                body = match.group(1)[1:-1]
                if "\\(" in body or "\n" in body:
                    continue
                key = unescape(body)
                if key:
                    keys.add(key)
            for helper in helper_patterns:
                for match in helper.finditer(text):
                    key = unescape(match.group(1))
                    if key:
                        keys.add(key)
    return keys


def scan() -> int:
    mac = scan_macos_keys()
    ios = scan_ios_keys()
    print(f"macOS keys: {len(mac)}")
    print(f"iOS keys:   {len(ios)}")
    print(f"shared:     {len(mac & ios)}")
    return 0


def escape_strings_value(value: str) -> str:
    return (
        value.replace("\\", "\\\\")
        .replace('"', '\\"')
        .replace("\n", "\\n")
        .replace("\r", "\\r")
        .replace("\t", "\\t")
    )


def write_language_dir(resource_root: Path, language: str, entries: dict[str, str]) -> None:
    directory = resource_root / f"{apple_language(language)}.lproj"
    directory.mkdir(parents=True, exist_ok=True)
    lines = ["/* Generated by tools/build-apple-localizations.py. Do not edit by hand. */", ""]
    for key in sorted(entries):
        lines.append(f'"{escape_strings_value(key)}" = "{escape_strings_value(entries[key])}";')
    (directory / "Localizable.strings").write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"  {directory.relative_to(REPO)}: {len(entries)} entries")


def catalog() -> int:
    languages = sorted(path.stem for path in LOCALES.glob("*.json"))
    mac_keys = scan_macos_keys()
    ios_keys = scan_ios_keys()
    print(f"Languages: {', '.join(languages)}")
    for language in languages:
        pack = load_pack(language)
        if not pack:
            continue
        print(f"{language}:")
        write_language_dir(MAC_RESOURCE_DIR, language, {k: v for k, v in pack.items() if k in mac_keys})
        write_language_dir(IOS_RESOURCE_DIR, language, {k: v for k, v in pack.items() if k in ios_keys})
        write_language_dir(SHARE_RESOURCE_DIR, language, {k: v for k, v in pack.items() if k in ios_keys})
    # Drop language folders left over from an older locale->language mapping.
    keep = {apple_language(language) for language in languages}
    for resource_root in (MAC_RESOURCE_DIR, IOS_RESOURCE_DIR, SHARE_RESOURCE_DIR):
        for stale in resource_root.glob("*.lproj"):
            if stale.name[: -len(".lproj")] not in keep:
                shutil.rmtree(stale)
                print(f"  removed stale {stale.relative_to(REPO)}")
    return 0


def missing() -> int:
    """List macOS/iOS keys that have no entry in any locale pack yet."""
    packs = {path.stem: load_pack(path.stem) for path in LOCALES.glob("*.json")}
    print("macOS keys missing from every pack:")
    for key in sorted(scan_macos_keys()):
        if not any(key in pack for pack in packs.values()):
            print("  " + key)
    print("\niOS keys missing from every pack:")
    for key in sorted(scan_ios_keys()):
        if not any(key in pack for pack in packs.values()):
            print("  " + key)
    return 0


def main() -> int:
    command = sys.argv[1] if len(sys.argv) > 1 else "--help"
    if command == "migrate-mac":
        return migrate_mac()
    if command == "route-mac":
        return route_mac()
    if command == "missing":
        return missing()
    if command == "scan":
        return scan()
    if command == "catalog":
        return catalog()
    print(__doc__)
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
