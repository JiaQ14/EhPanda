import XCTest
import ComposableArchitecture
import SwiftUI
@testable import EhPanda

final class Beta4Tests: XCTestCase {
    private var book: Gallery {
        Gallery(gid: "1234", token: "", title: "Test", rating: 0, tags: [], category: .manga,
                pageCount: 3, postedDate: .distantPast, coverURL: nil, galleryURL: nil)
    }

    @MainActor func testHistoryClearRejectsPendingSnapshotsAndFilters() async {
        var initial = AppReducer.State()
        initial.homeState.historyState.galleries = [book]
        initial.homeState.historyState.keyword = "Test"
        initial.homeState.historyState.matched = [book]
        initial.homeState.historyState.loadingState = .loading
        initial.searchRootState.historyState.galleries = [book]
        initial.searchRootState.historyGalleries = [book]
        initial.searchRootState.historyKeywords = ["keep"]
        let homeScope = initial.homeState.historyState.scope
        let searchScope = initial.searchRootState.historyState.scope
        let store = Store(initialState: initial) { AppReducer() }
        await store.send(.historyCleared).finish()
        await store.send(.home(.history(.fetchGalleriesDone([book], scope: homeScope)))).finish()
        await store.send(.home(.history(.filtered("Test", [book], scope: homeScope)))).finish()
        await store.send(.searchRoot(.history(.fetchGalleriesDone([book], scope: searchScope)))).finish()
        XCTAssertTrue(store.homeState.historyState.galleries.isEmpty)
        XCTAssertTrue(store.homeState.historyState.filteredGalleries.isEmpty)
        XCTAssertTrue(store.searchRootState.historyState.galleries.isEmpty)
        XCTAssertTrue(store.searchRootState.historyGalleries.isEmpty)
        XCTAssertEqual(store.searchRootState.historyKeywords, ["keep"])
    }

    @MainActor func testCacheMeasurementIgnoresOldValuesUntilClearCompletes() async {
        var initial = GeneralSettingReducer.State()
        initial.isClearingImages = true
        initial.diskImageCacheSize = "old"
        let store = TestStore(initialState: initial) { GeneralSettingReducer() } withDependencies: {
            $0.libraryClient = .noop
        }
        await store.send(.clearWebImageCache)
        await store.send(.calculateWebImageDiskCache)
        await store.send(.calculateWebImageDiskCacheDone(123))
        await store.send(.imageCacheCleared) { $0.isClearingImages = false }
        await store.receive(\.calculateWebImageDiskCache)
        await store.receive(\.calculateWebImageDiskCacheDone)
        await store.send(.calculateWebImageDiskCacheDone(123)) {
            $0.diskImageCacheSize = ByteCountFormatter.string(fromByteCount: 123, countStyle: .file)
        }
    }

    func testSearchSkipsDuplicatePagesAndStopsCursorCycles() {
        let first = PageNumber(nextGalleryID: "12", isNextButtonEnabled: true)
        let second = PageNumber(nextGalleryID: "34", isNextButtonEnabled: true)
        var results = GallerySearchResults()
        results.replace([book, book], page: first)
        XCTAssertEqual(results.galleries.count, 1)
        XCTAssertEqual(results.append([book], page: second), .skip)
        XCTAssertEqual(results.append([], page: first), .invalid)
        results.replace([book], page: second)
        XCTAssertEqual(results.append([], page: first), .skip)
        XCTAssertEqual(results.append([], page: .init()), .end)
    }

    func testFavoriteCursorsTrackTimestampsAndResetPerCategoryAndQuery() {
        let first = PageNumber(lastItemTimestamp: "100", nextGalleryID: "42", isNextButtonEnabled: true)
        let second = PageNumber(lastItemTimestamp: "90", nextGalleryID: "42", isNextButtonEnabled: true)
        var state = FavoritesReducer.State()
        state.rawPageNumber[-1] = first
        XCTAssertTrue(state.advance(index: -1, page: second, galleries: []))
        XCTAssertFalse(state.advance(index: -1, page: first, galleries: []))
        state.rawPageNumber[2] = second
        XCTAssertTrue(state.advance(index: 2, page: first, galleries: []))
        _ = state.beginSearch(keyword: "new", sortOrder: nil)
        state.rawPageNumber[2] = first
        XCTAssertTrue(state.advance(index: 2, page: second, galleries: []))
    }

    @MainActor func testAboutPageHasUniqueCreditLinks() throws {
        let credits = AboutView.libraries
        let urls = try credits.map { try XCTUnwrap($0.url) }
        XCTAssertEqual(Set(credits.map(\.id)).count, credits.count)
        XCTAssertEqual(Set(urls).count, credits.count)
        XCTAssertTrue(urls.allSatisfy { $0.scheme == "https" && $0.host == "github.com" })
    }

