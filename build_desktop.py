#!/usr/bin/env python3
"""Build a native desktop application and its managed-service installer."""

import argparse
import hashlib
import os
import platform
import plistlib
import shutil
import subprocess
import tempfile
import urllib.request
import zipfile
from pathlib import Path

from build import ROOT, build_binary, build_frontend, desktop_environment, run
from build_release import VERSION_PATTERN


DESKTOP = ROOT / "desktop"
PACKAGING = ROOT / "packaging"
HOSTS = {"windows": "Windows", "linux": "Linux", "macos": "Darwin"}
ARCHES = {"windows": ("amd64",), "linux": ("amd64",), "macos": ("arm64", "amd64")}
WINTUN_SHA256 = "07c256185d6ee3652e09fa55c0b673e2624b565e02c4b9091c79ca7d2f24ef51"
INNO_ZH_SHA256 = "7d544b9bb1d142cfa11f2e5d3cc8abe2e55f8e066c5124e3772675aa236e1278"


def install_file(source: Path, target: Path, executable: bool = False) -> None:
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(source, target)
    target.chmod(0o755 if executable else 0o644)


def build_client(target: str, arch: str, version: str) -> Path:
    flutter = shutil.which("flutter")
    if not flutter:
        raise RuntimeError("Flutter was not found in PATH")
    run([flutter, "pub", "get"], DESKTOP)
    command = [flutter, "build", target, "--release", "--no-pub", "--build-name", version]
    if target == "macos":
        command.append("--dart-define=ACKWRAP_PACKAGED_MACOS=true")
    run(command, DESKTOP)
    if target == "macos":
        app = DESKTOP / "build/macos/Build/Products/Release/Ackwrap.app"
        cpu = "arm64" if arch == "arm64" else "x86_64"
        run(["lipo", str(app / "Contents/MacOS/Ackwrap"), "-verify_arch", cpu], DESKTOP)
        return app
    if target == "windows":
        return DESKTOP / "build/windows/x64/runner/Release"
    return DESKTOP / "build/linux/x64/release/bundle"


def download_verified(url: str, destination: Path, sha256: str) -> None:
    with urllib.request.urlopen(url, timeout=60) as response, destination.open("wb") as file:
        shutil.copyfileobj(response, file)
    with destination.open("rb") as file:
        if hashlib.file_digest(file, "sha256").hexdigest() != sha256:
            raise RuntimeError(f"{destination.name} failed SHA-256 verification")


