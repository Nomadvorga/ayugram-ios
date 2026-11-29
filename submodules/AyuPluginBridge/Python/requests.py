"""Small, synchronous requests-compatible HTTP(S) subset using only stdlib.

Plain ``http://`` URLs are served as on Android (self-hosted services on a LAN); ``https://`` is verified as before.

This module is opt-in through host capabilities.modules. It is not the upstream
requests package, an asynchronous transport, or a network sandbox. No global
session/cookies are shared between plugins. Native main must never wait for it.
"""
from __future__ import annotations

import base64
import gzip
import http.client
import io
import json as _json
import math
import os
import re
import socket
import ssl
import sys
import time
import types
import zlib
from collections.abc import Mapping, MutableMapping
from email.message import Message
from http.cookiejar import CookieJar
from urllib import error as _error
from urllib import parse as _parse
from urllib import request as _urlrequest

__version__ = "0.1.0-ayu-subset"
__path__ = []
MAX_RESPONSE_BYTES = 16 * 1024 * 1024
# A body this module holds in memory. A ``files=`` upload is sent part by part instead: only what
# cannot be streamed (see ``_Multipart``) counts against it.
MAX_REQUEST_BYTES = 8 * 1024 * 1024
DEFAULT_TIMEOUT = 15.0
# Not a ceiling of ``timeout=`` (requests has none): what ``java.net.HttpURLConnection`` waits
# when Java asks for no limit.
MAX_TIMEOUT = 60.0
_UPLOAD_CHUNK = 64 * 1024
_HEADER_NAME = re.compile(r"^[!#$%&'*+.^_`|~0-9A-Za-z-]+$")


class RequestException(Exception):
    def __init__(self, message="HTTP request failed", *, response=None):
        super().__init__(message)
        self.response = response


class ConnectionError(RequestException):
    pass


class Timeout(RequestException):
    pass


class SSLError(ConnectionError):
    pass


class HTTPError(RequestException):
    pass


class InvalidURL(RequestException, ValueError):
    pass


class TooManyRedirects(RequestException):
    pass


class ContentTooLarge(RequestException):
    pass


class ContentDecodingError(RequestException):
    pass


class UnsupportedOption(RequestException, ValueError):
    pass


class JSONDecodeError(_json.JSONDecodeError, RequestException):
    pass


class StreamConsumedError(RequestException, TypeError):
    pass


exceptions = types.ModuleType(__name__ + ".exceptions")
for _type in (RequestException, ConnectionError, Timeout, SSLError, HTTPError,
              InvalidURL, TooManyRedirects, ContentTooLarge, ContentDecodingError,
              UnsupportedOption, JSONDecodeError, StreamConsumedError):
    setattr(exceptions, _type.__name__, _type)
sys.modules[exceptions.__name__] = exceptions

# ``requests.utils`` re-exports these from the standard library; nothing else of it is provided.
utils = types.ModuleType(__name__ + ".utils")
utils.quote, utils.unquote, utils.urlparse, utils.urlunparse = _parse.quote, _parse.unquote, _parse.urlparse, _parse.urlunparse
sys.modules[utils.__name__] = utils


class CaseInsensitiveDict(MutableMapping):
    def __init__(self, values=None):
        self._values = {}
        if values is not None:
            self.update(values)

    def __getitem__(self, key):
        return self._values[key.lower()][1]

    def __setitem__(self, key, value):
        if not isinstance(key, str):
            raise TypeError("Header names must be strings")
        self._values[key.lower()] = (key, value)

    def __delitem__(self, key):
        del self._values[key.lower()]

    def __iter__(self):
        return (item[0] for item in self._values.values())

    def __len__(self):
        return len(self._values)

    def copy(self):
        return CaseInsensitiveDict(self.items())


