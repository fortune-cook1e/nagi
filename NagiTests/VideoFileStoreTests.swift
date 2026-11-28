import XCTest
import CoreGraphics
import AVFoundation
#if canImport(JavaScriptCore)
import JavaScriptCore
#endif
#if canImport(UIKit)
import UIKit
import SwiftUI
import WebKit
#endif
@testable import Nagi

@MainActor
final class VideoFileStoreTests: XCTestCase {
    func testScanOnlyIncludesTopLevelRegularMP4Files() async throws {
        try await withStore { directory, _, store in
            try Data("first".utf8).write(to: directory.appendingPathComponent("first.mp4"))
            try Data("second".utf8).write(to: directory.appendingPathComponent("second.MP4"))
            try Data().write(to: directory.appendingPathComponent("notes.txt"))
            try Data().write(to: directory.appendingPathComponent(".incomplete.mp4"))
            let nested = directory.appendingPathComponent("folder.mp4", isDirectory: true)
            try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
            try Data().write(to: nested.appendingPathComponent("nested.mp4"))

            let videos = try await store.scan()

            XCTAssertEqual(Set(videos.map(\.url.lastPathComponent)), ["first.mp4", "second.MP4"])
            XCTAssertEqual(videos.first(where: { $0.title == "first" })?.size, 5)
        }
    }

