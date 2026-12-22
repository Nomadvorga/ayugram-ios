import Foundation
import UIKit
import WebKit
@preconcurrency import XCTest
@testable import AyuPluginBridge

/// The native originals of the remote WebView hooks. Only local documents enter WebKit.
@MainActor final class AyuUIHookWebTests: XCTestCase {
    func testOfflineViewRetainsItsDocumentAcrossRejectedLoads() async throws {
        let persistent = AyuBridgeWebView.persistsWebsiteData
        AyuBridgeWebView.persistsWebsiteData = false
        defer { AyuBridgeWebView.persistsWebsiteData = persistent }

        let host = try await AyuMemberTestHost()
        let view = try await host.construct("android.webkit.WebView", [.null])
        let root = try await host.mount(view)
        let engine = try XCTUnwrap(root.web)
        ayuExpect(try await host.invoke(view, "applyWebSetting", [.string("blockNetworkLoads"), .bool(true)]), .null)
        ayuExpect(try await host.invoke(view, "setWebSource", [.object(["$callback": .string("web")])]), .null)
        ayuExpect(try await host.invoke(view, "setWebClient", [.bool(true), .array([.string("onPageFinished")])]), .null)
        ayuExpect(try await host.invoke(view, "setBackgroundColor", [.integer(0x80000000)]), .null)
        XCTAssertEqual(try XCTUnwrap(engine.backgroundColor).cgColor.alpha, 128.0 / 255.0, accuracy: 0.001)
        XCTAssertNil(engine.webView)

        let url = "data:text/html;base64," + Data("<title>Local</title><script>document.title='Unexpected'</script>".utf8).base64EncodedString()
        ayuExpect(try await host.invoke(view, "loadUrl", [.string(url)]), .null)
        let events = await host.deliveredCallbacks(count: 1, timeout: 20)
        XCTAssertEqual(events.first?.id, "web")
        XCTAssertEqual(events.first?.arguments.last, .string(url))
        let page = try XCTUnwrap(engine.webView)
        XCTAssertEqual(page.title, "Local", "JavaScript is disabled by default")
        ayuExpect(try await host.invoke(view, "getProgress"), .integer(100))

        for target in ["https://remote.invalid/", "http://remote.invalid/", "file:///blocked", "content://blocked"] {
            let failure = await host.failure { try await host.invoke(view, "loadUrl", [.string(target)]) }
            XCTAssertEqual(failure, "UNSUPPORTED_API", target)
        }
        let headers = await host.failure { try await host.invoke(view, "loadUrl", [.string("about:blank"), .object([:])]) }
        XCTAssertEqual(headers, "INVALID_ARGUMENTS")
        XCTAssertTrue(page === engine.webView)
        XCTAssertEqual(page.url?.absoluteString, url)
        ayuExpect(try await host.invoke(view, "getUrl"), .string(url))
        ayuExpect(try await host.invoke(view, "getTitle"), .string("Local"))
        ayuExpect(try await host.invoke(view, "readWebSetting", [.string("blockNetworkLoads")]), .bool(true))
        ayuExpect(try await host.invoke(view, "destroyWebView"), .null)
    }

    func testInvalidArgumentsDoNotRealizeTheEngine() async throws {
        let host = try await AyuMemberTestHost()
        let view = try await host.construct("android.webkit.WebView", [.null])
        let root = try await host.mount(view)
        let engine = try XCTUnwrap(root.web)
        let invalid: [(String, [AyuBridgeValue])] = [
            ("loadUrl", [.null]), ("loadData", [.string("text"), .null]),
            ("loadDataWithBaseURL", [.null, .string("text"), .null, .null, .bool(true)]),
            ("clearCache", [.integer(1)]), ("goBack", [.integer(1)]), ("reload", [.bool(true)])
        ]
        for (name, arguments) in invalid {
            let failure = await host.failure { try await host.invoke(view, name, arguments) }
            XCTAssertEqual(failure, "INVALID_ARGUMENTS", name)
        }
        ayuExpect(try await host.invoke(view, "getUrl"), .null)
        ayuExpect(try await host.invoke(view, "canGoBack"), .bool(false))
        ayuExpect(try await host.invoke(view, "canGoForward"), .bool(false))
        XCTAssertNil(engine.webView)
    }
}
