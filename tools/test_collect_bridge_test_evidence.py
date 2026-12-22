import contextlib
import io
import json
import os
from pathlib import Path
import tempfile
import unittest

from collect_bridge_test_evidence import collect


class EvidenceTests(unittest.TestCase):
    def test_keeps_test_outputs_and_only_recent_xctest_crashes(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            started = root / "started"
            started.touch()
            reports = root / "home/Library/Logs/DiagnosticReports"
            reports.mkdir(parents=True)
            for name, text in (("xctest.ips", '{"procName":"xctest"}'),
                               ("host.ips", '{"procName":"AyuPluginBridgeTestHost"}'),
                               ("old.ips", "xctest"), ("other.ips", "another process"),
                               ("unrelated.txt", "xctest")):
                (reports / name).write_text(text, encoding="utf-8")
            os.utime(reports / "old.ips", (1, 1))
            logs = root / "workspace/bazel-testlogs/submodules/AyuPluginBridge/AyuPluginBridgeCITests"
            (logs / "test.outputs").mkdir(parents=True)
            (logs / "test.log").write_text("failure", encoding="utf-8")
            (logs / "test.outputs/results.zip").write_bytes(b"test result")
            output = root / "output"
            with contextlib.redirect_stdout(io.StringIO()):
                collect(root / "workspace", output, started, root / "home")
            result = json.loads((output / "collection.json").read_text(encoding="utf-8"))
            self.assertEqual(set(result["copied"]), {
                str(Path("crashes/host.ips")),
                str(Path("crashes/xctest.ips")), str(Path("bazel-testlogs/test.log")),
                str(Path("bazel-testlogs/test.outputs/results.zip")),
            })
            self.assertEqual(result["errors"], [])


if __name__ == "__main__":
    unittest.main()
