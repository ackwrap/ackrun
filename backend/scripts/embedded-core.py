#!/usr/bin/env python3
"""Run Go for the Ackwrap backend with the pinned core linked in."""

import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import zipfile


BACKEND = Path(__file__).resolve().parents[1]
ROOT = BACKEND.parent
WRAPPER = ROOT / "sing-box-wrap"
UPSTREAM = WRAPPER / "sing-box"
MODULE = "github.com/sagernet/sing-box"
TAGS = "with_acme,with_clash_api,with_dhcp,with_gvisor,with_quic,with_utls,with_wireguard"


def git(repo: Path, *args: str) -> bytes:
    return subprocess.check_output(["git", "-C", str(repo), *args])


def prepare(work: Path) -> Path:
    wrapper = git(ROOT, "rev-parse", "HEAD:sing-box-wrap").decode().strip()
    upstream = git(WRAPPER, "rev-parse", f"{wrapper}:sing-box").decode().strip()
    metadata = dict(
        line.split("=", 1)
        for line in git(WRAPPER, "show", f"{wrapper}:patches/upstream.txt").decode().splitlines()
        if "=" in line
    )
    if metadata.get("commit") != upstream:
        raise ValueError("core upstream metadata does not match the gitlink")

    archive = work / "source.zip"
    git(UPSTREAM, "archive", "--format=zip", f"--output={archive}", upstream)
    source = work / "source"
    with zipfile.ZipFile(archive) as files:
        files.extractall(source)
    series = git(WRAPPER, "show", f"{wrapper}:patches/series").decode().splitlines()
    for name in map(str.strip, series):
        if name and not name.startswith("#"):
            subprocess.run(
                ["git", "apply", "-"], cwd=source, check=True,
                input=git(WRAPPER, "show", f"{wrapper}:patches/{name}"),
            )
    print(f"Embedded core: wrapper {wrapper}, upstream {upstream}", flush=True)
    return source


def run(work: Path, command: str, args: list[str]) -> int:
    source = prepare(work)
    env = {**os.environ, "GOWORK": "off"}
    if command != "vet":
        backend_module = json.loads(subprocess.check_output(
            ["go", "mod", "edit", "-json"], cwd=BACKEND, env=env,
        ))
        version = next(dep["Version"] for dep in backend_module["Require"] if dep["Path"] == MODULE)
        args = stamp_core_version(args, version.removeprefix("v"))
    workspace = work / "go.work"
    subprocess.run(["go", "work", "init", str(BACKEND)], cwd=work, env=env, check=True)
    replacements = [f"-replace={MODULE}={source.as_posix()}"]
    # Replacements declared by a dependency are not inherited by Ackwrap.
    metadata = json.loads(subprocess.check_output(
        ["go", "mod", "edit", "-json"], cwd=source, env=env,
    ))
    for replacement in metadata.get("Replace") or []:
        old, new = replacement["Old"], replacement["New"]
        if not new.get("Version"):
            raise ValueError("the pinned core declares an unsupported local module replacement")
        old_module = old["Path"] + ("@" + old["Version"] if old.get("Version") else "")
        replacements.append(f'-replace={old_module}={new["Path"]}@{new["Version"]}')
    subprocess.run(
        ["go", "work", "edit", *replacements, str(workspace)], cwd=work, env=env, check=True,
    )
    env["GOWORK"] = str(workspace)
    return subprocess.run(
        ["go", command, f"-tags={TAGS}", *args], cwd=BACKEND, env=env,
    ).returncode


def stamp_core_version(args: list[str], version: str) -> list[str]:
    stamp = f"-X {MODULE}/constant.Version={version}"
    result = list(args)
    for i, arg in enumerate(result):
        if arg.startswith("-ldflags="):
            result[i] += " " + stamp
            return result
        if arg == "-ldflags" and i + 1 < len(result):
            result[i + 1] += " " + stamp
            return result
    return [f"-ldflags={stamp}", *result]


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=("build", "test", "vet", "run"))
    parser.add_argument("args", nargs=argparse.REMAINDER, help="arguments passed to Go (relative to backend/)")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="ackwrap-embedded-core-") as directory:
        return run(Path(directory), args.command, args.args or ["./..."])


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"embedded-core: {error}")
