import Foundation
import Observation

@MainActor
@Observable
final class LibraryModel {
    private let store: VideoFileStore
    let vault = PrivateVault()
    let history = PlaybackHistory()
    private var activeImports = 0
    var videos: [VideoFile] = []
    var privateVideos: [VideoFile] = []
    var showingPrivate = false
    var currentVideo: VideoFile?
    var suspendedPrivateVideo: VideoFile?
    var isLoading = true
    var errorMessage: String?
    var notice: String?
    var isImporting: Bool { activeImports > 0 }
    var displayedVideos: [VideoFile] { showingPrivate ? (vault.isUnlocked ? privateVideos : []) : videos }

    init(directory: URL = .documentsDirectory) { store = VideoFileStore(directory: directory) }

    func playlist(for video: VideoFile) -> [VideoFile] {
        PlaybackPlaylist.videos(for: video, ordinary: videos, privateVideos: privateVideos,
                                privateAccessAllowed: vault.enabled && vault.isUnlocked)
    }

    func storageSummary() async throws -> VideoStorageSummary {
        try await store.storageSummary()
    }

    func refresh() async {
        do {
            videos = try await store.scan()
            if showingPrivate && vault.isUnlocked { await openPrivate() }
        } catch { errorMessage = "无法读取本地视频，请稍后重试。" }
        isLoading = false
    }

    func openPrivate() async {
        guard vault.enabled, vault.isUnlocked else { return }
        let generation = vault.generation
        do {
            await store.setPrivateAccess(true)
            let files = try await store.scan(privateSpace: true)
            guard vault.isUnlocked, generation == vault.generation else {
                await store.setPrivateAccess(false)
                return
            }
            privateVideos = files
            showingPrivate = true
        } catch { errorMessage = "无法读取私密视频，请重试。" }
    }

    func closePrivate(preservePlayback: Bool = false) {
        if let currentVideo, currentVideo.isPrivate {
            if preservePlayback { suspendedPrivateVideo = currentVideo }
            self.currentVideo = nil
        }
        vault.lock()
        showingPrivate = false
        privateVideos = []
        Task { await store.setPrivateAccess(false) }
    }

    func move(_ video: VideoFile) async {
        guard vault.enabled else { return }
        do {
            let moved = try await store.move(video, toPrivate: !video.isPrivate)
            history.transfer(from: video, to: moved)
            await refresh()
            notice = moved.isPrivate ? "已移入私密空间" : "已移回普通列表，可在「文件」中查看"
        } catch VideoFileStore.ImportError.locked {
            errorMessage = "私密空间已锁定，请重新进入后再移动。"
        } catch {
            errorMessage = "移动失败，请刷新列表后重试，并检查设备剩余空间。原视频不会被覆盖。"
        }
    }

    func delete(_ video: VideoFile) async {
        do {
            try await store.delete(video)
            history.remove(video)
            await refresh()
            notice = "已删除视频"
        } catch { errorMessage = "无法删除视频，请刷新列表后重试。" }
    }

    func importVideos(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        activeImports += 1
        notice = nil
        defer { activeImports -= 1 }
        var imported = 0
        var failed = 0
        for url in urls {
            do { _ = try await store.importVideo(from: url); imported += 1 }
            catch { failed += 1 }
        }
        await refresh()
        if imported > 0 { notice = "已导入 \(imported) 个视频" }
        if failed > 0 { errorMessage = "\(failed) 个文件未能导入。请选择本地 MP4 文件，并检查设备空间。原文件不会被删除。" }
    }
}
