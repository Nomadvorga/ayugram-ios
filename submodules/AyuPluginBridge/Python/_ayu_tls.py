"""Default TLS trust for plugin code that uses ``ssl``, ``urllib`` or ``http.client`` directly.

Plugin HTTPS never passes through a host operation: CPython's own sockets and ``_ssl`` (OpenSSL)
carry it. Inside an iOS app the certificate paths compiled into OpenSSL do not exist, so a default
context (``ssl.create_default_context()``, ``urllib.request.urlopen``, ``HTTPSConnection``) would
hold no trust roots and every verification would fail with ``CERTIFICATE_VERIFY_FAILED``.

``install`` points OpenSSL's ``SSL_CERT_FILE`` at the bundled, checksum-pinned certifi roots, the
same file ``requests`` passes explicitly, before any plugin code runs. OpenSSL reads the variable
every time a context loads its default paths. Verification itself is never relaxed: without the
bundle nothing is set and HTTPS keeps failing closed.
"""
from __future__ import annotations

import os
import sys

VARIABLE = "SSL_CERT_FILE"


def bundled_roots():
    """The packaged certifi bundle, or None when it is absent or unreadable."""
    try:
        import certifi
        path = certifi.where()
    except Exception:
        return None
    return path if isinstance(path, str) and os.path.isfile(path) else None


def install(platform=None):
    """Makes the bundled roots the default trust store on iOS; returns the file now in force.

    Other platforms keep the verification of their own OpenSSL build (None), as ``requests`` does.
    """
    if (platform or sys.platform) != "ios":
        return None
    path = bundled_roots()
    if path is not None:
        os.environ[VARIABLE] = path
    return path
