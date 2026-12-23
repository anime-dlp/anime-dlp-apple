#!/usr/bin/env python3
"""Увеличивает patch-версию в VERSION и синхронизирует project.yml."""

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
VERSION_FILE = ROOT / "VERSION"
PROJECT_YML = ROOT / "project.yml"


def main() -> None:
    raw = VERSION_FILE.read_text(encoding="utf-8").strip()
    m = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)", raw)
    if not m:
        sys.exit(f"Некорректная версия в {VERSION_FILE}: {raw!r}")

    major, minor, patch = (int(x) for x in m.groups())
    new_version = f"{major}.{minor}.{patch + 1}"
    VERSION_FILE.write_text(f"{new_version}\n", encoding="utf-8")

    yml = PROJECT_YML.read_text(encoding="utf-8")
    yml = re.sub(
        r'(MARKETING_VERSION:\s*")[^"]+(")',
        rf"\g<1>{new_version}\g<2>",
        yml,
    )
    yml = re.sub(
        r'(CURRENT_PROJECT_VERSION:\s*")[^"]+(")',
        rf"\g<1>{new_version}\g<2>",
        yml,
    )
    PROJECT_YML.write_text(yml, encoding="utf-8")
    print(f"Версия: {raw} -> {new_version}")


if __name__ == "__main__":
    main()
