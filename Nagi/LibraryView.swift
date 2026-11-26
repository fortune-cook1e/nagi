import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @Environment(\.scenePhase) private var scenePhase
    let library: LibraryModel
    var isActive = true
    @State private var showingImporter = false
    @State private var showingSettings = false
    @State private var accessPurpose: PrivateAccessPurpose?
    @State private var accessSucceeded = false
    @State private var pendingMove: VideoFile?
    @State private var pendingTrash = false

    var body: some View {
        VStack(spacing: 0) {
            header
            if library.vault.enabled && library.vault.entryVisible && !library.showingPrivate {
                Button { requestPrivate() } label: {
                    HStack {
                        Label("私密空间", systemImage: "lock")
                        Spacer()
                        Image(systemName: "chevron.right")
                    }
                    .font(.subheadline)
                    .padding(16)
                    .background(NagiStyle.surface, in: RoundedRectangle(cornerRadius: 12))
                }
                .padding(.horizontal, 24).padding(.bottom, 12)
            }
            if library.isLoading && library.displayedVideos.isEmpty {
                Spacer()
                ProgressView().accessibilityLabel("正在读取视频")
                    .foregroundStyle(NagiStyle.secondary)
                Spacer()
            } else if library.displayedVideos.isEmpty {
                emptyLibrary
            } else {
                videoList
            }
        }
        .background(NagiStyle.background)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if library.isImporting {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("导入中…")
                        .font(.footnote)
                }
                .padding()
                .frame(maxWidth: .infinity)
                .background(NagiStyle.surface)
                .accessibilityElement(children: .combine)
            } else if let notice = library.notice {
                Text(notice)
                    .font(.footnote)
                    .foregroundStyle(NagiStyle.accent)
                    .padding(12)
                    .frame(maxWidth: .infinity)
                    .background(NagiStyle.surface)
                    .accessibilityAddTraits(.updatesFrequently)
            }
        }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.mpeg4Movie],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                library.showingPrivate = false
                Task { await library.importVideos(urls) }
            case .failure:
                library.errorMessage = "无法打开所选文件，请重试。"
            }
        }
        .fullScreenCover(isPresented: Binding(
            get: { library.currentVideo != nil },
            set: { if !$0 { library.currentVideo = nil } }
        )) {
            if let video = library.currentVideo {
                PlaybackView(video: video, library: library, onShake: shake)
            }
        }
        .fullScreenCover(isPresented: Binding(
            get: { library.showingTrash && !showingSettings },
            set: { if !$0 { library.closeTrash() } }
        ), onDismiss: library.closeTrash) { TrashView(library: library) }
        .sheet(isPresented: $showingSettings) { SettingsView(library: library) }
        .sheet(item: $accessPurpose, onDismiss: finishAccess) { purpose in
            PrivateAccessView(vault: library.vault, purpose: purpose) { accessSucceeded = true }
        }
        .background(ShakeDetector(onShake: shake).frame(width: 0, height: 0))
        .overlay {
            if scenePhase != .active && (library.showingPrivate || library.currentVideo?.isPrivate == true) {
                NagiStyle.background.ignoresSafeArea()
                    .overlay(Image(systemName: "lock.fill").font(.largeTitle).foregroundStyle(NagiStyle.accent))
            }
        }
        .alert("操作未完成", isPresented: Binding(
            get: { library.errorMessage != nil && !library.showingTrash },
            set: { if !$0 { library.errorMessage = nil } }
        )) {
            Button("知道了", role: .cancel) { library.errorMessage = nil }
        } message: {
            Text(library.errorMessage ?? "")
        }
        .task(id: isActive) {
            guard isActive else { return }
            await library.refresh()
            guard !Task.isCancelled else { return }
            resumePrivatePlaybackIfNeeded()
        }
        .task(id: library.notice) {
            guard library.notice != nil else { return }
            do {
                try await Task.sleep(for: .seconds(3))
                library.notice = nil
            } catch { }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active && isActive {
                Task { await library.refresh() }
                resumePrivatePlaybackIfNeeded()
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            if library.showingPrivate {
                Button { library.showingPrivate = false } label: {
                    Image(systemName: "chevron.left").frame(width: 36, height: 44)
                }.accessibilityLabel("返回普通视频")
            }
            if library.showingPrivate {
                Image(systemName: "lock.fill")
                    .font(.subheadline)
                    .foregroundStyle(NagiStyle.secondary)
                    .accessibilityLabel("私密空间")
            }
            Spacer()
            Button {
                showingImporter = true
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 21, weight: .regular))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .disabled(library.isImporting)
            .accessibilityLabel("导入 MP4 视频")
            Button {
                pendingTrash = true
                accessSucceeded = false
                accessPurpose = library.vault.hasPIN ? .trashUnlock : .trashSetup
            } label: {
                Image(systemName: "trash").frame(width: 44, height: 44)
            }.foregroundStyle(.white).accessibilityLabel("回收站")
            Button { showingSettings = true } label: {
                Image(systemName: "slider.horizontal.3").frame(width: 44, height: 44)
            }.foregroundStyle(.white).accessibilityLabel("设置")
        }
        .padding(.horizontal, 24)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }

    private var emptyLibrary: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: library.showingPrivate ? "lock.rectangle" : "play.rectangle")
                .font(.system(size: 48, weight: .ultraLight))
                .foregroundStyle(NagiStyle.accent)
                .accessibilityHidden(true)
            Text(library.showingPrivate ? "还没有私密视频" : "还没有视频")
                .font(.title3.weight(.medium))
            if library.showingPrivate {
                Text("左滑视频可移入")
                    .font(.subheadline).foregroundStyle(NagiStyle.secondary)
            }
            Button {
                if library.showingPrivate { library.showingPrivate = false }
                else { showingImporter = true }
            } label: {
                Label(library.showingPrivate ? "选择视频" : "导入视频",
                      systemImage: library.showingPrivate ? "rectangle.stack" : "plus")
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                    .background(NagiStyle.accent, in: RoundedRectangle(cornerRadius: 13))
                    .foregroundStyle(NagiStyle.background)
            }
            .disabled(library.isImporting)
            .padding(.top, 6)
            Spacer()
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity)
    }

    private var videoList: some View {
        List {
            ForEach(library.displayedVideos) { video in
                SwipeVideoRow(video: video, progress: library.history.fraction(for: video)) {
                    library.currentVideo = video
                } move: {
                    if library.vault.enabled { Task { await library.move(video) } }
                    else {
                        pendingMove = video
                        accessSucceeded = false
                        accessPurpose = library.vault.hasPIN ? .enable : .setup
                    }
                } delete: {
                    Task { await library.delete(video) }
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 24, bottom: 0, trailing: 24))
                .listRowBackground(NagiStyle.background)
                .listRowSeparatorTint(.white.opacity(0.08))
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(NagiStyle.background)
        .refreshable { await library.refresh() }
    }

    private func resumePrivatePlaybackIfNeeded() {
        guard isActive, scenePhase == .active, library.suspendedPrivateVideo != nil else { return }
        accessSucceeded = false
        accessPurpose = .unlock
    }

    private func requestPrivate() {
        if library.vault.isUnlocked { Task { await library.openPrivate() } }
        else { accessSucceeded = false; accessPurpose = .unlock }
    }

    private func finishAccess() {
        if pendingTrash {
            pendingTrash = false
            let succeeded = accessSucceeded
            accessSucceeded = false
            if succeeded { Task { await library.openTrash() } }
            return
        }
        guard accessSucceeded else { pendingMove = nil; library.suspendedPrivateVideo = nil; return }
        accessSucceeded = false
        Task {
            if let video = pendingMove {
                pendingMove = nil
                await library.move(video)
            } else {
                await library.openPrivate()
                if let video = library.suspendedPrivateVideo, library.vault.isUnlocked {
                    library.suspendedPrivateVideo = nil
                    library.currentVideo = video
                }
            }
        }
    }

    private func shake() {
        guard library.vault.enabled else { library.notice = "可在设置中开启私密空间"; return }
        library.vault.entryVisible.toggle()
    }
}

#Preview {
    LibraryView(library: LibraryModel())
        .preferredColorScheme(.dark)
        .tint(NagiStyle.accent)
}