    @MainActor func testPrivateSessionRejectsDeferredWritesButAllowsExplicitRemoval() {
        let before = SearchHistoryChange.insert("before")
        let session = BrowsingSession.shared
        let original = session.isPrivate
        defer { session.isPrivate = original }
        session.isPrivate = true
        let during = SearchHistoryChange.insert("during")
        XCTAssertEqual(during.applying(to: ["saved"]), ["saved"])
        XCTAssertEqual(SearchHistoryChange.remove("saved").applying(to: ["saved"]), [])
        XCTAssertFalse(GallerySceneActivity.make(gid: "1").isEligibleForHandoff)
        session.isPrivate = false
        XCTAssertTrue(before.applying(to: []).isEmpty)
        XCTAssertTrue(during.applying(to: []).isEmpty)
        XCTAssertEqual(SearchHistoryChange.insert("after").applying(to: []), ["after"])
    }

    @MainActor func testStatisticsCalendarAtDeviceWidth() async throws {
        let id = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        let stats = ReadingStatistics(file: URL.temporaryDirectory.appending(path: id), defaults: defaults)
        await stats.load()
        stats.enabled = true
        let token = try XCTUnwrap(stats.begin(book, pages: [2, 3], language: .japanese,
                                             session: BrowsingSession.recordingID))
        defer { stats.end(token) }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        window.rootViewController = UIHostingController(rootView: NavigationStack {
            ReadingStatisticsView(statistics: stats)
        })
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(500))
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = "3.0 Statistics"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testDailyCountsCalendarBoundariesAndBreakdown() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let date = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8)))
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: date))
        var ledger = ReadingLedger()
        ledger.record(book, pages: [1, 2], language: .japanese, at: date, calendar: calendar)
        ledger.record(book, pages: [2, 3], language: .japanese, at: date, calendar: calendar)
        ledger.addTime(from: tomorrow.addingTimeInterval(-8), to: tomorrow.addingTimeInterval(2), calendar: calendar)
        ledger.record(book, pages: [1], language: .japanese, at: tomorrow, calendar: calendar)
        XCTAssertEqual(ledger.days[date]?.seconds, 8)
        XCTAssertEqual(ledger.days[tomorrow]?.seconds, 2)
        let summary = ledger.summary(in: try XCTUnwrap(calendar.dateInterval(of: .month, for: date)), calendar: calendar)
        XCTAssertEqual(summary.books.count, 1)
        XCTAssertEqual(summary.pages, 4)
        XCTAssertEqual(summary.finished.count, 1)
        XCTAssertEqual(summary.longestStreak, 2)
        XCTAssertEqual(summary.languages[Language.japanese.rawValue], 1)
        XCTAssertEqual(summary.categories[Category.manga.rawValue], 1)
    }

    @MainActor func testStatisticsOnlyCountVisibleTimeOnceAndRespectClear() async throws {
        let id = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        let file = URL.temporaryDirectory.appending(path: id)
        defer { try? FileManager.default.removeItem(at: file) }
        let stats = ReadingStatistics(file: file, defaults: defaults)
        await stats.load()
        let session = BrowsingSession.recordingID
        XCTAssertNil(stats.begin(book, pages: [1], language: nil, session: session))
        stats.enabled = true
        XCTAssertNil(stats.begin(book, pages: [1], language: nil, session: nil))
        let start = Date(timeIntervalSinceReferenceDate: 44444)
        let one = try XCTUnwrap(stats.begin(book, pages: [1], language: nil, session: session, at: start))
        let two = try XCTUnwrap(stats.begin(book, pages: [1], language: nil, session: session, at: start.addingTimeInterval(3)))
        stats.end(one, at: start.addingTimeInterval(8))
        stats.end(two, at: start.addingTimeInterval(10))
        XCTAssertEqual(stats.ledger.days.values.reduce(0) { $0 + $1.seconds }, 10)
        stats.flush()
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: file.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let reopened = ReadingStatistics(file: file, defaults: defaults)
        await reopened.load()
        XCTAssertTrue(reopened.enabled)
        XCTAssertEqual(reopened.ledger.days.values.reduce(0) { $0 + $1.seconds }, 10)
        stats.clear()
        stats.tick(one)
        XCTAssertTrue(stats.ledger.days.isEmpty)
        for _ in 0..<100 {
            let data = try Data(contentsOf: file)
            if try JSONDecoder().decode(ReadingLedger.self, from: data).days.isEmpty { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Clear was not persisted")
    }
}
