"""Exercise the actual Inno upgrade hooks with fake payloads, no SCM or live installation."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import unittest

HERE = Path(__file__).resolve().parent
COMPILER = shutil.which("ISCC") or Path(os.getenv("LOCALAPPDATA", ".")) / "Programs/Inno Setup 6/ISCC.exe"


@unittest.skipUnless(os.name == "nt" and Path(COMPILER).is_file(), "requires Windows and Inno Setup")
class UpgradeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory(prefix="ackwrap-mock-")
        cls.addClassCleanup(tmp.cleanup)
        cls.root = Path(tmp.name)
        source = (HERE / "Ackwrap.iss").read_text(encoding="utf-8")
        # Only reuse the script and payload rules, never admin mode, real
        # shortcuts, uninstaller, service commands or application mutex.
        fixture = r"""
#define Version "1.2.3"
[Setup]
AppName=Ackwrap Fixture
AppVersion=1.2.3
DefaultDirName={tmp}\Mock
PrivilegesRequired=lowest
Uninstallable=no
UsePreviousAppDir=no
CloseApplications=no
OutputDir=.
OutputBaseFilename=fixture
[CustomMessages]
UpgradeNotice=Test
UpgradeBlocked=Cannot replace %1
RestoreFailed=Cannot restore %1 %2
CleanupFailed=Cleanup failed %1
InstallIncomplete=Test failure
[Files]
"""
        file_rules = [line for line in source.splitlines() if line.startswith("Source:")][:2]
        fixture += "\n".join(file_rules).replace("{#Backend}", "dummy.exe").replace("{#Driver}", ".")
        fixture += r"""
Source: "dummy.exe"; DestDir: "{app}\Panel\1.2.3"; DestName: "ackwrap_desktop.exe"; Flags: ignoreversion
Source: "dummy.exe"; DestDir: "{app}\Panel\1.2.3"; DestName: "flutter_windows.dll"; Flags: ignoreversion
Source: "dummy.exe"; DestDir: "{app}\Panel\1.2.3\data"; DestName: "app.so"; Flags: ignoreversion
Source: "dummy.exe"; DestDir: "{app}\Panel\1.2.3\data"; DestName: "icudtl.dat"; Flags: ignoreversion
Source: "dummy.exe"; DestDir: "{app}\Panel\1.2.3\data\flutter_assets"; Flags: ignoreversion
Source: "dummy.exe"; DestDir: "{app}\conflict"; Flags: ignoreversion
[Code]
"""
        fixture += source.split("[Code]", 1)[1].split("function RunBackend", 1)[0]
        fixture += r"""
function RunBackend(const FileName, Operation: String): String;
var
  Content, State: AnsiString;
