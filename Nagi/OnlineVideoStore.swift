import Foundation
import Observation

struct OnlineVideo: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    var pageURL: URL
    var mediaURL: URL
    var cookieHost: String
    var title: String
    var duration: Double
    var position: Double
    let createdAt: Date
    var isPrivate = false
    var deletedAt: Date?
    let timepointKey: String
    var hasCover = false
    var qualities: [WebVideoQuality]?
    var resumePosition: Double { position < duration - 0.5 ? max(0, position) : 0 }
    var progress: Double { duration > 0 ? min(max(position / duration, 0), 1) : 0 }
    func remainingDays(now: Date = .now) -> Int {
        max(0, Int(ceil(((deletedAt ?? now).addingTimeInterval(7 * 86400).timeIntervalSince(now)) / 86400)))
    }
}

@MainActor
@Observable
final class OnlineVideoStore {
    private var records: [OnlineVideo] = []
    private var loadFailure: Error?
    @ObservationIgnored private var repairingCovers: Set<UUID> = []
    private let root: URL
    var loadError: String? { loadFailure == nil ? nil : "无法读取在线收藏，原记录已保留。" }

    init(root: URL = .applicationSupportDirectory.appendingPathComponent("OnlineVideos")) {
        self.root = root
        let file = root.appendingPathComponent("videos.json")
        if FileManager.default.fileExists(atPath: file.path) {
            do {
                let saved = try JSONDecoder().decode([OnlineVideo].self, from: Data(contentsOf: file))
                guard Set(saved.map(\.id)).count == saved.count,
                      saved.allSatisfy({ Self.valid(page: $0.pageURL, media: $0.mediaURL, duration: $0.duration) && $0.position.isFinite && $0.position >= 0 }) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                records = saved
            } catch { loadFailure = error }
        }
    }

    func items(privateSpace: Bool, unlocked: Bool) -> [OnlineVideo] {
        guard !privateSpace || unlocked else { return [] }
        return records.filter { $0.deletedAt == nil && $0.isPrivate == privateSpace }.sorted { $0.createdAt > $1.createdAt }
    }
    func item(_ id: UUID, unlocked: Bool) -> OnlineVideo? {
        records.first { $0.id == id && $0.deletedAt == nil && (!$0.isPrivate || unlocked) }
    }
    func matching(page: URL, media: URL, unlocked: Bool) -> OnlineVideo? {
        records.first { $0.pageURL == page && $0.mediaURL == media && $0.deletedAt == nil && (!$0.isPrivate || unlocked) }
    }
    func isProtectedSource(page: URL?, media: URL) -> Bool {
        records.contains { $0.pageURL == page && $0.mediaURL == media && ($0.isPrivate || $0.deletedAt != nil) }
    }
    func trashItems(unlocked: Bool) -> [OnlineVideo] {
        guard unlocked else { return [] }
        return records.filter { $0.deletedAt != nil }.sorted { $0.deletedAt! > $1.deletedAt! }
    }

