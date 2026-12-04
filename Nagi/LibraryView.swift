import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(NagiTheme.self) private var theme
    let library: LibraryModel
    let tabs: BrowserTabsModel
    var isActive = true
    var onOpenBrowser: () -> Void = {}
    var onOpenBrowserURL: (URL) -> Void = { _ in }
    var onNewBrowserTab: () -> Void = {}

    @State private var pendingPresentationAction: (() -> Void)?
    private var hubCategory: HubCategory { library.hubCategory }
    @State private var mangaPresentation: MangaRoute?
    private var showingMangaLibrary: Bool { mangaPresentation != nil }
    @State private var showingImporter = false
    @State private var showingSettings = false
    @State private var showingSearch = false
    @State private var showingStage = false
    @State private var omniCollapsed = false
    @State private var lastScrollY: CGFloat = 0
    @State private var accessPurpose: PrivateAccessPurpose?
    @State private var accessSucceeded = false
    @State private var pendingMove: VideoFile?
    @State private var pendingMangaMove: UUID?
    @State private var pendingOnlineMove: UUID?
    @State private var pendingTrash = false

    private var currentCategory: HubCategory { hubCategory }

    private var accessibleMangaChapters: [MangaChapter] {
        library.manga.items(privateSpace: library.showingPrivate, unlocked: library.vault.isUnlocked)
    }

    private var mangaSeriesCount: Int {
        Set(accessibleMangaChapters.map { $0.book + "·" + ($0.pageURL.host ?? "") }).count
    }

    private var fragmentCount: Int {
        let local = library.showingPrivate ? library.displayedVideos : library.videos
        let remote = library.online.items(privateSpace: library.showingPrivate, unlocked: library.vault.isUnlocked)
        let allowed = !library.showingPrivate || library.vault.isUnlocked
        let localCount = local.reduce(0) { $0 + library.timepoints.points(key: $1.timepointKey, allowed: allowed).count }
        let remoteCount = remote.reduce(0) { $0 + library.timepoints.points(key: $1.timepointKey, allowed: allowed).count }
        return localCount + remoteCount
    }

    private var resumeTarget: HubResumeTarget? {
        HubResumeTarget.resolve(
            category: .all,
            localVideos: library.displayedVideos,
            onlineVideos: library.displayedOnlineVideos,
            mangaChapters: accessibleMangaChapters,
            historyFraction: { library.history.fraction(for: $0) }
        )
    }

    private var stageCount: Int {
        tabs.session.tabs.count + (library.miniPlayer != nil ? 1 : 0) + (library.stageReadingID.flatMap { library.manga.item($0, unlocked: library.vault.isUnlocked) } != nil ? 1 : 0)
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [theme.mood.ambientGlow, .clear],
                        center: .center,
                        startRadius: 10,
                        endRadius: 180
                    )
                )
                .frame(width: 340, height: 340)
                .offset(x: 90, y: -110)
                .allowsHitTesting(false)

            VStack(spacing: 0) {

                mainContent
            }
        }
        .background(NagiStyle.background)
        .overlay(alignment: .top) { NagiFeedbackView(feedback: library.feedback) }
        .overlay(alignment: .bottom) {
            VStack(spacing: 8) {
                CollectionUndoView()
                if library.isImporting {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("导入中…").font(.footnote)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.horizontal, 20)
                    .accessibilityElement(children: .combine)
                }

                if !(library.showingManga && library.mangaDetailOpen) {
                    ArcOmniBar(
                        stageCount: stageCount,
                        collapsed: omniCollapsed,
                        onOpenStage: { showingStage = true },
                        onOpenSearch: { showingSearch = true },
                        onImportVideo: { showingImporter = true },
                        onOpenBrowser: onOpenBrowser,
                        onNewBrowserTab: onNewBrowserTab,
                        onOpenFragments: { selectCategory(.fragments) },
                        onOpenTrash: openTrash, onOpenSettings: { showingSettings = true }
                    )
                    .padding(.bottom, 6)
                }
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
            library.playbackDismissedID = UUID()
            if library.pendingOnlineFailureID == nil && library.sourceRefreshRequest == nil && library.failedOnlineID == nil { library.selectedTimepoint = nil }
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
        .fullScreenCover(isPresented: $showingStage, onDismiss: completePresentationAction) {
            StageOverviewView(
                tabs: tabs,
                library: library,
                onSelectTab: { id in
                    pendingPresentationAction = { tabs.select(id); onOpenBrowser() }
                },
                onNewTab: {
                    pendingPresentationAction = { onNewBrowserTab(); onOpenBrowser() }
                },
                onReadManga: { id in pendingPresentationAction = { openMangaReader(id) } },
                onExpandMiniPlayer: {
                    pendingPresentationAction = { library.expandMiniPlayer() }
                }
            )
        }
        .fullScreenCover(isPresented: $showingSearch, onDismiss: completePresentationAction) {
            OmniCommandSheet(
                library: library, tabs: tabs,
                onActivate: { result in pendingPresentationAction = { activateSearch(result) } },
                onOpenBrowserURL: { url in pendingPresentationAction = { onOpenBrowserURL(url) } },
                onOpenBrowserHome: { pendingPresentationAction = onOpenBrowser },
                onOpenFragments: { pendingPresentationAction = { selectCategory(.fragments) } },
                onImport: { pendingPresentationAction = { showingImporter = true } },
                onOpenSettings: { pendingPresentationAction = { showingSettings = true } }
            )
        }

        .fullScreenCover(item: $mangaPresentation, onDismiss: completePresentationAction) { route in
            MangaCollectionView(store: library.manga, library: library, onSource: { url in
                pendingPresentationAction = { library.mangaSourceURL = url; onOpenBrowser() }
                mangaPresentation = nil
            }, onEnablePrivate: { id in
                pendingPresentationAction = {
                    pendingMangaMove = id; accessSucceeded = false
                    accessPurpose = library.vault.hasPIN ? .enable : .setup
                }
                mangaPresentation = nil
            }, initialRoute: route)
        }
        .onChange(of: library.mangaReadingID) { _, id in
            if let id, !showingMangaLibrary { openMangaReader(id) }
        }
        .sheet(isPresented: $showingSettings) { SettingsView(library: library) }
        .sheet(item: $accessPurpose, onDismiss: finishAccess) { purpose in
            PrivateAccessView(vault: library.vault, purpose: purpose) { accessSucceeded = true }
        }
        .background(ShakeDetector(onShake: shake).frame(width: 0, height: 0))
        .overlay {
            if scenePhase != .active && (library.showingPrivate || library.currentVideo?.isPrivate == true || library.onlineSession?.source.isPrivate == true) {
                NagiStyle.background.ignoresSafeArea()
                    .overlay(NagiIconView(.lock, size: 34).foregroundStyle(theme.mood.accent))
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
            Button("取消", role: .cancel) { library.failedOnlineID = nil; library.selectedTimepoint = nil }
        } message: { Text("链接可能已失效、需要登录或网络暂不可用。收藏记录仍然保留。") }
    }

    private var mainContent: some View {
        ScrollView {
            VStack(spacing: 0) {
                    NagiHubHeader(
                        showingPrivate: library.showingPrivate,
                        vaultEnabled: library.vault.enabled,
                        vaultEntryVisible: library.vault.entryVisible,
                        onExitPrivate: { library.showingPrivate = false },
                        onRequestPrivate: requestPrivate,
                        onOpenFragments: { selectCategory(.fragments) },
                        onImport: { showingImporter = true },
                        onOpenTrash: openTrash,
                        onOpenSettings: { showingSettings = true }
                    )

                    NagiFilterPills(
                        categories: HubCategory.visibleCases(privateSpace: library.showingPrivate),
                        selected: [.local, .online, .fragments].contains(currentCategory) ? .media : currentCategory,
                        showingPrivate: library.showingPrivate,
                        onSelect: selectCategory
                    )
                if currentCategory == .all {
                    NagiBentoFocusRow(resumeTarget: resumeTarget, fragmentCount: fragmentCount,
                        videoCount: library.displayedVideos.count + library.displayedOnlineVideos.count,
                        mangaSeriesCount: mangaSeriesCount, isImporting: library.isImporting,
                        onResume: resumeAction, onOpenFragments: { selectCategory(.fragments) },
                        onOpenBrowser: onOpenBrowser, onImport: { showingImporter = true })
                }
                if currentCategory == .media {
                    HStack(spacing: 7) {
                        ForEach(HubMediaFilter.allCases) { filter in
                            Button { library.mediaFilter = filter } label: {
                                Text(filter.title).font(.system(size: 13, weight: library.mediaFilter == filter ? .semibold : .regular))
                                    .padding(.horizontal, 15).frame(minHeight: 44)
                                    .foregroundStyle(library.mediaFilter == filter ? NagiStyle.primaryText : NagiStyle.secondary)
                                    .background(library.mediaFilter == filter ? NagiMood.coral.pillBackground : .clear, in: RoundedRectangle(cornerRadius: 14))
                            }.buttonStyle(NagiPressStyle()).accessibilityAddTraits(library.mediaFilter == filter ? .isSelected : [])
                        }
                        Spacer(minLength: 0)
                    }.padding(.horizontal, 18).padding(.bottom, 18)
                }
                HubCollectionWall(library: library, tabs: tabs, category: currentCategory,
                    onManga: openMangaReader,
                    onBrowseManga: { chapter in
                        mangaPresentation = .chapters(chapter.book + " · " + (chapter.pageURL.host ?? ""))
                    },
                    onWeb: onOpenBrowserURL,
                    onMoveLocal: { video in
                        if library.vault.enabled { Task { await library.move(video) } }
                        else { pendingMove = video; accessSucceeded = false; accessPurpose = library.vault.hasPIN ? .enable : .setup }
                    }, onMoveOnline: { id in
                        if library.vault.enabled { library.moveOnline(id) }
                        else { pendingOnlineMove = id; accessSucceeded = false; accessPurpose = library.vault.hasPIN ? .enable : .setup }
                    })
            }.padding(.bottom, 118)
        }
        .modifier(HubScrollObservation(onOffset: updateOmniCollapse))
        .refreshable { await library.refresh() }
    }

    private func completePresentationAction() {
        let action = pendingPresentationAction
        pendingPresentationAction = nil
        action?()
    }

    private func activateSearch(_ result: OmniSearchResult) {
        switch result {
        case .localVideo(let video): library.selectedTimepoint = nil; library.currentVideo = video
        case .onlineVideo(let video): library.selectedTimepoint = nil; library.playOnline(video.id)
        case .manga(let chapter): openMangaReader(chapter.id)
        case .bookmark(let bookmark): onOpenBrowserURL(bookmark.url)
        case .webDestination(_, let url): onOpenBrowserURL(url)
        }
    }

    private func selectCategory(_ category: HubCategory) {
        library.hubCategory = [.local, .online, .fragments].contains(category) ? .media : category
        switch category {
        case .local: library.mediaFilter = .local
        case .online: library.mediaFilter = .online
        case .fragments: library.mediaFilter = .fragments
        default: break
        }
        switch category {
        case .all, .media, .web:
            library.showingManga = false
        case .local:
            library.showingManga = false
            if !library.showingPrivate {
                library.showingOnline = false
                UserDefaults.standard.set(0, forKey: "library.category")
            }
        case .online:
            library.showingManga = false
            if !library.showingPrivate {
                library.showingOnline = true
                UserDefaults.standard.set(1, forKey: "library.category")
            }
        case .manga:
            library.showingManga = true
            if !library.showingPrivate {
                UserDefaults.standard.set(2, forKey: "library.category")
            }
        case .fragments:
            break
        }
        omniCollapsed = false
    }

    private func openMangaReader(_ id: UUID) {
        guard library.manga.item(id, unlocked: library.vault.isUnlocked) != nil else { return }
        library.mangaReadingID = nil
        mangaPresentation = .reader(id)
    }

    private func resumeAction(_ target: HubResumeTarget) {
        switch target {
        case .local(let video, _):
            library.selectedTimepoint = nil
            library.currentVideo = video
        case .online(let video):
            library.selectedTimepoint = nil
            library.playOnline(video.id)
        case .manga(let chapter, _):
            openMangaReader(chapter.id)
        }
    }

    private func updateOmniCollapse(offset: CGFloat) {
        let delta = offset - lastScrollY
        guard abs(delta) >= 6 || offset >= -20 else { return }
        lastScrollY = offset
        let shouldCollapse: Bool
        if offset < -40 && delta < -2 { shouldCollapse = true }
        else if delta > 4 || offset >= -12 { shouldCollapse = false }
        else { return }
        guard shouldCollapse != omniCollapsed else { return }
        if reduceMotion { omniCollapsed = shouldCollapse }
        else { withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { omniCollapsed = shouldCollapse } }
    }

    private func openTrash() {
        pendingTrash = true
        accessSucceeded = false
        accessPurpose = library.vault.hasPIN ? .trashUnlock : .trashSetup
    }

    private func resumePrivatePlaybackIfNeeded() {
        guard isActive, scenePhase == .active, library.suspendedPrivateVideo != nil || library.suspendedOnlineID != nil else { return }
        accessSucceeded = false
        accessPurpose = .unlock
    }

    private func requestPrivate() {
        if library.vault.isUnlocked { Task { await library.openPrivate() } }
        else { accessSucceeded = false; accessPurpose = library.vault.enabled ? .unlock : library.vault.hasPIN ? .enable : .setup }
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
    LibraryView(library: LibraryModel(), tabs: BrowserTabsModel())
        .environment(NagiTheme())
}
