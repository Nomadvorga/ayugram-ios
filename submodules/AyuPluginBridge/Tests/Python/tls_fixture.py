"""A throwaway certificate authority and local HTTPS servers for offline transport tests.

The keys are generated per test process with the ``openssl`` command and never leave the temporary
directory; nothing here is a credential. Tests that need it are skipped where the command is missing.
"""
from __future__ import annotations

import atexit
import http.server
import shutil
import socketserver
import ssl
import subprocess
import tempfile
import threading
import types
import unittest
from pathlib import Path

_CONFIG = """
[req]
distinguished_name = name
prompt = no
x509_extensions = authority
[name]
CN = {name}
[authority]
basicConstraints = critical, CA:TRUE
keyUsage = critical, keyCertSign, cRLSign
subjectKeyIdentifier = hash
[server]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = DNS:localhost, IP:127.0.0.1
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid
"""

_authorities = {}


def _openssl(directory, *arguments):
    tool = shutil.which("openssl")
    if tool is None:
        raise unittest.SkipTest("the openssl command is not installed")
    done = subprocess.run([tool, *arguments], cwd=directory, capture_output=True, text=True)
    if done.returncode != 0:
        raise unittest.SkipTest("openssl could not make test certificates: " + done.stderr.strip()[-200:])


def authority(label="trusted"):
    """``roots`` (the CA certificate, a bundle of one) and a ``localhost`` server ``certificate``/``key`` it signed."""
    if label not in _authorities:
        directory = Path(tempfile.mkdtemp(prefix="ayu-tls-"))
        atexit.register(shutil.rmtree, directory, ignore_errors=True)
        (directory / "ca.cnf").write_text(_CONFIG.format(name=f"Ayu plugin test CA ({label})"), encoding="utf-8")
        (directory / "server.cnf").write_text(_CONFIG.format(name="localhost"), encoding="utf-8")
        _openssl(directory, "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-sha256", "-days", "2",
                 "-config", "ca.cnf", "-keyout", "ca.key", "-out", "ca.pem")
        _openssl(directory, "req", "-new", "-newkey", "rsa:2048", "-nodes", "-sha256",
                 "-config", "server.cnf", "-keyout", "server.key", "-out", "server.csr")
        _openssl(directory, "x509", "-req", "-sha256", "-days", "2", "-in", "server.csr", "-CA", "ca.pem", "-CAkey", "ca.key",
                 "-CAcreateserial", "-extfile", "server.cnf", "-extensions", "server", "-out", "server.pem")
        _authorities[label] = types.SimpleNamespace(roots=str(directory / "ca.pem"), certificate=str(directory / "server.pem"),
                                                    key=str(directory / "server.key"))
    return _authorities[label]


class Server:
    """An HTTPS server on ``localhost`` answering through ``respond(handler, body)``; a context manager.

    ``requests`` holds ``(method, path, headers, body)`` of every request received.
    """

    def __init__(self, respond=None, signed_by=None):
        self.requests = []
        self.release = threading.Event()
        owner = self

        class Handler(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def setup(self):
                # The handshake runs on the connection's own thread, not in the accept loop.
                self.request.settimeout(10)
                self.request = context.wrap_socket(self.request, server_side=True)
                super().setup()

            def finish(self):
                try:
                    super().finish()
                finally:
                    self.request.close()

            def handle_one_request(self):
                try:
                    super().handle_one_request()
                except (OSError, ssl.SSLError):
                    self.close_connection = True

            def answer(self, status=200, body=b"{}", headers=()):
                self.send_response(status)
                for name, value in headers:
                    self.send_header(name, value)
                self.send_header("Content-Length", str(len(body)))
                self.send_header("Connection", "close")
                self.end_headers()
                self.wfile.write(body)
                self.close_connection = True

            def serve(self):
                length = int(self.headers.get("Content-Length") or 0)
                body = self.rfile.read(length) if length else b""
                owner.requests.append((self.command, self.path, self.headers, body))
                if respond is None:
                    self.answer()
                else:
                    respond(self, body)

            do_GET = do_POST = do_PUT = serve

            def log_message(self, *arguments):
                pass

        class Listener(http.server.ThreadingHTTPServer):
            daemon_threads = True

            def server_bind(self):
                # Not HTTPServer's: it looks the host name up, which can take half a minute offline.
                socketserver.TCPServer.server_bind(self)
                self.server_name, self.server_port = "localhost", self.server_address[1]

            def handle_error(self, request, client_address):
                pass  # a client that refused the certificate

        signer = signed_by or authority()
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(signer.certificate, signer.key)
        self._server = Listener(("127.0.0.1", 0), Handler)
        self.url = f"https://localhost:{self._server.server_address[1]}"
        self._thread = threading.Thread(target=self._server.serve_forever, kwargs={"poll_interval": 0.02}, daemon=True)

    def __enter__(self):
        self._thread.start()
        return self

    def __exit__(self, *arguments):
        self.release.set()
        self._server.shutdown()
        self._server.server_close()
        self._thread.join(5)
