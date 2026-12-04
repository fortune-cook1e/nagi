import SwiftUI

struct BrowserSettingsView: View {
    @Environment(LibraryModel.self) private var library
    let store: BrowserStore
    @State private var customText: String
    @State private var alertMessage: String?
    @FocusState private var editingCustom: Bool

    private let presets = [0, 5, 10, 30, 60, 180]

    init(store: BrowserStore) {
        self.store = store
        _customText = State(initialValue: "\(store.minimumAnalysisDurationSeconds)")
    }

    var body: some View {
        Form {
            Section {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    ForEach(presets, id: \.self) { seconds in
                        let selected = store.minimumAnalysisDurationSeconds == seconds
                        Button {
                            editingCustom = false
                            applyDuration(seconds)
                        } label: {
                            Text(presetLabel(for: seconds))
                                .font(.subheadline.weight(selected ? .semibold : .regular))
                                .frame(maxWidth: .infinity, minHeight: 36)
                                .background(selected ? NagiStyle.accent.opacity(0.20) : NagiStyle.surfaceSecondary,
                                            in: NagiShape.card(10))
                                .overlay(
                                    NagiShape.card(10)
                                        .stroke(selected ? NagiStyle.accent : .clear, lineWidth: 1)
                                )
                                .foregroundStyle(selected ? NagiStyle.accent : NagiStyle.primaryText)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)

                HStack(spacing: 12) {
                    Text("自定义时长")
                    Spacer(minLength: 8)
                    TextField("秒", text: $customText)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 64)
                        .focused($editingCustom)
                        .onChange(of: customText) { _, value in
                            let digits = value.filter(\.isNumber)
                            if digits != value { customText = digits }
                            guard let parsed = Int(digits) else { return }
                            let clamped = min(3600, max(0, parsed))
                            if clamped != parsed { customText = "\(clamped)" }
                            if clamped != store.minimumAnalysisDurationSeconds {
                                applyDuration(clamped, syncText: false)
                            }
                        }
                    Text("秒").foregroundStyle(NagiStyle.secondary)
                    Stepper("", value: Binding(
                        get: { store.minimumAnalysisDurationSeconds },
                        set: { applyDuration(min(3600, max(0, $0))) }
                    ), in: 0...3600, step: 1)
                    .labelsHidden()
                }
            } header: {
                Text("视频分析")
            } footer: {
                Text("过滤已知时长低于设定秒数的视频（0 秒表示不过滤）。未标明时长的视频会先保留，在点选加载到实际时长后再校验。")
            }
        }
        .scrollContentBackground(.hidden)
        .background(NagiStyle.background)
        .navigationTitle("分析设置")
        .navigationBarTitleDisplayMode(.inline)
        .tint(NagiStyle.accent)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") {
                    editingCustom = false
                    customText = "\(store.minimumAnalysisDurationSeconds)"
                }
            }
        }
        .alert("分析设置", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
            Button("知道了", role: .cancel) { alertMessage = nil }
        } message: {
            Text(alertMessage ?? "")
        }
    }

    private func presetLabel(for seconds: Int) -> String {
        switch seconds {
        case 0: "不过滤"
        case 60: "1 分钟"
        case 180: "3 分钟"
        default: "\(seconds) 秒"
        }
    }

    private func applyDuration(_ seconds: Int, syncText: Bool = true) {
        let clamped = min(3600, max(0, seconds))
        do {
            try store.setMinimumAnalysisDurationSeconds(clamped)
            library.feedback.show("已保存")
            if syncText { customText = "\(clamped)" }
        } catch {
            customText = "\(store.minimumAnalysisDurationSeconds)"
            alertMessage = "无法保存设置，请稍后重试。"
        }
    }
}
