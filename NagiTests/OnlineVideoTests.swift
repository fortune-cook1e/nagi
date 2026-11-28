import XCTest
import AVFoundation
@testable import Nagi

@MainActor
final class OnlineVideoTests: XCTestCase {
    func testOnlinePreparationRetriesTransientErrorsWithAFreshAsset() async throws {
        let url = URL(string: "https://example.com/clip.m3u8")!
        for code in [URLError.timedOut, .networkConnectionLost] {
            var attempts: [AVURLAsset] = []
            var delays = 0
            let result = try await OnlinePlaybackPreparation.load(url: url, cookies: [],
                loadMetadata: { asset in
                    attempts.append(asset)
                    if attempts.count == 1 {
                        throw NSError(domain: AVFoundationErrorDomain, code: -11800,
                            userInfo: [NSUnderlyingErrorKey: URLError(code)])
                    }
                    return (true, CMTime(seconds: 120, preferredTimescale: 600), false)
                }, beforeRetry: { delays += 1 })
            XCTAssertEqual(attempts.count, 2)
            XCTAssertFalse(attempts[0] === attempts[1])
            XCTAssertTrue(result.asset === attempts[1])
            XCTAssertEqual(result.asset.url, url)
            XCTAssertEqual(result.duration, 120)
            XCTAssertEqual(delays, 1)
        }
    }

    func testOnlinePreparationStopsAfterOneRetryAndPreservesTheFailure() async {
        var attempts = 0
        do {
            _ = try await OnlinePlaybackPreparation.load(url: URL(string: "https://example.com/clip.m3u8")!, cookies: [],
                loadMetadata: { _ in attempts += 1; throw URLError(.networkConnectionLost) }, beforeRetry: {})
            XCTFail("A repeated network failure must still reach the existing failure UI")
        } catch { XCTAssertEqual((error as? URLError)?.code, .networkConnectionLost) }
        XCTAssertEqual(attempts, 2)
    }

    func testOnlinePreparationDoesNotRetryPermissionFormatOrCancellationFailures() async {
        for code in [URLError.userAuthenticationRequired, .noPermissionsToReadFile, .badServerResponse, .unsupportedURL, .cancelled] {
            var attempts = 0
            do {
                _ = try await OnlinePlaybackPreparation.load(url: URL(string: "https://example.com/clip.m3u8")!, cookies: [],
                    loadMetadata: { _ in attempts += 1; throw URLError(code) },
                    beforeRetry: { XCTFail("This error must not trigger a retry") })
                XCTFail("The original failure must be reported")
            } catch { XCTAssertEqual((error as? URLError)?.code, code) }
            XCTAssertEqual(attempts, 1)
        }
        for metadata in [(false, 120.0, false), (true, 120.0, true), (true, 0.0, false)] {
            var attempts = 0
            do {
                _ = try await OnlinePlaybackPreparation.load(url: URL(string: "https://example.com/clip.m3u8")!, cookies: [],
                    loadMetadata: { _ in
                        attempts += 1
                        return (metadata.0, CMTime(seconds: metadata.1, preferredTimescale: 600), metadata.2)
                    }, beforeRetry: { XCTFail("Invalid/protected media must not trigger a retry") })
                XCTFail("Invalid/protected media must be rejected")
            } catch { XCTAssertEqual(attempts, 1) }
        }
    }

