import Observation
import UIKit
import WebKit

@MainActor
@Observable
final class BrowserTabsModel {
    let store: BrowserStore
    let session: BrowserTabSession
    let downloads = BrowserDownloads()
    private(set) var newTabID: UUID?
    private(set) var pages: [UUID: BrowserModel] = [:]
    private(set) var previews: [UUID: UIImage] = [:]
    private(set) var showingOverview = false
    var notice: String?
    @ObservationIgnored private var active = false
    @ObservationIgnored private var sourceRefreshReserved = false
    @ObservationIgnored private var snapshotTokens: [UUID: UUID] = [:]

    private(set) var launchHome: Bool
    private var pendingHomeURL: URL?
    private let homePage: BrowserModel
    var current: BrowserModel? { launchHome ? homePage : pages[session.selectedID] }
    var canAddTab: Bool { session.tabs.count < 10 && current?.nativeSession == nil }

    init(store: BrowserStore = BrowserStore(), session: BrowserTabSession = BrowserTabSession(), startsAtHome: Bool = false) {
        self.launchHome = startsAtHome
        self.store = store
        self.session = session
        self.homePage = BrowserModel(store: store)
        for tab in session.tabs {
            if let data = session.previewData(for: tab.id), let image = UIImage(data: data) { previews[tab.id] = image }
        }
    }

    func setActive(_ active: Bool) {
        if self.active && !active { capturePreview() }
        self.active = active
        homePage.setActive(active && launchHome)
        if active && !showingOverview {
            if !launchHome { ensureCurrent() }
            homePage.setActive(launchHome)
        }
        updateActivity()
    }

    func openMangaSource(_ url: URL) {
        launchHome = false
        homePage.setActive(false)
        ensureCurrent()
        showingOverview = false
        setActive(true)
        if let tab = session.tabs.first(where: { $0.url == url }) { select(tab.id) }
        else { current?.open(url) }
    }

    func openOnlineSource(_ video: OnlineVideo) {
        launchHome = false
        homePage.setActive(false)
        showingOverview = false
        notice = nil
        setActive(true)
        guard BrowserAddress.isBrowsableURL(video.pageURL) else {
            notice = "无法打开来源网页，请检查链接后重试。"
            return
        }

        capturePreview()
        current?.setActive(false)
        if session.tabs.count >= 10 {
            guard let oldestBackgroundID = session.tabs.first(where: { $0.id != session.selectedID })?.id else {
                notice = "无法为来源网页创建新标签。"
                updateActivity()
                return
            }
            removeTab(oldestBackgroundID)
        }

        guard let id = session.add(url: video.pageURL) else {
            notice = "无法为来源网页创建新标签。"
            updateActivity()
            return
        }
        newTabID = id
        let page = makePage(id: id)
        page.updatingOnlineVideoID = video.id
        pages[id] = page
        page.setActive(true)
        page.open(video.pageURL)
        updateActivity()
    }

    func makeSourceRefreshPage() -> BrowserModel {
        sourceRefreshReserved = true
        session.releaseBackgroundPages()
        prunePages()
        updateActivity()
        let page = BrowserModel(store: store, downloads: downloads)
        page.recordsHistory = false
        page.sourceRefreshIsAutomatic = true
        page.setActive(true)
        return page
    }

    func discardSourceRefreshPage(_ id: UUID) {
        removeTab(id)
        if active && !showingOverview { ensureCurrent() }
        updateActivity()
    }

    func releaseSourceRefreshPage() { sourceRefreshReserved = false; updateActivity() }

    func adoptSourceRefreshPage(_ page: BrowserModel) -> UUID? {
        guard let url = page.addressURL else { return nil }
        current?.setActive(false)
        if session.tabs.count >= 10, let oldest = session.tabs.first(where: { $0.id != session.selectedID }) {
            removeTab(oldest.id)
        }
        guard let id = session.add(url: url) else { return nil }
        newTabID = id; showingOverview = false
        prunePages()
        configurePage(page, id: id)
        pages[id] = page
        sourceRefreshReserved = false
        // Root switches to the browser immediately after adoption. Keep this
        // page's analysis state intact until that SwiftUI update arrives.
        active = true
        updateActivity()
        return id
    }

    func showOverview() {
        guard current?.nativeSession == nil else { return }
        capturePreview()
        showingOverview = true
        updateActivity()
    }

    func dismissOverview() {
        showingOverview = false
        if active { ensureCurrent() }
        updateActivity()
    }

    func openFromHome(_ url: URL) {
        if launchHome {
            if let blank = session.tabs.first(where: { $0.url == nil }) { select(blank.id) }
            else if canAddTab { add() }
            else { pendingHomeURL = url; showOverview(); return }
        }
        current?.open(url)
    }

