import Foundation
import CryptoKit
import Observation

struct VideoTimepoint: Codable, Identifiable, Equatable, Sendable {
    var id: UUID = UUID()
    let time: Double
    var createdAt: Date? = nil
    var hasThumbnail: Bool? = nil
}

enum VideoTimepointMarkers {
    static func groups(_ points: [VideoTimepoint], duration: Double, width: Double) -> [[VideoTimepoint]] {
        guard duration.isFinite, duration > 0, width.isFinite, width > 0 else { return [] }
        var result: [[VideoTimepoint]] = []
        for point in points.filter({ $0.time.isFinite && $0.time >= 0 && $0.time <= duration }).sorted(by: { $0.time < $1.time }) {
            if let last = result.last?.last, (point.time - last.time) / duration * width < 24 {
                result[result.count - 1].append(point)
            } else { result.append([point]) }
        }
        return result
    }

    static func previews(
        _ points: [VideoTimepoint],
        duration: Double,
        width: Double,
        thumbnailURL: (VideoTimepoint) -> URL?
    ) -> [VideoTimepointMarkerPreview] {
        var candidates: [PreviewCandidate] = []
        for group in groups(points, duration: duration, width: width) {
            let available = group.compactMap { point in
                thumbnailURL(point).map { VideoTimepointMarkerImage(point: point, url: $0) }
            }
            guard !available.isEmpty else { continue }
            let center = group.reduce(0) { $0 + $1.time } / Double(group.count)
            let centerX = VideoTimepointMarkerPreviewLayout.clampedCenter(
                fraction: center / duration,
                trackWidth: width
            )
            candidates.append(PreviewCandidate(points: group, thumbnails: available, center: center, centerX: centerX))
        }

        var clusters: [[PreviewCandidate]] = []
        for candidate in candidates {
            if let previous = clusters.last?.last,
               candidate.centerX - previous.centerX < VideoTimepointMarkerPreviewLayout.clusterDistance {
                clusters[clusters.count - 1].append(candidate)
            } else {
                clusters.append([candidate])
            }
        }

        return clusters.compactMap { cluster in
            let clusterPoints = cluster.flatMap(\.points)
            let available = cluster.flatMap(\.thumbnails)
            guard !available.isEmpty else { return nil }
            let center = clusterPoints.reduce(0) { $0 + $1.time } / Double(clusterPoints.count)
            guard let representative = available.min(by: {
                abs($0.point.time - center) < abs($1.point.time - center)
            }) else { return nil }
            let unrepresented = clusterPoints.filter { $0.id != representative.point.id }
            return VideoTimepointMarkerPreview(
                id: representative.point.id,
                fraction: center / duration,
                thumbnail: representative,
                unrepresentedPoints: unrepresented
            )
        }
    }

    private struct PreviewCandidate {
        let points: [VideoTimepoint]
        let thumbnails: [VideoTimepointMarkerImage]
        let center: Double
        let centerX: Double
    }
}

struct VideoTimepointMarkerImage: Identifiable {
    let point: VideoTimepoint
    let url: URL
    var id: UUID { point.id }
}

struct VideoTimepointMarkerPreview: Identifiable {
    let id: UUID
    let fraction: Double
    let thumbnail: VideoTimepointMarkerImage
    let unrepresentedPoints: [VideoTimepoint]
}

enum VideoTimepointMarkerPreviewLayout {
    static let thumbnailWidth = 56.0
    static let thumbnailHeight = 32.0
    static let spacing = 3.0
    static let clusterDistance = thumbnailWidth + spacing

    static func clampedCenter(fraction: Double, trackWidth: Double) -> Double {
        let halfWidth = thumbnailWidth / 2
        let minX = halfWidth - 4
        let maxX = max(minX, trackWidth + 4 - halfWidth)
        return min(max(fraction * trackWidth, minX), maxX)
    }
}

