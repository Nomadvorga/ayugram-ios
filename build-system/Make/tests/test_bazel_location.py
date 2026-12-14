import hashlib
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import BazelLocation


class BazelLocationTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.cache = self.root / 'cache'
        self.pins = {arch: hashlib.sha256(arch.encode()).hexdigest()
                     for arch in ('darwin-arm64', 'darwin-x86_64')}
        self.configure()

    def configure(self):
        config = dict(app='1', xcode='27', macos='27', bazel='9:' + self.pins['darwin-arm64'],
                      bazel_sha256=self.pins)
        (self.root / 'versions.json').write_text(json.dumps(config))

    def locate(self, arm):
        with patch.object(BazelLocation, 'is_apple_silicon', return_value=arm):
            return Path(BazelLocation.locate_bazel(str(self.root), None, str(self.cache)))

    @patch.object(BazelLocation, 'call_executable')
    def test_shared_cache_keeps_host_binaries_separate(self, download):
        for arm, arch in [(True, 'darwin-arm64'), (False, 'darwin-x86_64')]:
            download.side_effect = lambda args: Path(args[-1]).write_bytes(arch.encode())
            binary = self.locate(arm)
            self.assertEqual(binary.name, 'bazel-9-' + arch)
            binary.unlink()
        download.reset_mock()
        for arm, arch in [(False, 'darwin-x86_64'), (True, 'darwin-arm64')]:
            self.assertEqual(self.locate(arm).read_bytes(), arch.encode())
        download.assert_not_called()

    @patch.object(BazelLocation, 'call_executable')
    def test_wrong_download_never_enters_cache(self, download):
        download.side_effect = lambda args: Path(args[-1]).write_bytes(b'darwin-arm64')
        with self.assertRaisesRegex(ValueError, 'expected SHA256'):
            self.locate(False)
        self.assertFalse(self.cache.exists())
        self.assertFalse(any((self.root / 'build-input').iterdir()))

    @patch.object(BazelLocation, 'call_executable')
    def test_null_pin_rejected_before_download(self, download):
        self.pins['darwin-x86_64'] = None
        self.configure()
        with self.assertRaisesRegex(ValueError, 'darwin-x86_64'):
            self.locate(False)
        download.assert_not_called()
