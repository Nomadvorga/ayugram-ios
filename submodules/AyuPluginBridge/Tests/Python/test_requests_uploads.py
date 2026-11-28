"""``requests`` shapes the corpus uses beyond a plain call: (connect, read) timeouts, ``files=`` and ``auth=``.

The layout tests pin bytes that upstream requests 2.34 / urllib3 2.8 produce for the same arguments
(compared once, by hand, outside the repository); the transport tests talk to an HTTPS server on
localhost whose certificate a throwaway authority signed. Nothing leaves the machine.
"""
from __future__ import annotations

import importlib.util
import io
import os
import sys
import tempfile
import time
import types
import unittest
from pathlib import Path
from unittest.mock import patch

import tls_fixture

PATH = Path(__file__).resolve().parents[2] / "Python" / "requests.py"
SPEC = importlib.util.spec_from_file_location("ayu_requests_upload_test", PATH)
compat = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(compat)

BOUNDARY = "00112233445566778899aabbccddeeff"


def encoded(data, files):
    with patch.object(compat.os, "urandom", return_value=bytes.fromhex(BOUNDARY)):
        body = compat._multipart(data, files)
    content = b"".join(bytes(chunk) for chunk in body)
    assert len(content) == body.length, "the announced length is the length sent"
    assert content == b"".join(bytes(chunk) for chunk in body), "a body can be sent again"
    return content, body


def parts(*items):
    """The multipart text of ``(header lines, content)`` pairs under ``BOUNDARY``."""
    out = b""
    for headers, content in items:
        out += f"--{BOUNDARY}\r\n".encode() + "\r\n".join(headers).encode("utf-8") + b"\r\n\r\n" + content + b"\r\n"
    return out + f"--{BOUNDARY}--\r\n".encode()


class FakeResponse(io.BytesIO):
    status = 200
    headers = compat.CaseInsensitiveDict({"Content-Type": "application/json"})

    def geturl(self):
        return "https://example.test/"


class FakeOpener:
    def __init__(self):
        self.calls = []

    def open(self, request, timeout):
        self.calls.append((request, timeout))
        return FakeResponse(b"{}")


class TimeoutShapeTests(unittest.TestCase):
    def sent(self, **options):
        opener = FakeOpener()
        with patch.object(compat, "_make_opener", return_value=opener) as factory:
            compat.get("https://example.test/", **options)
        return opener.calls[0][1], factory.call_args

    def test_a_pair_is_the_connect_and_the_read_timeout(self):
        connect, factory = self.sent(timeout=(10, 120))
        self.assertEqual((connect, factory.args[3]), (10.0, 120.0))
        # One number is both, as in requests.
        connect, factory = self.sent(timeout=2.5)
        self.assertEqual((connect, factory.args[3]), (2.5, 2.5))
        connect, factory = self.sent()
        self.assertEqual((connect, factory.args[3]), (compat.DEFAULT_TIMEOUT, compat.DEFAULT_TIMEOUT))

    def test_no_ceiling_and_the_elapsed_bound_is_connect_plus_read(self):
        with patch.object(compat.time, "monotonic", return_value=1000.0):
            connect, factory = self.sent(timeout=300)
            self.assertEqual((connect, factory.args[3], factory.args[2]), (300.0, 300.0, 1600.0))
            connect, factory = self.sent(timeout=(8, 60))
            self.assertEqual((connect, factory.args[3], factory.args[2]), (8.0, 60.0, 1068.0))

    def test_shapes_requests_refuses_are_refused_before_the_network(self):
        with patch.object(compat, "_make_opener") as factory:
            for timeout in (None, 0, -1, True, "5", float("nan"), float("inf"), [1, 2], (1,), (1, 2, 3), (0, 5), (5, 0),
                            (None, 5), (5, None), (5, "1"), (5, float("inf"))):
                with self.subTest(timeout=timeout), self.assertRaises(compat.UnsupportedOption) as caught:
                    compat.get("https://example.test/", timeout=timeout)
                # requests raises ValueError for these.
                self.assertIsInstance(caught.exception, ValueError)
            factory.assert_not_called()

    def test_the_connection_switches_to_the_read_timeout_for_the_response(self):
        events = []

        class Socket:
            def settimeout(self, value):
                events.append(value)

        connection = compat._Connection("example.test", timeout=8.0)
        connection.read_timeout = 60.0
        connection.sock = Socket()
        with patch.object(compat.http.client.HTTPSConnection, "getresponse", lambda self: events.append("response") or "answer"):
            self.assertEqual(connection.getresponse(), "answer")
        self.assertEqual(events, [60.0, "response"])
        self.assertEqual(connection.timeout, 8.0)


class MultipartLayoutTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.path = os.path.join(self.directory.name, "voice note.ogg")
        Path(self.path).write_bytes(b"OggS\x00\xff\r\n--binary")

    def test_a_file_object_is_named_after_its_path_and_has_no_content_type(self):
        with open(self.path, "rb") as stream:
            content, body = encoded(None, {"file": stream})
        self.assertEqual(content, parts(
            (['Content-Disposition: form-data; name="file"; filename="voice note.ogg"'], b"OggS\x00\xff\r\n--binary")))
        self.assertEqual(body.content_type, "multipart/form-data; boundary=" + BOUNDARY)

    def test_fields_come_first_and_a_tuple_names_the_file_and_its_type(self):
        content, _ = encoded({"filename": "кот", "n": 5}, {"image": ("кот.png", b"\x89PNG\x00", "image/png")})
        self.assertEqual(content, parts(
            (['Content-Disposition: form-data; name="filename"'], "кот".encode()),
            (['Content-Disposition: form-data; name="n"'], b"5"),
            (['Content-Disposition: form-data; name="image"; filename="кот.png"', "Content-Type: image/png"], b"\x89PNG\x00")))
        with open(self.path, "rb") as stream:
            content, _ = encoded({"api_token": "t", "return": "a,b"}, {"file": ("s.ogg", stream, "audio/ogg")})
        self.assertEqual(content, parts(
            (['Content-Disposition: form-data; name="api_token"'], b"t"),
            (['Content-Disposition: form-data; name="return"'], b"a,b"),
            (['Content-Disposition: form-data; name="file"; filename="s.ogg"', "Content-Type: audio/ogg"], b"OggS\x00\xff\r\n--binary")))

    def test_lists_repeated_names_text_headers_and_skipped_values(self):
        content, _ = encoded([("a", "1"), ("a", ["2", None, 3]), ("b", b"\xff"), ("c", None), ("d", True)], [
            ("f", ("1.txt", "text ü", "text/plain")), ("f", ["2.txt", b"two"]), ("g", b"raw"), ("h", "str"),
            ("plain", (None, "value")), ("gone", ("n", None)), ("i", ("", 7)),
            ("j", ("n", b"x", "a/b", {"X-One": "1", "Content-Type": "ignored/x", "Empty": "", "X-Two": "2"}))])
        self.assertEqual(content, parts(
            (['Content-Disposition: form-data; name="a"'], b"1"),
            (['Content-Disposition: form-data; name="a"'], b"2"),
            (['Content-Disposition: form-data; name="a"'], b"3"),
            (['Content-Disposition: form-data; name="b"'], b"\xff"),
            (['Content-Disposition: form-data; name="d"'], b"True"),
            (['Content-Disposition: form-data; name="f"; filename="1.txt"', "Content-Type: text/plain"], "text ü".encode()),
            (['Content-Disposition: form-data; name="f"; filename="2.txt"'], b"two"),
            (['Content-Disposition: form-data; name="g"; filename="g"'], b"raw"),
            (['Content-Disposition: form-data; name="h"; filename="h"'], b"str"),
            (['Content-Disposition: form-data; name="plain"'], b"value"),
            (['Content-Disposition: form-data; name="i"; filename=""'], b"7"),
            (['Content-Disposition: form-data; name="j"; filename="n"', "Content-Type: a/b", "X-One: 1", "X-Two: 2"], b"x")))

    def test_names_are_escaped_and_odd_file_objects_are_read(self):
        class Unnamed(io.BytesIO):
            name = "<fdopen>"

        class Reader:
            name = "/somewhere/else/odd.dat"

            def read(self):
                return b"odd"

        text = os.path.join(self.directory.name, "note.txt")
        Path(text).write_text("привет", encoding="utf-8")
        with open(text, encoding="utf-8") as stream, open(self.path, "rb") as partly:
            partly.seek(4)
            content, _ = encoded(None, [('na"me', ('fi"le\r\n.txt', b"1")), (b"bytes", ("x", bytearray(b"ba"))),
                                        ("u", Unnamed(b"mem")), ("o", Reader()), ("t", stream), ("p", partly)])
        self.assertEqual(content, parts(
            (['Content-Disposition: form-data; name="na%22me"; filename="fi%22le%0D%0A.txt"'], b"1"),
            (['Content-Disposition: form-data; name="bytes"; filename="x"'], b"ba"),
            (['Content-Disposition: form-data; name="u"; filename="u"'], b"mem"),
            (['Content-Disposition: form-data; name="o"; filename="odd.dat"'], b"odd"),
            (['Content-Disposition: form-data; name="t"; filename="note.txt"'], "привет".encode()),
            # From where the file stands, as ``read()`` would.
            (['Content-Disposition: form-data; name="p"; filename="voice note.ogg"'], b"\x00\xff\r\n--binary")))

    def test_invalid_shapes_are_refused(self):
        for data, files in (("text", {"f": b"1"}), (b"bytes", {"f": b"1"}), (None, "name"), (None, 5), (None, ["ab", "cd", 1]),
                            (None, {"f": ("a",)}), (None, {"f": ("a", b"1", "t", {}, "extra")}), (None, {1: b"1"}),
                            (None, {"f": ("n", object())}), (None, {"f": ("n", b"1", "text/plain\r\nX-Evil: 1")}),
                            (None, {"f": ("n", b"1", None, {"X-A": "1\r\nX-Evil: 1"})}), (None, {"f": ("n", b"1", None, [("X-A", "1")])}),
                            ({"k": "v"}, {"f": (5, b"1")}), (5, {"f": b"1"})):
            with self.subTest(data=data, files=files), self.assertRaises(compat.UnsupportedOption) as caught:
                compat._multipart(data, files)
            self.assertIsInstance(caught.exception, ValueError)

    def test_only_what_cannot_be_streamed_counts_against_the_body_limit(self):
        big = os.path.join(self.directory.name, "big.bin")
        Path(big).write_bytes(os.urandom(300_000))
        reads = []

        class Counting(io.FileIO):
            def read(self, size=-1):
                reads.append(size)
                return super().read(size)

        with patch.object(compat, "MAX_REQUEST_BYTES", 4096):
            held = os.urandom(200_000)
            with Counting(big) as stream:
                content, body = encoded({"k": "v"}, {"file": stream, "bytes": held, "memory": io.BytesIO(held)})
                self.assertTrue(all(len(chunk) <= compat._UPLOAD_CHUNK for chunk in body))
            self.assertEqual(body.length, 300_000 + 400_000 + len(parts(
                (['Content-Disposition: form-data; name="k"'], b"v"),
                (['Content-Disposition: form-data; name="file"; filename="big.bin"'], b""),
                (['Content-Disposition: form-data; name="bytes"; filename="bytes"'], b""),
                (['Content-Disposition: form-data; name="memory"; filename="memory"'], b""))))
            self.assertIn(Path(big).read_bytes(), content)
            # The file is read while it is sent, never whole, and the plugin's bytes are not copied.
            self.assertTrue(reads and max(reads) <= compat._UPLOAD_CHUNK and -1 not in reads, reads[:4])
            self.assertTrue(any(part is held for part in body._parts))

            class Pipe(io.BytesIO):
                def seekable(self):
                    return False

            with open(big, encoding="latin-1") as text:
                for unstreamable in (Pipe(b"x" * 5000), text, "y" * 5000):
                    with self.subTest(source=type(unstreamable).__name__), self.assertRaises(compat.ContentTooLarge):
                        compat._multipart(None, {"file": unstreamable})
            self.assertEqual(len(encoded(None, {"file": Pipe(b"x" * 3000)})[0]), 3000 + len(parts(
                (['Content-Disposition: form-data; name="file"; filename="file"'], b""))))

    def test_a_file_that_shrank_fails_instead_of_sending_a_short_body(self):
        class Shrinking(io.BytesIO):
            def read(self, size=-1):
                return b""

        body = compat._multipart(None, {"file": Shrinking(b"x" * 100)})
        with self.assertRaises(OSError):
            list(body)


