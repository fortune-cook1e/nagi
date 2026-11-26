import SwiftUI
import WebKit

private enum BrowserDestination: Hashable { case bookmarks, history }

struct BookmarkDraft: Identifiable {
    let id = UUID()
    let url: URL
    var title: String
    var isShortcut: Bool
}

struct BrowserView: View {
    let browser: BrowserModel
    let tabCount: Int
    var onShowTabs: () -> Void
    @State private var addressState = BrowserAddressBarState()
    @State private var path: [BrowserDestination] = []
    @State private var draft: BookmarkDraft?
    @FocusState private var editingAddress: Bool

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                addressBar
                ProgressView(value: browser.progress)
                    .tint(NagiStyle.accent).frame(height: 2)
                    .opacity(browser.isLoading && !browser.showingHome ? 1 : 0)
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
                    if let notice = browser.navigationNotice, !browser.showingHome {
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
            .navigationDestination(for: BrowserDestination.self) { destination in
                BrowserCollectionView(store: browser.store, showingHistory: destination == .history) { url in
                    path.removeAll()
                    open(url)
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
        .sheet(item: $draft) { draft in BookmarkEditor(store: browser.store, draft: draft) }
        .alert("浏览器", isPresented: Binding(get: { browser.alertMessage != nil }, set: { if !$0 { browser.alertMessage = nil } })) {
            Button("知道了", role: .cancel) { browser.alertMessage = nil }
        } message: { Text(browser.alertMessage ?? "") }
    }

    private var addressBar: some View {
        HStack(spacing: 8) {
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
                Button {
                    if addressState.canUndoClear { addressState.undoClear() }
                    else { addressState.clear(isEditing: editingAddress) }
                } label: {
                    Image(systemName: addressState.canUndoClear ? "arrow.uturn.backward" : "xmark.circle.fill")
                        .frame(width: 44, height: 44)
                }
                .foregroundStyle(NagiStyle.secondary)
                .disabled(!editingAddress || (addressState.text.isEmpty && !addressState.canUndoClear))
                .opacity(editingAddress && (!addressState.text.isEmpty || addressState.canUndoClear) ? 1 : 0)
                .accessibilityHidden(!editingAddress || (addressState.text.isEmpty && !addressState.canUndoClear))
                .accessibilityLabel(addressState.canUndoClear ? "撤销清除" : "清除输入")
            }
            .padding(.leading, 14).padding(.trailing, 2)
            .frame(minHeight: 48)
            .background(NagiStyle.surface, in: RoundedRectangle(cornerRadius: 12))
            if addressState.showsRefresh && browser.hasPage {
                browserButton(browser.isLoading ? "xmark" : "arrow.clockwise", label: browser.isLoading ? "停止加载" : "刷新网页") {
                    if browser.isLoading { browser.stop() } else { browser.reload() }
                }
                .disabled(editingAddress)
                .opacity(editingAddress ? 0.4 : 1)
                .background(NagiStyle.surface, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    private func synchronizeAddress() {
        addressState.update(pageURL: browser.addressURL, showingHome: browser.showingHome, isEditing: editingAddress)
    }

    private var home: some View {
        ScrollView {
            VStack(spacing: 28) {
                if !browser.store.shortcuts.isEmpty {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 24) {
                        ForEach(browser.store.shortcuts) { bookmark in
                            Button { open(bookmark.url) } label: {
                                VStack(spacing: 10) {
                                    Text(String(bookmark.title.prefix(1)).uppercased())
                                        .font(.title2.weight(.medium)).foregroundStyle(.white)
                                        .frame(width: 60, height: 60)
                                        .background(NagiStyle.surface, in: RoundedRectangle(cornerRadius: 14))
                                    Text(bookmark.title).font(.caption).lineLimit(2)
                                        .foregroundStyle(.white).multilineTextAlignment(.center)
                                }.frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("从快捷入口移除", systemImage: "pin.slash") {
                                    perform { try browser.store.setShortcut(id: bookmark.id, enabled: false) }
                                }
                            }
                        }
                    }
                }
                HStack(spacing: 0) {
                    Button { path.append(.bookmarks) } label: {
                        Label("收藏", systemImage: "star").frame(maxWidth: .infinity, minHeight: 48)
                    }
                    Divider().frame(height: 22)
                    Button { path.append(.history) } label: {
                        Label("历史记录", systemImage: "clock").frame(maxWidth: .infinity, minHeight: 48)
                    }
                }
                .font(.subheadline).foregroundStyle(.white)
                .padding(.vertical, 8)
                .overlay(alignment: .top) { Divider() }
                .overlay(alignment: .bottom) { Divider() }
            }
            .padding(.horizontal, 24).padding(.top, 32)
        }
        .background(NagiStyle.background)
        .scrollDismissesKeyboard(.interactively)
    }

    private var navigationBar: some View {
        HStack(spacing: 0) {
            browserButton("chevron.left", label: "后退") { browser.goBack() }
                .disabled(!browser.canGoBack && !browser.showingHome)
            Spacer(minLength: 0)
            browserButton("chevron.right", label: "前进") { browser.goForward() }
                .disabled(!browser.canGoForward || browser.showingHome)
            Spacer(minLength: 0)
            browserButton("house", label: "浏览器首页") { browser.goHome(); editingAddress = false }
            Spacer(minLength: 0)
            Button(action: onShowTabs) {
                ZStack {
                    RoundedRectangle(cornerRadius: 4).strokeBorder(lineWidth: 1.5).frame(width: 22, height: 22)
                    Text("\(tabCount)").font(.system(size: 11, weight: .medium)).monospacedDigit()
                }.frame(width: 44, height: 44)
            }
            .accessibilityLabel("查看 \(tabCount) 个标签页")
            Spacer(minLength: 0)
            Menu {
                if let url = browser.url, !browser.showingHome {
                    Button(browser.store.bookmark(for: url) == nil ? "收藏当前网页" : "编辑当前收藏", systemImage: "star") {
                        let saved = browser.store.bookmark(for: url)
                        draft = BookmarkDraft(url: url, title: saved?.title ?? browser.title, isShortcut: saved?.isShortcut ?? false)
                    }
                }
                Button("查看收藏", systemImage: "star.square") { path.append(.bookmarks) }
            } label: {
                Image(systemName: browser.url.flatMap { browser.store.bookmark(for: $0) } == nil ? "star" : "star.fill")
                    .frame(width: 44, height: 44)
            }.accessibilityLabel("收藏")
            Spacer(minLength: 0)
            Button { browser.attemptNativePlayback() } label: {
                Group {
                    if browser.isPreparingNativePlayback { ProgressView().tint(.white) }
                    else { Image(systemName: "play.rectangle.fill") }
                }
                .frame(width: 44, height: 44)
                .foregroundStyle(NagiStyle.accent)
            }
            .disabled(!browser.hasVideoCandidate || browser.isPreparingNativePlayback)
            .opacity(browser.hasVideoCandidate ? 1 : 0.3)
            .accessibilityLabel("用 Nagi 播放")
        }
        .foregroundStyle(.white).padding(.horizontal, 12)
        .background(NagiStyle.background)
        .overlay(alignment: .top) { Divider() }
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
