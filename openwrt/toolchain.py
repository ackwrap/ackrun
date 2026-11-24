"""Use the OpenWrt musl sysroots matching the pinned Cronet archives."""

import os
import platform
import shlex
import shutil
import subprocess
from pathlib import Path
from typing import NamedTuple


# Match cronet-go's x86_64 and aarch64 OpenWrt build sysroots.
VERSION = "23.05.5"
GCC_VERSION = "12.3.0"
LLVM_VERSION = "20"


class Target(NamedTuple):
    path: str
    package_arch: str
    cpu: str
    sha256: str


TARGETS = {
    "amd64": Target(
        "x86/64", "x86_64", "x86_64",
        "f1122c80bbfb791e9347aa87c3e9643f260357ab8e30e8082b79990f968c2c73",
    ),
    "arm64": Target(
        "armsr/armv8", "aarch64_generic", "aarch64",
        "917bc1d5f86edb58b4044826f5de68983e7f6f7c81dbbe2c73066e4c90db14e9",
    ),
}


def go_environment(work: Path, arch: str) -> dict[str, str]:
    if platform.system() != "Linux" or platform.machine() != "x86_64":
        raise RuntimeError("OpenWrt packaging requires an x86_64 Linux build host (WSL is OK)")
    clang = shutil.which(f"clang-{LLVM_VERSION}")
    lld = shutil.which(f"ld.lld-{LLVM_VERSION}")
    if not clang or not lld:
        raise RuntimeError(f"OpenWrt packaging requires clang-{LLVM_VERSION} and lld-{LLVM_VERSION}")

    target = TARGETS[arch]
    toolchain = f"openwrt-toolchain-{VERSION}-{target.path.replace('/', '-')}_gcc-{GCC_VERSION}_musl.Linux-x86_64"
    archive = f"{toolchain}.tar.xz"
    url = f"https://downloads.openwrt.org/releases/{VERSION}/targets/{target.path}/{archive}"
    print(f"Fetching OpenWrt {VERSION} musl toolchain for {target.package_arch}", flush=True)
    subprocess.run(
        ["curl", "--fail", "--silent", "--show-error", "--location", "--proto", "=https",
         "--retry", "2", "--retry-max-time", "300", "--max-time", "150", "--output", archive, url],
        cwd=work,
        check=True,
    )
    subprocess.run(
        ["sha256sum", "--check", "--strict"], cwd=work, input=f"{target.sha256}  {archive}\n",
        text=True, check=True,
    )
    subprocess.run(["tar", "--no-same-owner", "-xf", archive], cwd=work, check=True)
    sysroot = work / toolchain / f"toolchain-{target.package_arch}_gcc-{GCC_VERSION}_musl"
    # Select LLD explicitly. LLD 18 can silently omit Cronet's compact ELF
    # relocations (CREL) and emit a static binary that fails at runtime.
    return {
        **os.environ,
        "GOOS": "linux",
        "GOARCH": arch,
        "CGO_ENABLED": "1",
        "CC": shlex.join([
            clang, f"--target={target.cpu}-openwrt-linux-musl", f"--sysroot={sysroot}", f"--gcc-toolchain={sysroot}",
        ]),
        "CGO_LDFLAGS": shlex.join([f"--ld-path={lld}"]),
        **({"GOAMD64": "v1"} if arch == "amd64" else {"GOARM64": "v8.0"}),
    }


def verify_binary(binary: Path, arch: str) -> None:
    headers = subprocess.check_output(
        ["readelf", "-W", "-h", "-l", str(binary)], text=True, env={**os.environ, "LC_ALL": "C"},
    )
    machine = {"amd64": "Advanced Micro Devices X86-64", "arm64": "AArch64"}[arch]
    lines = headers.splitlines()
    fields = {}
    for line in lines:
        key, sep, value = line.partition(":")
        if sep:
            fields[key.strip()] = value.strip()
    if (
        fields.get("Class") != "ELF64"
        or fields.get("Machine") != machine
        or not fields.get("Type", "").startswith("EXEC ")
        or any(line.lstrip().startswith(("INTERP ", "DYNAMIC ")) for line in lines)
    ):
        raise RuntimeError(f"{binary} is not a static {arch} ELF executable")