    func add(pageURL: URL, mediaURL: URL, cookieHost: String, title: String, duration: Double,
             position: Double, timepointKey: String, qualities: [WebVideoQuality] = []) throws -> (video: OnlineVideo, inserted: Bool) {
        guard Self.valid(page: pageURL, media: mediaURL, duration: duration), position.isFinite else { throw CocoaError(.fileReadUnsupportedScheme) }
        let options = WebVideoQuality.available(qualities, current: mediaURL)
        if let duplicate = records.first(where: { $0.pageURL == pageURL && $0.mediaURL == mediaURL }) {
            // Refresh only the quality metadata of an ordinary active bookmark.
            // Adding a public URL must never restore or mutate a hidden record.
            if !duplicate.isPrivate, duplicate.deletedAt == nil, options.count > 1, options != duplicate.qualities {
                try change(duplicate.id, unlocked: false) { $0.qualities = options }
                return (records.first { $0.id == duplicate.id }!, false)
            }
            return (duplicate, false)
        }
        var video = OnlineVideo(id: UUID(), pageURL: pageURL, mediaURL: mediaURL, cookieHost: cookieHost,
            title: title.isEmpty ? (pageURL.host ?? "") : title, duration: duration,
            position: max(0, position), createdAt: .now, timepointKey: timepointKey)
        video.qualities = options.count > 1 ? options : nil
        try commit(records + [video])
        return (video, true)
    }
    func update(_ id: UUID, pageURL: URL, mediaURL: URL, cookieHost: String, title: String,
                duration: Double, unlocked: Bool, qualities: [WebVideoQuality] = []) throws {
        guard Self.valid(page: pageURL, media: mediaURL, duration: duration) else { throw CocoaError(.fileReadUnsupportedScheme) }
        if records.contains(where: { $0.id != id && $0.pageURL == pageURL && $0.mediaURL == mediaURL }) { throw CocoaError(.fileWriteFileExists) }
        try change(id, unlocked: unlocked) {
            guard $0.deletedAt == nil else { throw CocoaError(.fileNoSuchFile) }
            $0.pageURL = pageURL; $0.mediaURL = mediaURL; $0.cookieHost = cookieHost
            $0.title = title; $0.duration = duration
            let options = WebVideoQuality.available(qualities, current: mediaURL)
            $0.qualities = options.count > 1 ? options : nil
        }
    }
    func saveProgress(_ id: UUID, position: Double, duration: Double, unlocked: Bool) throws {
        guard duration.isFinite, duration > 0, position.isFinite else { return }
        try change(id, unlocked: unlocked) {
            guard $0.deletedAt == nil else { return }
            $0.position = max(0, position); $0.duration = duration
        }
    }
    func move(_ id: UUID, unlocked: Bool) throws {
        try change(id, unlocked: unlocked) {
            guard $0.deletedAt == nil else { throw CocoaError(.fileNoSuchFile) }
            $0.isPrivate.toggle()
        }
    }
    func trash(_ id: UUID, unlocked: Bool, now: Date = .now) throws {
        let original = item(id, unlocked: unlocked)
        try change(id, unlocked: unlocked) { if $0.deletedAt == nil { $0.deletedAt = now } }
        if let original, !original.isPrivate {
            CollectionUndo.shared.offer(title: original.title) { [weak self] in
                guard let self, self.records.contains(where: { $0.id == id && !$0.isPrivate && $0.deletedAt == now }) else { throw CocoaError(.fileNoSuchFile) }
                try self.restore(id, unlocked: true)
            }
        }
    }
    func restore(_ id: UUID, unlocked: Bool) throws {
        guard unlocked else { throw CocoaError(.fileReadNoPermission) }
        try change(id, unlocked: true) { $0.deletedAt = nil; $0.isPrivate = false }
    }
    func purge(_ ids: [UUID], unlocked: Bool) throws -> [OnlineVideo] {
        guard unlocked else { throw CocoaError(.fileWriteNoPermission) }
        let removed = records.filter { ids.contains($0.id) && $0.deletedAt != nil }
        try remove(removed)
        return removed
    }
    func cleanupExpired(now: Date = .now) throws -> [OnlineVideo] {
        let expired = records.filter { $0.deletedAt.map { $0.addingTimeInterval(7 * 86400) <= now } ?? false }
        if !expired.isEmpty { try remove(expired) }
        return expired
    }
    func coverBytes(trashed: Bool) -> Int64 {
        records.filter { ($0.deletedAt != nil) == trashed }.reduce(0) { total, video in
            let bytes = (try? coverURL(video.id).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return total + Int64(bytes)
        }
    }

    func coverURL(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString + ".jpg") }
    func availableCoverURL(_ video: OnlineVideo) -> URL? {
        let url = coverURL(video.id)
        return video.hasCover && FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
    func repairCover(id: UUID, canAccess: @MainActor () -> Bool,
                     load: @MainActor (URL) async -> Data? = OnlineVideoCover.download) async {
        guard canAccess(), let video = item(id, unlocked: true), availableCoverURL(video) == nil,
              repairingCovers.insert(id).inserted else { return }
        defer { repairingCovers.remove(id) }
        guard let data = await load(video.pageURL), !Task.isCancelled, canAccess(),
              let current = item(id, unlocked: true), current.pageURL == video.pageURL,
              current.mediaURL == video.mediaURL, current.isPrivate == video.isPrivate else { return }
        try? attachCover(data, id: id, unlocked: true)
    }
    func attachCover(_ data: Data, id: UUID, unlocked: Bool) throws {
        guard let video = item(id, unlocked: unlocked), availableCoverURL(video) == nil else { return }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try data.write(to: coverURL(id), options: [.atomic, .completeFileProtection])
        do { try change(id, unlocked: unlocked) { $0.hasCover = true } }
        catch { try? FileManager.default.removeItem(at: coverURL(id)); throw error }
    }
    private func remove(_ removed: [OnlineVideo]) throws {
        // Delete image bytes before committing removal so failed cleanup remains retryable.
        for video in removed where FileManager.default.fileExists(atPath: coverURL(video.id).path) {
            try FileManager.default.removeItem(at: coverURL(video.id))
        }
        let ids = Set(removed.map(\.id))
        try commit(records.filter { !ids.contains($0.id) })
    }
    private func change(_ id: UUID, unlocked: Bool, _ edit: (inout OnlineVideo) throws -> Void) throws {
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw CocoaError(.fileNoSuchFile) }
        guard !records[index].isPrivate || unlocked else { throw CocoaError(.fileReadNoPermission) }
        var next = records
        try edit(&next[index])
        try commit(next)
    }
    private func commit(_ next: [OnlineVideo]) throws {
        if let loadFailure { throw loadFailure }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: root.appendingPathComponent("videos.json"), options: [.atomic, .completeFileProtection])
        records = next
    }
    private static func valid(page: URL, media: URL, duration: Double) -> Bool {
        BrowserAddress.isBrowsableURL(page) && BrowserAddress.isBrowsableURL(media) && duration.isFinite && duration > 0
    }
}
