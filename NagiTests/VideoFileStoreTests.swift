import XCTest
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
            XCTAssertEqual(afterDelete, VideoStorageSummary(count: 1, totalBytes: 5))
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
