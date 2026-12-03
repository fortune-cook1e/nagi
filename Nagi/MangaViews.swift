import SwiftUI
import WebKit

// Each visible image owns a cancellable request. Decode to display size rather than full resolution.
struct MangaImage: View {
    @Environment(LibraryModel.self) private var library
    let url: URL
    let source: URL
    var thumbnail = false
    var cacheCover = false
    @State private var image: UIImage?
    @State private var failed = false
    @State private var retry = 0
    @State private var ratio: CGFloat?
    private var cacheKey: String { source.absoluteString + "|" + url.absoluteString + (thumbnail ? "|thumb" : "|reading") }
    private var displayRatio: CGFloat? { ratio ?? MangaReadingCache.shared.ratio(key: cacheKey) }
    private func display(_ value: UIImage) {
        MangaReadingCache.shared.insert(value, key: cacheKey)
        ratio = value.size.width / value.size.height
        image = value
    }
    var body: some View {
        Group {
            if let image = image ?? MangaReadingCache.shared.image(key: cacheKey) {
                Image(uiImage: image).resizable().scaledToFit()
            }
            else if failed {
                Button { retry += 1 } label: { NagiIconLabel(title: "重试", icon: .refresh) }
                    .frame(maxWidth: .infinity, minHeight: displayRatio == nil ? (thumbnail ? 70 : 180) : 0)
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: displayRatio == nil ? (thumbnail ? 70 : 180) : 0)
            }
        }
        .aspectRatio(displayRatio, contentMode: .fit)
        .task(id: "\(source.absoluteString)-\(url.absoluteString)-\(retry)") {
            failed = false
            if let cached = MangaReadingCache.shared.image(key: cacheKey) {
                display(cached)
                return
            }
            ratio = MangaReadingCache.shared.ratio(key: cacheKey)
            image = nil
            do {
                let offline = library.manga.offlineURL(image: url, source: source)
                if FileManager.default.fileExists(atPath: offline.path) {
                    let decoded = try await MangaImageLoader.shared.decode(file: offline, limit: thumbnail ? 240 : 1800, reading: !thumbnail)
                    try Task.checkCancellation()
                    display(UIImage(cgImage: decoded))
                    return
                }
                let cover = MangaStore.coverURL(image: url, source: source)
                if cacheCover, let cached = UIImage(contentsOfFile: cover.path) {
                    display(cached)
                    return
                }
                var request = URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 20)
                request.setValue(source.absoluteString, forHTTPHeaderField: "Referer")
                let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
                let scoped = cookies.filter {
                    let domain = $0.domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
                    let host = url.host?.lowercased() ?? ""
                    return (host == domain || host.hasSuffix("." + domain)) && url.path.hasPrefix($0.path) && (!$0.isSecure || url.scheme == "https")
                }
                for (key, value) in HTTPCookie.requestHeaderFields(with: scoped) { request.setValue(value, forHTTPHeaderField: key) }
                let decoded = try await MangaImageLoader.shared.load(request, limit: thumbnail ? 240 : 1800, reading: !thumbnail)
                try Task.checkCancellation()
                let result = UIImage(cgImage: decoded)
                display(result)
                if cacheCover, let bytes = result.jpegData(compressionQuality: 0.65) {
                    try? FileManager.default.createDirectory(at: cover.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? bytes.write(to: cover, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                }
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
        .onDisappear { image = nil }
    }
}

struct MangaCollectionView: View {
    let store: MangaStore
    let library: LibraryModel
    let onSource: (URL) -> Void
    var onEnablePrivate: (UUID) -> Void = { _ in }
    @State private var selected: MangaChapter?
    @State private var deleting: MangaChapter?
    @State private var folded: Set<String> = []
    private var chapters: [MangaChapter] { store.items(privateSpace: library.showingPrivate, unlocked: library.vault.isUnlocked) }
    private func key(_ c: MangaChapter) -> String { c.book + " · " + (c.pageURL.host ?? "") }
    private var groups: [String] {
        var seen = Set<String>()
        return chapters.map(key).filter { seen.insert($0).inserted }
    }
    var body: some View {
        Group {
            if store.loadFailed {
                VStack(spacing: 18) {
                    NagiIconView(.circleAlert, size: 48)
                        .foregroundStyle(NagiStyle.secondary)
                        .accessibilityHidden(true)
                    Text("无法读取漫画收藏，原记录已保留。")
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if chapters.isEmpty {
                VStack(spacing: 18) {
                    NagiIconView(.image, size: 48)
                        .foregroundStyle(NagiStyle.accent)
                        .accessibilityHidden(true)
                    Text("暂无漫画收藏")
                        .font(.title3.weight(.medium))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(groups, id: \.self) { group in
                        Section {
                            Button {
                                if !folded.insert(group).inserted { folded.remove(group) }
                            } label: {
                                HStack { NagiIconView(folded.contains(group) ? .chevronRight : .list); Text(chapters.first { key($0) == group }?.book ?? group) }
                            }
                            if !folded.contains(group) {
                                ForEach(chapters.filter { key($0) == group }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }) { c in
                                    Button { selected = c } label: {
                                        HStack(spacing: 12) {
                                            MangaImage(url: c.images[0], source: c.pageURL, thumbnail: true, cacheCover: true)
                                                .frame(width: 56, height: 74).clipped()
                                            VStack(alignment: .leading, spacing: 5) {
                                                Text(c.title.isEmpty ? c.book : c.title).foregroundStyle(.primary)
                                                Text("读到 \(c.position) / \(c.images.count) 页").font(.caption)
                                            if store.offlineCount(c) > 0 {
                                                Text(store.offlineCount(c) == c.images.count ? "已离线" : "\(store.downloading.contains(c.id) ? "下载中" : "已暂停") · \(store.offlineCount(c))/\(c.images.count)").font(.caption)
                                            }
                                                Text(c.pageURL.host ?? "").font(.caption2)
                                            }
                                            .foregroundStyle(NagiStyle.secondary)
                                            Spacer()
                                        }
                                    }
                                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                        Button(role: .destructive) { deleting = c } label: { NagiIconLabel(title: "删除", icon: .trash) }
                                        Button { onSource(c.pageURL) } label: { NagiIconLabel(title: "原网页", icon: .globe) }
                                        Button {
                                            if library.vault.enabled {
                                                perform { try store.move(c.id, privateSpace: !c.isPrivate, unlocked: library.vault.isUnlocked) }
                                            } else { onEnablePrivate(c.id) }
                                        } label: {
                                                NagiIconLabel(title: c.isPrivate ? "移出私密" : "移入私密", icon: .lock)
                                            }
                                    }
                                }
                            }
                        }
                        .listRowBackground(NagiStyle.background)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .background(NagiStyle.background)
        .alert("删除这一话？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("删除", role: .destructive) {
                if let c = deleting { perform { try store.trash(c.id, unlocked: library.vault.isUnlocked) } }
                deleting = nil
            }
            Button("取消", role: .cancel) { deleting = nil }
        } message: { Text("移入回收站，保留 7 天。") }
        .onChange(of: library.mangaReadingID) { _, id in
            if selected == nil, let id, let c = store.item(id, unlocked: library.vault.isUnlocked) {
                selected = c
                library.mangaReadingID = nil
            }
        }
        .onAppear {
            if let id = library.mangaReadingID {
                selected = store.item(id, unlocked: library.vault.isUnlocked)
                library.mangaReadingID = nil
            }
        }
        .fullScreenCover(item: $selected, onDismiss: {
            if let id = library.mangaReadingID {
                library.mangaReadingID = nil
                selected = store.item(id, unlocked: library.vault.isUnlocked)
            }
        }) { c in
            MangaReaderView(id: c.id, store: store, library: library, onSource: onSource)
        }
    }
    private func perform(_ action: () throws -> Void) {
        do { try action() } catch { library.errorMessage = "操作未完成，请重试。" }
    }
}

struct MangaReaderView: View {
    let id: UUID
    let store: MangaStore
    let library: LibraryModel
    let onSource: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var navigation = MangaReadingNavigation(page: 1)
    private var position: Int? { navigation.page }
    @State private var chrome = false
    @State private var scrollOffset: CGFloat = 0
    @State private var removeDownload = false
    @State private var error: String?
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1
    private var chapter: MangaChapter? { store.item(id, unlocked: library.vault.isUnlocked) }
    var body: some View {
        Group {
            if let c = chapter, scenePhase == .active {
                ZStack {
                    Color.black.ignoresSafeArea()
                    if c.mode == "scroll" {
                        MangaVerticalReader(chapter: c, requestedPage: navigation.seekPage, requestID: navigation.requestID,
                            nextChapter: nextSavedChapter(c),
                            onNext: { dismiss(); library.mangaReadingID = $0 },
                            onPage: { navigation.observe($0) }, onOffset: { scrollOffset = $0 })
                            .equatable()
                            .id(c.id)
                    } else {
                        TabView(selection: Binding(get: { position ?? c.position }, set: { navigation.observe($0) })) {
                            ForEach(c.images.indices, id: \.self) { i in page(c, i).tag(i + 1) }
                        }
                        .tabViewStyle(.page(indexDisplayMode: .never))
                        .environment(\.layoutDirection, c.mode == "rtl" ? .rightToLeft : .leftToRight)
                    }
                }
                .ignoresSafeArea(.container, edges: .vertical)
                .contentShape(Rectangle()).onTapGesture { chrome.toggle() }
                .overlay(alignment: .top) {
                    if chrome {
                        HStack {
                            Button { dismiss() } label: { NagiIconView(.chevronLeft).frame(width: 44, height: 44) }
                            VStack(alignment: .leading) { Text(c.book).font(.subheadline); Text(c.title).font(.caption) }.lineLimit(1)
                            Spacer()
                            Menu {
                                Picker("翻页方式", selection: Binding(get: { c.mode }, set: { save(c, mode: $0) })) {
                                    Text("上下连续滚动").tag("scroll")
                                    Text("横向 · 向左滑").tag("ltr")
                                    Text("横向 · 向右滑").tag("rtl")
                                }
                                Button("原网页") { dismiss(); onSource(c.pageURL) }
                                Button("更新章节") { dismiss(); onSource(c.pageURL) }
                            } label: { NagiIconView(.ellipsis).frame(width: 44, height: 44) }
                        }.padding(.horizontal, 12).background(NagiStyle.surface)
                    }
                }
                .overlay(alignment: .bottom) {
                    if chrome {
                        HStack {
                            Text("\(position ?? c.position) / \(c.images.count)").font(.caption).monospacedDigit()
                            Slider(value: Binding(get: { Double(position ?? c.position) }, set: { navigation.seek(Int($0)) }),
                                   in: 1...Double(max(2, c.images.count)), step: 1)
                                .disabled(c.images.count == 1)
                            Button {
                                if store.offlineCount(c) == c.images.count { removeDownload = true }
                                else { store.toggleDownload(id, unlocked: library.vault.isUnlocked) }
                            } label: {
                                VStack(spacing: 0) {
                                    ZStack {
                                        if store.downloading.contains(id) {
                                            Circle().stroke(NagiStyle.secondary.opacity(0.3), lineWidth: 2)
                                            Circle().trim(from: 0, to: CGFloat(store.offlineCount(c)) / CGFloat(c.images.count))
                                                .stroke(NagiStyle.accent, lineWidth: 2).rotationEffect(.degrees(-90))
                                        }
                                        NagiIconView(store.offlineCount(c) == c.images.count ? .check : store.downloading.contains(id) ? .pause : .circleArrowDown, size: 18)
                                    }.frame(width: 24, height: 24)
                                    if store.offlineCount(c) > 0 { Text("\(store.offlineCount(c))/\(c.images.count)").font(.caption2) }
                                }.frame(width: 44, height: 44)
                            }.accessibilityLabel("离线下载")

                        }.padding(16).background(NagiStyle.surface)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    Button { navigation.seek(1) } label: {
                        NagiIconView(.chevronLeft).rotationEffect(.degrees(90))
                            .frame(width: 44, height: 44).background(NagiStyle.surface, in: Circle())
                    }
                    .padding(.trailing, 16).padding(.bottom, chrome ? 94 : 16)
                    .accessibilityLabel("回到顶部")
                    .opacity((position ?? c.position) > 1 || scrollOffset < -8 ? 1 : 0)
                    .allowsHitTesting((position ?? c.position) > 1 || scrollOffset < -8)
                }
                .alert("移除离线下载？", isPresented: $removeDownload) {
                    Button("移除", role: .destructive) {
                        do { try store.removeOffline(c) } catch { self.error = "未能移除下载，请重试。" }
                    }
                    Button("取消", role: .cancel) {}
                } message: { Text("保留收藏与阅读进度。") }
                .onAppear { navigation.observe(c.position) }
                .onChange(of: navigation.page) { _, _ in save(c, mode: c.mode) }
            } else { Color.black.onAppear { dismiss() } }
        }
        .preferredColorScheme(.dark).tint(NagiStyle.accent)
        .statusBarHidden(true)
        .onDisappear { Task { await MangaImageLoader.shared.clearReadingFiles() } }
        .onChange(of: store.downloadError) { _, message in if let message { error = message; store.downloadError = nil } }
        .alert("操作未完成", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("知道了") { error = nil }
        } message: { Text(error ?? "") }
    }
    private func page(_ c: MangaChapter, _ i: Int) -> some View {
        VStack(spacing: 4) {
            Group {
                if c.mode == "scroll" || abs((i + 1) - (position ?? c.position)) <= 1 {
                    MangaImage(url: c.images[i], source: c.pageURL)
                } else {
                    Color.clear.frame(minHeight: 180)
                }
            }
                .scaleEffect(zoom * pinch)
                .gesture(MagnifyGesture().updating($pinch) { value, state, _ in state = value.magnification }
                    .onEnded { zoom = min(max(1, zoom * $0.magnification), 3) })

        }.clipped().onDisappear { zoom = 1 }
    }
    private func nextSavedChapter(_ c: MangaChapter) -> MangaChapter? {
        let peers = store.items(privateSpace: c.isPrivate, unlocked: library.vault.isUnlocked)
            .filter { $0.book == c.book && $0.pageURL.host == c.pageURL.host && $0.title.localizedStandardCompare(c.title) == .orderedDescending }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        return peers.first
    }
    private func save(_ c: MangaChapter, mode: String) {
        do { try store.progress(id, page: position ?? c.position, mode: mode, unlocked: library.vault.isUnlocked) }
        catch { self.error = "请稍后重试。" }
    }
}

struct MangaPreviewView: View {
    @State var draft: MangaDiscovery
    let store: MangaStore
    let onRead: (UUID) -> Void
    var onSaved: (UUID) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss
    @State private var excluded: Set<URL> = []
    @State private var error: String?
    @State private var saved: UUID?
    private var existing: MangaChapter? { store.records.first { $0.pageURL == draft.page && !$0.isPrivate && $0.deletedAt == nil } }
    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    VStack(spacing: 12) {
                        TextField("漫画名", text: $draft.book).textFieldStyle(.roundedBorder)
                        TextField("章节（选填）", text: $draft.title).textFieldStyle(.roundedBorder)
                    }
                    Text("已识别 \(draft.images.count) 页 · 已选 \(draft.images.count - excluded.count) 页").font(.subheadline)
                    Text("请核对本话页序及完整性。未加载或分散在其他网页的图片可能尚未识别。").font(.caption).foregroundStyle(.secondary)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3)) {
                        ForEach(Array(draft.images.enumerated()), id: \.offset) { i, url in
                            Button {
                                if !excluded.insert(url).inserted { excluded.remove(url) }
                            } label: {
                                VStack {
                                    MangaImage(url: url, source: draft.page, thumbnail: true).frame(height: 110).clipped()
                                    Text("\(i + 1)").font(.caption)
                                    NagiIconView(excluded.contains(url) ? .circleMinus : .check, size: 15)
                                }.opacity(excluded.contains(url) ? 0.4 : 1)
                            }.buttonStyle(.plain)
                        }
                    }
                }.padding(16)
            }
            .navigationTitle("收藏当前章节").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .safeAreaInset(edge: .bottom) {
                HStack {
                    if let id = saved ?? existing?.id {
                        Text(saved == nil ? "已收藏" : "收藏成功")
                        Spacer()
                        Button("阅读") { onRead(id); dismiss() }
                    } else { Spacer() }
                    Button(existing == nil ? "收藏这一话" : "更新章节") {
                        do {
                            let id = try store.save(page: draft.page, book: draft.book, title: draft.title, images: draft.images.filter { !excluded.contains($0) })
                            onSaved(id)
                            dismiss()
                        }
                        catch { self.error = "未能保存，请重试。私密空间中仍在使用的同一收藏需要先移出。" }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(draft.book.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || excluded.count == draft.images.count)
                }.padding().background(NagiStyle.surface)
            }
            .alert("收藏未完成", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("知道了") { error = nil }
            } message: { Text(error ?? "") }
        }.preferredColorScheme(.dark).tint(NagiStyle.accent)
    }
}


private struct MangaScrollOffset: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

struct MangaReadingNavigation {
    private(set) var page: Int
    private(set) var seekPage: Int?
    private(set) var requestID = UUID()
    mutating func observe(_ page: Int) { self.page = page }
    mutating func seek(_ page: Int) {
        self.page = page
        seekPage = page
        requestID = UUID()
    }
}

// Toolbars never write the observed scroll identity back into this viewport.
private struct MangaVerticalReader: View, Equatable {
    let chapter: MangaChapter
    let requestedPage: Int?
    let requestID: UUID
    let nextChapter: MangaChapter?
    let onNext: (UUID) -> Void
    let onPage: (Int) -> Void
    let onOffset: (CGFloat) -> Void
    @State private var didRestore = false
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.chapter.id == rhs.chapter.id && lhs.chapter.images == rhs.chapter.images && lhs.requestID == rhs.requestID && lhs.nextChapter?.id == rhs.nextChapter?.id
    }
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(chapter.images.indices, id: \.self) { i in
                        MangaVerticalPage(image: chapter.images[i], source: chapter.pageURL)
                            .background(GeometryReader { geometry in
                                Color.clear.preference(key: MangaPageFrames.self,
                                    value: [i + 1: geometry.frame(in: .named("mangaScroll"))])
                            })
                            .id(i + 1)
                    }
                    if let nextChapter {
                        Button("读\(nextChapter.title)") { onNext(nextChapter.id) }.padding(20)
                    }
                }
                .scrollTargetLayout()
                .background(GeometryReader { geometry in
                    Color.clear.preference(key: MangaScrollOffset.self, value: geometry.frame(in: .named("mangaScroll")).minY)
                })
            }
            .coordinateSpace(name: "mangaScroll")
            .onPreferenceChange(MangaScrollOffset.self, perform: onOffset)
            .onPreferenceChange(MangaPageFrames.self) { frames in
                if let page = frames.filter({ $0.value.maxY > 0 }).min(by: { $0.value.minY < $1.value.minY })?.key {
                    onPage(page)
                }
            }
            .onChange(of: requestID) { _, _ in
                if let requestedPage { proxy.scrollTo(requestedPage, anchor: .top) }
            }
            .task {
                guard !didRestore else { return }
                didRestore = true
                proxy.scrollTo(chapter.position, anchor: .top)
            }
        }
    }
}

private struct MangaVerticalPage: View {
    let image: URL
    let source: URL
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1
    var body: some View {
        MangaImage(url: image, source: source)
            .scaleEffect(zoom * pinch)
            .gesture(MagnifyGesture().updating($pinch) { value, state, _ in state = value.magnification }
                .onEnded { zoom = min(max(1, zoom * $0.magnification), 3) })
            .clipped()
    }
}

private struct MangaPageFrames: PreferenceKey {
    static let defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}
