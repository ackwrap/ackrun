"""Use the OpenWrt musl sysroots matching the pinned Cronet archives."""

import os
import platform
import shlex
import shutil
import subprocess
import tempfile
from pathlib import Path
from typing import NamedTuple


# Match cronet-go's x86_64 and aarch64 OpenWrt build sysroots.
VERSION = "23.05.5"
GCC_VERSION = "12.3.0"
LLVM_VERSION = "20"
DOWNLOAD_ROOTS = (
    "https://downloads.openwrt.org",
    "https://archive.openwrt.org",
    "https://mirror-03.infra.openwrt.org",
)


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


def _matches_checksum(archive: Path, checksum: str) -> bool:
    result = subprocess.run(
        ["sha256sum", "--check", "--strict", "--status"],
        cwd=archive.parent, input=f"{checksum}  {archive.name}\n", text=True,
    )
    return result.returncode == 0


def _toolchain_archive(work: Path, target: Target, filename: str) -> Path:
    cache = os.environ.get("ACKWRAP_OPENWRT_TOOLCHAIN_CACHE")
    directory = Path(cache).expanduser().resolve() if cache else work.resolve()
    directory.mkdir(parents=True, exist_ok=True)
    archive = directory / filename
    if archive.is_file():
        if _matches_checksum(archive, target.sha256):
            print(f"Using verified OpenWrt musl toolchain for {target.package_arch} from cache", flush=True)
            return archive
        print(f"Ignoring cached {filename}: SHA-256 mismatch", flush=True)

    suffix = f"/releases/{VERSION}/targets/{target.path}/{filename}"
    with tempfile.TemporaryDirectory(prefix=".toolchain-", dir=directory) as temporary:
        candidate = Path(temporary) / filename
        for root in DOWNLOAD_ROOTS:
            candidate.unlink(missing_ok=True)
            print(f"Fetching OpenWrt {VERSION} musl toolchain for {target.package_arch} from {root}", flush=True)
            downloaded = subprocess.run([
                "curl", "--fail", "--silent", "--show-error", "--location",
                "--proto", "=https", "--proto-redir", "=https",
                "--connect-timeout", "15", "--max-time", "150",
                "--output", str(candidate), root + suffix,
            ])
            if downloaded.returncode:
                continue
            if not _matches_checksum(candidate, target.sha256):
                print(f"Ignoring archive from {root}: SHA-256 mismatch", flush=True)
                continue
            candidate.replace(archive)
            print(f"Verified SHA-256 for {filename}", flush=True)
            return archive
    raise RuntimeError(f"No OpenWrt source provided a verified toolchain for {target.package_arch}")


def go_environment(work: Path, arch: str) -> dict[str, str]:
    if platform.system() != "Linux" or platform.machine() != "x86_64":
        raise RuntimeError("OpenWrt packaging requires an x86_64 Linux build host (WSL is OK)")
    clang = shutil.which(f"clang-{LLVM_VERSION}")
    lld = shutil.which(f"ld.lld-{LLVM_VERSION}")
    if not clang or not lld:
        raise RuntimeError(f"OpenWrt packaging requires clang-{LLVM_VERSION} and lld-{LLVM_VERSION}")

    target = TARGETS[arch]
    toolchain = f"openwrt-toolchain-{VERSION}-{target.path.replace('/', '-')}_gcc-{GCC_VERSION}_musl.Linux-x86_64"
    archive = _toolchain_archive(work, target, f"{toolchain}.tar.xz")
    subprocess.run(["tar", "--no-same-owner", "-xf", str(archive)], cwd=work, check=True)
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
