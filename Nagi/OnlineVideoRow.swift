import SwiftUI

struct OnlineVideoRow: View {
    let video: OnlineVideo
    let store: OnlineVideoStore
    var footer: String? = nil
    var loading = false
    var body: some View {
        HStack(spacing: 14) {
            TimepointThumbnail(url: store.availableCoverURL(video), width: 116, height: 74)
                .overlay(alignment: .bottomTrailing) {
                    Text(NagiStyle.timestamp(video.duration))
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .padding(4).background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4)).padding(5)
                }
            VStack(alignment: .leading, spacing: 8) {
                Text(video.title).font(.subheadline.weight(.medium)).foregroundStyle(NagiStyle.primaryText)
                    .lineLimit(2).multilineTextAlignment(.leading)
                HStack(spacing: 5) {
                    NagiIconView(.cloud).accessibilityLabel("在线视频")
                    Text(video.pageURL.host ?? "").lineLimit(1)
                    if loading { ProgressView().controlSize(.mini) }
                }.font(.caption).foregroundStyle(NagiStyle.secondary)
                if let footer { Text(footer).font(.caption).foregroundStyle(NagiStyle.secondary) }
                ProgressView(value: video.progress).tint(NagiStyle.accent)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 18).contentShape(Rectangle())
    }
}

struct SwipeOnlineVideoRow: View {
    let video: OnlineVideo
    let library: LibraryModel
    var move: () -> Void
    @Environment(\.scenePhase) private var scenePhase
    @State private var confirmingDelete = false
    var body: some View {
        Button {
            guard library.refreshingOnlineID != video.id else { return }
            library.selectedTimepoint = nil; library.cancelSourceRefresh(); library.playOnline(video.id)
        } label: {
            OnlineVideoRow(video: video, store: library.online, loading: library.loadingOnlineID == video.id || library.refreshingOnlineID == video.id)
                .padding(.trailing, library.refreshingOnlineID == video.id ? 44 : 0)
        }
        .buttonStyle(.plain)
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            let generation = library.vault.generation
            await library.online.repairCover(id: video.id, canAccess: {
                !video.isPrivate || (library.vault.isUnlocked && library.vault.generation == generation)
            })
        }
        .overlay(alignment: .trailing) {
            if library.refreshingOnlineID == video.id {
                Button { library.cancelSourceRefresh() } label: {
                    NagiIconView(.close).frame(width: 44, height: 44).background(NagiStyle.background)
                }.accessibilityLabel("取消刷新")
            }
        }
        .accessibilityLabel("播放\(video.title)")
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button { confirmingDelete = true } label: { NagiIconLabel(title: "删除", icon: .trash) }.tint(.red)
            Button(action: move) {
                NagiIconLabel(title: video.isPrivate ? "移出私密" : "设为私密",
                              icon: video.isPrivate ? .lockKeyholeOpen : .lock)
            }
                .tint(NagiStyle.accent)
            Button { library.requestSourceRefresh(video.id) } label: { NagiIconLabel(title: "刷新", icon: .refresh) }
                .tint(NagiStyle.accent)
                .disabled(library.refreshingOnlineID != nil)
        }
        .alert("移入回收站？", isPresented: $confirmingDelete) {
            Button("取消", role: .cancel) { }
            Button("移入回收站", role: .destructive) { library.trashOnline(video.id) }
        } message: { Text("「\(video.title)」的收藏记录将保留 7 天。") }
    }
}
