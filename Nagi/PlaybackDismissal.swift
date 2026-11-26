struct PlaybackDismissal: Sendable {
    private(set) var awaitingPortrait = false

    mutating func requestClose(isPortrait: Bool) -> Bool {
        awaitingPortrait = !isPortrait
        return isPortrait
    }

    mutating func didResize(isPortrait: Bool) -> Bool {
        guard awaitingPortrait, isPortrait else { return false }
        awaitingPortrait = false
        return true
    }
}
