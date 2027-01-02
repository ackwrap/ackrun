#!/usr/bin/env python3
import argparse
import gzip
import io
import os
import shutil
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

from mobile import toolchain as mobile_toolchain
from openwrt import toolchain


ROOT = Path(__file__).resolve().parent
FRONTEND = ROOT / "frontend"
BACKEND = ROOT / "backend"
OPENWRT = ROOT / "openwrt"
NATIVE_BACKEND_GO = [sys.executable, str(BACKEND / "scripts" / "embedded-core.py")]
DESKTOP_GO = [*NATIVE_BACKEND_GO, "--desktop"]
BACKEND_GO = [*NATIVE_BACKEND_GO, "--openwrt"]
NATIVE_TARGETS = {"windows": "windows", "linux": "linux", "macos": "darwin"}


def run(command: list[str], cwd: Path, env: dict[str, str] | None = None) -> None:
    print(f"[{cwd.name}] {' '.join(command)}", flush=True)
    subprocess.run(command, cwd=cwd, env=env, check=True)


def npm_command() -> str:
    command = shutil.which("npm")
    if command is None:
        raise RuntimeError("npm was not found in PATH")
    return command


def build_frontend() -> None:
    npm = npm_command()
    if not (FRONTEND / "node_modules").exists():
        run([npm, "ci"], FRONTEND)
    run([npm, "run", "build"], FRONTEND)


def run_checks(env: dict[str, str], runner: list[str] = BACKEND_GO) -> None:
    for command in ("build", "test", "vet"):
        run([*runner, command, "./..."], BACKEND, env)


def desktop_environment(target: str, arch: str) -> dict[str, str]:
    # Apple platforms link the pinned Cronet archive through the native SDK.
    return {"GOOS": NATIVE_TARGETS[target], "GOARCH": arch, "CGO_ENABLED": "1" if target == "macos" else "0"}


def build_binary(
    arch: str,
    version: str,
    output_dir: Path,
    env: dict[str, str],
    target: str = "openwrt",
) -> Path:
    extension = ".exe" if target == "windows" else ""
    output = output_dir / f"ackwrap-{target}-{arch}{extension}"
    runner = BACKEND_GO if target == "openwrt" else DESKTOP_GO
    run(
        [
            *runner,
            "build",
            "-trimpath",
            "-ldflags=-s -w "
            f"-X github.com/ackwrap/ackrun/internal/buildinfo.Version={version}",
            "-o",
            str(output),
            "./cmd/server",
        ],
        BACKEND,
        env,
    )
    if target == "openwrt":
        toolchain.verify_binary(output, arch)
    else:
        metadata = subprocess.check_output(["go", "version", "-m", str(output)], env=env, text=True)
        settings = {tuple(line.split()) for line in metadata.splitlines() if line.startswith("\tbuild\t")}
        if ("build", f"GOOS={NATIVE_TARGETS[target]}") not in settings or ("build", f"GOARCH={arch}") not in settings:
            raise RuntimeError(f"{output} does not match {target}/{arch}")
    return output


def build_native_backend(args: argparse.Namespace, output_dir: Path) -> None:
    mobile = args.target in mobile_toolchain.TARGETS
    target_env = (
        mobile_toolchain.go_environment(args.target, args.arch)
        if mobile
        else desktop_environment(args.target, args.arch)
    )
    # Mobile serves the management API only. Host-side checks still exercise
    # the browser UI on the build machine.
    if not mobile or args.checks:
        build_frontend()
    env = {**os.environ, "CGO_ENABLED": "1" if sys.platform == "darwin" else "0"}
    if args.checks:
        host_os, host_arch = subprocess.check_output(
            ["go", "env", "GOHOSTOS", "GOHOSTARCH"], env=env, text=True
        ).splitlines()
        run_checks({**env, "GOOS": host_os, "GOARCH": host_arch}, NATIVE_BACKEND_GO if mobile else DESKTOP_GO)
    env.update(target_env)
    if mobile:
        output_dir = output_dir / f"{args.target}-{args.arch}"
    output_dir.mkdir(parents=True, exist_ok=True)
    if mobile:
        mode, filename = mobile_toolchain.TARGETS[args.target]
        library = output_dir / filename
        run(
            [*NATIVE_BACKEND_GO, "build", "-trimpath", f"-buildmode={mode}",
             "-ldflags=-s -w "
             f"-X github.com/ackwrap/ackrun/internal/buildinfo.Version={args.version}",
             "-o", str(library), "./cmd/mobile"],
            BACKEND, env,
        )
        header = library.with_suffix(".h")
        if not library.is_file() or not header.is_file():
            raise RuntimeError("mobile build did not generate the library and C header")
        print(f"Built {library}\nBuilt {header}")
    else:
        print(f"Built {build_binary(args.arch, args.version, output_dir, env, args.target)}")