begin
  if not LoadStringFromFile(FileName, Content) then
    RaiseException('Missing backend');
  SaveStringToFile(ExpandConstant('{app}\calls'), Operation + ' ' + String(Content) + #10, True);
  if Operation = 'service-prepare-upgrade' then
  begin
    LoadStringFromFile(ExpandConstant('{app}\state'), State);
    OldState := String(State);
    if FileExists(ExpandConstant('{app}\open-panel')) then
      PanelSessions := '2:S-1-5-21-123';
  end;
  Result := '';
  if FileExists(ExpandConstant('{app}\fail')) and (Operation = 'service-install') and (Content = 'new') then
    Result := 'deliberate start failure';
end;

"""
        fixture += source[source.index("function ServiceCommand"):source.index("procedure ChooseUninstallOptions")]
        fixture = fixture.replace('#include "upgrade.iss"', (HERE / "upgrade.iss").read_text(encoding="utf-8"))
        fixture = fixture.replace('    UpdateLaunchers();', "    Log('Skipping real launchers');")
        fixture = fixture.replace(r"RegKeyExists(HKLM, 'SYSTEM\CurrentControlSet\Services\Ackwrap')", "False")
        assert "RegKeyExists(" not in fixture
        assert "UpdateLaunchers();" not in fixture and "ExecAndCaptureOutput" not in fixture
        fixture = fixture.replace(r"Global\AckwrapUninstall", rf"Local\AckwrapFixture-{os.getpid()}")
        (cls.root / "fixture.iss").write_text(fixture, encoding="utf-8-sig")
        (cls.root / "dummy.exe").write_bytes(b"new")
        (cls.root / "wintun.dll").write_bytes(b"driver")
        subprocess.run([COMPILER, "/Q", "fixture.iss"], cwd=cls.root, check=True)

    def run_setup(self, state="running", fail=False, blocked=False, interrupt=False, missing_backend=False, panel_open=False):
        app = self.root / self._testMethodName
        app.mkdir()
        self.app = app
        if panel_open:
            (app / "open-panel").touch()
        self.panel = app / "Panel/1.2.3/ackwrap_desktop.exe"
        if state:
            (app / "state").write_text(state)
            if not missing_backend:
                (app / "ackwrap.exe").write_bytes(b"old")
            (app / "wintun.dll").write_bytes(b"original")
            self.panel.parent.mkdir(parents=True)
            self.panel.write_bytes(b"original panel")
        if fail:
            (app / "fail").touch()
        if blocked:
            (app / "ackwrap.exe.previous").write_bytes(b"untouched")
        if interrupt:
            (app / "conflict").touch()
        (app / "preferences").write_bytes(b"unchanged")
        log = app / "test.log"
        result = subprocess.run([
            self.root / "fixture.exe", "/VERYSILENT", "/SUPPRESSMSGBOXES",
            "/NORESTART", f"/DIR={app}", f"/LOG={log}",
        ], cwd=self.root, timeout=45)
        self.assertEqual(result.returncode == 0, not (fail or blocked or interrupt),
                         log.read_text(encoding="utf-8-sig", errors="replace")[-1800:])
        self.assertEqual((app / "preferences").read_bytes(), b"unchanged")
        self.assertFalse((app / "ackwrap-setup.exe").exists())
        self.assertFalse((app / "wintun-setup.dll").exists())
        if not blocked:
            self.assertFalse((app / "ackwrap.exe.previous").exists())
            self.assertFalse((app / "wintun.dll.previous").exists())
            return (app / "calls").read_text().splitlines()

    def test_fresh_install(self):
        self.assertEqual(self.run_setup(""), ["service-install new"])

    def test_reopens_only_after_new_service_and_panel_are_ready(self):
        self.assertEqual(self.run_setup(panel_open=True), [
            "service-prepare-upgrade new", "service-install new", "service-cleanup-panels new",
            "service-reopen-panels 2:S-1-5-21-123 new",
        ])

    def test_upgrade(self):
        self.assertEqual(self.run_setup(), [
            "service-prepare-upgrade new", "service-install new", "service-cleanup-panels new",
        ])
        self.assertEqual(self.panel.read_bytes(), b"new")
        self.assertEqual((self.app / "wintun.dll").read_bytes(), b"driver")

    def test_interrupted_uninstall(self):
        self.assertEqual(self.run_setup("stopped", missing_backend=True), [
            "service-prepare-upgrade new", "service-install new", "service-cleanup-panels new",
        ])
        self.assertEqual((self.app / "ackwrap.exe").read_bytes(), b"new")

    def test_rollback(self):
        self.assertEqual(self.run_setup(fail=True, panel_open=True), [
            "service-prepare-upgrade new", "service-install new", "service-stop new", "service-install old",
        ])
        self.assertEqual((self.app / "ackwrap.exe").read_bytes(), b"old")
        self.assertEqual((self.app / "wintun.dll").read_bytes(), b"original")
        self.assertEqual(self.panel.read_bytes(), b"original panel")

    def test_stopped_service(self):
        self.assertEqual(self.run_setup("stopped", fail=True)[-1], "service-stop new")

    def test_panel_copy_failure(self):
        self.assertEqual(self.run_setup(interrupt=True), [
            "service-prepare-upgrade new", "service-install new", "service-stop new", "service-install old",
        ])
        self.assertEqual(self.panel.read_bytes(), b"original panel")
        self.assertEqual((self.app / "wintun.dll").read_bytes(), b"original")
        self.assertEqual((self.app / "ackwrap.exe").read_bytes(), b"old")

    def test_missing_service(self):
        self.assertEqual(self.run_setup("absent", fail=True)[-1], "service-remove new")

    def test_previous_backup(self):
        self.run_setup(blocked=True)
        self.assertEqual((self.app / "ackwrap.exe.previous").read_bytes(), b"untouched")
        self.assertFalse((self.app / "calls").exists())


@unittest.skipUnless(os.name == "nt" and Path(COMPILER).is_file() and shutil.which("gcc"),
                     "requires Windows, Inno Setup and gcc")
class UninstallTests(unittest.TestCase):
    def test_uninstaller_calls_helper_without_removing_data(self):
        with tempfile.TemporaryDirectory(prefix="ackwrap-uninstall-fixture-") as work:
            root = Path(work)
            source = (HERE / "Ackwrap.iss").read_text(encoding="utf-8")
            script = source[source.index("[Code]"):source.index("function UpdateReadyMemo")]
            script += source[source.index("procedure ChooseUninstallOptions"):]
            script = script.replace(r"Global\AckwrapUninstall", rf"Local\FixtureUninstall-{os.getpid()}")
            script = script.replace(r"{sys}\config\systemprofile\Ackwrap", r"{app}\mock-service-data")
            script = script.replace(r"{userappdata}\Ackwrap Desktop", r"{app}\mock-panel-data")
            assert "RemoveDataDirectory(ExpandConstant(\'{sys}" not in script and "userappdata" not in script
            setup = r"""
#define Version "1.2.3"
[Setup]
AppName=Ackwrap uninstall test
AppId=AckwrapUninstallFixture
AppVersion=1.2.3
DefaultDirName={tmp}\Mock
PrivilegesRequired=lowest
CreateUninstallRegKey=no
UsePreviousAppDir=no
CloseApplications=no
OutputDir=.
OutputBaseFilename=fixture
[CustomMessages]
UninstallBlocked=Blocked %1
PanelCloseFailed=Close failed %1
ServiceFailed=Failure %1 %2 %3 %4
ServicePortInUse=Port
UninstallOptions=Options
RemoveData=Remove
RemoveDataHint=Data
RemoveDataFailed=Failure %1
UninstallButton=Uninstall
[Files]
Source: "dummy.exe"; DestDir: "{app}"; DestName: "ackwrap.exe"
"""
            (root / "fixture.iss").write_text(setup + script, encoding="utf-8-sig")
            (root / "dummy.c").write_text(r"""
#include <stdio.h>
#include <string.h>
int main(int argc,char **argv) {
    if (argc != 2 || strcmp(argv[1],"service-remove")) return 12;
    char *base = strrchr(argv[0], '\\');
    if (!base) return 13;
    *base=0;
    char path[4096];
    snprintf(path,sizeof(path),"%s\\fixture.called",argv[0]);
    FILE *f = fopen(path, "wb");
    if (!f) return 11;
    fclose(f);
    return 0;
}
""")
            subprocess.run(["gcc", "dummy.c", "-o", "dummy.exe"], cwd=root, check=True)
            subprocess.run([COMPILER, "/Q", "fixture.iss"], cwd=root, check=True)
            app = root / "installed"
            args = ["/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART"]
            subprocess.run([root / "fixture.exe", *args, f"/DIR={app}"], cwd=root, check=True, timeout=30)
            data = app / "mock-service-data/preferences"
            data.parent.mkdir()
            data.write_text("original")
            log = root / "remove.log"
            result = subprocess.run([app / "unins000.exe", *args, f"/LOG={log}"], cwd=app, timeout=30)
            # The first process exits while the temporary uninstaller is
            # still flushing the log and releasing its handles.
            deadline = time.monotonic() + 10
            while time.monotonic() < deadline:
                try:
                    log.rename(root / "closed.log")
                    break
                except PermissionError:
                    time.sleep(0.1)
            detail = (root / "closed.log").read_text(encoding="utf-8-sig", errors="replace")[-1500:]
            self.assertEqual(result.returncode, 0, detail)
            self.assertFalse((app / "ackwrap.exe").exists(), detail)
            self.assertTrue((app / "fixture.called").exists(), detail)
            self.assertEqual(data.read_text(), "original")


if __name__ == "__main__":
    unittest.main()
