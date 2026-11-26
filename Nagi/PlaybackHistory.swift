import Foundation
import Observation

@MainActor
@Observable
final class PlaybackHistory {
    private struct Record: Codable { let position: Double; let duration: Double }
    private let defaults: UserDefaults
    private var records: [String: Record]
    private let key = "playback.history.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        records = defaults.data(forKey: "playback.history.v1")
            .flatMap { try? JSONDecoder().decode([String: Record].self, from: $0) } ?? [:]
    }

    func position(for video: VideoFile) -> Double {
        guard let record = records[video.historyKey], record.position < record.duration - 0.5 else { return 0 }
        return record.position
    }

    func fraction(for video: VideoFile) -> Double? {
        guard let record = records[video.historyKey], record.duration > 0 else { return nil }
        return min(1, record.position / record.duration)
    }

    func save(_ video: VideoFile, position: Double, duration: Double) {
        guard position.isFinite, duration.isFinite, duration > 0 else { return }
        records[video.historyKey] = Record(position: min(max(position, 0), duration), duration: duration)
        persist()
    }

    func transfer(from old: VideoFile, to new: VideoFile) {
        if let record = records.removeValue(forKey: old.historyKey) { records[new.historyKey] = record }
        persist()
    }

    func remove(_ video: VideoFile) {
        records.removeValue(forKey: video.historyKey)
        persist()
    }

    func removeTrashRecords(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        for id in ids { records.removeValue(forKey: "public/" + id.uuidString + ".mp4") }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(records) { defaults.set(data, forKey: key) }
    }
}
