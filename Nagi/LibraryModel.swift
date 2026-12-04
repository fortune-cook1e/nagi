import Foundation
import Observation
import AVFoundation

struct MiniPlayerSession: Identifiable {
    let id = UUID()
    let playback: PlaybackModel
    let updateOnlineID: UUID?
}

@MainActor
@Observable
final class LibraryModel {
    private let store: VideoFileStore
    let vault = PrivateVault()
    let manga = MangaStore()
    let feedback = NagiFeedback()
    var hubCategory: HubCategory = .all
    var mediaFilter: HubMediaFilter = .all
    var showingManga = UserDefaults.standard.integer(forKey: "library.category") == 2
    var mangaDetailOpen = false
    var stageReadingID: UUID?
    var mangaReadingID: UUID?
    var mangaSourceURL: URL?
    let history = PlaybackHistory()
    let timepoints = VideoTimepointStore()
    let online: OnlineVideoStore
    @ObservationIgnored var recoveringOnlineID: UUID?
    var showingOnline = UserDefaults.standard.integer(forKey: "library.category") == 1
    var onlineSession: WebPlaybackSession?
    var miniPlayer: MiniPlayerSession?
    var expandedMiniPlayer: MiniPlayerSession?
    @ObservationIgnored var activePlaybackSource: PlaybackSource?
    var suspendedOnlineID: UUID?
    var loadingOnlineID: UUID?
    var failedOnlineID: UUID?
    var pendingOnlineFailureID: UUID?
    var sourceRefreshRequest: OnlineSourceRefreshRequest?
    var refreshingOnlineID: UUID?
    @ObservationIgnored var onlineTask: Task<Void, Never>?
    @ObservationIgnored var onlineRequestID: UUID?
    private var activeImports = 0
    private var trashGeneration = 0
    var trashedVideos: [TrashedVideo] = []
    private(set) var trashUnlocked = false
    var showingTrash = false
    var trashBusy = false
    var storageRevision = 0
    var videos: [VideoFile] = []
    var privateVideos: [VideoFile] = []
    var showingPrivate = false
    var currentVideo: VideoFile?
    var suspendedPrivateVideo: VideoFile?
    var isLoading = true
    var errorMessage: String?
    var notice: String? {
        didSet {
            if let notice, CollectionUndo.shared.id == nil { feedback.show(notice) }
        }
    }
    var playbackDismissedID = UUID()
    var selectedTimepoint: (videoID: String, time: Double)?
    var isImporting: Bool { activeImports > 0 }
    var displayedVideos: [VideoFile] { showingPrivate ? (vault.isUnlocked ? privateVideos : []) : videos }

    init(directory: URL = .documentsDirectory, online: OnlineVideoStore = OnlineVideoStore()) {
        store = VideoFileStore(directory: directory)
        self.online = online
    }

    func startMiniPlayer(playback: PlaybackModel, updateOnlineID: UUID? = nil) {
        guard !playback.source.isPrivate else { return }
        if let existing = miniPlayer, existing.playback !== playback {
            existing.playback.stop()
        }
        miniPlayer = MiniPlayerSession(playback: playback, updateOnlineID: updateOnlineID)
    }

    func stopMiniPlayer() {
        miniPlayer?.playback.stop()
        miniPlayer = nil
    }

    func expandMiniPlayer() {
        guard let session = miniPlayer else { return }
        miniPlayer = nil
        expandedMiniPlayer = session
    }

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

    func requestSourceRefresh(_ id: UUID, resumePlayback: Bool = false) {
        guard refreshingOnlineID == nil, online.item(id, unlocked: vault.isUnlocked) != nil else { return }
        cancelOnlinePreparation()
        failedOnlineID = nil
        refreshingOnlineID = id
        sourceRefreshRequest = OnlineSourceRefreshRequest(videoID: id, resumePlayback: resumePlayback)
    }

    func cancelSourceRefresh() { sourceRefreshRequest = nil; refreshingOnlineID = nil }

