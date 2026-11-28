import AVFoundation
import SwiftUI
import UIKit

@MainActor
final class TimepointThumbnailCapture {
    private struct Request {
        let point: VideoTimepoint
        let key: String
        let allowed: @MainActor () -> Bool
    }
    private let generator: AVAssetImageGenerator
    private let store: VideoTimepointStore
    private var queue: [Request] = []
    private var worker: Task<Void, Never>?
    private var generation = 0

    init(asset: AVURLAsset, store: VideoTimepointStore) {
        generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 160, height: 160)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.2, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.2, preferredTimescale: 600)
        self.store = store
    }

    func enqueue(point: VideoTimepoint, key: String, allowed: @escaping @MainActor () -> Bool) {
        queue.append(Request(point: point, key: key, allowed: allowed))
        guard worker == nil else { return }
        let revision = generation
        worker = Task { [weak self] in
            guard let self else { return }
            await drain(revision: revision)
        }
    }

    func clear() {
        generation += 1
        queue.removeAll()
        worker?.cancel()
        worker = nil
        generator.cancelAllCGImageGeneration()
    }

    private func drain(revision: Int) async {
        while !queue.isEmpty, revision == generation, !Task.isCancelled {
            let request = queue.removeFirst()
            guard request.allowed() else { continue }
            let timeout = Task { @MainActor [generator] in
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                generator.cancelAllCGImageGeneration()
            }
            do {
                let image: CGImage = try await withCheckedThrowingContinuation { continuation in
                    generator.generateCGImageAsynchronously(for: CMTime(seconds: request.point.time, preferredTimescale: 600)) { image, _, error in
                        if let image { continuation.resume(returning: image) }
                        else { continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
                    }
                }
                timeout.cancel()
                guard revision == generation, !Task.isCancelled, request.allowed() else { continue }
                if let jpeg = UIImage(cgImage: image).jpegData(compressionQuality: 0.55) {
                    try? store.attachThumbnail(jpeg, pointID: request.point.id, key: request.key)
                }
            } catch { timeout.cancel() }
        }
        if revision == generation { worker = nil }
    }
}

struct TimepointThumbnail: View {
    let url: URL?
    var width: CGFloat = 88
    var height: CGFloat = 52
    @State private var image: UIImage?
    var body: some View {
        ZStack {
            Color.black.opacity(0.35)
            if let image { Image(uiImage: image).resizable().scaledToFit() }
            else { Image(systemName: "photo").foregroundStyle(NagiStyle.secondary) }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .accessibilityHidden(true)
        .task(id: url) {
            image = nil
            guard let url else { return }
            let data = await Task.detached(priority: .utility) { try? Data(contentsOf: url) }.value
            guard !Task.isCancelled else { return }
            image = data.flatMap { UIImage(data: $0) }
        }
        .onDisappear { image = nil }
    }
}
