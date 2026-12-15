import Foundation
import MediaPlayer

/// Local iOS playback metadata for AyuGram music only. MediaManager owns playback.
final class AyuExteraNowPlaying {
    struct Labels: Equatable {
        let title: String
        let artist: String
        let album: String

        init?(defaults: UserDefaults = .standard) {
            guard defaults.bool(forKey: "ayu.plugin.runtime.extera_rpc") else {
                return nil
            }
            func field(_ name: String) -> String {
                return defaults.string(forKey: "ayu.plugin.runtime.extera_rpc.\(name)")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            }
            self.title = field("title")
            self.artist = field("artist")
            self.album = field("album")
            guard !self.title.isEmpty, !self.artist.isEmpty else {
                return nil
            }
        }
    }

    private var labels = Labels()
    private var original: [String: Any]?
    private var observer: NSObjectProtocol?

    init() {
        self.observer = NotificationCenter.default.addObserver(forName: Notification.Name("AyuPluginRuntimeChanged"), object: nil, queue: .main) { [weak self] event in
            guard event.object as? String == "extera_rpc", let self else { return }
            let labels = Labels()
            guard labels != self.labels else { return }
            self.labels = labels
            if let original = self.original, original[MPMediaItemPropertyArtist] != nil {
                self.publish(original)
            }
        }
    }

    deinit {
        if let observer = self.observer {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func publish(_ info: [String: Any]?) {
        self.original = info
        MPNowPlayingInfoCenter.default().nowPlayingInfo = Self.metadata(info, labels: self.labels)
    }

    static func metadata(_ info: [String: Any]?, labels: Labels?) -> [String: Any]? {
        // MediaManager supplies an artist only for .music, including unknown artists.
        guard var info, info[MPMediaItemPropertyArtist] != nil, let labels else { return info }
        info[MPMediaItemPropertyTitle] = labels.title
        info[MPMediaItemPropertyArtist] = labels.artist
        info[MPMediaItemPropertyAlbumTitle] = labels.album.isEmpty ? nil : labels.album
        return info
    }
}
