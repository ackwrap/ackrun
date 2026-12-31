#!/usr/bin/env python3
"""Build and publish Ackwrap installation packages for a release."""

from __future__ import annotations

import argparse
import re
import shutil
import subprocess
import sys
from pathlib import Path


PROJECT_ROOT = Path(__file__).resolve().parent
REPOSITORY = "ackwrap/ackrun"
WORKFLOW = "release.yml"
RELEASE_REF = "main"
VERSION_PATTERN = re.compile(
    r"^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)"
    r"(?:-[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?$"
)


def read_version(value: str | None) -> str:
    version = (value if value is not None else input("Release version: ")).strip()
    if version.startswith("v"):
        version = version[1:]
    if not VERSION_PATTERN.fullmatch(version):
        raise SystemExit("Invalid version; use a value such as 0.1.5 or 0.1.5-beta.1")
    return version


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("version", nargs="?")
    parser.add_argument(
        "--android", action=argparse.BooleanOptionalAction, default=True,
        help="Include signed Flutter APKs for Android arm64-v8a and x86_64 (default: enabled)",
    )
    args = parser.parse_args()
    version = read_version(args.version)
    notes = PROJECT_ROOT / ".github" / "release-notes" / f"{version}.md"
    if not notes.is_file() or not notes.read_text(encoding="utf-8").strip():
        raise SystemExit(f"English release notes are required: {notes}")
    gh = shutil.which("gh")
    if gh is None:
        raise SystemExit("GitHub CLI (gh) was not found in PATH")

    command = [
        gh,
        "workflow",
        "run",
        WORKFLOW,
        "--repo",
        REPOSITORY,
        "--ref",
        RELEASE_REF,
        "--raw-field",
        f"version={version}",
        "--raw-field",
        "publish=true",
        "--raw-field",
        f"android={str(args.android).lower()}",
    ]
    print(f"> {subprocess.list2cmdline(command)}", flush=True)
    subprocess.run(command, cwd=PROJECT_ROOT, check=True)
    print(f"Triggered v{version}: https://github.com/{REPOSITORY}/actions")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except subprocess.CalledProcessError as error:
        raise SystemExit(error.returncode) from error
