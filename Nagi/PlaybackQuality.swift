import Foundation
import AVFoundation

struct WebVideoQuality: Codable, Equatable, Identifiable, Sendable {
    let url: URL
    let height: Int?
    var id: URL { url }
    var label: String { height.map { "\($0)p" } ?? (url.pathExtension.lowercased() == "m3u8" ? "自动" : "默认") }

    static func available(_ values: [Self], current: URL, currentHeight: Int? = nil) -> [Self] {
        var sources: [Self] = []
        for value in values.prefix(24) where BrowserAddress.isBrowsableURL(value.url) {
            guard value.height == nil || (120...8640).contains(value.height!) else { continue }
            // An active HLS playlist is automatic until a concrete rendition
            // has been verified. Its URL label is not an actual pixel size.
            let activeHeight = current.pathExtension.lowercased() == "m3u8" ? currentHeight : currentHeight ?? value.height
            let option = Self(url: value.url, height: value.url == current ? activeHeight : value.height)
            if let index = sources.firstIndex(where: { $0.url == option.url }) {
                // A later provider can identify a URL that the DOM supplied
                // without a label; do not discard that more precise metadata.
                if sources[index].height == nil && option.height != nil { sources[index] = option }
            } else { sources.append(option) }
        }
        if BrowserAddress.isBrowsableURL(current), !sources.contains(where: { $0.url == current }) {
            sources.append(Self(url: current, height: currentHeight))
        }
        var choices: [Self] = []
        for option in sources {
            guard option.height != nil || option.url == current else { continue }
            if let index = choices.firstIndex(where: { $0.height == option.height }) {
                let existing = choices[index]
                // Same resolution, one choice. An already active source has
                // priority; otherwise prefer a fixed MP4 over an HLS playlist.
                if option.url == current || (existing.url != current && option.url.pathExtension.lowercased() == "mp4" && existing.url.pathExtension.lowercased() != "mp4") {
                    choices[index] = option
                }
            } else { choices.append(option) }
        }
        return choices.sorted { ($0.height ?? Int.max) > ($1.height ?? Int.max) }
    }

    static func pixelHeight(of asset: AVURLAsset) async throws -> Int? {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { return nil }
        let size = try await track.load(.naturalSize)
        return pixelHeight(size)
    }

    static func pixelHeight(_ size: CGSize) -> Int? {
        let edge = min(abs(size.width), abs(size.height))
        guard edge.isFinite, edge >= 120, edge <= 8640 else { return nil }
        return Int(edge.rounded())
    }
}
