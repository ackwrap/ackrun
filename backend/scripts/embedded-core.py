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
OPENWRT_TAGS = "with_musl,with_naive_outbound,netgo,osusergo"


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


def run(work: Path, command: str, args: list[str], openwrt: bool) -> int:
    env = {**os.environ, "GOWORK": "off"}
    tags = TAGS
    if openwrt:
        if env.get("GOOS") != "linux" or env.get("GOARCH") not in {"amd64", "arm64"} or env.get("CGO_ENABLED") != "1":
            raise ValueError("--openwrt requires the Linux musl CGO toolchain configured by build.py")
        tags += "," + OPENWRT_TAGS
    source = prepare(work)
    if command != "vet":
        backend_module = json.loads(subprocess.check_output(
            ["go", "mod", "edit", "-json"], cwd=BACKEND, env=env,
        ))
        version = next(dep["Version"] for dep in backend_module["Require"] if dep["Path"] == MODULE)
        ldflags = f"-X {MODULE}/constant.Version={version.removeprefix('v')}"
        if openwrt:
            ldflags += " -linkmode=external -extldflags=-static"
        args = append_link_flags(args, ldflags)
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
        ["go", command, f"-tags={tags}", *args], cwd=BACKEND, env=env,
    ).returncode


def append_link_flags(args: list[str], flags: str) -> list[str]:
    result = list(args)
    for i, arg in enumerate(result):
        if arg.startswith("-ldflags="):
            result[i] += " " + flags
            return result
        if arg == "-ldflags" and i + 1 < len(result):
            result[i + 1] += " " + flags
            return result
    return [f"-ldflags={flags}", *result]


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--openwrt", action="store_true", help="use the static NaiveProxy build profile")
    parser.add_argument("command", choices=("build", "test", "vet", "run"))
    parser.add_argument("args", nargs=argparse.REMAINDER, help="arguments passed to Go (relative to backend/)")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="ackwrap-embedded-core-") as directory:
        return run(Path(directory), args.command, args.args or ["./..."], args.openwrt)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"embedded-core: {error}")