    func closePrivate(preservePlayback: Bool = false) {
        cancelSourceRefresh()
        cancelOnlinePreparation()
        let source = activePlaybackSource ?? onlineSession?.source ?? currentVideo.map { PlaybackSource(video: $0) }
        if let source, source.isPrivate {
            suspendedOnlineID = preservePlayback ? source.savedVideoID : nil
            suspendedPrivateVideo = preservePlayback ? source.localVideo : nil
            currentVideo = nil; onlineSession = nil; activePlaybackSource = nil
        }
        closeTrash()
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
            let trashed = try await store.delete(video)
            history.transfer(from: video, to: trashed.video)
            storageRevision += 1
            await refresh()
            notice = "已移入回收站"
        } catch { errorMessage = "无法删除视频，请刷新列表后重试。" }
    }

    func openTrash() async {
        guard vault.isUnlocked else { return }
        let generation = trashGeneration
        let authentication = vault.generation
        do {
            await store.setTrashAccess(true, generation: generation)
            let files = try await store.scanTrash()
            guard generation == trashGeneration, authentication == vault.generation, vault.isUnlocked else { return }
            trashedVideos = files
            trashUnlocked = true
            showingTrash = true
        } catch {
            if generation == trashGeneration { closeTrash(); errorMessage = "无法读取回收站，视频文件已保留。" }
        }
    }

    func closeTrash() {
        trashGeneration += 1
        trashUnlocked = false
        showingTrash = false
        trashedVideos = []
        let generation = trashGeneration
        Task { await store.setTrashAccess(false, generation: generation) }
    }

    func restore(_ item: TrashedVideo) async {
        guard trashUnlocked, !trashBusy else { return }
        trashBusy = true
        defer { trashBusy = false }
        do {
            let restored = try await store.restore(item)
            history.transfer(from: item.video, to: restored)
            trashedVideos.removeAll { $0.id == item.id }
            storageRevision += 1
            await refresh()
            showingPrivate = false
            showingOnline = false
            notice = "已恢复到普通列表"
        } catch { errorMessage = "恢复失败，视频仍保留在回收站。请检查设备空间后重试。" }
    }

    func permanentlyDelete(_ item: TrashedVideo) async {
        guard trashUnlocked, !trashBusy else { return }
        trashBusy = true
        defer { trashBusy = false }
        do {
            try await store.permanentlyDelete(item)
            cleanupTimepoints([item.video.timepointKey])
            history.remove(item.video)
            trashedVideos.removeAll { $0.id == item.id }
            storageRevision += 1
            notice = "已永久删除"
        } catch { errorMessage = "永久删除失败，项目仍保留在回收站，请重试。" }
    }

    func emptyTrash() async {
        guard trashUnlocked, !trashBusy else { return }
        trashBusy = true
        defer { trashBusy = false }
        do {
            try manga.purge(Set(manga.trashItems(unlocked: true).map(\.id)), unlocked: trashUnlocked)
            let report = try await store.emptyTrash()
            applyTrashCleanup(report)
            trashedVideos.removeAll { report.removedIDs.contains($0.id) }
            let removed = try online.purge(online.trashItems(unlocked: trashUnlocked).map(\.id), unlocked: trashUnlocked)
            cleanupTimepoints(removed.map(\.timepointKey))
            if report.failedCount > 0 { errorMessage = "部分视频未能删除，失败项目仍保留在回收站，请重试。" }
            else { notice = "回收站已清空" }
        } catch { errorMessage = "清空失败，回收站中的文件已保留。" }
    }

    func cleanupExpiredTrash() async {
        do {
            try manga.cleanup()
            let report = try await store.cleanupExpiredTrash()
            applyTrashCleanup(report)
            trashedVideos.removeAll { report.removedIDs.contains($0.id) }
            let removed = try online.cleanupExpired()
            cleanupTimepoints(removed.map(\.timepointKey))
            if report.failedCount > 0 { errorMessage = "部分到期视频未能清理，将在下次打开 App 时重试。" }
        } catch { errorMessage = "无法清理到期视频，文件已保留，请稍后重试。" }
    }

    private func applyTrashCleanup(_ result: TrashCleanupResult) {
        cleanupTimepoints(result.removedTimepointKeys)
        history.removeTrashRecords(result.removedIDs)
        if !result.removedIDs.isEmpty { storageRevision += 1 }
    }

    func cleanupTimepoints(_ keys: [String]) {
        do { try timepoints.removeSources(keys) }
        catch { errorMessage = "视频已删除，但部分时间点缓存未能清理。" }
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

    func importDownloadedVideo(from url: URL, filename: String) async throws {
        _ = try await store.importDownloadedVideo(from: url, filename: filename)
        storageRevision += 1
        await refresh()
    }
}
