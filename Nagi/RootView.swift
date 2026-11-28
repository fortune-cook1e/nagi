import SwiftUI
import UIKit

struct RootView: View {
    private enum Tab { case videos, browser }
    @Environment(\.scenePhase) private var scenePhase
    @State private var selection = Tab.videos
    @State private var library = LibraryModel()
    @State private var browser = BrowserTabsModel()

    var body: some View {
        TabView(selection: $selection) {
            LibraryView(library: library, isActive: selection == .videos)
                .tabItem { Label("视频", systemImage: "play.rectangle") }
                .tag(Tab.videos)
            BrowserTabsView(tabs: browser, library: library)
                .tabItem { Label("浏览器", systemImage: "globe") }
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
        .onChange(of: selection) { _, _ in updateBrowserActivity() }
        .onChange(of: library.sourceRequestID) { _, id in
            guard let id, let video = library.online.item(id, unlocked: library.vault.isUnlocked) else { return }
            library.sourceRequestID = nil
            selection = .browser
            browser.openOnlineSource(video)
        }
        .onChange(of: scenePhase) { _, phase in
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
            if let mini = library.miniPlayer {
                MiniPlayerOverlay(session: mini, library: library)
            }
        }
        .fullScreenCover(item: $library.expandedMiniPlayer) { session in
            PlaybackView(miniPlayer: session, library: library, onShake: {})
        }
    }
    private func updateBrowserActivity() {
        browser.setActive(selection == .browser && scenePhase == .active)
    }
}
