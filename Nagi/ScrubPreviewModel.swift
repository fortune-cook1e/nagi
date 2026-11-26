import AVFoundation
import Observation

@MainActor
@Observable
final class ScrubPreviewModel {
    private(set) var image: CGImage?
    private(set) var targetTime: Double = 0
    private(set) var frameTime: Double = 0
    private(set) var isVisible = false
    private(set) var isLoading = false
    private let loadFrame: @MainActor (Double) async throws -> CGImage
    private let cancelFrames: @MainActor () -> Void
    private let interval: Duration
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var requestedTime: Double = 0

    convenience init(videoURL: URL) { self.init(asset: AVURLAsset(url: videoURL)) }

    convenience init(asset: AVURLAsset) {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 320, height: 180)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.1, preferredTimescale: 600)
        self.init(loadFrame: { time in
            try await withCheckedThrowingContinuation { continuation in
                generator.generateCGImageAsynchronously(for: CMTime(seconds: time, preferredTimescale: 600)) { image, _, error in
                    if let image { continuation.resume(returning: image) }
                    else { continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
                }
            }
        }, cancelFrames: { generator.cancelAllCGImageGeneration() })
    }

    init(loadFrame: @escaping @MainActor (Double) async throws -> CGImage,
         interval: Duration = .milliseconds(70), cancelFrames: @escaping @MainActor () -> Void = {}) {
        self.loadFrame = loadFrame
        self.interval = interval
        self.cancelFrames = cancelFrames
    }

    func request(at time: Double, duration: Double) {
        guard time.isFinite, duration.isFinite, duration > 0 else { clear(); return }
        targetTime = min(max(time, 0), duration)
        // Coalesce nearby touch events, and avoid asking the decoder for a frame past EOF.
        requestedTime = min((targetTime * 5).rounded(.down) / 5, max(0, duration - 0.01))
        isVisible = true
        guard worker == nil, image == nil || requestedTime != frameTime else { return }
        isLoading = true
        let revision = generation
        worker = Task { [weak self] in
            await self?.generateFrames(revision: revision)
        }
    }

    func clear() {
        generation += 1
        worker?.cancel()
        worker = nil
        cancelFrames()
        image = nil
        isVisible = false
        isLoading = false
        targetTime = 0
        frameTime = 0
    }

    private func generateFrames(revision: Int) async {
        while generation == revision, !Task.isCancelled, isVisible {
            do { try await Task.sleep(for: interval) } catch { return }
            guard generation == revision, !Task.isCancelled else { return }
            let time = requestedTime
            do {
                let frame = try await loadFrame(time)
                guard generation == revision, !Task.isCancelled, isVisible else { return }
                // Keep the timestamp paired with the decoded image while the next target loads.
                image = frame
                frameTime = time
            } catch {
                guard generation == revision, !Task.isCancelled, isVisible else { return }
                image = nil
            }
            if requestedTime == time {
                isLoading = false
                worker = nil
                return
            }
        }
    }
}
