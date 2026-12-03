import AVFoundation
import Observation
import WebKit

@MainActor
@Observable
final class PlaybackModel {
    let player: AVPlayer
    let source: PlaybackSource
    let history: PlaybackHistory
    var duration: Double = 0
    var position: Double = 0
    var isPlaying = false
    var isReady = false
    var isScrubbing = false
    var errorMessage: String?
    var isAppActive = true { didSet { if !isAppActive { cancelQualitySwitch() } } }
    var speed: Float = 1
    var temporarilyFast = false
    var resumeNotice = false
    private(set) var activeQualityURL: URL
    private(set) var isSwitchingQuality = false
    private(set) var qualityError: String?
    private(set) var sourcePixelHeight: Int?
    var qualityChoices: [WebVideoQuality] { WebVideoQuality.available(source.qualities, current: source.url, currentHeight: sourcePixelHeight) }
    var qualityLabel: String { qualityChoices.first { $0.url == activeQualityURL }?.label ?? "清晰度" }
    @ObservationIgnored private var qualityTask: Task<Void, Never>?
    @ObservationIgnored private var qualityRequestID: UUID?
    @ObservationIgnored private var qualityAsset: AVURLAsset?
    @ObservationIgnored private let loadQualityMetadata: @MainActor (AVURLAsset) async throws -> (Bool, CMTime, Bool)
    @ObservationIgnored private let makeQualityItem: @MainActor (AVURLAsset) -> AVPlayerItem
    @ObservationIgnored private let loadQualityHeight: @MainActor (AVURLAsset) async throws -> Int?
    private var wasPlayingBeforeHold = false
    private var hasPrepared = false
    private var seekGeneration = 0
    private var resumeRevision = 0
    private var pendingSeekResume = false
    private var scrubWasPlaying = false
    @ObservationIgnored var onPlaybackStarted: (() -> Void)?
    @ObservationIgnored var onSaveProgress: ((Double, Double) -> Void)?

    convenience init(video: VideoFile, history: PlaybackHistory) {
        self.init(source: PlaybackSource(video: video), history: history)
    }

    init(source: PlaybackSource, history: PlaybackHistory, player: AVPlayer? = nil,
         loadQualityMetadata: @escaping @MainActor (AVURLAsset) async throws -> (Bool, CMTime, Bool) = { try await $0.load(.isPlayable, .duration, .hasProtectedContent) },
         loadQualityHeight: @escaping @MainActor (AVURLAsset) async throws -> Int? = { try await WebVideoQuality.pixelHeight(of: $0) },
         makeQualityItem: @escaping @MainActor (AVURLAsset) -> AVPlayerItem = { AVPlayerItem(asset: $0) }) {
        self.source = source
        self.history = history
        self.player = player ?? AVPlayer(playerItem: AVPlayerItem(asset: source.asset))
        activeQualityURL = source.url
        self.loadQualityMetadata = loadQualityMetadata
        self.makeQualityItem = makeQualityItem
        self.loadQualityHeight = loadQualityHeight
        self.player.actionAtItemEnd = .pause
    }

    func run() async {
        guard !hasPrepared else { return }
        hasPrepared = true
        let asset = source.asset
        do {
            let (playable, length) = try await asset.load(.isPlayable, .duration)
            try Task.checkCancellation()
            guard playable, length.seconds.isFinite, length.seconds > 0 else {
                errorMessage = source.localVideo == nil ? "无法原生播放这个网页视频。" : "这个 MP4 暂时无法播放，可能使用了设备不支持的编码。"
                return
            }
            duration = length.seconds
            if source.localVideo == nil && source.url.pathExtension.lowercased() == "mp4" {
                sourcePixelHeight = try? await loadQualityHeight(asset)
                try Task.checkCancellation()
            }
            let previousPosition = source.localVideo.map { history.position(for: $0) } ?? source.startPosition ?? 0
            let saved = source.localVideo == nil ? min(previousPosition, max(0, duration - 0.01)) : previousPosition
            if saved > 0 && saved < duration - (source.localVideo == nil ? 0 : 0.5) {
                _ = await player.seek(to: CMTime(seconds: saved, preferredTimescale: 600))
                position = saved
                resumeNotice = source.localVideo != nil || source.savedVideoID != nil
            }
            try Task.checkCancellation()
            isReady = true
            if isAppActive { play() }
            var ticks = 0
            var startupDeadline = ContinuousClock.now + .seconds(12)
            var startupURL = activeQualityURL
            var startedWebPlayback = false
            while !Task.isCancelled {
                if !isSwitchingQuality && (player.status == .failed || player.currentItem?.status == .failed) {
                    pause()
                    errorMessage = "视频播放失败，请检查文件是否完整、编码是否受设备支持。"
                    return
                }
                if startupURL != activeQualityURL {
                    startupURL = activeQualityURL
                    startupDeadline = ContinuousClock.now + .seconds(12)
                    startedWebPlayback = false
                }
                if source.localVideo == nil && !startedWebPlayback && !isSwitchingQuality {
                    if player.timeControlStatus == .playing {
                        startedWebPlayback = true
                        onPlaybackStarted?()
                    } else if player.rate > 0 && ContinuousClock.now >= startupDeadline {
                        pause()
                        errorMessage = "网页视频加载超时，请返回网页继续播放。"
                        return
                    }
                }
                if !isScrubbing {
                    let current = player.currentTime().seconds
                    if current.isFinite { position = min(max(current, 0), duration) }
                }
                isPlaying = player.rate > 0 || (isScrubbing && pendingSeekResume)
                ticks += 1
                if ticks % 12 == 0 { saveProgress() }
                try await Task.sleep(for: .milliseconds(250))
            }
        } catch is CancellationError { pause() }
        catch { pause(); errorMessage = "无法打开这个视频，请检查文件是否完整。" }
    }

