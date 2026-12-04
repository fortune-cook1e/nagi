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
        guard let video = online.item(id, unlocked: vault.isUnlocked) else { return }
        onlineOperation {
            try online.move(id, unlocked: vault.isUnlocked)
            feedback.show(video.isPrivate ? "已移出私密" : "已移入私密")
        }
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
        recoveringOnlineID = nil
    }
    func retryOnline(_ id: UUID, prepare: (@MainActor (UUID) async throws -> PlaybackSource)? = nil) {
        failedOnlineID = nil
        playOnline(id, refreshOnFailure: true, prepare: prepare)
    }

    func beginOnlineRecovery(_ id: UUID) { recoveringOnlineID = id }

    func markOnlinePlaybackStarted(_ id: UUID) {
        if recoveringOnlineID == id { recoveringOnlineID = nil }
    }

    func finishOnlinePlaybackDismissal() {
        let failed = pendingOnlineFailureID
        pendingOnlineFailureID = nil
        let refresh = failed != nil && failed == recoveringOnlineID
        recoveringOnlineID = nil
        if let failed {
            if refresh { requestSourceRefresh(failed, resumePlayback: true) }
            else { failedOnlineID = failed }
        }
    }

    func playOnline(_ id: UUID, refreshOnFailure: Bool = false,
                    prepare: (@MainActor (UUID) async throws -> PlaybackSource)? = nil) {
        cancelOnlinePreparation()
        guard online.item(id, unlocked: vault.isUnlocked) != nil else { return }
        let requestID = UUID()
        onlineRequestID = requestID
        loadingOnlineID = id
        onlineTask = Task { [weak self] in
            guard let self else { return }
            defer { if onlineRequestID == requestID { loadingOnlineID = nil; onlineTask = nil; onlineRequestID = nil } }
            do {
                let source: PlaybackSource
                if let prepare { source = try await prepare(id) }
                else { source = try await prepareOnlineSource(id) }
                try Task.checkCancellation()
                guard onlineRequestID == requestID else { return }
                if refreshOnFailure { beginOnlineRecovery(id) }
                onlineSession = WebPlaybackSession(id: UUID(), source: source)
            } catch is CancellationError { }
            catch {
                guard !Task.isCancelled, onlineRequestID == requestID else { return }
                if refreshOnFailure { requestSourceRefresh(id, resumePlayback: true) }
                else { failedOnlineID = id }
            }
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
        let prepared = try await OnlinePlaybackPreparation.load(url: video.mediaURL, cookies: allowedCookies,
            canContinue: {
                guard let current = self.online.item(id, unlocked: self.vault.isUnlocked) else { return false }
                return current.mediaURL == video.mediaURL && current.pageURL == video.pageURL &&
                    current.isPrivate == video.isPrivate &&
                    (!video.isPrivate || (self.vault.isUnlocked && self.vault.generation == generation))
            })
        let asset = prepared.asset
        let duration = prepared.duration
        let start = selectedTimepoint.flatMap { $0.videoID == video.id.uuidString ? $0.time : nil } ?? (video.position < duration - 0.5 ? video.position : 0)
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

/// Bounds network recovery while the caller owns source/access validity.
@MainActor
enum OnlinePlaybackPreparation {
    static func load(url: URL, cookies: [HTTPCookie], canContinue: () -> Bool = { true },
                     timeout: Duration = .seconds(12),
                     loadMetadata: @MainActor (AVURLAsset) async throws -> (Bool, CMTime, Bool) = {
                         try await $0.load(.isPlayable, .duration, .hasProtectedContent)
                     },
                     beforeRetry: @MainActor () async throws -> Void = { try await Task.sleep(for: .milliseconds(400)) })
        async throws -> (asset: AVURLAsset, duration: Double) {
        for attempt in 0..<2 {
            try Task.checkCancellation()
            guard canContinue() else { throw CancellationError() }
            // A failed/cancelled AVURLAsset can retain its failure. Never reuse it for retry.
            let asset = AVURLAsset(url: url, options: [AVURLAssetHTTPCookiesKey: cookies])
            var timedOut = false
            let deadline = Task { @MainActor in
                do { try await Task.sleep(for: timeout) } catch { return }
                timedOut = true
                asset.cancelLoading()
            }
            defer { deadline.cancel() }
            do {
                let (playable, duration, protected) = try await withTaskCancellationHandler {
                    try await loadMetadata(asset)
                } onCancel: { asset.cancelLoading() }
                try Task.checkCancellation()
                guard canContinue() else { throw CancellationError() }
                if timedOut { throw URLError(.timedOut) }
                guard playable, !protected, duration.seconds.isFinite, duration.seconds > 0 else { throw CocoaError(.fileReadUnknown) }
                return (asset, duration.seconds)
            } catch {
                deadline.cancel()
                asset.cancelLoading()
                try Task.checkCancellation()
                guard canContinue() else { throw CancellationError() }
                // Deadline-triggered asset cancellation is a timeout, not a user cancellation.
                let failure: Error = timedOut ? URLError(.timedOut) : error
                guard attempt == 0, isTransient(failure) else { throw failure }
                try await beforeRetry()
            }
        }
        throw CocoaError(.fileReadUnknown)
    }

    private static func isTransient(_ error: Error) -> Bool {
        var current: NSError? = error as NSError
        for _ in 0..<8 {
            guard let value = current else { return false }
            if value.domain == NSURLErrorDomain {
                return value.code == URLError.timedOut.rawValue || value.code == URLError.networkConnectionLost.rawValue
            }
            current = value.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }
}
