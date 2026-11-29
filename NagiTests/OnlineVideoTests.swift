import XCTest
import AVFoundation
import WebKit
@testable import Nagi

@MainActor
final class OnlineVideoTests: XCTestCase {
    func testExplicitRetryTriesTheSavedAddressBeforeRequestingSourceRefresh() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OnlineVideoStore(root: root.appendingPathComponent("online"))
        let video = try add(store)
        let library = LibraryModel(directory: root, online: store)
        var attempts = 0
        library.playOnline(video.id, prepare: { _ in throw URLError(.badServerResponse) })
        try await waitForRefreshCondition { library.failedOnlineID != nil }
        XCTAssertNil(library.sourceRefreshRequest, "An ordinary first play still asks before refreshing")
        library.retryOnline(video.id, prepare: { id in
            XCTAssertEqual(id, video.id)
            attempts += 1
            throw URLError(.badServerResponse)
        })
        try await waitForRefreshCondition { library.sourceRefreshRequest != nil }
        XCTAssertEqual(attempts, 1)
        XCTAssertEqual(library.sourceRefreshRequest?.videoID, video.id)
        XCTAssertEqual(library.sourceRefreshRequest?.resumePlayback, true)
        XCTAssertNil(library.failedOnlineID)
        XCTAssertNil(library.onlineSession)
        XCTAssertEqual(store.item(video.id, unlocked: false), video)
        library.cancelSourceRefresh()
    }

    func testRetryThatStartsPlayingDoesNotRefreshOrKeepALatentRecovery() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OnlineVideoStore(root: root.appendingPathComponent("online"))
        let video = try add(store)
        let library = LibraryModel(directory: root, online: store)
        let source = PlaybackSource(webURL: video.mediaURL, title: video.title, asset: AVURLAsset(url: video.mediaURL),
            startPosition: video.position, pageURL: video.pageURL, savedVideoID: video.id, savedTimepointKey: video.timepointKey)
        library.retryOnline(video.id, prepare: { _ in source })
        try await waitForRefreshCondition { library.onlineSession != nil }
        XCTAssertNil(library.sourceRefreshRequest)
        XCTAssertEqual(library.recoveringOnlineID, video.id)
        library.markOnlinePlaybackStarted(video.id)
        XCTAssertNil(library.recoveringOnlineID)
        library.pendingOnlineFailureID = video.id
        library.finishOnlinePlaybackDismissal()
        XCTAssertEqual(library.failedOnlineID, video.id, "A later failure must ask again, not silently refresh forever")
        XCTAssertNil(library.sourceRefreshRequest)
    }

    func testRetryStartupFailureRefreshesOnlyAfterThePlayerDismisses() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OnlineVideoStore(root: root.appendingPathComponent("online"))
        let video = try add(store)
        let library = LibraryModel(directory: root, online: store)
        library.retryOnline(video.id, prepare: { _ in
            PlaybackSource(webURL: video.mediaURL, title: video.title, asset: AVURLAsset(url: video.mediaURL),
                startPosition: video.position, pageURL: video.pageURL, savedVideoID: video.id)
        })
        try await waitForRefreshCondition { library.onlineSession != nil }
        library.pendingOnlineFailureID = video.id
        XCTAssertNil(library.sourceRefreshRequest)
        library.onlineSession = nil
        library.finishOnlinePlaybackDismissal()
        XCTAssertEqual(library.sourceRefreshRequest?.videoID, video.id)
        XCTAssertEqual(library.sourceRefreshRequest?.resumePlayback, true)
        XCTAssertNil(library.pendingOnlineFailureID)
        XCTAssertNil(library.recoveringOnlineID)
        XCTAssertNil(library.failedOnlineID)
        library.cancelSourceRefresh()
    }

    func testCancelledRetryCannotRefreshAfterALateNetworkFailure() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OnlineVideoStore(root: root.appendingPathComponent("online"))
        let video = try add(store)
        let library = LibraryModel(directory: root, online: store)
        var pending: CheckedContinuation<PlaybackSource, Error>?
        library.retryOnline(video.id, prepare: { _ in
            try await withCheckedThrowingContinuation { pending = $0 }
        })
        try await waitForRefreshCondition { pending != nil }
        library.cancelOnlinePreparation()
        pending?.resume(throwing: URLError(.timedOut))
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertNil(library.sourceRefreshRequest)
        XCTAssertNil(library.failedOnlineID)
        XCTAssertNil(library.recoveringOnlineID)
        XCTAssertEqual(store.item(video.id, unlocked: false), video)
    }

    func testRefreshAutomaticallyUpdatesAndReturnsTheSavedPlaybackIdentity() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OnlineVideoStore(root: root.appendingPathComponent("online"))
        let video = try add(store)
        let tabs = BrowserTabsModel(store: BrowserStore(fileURL: root.appendingPathComponent("browser.json")),
            session: BrowserTabSession(fileURL: root.appendingPathComponent("tabs.json")))
        let ids = tabs.session.tabs.map(\.id)
        let refresh = OnlineSourceRefresh()
        var result: PlaybackSource?
        refresh.start(OnlineSourceRefreshRequest(videoID: video.id, resumePlayback: true), video: video, store: store,
            tabs: tabs, canAccess: { true }, onManual: { XCTFail("A proven valid source must complete automatically") },
            onFinish: { source, _ in result = source }, makePage: { _ in
                let page = BrowserModel(store: tabs.store, loadVideoMetadata: { _ in (true, CMTime(seconds: 120, preferredTimescale: 600), false) })
                page.setActive(true)
                return page
            }, openPage: { page, url in
                page.prepareNewWindow(url: url)
                page.webView.frame = CGRect(x: 0, y: 0, width: 390, height: 650)
                page.webView.configuration.userContentController.addUserScript(WKUserScript(source: """
                Object.defineProperty(document.querySelector('video'), 'duration', {get:()=>120});
                """, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
                page.webView.loadHTMLString("""
                <meta property="og:video" content="https://cdn.example.test/renewed.mp4">
                <video preload="none" src="https://cdn.example.test/renewed.mp4" style="width:320px;height:180px"></video>
                """, baseURL: url)
            })
        try await waitForRefreshCondition { result != nil }
        let source = try XCTUnwrap(result)
        XCTAssertEqual(source.savedVideoID, video.id)
        XCTAssertEqual(source.savedTimepointKey, video.timepointKey)
        XCTAssertEqual(source.startPosition, video.position)
        XCTAssertEqual(source.url.absoluteString, "https://cdn.example.test/renewed.mp4")
        XCTAssertNil(refresh.page)
        XCTAssertNil(refresh.request)
        XCTAssertEqual(tabs.session.tabs.map(\.id), ids, "Automatic refresh must not leave new tabs behind")
        XCTAssertEqual(store.items(privateSpace: false, unlocked: false).count, 1)
    }

    private func waitForRefreshCondition(_ condition: () -> Bool) async throws {
        for _ in 0..<150 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTFail("Refresh did not reach its expected state")
        throw CancellationError()
    }

    func testRefreshFallbackAtTabLimitKeepsTheCurrentTabAndEvictsOnlyTheOldestBackgroundTab() throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = BrowserTabSession(fileURL: root.appendingPathComponent("tabs.json"))
        for _ in 0..<9 { _ = session.add() }
        let old = session.tabs.map(\.id)
        let selected = session.selectedID
        let tabs = BrowserTabsModel(store: BrowserStore(fileURL: root.appendingPathComponent("browser.json")), session: session)
        let page = tabs.makeSourceRefreshPage()
        page.prepareNewWindow(url: URL(string: "https://example.com/watch")!)
        let id = try XCTUnwrap(tabs.adoptSourceRefreshPage(page))
        XCTAssertEqual(session.tabs.count, 10)
        XCTAssertEqual(session.tabs.map(\.id), Array(old.dropFirst()) + [id])
        XCTAssertTrue(session.tabs.contains { $0.id == selected })
        XCTAssertTrue(tabs.current === page)
        XCTAssertLessThanOrEqual(tabs.pages.count, 2)
        tabs.discardSourceRefreshPage(id)
        tabs.releaseSourceRefreshPage()
        tabs.pages.values.forEach { $0.dispose() }
    }

    func testRefreshDeadlineHandsTheSamePageToABoundedBrowserTabThenCancelsCleanly() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OnlineVideoStore(root: root.appendingPathComponent("online"))
        let video = try add(store)
        let tabs = BrowserTabsModel(store: BrowserStore(fileURL: root.appendingPathComponent("browser.json")),
            session: BrowserTabSession(fileURL: root.appendingPathComponent("tabs.json")))
        tabs.setActive(true)
        tabs.add(); tabs.add()
        let existingIDs = Set(tabs.session.tabs.map(\.id))
        let refresh = OnlineSourceRefresh()
        var manual = false
        var completed = false
        refresh.start(OnlineSourceRefreshRequest(videoID: video.id, resumePlayback: false), video: video, store: store,
            tabs: tabs, canAccess: { true }, onManual: { manual = true }, onFinish: { source, _ in
                XCTAssertNil(source); completed = true
            }, timeout: .milliseconds(20), openPage: { page, url in page.prepareNewWindow(url: url) })
        let originalPage = try XCTUnwrap(refresh.automaticPage)
        XCTAssertLessThanOrEqual(tabs.pages.count + 1, 2)
        try await waitForRefreshCondition { manual }
        XCTAssertTrue(tabs.current === originalPage)
        XCTAssertTrue(existingIDs.isSubset(of: Set(tabs.session.tabs.map(\.id))))
        XCTAssertLessThanOrEqual(tabs.pages.count, 2)
        XCTAssertNil(refresh.automaticPage)
        refresh.cancel()
        XCTAssertTrue(completed)
        XCTAssertEqual(Set(tabs.session.tabs.map(\.id)), existingIDs)
        XCTAssertNil(originalPage.onRefreshSource)
        XCTAssertEqual(store.item(video.id, unlocked: false), video)
        tabs.pages.values.forEach { $0.dispose() }
    }

    func testRefreshCancellationRejectsLateCallbacksAndNeverOpensAWebTab() throws {
        try withStore { store, root in
            let video = try add(store)
            let tabs = BrowserTabsModel(store: BrowserStore(fileURL: root.appendingPathComponent("browser.json")),
                session: BrowserTabSession(fileURL: root.appendingPathComponent("tabs.json")))
            tabs.setActive(true)
            let ids = tabs.session.tabs.map(\.id)
            let refresh = OnlineSourceRefresh()
            var access = true
            var completionCount = 0
            refresh.start(OnlineSourceRefreshRequest(videoID: video.id, resumePlayback: true), video: video, store: store,
                tabs: tabs, canAccess: { access }, onManual: { XCTFail("Cancelled work must not open the browser") },
                onFinish: { source, _ in XCTAssertNil(source); completionCount += 1 },
                openPage: { page, url in page.prepareNewWindow(url: url) })
            let lateCommit = try XCTUnwrap(refresh.page?.onRefreshSource)
            access = false
            refresh.validateAccess()
            let url = URL(string: "https://example.com/new.mp4")!
            let source = PlaybackSource(webURL: url, title: "New", asset: AVURLAsset(url: url), startPosition: 0, pageURL: video.pageURL)
            XCTAssertThrowsError(try lateCommit(source, 120))
            XCTAssertEqual(completionCount, 1)
            XCTAssertEqual(tabs.session.tabs.map(\.id), ids)
            XCTAssertNil(refresh.page)
            XCTAssertEqual(store.item(video.id, unlocked: false), video)
            tabs.pages.values.forEach { $0.dispose() }
        }
    }

    func testRefreshAnalysisCommitsWithoutNativePlaybackAndWaitsForManualSheetDismissal() async throws {
        for automatic in [true, false] {
            let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let store = OnlineVideoStore(root: root.appendingPathComponent("online"))
            let video = try add(store)
            let page = BrowserModel(store: BrowserStore(fileURL: root.appendingPathComponent("browser.json")),
                loadVideoMetadata: { _ in (true, CMTime(seconds: 120, preferredTimescale: 600), false) })
            defer { page.dispose() }
            page.setActive(true)
            page.sourceRefreshTitle = video.title
            page.sourceRefreshIsAutomatic = automatic
            let target = OnlineSourceRefreshTarget(video: video)
            var committed = false
            var finished = false
            page.onRefreshSource = { source, duration in
                _ = try target.commit(source: source, duration: duration, store: store, canAccess: { true })
                committed = true
            }
            page.onRefreshFinished = { finished = true }
            let destination = automatic ? video.pageURL : URL(string: "https://example.com/canonical-redirect")!
            page.webView.frame = CGRect(x: 0, y: 0, width: 390, height: 650)
            page.prepareNewWindow(url: destination)
            page.webView.loadHTMLString("""
            <html><head><meta property="og:video" content="https://cdn.example.test/fresh.mp4"></head>
            <body><video preload="none" src="https://cdn.example.test/fresh.mp4" style="width:320px;height:180px"></video></body></html>
            """, baseURL: destination)
            try await waitForRefreshCondition { !page.isLoading && page.url != nil }
            _ = try await page.webView.callAsyncJavaScript("Object.defineProperty(document.querySelector('video'), 'duration', {get:()=>120});", arguments: [:], in: nil, contentWorld: .defaultClient)
            page.openVideoAnalysis()
            try await waitForRefreshCondition { page.videoAnalysis?.isScanning == false }
            let candidate = try XCTUnwrap(page.videoAnalysis?.videos.first)
            XCTAssertTrue(candidate.declaredMainSource == true)
            if automatic { XCTAssertEqual(page.automaticRefreshCandidate(for: target)?.id, candidate.id) }
            page.selectAnalyzedVideo(candidate.id, action: .refresh, store: store)
            try await waitForRefreshCondition { committed }
            XCTAssertNil(page.nativeSession)
            if !automatic {
                XCTAssertFalse(finished)
                page.videoAnalysisDidDismiss()
            }
            XCTAssertTrue(finished)
            let updated = try XCTUnwrap(store.item(video.id, unlocked: false))
            XCTAssertEqual(updated.mediaURL.absoluteString, "https://cdn.example.test/fresh.mp4")
            XCTAssertEqual(updated.pageURL, destination)
            XCTAssertEqual(updated.position, video.position)
            XCTAssertEqual(store.items(privateSpace: false, unlocked: false).count, 1)
        }
    }

    private func refreshCandidate(_ suffix: String = "new", primary: Bool = true) -> WebVideoCandidate {
        var candidate = WebVideoCandidate(documentID: "doc", elementID: suffix,
            src: "https://cdn.example.com/\(suffix).mp4", title: "Clip", currentTime: 0, duration: 120,
            paused: true, area: 100, protected: false, userInitiated: false, event: "candidate")
        candidate.analysisPhase = .content
        candidate.declaredMainSource = primary
        return candidate
    }

    func testRefreshAutomaticallySelectsOnlyOneProvenMainVideoOnTheOriginalPage() throws {
        try withStore { store, _ in
            let original = try add(store)
            let target = OnlineSourceRefreshTarget(video: original)
            let main = refreshCandidate()
            var ad = refreshCandidate("ad")
            ad.analysisPhase = .advertisement
            XCTAssertEqual(target.automaticCandidate(in: [ad, main], pageURL: original.pageURL)?.id, main.id)
            XCTAssertNil(target.automaticCandidate(in: [refreshCandidate(primary: false)], pageURL: original.pageURL))
            XCTAssertNil(target.automaticCandidate(in: [main, refreshCandidate("other")], pageURL: original.pageURL))
            XCTAssertNil(target.automaticCandidate(in: [main, refreshCandidate("unproven", primary: false)], pageURL: original.pageURL))
            XCTAssertNil(target.automaticCandidate(in: [main], pageURL: URL(string: "https://example.com/another")!))
            var differentClip = main
            differentClip.duration = 500
            XCTAssertNil(target.automaticCandidate(in: [differentClip], pageURL: original.pageURL))
        }
    }

    func testRefreshUpdatesTheOriginalFavoriteWithoutLosingItsSavedState() throws {
        try withStore { store, root in
            let original = try add(store)
            try store.attachCover(Data([1, 2, 3]), id: original.id, unlocked: false)
            try store.move(original.id, unlocked: false)
            let before = try XCTUnwrap(store.item(original.id, unlocked: true))
            let target = OnlineSourceRefreshTarget(video: before)
            let url = URL(string: "https://cdn.example.com/new.mp4?signature=new")!
            let page = URL(string: "https://example.com/canonical-watch")!
            let source = PlaybackSource(webURL: url, title: "Fresh title", asset: AVURLAsset(url: url), startPosition: 0,
                pageURL: page, cookieHost: "example.com", qualities: [WebVideoQuality(url: url, height: 720)])
            let updated = try target.commit(source: source, duration: 121, store: store, canAccess: { true })
            XCTAssertEqual(updated.id, before.id)
            XCTAssertEqual(updated.position, before.position)
            XCTAssertEqual(updated.createdAt, before.createdAt)
            XCTAssertEqual(updated.timepointKey, before.timepointKey)
            XCTAssertTrue(updated.isPrivate)
            XCTAssertTrue(updated.hasCover)
            XCTAssertEqual(updated.mediaURL, url)
            XCTAssertEqual(updated.pageURL, page)
            XCTAssertEqual(try Data(contentsOf: store.coverURL(updated.id)), Data([1, 2, 3]))
            XCTAssertEqual(OnlineVideoStore(root: root).items(privateSpace: true, unlocked: true).count, 1)
        }
    }

    func testRefreshCannotCommitAfterAccessLossSourceChangeOrRemoval() throws {
        try withStore { store, _ in
            let original = try add(store)
            let target = OnlineSourceRefreshTarget(video: original)
            let url = URL(string: "https://cdn.example.com/new.mp4")!
            let source = PlaybackSource(webURL: url, title: "New", asset: AVURLAsset(url: url), startPosition: 0, pageURL: original.pageURL)
            XCTAssertThrowsError(try target.commit(source: source, duration: 120, store: store, canAccess: { false }))
            XCTAssertEqual(store.item(original.id, unlocked: true), original)
            try store.move(original.id, unlocked: false)
            XCTAssertThrowsError(try target.commit(source: source, duration: 120, store: store, canAccess: { true }))
            try store.move(original.id, unlocked: true)
            try store.update(original.id, pageURL: original.pageURL, mediaURL: URL(string: "https://cdn.example.com/other.mp4")!,
                cookieHost: original.cookieHost, title: original.title, duration: 120, unlocked: false)
            XCTAssertThrowsError(try target.commit(source: source, duration: 120, store: store, canAccess: { true }))
            try store.trash(original.id, unlocked: false)
            XCTAssertThrowsError(try target.commit(source: source, duration: 120, store: store, canAccess: { true }))
            XCTAssertEqual(store.trashItems(unlocked: true).count, 1)
        }
    }

    func testRefreshConflictLeavesBothFavoritesUntouched() throws {
        try withStore { store, _ in
            let original = try add(store)
            let other = try add(store, suffix: "other")
            let source = PlaybackSource(webURL: other.mediaURL, title: other.title, asset: AVURLAsset(url: other.mediaURL),
                startPosition: 0, pageURL: other.pageURL)
            XCTAssertThrowsError(try OnlineSourceRefreshTarget(video: original).commit(source: source, duration: 120,
                store: store, canAccess: { true })) { error in
                XCTAssertEqual((error as? CocoaError)?.code, .fileWriteFileExists)
            }
            XCTAssertEqual(store.item(original.id, unlocked: false), original)
            XCTAssertEqual(store.item(other.id, unlocked: false), other)
        }
    }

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
