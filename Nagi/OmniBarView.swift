import SwiftUI

enum OmniSearchResult: Identifiable {
    case localVideo(VideoFile)
    case onlineVideo(OnlineVideo)
    case manga(MangaChapter)
    case bookmark(BrowserBookmark)
    case webDestination(query: String, url: URL)

    var id: String {
        switch self {
        case .localVideo(let v): "local|\(v.id.absoluteString)"
        case .onlineVideo(let v): "online|\(v.id.uuidString)"
        case .manga(let c): "manga|\(c.id.uuidString)"
        case .bookmark(let b): "bookmark|\(b.id.uuidString)"
        case .webDestination(let q, _): "web|\(q)"
        }
    }

    static func search(
        query: String,
        localVideos: [VideoFile],
        onlineVideos: [OnlineVideo],
        mangaChapters: [MangaChapter],
        bookmarks: [BrowserBookmark]
    ) -> [OmniSearchResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let lower = trimmed.lowercased()
        var results: [OmniSearchResult] = []

        for video in localVideos where video.title.lowercased().contains(lower) {
            results.append(.localVideo(video))
            if results.count >= 4 { break }
        }
        for video in onlineVideos where video.title.lowercased().contains(lower) {
            results.append(.onlineVideo(video))
            if results.count >= 8 { break }
        }
        var seenSeries = Set<String>()
        for chapter in mangaChapters {
            let match = chapter.book.lowercased().contains(lower) || chapter.title.lowercased().contains(lower)
            if match && seenSeries.insert(chapter.book + "|" + chapter.pageURL.absoluteString).inserted {
                results.append(.manga(chapter))
                if results.count >= 12 { break }
            }
        }
        for bookmark in bookmarks where bookmark.title.lowercased().contains(lower) || bookmark.url.absoluteString.lowercased().contains(lower) {
            results.append(.bookmark(bookmark))
            if results.count >= 16 { break }
        }
        if let url = BrowserAddress.destination(from: trimmed) {
            results.append(.webDestination(query: trimmed, url: url))
        }
        return results
    }
}

struct ArcOmniBar: View {
    @Environment(NagiTheme.self) private var theme
    let stageCount: Int
    let collapsed: Bool
    let onOpenStage: () -> Void
    let onOpenSearch: () -> Void
    let onImportVideo: () -> Void
    let onOpenBrowser: () -> Void
    let onNewBrowserTab: () -> Void
    let onOpenFragments: () -> Void
    var onOpenTrash: () -> Void = {}
    var onOpenSettings: () -> Void = {}
    @State private var showingActions = false

