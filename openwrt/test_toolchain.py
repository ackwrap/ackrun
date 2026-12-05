import hashlib
import os
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from openwrt import toolchain


class ToolchainDownloadTests(unittest.TestCase):
    payload = b"verified toolchain fixture"
    target = toolchain.TARGETS["amd64"]._replace(sha256=hashlib.sha256(payload).hexdigest())
    filename = "test-toolchain.tar.xz"

    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.work = Path(temporary.name)
        self.cache = self.work / "cache"
        environment = patch.dict(os.environ, ACKWRAP_OPENWRT_TOOLCHAIN_CACHE=str(self.cache))
        environment.start()
        self.addCleanup(environment.stop)
        self.urls = []

    def simulate_downloads(self, responses):
        requests = iter(responses)
        run = subprocess.run

        def run_command(args, **kwargs):
            if args[0] != "curl":
                return run(args, **kwargs)
            self.urls.append(args[-1])
            exit_status, data = next(requests)
            if data is not None:
                Path(args[args.index("--output") + 1]).write_bytes(data)
            return subprocess.CompletedProcess(args, exit_status)

        mocked = patch.object(toolchain.subprocess, "run", side_effect=run_command)
        mocked.start()
        self.addCleanup(mocked.stop)

    def test_falls_back_after_http_error_and_checksum_mismatch(self):
        self.simulate_downloads([(22, None), (0, b"not the pinned archive"), (0, self.payload)])

        archive = toolchain._toolchain_archive(self.work, self.target, self.filename)

        expected_suffix = f"/releases/{toolchain.VERSION}/targets/{self.target.path}/{self.filename}"
        self.assertEqual(self.urls, [root + expected_suffix for root in toolchain.DOWNLOAD_ROOTS])
        self.assertEqual(archive, self.cache / self.filename)
        self.assertEqual(archive.read_bytes(), self.payload)
        self.assertEqual(toolchain._toolchain_archive(self.work, self.target, self.filename), archive)
        self.assertEqual(len(self.urls), len(toolchain.DOWNLOAD_ROOTS))

    def test_replaces_a_corrupt_cached_archive(self):
        self.cache.mkdir()
        archive = self.cache / self.filename
        archive.write_bytes(b"corrupt cache")
        self.simulate_downloads([(0, self.payload)])

        self.assertEqual(toolchain._toolchain_archive(self.work, self.target, self.filename), archive)
        self.assertEqual(len(self.urls), 1)
        self.assertEqual(archive.read_bytes(), self.payload)

    def test_all_sources_fail_without_caching_an_archive(self):
        self.simulate_downloads([(0, b"not the pinned archive")] * len(toolchain.DOWNLOAD_ROOTS))

        with self.assertRaisesRegex(RuntimeError, "No OpenWrt source provided a verified toolchain"):
            toolchain._toolchain_archive(self.work, self.target, self.filename)

        self.assertEqual(list(self.cache.iterdir()), [])
