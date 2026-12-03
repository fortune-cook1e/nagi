import AVFoundation
import SwiftUI

struct MiniPlayerOverlay: View {
    let session: MiniPlayerSession
    let library: LibraryModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var width: CGFloat = 184
    @State private var pinchStartWidth: CGFloat?
    @State private var horizontalFraction: CGFloat = 1
    @State private var verticalFraction: CGFloat = 1
    @State private var dragOffset: CGSize = .zero
    @State private var controlsVisible = false
    @State private var controlsRevision = UUID()
    @State private var aspectRatio: CGFloat = 16 / 9

    var body: some View {
        GeometryReader { geometry in
            let safe = geometry.safeAreaInsets
            let edgeMargin: CGFloat = 8
            let maxWidth = max(160, geometry.size.width - safe.leading - safe.trailing - edgeMargin * 2)
            let maxHeight = max(120, geometry.size.height - safe.top - safe.bottom - 90)
            let ratio = min(max(aspectRatio, 0.5), 2.2)
            let clampedWidth = min(max(width, 148), maxWidth, maxHeight * ratio)
            let height = clampedWidth / ratio
            let minX = safe.leading + edgeMargin + clampedWidth / 2
            let maxX = max(minX, geometry.size.width - safe.trailing - edgeMargin - clampedWidth / 2)
            let minY = safe.top + 12 + height / 2
            let maxY = max(minY, geometry.size.height - safe.bottom - 62 - height / 2)
            let baseX = minX + (maxX - minX) * horizontalFraction
            let baseY = minY + (maxY - minY) * verticalFraction
            let centerX = min(max(baseX + dragOffset.width, minX), maxX)
            let centerY = min(max(baseY + dragOffset.height, minY), maxY)
            let progress = session.playback.duration > 0
                ? min(max(session.playback.position / session.playback.duration, 0), 1)
                : 0

            ZStack(alignment: .bottom) {
                MiniPlayerSurface(player: session.playback.player)
                    .frame(width: clampedWidth, height: height)
                    .onTapGesture {
                        controlsVisible.toggle()
                        if controlsVisible { controlsRevision = UUID() }
                    }
                if controlsVisible {
                    Color.black.opacity(0.35)
                        .frame(width: clampedWidth, height: height).allowsHitTesting(false)
                    overlayControls
                        .frame(width: clampedWidth, height: height)
                }
                GeometryReader { bar in
                    ZStack(alignment: .leading) {
                        Color.white.opacity(0.24)
                        NagiStyle.accent.frame(width: bar.size.width * progress)
                    }
                }
                .frame(width: clampedWidth, height: 2.5)
                .allowsHitTesting(false)
            }
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(.white.opacity(0.18), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.45), radius: 12, y: 4)
            .position(x: centerX, y: centerY)
            .gesture(
                DragGesture()
                    .onChanged { value in dragOffset = value.translation }
                    .onEnded { value in
                        let clampedX = min(max(baseX + value.translation.width, minX), maxX)
                        let clampedY = min(max(baseY + value.translation.height, minY), maxY)
                        horizontalFraction = maxX > minX ? (clampedX - minX) / (maxX - minX) : 1
                        verticalFraction = maxY > minY ? (clampedY - minY) / (maxY - minY) : 1
                        dragOffset = .zero
                    }
            )
            .simultaneousGesture(
                MagnifyGesture()
                    .onChanged { value in
                        let start = pinchStartWidth ?? clampedWidth
                        if pinchStartWidth == nil { pinchStartWidth = clampedWidth }
                        width = min(max(start * value.magnification, 148), min(maxWidth, maxHeight * ratio))
                    }
                    .onEnded { _ in pinchStartWidth = nil }
            )

        }
        .ignoresSafeArea()
        .task(id: session.id) {
            refreshAspectRatio()
        }
        .task(id: session.playback.isReady) {
            refreshAspectRatio()
        }
        .onReceive(session.playback.player.publisher(for: \.currentItem?.presentationSize)) { size in
            guard let size, size.width > 0, size.height > 0 else { return }
            aspectRatio = size.width / size.height
        }
        .task(id: controlsRevision) {
            guard controlsVisible else { return }
            let revision = controlsRevision
            do {
                try await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, revision == controlsRevision else { return }
                controlsVisible = false
            } catch { }
        }
        .onChange(of: session.playback.isPlaying) { _, playing in
            if playing && controlsVisible { controlsRevision = UUID() }
            else if !playing { controlsVisible = true; controlsRevision = UUID() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { session.playback.pause() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { notification in
            if let item = notification.object as? AVPlayerItem, item === session.playback.player.currentItem {
                session.playback.didFinish()
            }
        }
    }

    private func refreshAspectRatio() {
        guard let size = session.playback.player.currentItem?.presentationSize,
              size.width > 0, size.height > 0 else { return }
        aspectRatio = size.width / size.height
    }

    private func miniSkipButton(_ icon: NagiIcon, seconds: Double, label: String) -> some View {
        Button {
            _ = session.playback.skip(by: seconds)
            controlsRevision = UUID()
        } label: {
            NagiIconView(icon, size: 21).frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .disabled(!session.playback.isReady || session.playback.errorMessage != nil || session.playback.isSwitchingQuality)
        .accessibilityLabel(label)
    }

    private var overlayControls: some View {
        ZStack {
            VStack {
                HStack {
                    Button { library.expandMiniPlayer() } label: {
                        NagiIconView(.maximize, size: 13)
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("展开全屏")
                    Spacer()
                    Button { library.stopMiniPlayer() } label: {
                        NagiIconView(.close, size: 13)
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("关闭小窗")
                }
                .padding(4)
                Spacer()
            }
            HStack {
                miniSkipButton(.rewind, seconds: -10, label: "后退 10 秒")
                Spacer(minLength: 0)
                miniSkipButton(.fastForward, seconds: 10, label: "快进 10 秒")
            }.padding(.horizontal, 8)
            Button {
                session.playback.togglePlayback()
                controlsRevision = UUID()
            } label: {
                NagiIconView(session.playback.isPlaying ? .pause : .play, size: 22)
                    .frame(width: 44, height: 44)
                    .background(.black.opacity(0.45), in: Circle())
            }
            .accessibilityLabel(session.playback.isPlaying ? "暂停" : "播放")
        }
        .foregroundStyle(.white)
        .buttonStyle(.plain)
    }
}

private struct MiniPlayerSurface: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> VideoSurfaceView {
        let view = VideoSurfaceView()
        view.mode = .fit
        view.videoLayer.player = player
        return view
    }

    func updateUIView(_ view: VideoSurfaceView, context: Context) {
        if view.videoLayer.player !== player { view.videoLayer.player = player }
    }
}
