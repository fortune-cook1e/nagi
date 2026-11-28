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
                Text(video.title).font(.subheadline.weight(.medium)).foregroundStyle(.white)
                    .lineLimit(2).multilineTextAlignment(.leading)
                HStack(spacing: 5) {
                    Image(systemName: "cloud").accessibilityLabel("在线视频")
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
        Button { library.playOnline(video.id) } label: {
            OnlineVideoRow(video: video, store: library.online, loading: library.loadingOnlineID == video.id)
        }
        .buttonStyle(.plain)
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            let generation = library.vault.generation
            await library.online.repairCover(id: video.id, canAccess: {
                !video.isPrivate || (library.vault.isUnlocked && library.vault.generation == generation)
            })
        }
        .accessibilityLabel("播放\(video.title)")
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button { confirmingDelete = true } label: { Label("删除", systemImage: "trash") }.tint(.red)
            Button(action: move) { Label(video.isPrivate ? "移出私密" : "设为私密", systemImage: video.isPrivate ? "lock.open" : "lock") }
                .tint(NagiStyle.accent)
            Button { library.sourceRequestID = video.id } label: { Label("源网页", systemImage: "safari") }
                .tint(NagiStyle.accent)
        }
        .alert("移入回收站？", isPresented: $confirmingDelete) {
            Button("取消", role: .cancel) { }
            Button("移入回收站", role: .destructive) { library.trashOnline(video.id) }
        } message: { Text("「\(video.title)」的收藏记录将保留 7 天。") }
    }
}
