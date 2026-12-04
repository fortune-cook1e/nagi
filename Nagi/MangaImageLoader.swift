import Foundation
import ImageIO
import CryptoKit

// A shared worker keeps transfers and image decoding away from UI tasks.
actor MangaImageLoader {
    static let shared = MangaImageLoader()
    private let session: URLSession
    private let readingDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("NagiMangaReading")
    private var activeRequests = 0
    private var waiting: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

    init() {
        try? FileManager.default.removeItem(at: readingDirectory)
        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = 3
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 45
        config.httpShouldSetCookies = false
        session = URLSession(configuration: config)
    }

    func load(_ request: URLRequest, limit: Int, reading: Bool = false, cover: Bool = false) async throws -> CGImage {
        guard let url = request.url else { throw URLError(.badURL) }
        let context = url.absoluteString + (request.value(forHTTPHeaderField: "Referer") ?? "") + (request.value(forHTTPHeaderField: "Cookie") ?? "")
        let name = SHA256.hash(data: Data(context.utf8)).map { String(format: "%02x", $0) }.joined()
        let cached = readingDirectory.appendingPathComponent(name)
        if reading, FileManager.default.fileExists(atPath: cached.path) {
            do {
                let image = try decode(file: cached, limit: limit, reading: true, cover: cover)
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: cached.path)
                return image
            } catch is CancellationError { throw CancellationError() }
            catch { try? FileManager.default.removeItem(at: cached) }
        }
        try await acquireRequest()
        defer { releaseRequest() }
        try Task.checkCancellation()
        let (file, response) = try await session.download(for: request, delegate: MangaImageTransferLimit())
        defer { try? FileManager.default.removeItem(at: file) }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        let image = try decode(file: file, limit: limit, reading: reading, cover: cover)
        if reading {
            try? FileManager.default.createDirectory(at: readingDirectory, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: cached.path) {
                try? FileManager.default.copyItem(at: file, to: cached)
            }
            trimReadingFiles()
        }
        return image
    }

    func clearReadingFiles() {
        try? FileManager.default.removeItem(at: readingDirectory)
    }

    private func trimReadingFiles() {
        guard let files = try? FileManager.default.contentsOfDirectory(at: readingDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) else { return }
        let entries = files.compactMap { file -> (URL, Int, Date)? in
            guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else { return nil }
            return (file, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }.sorted { $0.2 < $1.2 }
        var total = entries.reduce(0) { $0 + $1.1 }
        for (file, bytes, _) in entries where total > 96 * 1024 * 1024 {
            do { try FileManager.default.removeItem(at: file); total -= bytes } catch { }
        }
    }

    func saveOffline(_ request: URLRequest, to destination: URL) async throws {
        try await acquireRequest()
        defer { releaseRequest() }
        try Task.checkCancellation()
        let (file, response) = try await session.download(for: request, delegate: MangaImageTransferLimit())
        defer { try? FileManager.default.removeItem(at: file) }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
        _ = try decode(file: file, limit: 32)
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let staging = destination.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: staging) }
        try FileManager.default.copyItem(at: file, to: staging)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: staging.path)
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: staging, to: destination)
    }

    private func acquireRequest() async throws {
        try Task.checkCancellation()
        if activeRequests < 3 {
            activeRequests += 1
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiting.append((id, continuation))
            }
        } onCancel: {
            Task { await self.cancelWaiting(id) }
        }
    }

    private func cancelWaiting(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    private func releaseRequest() {
        if waiting.isEmpty { activeRequests -= 1 }
        else { waiting.removeFirst().continuation.resume() }
    }

    func decode(file: URL, limit: Int, reading: Bool = false, cover: Bool = false) throws -> CGImage {
        try Task.checkCancellation()
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        guard let size = attributes[.size] as? NSNumber, size.intValue <= 25_000_000 else {
            throw URLError(.dataLengthExceedsMaximum)
        }
        guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw URLError(.cannotDecodeContentData)
        }
        var maximumDimension = limit
        if reading || cover {
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let rawWidth = properties[kCGImagePropertyPixelWidth] as? NSNumber,
                  let rawHeight = properties[kCGImagePropertyPixelHeight] as? NSNumber else {
                throw URLError(.cannotDecodeContentData)
            }
            let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
            let rotated = [5, 6, 7, 8].contains(orientation)
            let width = rotated ? rawHeight.doubleValue : rawWidth.doubleValue
            let height = rotated ? rawWidth.doubleValue : rawHeight.doubleValue
            guard width > 0, height > 0 else { throw URLError(.cannotDecodeContentData) }
            // Reading uses image width; a long strip must retain legible text.
            // Bound the decoded surface to roughly 64 MB of pixel storage.
            let scale = min(1, Double(limit) / width, sqrt(16_000_000 / (width * height)))
            maximumDimension = max(1, Int((max(width, height) * scale).rounded(.down)))
        }
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maximumDimension,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { throw URLError(.cannotDecodeContentData) }
        if cover {
            let width = min(CGFloat(image.width), CGFloat(image.height) * 0.75)
            let crop = CGRect(x: (CGFloat(image.width) - width) / 2, y: 0, width: width, height: width / 0.75).integral
            guard let cropped = image.cropping(to: crop) else { throw URLError(.cannotDecodeContentData) }
            return cropped
        }
        return image
    }
}

// URLSession reports download progress on its delegate queue, not once per byte on MainActor.
private final class MangaImageTransferLimit: NSObject, URLSessionDownloadDelegate {
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > 25_000_000 || totalBytesExpectedToWrite > 25_000_000 {
            downloadTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {}

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        // Never forward the original image host's Cookie header to a redirect target.
        var next = request
        next.setValue(nil, forHTTPHeaderField: "Cookie")
        completionHandler(next)
    }
}
