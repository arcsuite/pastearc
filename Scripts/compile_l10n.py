#!/usr/bin/env python3
"""
Compiles Resources/Localizable.xcstrings into native macOS .lproj/Localizable.strings
bundles (en.lproj & fa.lproj) so SwiftPM Direct Distribution builds get full native
macOS localization without requiring Xcode's xcstrings compiler.
"""

import json
import os
import sys


def escape_strings_value(value: str) -> str:
    return (
        value.replace("\\", "\\\\")
        .replace('"', '\\"')
        .replace("\n", "\\n")
        .replace("\r", "\\r")
        .replace("\t", "\\t")
    )


def compile_catalog(xcstrings_path: str, resources_out_dir: str) -> tuple[int, int]:
    with open(xcstrings_path, encoding="utf-8") as f:
        data = json.load(f)

    strings = data.get("strings", {})
    if not isinstance(strings, dict) or not strings:
        raise RuntimeError(f"Empty or invalid strings catalog: {xcstrings_path}")

    en_lines = ["/* Auto-generated from Resources/Localizable.xcstrings */"]
    fa_lines = ["/* Auto-generated from Resources/Localizable.xcstrings */"]
    missing_fa = []

    for key in sorted(strings.keys()):
        entry = strings[key]
        escaped_key = escape_strings_value(key)
        en_lines.append(f'"{escaped_key}" = "{escaped_key}";')

        fa_val = (
            entry.get("localizations", {})
            .get("fa", {})
            .get("stringUnit", {})
            .get("value", "")
        )
        if not fa_val.strip():
            missing_fa.append(key)
            fa_val = key
        escaped_fa = escape_strings_value(fa_val)
        fa_lines.append(f'"{escaped_key}" = "{escaped_fa}";')

    if missing_fa:
        raise RuntimeError(
            f"Missing Persian (fa) localization for {len(missing_fa)} key(s): {missing_fa[:5]}"
        )

    for lang, lines in [("en", en_lines), ("fa", fa_lines)]:
        lproj_dir = os.path.join(resources_out_dir, f"{lang}.lproj")
        os.makedirs(lproj_dir, exist_ok=True)
        out_path = os.path.join(lproj_dir, "Localizable.strings")
        with open(out_path, "w", encoding="utf-8") as f:
            f.write("\n".join(lines) + "\n")

    return len(strings), len(strings) - len(missing_fa)


def main() -> int:
    if len(sys.argv) != 3:
        print("Usage: compile_l10n.py <Localizable.xcstrings> <BundleResourcesDir>", file=sys.stderr)
        return 1
    total, translated = compile_catalog(sys.argv[1], sys.argv[2])
    print(f"Compiled Localizable.strings: {total} keys (en.lproj & fa.lproj, {translated}/{total} translated)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