def package_windows(backend: Path, client: Path, work: Path, output: Path, version: str) -> None:
    work.mkdir()
    wintun = work / "wintun.zip"
    download_verified("https://www.wintun.net/builds/wintun-0.14.1.zip", wintun, WINTUN_SHA256)
    with zipfile.ZipFile(wintun) as archive:
        for source, name in (("bin/amd64/wintun.dll", "wintun.dll"), ("LICENSE.txt", "Wintun-LICENSE.txt")):
            (work / name).write_bytes(archive.read("wintun/" + source))

    license_notice = work / "Licenses.txt"
    license_sections = [
        ("AI Gateway — Third-party MIT License / AI 网关第三方 MIT 许可证", ROOT / "backend/internal/ai/gateway/AI-Gateway-LICENSE.txt"),
        ("Ackwrap — MIT License / MIT 许可证", ROOT / "LICENSE"),
        ("sing-box — Upstream license notice / 上游许可声明", ROOT / "sing-box" / "LICENSE"),
        ("Wintun — Driver license / 驱动许可", work / "Wintun-LICENSE.txt"),
    ]
    license_notice.write_text(
        "\n\n".join(f"{title}\n\n{path.read_text(encoding='utf-8-sig').strip()}" for title, path in license_sections)
        + "\n",
        encoding="utf-8-sig",
    )

    # Debug and Release share flutter_assets. Only the AOT library belongs in
    # the installer, even when a previous debug build left its kernel behind.
    bundle = work / "panel"
    data = client / "data"
    if not (data / "app.so").is_file():
        raise RuntimeError("Windows release bundle is missing data/app.so")
    shutil.copytree(
        data, bundle / "data",
        ignore=lambda path, _: {"kernel_blob.bin"} if Path(path) == data / "flutter_assets" else set(),
    )
    for path in client.iterdir():
        if path.is_file() and (path.suffix == ".dll" or path.name == "ackwrap_desktop.exe"):
            install_file(path, bundle / path.name)
    if not (bundle / "ackwrap_desktop.exe").is_file() or not (bundle / "flutter_windows.dll").is_file():
        raise RuntimeError("Windows release bundle is incomplete")
    chinese = work / "ChineseSimplified.isl"
    download_verified(
        "https://raw.githubusercontent.com/jrsoftware/issrc/is-6_7_1/Files/Languages/Unofficial/ChineseSimplified.isl",
        chinese, INNO_ZH_SHA256,
    )
    compiler = shutil.which("ISCC") or Path(os.environ["ProgramFiles(x86)"]) / "Inno Setup 6/ISCC.exe"
    run([
        str(compiler), "/Qp", f"/DVersion={version}", f"/DBackend={backend}",
        f"/DCronet={backend.with_name('libcronet.dll')}",
        f"/DDriver={work}", f"/DPanel={bundle}", f"/DOutputDir={output}", f"/DChinese={chinese}",
        f"/DLicenseNotice={license_notice}",
        str(PACKAGING / "windows/Ackwrap.iss"),
    ], ROOT)


def install_hook(source: Path, target: Path, package_format: str) -> None:
    # A package's pre-install hook runs before its files are available.
    # Embed the same transaction into both sides of the upgrade.
    helpers = (PACKAGING / "desktop-upgrade.sh").read_text(encoding="utf-8")
    if package_format in ("deb", "rpm"):
        panel_helpers = ROOT / "backend/internal/service/app_update_panel_linux.sh"
        helpers = panel_helpers.read_text(encoding="utf-8") + "\n" + helpers
    helpers = f"package_format={package_format}\n{helpers}"
    if package_format == "rpm":
        helpers = helpers.replace("%", "%%")
    script = source.read_text(encoding="utf-8").replace("# @upgrade@", helpers)
    target.write_text(script, encoding="utf-8", newline="\n")
    if package_format != "rpm":
        target.chmod(0o755)


def package_linux(backend: Path, client: Path, work: Path, output: Path, version: str) -> None:
    payload = work / "payload"
    source = PACKAGING / "linux"
    install_file(backend, payload / "usr/bin/ackwrap", executable=True)
    install_file(backend.with_name("libcronet.so"), payload / "usr/lib/ackwrap/libcronet.so")
    shutil.copytree(client, payload / "usr/lib/ackwrap/panel", symlinks=True)
    install_file(source / "ackwrap.service", payload / "usr/lib/systemd/system/ackwrap.service")
    install_file(source / "setup-panel-access", payload / "usr/lib/ackwrap/setup-panel-access", executable=True)
    install_file(ROOT / "backend/internal/ai/gateway/AI-Gateway-LICENSE.txt", payload / "usr/share/doc/ackwrap/AI-Gateway-LICENSE.txt")
    install_file(ROOT / "LICENSE", payload / "usr/share/doc/ackwrap/copyright")
    app_id = "com.ackwrap.ackwrap_desktop"
    install_file(source / f"{app_id}.desktop", payload / f"usr/share/applications/{app_id}.desktop")
    marker = payload / "usr/lib/ackwrap/package-format"
    package_version = version.replace("-", "~", 1)
    marker.write_text("rpm\n", encoding="ascii")
    spec = work / "ackwrap.spec"
    install_hook(source / "ackwrap.spec", spec, "rpm")
    run([
        "rpmbuild", "-bb", "--define", f"_topdir {work / 'rpm'}",
        "--define", f"ackwrap_payload {payload}",
        "--define", f"ackwrap_version {package_version}",
        str(spec),
    ], ROOT)
    rpms = list((work / "rpm/RPMS/x86_64").glob("*.rpm"))
    if len(rpms) != 1:
        raise RuntimeError("Expected exactly one Linux x86_64 RPM")
    shutil.copyfile(rpms[0], output / f"ackwrap_{version}_linux_amd64.rpm")

    marker.write_text("deb\n", encoding="ascii")
    control = payload / "DEBIAN"
    control.mkdir()
    (control / "control").write_text(
        (source / "deb/control").read_text(encoding="utf-8").replace("@VERSION@", package_version),
        encoding="utf-8",
    )
    for name in ("preinst", "postinst", "prerm", "postrm"):
        install_hook(source / "deb" / name, control / name, "deb")
    run([
        "dpkg-deb", "--root-owner-group", "--build", str(payload),
        str(output / f"ackwrap_{version}_linux_amd64.deb"),
    ], ROOT)


