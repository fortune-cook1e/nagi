import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(NagiTheme.self) private var theme
    let library: LibraryModel
    @State private var request: PrivateAccessPurpose?
    @State private var storageSummary: VideoStorageSummary?
    @State private var storageFailed = false
    @State private var pendingTrash = false
    @State private var accessSucceeded = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if storageFailed {
                        Button("统计失败，点击重试") {
                            storageFailed = false
                            storageSummary = nil
                            Task { await refreshStorage() }
                        }
                    } else if let storageSummary {
                        NavigationLink {
                            Form {
                                LabeledContent("本地视频", value: bytes(storageSummary.totalBytes))
                                LabeledContent("漫画", value: bytes(library.manga.storedBytes(trash: false)))
                                LabeledContent("封面缓存", value: bytes(library.manga.storedBytes(trash: false, covers: true) + library.online.coverBytes(trashed: false)))
                                LabeledContent("回收站", value: bytes(storageSummary.trashBytes + library.online.coverBytes(trashed: true) + library.manga.storedBytes(trash: true) + library.manga.storedBytes(trash: true, covers: true)))
                            }.navigationTitle("媒体占用").navigationBarTitleDisplayMode(.inline)
                        } label: {
                            LabeledContent("媒体占用", value: bytes(storageSummary.totalBytes + storageSummary.trashBytes + library.online.coverBytes(trashed: true) + library.manga.storedBytes(trash: false) + library.manga.storedBytes(trash: true) + library.manga.storedBytes(trash: false, covers: true) + library.manga.storedBytes(trash: true, covers: true)))
                        }
                    } else {
                        ProgressView("正在统计…")
                    }
                } header: {
                    Text("存储空间")
                }
                Section {
                    Toggle("启用私密空间", isOn: Binding(
                        get: { library.vault.enabled },
                        set: { value in request = value ? (library.vault.hasPIN ? .enable : .setup) : .disable }
                    ))
                    .disabled(!library.vault.storageAvailable)
                    if library.vault.enabled {
                        Toggle("优先使用 Face ID", isOn: Binding(
                            get: { library.vault.faceEnabled }, set: { library.vault.faceEnabled = $0 }
                        ))
                        Button("重设 4 位密码（Face ID 验证）") { request = .changePIN }
                        Toggle("显示私密入口", isOn: Binding(
                            get: { library.vault.entryVisible }, set: { library.vault.entryVisible = $0 }
                        ))
                    }
                } header: {
                    Text("私密空间")
                }
                Section("外观与情绪") {
                    Picker("画布色调", selection: Binding(get: { theme.canvasMode }, set: { theme.canvasMode = $0 })) {
                        ForEach(NagiCanvasMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    Picker("情绪色系", selection: Binding(get: { theme.mood }, set: { theme.mood = $0 })) {
                        ForEach(NagiMood.allCases) { mood in
                            Text(mood.title).tag(mood)
                        }
                    }
                }
                Section("本地视频") {
                    LabeledContent("视频目录", value: "我的 iPhone / Nagi")

                }

            }
            .scrollContentBackground(.hidden)
            .background(NagiStyle.background)
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .tint(theme.mood.accent)
        .task(id: library.videos + library.privateVideos) { await refreshStorage() }
        .task(id: library.storageRevision) { await refreshStorage() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refreshStorage() } }
        }
        .sheet(item: $request, onDismiss: {
            if pendingTrash {
                pendingTrash = false
                let succeeded = accessSucceeded
                accessSucceeded = false
                if succeeded { Task { await library.openTrash() } }
            } else if !library.vault.enabled { library.closePrivate() }
        }) { purpose in
            PrivateAccessView(vault: library.vault, purpose: purpose) { accessSucceeded = true }
        }
        .fullScreenCover(isPresented: Binding(get: { library.showingTrash }, set: { if !$0 { library.closeTrash() } }),
                         onDismiss: library.closeTrash) { TrashView(library: library) }
    }

    private func bytes(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .file) }

    private func refreshStorage() async {
        do {
            let summary = try await library.storageSummary()
            guard !Task.isCancelled else { return }
            storageSummary = summary
            storageFailed = false
        } catch {
            guard !Task.isCancelled else { return }
            storageFailed = true
        }
    }

}