class Response:
    def __init__(self, status_code, content, headers, url, stream=None):
        self.status_code = int(status_code)
        # ``content`` is None while the body of a ``stream=True`` response is still on its connection.
        self._content = None if content is None else bytes(content)
        self._stream, self._consumed = stream, content is not None
        self.headers = CaseInsensitiveDict(headers)
        self.url = url
        message = Message()
        message["Content-Type"] = self.headers.get("Content-Type", "")
        self.encoding = message.get_content_charset() or "utf-8"

    @property
    def content(self):
        if self._content is None:
            if self._consumed:
                raise RuntimeError("The content for this response was already consumed")
            chunks, total = [], 0
            for chunk in self.iter_content(65536):
                total += len(chunk)
                if total > MAX_RESPONSE_BYTES:
                    self.close()
                    raise ContentTooLarge("HTTP response exceeds buffering limit")
                chunks.append(chunk)
            self._content = b"".join(chunks)
        return self._content

    @property
    def raw(self):
        """The connection's stream of a ``stream=True`` response (undecoded bytes); empty once the body is buffered."""
        return self._stream if self._stream is not None else io.BytesIO()

    def iter_content(self, chunk_size=1, decode_unicode=False):
        if decode_unicode:
            raise UnsupportedOption("iter_content(decode_unicode=True) is not implemented")
        if chunk_size is not None and type(chunk_size) is not int:
            raise TypeError(f"chunk_size must be an int, it is instead a {type(chunk_size)}.")
        if self._content is not None:
            size = len(self._content) if chunk_size is None or chunk_size <= 0 else chunk_size
            return (self._content[start:start + size] for start in range(0, len(self._content), size))
        if self._consumed:
            raise StreamConsumedError()
        return self._read_stream(chunk_size if chunk_size is not None and chunk_size > 0 else 65536)

    def _read_stream(self, size):
        encoding = (self.headers.get("Content-Encoding") or "identity").lower().strip()
        decoder = zlib.decompressobj(16 + zlib.MAX_WBITS) if encoding == "gzip" else None
        try:
            while self._stream is not None:
                chunk = self._stream.read(size)
                if not chunk:
                    break
                if decoder is not None:
                    chunk = decoder.decompress(chunk)
                if chunk:
                    yield chunk
        except zlib.error:
            raise ContentDecodingError("Invalid gzip HTTP response") from None
        except ssl.SSLError:
            raise SSLError("HTTPS TLS verification or negotiation failed") from None
        except (OSError, ValueError):
            # requests reports a read that times out or breaks mid-body as a connection error.
            raise ConnectionError("HTTP connection or response failed") from None
        self._consumed = True
        self.close()

    @property
    def text(self):
        try:
            return self.content.decode(self.encoding or "utf-8", errors="replace")
        except LookupError:
            return self.content.decode("utf-8", errors="replace")

    @property
    def ok(self):
        return self.status_code < 400

    def __bool__(self):
        return self.ok

    def json(self, **kwargs):
        try:
            return _json.loads(self.content, **kwargs)
        except (ValueError, UnicodeError) as error:
            # Do not copy response text into an exception: it may contain tokens.
            raise JSONDecodeError("Invalid JSON response", "", 0) from None

    def raise_for_status(self):
        if 400 <= self.status_code < 600:
            raise HTTPError(f"HTTP request failed with status {self.status_code}", response=self)

    def close(self):
        # A buffered response's stream is closed already; a streamed one owns its connection until here.
        stream, self._stream = self._stream, None
        if stream is not None:
            stream.close()

    def __enter__(self):
        return self

    def __exit__(self, *args):
        self.close()



def _normalize_url(url, params=None):
    if not isinstance(url, str) or not url or any(ord(c) < 32 or ord(c) == 127 for c in url):
        raise InvalidURL("Expected an absolute HTTP or HTTPS URL")
    try:
        parts = _parse.urlsplit(url)
        scheme = parts.scheme.lower()
        # Plain HTTP is allowed as on Android, where Python sockets are outside the network security config:
        # self-hosted services on a LAN are the usual case. TLS verification of ``https`` is unchanged.
        if scheme not in ("http", "https") or not parts.hostname or parts.username is not None or parts.password is not None:
            raise ValueError
        host = parts.hostname.encode("idna").decode("ascii").lower()
        port = parts.port
        if any(c.isspace() for c in host) or any(c in host for c in "/\\?#@"):
            raise ValueError
        if ":" in host:
            # URL parser validates brackets; socket validates the IPv6 spelling.
            socket.inet_pton(socket.AF_INET6, host)
            host = "[" + host + "]"
        else:
            if not re.fullmatch(r"[a-z0-9.-]+", host) or any(not label or len(label) > 63 for label in host.rstrip(".").split(".")):
                raise ValueError
        authority = host + (":" + str(port) if port is not None else "")
        path = _parse.quote(parts.path or "/", safe="/:@-._~!$&'()*+,;=%")
        query = _parse.quote(parts.query, safe="=&?/:;+,$@-._~!()*'%")
        addition = _encode_params(params)
        if addition:
            query += ("&" if query else "") + addition
        return _parse.urlunsplit((scheme, authority, path, query, ""))
    except (ValueError, UnicodeError, OSError):
        raise InvalidURL("Invalid HTTP or HTTPS URL or embedded credentials") from None


