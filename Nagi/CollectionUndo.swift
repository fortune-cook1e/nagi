import SwiftUI
import Observation

@MainActor @Observable final class CollectionUndo {
    static let shared = CollectionUndo()
    private(set) var id: UUID?
    private(set) var title = ""
    private var deadline = Date.distantPast
    @ObservationIgnored private var action: (() throws -> Void)?
    func offer(title: String, action: @escaping () throws -> Void) {
        self.title = title
        self.action = action
        deadline = .now.addingTimeInterval(5)
        id = UUID()
    }
    func dismiss(_ token: UUID? = nil) {
        guard token == nil || token == id else { return }
        id = nil
        action = nil
    }
    func undo() throws {
        guard id != nil, Date.now <= deadline, let action else { dismiss(); return }
        try action()
        dismiss()
    }
}

struct CollectionUndoView: View {
    private let undo = CollectionUndo.shared
    @State private var failed = false
    var body: some View {
        Group {
            if undo.id != nil {
                HStack {
                    Text(undo.title + " · 已移入回收站").font(.footnote).lineLimit(1)
                    Spacer(minLength: 8)
                    Button("撤销") {
                        do { try undo.undo() } catch { failed = true }
                    }.frame(minHeight: 44).foregroundStyle(NagiStyle.accent)
                }.padding(.horizontal, 16)
                    .background(NagiStyle.surface, in: RoundedRectangle(cornerRadius: 14))
                    .padding(.horizontal, 16).padding(.bottom, 8)
            }
        }
        .task(id: undo.id) {
            guard let token = undo.id else { return }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            undo.dismiss(token)
        }
        .alert("未能撤销", isPresented: $failed) { Button("知道了", role: .cancel) {} }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in undo.dismiss() }
    }
}
