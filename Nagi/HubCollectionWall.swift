import SwiftUI

enum HubWallItem: Identifiable {
    case local(VideoFile), online(OnlineVideo), manga(MangaChapter), fragment(SavedFragment), web(BrowserBookmark)
    var id: String {
        switch self {
        case .local(let v): "local|" + v.id.absoluteString
        case .online(let v): "online|" + v.id.uuidString
        case .manga(let v): "manga|" + v.id.uuidString
        case .fragment(let v): "fragment|" + v.id
        case .web(let v): "web|" + v.id.uuidString
        }
    }
    var estimatedHeight: Double {
        switch self { case .manga: 300; case .web: 150; case .fragment: 190; default: 180 }
    }
}

struct HubCollectionWall: View {
    let library: LibraryModel
    let tabs: BrowserTabsModel
    let category: HubCategory
    let onManga: (UUID) -> Void
    let onBrowseManga: (MangaChapter) -> Void
    let onWeb: (URL) -> Void
    let onMoveLocal: (VideoFile) -> Void
    let onMoveOnline: (UUID) -> Void
    @State private var menuChapter: MangaChapter?
    @State private var showingMangaActions = false

    private var items: [HubWallItem] {
        var manga: [HubWallItem] = []
        var series = Set<String>()
        for chapter in library.manga.items(privateSpace: library.showingPrivate, unlocked: library.vault.isUnlocked) {
            if series.insert(chapter.book + "|" + (chapter.pageURL.host ?? "")).inserted { manga.append(.manga(chapter)) }
        }
        let local = library.displayedVideos.map(HubWallItem.local)
        let online = library.displayedOnlineVideos.map(HubWallItem.online)
        let fragments = library.savedFragments.map(HubWallItem.fragment)
        let web = library.showingPrivate ? [] : tabs.store.bookmarks.map(HubWallItem.web)
        switch category {
        case .all:
            let groups = [manga, local + online, web, fragments]
            return (0..<(groups.map(\.count).max() ?? 0)).flatMap { index in groups.compactMap { index < $0.count ? $0[index] : nil } }
        case .manga: return manga
        case .media:
            return (local + online + fragments).filter { item in
                switch item {
                case .local: library.mediaFilter.includes(.local)
                case .online: library.mediaFilter.includes(.online)
                case .fragment: library.mediaFilter.includes(.fragments)
                default: false
                }
            }
        case .web: return web
        case .local: return local
        case .online: return online
        case .fragments: return fragments
        }
    }
    private var columns: [[HubWallItem]] {
        var result: [[HubWallItem]] = [[], []]
        var heights = [0.0, 0.0]
        for item in items {
            let column = heights[0] <= heights[1] ? 0 : 1
            result[column].append(item)
            heights[column] += item.estimatedHeight + 14
        }
        return result
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if items.isEmpty {
                VStack(spacing: 14) {
                    NagiIconView(category == .manga ? .image : category == .web ? .bookmark : .film, size: 36)
                        .foregroundStyle(NagiMood.coral.accent)
                    Text(category == .manga ? "暂无漫画收藏" : "暂无收藏")
                        .font(.subheadline).foregroundStyle(NagiStyle.secondary)
                }.frame(maxWidth: .infinity, minHeight: 280)
            } else {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(0..<2, id: \.self) { column in
                        LazyVStack(spacing: 14) {
                            ForEach(columns[column]) { item in card(item) }
                        }.frame(maxWidth: .infinity)
                    }
                }
            }
        }.foregroundStyle(NagiStyle.primaryText).padding(.horizontal, 18)
        .nagiActions(isPresented: $showingMangaActions, title: menuChapter?.book ?? "漫画", subtitle: menuChapter?.title ?? "",
            icon: .image, isPrivate: menuChapter?.isPrivate ?? false, actions: [
                NagiAction(title: "查看章节", icon: .list) {
                    if let chapter = menuChapter { onBrowseManga(chapter) }
                },
                NagiAction(title: "继续阅读", icon: .play) {
                    if let chapter = menuChapter {
                        let peers = library.manga.items(privateSpace: library.showingPrivate, unlocked: library.vault.isUnlocked)
                            .filter { $0.book == chapter.book && $0.pageURL.host == chapter.pageURL.host }
                        let resume = peers.max { ($0.lastReadAt ?? .distantPast) < ($1.lastReadAt ?? .distantPast) } ?? chapter
                        onManga(resume.id)
                    }
                }
            ])
    }
    @ViewBuilder private func card(_ item: HubWallItem) -> some View {
        switch item {
        case .local(let video):
            HubLocalVideoCard(video: video, progress: library.history.fraction(for: video), isPrivate: video.isPrivate,
                onPlay: { library.selectedTimepoint = nil; library.currentVideo = video },
                onMovePrivate: { onMoveLocal(video) }, onDelete: { Task { await library.delete(video) } })
        case .online(let video):
            HubOnlineVideoCard(video: video, library: library, onMovePrivate: { onMoveOnline(video.id) }, onOpenSource: { onWeb(video.pageURL) })
        case .manga(let chapter):
            NagiCardButton(action: { onBrowseManga(chapter) }, onHold: { menuChapter = chapter; showingMangaActions = true }, holdIsPresented: showingMangaActions) {
                VStack(alignment: .leading, spacing: 0) {
                    MangaImage(url: chapter.images[0], source: chapter.pageURL, thumbnail: true, cacheCover: true)
                        .aspectRatio(0.75, contentMode: .fit).clipped()
                    VStack(alignment: .leading, spacing: 3) {
                        Text(chapter.book).font(.system(size: 13.5, weight: .semibold)).lineLimit(2)
                        let count = library.manga.items(privateSpace: library.showingPrivate, unlocked: library.vault.isUnlocked)
                            .filter { $0.book == chapter.book && $0.pageURL.host == chapter.pageURL.host }.count
                        Text("\(count) 个章节").font(.system(size: 11.5)).foregroundStyle(NagiStyle.secondary).lineLimit(1)
                    }.padding(12)
                }.background(NagiStyle.surface).clipShape(NagiShape.card())
            }.buttonStyle(NagiPressStyle())
        case .web(let bookmark):
            Button { onWeb(bookmark.url) } label: {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 5) {
                        WebsiteIconView(title: bookmark.title, data: tabs.store.iconData(for: bookmark), size: 32)
                        Text(bookmark.url.host ?? "网页").lineLimit(1)
                    }.font(.system(size: 11, weight: .semibold)).foregroundStyle(NagiMood.blue.accent)
                    Text(bookmark.title).font(.system(size: 15, weight: .bold)).lineLimit(3)
                    Text("已保存书签").font(.system(size: 11.5)).foregroundStyle(NagiStyle.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
                    .background(NagiMood.blue.softGradient).clipShape(NagiShape.card())
            }.buttonStyle(NagiPressStyle())
        case .fragment(let fragment):
            HubFragmentCard(fragment: fragment, library: library)
        }
    }
}
