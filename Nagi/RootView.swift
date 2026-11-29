import SwiftUI
import UIKit
import WebKit

struct RootView: View {
    private enum Tab { case videos, browser }
    @Environment(\.scenePhase) private var scenePhase
    @State private var selection = Tab.videos
    @State private var library = LibraryModel()
    @State private var browser = BrowserTabsModel()
    @State private var sourceRefresh = OnlineSourceRefresh()

    var body: some View {
        TabView(selection: $selection) {
            LibraryView(library: library, isActive: selection == .videos)
                .tabItem { Label { Text("视频") } icon: { Image(uiImage: NagiIcon.squarePlay.tabBarImage) } }
                .tag(Tab.videos)
            BrowserTabsView(tabs: browser, library: library)
                .tabItem { Label { Text("浏览器") } icon: { Image(uiImage: NagiIcon.globe.tabBarImage) } }
                .tag(Tab.browser)
        }
        .toolbarBackground(NagiStyle.background, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
        .onAppear {
            let library = library
            browser.downloads.onComplete = { [weak library] url, filename in
                guard let library else { throw CocoaError(.userCancelled) }
                try await library.importDownloadedVideo(from: url, filename: filename)
            }
            updateBrowserActivity()
        }
        .task { await library.cleanupExpiredTrash() }
        .onChange(of: selection) { _, _ in
            if sourceRefresh.automaticPage != nil && selection != .videos { sourceRefresh.cancel() }
            else if sourceRefresh.isManual && selection != .browser { sourceRefresh.cancel() }
            updateBrowserActivity()
        }
        .onChange(of: library.sourceRefreshRequest?.id) { _, _ in beginSourceRefresh() }
        .onChange(of: library.vault.generation) { _, _ in sourceRefresh.validateAccess() }
        .onChange(of: browser.session.selectedID) { _, _ in sourceRefresh.validateSelectedPage() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { sourceRefresh.cancel() }
            if phase != .active && library.showingTrash { library.closeTrash() }
            if phase == .background { library.closePrivate(preservePlayback: true) }
            if phase == .active { Task { await library.cleanupExpiredTrash() } }
            updateBrowserActivity()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            browser.handleMemoryWarning()
        }
        .onOpenURL { url in
            selection = .videos
            Task { await library.importVideos([url]) }
        }
        .overlay {
            if let page = sourceRefresh.automaticPage {
                SourceRefreshSurface(webView: page.webView)
                    .allowsHitTesting(false).accessibilityHidden(true).opacity(0)
            }
        }
        .alert("该视频已存在", isPresented: $sourceRefresh.conflict) {
            Button("知道了", role: .cancel) { }
        } message: { Text("原收藏未更改。") }
        .overlay {
            if let mini = library.miniPlayer {
                MiniPlayerOverlay(session: mini, library: library)
            }
        }
        .fullScreenCover(item: $library.expandedMiniPlayer, onDismiss: library.finishOnlinePlaybackDismissal) { session in
            PlaybackView(miniPlayer: session, library: library, onShake: {})
        }
    }
    private func beginSourceRefresh() {
        guard let request = library.sourceRefreshRequest else { sourceRefresh.cancel(); return }
        guard let video = library.online.item(request.videoID, unlocked: library.vault.isUnlocked), scenePhase == .active else {
            library.cancelSourceRefresh(); return
        }
        let generation = library.vault.generation
        if request.resumePlayback { library.stopMiniPlayer() }
        sourceRefresh.start(request, video: video, store: library.online, tabs: browser,
            canAccess: {
                library.sourceRefreshRequest?.id == request.id &&
                    (!video.isPrivate || (library.vault.isUnlocked && library.vault.generation == generation))
            }, onManual: {
                selection = .browser
            }, onFinish: { source, returnToLibrary in
                guard library.sourceRefreshRequest?.id == request.id else { return }
                library.cancelSourceRefresh()
                if returnToLibrary { selection = .videos }
                if let source {
                    selection = .videos
                    library.notice = "已刷新"
                    if request.resumePlayback { library.onlineSession = WebPlaybackSession(id: UUID(), source: source) }
                }
            })
    }

    private func updateBrowserActivity() {
        browser.setActive(selection == .browser && scenePhase == .active)
    }
}

private struct SourceRefreshSurface: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) { }
}
