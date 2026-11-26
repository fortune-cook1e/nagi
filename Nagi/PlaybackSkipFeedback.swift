import Foundation

struct PlaybackSkipFeedback {
    private(set) var seconds: Double = 0
    private(set) var revision = 0
    private var lastJump: ContinuousClock.Instant?
    var isVisible: Bool { seconds != 0 }
    var text: String { String(format: "%+.0fs", seconds) }

    mutating func record(_ delta: Double, at time: ContinuousClock.Instant = .now) {
        guard delta.isFinite, delta != 0 else { return }
        if let lastJump, time - lastJump < .seconds(1), (seconds > 0) == (delta > 0) {
            seconds += delta
        } else { seconds = delta }
        lastJump = time
        revision += 1
    }

    mutating func clear() {
        seconds = 0
        lastJump = nil
        revision += 1
    }
}
