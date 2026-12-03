import SwiftUI
import WebKit

private enum BrowserDestination: Hashable { case bookmarks, history, settings }
private enum BrowserMenuAction { case home, bookmark, shortcut, bookmarks, history, settings, manga, refresh }

struct BookmarkDraft: Identifiable {
    let id = UUID()
    let url: URL
    var title: String
    var isShortcut: Bool
}

struct BrowserView: View {
    @Environment(LibraryModel.self) private var library
    @State private var mangaDraft: MangaDiscovery?
    @State private var scanningManga = false
    @State private var mangaTask: Task<Void, Never>?
    @State private var mangaSavedID: UUID?
    @State private var mangaReadID: UUID?
    let browser: BrowserModel
    let onlineVideos: OnlineVideoStore
    let tabCount: Int
    var onOpenFromHome: ((URL) -> Void)?
    var onNewTab: () -> Void
    var onShowTabs: () -> Void
    var onOpenVideos: () -> Void = {}
    var hasPlayback = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var addressState = BrowserAddressBarState()
    @State private var path: [BrowserDestination] = []
    @State private var showingMenu = false
    @State private var pendingMenuAction: BrowserMenuAction?
    @State private var pendingBookmarkDeletion: BrowserBookmark?
    @FocusState private var editingAddress: Bool

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                if let title = browser.sourceRefreshTitle {
                    HStack(spacing: 8) {
                        Button { browser.onCancelSourceRefresh?() } label: {
                            NagiIconView(.chevronLeft).frame(width: 44, height: 44)
                        }.accessibilityLabel("取消刷新并返回收藏")
                        Text(title).font(.subheadline.weight(.medium)).lineLimit(1)
                        Spacer()
                    }.padding(.horizontal, 12)
                }
                if !browser.showingHome {
                    addressBar
                    ProgressView(value: browser.progress)
                        .tint(NagiStyle.accent).frame(height: 2)
                        .opacity(browser.isLoading ? 1 : 0)
                }
                ZStack {
                    BrowserSurface(webView: browser.webView)
                        .opacity(browser.showingHome ? 0 : 1)
                        .allowsHitTesting(!browser.showingHome)
                        .accessibilityHidden(browser.showingHome)
                    if browser.showingHome { home }
                    else if browser.loadFailed {
                        VStack(spacing: 16) {
                            NagiIconView(.wifiOff, size: 34)
                            Text("网页无法打开").font(.headline)
                            Button("重试") { browser.reload() }.buttonStyle(.bordered)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(NagiStyle.background)
                    }
                }
                .overlay(alignment: .top) {
                    if let blocked = browser.blockedNavigation, !browser.showingHome {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("已阻止跳转").font(.footnote)
                                Text(blocked.url.host ?? "").font(.caption).foregroundStyle(NagiStyle.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            Button("打开") { browser.openBlockedNavigation(blocked.id) }
                                .font(.subheadline).frame(minHeight: 44)
                            Button { browser.dismissBlockedNavigation(blocked.id) } label: {
                                NagiIconView(.close, size: 12).frame(width: 44, height: 44)
                            }.accessibilityLabel("关闭跳转提示")
                        }
                        .padding(.leading, 16).padding(.trailing, 4)
                        .background(NagiStyle.surface, in: RoundedRectangle(cornerRadius: 14)).padding(8)
                    } else if let notice = browser.navigationNotice, !browser.showingHome {
                        Text(notice).font(.footnote).multilineTextAlignment(.center)
                            .padding(.horizontal, 16).padding(.vertical, 10)
                            .background(NagiStyle.surface, in: Capsule())
                            .padding(8).allowsHitTesting(false)
                    }
                }
                navigationBar
            }
            .background(NagiStyle.background)
            .toolbar(.hidden, for: .navigationBar)
            .alert("删除这条收藏？", isPresented: Binding(get: { pendingBookmarkDeletion != nil }, set: {
                if !$0 { pendingBookmarkDeletion = nil }
            }), presenting: pendingBookmarkDeletion) { bookmark in
                Button("取消", role: .cancel) { pendingBookmarkDeletion = nil }
                Button("删除收藏", role: .destructive) {
                    pendingBookmarkDeletion = nil
                    perform { try browser.store.deleteBookmark(id: bookmark.id) }
                }
            } message: { bookmark in Text(bookmark.title) }
            .navigationDestination(for: BrowserDestination.self) { destination in
                Group {
                    switch destination {
                    case .bookmarks:
                        BrowserCollectionView(store: browser.store, showingHistory: false) { url in
                            path.removeAll()
                            open(url)
                        }
                    case .history:
                        BrowserCollectionView(store: browser.store, showingHistory: true) { url in
                            path.removeAll()
                            open(url)
                        }
                    case .settings:
                        BrowserSettingsView(store: browser.store)
                    }
                }
                .toolbar(.visible, for: .navigationBar)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if browser.videoAnalysis == nil { SavedVideoPromptView(browser: browser) }
        }
        .onChange(of: browser.addressURL) { _, _ in synchronizeAddress() }
        .onChange(of: browser.showingHome) { _, home in
            if home { editingAddress = false }
            synchronizeAddress()
        }
        .onChange(of: editingAddress) { _, editing in
            if !editing && !browser.showingHome { synchronizeAddress() }
        }
        .onAppear { synchronizeAddress() }
        .task(id: browser.navigationNotice) {
            guard browser.navigationNotice != nil else { return }
            do {
                try await Task.sleep(for: .seconds(3))
                browser.navigationNotice = nil
            } catch { }
        }
        .task(id: browser.blockedNavigation?.id) {
            guard let id = browser.blockedNavigation?.id else { return }
            do {
                try await Task.sleep(for: .seconds(6))
                browser.dismissBlockedNavigation(id)
            } catch { }
        }
        .sheet(item: $mangaDraft, onDismiss: {
            if let id = mangaReadID {
                mangaReadID = nil
                library.showingManga = true
                library.showingPrivate = false
                library.mangaReadingID = id
                onOpenVideos()
            }
        }) { draft in
            MangaPreviewView(draft: draft, store: library.manga, onRead: { mangaReadID = $0 }, onSaved: { mangaSavedID = $0 })
        }
        .overlay(alignment: .bottom) {
            if let id = mangaSavedID, mangaDraft == nil {
                HStack {
                    Text("已收藏")
                    Spacer()
                    Button("阅读") {
                        mangaSavedID = nil
                        library.showingManga = true
                        library.showingPrivate = false
                        library.mangaReadingID = id
                        onOpenVideos()
                    }
                }
                .padding(16).background(NagiStyle.surface, in: RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 16).padding(.bottom, 70)
            }
        }
        .task(id: mangaSavedID) {
            guard let id = mangaSavedID else { return }
            do { try await Task.sleep(for: .seconds(5)); if mangaSavedID == id { mangaSavedID = nil } } catch {}
        }
        .onChange(of: browser.url) { _, _ in mangaTask?.cancel(); scanningManga = false; mangaSavedID = nil }
        .onDisappear { mangaTask?.cancel(); scanningManga = false }
        .overlay {
            if scanningManga {
                ProgressView("识别章节中…").padding(20).background(NagiStyle.surface, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .sheet(isPresented: $showingMenu, onDismiss: performMenuAction) {
            browserMenu
                .presentationDetents([.height(230)])
                .presentationDragIndicator(.visible)
                .presentationBackground(NagiStyle.surface)
                .preferredColorScheme(.dark)
        }
        .sheet(item: Binding(get: { browser.videoAnalysis }, set: {
            if $0 == nil && browser.videoAnalysis != nil { browser.dismissVideoAnalysis() }
        }), onDismiss: { browser.videoAnalysisDidDismiss() }) { _ in
            WebVideoAnalysisView(browser: browser, store: onlineVideos)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationBackground(NagiStyle.surface)
                .preferredColorScheme(.dark)
        }
        .alert("浏览器", isPresented: Binding(get: { browser.alertMessage != nil }, set: { if !$0 { browser.alertMessage = nil } })) {
            Button("知道了", role: .cancel) { browser.alertMessage = nil }
        } message: { Text(browser.alertMessage ?? "") }
    }

    private var addressInput: some View {
        HStack(spacing: 8) {
            NagiIconView(!browser.showingHome && !editingAddress && browser.url?.scheme == "https" ? .lock : .search)
                .foregroundStyle(NagiStyle.secondary).accessibilityHidden(true)
            TextField("Google 搜索或输入网址", text: $addressState.text)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .keyboardType(.webSearch).submitLabel(.search).focused($editingAddress)
                .accessibilityLabel("搜索或输入网址")
                .onSubmit {
                    guard let url = BrowserAddress.destination(from: addressState.text) else { return }
                    open(url)
                }
            if editingAddress && (!addressState.text.isEmpty || addressState.canUndoClear) {
                Button {
                    if addressState.canUndoClear { addressState.undoClear() }
                    else { addressState.clear(isEditing: editingAddress) }
                } label: {
                    NagiIconView(addressState.canUndoClear ? .undo : .circleX)
                        .frame(width: 44, height: 44)
                }
                .foregroundStyle(NagiStyle.secondary)
                .accessibilityLabel(addressState.canUndoClear ? "撤销清除" : "清除输入")
            }
        }
        .padding(.leading, 14).padding(.trailing, 8)
        .frame(minHeight: 52)
        .background(NagiStyle.surface, in: RoundedRectangle(cornerRadius: 16))
    }

    private var addressBar: some View {
        HStack(spacing: 8) {
            addressInput
            videoEntry

        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    private func synchronizeAddress() {
        addressState.update(pageURL: browser.addressURL, showingHome: browser.showingHome, isEditing: editingAddress)
    }

    private var home: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 30) {
                    addressInput
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 24) {
                        ForEach(browser.store.shortcuts) { bookmark in
                            Button { open(bookmark.url) } label: {
                                VStack(spacing: 9) {
                                    WebsiteIconView(title: bookmark.title, data: browser.store.iconData(for: bookmark), size: 52)
                                    Text(bookmark.title).font(.caption).lineLimit(1)
                                        .foregroundStyle(.white)
                                }.frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("打开快捷入口：\(bookmark.title)")
                            .contextMenu {
                                Button {
                                    perform { try browser.store.setShortcut(id: bookmark.id, enabled: false) }
                                } label: {
                                    NagiIconLabel(title: "从快捷入口移除", icon: .circleMinus)
                                }
                            }
                        }
                        Button { editingAddress = false; path.append(.bookmarks) } label: {
                            VStack(spacing: 9) {
                                NagiIconView(.folder, size: 25)
                                    .frame(width: 52, height: 52)
                                    .background(NagiStyle.surface, in: RoundedRectangle(cornerRadius: 14))
                                Text("收藏夹").font(.caption)
                            }.frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.plain).foregroundStyle(.white)
                        .accessibilityLabel("收藏夹")
                    }
                }
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity, minHeight: max(0, geometry.size.height - 48))
                .padding(.vertical, 24)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(NagiStyle.background)
        .overlay(alignment: .topTrailing) { videoEntry.padding(.trailing, 16).padding(.top, 8) }
    }

    private var videoEntry: some View {
        Button { editingAddress = false; onOpenVideos() } label: {
            NagiIconView(hasPlayback ? .pictureInPicture : .squarePlay, size: 23)
                .frame(width: 44, height: 44)
                .overlay(alignment: .topTrailing) {
                    if hasPlayback { Circle().fill(NagiStyle.accent).frame(width: 5, height: 5).padding(6) }
                }
        }
        .foregroundStyle(hasPlayback ? NagiStyle.accent : .white)
        .accessibilityLabel(hasPlayback ? "回到播放器" : "打开在线收藏")
    }

    private var navigationBar: some View {
        HStack(spacing: 0) {
            toolbarButton(.chevronLeft, width: 11, height: 20, label: "后退") { browser.goBack() }
                .disabled(!canNavigateBack)
                .frame(maxWidth: .infinity)
            toolbarButton(.chevronRight, width: 11, height: 20, label: "前进") { browser.goForward() }
                .disabled(!browser.canGoForward || browser.showingHome)
                .frame(maxWidth: .infinity)
            Button(action: onShowTabs) {
                ZStack {
                    RoundedRectangle(cornerRadius: 4.5).strokeBorder(lineWidth: 1.5)
                        .frame(width: 22, height: 23)
                    Text("\(tabCount)").font(.system(size: 11, weight: .medium)).monospacedDigit()
                }
                .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("查看 \(tabCount) 个标签页")
            .frame(maxWidth: .infinity)
            Button { editingAddress = false; browser.openVideoAnalysis() } label: {
                ZStack {
                    NagiIconView(.scan, size: 24)
                    NagiIconView(.play, size: 9)
                }.frame(width: 24, height: 24)
                .frame(width: 44, height: 44).contentShape(Rectangle())
                .foregroundStyle(browser.hasVideoCandidate ? NagiStyle.accent : Color.white)
            }
            .disabled(browser.showingHome || browser.isLoading || browser.isPreparingNativePlayback)
            .accessibilityLabel("分析网页视频")
            .frame(maxWidth: .infinity)
            toolbarButton(.menu, width: 22, height: 16, label: "打开浏览器菜单") {
                editingAddress = false
                showingMenu = true
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .frame(height: 56).padding(.horizontal, 6)
        .background(NagiStyle.background)
        .overlay(alignment: .top) { Divider().opacity(0.5) }
    }

    private var canNavigateBack: Bool {
        browser.showingHome ? browser.hasPage : browser.canGoBack
    }

    private func toolbarIcon(_ icon: NagiIcon, width: CGFloat, height: CGFloat) -> some View {
        NagiIconView(icon, width: width, height: height)
            .frame(width: 24, height: 24)
            .accessibilityHidden(true)
    }

    private func toolbarButton(_ icon: NagiIcon, width: CGFloat, height: CGFloat, label: String,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            toolbarIcon(icon, width: width, height: height)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }

    private var currentBookmark: BrowserBookmark? {
        guard !browser.showingHome, let url = browser.url else { return nil }
        return browser.store.bookmark(for: url)
    }

    private var browserMenu: some View {
        let hasCurrentPage = !browser.showingHome && browser.url != nil
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 4), count: 4), spacing: 12) {
            menuButton(.house, title: "主页", label: "回到主页", action: .home).disabled(!hasCurrentPage)
            menuButton(.star,
                       title: currentBookmark == nil ? "收藏网页" : "取消收藏",
                       label: currentBookmark == nil ? "收藏当前网页" : "取消收藏", action: .bookmark,
                       isActive: currentBookmark != nil)
                .disabled(!hasCurrentPage)
            menuButton(.bookmark,
                       title: currentBookmark?.isShortcut == true ? "移除快捷" : "快捷入口",
                       label: currentBookmark?.isShortcut == true ? "移除快捷入口" : "设为快捷入口", action: .shortcut,
                       isActive: currentBookmark?.isShortcut == true)
                .disabled(!hasCurrentPage)
            menuButton(.folder, label: "收藏夹", action: .bookmarks)
            menuButton(.history, label: "历史记录", action: .history)
            menuButton(.refresh, label: "刷新", action: .refresh).disabled(!hasCurrentPage)
            menuButton(.settings, label: "设置", action: .settings)
            menuButton(.image, label: "收藏漫画", action: .manga).disabled(!hasCurrentPage || scanningManga)
        }
        .padding(.horizontal, 8).padding(.top, 20).padding(.bottom, 8)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func menuButton(_ icon: NagiIcon, title: String? = nil, label: String,
                            action: BrowserMenuAction, isActive: Bool = false) -> some View {
        Button {
            pendingMenuAction = action
            showingMenu = false
        } label: {
            VStack(spacing: 12) {
                NagiIconView(icon, size: 22).frame(height: 26)
                Text(title ?? label).font(.caption).minimumScaleFactor(0.85).multilineTextAlignment(.center)
                    .lineLimit(2).frame(height: 34, alignment: .top)
            }
            .frame(maxWidth: .infinity, minHeight: 76)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(isActive ? NagiStyle.accent : .white)
        .modifier(BrowserMenuAvailability())
        .accessibilityLabel(label)
    }

    private func performMenuAction() {
        guard let action = pendingMenuAction else { return }
        pendingMenuAction = nil
        switch action {
        case .manga:
            mangaTask?.cancel()
            scanningManga = true
            mangaTask = Task {
                defer { scanningManga = false }
                do {
                    let result = try await MangaScanner.scan(browser.webView)
                    try Task.checkCancellation()
                    mangaDraft = result
                } catch {
                    if !Task.isCancelled { browser.navigationNotice = "未能识别章节，请等待网页图片加载后重试。" }
                }
            }
        case .refresh: browser.reload()
        case .home: browser.goHome(); editingAddress = false
        case .bookmarks: path.append(.bookmarks)
        case .history: path.append(.history)
        case .settings: path.append(.settings)
        case .bookmark:
            guard !browser.showingHome, let url = browser.url else { return }
            if let bookmark = browser.store.bookmark(for: url) {
                pendingBookmarkDeletion = bookmark
            } else {
                perform { try browser.store.saveBookmark(url: url, title: browser.title, isShortcut: false) }
                browser.refreshBookmarkIcon()
            }
        case .shortcut:
            guard !browser.showingHome, let url = browser.url else { return }
            perform {
                if let bookmark = browser.store.bookmark(for: url) {
                    try browser.store.setShortcut(id: bookmark.id, enabled: !bookmark.isShortcut)
                } else { try browser.store.saveBookmark(url: url, title: browser.title, isShortcut: true) }
            }
            browser.refreshBookmarkIcon()
        }
    }

    private func open(_ url: URL) {
        editingAddress = false
        addressState.text = url.absoluteString
        if let onOpenFromHome { onOpenFromHome(url) }
        else { browser.open(url) }
    }
    private func perform(_ action: () throws -> Void) {
        do { try action() } catch { browser.alertMessage = "无法保存更改，请稍后重试。" }
    }
    private func browserButton(_ icon: NagiIcon, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { NagiIconView(icon).frame(width: 44, height: 44) }
            .accessibilityLabel(label)
    }
}

private struct BrowserSurface: UIViewRepresentable {
    let webView: WKWebView
    func makeCoordinator() -> Coordinator { Coordinator(webView) }
    func makeUIView(context: Context) -> WKWebView {
        webView.scrollView.alwaysBounceVertical = true
        let control = UIRefreshControl()
        control.addTarget(context.coordinator, action: #selector(Coordinator.refresh), for: .valueChanged)
        webView.scrollView.refreshControl = control
        return webView
    }
    func updateUIView(_ view: WKWebView, context: Context) {
        if !view.isLoading { view.scrollView.refreshControl?.endRefreshing() }
    }
    final class Coordinator: NSObject {
        weak var webView: WKWebView?
        init(_ view: WKWebView) { webView = view }
        @objc func refresh() { webView?.reload() }
    }
}

private struct BrowserMenuAvailability: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    func body(content: Content) -> some View {
        content.opacity(isEnabled ? 1 : 0.4)
    }
}