@MainActor
@Observable
final class VideoTimepointStore {
    private(set) var revision = 0
    private let root: URL
    @ObservationIgnored private var cache: [String: Result<[VideoTimepoint], Error>] = [:]
    init(root: URL = URL.applicationSupportDirectory.appendingPathComponent("PlaybackTimepoints")) { self.root = root }

    func points(key: String, allowed: Bool) -> [VideoTimepoint] {
        guard allowed else { return [] }
        _ = revision
        return (try? load(key)) ?? []
    }

    func add(key: String, time: Double, allowed: Bool) throws -> (point: VideoTimepoint, inserted: Bool) {
        guard allowed else { throw CocoaError(.fileReadNoPermission) }
        guard time.isFinite, time >= 0, time < Double(Int.max / 2) else { throw CocoaError(.fileReadCorruptFile) }
        var points = try load(key)
        if let existing = points.first(where: { $0.time.rounded(.down) == time.rounded(.down) }) { return (existing, false) }
        let point = VideoTimepoint(time: time, createdAt: .now)
        points.append(point)
        try persist(points.sorted { $0.time < $1.time }, key: key)
        return (point, true)
    }

    func thumbnailURL(point: VideoTimepoint, key: String, allowed: Bool) -> URL? {
        guard allowed, point.hasThumbnail == true else { return nil }
        return folder(key).appendingPathComponent(point.id.uuidString + ".jpg")
    }

    func existingThumbnailURL(point: VideoTimepoint, key: String, allowed: Bool) -> URL? {
        guard let url = thumbnailURL(point: point, key: key, allowed: allowed),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    func attachThumbnail(_ data: Data, pointID: UUID, key: String) throws {
        var points = try load(key)
        guard let index = points.firstIndex(where: { $0.id == pointID }), points[index].hasThumbnail != true else { return }
        let destination = folder(key).appendingPathComponent(pointID.uuidString + ".jpg")
        try write(data, to: destination)
        points[index].hasThumbnail = true
        do { try persist(points, key: key) }
        catch { try? FileManager.default.removeItem(at: destination); throw error }
    }

    func remove(pointID: UUID, key: String, allowed: Bool) throws {
        guard allowed else { throw CocoaError(.fileWriteNoPermission) }
        var points = try load(key)
        guard points.contains(where: { $0.id == pointID }) else { return }
        let image = folder(key).appendingPathComponent(pointID.uuidString + ".jpg")
        if FileManager.default.fileExists(atPath: image.path) { try FileManager.default.removeItem(at: image) }
        points.removeAll { $0.id == pointID }
        try persist(points, key: key)
    }

    func removeSources(_ keys: [String]) throws {
        var failure: Error?
        for key in Set(keys) {
            do {
                let directory = folder(key)
                if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
                cache[key] = .success([])
                revision += 1
            } catch { failure = error }
        }
        if let failure { throw failure }
    }

    private func folder(_ key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent(digest, isDirectory: true)
    }

    private func load(_ key: String) throws -> [VideoTimepoint] {
        if let saved = cache[key] { return try saved.get() }
        let file = folder(key).appendingPathComponent("points.json")
        guard FileManager.default.fileExists(atPath: file.path) else { cache[key] = .success([]); return [] }
        do {
            let points = try JSONDecoder().decode([VideoTimepoint].self, from: Data(contentsOf: file))
            guard Set(points.map(\.id)).count == points.count,
                  points.allSatisfy({ $0.time.isFinite && $0.time >= 0 && $0.time < Double(Int.max / 2) }) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let sorted = points.sorted { $0.time < $1.time }
            cache[key] = .success(sorted)
            return sorted
        } catch { cache[key] = .failure(error); throw error }
    }

    private func persist(_ points: [VideoTimepoint], key: String) throws {
        try FileManager.default.createDirectory(at: folder(key), withIntermediateDirectories: true)
        try write(JSONEncoder().encode(points), to: folder(key).appendingPathComponent("points.json"))
        cache[key] = .success(points)
        revision += 1
    }

    private func write(_ data: Data, to url: URL) throws {
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }
}
