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
    var onLoaded: () -> Void = {}
    private var cacheKey: String { source.absoluteString + "|" + url.absoluteString + (cacheCover ? "|cover" : thumbnail ? "|thumb" : "|reading") }
    private var displayRatio: CGFloat? { ratio ?? MangaReadingCache.shared.ratio(key: cacheKey) }
    private func display(_ value: UIImage) {
        MangaReadingCache.shared.insert(value, key: cacheKey)
        ratio = value.size.width / value.size.height
        image = value
        onLoaded()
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
                    let decoded = try await MangaImageLoader.shared.decode(file: offline, limit: thumbnail ? 240 : 1800, reading: !thumbnail, cover: cacheCover)
                    try Task.checkCancellation()
                    display(UIImage(cgImage: decoded))
                    return
                }
                let cover = MangaStore.coverURL(image: url, source: source)
                if cacheCover, let cached = UIImage(contentsOfFile: cover.path), abs(cached.size.width / cached.size.height - 0.75) < 0.02 {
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
                let decoded = try await MangaImageLoader.shared.load(request, limit: thumbnail ? 240 : 1800, reading: !thumbnail, cover: cacheCover)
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
    @Environment(\.dismiss) private var dismiss
    let store: MangaStore
    let library: LibraryModel
    let onSource: (URL) -> Void
    let onEnablePrivate: (UUID) -> Void
    @State private var navigation: MangaNavigationState
    @State private var menuChapter: MangaChapter?
    @State private var showingActions = false
    @State private var actionError: String?
    @State private var shelfGroups: [String] = []

    init(store: MangaStore, library: LibraryModel, onSource: @escaping (URL) -> Void,
         onEnablePrivate: @escaping (UUID) -> Void = { _ in }, initialSeries: String? = nil, initialReaderID: UUID? = nil, initialRoute: MangaRoute? = nil) {
        self.store = store; self.library = library; self.onSource = onSource; self.onEnablePrivate = onEnablePrivate
        var initial = MangaNavigationState(series: initialSeries, readerID: initialReaderID)
        if let initialRoute { initial.root = initialRoute }
        _navigation = State(initialValue: initial)
    }
    private var chapters: [MangaChapter] { store.items(privateSpace: library.showingPrivate, unlocked: library.vault.isUnlocked) }
    private func key(_ chapter: MangaChapter) -> String { chapter.book + " · " + (chapter.pageURL.host ?? "") }
    private var groups: [String] {
        var seen = Set<String>()
        return chapters.map(key).filter { seen.insert($0).inserted }
    }
    private func recent(_ group: String) -> Date {
        chapters.filter { key($0) == group }.map { $0.lastReadAt ?? $0.updatedAt }.max() ?? .distantPast
    }
    private func peers(_ group: String) -> [MangaChapter] {
        chapters.filter { key($0) == group }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
    private func resumeChapter(_ group: String) -> MangaChapter? {
        let sorted = peers(group)
        if let latest = sorted.filter({ $0.lastReadAt != nil }).max(by: { ($0.lastReadAt ?? .distantPast) < ($1.lastReadAt ?? .distantPast) }) {
            if latest.completedAt == nil { return latest }
            return sorted.first { $0.completedAt == nil && $0.title.localizedStandardCompare(latest.title) == .orderedDescending } ?? latest
        }
        return sorted.first
    }
    var body: some View {
        NavigationStack(path: $navigation.path) {
            route(navigation.root)
                .navigationDestination(for: MangaRoute.self) { route($0) }
        }
        .background(NagiStyle.background)
        .overlay(alignment: .top) { NagiFeedbackView(feedback: library.feedback) }
        .overlay(alignment: .bottom) { CollectionUndoView() }
        .onAppear { shelfGroups = groups.sorted { recent($0) > recent($1) } }
        .onChange(of: Set(groups)) { _, _ in shelfGroups = groups.sorted { recent($0) > recent($1) } }
        .onChange(of: navigation.path) { _, value in library.mangaDetailOpen = !value.isEmpty }
        .onDisappear { library.mangaDetailOpen = false }
        .onChange(of: library.mangaReadingID) { _, id in
            guard let id, store.item(id, unlocked: library.vault.isUnlocked) != nil else { return }
            library.mangaReadingID = nil
            navigation.read(id)
        }
        .onChange(of: store.downloadError) { _, message in
            if let message { actionError = message; store.downloadError = nil }
        }
        .alert("操作未完成", isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
            Button("知道了", role: .cancel) { actionError = nil }
        } message: { Text(actionError ?? "") }
        .nagiActions(isPresented: $showingActions, title: menuChapter.map { $0.book + ($0.title.isEmpty ? "" : " · " + $0.title) } ?? "章节",
            icon: .image, isPrivate: menuChapter?.isPrivate ?? false, actions: chapterActions)
    }
    @ViewBuilder private func route(_ route: MangaRoute) -> some View {
        switch route {
        case .shelf:
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 16) {
                    ForEach(shelfGroups, id: \.self) { group in
                        if let chapter = peers(group).first {
                            Button { navigation.path.append(.chapters(group)) } label: {
                                VStack(alignment: .leading, spacing: 0) {
                                    MangaImage(url: chapter.images[0], source: chapter.pageURL, thumbnail: true, cacheCover: true)
                                        .aspectRatio(0.75, contentMode: .fit).clipped()
                                    Text(chapter.book).font(.subheadline.weight(.semibold)).padding(12)
                                }.background(NagiStyle.surface).clipShape(NagiShape.card())
                            }.buttonStyle(NagiPressStyle())
                        }
                    }
                }.padding(18)
            }.background(NagiStyle.background).navigationTitle("漫画").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .topBarLeading) { Button { dismiss() } label: { NagiIconView(.chevronLeft).frame(width: 44, height: 44) }.accessibilityLabel("返回主场") } }
        case .chapters(let group):
            chapterList(group)
        case .reader(let id):
            MangaReaderView(id: id, store: store, library: library, onSource: onSource,
                onClose: {
                    if navigation.path.isEmpty { dismiss() } else { navigation.path.removeLast() }
                }, onNext: { navigation.read($0) })
                .id(id).toolbar(.hidden, for: .navigationBar)
        }
    }
    private func chapterList(_ group: String) -> some View {
        let items = peers(group)
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let first = items.first {
                    HStack(spacing: 18) {
                        MangaImage(url: first.images[0], source: first.pageURL, thumbnail: true, cacheCover: true)
                            .frame(width: 94, height: 126).clipped().clipShape(RoundedRectangle(cornerRadius: 20))
                        VStack(alignment: .leading, spacing: 10) {
                            Text(first.pageURL.host ?? "").font(.caption).foregroundStyle(NagiStyle.secondary)
                            Text(first.book).font(.title2.weight(.semibold))
                            Text("\(items.count) 个已收藏章节").font(.caption).foregroundStyle(NagiStyle.secondary)
                        }
                    }
                    if let resume = resumeChapter(group) {
                        Button { navigation.read(resume.id) } label: {
                            HStack(spacing: 9) { NagiIconView(.play, size: 20); Text("继续阅读 · " + (resume.title.isEmpty ? resume.book : resume.title)) }
                                .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 52)
                                .background(NagiMood.coral.pillBackground, in: RoundedRectangle(cornerRadius: 18))
                        }.buttonStyle(NagiPressStyle())
                    }
                    LazyVStack(spacing: 10) {
                        ForEach(items) { chapter in
                            NagiCardButton(action: { navigation.read(chapter.id) }, onHold: { menuChapter = chapter; showingActions = true }, holdIsPresented: showingActions) {
                                HStack(spacing: 12) {
                                    MangaImage(url: chapter.images[0], source: chapter.pageURL, thumbnail: true, cacheCover: true)
                                        .frame(width: 42, height: 54).clipped().clipShape(RoundedRectangle(cornerRadius: 9))
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(chapter.title.isEmpty ? chapter.book : chapter.title).font(.subheadline.weight(.semibold))
                                        Text(chapter.completedAt != nil ? "已读完" : chapter.lastReadAt != nil ? "阅读中" : "未读").font(.caption).foregroundStyle(NagiStyle.secondary)
                                    }
                                    Spacer()
                                    if store.offlineCount(chapter) > 0 { NagiIconView(.circleArrowDown, size: 17).foregroundStyle(NagiStyle.accent).accessibilityLabel("已离线保存") }
                                    if chapter.isPrivate { NagiIconView(.lock, size: 15) }
                                    NagiIconView(.chevronRight, size: 17).foregroundStyle(NagiStyle.secondary)
                                }.padding(12).frame(minHeight: 82).background(NagiStyle.surface, in: RoundedRectangle(cornerRadius: 20))
                            }
                        }
                    }
                } else {
                    Text(store.loadFailed ? "无法读取漫画收藏，原记录已保留。" : "暂无收藏章节")
                        .foregroundStyle(NagiStyle.secondary).frame(maxWidth: .infinity, minHeight: 240)
                }
            }.padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 32)
        }.foregroundStyle(NagiStyle.primaryText).background(NagiStyle.background)
            .navigationTitle(items.first?.book ?? "章节").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if navigation.path.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { dismiss() } label: { NagiIconView(.chevronLeft).frame(width: 44, height: 44) }.accessibilityLabel("返回书架")
                    }
                }
            }
    }
    private var chapterActions: [NagiAction] {
        guard let chapter = menuChapter else { return [] }
        var actions = [
            NagiAction(title: "查看原网页", icon: .globe) { onSource(chapter.pageURL) },
            NagiAction(title: chapter.isPrivate ? "移出私密" : "移入私密", icon: chapter.isPrivate ? .lockKeyholeOpen : .lock) {
                if library.vault.enabled {
                    perform {
                        try store.move(chapter.id, privateSpace: !chapter.isPrivate, unlocked: library.vault.isUnlocked)
                        library.feedback.show(chapter.isPrivate ? "已移出私密" : "已移入私密")
                    }
                } else { onEnablePrivate(chapter.id) }
            }
        ]
        let count = store.offlineCount(chapter), downloading = store.downloading.contains(chapter.id)
        if count < chapter.images.count || downloading {
            actions.append(NagiAction(title: downloading ? "暂停离线下载" : count > 0 ? "继续离线下载" : "离线下载", icon: downloading ? .pause : .circleArrowDown) {
                store.toggleDownload(chapter.id, unlocked: library.vault.isUnlocked)
                library.feedback.show(downloading ? "已暂停下载" : "已开始离线下载")
            })
        }
        if count > 0 {
            actions.append(NagiAction(title: "移除离线下载", icon: .circleMinus, confirmation: "保留章节收藏与阅读记录。") {
                perform { try store.removeOffline(chapter); library.feedback.show("已移除离线下载") }
            })
        }
        actions.append(NagiAction(title: "删除该章", icon: .trash, placement: .destructive, confirmation: "移入回收站，7 天内可以恢复。") {
            perform { try store.trash(chapter.id, unlocked: library.vault.isUnlocked) }
        })
        return actions
    }
    private func perform(_ action: () throws -> Void) {
        do { try action() } catch { actionError = "操作未完成，请重试。" }
    }
}

