import AVFoundation
import SwiftUI
import UIKit

enum VideoDisplayMode: String, CaseIterable, Identifiable {
    case fit = "适应", fill = "填充", stretch = "拉伸", wide = "16:9", classic = "4:3"
    var id: String { rawValue }
}
private enum PlayerMenu: String, Identifiable { case speed, display; var id: String { rawValue } }

struct PlaybackView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var playback: PlaybackModel
    var onShake: () -> Void
    @State private var controls = true
    @State private var controlsGeneration = 0
    @State private var menu: PlayerMenu?
    @State private var displayMode = VideoDisplayMode.fit
    @State private var landscape = false
    @State private var dismissal = PlaybackDismissal()
    @State private var viewportIsPortrait = true
    @State private var feedback: String?
    @State private var dragStart: Double?
    @State private var dragAxis: Bool?
    @State private var brightnessStart: CGFloat = 0.5
    @State private var volumeStart: Float = 1
    @State private var requestedVolume: Float?
    @State private var originalBrightness: CGFloat?
    @State private var suppressTapUntil = Date.distantPast

    init(video: VideoFile, history: PlaybackHistory, onShake: @escaping () -> Void) {
        _playback = State(initialValue: PlaybackModel(video: video, history: history))
        self.onShake = onShake
    }

    var body: some View {
        GeometryReader { geometry in
            let safeArea = controlInsets(geometry.safeAreaInsets)
            let fullCanvas = landscape || dismissal.awaitingPortrait
            let playerHeight = fullCanvas ? geometry.size.height : geometry.size.width * 9 / 16
            ZStack {
                playerCanvas(size: CGSize(width: geometry.size.width, height: playerHeight), safeArea: safeArea)
                if !fullCanvas {
                    VStack(spacing: 0) {
                        normalHeader.padding(.top, safeArea.top)
                        Spacer(minLength: 0)
                        videoDetails.padding(.bottom, safeArea.bottom)
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .background(fullCanvas ? Color.black : NagiStyle.background)
            .onAppear { viewportChanged(to: geometry.size) }
            .onChange(of: geometry.size) { _, size in viewportChanged(to: size) }
        }
        .ignoresSafeArea()
        .background(.black)
        .allowsHitTesting(!dismissal.awaitingPortrait)
        .preferredColorScheme(.dark)
        .foregroundStyle(.white)
        .tint(NagiStyle.accent)
        .statusBarHidden(landscape || dismissal.awaitingPortrait)
        .persistentSystemOverlays(landscape || dismissal.awaitingPortrait ? .hidden : .automatic)
        .background(ShakeDetector(onShake: onShake).frame(width: 0, height: 0))
        .background(SystemVolumeSlider(level: requestedVolume).frame(width: 1, height: 1).opacity(0.01).accessibilityHidden(true))
        .onAppear {
            originalBrightness = ScreenOrientation.scene?.screen.brightness
            ScreenOrientation.set(landscape: false)
        }
        .task {
            playback.isAppActive = scenePhase == .active
            await playback.run()
        }
        .task(id: controlsGeneration) {
            guard controls, playback.isPlaying, menu == nil else { return }
            do {
                try await Task.sleep(for: .seconds(3))
                if playback.isPlaying && !playback.isScrubbing && menu == nil { controls = false }
            } catch { }
        }
        .task(id: playback.resumeNotice) {
            guard playback.resumeNotice else { return }
            do { try await Task.sleep(for: .seconds(4)); playback.resumeNotice = false } catch { }
        }
        .onChange(of: playback.isPlaying) { _, playing in
            UIApplication.shared.isIdleTimerDisabled = playing
            showControls()
        }
        .onChange(of: scenePhase) { _, phase in
            playback.isAppActive = phase == .active
            if phase != .active {
                playback.pause(); controls = true
                suppressTapUntil = .distantPast; feedback = nil; dragStart = nil; dragAxis = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { notification in
            if let item = notification.object as? AVPlayerItem, item === playback.player.currentItem { playback.didFinish() }
        }
        .onChange(of: menu) { _, _ in showControls() }
        .overlay {
            if let menu {
                ZStack(alignment: .bottom) {
                    Color.black.opacity(0.45).ignoresSafeArea().onTapGesture { self.menu = nil }
                    playerPanel(menu)
                }
            }
        }
        .onDisappear {
            playback.stop()
            UIApplication.shared.isIdleTimerDisabled = false
            if let originalBrightness { ScreenOrientation.scene?.screen.brightness = originalBrightness }
            if ScreenOrientation.allowed != .portrait { ScreenOrientation.set(landscape: false) }
        }
        .overlay {
            if scenePhase != .active && playback.video.isPrivate {
                Color.black.ignoresSafeArea().overlay(Image(systemName: "lock.fill").font(.largeTitle))
            }
        }
    }

    private func playerCanvas(size: CGSize, safeArea: EdgeInsets) -> some View {
        ZStack {
            Color.black
            PlayerSurface(player: playback.player, mode: displayMode)
                .contentShape(Rectangle())
                .gesture(TapGesture(count: 2).onEnded {
                    guard Date.now >= suppressTapUntil else { return }
                    playback.togglePlayback(); showControls()
                }.exclusively(before: TapGesture().onEnded {
                    guard Date.now >= suppressTapUntil else { return }
                    controls.toggle(); controlsGeneration += 1
                }))
                .simultaneousGesture(DragGesture(minimumDistance: 12)
                    .onChanged { value in drag(value, size: size) }
                    .onEnded { _ in
                        if dragAxis == true { playback.seek(to: playback.position) }
                        dragStart = nil; dragAxis = nil; feedback = nil
                        suppressTapUntil = .now.addingTimeInterval(0.3)
                        showControls()
                    })
                .onLongPressGesture(minimumDuration: 0.35, maximumDistance: 12, pressing: { pressing in
                    if !pressing && playback.temporarilyFast {
                        playback.endFastPlayback()
                        suppressTapUntil = .now.addingTimeInterval(0.2)
                    }
                }, perform: {
                    playback.beginFastPlayback()
                    if playback.temporarilyFast { suppressTapUntil = .distantFuture }
                })
            if !playback.isReady && playback.errorMessage == nil { ProgressView().tint(.white) }
            if let message = playback.errorMessage {
                VStack(spacing: 16) {
                    Label("无法播放", systemImage: "exclamationmark.triangle").font(.title3)
                    Text(message).font(.subheadline).multilineTextAlignment(.center)
                    Button("返回视频列表") { close() }.buttonStyle(.bordered)
                }.padding(32)
            }
            if controls {
                chrome(safeArea: landscape ? safeArea : EdgeInsets())
            }
            if let feedback {
                Text(feedback).font(.subheadline.monospacedDigit()).padding(14)
                    .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 10))
                    .allowsHitTesting(false)
            } else if playback.temporarilyFast {
                Label("2× 倍速播放中", systemImage: "forward.fill")
                    .font(.subheadline).padding(12)
                    .background(.black.opacity(0.65), in: Capsule())
                    .frame(maxHeight: .infinity, alignment: .top).padding(.top, 65)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private var normalHeader: some View {
        HStack(spacing: 12) {
            iconButton("chevron.left", label: "返回视频列表", action: close)
            Text("正在播放").font(.subheadline.weight(.medium))
            Spacer()
        }
        .padding(.horizontal, 12).padding(.vertical, 4)
    }

    private var videoDetails: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(playback.video.title).font(.title3.weight(.medium)).lineLimit(2)
            Text(playback.video.url.lastPathComponent).font(.caption).foregroundStyle(NagiStyle.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(24)
    }

    private func chrome(safeArea: EdgeInsets) -> some View {
        VStack(spacing: 0) {
            if landscape {
                HStack(spacing: 12) {
                    iconButton("chevron.left", label: "返回视频列表", action: close)
                    Text(playback.video.title).font(.subheadline.weight(.medium)).lineLimit(1)
                    Spacer(minLength: 8)
                }
                .padding(.leading, max(16, safeArea.leading))
                .padding(.trailing, max(16, safeArea.trailing))
                .padding(.top, max(8, safeArea.top))
                .padding(.bottom, 20)
                .background(LinearGradient(colors: [.black.opacity(0.8), .clear], startPoint: .top, endPoint: .bottom))
            }
            Spacer(minLength: 0)
            if playback.resumeNotice {
                HStack(spacing: 14) {
                    Text("已接着上次的位置播放").font(.caption)
                    Button("从头播放") { playback.seek(to: 0); playback.resumeNotice = false }
                        .font(.caption).foregroundStyle(NagiStyle.accent)
                }
                .padding(12).background(.black.opacity(0.7), in: Capsule())
            }
            VStack(spacing: 4) {
                CompactPlaybackSlider(
                    value: $playback.position,
                    upperBound: max(playback.duration, 1),
                    enabled: playback.isReady && playback.errorMessage == nil,
                    onEditingChanged: { editing in
                        if editing { playback.isScrubbing = true }
                        else { playback.seek(to: playback.position) }
                        showControls()
                    }
                )
                .frame(height: 28)
                .accessibilityLabel("播放进度")
                HStack {
                    Text(NagiStyle.timestamp(playback.position)); Spacer(); Text(NagiStyle.timestamp(playback.duration))
                }.font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.8))
                HStack {
                    iconButton(playback.isPlaying ? "pause.fill" : "play.fill", label: playback.isPlaying ? "暂停" : "播放") {
                        playback.togglePlayback(); showControls()
                    }.disabled(!playback.isReady)
                    Spacer()
                    Button(String(format: "%g×", playback.speed)) { menu = .speed }
                        .padding(12).accessibilityLabel("播放倍速")
                    Button(displayMode.rawValue == "适应" ? "画面" : displayMode.rawValue) { menu = .display }.padding(12)
                    iconButton(landscape ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", label: landscape ? "退出全屏" : "全屏播放") {
                        landscape.toggle()
                        ScreenOrientation.set(landscape: landscape)
                        showControls()
                    }
                }.font(.subheadline)
            }
            .padding(.leading, max(24, safeArea.leading))
            .padding(.trailing, max(24, safeArea.trailing))
            .padding(.top, landscape ? 20 : 8)
            .padding(.bottom, landscape ? max(12, safeArea.bottom) : 6)
            .background(LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom))
        }
    }

    private func playerPanel(_ selected: PlayerMenu) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(selected == .speed ? "播放速度" : "画面显示").font(.headline)
                Spacer()
                iconButton("xmark", label: "关闭选项") { menu = nil }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 12) {
                if selected == .speed {
                    ForEach([Float(0.5), 0.75, 1, 1.25, 1.5, 2], id: \.self) { speed in
                        option(String(format: "%g×", speed), selected: playback.speed == speed) {
                            playback.setSpeed(speed); menu = nil
                        }
                    }
                } else {
                    ForEach(VideoDisplayMode.allCases) { mode in
                        option(mode.rawValue, selected: displayMode == mode) { displayMode = mode; menu = nil }
                    }
                }
            }
        }
        .padding(.horizontal, 24).padding(.top, 12)
        .padding(.bottom, max(20, ScreenOrientation.scene?.windows.first(where: \.isKeyWindow)?.safeAreaInsets.bottom ?? 0))
        .frame(maxWidth: 640)
        .background(NagiStyle.surface, in: RoundedRectangle(cornerRadius: 20))
        .padding(.horizontal, 12).padding(.bottom, 8)
    }

    private func option(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).frame(maxWidth: .infinity).padding(14)
                .background(selected ? NagiStyle.accent.opacity(0.2) : NagiStyle.surface, in: RoundedRectangle(cornerRadius: 10))
                .foregroundStyle(selected ? NagiStyle.accent : .white)
        }.buttonStyle(.plain)
    }

    private func iconButton(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 20)).frame(width: 44, height: 44).contentShape(Rectangle())
        }.accessibilityLabel(label)
    }

    private func controlInsets(_ geometryInsets: EdgeInsets) -> EdgeInsets {
        guard let window = ScreenOrientation.scene?.windows.first(where: \.isKeyWindow) else { return geometryInsets }
        let actual = window.safeAreaInsets
        return EdgeInsets(top: max(geometryInsets.top, actual.top),
                          leading: max(geometryInsets.leading, actual.left),
                          bottom: max(geometryInsets.bottom, actual.bottom),
                          trailing: max(geometryInsets.trailing, actual.right))
    }

    private func showControls() { controls = true; controlsGeneration += 1 }
    private func close() {
        guard !dismissal.awaitingPortrait else { return }
        playback.stop()
        menu = nil
        if dismissal.requestClose(isPortrait: viewportIsPortrait) {
            ScreenOrientation.set(landscape: false)
            dismiss()
        } else {
            controls = false
            landscape = false
            ScreenOrientation.set(landscape: false, onFailure: {
                dismissal = PlaybackDismissal()
                dismiss()
            })
        }
    }

    private func viewportChanged(to size: CGSize) {
        viewportIsPortrait = size.width <= size.height
        if dismissal.didResize(isPortrait: viewportIsPortrait) { dismiss() }
    }

    private func drag(_ value: DragGesture.Value, size: CGSize) {
        guard playback.isReady, playback.errorMessage == nil, !playback.temporarilyFast else { return }
        if dragStart == nil {
            dragStart = playback.position
            dragAxis = abs(value.translation.width) > abs(value.translation.height)
            brightnessStart = ScreenOrientation.scene?.screen.brightness ?? 0.5
            volumeStart = AVAudioSession.sharedInstance().outputVolume
        }
        suppressTapUntil = .distantFuture
        if dragAxis == true {
            playback.isScrubbing = true
            let change = Double(value.translation.width / max(size.width, 1)) * min(playback.duration, 180)
            playback.position = min(max((dragStart ?? 0) + change, 0), playback.duration)
            feedback = "\(NagiStyle.timestamp(playback.position)) / \(NagiStyle.timestamp(playback.duration))"
        } else if value.startLocation.x < size.width / 2 {
            let level = min(1, max(0, brightnessStart - value.translation.height / max(size.height, 1)))
            ScreenOrientation.scene?.screen.brightness = level
            feedback = "亮度 \(Int(level * 100))%"
        } else {
            let level = min(1, max(0, volumeStart - Float(value.translation.height / max(size.height, 1))))
            requestedVolume = level
            feedback = "音量 \(Int(level * 100))%"
        }
    }
}

