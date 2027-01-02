"""SDK configuration for the Android and iOS C ABI artifacts."""

import os
import platform
import shlex
import shutil
import subprocess
from pathlib import Path


TARGETS = {
    "android": ("c-shared", "libackwrap.so"),
    "ios": ("c-archive", "libackwrap.a"),
}


def go_environment(target: str, arch: str) -> dict[str, str]:
    normalized = "amd64" if arch == "x64" else arch
    env = {"GOOS": target, "GOARCH": normalized, "CGO_ENABLED": "1"}
    if target == "ios":
        if normalized != "arm64":
            raise RuntimeError("iOS device builds require --arch arm64")
        xcrun = shutil.which("xcrun")
        if not xcrun:
            raise RuntimeError("iOS device builds require Xcode and the iPhoneOS SDK on macOS")
        cc = subprocess.check_output([xcrun, "--sdk", "iphoneos", "--find", "clang"], text=True).strip()
        sdk = subprocess.check_output([xcrun, "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()
        # The iPhoneOS sysroot alone still targets x86_64 on an Intel Mac.
        target_flag = "--target=arm64-apple-ios18.0"
        flags = shlex.join(["-isysroot", sdk])
        return {
            **env, "CC": shlex.join([cc, target_flag]), "CXX": shlex.join([cc + "++", target_flag]),
            "CGO_CFLAGS": flags, "CGO_CXXFLAGS": flags, "CGO_LDFLAGS": flags,
        }

    cpu_map = {"amd64": "x86_64", "arm64": "aarch64"}
    if normalized not in cpu_map:
        raise RuntimeError("Android builds only support arm64 and x64 (amd64)")
    ndk = os.environ.get("ANDROID_NDK_HOME")
    if not ndk:
        raise RuntimeError("Set ANDROID_NDK_HOME to an installed Android NDK")
    host = {"Windows": "windows-x86_64", "Linux": "linux-x86_64", "Darwin": "darwin-x86_64"}[platform.system()]
    binary = "clang.exe" if platform.system() == "Windows" else "clang"
    clang = Path(ndk).resolve() / "toolchains" / "llvm" / "prebuilt" / host / "bin" / binary
    if not clang.is_file():
        raise RuntimeError(f"Android NDK clang not found at {clang}")
    cpu = cpu_map[normalized]
    return {**env, "CC": shlex.join([clang.as_posix(), f"--target={cpu}-linux-android29"])}