def executable_path(path: Path) -> bool:
    value = path.as_posix()
    return (
        "/etc/init.d/" in value
        or "/etc/uci-defaults/" in value
        or "/usr/libexec/" in value
        or path.name in {"preinst", "postinst", "prerm", "postrm"}
        or value.endswith("/usr/bin/ackwrap")
    )


def tar_gz_directory(root: Path) -> bytes:
    output = io.BytesIO()
    with gzip.GzipFile(fileobj=output, mode="wb", mtime=0) as compressed:
        with tarfile.open(fileobj=compressed, mode="w") as archive:
            for source in sorted(root.rglob("*")):
                relative = source.relative_to(root).as_posix()
                info = archive.gettarinfo(str(source), arcname=relative)
                info.uid = 0
                info.gid = 0
                info.uname = "root"
                info.gname = "root"
                info.mtime = 0
                info.mode = 0o755 if source.is_dir() or executable_path(source) else 0o644
                if source.is_file():
                    with source.open("rb") as file:
                        archive.addfile(info, file)
                else:
                    archive.addfile(info)
    return output.getvalue()


def write_ipk_archive(path: Path, members: list[tuple[str, bytes]]) -> None:
    # iStoreOS/OpenWrt opkg uses the v0 IPK layout: a gzipped tar containing
    # debian-binary, control.tar.gz, and data.tar.gz.
    with path.open("wb") as file:
        with gzip.GzipFile(fileobj=file, mode="wb", mtime=0) as compressed:
            with tarfile.open(fileobj=compressed, mode="w") as archive:
                for name, data in members:
                    info = tarfile.TarInfo(name)
                    info.size = len(data)
                    info.uid = 0
                    info.gid = 0
                    info.uname = "root"
                    info.gname = "root"
                    info.mtime = 0
                    info.mode = 0o644
                    archive.addfile(info, io.BytesIO(data))


def package_control(
    name: str,
    version: str,
    architecture: str,
    depends: str,
    description: str,
) -> str:
    return "\n".join(
        [
            f"Package: {name}",
            f"Version: {version}",
            f"Architecture: {architecture}",
            f"Depends: {depends}",
            "Maintainer: Ackwrap",
            "Section: net",
            "Priority: optional",
            "X-Ackwrap-Runtime: ackwrap-embedded-v1",
            f"Description: {description}",
            "",
        ]
    )


def build_ipk(
    output: Path,
    data_root: Path,
    control_text: str,
    scripts_dir: Path | None = None,
    conffiles: list[str] | None = None,
) -> None:
    with tempfile.TemporaryDirectory(prefix="ackwrap-control-") as temp:
        control_root = Path(temp)
        (control_root / "control").write_text(control_text, encoding="utf-8", newline="\n")
        if scripts_dir and scripts_dir.exists():
            for script in scripts_dir.iterdir():
                if script.is_file():
                    shutil.copy2(script, control_root / script.name)
        if conffiles:
            (control_root / "conffiles").write_text(
                "\n".join(conffiles) + "\n", encoding="utf-8", newline="\n"
            )
        write_ipk_archive(
            output,
            [
                ("debian-binary", b"2.0\n"),
                ("control.tar.gz", tar_gz_directory(control_root)),
                ("data.tar.gz", tar_gz_directory(data_root)),
            ],
        )


