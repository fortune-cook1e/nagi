import Foundation

struct VideoFile: Identifiable, Equatable, Sendable {
    let url: URL
    let size: Int64
    let modifiedAt: Date
    var isPrivate = false
    var timepointID: String? = nil
    var timepointKey: String {
        "local|\(timepointID ?? url.standardizedFileURL.path)|\(size)|\(modifiedAt.timeIntervalSinceReferenceDate.bitPattern)"
    }
    var historyKey: String { (isPrivate ? "private/" : "public/") + url.lastPathComponent }
    var id: URL { url }
    var title: String { url.deletingPathExtension().lastPathComponent }
}

struct VideoStorageSummary: Equatable, Sendable {
    let count: Int
    let totalBytes: Int64
    var trashCount: Int = 0
    var trashBytes: Int64 = 0
    var systemTrashBytes: Int64 = 0
}

struct TrashedVideo: Identifiable, Equatable, Sendable {
    let id: UUID
    let video: VideoFile
    let originalName: String
    let deletedAt: Date
    var title: String { URL(fileURLWithPath: originalName).deletingPathExtension().lastPathComponent }
    var expiresAt: Date { deletedAt.addingTimeInterval(7 * 86400) }
    func remainingDays(at now: Date = .now) -> Int { Int(ceil(min(max(expiresAt.timeIntervalSince(now), 0), 7 * 86400) / 86400)) }
}

struct TrashCleanupResult: Sendable {
    var removedIDs: [UUID] = []
    var removedTimepointKeys: [String] = []
    var failedCount = 0
}