def _origin(url):
    parts = _parse.urlsplit(url)
    scheme = parts.scheme.lower()
    return (scheme, parts.hostname.lower(), parts.port or (80 if scheme == "http" else 443))


def _encode_params(values):
    if values is None:
        return ""
    if isinstance(values, bytes):
        try:
            values = values.decode("utf-8")
        except UnicodeError:
            raise UnsupportedOption("Encoded parameters must be UTF-8") from None
    if isinstance(values, str):
        if any(ord(c) < 32 or ord(c) == 127 for c in values):
            raise UnsupportedOption("Invalid encoded parameters")
        return _parse.quote(values, safe="=&?/:;+,$@-._~!()*'%")
    try:
        items = values.items() if isinstance(values, Mapping) else values
        filtered = []
        for key, value in items:
            if value is None:
                continue
            if isinstance(value, (list, tuple)):
                value = [item for item in value if item is not None]
            filtered.append((key, value))
        return _parse.urlencode(filtered, doseq=True)
    except (TypeError, ValueError):
        raise UnsupportedOption("Expected parameter mapping or key-value pairs") from None


def _headers(values):
    result = CaseInsensitiveDict()
    for name, value in values.items():
        if not isinstance(name, str) or not _HEADER_NAME.fullmatch(name):
            raise UnsupportedOption("Invalid HTTP header name")
        if name.lower() in ("host", "content-length", "transfer-encoding"):
            raise UnsupportedOption("Transport-controlled header cannot be overridden")
        if isinstance(value, bytes):
            value = value.decode("latin-1")
        if not isinstance(value, str) or any(ord(c) < 32 and c != "\t" or ord(c) == 127 for c in value):
            raise UnsupportedOption("Invalid HTTP header value")
        try:
            value.encode("latin-1")
        except UnicodeError:
            raise UnsupportedOption("HTTP header value must be Latin-1") from None
        result[name] = value
    return result


def _timeouts(value):
    """``(connect, read)`` seconds of a ``timeout``: one number for both, or a pair as in requests."""
    pair = value if isinstance(value, tuple) else (value, value)
    if len(pair) != 2:
        raise UnsupportedOption("Invalid timeout: pass one number of seconds or a (connect, read) pair")
    for seconds in pair:
        if type(seconds) not in (int, float) or not math.isfinite(seconds) or seconds <= 0:
            raise UnsupportedOption("timeout must be a positive finite number of seconds or a (connect, read) pair of them")
    return float(pair[0]), float(pair[1])


def _basic_auth(auth):
    """The ``Authorization`` value of ``auth=(username, password)``, encoded as requests does (Latin-1)."""
    if not isinstance(auth, tuple) or len(auth) != 2 or not all(isinstance(part, (str, bytes)) for part in auth):
        raise UnsupportedOption("auth must be a (username, password) pair")
    try:
        username, password = (part.encode("latin-1") if isinstance(part, str) else part for part in auth)
    except UnicodeError:
        raise UnsupportedOption("auth must be Latin-1") from None
    return "Basic " + base64.b64encode(username + b":" + password).decode("ascii")


def _pairs(value, what):
    """requests' ``to_key_val_list``: the items of a mapping or of a list of pairs."""
    if value is None:
        return []
    if isinstance(value, (str, bytes, bool, int)):
        raise UnsupportedOption(f"{what} must be a mapping or a list of pairs")
    try:
        return [(name, item) for name, item in (value.items() if isinstance(value, Mapping) else value)]
    except (TypeError, ValueError):
        raise UnsupportedOption(f"{what} must be a mapping or a list of pairs") from None


def _guess_filename(source):
    name = getattr(source, "name", None)
    if name and isinstance(name, (str, bytes)) and name[:1] not in ("<", b"<") and name[-1:] not in (">", b">"):
        return os.path.basename(name)
    return None


