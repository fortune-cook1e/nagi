import SwiftUI

struct SwipeVideoRow: View {
    let video: VideoFile
    let progress: Double?
    @Binding var openRow: URL?
    var play: () -> Void
    var move: () -> Void
    var delete: () -> Void
    @State private var dragOffset: CGFloat?
    @State private var dragOrigin: CGFloat?
    @State private var isHorizontal = false
    @State private var suppressTapUntil = Date.distantPast
    @State private var confirmingDelete = false
    private let width: CGFloat = 156
    private var open: Bool { openRow == video.id }

    var body: some View {
        ZStack(alignment: .trailing) {
            HStack(spacing: 4) {
                Button {
                    move()
                    openRow = nil
                } label: {
                    actionLabel(video.isPrivate ? "移出私密" : "设为私密", icon: video.isPrivate ? "lock.open" : "lock")
                }
                .background(NagiStyle.accent.opacity(0.2), in: RoundedRectangle(cornerRadius: 10))
                .foregroundStyle(NagiStyle.accent)
                Button {
                    if confirmingDelete { delete(); openRow = nil }
                    else { confirmingDelete = true }
                } label: {
                    actionLabel(confirmingDelete ? "确认删除" : "删除", icon: "trash")
                }
                .background(Color.red.opacity(0.22), in: RoundedRectangle(cornerRadius: 10))
                .foregroundStyle(.red)
            }
            .frame(width: width)
            .padding(.vertical, 12)
            .accessibilityHidden(!open)
            .allowsHitTesting(open)

            Button {
                guard Date.now >= suppressTapUntil else { return }
                if open { withAnimation(.easeOut(duration: 0.2)) { openRow = nil } }
                else { play() }
            } label: {
                VideoRow(video: video, progress: progress)
                    .background(NagiStyle.background)
            }
            .buttonStyle(.plain)
            .offset(x: dragOffset ?? (open ? -width : 0))
            .simultaneousGesture(DragGesture(minimumDistance: 10)
                .onChanged { value in
                    if dragOrigin == nil {
                        isHorizontal = abs(value.translation.width) > abs(value.translation.height)
                        dragOrigin = open ? -width : 0
                        if isHorizontal { openRow = video.id }
                    }
                    if isHorizontal {
                        suppressTapUntil = .now.addingTimeInterval(0.4)
                        dragOffset = min(0, max(-width, (dragOrigin ?? 0) + value.translation.width))
                    }
                }
                .onEnded { _ in
                    if isHorizontal {
                        suppressTapUntil = .now.addingTimeInterval(0.3)
                        withAnimation(.easeOut(duration: 0.2)) {
                            openRow = (dragOffset ?? 0) < -55 ? video.id : nil
                            dragOffset = nil
                        }
                    }
                    dragOrigin = nil
                    isHorizontal = false
                })
            .accessibilityAction(named: "显示视频操作") { openRow = video.id }
        }
        .clipped()
        .onChange(of: openRow) { _, value in
            if value != video.id { confirmingDelete = false }
        }
    }

    private func actionLabel(_ title: String, icon: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.body)
            Text(title).font(.caption)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .accessibilityLabel(title)
    }
}
