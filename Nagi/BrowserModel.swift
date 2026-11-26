import AVFoundation
import Observation
import WebKit

@MainActor
@Observable
final class BrowserModel: NSObject, WKNavigationDelegate, WKUIDelegate {
    let store: BrowserStore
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
    private(set) var loadFailed = false
    var alertMessage: String?
    var navigationNotice: String?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var requestedURL: URL?
    @ObservationIgnored private var active = false
    var hasPage: Bool { requestedURL != nil }
    var addressURL: URL? { showingHome ? nil : (isLoading ? requestedURL : url ?? requestedURL) }

    private struct DetectedVideo {
        let candidate: WebVideoCandidate
        let frame: WKFrameInfo
    }
    private struct NativeContext {
        let token: UUID
        let video: DetectedVideo
        var position: Double
        var failed = false
    }
    var nativeSession: WebPlaybackSession?
    private var detectedVideos: [String: DetectedVideo] = [:]
    private var handoff = WebVideoHandoffState()
    @ObservationIgnored private var handoffTask: Task<Void, Never>?
    @ObservationIgnored private var timeoutTask: Task<Void, Never>?
    @ObservationIgnored private var pendingAsset: AVURLAsset?
    @ObservationIgnored private var fullscreenExitWaiter: CheckedContinuation<Void, Never>?
    private var nativeContext: NativeContext?
    var hasVideoCandidate: Bool { !showingHome && detectedVideos.values.contains { $0.candidate.area > 0 } }
    var isPreparingNativePlayback: Bool { handoff.token != nil && nativeSession == nil }

    init(store: BrowserStore, configuration: WKWebViewConfiguration = WKWebViewConfiguration()) {
        self.store = store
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
    private func loadPage(_ url: URL) {
        requestedURL = url
        loadFailed = false
        isLoading = true
        showingHome = false
        navigationNotice = nil
        updateMediaState()
        webView.load(URLRequest(url: url))
        onStateChanged?(self)
    }
    func goBack() {
        if showingHome && hasPage { showingHome = false; updateMediaState(); onStateChanged?(self) }
        else { webView.goBack() }
    }
    func goForward() { webView.goForward() }
    func goHome() {
        cancelPreparation()
        webView.stopLoading()
        showingHome = true
        navigationNotice = nil
        updateMediaState()
        onStateChanged?(self)
    }
    func reload() {
        if loadFailed, let requestedURL { open(requestedURL) }
        else if webView.url != nil { webView.reload() }
        else if let requestedURL { open(requestedURL) }
    }
    func stop() { webView.stopLoading(); syncState() }
    func setActive(_ active: Bool) {
        self.active = active
        if !active && nativeContext == nil { cancelPreparation() }
        updateMediaState()
    }

    private func updateMediaState() {
        let suspended = !active || showingHome || nativeContext != nil
        if suspended { webView.pauseAllMediaPlayback(completionHandler: nil) }
        webView.setAllMediaPlaybackSuspended(suspended, completionHandler: nil)
    }
    private func syncState() {
        url = webView.url
        title = webView.title ?? ""
        progress = webView.estimatedProgress
        isLoading = webView.isLoading
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
        onStateChanged?(self)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .cancel }
        let mainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        guard BrowserNavigationPolicy.allows(url, isMainFrame: mainFrame, sourceURL: originURL(for: navigationAction.sourceFrame)) else {
            if mainFrame && navigationAction.navigationType == .linkActivated {
                navigationNotice = "暂不支持打开这类链接。"
            }
            return .cancel
        }
        if navigationAction.shouldPerformDownload {
            if mainFrame && navigationAction.navigationType == .linkActivated { navigationNotice = "暂不支持下载。" }
            return .cancel
        }
        if navigationAction.targetFrame?.isMainFrame == true { requestedURL = url }
        return .allow
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard navigationResponse.canShowMIMEType else {
            if navigationResponse.isForMainFrame { navigationNotice = "无法在浏览器中打开这个文件。" }
            return .cancel
        }
        return .allow
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard active, !showingHome, navigationAction.targetFrame == nil,
              let url = navigationAction.request.url,
              BrowserNavigationPolicy.allowsNewWindow(url,
                isLinkActivated: navigationAction.navigationType == .linkActivated,
                isDownload: navigationAction.shouldPerformDownload) else { return nil }
        return onNewWindow?(configuration, url)
    }
    // WebKit will load the request returned from createWebViewWith, so do not load twice.
    func prepareNewWindow(url: URL) {
        requestedURL = url
        showingHome = false
        isLoading = true
        updateMediaState()
        onStateChanged?(self)
    }