def _header_parameter(name, value):
    """``name="value"`` of a part header, escaped as urllib3 2 does (HTML5: only quotes and line breaks)."""
    if isinstance(value, bytes):
        try:
            value = value.decode("utf-8")
        except UnicodeError:
            raise UnsupportedOption("Multipart names must be UTF-8") from None
    if not isinstance(value, str):
        raise UnsupportedOption("Multipart field and file names must be text")
    return f'{name}="{value.translate({10: "%0A", 13: "%0D", 34: "%22"})}"'


class _Multipart:
    """A ``multipart/form-data`` body, laid out as requests and urllib3 lay it out, sent part by part.

    Bytes the plugin already holds are sent from where they are, and a seekable binary file is read in
    chunks while it is sent, so an upload is not limited by ``MAX_REQUEST_BYTES``. Only what has to be
    built or read whole here (part headers, text, a file object that is text-mode or cannot seek)
    counts against that limit. Iterating again sends the same body: a 307/308 redirect repeats it.
    """

    def __init__(self, boundary=None):
        self.boundary = boundary or os.urandom(16).hex()
        self.content_type = "multipart/form-data; boundary=" + self.boundary
        self.length = 0
        self._parts = []
        self._text = bytearray()
        self._held = 0

    def _write(self, data):
        self._held += len(data)
        if self._held > MAX_REQUEST_BYTES:
            raise ContentTooLarge("HTTP request body exceeds limit")
        self._text += data
        self.length += len(data)

    def _attach(self, part, length):
        if self._text:
            self._parts.append(bytes(self._text))
            self._text = bytearray()
        self._parts.append(part)
        self.length += length

    def add(self, name, source, filename=None, content_type=None, headers=None):
        lines = ["Content-Disposition: form-data; " + "; ".join(
            _header_parameter(key, value) for key, value in (("name", name), ("filename", filename)) if value is not None)]
        if content_type:
            lines.append(f"Content-Type: {content_type}")
        if headers:
            if not isinstance(headers, Mapping):
                raise UnsupportedOption("Multipart part headers must be a mapping")
            lines.extend(f"{key}: {value}" for key, value in headers.items()
                         if value and key not in ("Content-Disposition", "Content-Type", "Content-Location"))
        if any(ord(c) < 32 and c != "\t" or ord(c) == 127 for line in lines for c in line):
            raise UnsupportedOption("Invalid multipart part header")
        self._write(("--" + self.boundary + "\r\n" + "\r\n".join(lines) + "\r\n\r\n").encode("utf-8"))
        if hasattr(source, "read"):
            source = self._stream(source)
        if type(source) is int:
            source = str(source)
        if isinstance(source, str):
            self._write(source.encode("utf-8"))
        elif isinstance(source, bytes):
            self._attach(source, len(source))
        elif isinstance(source, (bytearray, memoryview)):
            # A copy: the announced length must still hold when the body is sent.
            source = bytes(source)
            self._attach(source, len(source))
        elif isinstance(source, tuple):
            self._attach(source, source[2])
        else:
            raise UnsupportedOption("Unsupported multipart file content")
        self._write(b"\r\n")

    def _stream(self, source):
        """``(file, start, length)`` for a file that can be read while sending, else its whole content."""
        if isinstance(source, (io.BufferedIOBase, io.RawIOBase)):
            try:
                if source.seekable():
                    start = source.tell()
                    length = source.seek(0, io.SEEK_END) - start
                    source.seek(start)
                    if length >= 0:
                        return (source, start, length)
            except (OSError, ValueError):
                pass
        content = source.read()
        if not isinstance(content, (str, bytes, bytearray)):
            raise UnsupportedOption("Unsupported multipart file content")
        if len(content) > MAX_REQUEST_BYTES:
            raise ContentTooLarge("A file that cannot be streamed exceeds the request body limit")
        if isinstance(content, str):
            return content
        self._held += len(content)
        if self._held > MAX_REQUEST_BYTES:
            raise ContentTooLarge("HTTP request body exceeds limit")
        return bytes(content)

    def close(self):
        self._write(("--" + self.boundary + "--\r\n").encode("latin-1"))
        self._parts.append(bytes(self._text))
        self._text = bytearray()

    def __iter__(self):
        for part in self._parts:
            if isinstance(part, tuple):
                stream, start, remaining = part
                stream.seek(start)
                while remaining:
                    chunk = stream.read(min(_UPLOAD_CHUNK, remaining))
                    if not chunk or not isinstance(chunk, (bytes, bytearray)):
                        raise OSError("An uploaded file ended before its announced size")
                    remaining -= len(chunk)
                    yield chunk
            else:
                view = memoryview(part)
                for start in range(0, len(view), _UPLOAD_CHUNK):
                    yield view[start:start + _UPLOAD_CHUNK]


