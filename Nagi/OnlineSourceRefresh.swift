import AVFoundation
import Observation
import WebKit

struct OnlineSourceRefreshRequest: Identifiable, Equatable {
    let id = UUID()
    let videoID: UUID
    let resumePlayback: Bool
}

struct OnlineSourceRefreshTarget {
    let video: OnlineVideo

    func matches(_ current: OnlineVideo?) -> Bool {
        guard let current else { return false }
        return current.id == video.id && current.pageURL == video.pageURL && current.mediaURL == video.mediaURL &&
            current.isPrivate == video.isPrivate && current.timepointKey == video.timepointKey
    }

    func automaticCandidate(in candidates: [WebVideoCandidate], pageURL: URL) -> WebVideoCandidate? {
        guard pageURL == video.pageURL else { return nil }
        let visible = WebVideoAnalysis.visibleVideos(candidates, minimumDuration: 0)
        guard visible.count == 1, let candidate = visible.first,
              candidate.declaredMainSource == true, (candidate.analysisPhase ?? candidate.phase) == .content,
              candidate.nativeURL != nil, candidate.duration <= 0 || sameDuration(candidate.duration) else { return nil }
        return candidate
    }

    func sameDuration(_ duration: Double) -> Bool {
        duration.isFinite && abs(duration - video.duration) <= max(3, video.duration * 0.02)
    }

    @MainActor
    func commit(source: PlaybackSource, duration: Double, store: OnlineVideoStore,
                canAccess: () -> Bool) throws -> OnlineVideo {
        guard canAccess(), matches(store.item(video.id, unlocked: true)), let page = source.pageURL else { throw CancellationError() }
        try store.update(video.id, pageURL: page, mediaURL: source.url, cookieHost: source.cookieHost,
            title: source.title, duration: duration, unlocked: true, qualities: source.qualities)
        guard let updated = store.item(video.id, unlocked: true) else { throw CancellationError() }
        return updated
    }
}

/// One user-initiated refresh owns one temporary page and a bounded automatic attempt.
@MainActor
@Observable
final class OnlineSourceRefresh {
    private enum Phase { case idle, automatic, manual, finishing }
    private var phase = Phase.idle
    private(set) var page: BrowserModel?
    private(set) var request: OnlineSourceRefreshRequest?
    var conflict = false
    var automaticPage: BrowserModel? { phase == .automatic ? page : nil }
    var isManual: Bool { phase == .manual || phase == .finishing }
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var deadline: Task<Void, Never>?
    @ObservationIgnored private weak var tabs: BrowserTabsModel?
    @ObservationIgnored private var manualTabID: UUID?
    @ObservationIgnored private var finish: ((PlaybackSource?, Bool) -> Void)?
    @ObservationIgnored private var access: (() -> Bool)?
    @ObservationIgnored private var pendingSource: PlaybackSource?
    @ObservationIgnored private var pendingConflict = false

