import Foundation
import Observation
import CryptoKit

struct BrowserBookmark: Codable, Identifiable, Equatable {
    let id: UUID
    var url: URL
    var title: String
    var isShortcut: Bool
    var iconURL: URL? = nil
    var createdAt: Date? = nil
    var pinnedAt: Date? = nil
}

struct BrowserBookmarkGroup: Identifiable {
    var id: String { domain }
    let domain: String
    let bookmarks: [BrowserBookmark]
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
        var groupsBookmarksByDomain: Bool?
        var minimumAnalysisDurationSeconds: Int?
    }
    static let defaultMinimumAnalysisDurationSeconds = 10
    enum StoreError: Error { case invalidAddress, unreadableStore }
    private(set) var bookmarks: [BrowserBookmark] = []
    private(set) var history: [BrowserHistoryEntry] = []
    private(set) var groupsBookmarksByDomain = false
    private(set) var minimumAnalysisDurationSeconds = defaultMinimumAnalysisDurationSeconds
    private(set) var expandedBookmarkDomains: Set<String> = []
    private(set) var loadError: String?
    private let fileURL: URL
    @ObservationIgnored private let now: () -> Date
    var shortcuts: [BrowserBookmark] { bookmarks.filter(\.isShortcut) }

    var sortedBookmarks: [BrowserBookmark] {
        bookmarks.enumerated().sorted { left, right in
            switch (left.element.pinnedAt, right.element.pinnedAt) {
            case let (lhs?, rhs?) where lhs != rhs: return lhs > rhs
            case (_?, nil): return true
            case (nil, _?): return false
            default: return left.offset < right.offset
            }
        }.map(\.element)
    }

    var bookmarkGroups: [BrowserBookmarkGroup] {
        let groups = Dictionary(grouping: sortedBookmarks) { BookmarkDomain.site(for: $0.url) }
        return groups.keys.sorted().map { BrowserBookmarkGroup(domain: $0, bookmarks: groups[$0] ?? []) }
    }

    init(fileURL: URL = URL.applicationSupportDirectory.appendingPathComponent("Browser/library.json"),
         now: @escaping () -> Date = { .now }) {
        self.fileURL = fileURL
        self.now = now
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            let saved = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: fileURL))
            guard saved.bookmarks.allSatisfy({ BrowserAddress.isWebURL($0.url) }),
                  saved.history.allSatisfy({ BrowserAddress.isWebURL($0.url) }) else { throw StoreError.invalidAddress }
            bookmarks = saved.bookmarks
            groupsBookmarksByDomain = saved.groupsBookmarksByDomain ?? false
            minimumAnalysisDurationSeconds = max(0, saved.minimumAnalysisDurationSeconds ?? Self.defaultMinimumAnalysisDurationSeconds)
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
            next.insert(BrowserBookmark(id: UUID(), url: url, title: displayTitle(title, url: url), isShortcut: isShortcut, createdAt: now()), at: 0)
        }
        try persist(bookmarks: next, history: history)
    }

    func setShortcut(id: UUID, enabled: Bool) throws {
        var next = bookmarks
        guard let index = next.firstIndex(where: { $0.id == id }) else { return }
        next[index].isShortcut = enabled
        try persist(bookmarks: next, history: history)
    }

    func setPinned(id: UUID, enabled: Bool) throws {
        var next = bookmarks
        guard let index = next.firstIndex(where: { $0.id == id }),
              (next[index].pinnedAt != nil) != enabled else { return }
        if enabled {
            // Keep the latest pin first even if the clock moves backwards.
            let previous = bookmarks.compactMap(\.pinnedAt).max()?.timeIntervalSinceReferenceDate ?? -.infinity
            next[index].pinnedAt = Date(timeIntervalSinceReferenceDate: max(now().timeIntervalSinceReferenceDate, previous.nextUp))
        } else { next[index].pinnedAt = nil }
        try persist(bookmarks: next, history: history)
    }

    func setBookmarkGrouping(_ enabled: Bool) throws {
        try persist(bookmarks: bookmarks, history: history, groupsBookmarksByDomain: enabled)
    }

    func setMinimumAnalysisDurationSeconds(_ seconds: Int) throws {
        try persist(bookmarks: bookmarks, history: history, minimumAnalysisDurationSeconds: max(0, seconds))
    }

    func toggleBookmarkGroup(_ domain: String) {
        if expandedBookmarkDomains.contains(domain) { expandedBookmarkDomains.remove(domain) }
        else { expandedBookmarkDomains.insert(domain) }
    }

    func deleteBookmark(id: UUID) throws {
        let oldIcon = bookmarks.first { $0.id == id }?.iconURL
        try persist(bookmarks: bookmarks.filter { $0.id != id }, history: history)
        removeUnusedIcon(oldIcon)
    }

    func iconData(for bookmark: BrowserBookmark) -> Data? {
        guard let url = bookmark.iconURL else { return nil }
        return try? Data(contentsOf: iconFile(for: url))
    }

    // Called only for a visited page, never by the library/home screen.
    func updateIcon(bookmarkID: UUID, candidates: [URL],
                    load: (URL) async -> Data? = WebsiteIcon.download) async {
        guard bookmarks.contains(where: { $0.id == bookmarkID }) else { return }
        for url in candidates.prefix(8) where BrowserAddress.isBrowsableURL(url) {
            let file = iconFile(for: url)
            let cached = try? Data(contentsOf: file)
            let fetched: Data?
            if let cached { fetched = cached } else { fetched = await load(url) }
            guard let data = fetched else { continue }
            guard !Task.isCancelled, let index = bookmarks.firstIndex(where: { $0.id == bookmarkID }) else { return }
            let oldIcon = bookmarks[index].iconURL
            do {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: file, options: .atomic)
                var next = bookmarks
                next[index].iconURL = url
                try persist(bookmarks: next, history: history)
                removeUnusedIcon(oldIcon)
            } catch { removeUnusedIcon(url) }
            return
        }
    }

    private func iconFile(for url: URL) -> URL {
        let key = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return fileURL.deletingLastPathComponent().appendingPathComponent("Icons/" + key + ".png")
    }

    private func removeUnusedIcon(_ url: URL?) {
        guard let url, !bookmarks.contains(where: { $0.iconURL == url }) else { return }
        try? FileManager.default.removeItem(at: iconFile(for: url))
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

    private func persist(bookmarks: [BrowserBookmark], history: [BrowserHistoryEntry],
                         groupsBookmarksByDomain: Bool? = nil,
                         minimumAnalysisDurationSeconds: Int? = nil) throws {
        guard loadError == nil else { throw StoreError.unreadableStore }
        let grouped = groupsBookmarksByDomain ?? self.groupsBookmarksByDomain
        let minimumDuration = max(0, minimumAnalysisDurationSeconds ?? self.minimumAnalysisDurationSeconds)
        let data = try JSONEncoder().encode(Snapshot(
            bookmarks: bookmarks,
            history: history,
            groupsBookmarksByDomain: grouped,
            minimumAnalysisDurationSeconds: minimumDuration
        ))
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
        self.bookmarks = bookmarks
        self.history = history
        self.groupsBookmarksByDomain = grouped
        self.minimumAnalysisDurationSeconds = minimumDuration
    }
}
