import Foundation
import XCTest
@testable import AyuPluginBridge

/// Plugin networking in the real interpreter, without a network: what a default TLS context trusts,
/// and that the `requests` shapes Android plugins use get as far as the socket.
@MainActor
final class AyuPluginEndToEndNetworkTests: XCTestCase {
    func testPlainSSLVerifiesAndRequestsAcceptsUploadsAndTimeoutPairs() async throws {
        let stack = try AyuEndToEnd.shared()
        stack.bindApplication()
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_network_shapes", """
        import io
        import ssl
        import sys
        import urllib.request

        import requests
        from base_plugin import BasePlugin

        \(AyuEndToEnd.recorder)


        def outcome(**options):
            # Nothing listens on port 1: a request that was accepted ends at the refused connection.
            try:
                requests.post("https://localhost:1/upload", **options)
            except requests.exceptions.UnsupportedOption as error:
                return "refused: " + str(error)
            except requests.exceptions.ConnectionError:
                return "sent"
            return "answered"


        def default_context():
            context = ssl.create_default_context()
            return [context.verify_mode == ssl.CERT_REQUIRED, context.check_hostname, context.cert_store_stats()["x509_ca"] > 0]


        class NetworkPlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                self.record("default_context", default_context)
                self.record("https_handler", lambda: hasattr(urllib.request, "HTTPSHandler"))
                self.record("trust_installed", lambda: "_ayu_tls" in sys.modules)
                self.record("timeout_pair", lambda: outcome(timeout=(1, 120)))
                self.record("long_timeout", lambda: outcome(timeout=300))
                self.record("files", lambda: outcome(files={"file": io.BytesIO(b"abc")}, timeout=(1, 1)))
                self.record("files_and_data", lambda: outcome(data={"filename": "a"}, files={"image": ("a.png", b"abc", "image/png")}, timeout=(1, 1)))
                self.record("auth", lambda: outcome(data={"grant_type": "client_credentials"}, auth=("id", "secret"), timeout=(1, 1)))
                self.record("unverified", lambda: outcome(verify=False))
        """))
        func stored(_ key: String) -> AyuBridgeValue { stack.stored(id, key) }
        // The test interpreter is the Mac's, which trusts its own OpenSSL store; on iOS the SDK
        // points the same default at the bundled roots (`Tests/Python/test_tls_trust.py`).
        XCTAssertEqual(stored("default_context"), .array([.bool(true), .bool(true), .bool(true)]))
        XCTAssertEqual(stored("https_handler"), .bool(true))
        XCTAssertEqual(stored("trust_installed"), .bool(true))
        for key in ["timeout_pair", "long_timeout", "files", "files_and_data", "auth"] {
            XCTAssertEqual(stored(key), .string("sent"), key)
        }
        XCTAssertEqual(stored("unverified").string?.hasPrefix("refused: "), true, "\(stored("unverified"))")
        await stack.remove(id)
    }
}
