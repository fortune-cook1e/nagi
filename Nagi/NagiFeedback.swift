import Foundation
import Observation

@MainActor @Observable final class NagiFeedback {
    private(set) var id: UUID?
    private(set) var message: String?
    func show(_ message: String) { self.message = message; id = UUID() }
    func dismiss(_ token: UUID?) {
        guard token == id else { return }
        id = nil; message = nil
    }
}
