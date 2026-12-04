import AVFoundation
import Observation
import WebKit
import UIKit

struct BlockedBrowserNavigation: Identifiable {
    let id = UUID()
    let url: URL
}

struct SavedOnlineVideoPrompt: Identifiable {
    let id = UUID()
    let videoID: UUID
}

@MainActor
@Observable
final class BrowserModel: NSObject, WKNavigationDelegate, WKUIDelegate {
    let store: BrowserStore
    let downloads: BrowserDownloads
    @ObservationIgnored var onStateChanged: ((BrowserModel) -> Void)?
    @ObservationIgnored var onNewWindow: ((WKWebViewConfiguration, URL) -> WKWebView?)?
    @ObservationIgnored let webView: WKWebView
    private(set) var url: URL?
    private(set) var title = ""
    private(set) var progress = 0.0
    private(set) var isLoading = false
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var showingHome = true
    private(set) var toolbarsCollapsed = false
    private(set) var loadFailed = false
    var alertMessage: String?
    var navigationNotice: String?
    private(set) var blockedNavigation: BlockedBrowserNavigation?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var iconTask: Task<Void, Never>?
    @ObservationIgnored private var requestedURL: URL?
    @ObservationIgnored private var active = false
    @ObservationIgnored private var committedURL: URL?
    @ObservationIgnored private var navigationSiteURL: URL?
    @ObservationIgnored private var preservingPageAfterBlock = false
    @ObservationIgnored private var pendingUserURL: URL?
    @ObservationIgnored private var downloadGesture: (origin: URL, target: URL?, time: Date)?
    var hasPage: Bool { requestedURL != nil }
    var addressURL: URL? { showingHome ? nil : (isLoading ? requestedURL : url ?? requestedURL) }

    private struct DetectedVideo {
        let candidate: WebVideoCandidate
        let frame: WKFrameInfo?
        let cookieHost: String
    }
    private struct NativeContext {
        let token: UUID
        let video: DetectedVideo
        var position: Double
        var failed = false
        let resumeOnFailure: Bool
    }
    private(set) var savedVideoPrompt: SavedOnlineVideoPrompt?
    @ObservationIgnored var onPlaySavedVideo: ((UUID) -> Void)?
    @ObservationIgnored private var queuedSavedVideoID: UUID?
    var nativeSession: WebPlaybackSession?
    var updatingOnlineVideoID: UUID?
    var sourceRefreshTitle: String?
    var sourceRefreshIsAutomatic = false { didSet { updateMediaState() } }
    var recordsHistory = true
    @ObservationIgnored var onRefreshSource: ((PlaybackSource, Double) throws -> Void)?
    @ObservationIgnored var onRefreshFinished: (() -> Void)?
    @ObservationIgnored var onCancelSourceRefresh: (() -> Void)?
    @ObservationIgnored private var refreshCompletionPending = false
    private var detectedVideos: [String: DetectedVideo] = [:]
    @ObservationIgnored private var detectedFrames: [String: WKFrameInfo] = [:]
    private(set) var videoAnalysis: WebVideoAnalysis?
    @ObservationIgnored private var analysisTask: Task<Void, Never>?
    @ObservationIgnored private var analysisRequestID: UUID?
    @ObservationIgnored private var queuedNativeSession: WebPlaybackSession?
    @ObservationIgnored private let loadVideoMetadata: @MainActor (AVURLAsset) async throws -> (Bool, CMTime, Bool)
    private var handoff = WebVideoHandoffState()
    @ObservationIgnored private var handoffTask: Task<Void, Never>?
    @ObservationIgnored private var timeoutTask: Task<Void, Never>?
    @ObservationIgnored private var pendingAsset: AVURLAsset?
    @ObservationIgnored private var fullscreenExitWaiter: CheckedContinuation<Void, Never>?
    private var nativeContext: NativeContext?
    var hasVideoCandidate: Bool { !showingHome && !isLoading && detectedVideos.values.contains { $0.candidate.area > 0 } }
    var isPreparingNativePlayback: Bool { handoff.token != nil && nativeSession == nil }

