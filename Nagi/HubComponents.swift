import SwiftUI

enum HubCategory: Int, CaseIterable, Identifiable {
    case local = 0
    case online = 1
    case manga = 2
    case fragments = 3
    case all = 4, media = 5, web = 6

    var id: Int { rawValue }

    func title(privateSpace: Bool) -> String {
        switch self {
        case .local: privateSpace ? "视频" : "本地视频"
        case .online: "在线视频"
        case .manga: "漫画"
        case .fragments: "片段"
        case .all: "全部空间"
        case .media: "影音 & 片段"
        case .web: "网页剪藏"
        }
    }

    static func visibleCases(privateSpace: Bool) -> [HubCategory] {
        privateSpace ? [.all, .manga, .media] : [.all, .manga, .media, .web]
    }
}

enum HubResumeTarget: Equatable {
    case local(VideoFile, progress: Double)
    case online(OnlineVideo)
    case manga(MangaChapter, progress: Double)

    var kicker: String {
        switch self {
        case .local, .online: "继续观看"
        case .manga: "继续阅读"
        }
    }

    var title: String {
        switch self {
        case .local(let video, _): video.title
        case .online(let video): video.title
        case .manga(let chapter, _): chapter.book
        }
    }

    var subtitle: String {
        switch self {
        case .local(_, let progress):
            "本地视频 · 已看 \(Int(progress * 100))%"
        case .online(let video):
            "\(video.pageURL.host ?? "在线视频") · 已看 \(Int(video.progress * 100))%"
        case .manga(let chapter, let progress):
            "\(chapter.title.isEmpty ? "第 \(chapter.position) 页" : chapter.title) · \(Int(progress * 100))%"
        }
    }

    var actionTitle: String {
        switch self {
        case .local, .online: "接着看"
        case .manga: "接着读"
        }
    }

    var progress: Double {
        switch self {
        case .local(_, let p): p
        case .online(let v): v.progress
        case .manga(_, let p): p
        }
    }

    static func resolve(
        category: HubCategory,
        localVideos: [VideoFile],
        onlineVideos: [OnlineVideo],
        mangaChapters: [MangaChapter],
        historyFraction: (VideoFile) -> Double?
    ) -> HubResumeTarget? {
        switch category {
        case .manga:
            return latestManga(from: mangaChapters)
        case .online:
            return latestOnline(from: onlineVideos) ?? latestLocal(from: localVideos, historyFraction: historyFraction)
        case .all:
            if let manga = latestManga(from: mangaChapters.filter { $0.lastReadAt != nil }) { return manga }
            return latestOnline(from: onlineVideos) ?? latestLocal(from: localVideos, historyFraction: historyFraction)
        case .media, .web, .local, .fragments:
            if let local = latestLocal(from: localVideos, historyFraction: historyFraction) { return local }
            if let online = latestOnline(from: onlineVideos) { return online }
            return latestManga(from: mangaChapters)
        }
    }

    private static func latestManga(from chapters: [MangaChapter]) -> HubResumeTarget? {
        let active = chapters
            .filter { $0.completedAt == nil }
            .max { max($0.lastReadAt ?? .distantPast, $0.updatedAt) < max($1.lastReadAt ?? .distantPast, $1.updatedAt) }
        guard let target = active ?? chapters.first else { return nil }
        let total = max(1, target.images.count)
        let fraction = target.completedAt != nil ? 1.0 : min(0.96, max(0.05, Double(max(0, target.position - 1)) / Double(total)))
        return .manga(target, progress: fraction)
    }

    private static func latestOnline(from videos: [OnlineVideo]) -> HubResumeTarget? {
        if let inProgress = videos.first(where: { $0.progress > 0.01 && $0.progress < 0.98 }) {
            return .online(inProgress)
        }
        return videos.first.map(HubResumeTarget.online)
    }

