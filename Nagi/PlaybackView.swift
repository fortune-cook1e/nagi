import AVFoundation
import SwiftUI
import UIKit

enum VideoDisplayMode: String, CaseIterable, Identifiable {
    case fit = "适应", fill = "填充", stretch = "拉伸", wide = "16:9", classic = "4:3"
    var id: String { rawValue }
}
private enum PlayerMenu: String, Identifiable { case settings, speed, display, playlist, timepoints, quality; var id: String { rawValue } }
private struct OnlineCoverRequest {
    let id = UUID()
    let videoID: UUID
    let asset: AVURLAsset
    let time: Double
}

struct PlaybackView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("playback.showTimepointThumbnails") private var showTimepointThumbnails = true
    @State private var playback: PlaybackModel
    private var updateOnlineID: UUID? = nil
    @State private var savedOnlineID: UUID?
    @State private var coverRequest: OnlineCoverRequest?
    @State private var selectingOnlineID: UUID?
    @State private var selectionTask: Task<Void, Never>?
    @State private var selectionID: UUID?
    @State private var playlistFailureID: UUID?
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
    @State private var minimizingToMiniPlayer = false

    init(video: VideoFile, library: LibraryModel, onShake: @escaping () -> Void) {
        self.library = library
        let source = PlaybackSource(video: video)
        _scrubPreview = State(initialValue: ScrubPreviewModel(asset: source.asset))
        _timepointCapture = State(initialValue: TimepointThumbnailCapture(asset: source.asset, store: library.timepoints))
        _playback = State(initialValue: PlaybackModel(source: source, history: library.history))
        self.onShake = onShake
    }

    init(webSession: WebPlaybackSession, library: LibraryModel, updateOnlineID: UUID? = nil, onFinish: @escaping (Double, Bool) -> Void) {
        self.library = library
        self.updateOnlineID = updateOnlineID
        _scrubPreview = State(initialValue: ScrubPreviewModel(asset: webSession.source.asset))
        _timepointCapture = State(initialValue: TimepointThumbnailCapture(asset: webSession.source.asset, store: library.timepoints))
        _playback = State(initialValue: PlaybackModel(source: webSession.source, history: library.history))
        onShake = {}
        onWebFinish = onFinish
    }

    init(miniPlayer: MiniPlayerSession, library: LibraryModel, onShake: @escaping () -> Void) {
        self.library = library
        self.updateOnlineID = miniPlayer.updateOnlineID
        _scrubPreview = State(initialValue: ScrubPreviewModel(asset: miniPlayer.playback.source.asset))
        _timepointCapture = State(initialValue: TimepointThumbnailCapture(asset: miniPlayer.playback.source.asset, store: library.timepoints))
        _playback = State(initialValue: miniPlayer.playback)
        self.onShake = onShake
    }

    private var isWebPlayback: Bool { playback.source.localVideo == nil }
    private var isBrowserPlayback: Bool { isWebPlayback && playback.source.savedVideoID == nil }
    private var returnLabel: String { isBrowserPlayback ? "返回网页" : "返回视频列表" }
    private var playlistItems: [LibraryVideoItem] { library.playbackItems(for: playback.source) }
    private var hasPlaylist: Bool { !isBrowserPlayback }
    private var onlineRecord: OnlineVideo? {
        if let id = playback.source.savedVideoID ?? savedOnlineID { return library.online.item(id, unlocked: library.vault.isUnlocked) }
        guard let page = playback.source.pageURL else { return nil }
        return library.online.matching(page: page, media: playback.source.url, unlocked: library.vault.isUnlocked)
    }
    private var updateTarget: OnlineVideo? {
        guard let updateOnlineID, let video = library.online.item(updateOnlineID, unlocked: library.vault.isUnlocked),
              video.pageURL == playback.source.pageURL else { return nil }
        return video
    }
    private var playlistVideos: [VideoFile] {
        playback.source.localVideo.map { library.playlist(for: $0) } ?? []
    }

    private var timepointKey: String {
        onlineRecord?.timepointKey ?? playback.source.savedTimepointKey ??
            (playback.source.timepointIdentity + (isWebPlayback ? "|duration:\(playback.duration.bitPattern)" : ""))
    }
    private var canAccessTimepoints: Bool {
        scenePhase == .active && ((!playback.source.isPrivate && !library.online.isProtectedSource(page: playback.source.pageURL, media: playback.source.url)) || library.vault.isUnlocked)
    }
    private var timepoints: [VideoTimepoint] {
        guard playback.isReady else { return [] }
        return library.timepoints.points(key: timepointKey, allowed: canAccessTimepoints).filter { $0.time <= playback.duration }
    }
    private func timepointMarkerPreviews(width: Double) -> [VideoTimepointMarkerPreview] {
        guard showTimepointThumbnails, scenePhase == .active else { return [] }
        return VideoTimepointMarkers.previews(timepoints, duration: playback.duration, width: width) { point in
            library.timepoints.existingThumbnailURL(point: point, key: timepointKey, allowed: canAccessTimepoints)
        }
    }
    private var showingList: Bool { menu == .playlist || menu == .timepoints }
    private func sidePanelWidth(for size: CGSize) -> CGFloat { min(360, size.width * 0.42) }

    @ViewBuilder
    private func panelContent(_ selected: PlayerMenu) -> some View {
        switch selected {
        case .playlist: playlistPanel()
        case .timepoints: timepointPanel()
        case .quality: qualityPanel()
        case .settings, .speed, .display: playerPanel(selected)
        }
    }

    private var playerLayout: some View {
        GeometryReader { geometry in
            let safeArea = controlInsets(geometry.safeAreaInsets)
            let fullCanvas = landscape || dismissal.awaitingPortrait
            let playerHeight = fullCanvas ? geometry.size.height : geometry.size.width * 9 / 16
            let dockedPanel = landscape && geometry.size.width > geometry.size.height &&
                menu != nil && menu != .quality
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
    }

    private var playbackSessionView: some View {
        playerLayout
        .onAppear {
            if let existing = library.miniPlayer, existing.playback !== playback {
                library.stopMiniPlayer()
            }
            originalBrightness = ScreenOrientation.scene?.screen.brightness
            landscape = false
            ScreenOrientation.set(landscape: false)
        }
        .task(id: ObjectIdentifier(playback)) {
            let session = playback
            if !isBrowserPlayback { library.activePlaybackSource = session.source }
            session.onSaveProgress = { [weak library = library, weak session] position, duration in
                guard let library, let session, let page = session.source.pageURL else { return }
                let id = session.source.savedVideoID ?? library.online.matching(page: page, media: session.source.url, unlocked: library.vault.isUnlocked)?.id
                if let id, library.online.item(id, unlocked: library.vault.isUnlocked) != nil {
                    try? library.online.saveProgress(id, position: position, duration: duration, unlocked: library.vault.isUnlocked)
                }
            }
            if let id = session.source.savedVideoID {
                session.onPlaybackStarted = { [weak library = library] in library?.markOnlinePlaybackStarted(id) }
            }
            session.isAppActive = scenePhase == .active
            await session.run()
        }
        .task(id: coverRequest?.id) {
            guard let request = coverRequest else { return }
            await library.captureOnlineCover(id: request.videoID, asset: request.asset, time: request.time)
        }
        .task(id: controlsState.revision) {
            guard !playback.isSwitchingQuality else { return }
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
            if isWebPlayback && message != nil {
                if let id = playback.source.savedVideoID { library.pendingOnlineFailureID = id }
                close()
            }
        }
        .onChange(of: playback.qualityError) { _, message in
            if let message { notifyTimepoint(message) }
        }
        .onChange(of: playback.isSwitchingQuality) { _, _ in showControls() }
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
                selectionTask?.cancel(); selectionID = nil; selectingOnlineID = nil; playlistFailureID = nil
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
    }

    var body: some View {
        playbackSessionView
        .overlay {
            GeometryReader { geometry in
                let dockedPanel = landscape && geometry.size.width > geometry.size.height &&
                    menu != nil && menu != .quality
                ZStack(alignment: .bottom) {
                    if let menu, !dockedPanel, menu != .quality {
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
            selectionTask?.cancel()
            if library.activePlaybackSource?.asset === playback.source.asset { library.activePlaybackSource = nil }
            timepointCapture.clear()
            scrubPreview.clear()
            if !minimizingToMiniPlayer {
                playback.stop()
                onWebFinish?(playback.position, playback.errorMessage != nil)
            }
            UIApplication.shared.isIdleTimerDisabled = false
            if let originalBrightness { ScreenOrientation.scene?.screen.brightness = originalBrightness }
            if ScreenOrientation.allowed != .portrait { ScreenOrientation.set(landscape: false) }
        }
        .alert("暂时无法播放", isPresented: Binding(get: { playlistFailureID != nil }, set: { if !$0 { playlistFailureID = nil } })) {
            if let id = playlistFailureID {
                Button("重试") {
                    playlistFailureID = nil
                    if let video = library.online.item(id, unlocked: library.vault.isUnlocked) {
                        selectOnline(video, refreshOnFailure: true)
                    }
                }
            }
            Button("取消", role: .cancel) { playlistFailureID = nil }
        } message: { Text("收藏记录仍然保留。") }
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
                chrome(safeArea: landscape ? safeArea : EdgeInsets(), width: size.width)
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
            if hasPlaylist { iconButton("list.bullet", label: "播放列表") { menu = .playlist } }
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

    private func chrome(safeArea: EdgeInsets, width: CGFloat) -> some View {
        let count: CGFloat = isWebPlayback ? 7 : 5
        let controlWidth = min(44, max(32, (width - max(24, safeArea.leading) - max(24, safeArea.trailing) - 16) / count))
        return VStack(spacing: 0) {
            if landscape {
                HStack(spacing: 12) {
                    iconButton("chevron.left", label: returnLabel, action: close)
                    Text(playback.source.title).font(.subheadline.weight(.medium)).lineLimit(1)
                    Spacer(minLength: 8)
                    timepointListButton
                    if hasPlaylist { iconButton("list.bullet", label: "播放列表") { menu = .playlist } }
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
                    enabled: playback.isReady && playback.errorMessage == nil && !playback.isSwitchingQuality,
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
                    onSelectTimepoints: selectTimepoints
                )
                .frame(height: 28)
                .overlay(alignment: .top) {
                    GeometryReader { geometry in
                        let previews = timepointMarkerPreviews(width: Double(max(geometry.size.width - 12, 0)))
                        ForEach(previews) { preview in
                            let trackWidth = Double(max(geometry.size.width - 12, 0))
                            let markerX = 6 + CGFloat(VideoTimepointMarkerPreviewLayout.clampedCenter(
                                fraction: preview.fraction,
                                trackWidth: trackWidth
                            ))
                            TimepointMarkerPreviewCard(
                                thumbnail: preview.thumbnail,
                                unrepresentedPoints: preview.unrepresentedPoints,
                                onSelect: selectTimepoint,
                                onSelectUnrepresented: showTimepointChoices
                            )
                            .position(
                                x: markerX,
                                y: 12
                            )
                        }
                        if scrubPreview.isVisible && scenePhase == .active {
                            let width = min(CGFloat(144), geometry.size.width)
                            let fraction = scrubPreview.targetTime / max(playback.duration, 1)
                            let thumbX = 6 + max(0, geometry.size.width - 12) * fraction
                            let bubbleHeight = width * 9 / 16 + 26
                            let bubbleY = 32 - bubbleHeight / 2 - (previews.isEmpty ? 6 : 40)
                            scrubPreviewBubble(width: width)
                                .position(x: min(max(thumbX, width / 2), geometry.size.width - width / 2),
                                          y: bubbleY)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(height: 60)
                    .offset(y: -32)
                }
                .accessibilityLabel("播放进度")
                HStack {
                    Text(NagiStyle.timestamp(playback.position))
                    Spacer()
                    Text(NagiStyle.timestamp(playback.duration))
                }.font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.8))
                HStack(spacing: 0) {
                    HStack(spacing: 4) {
                        iconButton("gobackward.10", label: "后退 10 秒", width: controlWidth) { skip(by: -10) }
                        iconButton(playback.isPlaying ? "pause.fill" : "play.fill", label: playback.isPlaying ? "暂停" : "播放", width: controlWidth) {
                            playback.togglePlayback(); showControls()
                        }
                        iconButton("goforward.10", label: "快进 10 秒", width: controlWidth) { skip(by: 10) }
                    }
                    .disabled(!playback.isReady || playback.errorMessage != nil)
                    Spacer(minLength: 8)
                    HStack(spacing: 0) {
                        if isWebPlayback && playback.source.pageURL != nil {
                            iconButton(onlineRecord == nil ? "star" : "star.fill",
                                       label: onlineRecord == nil ? "收藏视频" : "取消收藏视频", width: controlWidth) {
                                toggleOnlineBookmark()
                                showControls()
                            }
                            .foregroundStyle(onlineRecord == nil ? .white : NagiStyle.accent)
                            .disabled(!playback.isReady || playback.errorMessage != nil)
                        }
                        let saved = timepoints.contains { $0.time.rounded(.down) == playback.position.rounded(.down) }
                        iconButton(saved ? "bookmark.fill" : "bookmark", label: saved ? "当前时间点已收藏" : "收藏当前时间点", width: controlWidth, action: saveTimepoint)
                            .foregroundStyle(saved ? NagiStyle.accent : .white)
                            .disabled(!playback.isReady || !canAccessTimepoints || playback.errorMessage != nil || playback.isScrubbing)
                        if isWebPlayback {
                            Button { menu = .quality; showControls() } label: {
                                Group {
                                    if playback.isSwitchingQuality { ProgressView().tint(.white) }
                                    else { Text(playback.qualityLabel == "默认" ? "清晰度" : playback.qualityLabel).font(.system(size: 12, weight: .medium)) }
                                }.frame(width: controlWidth, height: 44).contentShape(Rectangle())
                            }
                            .accessibilityLabel("选择清晰度，当前\(playback.qualityLabel)")
                            .disabled(!playback.isReady || playback.isSwitchingQuality || playback.errorMessage != nil)
                            .popover(isPresented: Binding(
                                get: { menu == .quality },
                                set: { if !$0 && menu == .quality { menu = nil } }
                            ), arrowEdge: .bottom) {
                                qualityPanel()
                            }
                        }
                        iconButton(landscape ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", label: landscape ? "退出全屏" : "全屏播放", width: controlWidth) {
                            if isBrowserPlayback && landscape { close() }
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
        let items = playlistItems
        return VStack(spacing: 0) {
            HStack {
                Text("播放列表").font(.headline)
                if playback.source.isPrivate { Image(systemName: "lock.fill").font(.caption) }
                Text("\(items.count)").font(.subheadline.monospacedDigit()).foregroundStyle(NagiStyle.secondary)
                Spacer()
                iconButton("xmark", label: "关闭播放列表") { menu = nil }
            }.padding(.horizontal, 16).padding(.top, 8)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(items) { item in
                            Button {
                                switch item {
                                case .local(let video): selectVideo(video)
                                case .online(let video): selectOnline(video)
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    switch item {
                                    case .local(let video): VideoRow(video: video, progress: library.history.fraction(for: video))
                                    case .online(let video): OnlineVideoRow(video: video, store: library.online, loading: selectingOnlineID == video.id)
                                    }
                                    if isCurrentItem(item) { Image(systemName: "speaker.wave.2.fill").foregroundStyle(NagiStyle.accent) }
                                }
                                .padding(.horizontal, 12)
                                .background(isCurrentItem(item) ? NagiStyle.accent.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(.plain).disabled(selectingOnlineID != nil)
                            .id(item.id)
                        }
                    }.padding(.horizontal, 8)
                }
                .onAppear {
                    if let current = items.first(where: isCurrentItem) {
                        var transaction = Transaction(); transaction.disablesAnimations = true
                        withTransaction(transaction) { proxy.scrollTo(current.id, anchor: .center) }
                    }
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func isCurrentItem(_ item: LibraryVideoItem) -> Bool {
        switch item {
        case .local(let video): playback.source.localVideo?.id == video.id
        case .online(let video): playback.source.savedVideoID == video.id
        }
    }

    private func replaceSource(_ source: PlaybackSource) {
        scrubPreview.clear(); timepointCapture.clear(); skipFeedback.clear()
        timepointGroup = nil; deletingTimepoint = nil; savedOnlineID = nil; coverRequest = nil
        playback.stop()
        scrubPreview = ScrubPreviewModel(asset: source.asset)
        timepointCapture = TimepointThumbnailCapture(asset: source.asset, store: library.timepoints)
        dragStart = nil; dragAxis = nil; feedback = nil; suppressTapUntil = .distantPast
        playback = PlaybackModel(source: source, history: library.history)
        menu = nil; showControls()
    }

    private func selectVideo(_ video: VideoFile) {
        guard scenePhase == .active,
              playlistItems.contains(where: { if case .local(let value) = $0 { return value.id == video.id }; return false }) else { return }
        if playback.source.localVideo?.id == video.id { menu = nil; return }
        replaceSource(PlaybackSource(video: video))
    }

    private func selectOnline(_ video: OnlineVideo, refreshOnFailure: Bool = false) {
        guard scenePhase == .active, selectingOnlineID == nil else { return }
        if playback.source.savedVideoID == video.id { menu = nil; return }
        selectingOnlineID = video.id
        let requestID = UUID()
        selectionID = requestID
        selectionTask = Task { @MainActor in
            defer { if selectionID == requestID { selectingOnlineID = nil; selectionID = nil } }
            do {
                let source = try await library.prepareOnlineSource(video.id)
                try Task.checkCancellation()
                guard scenePhase == .active, selectionID == requestID else { return }
                if refreshOnFailure { library.beginOnlineRecovery(video.id) }
                replaceSource(source)
            } catch {
                guard !Task.isCancelled, selectionID == requestID else { return }
                if refreshOnFailure { library.requestSourceRefresh(video.id, resumePlayback: true); close() }
                else { playlistFailureID = video.id }
            }
        }
    }

    private func toggleOnlineBookmark() {
        guard playback.isReady, playback.errorMessage == nil else { return }
        if let video = onlineRecord {
            do {
                try library.online.trash(video.id, unlocked: library.vault.isUnlocked)
                savedOnlineID = nil; coverRequest = nil
                notifyTimepoint("已移入回收站")
            } catch { notifyTimepoint("无法取消收藏，请重试。") }
        } else { saveOnlineVideo(updating: false) }
    }

    private func saveOnlineVideo(updating: Bool) {
        guard playback.isReady, playback.errorMessage == nil, let page = playback.source.pageURL else { return }
        do {
            let id: UUID
            if updating, let target = updateTarget {
                try library.online.update(target.id, pageURL: page, mediaURL: playback.source.url,
                    cookieHost: playback.source.cookieHost, title: playback.source.title,
                    duration: playback.duration, unlocked: library.vault.isUnlocked, qualities: playback.source.qualities)
                id = target.id
                let resume = target.position < playback.duration - 0.5 ? target.position : 0
                playback.seek(to: resume, resumeAfterSeek: playback.isPlaying || playback.player.rate > 0)
                notifyTimepoint("已更新播放链接")
            } else {
                let result = try library.online.add(pageURL: page, mediaURL: playback.source.url,
                    cookieHost: playback.source.cookieHost, title: playback.source.title,
                    duration: playback.duration, position: playback.position, timepointKey: timepointKey, qualities: playback.source.qualities)
                guard result.video.deletedAt == nil else { notifyTimepoint("此视频已在回收站中，可前往恢复。"); return }
                id = result.video.id
                notifyTimepoint(result.inserted ? "已收藏视频" : "已收藏")
            }
            savedOnlineID = id
            coverRequest = OnlineCoverRequest(videoID: id, asset: playback.source.asset, time: playback.position)
            menu = nil
        } catch { notifyTimepoint("无法保存收藏，请重试。") }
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

    private func selectTimepoints(_ points: [VideoTimepoint]) {
        if points.count == 1, let point = points.first {
            selectTimepoint(point)
        } else {
            showTimepointChoices(points)
        }
    }

    private func showTimepointChoices(_ points: [VideoTimepoint]) {
        guard !points.isEmpty else { return }
        timepointGroup = points.map(\.id)
        menu = .timepoints
    }

    private func notifyTimepoint(_ text: String) {
        timepointNotice = text
        timepointNoticeRevision = UUID()
    }

    private func qualityPanel() -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("清晰度")
                .font(.caption.weight(.medium))
                .foregroundStyle(NagiStyle.secondary)
                .padding(.horizontal, 8)
            if playback.qualityChoices.count < 2 {
                Text(playback.source.savedVideoID == nil ? "当前来源没有其他可用清晰度。" : "该收藏未包含其他清晰度，可从来源网页重新分析。")
                    .font(.subheadline)
                    .foregroundStyle(NagiStyle.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8)
                if let video = onlineRecord {
                    Button("刷新") {
                        menu = nil
                        library.requestSourceRefresh(video.id)
                        close()
                    }
                    .font(.subheadline)
                    .foregroundStyle(NagiStyle.accent)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.horizontal, 8)
                }
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(playback.qualityChoices) { quality in
                            let selected = playback.activeQualityURL == quality.url
                            Button {
                                playback.switchQuality(quality)
                                menu = nil
                                showControls()
                            } label: {
                                HStack(spacing: 12) {
                                    Text(quality.label)
                                    Spacer(minLength: 0)
                                    if selected {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 13, weight: .semibold))
                                    }
                                }
                                .font(.subheadline.weight(selected ? .semibold : .regular))
                                .foregroundStyle(selected ? NagiStyle.accent : .white)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .padding(.horizontal, 12)
                                .background(selected ? NagiStyle.accent.opacity(0.16) : .clear,
                                            in: RoundedRectangle(cornerRadius: 10))
                                .contentShape(RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 240)
            }
        }
        .padding(10)
        .frame(width: 208)
        .background(NagiStyle.surface, in: RoundedRectangle(cornerRadius: 16))
        .presentationCompactAdaptation(.popover)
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
                    if isWebPlayback && playback.source.pageURL != nil && updateTarget != nil {
                        Button { saveOnlineVideo(updating: true) } label: {
                            HStack { Image(systemName: "arrow.triangle.2.circlepath"); Spacer() }
                                .frame(height: 44).contentShape(Rectangle())
                        }
                        .accessibilityLabel("更新这条收藏")
                        .disabled(!playback.isReady || playback.errorMessage != nil)
                        Divider()
                    }
                    if !playback.source.isPrivate {
                        Button { minimizeToMiniPlayer() } label: {
                            HStack { Text("小窗播放"); Spacer(); Image(systemName: "pip.enter") }
                                .padding(.vertical, 16).contentShape(Rectangle())
                        }
                        .disabled(!playback.isReady || playback.errorMessage != nil)
                        Divider()
                    }
                    Toggle("时间点缩略图", isOn: $showTimepointThumbnails)
                        .font(.subheadline)
                        .tint(NagiStyle.accent)
                        .padding(.vertical, 12)
                    Divider()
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

    private func iconButton(_ icon: String, label: String, width: CGFloat = 44, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 20)).frame(width: width, height: 44).contentShape(Rectangle())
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
    private func minimizeToMiniPlayer() {
        guard !playback.source.isPrivate, playback.isReady, playback.errorMessage == nil else { return }
        minimizingToMiniPlayer = true
        library.startMiniPlayer(playback: playback, updateOnlineID: updateOnlineID)
        close(stoppingPlayback: false)
    }

    private func close() { close(stoppingPlayback: true) }

    private func close(stoppingPlayback: Bool) {
        guard !dismissal.awaitingPortrait else { return }
        scrubPreview.clear()
        if stoppingPlayback { playback.stop() }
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
        guard playback.isReady, playback.errorMessage == nil, !playback.temporarilyFast, !playback.isSwitchingQuality else { return }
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

final class VideoSurfaceView: UIView {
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