class RequestOptionTests(unittest.TestCase):
    def post(self, **options):
        opener = FakeOpener()
        with patch.object(compat, "_make_opener", return_value=opener), \
                patch.object(compat.os, "urandom", return_value=bytes.fromhex(BOUNDARY)):
            compat.post("https://example.test/upload", **options)
        return opener.calls[0][0]

    def test_files_set_the_body_its_type_and_its_length(self):
        for use_session in (False, True):
            with self.subTest(session=use_session):
                opener = FakeOpener()
                with patch.object(compat, "_make_opener", return_value=opener), compat.Session() as session, \
                        patch.object(compat.os, "urandom", return_value=bytes.fromhex(BOUNDARY)):
                    (session if use_session else compat).post("https://example.test/", data={"k": "v"}, files={"f": ("n.bin", b"\x00\x01")},
                                                             headers={"Authorization": "Bearer test-only"}, timeout=60)
                request = opener.calls[0][0]
                expected = parts((['Content-Disposition: form-data; name="k"'], b"v"),
                                 (['Content-Disposition: form-data; name="f"; filename="n.bin"'], b"\x00\x01"))
                self.assertEqual(b"".join(bytes(chunk) for chunk in request.data), expected)
                self.assertEqual(request.get_header("Content-type"), "multipart/form-data; boundary=" + BOUNDARY)
                self.assertEqual(request.get_header("Content-length"), str(len(expected)))
                self.assertEqual(request.get_header("Authorization"), "Bearer test-only")
                self.assertEqual(request.get_method(), "POST")

    def test_a_content_type_the_caller_set_is_kept_and_empty_files_are_a_form(self):
        request = self.post(files={"f": b"1"}, headers={"Content-Type": "x/custom"})
        self.assertEqual(request.get_header("Content-type"), "x/custom")
        for files in ({}, [], None):
            request = self.post(data={"k": "a b"}, files=files)
            self.assertEqual((request.data, request.get_header("Content-type")), (b"k=a+b", "application/x-www-form-urlencoded"))

    def test_files_refuse_json_and_string_data(self):
        with patch.object(compat, "_make_opener") as factory:
            for options in ({"files": {"f": b"1"}, "json": {"a": 1}}, {"files": {"f": b"1"}, "data": "text"},
                            {"files": {"f": ("a",)}}):
                with self.subTest(options=options), self.assertRaises(compat.UnsupportedOption):
                    compat.post("https://example.test/", **options)
            factory.assert_not_called()

    def test_basic_auth_is_a_header_and_replaces_one_given(self):
        request = self.post(data={"grant_type": "client_credentials"}, auth=("id", "sécret"))
        self.assertEqual(request.get_header("Authorization"), "Basic aWQ6c+ljcmV0")
        request = self.post(auth=(b"id", "pw"), headers={"Authorization": "Bearer other"})
        self.assertEqual(request.get_header("Authorization"), "Basic aWQ6cHc=")
        with patch.object(compat, "_make_opener") as factory:
            for auth in ("id:pw", ("id",), ("id", "pw", "x"), ["id", "pw"], ("id", 5), ("имя", "pw"), object()):
                with self.subTest(auth=auth), self.assertRaises(compat.UnsupportedOption):
                    compat.post("https://example.test/", auth=auth)
            factory.assert_not_called()


