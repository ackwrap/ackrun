#!/usr/bin/env python3
"""Build an unsigned arm64 Xcode archive or a locally signed Ad Hoc IPA."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time
import zipfile


MOBILE = Path(__file__).resolve().parent
ROOT = MOBILE.parent
IOS = MOBILE / "ios"
DESKTOP = ROOT / "desktop"
CACHE = IOS / "build" / "adhoc"
LIB = IOS / "Artifacts" / "ios-arm64"
SWIFT = MOBILE / "build" / "ios" / "SwiftPackages"
APP = "org.ackwrap.mobile"
PROFILE_BUNDLES = {
    "Ackwrap": APP,
    "AckwrapTunnel": APP + ".tunnel",
    "AckwrapWidgets": APP + ".widgets",
}


def output(*cmd, cwd=ROOT):
    return subprocess.check_output(cmd, cwd=cwd, text=True).strip()


def run(label, cmd, cwd=ROOT):
    log = CACHE / (label + ".log")
    print(f"[{label}] building", flush=True)
    start = time.monotonic()
    with log.open("w") as stream:
        result = subprocess.run(cmd, cwd=cwd, stdout=stream, stderr=subprocess.STDOUT)
    if result.returncode:
        raise RuntimeError(f"{label} failed. See {log}")
    print(f"[{label}] {time.monotonic() - start:.1f}s", flush=True)


def fingerprint(settings, inputs):
    digest = hashlib.sha256(json.dumps(settings, sort_keys=True).encode())
    for path in sorted(inputs):
        digest.update(os.fsencode(path))
        digest.update(hashlib.sha256(path.read_bytes()).digest())
    return digest.hexdigest()


def cached(label, key, products, build, *, check_contents=False):
    # A failed build can leave partially updated outputs. Never reuse its stamp.
    stamp = CACHE / (label + ".sha256")
    def signature():
        return fingerprint(key, products) if check_contents else key

    if stamp.is_file() and all(
        path.is_file() and path.stat().st_size for path in products
    ) and stamp.read_text() == signature():
        print(f"[{label}] reused", flush=True)
        return
    stamp.unlink(missing_ok=True)
    build()
    for path in products:
        if not path.is_file() or not path.stat().st_size:
            raise RuntimeError(f"Missing build product: {path}")
    stamp.write_text(signature())


def backend(version, sdk):
    pin = output("git", "rev-parse", ":sing-box")
    if pin != output("git", "rev-parse", "HEAD", cwd=ROOT / "sing-box"):
        raise RuntimeError("Initialize sing-box at the indexed revision first")
    paths = [ROOT / "build.py", ROOT / "openwrt/toolchain.py", MOBILE / "toolchain.py"]
    for module in ("backend", "acktier"):
        paths.extend(ROOT / module / f for f in ("go.mod", "go.sum"))
    for folder in ("backend/cmd/mobile", "backend/internal", "backend/scripts",
                   "core/patches", "acktier/internal", "acktier/pkg", "acktier/third_party"):
        for path in (ROOT / folder).rglob("*"):
            if path.is_file() and "__pycache__" not in path.parts and not path.is_relative_to(
                ROOT / "backend/internal/webui/dist"
            ):
                paths.append(path)
    go = output("go", "env", "GOVERSION", "GOFLAGS", "GOARM64", cwd=ROOT / "backend")
    key = fingerprint([version, pin, go, sdk], paths)
    products = [LIB / name for name in ("libackwrap.a", "libackwrap.h", "libcronet.a")]
    cached("core", key, products, lambda: run("core", [
        sys.executable, ROOT / "build.py", "--target", "ios", "--arch", "arm64",
        "--skip-checks", "--version", version, "--output-dir", LIB.parent,
    ]), check_contents=True)


def flutter(sdk, offline):
    packages = [MOBILE, DESKTOP, ROOT / "packages/ackwrap_ui", ROOT / "acktier/apps/acktier"]
    manifests = [p / "pubspec.yaml" for p in packages]
    manifests.extend(p / "pubspec.lock" for p in (MOBILE, DESKTOP))
    version = output("flutter", "--version", "--machine")
    tools = [sdk, str(MOBILE), shutil.which("flutter"), version,
             os.getenv("PUB_CACHE"), os.getenv("PUB_HOSTED_URL")]
    key = fingerprint(tools, manifests)
    env = IOS / "Flutter/ephemeral/flutter_native_integration.env"
    config = IOS / "Flutter/Generated.xcconfig"
    # Flutter uses the xcconfig timestamp to decide whether to recreate the
    # companion env, even when only the ephemeral directory was removed.
    exported = env.read_text().splitlines() if env.is_file() else []
    sdk_root = json.loads(version)["flutterRoot"]
    if f"FLUTTER_ROOT={sdk_root}" not in exported or f"FLUTTER_APPLICATION_PATH={MOBILE}" not in exported:
        if config.is_file() and config.read_text().startswith("// This is a generated file"):
            config.unlink()
        (CACHE / "swift-package.sha256").unlink(missing_ok=True)
    pub = ["flutter", "pub", "get", "--enforce-lockfile"]
    if offline:
        pub.append("--offline")
    for package in (DESKTOP, MOBILE):
        cached("pub-" + package.name, key, [package / ".dart_tool/package_config.json"],
               lambda: run("pub-" + package.name, pub, package))
    locales = DESKTOP / "lib/l10n"
    cached("l10n", fingerprint(key, [DESKTOP / "l10n.yaml", *locales.glob("*.arb")]),
           [locales / "generated/app_localizations.dart"],
           lambda: run("l10n", ["flutter", "gen-l10n"], DESKTOP))
    # Only bootstrap SwiftPM and native plugins here. Xcode's assemble phase
    # rebuilds the current Dart sources and assets for the iPhone target.
    products = [
        SWIFT / "FlutterNativeIntegration/Package.swift",
        SWIFT / "Scripts/flutter_integration.sh",
        SWIFT / "Scripts/FlutterAssembleInputs.xcfilelist",
        SWIFT / "FlutterNativeIntegration/Release/Frameworks/Flutter.xcframework/Info.plist",
        SWIFT / "FlutterNativeIntegration/Release/Frameworks/App.xcframework/Info.plist",
        env,
    ]
    cached("swift-package", key, products, lambda: run("swift-package", [
        "flutter", "build", "swift-package", "--platform", "ios", "--build-mode",
        "release", "--no-codesign", "--no-pub",
    ], MOBILE))


def project(options):
    # Keep machine-specific signing settings in the ignored build directory.
    base = {
        "DEVELOPMENT_TEAM": options["teamID"],
        "CODE_SIGN_STYLE": "Manual",
        "CODE_SIGN_IDENTITY": options.get("signingCertificate", "Apple Distribution"),
    }
    targets = {}
    for name, bundle in (*PROFILE_BUNDLES.items(), ("AckwrapCore", None)):
        settings = dict(base)
        if bundle:
            settings["PROVISIONING_PROFILE_SPECIFIER"] = options["provisioningProfiles"][bundle]
        if name == "Ackwrap":
            settings["FLUTTER_APPLICATION_PATH"] = str(MOBILE)
            settings["ENABLE_USER_SCRIPT_SANDBOXING"] = "NO"
        targets[name] = {"settings": {"base": settings}}
    spec = CACHE / "signing.yml"
    spec.write_text(json.dumps({"include": ["project.yml"], "targets": targets}))
    cache = CACHE / "xcodegen.cache"
    if not (IOS / "Ackwrap.xcodeproj/project.pbxproj").is_file():
        cache.unlink(missing_ok=True)
    run("project", ["xcodegen", "generate", "--spec", spec, "--project-root", IOS,
                    "--project", IOS, "--use-cache", "--cache-path", cache], IOS)


def verify(app, version, number, team):
    core = app / "Frameworks/AckwrapCore.framework/AckwrapCore"
    if not core.is_file() or not (app / "Frameworks/App.framework/App").is_file():
        raise RuntimeError("Missing core or Flutter application")
    devices = None
    groups = None
    for name, bundle in PROFILE_BUNDLES.items():
        target = app if bundle == APP else app / "PlugIns" / f"{name}.appex"
        info = plistlib.loads((target / "Info.plist").read_bytes())
        if info.get("MinimumOSVersion") != "18.0":
            raise RuntimeError(f"Expected iOS 18.0 deployment target in {target.name}")
        if (info["CFBundleIdentifier"], info["CFBundleShortVersionString"], info["CFBundleVersion"]) != (
            bundle, version, str(number)
        ):
            raise RuntimeError(f"Unexpected version or bundle ID in {target.name}")
        if info.get("CFBundleExecutable") != name or not (target / name).is_file():
            raise RuntimeError(f"Missing or unexpected executable in {target.name}")
        point = info.get("NSExtension", {}).get("NSExtensionPointIdentifier")
        if name == "AckwrapWidgets" and point != "com.apple.widgetkit-extension":
            raise RuntimeError("Expected a WidgetKit extension in AckwrapWidgets.appex")
        if team is None:
            if name == "AckwrapTunnel" and point != "com.apple.networkextension.packet-tunnel":
                raise RuntimeError("Expected a VPN extension in AckwrapTunnel.appex")
            if (target / "_CodeSignature").exists() or "LC_CODE_SIGNATURE" in output("otool", "-l", target / name):
                raise RuntimeError(f"Unexpected signature in {target.name}")
            continue
        profile = plistlib.loads(subprocess.check_output([
            "security", "cms", "-D", "-i", target / "embedded.mobileprovision",
        ]))
        allowed = set(profile.get("ProvisionedDevices", []))
        signed = plistlib.loads(subprocess.check_output(
            ["codesign", "-d", "--entitlements", ":-", target], stderr=subprocess.DEVNULL,
        ))
        shared = set(signed.get("com.apple.security.application-groups", []))
        extensions = signed.get("com.apple.developer.networking.networkextension", [])
        if (not allowed or (devices is not None and allowed != devices)
                or team not in profile["TeamIdentifier"] or profile["Entitlements"].get("get-task-allow")
                or profile["ExpirationDate"].replace(tzinfo=timezone.utc) <= datetime.now(timezone.utc)
                or signed.get("get-task-allow")
                or (name != "AckwrapWidgets" and "packet-tunnel-provider" not in extensions)
                or info.get("AckwrapAppGroup") not in shared or (groups is not None and shared != groups)
                or not shared.issubset(profile["Entitlements"].get("com.apple.security.application-groups", []))
                or not signed.get("application-identifier", "").endswith("." + bundle)
                or signed.get("application-identifier") != profile["Entitlements"]["application-identifier"]):
            raise RuntimeError(f"Check the Ad Hoc profiles for {target.name}")
        devices = allowed
        groups = shared
    if team is not None:
        run("signature", ["codesign", "--verify", "--strict", "--deep", app])
    for path in app.rglob("*"):
        if not path.is_file() or path.is_symlink():
            continue
        with path.open("rb") as f:
            magic = f.read(4).hex()
        if magic in ("cffaedfe", "cefaedfe", "feedfacf", "feedface", "cafebabe", "cafebabf"):
            if output("lipo", "-archs", path) != "arm64":
                raise RuntimeError(f"Unexpected architecture in {path.name}")


def unsigned_archive(version, number, destination, command):
    # Regenerate from the public spec. A later Ad Hoc build must regenerate too.
    (CACHE / "xcodegen.cache").unlink(missing_ok=True)
    run("project", ["xcodegen", "generate", "--spec", "project.yml"], IOS)
    with tempfile.TemporaryDirectory(dir=destination.parent) as tmp:
        archive = Path(tmp) / "Ackwrap.xcarchive"
        run("archive", [
            *command, "-archivePath", archive, f"FLUTTER_APPLICATION_PATH={MOBILE}",
            "ENABLE_USER_SCRIPT_SANDBOXING=NO", "CODE_SIGNING_ALLOWED=NO",
            "CODE_SIGNING_REQUIRED=NO", "CODE_SIGN_IDENTITY=", "DEVELOPMENT_TEAM=",
            "archive",
        ], IOS)
        props = plistlib.loads((archive / "Info.plist").read_bytes())["ApplicationProperties"]
        if (props.get("ApplicationPath") != "Applications/Ackwrap.app"
                or props.get("SigningIdentity") or props.get("Team")):
            raise RuntimeError("Expected an unsigned Ackwrap application archive")
        if any(p.suffix.lower() in {".mobileprovision", ".provisionprofile", ".p12", ".p8", ".pfx", ".cer", ".key"}
               for p in archive.rglob("*")):
            raise RuntimeError("Unexpected signing material in Xcode archive")
        verify(archive / "Products/Applications/Ackwrap.app", version, number, None)
        package = Path(tmp) / destination.name
        run("zip", ["ditto", "-c", "-k", "--norsrc", "--keepParent", archive, package])
        with zipfile.ZipFile(package) as zipped:
            if "Ackwrap.xcarchive/Info.plist" not in zipped.namelist() or zipped.testzip() is not None:
                raise RuntimeError("Invalid Xcode archive ZIP")
        os.link(package, destination)


def package(version, number, destination, options):
    derived = CACHE / ("ArchiveDerivedData" if options is None else "DerivedData")
    command = [
        "xcodebuild", "-project", "Ackwrap.xcodeproj", "-scheme", "Ackwrap",
        "-configuration", "Release", "-destination", "generic/platform=iOS",
        "-derivedDataPath", derived, "-disableAutomaticPackageResolution", "ARCHS=arm64",
        f"MARKETING_VERSION={version}", f"CURRENT_PROJECT_VERSION={number}",
    ]
    if options is None:
        unsigned_archive(version, number, destination, command)
        return
    project(options)
    run("xcode", [*command, "build"], IOS)

    # Xcode has already signed the app, extensions and frameworks for Ad Hoc.
    # Package the signed Release product without a clean archive or re-signing.
    product = derived / "Build/Products/Release-iphoneos/Ackwrap.app"
    with tempfile.TemporaryDirectory(dir=destination.parent) as tmp:
        payload = Path(tmp) / "Payload"
        payload.mkdir()
        app = payload / product.name
        run("copy", ["ditto", "--norsrc", product, app])
        verify(app, version, number, options["teamID"])
        ipa = Path(tmp) / "Ackwrap.ipa"
        run("ipa", ["ditto", "-c", "-k", "--norsrc", "--keepParent", payload, ipa])
        # Publish a completed file atomically without clobbering another build.
        os.link(ipa, destination)


def signing_options(path):
    options = plistlib.loads(path.read_bytes())
    if options["method"] not in ("ad-hoc", "release-testing") or options["signingStyle"] != "manual":
        raise ValueError("Expected manual Ad Hoc signing settings")
    profiles = options.get("provisioningProfiles", {})
    for bundle in PROFILE_BUNDLES.values():
        if not profiles.get(bundle, "").strip():
            raise ValueError(f"Missing Ad Hoc profile for {bundle} in provisioningProfiles")
    if not options["teamID"].strip():
        raise ValueError("Expected a signing team in ExportOptions.plist")
    return options


def build(args):
    start = time.monotonic()
    version_line = (MOBILE / "pubspec.yaml").read_text()
    match = re.search(r"^version:\s*(\d+\.\d+\.\d+)\+(\d+)\s*$", version_line, re.M)
    if not match:
        raise ValueError("Expected version: x.y.z+number in mobile/pubspec.yaml")
    folder = args.output_dir.expanduser().resolve()
    folder.mkdir(parents=True, exist_ok=True)
    number = args.build_number
    if args.unsigned_archive is not None:
        options = None
        version = args.unsigned_archive
        if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?", version):
            raise ValueError("Expected a release version without the v prefix")
        if number is None:
            number = int(match[2])
        destination = folder / f"ackwrap_{version}_ios_arm64_unsigned.xcarchive.zip"
    else:
        options = signing_options(args.export_options)
        version = match[1]
        prefix = f"Ackwrap-{version}-iOS-Flutter-Build"
        previous = [int(m[1]) for p in folder.glob(f"{prefix}*-AdHoc.ipa")
                    if (m := re.fullmatch(r"(\d+)-AdHoc\.ipa", p.name[len(prefix):]))]
        if number is None:
            number = max([int(match[2]), *previous]) + 1
        destination = folder / f"{prefix}{number}-AdHoc.ipa"
    if number < 1:
        raise ValueError("Build number must be positive")
    if destination.exists():
        raise FileExistsError(destination)
    print(f"Ackwrap {version} Build {number} · iPhone arm64", flush=True)
    sdk = [output("xcodebuild", "-version"), output("xcrun", "--sdk", "iphoneos", "--show-sdk-path")]
    with ThreadPoolExecutor(max_workers=2) as pool:
        core = pool.submit(backend, version, sdk)
        flutter(sdk, args.offline)
        core.result()
    package(version.split("-", 1)[0], number, destination, options)
    print(f"Verified {destination} in {time.monotonic() - start:.1f}s")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--export-options", type=Path, help="Local manual Ad Hoc ExportOptions.plist")
    mode.add_argument("--unsigned-archive", metavar="VERSION", help="Create an unsigned .xcarchive.zip")
    parser.add_argument("--build-number", type=int, help="Override the archive or Ad Hoc build number")
    parser.add_argument("--output-dir", type=Path, default=Path.home() / "Downloads")
    parser.add_argument("--offline", action="store_true", help="Use the local Flutter package cache")
    args = parser.parse_args()
    if sys.platform != "darwin":
        parser.error("This build requires macOS and Xcode")
    import fcntl

    os.umask(0o077)
    CACHE.mkdir(parents=True, exist_ok=True)
    with (CACHE / "build.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            parser.error("Another iOS build is running in this checkout")
        build(args)


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, KeyError, subprocess.CalledProcessError) as exc:
        sys.exit(f"iOS build failed: {exc}")