    init(store: BrowserStore, configuration: WKWebViewConfiguration = WKWebViewConfiguration(), downloads: BrowserDownloads = BrowserDownloads(),
         loadVideoMetadata: @escaping @MainActor (AVURLAsset) async throws -> (Bool, CMTime, Bool) = { try await $0.load(.isPlayable, .duration, .hasProtectedContent) }) {
        self.store = store
        self.downloads = downloads
        self.loadVideoMetadata = loadVideoMetadata
        // A new window inherits WebKit's configuration, but owns its own bridge.
        configuration.userContentController = WKUserContentController()
        configuration.allowsInlineMediaPlayback = true
        configuration.preferences.isElementFullscreenEnabled = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        alertMessage = store.loadError
        let bridge = WebVideoBridge(owner: self)
        configuration.userContentController.add(bridge, contentWorld: .defaultClient, name: "nagiVideo")
        configuration.userContentController.add(bridge, contentWorld: .defaultClient, name: "nagiDownloadGesture")
        configuration.userContentController.addUserScript(WKUserScript(source: MangaScanner.observerScript,
            injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        configuration.userContentController.addUserScript(WKUserScript(source: BrowserDownloadPolicy.intentScript,
            injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
        configuration.userContentController.addUserScript(WKUserScript(source: WebVideoScript.playerPhaseSource,
            injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        configuration.userContentController.addUserScript(WKUserScript(source: WebVideoScript.source,
            injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
        webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = false
        observations = [
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.syncState() }
            },
            webView.observe(\.url, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.syncState() }
            },
            webView.observe(\.title, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.syncState() }
            },
            webView.observe(\.fullscreenState, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in
                    guard let self, self.webView.fullscreenState == .notInFullscreen else { return }
                    self.resumeFullscreenWaiter()
                }
            },
            webView.observe(\.isLoading, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.syncState() }
            }
        ]
    }

    func open(_ url: URL) {
        guard BrowserAddress.isBrowsableURL(url) else { navigationNotice = "请输入 HTTPS 网页地址。"; return }
        loadPage(url)
    }
    private func loadPage(_ url: URL, request: URLRequest? = nil) {
        savedVideoPrompt = nil; queuedSavedVideoID = nil
        dismissVideoAnalysis()
        pendingUserURL = url
        blockedNavigation = nil
        requestedURL = url
        loadFailed = false
        isLoading = true
        showingHome = false
        navigationNotice = nil
        updateMediaState()
        webView.load(request ?? URLRequest(url: url))
        onStateChanged?(self)
    }
    func goBack() {
        dismissVideoAnalysis()
        if showingHome && hasPage { showingHome = false; updateMediaState(); onStateChanged?(self) }
        else {
            pendingUserURL = webView.backForwardList.backItem?.url
            webView.goBack()
        }
    }
    func goForward() {
        dismissVideoAnalysis()
        pendingUserURL = webView.backForwardList.forwardItem?.url
        webView.goForward()
    }
    func toggleToolbars() {
        guard !showingHome else { return }
        toolbarsCollapsed.toggle()
    }
    func goHome() {
        savedVideoPrompt = nil; queuedSavedVideoID = nil
        dismissVideoAnalysis()
        downloadGesture = nil
        cancelPreparation()
        webView.stopLoading()
        showingHome = true
        pendingUserURL = nil
        blockedNavigation = nil
        toolbarsCollapsed = false
        navigationNotice = nil
        updateMediaState()
        onStateChanged?(self)
    }
    func reload() {
        dismissVideoAnalysis()
        if loadFailed, let requestedURL { open(requestedURL) }
        else if webView.url != nil { webView.reload() }
        else if let requestedURL { open(requestedURL) }
    }
    func stop() { webView.stopLoading(); syncState() }
    func setActive(_ active: Bool) {
        self.active = active
        if !active { savedVideoPrompt = nil; queuedSavedVideoID = nil; dismissVideoAnalysis() }
        if !active { downloadGesture = nil }
        if !active { blockedNavigation = nil }
        if !active && nativeContext == nil { cancelPreparation() }
        updateMediaState()
    }

    private func updateMediaState() {
        let suspended = !active || showingHome || nativeContext != nil || sourceRefreshIsAutomatic
        if suspended { webView.pauseAllMediaPlayback(completionHandler: nil) }
        webView.setAllMediaPlaybackSuspended(suspended, completionHandler: nil)
    }
    private func syncState() {
        if preservingPageAfterBlock && webView.url == committedURL { preservingPageAfterBlock = false }
        url = preservingPageAfterBlock ? committedURL : webView.url
        if let analysis = videoAnalysis, analysis.pageURL != url { dismissVideoAnalysis() }
        title = webView.title ?? ""
        progress = webView.estimatedProgress
        isLoading = webView.isLoading
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
        onStateChanged?(self)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let destination = navigationAction.request.url else { return .cancel }
        let mainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        guard BrowserNavigationPolicy.allows(destination, isMainFrame: mainFrame, sourceURL: originURL(for: navigationAction.sourceFrame)) else {
            if mainFrame && navigationAction.navigationType == .linkActivated { navigationNotice = "暂不支持打开这类链接。" }
            return .cancel
        }
        if BrowserDownloadPolicy.shouldStart(destination, declaredDownload: navigationAction.shouldPerformDownload,
                                             linkActivated: navigationAction.navigationType == .linkActivated,
                                             recentDownloadGesture: hasDownloadGesture(for: navigationAction)) {
            downloadGesture = nil
            startDownload(navigationAction.request)
            return .cancel
        }
        if mainFrame && showingHome && pendingUserURL == nil { return .cancel }
        let userInitiated = navigationAction.sourceFrame.isMainFrame &&
            (navigationAction.navigationType == .linkActivated || navigationAction.navigationType == .formSubmitted ||
             navigationAction.navigationType == .formResubmitted || navigationAction.navigationType == .backForward)
        let origin = pendingUserURL ?? navigationSiteURL ?? committedURL ?? originURL(for: navigationAction.sourceFrame)
        if BrowserNavigationPolicy.requiresApproval(destination, from: origin, isMainFrame: mainFrame,
                isNewWindow: navigationAction.targetFrame == nil, userInitiated: userInitiated,
                followsApprovedNavigation: pendingUserURL != nil) {
            blockNavigation(to: destination, interruptedMainFrame: mainFrame && navigationAction.targetFrame != nil)
            return .cancel
        }
        if navigationAction.targetFrame == nil {
            // A clicked target=_blank link belongs to this tab unless the user
            // explicitly chose the context menu's new-tab action.
            loadPage(destination, request: navigationAction.request)
            return .cancel
        }
        if userInitiated { pendingUserURL = destination; blockedNavigation = nil }
        if navigationAction.targetFrame?.isMainFrame == true {
            preservingPageAfterBlock = false
            requestedURL = destination
        }
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        let response = navigationResponse.response
        if navigationResponse.isForMainFrame,
           BrowserDownloadPolicy.isAttachment(response) || response.mimeType?.lowercased() == "video/mp4" || !navigationResponse.canShowMIMEType {
            guard BrowserDownloadPolicy.filename(response: response, suggestedFilename: response.suggestedFilename ?? "视频.mp4") != nil else {
                navigationNotice = "目前仅支持下载 MP4 视频。"
                return .cancel
            }
            guard active, !showingHome, nativeContext == nil, !downloads.isActive else {
                navigationNotice = "请等待当前下载完成或先取消下载。"
                return .cancel
            }
            return .download
        }
        if navigationResponse.isForMainFrame, let destination = navigationResponse.response.url,
           BrowserNavigationPolicy.requiresApproval(destination, from: pendingUserURL ?? navigationSiteURL ?? committedURL,
                                                     isMainFrame: true, isNewWindow: false, followsApprovedNavigation: pendingUserURL != nil) {
            blockNavigation(to: destination, interruptedMainFrame: true)
            return .cancel
        }
        guard navigationResponse.canShowMIMEType else {
            if navigationResponse.isForMainFrame { navigationNotice = "无法在浏览器中打开这个文件。" }
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, let destination = navigationAction.request.url {
            if BrowserDownloadPolicy.shouldStart(destination, declaredDownload: navigationAction.shouldPerformDownload,
                                                 linkActivated: navigationAction.navigationType == .linkActivated,
                                                 recentDownloadGesture: hasDownloadGesture(for: navigationAction)) {
                downloadGesture = nil
                startDownload(navigationAction.request)
            } else if navigationAction.navigationType == .linkActivated && navigationAction.sourceFrame.isMainFrame {
                loadPage(destination, request: navigationAction.request)
            } else { blockNavigation(to: destination) }
        }
        return nil
    }

    func webView(_ webView: WKWebView, contextMenuConfigurationFor elementInfo: WKContextMenuElementInfo) async -> UIContextMenuConfiguration? {
        guard let destination = elementInfo.linkURL, BrowserAddress.isBrowsableURL(destination) else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            UIMenu(children: [
                UIAction(title: "打开") { [weak self] _ in self?.open(destination) },
                UIAction(title: "在新标签页打开") { [weak self] _ in
                    guard let self, active, nativeContext == nil else { return }
                    let window = onNewWindow?(WKWebViewConfiguration(), destination)
                    window?.load(URLRequest(url: destination))
                },
                UIAction(title: "复制链接") { _ in UIPasteboard.general.url = destination }
            ])
        }
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        downloads.receive(download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        downloads.receive(download)
    }

    private func startDownload(_ request: URLRequest) {
        guard active, !showingHome, nativeContext == nil else { return }
        if !downloads.start(request, in: webView) { navigationNotice = "请等待当前下载完成或先取消下载。" }
    }

    fileprivate func receiveDownloadGesture(_ message: WKScriptMessage) {
        guard active, !showingHome, let body = message.body as? [String: Any],
              let origin = originURL(for: message.frameInfo) else { return }
        let target = (body["href"] as? String).flatMap(URL.init(string:)).flatMap { BrowserAddress.isBrowsableURL($0) ? $0 : nil }
        downloadGesture = (origin, target, .now)
    }

    private func hasDownloadGesture(for action: WKNavigationAction) -> Bool {
        guard let gesture = downloadGesture else { return false }
        return Date.now.timeIntervalSince(gesture.time) < 2 && gesture.origin == originURL(for: action.sourceFrame) &&
            (gesture.target == nil || gesture.target == action.request.url)
    }

    private func blockNavigation(to destination: URL, interruptedMainFrame: Bool = false) {
        guard BrowserAddress.isBrowsableURL(destination) else { return }
        if active && !showingHome && blockedNavigation == nil {
            blockedNavigation = BlockedBrowserNavigation(url: destination)
        }
        if interruptedMainFrame {
            preservingPageAfterBlock = true
            requestedURL = committedURL ?? url
            pendingUserURL = nil
            loadFailed = false
        }
    }

    func dismissBlockedNavigation(_ id: UUID) {
        if blockedNavigation?.id == id { blockedNavigation = nil }
    }

    func openBlockedNavigation(_ id: UUID) {
        guard active, !showingHome, nativeContext == nil,
              let blocked = blockedNavigation, blocked.id == id else { return }
        if blocked.url.pathExtension.lowercased() == "mp4" {
            dismissBlockedNavigation(id)
            startDownload(URLRequest(url: blocked.url))
            return
        }
        dismissBlockedNavigation(id)
        open(blocked.url)
    }

    // A manually approved destination gets a fresh tab before its single initial load.
    func prepareNewWindow(url: URL) {
        pendingUserURL = url
        requestedURL = url
        showingHome = false
        isLoading = true
        updateMediaState()
        onStateChanged?(self)
    }

    func dispose() {
        dismissVideoAnalysis()
        blockedNavigation = nil
        pendingUserURL = nil
        iconTask?.cancel()
        onStateChanged = nil
        onNewWindow = nil
        onPlaySavedVideo = nil
        savedVideoPrompt = nil; queuedSavedVideoID = nil
        active = false
        cancelPreparation()
        updateMediaState()
        webView.stopLoading()
        observations.removeAll()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "nagiVideo", contentWorld: .defaultClient)
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "nagiDownloadGesture", contentWorld: .defaultClient)
        webView.configuration.userContentController.removeAllUserScripts()
        detectedVideos.removeAll()
        webView.loadHTMLString("", baseURL: nil)
    }

    private func originURL(for frame: WKFrameInfo) -> URL? {
        let origin = frame.securityOrigin
        guard origin.protocol == "https", !origin.host.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = origin.protocol
        components.host = origin.host
        if origin.port != 0 { components.port = origin.port }
        return components.url
    }
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        savedVideoPrompt = nil; queuedSavedVideoID = nil
        dismissVideoAnalysis()
        iconTask?.cancel()
        loadFailed = false
        cancelPreparation()
        syncState()
    }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        downloadGesture = nil
        preservingPageAfterBlock = false
        committedURL = webView.url
        if let committedURL, BrowserAddress.isBrowsableURL(committedURL) { navigationSiteURL = committedURL }
        pendingUserURL = nil
        blockedNavigation = nil
        resetVideoDetection()
        if sourceRefreshIsAutomatic { updateMediaState() }
        syncState()
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        syncState()
        guard let url = webView.url, BrowserAddress.isBrowsableURL(url) else { return }
        requestedURL = url
        guard recordsHistory else { return }
        do { try store.recordVisit(url: url, title: webView.title ?? "") }
        catch { alertMessage = "无法保存浏览器记录，请稍后重试。" }
        refreshBookmarkIcon()
    }
    func refreshBookmarkIcon() {
        iconTask?.cancel()
        guard !showingHome, !isLoading, let pageURL = webView.url,
              let bookmark = store.bookmark(for: pageURL) else { return }
        iconTask = Task { [weak self] in
            guard let self else { return }
            guard let values = try? await webView.callAsyncJavaScript(WebsiteIcon.discoveryScript,
                    arguments: [:], in: nil, contentWorld: .defaultClient) as? [String],
                  !Task.isCancelled, webView.url == pageURL else { return }
            await store.updateIcon(bookmarkID: bookmark.id, candidates: values.compactMap(URL.init(string:)))
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        navigationFailed(error)
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        navigationFailed(error)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { dismissVideoAnalysis(); loadFailed = true; syncState() }
    fileprivate func receiveVideoMessage(_ message: WKScriptMessage) {
        guard message.webView === webView, active, !showingHome, nativeContext == nil,
              message.frameInfo.securityOrigin.protocol == "https",
              let body = message.body as? [String: Any],
              let document = body["documentID"] as? String else { return }
        if detectedFrames.count < 32 || detectedFrames[document] != nil { detectedFrames[document] = message.frameInfo }
        guard let element = body["elementID"] as? String else { return }
        let key = document + "/" + element
        if body["removed"] as? Bool == true { detectedVideos.removeValue(forKey: key); return }
        guard let data = try? JSONSerialization.data(withJSONObject: body), data.count < 65_536,
              let candidate = try? JSONDecoder().decode(WebVideoCandidate.self, from: data) else { return }
        if candidate.src.isEmpty { detectedVideos.removeValue(forKey: key); return }
        if detectedVideos.count >= 64 && detectedVideos[key] == nil {
            guard candidate.userInitiated,
                  let oldest = detectedVideos.min(by: { $0.value.candidate.interactionAt < $1.value.candidate.interactionAt })?.key else { return }
            detectedVideos.removeValue(forKey: oldest)
        }
        detectedVideos[key] = DetectedVideo(candidate: candidate, frame: message.frameInfo, cookieHost: message.frameInfo.securityOrigin.host)
    }

    func openVideoAnalysis() {
        guard active, !showingHome, !isLoading, nativeContext == nil,
              let pageURL = url, BrowserAddress.isBrowsableURL(pageURL) else { return }
        videoAnalysis = WebVideoAnalysis(pageURL: pageURL)
        refreshVideoAnalysis()
    }

    func refreshVideoAnalysis() {
        guard let analysis = videoAnalysis, active, !showingHome else { return }
        cancelPreparation()
        analysisTask?.cancel()
        let requestID = UUID()
        analysisRequestID = requestID
        videoAnalysis?.isScanning = true
        videoAnalysis?.videos = []
        videoAnalysis?.errors = [:]
        videoAnalysis?.message = nil
        analysisTask = Task { [weak self] in
            guard let self else { return }
            let timeout = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
                guard let self, analysisRequestID == requestID else { return }
                analysisTask?.cancel(); analysisRequestID = nil
                videoAnalysis?.isScanning = false
                videoAnalysis?.message = "分析超时，请重新分析。"
            }
            defer { timeout.cancel() }
            let fresh = await refreshCandidates()
            guard !Task.isCancelled, analysisRequestID == requestID, videoAnalysis?.id == analysis.id else { return }
            detectedVideos = Dictionary(fresh.map { ($0.candidate.documentID + "/" + $0.candidate.elementID, $0) }, uniquingKeysWith: { _, new in new })
            videoAnalysis?.videos = WebVideoAnalysis.visibleVideos(
                fresh.map(\.candidate),
                minimumDuration: Double(store.minimumAnalysisDurationSeconds)
            )
            videoAnalysis?.isScanning = false
            analysisRequestID = nil
        }
    }

    func dismissVideoAnalysis() {
        guard videoAnalysis != nil || queuedNativeSession != nil else { return }
        analysisRequestID = nil
        analysisTask?.cancel(); analysisTask = nil
        if let queued = queuedNativeSession { abandonPreparedContext(queued.id) }
        queuedNativeSession = nil
        cancelPreparation()
        videoAnalysis = nil
    }

    func videoAnalysisDidDismiss() {
        if let id = queuedSavedVideoID {
            queuedSavedVideoID = nil
            if active && !showingHome { onPlaySavedVideo?(id) }
            return
        }
        if refreshCompletionPending {
            refreshCompletionPending = false
            onRefreshFinished?()
            return
        }
        // Present only after UIKit has finished dismissing the analysis sheet.
        if let queued = queuedNativeSession, active, !showingHome, nativeContext?.token == queued.id {
            queuedNativeSession = nil
            nativeSession = queued
        } else if videoAnalysis == nil { dismissVideoAnalysis() }
    }

    func dismissSavedVideoPrompt(_ id: UUID) {
        guard savedVideoPrompt?.id == id else { return }
        savedVideoPrompt = nil
    }

    func playSavedVideoPrompt(_ id: UUID) {
        guard active, !showingHome, let prompt = savedVideoPrompt, prompt.id == id else { return }
        savedVideoPrompt = nil
        if videoAnalysis != nil {
            dismissVideoAnalysis()
            queuedSavedVideoID = prompt.videoID
        } else { onPlaySavedVideo?(prompt.videoID) }
    }

    func automaticRefreshCandidate(for target: OnlineSourceRefreshTarget) -> WebVideoCandidate? {
        guard let analysis = videoAnalysis, !analysis.isScanning else { return nil }
        guard let candidate = target.automaticCandidate(in: analysis.videos, pageURL: analysis.pageURL),
              let detected = detectedVideos[candidate.documentID + "/" + candidate.elementID],
              detected.frame?.isMainFrame != false else { return nil }
        return candidate
    }

    func cancelSourceRefreshPreparation() {
        refreshCompletionPending = false
        cancelPreparation()
    }

    func selectAnalyzedVideo(_ id: String, action: WebVideoAction, store: OnlineVideoStore, cover: Data? = nil) {
        guard (action == .refresh) == (onRefreshSource != nil),
              active, !showingHome, !isLoading, nativeContext == nil,
              let analysis = videoAnalysis, !analysis.isScanning, analysis.busyID == nil,
              let candidate = analysis.videos.first(where: { $0.id == id }), candidate.analysisRestriction == nil else { return }
        guard let video = detectedVideos[candidate.documentID + "/" + candidate.elementID], video.candidate.id == id else {
            videoAnalysis?.errors[id] = "视频来源已变化，请重新分析。"
            return
        }
        if action == .unsave {
            guard let mediaURL = video.candidate.nativeURL,
                  let saved = store.matching(page: analysis.pageURL, media: mediaURL, unlocked: false) else {
                videoAnalysis?.savedIDs.remove(id)
                return
            }
            do {
                try store.trash(saved.id, unlocked: false)
                if savedVideoPrompt?.videoID == saved.id { savedVideoPrompt = nil }
                videoAnalysis?.savedIDs.remove(id)
                videoAnalysis?.errors[id] = nil
            } catch {
                videoAnalysis?.errors[id] = "无法取消收藏，请重试。"
            }
            return
        }
        guard let token = handoff.begin() else { return }
        videoAnalysis?.busyID = id
        videoAnalysis?.action = action
        videoAnalysis?.errors[id] = nil
        timeoutTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            self?.failPreparation(token, notice: "读取超时，请重试或在网页中播放。")
        }
        handoffTask = Task { [weak self] in
            guard let self else { return }
            await prepareNativePlayback(video, token: token, savingTo: action == .save ? store : nil, cover: cover, refreshing: action == .refresh)
        }
    }

    private func refreshCandidates() async -> [DetectedVideo] {
        var frames: [WKFrameInfo?] = detectedFrames.values.map { $0 }
        if !frames.contains(where: { $0?.isMainFrame == true }) { frames.insert(nil, at: 0) }
        var fresh: [DetectedVideo] = []
        for frame in frames {
            guard !Task.isCancelled else { break }
            _ = try? await webView.callAsyncJavaScript("globalThis.__nagiPlayerPhase?.refresh();", arguments: [:], in: frame, contentWorld: .page)
            guard let body = try? await webView.callAsyncJavaScript("return globalThis.__nagiVideo?.snapshot() ?? [];", arguments: [:], in: frame, contentWorld: .defaultClient),
                  let data = try? JSONSerialization.data(withJSONObject: body), data.count < 1_048_576,
                  let candidates = try? JSONDecoder().decode([WebVideoCandidate].self, from: data) else { continue }
            fresh.append(contentsOf: candidates.prefix(64).map { DetectedVideo(candidate: $0, frame: frame, cookieHost: frame?.securityOrigin.host ?? webView.url?.host ?? "") })
        }
        return Array(fresh.filter { $0.candidate.canAnalyze }.sorted { $0.candidate.interactionAt > $1.candidate.interactionAt }.prefix(64))
    }

    private func prepareNativePlayback(_ video: DetectedVideo, token: UUID, savingTo store: OnlineVideoStore?, cover: Data?, refreshing: Bool = false) async {
        guard handoff.token == token else { return }
        var pausedForHandoff = false
        var resumeAfterFailedHandoff = false
        defer {
            if pausedForHandoff && resumeAfterFailedHandoff && nativeContext == nil && active && !showingHome && (handoff.token == nil || handoff.token == token) {
                webView.callAsyncJavaScript("globalThis.__nagiVideo?.resume(id);", arguments: ["id": video.candidate.elementID],
                    in: video.frame, in: .defaultClient, completionHandler: nil)
            }
        }
        guard let url = video.candidate.nativeURL else { failPreparation(token); return }
        do {
            guard let initial = try await videoState(video), initial.id == video.candidate.id, initial.canAnalyze, initial.nativeURL == url else {
                failPreparation(token, notice: "视频来源已变化，请重新分析。")
                return
            }
            let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
                webView.configuration.websiteDataStore.httpCookieStore.getAllCookies {
                    continuation.resume(returning: $0)
                }
            }
            guard handoff.token == token, !Task.isCancelled, active, !showingHome else { return }
            let asset = AVURLAsset(url: url, options: [AVURLAssetHTTPCookiesKey: video.candidate.applicableCookies(cookies, pageHost: video.cookieHost)])
            pendingAsset = asset
            timeoutTask?.cancel()
            timeoutTask = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                guard let self, handoff.token == token else { return }
                asset.cancelLoading()
                failPreparation(token)
            }
            let (playable, duration, protected) = try await loadVideoMetadata(asset)
            guard handoff.token == token, !Task.isCancelled, active, !showingHome else { return }
            guard playable, !protected, duration.seconds.isFinite, duration.seconds > 0,
                  let fresh = try await videoState(video), fresh.id == video.candidate.id,
                  fresh.canAnalyze, fresh.nativeURL == url else {
                failPreparation(token, notice: "视频不可读取或来源已变化，请重新分析。")
                return
            }
            guard handoff.token == token, !Task.isCancelled, active, !showingHome else { return }
            let minimumDuration = self.store.minimumAnalysisDurationSeconds
            guard minimumDuration <= 0 || duration.seconds >= Double(minimumDuration) else {
                let notice = "此视频不足 \(minimumDuration) 秒，已过滤。"
                failPreparation(token, notice: notice)
                videoAnalysis?.videos.removeAll { $0.id == video.candidate.id }
                videoAnalysis?.message = notice
                return
            }
            if refreshing {
                guard let commit = onRefreshSource, let pageURL = videoAnalysis?.pageURL,
                      !sourceRefreshIsAutomatic || (fresh.declaredMainSource == true && (fresh.analysisPhase ?? fresh.phase) == .content) else {
                    failPreparation(token, notice: "无法确认原视频，请在网页中选择。")
                    return
                }
                let source = PlaybackSource(webURL: url, title: fresh.title.isEmpty ? title : fresh.title,
                    asset: asset, startPosition: 0, pageURL: pageURL, cookieHost: video.cookieHost,
                    qualities: fresh.qualities ?? [])
                try commit(source, duration.seconds)
                _ = handoff.finish(token)
                timeoutTask?.cancel(); timeoutTask = nil; pendingAsset = nil
                webView.pauseAllMediaPlayback(completionHandler: nil)
                refreshCompletionPending = !sourceRefreshIsAutomatic
                videoAnalysis = nil
                if sourceRefreshIsAutomatic { onRefreshFinished?() }
                return
            }
            if let store, let pageURL = videoAnalysis?.pageURL {
                let source = PlaybackSource(webURL: url, title: fresh.title, asset: asset, startPosition: fresh.currentTime, pageURL: pageURL)
                let result = try store.add(pageURL: pageURL, mediaURL: url, cookieHost: video.cookieHost,
                    title: source.title, duration: duration.seconds, position: fresh.currentTime,
                    timepointKey: source.timepointIdentity + "|duration:\(duration.seconds.bitPattern)", qualities: fresh.qualities ?? [])
                guard result.video.deletedAt == nil else {
                    failPreparation(token, notice: "此视频已在回收站中，请先恢复。")
                    return
                }
                if let cover, result.inserted { try? store.attachCover(cover, id: result.video.id, unlocked: false) }
                savedVideoPrompt = SavedOnlineVideoPrompt(videoID: result.video.id)
                videoAnalysis?.savedIDs.insert(video.candidate.id)
                if let index = videoAnalysis?.videos.firstIndex(where: { $0.id == video.candidate.id }) {
                    var updated = fresh
                    updated.duration = duration.seconds
                    videoAnalysis?.videos[index] = updated
                }
                _ = handoff.finish(token)
                timeoutTask?.cancel(); timeoutTask = nil; pendingAsset = nil
                videoAnalysis?.busyID = nil; videoAnalysis?.action = nil
                return
            }
            guard handoff.token == token, !Task.isCancelled, active, !showingHome else { return }
            pausedForHandoff = true
            resumeAfterFailedHandoff = !fresh.paused
            await withCheckedContinuation { continuation in
                webView.pauseAllMediaPlayback { continuation.resume() }
            }
            guard handoff.token == token, !Task.isCancelled, active, !showingHome else { return }
            guard let final = try await videoState(video), final.id == fresh.id, final.canAnalyze, final.nativeURL == url else {
                failPreparation(token); return
            }
            guard handoff.token == token, !Task.isCancelled, active, !showingHome else { return }
            nativeContext = NativeContext(token: token, video: video, position: final.currentTime, resumeOnFailure: !fresh.paused)
            try await leaveWebFullscreen(video)
            await withCheckedContinuation { continuation in
                webView.closeAllMediaPresentations { continuation.resume() }
            }
            guard handoff.token == token, !Task.isCancelled, active, !showingHome else {
                abandonPreparedContext(token)
                return
            }
            if webView.fullscreenState != .notInFullscreen {
                await withCheckedContinuation { fullscreenExitWaiter = $0 }
            }
            guard handoff.token == token, !Task.isCancelled, active, !showingHome else {
                abandonPreparedContext(token)
                return
            }
            timeoutTask?.cancel()
            timeoutTask = nil
            pendingAsset = nil
            updateMediaState()
            let source = PlaybackSource(webURL: url, title: fresh.title.isEmpty ? title : fresh.title,
                                        asset: asset, startPosition: fresh.currentTime, pageURL: self.url,
                                        cookieHost: video.cookieHost, qualities: fresh.qualities ?? [])
            queuedNativeSession = WebPlaybackSession(id: token, source: source)
            videoAnalysis = nil
        } catch {
            if refreshing, (error as? CocoaError)?.code == .fileWriteFileExists, handoff.token == token {
                _ = handoff.finish(token)
                timeoutTask?.cancel(); timeoutTask = nil; pendingAsset = nil
                refreshCompletionPending = !sourceRefreshIsAutomatic
                videoAnalysis = nil
                if sourceRefreshIsAutomatic { onRefreshFinished?() }
                return
            }
            if handoff.token == token {
                if nativeContext?.token == token {
                    abandonPreparedContext(token)
                    if active && !showingHome { navigationNotice = "暂时无法切换播放器，请继续在网页播放。" }
                } else { failPreparation(token) }
            }
        }
    }

    private func videoState(_ video: DetectedVideo) async throws -> WebVideoCandidate? {
        _ = try? await webView.callAsyncJavaScript("globalThis.__nagiPlayerPhase?.refresh();", arguments: [:], in: video.frame, contentWorld: .page)
        return try await withCheckedThrowingContinuation { continuation in
            webView.callAsyncJavaScript("return globalThis.__nagiVideo?.state(id) ?? null;",
                arguments: ["id": video.candidate.elementID], in: video.frame, in: .defaultClient) { result in
                switch result {
                case .success(let body):
                    guard !(body is NSNull) else { continuation.resume(returning: nil); return }
                    do {
                        let data = try JSONSerialization.data(withJSONObject: body)
                        continuation.resume(returning: try JSONDecoder().decode(WebVideoCandidate.self, from: data))
                    } catch { continuation.resume(throwing: error) }
                case .failure(let error): continuation.resume(throwing: error)
                }
            }
        }
    }

    private func leaveWebFullscreen(_ video: DetectedVideo) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            webView.callAsyncJavaScript("return await globalThis.__nagiVideo?.leaveFullscreen(id);",
                arguments: ["id": video.candidate.elementID], in: video.frame, in: .defaultClient) { result in
                switch result {
                case .success(let value):
                    if (value as? Bool) == true { continuation.resume() }
                    else { continuation.resume(throwing: CocoaError(.coderValueNotFound)) }
                case .failure(let error): continuation.resume(throwing: error)
                }
            }
        }
    }

    private func resumeFullscreenWaiter() {
        let waiter = fullscreenExitWaiter
        fullscreenExitWaiter = nil
        waiter?.resume()
    }

    private func abandonPreparedContext(_ token: UUID) {
        guard nativeContext?.token == token else { return }
        resumeFullscreenWaiter()
        nativeContext = nil
        _ = handoff.finish(token)
        timeoutTask?.cancel()
        pendingAsset?.cancelLoading()
        pendingAsset = nil
        updateMediaState()
    }

    func recordNativeExit(position: Double, failed: Bool) {
        guard nativeContext != nil else { return }
        if position.isFinite, position > 0 || !failed { nativeContext?.position = max(0, position) }
        nativeContext?.failed = failed
    }

    func finishNativePlayback() {
        guard let context = nativeContext else { return }
        nativeContext = nil
        nativeSession = nil
        _ = handoff.finish(context.token)
        if context.failed { navigationNotice = "已返回网页播放。" }
        webView.setAllMediaPlaybackSuspended(!active || showingHome) { [weak self] in
            guard let self, active, !showingHome, nativeContext == nil else { return }
            webView.callAsyncJavaScript("return globalThis.__nagiVideo?.state(id)?.documentID === documentID ? globalThis.__nagiVideo.restore(id, time, resume, source) : false;",
                arguments: ["id": context.video.candidate.elementID, "documentID": context.video.candidate.documentID,
                            "time": context.position, "resume": context.failed && context.resumeOnFailure, "source": context.video.candidate.src],
                in: context.video.frame, in: .defaultClient, completionHandler: nil)
        }
    }

    private func failPreparation(_ token: UUID, notice: String = "暂时无法读取此视频，请重试或在网页中播放。") {
        guard handoff.finish(token) else { return }
        resumeFullscreenWaiter()
        if nativeContext?.token == token { nativeContext = nil; updateMediaState() }
        timeoutTask?.cancel()
        timeoutTask = nil
        pendingAsset?.cancelLoading()
        pendingAsset = nil
        if let id = videoAnalysis?.busyID {
            videoAnalysis?.errors[id] = notice
            videoAnalysis?.busyID = nil; videoAnalysis?.action = nil
        } else { navigationNotice = notice }
    }

    private func cancelPreparation() {
        resumeFullscreenWaiter()
        if nativeContext == nil, let token = handoff.token { _ = handoff.finish(token) }
        handoffTask?.cancel()
        timeoutTask?.cancel()
        pendingAsset?.cancelLoading()
        pendingAsset = nil
        videoAnalysis?.busyID = nil; videoAnalysis?.action = nil
    }

    private func resetVideoDetection() {
        dismissVideoAnalysis()
        cancelPreparation()
        handoff.reset()
        detectedVideos.removeAll()
        detectedFrames.removeAll()
        nativeSession = nil
        nativeContext = nil
        updateMediaState()
    }

    private func navigationFailed(_ error: Error) {
        pendingUserURL = nil
        guard (error as NSError).code != NSURLErrorCancelled else { syncState(); return }
        loadFailed = true
        syncState()
    }
}

@MainActor
private final class WebVideoBridge: NSObject, WKScriptMessageHandler {
    weak var owner: BrowserModel?
    init(owner: BrowserModel) { self.owner = owner }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == "nagiDownloadGesture" { owner?.receiveDownloadGesture(message) }
        else { owner?.receiveVideoMessage(message) }
    }
}