    private static func latestLocal(from videos: [VideoFile], historyFraction: (VideoFile) -> Double?) -> HubResumeTarget? {
        for video in videos {
            if let fraction = historyFraction(video), fraction > 0.01 && fraction < 0.98 {
                return .local(video, progress: fraction)
            }
        }
        if let first = videos.first {
            return .local(first, progress: historyFraction(first) ?? 0)
        }
        return nil
    }
}

struct NagiHubHeader: View {
    @Environment(NagiTheme.self) private var theme
    @Environment(\.colorScheme) private var colorScheme
    let showingPrivate: Bool
    let vaultEnabled: Bool
    let vaultEntryVisible: Bool
    let onExitPrivate: () -> Void
    let onRequestPrivate: () -> Void
    let onOpenFragments: () -> Void
    let onImport: () -> Void
    let onOpenTrash: () -> Void
    let onOpenSettings: () -> Void

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 EEEE"
        return formatter
    }()

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 8) {
                    if showingPrivate {
                        Button(action: onExitPrivate) {
                            HStack(spacing: 4) {
                                NagiIconView(.chevronLeft, size: 11)
                                Text("返回普通空间")
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(NagiStyle.primaryText)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(NagiStyle.surfaceSecondary, in: Capsule())
                        }
                        .buttonStyle(NagiPressStyle())
                        .accessibilityLabel("返回普通空间")
                    } else {
                        Text(Self.dateFormatter.string(from: .now))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(NagiStyle.secondary)
                        Button { theme.cycleMood() } label: {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(theme.mood.accent)
                                    .frame(width: 7, height: 7)
                                Text(theme.mood.title)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(NagiStyle.primaryText)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(NagiStyle.surfaceSecondary, in: Capsule())
                        }.buttonStyle(NagiPressStyle())
                        .accessibilityLabel("切换主题情绪色，当前\(theme.mood.title)")
                    }
                }

            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                if !showingPrivate && (!vaultEnabled || vaultEntryVisible) {
                    circleButton(icon: .lock, label: "进入私密空间", action: onRequestPrivate)
                }
                circleButton(icon: .sun, label: "切换日夜画布") {
                    theme.toggleCanvas(currentSystemScheme: colorScheme)
                }

            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 6)
        .padding(.bottom, 12)
    }

    private func circleButton(icon: NagiIcon, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            NagiIconView(icon, size: 16)
                .foregroundStyle(NagiStyle.primaryText)
                .frame(width: 38, height: 38)
                .background(NagiStyle.surface, in: Circle())
                .overlay(Circle().strokeBorder(NagiStyle.hairline, lineWidth: 1))
                .shadow(color: NagiStyle.shadow, radius: 8, y: 3)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(NagiPressStyle())
        .accessibilityLabel(label)
    }
}

struct NagiFilterPills: View {
    let categories: [HubCategory]
    let selected: HubCategory
    let showingPrivate: Bool
    let onSelect: (HubCategory) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(categories) { category in
                    let isSelected = category == selected
                    Button {
                        onSelect(category)
                    } label: {
                        Text(category.title(privateSpace: showingPrivate))
                            .font(.system(size: 13.5, weight: .semibold))
                            .padding(.horizontal, 15)
                            .padding(.vertical, 8)
                            .background(
                                isSelected ? NagiStyle.primaryText : NagiStyle.surface,
                                in: Capsule()
                            )
                            .foregroundStyle(isSelected ? NagiStyle.background : NagiStyle.secondary)
                            .overlay(
                                Capsule().strokeBorder(isSelected ? .clear : NagiStyle.hairline, lineWidth: 1)
                            )
                            .shadow(color: isSelected ? NagiStyle.shadow : .clear, radius: 8, y: 3)
                    }
                    .buttonStyle(NagiPressStyle())
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 14)
        }
    }
}

