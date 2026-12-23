"""Run the generated Debian, RPM and macOS hooks in temporary trees with fake services."""
from pathlib import Path
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from build_desktop import install_hook

SHELL = shutil.which("sh")

MOCKS = r"""
record() { echo "$*" >> commands; }
sleep() { :; }
id() { [ "$1" = -nu ] && [ "$2" = 1000 ] && echo testuser; }
timeout() { record "$@"; [ ! -e launch_failure ]; }
mock_signal() { record panel "$2"; rm -f tray proc/777/exe; }
ps() {
  if [ -f tray ]; then
    case "$*" in *uid=*) owner=1000 ;; *) owner=777 ;; esac
    echo "$owner ./Applications/Ackwrap.app/Contents/MacOS/Ackwrap"
  fi
}
systemctl() {
  case "$1" in
    is-active) [ -e active ] ;;
    is-enabled) echo enabled ;;
    show) echo 999 ;;
    stop) record stop; rm -f active run/ackwrap-panel/management.sock ;;
    start)
      record start
      touch active
      if [ ! -f fail ] || grep -q old usr/bin/ackwrap; then
        touch run/ackwrap-panel/management.sock
      fi ;;
    *) record "$@" ;;
  esac
}
deb_systemd_invoke() { systemctl "$@"; }
deb_systemd_helper() { record "$@"; }
launchctl() {
  case "$1" in
    print) [ -e active ] && echo 'pid = 123' ;;
    bootout) record stop; rm -f active ;;
    bootstrap) record start; touch active ;;
    *) record "$@" ;;
  esac
}
lsof() { [ -f active ]; }
curl() { if [ -f fail ]; then echo 503; else echo 401; fi; }
install() { :; }
stat() { echo 0; }
SUDO_UID=0
"""

