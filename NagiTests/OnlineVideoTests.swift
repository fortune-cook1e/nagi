import XCTest
import AVFoundation
@testable import Nagi

@MainActor
final class OnlineVideoTests: XCTestCase {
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
}
