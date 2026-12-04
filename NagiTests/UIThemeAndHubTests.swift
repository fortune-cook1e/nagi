import XCTest
@testable import Nagi

@MainActor
final class UIThemeAndHubTests: XCTestCase {
    func testHubFiltersMatchPrototypeWithoutLeakingWebIntoPrivateSpace() {
        XCTAssertEqual(HubCategory.visibleCases(privateSpace: false), [.all, .manga, .media, .web])
        XCTAssertEqual(HubCategory.visibleCases(privateSpace: true), [.all, .manga, .media])
    }

    func testMediaFilterExcludesOtherContentAndPreservesSourceSelection() {
        XCTAssertTrue(HubMediaFilter.all.includes(.local))
        XCTAssertTrue(HubMediaFilter.all.includes(.online))
        XCTAssertTrue(HubMediaFilter.all.includes(.fragments))
        XCTAssertFalse(HubMediaFilter.all.includes(nil))
        XCTAssertTrue(HubMediaFilter.online.includes(.online))
        XCTAssertFalse(HubMediaFilter.online.includes(.local))
        XCTAssertFalse(HubMediaFilter.online.includes(.fragments))
        XCTAssertTrue(HubMediaFilter.fragments.includes(.fragments))
        XCTAssertFalse(HubMediaFilter.fragments.includes(.online))
        XCTAssertTrue(HubMediaFilter.local.includes(.local))
    }

    func testMangaChapterEntryNeverAutomaticallyPresentsAReader() {
        var navigation = MangaNavigationState(series: "Book · example.com")
        XCTAssertEqual(navigation.root, .chapters("Book · example.com"))
        XCTAssertTrue(navigation.path.isEmpty)
        let first = UUID(), next = UUID()
        navigation.read(first)
        XCTAssertEqual(navigation.path, [.reader(first)])
        navigation.read(next)
        XCTAssertEqual(navigation.path, [.reader(next)])
        navigation.path.removeLast()
        XCTAssertEqual(navigation.root, .chapters("Book · example.com"))
        let direct = MangaNavigationState(readerID: first)
        XCTAssertEqual(direct.root, .reader(first))
        XCTAssertTrue(direct.path.isEmpty)
    }

    func testFeedbackReplacementRejectsOldExpiration() {
        let feedback = NagiFeedback()
        feedback.show("First")
        let first = feedback.id
        feedback.show("Second")
        feedback.dismiss(first)
        XCTAssertEqual(feedback.message, "Second")
        feedback.dismiss(feedback.id)
        XCTAssertNil(feedback.message)
    }

    func testBrowserBottomBaseDoesNotAddTheFullSafeAreaAgain() {
        XCTAssertEqual(BrowserToolbarLayout.bottomPadding(safeArea: 34), 18)
        XCTAssertEqual(BrowserToolbarLayout.bottomPadding(safeArea: 21), 18)
        XCTAssertEqual(BrowserToolbarLayout.bottomPadding(safeArea: 0), 0)
    }

    func testCardHoldSuppressesReleaseTapButNotTheNextPress() {
        var press = NagiCardPressState()
        press.begin()
        XCTAssertTrue(press.allowsTap)
        press.hold()
        XCTAssertFalse(press.allowsTap)
        press.menuDismissed()
        XCTAssertTrue(press.allowsTap)
        press.begin()
        XCTAssertTrue(press.allowsTap)
    }

    func testSharedMenuDefersActionUntilDismissalAndInvalidatesCancelledSelection() {
        let presenter = NagiActionPresenter()
        let owner = UUID()
        var ran = false, closed = false
        let action = NagiAction(title: "Play", icon: .play) { ran = true }
        presenter.present(owner: owner, title: "Clip", subtitle: "", icon: .film, showsTitle: true,
            actions: [action], allowed: { true }, onClose: { closed = true })
        presenter.select(action)
        XCTAssertFalse(ran)
        presenter.finish()
        XCTAssertTrue(closed)
        XCTAssertTrue(ran)
        ran = false
        presenter.present(owner: owner, title: "Clip", subtitle: "", icon: .film, showsTitle: true,
            actions: [action], allowed: { true }, onClose: {})
        presenter.select(action)
        presenter.dismiss(owner: owner, invalidate: true)
        presenter.finish()
        XCTAssertFalse(ran)
        presenter.present(owner: owner, title: "Private Clip", subtitle: "", icon: .film, showsTitle: true,
            actions: [action], allowed: { false }, onClose: {})
        presenter.select(action)
        presenter.finish()
        XCTAssertFalse(ran)
    }