class LocalTransportTests(unittest.TestCase):
    """Real sockets and TLS against localhost, trusted through the iOS path (bundled roots)."""

    def setUp(self):
        roots = types.SimpleNamespace(where=lambda: tls_fixture.authority().roots)
        for patcher in (patch.object(compat.sys, "platform", "ios"), patch.dict(sys.modules, {"certifi": roots})):
            patcher.start()
            self.addCleanup(patcher.stop)
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)

    @staticmethod
    def fields(headers, body):
        """``{name: (filename, content type, content)}`` of a received multipart body."""
        boundary = headers["Content-Type"].partition("boundary=")[2].encode()
        found = {}
        for section in body.split(b"--" + boundary)[1:-1]:
            head, _, content = section[2:].partition(b"\r\n\r\n")
            lines = dict(line.split(": ", 1) for line in head.decode("utf-8").split("\r\n"))
            values = dict(item.split("=", 1) for item in lines["Content-Disposition"].split("; ")[1:])
            found[values["name"].strip('"')] = (values.get("filename", "").strip('"') or None, lines.get("Content-Type"), content[:-2])
        return found

    def test_an_upload_from_disk_arrives_whole_with_its_fields(self):
        media = os.urandom(700_000)
        path = os.path.join(self.directory.name, "clip.mp4")
        Path(path).write_bytes(media)
        with tls_fixture.Server(lambda handler, body: handler.answer(body=b'{"url":"https://files.example/1"}')) as server:
            # Nothing of the upload is held here: the limit of buffered bodies does not apply.
            with patch.object(compat, "MAX_REQUEST_BYTES", 4096), open(path, "rb") as stream:
                response = compat.post(server.url + "/api/upload", headers={"Authorization": "Bearer test-only"},
                                       data={"filename": "clip"}, files={"image": ("clip.mp4", media, "video/mp4"), "file": stream}, timeout=30)
            self.assertEqual((response.status_code, response.json()), (200, {"url": "https://files.example/1"}))
            method, target, headers, body = server.requests[0]
            self.assertEqual((method, target, headers["Authorization"]), ("POST", "/api/upload", "Bearer test-only"))
            self.assertEqual((headers["Content-Length"], headers["Transfer-Encoding"]), (str(len(body)), None))
            self.assertEqual(self.fields(headers, body), {"filename": (None, None, b"clip"), "image": ("clip.mp4", "video/mp4", media),
                                                          "file": ("clip.mp4", None, media)})

    def test_a_redirect_that_keeps_the_method_sends_the_files_again(self):
        path = os.path.join(self.directory.name, "a.bin")
        Path(path).write_bytes(b"A" * 100_000)

        def respond(handler, body):
            if handler.path == "/first":
                handler.answer(307, b"", [("Location", "/second")])
            else:
                handler.answer(body=b"done")

        with tls_fixture.Server(respond) as server, open(path, "rb") as stream:
            response = compat.post(server.url + "/first", files={"file": stream})
            self.assertEqual((response.text, [item[1] for item in server.requests]), ("done", ["/first", "/second"]))
            self.assertEqual(server.requests[0][3], server.requests[1][3])
            self.assertEqual(self.fields(server.requests[1][2], server.requests[1][3])["file"], ("a.bin", None, b"A" * 100_000))

    def test_the_read_timeout_is_the_second_number(self):
        running = []

        def slow(handler, body):
            running[0].release.wait(0.6)
            handler.answer(body=b"late")

        with tls_fixture.Server(slow) as server:
            running.append(server)
            started = time.monotonic()
            with self.assertRaises(compat.Timeout):
                compat.get(server.url + "/", timeout=(5, 0.15))
            self.assertLess(time.monotonic() - started, 0.55)
            # The same wait fits a longer read timeout.
            self.assertEqual(compat.get(server.url + "/", timeout=(2, 5)).text, "late")
            # A streamed body is read under the read timeout too.
            with compat.get(server.url + "/", timeout=(2, 5), stream=True) as response:
                self.assertEqual(b"".join(response.iter_content(2)), b"late")

    def test_a_certificate_outside_the_roots_is_still_refused(self):
        with tls_fixture.Server(signed_by=tls_fixture.authority("other")) as server:
            with self.assertRaises(compat.SSLError):
                compat.get(server.url + "/")
            self.assertEqual(server.requests, [])


if __name__ == "__main__":
    unittest.main()