    func togglePlayback() {
        guard isReady, isAppActive, errorMessage == nil else { return }
        if isPlaying || player.rate > 0 || (isScrubbing && pendingSeekResume) { pause() }
        else {
            if position >= duration - 0.25 { seek(to: 0) }
            play()
        }
    }

    func play() {
        guard isReady, isAppActive else { return }
        #if os(iOS)
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .moviePlayback)
            try session.setActive(true)
        } catch { errorMessage = "无法启动音频播放，请重试。"; return }
        #endif
        player.playImmediately(atRate: temporarilyFast ? 2 : speed)
        isPlaying = true
    }

    func setSpeed(_ rate: Float) {
        speed = rate
        if player.rate > 0 { player.rate = temporarilyFast ? 2 : rate }
    }

    func beginFastPlayback() {
        guard isReady, isAppActive, errorMessage == nil, !isScrubbing, !temporarilyFast, !isSwitchingQuality else { return }
        wasPlayingBeforeHold = player.rate > 0
        temporarilyFast = true
        play()
    }

    func endFastPlayback() {
        guard temporarilyFast else { return }
        temporarilyFast = false
        if wasPlayingBeforeHold && isAppActive { player.rate = speed }
        else { pause() }
    }

    func skip(by seconds: Double) -> Double? {
        guard isReady, isAppActive, errorMessage == nil, !temporarilyFast,
              duration.isFinite, duration > 0, seconds.isFinite, position.isFinite, !isSwitchingQuality else { return nil }
        let start = min(max(position, 0), duration)
        let target = min(max(start + seconds, 0), duration)
        let delta = target - start
        guard delta != 0 else { return 0 }
        let continuePlaying = isPlaying || player.rate > 0 || (isScrubbing && pendingSeekResume)
        seek(to: target, resumeAfterSeek: continuePlaying)
        return delta
    }

    func beginScrubbing() {
        guard !isSwitchingQuality else { return }
        seekGeneration += 1
        scrubWasPlaying = isPlaying || player.rate > 0 || pendingSeekResume
        player.pause()
        isPlaying = false
        pendingSeekResume = false
        isScrubbing = true
    }

    func finishScrubbing(at selectedTime: Double? = nil) {
        guard !isSwitchingQuality else { return }
        guard isReady, isAppActive, errorMessage == nil else { isScrubbing = false; return }
        seek(to: selectedTime ?? position, resumeAfterSeek: isScrubbing ? scrubWasPlaying : (isPlaying || player.rate > 0))
    }

    func seek(to seconds: Double, resumeAfterSeek: Bool = false) {
        guard !isSwitchingQuality else { return }
        guard duration > 0 else { return }
        let target = min(max(seconds, 0), duration)
        position = target
        isScrubbing = true
        pendingSeekResume = resumeAfterSeek
        seekGeneration += 1
        let generation = seekGeneration
        let revision = resumeRevision
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor in
                guard let self, generation == self.seekGeneration else { return }
                self.isScrubbing = false
                self.pendingSeekResume = false
                if finished, resumeAfterSeek, revision == self.resumeRevision,
                   self.isAppActive, self.errorMessage == nil { self.play() }
                self.saveProgress()
            }
        }
    }

    func didFinish() {
        position = duration
        pause()
    }

    func saveProgress() {
        if isReady { onSaveProgress?(position, duration) }
        guard let video = source.localVideo else { return }
        history.save(video, position: position, duration: duration)
    }

    func pause() {
        scrubWasPlaying = false
        resumeRevision += 1
        pendingSeekResume = false
        temporarilyFast = false
        player.pause()
        isPlaying = false
        saveProgress()
    }

    func stop() {
        cancelQualitySwitch()
        pause()
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    func cancelQualitySwitch() {
        qualityTask?.cancel()
        qualityAsset?.cancelLoading()
        if isSwitchingQuality { player.currentItem?.cancelPendingSeeks() }
    }

    func switchQuality(_ quality: WebVideoQuality) {
        guard source.localVideo == nil, isReady, isAppActive, errorMessage == nil,
              !isScrubbing, !temporarilyFast, !isSwitchingQuality,
              quality.url != activeQualityURL, qualityChoices.contains(quality) else { return }
        let requestID = UUID()
        qualityRequestID = requestID
        isSwitchingQuality = true
        qualityError = nil
        qualityTask = Task { [weak self] in
            guard let self else { return }
            var previousItem: AVPlayerItem?
            var replacement: AVPlayerItem?
            var switched = false
            var returnPosition = position
            var shouldResume = false
            var revision = resumeRevision
            let timeout = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(12)) } catch { return }
                guard let self, qualityRequestID == requestID else { return }
                qualityError = "切换超时，已保留原清晰度。"
                cancelQualitySwitch()
            }
            defer {
                timeout.cancel()
                if qualityRequestID == requestID {
                    qualityRequestID = nil; qualityAsset = nil; qualityTask = nil
                    isSwitchingQuality = false
                    if !switched, let replacement, player.currentItem === replacement {
                        player.replaceCurrentItem(with: previousItem)
                        isReady = previousItem != nil
                        isScrubbing = false
                        if isReady {
                            seek(to: returnPosition, resumeAfterSeek: shouldResume && revision == resumeRevision && isAppActive)
                        }
                    }
                }
            }
            do {
                let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
                    WKWebsiteDataStore.default().httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
                }
                try Task.checkCancellation()
                let allowed = WebVideoCandidate.applicableCookies(cookies, mediaURL: quality.url, pageHost: source.cookieHost)
                let asset = AVURLAsset(url: quality.url, options: [AVURLAssetHTTPCookiesKey: allowed])
                qualityAsset = asset
                let (playable, length, protected) = try await withTaskCancellationHandler {
                    try await loadQualityMetadata(asset)
                } onCancel: { asset.cancelLoading() }
                try Task.checkCancellation()
                guard qualityRequestID == requestID, isAppActive else { return }
                guard playable, !protected, length.seconds.isFinite, length.seconds > 0,
                      abs(length.seconds - duration) <= max(2, duration * 0.01) else { throw CocoaError(.fileReadCorruptFile) }
                let actualHeight = try await loadQualityHeight(asset)
                try Task.checkCancellation()
                guard qualityRequestID == requestID, isAppActive else { return }
                if let expected = quality.height, let actualHeight, expected != actualHeight {
                    throw CocoaError(.fileReadCorruptFile)
                }
                // Keep the logical source and duration unchanged: timestamps,
                // bookmark identity and history belong to the video, not a rendition.
                previousItem = player.currentItem
                returnPosition = min(max(position, 0), max(0, length.seconds - 0.01))
                shouldResume = isPlaying || player.rate > 0
                revision = resumeRevision
                player.pause(); isPlaying = false
                isReady = false; isScrubbing = true
                seekGeneration += 1
                let item = makeQualityItem(asset)
                replacement = item
                player.replaceCurrentItem(with: item)
                while item.status != .readyToPlay {
                    try Task.checkCancellation()
                    if item.status == .failed { throw item.error ?? CocoaError(.fileReadUnknown) }
                    try await Task.sleep(for: .milliseconds(50))
                }
                let finished = await withCheckedContinuation { continuation in
                    player.seek(to: CMTime(seconds: returnPosition, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) {
                        continuation.resume(returning: $0)
                    }
                }
                try Task.checkCancellation()
                guard finished else { throw CocoaError(.fileReadUnknown) }
                guard qualityRequestID == requestID, isAppActive else { throw CancellationError() }
                if let expected = quality.height, actualHeight == nil {
                    guard WebVideoQuality.pixelHeight(item.presentationSize) == expected else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                }
                activeQualityURL = quality.url
                position = returnPosition
                switched = true
                isReady = true; isScrubbing = false
                isSwitchingQuality = false
                if shouldResume && revision == resumeRevision { play() }
            } catch is CancellationError { }
            catch {
                if !Task.isCancelled { qualityError = "无法切换到\(quality.label)，已保留原清晰度。" }
            }
        }
    }
}