def _multipart(data, files):
    """The body of ``files=`` (with the fields of ``data=`` first), following requests' ``_encode_files``."""
    if isinstance(data, (str, bytes, bytearray)):
        raise UnsupportedOption("Data must not be a string.")
    body = _Multipart()
    for name, value in _pairs(data, "data"):
        values = [value] if isinstance(value, (str, bytes)) or not hasattr(value, "__iter__") else value
        for item in values:
            if item is not None:
                body.add(name, item if isinstance(item, bytes) else str(item))
    for name, value in _pairs(files, "files"):
        filename = content_type = headers = None
        if isinstance(value, (tuple, list)):
            if len(value) == 2:
                filename, source = value
            elif len(value) == 3:
                filename, source, content_type = value
            elif len(value) == 4:
                filename, source, content_type, headers = value
            else:
                raise UnsupportedOption("A file is (filename, content[, content_type[, headers]])")
        else:
            filename, source = _guess_filename(value) or name, value
        if source is not None:
            body.add(name, source, filename, content_type, headers)
    body.close()
    return body


class _Connection(http.client.HTTPSConnection):
    """Connects (and sends) under the connect timeout, then waits for the response under the read
    timeout, which is where urllib3 switches too."""

    read_timeout = None

    def getresponse(self):
        if self.sock is not None and self.read_timeout is not None:
            self.sock.settimeout(self.read_timeout)
        return super().getresponse()


class _HTTPSHandler(_urlrequest.HTTPSHandler):
    def __init__(self, context, read_timeout=None):
        super().__init__(context=context)
        self._read_timeout = read_timeout

    def https_open(self, req):
        read_timeout = self._read_timeout

        def connection(host, **options):
            created = _Connection(host, **options)
            created.read_timeout = read_timeout
            return created

        return self.do_open(connection, req, context=self._context)


class _PlainConnection(http.client.HTTPConnection):
    """The same two timeouts for a plain HTTP connection."""

    read_timeout = None

    def getresponse(self):
        if self.sock is not None and self.read_timeout is not None:
            self.sock.settimeout(self.read_timeout)
        return super().getresponse()


class _HTTPHandler(_urlrequest.HTTPHandler):
    def __init__(self, read_timeout=None):
        super().__init__()
        self._read_timeout = read_timeout

    def http_open(self, req):
        read_timeout = self._read_timeout

        def connection(host, **options):
            created = _PlainConnection(host, **options)
            created.read_timeout = read_timeout
            return created

        return self.do_open(connection, req)


class _SecureRedirect(_urlrequest.HTTPRedirectHandler):
    max_redirections = 5
    max_repeats = 2

    def __init__(self, enabled=True, deadline=None):
        self.enabled, self.deadline = enabled, deadline

    def _check_deadline(self):
        if self.deadline is not None and time.monotonic() >= self.deadline:
            raise Timeout("HTTP request elapsed deadline reached")

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        self._check_deadline()
        if not self.enabled:
            return None
        newurl = _normalize_url(newurl)
        method = req.get_method()
        if code == 303 and method != "HEAD" or code == 302 and method != "HEAD" or code == 301 and method == "POST":
            method = "GET"
        changed_method = method != req.get_method()
        other_origin = _origin(req.full_url) != _origin(newurl)
        copied = {}
        for key, value in req.header_items():
            lower = key.lower()
            if lower == "host" or changed_method and lower in ("content-length", "content-type", "transfer-encoding"):
                continue
            if other_origin and lower in ("authorization", "proxy-authorization", "cookie"):
                continue
            copied[key] = value
        return _urlrequest.Request(newurl, data=None if changed_method else req.data,
                                   headers=copied, origin_req_host=req.origin_req_host,
                                   unverifiable=True, method=method)

    def http_error_302(self, req, fp, code, msg, headers):
        self._check_deadline()
        try:
            return super().http_error_302(req, fp, code, msg, headers)
        except _error.HTTPError as error:
            if self.enabled and error.code in (301, 302, 303, 307, 308):
                raise TooManyRedirects("HTTP redirect limit reached") from None
            raise

    http_error_301 = http_error_302
    http_error_303 = http_error_302
    http_error_307 = http_error_302
    http_error_308 = http_error_302