private struct PlayerSurface: UIViewRepresentable {
    let player: AVPlayer
    let mode: VideoDisplayMode
    func makeUIView(context: Context) -> VideoSurfaceView { VideoSurfaceView() }
    func updateUIView(_ view: VideoSurfaceView, context: Context) {
        view.videoLayer.player = player
        view.mode = mode
        view.setNeedsLayout()
    }
    static func dismantleUIView(_ view: VideoSurfaceView, coordinator: ()) { view.videoLayer.player = nil }
}

private final class VideoSurfaceView: UIView {
    let videoLayer = AVPlayerLayer()
    var mode = VideoDisplayMode.fit
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        layer.addSublayer(videoLayer)
        clipsToBounds = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.frame = bounds
        switch mode {
        case .fit: videoLayer.videoGravity = .resizeAspect
        case .fill: videoLayer.videoGravity = .resizeAspectFill
        case .stretch: videoLayer.videoGravity = .resize
        case .wide, .classic:
            let ratio: CGFloat = mode == .wide ? 16 / 9 : 4 / 3
            let width = min(bounds.width, bounds.height * ratio)
            let height = width / ratio
            videoLayer.frame = CGRect(x: (bounds.width - width) / 2, y: (bounds.height - height) / 2, width: width, height: height)
            videoLayer.videoGravity = .resize
        }
        CATransaction.commit()
    }
}
