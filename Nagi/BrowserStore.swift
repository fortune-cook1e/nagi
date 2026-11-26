import Foundation
import Observation

struct BrowserBookmark: Codable, Identifiable, Equatable {
    let id: UUID
    var url: URL
    var title: String
    var isShortcut: Bool
}

struct BrowserHistoryEntry: Codable, Identifiable, Equatable {
    var id: String { url.absoluteString }
    let url: URL
    let title: String
    let visitedAt: Date
}

@MainActor
@Observable
final class BrowserStore {
    private struct Snapshot: Codable {
        var bookmarks: [BrowserBookmark]
        var history: [BrowserHistoryEntry]
    }
    enum StoreError: Error { case invalidAddress, unreadableStore }
    private(set) var bookmarks: [BrowserBookmark] = []
    private(set) var history: [BrowserHistoryEntry] = []
    private(set) var loadError: String?
    private let fileURL: URL
    var shortcuts: [BrowserBookmark] { bookmarks.filter(\.isShortcut) }

    init(fileURL: URL = URL.applicationSupportDirectory.appendingPathComponent("Browser/library.json")) {
        self.fileURL = fileURL
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            let saved = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: fileURL))
            guard saved.bookmarks.allSatisfy({ BrowserAddress.isWebURL($0.url) }),
                  saved.history.allSatisfy({ BrowserAddress.isWebURL($0.url) }) else { throw StoreError.invalidAddress }
            bookmarks = saved.bookmarks
            history = Array(saved.history.prefix(100))
        } catch { loadError = "无法读取浏览器记录，原数据已保留。" }
    }

    func bookmark(for url: URL) -> BrowserBookmark? { bookmarks.first { $0.url == url } }

    func saveBookmark(url: URL, title: String, isShortcut: Bool) throws {
        guard BrowserAddress.isWebURL(url) else { throw StoreError.invalidAddress }
        var next = bookmarks
        if let index = next.firstIndex(where: { $0.url == url }) {
            next[index].title = displayTitle(title, url: url)
            next[index].isShortcut = isShortcut
        } else {
            next.insert(BrowserBookmark(id: UUID(), url: url, title: displayTitle(title, url: url), isShortcut: isShortcut), at: 0)
        }
        try persist(bookmarks: next, history: history)
    }

    func setShortcut(id: UUID, enabled: Bool) throws {
        var next = bookmarks
        guard let index = next.firstIndex(where: { $0.id == id }) else { return }
        next[index].isShortcut = enabled
        try persist(bookmarks: next, history: history)
    }

    func deleteBookmark(id: UUID) throws {
        try persist(bookmarks: bookmarks.filter { $0.id != id }, history: history)
    }

    func recordVisit(url: URL, title: String) throws {
        guard BrowserAddress.isWebURL(url) else { throw StoreError.invalidAddress }
        var next = history.filter { $0.url != url }
        next.insert(BrowserHistoryEntry(url: url, title: displayTitle(title, url: url), visitedAt: .now), at: 0)
        try persist(bookmarks: bookmarks, history: Array(next.prefix(100)))
    }

    func deleteHistory(id: String) throws {
        try persist(bookmarks: bookmarks, history: history.filter { $0.id != id })
    }

    func clearHistory() throws { try persist(bookmarks: bookmarks, history: []) }

    private func displayTitle(_ title: String, url: URL) -> String {
        let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? (url.host ?? url.absoluteString) : text
    }

    private func persist(bookmarks: [BrowserBookmark], history: [BrowserHistoryEntry]) throws {
        guard loadError == nil else { throw StoreError.unreadableStore }
        let data = try JSONEncoder().encode(Snapshot(bookmarks: bookmarks, history: history))
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
        self.bookmarks = bookmarks
        self.history = history
    }
}