    func start(_ request: OnlineSourceRefreshRequest, video: OnlineVideo, store: OnlineVideoStore,
               tabs: BrowserTabsModel, canAccess: @escaping () -> Bool,
               onManual: @escaping () -> Void, onFinish: @escaping (PlaybackSource?, Bool) -> Void,
               timeout: Duration = .seconds(15),
               makePage: @MainActor (BrowserTabsModel) -> BrowserModel = { $0.makeSourceRefreshPage() },
               openPage: @MainActor (BrowserModel, URL) -> Void = { $0.open($1) }) {
        cancel()
        guard canAccess(), store.item(video.id, unlocked: true) != nil else { onFinish(nil, false); return }
        let target = OnlineSourceRefreshTarget(video: video)
        self.request = request; self.tabs = tabs; access = canAccess; finish = onFinish
        pendingSource = nil; pendingConflict = false; conflict = false; phase = .automatic
        let page = makePage(tabs)
        self.page = page
        page.sourceRefreshTitle = video.title
        page.sourceRefreshIsAutomatic = true
        page.onRefreshSource = { [weak self, weak page] source, duration in
            guard let self, let page, self.request?.id == request.id, self.page === page,
                  phase != .idle, canAccess(), !Task.isCancelled else { throw CancellationError() }
            if phase == .automatic {
                guard source.pageURL == video.pageURL, target.sameDuration(duration) else { throw CocoaError(.fileReadUnknown) }
            }
            do {
                let updated = try target.commit(source: source, duration: duration, store: store, canAccess: canAccess)
                pendingSource = PlaybackSource(webURL: updated.mediaURL, title: updated.title, asset: source.asset,
                    startPosition: updated.resumePosition, pageURL: updated.pageURL, cookieHost: updated.cookieHost,
                    savedVideoID: updated.id, savedTimepointKey: updated.timepointKey, isPrivate: updated.isPrivate,
                    qualities: updated.qualities ?? [])
                phase = .finishing
                deadline?.cancel()
            } catch {
                if (error as? CocoaError)?.code == .fileWriteFileExists {
                    pendingConflict = true
                    phase = .finishing
                    deadline?.cancel()
                } else if error is CancellationError { cancel() }
                throw error
            }
        }
        page.onCancelSourceRefresh = { [weak self] in self?.cancel() }
        page.onRefreshFinished = { [weak self] in
            guard let self, self.request?.id == request.id else { return }
            let showConflict = pendingConflict
            finishRefresh()
            conflict = showConflict
        }
        deadline = Task { [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            guard let self, self.request?.id == request.id, phase == .automatic else { return }
            handToWeb(onManual)
        }
        openPage(page, video.pageURL)
        worker = Task { [weak self, weak page] in
            guard let self, let page else { return }
            var attempted = false
            while !Task.isCancelled, self.request?.id == request.id, phase == .automatic {
                guard canAccess(), target.matches(store.item(video.id, unlocked: true)) else { cancel(); return }
                if page.loadFailed || page.blockedNavigation != nil { handToWeb(onManual); return }
                if !page.isLoading, page.url != nil {
                    if page.videoAnalysis == nil { page.openVideoAnalysis() }
                    if let analysis = page.videoAnalysis, !analysis.isScanning {
                        if !analysis.errors.isEmpty { handToWeb(onManual); return }
                        if !attempted, let candidate = page.automaticRefreshCandidate(for: target) {
                            attempted = true
                            page.selectAnalyzedVideo(candidate.id, action: .refresh, store: store)
                        } else if !attempted, !analysis.videos.isEmpty {
                            handToWeb(onManual); return
                        } else if !attempted { page.refreshVideoAnalysis() }
                    }
                }
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
        }
    }

    private func handToWeb(_ onManual: () -> Void) {
        guard phase == .automatic, let page, let tabs, access?() == true else { cancel(); return }
        worker?.cancel(); worker = nil; deadline?.cancel(); deadline = nil
        page.cancelSourceRefreshPreparation()
        phase = .manual; page.sourceRefreshIsAutomatic = false
        if page.videoAnalysis?.videos.isEmpty != false { page.dismissVideoAnalysis() }
        guard let id = tabs.adoptSourceRefreshPage(page) else { cancel(); return }
        manualTabID = id
        onManual()
    }

    func validateAccess() {
        if request != nil, access?() != true { cancel() }
    }

    func validateSelectedPage() {
        if isManual, let manualTabID, tabs?.session.selectedID != manualTabID { cancel() }
    }

    func cancel() { finishRefresh(cancelled: true) }

    private func finishRefresh(cancelled: Bool = false) {
        guard phase != .idle else { return }
        let callback = finish
        let source = cancelled ? nil : pendingSource
        let oldPage = page; let oldTabs = tabs; let tabID = manualTabID
        let returnToLibrary = tabID != nil && tabID == oldTabs?.session.selectedID
        phase = .idle; request = nil; page = nil; finish = nil; access = nil; pendingSource = nil; pendingConflict = false; manualTabID = nil
        worker?.cancel(); worker = nil; deadline?.cancel(); deadline = nil
        oldPage?.onRefreshSource = nil; oldPage?.onRefreshFinished = nil; oldPage?.onCancelSourceRefresh = nil; oldPage?.sourceRefreshTitle = nil
        oldPage?.cancelSourceRefreshPreparation(); oldPage?.dismissVideoAnalysis()
        if let tabID { oldTabs?.discardSourceRefreshPage(tabID) } else { oldPage?.dispose() }
        oldTabs?.releaseSourceRefreshPage()
        callback?(source, returnToLibrary)
    }
}