def package_macos(backend: Path, client: Path, work: Path, output: Path, version: str) -> None:
    payload = work / "payload"
    source = PACKAGING / "macos"
    install_file(backend, payload / "Library/Ackwrap/ackwrap", executable=True)
    install_file(ROOT / "backend/internal/ai/gateway/AI-Gateway-LICENSE.txt", payload / "Library/Ackwrap/AI-Gateway-LICENSE.txt")
    install_file(ROOT / "LICENSE", payload / "Library/Ackwrap/LICENSE")
    install_file(source / "com.ackwrap.service.plist", payload / "Library/LaunchDaemons/com.ackwrap.service.plist")
    shutil.copytree(client, payload / "Applications/Ackwrap.app", symlinks=True)
    if shutil.which("codesign"):
        run(["codesign", "--verify", "--deep", str(payload / "Applications/Ackwrap.app")], ROOT)
    components = work / "components.plist"
    run(["pkgbuild", "--analyze", "--root", str(payload), str(components)], ROOT)
    bundles = plistlib.loads(components.read_bytes())
    for bundle in bundles:
        bundle.update(BundleIsRelocatable=False, BundleIsVersionChecked=False, BundleOverwriteAction="upgrade")
    components.write_bytes(plistlib.dumps(bundles))
    scripts = work / "scripts"
    scripts.mkdir()
    for name in ("preinstall", "postinstall"):
        install_hook(source / name, scripts / name, "pkg")
    run([
        "pkgbuild", "--root", str(payload), "--component-plist", str(components),
        "--scripts", str(scripts), "--identifier", "com.ackwrap.installer",
        "--version", version.split("-", 1)[0], "--install-location", "/", str(output),
    ], ROOT)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--target", required=True, choices=HOSTS)
    parser.add_argument("--arch", required=True, choices=("amd64", "arm64"))
    parser.add_argument("--version", required=True)
    args = parser.parse_args()
    target, arch, version = args.target, args.arch, args.version
    if platform.system() != HOSTS[target] or arch not in ARCHES[target]:
        parser.error(f"{target}/{arch} is not supported on this host")
    if not VERSION_PATTERN.fullmatch(version):
        parser.error("version must be a release version without the v prefix")
    output = ROOT / "dist"
    output.mkdir(exist_ok=True)
    build_frontend()
    client = build_client(target, arch, version.split("-", 1)[0])
    with tempfile.TemporaryDirectory(prefix="ackwrap-package-") as folder:
        work = Path(folder)
        env = {**os.environ, **desktop_environment(target, arch)}
        backend = build_binary(arch, version, work, env, target)
        if target == "linux":
            package_linux(backend, client, work, output, version)
        elif target == "windows":
            package_windows(backend, client, work / "windows", output, version)
        else:
            package_macos(backend, client, work, output / f"ackwrap_{version}_macos_{arch}.pkg", version)


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, subprocess.CalledProcessError) as error:
        raise SystemExit(f"desktop packaging: {error}") from error
