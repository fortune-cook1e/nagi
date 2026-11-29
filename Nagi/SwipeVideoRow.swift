import SwiftUI

struct SwipeVideoRow: View {
    let video: VideoFile
    let progress: Double?
    var play: () -> Void
    var move: () -> Void
    var delete: () -> Void
    @State private var confirmingDelete = false

    var body: some View {
        Button(action: play) {
            VideoRow(video: video, progress: progress)
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            // Avoid the destructive role here: the row must remain until deletion is confirmed.
            Button { confirmingDelete = true } label: {
                NagiIconLabel(title: "删除", icon: .trash)
            }
            .tint(.red)

            Button(action: move) {
                NagiIconLabel(
                    title: video.isPrivate ? "移出私密" : "设为私密",
                    icon: video.isPrivate ? .lockKeyholeOpen : .lock
                )
            }
            .tint(NagiStyle.accent)
        }
        .alert("移入回收站？", isPresented: $confirmingDelete) {
            Button("取消", role: .cancel) {}
            Button("移入回收站", role: .destructive, action: delete)
        } message: {
            Text("「\(video.title)」将保留 7 天，期间可从回收站恢复。")
        }
    }
}
