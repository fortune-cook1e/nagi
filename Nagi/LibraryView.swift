import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @Environment(\.scenePhase) private var scenePhase
    let library: LibraryModel
    var isActive = true
    var onOpenBrowser: () -> Void = {}
    @State private var showingImporter = false
    @State private var showingSettings = false
    @State private var accessPurpose: PrivateAccessPurpose?
    @State private var accessSucceeded = false
    @State private var pendingMove: VideoFile?
    @State private var pendingMangaMove: UUID?
    @State private var pendingOnlineMove: UUID?
    @State private var pendingTrash = false
    private var visibleLocal: [VideoFile] { library.showingOnline && !library.showingPrivate ? [] : library.displayedVideos }
    private var visibleOnline: [OnlineVideo] { library.showingOnline || library.showingPrivate ? library.displayedOnlineVideos : [] }
    private var listIsEmpty: Bool { visibleLocal.isEmpty && visibleOnline.isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            header
            Picker("内容", selection: Binding(
                get: {
                    if library.showingManga { return 2 }
                    if library.showingPrivate { return 0 }
                    return library.showingOnline ? 1 : 0
                },
                set: { value in
                    library.showingManga = value == 2
                    if !library.showingPrivate { UserDefaults.standard.set(value, forKey: "library.category") }
                    if !library.showingPrivate && value != 2 {
                        library.showingOnline = value == 1
                    }
                }
            )) {
                Text(library.showingPrivate ? "视频" : "本地视频").tag(0)
                if !library.showingPrivate {
                    Text("在线视频").tag(1)
                }
                Text("漫画").tag(2)
            }
            .pickerStyle(.segmented).padding(.horizontal, 24).padding(.bottom, 16)
            if library.vault.enabled && library.vault.entryVisible && !library.showingPrivate {
                Button { requestPrivate() } label: {
                    HStack {
                        NagiIconLabel(title: "私密空间", icon: .lock, size: 16)
                        Spacer()
                        NagiIconView(.chevronRight, size: 14)
                    }
                    .font(.subheadline)
                    .padding(16)
                    .background(NagiStyle.surface, in: RoundedRectangle(cornerRadius: 12))
                }
                .padding(.horizontal, 24).padding(.bottom, 12)
            }
            if library.showingManga {
                MangaCollectionView(store: library.manga, library: library, onSource: {
                    library.mangaSourceURL = $0; onOpenBrowser()
                }, onEnablePrivate: {
                    pendingMangaMove = $0
                    accessSucceeded = false
                    accessPurpose = library.vault.hasPIN ? .enable : .setup
                })
            } else if library.isLoading && listIsEmpty {
                Spacer()
                ProgressView().accessibilityLabel("正在读取视频")
                    .foregroundStyle(NagiStyle.secondary)
                Spacer()
            } else if listIsEmpty {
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
            get: { library.currentVideo != nil || library.onlineSession != nil },
            set: { if !$0 { library.currentVideo = nil; library.onlineSession = nil } }
        ), onDismiss: {
            library.finishOnlinePlaybackDismissal()
        }) {
            if let video = library.currentVideo {
                PlaybackView(video: video, library: library, onShake: shake)
            } else if let session = library.onlineSession {
                PlaybackView(webSession: session, library: library) { _, _ in }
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
            if scenePhase != .active && (library.showingPrivate || library.currentVideo?.isPrivate == true || library.onlineSession?.source.isPrivate == true) {
                NagiStyle.background.ignoresSafeArea()
                    .overlay(NagiIconView(.lock, size: 34).foregroundStyle(NagiStyle.accent))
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
            if !isActive { library.cancelOnlinePreparation() }
            guard isActive else { return }
            await library.refresh()
            guard !Task.isCancelled else { return }
            resumePrivatePlaybackIfNeeded()
            if let message = library.online.loadError { library.errorMessage = message }
        }
        .task(id: library.notice) {
            guard library.notice != nil else { return }
            do {
                try await Task.sleep(for: .seconds(3))
                library.notice = nil
            } catch { }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { library.cancelOnlinePreparation(); library.failedOnlineID = nil }
            if phase == .active && isActive {
                Task { await library.refresh() }
                resumePrivatePlaybackIfNeeded()
            }
        }
        .alert("暂时无法播放", isPresented: Binding(get: { library.failedOnlineID != nil }, set: { if !$0 { library.failedOnlineID = nil } })) {
            if let id = library.failedOnlineID {
                Button("重试") { library.retryOnline(id) }
            }
            Button("取消", role: .cancel) { library.failedOnlineID = nil }
        } message: { Text("链接可能已失效、需要登录或网络暂不可用。收藏记录仍然保留。") }
    }

    private var header: some View {
        HStack(alignment: .center) {
            if library.showingPrivate {
                Button { library.showingPrivate = false } label: {
                    NagiIconView(.chevronLeft).frame(width: 36, height: 44)
                }.accessibilityLabel("返回普通视频")
            }
            if library.showingPrivate {
                NagiIconView(.lock, size: 15)
                    .foregroundStyle(NagiStyle.secondary)
                    .accessibilityLabel("私密空间")
            }
            Spacer()
            Button(action: onOpenBrowser) {
                NagiIconView(.globe, size: 22).frame(width: 44, height: 44)
            }.foregroundStyle(.white).accessibilityLabel("回到浏览器")
            Menu {
                Button("导入视频") { showingImporter = true }
                Button("回收站") {
                    pendingTrash = true
                    accessSucceeded = false
                    accessPurpose = library.vault.hasPIN ? .trashUnlock : .trashSetup
                }
                Button("设置") { showingSettings = true }
            } label: { NagiIconView(.ellipsis).frame(width: 44, height: 44) }
            .foregroundStyle(.white).accessibilityLabel("更多")

        }
        .padding(.horizontal, 24)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }

    private var emptyLibrary: some View {
        VStack(spacing: 18) {
            Spacer()
            NagiIconView(library.showingPrivate ? .lock : .squarePlay, size: 48)
                .foregroundStyle(NagiStyle.accent)
                .accessibilityHidden(true)
            Text(library.showingPrivate ? "还没有私密视频" : library.showingOnline ? "还没有在线收藏" : "还没有视频")
                .font(.title3.weight(.medium))
            if library.showingPrivate {
                Text("左滑视频可移入")
                    .font(.subheadline).foregroundStyle(NagiStyle.secondary)
            }
            if !library.showingOnline || library.showingPrivate { Button {
                if library.showingPrivate { library.showingPrivate = false }
                else { showingImporter = true }
            } label: {
                NagiIconLabel(
                    title: library.showingPrivate ? "选择视频" : "导入视频",
                    icon: library.showingPrivate ? .layers : .plus,
                    size: 16
                )
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                    .background(NagiStyle.accent, in: RoundedRectangle(cornerRadius: 13))
                    .foregroundStyle(NagiStyle.background)
            }
            .disabled(library.isImporting)
            .padding(.top, 6)
            }
            Spacer()
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity)
    }

    private var videoList: some View {
        List {
            ForEach(visibleLocal) { video in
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
            ForEach(visibleOnline) { video in
                SwipeOnlineVideoRow(video: video, library: library) {
                    if library.vault.enabled { library.moveOnline(video.id) }
                    else {
                        pendingOnlineMove = video.id; accessSucceeded = false
                        accessPurpose = library.vault.hasPIN ? .enable : .setup
                    }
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
        guard isActive, scenePhase == .active, library.suspendedPrivateVideo != nil || library.suspendedOnlineID != nil else { return }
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
        guard accessSucceeded else { pendingMangaMove = nil; pendingMove = nil; pendingOnlineMove = nil; library.suspendedPrivateVideo = nil; library.suspendedOnlineID = nil; return }
        accessSucceeded = false
        Task {
            if let id = pendingMangaMove {
                pendingMangaMove = nil
                do { try library.manga.move(id, privateSpace: true, unlocked: library.vault.isUnlocked) }
                catch { library.errorMessage = "移入私密失败，请重试。" }
            } else if let id = pendingOnlineMove {
                pendingOnlineMove = nil; library.moveOnline(id)
            } else if let video = pendingMove {
                pendingMove = nil
                await library.move(video)
            } else {
                await library.openPrivate()
                if let id = library.suspendedOnlineID, library.vault.isUnlocked {
                    library.suspendedOnlineID = nil; library.playOnline(id)
                }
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
