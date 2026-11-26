import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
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
                        LabeledContent("视频总数", value: "\(storageSummary.count) 个")
                        LabeledContent("视频占用空间", value: storageSummary.totalBytes == 0 ? "0 B" : ByteCountFormatter.string(fromByteCount: storageSummary.totalBytes, countStyle: .file))
                        Button {
                            pendingTrash = true
                            accessSucceeded = false
                            request = library.vault.hasPIN ? .trashUnlock : .trashSetup
                        } label: {
                            LabeledContent("回收站占用", value: storageSummary.trashBytes == 0 ? "0 B" : ByteCountFormatter.string(fromByteCount: storageSummary.trashBytes, countStyle: .file))
                        }.foregroundStyle(.white)
                        if storageSummary.systemTrashBytes > 0 {
                            LabeledContent("系统最近删除", value: ByteCountFormatter.string(fromByteCount: storageSummary.systemTrashBytes, countStyle: .file))
                            Text("在「文件 → 浏览 → 最近删除」中清理。这部分由系统管理，不在 Nagi 回收站内。")
                                .font(.footnote).foregroundStyle(NagiStyle.secondary)
                        }
                    } else {
                        ProgressView("正在统计…")
                    }
                } header: {
                    Text("存储空间")
                } footer: {
                    Text("普通与私密视频合计，回收站单独统计，不含程序和缓存。")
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
                } footer: {
                    Text("摇晃手机可显示或隐藏入口，不会打断播放。离开 App 后自动上锁。关闭功能保留私密视频，重新开启并验证后可继续访问。")
                }
                Section("本地视频") {
                    LabeledContent("视频目录", value: "我的 iPhone / Nagi")
                    Text("支持本地 MP4。通过首页加号，或从「文件」分享至 Nagi 导入。")
                        .foregroundStyle(NagiStyle.secondary)
                }
                Section {
                    LabeledContent("Nagi", value: "离线播放器")
                }
            }
            .scrollContentBackground(.hidden)
            .background(NagiStyle.background)
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
        .tint(NagiStyle.accent)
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