    func testImportPreservesOriginalsAndNumbersDuplicateNames() async throws {
        try await withStore { directory, incoming, store in
            let original = directory.appendingPathComponent("trip.mp4")
            let source = incoming.appendingPathComponent("trip.mp4")
            try Data("original".utf8).write(to: original)
            try Data("imported".utf8).write(to: source)

            let first = try await store.importVideo(from: source)
            let second = try await store.importVideo(from: source)
            let existing = try await store.importVideo(from: original)

            XCTAssertEqual(first.url.lastPathComponent, "trip (1).mp4")
            XCTAssertEqual(second.url.lastPathComponent, "trip (2).mp4")
            XCTAssertEqual(existing.url.standardizedFileURL, original.standardizedFileURL)
            XCTAssertEqual(try Data(contentsOf: original), Data("original".utf8))
            XCTAssertEqual(try Data(contentsOf: source), Data("imported".utf8))
            XCTAssertEqual(try Data(contentsOf: first.url), Data("imported".utf8))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 3)
        }
    }

    func testImportRejectsUnsupportedSourcesWithoutAddingFiles() async throws {
        try await withStore { directory, incoming, store in
            let text = incoming.appendingPathComponent("notes.txt")
            try Data("notes".utf8).write(to: text)
            let folder = incoming.appendingPathComponent("folder.mp4", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

            for source in [text, folder, URL(string: "https://example.com/video.mp4")!] {
                do {
                    _ = try await store.importVideo(from: source)
                    XCTFail("Unsupported source was accepted: \(source.lastPathComponent)")
                } catch let error as VideoFileStore.ImportError {
                    XCTAssertEqual(error, .unsupportedFile)
                }
            }

            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        }
    }

    func testPrivateMoveHidesFilesAndRequiresUnlockToReadOrRestore() async throws {
        try await withStore { directory, _, store in
            let source = directory.appendingPathComponent("secret.mp4")
            try Data("private-video".utf8).write(to: source)
            let scanned = try await store.scan()
            let original = try XCTUnwrap(scanned.first)
            let moved = try await store.move(original, toPrivate: true)
            XCTAssertTrue(moved.isPrivate)
            XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
            XCTAssertEqual(try Data(contentsOf: moved.url), Data("private-video".utf8))
            let normal = try await store.scan()
            XCTAssertTrue(normal.isEmpty)
            do { _ = try await store.scan(privateSpace: true); XCTFail("Locked private metadata was exposed") } catch {}
            do { _ = try await store.move(moved, toPrivate: false); XCTFail("Locked private file was restored") } catch {}
            await store.setPrivateAccess(true)
            let privateVideos = try await store.scan(privateSpace: true)
            XCTAssertEqual(privateVideos.count, 1)
            let restored = try await store.move(moved, toPrivate: false)
            XCTAssertFalse(restored.isPrivate)
            XCTAssertEqual(try Data(contentsOf: restored.url), Data("private-video".utf8))
        }
    }

    func testPrivateRestorePreservesAnExistingPublicVideoAndDeleteIsScoped() async throws {
        try await withStore { directory, _, store in
            let source = directory.appendingPathComponent("same.mp4")
            try Data("secret".utf8).write(to: source)
            let scanned = try await store.scan()
            let original = try XCTUnwrap(scanned.first)
            let moved = try await store.move(original, toPrivate: true)
            try Data("public".utf8).write(to: source)
            await store.setPrivateAccess(true)
            let restored = try await store.move(moved, toPrivate: false)
            XCTAssertEqual(restored.url.lastPathComponent, "same (1).mp4")
            try await store.delete(restored)
            XCTAssertFalse(FileManager.default.fileExists(atPath: restored.url.path))
            XCTAssertEqual(try Data(contentsOf: source), Data("public".utf8))
            let external = directory.deletingLastPathComponent().appendingPathComponent("outside.mp4")
            try Data("outside".utf8).write(to: external)
            let unowned = VideoFile(url: external, size: 7, modifiedAt: .now)
            do { try await store.delete(unowned); XCTFail("An external file was deleted") } catch {}
            XCTAssertEqual(try Data(contentsOf: external), Data("outside".utf8))
        }
    }

    func testRestoreScannedPrivateVideoDoesNotDependOnURLDirectoryHint() async throws {
        try await withStore { directory, _, _ in
            let privatePath = directory.deletingLastPathComponent().appendingPathComponent("Private Videos").path
            try FileManager.default.createDirectory(atPath: privatePath, withIntermediateDirectories: true)
            // Both URL forms refer to the same directory. System APIs can supply either form.
            let privateDirectory = URL(fileURLWithPath: privatePath, isDirectory: false)
            let store = VideoFileStore(directory: directory, privateDirectory: privateDirectory)
            let source = directory.appendingPathComponent("restore.mp4")
            try Data("keep-video".utf8).write(to: source)
            let originals = try await store.scan()
            _ = try await store.move(XCTUnwrap(originals.first), toPrivate: true)
            await store.setPrivateAccess(true)
            let privateFiles = try await store.scan(privateSpace: true)
            let scanned = try XCTUnwrap(privateFiles.first)
            let restored = try await store.move(scanned, toPrivate: false)
            XCTAssertFalse(restored.isPrivate)
            XCTAssertEqual(try Data(contentsOf: restored.url), Data("keep-video".utf8))
            XCTAssertFalse(FileManager.default.fileExists(atPath: scanned.url.path))
        }
    }

    func testDeleteScannedPrivateVideoDoesNotDependOnURLDirectoryHint() async throws {
        try await withStore { directory, _, _ in
            let privatePath = directory.deletingLastPathComponent().appendingPathComponent("Private Videos").path
            try FileManager.default.createDirectory(atPath: privatePath, withIntermediateDirectories: true)
            let privateDirectory = URL(fileURLWithPath: privatePath, isDirectory: false)
            let store = VideoFileStore(directory: directory, privateDirectory: privateDirectory)
            let source = directory.appendingPathComponent("delete.mp4")
            try Data("private-video".utf8).write(to: source)
            let originals = try await store.scan()
            _ = try await store.move(XCTUnwrap(originals.first), toPrivate: true)
            await store.setPrivateAccess(true)
            let privateFiles = try await store.scan(privateSpace: true)
            let scanned = try XCTUnwrap(privateFiles.first)
            try await store.delete(scanned)
            let remaining = try await store.scan(privateSpace: true)
            XCTAssertTrue(remaining.isEmpty)
            XCTAssertFalse(FileManager.default.fileExists(atPath: scanned.url.path))
        }
    }

    func testTrashMovesBytesAndRestoresPrivateVideoToPublicWithoutOverwriting() async throws {
        try await withStore { directory, _, store in
            let source = directory.appendingPathComponent("same.mp4")
            let bytes = Data("private-video".utf8)
            try bytes.write(to: source)
            let files = try await store.scan()
            let moved = try await store.move(XCTUnwrap(files.first), toPrivate: true)
            await store.setPrivateAccess(true)
            let deletedAt = Date(timeIntervalSince1970: 1000)
            let trashed = try await store.delete(moved, now: deletedAt)
            XCTAssertFalse(FileManager.default.fileExists(atPath: moved.url.path))
            XCTAssertEqual(try Data(contentsOf: trashed.video.url), bytes)
            XCTAssertEqual(trashed.deletedAt, deletedAt)
            XCTAssertEqual(trashed.originalName, "same.mp4")
            await store.setTrashAccess(true)
            let listed = try await store.scanTrash()
            XCTAssertEqual(listed, [trashed])
            try Data("existing".utf8).write(to: source)
            let restored = try await store.restore(trashed)
            XCTAssertFalse(restored.isPrivate)
            XCTAssertEqual(restored.url.lastPathComponent, "same (1).mp4")
            XCTAssertEqual(try Data(contentsOf: restored.url), bytes)
            XCTAssertEqual(try Data(contentsOf: source), Data("existing".utf8))
            XCTAssertFalse(FileManager.default.fileExists(atPath: trashed.video.url.path))
            let remaining = try await store.scanTrash()
            XCTAssertTrue(remaining.isEmpty)
        }
    }

    func testAllTrashAccessRequiresUnlockButAggregateStorageDoesNot() async throws {
        try await withStore { directory, _, store in
            let source = directory.appendingPathComponent("public.mp4")
            try Data("video".utf8).write(to: source)
            let files = try await store.scan()
            let trashed = try await store.delete(XCTUnwrap(files.first))
            do { _ = try await store.scanTrash(); XCTFail("Locked trash metadata exposed") } catch {}
            do { _ = try await store.restore(trashed); XCTFail("Locked trash restored") } catch {}
            do { try await store.permanentlyDelete(trashed); XCTFail("Locked trash deleted") } catch {}
            do { _ = try await store.emptyTrash(); XCTFail("Locked trash emptied") } catch {}
            let summary = try await store.storageSummary()
            XCTAssertEqual(summary.count, 0)
            XCTAssertEqual(summary.trashCount, 1)
            XCTAssertEqual(summary.trashBytes, 5)
            XCTAssertEqual(try Data(contentsOf: trashed.video.url), Data("video".utf8))
            await store.setTrashAccess(true, generation: 20)
            await store.setTrashAccess(false, generation: 19)
            let stillOpen = try await store.scanTrash()
            XCTAssertEqual(stillOpen.count, 1)
            await store.setTrashAccess(false, generation: 21)
            await store.setTrashAccess(true, generation: 20)
            do { _ = try await store.scanTrash(); XCTFail("Stale authentication reopened trash") } catch {}
        }
    }

    func testTrashExpiresAtSevenDaysFromDeletionWithoutUnlocking() async throws {
        try await withStore { directory, _, store in
            let source = directory.appendingPathComponent("old.mp4")
            try Data("old".utf8).write(to: source)
            try FileManager.default.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: source.path)
            let now = Date(timeIntervalSince1970: 1_000_000)
            let files = try await store.scan()
            let old = try await store.delete(XCTUnwrap(files.first), now: now)
            try Data("new".utf8).write(to: source)
            let next = try await store.scan()
            let recent = try await store.delete(XCTUnwrap(next.first), now: now.addingTimeInterval(60))
            let before = try await store.cleanupExpiredTrash(now: now.addingTimeInterval(7 * 86400 - 1))
            XCTAssertTrue(before.removedIDs.isEmpty)
            let atDeadline = try await store.cleanupExpiredTrash(now: now.addingTimeInterval(7 * 86400))
            XCTAssertEqual(atDeadline.removedIDs, [old.id])
            XCTAssertEqual(atDeadline.failedCount, 0)
            XCTAssertFalse(FileManager.default.fileExists(atPath: old.video.url.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: recent.video.url.path))
            do { _ = try await store.scanTrash(); XCTFail("Cleanup must not unlock trash") } catch {}
        }
    }

    func testTrashEmptyKeepsFailedFilesAndDetectsNoOpDeletion() async throws {
        try await withStore { directory, _, _ in
            let parent = directory.deletingLastPathComponent()
            let store = VideoFileStore(directory: directory, privateDirectory: parent.appendingPathComponent("Private"),
                removeTrashFile: { url in
                    if try Data(contentsOf: url) == Data("blocked".utf8) { throw CocoaError(.fileWriteNoPermission) }
                    try FileManager.default.removeItem(at: url)
                })
            for (name, content) in [("a.mp4", "good"), ("b.mp4", "blocked")] {
                try Data(content.utf8).write(to: directory.appendingPathComponent(name))
            }
            let files = try await store.scan()
            for video in files { try await store.delete(video) }
            await store.setTrashAccess(true)
            let report = try await store.emptyTrash()
            XCTAssertEqual(report.removedIDs.count, 1)
            XCTAssertEqual(report.failedCount, 1)
            let retained = try await store.scanTrash()
            XCTAssertEqual(retained.count, 1)
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(retained.first).video.url), Data("blocked".utf8))
            let noop = VideoFileStore(directory: directory, privateDirectory: parent.appendingPathComponent("Private"),
                                      removeTrashFile: { _ in })
            await noop.setTrashAccess(true)
            let stillThere = try await noop.emptyTrash()
            XCTAssertTrue(stillThere.removedIDs.isEmpty)
            XCTAssertEqual(stillThere.failedCount, 1)
        }
    }

    func testSuccessfulTrashClearRemovesFilesAndTheirHistoryFromDisk() async throws {
        try await withStore { directory, _, store in
            let suite = "trash-clear-" + UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let history = PlaybackHistory(defaults: defaults)
            for name in ["a.mp4", "b.mp4"] { try Data("video".utf8).write(to: directory.appendingPathComponent(name)) }
            let files = try await store.scan()
            var removed: [TrashedVideo] = []
            for file in files {
                history.save(file, position: 20, duration: 100)
                let item = try await store.delete(file)
                history.transfer(from: file, to: item.video)
                removed.append(item)
            }
            await store.setTrashAccess(true)
            let report = try await store.emptyTrash()
            history.removeTrashRecords(report.removedIDs)
            XCTAssertEqual(report.removedIDs.count, 2)
            XCTAssertEqual(report.failedCount, 0)
            for item in removed {
                XCTAssertFalse(FileManager.default.fileExists(atPath: item.video.url.path))
                XCTAssertFalse(FileManager.default.fileExists(atPath: item.video.url.deletingLastPathComponent().path))
                XCTAssertNil(PlaybackHistory(defaults: defaults).fraction(for: item.video))
            }
            let summary = try await store.storageSummary()
            XCTAssertEqual(summary.trashBytes, 0)
            XCTAssertEqual(summary.trashCount, 0)
        }
    }

    func testTrashFailurePreservesSourceAndRejectsUnsafeRestoreMetadata() async throws {
        try await withStore { directory, _, store in
            let source = directory.appendingPathComponent("keep.mp4")
            try Data("keep".utf8).write(to: source)
            let blocker = directory.deletingLastPathComponent().appendingPathComponent("blocker")
            try Data("not-directory".utf8).write(to: blocker)
            let failedStore = VideoFileStore(directory: directory, privateDirectory: directory.appendingPathComponent("Private"),
                                             trashDirectory: blocker)
            let files = try await store.scan()
            do { try await failedStore.delete(XCTUnwrap(files.first)); XCTFail("Invalid trash destination accepted") } catch {}
            XCTAssertEqual(try Data(contentsOf: source), Data("keep".utf8))
            let trashed = try await store.delete(XCTUnwrap(files.first))
            let record = trashed.video.url.deletingLastPathComponent().appendingPathComponent("record.json")
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: record)) as? [String: Any])
            json["originalName"] = "../outside.mp4"
            try JSONSerialization.data(withJSONObject: json).write(to: record)
            await store.setTrashAccess(true)
            do { _ = try await store.restore(trashed); XCTFail("Traversal metadata accepted") } catch {}
            XCTAssertEqual(try Data(contentsOf: trashed.video.url), Data("keep".utf8))
        }
    }

    func testTrashHistorySurvivesReloadAndRestoreToOrdinaryList() async throws {
        try await withStore { directory, _, store in
            let suite = "trash-history-" + UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let history = PlaybackHistory(defaults: defaults)
            try Data("video".utf8).write(to: directory.appendingPathComponent("a.mp4"))
            let files = try await store.scan()
            let video = try XCTUnwrap(files.first)
            history.save(video, position: 25, duration: 100)
            let item = try await store.delete(video)
            history.transfer(from: video, to: item.video)
            let reloaded = PlaybackHistory(defaults: defaults)
            XCTAssertEqual(reloaded.position(for: item.video), 25)
            await store.setTrashAccess(true)
            let restored = try await store.restore(item)
            reloaded.transfer(from: item.video, to: restored)
            XCTAssertEqual(PlaybackHistory(defaults: defaults).position(for: restored), 25)
        }
    }

    func testSystemTrashIsCountedSeparatelyAndNeverEmptiedByNagi() async throws {
        try await withStore { directory, _, store in
            let systemTrash = directory.appendingPathComponent(".Trash", isDirectory: true)
            try FileManager.default.createDirectory(at: systemTrash, withIntermediateDirectories: true)
            let old = systemTrash.appendingPathComponent("old.mp4")
            try Data("system-trash".utf8).write(to: old)
            let summary = try await store.storageSummary()
            XCTAssertEqual(summary.systemTrashBytes, 12)
            XCTAssertEqual(summary.trashCount, 0)
            await store.setTrashAccess(true)
            _ = try await store.emptyTrash()
            _ = try await store.cleanupExpiredTrash(now: .distantFuture)
            XCTAssertEqual(try Data(contentsOf: old), Data("system-trash".utf8))
        }
    }

    func testPINPersistsVerificationAndRateLimitsWrongAttempts() throws {
        let now = Date(timeIntervalSince1970: 1000)
        var credential = try PINCredential(pin: "1234")
        for _ in 0..<5 { XCTAssertFalse(try credential.verify("0000", at: now)) }
        let encoded = try JSONEncoder().encode(credential)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("1234"))
        credential = try JSONDecoder().decode(PINCredential.self, from: encoded)
        XCTAssertThrowsError(try credential.verify("1234", at: now.addingTimeInterval(1)))
        XCTAssertTrue(try credential.verify("1234", at: now.addingTimeInterval(31)))
        XCTAssertThrowsError(try PINCredential(pin: "12ab"))
    }

    func testPlaybackProgressSurvivesReloadAndMovesAndCompletedVideosRestart() throws {
        let suite = "nagi-tests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let video = VideoFile(url: URL(fileURLWithPath: "/documents/a.mp4"), size: 10, modifiedAt: .now)
        var moved = VideoFile(url: URL(fileURLWithPath: "/private/a.mp4"), size: 10, modifiedAt: .now)
        moved.isPrivate = true
        let history = PlaybackHistory(defaults: defaults)
        history.save(video, position: 42, duration: 100)
        XCTAssertEqual(PlaybackHistory(defaults: defaults).position(for: video), 42)
        history.transfer(from: video, to: moved)
        XCTAssertEqual(history.position(for: moved), 42)
        XCTAssertEqual(history.position(for: video), 0)
        history.save(moved, position: 100, duration: 100)
        XCTAssertEqual(history.position(for: moved), 0)
    }

    func testMalformedPINRecordCannotAcceptAPassword() throws {
        let credential = try PINCredential(pin: "1234")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(credential)) as? [String: Any])
        json["digest"] = ""
        let corrupted = try JSONSerialization.data(withJSONObject: json)
        XCTAssertThrowsError(try JSONDecoder().decode(PINCredential.self, from: corrupted))
    }

    func testTemporarySpeedRestoresSelectionAndBackgroundCannotStartPlayback() throws {
        let suite = "nagi-playback-tests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let video = VideoFile(url: URL(fileURLWithPath: "/unused-test-video.mp4"), size: 0, modifiedAt: .now)
        let history = PlaybackHistory(defaults: defaults)
        let playback = PlaybackModel(video: video, history: history)
        playback.isReady = true
        playback.duration = 100
        playback.position = 20
        playback.setSpeed(1.5)
        playback.beginFastPlayback()
        XCTAssertTrue(playback.temporarilyFast)
        XCTAssertEqual(playback.speed, 1.5)
        playback.endFastPlayback()
        XCTAssertFalse(playback.temporarilyFast)
        XCTAssertEqual(playback.player.rate, 0)
        playback.isAppActive = false
        playback.togglePlayback()
        playback.beginFastPlayback()
        XCTAssertFalse(playback.temporarilyFast)
        XCTAssertEqual(playback.player.rate, 0)
        XCTAssertEqual(PlaybackModel(video: video, history: history).speed, 1)
    }

    func testHoldCannotStartWhileSeekingOrAfterPlaybackFailure() throws {
        let suite = "nagi-hold-tests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let video = VideoFile(url: URL(fileURLWithPath: "/unused-test-video.mp4"), size: 0, modifiedAt: .now)
        let playback = PlaybackModel(video: video, history: PlaybackHistory(defaults: defaults))
        playback.isReady = true
        playback.isScrubbing = true
        playback.beginFastPlayback()
        XCTAssertFalse(playback.temporarilyFast)
        XCTAssertFalse(playback.isPlaying)
        playback.pause()
        playback.isScrubbing = false
        playback.errorMessage = "无法播放"
        playback.beginFastPlayback()
        XCTAssertFalse(playback.temporarilyFast)
        XCTAssertFalse(playback.isPlaying)
    }

    func testReleasingHoldRestoresPlayingSpeedAndCannotResumeAfterBackgrounding() throws {
        let suite = "nagi-hold-tests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let video = VideoFile(url: URL(fileURLWithPath: "/unused-test-video.mp4"), size: 0, modifiedAt: .now)
        let playback = PlaybackModel(video: video, history: PlaybackHistory(defaults: defaults))
        playback.isReady = true
        playback.setSpeed(1.5)
        playback.play()
        playback.beginFastPlayback()
        XCTAssertTrue(playback.temporarilyFast)
        XCTAssertEqual(playback.player.rate, 2)
        playback.endFastPlayback()
        XCTAssertFalse(playback.temporarilyFast)
        XCTAssertEqual(playback.player.rate, 1.5)
        playback.beginFastPlayback()
        playback.isAppActive = false
        playback.pause()
        playback.endFastPlayback()
        XCTAssertFalse(playback.temporarilyFast)
        XCTAssertEqual(playback.player.rate, 0)
        XCTAssertFalse(playback.isPlaying)
    }

    func testPlaybackPlaylistKeepsOrdinaryAndPrivateVideosSeparate() {
        let ordinary = VideoFile(url: URL(fileURLWithPath: "/public/a.mp4"), size: 1, modifiedAt: .now)
        var secret = VideoFile(url: URL(fileURLWithPath: "/private/b.mp4"), size: 1, modifiedAt: .now)
        secret.isPrivate = true
        XCTAssertEqual(PlaybackPlaylist.videos(for: ordinary, ordinary: [ordinary], privateVideos: [secret], privateAccessAllowed: true), [ordinary])
        XCTAssertEqual(PlaybackPlaylist.videos(for: secret, ordinary: [ordinary], privateVideos: [secret], privateAccessAllowed: true), [secret])
    }

    func testPlaybackPlaylistNeverExposesLockedPrivateVideos() {
        var secret = VideoFile(url: URL(fileURLWithPath: "/private/b.mp4"), size: 1, modifiedAt: .now)
        secret.isPrivate = true
        XCTAssertTrue(PlaybackPlaylist.videos(for: secret, ordinary: [], privateVideos: [secret], privateAccessAllowed: false).isEmpty)
    }

    func testStorageSummaryIncludesPrivateVideosWithoutUnlockingTheirContents() async throws {
        try await withStore { directory, _, store in
            try Data([1, 2, 3]).write(to: directory.appendingPathComponent("public.mp4"))
            try Data([4, 5, 6, 7, 8]).write(to: directory.appendingPathComponent("private.MP4"))
            try Data(repeating: 0, count: 100).write(to: directory.appendingPathComponent("notes.txt"))
            let files = try await store.scan()
            let secret = try XCTUnwrap(files.first { $0.title == "private" })
            let publicVideo = try XCTUnwrap(files.first { $0.title == "public" })
            _ = try await store.move(secret, toPrivate: true)

            let summary = try await store.storageSummary()
            XCTAssertEqual(summary, VideoStorageSummary(count: 2, totalBytes: 8))
            do {
                _ = try await store.scan(privateSpace: true)
                XCTFail("Reading aggregate statistics unlocked private video metadata")
            } catch let error as VideoFileStore.ImportError {
                XCTAssertEqual(error, .locked)
            }

            try await store.delete(publicVideo)
            let afterDelete = try await store.storageSummary()
            XCTAssertEqual(afterDelete, VideoStorageSummary(count: 1, totalBytes: 5, trashCount: 1, trashBytes: 3))
        }
    }

    func testStorageSummaryOfEmptyLibraryDoesNotCreatePrivateDirectory() async throws {
        try await withStore { _, _, store in
            let privateDirectory = await store.privateDirectory
            XCTAssertFalse(FileManager.default.fileExists(atPath: privateDirectory.path))
            let summary = try await store.storageSummary()
            XCTAssertEqual(summary, VideoStorageSummary(count: 0, totalBytes: 0))
            XCTAssertFalse(FileManager.default.fileExists(atPath: privateDirectory.path))
        }
    }

    func testReturningToLibraryWaitsForPortraitLayout() {
        var dismissal = PlaybackDismissal()
        XCTAssertFalse(dismissal.requestClose(isPortrait: false))
        XCTAssertTrue(dismissal.awaitingPortrait)
        XCTAssertFalse(dismissal.didResize(isPortrait: false))
        XCTAssertTrue(dismissal.didResize(isPortrait: true))
        XCTAssertFalse(dismissal.awaitingPortrait)
        XCTAssertFalse(dismissal.didResize(isPortrait: true))
    }

    func testReturningFromPortraitDoesNotWaitForAnotherRotation() {
        var dismissal = PlaybackDismissal()
        XCTAssertTrue(dismissal.requestClose(isPortrait: true))
        XCTAssertFalse(dismissal.awaitingPortrait)
    }

    func testRepeatedTenSecondJumpsAccumulateWhileSeekingAndKeepPlaying() async throws {
        let suite = "nagi-skip-tests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let video = VideoFile(url: URL(fileURLWithPath: "/test.mp4"), size: 0, modifiedAt: .now)
        let player = ControlledSeekPlayer()
        let playback = PlaybackModel(source: PlaybackSource(video: video), history: PlaybackHistory(defaults: defaults), player: player)
        playback.isReady = true
        playback.duration = 100
        playback.position = 10
        playback.setSpeed(1.5)
        playback.play()
        XCTAssertEqual(playback.skip(by: 10), 10)
        XCTAssertEqual(player.requestedTime?.seconds, 20)
        player.rate = 0
        playback.isPlaying = false
        XCTAssertEqual(playback.skip(by: 10), 10)
        XCTAssertEqual(player.requestedTime?.seconds, 30)
        player.completeSeek(true)
        try await waitForPreview { !playback.isScrubbing }
        XCTAssertTrue(playback.isPlaying)
        XCTAssertEqual(player.rate, 1.5)
    }

    func testSkipClampsAtBothEndsAndKeepsPausedVideoPaused() async throws {
        let suite = "nagi-skip-tests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let video = VideoFile(url: URL(fileURLWithPath: "/test.mp4"), size: 0, modifiedAt: .now)
        let player = ControlledSeekPlayer()
        let playback = PlaybackModel(source: PlaybackSource(video: video), history: PlaybackHistory(defaults: defaults), player: player)
        playback.isReady = true
        playback.duration = 100
        playback.position = 5
        XCTAssertEqual(playback.skip(by: -10), -5)
        XCTAssertEqual(player.requestedTime?.seconds, 0)
        player.completeSeek(true)
        try await waitForPreview { !playback.isScrubbing }
        XCTAssertFalse(playback.isPlaying)
        XCTAssertEqual(player.rate, 0)
        playback.position = 95
        XCTAssertEqual(playback.skip(by: 10), 5)
        XCTAssertEqual(player.requestedTime?.seconds, 100)
        player.completeSeek(true)
        try await waitForPreview { !playback.isScrubbing }
        XCTAssertFalse(playback.isPlaying)
        XCTAssertEqual(player.rate, 0)
    }

    func testPausingBetweenSkipTapsCancelsThePendingResumeIntent() async throws {
        let suite = "nagi-skip-tests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let video = VideoFile(url: URL(fileURLWithPath: "/test.mp4"), size: 0, modifiedAt: .now)
        let player = ControlledSeekPlayer()
        let playback = PlaybackModel(source: PlaybackSource(video: video), history: PlaybackHistory(defaults: defaults), player: player)
        playback.isReady = true
        playback.duration = 100
        playback.position = 10
        playback.play()
        _ = playback.skip(by: 10)
        playback.pause()
        _ = playback.skip(by: 10)
        player.completeSeek(true)
        try await waitForPreview { !playback.isScrubbing }
        XCTAssertEqual(playback.position, 30)
        XCTAssertFalse(playback.isPlaying)
        XCTAssertEqual(player.rate, 0)
    }

    func testSkipFeedbackAccumulatesSameDirectionAndResetsOnDirectionOrTimeChange() {
        var feedback = PlaybackSkipFeedback()
        let start = ContinuousClock.now
        feedback.record(10, at: start)
        feedback.record(10, at: start + .milliseconds(300))
        XCTAssertEqual(feedback.text, "+20s")
        feedback.record(-10, at: start + .milliseconds(500))
        XCTAssertEqual(feedback.text, "-10s")
        feedback.record(-5, at: start + .seconds(2))
        XCTAssertEqual(feedback.text, "-5s")
        feedback.clear()
        XCTAssertFalse(feedback.isVisible)
    }

    func testProgressAdjustmentKeepsHiddenControlsHidden() {
        var controls = PlaybackControlsState()
        controls.hide()
        controls.beginProgressAdjustment()
        XCTAssertFalse(controls.isVisible)
        controls.finishProgressAdjustment()
        XCTAssertFalse(controls.isVisible)
        XCTAssertFalse(controls.attemptAutoHide(revision: controls.revision, isPlaying: true, isScrubbing: false, hasMenu: false))
    }

    func testProgressAdjustmentKeepsVisibleControlsAndRestartsIdleCountdown() {
        var controls = PlaybackControlsState()
        let oldTimer = controls.revision
        controls.beginProgressAdjustment()
        XCTAssertTrue(controls.isVisible)
        XCTAssertFalse(controls.attemptAutoHide(revision: controls.revision, isPlaying: true, isScrubbing: false, hasMenu: false))
        controls.finishProgressAdjustment()
        XCTAssertTrue(controls.isVisible)
        XCTAssertFalse(controls.attemptAutoHide(revision: oldTimer, isPlaying: true, isScrubbing: false, hasMenu: false))
        XCTAssertFalse(controls.attemptAutoHide(revision: controls.revision, isPlaying: true, isScrubbing: true, hasMenu: false))
        controls.restartAutoHide()
        XCTAssertTrue(controls.attemptAutoHide(revision: controls.revision, isPlaying: true, isScrubbing: false, hasMenu: false))
        XCTAssertFalse(controls.isVisible)
    }

    func testProgressTapSeeksToExplicitSelectionInsteadOfOldPlaybackPosition() async throws {
        let suite = "nagi-seek-tests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let video = VideoFile(url: URL(fileURLWithPath: "/test.mp4"), size: 0, modifiedAt: .now)
        let player = ControlledSeekPlayer()
        let playback = PlaybackModel(source: PlaybackSource(video: video), history: PlaybackHistory(defaults: defaults), player: player)
        playback.isReady = true
        playback.duration = 100
        playback.position = 10
        playback.finishScrubbing(at: 75)
        XCTAssertEqual(player.requestedTime?.seconds, 75)
        XCTAssertEqual(playback.position, 75)
        player.completeSeek(true)
        try await waitForPreview { !playback.isScrubbing }
        XCTAssertTrue(playback.isPlaying)
    }

    func testScrubCompletionResumesAtTheSelectedSpeed() async throws {
        let suite = "nagi-seek-tests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let video = VideoFile(url: URL(fileURLWithPath: "/test.mp4"), size: 0, modifiedAt: .now)
        let player = ControlledSeekPlayer()
        let playback = PlaybackModel(source: PlaybackSource(video: video), history: PlaybackHistory(defaults: defaults), player: player)
        playback.isReady = true
        playback.duration = 100
        playback.position = 35
        playback.setSpeed(1.5)
        playback.finishScrubbing()
        XCTAssertEqual(player.rate, 0)
        player.completeSeek(true)
        try await waitForPreview { !playback.isScrubbing }
        XCTAssertTrue(playback.isPlaying)
        XCTAssertEqual(player.rate, 1.5)
    }

    func testPendingScrubCannotResumeAfterPauseOrBackgrounding() async throws {
        let suite = "nagi-seek-tests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for pause in [true, false] {
            let video = VideoFile(url: URL(fileURLWithPath: "/test.mp4"), size: 0, modifiedAt: .now)
            let player = ControlledSeekPlayer()
            let playback = PlaybackModel(source: PlaybackSource(video: video), history: PlaybackHistory(defaults: defaults), player: player)
            playback.isReady = true
            playback.duration = 100
            playback.position = 35
            playback.finishScrubbing()
            if pause { playback.pause() } else { playback.isAppActive = false }
            player.completeSeek(true)
            try await waitForPreview { !playback.isScrubbing }
            XCTAssertFalse(playback.isPlaying)
            XCTAssertEqual(player.rate, 0)
        }
    }

    func testStartingAnotherScrubRejectsThePreviousSeekCompletion() async throws {
        let suite = "nagi-seek-tests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let video = VideoFile(url: URL(fileURLWithPath: "/test.mp4"), size: 0, modifiedAt: .now)
        let player = ControlledSeekPlayer()
        let playback = PlaybackModel(source: PlaybackSource(video: video), history: PlaybackHistory(defaults: defaults), player: player)
        playback.isReady = true
        playback.duration = 100
        playback.position = 35
        playback.finishScrubbing()
        playback.beginScrubbing()
        player.completeSeek(true)
        for _ in 0..<10 { await Task.yield() }
        XCTAssertTrue(playback.isScrubbing)
        XCTAssertFalse(playback.isPlaying)
    }

    func testManualWebHandoffRejectsDuplicateTapsAndAllowsRetry() throws {
        var state = WebVideoHandoffState()
        let first = try XCTUnwrap(state.begin())
        XCTAssertNil(state.begin())
        XCTAssertTrue(state.finish(first))
        let second = try XCTUnwrap(state.begin())
        state.reset()
        let next = try XCTUnwrap(state.begin())
        XCTAssertFalse(state.finish(second))
        XCTAssertEqual(state.token, next)
        XCTAssertTrue(state.finish(next))
    }

    func testWebVideoCandidateRejectsBlobLocalInsecureAndProtectedSources() {
        func candidate(_ src: String, protected: Bool = false) -> WebVideoCandidate {
            WebVideoCandidate(documentID: "page", elementID: "v1", src: src, title: "Video", currentTime: 15,
                              duration: 100, paused: false, area: 64000, protected: protected, userInitiated: true, event: "play")
        }
        XCTAssertEqual(candidate("https://example.com/watch.mp4?token=one").nativeURL?.host, "example.com")
        XCTAssertNotNil(candidate("https://example.com/video.m3u8").nativeURL)
        for src in ["blob:https://example.com/id", "file:///private/a.mp4", "http://example.com/a.mp4", "javascript:alert(1)"] {
            XCTAssertNil(candidate(src).nativeURL)
        }
        XCTAssertNil(candidate("https://example.com/a.mp4", protected: true).nativeURL)
    }

    func testWebVideoCookiesStayWithinTheMediaHostAndPath() throws {
        let candidate = WebVideoCandidate(documentID: "page", elementID: "v", src: "https://media.example.com/video/a.mp4",
            title: "Video", currentTime: 0, duration: 100, paused: false, area: 1000,
            protected: false, userInitiated: true, event: "play")
        func cookie(_ name: String, domain: String, path: String, expires: Date = .distantFuture) throws -> HTTPCookie {
            try XCTUnwrap(HTTPCookie(properties: [.name: name, .value: "test", .domain: domain,
                                                .path: path, .secure: "TRUE", .expires: expires]))
        }
        let cookies = try [cookie("valid", domain: ".example.com", path: "/video"),
                           cookie("unrelated", domain: ".other.com", path: "/"),
                           cookie("wrong-path", domain: ".example.com", path: "/videos"),
                           cookie("expired", domain: ".example.com", path: "/", expires: .distantPast)]
        XCTAssertEqual(candidate.applicableCookies(cookies, pageHost: "media.example.com").map(\.name), ["valid"])
        XCTAssertTrue(candidate.applicableCookies(cookies, pageHost: "unrelated.example.com").isEmpty)
    }

    #if canImport(JavaScriptCore)
    func testWebVideoEventsOnlyReportCandidatesWithoutAutomaticHandoff() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
            var messages = [], videoHandlers = {}, documentHandlers = {}, inlineWrites = 0;
            var innerWidth = 800, innerHeight = 600;
            var crypto = {randomUUID: () => 'document'};
            var performance = {now: () => 100};
            var MutationObserver = function() { this.observe = () => {}; };
            var video = {isConnected:true, currentSrc:'https://example.com/a.mp4', src:'',
              currentTime:10, duration:100, paused:false, mediaKeys:null,
              getBoundingClientRect: () => ({left:0, top:0, right:640, bottom:360}),
              addEventListener: (name, handler) => { videoHandlers[name] = handler; },
              play: () => { videoHandlers.play({isTrusted:true}); return Promise.resolve(); }};
            Object.defineProperty(video, 'playsInline', {
              get: () => false, set: () => { inlineWrites++; }
            });
            var document = {title:'Video', querySelectorAll:() => [video],
              addEventListener:(name, handler) => { documentHandlers[name] = handler; }};
            var window = {webkit:{messageHandlers:{nagiVideo:{postMessage:value => messages.push(value)}}}};
            """)
        context.evaluateScript(WebVideoScript.source)
        XCTAssertNil(context.exception)
        XCTAssertEqual(context.evaluateScript("inlineWrites")?.toInt32(), 0,
                       "Detection must preserve the webpage's video presentation settings")
        context.evaluateScript("video.currentSrc='https://example.com/ad.mp4'; videoHandlers.loadstart();")
        XCTAssertEqual(context.evaluateScript("messages[messages.length-1].src")?.toString(), "https://example.com/ad.mp4")
        context.evaluateScript("video.currentSrc='https://example.com/main.mp4'; videoHandlers.loadedmetadata();")
        XCTAssertEqual(context.evaluateScript("messages[messages.length-1].src")?.toString(), "https://example.com/main.mp4")
        XCTAssertEqual(context.evaluateScript("inlineWrites")?.toInt32(), 0)
        context.evaluateScript("messages=[]; video.play();")
        XCTAssertEqual(context.evaluateScript("messages[0].event")?.toString(), "candidate")
        context.evaluateScript("video.play();")
        XCTAssertEqual(context.evaluateScript("messages[messages.length-1].event")?.toString(), "candidate")
        context.evaluateScript("video.webkitDisplayingFullscreen=true; videoHandlers.webkitbeginfullscreen({isTrusted:true});")
        context.evaluateScript("video.webkitDisplayingFullscreen=false; videoHandlers.webkitendfullscreen({isTrusted:true});")
        context.evaluateScript("document.fullscreenElement=video; documentHandlers.fullscreenchange({isTrusted:true});")
        context.evaluateScript("document.fullscreenElement=null; documentHandlers.fullscreenchange({isTrusted:true});")
        context.evaluateScript("globalThis.__nagiVideo.restore('v1',33,true);")
        XCTAssertEqual(context.evaluateScript("video.currentTime")?.toDouble(), 33)
        XCTAssertEqual(context.evaluateScript("messages.every(message => message.event === 'candidate')")?.toBool(), true)
        XCTAssertNil(context.exception)
    }
    #endif

    func testWebPlaybackProgressNeverWritesIntoLocalVideoHistory() throws {
        let suite = "nagi-web-tests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = PlaybackHistory(defaults: defaults)
        let url = try XCTUnwrap(URL(string: "https://example.com/video.mp4"))
        let source = PlaybackSource(webURL: url, title: "Web video", asset: AVURLAsset(url: url), startPosition: 42)
        let model = PlaybackModel(source: source, history: history)
        model.position = 70
        model.duration = 100
        model.saveProgress()
        let local = VideoFile(url: URL(fileURLWithPath: "/local/video.mp4"), size: 0, modifiedAt: .now)
        XCTAssertNil(history.fraction(for: local))
        XCTAssertNil(source.localVideo)
        XCTAssertEqual(source.startPosition, 42)
    }

    func testBrowserTabsCapAtTenWithoutReplacingAnyTab() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = BrowserTabSession(fileURL: directory.appendingPathComponent("tabs.json"))
        for _ in 0..<9 { XCTAssertNotNil(session.add()) }
        let before = session.tabs
        let selected = session.selectedID
        XCTAssertNil(session.add())
        XCTAssertEqual(session.tabs, before)
        XCTAssertEqual(session.selectedID, selected)
        XCTAssertEqual(session.tabs.count, 10)
    }

    func testBrowserTabsOnlyRetainCurrentAndMostRecentlyVisitedPage() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = BrowserTabSession(fileURL: directory.appendingPathComponent("tabs.json"))
        let first = session.selectedID
        let second = try XCTUnwrap(session.add())
        let third = try XCTUnwrap(session.add())
        XCTAssertEqual(session.residentIDs, [third, second])
        session.select(first)
        XCTAssertEqual(session.residentIDs, [first, third])
        session.releaseBackgroundPages()
        XCTAssertEqual(session.residentIDs, [first])
        XCTAssertEqual(session.tabs.count, 3)
        session.select(UUID())
        XCTAssertEqual(session.selectedID, first)
    }

    func testClosingTabsSelectsLeftNeighborAndLastTabBecomesHome() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = BrowserTabSession(fileURL: directory.appendingPathComponent("tabs.json"))
        let first = session.selectedID
        let second = try XCTUnwrap(session.add())
        let third = try XCTUnwrap(session.add())
        session.close(second)
        XCTAssertEqual(session.selectedID, third)
        session.close(third)
        XCTAssertEqual(session.selectedID, first)
        let right = try XCTUnwrap(session.add())
        session.select(first)
        session.close(first)
        XCTAssertEqual(session.selectedID, right)
        session.update(id: right, url: URL(string: "https://example.com"), title: "Example")
        session.close(right)
        XCTAssertEqual(session.tabs.count, 1)
        XCTAssertNil(session.tabs.first?.url)
        XCTAssertNotEqual(session.selectedID, right)
        XCTAssertEqual(session.residentIDs, [session.selectedID])
    }

    func testBrowserTabsRestoreMetadataAndLoadOnlySelectedPage() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("tabs.json")
        let session = BrowserTabSession(fileURL: file)
        let first = session.selectedID
        session.update(id: first, url: URL(string: "https://example.com/first"), title: "First")
        let second = try XCTUnwrap(session.add())
        session.update(id: second, url: URL(string: "https://example.com/second"), title: "Second")
        let restored = BrowserTabSession(fileURL: file)
        XCTAssertEqual(restored.tabs, session.tabs)
        XCTAssertEqual(restored.selectedID, second)
        XCTAssertEqual(restored.residentIDs, [second])
        restored.update(id: second, url: nil, title: "")
        XCTAssertNil(BrowserTabSession(fileURL: file).tabs.last?.url)
    }

    func testBrowserTabsPreserveCorruptDataAndRejectUnsafeRestoration() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("tabs.json")
        let invalid = Data("broken".utf8)
        try invalid.write(to: file)
        let session = BrowserTabSession(fileURL: file)
        XCTAssertNotNil(session.errorMessage)
        XCTAssertEqual(session.tabs.count, 1)
        _ = session.add()
        XCTAssertEqual(try Data(contentsOf: file), invalid)
        let safeFile = directory.appendingPathComponent("safe.json")
        let safe = BrowserTabSession(fileURL: safeFile)
        safe.update(id: safe.selectedID, url: URL(string: "file:///private/video.mp4"), title: "Unsafe")
        XCTAssertNil(safe.tabs.first?.url)
        let id = UUID().uuidString
        let unsafeSnapshot: [String: Any] = ["tabs": [["id": id, "url": "file:///private/a", "title": "Unsafe"]], "selectedID": id]
        let unsafeData = try JSONSerialization.data(withJSONObject: unsafeSnapshot)
        try unsafeData.write(to: safeFile)
        let restored = BrowserTabSession(fileURL: safeFile)
        XCTAssertNotNil(restored.errorMessage)
        XCTAssertNil(restored.tabs.first?.url)
        _ = restored.add()
        XCTAssertEqual(try Data(contentsOf: safeFile), unsafeData)
    }

    func testBrowserNewWindowsRequireAnExplicitLinkAndSafeDestination() throws {
        let url = try XCTUnwrap(URL(string: "https://example.com"))
        XCTAssertTrue(BrowserNavigationPolicy.allowsNewWindow(url, isLinkActivated: true, isDownload: false))
        XCTAssertFalse(BrowserNavigationPolicy.allowsNewWindow(url, isLinkActivated: false, isDownload: false))
        XCTAssertFalse(BrowserNavigationPolicy.allowsNewWindow(url, isLinkActivated: true, isDownload: true))
        XCTAssertFalse(BrowserNavigationPolicy.allowsNewWindow(URL(string: "file:///tmp/a")!, isLinkActivated: true, isDownload: false))
    }

    func testBookmarkDatesStayAtFirstSaveAndLegacyDatesRemainUnknown() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("library.json")
        var clock = Date(timeIntervalSince1970: 100)
        let store = BrowserStore(fileURL: file, now: { clock })
        let page = URL(string: "https://example.com/new")!
        try store.saveBookmark(url: page, title: "Original", isShortcut: false)
        let id = try XCTUnwrap(store.bookmark(for: page)?.id)
        XCTAssertEqual(store.bookmark(for: page)?.createdAt, clock)
        clock = Date(timeIntervalSince1970: 200)
        try store.saveBookmark(url: page, title: "Edited", isShortcut: true)
        try store.setPinned(id: id, enabled: true)
        await store.updateIcon(bookmarkID: id, candidates: [URL(string: "https://example.com/icon.png")!]) { _ in Data([1]) }
        XCTAssertEqual(BrowserStore(fileURL: file).bookmark(for: page)?.createdAt, Date(timeIntervalSince1970: 100))
        let old = BrowserBookmark(id: UUID(), url: URL(string: "https://example.com/old")!, title: "Old", isShortcut: true)
        let legacy = try JSONEncoder().encode(old)
        let decoded = try JSONDecoder().decode(BrowserBookmark.self, from: legacy)
        XCTAssertNil(decoded.createdAt)
        XCTAssertNil(decoded.pinnedAt)
        let legacyObject = try JSONSerialization.jsonObject(with: legacy)
        try JSONSerialization.data(withJSONObject: ["bookmarks": [legacyObject], "history": []]).write(to: file)
        let oldStore = BrowserStore(fileURL: file)
        XCTAssertFalse(oldStore.groupsBookmarksByDomain)
        try oldStore.saveBookmark(url: old.url, title: "Edited old bookmark", isShortcut: false)
        XCTAssertNil(BrowserStore(fileURL: file).bookmark(for: old.url)?.createdAt)
    }

    func testBookmarkPinOrderPersistsAndUnpinRestoresOriginalOrderWithoutChangingShortcuts() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("library.json")
        var clock = Date(timeIntervalSince1970: 100)
        let store = BrowserStore(fileURL: file, now: { clock })
        for path in ["one", "two", "three"] {
            try store.saveBookmark(url: URL(string: "https://example.com/" + path)!, title: path, isShortcut: true)
        }
        let original = store.bookmarks.map(\.id)
        let oldest = try XCTUnwrap(store.bookmarks.last?.id)
        let middle = store.bookmarks[1].id
        try store.setPinned(id: oldest, enabled: true)
        clock = Date(timeIntervalSince1970: 200)
        try store.setPinned(id: middle, enabled: true)
        XCTAssertEqual(store.sortedBookmarks.map(\.id), [middle, oldest, original[0]])
        XCTAssertEqual(store.shortcuts.map(\.id), original)
        XCTAssertEqual(BrowserStore(fileURL: file).sortedBookmarks.map(\.id), [middle, oldest, original[0]])
        try store.setPinned(id: middle, enabled: false)
        try store.setPinned(id: oldest, enabled: false)
        XCTAssertEqual(store.sortedBookmarks.map(\.id), original)
        XCTAssertTrue(store.bookmarks.allSatisfy(\.isShortcut))
        clock = Date(timeIntervalSince1970: 50)
        try store.setPinned(id: oldest, enabled: true)
        try store.setPinned(id: middle, enabled: true)
        XCTAssertEqual(BrowserStore(fileURL: file).sortedBookmarks.map(\.id), [middle, oldest, original[0]],
                       "Pin order must remain stable even when two actions share the same clock value")
    }

    func testBookmarkGroupsSortDomainsAndKeepPinsInsideTheirOwnGroup() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = BrowserStore(fileURL: folder.appendingPathComponent("library.json"))
        for address in ["https://www.example.co.uk/old", "https://zebra.com", "https://m.example.co.uk/new", "https://alice.github.io", "https://bob.github.io"] {
            try store.saveBookmark(url: URL(string: address)!, title: address, isShortcut: false)
        }
        let old = try XCTUnwrap(store.bookmarks.first { $0.url.path == "/old" })
        try store.setPinned(id: old.id, enabled: true)
        XCTAssertEqual(store.bookmarkGroups.map(\.domain), ["alice.github.io", "bob.github.io", "example.co.uk", "zebra.com"])
        let group = try XCTUnwrap(store.bookmarkGroups.first { $0.domain == "example.co.uk" })
        XCTAssertEqual(group.bookmarks.map { $0.url.path }, ["/old", "/new"])
        try store.setPinned(id: old.id, enabled: false)
        XCTAssertEqual(store.bookmarkGroups.first { $0.domain == "example.co.uk" }?.bookmarks.map { $0.url.path }, ["/new", "/old"])
    }

    func testBookmarkGroupingPreferencePersistsButExpandedGroupsStayInSession() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("library.json")
        let store = BrowserStore(fileURL: file)
        XCTAssertFalse(store.groupsBookmarksByDomain)
        try store.setBookmarkGrouping(true)
        store.toggleBookmarkGroup("example.com")
        store.toggleBookmarkGroup("apple.com")
        XCTAssertEqual(store.expandedBookmarkDomains, ["example.com", "apple.com"])
        try store.setBookmarkGrouping(false)
        try store.setBookmarkGrouping(true)
        XCTAssertEqual(store.expandedBookmarkDomains.count, 2)
        let reopened = BrowserStore(fileURL: file)
        XCTAssertTrue(reopened.groupsBookmarksByDomain)
        XCTAssertTrue(reopened.expandedBookmarkDomains.isEmpty)
        try reopened.setBookmarkGrouping(false)
        XCTAssertFalse(BrowserStore(fileURL: file).groupsBookmarksByDomain)
    }

    func testOfflineBookmarkDomainRulesHandlePublicSuffixesExceptionsAndIndependentSites() throws {
        let cases = [
            ("https://NEWS.Example.COM.:443/a", "example.com"),
            ("https://m.example.co.uk", "example.co.uk"),
            ("https://a.example.co.jp", "example.co.jp"),
            ("https://a.city.kawasaki.jp", "city.kawasaki.jp"),
            ("https://a.foo.kawasaki.jp", "a.foo.kawasaki.jp"),
            ("https://a.www.ck", "www.ck"),
            ("https://a.b.ck", "a.b.ck"),
            ("https://alice.github.io", "alice.github.io"),
            ("https://sub.bob.github.io", "bob.github.io"),
            ("https://127.0.0.1:8443", "127.0.0.1"),
            ("https://[::1]:8443", "::1"),
            ("https://localhost", "localhost"),
            ("https://co.uk", "co.uk"),
            ("https://www.食狮.公司.cn", "xn--85x722f.xn--55qx5d.cn")
        ]
        for (address, expected) in cases {
            XCTAssertEqual(BookmarkDomain.site(for: try XCTUnwrap(URL(string: address))), expected, address)
        }
    }

    func testCorruptedBookmarkLibraryDoesNotOverwriteDataWhenChangingGrouping() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let original = Data("unreadable".utf8)
        try original.write(to: file)
        let store = BrowserStore(fileURL: file)
        XCTAssertThrowsError(try store.setBookmarkGrouping(true))
        XCTAssertFalse(store.groupsBookmarksByDomain)
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    func testBrowserBookmarksPersistAndShortcutRemovalKeepsBookmark() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("browser.json")
        let store = BrowserStore(fileURL: file)
        let url = try XCTUnwrap(URL(string: "https://example.com/watch"))
        try store.saveBookmark(url: url, title: "视频", isShortcut: true)
        let id = try XCTUnwrap(store.bookmarks.first?.id)
        try store.saveBookmark(url: url, title: "常用视频", isShortcut: true)
        XCTAssertEqual(store.bookmarks.count, 1)
        XCTAssertEqual(store.bookmarks.first?.id, id)
        try store.setShortcut(id: id, enabled: false)
        XCTAssertTrue(store.shortcuts.isEmpty)
        XCTAssertEqual(BrowserStore(fileURL: file).bookmarks.first?.title, "常用视频")
        try store.setShortcut(id: id, enabled: true)
        try store.deleteBookmark(id: id)
        XCTAssertTrue(store.shortcuts.isEmpty)
        XCTAssertTrue(BrowserStore(fileURL: file).bookmarks.isEmpty)
    }

    func testBookmarkIconsPersistShareAndDeleteOnlyLastReference() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("library.json")
        let store = BrowserStore(fileURL: file)
        let first = URL(string: "https://example.com/one")!
        let second = URL(string: "https://example.com/two")!
        let icon = URL(string: "https://example.com/icon.png")!
        let data = Data("cached-image".utf8)
        var loads = 0
        for page in [first, second] {
            try store.saveBookmark(url: page, title: "Example", isShortcut: true)
            let id = try XCTUnwrap(store.bookmark(for: page)?.id)
            await store.updateIcon(bookmarkID: id, candidates: [icon]) { _ in
                loads += 1
                return data
            }
        }
        XCTAssertEqual(loads, 1)
        let firstID = try XCTUnwrap(store.bookmark(for: first)?.id)
        let secondID = try XCTUnwrap(store.bookmark(for: second)?.id)
        try store.setShortcut(id: firstID, enabled: false)
        XCTAssertEqual(store.iconData(for: store.bookmark(for: first)!), data)
        try store.deleteBookmark(id: firstID)
        let reopened = BrowserStore(fileURL: file)
        XCTAssertEqual(reopened.iconData(for: reopened.bookmark(for: second)!), data)
        try store.deleteBookmark(id: secondID)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("Icons").path).count, 0)
    }

    func testBookmarkIconFailureKeepsExistingAndDeletionDiscardsDownload() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = BrowserStore(fileURL: folder.appendingPathComponent("library.json"))
        let page = URL(string: "https://example.com")!
        let icon = URL(string: "https://example.com/icon.png")!
        try store.saveBookmark(url: page, title: "Example", isShortcut: true)
        let id = try XCTUnwrap(store.bookmarks.first?.id)
        await store.updateIcon(bookmarkID: id, candidates: [icon]) { _ in Data([1]) }
        await store.updateIcon(bookmarkID: id, candidates: [URL(string: "https://example.com/new.png")!]) { _ in nil }
        XCTAssertEqual(store.iconData(for: store.bookmarks[0]), Data([1]))
        await store.updateIcon(bookmarkID: id, candidates: [URL(string: "https://example.com/late.png")!]) { _ in
            try? store.deleteBookmark(id: id)
            return Data([2])
        }
        XCTAssertTrue(store.bookmarks.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("Icons").path).count, 0)
    }

    func testWebsiteIconNormalizesRasterAndRejectsNonImages() throws {
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        XCTAssertNotNil(WebsiteIcon.normalizedPNG(png))
        XCTAssertNil(WebsiteIcon.normalizedPNG(Data("<html>error</html>".utf8)))
    }

    #if canImport(JavaScriptCore)
    func testWebsiteIconDiscoveryPrefersTouchIconsResolvesURLsAndKeepsFallback() throws {
        let context = try XCTUnwrap(JSContext())
        let resolve: @convention(block) (String, String) -> String = { value, base in
            URL(string: value, relativeTo: URL(string: base))?.absoluteURL.absoluteString ?? ""
        }
        context.setObject(resolve, forKeyedSubscript: "resolveURL" as NSString)
        context.evaluateScript("""
        class URL {
            constructor(value, base) {
                this.href = resolveURL(value, base);
                this.protocol = this.href.split(':')[0] + ':';
                this.username = this.href.includes('@') ? 'blocked' : '';
                this.password = '';
            }
        }
        const location = {href: 'https://example.com/watch'};
        const declarations = [
            {rel: 'icon', href: '/small.ico', sizes: '16x16'},
            {rel: 'apple-touch-icon', href: 'touch.png', sizes: '180x180'},
            {rel: 'icon', href: 'http://example.com/unsafe.png'},
            {rel: 'icon', href: ''}
        ];
        const document = {
            baseURI: 'https://example.com/assets/',
            querySelectorAll: () => declarations.map(item => ({getAttribute: key => item[key] || null}))
        };
        """)
        let result = context.evaluateScript("(function() {" + WebsiteIcon.discoveryScript + "})()")?.toArray() as? [String]
        XCTAssertNil(context.exception)
        XCTAssertEqual(result, ["https://example.com/assets/touch.png", "https://example.com/small.ico", "https://example.com/favicon.ico"])
    }
    #endif

    #if canImport(UIKit)
    func testWebsiteIconDiscoveryInWebKit() async throws {
        let webView = WKWebView()
        webView.loadHTMLString("""
        <html><head>
        <link rel="icon" href="/small.ico" sizes="16x16">
        <link rel="apple-touch-icon" href="touch.png" sizes="180x180">
        </head><body>Icon discovery</body></html>
        """, baseURL: URL(string: "https://example.com/assets/"))
        for _ in 0..<100 {
            if !webView.isLoading, webView.url != nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let result = try await webView.callAsyncJavaScript(WebsiteIcon.discoveryScript,
            arguments: [:], in: nil, contentWorld: .defaultClient) as? [String]
        XCTAssertEqual(result, ["https://example.com/assets/touch.png", "https://example.com/small.ico", "https://example.com/favicon.ico"])
        webView.stopLoading()
    }
    #endif

    func testLegacyBookmarksDecodeWithoutIcons() throws {
        let bookmark = BrowserBookmark(id: UUID(), url: URL(string: "https://example.com")!, title: "Old", isShortcut: true)
        let data = try JSONEncoder().encode(bookmark)
        let decoded = try JSONDecoder().decode(BrowserBookmark.self, from: data)
        XCTAssertNil(decoded.iconURL)
    }

    func testBrowserHistoryDeduplicatesCapsAt100AndPersistsDeletion() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("browser.json")
        let store = BrowserStore(fileURL: file)
        for index in 0..<101 {
            try store.recordVisit(url: XCTUnwrap(URL(string: "https://example.com/\(index)")), title: "网页 \(index)")
        }
        XCTAssertEqual(store.history.count, 100)
        XCTAssertFalse(store.history.contains { $0.url.lastPathComponent == "0" })
        let revisited = try XCTUnwrap(URL(string: "https://example.com/50"))
        try store.recordVisit(url: revisited, title: "更新标题")
        XCTAssertEqual(store.history.count, 100)
        XCTAssertEqual(store.history.first?.url, revisited)
        XCTAssertEqual(store.history.first?.title, "更新标题")
        XCTAssertEqual(BrowserStore(fileURL: file).history.count, 100)
        try store.deleteHistory(id: XCTUnwrap(store.history.first?.id))
        XCTAssertEqual(BrowserStore(fileURL: file).history.count, 99)
        try store.clearHistory()
        XCTAssertTrue(BrowserStore(fileURL: file).history.isEmpty)
    }

    func testBrowserStoreRejectsLocalURLsAndPreservesCorruptedData() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("browser.json")
        let store = BrowserStore(fileURL: file)
        XCTAssertThrowsError(try store.recordVisit(url: URL(fileURLWithPath: "/private/video.mp4"), title: "视频"))
        let blocker = folder.appendingPathComponent("not-a-folder")
        try Data().write(to: blocker)
        let unwritable = BrowserStore(fileURL: blocker.appendingPathComponent("browser.json"))
        XCTAssertThrowsError(try unwritable.saveBookmark(url: URL(string: "https://example.com")!, title: "Example", isShortcut: true))
        XCTAssertTrue(unwritable.bookmarks.isEmpty)
        XCTAssertTrue(unwritable.shortcuts.isEmpty)
        let original = Data("corrupted".utf8)
        try original.write(to: file)
        let corrupted = BrowserStore(fileURL: file)
        XCTAssertNotNil(corrupted.loadError)
        XCTAssertThrowsError(try corrupted.clearHistory())
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    func testBrowserHomeResetsAddressAndIgnoresLatePageURLChanges() {
        var state = BrowserAddressBarState()
        let url = URL(string: "https://example.com/video")!
        state.update(pageURL: url, showingHome: false, isEditing: false)
        XCTAssertEqual(state.text, url.absoluteString)
        XCTAssertTrue(state.showsRefresh)
        state.update(pageURL: url, showingHome: true, isEditing: false)
        XCTAssertEqual(state.text, "")
        XCTAssertFalse(state.showsRefresh)
        state.text = "新的搜索"
        state.update(pageURL: URL(string: "https://example.com/redirect")!, showingHome: true, isEditing: true)
        XCTAssertEqual(state.text, "新的搜索")
    }

    func testBrowserClearOnlyEditsDraftAndCanBeUndone() {
        var state = BrowserAddressBarState()
        state.text = "需要保留的输入"
        state.clear(isEditing: false)
        XCTAssertEqual(state.text, "需要保留的输入")
        state.clear(isEditing: true)
        XCTAssertEqual(state.text, "")
        XCTAssertTrue(state.canUndoClear)
        state.undoClear()
        XCTAssertEqual(state.text, "需要保留的输入")
        state.clear(isEditing: true)
        state.text = "新输入"
        XCTAssertFalse(state.canUndoClear)
    }

    func testBrowserNavigationAllowsPlayerFramesWithoutAllowingLocalFiles() {
        let origin = URL(string: "https://example.com/page")!
        for address in ["https://video.example.com/player", "about:blank", "about:srcdoc",
                        "blob:https://example.com/id", "blob:null/id", "data:text/html,player"] {
            XCTAssertTrue(BrowserNavigationPolicy.allows(URL(string: address)!, isMainFrame: false, sourceURL: origin), address)
        }
        XCTAssertTrue(BrowserNavigationPolicy.allows(URL(string: "blob:https://example.com/id")!, isMainFrame: true, sourceURL: origin))
        for address in ["file:///private/a.mp4", "javascript:alert(1)", "http://example.com", "data:text/html,hello",
                        "blob:https://other.example/id"] {
            XCTAssertFalse(BrowserNavigationPolicy.allows(URL(string: address)!, isMainFrame: true, sourceURL: origin), address)
        }
        XCTAssertFalse(BrowserNavigationPolicy.allows(URL(fileURLWithPath: "/private/a.mp4"), isMainFrame: false, sourceURL: origin))
        XCTAssertFalse(BrowserNavigationPolicy.allows(URL(string: "blob:file:///private/a.mp4")!, isMainFrame: false, sourceURL: origin))
        XCTAssertFalse(BrowserNavigationPolicy.allows(URL(string: "http://example.com/player")!, isMainFrame: false, sourceURL: origin))
    }

    func testBrowserSearchUsesGoogleAndPreservesKeywords() throws {
        for query in ["猫咪", "Swift 视频播放器", "C++ & iOS #视频"] {
            let url = try XCTUnwrap(BrowserAddress.destination(from: "  " + query + "  "))
            let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
            XCTAssertEqual(components.scheme, "https")
            XCTAssertEqual(components.host, "www.google.com")
            XCTAssertEqual(components.path, "/search")
            XCTAssertEqual(components.queryItems?.first(where: { $0.name == "q" })?.value, query)
            if query.contains("+") { XCTAssertTrue(url.absoluteString.contains("%2B%2B")) }
        }
    }

    func testBrowserSearchKeepsWebsitesDirectAndRejectsUnsafeSchemes() throws {
        XCTAssertEqual(BrowserAddress.destination(from: "example.com/watch?v=1")?.absoluteString,
                       "https://example.com/watch?v=1")
        XCTAssertEqual(BrowserAddress.destination(from: "https://example.com")?.host, "example.com")
        for input in ["", "   ", "javascript:alert(1)", "file:///private/video.mp4", "data:text/html,hello"] {
            XCTAssertNil(BrowserAddress.destination(from: input))
        }
    }

    func testBrowserAddressAddsHTTPSAndPreservesExplicitWebAddresses() throws {
        XCTAssertEqual(try XCTUnwrap(BrowserAddress.url(from: "  example.com/watch?v=1  ")).absoluteString,
                       "https://example.com/watch?v=1")
        XCTAssertEqual(try XCTUnwrap(BrowserAddress.url(from: "http://localhost:8080/video")).absoluteString,
                       "http://localhost:8080/video")
        XCTAssertEqual(try XCTUnwrap(BrowserAddress.url(from: "example.com:8080/video")).absoluteString,
                       "https://example.com:8080/video")
    }

    func testBrowserAddressRejectsLocalFilesScriptsAndNonAddressInput() {
        for input in ["", "some search words", "file:///private/video.mp4", "javascript:alert(1)",
                      "data:text/html,hello", "mailto:hello@example.com", "https://", "https://user:password@example.com"] {
            XCTAssertNil(BrowserAddress.url(from: input), "Accepted unsupported address: \(input)")
        }
        XCTAssertFalse(BrowserAddress.isWebURL(URL(fileURLWithPath: "/private/video.mp4")))
        XCTAssertTrue(BrowserAddress.isBrowsableURL(URL(string: "https://example.com")!))
        XCTAssertFalse(BrowserAddress.isBrowsableURL(URL(string: "http://example.com")!))
    }

    func testScrubPreviewCoalescesTargetsWithoutConcurrentDecodes() async throws {
        let frames = ControlledPreviewFrames()
        let preview = ScrubPreviewModel(loadFrame: frames.load, interval: .zero)
        preview.request(at: 10, duration: 100)
        try await waitForPreview { frames.requests == [10] }
        preview.request(at: 15, duration: 100)
        preview.request(at: 20, duration: 100)
        let oldImage = try previewImage()
        frames.complete(at: 10, image: oldImage)
        try await waitForPreview { frames.requests == [10, 20] }
        XCTAssertTrue(preview.image === oldImage)
        XCTAssertEqual(preview.frameTime, 10)
        let latestImage = try previewImage()
        frames.complete(at: 20, image: latestImage)
        try await waitForPreview { preview.image === latestImage }
        XCTAssertEqual(preview.targetTime, 20)
        XCTAssertEqual(preview.frameTime, 20)
        preview.clear()
        XCTAssertFalse(preview.isVisible)
        XCTAssertNil(preview.image)
    }

    func testClearingPreviewRejectsLateFramesFromPreviousScrub() async throws {
        let frames = ControlledPreviewFrames()
        let preview = ScrubPreviewModel(loadFrame: frames.load, interval: .zero)
        preview.request(at: 10, duration: 100)
        try await waitForPreview { frames.requests == [10] }
        preview.clear()
        preview.request(at: 30, duration: 100)
        try await waitForPreview { frames.requests == [10, 30] }
        let currentImage = try previewImage()
        frames.complete(at: 30, image: currentImage)
        try await waitForPreview { preview.image === currentImage }
        frames.complete(at: 10, image: try previewImage())
        // Let the deliberately non-cancellable old decoder return after the new frame.
        for _ in 0..<10 { await Task.yield() }
        XCTAssertTrue(preview.image === currentImage)
        XCTAssertEqual(preview.targetTime, 30)
        preview.clear()
    }

    func testScrubPreviewHandlesDecodeFailureAndClampsEndTime() async throws {
        let frames = ControlledPreviewFrames()
        let preview = ScrubPreviewModel(loadFrame: frames.load, interval: .zero)
        preview.request(at: -20, duration: 10)
        try await waitForPreview { frames.requests == [0] }
        frames.fail(at: 0)
        try await waitForPreview { !preview.isLoading }
        XCTAssertTrue(preview.isVisible)
        XCTAssertNil(preview.image)
        XCTAssertEqual(preview.targetTime, 0)
        preview.request(at: 100, duration: 10)
        try await waitForPreview { frames.requests.count == 2 }
        XCTAssertEqual(frames.requests[1], 9.99, accuracy: 0.001)
        let image = try previewImage()
        frames.complete(at: frames.requests[1], image: image)
        try await waitForPreview { preview.image === image }
        XCTAssertEqual(preview.targetTime, 10)
        preview.request(at: .nan, duration: 10)
        XCTAssertFalse(preview.isVisible)
        XCTAssertNil(preview.image)
    }

    private func previewImage() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8,
                                              bytesPerRow: 8, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return try XCTUnwrap(context.makeImage())
    }

    private func waitForPreview(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(1)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Preview request did not complete")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    #if canImport(UIKit)
    func testBrowserTabPagesAreLazyBoundedAndDisposedOnEviction() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let tabs = BrowserTabsModel(store: BrowserStore(fileURL: directory.appendingPathComponent("library.json")),
                                    session: BrowserTabSession(fileURL: directory.appendingPathComponent("tabs.json")))
        XCTAssertTrue(tabs.pages.isEmpty)
        tabs.setActive(true)
        let firstID = tabs.session.selectedID
        let firstPage = try XCTUnwrap(tabs.current)
        tabs.add()
        let secondID = tabs.session.selectedID
        XCTAssertEqual(tabs.pages.count, 2)
        tabs.add()
        XCTAssertEqual(tabs.pages.count, 2)
        XCTAssertNil(tabs.pages[firstID])
        XCTAssertNil(firstPage.webView.navigationDelegate)
        XCTAssertNil(firstPage.webView.uiDelegate)
        XCTAssertNil(firstPage.onStateChanged)
        let selectedPage = try XCTUnwrap(tabs.current)
        tabs.showOverview()
        tabs.handleMemoryWarning()
        XCTAssertEqual(tabs.pages.count, 1)
        XCTAssertTrue(tabs.current === selectedPage)
        XCTAssertTrue(tabs.showingOverview)
        tabs.select(secondID)
        XCTAssertFalse(tabs.showingOverview)
        XCTAssertEqual(tabs.pages.count, 2)
        XCTAssertFalse(tabs.current === selectedPage)
        tabs.close(secondID)
        XCTAssertEqual(tabs.session.selectedID, firstID)
        XCTAssertNil(tabs.pages[secondID])
        tabs.setActive(false)
    }
    #endif

    #if canImport(UIKit)
    func testTrackTouchCommitsItsOwnValueEvenWithAnUnchangedBinding() {
        var committed: Double?
        let control = CompactPlaybackSlider(value: .constant(10), upperBound: 100, enabled: true,
            onEditingChanged: { _ in }, onSeek: { committed = $0 })
        let coordinator = control.makeCoordinator()
        let slider = ProgressSlider(frame: CGRect(x: 0, y: 0, width: 300, height: 28))
        slider.maximumValue = 100
        slider.value = 10
        slider.addTarget(coordinator, action: #selector(CompactPlaybackSlider.Coordinator.begin), for: .editingDidBegin)
        slider.addTarget(coordinator, action: #selector(CompactPlaybackSlider.Coordinator.changed(_:)), for: .valueChanged)
        slider.addTarget(coordinator, action: #selector(CompactPlaybackSlider.Coordinator.end(_:)), for: .editingDidEnd)
        let touch = SliderTouch()
        touch.position = CGPoint(x: 150, y: 14)
        slider.touchesBegan([touch], with: nil)
        XCTAssertTrue(slider.isInteracting)
        slider.touchesEnded([touch], with: nil)
        XCTAssertEqual(committed ?? -1, 50, accuracy: 0.1)
        XCTAssertFalse(slider.isInteracting)
    }

    func testProgressTrackTapSelectsPositionBeforeEndingEditing() {
        let slider = ProgressSlider(frame: CGRect(x: 0, y: 0, width: 300, height: 28))
        slider.maximumValue = 100
        slider.value = 10
        let events = SliderEditingEvents()
        slider.addTarget(events, action: #selector(SliderEditingEvents.begin), for: .editingDidBegin)
        slider.addTarget(events, action: #selector(SliderEditingEvents.changed), for: .valueChanged)
        slider.addTarget(events, action: #selector(SliderEditingEvents.end), for: .editingDidEnd)
        let touch = SliderTouch()
        touch.position = CGPoint(x: slider.bounds.midX, y: slider.bounds.midY)

        XCTAssertTrue(slider.beginTracking(touch, with: nil))
        XCTAssertEqual(slider.value, 50, accuracy: 0.1)
        slider.endTracking(touch, with: nil)
        XCTAssertEqual(events.values, ["begin", "change", "change", "end"])
    }

    func testProgressCanDragFromTrackAndClampAtBothEnds() {
        let slider = ProgressSlider(frame: CGRect(x: 0, y: 0, width: 300, height: 28))
        slider.minimumValue = 0
        slider.maximumValue = 100
        slider.value = 10
        let touch = SliderTouch()
        touch.position = CGPoint(x: 220, y: 14)
        XCTAssertTrue(slider.beginTracking(touch, with: nil))
        XCTAssertGreaterThan(slider.value, 60)
        touch.position.x = 400
        XCTAssertTrue(slider.continueTracking(touch, with: nil))
        XCTAssertEqual(slider.value, 100)
        touch.position.x = -100
        XCTAssertTrue(slider.continueTracking(touch, with: nil))
        XCTAssertEqual(slider.value, 0)
        slider.cancelTracking(with: nil)
    }
    #endif

    private func withStore(
        _ body: (URL, URL, VideoFileStore) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let directory = root.appendingPathComponent("Library", isDirectory: true)
        let incoming = root.appendingPathComponent("Incoming", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: incoming, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await body(directory, incoming, VideoFileStore(directory: directory, privateDirectory: root.appendingPathComponent("PrivateVideos")))
    }
}

#if canImport(UIKit)
@MainActor
private final class SliderTouch: UITouch {
    var position = CGPoint.zero
    override func location(in view: UIView?) -> CGPoint { position }
}

@MainActor
private final class SliderEditingEvents: NSObject {
    var values: [String] = []
    @objc func begin() { values.append("begin") }
    @objc func changed() { values.append("change") }
    @objc func end() { values.append("end") }
}
#endif

@MainActor
private final class ControlledPreviewFrames {
    var requests: [Double] = []
    private var pending: [Double: CheckedContinuation<CGImage, Error>] = [:]

    func load(at time: Double) async throws -> CGImage {
        requests.append(time)
        return try await withCheckedThrowingContinuation { pending[time] = $0 }
    }

    func fail(at time: Double) {
        pending.removeValue(forKey: time)?.resume(throwing: CocoaError(.fileReadUnknown))
    }

    func complete(at time: Double, image: CGImage) {
        pending.removeValue(forKey: time)?.resume(returning: image)
    }
}

// Controlled AVPlayer boundary: tests release seek completion explicitly without reading media files.
private final class ControlledSeekPlayer: AVPlayer, @unchecked Sendable {
    private let stateLock = NSLock()
    // AVPlayer's overrides are nonisolated; stateLock protects all mutable test-double state.
    nonisolated(unsafe) private var storedRate: Float = 0
    nonisolated(unsafe) private var storedTime: CMTime?
    var requestedTime: CMTime? {
        stateLock.lock(); defer { stateLock.unlock() }; return storedTime
    }
    nonisolated(unsafe) private var completion: (@Sendable (Bool) -> Void)?

    override var rate: Float {
        get { stateLock.lock(); defer { stateLock.unlock() }; return storedRate }
        set { stateLock.lock(); storedRate = newValue; stateLock.unlock() }
    }
    override func playImmediately(atRate rate: Float) { self.rate = rate }
    override func pause() { rate = 0 }
    override func seek(to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime,
                       completionHandler: @escaping @Sendable (Bool) -> Void) {
        stateLock.lock(); storedTime = time; completion = completionHandler; stateLock.unlock()
    }
    func completeSeek(_ finished: Bool) {
        stateLock.lock()
        let callback = completion
        completion = nil
        stateLock.unlock()
        callback?(finished)
    }
}