struct NagiBentoFocusRow: View {
    @Environment(NagiTheme.self) private var theme
    let resumeTarget: HubResumeTarget?
    let fragmentCount: Int
    let videoCount: Int
    let mangaSeriesCount: Int
    let isImporting: Bool
    let onResume: (HubResumeTarget) -> Void
    let onOpenFragments: () -> Void
    let onOpenBrowser: () -> Void
    let onImport: () -> Void

    var body: some View {
        GeometryReader { geometry in
        HStack(spacing: 11) {
            primaryCard
                .frame(width: (geometry.size.width - 11) * 0.575, height: 166)

            Button(action: onOpenFragments) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 5) {
                        Circle().fill(NagiMood.amber.accent).frame(width: 7, height: 7)
                        Text("收藏片段").font(.caption2.weight(.bold))
                    }.foregroundStyle(NagiStyle.primaryText.opacity(0.72))
                    NagiIconView(.bookmark, size: 21).foregroundStyle(NagiMood.amber.accent)
                        .frame(width: 38, height: 38).background(NagiStyle.surface, in: RoundedRectangle(cornerRadius: 13))
                    Spacer(minLength: 0)
                    Text("留住这一刻").font(.subheadline.weight(.bold))
                    Text("查看收藏的时间点").font(.caption2).foregroundStyle(NagiStyle.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .padding(14).foregroundStyle(NagiStyle.primaryText)
                    .background(NagiMood.amber.softGradient, in: NagiShape.card(22))
            }.buttonStyle(NagiPressStyle()).accessibilityLabel("查看 \(fragmentCount) 个收藏片段")
                .frame(maxWidth: .infinity, minHeight: 166, maxHeight: 166)

        }
        }.frame(height: 166)
        .padding(.horizontal, 18)
        .padding(.bottom, 16)
    }

    @ViewBuilder
    private var primaryCard: some View {
        if let target = resumeTarget {
            Button { onResume(target) } label: {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 5) {
                        Circle().fill(NagiMood.coral.accent).frame(width: 7, height: 7)
                        Text(target.kicker)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(NagiStyle.primaryText.opacity(0.72))
                    }
                    .padding(.bottom, 6)

                    Text(target.title)
                        .font(.headline.weight(.bold))
                        .foregroundStyle(NagiStyle.primaryText)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    Text(target.subtitle)
                        .font(.caption)
                        .foregroundStyle(NagiStyle.primaryText.opacity(0.74))
                        .lineLimit(1)
                        .padding(.top, 3)

                    Spacer(minLength: 8)

                    ProgressView(value: max(0.04, target.progress))
                        .tint(NagiMood.coral.accent)
                        .padding(.bottom, 10)

                    HStack(spacing: 5) {
                        NagiIconView(.play, size: 10)
                        Text(target.actionTitle)
                    }
                    .font(.caption.weight(.bold))
                    .foregroundStyle(NagiStyle.primaryText)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .padding(15)
                .background(NagiMood.coral.softGradient, in: NagiShape.card(NagiShape.bentoRadius))
                .overlay(NagiShape.card(NagiShape.bentoRadius).strokeBorder(NagiStyle.hairline, lineWidth: 1))
            }
            .buttonStyle(NagiPressStyle())
        } else {
            Button(action: onImport) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 5) {
                        Circle().fill(NagiMood.coral.accent).frame(width: 7, height: 7)
                        Text("个人媒体库")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(NagiStyle.primaryText.opacity(0.72))
                    }
                    Text("导入你的第一个视频")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(NagiStyle.primaryText)
                        .multilineTextAlignment(.leading)
                    Text("支持本地 MP4 或网页发现")
                        .font(.caption)
                        .foregroundStyle(NagiStyle.primaryText.opacity(0.72))
                    Spacer(minLength: 6)
                    HStack(spacing: 5) {
                        NagiIconView(.plus, size: 11)
                        Text("导入 MP4")
                    }
                    .font(.caption.weight(.bold))
                    .foregroundStyle(NagiStyle.primaryText)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .padding(15)
                .background(NagiMood.coral.softGradient, in: NagiShape.card(NagiShape.bentoRadius))
                .overlay(NagiShape.card(NagiShape.bentoRadius).strokeBorder(NagiStyle.hairline, lineWidth: 1))
            }
            .buttonStyle(NagiPressStyle())
            .disabled(isImporting)
        }
    }
}