    func dispose() {
        onStateChanged = nil
        onNewWindow = nil
        active = false
        cancelPreparation()
        updateMediaState()
        webView.stopLoading()
        observations.removeAll()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "nagiVideo", contentWorld: .defaultClient)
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
        loadFailed = false
        resetVideoDetection()
        syncState()
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        syncState()
        guard let url = webView.url, BrowserAddress.isBrowsableURL(url) else { return }
        requestedURL = url
        do { try store.recordVisit(url: url, title: webView.title ?? "") }
        catch { alertMessage = "无法保存浏览器记录，请稍后重试。" }
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        navigationFailed(error)
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        navigationFailed(error)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { loadFailed = true; syncState() }
    fileprivate func receiveVideoMessage(_ message: WKScriptMessage) {
        guard message.webView === webView, active, !showingHome, nativeContext == nil,
              message.frameInfo.securityOrigin.protocol == "https",
              let data = try? JSONSerialization.data(withJSONObject: message.body), data.count < 16_384,
              let candidate = try? JSONDecoder().decode(WebVideoCandidate.self, from: data),
              !candidate.src.isEmpty else { return }
        let key = candidate.documentID + "/" + candidate.elementID
        if detectedVideos.count >= 64 && detectedVideos[key] == nil { return }
        let video = DetectedVideo(candidate: candidate, frame: message.frameInfo)
        detectedVideos[key] = video
    }

    func attemptNativePlayback() {
        let choices = detectedVideos.values.filter { $0.candidate.area > 0 }.sorted {
            if $0.candidate.paused != $1.candidate.paused { return !$0.candidate.paused }
            return $0.candidate.area > $1.candidate.area
        }
        guard let video = choices.first else { return }
        attemptNativePlayback(video)
    }

    private func attemptNativePlayback(_ video: DetectedVideo) {
        guard active, !showingHome, nativeContext == nil,
              let token = handoff.begin() else { return }
        guard let url = video.candidate.nativeURL else {
            failPreparation(token)
            return
        }
        handoffTask = Task { [weak self] in
            guard let self else { return }
            do {
                let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
                    webView.configuration.websiteDataStore.httpCookieStore.getAllCookies {
                        continuation.resume(returning: $0)
                    }
                }
                guard handoff.token == token, !Task.isCancelled, active, !showingHome else { return }
                let asset = AVURLAsset(url: url, options: [AVURLAssetHTTPCookiesKey: video.candidate.applicableCookies(cookies, pageHost: video.frame.securityOrigin.host)])
                pendingAsset = asset
                timeoutTask = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(10)) } catch { return }
                    guard let self, handoff.token == token else { return }
                    asset.cancelLoading()
                    failPreparation(token)
                }
                let (playable, duration, protected) = try await asset.load(.isPlayable, .duration, .hasProtectedContent)
                guard handoff.token == token, !Task.isCancelled, active, !showingHome else { return }
                guard playable, !protected, duration.seconds.isFinite, duration.seconds > 0,
                      let fresh = try await videoState(video), fresh.id == video.candidate.id else {
                    failPreparation(token)
                    return
                }
                guard handoff.token == token, !Task.isCancelled, active, !showingHome else { return }
                await withCheckedContinuation { continuation in
                    webView.pauseAllMediaPlayback { continuation.resume() }
                }
                guard handoff.token == token, !Task.isCancelled, active, !showingHome else { return }
                nativeContext = NativeContext(token: token, video: video, position: fresh.currentTime)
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
                                            asset: asset, startPosition: fresh.currentTime)
                nativeSession = WebPlaybackSession(id: token, source: source)
            } catch {
                if handoff.token == token {
                    if nativeContext?.token == token {
                        abandonPreparedContext(token)
                        if active && !showingHome { navigationNotice = "暂时无法切换播放器，请继续在网页播放。" }
                    } else { failPreparation(token) }
                }
            }
        }
    }

    private func videoState(_ video: DetectedVideo) async throws -> WebVideoCandidate? {
        try await withCheckedThrowingContinuation { continuation in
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
            webView.callAsyncJavaScript("return globalThis.__nagiVideo?.state(id)?.documentID === documentID ? globalThis.__nagiVideo.restore(id, time, resume) : false;",
                arguments: ["id": context.video.candidate.elementID, "documentID": context.video.candidate.documentID,
                            "time": context.position, "resume": context.failed],
                in: context.video.frame, in: .defaultClient, completionHandler: nil)
        }
    }

    private func failPreparation(_ token: UUID) {
        guard handoff.finish(token) else { return }
        resumeFullscreenWaiter()
        if nativeContext?.token == token { nativeContext = nil; updateMediaState() }
        timeoutTask?.cancel()
        timeoutTask = nil
        pendingAsset?.cancelLoading()
        pendingAsset = nil
        navigationNotice = "此视频暂不支持原生播放，可继续在网页中播放。"
    }

    private func cancelPreparation() {
        resumeFullscreenWaiter()
        if nativeContext == nil, let token = handoff.token { _ = handoff.finish(token) }
        handoffTask?.cancel()
        timeoutTask?.cancel()
        pendingAsset?.cancelLoading()
        pendingAsset = nil
    }

    private func resetVideoDetection() {
        cancelPreparation()
        handoff.reset()
        detectedVideos.removeAll()
        nativeSession = nil
        nativeContext = nil
        updateMediaState()
    }

    private func navigationFailed(_ error: Error) {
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
        owner?.receiveVideoMessage(message)
    }
}