    var body: some View {
        HStack(spacing: collapsed ? 6 : 8) {
            Button(action: onOpenStage) {
                ZStack(alignment: .topTrailing) {
                    NagiIconView(.layers, size: collapsed ? 16 : 18)
                        .foregroundStyle(NagiStyle.primaryText)
                        .frame(width: collapsed ? 34 : 44, height: collapsed ? 34 : 44)
                        .background(NagiStyle.surfaceSecondary, in: Circle())
                    if stageCount > 0 {
                        Text("\(stageCount)")
                            .font(.system(size: 10, weight: .bold).monospacedDigit())
                            .foregroundStyle(NagiStyle.background)
                            .padding(.horizontal, 5)
                            .frame(minWidth: 16, minHeight: 16)
                            .background(NagiStyle.primaryText, in: Capsule())
                            .offset(x: 2, y: -2)
                    }
                }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(NagiPressStyle())
            .accessibilityLabel("查看 \(stageCount) 个进行中的空间")

            Button(action: onOpenSearch) {
                HStack(spacing: 7) {
                    NagiIconView(.search, size: collapsed ? 14 : 15)
                    Text(collapsed ? "搜索" : "搜索、网址，或对 Nagi 说…")
                        .lineLimit(1)
                }
                .font(collapsed ? .caption.weight(.medium) : .subheadline.weight(.medium))
                .foregroundStyle(NagiStyle.secondary)
                .frame(maxWidth: collapsed ? nil : .infinity, minHeight: 44)
                .padding(.horizontal, collapsed ? 10 : 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(NagiPressStyle())
            .accessibilityLabel("打开万能搜索与网址直达")

            Button { showingActions = true } label: {
                NagiIconView(.ellipsis, size: collapsed ? 18 : 20)
                    .foregroundStyle(NagiStyle.background)
                    .frame(width: collapsed ? 34 : 44, height: collapsed ? 34 : 44)
                    .background(NagiStyle.primaryText, in: Circle())
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("管理收藏")
        }
        .padding(.horizontal, collapsed ? 8 : 7)
        .frame(height: collapsed ? 44 : 58)
        .frame(maxWidth: collapsed ? 190 : .infinity)
        .background(NagiStyle.surface.opacity(0.78), in: Capsule())
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(NagiStyle.hairline, lineWidth: 1))
        .shadow(color: NagiStyle.shadow, radius: 18, y: 8)
        .padding(.horizontal, 16)
        .accessibilityValue(collapsed ? "已收起" : "已展开")
        .nagiActions(isPresented: $showingActions, title: "管理收藏", icon: .bookmark, showsTitle: false, actions: [
            NagiAction(title: "导入视频", icon: .plus, perform: onImportVideo),
            NagiAction(title: "回收站", icon: .trash, perform: onOpenTrash),
            NagiAction(title: "设置", icon: .settings, perform: onOpenSettings)
        ])
    }
}

struct OmniCommandSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(NagiTheme.self) private var theme
    let library: LibraryModel
    let tabs: BrowserTabsModel
    let onActivate: (OmniSearchResult) -> Void
    let onOpenBrowserURL: (URL) -> Void
    let onOpenBrowserHome: () -> Void
    let onOpenFragments: () -> Void
    let onImport: () -> Void
    let onOpenSettings: () -> Void

    @State private var query = ""
    @FocusState private var focused: Bool

    private var results: [OmniSearchResult] {
        let local = library.displayedVideos
        let online = library.online.items(privateSpace: library.showingPrivate, unlocked: library.vault.isUnlocked)
        let manga = library.manga.items(privateSpace: library.showingPrivate, unlocked: library.vault.isUnlocked)
        return OmniSearchResult.search(
            query: query,
            localVideos: local,
            onlineVideos: online,
            mangaChapters: manga,
            bookmarks: tabs.store.bookmarks
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("直达命令与搜索")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(NagiStyle.primaryText)
                Spacer()
                Button { dismiss() } label: {
                    NagiIconView(.close, size: 15)
                        .foregroundStyle(NagiStyle.primaryText)
                        .frame(width: 36, height: 36)
                        .background(NagiStyle.surface, in: Circle())
                        .overlay(Circle().strokeBorder(NagiStyle.hairline, lineWidth: 1))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("关闭搜索")
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)

            ScrollView {
                LazyVStack(spacing: 10) {
                    if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        emptyHints
                    } else if results.isEmpty {
                        Text("没有匹配项")
                            .font(.subheadline)
                            .foregroundStyle(NagiStyle.secondary)
                            .padding(.top, 36)
                    } else {
                        ForEach(results) { item in
                            resultRow(item)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
            }
            .scrollDismissesKeyboard(.interactively)

            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    dockTile(title: "浏览器", icon: .globe, mood: .blue) {
                        dismiss()
                        onOpenBrowserHome()
                    }
                    dockTile(title: "片段", icon: .bookmark, mood: .amber) {
                        dismiss()
                        onOpenFragments()
                    }
                    dockTile(title: "导入", icon: .plus, mood: .sage) {
                        dismiss()
                        onImport()
                    }
                }

                HStack(spacing: 10) {
                    NagiIconView(.search, size: 16)
                        .foregroundStyle(NagiStyle.secondary)
                    TextField("搜索视频、漫画、书签或输入网址…", text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .focused($focused)
                        .onSubmit { submitTopAction() }
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            NagiIconView(.circleX, size: 16)
                                .foregroundStyle(NagiStyle.secondary)
                                .frame(width: 36, height: 36)
                        }
                        .accessibilityLabel("清空输入")
                    }
                    Button { submitTopAction() } label: {
                        NagiIconView(.chevronRight, size: 14)
                            .foregroundStyle(NagiStyle.background)
                            .frame(width: 36, height: 36)
                            .background(NagiStyle.primaryText, in: Circle())
                    }
                    .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("前往")
                }
                .padding(.leading, 16)
                .padding(.trailing, 8)
                .frame(height: 54)
                .background(NagiStyle.surface, in: Capsule())
                .overlay(Capsule().strokeBorder(theme.mood.accent.opacity(0.65), lineWidth: 1.5))
                .shadow(color: theme.mood.ambientGlow, radius: 16, y: 6)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 16)
        }
        .background(NagiStyle.background.ignoresSafeArea())
        .onAppear { focused = true }
    }

    private var emptyHints: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("快速建议")
                .font(.caption.weight(.semibold))
                .foregroundStyle(NagiStyle.secondary)
                .padding(.horizontal, 4)

            if let firstLocal = library.displayedVideos.first {
                resultRow(.localVideo(firstLocal))
            }
            if let firstOnline = library.online.items(privateSpace: library.showingPrivate, unlocked: library.vault.isUnlocked).first {
                resultRow(.onlineVideo(firstOnline))
            }
            if let firstBookmark = tabs.store.bookmarks.first {
                resultRow(.bookmark(firstBookmark))
            }
        }
    }

    private func dockTile(title: String, icon: NagiIcon, mood: NagiMood, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 7) {
                NagiIconView(icon, size: 17)
                    .foregroundStyle(mood.accent)
                    .frame(width: 34, height: 34)
                    .background(mood.pillBackground, in: NagiShape.card(11))
                Text(title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(NagiStyle.primaryText)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(NagiStyle.surface, in: NagiShape.card(18))
            .overlay(NagiShape.card(18).strokeBorder(NagiStyle.hairline, lineWidth: 1))
        }
        .buttonStyle(NagiPressStyle())
    }

    private func resultRow(_ result: OmniSearchResult) -> some View {
        let (title, subtitle, icon, mood): (String, String, NagiIcon, NagiMood) = switch result {
        case .localVideo(let v):
            (v.title, "本地视频 · \(ByteCountFormatter.string(fromByteCount: v.size, countStyle: .file))", .squarePlay, .coral)
        case .onlineVideo(let v):
            (v.title, "在线视频 · \(v.pageURL.host ?? "")", .cloud, .coral)
        case .manga(let c):
            (c.book, "漫画 · \(c.title.isEmpty ? "第 \(c.position) 页" : c.title)", .image, .amber)
        case .bookmark(let b):
            (b.title, b.url.host ?? b.url.absoluteString, .star, .blue)
        case .webDestination(let q, let url):
            (url.host ?? q, "在浏览器中打开或 Google 搜索", .globe, .blue)
        }

        return Button { activate(result) } label: {
            HStack(spacing: 12) {
                NagiIconView(icon, size: 17)
                    .foregroundStyle(mood.accent)
                    .frame(width: 38, height: 38)
                    .background(mood.pillBackground, in: NagiShape.card(12))
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(NagiStyle.primaryText)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(NagiStyle.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                NagiIconView(.chevronRight, size: 13)
                    .foregroundStyle(NagiStyle.secondary)
            }
            .padding(13)
            .background(NagiStyle.surface, in: NagiShape.card(20))
            .overlay(NagiShape.card(20).strokeBorder(NagiStyle.hairline, lineWidth: 1))
            .shadow(color: NagiStyle.shadow, radius: 8, y: 3)
        }
        .buttonStyle(NagiPressStyle())
    }

    private func activate(_ result: OmniSearchResult) {
        dismiss()
        onActivate(result)
    }

    private func submitTopAction() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let url = BrowserAddress.destination(from: trimmed) {
            dismiss()
            onOpenBrowserURL(url)
        } else if let first = results.first {
            activate(first)
        }
    }
}

