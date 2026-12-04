struct NagiCardPressState {
    private var held = false
    var allowsTap: Bool { !held }
    mutating func begin() { held = false }
    mutating func hold() { held = true }
    mutating func menuDismissed() { held = false }
}
