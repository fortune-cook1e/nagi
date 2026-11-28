import AVFoundation
import WebKit
import UIKit

enum LibraryVideoItem: Identifiable {
    case local(VideoFile), online(OnlineVideo)
    var id: String {
        switch self { case .local(let video): "local|" + video.id.absoluteString
        case .online(let video): "online|" + video.id.uuidString }
    }
}

extension LibraryModel {
    var displayedOnlineVideos: [OnlineVideo] { online.items(privateSpace: showingPrivate, unlocked: vault.isUnlocked) }
    func onlineOperation(_ action: () throws -> Void) {
        do { try action() } catch { errorMessage = "操作未完成，在线收藏已保留，请重试。" }
    }
    func moveOnline(_ id: UUID) {
        guard vault.enabled else { return }
        onlineOperation { try online.move(id, unlocked: vault.isUnlocked) }
    }
    func trashOnline(_ id: UUID) {
        onlineOperation { try online.trash(id, unlocked: vault.isUnlocked); notice = "已移入回收站" }
    }
    func restoreOnline(_ id: UUID) {
        guard trashUnlocked, vault.isUnlocked else { return }
        onlineOperation {
            try online.restore(id, unlocked: true)
            showingPrivate = false; showingOnline = true; notice = "已恢复到在线收藏"
        }
    }
    func purgeOnline(_ ids: [UUID]) {
        guard trashUnlocked, vault.isUnlocked else { return }
        onlineOperation { cleanupTimepoints(try online.purge(ids, unlocked: true).map(\.timepointKey)) }
    }
    func cancelOnlinePreparation() {
        onlineTask?.cancel(); onlineTask = nil; onlineRequestID = nil; loadingOnlineID = nil
    }
    func playOnline(_ id: UUID) {
        cancelOnlinePreparation()
        guard online.item(id, unlocked: vault.isUnlocked) != nil else { return }
        let requestID = UUID()
        onlineRequestID = requestID
        loadingOnlineID = id
        onlineTask = Task { [weak self] in
            guard let self else { return }
            defer { if onlineRequestID == requestID { loadingOnlineID = nil; onlineTask = nil; onlineRequestID = nil } }
            do {
                let source = try await prepareOnlineSource(id)
                try Task.checkCancellation()
                guard onlineRequestID == requestID else { return }
                onlineSession = WebPlaybackSession(id: UUID(), source: source)
            } catch is CancellationError { }
            catch { if !Task.isCancelled { failedOnlineID = id } }
        }
    }
    func prepareOnlineSource(_ id: UUID) async throws -> PlaybackSource {
        guard let video = online.item(id, unlocked: vault.isUnlocked) else { throw CocoaError(.fileReadNoPermission) }
        let generation = vault.generation
        let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
        try Task.checkCancellation()
        let allowedCookies = WebVideoCandidate.applicableCookies(cookies, mediaURL: video.mediaURL, pageHost: video.cookieHost)
        let asset = AVURLAsset(url: video.mediaURL, options: [AVURLAssetHTTPCookiesKey: allowedCookies])
        let timeout = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(12)); asset.cancelLoading() } catch { }
        }
        defer { timeout.cancel() }
        let (playable, duration, protected) = try await withTaskCancellationHandler {
            try await asset.load(.isPlayable, .duration, .hasProtectedContent)
        } onCancel: { asset.cancelLoading() }
        try Task.checkCancellation()
        guard playable, !protected, duration.seconds.isFinite, duration.seconds > 0,
              let current = online.item(id, unlocked: vault.isUnlocked),
              current.mediaURL == video.mediaURL, current.pageURL == video.pageURL, current.isPrivate == video.isPrivate,
              !video.isPrivate || (vault.isUnlocked && vault.generation == generation) else { throw CocoaError(.fileReadUnknown) }
        let start = video.position < duration.seconds - 0.5 ? video.position : 0
        return PlaybackSource(webURL: video.mediaURL, title: video.title, asset: asset, startPosition: start,
            pageURL: video.pageURL, cookieHost: video.cookieHost, savedVideoID: video.id,
            savedTimepointKey: video.timepointKey, isPrivate: video.isPrivate, qualities: video.qualities ?? [])
    }
    func playbackItems(for source: PlaybackSource) -> [LibraryVideoItem] {
        if source.isPrivate {
            guard vault.enabled && vault.isUnlocked else { return [] }
            return privateVideos.map(LibraryVideoItem.local) + online.items(privateSpace: true, unlocked: true).map(LibraryVideoItem.online)
        }
        if source.savedVideoID != nil { return online.items(privateSpace: false, unlocked: false).map(LibraryVideoItem.online) }
        return source.localVideo == nil ? [] : videos.map(LibraryVideoItem.local)
    }
    func captureOnlineCover(id: UUID, asset: AVURLAsset, time: Double) async {
        guard let video = online.item(id, unlocked: vault.isUnlocked), !video.hasCover else { return }
        let generation = vault.generation
        let generator = AVAssetImageGenerator(asset: asset)
        generator.maximumSize = CGSize(width: 240, height: 240)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
        let timeout = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(5)); generator.cancelAllCGImageGeneration() } catch { }
        }
        defer { timeout.cancel(); generator.cancelAllCGImageGeneration() }
        do {
            let image: CGImage = try await withCheckedThrowingContinuation { continuation in
                generator.generateCGImageAsynchronously(for: CMTime(seconds: time, preferredTimescale: 600)) { image, _, error in
                    if let image { continuation.resume(returning: image) }
                    else { continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
                }
            }
            guard !Task.isCancelled, !video.isPrivate || (vault.isUnlocked && vault.generation == generation),
                  let data = UIImage(cgImage: image).jpegData(compressionQuality: 0.55) else { return }
            try online.attachCover(data, id: id, unlocked: vault.isUnlocked)
        } catch { /* A missing cover must not prevent saving or playing the video. */ }
    }
}
