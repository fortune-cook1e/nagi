import SwiftUI
import WebKit

private enum BrowserDestination: Hashable { case bookmarks, history, settings }
private enum BrowserMenuAction { case home, bookmark, shortcut, bookmarks, history, settings }

struct BookmarkDraft: Identifiable {
    let id = UUID()
    let url: URL
    var title: String
    var isShortcut: Bool
}

struct BrowserView: View {
    let browser: BrowserModel
    let onlineVideos: OnlineVideoStore
    let tabCount: Int
    var onNewTab: () -> Void
    var onShowTabs: () -> Void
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
                            Image(systemName: "chevron.left").frame(width: 44, height: 44)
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
                            Image(systemName: "wifi.exclamationmark").font(.largeTitle)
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
                                Image(systemName: "xmark").font(.caption).frame(width: 44, height: 44)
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
                if !browser.toolbarsCollapsed {
                    navigationBar.transition(.move(edge: .bottom))
                }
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
        .sheet(isPresented: $showingMenu, onDismiss: performMenuAction) {
            browserMenu
                .presentationDetents([.height(126)])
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
            Image(systemName: !browser.showingHome && !editingAddress && browser.url?.scheme == "https" ? "lock" : "magnifyingglass")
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
                    Image(systemName: addressState.canUndoClear ? "arrow.uturn.backward" : "xmark.circle.fill")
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
            if addressState.showsRefresh && browser.hasPage && !editingAddress {
                browserButton(browser.isLoading ? "xmark" : "arrow.clockwise", label: browser.isLoading ? "停止加载" : "刷新网页") {
                    if browser.isLoading { browser.stop() } else { browser.reload() }
                }
                .background(NagiStyle.surface, in: RoundedRectangle(cornerRadius: 12))
            }
            browserButton(browser.toolbarsCollapsed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                          label: browser.toolbarsCollapsed ? "显示底部工具栏" : "收起底部工具栏") {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { browser.toggleToolbars() }
            }
            .background(NagiStyle.surface, in: RoundedRectangle(cornerRadius: 12))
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
                                Button("从快捷入口移除", systemImage: "minus.circle") {
                                    perform { try browser.store.setShortcut(id: bookmark.id, enabled: false) }
                                }
                            }
                        }
                        Button { editingAddress = false; path.append(.bookmarks) } label: {
                            VStack(spacing: 9) {
                                Image(systemName: "folder")
                                    .font(.system(size: 25, weight: .regular))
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
    }

    private var navigationBar: some View {
        // Seven equal slots keep + centered. The empty slot separates navigation
        // from page actions, without stretching the two groups independently.
        HStack(spacing: 0) {
            toolbarButton("chevron.left", width: 11, height: 20, label: "后退") { browser.goBack() }
                .disabled(!canNavigateBack)
                .frame(maxWidth: .infinity)
            toolbarButton("chevron.right", width: 11, height: 20, label: "前进") { browser.goForward() }
                .disabled(!browser.canGoForward || browser.showingHome)
                .frame(maxWidth: .infinity)
            Color.clear.frame(width: 44, height: 44)
                .frame(maxWidth: .infinity).accessibilityHidden(true)
            toolbarButton("plus", width: 22, height: 22, label: "新建标签页") { editingAddress = false; onNewTab() }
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
                    Image(systemName: "viewfinder").font(.system(size: 24, weight: .regular))
                    Image(systemName: "play.fill").font(.system(size: 9))
                }.frame(width: 24, height: 24)
                .frame(width: 44, height: 44).contentShape(Rectangle())
                .foregroundStyle(browser.hasVideoCandidate ? NagiStyle.accent : Color.white)
            }
            .disabled(browser.showingHome || browser.isLoading || browser.isPreparingNativePlayback)
            .accessibilityLabel("分析网页视频")
            .frame(maxWidth: .infinity)
            toolbarButton("line.3.horizontal", width: 22, height: 16, label: "打开浏览器菜单") {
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

    private func toolbarIcon(_ name: String, width: CGFloat, height: CGFloat) -> some View {
        Image(systemName: name).resizable().scaledToFit()
            .fontWeight(.regular).symbolRenderingMode(.monochrome)
            .frame(width: width, height: height)
            .frame(width: 24, height: 24)
            .accessibilityHidden(true)
    }

    private func toolbarButton(_ icon: String, width: CGFloat, height: CGFloat, label: String,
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
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 4), count: 6), spacing: 0) {
            menuButton("house", title: "主页", label: "回到主页", action: .home).disabled(!hasCurrentPage)
            menuButton(currentBookmark == nil ? "star" : "star.fill",
                       title: currentBookmark == nil ? "收藏网页" : "取消收藏",
                       label: currentBookmark == nil ? "收藏当前网页" : "取消收藏", action: .bookmark)
                .disabled(!hasCurrentPage)
            menuButton(currentBookmark?.isShortcut == true ? "bookmark.fill" : "bookmark",
                       title: currentBookmark?.isShortcut == true ? "移除快捷" : "快捷入口",
                       label: currentBookmark?.isShortcut == true ? "移除快捷入口" : "设为快捷入口", action: .shortcut)
                .disabled(!hasCurrentPage)
            menuButton("folder", label: "收藏夹", action: .bookmarks)
            menuButton("clock.arrow.circlepath", label: "历史记录", action: .history)
            menuButton("gearshape", label: "设置", action: .settings)
        }
        .padding(.horizontal, 8).padding(.top, 20).padding(.bottom, 8)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func menuButton(_ icon: String, title: String? = nil, label: String, action: BrowserMenuAction) -> some View {
        Button {
            pendingMenuAction = action
            showingMenu = false
        } label: {
            VStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 22, weight: .regular))
                    .frame(height: 26)
                Text(title ?? label).font(.caption).minimumScaleFactor(0.85).multilineTextAlignment(.center)
                    .lineLimit(2).frame(height: 34, alignment: .top)
            }
            .frame(maxWidth: .infinity, minHeight: 76)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .modifier(BrowserMenuAvailability())
        .accessibilityLabel(label)
    }

    private func performMenuAction() {
        guard let action = pendingMenuAction else { return }
        pendingMenuAction = nil
        switch action {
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
        browser.open(url)
    }
    private func perform(_ action: () throws -> Void) {
        do { try action() } catch { browser.alertMessage = "无法保存更改，请稍后重试。" }
    }
    private func browserButton(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).frame(width: 44, height: 44) }
            .accessibilityLabel(label)
    }
}

private struct BrowserSurface: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

private struct BrowserMenuAvailability: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    func body(content: Content) -> some View {
        content.opacity(isEnabled ? 1 : 0.4)
    }
}