    func testOnlinePreparationRejectsInvalidatedOrCancelledRetry() async {
        var allowed = true
        var attempts = 0
        do {
            _ = try await OnlinePlaybackPreparation.load(url: URL(string: "https://example.com/clip.m3u8")!, cookies: [],
                canContinue: { allowed },
                loadMetadata: { _ in attempts += 1; throw URLError(.timedOut) },
                beforeRetry: { allowed = false })
            XCTFail("An invalidated source/private session must not continue")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(attempts, 1)
        do {
            _ = try await OnlinePlaybackPreparation.load(url: URL(string: "https://example.com/clip.m3u8")!, cookies: [],
                loadMetadata: { _ in throw URLError(.timedOut) },
                beforeRetry: { throw CancellationError() })
            XCTFail("Cancellation during the retry delay must propagate")
        } catch { XCTAssertTrue(error is CancellationError) }
        do {
            allowed = true
            _ = try await OnlinePlaybackPreparation.load(url: URL(string: "https://example.com/clip.m3u8")!, cookies: [],
                canContinue: { allowed }, loadMetadata: { _ in
                    allowed = false
                    return (true, CMTime(seconds: 120, preferredTimescale: 600), false)
                }, beforeRetry: {})
            XCTFail("A late successful result must not escape after invalidation")
        } catch { XCTAssertTrue(error is CancellationError) }
    }

    func testOnlinePreparationRecognizesItsOwnDeadlineAsATimeout() async throws {
        var attempts = 0
        let result = try await OnlinePlaybackPreparation.load(url: URL(string: "https://example.com/clip.m3u8")!, cookies: [],
            timeout: .milliseconds(5), loadMetadata: { _ in
                attempts += 1
                if attempts == 1 {
                    try await Task.sleep(for: .milliseconds(30))
                    throw URLError(.cancelled)
                }
                return (true, CMTime(seconds: 120, preferredTimescale: 600), false)
            }, beforeRetry: {})
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(result.duration, 120)
    }

    func testMissingOnlineCoverRepairsWithoutChangingSavedVideoState() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OnlineVideoStore(root: root)
        let video = try add(store)
        let bytes = Data([1, 2, 3])
        await store.repairCover(id: video.id, canAccess: { true }) { page in
            XCTAssertEqual(page, video.pageURL)
            return bytes
        }
        XCTAssertEqual(try Data(contentsOf: store.coverURL(video.id)), bytes)
        var expected = video
        expected.hasCover = true
        XCTAssertEqual(OnlineVideoStore(root: root).item(video.id, unlocked: false), expected)
        var repeated = false
        await store.repairCover(id: video.id, canAccess: { true }) { _ in repeated = true; return bytes }
        XCTAssertFalse(repeated)
        try FileManager.default.removeItem(at: store.coverURL(video.id))
        await store.repairCover(id: video.id, canAccess: { true }) { _ in bytes }
        XCTAssertEqual(try Data(contentsOf: store.coverURL(video.id)), bytes)
    }

