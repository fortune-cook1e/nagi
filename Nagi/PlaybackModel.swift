import AVFoundation
import Observation

@MainActor
@Observable
final class PlaybackModel {
    let player: AVPlayer
    let video: VideoFile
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

    init(video: VideoFile, history: PlaybackHistory) {
        self.video = video
        self.history = history
        player = AVPlayer(url: video.url)
        player.actionAtItemEnd = .pause
    }

    func run() async {
        guard !hasPrepared else { return }
        hasPrepared = true
        let asset = AVURLAsset(url: video.url)
        do {
            let (playable, length) = try await asset.load(.isPlayable, .duration)
            try Task.checkCancellation()
            guard playable, length.seconds.isFinite, length.seconds > 0 else {
                errorMessage = "这个 MP4 暂时无法播放，可能使用了设备不支持的编码。"
                return
            }
            duration = length.seconds
            let saved = history.position(for: video)
            if saved > 0 && saved < duration - 0.5 {
                _ = await player.seek(to: CMTime(seconds: saved, preferredTimescale: 600))
                position = saved
                resumeNotice = true
            }
            try Task.checkCancellation()
            isReady = true
            if isAppActive { play() }
            var ticks = 0
            while !Task.isCancelled {
                if player.status == .failed || player.currentItem?.status == .failed {
                    pause()
                    errorMessage = "视频播放失败，请检查文件是否完整、编码是否受设备支持。"
                    return
                }
                if !isScrubbing {
                    let current = player.currentTime().seconds
                    if current.isFinite { position = min(max(current, 0), duration) }
                }
                isPlaying = player.rate > 0
                ticks += 1
                if ticks % 12 == 0 { saveProgress() }
                try await Task.sleep(for: .milliseconds(250))
            }
        } catch is CancellationError { pause() }
        catch { pause(); errorMessage = "无法打开这个视频，请检查文件是否完整。" }
    }

    func togglePlayback() {
        guard isReady, isAppActive, errorMessage == nil else { return }
        if player.rate > 0 { pause() }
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
        guard isReady, isAppActive, !temporarilyFast else { return }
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

    func seek(to seconds: Double) {
        guard duration > 0 else { return }
        let target = min(max(seconds, 0), duration)
        position = target
        isScrubbing = true
        seekGeneration += 1
        let generation = seekGeneration
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, generation == self.seekGeneration else { return }
                self.isScrubbing = false
                self.saveProgress()
            }
        }
    }

    func didFinish() {
        position = duration
        pause()
    }

    func saveProgress() { history.save(video, position: position, duration: duration) }

    func pause() {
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