    func select(_ id: UUID) {
        launchHome = false
        homePage.setActive(false)
        guard current?.nativeSession == nil else { return }
        if id != session.selectedID { capturePreview() }
        current?.setActive(false)
        session.select(id)
        showingOverview = false
        prunePages()
        if active { ensureCurrent() }
        if let url = pendingHomeURL {
            pendingHomeURL = nil
            current?.open(url)
        }
        updateActivity()
    }

    func add() {
        launchHome = false
        homePage.setActive(false)
        guard current?.nativeSession == nil else { return }
        guard session.tabs.count < 10 else { notice = "标签页已满，请先关闭一个。"; return }
        capturePreview()
        current?.setActive(false)
        newTabID = session.add()
        showingOverview = false
        prunePages()
        if active { ensureCurrent() }
        updateActivity()
    }

    func close(_ id: UUID) {
        guard current?.nativeSession == nil else { return }
        let wasLast = session.tabs.count == 1
        removeTab(id)
        if wasLast { showingOverview = false }
        if active && !showingOverview { ensureCurrent() }
        updateActivity()
    }

    private func removeTab(_ id: UUID) {
        session.close(id)
        snapshotTokens.removeValue(forKey: id)
        previews.removeValue(forKey: id)
        prunePages()
    }

    func handleMemoryWarning() {
        session.releaseBackgroundPages()
        prunePages()
    }

    private func ensureCurrent() {
        let id = session.selectedID
        guard pages[id] == nil, let tab = session.tabs.first(where: { $0.id == id }) else { return }
        prunePages()
        let page = makePage(id: id)
        pages[id] = page
        page.setActive(active && !showingOverview)
        if let url = tab.url { page.open(url) }
    }

    private func makePage(id: UUID, configuration: WKWebViewConfiguration = WKWebViewConfiguration()) -> BrowserModel {
        let page = BrowserModel(store: store, configuration: configuration, downloads: downloads)
        configurePage(page, id: id)
        return page
    }

    private func configurePage(_ page: BrowserModel, id: UUID) {
        page.onStateChanged = { [weak self] page in
            guard let self, pages[id] === page else { return }
            let previousURL = session.tabs.first(where: { $0.id == id })?.url
            session.update(id: id, url: page.addressURL, title: page.title)
            if previousURL != page.addressURL { previews.removeValue(forKey: id) }
            if page.showingHome {
                snapshotTokens.removeValue(forKey: id)
                previews.removeValue(forKey: id)
            }
        }
        page.onNewWindow = { [weak self] configuration, url in
            self?.openNewWindow(configuration: configuration, url: url)
        }
    }

    private func openNewWindow(configuration: WKWebViewConfiguration, url: URL) -> WKWebView? {
        guard active, !showingOverview, current?.nativeSession == nil else { return nil }
        guard session.tabs.count < 10 else { notice = "标签页已满，请先关闭一个。"; return nil }
        capturePreview()
        current?.setActive(false)
        guard let id = session.add(url: url) else { return nil }
        prunePages()
        let page = makePage(id: id, configuration: configuration)
        pages[id] = page
        page.setActive(true)
        page.prepareNewWindow(url: url)
        updateActivity()
        return page.webView
    }

    private func updateActivity() {
        for (id, page) in pages { page.setActive(active && !sourceRefreshReserved && !showingOverview && id == session.selectedID) }
    }

    private func prunePages() {
        let keep = Set(session.residentIDs)
        for id in Array(pages.keys) where !keep.contains(id) {
            pages.removeValue(forKey: id)?.dispose()
        }
    }

    func capturePreview() {
        let id = session.selectedID
        guard let page = pages[id], !page.showingHome, page.webView.window != nil,
              page.webView.bounds.width > 0, page.webView.bounds.height > 0 else { return }
        guard let url = page.addressURL else { return }
        let token = UUID()
        snapshotTokens[id] = token
        let config = WKSnapshotConfiguration()
        config.snapshotWidth = 180
        config.rect = CGRect(origin: .zero, size: CGSize(width: page.webView.bounds.width,
            height: min(page.webView.bounds.height, page.webView.bounds.width * 0.9)))
        config.afterScreenUpdates = false
        page.webView.takeSnapshot(with: config) { [weak self] image, _ in
            guard let self, snapshotTokens[id] == token,
                  session.tabs.contains(where: { $0.id == id && $0.url == url }) else { return }
            snapshotTokens.removeValue(forKey: id)
            if let image {
                previews[id] = image
                if let data = image.jpegData(compressionQuality: 0.65) { try? session.savePreview(data, for: id, url: url) }
            }
        }
    }
}