def _make_opener(cookies, allow_redirects, deadline=None, read_timeout=None):
    if sys.platform == "ios":
        try:
            import certifi
            context = ssl.create_default_context(cafile=certifi.where())
        except (ImportError, OSError, ValueError):
            raise SSLError("Bundled HTTPS trust store is unavailable") from None
    else:
        context = ssl.create_default_context()
    return _urlrequest.build_opener(_SecureRedirect(allow_redirects, deadline),
                                   _HTTPSHandler(context, read_timeout), _HTTPHandler(read_timeout),
                                   _urlrequest.HTTPCookieProcessor(cookies))


def _read_response(stream, deadline=None):
    headers = stream.headers
    length = headers.get("Content-Length")
    if length is not None:
        try:
            if int(length) > MAX_RESPONSE_BYTES:
                raise ContentTooLarge("HTTP response exceeds buffering limit")
        except ValueError:
            pass
    chunks, total = [], 0
    while True:
        if deadline is not None and time.monotonic() >= deadline:
            raise Timeout("HTTP request elapsed deadline reached")
        chunk = stream.read(min(65536, MAX_RESPONSE_BYTES - total + 1))
        if deadline is not None and time.monotonic() >= deadline:
            raise Timeout("HTTP request elapsed deadline reached")
        if not chunk:
            break
        total += len(chunk)
        if total > MAX_RESPONSE_BYTES:
            raise ContentTooLarge("HTTP response exceeds buffering limit")
        chunks.append(chunk)
    content = b"".join(chunks)
    encoding = (headers.get("Content-Encoding") or "identity").lower().strip()
    if encoding == "gzip":
        try:
            with gzip.GzipFile(fileobj=io.BytesIO(content)) as compressed:
                content = compressed.read(MAX_RESPONSE_BYTES + 1)
        except (OSError, EOFError):
            raise ContentDecodingError("Invalid gzip HTTP response") from None
        if len(content) > MAX_RESPONSE_BYTES:
            raise ContentTooLarge("Decoded HTTP response exceeds buffering limit")
    elif encoding not in ("", "identity"):
        raise ContentDecodingError("Unsupported HTTP content encoding")
    return content