actor VideoFileStore {
    enum ImportError: Error, Equatable {
        case unsupportedFile
        case locked
    }

    private struct TrashRecord: Codable {
        let id: UUID
        let originalName: String
        let deletedAt: Date
    }
    private var privateAccess = false
    private var trashAccess = false
    private var trashAccessGeneration = 0
    private let removeTrashFile: @Sendable (URL) throws -> Void
    let trashDirectory: URL
    let privateDirectory: URL
    let directory: URL

    init(directory: URL, privateDirectory: URL? = nil, trashDirectory: URL? = nil,
         removeTrashFile: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }) {
        self.directory = directory.standardizedFileURL
        self.privateDirectory = (privateDirectory ?? URL.applicationSupportDirectory.appendingPathComponent("PrivateVideos")).standardizedFileURL
        self.trashDirectory = (trashDirectory ?? self.privateDirectory.deletingLastPathComponent().appendingPathComponent("TrashVideos")).standardizedFileURL
        self.removeTrashFile = removeTrashFile
    }

    func storageSummary() throws -> VideoStorageSummary {
        var count = 0
        var bytes: Int64 = 0
        for (folder, isPrivate) in [(directory, false), (privateDirectory, true)] {
            guard FileManager.default.fileExists(atPath: folder.path) else { continue }
            let files = try Self.readVideos(in: folder, privateSpace: isPrivate)
            count += files.count
            bytes += files.reduce(Int64(0)) { $0 + $1.size }
        }
        // Only aggregate values leave the store; this does not grant access to private files.
        let trash = try readTrash()
        return VideoStorageSummary(count: count, totalBytes: bytes, trashCount: trash.count,
                                   trashBytes: trash.reduce(0) { $0 + $1.video.size },
                                   systemTrashBytes: try Self.byteCount(in: directory.appendingPathComponent(".Trash")))
    }

    func setPrivateAccess(_ allowed: Bool) { privateAccess = allowed }

    func move(_ video: VideoFile, toPrivate: Bool) throws -> VideoFile {
        try validateManagedFile(video)
        guard video.isPrivate != toPrivate else { return video }
        let targetDirectory = toPrivate ? privateDirectory : directory
        try FileManager.default.createDirectory(at: targetDirectory, withIntermediateDirectories: true)
        let target = Self.uniqueDestination(for: video.url.lastPathComponent, in: targetDirectory)
        try FileManager.default.moveItem(at: video.url, to: target)
        #if os(iOS)
        if toPrivate {
            do {
                try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: target.path)
            } catch {
                try? FileManager.default.moveItem(at: target, to: video.url)
                throw error
            }
        }
        #endif
        var moved = try Self.videoFile(at: target)
        moved.isPrivate = toPrivate
        return moved
    }

    @discardableResult
    func delete(_ video: VideoFile, now: Date = .now) throws -> TrashedVideo {
        try validateManagedFile(video)
        try FileManager.default.createDirectory(at: trashDirectory, withIntermediateDirectories: true)
        try validateTrashRoot()
        let record = TrashRecord(id: UUID(), originalName: video.url.lastPathComponent, deletedAt: now)
        let folder = trashDirectory.appendingPathComponent(record.id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let target = folder.appendingPathComponent(record.id.uuidString + ".mp4")
        do {
            #if os(iOS)
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: folder.path)
            #endif
            // Commit metadata before moving the only copy. A crash before the move leaves an empty entry.
            try JSONEncoder().encode(record).write(to: folder.appendingPathComponent("record.json"), options: .atomic)
            try FileManager.default.moveItem(at: video.url, to: target)
            #if os(iOS)
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: target.path)
            #endif
        } catch {
            if FileManager.default.fileExists(atPath: target.path) {
                // If rollback itself fails, retain the recorded file for recovery; never remove its directory.
                try? FileManager.default.moveItem(at: target, to: video.url)
            }
            if !FileManager.default.fileExists(atPath: target.path) { try? FileManager.default.removeItem(at: folder) }
            throw error
        }
        return TrashedVideo(id: record.id, video: try Self.videoFile(at: target),
                            originalName: record.originalName, deletedAt: record.deletedAt)
    }

    func setTrashAccess(_ allowed: Bool, generation: Int? = nil) {
        if let generation {
            guard generation >= trashAccessGeneration else { return }
            trashAccessGeneration = generation
        }
        trashAccess = allowed
    }

    func scanTrash() throws -> [TrashedVideo] {
        guard trashAccess else { throw ImportError.locked }
        return try readTrash()
    }

    func restore(_ item: TrashedVideo) throws -> VideoFile {
        guard trashAccess else { throw ImportError.locked }
        let stored = try managedTrashItem(id: item.id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = Self.uniqueDestination(for: stored.originalName, in: directory)
        try FileManager.default.moveItem(at: stored.video.url, to: target)
        removeEmptyTrashEntry(stored)
        return try Self.videoFile(at: target)
    }

    func permanentlyDelete(_ item: TrashedVideo) throws {
        guard trashAccess else { throw ImportError.locked }
        try purge(try managedTrashItem(id: item.id))
    }

    func emptyTrash() throws -> TrashCleanupResult {
        guard trashAccess else { throw ImportError.locked }
        return purge(try readTrash())
    }

    // Expiry is maintenance, not a grant to inspect protected metadata.
    func cleanupExpiredTrash(now: Date = .now) throws -> TrashCleanupResult {
        purge(try readTrash().filter { $0.expiresAt <= now })
    }

    private func purge(_ items: [TrashedVideo]) -> TrashCleanupResult {
        var result = TrashCleanupResult()
        for item in items {
            do {
                try purge(item)
                result.removedIDs.append(item.id)
                result.removedTimepointKeys.append(item.video.timepointKey)
            }
            catch { result.failedCount += 1 }
        }
        return result
    }

    private func purge(_ item: TrashedVideo) throws {
        try removeTrashFile(item.video.url)
        guard !FileManager.default.fileExists(atPath: item.video.url.path) else { throw CocoaError(.fileWriteUnknown) }
        removeEmptyTrashEntry(item)
    }

    private func removeEmptyTrashEntry(_ item: TrashedVideo) {
        let folder = item.video.url.deletingLastPathComponent()
        // Only our own metadata is discarded. Unexpected files are left untouched.
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("record.json"))
        if (try? FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty) == true {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private func managedTrashItem(id: UUID) throws -> TrashedVideo {
        guard let item = try readTrash().first(where: { $0.id == id }) else { throw CocoaError(.fileNoSuchFile) }
        return item
    }

    private func validateTrashRoot() throws {
        let values = try trashDirectory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw ImportError.unsupportedFile }
    }

    private func readTrash() throws -> [TrashedVideo] {
        guard FileManager.default.fileExists(atPath: trashDirectory.path) else { return [] }
        try validateTrashRoot()
        let folders = try FileManager.default.contentsOfDirectory(at: trashDirectory,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        var items: [TrashedVideo] = []
        for folder in folders {
            guard UUID(uuidString: folder.lastPathComponent) != nil else { continue }
            let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { throw ImportError.unsupportedFile }
            let recordURL = folder.appendingPathComponent("record.json")
            let recordValues = try recordURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard recordValues.isRegularFile == true, recordValues.isSymbolicLink != true else { throw ImportError.unsupportedFile }
            let record = try JSONDecoder().decode(TrashRecord.self, from: Data(contentsOf: recordURL))
            guard record.id.uuidString == folder.lastPathComponent,
                  record.originalName == URL(fileURLWithPath: record.originalName).lastPathComponent,
                  !record.originalName.contains("/"), !record.originalName.hasPrefix("."),
                  URL(fileURLWithPath: record.originalName).pathExtension.lowercased() == "mp4",
                  record.deletedAt.timeIntervalSince1970.isFinite else { throw ImportError.unsupportedFile }
            let media = folder.appendingPathComponent(record.id.uuidString + ".mp4")
            guard FileManager.default.fileExists(atPath: media.path) else { continue }
            items.append(TrashedVideo(id: record.id, video: try Self.videoFile(at: media),
                                      originalName: record.originalName, deletedAt: record.deletedAt))
        }
        return items.sorted { $0.deletedAt > $1.deletedAt }
    }

    private static func byteCount(in folder: URL) throws -> Int64 {
        guard FileManager.default.fileExists(atPath: folder.path) else { return 0 }
        let root = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard root.isDirectory == true, root.isSymbolicLink != true else { return 0 }
        var bytes: Int64 = 0
        var enumerationError: Error?
        guard let enumerator = FileManager.default.enumerator(at: folder,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey], errorHandler: { _, error in
                enumerationError = error
                return false
            }) else { throw CocoaError(.fileReadUnknown) }
        for case let file as URL in enumerator {
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            if values.isSymbolicLink == true { enumerator.skipDescendants(); continue }
            if values.isRegularFile == true { bytes += Int64(values.fileSize ?? 0) }
        }
        if let enumerationError { throw enumerationError }
        return bytes
    }

    private func validateManagedFile(_ video: VideoFile) throws {
        if video.isPrivate && !privateAccess { throw ImportError.locked }
        let expected = video.isPrivate ? privateDirectory : directory
        guard Self.isSameDirectory(video.url.deletingLastPathComponent(), expected) else {
            throw ImportError.unsupportedFile
        }
        _ = try Self.videoFile(at: video.url)
    }

    private static func isSameDirectory(_ first: URL, _ second: URL) -> Bool {
        // URL equality includes the directory hint/trailing slash; compare canonical paths instead.
        first.resolvingSymlinksInPath().standardizedFileURL.path
            == second.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private static func uniqueDestination(for name: String, in directory: URL) -> URL {
        let original = URL(fileURLWithPath: name)
        let stem = original.deletingPathExtension().lastPathComponent
        let ext = original.pathExtension
        var target = directory.appendingPathComponent(name)
        var number = 1
        while FileManager.default.fileExists(atPath: target.path) {
            target = directory.appendingPathComponent("\(stem) (\(number)).\(ext)")
            number += 1
        }
        return target
    }

    func scan(privateSpace: Bool = false) throws -> [VideoFile] {
        if privateSpace && !privateAccess { throw ImportError.locked }
        let directory = privateSpace ? privateDirectory : directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return try Self.readVideos(in: directory, privateSpace: privateSpace).sorted {
            if $0.modifiedAt != $1.modifiedAt { return $0.modifiedAt > $1.modifiedAt }
            return $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
        }
    }

    private static func readVideos(in directory: URL, privateSpace: Bool) throws -> [VideoFile] {
        let urls = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )
        return urls.compactMap { url in
            guard var video = try? videoFile(at: url) else { return nil }
            video.isPrivate = privateSpace
            return video
        }
    }

    func importDownloadedVideo(from source: URL, filename: String) throws -> VideoFile {
        guard filename == (filename as NSString).lastPathComponent,
              !filename.hasPrefix("."), !filename.contains("\\"),
              (filename as NSString).pathExtension.lowercased() == "mp4" else {
            throw ImportError.unsupportedFile
        }
        _ = try Self.videoFile(at: source)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = Self.uniqueDestination(for: filename, in: directory)
        // This is an app-owned completed download, not an external Files import.
        // Publish with one move so large downloads do not leave a second copy.
        try FileManager.default.moveItem(at: source, to: destination)
        return try Self.videoFile(at: destination)
    }

    func importVideo(from source: URL) throws -> VideoFile {
        guard source.isFileURL, source.pathExtension.lowercased() == "mp4" else {
            throw ImportError.unsupportedFile
        }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        // Coordinate reads so Files providers can safely supply the selected file.
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var result: Result<VideoFile, Error>?
        let destinationDirectory = directory
        coordinator.coordinate(readingItemAt: source, options: .withoutChanges, error: &coordinationError) { url in
            result = Result { try Self.copyVideo(from: url, into: destinationDirectory) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }

    private static func videoFile(at url: URL) throws -> VideoFile {
        guard url.isFileURL,
              url.pathExtension.lowercased() == "mp4",
              !url.lastPathComponent.hasPrefix(".") else {
            throw ImportError.unsupportedFile
        }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw ImportError.unsupportedFile
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let identity: String?
        if let device = attributes[.systemNumber] as? NSNumber,
           let inode = attributes[.systemFileNumber] as? NSNumber,
           let created = attributes[.creationDate] as? Date {
            identity = "\(device.stringValue):\(inode.stringValue):\(created.timeIntervalSinceReferenceDate.bitPattern)"
        } else { identity = nil }
        return VideoFile(
            url: url.standardizedFileURL,
            size: Int64(values.fileSize ?? 0),
            modifiedAt: values.contentModificationDate ?? .distantPast,
            timepointID: identity
        )
    }

    private static func copyVideo(from source: URL, into directory: URL) throws -> VideoFile {
        let original = try videoFile(at: source)
        if isSameDirectory(source.deletingLastPathComponent(), directory) {
            return original
        }

        let fileManager = FileManager.default
        let stem = source.deletingPathExtension().lastPathComponent
        let ext = source.pathExtension
        var destination = directory.appendingPathComponent(source.lastPathComponent)
        var number = 1
        while fileManager.fileExists(atPath: destination.path) {
            destination = directory.appendingPathComponent("\(stem) (\(number)).\(ext)")
            number += 1
        }

        // Publish only after copying succeeds. A failed copy never exposes a partial video.
        let staging = directory.appendingPathComponent(".nagi-import-\(UUID().uuidString)")
        defer { try? fileManager.removeItem(at: staging) }
        try fileManager.copyItem(at: source, to: staging)
        try fileManager.moveItem(at: staging, to: destination)
        return try videoFile(at: destination)
    }
}