struct HubLocalVideoCard: View {
    @Environment(NagiTheme.self) private var theme
    let video: VideoFile
    let progress: Double?
    let isPrivate: Bool
    let onPlay: () -> Void
    let onMovePrivate: () -> Void
    let onDelete: () -> Void
    @State private var showingActions = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            NagiCardButton(action: onPlay, onHold: { showingActions = true }, holdIsPresented: showingActions) {
                VStack(alignment: .leading, spacing: 0) {
                    ZStack {
                        LocalVideoThumbnail(video: video, iconSize: 24, badgePadding: 8)
                            .aspectRatio(16 / 10, contentMode: .fill)
                            .clipped()
                        Circle()
                            .fill(.black.opacity(0.35))
                            .frame(width: 34, height: 34)
                            .overlay(NagiIconView(.play, size: 12).foregroundStyle(.white))
                            .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
                    }
                    .overlay(alignment: .bottomLeading) {
                        if let progress, progress > 0.02 {
                            ProgressView(value: progress)
                                .tint(theme.mood.accent)
                                .padding(.horizontal, 8)
                                .padding(.bottom, 5)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(video.title)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(NagiStyle.primaryText)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        HStack {
                            Text(ByteCountFormatter.string(fromByteCount: video.size, countStyle: .file))
                            Spacer(minLength: 4)
                            if isPrivate {
                                NagiIconView(.lock, size: 11)
                            }
                        }
                        .font(.caption2)
                        .foregroundStyle(NagiStyle.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                }
            }
            .buttonStyle(NagiPressStyle())
        }
        .background(NagiStyle.surface, in: NagiShape.card())
        .clipShape(NagiShape.card())
        .overlay(NagiShape.card().strokeBorder(NagiStyle.hairline, lineWidth: 1))
        .shadow(color: NagiStyle.shadow, radius: 10, y: 4)
        .nagiActions(isPresented: $showingActions, title: video.title, subtitle: "本地视频", icon: .film,
            isPrivate: isPrivate, actions: [
                NagiAction(title: "播放", icon: .play, placement: .primary, perform: onPlay),
                NagiAction(title: isPrivate ? "移出私密" : "移入私密", icon: isPrivate ? .lockKeyholeOpen : .lock, perform: onMovePrivate),
                NagiAction(title: "删除视频", icon: .trash, placement: .destructive,
                    confirmation: "移入回收站，7 天内可以恢复。", perform: onDelete)
            ])
        .accessibilityElement(children: .combine)
        .accessibilityLabel("播放 \(video.title)")
    }
}

struct HubOnlineVideoCard: View {
    @Environment(NagiTheme.self) private var theme
    @Environment(\.scenePhase) private var scenePhase
    let video: OnlineVideo
    let library: LibraryModel
    let onMovePrivate: () -> Void
    var onOpenSource: () -> Void = {}
    @State private var showingActions = false

    private var isBusy: Bool {
        library.loadingOnlineID == video.id || library.refreshingOnlineID == video.id
    }

    private func playVideo() {
        guard !isBusy else { return }
        library.selectedTimepoint = nil
        library.cancelSourceRefresh()
        library.playOnline(video.id)
    }