class Session:
    def __init__(self):
        self.headers = CaseInsensitiveDict({"User-Agent": "AyuPluginBridge/1 requests-compat",
                                            "Accept": "*/*", "Accept-Encoding": "identity"})
        self.cookies = CookieJar()
        self._closed = False

    def request(self, method, url, *, params=None, data=None, json=None, headers=None,
                timeout=DEFAULT_TIMEOUT, stream=False, allow_redirects=True,
                verify=True, files=None, auth=None, **kwargs):
        if self._closed:
            raise RequestException("HTTP session is closed")
        if kwargs:
            raise UnsupportedOption("Unsupported requests options: " + ", ".join(sorted(kwargs)))
        if type(stream) is not bool:
            raise UnsupportedOption("stream must be bool")
        if verify is not True:
            raise UnsupportedOption("TLS verification cannot be disabled or overridden")
        if type(allow_redirects) is not bool:
            raise UnsupportedOption("allow_redirects must be bool")
        connect_timeout, read_timeout = _timeouts(timeout)
        if not isinstance(method, str) or not re.fullmatch(r"[A-Za-z]+", method):
            raise UnsupportedOption("Invalid HTTP method")
        url = _normalize_url(url, params)
        merged = self.headers.copy()
        if headers is not None:
            if not isinstance(headers, Mapping):
                raise UnsupportedOption("headers must be a mapping")
            for name, value in headers.items():
                if value is None:
                    merged.pop(name, None)
                else:
                    merged[name] = value
        if auth is not None:
            merged["Authorization"] = _basic_auth(auth)
        merged = _headers(merged)
        if data is not None and json is not None:
            raise UnsupportedOption("Pass data or json, not both")
        if files:
            if json is not None:
                raise UnsupportedOption("Pass files or json, not both")
            payload = _multipart(data, files)
            merged.setdefault("Content-Type", payload.content_type)
        elif json is not None:
            try:
                payload = _json.dumps(json, allow_nan=False, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
            except (ValueError, TypeError, RecursionError):
                raise UnsupportedOption("Request JSON must be finite and serializable") from None
            merged.setdefault("Content-Type", "application/json")
        elif isinstance(data, (Mapping, list, tuple)):
            payload = _encode_params(data).encode("utf-8")
            merged.setdefault("Content-Type", "application/x-www-form-urlencoded")
        elif isinstance(data, str):
            payload = data.encode("utf-8")
        elif isinstance(data, (bytes, bytearray)):
            payload = bytes(data)
        elif data is None:
            payload = None
        else:
            raise UnsupportedOption("Unsupported request body type")
        sent = dict(merged.items())
        if isinstance(payload, _Multipart):
            # The length is known without reading the files; without it urllib would send chunks.
            sent["Content-Length"] = str(payload.length)
        elif payload is not None and len(payload) > MAX_REQUEST_BYTES:
            raise ContentTooLarge("HTTP request body exceeds limit")
        request = _urlrequest.Request(url, data=payload, headers=sent, method=method.upper())
        response = None
        # The elapsed bound of a buffered request: time to connect plus time to read.
        deadline = time.monotonic() + connect_timeout + read_timeout
        try:
            opener = _make_opener(self.cookies, allow_redirects, deadline, read_timeout)
            try:
                response = opener.open(request, timeout=connect_timeout)
            except _error.HTTPError as error:
                # requests returns responses for HTTP status errors; only
                # raise_for_status() converts 4xx/5xx into HTTPError.
                response = error
            final_url = _normalize_url(response.geturl())
            status = response.status if getattr(response, "status", None) is not None else response.code
            if stream and request.get_method() != "HEAD":
                encoding = (response.headers.get("Content-Encoding") or "identity").lower().strip()
                if encoding not in ("", "identity", "gzip"):
                    raise ContentDecodingError("Unsupported HTTP content encoding")
                # The body stays on the connection, which the response owns from here on.
                streamed, response = Response(status, None, response.headers, final_url, stream=response), None
                return streamed
            body = b"" if request.get_method() == "HEAD" else _read_response(response, deadline)
            return Response(status, body, response.headers, final_url)
        except RequestException:
            raise
        except (socket.timeout, TimeoutError):
            raise Timeout("HTTP request timed out") from None
        except ssl.SSLError:
            raise SSLError("HTTPS TLS verification or negotiation failed") from None
        except _error.URLError as error:
            if isinstance(error.reason, (socket.timeout, TimeoutError)):
                raise Timeout("HTTP request timed out") from None
            if isinstance(error.reason, ssl.SSLError):
                raise SSLError("HTTPS TLS verification or negotiation failed") from None
            raise ConnectionError("HTTP connection failed") from None
        except (OSError, ValueError):
            raise ConnectionError("HTTP connection or response failed") from None
        finally:
            if response is not None:
                response.close()

    def get(self, url, params=None, **kwargs):
        return self.request("GET", url, params=params, **kwargs)

    def post(self, url, data=None, json=None, **kwargs):
        return self.request("POST", url, data=data, json=json, **kwargs)

    def put(self, url, data=None, **kwargs):
        return self.request("PUT", url, data=data, **kwargs)

    def patch(self, url, data=None, **kwargs):
        return self.request("PATCH", url, data=data, **kwargs)

    def delete(self, url, **kwargs):
        return self.request("DELETE", url, **kwargs)

    def head(self, url, **kwargs):
        kwargs.setdefault("allow_redirects", False)
        return self.request("HEAD", url, **kwargs)

    def options(self, url, **kwargs):
        return self.request("OPTIONS", url, **kwargs)

    def close(self):
        self._closed = True
        self.cookies.clear()

    def __enter__(self):
        return self

    def __exit__(self, *args):
        self.close()


def request(method, url, **kwargs):
    with Session() as session:
        return session.request(method, url, **kwargs)


def get(url, params=None, **kwargs):
    return request("GET", url, params=params, **kwargs)


def post(url, data=None, json=None, **kwargs):
    return request("POST", url, data=data, json=json, **kwargs)


def put(url, data=None, **kwargs):
    return request("PUT", url, data=data, **kwargs)


def patch(url, data=None, **kwargs):
    return request("PATCH", url, data=data, **kwargs)


def delete(url, **kwargs):
    return request("DELETE", url, **kwargs)


def head(url, **kwargs):
    kwargs.setdefault("allow_redirects", False)
    return request("HEAD", url, **kwargs)


def options(url, **kwargs):
    return request("OPTIONS", url, **kwargs)
