struct PlaybackControlsState {
    private(set) var isVisible = true
    private(set) var revision = 0
    private var adjustingProgress = false

    mutating func show() { isVisible = true; adjustingProgress = false; revision += 1 }
    mutating func hide() { isVisible = false; adjustingProgress = false; revision += 1 }
    mutating func toggle() { isVisible.toggle(); adjustingProgress = false; revision += 1 }

    mutating func beginProgressAdjustment() {
        adjustingProgress = true
        revision += 1
    }

    mutating func finishProgressAdjustment() {
        adjustingProgress = false
        revision += 1
    }

    mutating func restartAutoHide() { revision += 1 }

    func canAutoHide(isPlaying: Bool, isScrubbing: Bool, hasMenu: Bool) -> Bool {
        isVisible && !adjustingProgress && isPlaying && !isScrubbing && !hasMenu
    }

    mutating func attemptAutoHide(revision: Int, isPlaying: Bool, isScrubbing: Bool, hasMenu: Bool) -> Bool {
        guard revision == self.revision,
              canAutoHide(isPlaying: isPlaying, isScrubbing: isScrubbing, hasMenu: hasMenu) else { return false }
        hide()
        return true
    }
}
