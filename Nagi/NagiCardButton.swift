import SwiftUI

/// Standard Button scrolling behavior, with a simultaneous hold that suppresses its release tap.
struct NagiCardButton<Label: View>: View {
    @State private var press = NagiCardPressState()
    let action: () -> Void
    let onHold: () -> Void
    var holdIsPresented = false
    @ViewBuilder let label: () -> Label
    var body: some View {
        Button { if press.allowsTap { action() } } label: { label() }
            .buttonStyle(NagiCardPressStyle(onBegin: { press.begin() }))
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.5, maximumDistance: 10)
                .onEnded { _ in press.hold(); onHold() })
            .onChange(of: holdIsPresented) { _, visible in
                if !visible { press.menuDismissed() }
            }
            .accessibilityAction { action() }
            .accessibilityAction(named: "操作菜单") { onHold() }
    }
}

private struct NagiCardPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let onBegin: () -> Void
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { _, pressed in if pressed { onBegin() } }
    }
}

struct NagiFeedbackView: View {
    @Environment(\.scenePhase) private var scenePhase
    let feedback: NagiFeedback
    var body: some View {
        Group {
            if let message = feedback.message, CollectionUndo.shared.id == nil {
                Text(message).font(.footnote.weight(.medium)).foregroundStyle(NagiStyle.background)
                    .padding(.horizontal, 16).padding(.vertical, 11)
                    .background(NagiStyle.primaryText, in: Capsule())
                    .padding(.horizontal, 22).padding(.top, 8)
                    .accessibilityAddTraits(.updatesFrequently).allowsHitTesting(false)
            }
        }
        .task(id: feedback.id) {
            guard let token = feedback.id else { return }
            guard scenePhase == .active, CollectionUndo.shared.id == nil else { feedback.dismiss(token); return }
            do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
            feedback.dismiss(token)
        }
        .onChange(of: scenePhase) { _, phase in if phase != .active { feedback.dismiss(feedback.id) } }
    }
}
