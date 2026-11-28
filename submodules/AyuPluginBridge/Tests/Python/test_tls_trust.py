"""Default TLS verification of plain ``ssl``/``urllib`` code (``Python/_ayu_tls.py``).

Offline: an HTTPS server on localhost with a certificate from a throwaway authority stands for
"a site the bundled roots know"; a second authority stands for one they do not.
"""
from __future__ import annotations

import http.client
import os
import ssl
import subprocess
import sys
import types
import unittest
import urllib.error
import urllib.request
from pathlib import Path
from unittest.mock import patch

import tls_fixture

SDK = Path(__file__).resolve().parents[2] / "Python"
sys.path.insert(0, str(SDK))

import _ayu_tls as trust  # noqa: E402


class DefaultTrustTests(unittest.TestCase):
    def setUp(self):
        self.roots = tls_fixture.authority().roots
        environment = {key: value for key, value in os.environ.items() if key not in ("SSL_CERT_FILE", "SSL_CERT_DIR")}
        for patcher in (patch.dict(os.environ, environment, clear=True),
                        patch.dict(sys.modules, {"certifi": types.SimpleNamespace(where=lambda: self.roots)})):
            patcher.start()
            self.addCleanup(patcher.stop)
        self.new_process()
        self.addCleanup(self.new_process)

    @staticmethod
    def new_process():
        """urllib builds its shared opener, and that opener its TLS context, on the first ``urlopen`` of a
        process; dropping it stands for a process that has not opened anything yet."""
        urllib.request.install_opener(None)

    def fetch(self, server):
        with urllib.request.urlopen(server.url + "/", timeout=5) as response:
            return response.read()

    def test_plain_urllib_and_ssl_verify_against_the_bundled_roots_on_ios(self):
        with tls_fixture.Server() as server, tls_fixture.Server(signed_by=tls_fixture.authority("other")) as stranger:
            # Without the bundle a default context does not know the site: what an iOS build did.
            with self.assertRaises(urllib.error.URLError) as caught:
                self.fetch(server)
            self.assertIsInstance(caught.exception.reason, ssl.SSLCertVerificationError)
            self.assertEqual(server.requests, [])

            # The SDK installs the roots when the runtime starts, before a plugin opens anything.
            self.new_process()
            self.assertEqual(trust.install("ios"), self.roots)
            self.assertEqual(os.environ["SSL_CERT_FILE"], self.roots)
            self.assertEqual(self.fetch(server), b"{}")
            connection = http.client.HTTPSConnection("localhost", int(server.url.rsplit(":", 1)[1]), timeout=5)
            connection.request("GET", "/direct")
            self.assertEqual(connection.getresponse().status, 200)
            connection.close()
            self.assertEqual([item[1] for item in server.requests], ["/", "/direct"])

            context = ssl.create_default_context()
            self.assertEqual((context.verify_mode, context.check_hostname), (ssl.CERT_REQUIRED, True))
            self.assertGreaterEqual(context.cert_store_stats()["x509_ca"], 1)
            self.assertEqual(ssl.get_default_verify_paths().cafile, self.roots)

            # Verification is on: a certificate no bundled root signed is refused as before.
            with self.assertRaises(urllib.error.URLError) as caught:
                self.fetch(stranger)
            self.assertIsInstance(caught.exception.reason, ssl.SSLCertVerificationError)
            self.assertEqual(stranger.requests, [])

    def test_other_platforms_keep_their_own_roots(self):
        for platform in ("darwin", "linux", "win32"):
            self.assertIsNone(trust.install(platform))
        with patch.object(trust.sys, "platform", "darwin"):
            self.assertIsNone(trust.install())
        self.assertNotIn("SSL_CERT_FILE", os.environ)
        with patch.object(trust.sys, "platform", "ios"):
            self.assertEqual(trust.install(), self.roots)

    def test_a_missing_bundle_sets_nothing_so_verification_fails_closed(self):
        missing = types.SimpleNamespace(where=lambda: os.path.join(os.path.dirname(self.roots), "absent.pem"))
        broken = types.SimpleNamespace(where=lambda: (_ for _ in ()).throw(OSError("unreadable")))
        for module in (None, missing, broken, types.SimpleNamespace(where=lambda: None)):
            with self.subTest(module=module), patch.dict(sys.modules, {"certifi": module}):
                self.assertIsNone(trust.install("ios"))
                self.assertNotIn("SSL_CERT_FILE", os.environ)

    def test_the_sdk_installs_the_roots_when_it_is_imported(self):
        # A fresh interpreter standing in for the embedded one: importing the SDK is runtime start.
        script = (
            "import os, sys, types\n"
            "sys.modules['certifi'] = types.SimpleNamespace(where=lambda: sys.argv[2])\n"
            "sys.path.insert(0, sys.argv[1])\n"
            "import _ayu_tls\n"
            "_ayu_tls.sys = types.SimpleNamespace(platform='ios')\n"
            "assert 'SSL_CERT_FILE' not in os.environ\n"
            "import ayu_bridge\n"
            "print(os.environ.get('SSL_CERT_FILE'))\n")
        environment = {key: value for key, value in os.environ.items() if not key.startswith(("SSL_CERT", "PYTHON"))}
        done = subprocess.run([sys.executable, "-X", "utf8", "-B", "-c", script, str(SDK), self.roots],
                              capture_output=True, text=True, env=environment, timeout=120)
        self.assertEqual((done.returncode, done.stdout.strip()), (0, self.roots), done.stderr[-400:])


if __name__ == "__main__":
    unittest.main()