    func testThemePersistsCanvasAndCyclesMoods() {
        let suiteName = "NagiThemeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let theme = NagiTheme(defaults: defaults)
        XCTAssertEqual(theme.canvasMode, .light)
        XCTAssertEqual(theme.mood, .coral)

        theme.toggleCanvas(currentSystemScheme: .light)
        XCTAssertEqual(theme.canvasMode, .dark)

        theme.cycleMood()
        XCTAssertEqual(theme.mood, .amber)
        theme.cycleMood()
        XCTAssertEqual(theme.mood, .sage)
        theme.cycleMood()
        XCTAssertEqual(theme.mood, .blue)
        theme.cycleMood()
        XCTAssertEqual(theme.mood, .coral)

        theme.mood = .sage
        let reloaded = NagiTheme(defaults: defaults)
        XCTAssertEqual(reloaded.canvasMode, .dark)
        XCTAssertEqual(reloaded.mood, .sage)
    }

    func testResumeTargetPrefersInProgressItemsInActiveCategory() {
        let now = Date()
        let localA = VideoFile(url: URL(fileURLWithPath: "/tmp/a.mp4"), size: 100, modifiedAt: now)
        let localB = VideoFile(url: URL(fileURLWithPath: "/tmp/b.mp4"), size: 200, modifiedAt: now)
        let online = OnlineVideo(
            id: UUID(),
            pageURL: URL(string: "https://example.com/watch")!,
            mediaURL: URL(string: "https://cdn.example.com/clip.mp4")!,
            cookieHost: "example.com",
            title: "OnlineClip",
            duration: 120,
            position: 54,
            createdAt: now,
            timepointKey: "online|clip"
        )
        let manga = MangaChapter(
            id: UUID(),
            pageURL: URL(string: "https://example.com/manga/128")!,
            book: "Frieren",
            title: "Ch128",
            images: [URL(string: "https://example.com/1.jpg")!, URL(string: "https://example.com/2.jpg")!],
            position: 2,
            lastReadAt: now
        )

        let localResume = HubResumeTarget.resolve(
            category: .local,
            localVideos: [localA, localB],
            onlineVideos: [online],
            mangaChapters: [manga],
            historyFraction: { $0.id == localB.id ? 0.5 : nil }
        )
        XCTAssertEqual(localResume, HubResumeTarget.local(localB, progress: 0.5))

        let onlineResume = HubResumeTarget.resolve(
            category: .online,
            localVideos: [localA],
            onlineVideos: [online],
            mangaChapters: [manga],
            historyFraction: { _ in nil }
        )
        XCTAssertEqual(onlineResume, HubResumeTarget.online(online))

        let mangaResume = HubResumeTarget.resolve(
            category: .manga,
            localVideos: [localA],
            onlineVideos: [online],
            mangaChapters: [manga],
            historyFraction: { _ in nil }
        )
        if case .manga(let chapter, _) = mangaResume {
            XCTAssertEqual(chapter.id, manga.id)
        } else {
            XCTFail("Expected manga resume target")
        }

        let emptyResume = HubResumeTarget.resolve(
            category: .local,
            localVideos: [],
            onlineVideos: [],
            mangaChapters: [],
            historyFraction: { _ in nil }
        )
        XCTAssertNil(emptyResume)
    }

    func testOmniSearchMatchesAcrossCollectionsAndWebDestination() {
        let now = Date()
        let local = VideoFile(url: URL(fileURLWithPath: "/tmp/kyoto_walk.mp4"), size: 1024, modifiedAt: now)
        let online = OnlineVideo(
            id: UUID(),
            pageURL: URL(string: "https://example.com/kyoto")!,
            mediaURL: URL(string: "https://cdn.example.com/kyoto.mp4")!,
            cookieHost: "example.com",
            title: "Kyoto Night",
            duration: 90,
            position: 18,
            createdAt: now,
            timepointKey: "online|kyoto"
        )
        let manga = MangaChapter(
            id: UUID(),
            pageURL: URL(string: "https://example.com/m/1")!,
            book: "Kyoto Sketchbook",
            title: "Vol 1",
            images: [URL(string: "https://example.com/m/1.jpg")!]
        )
        let bookmark = BrowserBookmark(
            id: UUID(),
            url: URL(string: "https://kyoto.example.org")!,
            title: "Kyoto Guide",
            isShortcut: false
        )

        let results = OmniSearchResult.search(
            query: "kyoto",
            localVideos: [local],
            onlineVideos: [online],
            mangaChapters: [manga],
            bookmarks: [bookmark]
        )

        XCTAssertTrue(results.contains { if case .localVideo = $0 { return true }; return false })
        XCTAssertTrue(results.contains { if case .onlineVideo = $0 { return true }; return false })
        XCTAssertTrue(results.contains { if case .manga = $0 { return true }; return false })
        XCTAssertTrue(results.contains { if case .bookmark = $0 { return true }; return false })
        XCTAssertTrue(results.contains { if case .webDestination = $0 { return true }; return false })
        XCTAssertTrue(OmniSearchResult.search(query: "   ", localVideos: [local], onlineVideos: [], mangaChapters: [], bookmarks: []).isEmpty)
    }
}
