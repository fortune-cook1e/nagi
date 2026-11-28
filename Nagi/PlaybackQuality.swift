import Foundation

struct WebVideoQuality: Codable, Equatable, Identifiable, Sendable {
    let url: URL
    let height: Int?
    var id: URL { url }
    var label: String { height.map { "\($0)p" } ?? (url.pathExtension.lowercased() == "m3u8" ? "自动" : "默认") }

    static func available(_ values: [Self], current: URL) -> [Self] {
        var choices: [Self] = []
        for value in values.prefix(24) where BrowserAddress.isBrowsableURL(value.url) {
            guard value.height == nil || (120...8640).contains(value.height!) else { continue }
            if !choices.contains(where: { $0.url == value.url }) { choices.append(value) }
        }
        if BrowserAddress.isBrowsableURL(current), !choices.contains(where: { $0.url == current }) {
            choices.append(Self(url: current, height: nil))
        }
        return choices.sorted { ($0.height ?? Int.max) > ($1.height ?? Int.max) }
    }
}