    func testLateCoverRepairCannotWriteAfterDeletionSourceChangeOrPrivateLock() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OnlineVideoStore(root: root)
        let video = try add(store)
        await store.repairCover(id: video.id, canAccess: { true }) { _ in
            try? store.trash(video.id, unlocked: false)
            return Data([1])
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.coverURL(video.id).path))
        try store.restore(video.id, unlocked: true)
        await store.repairCover(id: video.id, canAccess: { true }) { _ in
            try? store.update(video.id, pageURL: video.pageURL, mediaURL: URL(string: "https://example.com/new.mp4")!,
                cookieHost: video.cookieHost, title: video.title, duration: video.duration, unlocked: false)
            return Data([1])
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.coverURL(video.id).path))
        try store.move(video.id, unlocked: false)
        var allowed = true
        await store.repairCover(id: video.id, canAccess: { allowed }) { _ in
            allowed = false
            return Data([1])
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.coverURL(video.id).path))
        XCTAssertFalse(try XCTUnwrap(store.item(video.id, unlocked: true)).hasCover)
    }

    func testOnlineCoverUsesPageImageAndRejectsUnrelatedOrAmbiguousPosters() {
        let page = URL(string: "https://example.com/watch/clip")!
        let html = """
        <meta content='https://example.com/watch/clip' property='og:url'>
        <meta property="og:image" content="/cover.jpg?a=1&amp;b=2">
        <video poster='/ad.jpg'></video>
        """
        XCTAssertEqual(OnlineVideoCover.posterURL(in: html, pageURL: page)?.absoluteString,
                       "https://example.com/cover.jpg?a=1&b=2")
        XCTAssertNil(OnlineVideoCover.posterURL(in: html.replacingOccurrences(of: "watch/clip", with: "watch/other"), pageURL: page))
        XCTAssertNil(OnlineVideoCover.posterURL(in: "<video poster='/a.jpg'></video><video poster='/b.jpg'></video>", pageURL: page))
        XCTAssertEqual(OnlineVideoCover.posterURL(in: "<video poster='/only.jpg'></video>", pageURL: page)?.path, "/only.jpg")
        XCTAssertNil(OnlineVideoCover.posterURL(in: "<meta property='og:image' content='http://example.com/unsafe.jpg'>", pageURL: page))
    }

    func testPrivateResumeTracksTheActiveVideoAfterMixedPlaylistSwitch() {
        let library = LibraryModel(directory: URL.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let local = VideoFile(url: URL(fileURLWithPath: "/tmp/private-qa.mp4"), size: 1, modifiedAt: .now, isPrivate: true)
        let id = UUID()
        let url = URL(string: "https://example.com/qa.mp4")!
        library.currentVideo = local
        library.activePlaybackSource = PlaybackSource(webURL: url, title: "Online QA", asset: AVURLAsset(url: url),
            startPosition: 10, savedVideoID: id, savedTimepointKey: "qa", isPrivate: true)
        library.closePrivate(preservePlayback: true)
        XCTAssertEqual(library.suspendedOnlineID, id)
        XCTAssertNil(library.suspendedPrivateVideo)
        XCTAssertNil(library.currentVideo)
        XCTAssertNil(library.onlineSession)
    }
    private func withStore(_ body: (OnlineVideoStore, URL) throws -> Void) throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(OnlineVideoStore(root: root), root)
    }
    private func add(_ store: OnlineVideoStore, suffix: String = "a") throws -> OnlineVideo {
        try store.add(pageURL: URL(string: "https://example.com/watch")!,
                      mediaURL: URL(string: "https://cdn.example.com/\(suffix).mp4?signature=1")!,
                      cookieHost: "example.com", title: "Clip", duration: 120, position: 12,
                      timepointKey: "original-\(suffix)").video
    }
    func testExactDuplicatesPreservePrivateAndTrashStateAcrossReload() throws {
        try withStore { store, root in
            let video = try add(store)
            try store.move(video.id, unlocked: false)
            XCTAssertTrue(store.items(privateSpace: true, unlocked: false).isEmpty)
            XCTAssertThrowsError(try store.move(video.id, unlocked: false))
            let duplicate = try add(store)
            XCTAssertEqual(duplicate.id, video.id)
            XCTAssertTrue(duplicate.isPrivate)
            let hiddenDuplicate = try store.add(pageURL: video.pageURL, mediaURL: video.mediaURL,
                cookieHost: video.cookieHost, title: "Same", duration: 120, position: 0, timepointKey: "unused",
                qualities: [WebVideoQuality(url: URL(string: "https://cdn.example.com/high.mp4")!, height: 1080)])
            XCTAssertNil(hiddenDuplicate.video.qualities, "Public collection must not mutate a private bookmark's metadata")
            try store.trash(video.id, unlocked: true)
            XCTAssertEqual(try add(store).id, video.id)
            let reopened = OnlineVideoStore(root: root)
            XCTAssertTrue(reopened.items(privateSpace: false, unlocked: false).isEmpty)
            XCTAssertTrue(reopened.trashItems(unlocked: false).isEmpty)
            XCTAssertEqual(reopened.trashItems(unlocked: true).count, 1)
        }
    }
    func testExplicitUpdateKeepsStableTimepointsProgressAndPrivacy() throws {
        try withStore { store, _ in
            let video = try add(store)
            try store.move(video.id, unlocked: false)
            let media = URL(string: "https://cdn.example.com/a.mp4?signature=2")!
            XCTAssertThrowsError(try store.update(video.id, pageURL: video.pageURL, mediaURL: media,
                cookieHost: "example.com", title: "Updated", duration: 5, unlocked: false))
            try store.update(video.id, pageURL: video.pageURL, mediaURL: media,
                cookieHost: "example.com", title: "Updated", duration: 5, unlocked: true)
            let updated = try XCTUnwrap(store.item(video.id, unlocked: true))
            XCTAssertEqual(updated.timepointKey, video.timepointKey)
            XCTAssertEqual(updated.position, 12)
            XCTAssertEqual(updated.resumePosition, 0)
            XCTAssertTrue(updated.isPrivate)
            XCTAssertEqual(updated.mediaURL, media)
        }
    }
    func testTrashRestoresOrdinaryAndExpiryReturnsOnlyExpiredRecordsForCleanup() throws {
        try withStore { store, _ in
            let first = try add(store)
            let second = try add(store, suffix: "b")
            try store.attachCover(Data([1, 2, 3]), id: first.id, unlocked: true)
            try store.move(first.id, unlocked: false)
            let now = Date()
            try store.trash(first.id, unlocked: true, now: now)
            XCTAssertThrowsError(try store.restore(first.id, unlocked: false))
            try store.restore(first.id, unlocked: true)
            XCTAssertFalse(try XCTUnwrap(store.item(first.id, unlocked: false)).isPrivate)
            try store.trash(first.id, unlocked: true, now: now.addingTimeInterval(-7 * 86400))
            try store.trash(second.id, unlocked: false, now: now)
            let image = store.coverURL(first.id)
            XCTAssertEqual(try store.cleanupExpired(now: now).map(\.id), [first.id])
            XCTAssertFalse(FileManager.default.fileExists(atPath: image.path))
            XCTAssertEqual(store.trashItems(unlocked: true).map(\.id), [second.id])
        }
    }
    func testCorruptMetadataCannotBeOverwrittenAndInvalidSourcesAreRejected() throws {
        try withStore { store, root in
            _ = try add(store)
            let invalid = Data("invalid".utf8)
            try invalid.write(to: root.appendingPathComponent("videos.json"))
            XCTAssertThrowsError(try add(OnlineVideoStore(root: root)))
            XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("videos.json")), invalid)
            XCTAssertThrowsError(try store.add(pageURL: URL(string: "https://example.com")!,
                mediaURL: URL(string: "blob:https://example.com/id")!, cookieHost: "example.com",
                title: "Invalid", duration: 100, position: 0, timepointKey: "invalid"))
        }
    }
    func testQualityMetadataSurvivesReloadUnfavoriteAndTrashRestore() throws {
        try withStore { store, root in
            let first = try add(store)
            let high = WebVideoQuality(url: URL(string: "https://cdn.example.com/high.mp4")!, height: 1080)
            let updated = try store.add(pageURL: first.pageURL, mediaURL: first.mediaURL, cookieHost: first.cookieHost,
                title: "Same clip", duration: 120, position: 0, timepointKey: "must-not-replace", qualities: [high])
            XCTAssertFalse(updated.inserted)
            XCTAssertEqual(updated.video.id, first.id)
            XCTAssertEqual(updated.video.timepointKey, first.timepointKey)
            XCTAssertEqual(updated.video.position, 12)
            try store.trash(first.id, unlocked: false)
            let reopened = OnlineVideoStore(root: root)
            XCTAssertNil(reopened.item(first.id, unlocked: false))
            let trashed = try XCTUnwrap(reopened.trashItems(unlocked: true).first)
            XCTAssertEqual(trashed.qualities?.first { $0.url == high.url }, high)
            XCTAssertEqual(trashed.timepointKey, first.timepointKey)
            try reopened.restore(first.id, unlocked: true)
            XCTAssertEqual(reopened.item(first.id, unlocked: false)?.qualities, trashed.qualities)
        }
    }

    func testOldBookmarksWithoutQualityMetadataRemainReadable() throws {
        try withStore { store, root in
            let first = try add(store)
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("videos.json"))) as? [[String: Any]])
            for index in json.indices { json[index].removeValue(forKey: "qualities") }
            try JSONSerialization.data(withJSONObject: json).write(to: root.appendingPathComponent("videos.json"))
            let reloaded = OnlineVideoStore(root: root)
            XCTAssertNil(reloaded.loadError)
            XCTAssertEqual(reloaded.item(first.id, unlocked: false)?.id, first.id)
            XCTAssertNil(reloaded.item(first.id, unlocked: false)?.qualities)
        }
    }

    func testSignedURLsStayDistinctAndAnUpdateCannotOverwriteAnotherRecord() throws {
        try withStore { store, _ in
            let first = try add(store)
            let second = try store.add(pageURL: first.pageURL,
                mediaURL: URL(string: "https://cdn.example.com/a.mp4?signature=2")!,
                cookieHost: first.cookieHost, title: first.title, duration: 120,
                position: 0, timepointKey: "second").video
            XCTAssertNotEqual(first.id, second.id)
            XCTAssertThrowsError(try store.update(first.id, pageURL: first.pageURL,
                mediaURL: second.mediaURL, cookieHost: first.cookieHost, title: "Overwrite",
                duration: 120, unlocked: true))
            XCTAssertEqual(store.item(first.id, unlocked: false)?.mediaURL, first.mediaURL)
            try store.trash(first.id, unlocked: false)
            XCTAssertThrowsError(try store.purge([first.id], unlocked: false))
            XCTAssertEqual(try store.purge([first.id, second.id], unlocked: true).map(\.id), [first.id])
            XCTAssertNotNil(store.item(second.id, unlocked: false))
        }
    }

    @MainActor
    func testMiniPlayerRejectsPrivatePlaybackAndSupportsExpandAndStop() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = LibraryModel(directory: dir)
        let url = URL(string: "https://cdn.example.com/clip.mp4")!

        let privatePlayback = PlaybackModel(
            source: PlaybackSource(webURL: url, title: "Private", asset: AVURLAsset(url: url), startPosition: 0, isPrivate: true),
            history: library.history
        )
        library.startMiniPlayer(playback: privatePlayback)
        XCTAssertNil(library.miniPlayer)

        let ordinaryPlayback = PlaybackModel(
            source: PlaybackSource(webURL: url, title: "Ordinary", asset: AVURLAsset(url: url), startPosition: 0, isPrivate: false),
            history: library.history
        )
        library.startMiniPlayer(playback: ordinaryPlayback)
        XCTAssertTrue(library.miniPlayer?.playback === ordinaryPlayback)

        library.expandMiniPlayer()
        XCTAssertNil(library.miniPlayer)
        XCTAssertTrue(library.expandedMiniPlayer?.playback === ordinaryPlayback)

        library.startMiniPlayer(playback: ordinaryPlayback)
        library.stopMiniPlayer()
        XCTAssertNil(library.miniPlayer)
    }
}
