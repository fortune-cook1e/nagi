import Foundation
import Observation
import CryptoKit
import UIKit
import WebKit

struct MangaChapter: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var pageURL: URL
    var book: String
    var title: String
    var images: [URL]
    var position = 1
    var mode = "scroll"
    var updatedAt = Date()
    var isPrivate = false
    var deletedAt: Date?
    var lastReadAt: Date?
    var completedAt: Date?
    var imageNumbers: [String: Int]?
}

@MainActor @Observable final class MangaStore {
    private(set) var records: [MangaChapter] = []
    private(set) var loadFailed = false
    private let root: URL
    func coverURL(_ chapter: MangaChapter) -> URL {
        Self.coverURL(image: chapter.images[0], source: chapter.pageURL, root: root)
    }
    static func coverURL(image: URL, source: URL, root: URL = .applicationSupportDirectory.appendingPathComponent("Manga")) -> URL {
        let hash = SHA256.hash(data: Data((source.absoluteString + image.absoluteString).utf8)).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent("Covers").appendingPathComponent(hash + ".jpg")
    }
    var downloading: Set<UUID> = []
    var downloadError: String?
    private var downloadTasks: [UUID: Task<Void, Never>] = [:]
    var revision = 0

    func offlineURL(image: URL, source: URL) -> URL {
        root.appendingPathComponent("Offline").appendingPathComponent(Self.coverURL(image: image, source: source).lastPathComponent)
    }
    func offlineCount(_ chapter: MangaChapter) -> Int {
        _ = revision
        return chapter.images.filter { FileManager.default.fileExists(atPath: offlineURL(image: $0, source: chapter.pageURL).path) }.count
    }
    func pauseDownloads() {
        for task in downloadTasks.values { task.cancel() }
    }
    func toggleDownload(_ id: UUID, unlocked: Bool) {
        if let task = downloadTasks[id] { task.cancel(); return }
        guard let chapter = item(id, unlocked: unlocked) else { return }
        downloading.insert(id)
        downloadTasks[id] = Task {
            defer { downloading.remove(id); downloadTasks[id] = nil; revision += 1 }
            do {
                let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
                for url in chapter.images {
                    try Task.checkCancellation()
                    guard let current = item(id, unlocked: unlocked), current.images == chapter.images else { throw CancellationError() }
                    let file = offlineURL(image: url, source: chapter.pageURL)
                    if FileManager.default.fileExists(atPath: file.path) { continue }
                    var request = URLRequest(url: url)
                    request.setValue(chapter.pageURL.absoluteString, forHTTPHeaderField: "Referer")
                    let scoped = cookies.filter {
                        let domain = $0.domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
                        let host = url.host ?? ""
                        return (host == domain || host.hasSuffix("." + domain)) && url.path.hasPrefix($0.path) && (!$0.isSecure || url.scheme == "https")
                    }
                    for (key, value) in HTTPCookie.requestHeaderFields(with: scoped) { request.setValue(value, forHTTPHeaderField: key) }
                    try await MangaImageLoader.shared.saveOffline(request, to: file)
                    guard !Task.isCancelled, item(id, unlocked: unlocked)?.images == chapter.images else {
                        try? FileManager.default.removeItem(at: file)
                        throw CancellationError()
                    }
                    revision += 1
                }
            } catch {
                if !Task.isCancelled { downloadError = "下载已暂停，点击下载按钮可补下剩余页。" }
            }
        }
    }
    func removeOffline(_ chapter: MangaChapter) throws {
        downloadTasks[chapter.id]?.cancel()
        for image in chapter.images {
            let file = offlineURL(image: image, source: chapter.pageURL)
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        }
        revision += 1
    }
    func storedBytes(trash: Bool, covers: Bool = false) -> Int64 {
        _ = revision
        let directory = root.appendingPathComponent(covers ? "Covers" : "Offline")
        let names = Set(records.filter { ($0.deletedAt != nil) == trash }.flatMap { c in
            covers ? [coverURL(c).lastPathComponent] : c.images.map { offlineURL(image: $0, source: c.pageURL).lastPathComponent }
        })
        return names.reduce(0) { total, name in
            let bytes = (try? directory.appendingPathComponent(name).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return total + Int64(bytes)
        }
    }

    init(root: URL = .applicationSupportDirectory.appendingPathComponent("Manga")) {
        self.root = root
        let file = root.appendingPathComponent("chapters.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            records = try JSONDecoder().decode([MangaChapter].self, from: Data(contentsOf: file))
            guard Set(records.map(\.id)).count == records.count,
                  records.allSatisfy({ !$0.images.isEmpty && $0.images.count <= 1000 && BrowserAddress.isBrowsableURL($0.pageURL) && $0.images.allSatisfy(BrowserAddress.isBrowsableURL) }) else {
                throw CocoaError(.fileReadCorruptFile)
            }
        } catch { records = []; loadFailed = true }
    }
    func items(privateSpace: Bool, unlocked: Bool) -> [MangaChapter] {
        records.filter { $0.deletedAt == nil && $0.isPrivate == privateSpace && (!privateSpace || unlocked) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }
    func trashItems(unlocked: Bool) -> [MangaChapter] {
        unlocked ? records.filter { $0.deletedAt != nil } : []
    }
    func item(_ id: UUID, unlocked: Bool) -> MangaChapter? {
        records.first { $0.id == id && $0.deletedAt == nil && (!$0.isPrivate || unlocked) }
    }
    @discardableResult func save(page: URL, book: String, title: String, images: [URL], pageNumbers: [String: Int] = [:]) throws -> UUID {
        let pages = Array(NSOrderedSet(array: images).compactMap { $0 as? URL })
        guard BrowserAddress.isBrowsableURL(page), !pages.isEmpty, pages.count <= 1000,
              pages.allSatisfy(BrowserAddress.isBrowsableURL), !book.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CocoaError(.validationMissingMandatoryProperty) }
        var copy = records
        if let index = copy.firstIndex(where: { $0.pageURL == page }) {
            guard !copy[index].isPrivate || copy[index].deletedAt != nil else { throw CocoaError(.fileReadNoPermission) }
            if copy[index].deletedAt != nil {
                copy[index].deletedAt = nil
                copy[index].isPrivate = false
            }
            copy[index].book = book.trimmingCharacters(in: .whitespacesAndNewlines)
            copy[index].title = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let previous = copy[index]
            let readImage = previous.images[min(max(0, previous.position - 1), previous.images.count - 1)]
            var merged = previous.images
            for (offset, page) in pages.enumerated() where !merged.contains(page) {
                if let next = pages.dropFirst(offset + 1).first(where: { merged.contains($0) }), let anchor = merged.firstIndex(of: next) {
                    merged.insert(page, at: anchor)
                } else { merged.append(page) }
            }
            guard merged.count <= 1000 else { throw CocoaError(.validationMissingMandatoryProperty) }
            var numbers = previous.imageNumbers ?? [:]
            for (url, number) in pageNumbers where merged.contains(where: { $0.absoluteString == url }) && (0...1000).contains(number) { numbers[url] = number }
            if merged.allSatisfy({ numbers[$0.absoluteString] != nil }), Set(merged.compactMap { numbers[$0.absoluteString] }).count == merged.count {
                merged.sort { numbers[$0.absoluteString]! < numbers[$1.absoluteString]! }
            }
            copy[index].imageNumbers = numbers
            copy[index].images = merged
            copy[index].position = (merged.firstIndex(of: readImage) ?? 0) + 1
            if merged != previous.images { copy[index].completedAt = nil }
            copy[index].updatedAt = .now
            try commit(copy)
            return copy[index].id
        }
        var record = MangaChapter(pageURL: page, book: book.trimmingCharacters(in: .whitespacesAndNewlines), title: title.trimmingCharacters(in: .whitespacesAndNewlines), images: pages)
        record.imageNumbers = pageNumbers.filter { key, value in pages.contains(where: { $0.absoluteString == key }) && (0...1000).contains(value) }
        try commit(copy + [record])
        return record.id
    }
    func progress(_ id: UUID, page: Int, mode: String, unlocked: Bool) throws {
        try change(id, unlocked: unlocked) {
            $0.lastReadAt = .now
            $0.position = min(max(1, page), $0.images.count)
            $0.mode = ["scroll", "ltr", "rtl"].contains(mode) ? mode : "scroll"
        }
    }
    func markRead(_ id: UUID, unlocked: Bool) throws {
        try change(id, unlocked: unlocked) {
            $0.completedAt = $0.completedAt ?? .now
            $0.lastReadAt = .now
        }
    }
    func move(_ id: UUID, privateSpace: Bool, unlocked: Bool) throws {
        guard privateSpace || unlocked else { throw CocoaError(.fileReadNoPermission) }
        try change(id, unlocked: unlocked) { $0.isPrivate = privateSpace }
    }
    func trash(_ id: UUID, unlocked: Bool) throws {
        let original = item(id, unlocked: unlocked)
        downloadTasks[id]?.cancel()
        let now = Date.now
        try change(id, unlocked: unlocked) { $0.deletedAt = now }
        if let original, !original.isPrivate {
            CollectionUndo.shared.offer(title: original.title.isEmpty ? original.book : original.title) { [weak self] in
                guard let self, self.records.contains(where: { $0.id == id && !$0.isPrivate && $0.deletedAt == now }) else { throw CocoaError(.fileNoSuchFile) }
                try self.restore(id, unlocked: true)
            }
        }
    }
    func restore(_ id: UUID, unlocked: Bool) throws {
        guard unlocked else { throw CocoaError(.fileReadNoPermission) }
        try change(id, unlocked: true) { $0.deletedAt = nil; $0.isPrivate = false }
    }
    func purge(_ ids: Set<UUID>, unlocked: Bool) throws {
        guard unlocked else { throw CocoaError(.fileReadNoPermission) }
        try commit(records.filter { !ids.contains($0.id) || $0.deletedAt == nil })
    }
    func cleanup(now: Date = .now) throws {
        try commit(records.filter { ($0.deletedAt?.addingTimeInterval(7 * 86400) ?? .distantFuture) > now })
    }
    private func change(_ id: UUID, unlocked: Bool, edit: (inout MangaChapter) -> Void) throws {
        var copy = records
        guard let i = copy.firstIndex(where: { $0.id == id }), !copy[i].isPrivate || unlocked else { throw CocoaError(.fileReadNoPermission) }
        edit(&copy[i]); try commit(copy)
    }
    private func commit(_ next: [MangaChapter]) throws {
        guard !loadFailed else { throw CocoaError(.fileReadCorruptFile) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for old in records where !next.contains(where: { $0.id == old.id }) {
            try removeOffline(old)
        }
        let livePages = Set(next.flatMap { chapter in chapter.images.map { offlineURL(image: $0, source: chapter.pageURL).lastPathComponent } })
        let offlineDirectory = root.appendingPathComponent("Offline")
        if let files = try? FileManager.default.contentsOfDirectory(at: offlineDirectory, includingPropertiesForKeys: nil) {
            for file in files where file.pathExtension == "jpg" && !livePages.contains(file.lastPathComponent) {
                try FileManager.default.removeItem(at: file)
            }
        }
        let live = Set(next.map { coverURL($0).lastPathComponent })
        let directory = root.appendingPathComponent("Covers")
        if let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            for file in files where !live.contains(file.lastPathComponent) { try FileManager.default.removeItem(at: file) }
        }
        try JSONEncoder().encode(next).write(to: root.appendingPathComponent("chapters.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        records = next
    }
}