struct MangaReaderView: View {
    let id: UUID
    let store: MangaStore
    let library: LibraryModel
    let onSource: (URL) -> Void
    var onClose: (() -> Void)? = nil
    var onNext: ((UUID) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var navigation = MangaReadingNavigation(page: 1)
    private var position: Int? { navigation.page }
    @State private var chrome = false
    @State private var scrollOffset: CGFloat = 0
    @State private var loadedPages: Set<URL> = []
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
                            onNext: { id in
                                if let onNext { onNext(id) } else { dismiss(); library.mangaReadingID = id }
                            },
                            onPage: { navigation.observe($0) }, onRead: { markRead() }, onOffset: { scrollOffset = $0 })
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
                            Button { if let onClose { onClose() } else { dismiss() } } label: { NagiIconView(.chevronLeft).frame(width: 44, height: 44) }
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
                .onAppear { library.stageReadingID = c.id; navigation.observe(c.position); save(c, mode: c.mode) }
                .onChange(of: navigation.page) { _, _ in
                    save(c, mode: c.mode)
                    if c.mode != "scroll", navigation.page == c.images.count, let last = c.images.last, loadedPages.contains(last) { markRead() }
                }
            } else { Color.black.onAppear { if let onClose { onClose() } else { dismiss() } } }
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
        VStack(spacing: 0) {
            Group {
                if c.mode == "scroll" || abs((i + 1) - (position ?? c.position)) <= 1 {
                    MangaImage(url: c.images[i], source: c.pageURL, onLoaded: {
                        loadedPages.insert(c.images[i])
                        if i + 1 == c.images.count, position == c.images.count { markRead() }
                    })
                } else {
                    Color.clear.frame(minHeight: 180)
                }
            }
                .scaleEffect(zoom * pinch)
                .gesture(MagnifyGesture().updating($pinch) { value, state, _ in state = value.magnification }
                    .onEnded { zoom = min(max(1, zoom * $0.magnification), 3) })

        }.clipped().onDisappear { zoom = 1 }
    }
    private func markRead() {
        do { try store.markRead(id, unlocked: library.vault.isUnlocked) }
        catch { self.error = "未能保存阅读状态，请重试。" }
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
                    Text(draft.incomplete ? "可能不完整，可继续浏览原网页后再次收藏补全。请核对图片顺序。" : "已收集完整章节，请核对图片顺序。").font(.caption).foregroundStyle(.secondary)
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
                            let id = try store.save(page: draft.page, book: draft.book, title: draft.title, images: draft.images.filter { !excluded.contains($0) }, pageNumbers: draft.pageNumbers)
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
    let onRead: () -> Void
    let onOffset: (CGFloat) -> Void
    @State private var didRestore = false
    @State private var markedRead = false
    @State private var viewportHeight: CGFloat = 0
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.chapter.id == rhs.chapter.id && lhs.chapter.images == rhs.chapter.images && lhs.requestID == rhs.requestID && lhs.nextChapter?.id == rhs.nextChapter?.id
    }
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(chapter.images.indices, id: \.self) { i in
                        MangaVerticalPage(image: chapter.images[i], source: chapter.pageURL, page: i + 1)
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
            .background(GeometryReader { viewport in
                Color.clear.onAppear { viewportHeight = viewport.size.height }
                    .onChange(of: viewport.size.height) { _, value in viewportHeight = value }
            })
            .coordinateSpace(name: "mangaScroll")
            .onPreferenceChange(MangaScrollOffset.self, perform: onOffset)
            .onPreferenceChange(MangaPageFrames.self) { frames in
                guard didRestore else { return }
                if let last = frames[chapter.images.count], last.height > 0, last.maxY > 0,
                   last.maxY <= viewportHeight, !markedRead {
                    markedRead = true
                    onRead()
                }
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
    let page: Int
    @State private var loaded = false
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1
    var body: some View {
        MangaImage(url: image, source: source, onLoaded: { loaded = true })
            .background(GeometryReader { geometry in
                Color.clear.preference(key: MangaPageFrames.self,
                    value: loaded ? [page: geometry.frame(in: .named("mangaScroll"))] : [:])
            })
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
