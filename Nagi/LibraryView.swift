import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var library = LibraryModel()
    @State private var showingImporter = false
    @State private var openRow: URL?
    @State private var showingSettings = false
    @State private var accessPurpose: PrivateAccessPurpose?
    @State private var accessSucceeded = false
    @State private var pendingMove: VideoFile?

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
                ProgressView("正在读取视频")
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
                    Text("正在导入，请稍候…")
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
        .onOpenURL { url in
            Task { await library.importVideos([url]) }
        }
        .fullScreenCover(item: $library.currentVideo) { video in
            PlaybackView(video: video, history: library.history, onShake: shake)
        }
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
            get: { library.errorMessage != nil },
            set: { if !$0 { library.errorMessage = nil } }
        )) {
            Button("知道了", role: .cancel) { library.errorMessage = nil }
        } message: {
            Text(library.errorMessage ?? "")
        }
        .task { await library.refresh() }
        .task(id: library.notice) {
            guard library.notice != nil else { return }
            do {
                try await Task.sleep(for: .seconds(3))
                library.notice = nil
            } catch { }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { library.closePrivate(preservePlayback: true) }
            if phase == .active {
                Task { await library.refresh() }
                if library.suspendedPrivateVideo != nil { accessSucceeded = false; accessPurpose = .unlock }
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            if library.showingPrivate {
                Button { library.showingPrivate = false; openRow = nil } label: {
                    Image(systemName: "chevron.left").frame(width: 36, height: 44)
                }.accessibilityLabel("返回普通视频")
            }
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(library.showingPrivate ? "私密空间" : "Nagi")
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .font(.system(size: 34, weight: .medium, design: .rounded))
                    Circle()
                        .fill(NagiStyle.accent)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                }
                Text(library.showingPrivate ? "离开 App 后自动上锁" : "凪 · 离线播放器")
                    .font(.caption)
                    .tracking(2)
                    .foregroundStyle(NagiStyle.secondary)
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
            Button { showingSettings = true } label: {
                Image(systemName: "slider.horizontal.3").frame(width: 44, height: 44)
            }.foregroundStyle(.white).accessibilityLabel("设置")
        }
        .padding(.horizontal, 24)
        .padding(.top, 18)
        .padding(.bottom, 24)
    }

    private var emptyLibrary: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "play.rectangle")
                .font(.system(size: 48, weight: .ultraLight))
                .foregroundStyle(NagiStyle.accent)
                .accessibilityHidden(true)
            Text(library.showingPrivate ? "还没有私密视频" : "还没有视频")
                .font(.title3.weight(.medium))
            Text(library.showingPrivate ? "在普通列表中向左滑动视频，选择「设为私密」。" : "选择本地 MP4 视频，\n或将视频放入「文件」中的 Nagi 目录。")
                .font(.subheadline)
                .foregroundStyle(NagiStyle.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(5)
            Button {
                showingImporter = true
            } label: {
                Label("选择 MP4 视频", systemImage: "plus")
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                    .background(NagiStyle.accent, in: RoundedRectangle(cornerRadius: 13))
                    .foregroundStyle(NagiStyle.background)
            }
            .disabled(library.isImporting)
            .padding(.top, 6)
            Spacer()
            storageNote
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity)
    }

    private var videoList: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                HStack {
                    Text(library.showingPrivate ? "私密视频" : "我的视频")
                        .font(.title3.weight(.medium))
                    Spacer()
                    Text("\(library.displayedVideos.count) 个视频")
                        .font(.caption)
                        .foregroundStyle(NagiStyle.secondary)
                }
                .padding(.bottom, 10)

                ForEach(library.displayedVideos) { video in
                    SwipeVideoRow(video: video, progress: library.history.fraction(for: video), openRow: $openRow) {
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
                    Divider().overlay(.white.opacity(0.025))
                }
                storageNote.padding(.top, 22)
            }
            .padding(.horizontal, 24)
        }
        .refreshable { await library.refresh() }
    }

    private func requestPrivate() {
        if library.vault.isUnlocked { Task { await library.openPrivate() } }
        else { accessSucceeded = false; accessPurpose = .unlock }
    }

    private func finishAccess() {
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

    private var storageNote: some View {
        Label(library.showingPrivate ? "私密视频不显示在「文件」App 中" : "左滑视频可设为私密或删除", systemImage: library.showingPrivate ? "lock.shield" : "hand.draw")
            .font(.caption2)
            .foregroundStyle(NagiStyle.secondary)
            .padding(.bottom, 24)
    }
}

#Preview {
    LibraryView()
        .preferredColorScheme(.dark)
        .tint(NagiStyle.accent)
}
