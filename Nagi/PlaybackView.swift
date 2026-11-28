import AVFoundation
import SwiftUI
import UIKit

enum VideoDisplayMode: String, CaseIterable, Identifiable {
    case fit = "适应", fill = "填充", stretch = "拉伸", wide = "16:9", classic = "4:3"
    var id: String { rawValue }
}
private enum PlayerMenu: String, Identifiable { case settings, speed, display, playlist, timepoints; var id: String { rawValue } }

struct PlaybackView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var playback: PlaybackModel
    @State private var timepointCapture: TimepointThumbnailCapture
    @State private var timepointGroup: [UUID]?
    @State private var deletingTimepoint: VideoTimepoint?
    @State private var timepointNotice: String?
    @State private var timepointNoticeRevision = UUID()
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
        let source = PlaybackSource(video: video)
        _scrubPreview = State(initialValue: ScrubPreviewModel(asset: source.asset))
        _timepointCapture = State(initialValue: TimepointThumbnailCapture(asset: source.asset, store: library.timepoints))
        _playback = State(initialValue: PlaybackModel(source: source, history: library.history))
        self.onShake = onShake
    }

    init(webSession: WebPlaybackSession, library: LibraryModel, onFinish: @escaping (Double, Bool) -> Void) {
        self.library = library
        _scrubPreview = State(initialValue: ScrubPreviewModel(asset: webSession.source.asset))
        _timepointCapture = State(initialValue: TimepointThumbnailCapture(asset: webSession.source.asset, store: library.timepoints))
        _playback = State(initialValue: PlaybackModel(source: webSession.source, history: library.history))
        onShake = {}
        onWebFinish = onFinish
    }

    private var isWebPlayback: Bool { playback.source.localVideo == nil }
    private var returnLabel: String { isWebPlayback ? "返回网页" : "返回视频列表" }
    private var playlistVideos: [VideoFile] {
        playback.source.localVideo.map { library.playlist(for: $0) } ?? []
    }

    private var timepointKey: String {
        playback.source.timepointIdentity + (isWebPlayback ? "|duration:\(playback.duration.bitPattern)" : "")
    }
    private var canAccessTimepoints: Bool {
        scenePhase == .active && (!playback.source.isPrivate || library.vault.isUnlocked)
    }
    private var timepoints: [VideoTimepoint] {
        guard playback.isReady else { return [] }
        return library.timepoints.points(key: timepointKey, allowed: canAccessTimepoints)
    }
    private var showingList: Bool { menu == .playlist || menu == .timepoints }
    private func sidePanelWidth(for size: CGSize) -> CGFloat { min(360, size.width * 0.42) }

    @ViewBuilder
    private func panelContent(_ selected: PlayerMenu) -> some View {
        switch selected {
        case .playlist: playlistPanel()
        case .timepoints: timepointPanel()
        case .settings, .speed, .display: playerPanel(selected)
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let safeArea = controlInsets(geometry.safeAreaInsets)
            let fullCanvas = landscape || dismissal.awaitingPortrait
            let playerHeight = fullCanvas ? geometry.size.height : geometry.size.width * 9 / 16
            let dockedPanel = landscape && geometry.size.width > geometry.size.height && menu != nil
            let playerWidth = geometry.size.width - (dockedPanel ? sidePanelWidth(for: geometry.size) : 0)
            let playerInsets = EdgeInsets(top: safeArea.top, leading: safeArea.leading,
                                          bottom: safeArea.bottom, trailing: dockedPanel ? 0 : safeArea.trailing)
            ZStack {
                HStack(spacing: 0) {
                    playerCanvas(size: CGSize(width: playerWidth, height: playerHeight), safeArea: playerInsets,
                                 fittingVideo: dockedPanel)
                        .overlay {
                            if dockedPanel {
                                Color.clear.contentShape(Rectangle()).onTapGesture { menu = nil }
                            }
                        }
                    if dockedPanel, let menu {
                        panelShell(size: geometry.size, safeArea: safeArea) {
                            panelContent(menu)
                        }
                        .transition(reduceMotion ? .opacity : .move(edge: .trailing))
                    }
                }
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
            .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.32, bounce: 0), value: dockedPanel)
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
        .task(id: timepointNoticeRevision) {
            guard timepointNotice != nil else { return }
            do { try await Task.sleep(for: .seconds(2)); timepointNotice = nil } catch { }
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
                timepointCapture.clear()
                deletingTimepoint = nil
                timepointGroup = nil
                timepointNotice = nil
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
                let dockedPanel = landscape && geometry.size.width > geometry.size.height && menu != nil
                ZStack(alignment: .bottom) {
                    if let menu, !dockedPanel {
                        Color.black.opacity(0.2)
                            .ignoresSafeArea()
                            .onTapGesture { self.menu = nil }
                            .transition(.opacity)
                            .zIndex(0)
                        panelShell(size: geometry.size, safeArea: controlInsets(geometry.safeAreaInsets)) {
                            panelContent(menu)
                        }
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom))
                        .zIndex(1)
                    }
                }
                .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.32, bounce: 0.08),
                           value: menu)
                .allowsHitTesting(menu != nil && !dockedPanel)
            }
        }
        .overlay(alignment: .top) {
            if let timepointNotice {
                Text(timepointNotice).font(.footnote).padding(.horizontal, 16).padding(.vertical, 10)
                    .background(NagiStyle.surface, in: Capsule())
                    .padding(.top, landscape ? 70 : 110).allowsHitTesting(false)
            }
        }
        .alert("删除这个时间点？", isPresented: Binding(get: { deletingTimepoint != nil }, set: {
            if !$0 { deletingTimepoint = nil }
        }), presenting: deletingTimepoint) { point in
            Button("取消", role: .cancel) { deletingTimepoint = nil }
            Button("删除", role: .destructive) {
                deletingTimepoint = nil
                do { try library.timepoints.remove(pointID: point.id, key: timepointKey, allowed: canAccessTimepoints) }
                catch { notifyTimepoint("无法删除时间点，请重试。") }
            }
        } message: { point in Text(NagiStyle.timestamp(point.time)) }
        .onDisappear {
            timepointCapture.clear()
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

    private func playerCanvas(size: CGSize, safeArea: EdgeInsets, fittingVideo: Bool = false) -> some View {
        ZStack {
            Color.black
            PlayerSurface(player: playback.player, mode: fittingVideo ? .fit : displayMode, onHoldChanged: { holding in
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
            playerSettings
        }
        .padding(.horizontal, 12).padding(.vertical, 4)
    }

    private var videoDetails: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(playback.source.title)
                .font(.title3.weight(.medium)).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            timepointListButton
            if !isWebPlayback { iconButton("list.bullet", label: "播放列表") { menu = .playlist } }
        }
        .padding(24)
    }

    private var playerSettings: some View {
        iconButton("ellipsis", label: "播放设置") { menu = .settings }
    }

    private var timepointListButton: some View {
        iconButton("bookmark.square", label: "查看时间点") { timepointGroup = nil; menu = .timepoints }
            .disabled(!playback.isReady || !canAccessTimepoints)
    }

    private func chrome(safeArea: EdgeInsets) -> some View {
        VStack(spacing: 0) {
            if landscape {
                HStack(spacing: 12) {
                    iconButton("chevron.left", label: returnLabel, action: close)
                    Text(playback.source.title).font(.subheadline.weight(.medium)).lineLimit(1)
                    Spacer(minLength: 8)
                    timepointListButton
                    if !isWebPlayback { iconButton("list.bullet", label: "播放列表") { menu = .playlist } }
                    playerSettings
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
                    onSeek: { target in finishScrubbing(at: target) },
                    timepoints: timepoints,
                    onSelectTimepoints: { points in
                        if points.count == 1, let point = points.first { selectTimepoint(point) }
                        else { timepointGroup = points.map(\.id); menu = .timepoints }
                    }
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
                    Text(NagiStyle.timestamp(playback.position))
                    Spacer()
                    Text(NagiStyle.timestamp(playback.duration))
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
                    Spacer(minLength: 24)
                    HStack(spacing: 4) {
                        let saved = timepoints.contains { $0.time.rounded(.down) == playback.position.rounded(.down) }
                        iconButton(saved ? "bookmark.fill" : "bookmark", label: saved ? "当前时间点已收藏" : "收藏当前时间点", action: saveTimepoint)
                            .foregroundStyle(saved ? NagiStyle.accent : .white)
                            .disabled(!playback.isReady || !canAccessTimepoints || playback.errorMessage != nil || playback.isScrubbing)
                        iconButton(landscape ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", label: landscape ? "退出全屏" : "全屏播放") {
                            if isWebPlayback && landscape { close() }
                            else {
                                landscape.toggle()
                                ScreenOrientation.set(landscape: landscape)
                                showControls()
                            }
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

    private func panelShell<Content: View>(size: CGSize, safeArea: EdgeInsets, @ViewBuilder content: () -> Content) -> some View {
        let sideDrawer = size.width > size.height
        let width = sideDrawer ? sidePanelWidth(for: size) : max(0, size.width - 24)
        // Leave the centered portrait video visible, including on shorter screens.
        let belowVideo = max(0, (size.height - size.width * 9 / 16) / 2 - 16)
        let height = sideDrawer ? size.height : min(min(300, size.height / 3), belowVideo)
        let shape = RoundedRectangle(cornerRadius: sideDrawer ? 0 : 20)
        return content()
            .padding(.top, sideDrawer ? safeArea.top : 0)
            .padding(.bottom, max(sideDrawer ? 8 : 12, safeArea.bottom))
            .frame(maxWidth: .infinity, maxHeight: sideDrawer ? .infinity : nil, alignment: .top)
            .frame(width: width, height: sideDrawer || showingList ? height : nil, alignment: .top)
            .background(NagiStyle.surface, in: shape)
            .clipShape(shape)
            .padding(.horizontal, sideDrawer ? 0 : 12)
            .padding(.bottom, sideDrawer ? 0 : 8)
    }

    private func playlistPanel() -> some View {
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
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func selectVideo(_ video: VideoFile) {
        guard scenePhase == .active,
              let selected = playlistVideos.first(where: { $0.id == video.id }) else { return }
        menu = nil
        guard selected.id != playback.source.url else { return }
        scrubPreview.clear()
        timepointCapture.clear()
        timepointGroup = nil
        deletingTimepoint = nil
        skipFeedback.clear()
        playback.stop()
        let source = PlaybackSource(video: selected)
        scrubPreview = ScrubPreviewModel(asset: source.asset)
        timepointCapture = TimepointThumbnailCapture(asset: source.asset, store: library.timepoints)
        dragStart = nil; dragAxis = nil; feedback = nil
        suppressTapUntil = .distantPast
        playback = PlaybackModel(source: source, history: library.history)
        library.currentVideo = selected
        showControls()
    }

    private func timepointPanel() -> some View {
        let points = timepoints.filter { timepointGroup == nil || timepointGroup?.contains($0.id) == true }
        return VStack(spacing: 8) {
            HStack {
                Text(timepointGroup == nil ? "时间点" : "选择时间点").font(.headline)
                Spacer()
                iconButton("xmark", label: "关闭时间点") { menu = nil }
            }.padding(.horizontal, 16).padding(.top, 8)
            if points.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "bookmark").font(.title2)
                    Text("暂无时间点").font(.subheadline)
                }
                .foregroundStyle(NagiStyle.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(points) { point in
                    Button { selectTimepoint(point) } label: {
                        HStack(spacing: 14) {
                            TimepointThumbnail(url: library.timepoints.thumbnailURL(point: point, key: timepointKey, allowed: canAccessTimepoints))
                            Text(NagiStyle.timestamp(point.time)).font(.body.monospacedDigit())
                                .foregroundStyle(point.time.rounded(.down) == playback.position.rounded(.down) ? NagiStyle.accent : .white)
                            Spacer()
                        }.padding(.vertical, 6).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("跳转到 \(NagiStyle.timestamp(point.time))")
                    .listRowBackground(NagiStyle.surface)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button { deletingTimepoint = point } label: { Label("删除", systemImage: "trash") }.tint(.red)
                    }
                }
                .listStyle(.plain).scrollContentBackground(.hidden)
                .frame(maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func saveTimepoint() {
        guard playback.isReady, canAccessTimepoints, playback.errorMessage == nil else { return }
        do {
            let result = try library.timepoints.add(key: timepointKey, time: playback.position, allowed: canAccessTimepoints)
            notifyTimepoint(result.inserted ? "已收藏 \(NagiStyle.timestamp(result.point.time))" : "这个时间点已收藏")
            if result.inserted {
                let privateSource = playback.source.isPrivate
                let generation = library.vault.generation
                timepointCapture.enqueue(point: result.point, key: timepointKey) { [weak vault = library.vault] in
                    !privateSource || (vault?.isUnlocked == true && vault?.generation == generation)
                }
            }
            controlsState.restartAutoHide()
        } catch { notifyTimepoint("无法保存时间点，请检查存储空间。") }
    }

    private func selectTimepoint(_ point: VideoTimepoint) {
        guard canAccessTimepoints, timepoints.contains(where: { $0.id == point.id }) else { return }
        scrubPreview.clear()
        let resume = playback.isPlaying || playback.player.rate > 0
        playback.seek(to: point.time, resumeAfterSeek: resume)
        menu = nil
        showControls()
    }

    private func notifyTimepoint(_ text: String) {
        timepointNotice = text
        timepointNoticeRevision = UUID()
    }

    private func playerPanel(_ selected: PlayerMenu) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                if selected != .settings {
                    iconButton("chevron.left", label: "返回播放设置") { menu = .settings }
                }
                Text(selected == .settings ? "播放设置" : selected == .speed ? "播放速度" : "画面显示").font(.headline)
                Spacer()
                iconButton("xmark", label: "关闭选项") { menu = nil }
            }
            if selected == .settings {
                VStack(spacing: 0) {
                    Button { menu = .speed } label: {
                        HStack { Text("倍速"); Spacer(); Text(String(format: "%g×", playback.speed)) }
                            .padding(.vertical, 16).contentShape(Rectangle())
                    }
                    Divider()
                    Button { menu = .display } label: {
                        HStack { Text("画面"); Spacer(); Text(displayMode.rawValue) }
                            .padding(.vertical, 16).contentShape(Rectangle())
                    }
                }.buttonStyle(.plain).foregroundStyle(.white)
            } else { LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 12) {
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
            } }
        }
        .padding(.horizontal, 16).padding(.top, 8)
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
