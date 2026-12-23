import io
import os
from pathlib import Path
import subprocess
import tarfile
import tempfile
import unittest

import build


class OpenWrtUpgradeTests(unittest.TestCase):
    def test_upgrade_barrier_is_packaged_before_file_replacement(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            binary = root / "fixture"
            binary.write_bytes(b"synthetic executable")
            for arch in ("amd64", "arm64"):
                with self.subTest(arch=arch):
                    package, = build.build_openwrt_packages(binary, arch, "0.0.1", root)
                    with tarfile.open(package) as ipk:
                        control = ipk.extractfile("control.tar.gz").read()
                        data = ipk.extractfile("data.tar.gz").read()
                    with tarfile.open(fileobj=io.BytesIO(control)) as archive:
                        self.assertEqual(archive.getmember("preinst").mode, 0o755)
                        self.assertEqual(archive.extractfile("preinst").read(),
                                         (build.OPENWRT / "control/ackwrap/preinst").read_bytes())
                    with tarfile.open(fileobj=io.BytesIO(data)) as archive:
                        include = "usr/share/nftables.d/ruleset-pre/30-ackwrap-protection.nft"
                        self.assertIn(b'include "/etc/ackwrap-protection/*.nft"',
                                      archive.extractfile(include).read())

    def preinst(self, delay, *, action="upgrade", offline=False):
        # Model procd returning from stop while the old service is still
        # verifying the fw4 include. No host daemon or firewall is touched.
        wrapper = r'''
exec 3>&1
pidof() {
    [ "$1" = /usr/bin/ackwrap ] || exit 77
    printf 'check\n' >&3
    [ "$ticks" -lt "$delay" ]
}
sleep() {
    [ "$1" = 1 ] || exit 78
    ticks=$((ticks + 1))
    printf 'wait\n'
}
ticks=0
. "$script"
'''
        env = dict(os.environ, IPKG_INSTROOT="/fixture" if offline else "",
                   delay=str(delay), script=str(build.OPENWRT / "control/ackwrap/preinst"))
        return subprocess.run(["sh", "-c", wrapper, "preinst", action, "1.6.5-1"],
                              capture_output=True, text=True, env=env, timeout=5)

    def test_old_service_must_exit_before_replacing_fw4_include(self):
        for delay in (0, 3, 20):
            with self.subTest(delay=delay):
                result = self.preinst(delay)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout.count("wait\n"), delay)
                self.assertEqual(result.stdout.count("check\n"), delay + 1)

    def test_stuck_service_aborts_upgrade(self):
        result = self.preinst(21)
        self.assertEqual(result.returncode, 1)
        self.assertIn("refusing to replace firewall files", result.stderr)

    def test_offline_root_and_first_install_do_not_probe_the_host(self):
        for result in (self.preinst(21, offline=True), self.preinst(21, action="install")):
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout, "")