struct StageOverviewView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tabs: BrowserTabsModel
    let library: LibraryModel
    let onSelectTab: (UUID) -> Void
    let onNewTab: () -> Void
    let onReadManga: (UUID) -> Void
    let onExpandMiniPlayer: () -> Void

    private var readingChapter: MangaChapter? {
        library.stageReadingID.flatMap { library.manga.item($0, unlocked: library.vault.isUnlocked) }
    }
    private var totalCount: Int {
        tabs.session.tabs.count + (library.miniPlayer != nil ? 1 : 0) + (readingChapter != nil ? 1 : 0)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("进行中 · \(totalCount) 个空间")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(NagiStyle.primaryText)
                Spacer()
                Button { dismiss() } label: {
                    NagiIconView(.close, size: 15)
                        .foregroundStyle(NagiStyle.primaryText)
                        .frame(width: 38, height: 38)
                        .background(NagiStyle.surface, in: Circle())
                        .overlay(Circle().strokeBorder(NagiStyle.hairline, lineWidth: 1))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("关闭空间概览")
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 16)

            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 13), GridItem(.flexible(), spacing: 13)], spacing: 16) {
                    if let mini = library.miniPlayer {
                        miniPlayerCard(mini)
                    }
                    if let chapter = readingChapter {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("沉浸阅读").font(.caption.weight(.semibold))
                                Spacer()
                                Button { library.stageReadingID = nil } label: { NagiIconView(.close, size: 12).frame(width: 44, height: 44) }.accessibilityLabel("关闭阅读空间")
                            }
                            Button { dismiss(); onReadManga(chapter.id) } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(chapter.book).font(.headline).lineLimit(2)
                                    Text(chapter.title).font(.caption)
                                    Text("读到第 \(chapter.position) 页").font(.caption).foregroundStyle(NagiStyle.secondary)
                                }.frame(maxWidth: .infinity, minHeight: 128, alignment: .topLeading)
                            }.buttonStyle(NagiPressStyle())
                        }.padding(14).background(NagiMood.coral.softGradient, in: NagiShape.card(24))
                    }
                    ForEach(tabs.session.tabs) { tab in
                        tabCard(tab)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }

            HStack(spacing: 12) {
                Button {
                    dismiss()
                    onNewTab()
                } label: {
                    NagiIconLabel(title: "新标签页", icon: .plus, size: 15)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(NagiStyle.primaryText)
                        .padding(.horizontal, 20)
                        .frame(height: 48)
                        .background(NagiStyle.surface, in: Capsule())
                        .overlay(Capsule().strokeBorder(NagiStyle.hairline, lineWidth: 1))
                }
                .buttonStyle(NagiPressStyle())

                Spacer()

                Button("回到主场") { dismiss() }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NagiStyle.background)
                    .padding(.horizontal, 24)
                    .frame(height: 48)
                    .background(NagiStyle.primaryText, in: Capsule())
                    .buttonStyle(NagiPressStyle())
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 18)
        }
        .background(NagiStyle.background.ignoresSafeArea())
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: tabs.session.tabs.map(\.id))
    }

    private func miniPlayerCard(_ session: MiniPlayerSession) -> some View {
        VStack(spacing: 0) {
            ZStack {
                NagiMood.coral.softGradient
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("播放小窗")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(NagiMood.coral.accent)
                        Spacer()
                        Button {
                            library.stopMiniPlayer()
                        } label: {
                            NagiIconView(.close, size: 11)
                                .foregroundStyle(NagiStyle.primaryText)
                                .frame(width: 26, height: 26)
                                .background(.ultraThinMaterial, in: Circle())
                        }
                        .accessibilityLabel("关闭小窗播放")
                    }
                    Spacer()
                    HStack {
                        Text(NagiStyle.timestamp(session.playback.position))
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(NagiStyle.primaryText)
                        Spacer()
                        NagiIconView(session.playback.isPlaying ? .pause : .play, size: 14)
                            .foregroundStyle(NagiStyle.primaryText)
                            .frame(width: 30, height: 30)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                }
                .padding(14)
            }
            .frame(height: 158)

            VStack(alignment: .leading, spacing: 2) {
                Text(session.playback.source.title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(NagiStyle.primaryText)
                    .lineLimit(1)
                Text(session.playback.isPlaying ? "正在播放 · 点击展开" : "已暂停 · 点击展开")
                    .font(.caption2)
                    .foregroundStyle(NagiStyle.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 13)
            .padding(.vertical, 11)
            .background(NagiStyle.surface)
        }
        .clipShape(NagiShape.card(24))
        .overlay(NagiShape.card(24).strokeBorder(NagiMood.coral.accent, lineWidth: 1.5))
        .shadow(color: NagiStyle.shadow, radius: 12, y: 4)
        .onTapGesture {
            dismiss()
            onExpandMiniPlayer()
        }
    }

    private func tabCard(_ tab: BrowserTab) -> some View {
        let isSelected = tab.id == tabs.session.selectedID
        return VStack(spacing: 0) {
            Button {
                dismiss()
                onSelectTab(tab.id)
            } label: {
                VStack(spacing: 0) {
                    ZStack(alignment: .topTrailing) {
                        ZStack {
                            NagiMood.blue.softGradient
                            if let image = tabs.previews[tab.id] {
                                GeometryReader { geometry in
                                    Image(uiImage: image)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: geometry.size.width, height: geometry.size.height)
                                        .clipped()
                                }
                            } else {
                                VStack(spacing: 8) {
                                    NagiIconView(tab.url == nil ? .house : .globe, size: 28)
                                        .foregroundStyle(NagiMood.blue.accent)
                                    Text(tab.url == nil ? "浏览器主页" : (tab.url?.host ?? ""))
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(NagiStyle.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                        .frame(height: 158)
                        .clipped()

                        Button { tabs.close(tab.id) } label: {
                            NagiIconView(.close, size: 11)
                                .foregroundStyle(NagiStyle.primaryText)
                                .frame(width: 26, height: 26)
                                .background(.ultraThinMaterial, in: Circle())
                                .padding(10)
                        }
                        .accessibilityLabel("关闭\(tab.displayTitle)")
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(tab.displayTitle)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(NagiStyle.primaryText)
                            .lineLimit(1)
                        Text(tab.url?.host ?? "新标签页")
                            .font(.caption2)
                            .foregroundStyle(NagiStyle.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 11)
                    .background(NagiStyle.surface)
                }
            }
            .buttonStyle(NagiPressStyle())
            .accessibilityLabel("切换到\(tab.displayTitle)")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
        .clipShape(NagiShape.card(24))
        .overlay(
            NagiShape.card(24).strokeBorder(isSelected ? NagiMood.blue.accent : NagiStyle.hairline, lineWidth: isSelected ? 2 : 1)
        )
        .shadow(color: NagiStyle.shadow, radius: 12, y: 4)
    }
}
