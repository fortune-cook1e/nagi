import AVFoundation
import Observation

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
    var isAppActive = true
    var speed: Float = 1
    var temporarilyFast = false
    var resumeNotice = false
    private var wasPlayingBeforeHold = false
    private var hasPrepared = false
    private var seekGeneration = 0
    private var resumeRevision = 0
    private var pendingSeekResume = false
    @ObservationIgnored var onSaveProgress: ((Double, Double) -> Void)?

    convenience init(video: VideoFile, history: PlaybackHistory) {
        self.init(source: PlaybackSource(video: video), history: history)
    }

    init(source: PlaybackSource, history: PlaybackHistory, player: AVPlayer? = nil) {
        self.source = source
        self.history = history
        self.player = player ?? AVPlayer(playerItem: AVPlayerItem(asset: source.asset))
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
            let startupDeadline = ContinuousClock.now + .seconds(12)
            var startedWebPlayback = false
            while !Task.isCancelled {
                if player.status == .failed || player.currentItem?.status == .failed {
                    pause()
                    errorMessage = "视频播放失败，请检查文件是否完整、编码是否受设备支持。"
                    return
                }
                if source.localVideo == nil && !startedWebPlayback {
                    if player.timeControlStatus == .playing { startedWebPlayback = true }
                    else if player.rate > 0 && ContinuousClock.now >= startupDeadline {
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
        guard isReady, isAppActive, errorMessage == nil, !isScrubbing, !temporarilyFast else { return }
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
              duration.isFinite, duration > 0, seconds.isFinite, position.isFinite else { return nil }
        let start = min(max(position, 0), duration)
        let target = min(max(start + seconds, 0), duration)
        let delta = target - start
        guard delta != 0 else { return 0 }
        let continuePlaying = isPlaying || player.rate > 0 || (isScrubbing && pendingSeekResume)
        seek(to: target, resumeAfterSeek: continuePlaying)
        return delta
    }

    func beginScrubbing() {
        seekGeneration += 1
        pendingSeekResume = false
        isScrubbing = true
    }

    func finishScrubbing(at selectedTime: Double? = nil) {
        guard isReady, isAppActive, errorMessage == nil else { isScrubbing = false; return }
        seek(to: selectedTime ?? position, resumeAfterSeek: true)
    }

    func seek(to seconds: Double, resumeAfterSeek: Bool = false) {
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
        resumeRevision += 1
        pendingSeekResume = false
        temporarilyFast = false
        player.pause()
        isPlaying = false
        saveProgress()
    }

    func stop() {
        pause()
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }
}