@unittest.skipUnless(SHELL, "requires a POSIX shell")
class UpgradeTests(unittest.TestCase):
    def hook(self, name, *args, success=True):
        pkg = self.package
        if pkg == "rpm":
            source = ROOT / "packaging/linux/ackwrap.spec"
        elif pkg == "deb":
            source = ROOT / "packaging/linux/deb" / name
        else:
            source = ROOT / "packaging/macos" / name
        dest = self.root / "generated"
        install_hook(source, dest, pkg)
        script = dest.read_text(encoding="utf8")
        if pkg == "rpm":
            script = script.split(f"\n%{name}\n", 1)[1].split("\n%", 1)[0].replace("%%", "%")
        self.assertNotIn("# @upgrade@", script)
        # Pass the exact LF bytes that the native package manager will read.
        subprocess.run([SHELL, "-n"], input=script.encode(), check=True)
        for base in ("usr", "var", "run", "proc", "Applications", "Library"):
            script = script.replace(f"/{base}/", f"./{base}/")
        script = script.replace("deb-systemd-invoke", "deb_systemd_invoke").replace("deb-systemd-helper", "deb_systemd_helper")
        script = script.replace("kill -TERM", "mock_signal").replace("-S ", "-f ")
        if os.name == "nt":
            # Git Bash cannot apply POSIX ownership/modes to NTFS fixtures.
            script = script.replace("mkdir -m 700", "mkdir").replace("cp -pR", "cp -R")
            script = script.replace("-x ", "-f ")
        script = script.replace("\n  ./usr/lib/ackwrap/setup-panel-access\n", "\n  record access\n")
        script = script.replace("mock_signal \"$pid\"", "mock_signal -TERM \"$pid\"")
        proc = subprocess.run([SHELL, "-s", "--", *args], cwd=self.root, input=(MOCKS + script).encode(),
                              capture_output=True, timeout=25)
        self.assertEqual(proc.returncode == 0, success, (name, proc.stderr))

    def check(self, package, fail=False, abort=False, running=True, incomplete=False, fresh=False,
              panel_open=True, session=True, updater=False, launch_failure=False):
        self.package = package
        with tempfile.TemporaryDirectory() as temp:
            self.root = root = Path(temp)
            if package == "pkg":
                panel = root / "Applications/Ackwrap.app/Contents/MacOS/Ackwrap"
                backend = root / "Library/Ackwrap/ackwrap"
                unit = root / "Library/LaunchDaemons/com.ackwrap.service.plist"
                state = root / "Library/Application Support/Ackwrap/user-data"
                backup = root / "Library/Ackwrap/.upgrade"
                before, after = ("preinstall", "fixture", "/", "/"), ("postinstall", "fixture", "/", "/")
            else:
                panel = root / "usr/lib/ackwrap/panel/ackwrap_desktop"
                backend = root / "usr/bin/ackwrap"
                unit = root / "usr/lib/systemd/system/ackwrap.service"
                state = root / "var/lib/ackwrap/user-data"
                backup = root / "var/lib/ackwrap-upgrade"
                (root / "run/systemd/system").mkdir(parents=True)
                (root / "run/ackwrap-panel").mkdir()
                (root / "run/ackwrap-panel/1000.json").touch()
                if session:
                    (root / "run/user/1000").mkdir(parents=True)
                    (root / "run/user/1000/bus").touch()
                if launch_failure:
                    (root / "launch_failure").touch()
                before, after = (("preinst", "upgrade", "1"), ("postinst", "configure", "1")) if package == "deb" else (
                    ("pre", "2"), ("posttrans", "1"))
            if fresh:
                before = {"deb": ("preinst", "install"), "rpm": ("pre", "1")}.get(package, before)
                after = {"deb": ("postinst", "configure"), "rpm": ("posttrans", "1")}.get(package, after)
            for item in (backend, panel, unit, state):
                item.parent.mkdir(parents=True, exist_ok=True)
                if fresh and item != state:
                    continue
                item.write_text("old")
                item.chmod(0o755)
            if running and not fresh:
                (root / "active").touch()
            if not fresh and panel_open:
                (root / "tray").touch()
            if package != "pkg":
                for pid in (777, 888):
                    (root / f"proc/{pid}").mkdir(parents=True)
                if not fresh and panel_open:
                    (root / "proc/777/exe").hardlink_to(panel)
                    (root / "proc/777/status").write_text("Uid:\t1000\t1000\t1000\t1000\n")
                (root / "proc/888/exe").touch()
            with patch.dict(os.environ, {"ACKWRAP_UPDATER_REOPENS_PANEL": "1" if updater else ""}):
                self.hook(*before)
            self.assertFalse((root / "active").exists())
            self.assertEqual((backup / "ackwrap").exists(), not fresh)
            if fresh:
                self.assertFalse((root / "commands").exists())
            else:
                calls = (root / "commands").read_text().splitlines()
                self.assertEqual(calls, (["panel 777"] if panel_open else []) + (["stop"] if running else []))
            for item in (backend, panel, unit):
                item.write_text("new")
                item.chmod(0o755)
            if package != "pkg":
                (root / "proc/999").mkdir()
                (root / "proc/999/exe").hardlink_to(backend)
            if incomplete:
                panel.unlink()
            if fail:
                (root / "fail").touch()
            if abort:
                self.hook("postrm", "abort-upgrade")
            else:
                self.hook(*after, success=not (fail or incomplete))
            self.assertEqual(state.read_text(), "old")
            for item in (backend, panel, unit):
                self.assertEqual(item.read_text(), "old" if fail or abort or incomplete else "new")
            self.assertEqual((root / "active").exists(), running if fail or abort or incomplete else True)
            self.assertFalse(backup.exists())
            if package == "pkg":
                calls = (root / "commands").read_text().splitlines()
                launches = [call for call in calls if call.startswith("asuser ")]
                if panel_open and not (fresh or fail or incomplete or abort):
                    self.assertEqual(launches, [
                        "asuser 1000 ./usr/bin/sudo -n -H -u #1000 -- ./usr/bin/open ./Applications/Ackwrap.app"
                    ])
                    self.assertLess(calls.index("start"), calls.index(launches[0]))
                else:
                    self.assertEqual(launches, [])
            if package != "pkg":
                self.assertTrue((root / "proc/888/exe").exists())
                calls = (root / "commands").read_text().splitlines()
                launches = [call for call in calls if "systemd-run" in call]
                if panel_open and session and not (updater or fresh or fail or abort or incomplete):
                    self.assertEqual(launches, [
                        "10s systemd-run --user --machine=testuser@.host --quiet --collect "
                        "-- ./usr/lib/ackwrap/panel/ackwrap_desktop --managed-service"
                    ])
                    self.assertLess(calls.index("start"), calls.index(launches[0]))
                else:
                    self.assertEqual(launches, [])

    def test_linux_panel_relaunch(self):
        for package in ("deb", "rpm"):
            for options in (dict(panel_open=False), dict(session=False), dict(updater=True),
                            dict(launch_failure=True)):
                with self.subTest(package=package, options=options):
                    self.check(package, **options)

    def test_first_install(self):
        for package in ("deb", "rpm", "pkg"):
            with self.subTest(package=package):
                self.check(package, fresh=True)

    def test_closed_macos_panel_stays_closed(self):
        self.check("pkg", panel_open=False)

    def test_upgrade(self):
        for package in ("deb", "rpm", "pkg"):
            with self.subTest(package=package):
                self.check(package)

    def test_start_failure(self):
        for package in ("deb", "rpm", "pkg"):
            for running in (True, False):
                with self.subTest(package=package, running=running):
                    self.check(package, fail=True, running=running)

    def test_cancel_unpack(self):
        self.check("deb", abort=True)

    def test_incomplete_payload(self):
        for package in ("deb", "rpm", "pkg"):
            with self.subTest(package=package):
                self.check(package, incomplete=True)


if __name__ == "__main__":
    unittest.main()
