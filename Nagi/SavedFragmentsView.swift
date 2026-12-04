import SwiftUI

struct SavedFragment: Identifiable {
    let source: LibraryVideoItem
    let key: String
    let point: VideoTimepoint
    var id: String { key + "|" + point.id.uuidString }
    var title: String {
        switch source { case .local(let v): v.title; case .online(let v): v.title }
    }
}

struct SavedFragmentsView: View {
    @Environment(NagiTheme.self) private var theme
    let library: LibraryModel
    private var fragments: [SavedFragment] { library.savedFragments }
    var body: some View {
        if fragments.isEmpty {
            VStack(spacing: 16) {
                Spacer()
                NagiIconView(.bookmark, size: 42)
                    .foregroundStyle(theme.mood.accent)
                    .accessibilityHidden(true)
                Text("暂无收藏片段")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(NagiStyle.primaryText)
                Text("播放视频时点击书签即可保存时间点片段")
                    .font(.subheadline)
                    .foregroundStyle(NagiStyle.secondary)
                Spacer()
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 14) {
                    ForEach(fragments) { fragment in
                        HubFragmentCard(fragment: fragment, library: library)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 4)
                .padding(.bottom, 24)
            }
        }
    }
}

extension LibraryModel {
    var savedFragments: [SavedFragment] {
        let local = self.showingPrivate ? self.displayedVideos : self.videos
        let remote = self.online.items(privateSpace: self.showingPrivate, unlocked: self.vault.isUnlocked)
        let sources = local.map(LibraryVideoItem.local) + remote.map(LibraryVideoItem.online)
        return sources.flatMap { source -> [SavedFragment] in
            let key: String
            switch source { case .local(let v): key = v.timepointKey; case .online(let v): key = v.timepointKey }
            return self.timepoints.points(key: key, allowed: !self.showingPrivate || self.vault.isUnlocked)
                .map { SavedFragment(source: source, key: key, point: $0) }
        }.sorted {
            let a = $0.point.createdAt ?? .distantPast, b = $1.point.createdAt ?? .distantPast
            return a == b ? $0.id < $1.id : a > b
        }
    }
}

struct HubFragmentCard: View {
    let fragment: SavedFragment
    let library: LibraryModel
    @State private var showingActions = false
    private var isPrivate: Bool {
        switch fragment.source { case .local(let v): v.isPrivate; case .online(let v): v.isPrivate }
    }
    private func play() {
        guard !isPrivate || library.vault.isUnlocked else { return }
        switch fragment.source {
        case .local(let v): library.selectedTimepoint = (v.id.absoluteString, fragment.point.time); library.currentVideo = v
        case .online(let v): library.selectedTimepoint = (v.id.uuidString, fragment.point.time); library.playOnline(v.id)
        }
    }
    var body: some View {
        NagiCardButton(action: play, onHold: { showingActions = true }, holdIsPresented: showingActions) {
            VStack(alignment: .leading, spacing: 0) {
                TimepointThumbnail(url: library.timepoints.existingThumbnailURL(point: fragment.point, key: fragment.key, allowed: !isPrivate || library.vault.isUnlocked), width: nil, height: nil, cornerRadius: 0)
                    .aspectRatio(4.0 / 3, contentMode: .fit).clipped()
                    .overlay(alignment: .topLeading) {
                        HStack(spacing: 4) {
                            NagiIconView(.bookmarkFill, size: 11)
                            Text(NagiStyle.timestamp(fragment.point.time)).monospacedDigit()
                        }.font(.system(size: 10.5, weight: .semibold)).padding(7)
                            .background(.black.opacity(0.6), in: Capsule()).foregroundStyle(.white).padding(9)
                    }
                Text(fragment.title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(NagiStyle.primaryText)
                    .multilineTextAlignment(.leading).lineLimit(2).padding(12)
            }.background(NagiStyle.surface).clipShape(NagiShape.card())
        }.buttonStyle(NagiPressStyle())
        .nagiActions(isPresented: $showingActions, title: fragment.title,
            subtitle: "收藏片段 · " + NagiStyle.timestamp(fragment.point.time), icon: .bookmark,
            isPrivate: isPrivate, actions: [
                NagiAction(title: "从 " + NagiStyle.timestamp(fragment.point.time) + " 播放", icon: .play, placement: .primary, perform: play),
                NagiAction(title: "查看完整视频", icon: .film) {
                    library.selectedTimepoint = nil
                    switch fragment.source {
                    case .local(let video): library.currentVideo = video
                    case .online(let video): library.playOnline(video.id)
                    }
                },
                NagiAction(title: "删除片段", icon: .trash, placement: .destructive, confirmation: "只删除时间点，保留原视频。") {
                    do { try library.timepoints.remove(pointID: fragment.point.id, key: fragment.key, allowed: !isPrivate || library.vault.isUnlocked) }
                    catch { library.errorMessage = "删除片段失败，原记录已保留，请重试。" }
                }
            ])
    }
}
