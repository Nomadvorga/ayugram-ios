import Foundation
import SwiftSignalKit

private let ayuPluginUnviewedDownloadsForced = Atomic<(() -> Bool)?>(value: nil)

/// Sets what tells whether a plugin makes the app answer that there are downloads the person has not
/// looked at (Android: a hook that makes `DownloadController.hasUnviewedDownloads` answer true); nil
/// when the plugin bridge is not bound. The source is read where the chat list decides whether to
/// show its downloads button and must be cheap.
public func ayuPluginSetUnviewedDownloadsForced(_ source: (() -> Bool)?) {
    let _ = ayuPluginUnviewedDownloadsForced.swap(source)
}

/// Whether the chat list keeps its downloads button although nothing is downloading or unseen.
public func ayuPluginForcesUnviewedDownloads() -> Bool {
    guard let forced = ayuPluginUnviewedDownloadsForced.with({ $0 }) else {
        return false
    }
    return forced()
}
