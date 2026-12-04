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
    func testVideoTimepointsPersistSortAndDeduplicateWithinTheSameSecond() throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = VideoTimepointStore(root: root)
        let first = try store.add(key: "video", time: 20.2, allowed: true)
        XCTAssertTrue(first.inserted)
        XCTAssertNotNil(first.point.createdAt)
        let oldPoint = try JSONDecoder().decode(VideoTimepoint.self, from: Data("{\"id\":\"00000000-0000-0000-0000-000000000001\",\"time\":3}".utf8))
        XCTAssertNil(oldPoint.createdAt)
        XCTAssertEqual(VideoTimepointStore(root: root).points(key: "video", allowed: true).first?.createdAt, first.point.createdAt)
        XCTAssertFalse(try store.add(key: "video", time: 20.9, allowed: true).inserted)
        _ = try store.add(key: "video", time: 10, allowed: true)
        XCTAssertEqual(VideoTimepointStore(root: root).points(key: "video", allowed: true).map(\.time), [10, 20.2])
        XCTAssertTrue(store.points(key: "video", allowed: false).isEmpty)
        XCTAssertThrowsError(try store.add(key: "video", time: 30, allowed: false))
    }

    func testTimepointDeletionRemovesThumbnailAndLateCaptureCannotRecreateIt() throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = VideoTimepointStore(root: root)
        let point = try store.add(key: "video", time: 12, allowed: true).point
        try store.attachThumbnail(Data([1, 2, 3]), pointID: point.id, key: "video")
        let image = try XCTUnwrap(store.thumbnailURL(point: store.points(key: "video", allowed: true)[0], key: "video", allowed: true))
        XCTAssertTrue(FileManager.default.fileExists(atPath: image.path))
        try store.remove(pointID: point.id, key: "video", allowed: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: image.path))
        try store.attachThumbnail(Data([4]), pointID: point.id, key: "video")
        XCTAssertFalse(FileManager.default.fileExists(atPath: image.path))
    }

    func testFragmentRemovalRetainsOtherPointsAndRejectsLockedAccess() throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = VideoTimepointStore(root: root)
        let first = try store.add(key: "source", time: 12, allowed: true).point
        let second = try store.add(key: "source", time: 30, allowed: true).point
        XCTAssertThrowsError(try store.remove(pointID: first.id, key: "source", allowed: false))
        XCTAssertEqual(store.points(key: "source", allowed: true).map(\.id), [first.id, second.id])
        try store.remove(pointID: first.id, key: "source", allowed: true)
        XCTAssertEqual(VideoTimepointStore(root: root).points(key: "source", allowed: true).map(\.id), [second.id])
    }

    func testUnreadableTimepointMetadataIsNotOverwrittenByAddingAnotherPoint() throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = VideoTimepointStore(root: root)
        _ = try store.add(key: "video", time: 12, allowed: true)
        let folder = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first)
        let file = folder.appendingPathComponent("points.json")
        let invalid = Data("invalid metadata".utf8)
        try invalid.write(to: file)
        let reopened = VideoTimepointStore(root: root)
        XCTAssertThrowsError(try reopened.add(key: "video", time: 20, allowed: true))
        XCTAssertEqual(try Data(contentsOf: file), invalid)
    }

    func testTimepointsFollowManagedMovesAndCleanupReportsTheirStableKeys() async throws {
        try await withStore { directory, incoming, files in
            try Data("video".utf8).write(to: directory.appendingPathComponent("clip.mp4"))
            let scanned = try await files.scan()
            let video = try XCTUnwrap(scanned.first)
            let points = VideoTimepointStore(root: incoming.appendingPathComponent("Timepoints"))
            _ = try points.add(key: video.timepointKey, time: 12, allowed: true)
            let hidden = try await files.move(video, toPrivate: true)
            XCTAssertEqual(hidden.timepointKey, video.timepointKey)
            await files.setPrivateAccess(true)
            let trashed = try await files.delete(hidden)
            XCTAssertEqual(trashed.video.timepointKey, video.timepointKey)
            await files.setTrashAccess(true, generation: 1)
            let restored = try await files.restore(trashed)
            XCTAssertEqual(restored.timepointKey, video.timepointKey)
            XCTAssertEqual(points.points(key: restored.timepointKey, allowed: true).count, 1)
            _ = try await files.delete(restored)
            let result = try await files.emptyTrash()
            XCTAssertEqual(result.removedTimepointKeys, [video.timepointKey])
            try points.removeSources(result.removedTimepointKeys)
            XCTAssertTrue(points.points(key: video.timepointKey, allowed: true).isEmpty)
        }
    }

    func testTimepointClustersKeepNearbyMarksSelectableAndIgnoreInvalidDuration() {
        let points = [VideoTimepoint(time: 10), VideoTimepoint(time: 11), VideoTimepoint(time: 90)]
        let groups = VideoTimepointMarkers.groups(points, duration: 100, width: 300)
        XCTAssertEqual(groups.map(\.count), [2, 1])
        XCTAssertTrue(VideoTimepointMarkers.groups(points, duration: 0, width: 300).isEmpty)
    }

    func testTimepointMarkerPreviewsCollapseMergedPointsToOneRepresentative() {
        let points = (1...5).map { VideoTimepoint(time: Double($0)) } + [VideoTimepoint(time: 80)]
        let urls = Dictionary(uniqueKeysWithValues: points.enumerated().map { index, point in
            (point.id, URL(fileURLWithPath: "/\(index).jpg"))
        })

        let previews = VideoTimepointMarkers.previews(points, duration: 100, width: 300) { urls[$0.id] }

        XCTAssertEqual(previews.count, 2)
        XCTAssertEqual(previews[0].thumbnail.point, points[2])
        XCTAssertEqual(previews[0].unrepresentedPoints, [points[0], points[1], points[3], points[4]])
        XCTAssertEqual(previews[0].fraction, 0.03, accuracy: 0.0001)
        XCTAssertEqual(previews[1].thumbnail.point, points[5])
    }

    func testTimepointMarkerPreviewsCollapsePhysicallyOverlappingMarkerGroups() {
        let points = [VideoTimepoint(time: 10), VideoTimepoint(time: 18.5)]
        let urls = Dictionary(uniqueKeysWithValues: points.enumerated().map { index, point in
            (point.id, URL(fileURLWithPath: "/\(index).jpg"))
        })

        let previews = VideoTimepointMarkers.previews(points, duration: 100, width: 300) { urls[$0.id] }

        XCTAssertEqual(previews.count, 1)
        XCTAssertEqual(previews[0].thumbnail.point, points[0])
        XCTAssertEqual(previews[0].unrepresentedPoints, [points[1]])
    }

    func testTimepointMarkerPreviewsCollapseAfterEdgeClamping() {
        let points = [VideoTimepoint(time: 0), VideoTimepoint(time: 20)]
        let urls = Dictionary(uniqueKeysWithValues: points.enumerated().map { index, point in
            (point.id, URL(fileURLWithPath: "/\(index).jpg"))
        })

        let previews = VideoTimepointMarkers.previews(points, duration: 100, width: 300) { urls[$0.id] }

        XCTAssertEqual(previews.count, 1)
        XCTAssertEqual(previews[0].unrepresentedPoints.count, 1)
    }

    func testTimepointMarkerThumbnailRetainsPointForDirectSeeking() {
        let points = (1...3).map { VideoTimepoint(time: Double($0)) }
        let urls = Dictionary(uniqueKeysWithValues: points.enumerated().map { index, point in
            (point.id, URL(fileURLWithPath: "/\(index).jpg"))
        })

        let previews = VideoTimepointMarkers.previews(points, duration: 100, width: 300) { urls[$0.id] }

        XCTAssertEqual(previews.count, 1)
        XCTAssertEqual(previews[0].thumbnail.point, points[1])
        XCTAssertEqual(previews[0].unrepresentedPoints.map(\.id), [points[0].id, points[2].id])
    }

    func testTimepointMarkerPreviewsOmitUnavailableImagesAndGroups() {
        let points = [VideoTimepoint(time: 1), VideoTimepoint(time: 2), VideoTimepoint(time: 3), VideoTimepoint(time: 80)]
        let firstURL = URL(fileURLWithPath: "/first.jpg")
        let thirdURL = URL(fileURLWithPath: "/third.jpg")

        let previews = VideoTimepointMarkers.previews(points, duration: 100, width: 300) { point in
            if point.id == points[0].id { firstURL }
            else if point.id == points[2].id { thirdURL }
            else { nil }
        }

        XCTAssertEqual(previews.count, 1)
        XCTAssertEqual(previews[0].thumbnail.url, firstURL)
        XCTAssertEqual(previews[0].unrepresentedPoints.map(\.id), [points[1].id, points[2].id])
    }

    func testTimepointMarkerPreviewRequiresAnExistingThumbnailFile() throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = VideoTimepointStore(root: root)
        let inserted = try store.add(key: "video", time: 12, allowed: true).point
        try store.attachThumbnail(Data([1, 2, 3]), pointID: inserted.id, key: "video")
        let point = try XCTUnwrap(store.points(key: "video", allowed: true).first)

        XCTAssertNotNil(store.existingThumbnailURL(point: point, key: "video", allowed: true))
        let file = try XCTUnwrap(store.thumbnailURL(point: point, key: "video", allowed: true))
        try FileManager.default.removeItem(at: file)
        XCTAssertNil(store.existingThumbnailURL(point: point, key: "video", allowed: true))
    }

    func testDownloadMetricsUseRecentBytesForSpeedAndKnownTotalForPercentage() {
        var transfer = BrowserDownloadTransfer()
        transfer.update(receivedBytes: 0, totalBytes: 1_000, at: 0)
        XCTAssertNil(transfer.bytesPerSecond)
        transfer.update(receivedBytes: 200, totalBytes: 1_000, at: 1)
        XCTAssertEqual(transfer.bytesPerSecond ?? -1, 200, accuracy: 0.01)
        XCTAssertEqual(transfer.fractionCompleted ?? -1, 0.2, accuracy: 0.001)
        XCTAssertEqual(transfer.percentage, 20)
        transfer.update(receivedBytes: 600, totalBytes: 1_000, at: 2)
        XCTAssertEqual(transfer.bytesPerSecond ?? -1, 300, accuracy: 0.01)
        transfer.update(receivedBytes: 600, totalBytes: 1_000, at: 4)
        XCTAssertEqual(transfer.bytesPerSecond ?? -1, 0, accuracy: 0.01,
                       "A stalled transfer must not keep displaying the old speed")
    }

    func testUnknownDownloadSizeDoesNotInventAPercentageAndNewTransfersResetMetrics() {
        var transfer = BrowserDownloadTransfer()
        transfer.update(receivedBytes: 100, totalBytes: -1, at: 0)
        transfer.update(receivedBytes: 300, totalBytes: 0, at: 1)
        XCTAssertEqual(transfer.receivedBytes, 300)
        XCTAssertNil(transfer.totalBytes)
        XCTAssertNil(transfer.fractionCompleted)
        XCTAssertNil(transfer.percentage)
        XCTAssertEqual(transfer.bytesPerSecond ?? -1, 200, accuracy: 0.01)
        transfer = BrowserDownloadTransfer()
        XCTAssertEqual(transfer.receivedBytes, 0)
        XCTAssertNil(transfer.bytesPerSecond)
        transfer.update(receivedBytes: 150, totalBytes: 100, at: 10)
        XCTAssertEqual(transfer.percentage, 100)
        transfer.update(receivedBytes: 10, totalBytes: 100, at: 11)
        XCTAssertNil(transfer.bytesPerSecond, "A reset byte counter must not produce a negative rate")
        transfer.update(receivedBytes: 20, totalBytes: 100, at: 11)
        XCTAssertNil(transfer.bytesPerSecond, "Duplicate sample timestamps must not divide by zero")
        transfer.finish(receivedBytes: 20)
        XCTAssertEqual(transfer.totalBytes, 20)
        XCTAssertEqual(transfer.percentage, 100)
    }

    func testDownloadIntentDoesNotTurnOrdinaryPopupsIntoDownloads() {
        let download = URL(string: "https://cdn.example.com/download/480p?id=one")!
        XCTAssertFalse(BrowserDownloadPolicy.shouldStart(download, declaredDownload: false, linkActivated: true),
                       "A normal HTML download page must not be mistaken for a video file")
        XCTAssertFalse(BrowserDownloadPolicy.shouldStart(download, declaredDownload: false, linkActivated: false))
        XCTAssertTrue(BrowserDownloadPolicy.shouldStart(download, declaredDownload: false, linkActivated: false, recentDownloadGesture: true))
        XCTAssertTrue(BrowserDownloadPolicy.shouldStart(URL(string: "https://example.com/file.mp4?token=one")!, declaredDownload: false, linkActivated: true))
        XCTAssertTrue(BrowserDownloadPolicy.shouldStart(URL(string: "https://example.com/file")!, declaredDownload: true, linkActivated: false))
        XCTAssertFalse(BrowserDownloadPolicy.shouldStart(URL(string: "https://ads.example.com/landing")!, declaredDownload: false, linkActivated: true))
        XCTAssertFalse(BrowserDownloadPolicy.shouldStart(URL(string: "http://example.com/download.mp4")!, declaredDownload: true, linkActivated: true))
    }

    #if canImport(UIKit)
    func testNewTabFeedbackOnlyChangesWhenANewTabIsActuallyCreated() throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let tabs = BrowserTabsModel(store: BrowserStore(fileURL: folder.appendingPathComponent("library.json")),
                                    session: BrowserTabSession(fileURL: folder.appendingPathComponent("tabs.json")))
        tabs.setActive(true)
        XCTAssertNil(tabs.newTabID)
        XCTAssertTrue(tabs.canAddTab)
        tabs.add()
        XCTAssertEqual(tabs.newTabID, tabs.session.selectedID)
        XCTAssertTrue(try XCTUnwrap(tabs.current).showingHome)
        for _ in 0..<8 { tabs.add() }
        XCTAssertFalse(tabs.canAddTab)
        let selected = tabs.session.selectedID
        let feedback = tabs.newTabID
        tabs.add()
        XCTAssertEqual(tabs.session.tabs.count, 10)
        XCTAssertEqual(tabs.session.selectedID, selected)
        XCTAssertEqual(tabs.newTabID, feedback)
        tabs.setActive(false)
    }
    #endif

    func testDownloadedFilenameRejectsHTMLAndNormalizesOnlyMP4Responses() {
        let url = URL(string: "https://cdn.example.com/download")!
        let mp4 = URLResponse(url: url, mimeType: "video/mp4", expectedContentLength: 100, textEncodingName: nil)
        XCTAssertEqual(BrowserDownloadPolicy.filename(response: mp4, suggestedFilename: "../../clip.mp4"), "clip.mp4")
        XCTAssertEqual(BrowserDownloadPolicy.filename(response: mp4, suggestedFilename: "480p"), "480p.mp4")
        let html = URLResponse(url: url, mimeType: "text/html", expectedContentLength: 100, textEncodingName: nil)
        XCTAssertNil(BrowserDownloadPolicy.filename(response: html, suggestedFilename: "clip.mp4"))
        let binary = URLResponse(url: url, mimeType: "application/octet-stream", expectedContentLength: 100, textEncodingName: nil)
        XCTAssertEqual(BrowserDownloadPolicy.filename(response: binary, suggestedFilename: "clip.mp4"), "clip.mp4")
        XCTAssertNil(BrowserDownloadPolicy.filename(response: binary, suggestedFilename: "setup.zip"))
        let failure = HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: ["Content-Type": "video/mp4"])!
        XCTAssertNil(BrowserDownloadPolicy.filename(response: failure, suggestedFilename: "clip.mp4"))
    }

    func testCompletedDownloadMovesIntoOrdinaryLibraryWithoutOverwritingOrKeepingASecondCopy() async throws {
        try await withStore { directory, incoming, store in
            let original = directory.appendingPathComponent("clip.mp4")
            try Data("original".utf8).write(to: original)
            let downloaded = incoming.appendingPathComponent("payload.mp4")
            try Data("downloaded".utf8).write(to: downloaded)
            let saved = try await store.importDownloadedVideo(from: downloaded, filename: "clip.mp4")
            XCTAssertEqual(saved.url.lastPathComponent, "clip (1).mp4")
            XCTAssertFalse(saved.isPrivate)
            XCTAssertFalse(FileManager.default.fileExists(atPath: downloaded.path))
            XCTAssertEqual(try Data(contentsOf: original), Data("original".utf8))
            XCTAssertEqual(try Data(contentsOf: saved.url), Data("downloaded".utf8))
            let videos = try await store.scan()
            XCTAssertEqual(videos.count, 2)
        }
    }

    func testCompletedDownloadRejectsUnsafeNamesAndRetainsStagingOnPublishFailure() async throws {
        try await withStore { directory, incoming, store in
            let downloaded = incoming.appendingPathComponent("payload.mp4")
            try Data("downloaded".utf8).write(to: downloaded)
            for name in ["../escape.mp4", ".hidden.mp4", "file.mov"] {
                do { _ = try await store.importDownloadedVideo(from: downloaded, filename: name); XCTFail("Unsafe name accepted") }
                catch { XCTAssertTrue(FileManager.default.fileExists(atPath: downloaded.path)) }
            }
            let blockedDirectory = incoming.appendingPathComponent("not-a-directory")
            try Data().write(to: blockedDirectory)
            let blocked = VideoFileStore(directory: blockedDirectory)
            do { _ = try await blocked.importDownloadedVideo(from: downloaded, filename: "clip.mp4"); XCTFail("Publication should fail") }
            catch { XCTAssertTrue(FileManager.default.fileExists(atPath: downloaded.path)) }
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        }
    }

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
        XCTAssertFalse(playback.isPlaying)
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
        playback.play()
        playback.beginScrubbing()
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

    func testQualityOptionsMergeSameResolutionAndPreferTheCurrentConcreteSource() {
        let current = URL(string: "https://cdn.example.test/current.mp4")!
        let fixed = URL(string: "https://cdn.example.test/1080.mp4")!
        let values = [WebVideoQuality(url: current, height: nil), WebVideoQuality(url: current, height: 480),
            WebVideoQuality(url: URL(string: "https://cdn.example.test/1080.m3u8")!, height: 1080),
            WebVideoQuality(url: fixed, height: 1080),
            WebVideoQuality(url: URL(string: "https://cdn.example.test/480.m3u8")!, height: 480)]
        let choices = WebVideoQuality.available(values, current: current)
        XCTAssertEqual(choices.map(\.label), ["1080p", "480p"])
        XCTAssertEqual(choices.first { $0.height == 1080 }?.url, fixed, "Prefer a fixed MP4 over an adaptive playlist for an exact resolution")
        XCTAssertEqual(choices.first { $0.height == 480 }?.url, current)
    }

    func testCurrentHLSRemainsAutomaticInsteadOfMasqueradingAsTheSameFixedMP4Quality() {
        let current = URL(string: "https://cdn.example.test/master.m3u8")!
        let fixed = URL(string: "https://cdn.example.test/1080.mp4")!
        let choices = WebVideoQuality.available([WebVideoQuality(url: current, height: 1080), WebVideoQuality(url: fixed, height: 1080)], current: current)
        XCTAssertEqual(choices.map(\.label), ["自动", "1080p"])
        XCTAssertEqual(choices.first { $0.height == 1080 }?.url, fixed)
    }

    func testActualCurrentResolutionMergesTheUnlabelledSourceIntoItsQuality() {
        let current = URL(string: "https://cdn.example.test/current.mp4")!
        let choices = WebVideoQuality.available([
            WebVideoQuality(url: current, height: nil),
            WebVideoQuality(url: URL(string: "https://cdn.example.test/720.m3u8")!, height: 720),
            WebVideoQuality(url: URL(string: "https://cdn.example.test/1080.mp4")!, height: 1080)
        ], current: current, currentHeight: 720)
        XCTAssertEqual(choices.map(\.label), ["1080p", "720p"])
        XCTAssertEqual(choices.first { $0.height == 720 }?.url, current)
    }

    func testVideoAnalysisFiltersOnlyKnownDurationsBelowTenSeconds() {
        func clip(_ id: String, duration: Double) -> WebVideoCandidate {
            WebVideoCandidate(documentID: "page", elementID: id, src: "https://example.com/\(id).mp4",
                title: id, currentTime: 0, duration: duration, paused: true, area: 100,
                protected: false, userInitiated: false, event: "candidate", analysisPhase: .unknown)
        }
        let result = WebVideoAnalysis.visibleVideos([clip("short", duration: 9.99), clip("ten", duration: 10),
            clip("unknown", duration: 0), clip("long", duration: 100)])
        XCTAssertEqual(result.map(\.elementID), ["ten", "unknown", "long"])

        let custom = WebVideoAnalysis.visibleVideos([clip("short", duration: 29.9), clip("thirty", duration: 30),
            clip("unknown", duration: 0), clip("long", duration: 100)], minimumDuration: 30)
        XCTAssertEqual(custom.map(\.elementID), ["thirty", "unknown", "long"])

        let unfiltered = WebVideoAnalysis.visibleVideos([clip("short", duration: 2), clip("unknown", duration: 0)],
            minimumDuration: 0)
        XCTAssertEqual(unfiltered.map(\.elementID), ["short", "unknown"])
    }

    func testBrowserStorePersistsMinimumAnalysisDurationAcrossReload() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("library.json")

        let store = BrowserStore(fileURL: file)
        XCTAssertEqual(store.minimumAnalysisDurationSeconds, 10)

        try store.setMinimumAnalysisDurationSeconds(45)
        XCTAssertEqual(BrowserStore(fileURL: file).minimumAnalysisDurationSeconds, 45)

        try store.setMinimumAnalysisDurationSeconds(-5)
        XCTAssertEqual(BrowserStore(fileURL: file).minimumAnalysisDurationSeconds, 0)
    }

    func testNativeVideoSelectionUsesTheExplicitTargetAndRejectsKnownAds() {
        func candidate(_ id: String, phase: WebVideoPhase, interaction: Double, area: Double = 100,
                       paused: Bool = false) -> WebVideoCandidate {
            var value = WebVideoCandidate(documentID: "page", elementID: id, src: "https://example.com/" + id + ".mp4",
                title: id, currentTime: 2, duration: 100, paused: paused, area: area,
                protected: false, userInitiated: interaction > 0, event: "candidate")
            value.phase = phase
            value.interactionAt = interaction
            return value
        }
        let autoplayAd = candidate("ad", phase: .advertisement, interaction: 0, area: 90000)
        let main = candidate("main", phase: .content, interaction: 10, area: 1000, paused: true)
        XCTAssertEqual(WebVideoSelection.select([autoplayAd, main]), .ready(main))
        XCTAssertEqual(WebVideoSelection.select([candidate("main", phase: .content, interaction: 0)]), .uncertain)
        let normal = candidate("main", phase: .unknown, interaction: 10)
        XCTAssertEqual(WebVideoSelection.select([normal, autoplayAd]), .ready(normal))
        XCTAssertEqual(WebVideoSelection.select([candidate("main", phase: .awaitingContent, interaction: 10)]), .waiting)
        XCTAssertEqual(WebVideoSelection.select([main, candidate("new-ad", phase: .advertisement, interaction: 20)]), .advertisement)
        XCTAssertEqual(WebVideoSelection.select([main, candidate("hidden", phase: .content, interaction: 30, area: 0)]), .ready(main))
        XCTAssertEqual(WebVideoSelection.select([main, candidate("ambiguous", phase: .content, interaction: 10)]), .uncertain)
    }

    func testExplicitNormalVideoWithoutAdMetadataCanStillUseNativePlayback() {
        var normal = WebVideoCandidate(documentID: "normal-page", elementID: "main", src: "https://example.com/main.mp4",
            title: "Ordinary player", currentTime: 120, duration: 600, paused: false, area: 320 * 180,
            protected: false, userInitiated: true, event: "candidate")
        normal.interactionAt = 10
        normal.phase = .unknown
        XCTAssertEqual(WebVideoSelection.select([normal]), .ready(normal),
                       "Missing player-specific metadata must not prevent playback of an explicitly chosen normal video")
    }

    func testClickedSearchLinksAndTheirRedirectsAreAllowedButUnsolicitedPopupsAreNot() {
        let search = URL(string: "https://www.google.com/search?q=video")!
        let target = URL(string: "https://video.example/watch")!
        XCTAssertFalse(BrowserNavigationPolicy.requiresApproval(target, from: search,
            isMainFrame: true, isNewWindow: false, userInitiated: true))
        XCTAssertFalse(BrowserNavigationPolicy.requiresApproval(target, from: search,
            isMainFrame: true, isNewWindow: true, userInitiated: true))
        XCTAssertFalse(BrowserNavigationPolicy.requiresApproval(target, from: search,
            isMainFrame: true, isNewWindow: false, followsApprovedNavigation: true))
        XCTAssertTrue(BrowserNavigationPolicy.requiresApproval(target, from: search,
            isMainFrame: true, isNewWindow: true, followsApprovedNavigation: true))
        XCTAssertTrue(BrowserNavigationPolicy.requiresApproval(target, from: search,
            isMainFrame: true, isNewWindow: false))
    }

    func testTabPreviewsSurviveRestartAndMemoryReleaseButNotNavigationOrClose() throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("tabs.json")
        let session = BrowserTabSession(fileURL: file)
        let id = session.selectedID
        let url = URL(string: "https://example.test/one")!
        session.update(id: id, url: url, title: "One")
        let bytes = Data([1, 2, 3])
        try session.savePreview(bytes, for: id, url: url)
        session.releaseBackgroundPages()
        let restored = BrowserTabSession(fileURL: file)
        XCTAssertEqual(restored.previewData(for: id), bytes)
        restored.update(id: id, url: URL(string: "https://example.test/two")!, title: "Two")
        try restored.savePreview(bytes, for: id, url: url)
        XCTAssertNil(restored.previewData(for: id), "A late snapshot must not overwrite another page")
        restored.update(id: id, url: url, title: "One")
        try restored.savePreview(bytes, for: id, url: url)
        restored.close(id)
        XCTAssertNil(restored.previewData(for: id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Previews/" + id.uuidString + ".jpg").path))
    }

    func testWebpageCrossSiteAndPopupRequestsRequireApprovalWithoutBlockingPlayerFrames() throws {
        let page = URL(string: "https://www.example.co.uk/watch")!
        func blocked(_ target: String, main: Bool = true, popup: Bool = false) -> Bool {
            BrowserNavigationPolicy.requiresApproval(URL(string: target)!, from: page, isMainFrame: main, isNewWindow: popup)
        }
        XCTAssertFalse(blocked("https://m.example.co.uk/next"))
        XCTAssertTrue(blocked("https://ads.example.net/redirect"))
        XCTAssertTrue(blocked("https://www.example.co.uk/next", popup: true))
        XCTAssertTrue(blocked("https://ads.example.net/redirect", popup: true))
        XCTAssertFalse(blocked("https://ads.example.net/preroll", main: false))
        XCTAssertFalse(BrowserNavigationPolicy.requiresApproval(URL(string: "https://bob.github.io")!,
            from: URL(string: "https://alice.github.io")!, isMainFrame: false, isNewWindow: false))
        XCTAssertTrue(BrowserNavigationPolicy.requiresApproval(URL(string: "https://bob.github.io")!,
            from: URL(string: "https://alice.github.io")!, isMainFrame: true, isNewWindow: false))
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
    private func webAdContext() throws -> JSContext {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
        var messages=[], handlers={}, time=1000;
        Date.now=()=>++time;
        var crypto={randomUUID:()=> 'document'};
        var innerWidth=800, innerHeight=600;
        var setTimeout=()=>1;
        var MutationObserver=function(){this.observe=()=>{};};
        function URL(value){this.href=value;}
        function makeVideo(name, ad){
          const value={name,isConnected:true,currentSrc:'https://example.com/'+name+'.mp4',src:'',
            currentTime:10,duration:100,paused:false,readyState:4,played:{length:1},mediaKeys:null,ad,
            rect:{left:0,top:0,right:640,bottom:360,width:640,height:360},
            getBoundingClientRect(){return this.rect;},
            getAttribute(key){return key==='data-nagi-player-phase'?'content':key==='data-nagi-phase-source'?this.currentSrc:null;},
            closest(selector){return selector.includes('[data-ad-slot]')?(this.ad?this:null):this.root;},
            addEventListener(){},play(){return Promise.resolve();}};
          value.root={current:value,querySelectorAll(selector){return selector==='video'?[this.current]:[];}};
          return value;
        }
        var main=makeVideo('main',false), ad=makeVideo('ad',true), videoList=[main,ad];
        var document={title:'Fixture',baseURI:'https://example.com/',
          querySelectorAll:selector=>selector==='video'?videoList:[],
          addEventListener:(name,fn)=>{handlers[name]=fn;}};
        var window={webkit:{messageHandlers:{nagiVideo:{postMessage:value=>messages.push(value)}}}};
        """)
        context.evaluateScript(WebVideoScript.source)
        XCTAssertNil(context.exception)
        return context
    }

    func testWebAdDetectionNeedsTrustedPlayerInteractionAndDoesNotTrustPlayEvents() throws {
        let context = try webAdContext()
        XCTAssertEqual(context.evaluateScript("__nagiVideo.state('v1').userInitiated")?.toBool(), false)
        context.evaluateScript("handlers.pointerdown({isTrusted:false,target:main});")
        XCTAssertEqual(context.evaluateScript("__nagiVideo.state('v1').userInitiated")?.toBool(), false)
        context.evaluateScript("handlers.pointerdown({isTrusted:true,target:main});")
        XCTAssertEqual(context.evaluateScript("__nagiVideo.state('v1').userInitiated")?.toBool(), true)
        XCTAssertEqual(context.evaluateScript("__nagiVideo.state('v1').phase")?.toString(), "content")
        XCTAssertEqual(context.evaluateScript("__nagiVideo.state('v2').phase")?.toString(), "advertisement")
        XCTAssertEqual(context.evaluateScript("__nagiVideo.state('v2').userInitiated")?.toBool(), false)
        XCTAssertNil(context.exception)
    }

    func testCustomOverlayClickFindsTheVideoUnderItsActualPosition() throws {
        let context = try webAdContext()
        context.evaluateScript("""
        main.closest=()=>null;main.getAttribute=()=>null;
        ad.rect={left:700,top:0,right:1000,bottom:180,width:300,height:180};
        const overlay={closest:()=>null};
        handlers.pointerdown({isTrusted:true,target:overlay,clientX:100,clientY:100});
        """)
        XCTAssertEqual(context.evaluateScript("__nagiVideo.state('v1').userInitiated")?.toBool(), true)
        XCTAssertEqual(context.evaluateScript("__nagiVideo.state('v1').phase")?.toString(), "unknown")
        XCTAssertEqual(context.evaluateScript("__nagiVideo.state('v2').userInitiated")?.toBool(), false)
        XCTAssertNil(context.exception)
    }

    func testOverlappingVideosDoNotTurnAnUnrelatedOverlayClickIntoAGuess() throws {
        let context = try webAdContext()
        context.evaluateScript("handlers.pointerdown({isTrusted:true,target:{closest:()=>null},clientX:100,clientY:100});")
        XCTAssertEqual(context.evaluateScript("__nagiVideo.state('v1').userInitiated")?.toBool(), false)
        XCTAssertEqual(context.evaluateScript("__nagiVideo.state('v2').userInitiated")?.toBool(), false)
        XCTAssertNil(context.exception)
    }

    func testWebPrerollSkipWaitsForAChangedReadyContentSource() throws {
        let context = try webAdContext()
        context.evaluateScript("handlers.pointerdown({isTrusted:true,target:ad});__nagiVideo.state('v2');ad.ad=false;")
        XCTAssertEqual(context.evaluateScript("__nagiVideo.state('v2').phase")?.toString(), "awaitingContent",
                       "Removing the ad UI while the same ad source remains must not allow takeover")
        context.evaluateScript("ad.currentSrc='https://example.com/real.mp4';ad.readyState=1;")
        XCTAssertEqual(context.evaluateScript("__nagiVideo.state('v2').phase")?.toString(), "awaitingContent")
        context.evaluateScript("ad.readyState=4;ad.played.length=1;")
        XCTAssertEqual(context.evaluateScript("__nagiVideo.state('v2').phase")?.toString(), "content")
        XCTAssertEqual(context.evaluateScript("__nagiVideo.state('v2').userInitiated")?.toBool(), true)
        context.evaluateScript("ad.ad=true;")
        XCTAssertEqual(context.evaluateScript("__nagiVideo.state('v2').phase")?.toString(), "advertisement",
                       "A midroll ad must invalidate an earlier content classification")
        XCTAssertNil(context.exception)
    }

    func testPrerollWaitingDoesNotMislabelThePausedContentSourceAsAnAd() throws {
        let context = try webAdContext()
        context.evaluateScript("main.ad=true;main.paused=true;__nagiVideo.state('v1');main.ad=false;")
        XCTAssertEqual(context.evaluateScript("__nagiVideo.state('v1').phase")?.toString(), "content")
        XCTAssertNil(context.exception)
    }

    func testSelectedPlayerSurvivesReplacingItsVideoElement() throws {
        let context = try webAdContext()
        context.evaluateScript("""
        handlers.pointerdown({isTrusted:true,target:main});
        const root=main.root;main.isConnected=false;
        const replacement=makeVideo('replacement',false);
        replacement.root=root;root.current=replacement;videoList=[replacement,ad];
        """)
        XCTAssertEqual(context.evaluateScript("__nagiVideo.snapshot().find(value=>value.src.includes('replacement')).userInitiated")?.toBool(), true)
        XCTAssertNil(context.exception)
    }

    func testExplicitVideoTargetSurvivesTheAutomaticScanLimit() throws {
        let context = try webAdContext()
        context.evaluateScript("""
        main.isConnected=false;ad.isConnected=false;
        videoList=Array.from({length:64},(_,index)=>makeVideo('ad'+index,true));
        main=makeVideo('chosen-main',false);videoList.push(main);
        __nagiVideo.snapshot();handlers.pointerdown({isTrusted:true,target:main});
        """)
        XCTAssertEqual(context.evaluateScript("__nagiVideo.snapshot()[0].src")?.toString(), "https://example.com/chosen-main.mp4")
        XCTAssertLessThanOrEqual(context.evaluateScript("__nagiVideo.snapshot().length")?.toInt32() ?? 100, 64)
        XCTAssertNil(context.exception)
    }

    func testWebCandidateSnapshotDropsRemovedVideosAndRefreshesVisibility() throws {
        let context = try webAdContext()
        context.evaluateScript("main.rect={left:10000,top:0,right:10640,bottom:360,width:640,height:360};")
        XCTAssertEqual(context.evaluateScript("__nagiVideo.state('v1').area")?.toDouble(), 0)
        context.evaluateScript("ad.isConnected=false;videoList=[main];__nagiVideo.snapshot();")
        XCTAssertEqual(context.evaluateScript("__nagiVideo.snapshot().length")?.toInt32(), 1)
        XCTAssertEqual(context.evaluateScript("messages.some(value=>value.elementID==='v2'&&value.removed)")?.toBool(), true)
        XCTAssertEqual(context.evaluateScript("__nagiVideo.restore('v1',80,true,'https://example.com/different.mp4')")?.toBool(), false)
        XCTAssertEqual(context.evaluateScript("main.currentTime")?.toDouble(), 10)
        XCTAssertNil(context.exception)
    }

    func testWebVideoEventsOnlyReportCandidatesWithoutAutomaticHandoff() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
            var messages = [], videoHandlers = {}, documentHandlers = {}, inlineWrites = 0;
            var innerWidth = 800, innerHeight = 600;
            var crypto = {randomUUID: () => 'document'};
            var performance = {now: () => 100};
            function URL(value) { this.href = value; }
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

    func testBrowserTabsRetainFourMostRecentlyVisitedPages() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = BrowserTabSession(fileURL: directory.appendingPathComponent("tabs.json"))
        let first = session.selectedID
        let second = try XCTUnwrap(session.add())
        let third = try XCTUnwrap(session.add())
        XCTAssertEqual(session.residentIDs, [third, second, first])
        session.select(first)
        XCTAssertEqual(session.residentIDs, [first, third, second])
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

    func testAllWebsiteWindowsRequireApprovalEvenFromTheSameSiteOrAnEmptyPage() {
        let page = URL(string: "https://example.com")!
        XCTAssertTrue(BrowserNavigationPolicy.requiresApproval(page, from: page, isMainFrame: true, isNewWindow: true))
        XCTAssertTrue(BrowserNavigationPolicy.requiresApproval(page, from: nil, isMainFrame: true, isNewWindow: true))
        XCTAssertTrue(BrowserNavigationPolicy.requiresApproval(page, from: page, isMainFrame: false, isNewWindow: true))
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
    private func waitForWebCondition(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("WebKit fixture did not reach the expected state")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    func testWebKitBlocksUnsolicitedNavigationAndApprovesInCurrentTab() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = BrowserStore(fileURL: directory.appendingPathComponent("library.json"))
        let browser = BrowserModel(store: store)
        defer { browser.dispose() }
        let page = URL(string: "https://example.test/watch")!
        browser.setActive(true)
        browser.prepareNewWindow(url: page)
        browser.webView.frame = CGRect(x: 0, y: 0, width: 400, height: 600)
        browser.webView.loadHTMLString("<html><body><p id='original'>Original page</p><video style='width:320px;height:180px' src='blob:https://example.test/fixture'></video></body></html>", baseURL: page)
        try await waitForWebCondition { browser.url == page && !browser.isLoading && browser.hasVideoCandidate }
        _ = try await browser.webView.callAsyncJavaScript("location.href = 'https://ads.other.test/landing';", arguments: [:], in: nil, contentWorld: .page)
        try await waitForWebCondition { browser.blockedNavigation != nil }
        XCTAssertEqual(browser.addressURL, page)
        XCTAssertTrue(browser.hasVideoCandidate, "Cancelling an ad navigation must not discard the old player's candidate")
        let retained = try await browser.webView.callAsyncJavaScript("return !!document.getElementById('original');", arguments: [:], in: nil, contentWorld: .page) as? Bool
        XCTAssertEqual(retained, true)
        browser.webView(browser.webView, didStartProvisionalNavigation: nil)
        XCTAssertTrue(browser.hasVideoCandidate, "Starting a provisional navigation must preserve the committed player's candidate until commit")
        XCTAssertEqual(browser.addressURL, page)
        let blocked = try XCTUnwrap(browser.blockedNavigation)
        var openings = 0
        browser.onNewWindow = { _, _ in openings += 1; return nil }
        browser.openBlockedNavigation(blocked.id)
        browser.openBlockedNavigation(blocked.id)
        XCTAssertEqual(openings, 0)
        XCTAssertNil(browser.blockedNavigation)
        XCTAssertEqual(browser.addressURL, blocked.url)
    }

    func testWebKitPlayerPhaseBridgeWaitsForPrerollSourceToChange() async throws {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(TestWebMessageSink(), contentWorld: .defaultClient, name: "nagiVideo")
        configuration.userContentController.addUserScript(WKUserScript(source: WebVideoScript.playerPhaseSource,
            injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        configuration.userContentController.addUserScript(WKUserScript(source: WebVideoScript.source,
            injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 600), configuration: configuration)
        let page = URL(string: "https://example.test/watch")!
        webView.loadHTMLString("""
        <html><body data-phase="advertisement" data-source="https://media.example.test/ad.mp4">
          <div id="player" class="video-js"><video id="video" style="width:320px;height:180px"></video></div>
          <script>
          Object.defineProperty(document.getElementById('video'),'currentSrc',{get:()=>document.body.dataset.source});
          window.videojs={getPlayer:()=>({ads:{isInAdMode:()=>document.body.dataset.phase==='advertisement'}})};
          </script>
        </body></html>
        """, baseURL: page)
        try await waitForWebCondition { !webView.isLoading && webView.url != nil }
        // Only media properties are stubbed; DOM, content worlds and bridge are real WebKit.
        _ = try await webView.callAsyncJavaScript("""
        const video = document.getElementById('video');
        Object.defineProperties(video, {
          currentSrc:{get:()=>document.body.dataset.source}, readyState:{get:()=>4}, played:{get:()=>({length:1})}, paused:{get:()=>false}
        });
        return globalThis.__nagiVideo.snapshot();
        """, arguments: [:], in: nil, contentWorld: .defaultClient)
        func phase() async throws -> String? {
            _ = try await webView.callAsyncJavaScript("globalThis.__nagiPlayerPhase.refresh();", arguments: [:], in: nil, contentWorld: .page)
            return try await webView.callAsyncJavaScript("return globalThis.__nagiVideo.snapshot()[0]?.phase;", arguments: [:], in: nil, contentWorld: .defaultClient) as? String
        }
        let ad = try await phase()
        XCTAssertEqual(ad, "advertisement")
        _ = try await webView.callAsyncJavaScript("document.body.dataset.phase='content';", arguments: [:], in: nil, contentWorld: .page)
        let notYetChanged = try await phase()
        XCTAssertEqual(notYetChanged, "awaitingContent")
        _ = try await webView.callAsyncJavaScript("document.body.dataset.source='https://media.example.test/main.mp4';", arguments: [:], in: nil, contentWorld: .page)
        let main = try await phase()
        XCTAssertEqual(main, "content")
        webView.stopLoading()
    }

    func testWebKitQualityChoicesStayBoundToTheExactPlayerSource() async throws {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(TestWebMessageSink(), contentWorld: .defaultClient, name: "nagiVideo")
        configuration.userContentController.addUserScript(WKUserScript(source: WebVideoScript.playerPhaseSource,
            injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        configuration.userContentController.addUserScript(WKUserScript(source: WebVideoScript.source,
            injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 600), configuration: configuration)
        defer { webView.stopLoading() }
        webView.loadHTMLString("""
        <html><body><div id="main-player" class="video-js"><video id="main" preload="none" src="https://media.example.test/240.mp4"></video></div>
        <div id="ad-player" class="video-js"><video id="ad" preload="none" src="https://ads.example.test/ad.mp4"></video></div>
        <script>
        window.stream_data={'240p':['https://media.example.test/240.mp4'],'720p':['https://media.example.test/720.mp4']};
        window.videojs={getPlayer:id=>id==='main-player'?{
          currentSource:()=>({src:'https://media.example.test/240.mp4'}),
          EPvideo:{getSettings:()=>({sources:[{src:'https://media.example.test/240.mp4',labelShort:'240p'},
            {src:'https://media.example.test/480.mp4',labelShort:'480p'}]})}
        }: {currentSource:()=>({src:'https://ads.example.test/ad.mp4'})}};
        </script></body></html>
        """, baseURL: URL(string: "https://example.test/watch")!)
        try await waitForWebCondition { !webView.isLoading && webView.url != nil }
        _ = try await webView.callAsyncJavaScript("globalThis.__nagiPlayerPhase.refresh();", arguments: [:], in: nil, contentWorld: .page)
        let result = try await webView.callAsyncJavaScript("""
        return globalThis.__nagiVideo.snapshot().map(v=>({src:v.src, qualities:v.qualities ?? [], primary:v.declaredMainSource ?? false}));
        """, arguments: [:], in: nil, contentWorld: .defaultClient) as? [[String: Any]]
        let main = result?.first { ($0["src"] as? String)?.contains("240.mp4") == true }
        let options = main?["qualities"] as? [[String: Any]] ?? []
        XCTAssertEqual(Set(options.compactMap { $0["height"] as? Int }), [240, 480, 720])
        let ad = result?.first { ($0["src"] as? String)?.contains("ad.mp4") == true }
        XCTAssertTrue((ad?["qualities"] as? [[String: Any]] ?? []).isEmpty, "Ads must never borrow the main video's quality family")
        XCTAssertEqual(main?["primary"] as? Bool, true)
        XCTAssertEqual(ad?["primary"] as? Bool, false, "An ad must never acquire the main video's refresh identity")
    }

    func testWebKitAnalysisFindsUnplayedSourceWithoutStartingTheVideo() async throws {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(TestWebMessageSink(), contentWorld: .defaultClient, name: "nagiVideo")
        configuration.userContentController.addUserScript(WKUserScript(source: WebVideoScript.source,
            injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 600), configuration: configuration)
        defer { webView.stopLoading() }
        webView.loadHTMLString("""
        <html><body><video id="main" preload="none" title="Main clip" poster="https://example.test/cover.jpg" style="width:320px;height:180px">
        <source src="https://media.example.test/main.mp4"></video></body></html>
        """, baseURL: URL(string: "https://example.test/watch")!)
        try await waitForWebCondition { !webView.isLoading && webView.url != nil }
        let result = try await webView.callAsyncJavaScript("""
        const video = document.getElementById('main');
        let plays = 0; video.play = () => { plays++; return Promise.resolve(); };
        Object.defineProperties(video, {currentSrc:{get:()=>''}, readyState:{get:()=>0}, played:{get:()=>({length:0})}});
        const candidate = globalThis.__nagiVideo.snapshot()[0];
        return {src:candidate.src, analysisPhase:candidate.analysisPhase ?? null, title:candidate.title,
                poster:candidate.poster ?? null, plays, userInitiated:candidate.userInitiated};
        """, arguments: [:], in: nil, contentWorld: .defaultClient) as? [String: Any]
        XCTAssertEqual(result?["src"] as? String, "https://media.example.test/main.mp4")
        XCTAssertEqual(result?["analysisPhase"] as? String, "unknown")
        XCTAssertEqual(result?["title"] as? String, "Main clip")
        XCTAssertEqual(result?["poster"] as? String, "https://example.test/cover.jpg")
        XCTAssertEqual(result?["plays"] as? Int, 0)
        XCTAssertEqual(result?["userInitiated"] as? Bool, false)
    }

    private func analysisFixture(load: @escaping @MainActor (AVURLAsset) async throws -> (Bool, CMTime, Bool)) async throws -> BrowserModel {
        let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let browser = BrowserModel(store: BrowserStore(fileURL: directory.appendingPathComponent("browser.json")), loadVideoMetadata: load)
        browser.setActive(true)
        browser.prepareNewWindow(url: URL(string: "https://example.test/watch")!)
        browser.webView.frame = CGRect(x: 0, y: 0, width: 400, height: 600)
        browser.webView.loadHTMLString("""
        <html><body><div class="video-js">
        <video id="main" title="Same title" preload="none"><source src="https://media.example.test/a.mp4"></video>
        <video title="Duplicate" preload="none" src="https://media.example.test/a.mp4"></video></div>
        <video title="Same title" preload="none" src="https://media.example.test/b.mp4"></video>
        <div data-ad-slot="preroll"><video preload="none" src="https://media.example.test/ad.mp4"></video></div>
        <script>window.plays=0;HTMLMediaElement.prototype.play=()=>{window.plays++;return Promise.resolve();};</script>
        </body></html>
        """, baseURL: URL(string: "https://example.test/watch")!)
        try await waitForWebCondition { browser.url != nil && !browser.isLoading }
        browser.openVideoAnalysis()
        try await waitForWebCondition { browser.videoAnalysis?.isScanning == false }
        return browser
    }

    func testAnalysisSavesOnlyTheChosenUnplayedVideoWithoutOpeningAPlayer() async throws {
        var requests: [URL] = []
        let browser = try await analysisFixture { asset in
            requests.append(asset.url)
            return (true, CMTime(seconds: 100, preferredTimescale: 600), false)
        }
        defer { browser.dispose() }
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OnlineVideoStore(root: root)
        let videos = try XCTUnwrap(browser.videoAnalysis?.videos)
        XCTAssertEqual(videos.count, 2, "Hide known ads and collapse only proven same-player duplicates")
        XCTAssertEqual(Set(videos.map(\.src)).count, 2, "Equal titles in different players must not merge")
        XCTAssertTrue(requests.isEmpty, "Opening the list must not validate every video")
        let selected = try XCTUnwrap(videos.first { $0.src.hasSuffix("b.mp4") })
        XCTAssertFalse(selected.userInitiated)
        browser.selectAnalyzedVideo(selected.id, action: .save, store: store)
        try await waitForWebCondition { browser.videoAnalysis?.savedIDs.contains(selected.id) == true }
        XCTAssertEqual(requests.map(\.lastPathComponent), ["b.mp4"])
        XCTAssertEqual(store.items(privateSpace: false, unlocked: false).map(\.mediaURL), [selected.nativeURL!])
        XCTAssertEqual(store.items(privateSpace: false, unlocked: false).first?.duration, 100)
        XCTAssertNotNil(browser.videoAnalysis)
        XCTAssertNil(browser.nativeSession)
        let prompt = try XCTUnwrap(browser.savedVideoPrompt)
        let savedID = try XCTUnwrap(store.items(privateSpace: false, unlocked: false).first?.id)
        XCTAssertEqual(prompt.videoID, savedID)
        var requestedID: UUID?
        browser.onPlaySavedVideo = { requestedID = $0 }
        let plays = try await browser.webView.callAsyncJavaScript("return window.plays;", arguments: [:], in: nil, contentWorld: .page) as? Int
        XCTAssertEqual(plays, 0)
        browser.playSavedVideoPrompt(prompt.id)
        XCTAssertNil(browser.videoAnalysis)
        XCTAssertNil(requestedID, "Do not present playback over a dismissing sheet")
        browser.videoAnalysisDidDismiss()
        XCTAssertEqual(requestedID, savedID)
        requestedID = nil
        browser.playSavedVideoPrompt(prompt.id)
        browser.videoAnalysisDidDismiss()
        XCTAssertNil(requestedID, "A prompt may only start playback once")
    }

    func testAnalysisCanCancelAnExistingFavoriteIntoTrashWithoutPlayingIt() async throws {
        let browser = try await analysisFixture { _ in XCTFail("Cancelling a favorite must not load or play video metadata"); throw CancellationError() }
        defer { browser.dispose() }
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OnlineVideoStore(root: root)
        let analysis = try XCTUnwrap(browser.videoAnalysis)
        let candidates = analysis.videos
        let selected = try XCTUnwrap(candidates.first { $0.src.hasSuffix("b.mp4") })
        let other = try XCTUnwrap(candidates.first { $0.id != selected.id })
        let saved = try store.add(pageURL: analysis.pageURL, mediaURL: try XCTUnwrap(selected.nativeURL),
            cookieHost: "example.test", title: selected.title, duration: 100, position: 37,
            timepointKey: "selected-timepoints").video
        let retained = try store.add(pageURL: analysis.pageURL, mediaURL: try XCTUnwrap(other.nativeURL),
            cookieHost: "example.test", title: other.title, duration: 100, position: 12,
            timepointKey: "other-timepoints").video
        XCTAssertEqual(store.matching(page: analysis.pageURL, media: try XCTUnwrap(selected.nativeURL), unlocked: false)?.id, saved.id)

        browser.selectAnalyzedVideo(selected.id, action: .unsave, store: store)

        XCTAssertFalse(browser.videoAnalysis?.savedIDs.contains(selected.id) == true)
        XCTAssertEqual(Set(store.items(privateSpace: false, unlocked: false).map(\.id)), Set([retained.id]))
        XCTAssertEqual(store.trashItems(unlocked: true).map(\.id), [saved.id])
        XCTAssertNil(browser.videoAnalysis?.busyID)
        XCTAssertNil(browser.nativeSession)
        XCTAssertNil(browser.videoAnalysis?.errors[selected.id])
    }

    func testAnalysisPresentsTheChosenVideoOnlyAfterTheSheetDismisses() async throws {
        var requests: [URL] = []
        let browser = try await analysisFixture { asset in
            requests.append(asset.url)
            return (true, CMTime(seconds: 100, preferredTimescale: 600), false)
        }
        defer { browser.dispose() }
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OnlineVideoStore(root: root)
        let selected = try XCTUnwrap(browser.videoAnalysis?.videos.first { $0.src.hasSuffix("b.mp4") })
        browser.selectAnalyzedVideo(selected.id, action: .play, store: store)
        try await waitForWebCondition { browser.videoAnalysis == nil }
        XCTAssertNil(browser.nativeSession, "Do not present a player over a sheet that is still dismissing")
        browser.videoAnalysisDidDismiss()
        XCTAssertEqual(browser.nativeSession?.source.url, selected.nativeURL)
        XCTAssertEqual(requests, [selected.nativeURL!])
        XCTAssertTrue(store.items(privateSpace: false, unlocked: false).isEmpty)
        browser.recordNativeExit(position: 0, failed: false)
        browser.finishNativePlayback()
        XCTAssertNil(browser.nativeSession)
    }

    func testAnalysisDoesNotSaveALateResultAfterSwitchingAway() async throws {
        var reply: CheckedContinuation<(Bool, CMTime, Bool), Error>?
        let browser = try await analysisFixture { _ in
            try await withCheckedThrowingContinuation { reply = $0 }
        }
        defer { browser.dispose() }
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OnlineVideoStore(root: root)
        let selected = try XCTUnwrap(browser.videoAnalysis?.videos.first)
        browser.selectAnalyzedVideo(selected.id, action: .save, store: store)
        try await waitForWebCondition { reply != nil }
        browser.setActive(false)
        reply?.resume(returning: (true, CMTime(seconds: 100, preferredTimescale: 600), false))
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertNil(browser.videoAnalysis)
        XCTAssertNil(browser.nativeSession)
        XCTAssertTrue(store.items(privateSpace: false, unlocked: false).isEmpty)
        XCTAssertFalse(browser.isPreparingNativePlayback)
    }

    func testAnalysisRejectsAChangedSourceAfterValidation() async throws {
        var reply: CheckedContinuation<(Bool, CMTime, Bool), Error>?
        let browser = try await analysisFixture { _ in
            try await withCheckedThrowingContinuation { reply = $0 }
        }
        defer { browser.dispose() }
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OnlineVideoStore(root: root)
        let selected = try XCTUnwrap(browser.videoAnalysis?.videos.first { $0.src.hasSuffix("b.mp4") })
        browser.selectAnalyzedVideo(selected.id, action: .save, store: store)
        try await waitForWebCondition { reply != nil }
        _ = try await browser.webView.callAsyncJavaScript("document.querySelector('video[src$=\"b.mp4\"]').src='https://media.example.test/replaced.mp4';", arguments: [:], in: nil, contentWorld: .page)
        reply?.resume(returning: (true, CMTime(seconds: 100, preferredTimescale: 600), false))
        try await waitForWebCondition { browser.videoAnalysis?.errors[selected.id] != nil }
        XCTAssertTrue(store.items(privateSpace: false, unlocked: false).isEmpty)
        XCTAssertNil(browser.nativeSession)
    }

    func testAnalysisIncludesAnEmbeddedFrameWithoutPlayingItsVideo() async throws {
        let browser = try await analysisFixture { _ in XCTFail("Scanning must not load video metadata"); throw CancellationError() }
        defer { browser.dispose() }
        _ = try await browser.webView.callAsyncJavaScript("""
        await new Promise(resolve => {
          const frame=document.createElement('iframe');
          frame.onload=resolve;
          frame.srcdoc='<video title="Embedded clip" preload="none" src="https://media.example.test/embedded.mp4"></video>';
          document.body.appendChild(frame);
        });
        """, arguments: [:], in: nil, contentWorld: .page)
        browser.refreshVideoAnalysis()
        try await waitForWebCondition { browser.videoAnalysis?.isScanning == false }
        XCTAssertTrue(browser.videoAnalysis?.videos.contains { $0.src.hasSuffix("embedded.mp4") } == true)
    }

    func testAnalysisShowsValidationFailureAndNeverSavesAnUnavailableVideo() async throws {
        let browser = try await analysisFixture { _ in throw URLError(.badServerResponse) }
        defer { browser.dispose() }
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OnlineVideoStore(root: root)
        let selected = try XCTUnwrap(browser.videoAnalysis?.videos.first)
        browser.selectAnalyzedVideo(selected.id, action: .save, store: store)
        try await waitForWebCondition { browser.videoAnalysis?.errors[selected.id] != nil }
        XCTAssertNil(browser.videoAnalysis?.busyID)
        XCTAssertNil(browser.nativeSession)
        XCTAssertTrue(store.items(privateSpace: false, unlocked: false).isEmpty)
        browser.webView(browser.webView, didStartProvisionalNavigation: nil)
        XCTAssertNil(browser.videoAnalysis, "Navigation must invalidate the old page's results")
    }

    func testAnalysisDropsAnUnknownDurationThatValidatesBelowTenSeconds() async throws {
        let browser = try await analysisFixture { _ in (true, CMTime(seconds: 9.5, preferredTimescale: 600), false) }
        defer { browser.dispose() }
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OnlineVideoStore(root: root)
        let selected = try XCTUnwrap(browser.videoAnalysis?.videos.first)
        browser.selectAnalyzedVideo(selected.id, action: .save, store: store)
        try await waitForWebCondition { browser.videoAnalysis?.message != nil }
        XCTAssertFalse(browser.videoAnalysis?.videos.contains { $0.id == selected.id } == true)
        XCTAssertTrue(store.items(privateSpace: false, unlocked: false).isEmpty)
        XCTAssertNil(browser.nativeSession)
    }

    private func qualityFixture(height: @escaping @MainActor (AVURLAsset) async throws -> Int? = { _ in 720 },
                                load: @escaping @MainActor (AVURLAsset) async throws -> (Bool, CMTime, Bool)) -> (PlaybackModel, ControlledSeekPlayer, WebVideoQuality) {
        let low = WebVideoQuality(url: URL(string: "https://media.example.test/240.mp4")!, height: 240)
        let high = WebVideoQuality(url: URL(string: "https://media.example.test/720.mp4")!, height: 720)
        let asset = AVURLAsset(url: low.url)
        let source = PlaybackSource(webURL: low.url, title: "Quality fixture", asset: asset, startPosition: 42,
            savedTimepointKey: "stable-timepoints", qualities: [low, high])
        let player = ControlledSeekPlayer()
        player.replaceCurrentItem(with: ReadyQualityItem(asset: asset))
        let model = PlaybackModel(source: source, history: PlaybackHistory(), player: player,
            loadQualityMetadata: load, loadQualityHeight: height, makeQualityItem: { ReadyQualityItem(asset: $0) })
        model.isReady = true; model.duration = 100; model.position = 42; model.speed = 1.5
        return (model, player, high)
    }

    func testQualitySwitchPreservesPositionSpeedPauseAndLogicalVideoIdentity() async throws {
        for playing in [true, false] {
            let (model, player, high) = qualityFixture { _ in (true, CMTime(seconds: 100, preferredTimescale: 600), false) }
            player.rate = playing ? 1.5 : 0; model.isPlaying = playing
            let original = model.source.url
            model.switchQuality(high)
            try await waitForWebCondition { player.requestedTime != nil }
            XCTAssertEqual(player.requestedTime?.seconds, 42)
            player.completeSeek(true)
            try await waitForWebCondition { !model.isSwitchingQuality }
            XCTAssertEqual(model.activeQualityURL, high.url)
            XCTAssertEqual(model.position, 42)
            XCTAssertEqual(model.duration, 100)
            XCTAssertEqual(player.rate, playing ? 1.5 : 0)
            XCTAssertEqual(model.source.url, original)
            XCTAssertEqual(model.source.savedTimepointKey, "stable-timepoints")
            XCTAssertNil(model.qualityError)
            model.stop()
        }
    }

    func testFailedQualityValidationLeavesTheOriginalVideoPlaying() async throws {
        let (model, player, high) = qualityFixture { _ in throw URLError(.badServerResponse) }
        player.rate = 1.5; model.isPlaying = true
        let original = player.currentItem
        model.switchQuality(WebVideoQuality(url: URL(string: "https://ads.example.test/foreign.mp4")!, height: 720))
        XCTAssertFalse(model.isSwitchingQuality, "Only variants in the selected video's quality family may be used")
        model.switchQuality(high)
        try await waitForWebCondition { model.qualityError != nil }
        XCTAssertTrue(player.currentItem === original)
        XCTAssertEqual(model.activeQualityURL, model.source.url)
        XCTAssertEqual(player.rate, 1.5)
        XCTAssertEqual(model.position, 42)
        XCTAssertNil(model.errorMessage)
        model.stop()
    }

    func testIncorrectlyLabelledQualityCannotChangeTheItemOrSelectedLabel() async throws {
        let (model, player, high) = qualityFixture(height: { _ in 480 }) { _ in
            (true, CMTime(seconds: 100, preferredTimescale: 600), false)
        }
        let original = player.currentItem
        player.rate = 1.5; model.isPlaying = true
        model.switchQuality(high)
        try await waitForWebCondition { model.qualityError != nil }
        XCTAssertTrue(player.currentItem === original)
        XCTAssertEqual(model.activeQualityURL, model.source.url)
        XCTAssertEqual(model.qualityLabel, "240p")
        XCTAssertEqual(player.rate, 1.5)
        model.stop()
    }

    func testQualitySwitchUsesTheLatestPositionAndPauseWhileLoading() async throws {
        var reply: CheckedContinuation<(Bool, CMTime, Bool), Error>?
        let (model, player, high) = qualityFixture { _ in try await withCheckedThrowingContinuation { reply = $0 } }
        player.rate = 1.5; model.isPlaying = true
        model.switchQuality(high)
        try await waitForWebCondition { reply != nil }
        model.position = 55
        model.pause()
        reply?.resume(returning: (true, CMTime(seconds: 100, preferredTimescale: 600), false))
        try await waitForWebCondition { player.requestedTime != nil }
        XCTAssertEqual(player.requestedTime?.seconds, 55)
        player.completeSeek(true)
        try await waitForWebCondition { !model.isSwitchingQuality }
        XCTAssertEqual(model.activeQualityURL, high.url)
        XCTAssertEqual(player.rate, 0)
        model.stop()
    }

    func testQualitySeekFailureRestoresTheOriginalItemAndPosition() async throws {
        let (model, player, high) = qualityFixture { _ in (true, CMTime(seconds: 100, preferredTimescale: 600), false) }
        player.rate = 1.5; model.isPlaying = true
        let original = player.currentItem
        model.switchQuality(high)
        try await waitForWebCondition { player.requestedTime != nil }
        XCTAssertFalse(player.currentItem === original)
        player.completeSeek(false)
        try await waitForWebCondition { model.qualityError != nil && !model.isSwitchingQuality }
        XCTAssertTrue(player.currentItem === original)
        XCTAssertEqual(model.activeQualityURL, model.source.url)
        XCTAssertEqual(player.requestedTime?.seconds, 42)
        player.completeSeek(true)
        try await waitForWebCondition { !model.isScrubbing }
        XCTAssertEqual(player.rate, 1.5)
        XCTAssertNil(model.errorMessage)
        model.stop()
    }

    func testQualitySwitchCannotReplaceThePlayerAfterBackgroundCancellation() async throws {
        var reply: CheckedContinuation<(Bool, CMTime, Bool), Error>?
        let (model, player, high) = qualityFixture { _ in try await withCheckedThrowingContinuation { reply = $0 } }
        let original = player.currentItem
        model.switchQuality(high)
        try await waitForWebCondition { reply != nil }
        model.isAppActive = false; model.pause()
        reply?.resume(returning: (true, CMTime(seconds: 100, preferredTimescale: 600), false))
        try await waitForWebCondition { !model.isSwitchingQuality }
        XCTAssertTrue(player.currentItem === original)
        XCTAssertEqual(model.activeQualityURL, model.source.url)
        XCTAssertEqual(player.rate, 0)
        model.stop()
    }

    func testBrowserToolbarsStayCollapsedUntilHomeAndResetForNewSession() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = BrowserStore(fileURL: directory.appendingPathComponent("library.json"))
        let browser = BrowserModel(store: store)
        defer { browser.dispose() }
        XCTAssertFalse(browser.toolbarsCollapsed)
        browser.toggleToolbars()
        XCTAssertFalse(browser.toolbarsCollapsed, "Home must always keep both bars visible")
        browser.open(URL(string: "https://example.com/one")!)
        browser.toggleToolbars()
        XCTAssertTrue(browser.toolbarsCollapsed)
        browser.open(URL(string: "https://example.com/two")!)
        browser.reload()
        browser.goBack()
        browser.goForward()
        XCTAssertTrue(browser.toolbarsCollapsed, "Navigation and refresh must preserve the user's choice")
        browser.toggleToolbars()
        XCTAssertFalse(browser.toolbarsCollapsed)
        browser.toggleToolbars()
        XCTAssertTrue(browser.toolbarsCollapsed)
        let newSession = BrowserModel(store: store)
        XCTAssertFalse(newSession.toolbarsCollapsed, "The collapsed state must not persist across launches")
        newSession.dispose()
        browser.goHome()
        XCTAssertFalse(browser.toolbarsCollapsed)
        browser.goBack()
        XCTAssertFalse(browser.toolbarsCollapsed, "Leaving home must start with visible toolbars")
    }

    func testLaunchHomeRetainsOldTabsAndSearchUsesANewTab() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = BrowserTabSession(fileURL: directory.appendingPathComponent("tabs.json"))
        let old = session.selectedID
        let oldURL = URL(string: "https://example.com/old")!
        session.update(id: old, url: oldURL, title: "Old")
        let tabs = BrowserTabsModel(session: session, startsAtHome: true)
        tabs.setActive(true)
        XCTAssertTrue(try XCTUnwrap(tabs.current).showingHome)
        XCTAssertEqual(session.tabs.first { $0.id == old }?.url, oldURL)
        tabs.openFromHome(URL(string: "https://example.com/new")!)
        XCTAssertFalse(tabs.launchHome)
        XCTAssertEqual(session.tabs.count, 2)
        XCTAssertEqual(session.tabs.first { $0.id == old }?.url, oldURL)
        tabs.setActive(false)
        tabs.setActive(true)
        XCTAssertFalse(try XCTUnwrap(tabs.current).showingHome)
    }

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
        tabs.add()
        XCTAssertEqual(tabs.pages.count, 4)
        tabs.add()
        XCTAssertEqual(tabs.pages.count, 4)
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
        XCTAssertNotEqual(tabs.session.selectedID, secondID)
        XCTAssertNil(tabs.pages[secondID])
        tabs.setActive(false)
    }

    func testOpeningOnlineFavoriteSourceCreatesForegroundTabAndKeepsCurrentTab() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let tabs = BrowserTabsModel(store: BrowserStore(fileURL: directory.appendingPathComponent("library.json")),
                                    session: BrowserTabSession(fileURL: directory.appendingPathComponent("tabs.json")))
        defer {
            tabs.setActive(false)
            for page in tabs.pages.values { page.dispose() }
        }
        tabs.setActive(true)
        let originalID = tabs.session.selectedID
        let originalPage = try XCTUnwrap(tabs.current)
        let video = OnlineVideo(
            id: UUID(), pageURL: URL(string: "https://example.com/watch")!,
            mediaURL: URL(string: "https://cdn.example.com/video.mp4")!,
            cookieHost: "example.com", title: "Test video", duration: 60, position: 0,
            createdAt: .now, timepointKey: UUID().uuidString
        )

        tabs.openOnlineSource(video)
        let firstSourceTabID = tabs.session.selectedID
        XCTAssertNotEqual(firstSourceTabID, originalID)
        XCTAssertEqual(tabs.session.tabs.count, 2)
        XCTAssertEqual(tabs.current?.addressURL, video.pageURL)
        XCTAssertEqual(tabs.current?.updatingOnlineVideoID, video.id)
        XCTAssertTrue(tabs.pages[originalID] === originalPage)
        XCTAssertTrue(originalPage.showingHome)

        tabs.openOnlineSource(video)
        XCTAssertEqual(tabs.session.tabs.count, 3)
        XCTAssertNotEqual(tabs.session.selectedID, firstSourceTabID)
        XCTAssertEqual(tabs.current?.addressURL, video.pageURL)
        XCTAssertEqual(tabs.session.tabs.first(where: { $0.id == firstSourceTabID })?.url, video.pageURL)
        XCTAssertNil(tabs.notice)
    }

    func testOpeningOnlineFavoriteSourceAtTabLimitEvictsOldestNoncurrentTab() throws {
        let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = BrowserTabSession(fileURL: directory.appendingPathComponent("tabs.json"))
        let tabs = BrowserTabsModel(store: BrowserStore(fileURL: directory.appendingPathComponent("library.json")),
                                    session: session)
        defer {
            tabs.setActive(false)
            for page in tabs.pages.values { page.dispose() }
        }
        tabs.setActive(true)
        let oldestID = session.selectedID
        for _ in 0..<9 { XCTAssertNotNil(session.add()) }
        let originalIDs = session.tabs.map(\.id)
        let currentID = session.selectedID
        let video = OnlineVideo(
            id: UUID(), pageURL: URL(string: "https://example.com/watch")!,
            mediaURL: URL(string: "https://cdn.example.com/video.mp4")!,
            cookieHost: "example.com", title: "Test video", duration: 60, position: 0,
            createdAt: .now, timepointKey: UUID().uuidString
        )

        tabs.openOnlineSource(video)

        let newTabID = try XCTUnwrap(tabs.newTabID)
        XCTAssertEqual(session.tabs.count, 10)
        XCTAssertEqual(session.tabs.map(\.id), Array(originalIDs.dropFirst()) + [newTabID])
        XCTAssertFalse(session.tabs.contains { $0.id == oldestID })
        XCTAssertTrue(session.tabs.contains { $0.id == currentID })
        XCTAssertNotNil(tabs.pages[currentID])
        XCTAssertEqual(session.selectedID, newTabID)
        XCTAssertEqual(tabs.current?.addressURL, video.pageURL)
        XCTAssertNil(tabs.notice)
    }
    #endif

    #if canImport(UIKit)
    func testTimepointTapSelectsMarkerButDraggingFromItStillScrubs() {
        let slider = ProgressSlider(frame: CGRect(x: 0, y: 0, width: 300, height: 28))
        slider.maximumValue = 100
        let point = VideoTimepoint(time: 50)
        slider.timepoints = [point]
        var selections: [[VideoTimepoint]] = []
        slider.onSelectTimepoints = { selections.append($0) }
        let events = SliderEditingEvents()
        slider.addTarget(events, action: #selector(SliderEditingEvents.begin), for: .editingDidBegin)
        slider.addTarget(events, action: #selector(SliderEditingEvents.changed), for: .valueChanged)
        slider.addTarget(events, action: #selector(SliderEditingEvents.end), for: .editingDidEnd)
        let touch = SliderTouch()
        touch.position = CGPoint(x: 150, y: 14)
        XCTAssertTrue(slider.beginTracking(touch, with: nil))
        slider.endTracking(touch, with: nil)
        XCTAssertEqual(selections, [[point]])
        XCTAssertTrue(events.values.isEmpty)

        XCTAssertTrue(slider.beginTracking(touch, with: nil))
        touch.position.x = 220
        XCTAssertTrue(slider.continueTracking(touch, with: nil))
        slider.endTracking(touch, with: nil)
        XCTAssertEqual(selections.count, 1)
        XCTAssertEqual(events.values.first, "begin")
        XCTAssertEqual(events.values.last, "end")
        XCTAssertEqual(slider.value, 100 * 70 / 269, accuracy: 3)
    }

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
        XCTAssertEqual(slider.value, 10, accuracy: 0.1)
        XCTAssertTrue(events.values.isEmpty)
        slider.endTracking(touch, with: nil)
        XCTAssertEqual(slider.value, 50, accuracy: 0.1)
        XCTAssertEqual(events.values, ["begin", "change", "end"])
    }

    func testProgressCanDragFromTrackAndClampAtBothEnds() {
        let slider = ProgressSlider(frame: CGRect(x: 0, y: 0, width: 300, height: 28))
        slider.minimumValue = 0
        slider.maximumValue = 100
        slider.value = 10
        let touch = SliderTouch()
        touch.position = CGPoint(x: 220, y: 14)
        XCTAssertTrue(slider.beginTracking(touch, with: nil))
        XCTAssertEqual(slider.value, 10)
        touch.position.x = 250
        XCTAssertTrue(slider.continueTracking(touch, with: nil))
        XCTAssertGreaterThan(slider.value, 19)
        XCTAssertLessThan(slider.value, 23)
        touch.position.x = 600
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
    nonisolated(unsafe) private var storedItem: AVPlayerItem?
    override var currentItem: AVPlayerItem? {
        stateLock.lock(); defer { stateLock.unlock() }; return storedItem
    }
    override func replaceCurrentItem(with item: AVPlayerItem?) {
        stateLock.lock(); storedItem = item; stateLock.unlock()
    }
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

private final class ReadyQualityItem: AVPlayerItem, @unchecked Sendable {
    override var status: AVPlayerItem.Status { .readyToPlay }
}

#if canImport(UIKit)
@MainActor
private final class TestWebMessageSink: NSObject, WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {}
}
#endif
