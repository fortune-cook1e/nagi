import XCTest
import WebKit
import UIKit
@testable import Nagi

@MainActor final class MangaTests: XCTestCase {
    func testPartialChapterMergeKeepsReadImageAndEarlierPages() throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MangaStore(root: root)
        let page = URL(string: "https://example.com/chapter")!
        let images = (1...4).map { URL(string: "https://example.com/\($0).jpg")! }
        let id = try store.save(page: page, book: "Book", title: "1", images: Array(images[1...2]))
        try store.progress(id, page: 2, mode: "scroll", unlocked: false)
        _ = try store.save(page: page, book: "Book", title: "1", images: Array(images[0...1]))
        _ = try store.save(page: page, book: "Book", title: "1", images: Array(images[2...3]))
        XCTAssertEqual(store.item(id, unlocked: false)?.images, images)
        XCTAssertEqual(store.item(id, unlocked: false)?.position, 3)
    }

    func testCollectorRemembersRemovedImagesAndResetsOnRouteChange() async throws {
        let config = WKWebViewConfiguration()
        config.userContentController.addUserScript(WKUserScript(source: MangaScanner.observerScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let view = WKWebView(frame: .zero, configuration: config)
        view.loadHTMLString("<main class='manga-reader'><h1>Book Chapter 1</h1><img data-page='1' data-src='https://example.com/1.jpg'></main>", baseURL: URL(string: "https://example.com/chapter")!)
        for _ in 0..<50 {
            if (try? await view.evaluateJavaScript("document.querySelectorAll('img').length")) as? Int == 1 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let first = try await MangaScanner.scan(view)
        XCTAssertEqual(first.images.map(\.lastPathComponent), ["1.jpg"])
        _ = try await view.evaluateJavaScript("document.querySelector('img').remove(); document.querySelector('main').insertAdjacentHTML('beforeend', '<img data-page=2 data-src=https://example.com/2.jpg>');")
        let next = try await MangaScanner.scan(view)
        XCTAssertEqual(next.images.map(\.lastPathComponent), ["1.jpg", "2.jpg"])
        XCTAssertTrue(next.incomplete)
        _ = try await view.evaluateJavaScript("document.querySelector('img').setAttribute('data-src', 'https://example.com/3.jpg'); document.querySelector('img').dataset.page = '3';")
        try await Task.sleep(for: .milliseconds(250))
        _ = try await view.evaluateJavaScript("document.querySelector('img').setAttribute('data-src', 'https://example.com/4.jpg'); document.querySelector('img').dataset.page = '4';")
        let observed = try await MangaScanner.scan(view)
        XCTAssertEqual(observed.images.map(\.lastPathComponent), ["1.jpg", "2.jpg", "3.jpg", "4.jpg"])
        _ = try await view.evaluateJavaScript("""
        const manifest = document.createElement('script');
        manifest.type = 'application/ld+json';
        manifest.textContent = JSON.stringify({'@type':'ImageGallery', mainEntityOfPage:location.href,
          image:[1,2,3,4].map(n => 'https://example.com/' + n + '.jpg')});
        document.head.append(manifest);
        """)
        let declared = try await MangaScanner.scan(view)
        XCTAssertFalse(declared.incomplete)
        XCTAssertEqual(declared.pageNumbers["https://example.com/1.jpg"], 0)
        _ = try await view.evaluateJavaScript("document.querySelector('script[type=\"application/ld+json\"]').remove();")
        let uncertain = try await MangaScanner.scan(view)
        XCTAssertTrue(uncertain.incomplete)
        let offset = try await view.evaluateJavaScript("window.scrollY") as? Int
        XCTAssertEqual(offset, 0)
        _ = try await view.evaluateJavaScript("history.pushState({}, '', '/other'); document.querySelector('img').remove();")
        let reset = try await MangaScanner.scan(view)
        XCTAssertTrue(reset.images.isEmpty)
    }

    func testOrdinaryUndoRestoresOnlyLastRemovalAndDoesNotExposePrivateItems() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root); CollectionUndo.shared.dismiss() }
        let store = MangaStore(root: root)
        let image = URL(string: "https://example.com/image.jpg")!
        let a = try store.save(page: URL(string: "https://example.com/1")!, book: "Book", title: "1", images: [image])
        let b = try store.save(page: URL(string: "https://example.com/2")!, book: "Book", title: "2", images: [image])
        try store.trash(a, unlocked: false)
        try store.trash(b, unlocked: false)
        try CollectionUndo.shared.undo()
        XCTAssertNil(store.item(a, unlocked: false))
        XCTAssertNotNil(store.item(b, unlocked: false))
        try store.move(b, privateSpace: true, unlocked: true)
        try store.trash(b, unlocked: true)
        XCTAssertNil(CollectionUndo.shared.id)
    }

    func testCompletionAndRecentReadingSurviveReload() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MangaStore(root: root)
        let id = try store.save(page: URL(string: "https://example.com/12")!, book: "Book", title: "12", images: [URL(string: "https://example.com/a.jpg")!])
        XCTAssertNil(store.item(id, unlocked: false)?.completedAt)
        try store.markRead(id, unlocked: false)
        try store.progress(id, page: 1, mode: "scroll", unlocked: false)
        let restored = MangaStore(root: root).item(id, unlocked: false)
        XCTAssertNotNil(restored?.completedAt)
        XCTAssertNotNil(restored?.lastReadAt)
        try store.move(id, privateSpace: true, unlocked: true)
        XCTAssertThrowsError(try store.markRead(id, unlocked: false))
    }

    func testUpdatePreservesProgressAndProtectionAndTrashRestoresOrdinary() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MangaStore(root: root)
        let page = URL(string: "https://example.com/a/12")!
        let images = (1...3).map { URL(string: "https://example.com/\($0).jpg")! }
        let id = try store.save(page: page, book: "A", title: "12", images: images)
        try store.progress(id, page: 2, mode: "rtl", unlocked: false)
        try store.move(id, privateSpace: true, unlocked: true)
        XCTAssertThrowsError(try store.save(page: page, book: "A", title: "12", images: images))
        XCTAssertTrue(store.items(privateSpace: true, unlocked: false).isEmpty)
        try store.trash(id, unlocked: true)
        XCTAssertTrue(store.trashItems(unlocked: false).isEmpty)
        try store.restore(id, unlocked: true)
        XCTAssertEqual(store.items(privateSpace: false, unlocked: false).first?.position, 2)
        XCTAssertEqual(store.items(privateSpace: false, unlocked: false).first?.mode, "rtl")
        XCTAssertEqual(try store.save(page: page, book: "A", title: "12", images: [images[0]]), id)
        XCTAssertEqual(store.records.first?.images.count, 3)
        XCTAssertEqual(MangaStore(root: root).records.first?.id, id)
    }
    func testCorruptMetadataIsPreserved() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("chapters.json")
        let bytes = Data("invalid".utf8)
        try bytes.write(to: file)
        let store = MangaStore(root: root)
        XCTAssertThrowsError(try store.save(page: URL(string: "https://example.com/12")!, book: "A", title: "12", images: [URL(string: "https://example.com/1.jpg")!]))
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }
    func testChapterDiscoveryPreservesPageOrderAndExcludesNavigationAndAds() async throws {
        let view = WKWebView()
        view.loadHTMLString("""
        <main class="chapter-content"><h1>A Chapter 12</h1>
        <nav><img src="https://example.com/logo.jpg"></nav>
        <img data-src="https://example.com/2.jpg">
        <aside><img src="https://example.com/ad.jpg"></aside>
        <img data-original="https://example.com/3.jpg">
        </main>
        """, baseURL: URL(string: "https://example.com/a/12")!)
        for _ in 0..<50 {
            if let ready = try? await view.evaluateJavaScript("document.querySelectorAll('main img').length"), (ready as? Int) == 4 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let result = try await MangaScanner.scan(view)
        XCTAssertEqual(result.images.map(\.lastPathComponent), ["2.jpg", "3.jpg"])
        XCTAssertEqual(result.book, "A")
        XCTAssertEqual(result.title, "Chapter 12")
        _ = try await view.evaluateJavaScript("document.querySelector('h1').textContent = 'Sea Letters'; document.title = 'Sea Letters | Demo'")
        let standalone = try await MangaScanner.scan(view)
        XCTAssertEqual(standalone.book, "Sea Letters")
        XCTAssertTrue(standalone.title.isEmpty)
        view.stopLoading()
    }
    func testExpiredTrashIsRemovedAndActiveChaptersRemain() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MangaStore(root: root)
        let id = try store.save(page: URL(string: "https://example.com/12")!, book: "A", title: "12", images: [URL(string: "https://example.com/a.jpg")!])
        try store.trash(id, unlocked: false)
        try store.cleanup(now: .now.addingTimeInterval(8 * 86400))
        XCTAssertTrue(store.records.isEmpty)
    }

    func testRecollectingTrashedChapterRestoresSameRecordWithOptionalTitle() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MangaStore(root: root)
        let page = URL(string: "https://example.com/12")!
        let images = [URL(string: "https://example.com/1.jpg")!]
        let id = try store.save(page: page, book: "A", title: "12", images: images)
        try store.progress(id, page: 1, mode: "rtl", unlocked: false)
        try store.move(id, privateSpace: true, unlocked: true)
        try store.trash(id, unlocked: true)
        XCTAssertEqual(try store.save(page: page, book: "A", title: "", images: images), id)
        XCTAssertEqual(store.records.count, 1)
        XCTAssertEqual(store.items(privateSpace: false, unlocked: false).first?.title, "")
        XCTAssertEqual(store.records.first?.mode, "rtl")
        XCTAssertTrue(store.trashItems(unlocked: true).isEmpty)
    }

    func testImageDecodingDownsamplesOffMainActorAndRejectsOversizeFiles() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 600)).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1200, height: 600))
        }
        try XCTUnwrap(image.jpegData(compressionQuality: 0.8)).write(to: file)
        let decoded = try await MangaImageLoader.shared.decode(file: file, limit: 240)
        XCTAssertEqual(decoded.width, 240)
        XCTAssertEqual(decoded.height, 120)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 25_000_001)
        try handle.close()
        do {
            _ = try await MangaImageLoader.shared.decode(file: file, limit: 240)
            XCTFail("Oversized images must be rejected")
        } catch { XCTAssertEqual((error as? URLError)?.code, .dataLengthExceedsMaximum) }
    }

    func testOfflineFilesSurviveTrashAndAreRemovedOnPermanentDeletion() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MangaStore(root: root)
        let page = URL(string: "https://example.com/12")!
        let image = URL(string: "https://example.com/1.jpg")!
        let id = try store.save(page: page, book: "A", title: "", images: [image])
        let file = store.offlineURL(image: image, source: page)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: file)
        try store.trash(id, unlocked: false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        try store.restore(id, unlocked: true)
        XCTAssertEqual(store.offlineCount(store.records[0]), 1)
        try store.trash(id, unlocked: false)
        try store.purge([id], unlocked: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testReadingLongImagesPreservesTheirWidthInsteadOfShrinkingToThumbnailHeight() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let source = UIGraphicsImageRenderer(size: CGSize(width: 640, height: 2560), format: format).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 640, height: 2560))
        }
        try XCTUnwrap(source.jpegData(compressionQuality: 0.9)).write(to: file)
        let decoded = try await MangaImageLoader.shared.decode(file: file, limit: 1800, reading: true)
        XCTAssertEqual(decoded.width, 640)
        XCTAssertEqual(decoded.height, 2560)
        let cover = try await MangaImageLoader.shared.decode(file: file, limit: 240)
        XCTAssertEqual(cover.height, 240)
        let shelf = try await MangaImageLoader.shared.decode(file: file, limit: 240, cover: true)
        XCTAssertEqual(shelf.width, 240)
        XCTAssertEqual(shelf.height, 320)
    }

    func testReadingCacheRetainsImageAndGeometryWhenPixelsAreEvicted() {
        let cache = MangaReadingCache()
        let image = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 400)).image { _ in }
        cache.insert(image, key: "chapter-page")
        XCTAssertNotNil(cache.image(key: "chapter-page"))
        XCTAssertEqual(cache.ratio(key: "chapter-page"), 0.25)
        cache.releaseImages()
        XCTAssertNil(cache.image(key: "chapter-page"))
        XCTAssertEqual(cache.ratio(key: "chapter-page"), 0.25)
    }

    func testObservingReadingProgressDoesNotCreateASeekCommand() {
        var navigation = MangaReadingNavigation(page: 1)
        navigation.observe(2)
        XCTAssertEqual(navigation.page, 2)
        XCTAssertNil(navigation.seekPage)
        navigation.seek(8)
        XCTAssertEqual(navigation.seekPage, 8)
        navigation.observe(3)
        XCTAssertEqual(navigation.seekPage, 8)
        XCTAssertEqual(navigation.page, 3)
    }

}