    var body: some View {
        NagiCardButton(action: playVideo, onHold: { showingActions = true }, holdIsPresented: showingActions) {
            VStack(alignment: .leading, spacing: 0) {
                ZStack {
                    TimepointThumbnail(url: library.online.availableCoverURL(video), width: nil, height: nil, cornerRadius: 0)
                        .aspectRatio(16 / 10, contentMode: .fill)
                        .clipped()
                    if isBusy {
                        VStack(spacing: 8) {
                            ProgressView().tint(.white)
                            Text(library.refreshingOnlineID == video.id ? "正在刷新来源…" : "正在准备播放…")
                                .font(.caption.weight(.medium))
                        }.foregroundStyle(.white).padding(14)
                            .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 16))
                            .accessibilityElement(children: .combine).accessibilityAddTraits(.updatesFrequently)
                    } else {
                        Circle()
                            .fill(.black.opacity(0.35))
                            .frame(width: 34, height: 34)
                            .overlay(NagiIconView(.play, size: 12).foregroundStyle(.white))
                    }
                }
                .overlay(alignment: .topLeading) {
                    HStack(spacing: 4) {
                        NagiIconView(.cloud, size: 10)
                        Text("在线")
                    }
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.55), in: Capsule())
                    .padding(8)
                }
                .overlay(alignment: .bottomTrailing) {
                    if video.duration.isFinite && video.duration > 0 {
                        Text(NagiStyle.timestamp(video.duration))
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(.black.opacity(0.65), in: Capsule())
                            .padding(8)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if video.progress > 0.02 {
                        ProgressView(value: video.progress)
                            .tint(theme.mood.accent)
                            .padding(.horizontal, 8)
                            .padding(.bottom, 5)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(video.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(NagiStyle.primaryText)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    HStack(spacing: 4) {
                        Text(video.pageURL.host ?? "在线视频")
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if library.refreshingOnlineID == video.id {
                            Button { library.cancelSourceRefresh() } label: {
                                NagiIconView(.close, size: 12)
                            }
                            .accessibilityLabel("取消刷新")
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(NagiStyle.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
        }
        .buttonStyle(NagiPressStyle())
        .background(NagiStyle.surface, in: NagiShape.card())
        .clipShape(NagiShape.card())
        .overlay(NagiShape.card().strokeBorder(NagiStyle.hairline, lineWidth: 1))
        .shadow(color: NagiStyle.shadow, radius: 10, y: 4)
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            let generation = library.vault.generation
            await library.online.repairCover(id: video.id, canAccess: {
                !video.isPrivate || (library.vault.isUnlocked && library.vault.generation == generation)
            })
        }
        .nagiActions(isPresented: $showingActions, title: video.title, subtitle: video.pageURL.host ?? "", icon: .film,
            isPrivate: video.isPrivate, actions: [
                NagiAction(title: "播放", icon: .play, placement: .primary, enabled: !isBusy, perform: playVideo),
                NagiAction(title: "源网页", icon: .globe, placement: .shortcut, perform: onOpenSource),
                NagiAction(title: "刷新来源", icon: .refresh, placement: .shortcut, enabled: library.refreshingOnlineID == nil) { library.requestSourceRefresh(video.id) },
                NagiAction(title: video.isPrivate ? "移出私密" : "移入私密", icon: video.isPrivate ? .lockKeyholeOpen : .lock, placement: .shortcut, perform: onMovePrivate),
                NagiAction(title: "复制链接", icon: .layers, placement: .shortcut) { UIPasteboard.general.url = video.pageURL; library.feedback.show("已复制链接") },
                NagiAction(title: "删除收藏", icon: .trash, placement: .destructive,
                    confirmation: "移入回收站，7 天内可以恢复。") { library.trashOnline(video.id) }
            ])
        .accessibilityLabel("播放\(video.title)")
    }
}

struct HubScrollObservation: ViewModifier {
    let onOffset: (CGFloat) -> Void
    func body(content: Content) -> some View {
        content.simultaneousGesture(
            DragGesture(minimumDistance: 12).onChanged { value in
                guard abs(value.translation.height) > abs(value.translation.width) else { return }
                // Observe the user's direction without competing with the ScrollView.
                let offset = value.translation.height < 0 ? value.translation.height - 40 : value.translation.height
                onOffset(offset)
            }
        )
    }
}
