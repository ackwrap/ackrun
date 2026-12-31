#!/usr/bin/env python3
"""Run Go for the Ackwrap backend with the pinned core linked in."""

import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import zipfile


BACKEND = Path(__file__).resolve().parents[1]
ROOT = BACKEND.parent
UPSTREAM = ROOT / "sing-box"
PATCH_DIR = ROOT / "core" / "patches"
MODULE = "github.com/sagernet/sing-box"
TAGS = "with_acme,with_clash_api,with_dhcp,with_gvisor,with_quic,with_utls,with_wireguard"
OPENWRT_TAGS = (
    "with_musl,with_naive_outbound,with_openconnect,with_openvpn,with_tailscale,"
    "netgo,osusergo"
)


def git(repo: Path, *args: str) -> bytes:
    return subprocess.check_output(["git", "-C", str(repo), *args])


def upstream_commit() -> str:
    # Read the gitlink from the index so a staged upstream update can be
    # validated before it is committed. Never archive local source edits.
    entries = git(ROOT, "ls-files", "--stage", "--", UPSTREAM.name).decode().splitlines()
    fields = entries[0].split() if len(entries) == 1 else []
    if len(fields) != 4 or fields[0] != "160000" or fields[2:] != ["0", UPSTREAM.name]:
        raise ValueError("expected a single staged sing-box submodule commit")
    pin = fields[1]
    update = "git submodule update --init sing-box"
    if not (UPSTREAM / ".git").exists():
        raise ValueError(f"sing-box submodule is not initialized; run `{update}`")
    if git(UPSTREAM, "rev-parse", "HEAD").decode().strip() != pin:
        raise ValueError(f"sing-box submodule is not at the pinned commit {pin}; run `{update}`")
    return pin


def prepare(work: Path) -> Path:
    upstream = upstream_commit()

    archive = work / "source.zip"
    git(UPSTREAM, "archive", "--format=zip", f"--output={archive}", upstream)
    source = work / "source"
    with zipfile.ZipFile(archive) as files:
        files.extractall(source)
    series = (PATCH_DIR / "series").read_text(encoding="utf-8").splitlines()
    patches = [name for name in map(str.strip, series) if name and not name.startswith("#")]
    if not patches:
        raise ValueError("core/patches/series is empty")
    for name in patches:
        if Path(name).name != name or not name.endswith(".patch"):
            raise ValueError(f"invalid core patch filename: {name}")
        subprocess.run(["git", "apply", "--", str(PATCH_DIR / name)], cwd=source, check=True)
    print(f"Embedded core: upstream {upstream}, applied {len(patches)} Ackwrap patches", flush=True)
    return source


def cronet_library(env: dict[str, str], tags: str, target: str, arch: str) -> Path:
    # Use the module selected by the patched workspace for this target.
    module = f"github.com/sagernet/cronet-go/lib/{target}_{arch}"
    directory = subprocess.check_output(
        ["go", "list", f"-tags={tags}", "-f", "{{.Dir}}", module], cwd=BACKEND, env=env, text=True,
    ).strip()
    library = Path(directory) / {"windows": "libcronet.dll", "linux": "libcronet.so", "ios": "libcronet.a"}[target]
    if not library.is_file():
        raise ValueError(f"{module} does not provide {library.name}")
    return library


def run(work: Path, command: str, args: list[str], openwrt: bool, desktop: bool = False) -> int:
    env = {**os.environ, "GOWORK": "off"}
    tags = TAGS + (",with_ai" if desktop else "")
    target, arch = subprocess.check_output(["go", "env", "GOOS", "GOARCH"], cwd=BACKEND, env=env, text=True).splitlines()
    dynamic_cronet = desktop and target in ("windows", "linux")
    if openwrt:
        if env.get("GOOS") != "linux" or env.get("GOARCH") not in {"amd64", "arm64"} or env.get("CGO_ENABLED") != "1":
            raise ValueError("--openwrt requires the Linux musl CGO toolchain configured by build.py")
        tags += "," + OPENWRT_TAGS
    elif desktop or target in ("android", "ios"):
        tags += ",with_naive_outbound"
        if dynamic_cronet:
            tags += ",with_purego"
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
    # Windows and Linux load Cronet at run time. An iOS c-archive leaves
    # external libraries to the final Xcode link.
    cronet = None
    if (dynamic_cronet or target == "ios") and command != "vet":
        cronet = cronet_library(env, tags, target, arch)
        if dynamic_cronet and command in ("test", "run"):
            # Go runs a temporary executable outside the installation tree.
            key = "PATH" if target == "windows" else "LD_LIBRARY_PATH"
            env[key] = os.pathsep.join(filter(None, (str(cronet.parent), env.get(key))))
    result = subprocess.run(
        ["go", command, f"-tags={tags}", *args], cwd=BACKEND, env=env,
    )
    if result.returncode == 0 and cronet and (command == "build" or (command == "test" and "-c" in args)):
        for i, arg in enumerate(args):
            if arg == "-o" or arg.startswith("-o="):
                output = BACKEND / (args[i + 1] if arg == "-o" else arg[3:])
                if output.is_dir() or output.is_file():
                    shutil.copyfile(cronet, (output if output.is_dir() else output.parent) / cronet.name)
                break
    return result.returncode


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
    target = parser.add_mutually_exclusive_group()
    target.add_argument("--desktop", action="store_true", help="include the desktop AI gateway and NaiveProxy")
    target.add_argument("--openwrt", action="store_true", help="use the static OpenWrt build profile")
    parser.add_argument("command", choices=("build", "test", "vet", "run"))
    parser.add_argument("args", nargs=argparse.REMAINDER, help="arguments passed to Go (relative to backend/)")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="ackwrap-embedded-core-") as directory:
        return run(Path(directory), args.command, args.args or ["./..."], args.openwrt, args.desktop)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"embedded-core: {error}")