def build_openwrt_packages(
    binary: Path, arch: str, version: str, output_dir: Path
) -> list[Path]:
    package_arch = toolchain.TARGETS[arch].package_arch
    package_version = f"{version}-1"
    for pattern in ("luci-app-ackwrap_*.ipk", "app-meta-ackwrap_*.ipk"):
        for stale_package in output_dir.glob(pattern):
            stale_package.unlink()
    with tempfile.TemporaryDirectory(prefix="ackwrap-openwrt-") as temp:
        staging = Path(temp)

        package_root = staging / "ackwrap"
        shutil.copytree(OPENWRT / "core", package_root)
        shutil.copytree(OPENWRT / "luci", package_root, dirs_exist_ok=True)
        shutil.copytree(OPENWRT / "meta", package_root, dirs_exist_ok=True)

        # LuCI's template parser rejects CRLF emitted by Windows checkouts.
        for source in (package_root / "usr" / "lib" / "lua" / "luci").rglob("*"):
            if source.is_file() and source.suffix in {".lua", ".htm"}:
                source.write_text(
                    source.read_text(encoding="utf-8"), encoding="utf-8", newline="\n"
                )

        binary_target = package_root / "usr" / "bin" / "ackwrap"
        binary_target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(binary, binary_target)

        template = package_root / "usr" / "lib" / "opkg" / "meta" / "ackwrap.json.in"
        rendered = template.with_suffix("")
        rendered.write_text(
            template.read_text(encoding="utf-8").replace("@VERSION@", version),
            encoding="utf-8",
            newline="\n",
        )
        template.unlink()
        icon_target = package_root / "www" / "luci-static" / "resources" / "app-icons" / "ackwrap.png"
        icon_target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(FRONTEND / "public" / "favicon.png", icon_target)

        output = output_dir / f"ackwrap_{package_version}_{package_arch}.ipk"
        build_ipk(
            output,
            package_root,
            package_control(
                "ackwrap",
                package_version,
                package_arch,
                "libc, ca-bundle, kmod-tun, firewall4, luci-base, luci-compat, "
                "kmod-nfnetlink-queue, kmod-nft-queue, ip-full, kmod-nft-tproxy",
                "Ackwrap sing-box management service with LuCI and iStoreOS integration.",
            ),
            OPENWRT / "control" / "ackwrap",
            ["/etc/config/ackwrap"],
        )
    return [output]


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Build Ackwrap for OpenWrt, a native desktop, or an embedded mobile backend."
    )
    parser.add_argument(
        "--target",
        choices=("openwrt", *NATIVE_TARGETS, *mobile_toolchain.TARGETS),
        default="openwrt",
    )
    parser.add_argument("--arch", choices=tuple(toolchain.TARGETS), default="amd64")
    parser.add_argument("--output-dir", type=Path, default=ROOT / "dist")
    parser.add_argument("--version", default="1.6.9")
    checks = parser.add_mutually_exclusive_group()
    checks.add_argument("--checks", action="store_true", help="run backend build, test, and vet before packaging")
    checks.add_argument("--skip-checks", dest="checks", action="store_false", help="skip backend checks")
    parser.set_defaults(checks=None)
    args = parser.parse_args()
    if args.checks is None:
        args.checks = args.target != "openwrt"
    return args


def main() -> None:
    args = parse_args()
    if shutil.which("go") is None:
        raise RuntimeError("go was not found in PATH")
    output_dir = args.output_dir.resolve()
    if args.target != "openwrt":
        build_native_backend(args, output_dir)
        return
    with tempfile.TemporaryDirectory(prefix="ackwrap-openwrt-toolchain-") as directory:
        work = Path(directory)
        env = toolchain.go_environment(work, args.arch)
        build_frontend()
        if args.checks:
            # The test binaries execute on the Linux x86_64 build host.
            check_env = env if args.arch == "amd64" else toolchain.go_environment(work, "amd64")
            run_checks(check_env)
        output_dir.mkdir(parents=True, exist_ok=True)
        binary = build_binary(args.arch, args.version, output_dir, env)
    print(f"Built {binary}")
    for package in build_openwrt_packages(binary, args.arch, args.version, output_dir):
        print(f"Built {package}")


if __name__ == "__main__":
    main()
