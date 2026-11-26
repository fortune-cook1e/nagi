import AVFoundation
import SwiftUI
import UIKit

enum VideoDisplayMode: String, CaseIterable, Identifiable {
    case fit = "适应", fill = "填充", stretch = "拉伸", wide = "16:9", classic = "4:3"
    var id: String { rawValue }
}
private enum PlayerMenu: String, Identifiable { case speed, display, playlist; var id: String { rawValue } }

struct PlaybackView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var playback: PlaybackModel
    @State private var scrubPreview: ScrubPreviewModel
    let library: LibraryModel
    var onShake: () -> Void
    private var onWebFinish: ((Double, Bool) -> Void)? = nil
    @State private var controlsState = PlaybackControlsState()
    @State private var menu: PlayerMenu?
    @State private var displayMode = VideoDisplayMode.fit
    @State private var landscape = false
    @State private var dismissal = PlaybackDismissal()
    @State private var viewportIsPortrait = true
    @State private var feedback: String?
    @State private var skipFeedback = PlaybackSkipFeedback()
    @State private var dragStart: Double?
    @State private var dragAxis: Bool?
    @State private var brightnessStart: CGFloat = 0.5
    @State private var volumeStart: Float = 1
    @State private var requestedVolume: Float?
    @State private var originalBrightness: CGFloat?
    @State private var suppressTapUntil = Date.distantPast

    init(video: VideoFile, library: LibraryModel, onShake: @escaping () -> Void) {
        self.library = library
        _scrubPreview = State(initialValue: ScrubPreviewModel(videoURL: video.url))
        _playback = State(initialValue: PlaybackModel(video: video, history: library.history))
        self.onShake = onShake
    }

    init(webSession: WebPlaybackSession, library: LibraryModel, onFinish: @escaping (Double, Bool) -> Void) {
        self.library = library
        _scrubPreview = State(initialValue: ScrubPreviewModel(asset: webSession.source.asset))
        _playback = State(initialValue: PlaybackModel(source: webSession.source, history: library.history))
        onShake = {}
        onWebFinish = onFinish
    }

    private var isWebPlayback: Bool { playback.source.localVideo == nil }
    private var returnLabel: String { isWebPlayback ? "返回网页" : "返回视频列表" }
    private var playlistVideos: [VideoFile] {
        playback.source.localVideo.map { library.playlist(for: $0) } ?? []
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
            landscape = false
            ScreenOrientation.set(landscape: false)
        }
        .task(id: ObjectIdentifier(playback)) {
            let session = playback
            session.isAppActive = scenePhase == .active
            await session.run()
        }
        .task(id: controlsState.revision) {
            guard controlsState.canAutoHide(isPlaying: playback.isPlaying, isScrubbing: playback.isScrubbing,
                                            hasMenu: menu != nil) else { return }
            let revision = controlsState.revision
            do {
                try await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                _ = controlsState.attemptAutoHide(revision: revision, isPlaying: playback.isPlaying,
                                                 isScrubbing: playback.isScrubbing, hasMenu: menu != nil)
            } catch { }
        }
        .task(id: skipFeedback.revision) {
            guard skipFeedback.isVisible else { return }
            let revision = skipFeedback.revision
            do {
                try await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, revision == skipFeedback.revision else { return }
                skipFeedback.clear()
            } catch { }
        }
        .task(id: playback.resumeNotice) {
            guard playback.resumeNotice else { return }
            do { try await Task.sleep(for: .seconds(4)); playback.resumeNotice = false } catch { }
        }
        .onChange(of: playback.errorMessage) { _, message in
            if isWebPlayback && message != nil { close() }
        }
        .onChange(of: playback.position) { _, position in
            if scrubPreview.isVisible { scrubPreview.request(at: position, duration: playback.duration) }
        }
        .onChange(of: playback.isScrubbing) { _, scrubbing in
            if !scrubbing && controlsState.isVisible { controlsState.restartAutoHide() }
        }
        .onChange(of: playback.isPlaying) { _, playing in
            UIApplication.shared.isIdleTimerDisabled = playing
            if controlsState.isVisible { controlsState.restartAutoHide() }
            else if !playing && !playback.isScrubbing { showControls() }
        }
        .onChange(of: scenePhase) { _, phase in
            playback.isAppActive = phase == .active
            if phase != .active {
                scrubPreview.clear()
                skipFeedback.clear()
                playback.pause(); controlsState.show(); menu = nil
                suppressTapUntil = .distantPast; feedback = nil; dragStart = nil; dragAxis = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { notification in
            if let item = notification.object as? AVPlayerItem, item === playback.player.currentItem { playback.didFinish() }
        }
        .onChange(of: menu) { _, _ in showControls() }
        .overlay {
            GeometryReader { geometry in
                ZStack(alignment: .bottom) {
                    if let menu {
                        Color.black.opacity(0.45)
                            .ignoresSafeArea()
                            .onTapGesture { self.menu = nil }
                            .transition(.opacity)
                            .zIndex(0)
                        if menu == .playlist {
                            playlistPanel(maxHeight: geometry.size.height * 0.7)
                                .transition(reduceMotion ? .opacity : .move(edge: .bottom))
                                .zIndex(1)
                        } else {
                            playerPanel(menu)
                                .zIndex(1)
                        }
                    }
                }
                .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.32, bounce: 0.08),
                           value: menu == .playlist)
                .allowsHitTesting(menu != nil)
            }
        }
        .onDisappear {
            scrubPreview.clear()
            playback.stop()
            onWebFinish?(playback.position, playback.errorMessage != nil)
            UIApplication.shared.isIdleTimerDisabled = false
            if let originalBrightness { ScreenOrientation.scene?.screen.brightness = originalBrightness }
            if ScreenOrientation.allowed != .portrait { ScreenOrientation.set(landscape: false) }
        }
        .overlay {
            if scenePhase != .active && playback.source.isPrivate {
                Color.black.ignoresSafeArea().overlay(Image(systemName: "lock.fill").font(.largeTitle))
            }
        }
    }

    private func playerCanvas(size: CGSize, safeArea: EdgeInsets) -> some View {
        ZStack {
            Color.black
            PlayerSurface(player: playback.player, mode: displayMode, onHoldChanged: { holding in
                if holding {
                    skipFeedback.clear()
                    playback.beginFastPlayback()
                    if playback.temporarilyFast { suppressTapUntil = .distantFuture }
                } else {
                    playback.endFastPlayback()
                    suppressTapUntil = .now.addingTimeInterval(0.3)
                }
            })
                .contentShape(Rectangle())
                .gesture(TapGesture(count: 2).onEnded {
                    guard Date.now >= suppressTapUntil else { return }
                    playback.togglePlayback(); showControls()
                }.exclusively(before: TapGesture().onEnded {
                    guard Date.now >= suppressTapUntil else { return }
                    controlsState.toggle()
                }))
                .simultaneousGesture(DragGesture(minimumDistance: 12)
                    .onChanged { value in drag(value, size: size) }
                    .onEnded { _ in
                        let changedProgress = dragAxis == true
                        dragStart = nil; dragAxis = nil; feedback = nil
                        suppressTapUntil = .now.addingTimeInterval(0.3)
                        if changedProgress { finishScrubbing() }
                        else { showControls() }
                    })
            if !playback.isReady && playback.errorMessage == nil { ProgressView().tint(.white) }
            if let message = playback.errorMessage {
                VStack(spacing: 16) {
                    Label("无法播放", systemImage: "exclamationmark.triangle").font(.title3)
                    Text(message).font(.subheadline).multilineTextAlignment(.center)
                    Button(returnLabel) { close() }.buttonStyle(.bordered)
                }.padding(32)
            }
            if controlsState.isVisible {
                chrome(safeArea: landscape ? safeArea : EdgeInsets())
            }
            if let feedback {
                Text(feedback).font(.subheadline.monospacedDigit()).padding(14)
                    .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 10))
                    .allowsHitTesting(false)
            } else if skipFeedback.isVisible {
                Label(skipFeedback.text, systemImage: skipFeedback.seconds > 0 ? "forward.fill" : "backward.fill")
                    .font(.subheadline.monospacedDigit().weight(.medium))
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(.black.opacity(0.65), in: Capsule())
                    .frame(maxWidth: .infinity, alignment: skipFeedback.seconds > 0 ? .trailing : .leading)
                    .padding(.horizontal, 28)
                    .allowsHitTesting(false).accessibilityHidden(true)
            } else if playback.temporarilyFast {
                Label("2×", systemImage: "forward.fill")
                    .accessibilityLabel("临时两倍速播放中")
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
            iconButton("chevron.left", label: returnLabel, action: close)
            if playback.source.isPrivate {
                Image(systemName: "lock.fill")
                    .font(.subheadline).foregroundStyle(NagiStyle.secondary)
                    .accessibilityLabel("私密视频")
            }
            Spacer()
        }
        .padding(.horizontal, 12).padding(.vertical, 4)
    }

    private var videoDetails: some View {
        HStack(alignment: .top, spacing: 16) {
            Text(playback.source.title)
                .font(.title3.weight(.medium)).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !isWebPlayback {
                Button { menu = .playlist } label: {
                    Label("播放列表", systemImage: "list.bullet")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(NagiStyle.surface, in: Capsule())
                }
                .buttonStyle(.plain)
                .fixedSize()
            }
        }
        .padding(24)
    }

    private func chrome(safeArea: EdgeInsets) -> some View {
        VStack(spacing: 0) {
            if landscape {
                HStack(spacing: 12) {
                    iconButton("chevron.left", label: returnLabel, action: close)
                    Text(playback.source.title).font(.subheadline.weight(.medium)).lineLimit(1)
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
                    Text("已续播").font(.caption)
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
                        if editing {
                            skipFeedback.clear()
                            controlsState.beginProgressAdjustment()
                            playback.beginScrubbing()
                            scrubPreview.request(at: playback.position, duration: playback.duration)
                        }
                    },
                    onSeek: { target in finishScrubbing(at: target) }
                )
                .frame(height: 28)
                .overlay {
                    GeometryReader { geometry in
                        if scrubPreview.isVisible && scenePhase == .active {
                            let width = min(CGFloat(144), geometry.size.width)
                            let fraction = scrubPreview.targetTime / max(playback.duration, 1)
                            let thumbX = 6 + max(0, geometry.size.width - 12) * fraction
                            scrubPreviewBubble(width: width)
                                .position(x: min(max(thumbX, width / 2), geometry.size.width - width / 2),
                                          y: -(width * 9 / 16 + 26) / 2 - 6)
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                .accessibilityLabel("播放进度")
                HStack {
                    Text(NagiStyle.timestamp(playback.position)); Spacer(); Text(NagiStyle.timestamp(playback.duration))
                }.font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.8))
                HStack(spacing: 0) {
                    HStack(spacing: 4) {
                        iconButton("gobackward.10", label: "后退 10 秒") { skip(by: -10) }
                        iconButton(playback.isPlaying ? "pause.fill" : "play.fill", label: playback.isPlaying ? "暂停" : "播放") {
                            playback.togglePlayback(); showControls()
                        }
                        iconButton("goforward.10", label: "快进 10 秒") { skip(by: 10) }
                    }
                    .disabled(!playback.isReady || playback.errorMessage != nil)
                    Spacer(minLength: 0)
                    if landscape && !isWebPlayback {
                        iconButton("list.bullet", label: "播放列表") { menu = .playlist }
                    }
                    Button(String(format: "%g×", playback.speed)) { menu = .speed }
                        .padding(12).accessibilityLabel("播放倍速")
                    Button(displayMode.rawValue == "适应" ? "画面" : displayMode.rawValue) { menu = .display }.padding(12)
                    iconButton(landscape ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", label: landscape ? "退出全屏" : "全屏播放") {
                        if isWebPlayback && landscape { close() }
                        else {
                            landscape.toggle()
                            ScreenOrientation.set(landscape: landscape)
                            showControls()
                        }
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

    private func scrubPreviewBubble(width: CGFloat) -> some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                if let image = scrubPreview.image {
                    Image(decorative: image, scale: 1)
                        .resizable().scaledToFit()
                } else if scrubPreview.isLoading {
                    ProgressView().tint(.white)
                } else {
                    Image(systemName: "film").foregroundStyle(.white.opacity(0.6))
                }
            }
            .frame(width: width, height: width * 9 / 16)
            Text(NagiStyle.timestamp(scrubPreview.image == nil ? scrubPreview.targetTime : scrubPreview.frameTime))
                .font(.caption.monospacedDigit().weight(.medium))
                .frame(width: width, height: 26)
        }
        .background(.black.opacity(0.9), in: RoundedRectangle(cornerRadius: 8))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.2), lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
    }

    private func playlistPanel(maxHeight: CGFloat) -> some View {
        let videos = playlistVideos
        return VStack(spacing: 0) {
            HStack {
                Text("播放列表").font(.headline)
                if playback.source.isPrivate {
                    Image(systemName: "lock.fill")
                        .font(.caption).foregroundStyle(NagiStyle.secondary)
                        .accessibilityLabel("私密视频")
                }
                Text("\(videos.count)")
                    .font(.subheadline.monospacedDigit()).foregroundStyle(NagiStyle.secondary)
                    .accessibilityLabel("\(videos.count) 个视频")
                Spacer()
                iconButton("xmark", label: "关闭播放列表") { menu = nil }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            if videos.isEmpty {
                Text("当前目录没有可播放的视频")
                    .foregroundStyle(NagiStyle.secondary).padding(24)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(videos) { video in
                                Button { selectVideo(video) } label: {
                                    HStack(spacing: 10) {
                                        VideoRow(video: video, progress: library.history.fraction(for: video))
                                        if video.id == playback.source.url {
                                            Image(systemName: "speaker.wave.2.fill")
                                                .foregroundStyle(NagiStyle.accent)
                                        }
                                    }
                                    .padding(.horizontal, 12)
                                    .background(video.id == playback.source.url ? NagiStyle.accent.opacity(0.12) : .clear,
                                                in: RoundedRectangle(cornerRadius: 12))
                                }
                                .buttonStyle(.plain)
                                .accessibilityValue(video.id == playback.source.url ? "正在播放" : "")
                                .accessibilityAddTraits(video.id == playback.source.url ? .isSelected : [])
                                .id(video.id)
                            }
                        }.padding(.horizontal, 8)
                    }
                    .onAppear {
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) { proxy.scrollTo(playback.source.url, anchor: .center) }
                    }
                }
            }
        }
        .padding(.bottom, max(12, ScreenOrientation.scene?.windows.first(where: \.isKeyWindow)?.safeAreaInsets.bottom ?? 0))
        .frame(maxWidth: 640)
        .frame(maxHeight: maxHeight)
        .background(NagiStyle.surface, in: RoundedRectangle(cornerRadius: 20))
        .padding(.horizontal, 12).padding(.bottom, 8)
    }

    private func selectVideo(_ video: VideoFile) {
        guard scenePhase == .active,
              let selected = playlistVideos.first(where: { $0.id == video.id }) else { return }
        menu = nil
        guard selected.id != playback.source.url else { return }
        scrubPreview.clear()
        skipFeedback.clear()
        playback.stop()
        scrubPreview = ScrubPreviewModel(videoURL: selected.url)
        dragStart = nil; dragAxis = nil; feedback = nil
        suppressTapUntil = .distantPast
        playback = PlaybackModel(video: selected, history: library.history)
        library.currentVideo = selected
        showControls()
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

    private func skip(by seconds: Double) {
        guard let delta = playback.skip(by: seconds) else { return }
        skipFeedback.record(delta)
        showControls()
    }

    private func finishScrubbing(at selectedTime: Double? = nil) {
        scrubPreview.clear()
        controlsState.finishProgressAdjustment()
        playback.finishScrubbing(at: selectedTime)
    }

    private func showControls() { controlsState.show() }
    private func close() {
        guard !dismissal.awaitingPortrait else { return }
        scrubPreview.clear()
        playback.stop()
        menu = nil
        if dismissal.requestClose(isPortrait: viewportIsPortrait) {
            ScreenOrientation.set(landscape: false)
            dismiss()
        } else {
            controlsState.hide()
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
            if dragAxis == true {
                skipFeedback.clear()
                controlsState.beginProgressAdjustment()
                playback.beginScrubbing()
            }
            brightnessStart = ScreenOrientation.scene?.screen.brightness ?? 0.5
            volumeStart = AVAudioSession.sharedInstance().outputVolume
        }
        suppressTapUntil = .distantFuture
        if dragAxis == true {
            let change = Double(value.translation.width / max(size.width, 1)) * min(playback.duration, 180)
            playback.position = min(max((dragStart ?? 0) + change, 0), playback.duration)
            if controlsState.isVisible {
                scrubPreview.request(at: playback.position, duration: playback.duration)
                feedback = nil
            } else {
                feedback = "\(NagiStyle.timestamp(playback.position)) / \(NagiStyle.timestamp(playback.duration))"
            }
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
    let onHoldChanged: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onHoldChanged: onHoldChanged) }

    func makeUIView(context: Context) -> VideoSurfaceView {
        let view = VideoSurfaceView()
        let hold = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.holdChanged(_:)))
        hold.minimumPressDuration = 0.35
        hold.allowableMovement = 12
        hold.cancelsTouchesInView = false
        hold.delegate = context.coordinator
        view.addGestureRecognizer(hold)
        return view
    }

    func updateUIView(_ view: VideoSurfaceView, context: Context) {
        context.coordinator.onHoldChanged = onHoldChanged
        view.videoLayer.player = player
        view.mode = mode
        view.setNeedsLayout()
    }
    static func dismantleUIView(_ view: VideoSurfaceView, coordinator: Coordinator) {
        coordinator.finishHold()
        view.videoLayer.player = nil
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onHoldChanged: (Bool) -> Void
        private var holding = false

        init(onHoldChanged: @escaping (Bool) -> Void) { self.onHoldChanged = onHoldChanged }

        @objc func holdChanged(_ gesture: UILongPressGestureRecognizer) {
            switch gesture.state {
            case .began:
                holding = true
                onHoldChanged(true)
            case .ended, .cancelled, .failed:
                finishHold()
            default:
                break
            }
        }

        func finishHold() {
            guard holding else { return }
            holding = false
            onHoldChanged(false)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }
    }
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
