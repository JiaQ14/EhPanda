import XCTest
import Combine
import ComposableArchitecture
@testable import EhPanda

final class Beta5Tests: XCTestCase {
    private struct ListFixture: GalleryListRequest {
        let publisher: AnyPublisher<Int, AppError>
    }

    func testCancelledGalleryListStopsUpstreamBeforeResponse() async {
        let started = expectation(description: "List subscribed")
        let stopped = expectation(description: "Subscription cancelled before response")
        let source = PassthroughSubject<Int, AppError>()
        let request = ListFixture(publisher: source.handleEvents(
            receiveCancel: { stopped.fulfill() }, receiveRequest: { _ in started.fulfill() }
        ).eraseToAnyPublisher())
        let task = Task { await request.response() }
        await fulfillment(of: [started], timeout: 2)
        task.cancel()
        await fulfillment(of: [stopped], timeout: 1)
        source.send(42)
        source.send(completion: .finished)
        let result = await task.value
        if case .success = result { XCTFail("A cancelled list returned a late value") }
    }

    func testGalleryListCompletionPreservesValuesAndFailures() async {
        func fetch<R: Request>(_ request: R) async -> Result<R.Response, AppError> {
            await request.response()
        }
        let values = [1, 2].publisher.setFailureType(to: AppError.self)
        let first = await fetch(ListFixture(publisher: values.eraseToAnyPublisher()))
        XCTAssertEqual(first, .success(1))
        let empty = await ListFixture(publisher: Empty().eraseToAnyPublisher()).response()
        XCTAssertEqual(empty, .failure(.unknown))
        let error = await ListFixture(publisher: Fail(error: AppError.parseFailed).eraseToAnyPublisher()).response()
        XCTAssertEqual(error, .failure(.parseFailed))
    }

    func testAlreadyCancelledListDoesNotSubscribe() async {
        let source = Deferred {
            XCTFail("Unexpected subscription for a cancelled list")
            return Just(1).setFailureType(to: AppError.self)
        }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await ListFixture(publisher: source.eraseToAnyPublisher()).response()
        }
        let result = await task.value
        XCTAssertEqual(result, .failure(.unknown))
    }

    @MainActor func testReplacingSearchCancelsSubscribedPageAndSkipsRetries() async {
        let started = expectation(description: "Page subscribed once")
        let stopped = expectation(description: "Page stopped")
        let page = PassthroughSubject<Int, AppError>()
        let request = ListFixture(publisher: page.handleEvents(
            receiveCancel: { stopped.fulfill() }, receiveRequest: { _ in started.fulfill() }
        ).retry(3).eraseToAnyPublisher())
        var initial = SearchReducer.State()
        initial.filterOverride = sample
        initial.results.replace([book], page: PageNumber(nextGalleryID: "123", isNextButtonEnabled: true))
        let store = Store(initialState: initial) { SearchReducer() } withDependencies: {
            $0.gallerySearchClient.fetch = { _, _, cursor in
                if cursor == nil { return .failure(.networkingFailed) }
                _ = await request.response()
                return .failure(.parseFailed)
            }
        }
        let first = store.send(.fetchMoreGalleries)
        await fulfillment(of: [started], timeout: 2)
        await store.send(.fetchGalleries("Replacement")).finish()
        await fulfillment(of: [stopped], timeout: 2)
        page.send(completion: .failure(.networkingFailed))
        await first.finish()
        XCTAssertEqual(store.lastKeyword, "Replacement")
        XCTAssertEqual(store.loadingState, .failed(.networkingFailed))
        XCTAssertEqual(store.footerLoadingState, .idle)
    }

    private var book: Gallery {
        Gallery(gid: "123", token: "", title: "Test", rating: 4, tags: [], category: .manga,
                pageCount: 80, postedDate: .distantPast, coverURL: nil, galleryURL: nil)
    }

    private var sample: Filter {
        var filter = Filter()
        filter.toggle(.manga)
        filter.lower = "50"
        filter.minimumRating = 4
        return filter
    }

    private func params(_ url: URL) -> [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    func testFilterOnlySearchUsesSameConditionsOnNextPage() {
        var filter = sample
        filter.options = Set(Filter.Option.allCases)
        var expected = ["f_cats": "1019", "advsearch": "1", "f_srdd": "4", "f_spf": "50",
                        "f_sto": "on", "f_sh": "on", "f_sfl": "on", "f_sfu": "on", "f_sft": "on"]
        XCTAssertEqual(params(URLUtil.searchList(keyword: "", filter: filter)), expected)
        expected["next"] = "123"
        XCTAssertEqual(params(URLUtil.moreSearchList(keyword: "", filter: filter, lastID: "123")), expected)
        expected["f_search"] = "l:japanese$"
        let url = URLUtil.moreWatchedList(filter: filter, lastID: "123", keyword: "l:japanese$")
        XCTAssertEqual(params(url), expected)
        XCTAssertEqual(url.lastPathComponent, "watched")
        XCTAssertEqual(params(URLUtil.popularList(filter: filter)), ["f_cats": "1019"])
        XCTAssertEqual(params(URLUtil.frontpageList(filter: Filter())), [:])
    }

    func testLegacyExclusionsAndDisabledOptions() throws {
        let json = """
        {"advanced":true, "manga":true, "minRatingActivated":true, "minRating":4,
         "pageRangeActivated":true, "pageLowerBound":"20", "pageUpperBound":"100",
         "onlyWithTorrents":true, "torrentFilenames":true, "galleryName":false}
        """
        let decoded = try JSONDecoder().decode(Filter.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.included, Filter.categories.subtracting([.manga]))
        XCTAssertEqual(decoded.excludedMask, 4)
        XCTAssertEqual(decoded.options, [.onlyWithTorrents])
        XCTAssertEqual(decoded.criteria, [.categories, .rating, .pages, .option(.onlyWithTorrents)])
        XCTAssertEqual(try JSONDecoder().decode(Filter.self, from: JSONEncoder().encode(decoded)), decoded)
        let inactive = json.replacingOccurrences(of: "\"advanced\":true", with: "\"advanced\":false")
        let legacy = try JSONDecoder().decode(Filter.self, from: Data(inactive.utf8))
        XCTAssertEqual(legacy.criteria, [.categories])
        XCTAssertFalse(legacy.hasAdvanced)
    }

    func testSharedLegacyDefaultIsPreservedOnlyOnce() throws {
        let name = UUID().uuidString
        let isolated = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { isolated.removePersistentDomain(forName: name) }
        var legacy = sample
        legacy.options = [.expungedGalleries]
        XCTAssertNil(FilterRange.popularDefault(in: isolated))
        FilterRange.preservePopular(legacy, in: isolated)
        FilterRange.preservePopular(Filter(), in: isolated)
        XCTAssertEqual(FilterRange.popularDefault(in: isolated), sample)
        FilterRange.savePopular(Filter(), in: isolated)
        FilterRange.preservePopular(legacy, in: isolated)
        XCTAssertEqual(FilterRange.popularDefault(in: isolated), Filter())
    }

    func testWatchedPageRejectsServerErrorsAndRedirects() throws {
        func response(_ status: Int, url: URL = Defaults.URL.watched) throws -> HTTPURLResponse {
            try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
        }
        let body = Data("<html><body>No hits found</body></html>".utf8)
        XCTAssertTrue(try WatchedGalleriesRequest.parsePage(data: body, response: response(200)).1.isEmpty)
        XCTAssertThrowsError(try WatchedGalleriesRequest.parsePage(data: body, response: response(503))) {
            XCTAssertEqual($0 as? AppError, .networkingFailed)
        }
        let redirected = try response(200, url: Defaults.URL.webLogin)
        XCTAssertThrowsError(try WatchedGalleriesRequest.parsePage(data: body, response: redirected)) {
            XCTAssertEqual($0 as? AppError, .parseFailed)
        }
    }

    func testPageBoundsAndCategoryChips() {
        var filter = sample
        filter.toggle(.manga)
        XCTAssertEqual(filter.included, Filter.categories)
        filter.upper = "49"
        XCTAssertFalse(filter.isValid)
        filter.lower = ""
        XCTAssertTrue(filter.isValid)
        XCTAssertFalse(filter.includes(book))
        filter.lower = "0"
        XCTAssertFalse(filter.isValid)
        filter.lower = "0020"
        XCTAssertEqual(filter.normalized.lower, "20")
        filter.upper = "25"
        XCTAssertTrue(filter.narrowRange)
        filter.upper = "999999999999999999999"
        XCTAssertFalse(filter.isValid)
        filter.remove(.pages)
        XCTAssertTrue(filter.includes(book))
        filter.remove(.rating)
        XCTAssertEqual(filter, Filter())
    }

    @MainActor func testFilterOnlyPresetDoesNotEnableBlankKeyboardSubmission() throws {
        let preset = SavedGallerySearch(query: "", filter: sample, sort: .pages)
        var favorites = SearchFavorites()
        favorites.save(preset)
        favorites.save(preset)
        let data = try JSONEncoder().encode(favorites)
        let restored = try JSONDecoder().decode(SearchFavorites.self, from: data)
        XCTAssertEqual(restored.searches, [preset])
        XCTAssertFalse(preset.title.isEmpty)
        let reducer = SearchRootReducer()
        var state = SearchRootReducer.State()
        _ = reducer._reduce(into: &state, action: .submitSearch("   "))
        XCTAssertNil(state.route)
        _ = reducer._reduce(into: &state, action: .applyFilter(Filter()))
        XCTAssertNil(state.route)
        _ = reducer._reduce(into: &state, action: .restore(preset))
        XCTAssertEqual(state.route, .search)
        XCTAssertEqual(state.searchState.filterOverride, sample)
        XCTAssertEqual(state.searchState.results.sort, .pages)
    }

    @MainActor func testNewFilterRejectsStalePagesAndDoesNotSubmitEditedText() {
        let reducer = SearchReducer()
        var state = SearchReducer.State()
        state.filterOverride = sample
        _ = reducer._reduce(into: &state, action: .fetchGalleries("original"))
        let old = state.requestRevision
        state.keyword = "draft"
        _ = reducer._reduce(into: &state, action: .applyFilter(Filter()))
        _ = reducer._reduce(into: &state, action: .fetchGalleries())
        XCTAssertGreaterThan(state.requestRevision, old)
        XCTAssertEqual(state.lastKeyword, "original")
        XCTAssertEqual(state.keyword, "draft")
        XCTAssertFalse(state.committedFilter.isActive)
        _ = reducer._reduce(into: &state, action: .fetchGalleriesDone(.success((.init(), [book])), revision: old))
        _ = reducer._reduce(into: &state, action: .fetchMoreGalleriesDone(.success((.init(), [book])), revision: old))
        XCTAssertEqual(state.loadingState, .loading)
        XCTAssertTrue(state.results.galleries.isEmpty)
    }

    @MainActor func testSearchWindowsDoNotCancelEachOther() async {
        for paging in [false, true] {
            let started = expectation(description: "Request in first window started")
            let (pending, release) = AsyncStream<Void>.makeStream()
            defer { release.finish() }
            let filter = sample
            var initial = SearchReducer.State()
            initial.filterOverride = filter
            initial.committedFilter = filter
            initial.lastKeyword = "First"
            initial.results.replace([book], page: PageNumber(nextGalleryID: "123", isNextButtonEnabled: true))
            let first = Store(initialState: initial) { SearchReducer() } withDependencies: {
                $0.gallerySearchClient.fetch = { keyword, activeFilter, cursor in
                    XCTAssertEqual(keyword, "First")
                    XCTAssertEqual(activeFilter, filter)
                    XCTAssertEqual(cursor, paging ? "123" : nil)
                    started.fulfill()
                    for await _ in pending { break }
                    XCTAssertFalse(Task.isCancelled)
                    return .failure(.parseFailed)
                }
            }
            var other = SearchReducer.State()
            other.filterOverride = filter
            let second = Store(initialState: other) { SearchReducer() } withDependencies: {
                $0.gallerySearchClient.fetch = { _, _, _ in .failure(.networkingFailed) }
            }
            let request = first.send(paging ? .fetchMoreGalleries : .fetchGalleries("First"))
            await fulfillment(of: [started], timeout: 2)
            await second.send(.fetchGalleries("Second")).finish()
            await second.send(.teardown).finish()
            release.finish()
            await request.finish()
            XCTAssertEqual(paging ? first.footerLoadingState : first.loadingState, .failed(.parseFailed))
        }
    }

    @MainActor func testSameWindowReplacementCancelsOnlySupersededSearch() async {
        let started = expectation(description: "Initial search started")
        let (pending, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        var initial = SearchReducer.State()
        initial.filterOverride = sample
        let store = Store(initialState: initial) { SearchReducer() } withDependencies: {
            $0.gallerySearchClient.fetch = { keyword, _, _ in
                guard keyword == "First" else { return .failure(.networkingFailed) }
                started.fulfill()
                for await _ in pending { break }
                XCTAssertTrue(Task.isCancelled)
                return .failure(.parseFailed)
            }
        }
        let request = store.send(.fetchGalleries("First"))
        await fulfillment(of: [started], timeout: 2)
        await store.send(.fetchGalleries("Second")).finish()
        release.finish()
        await request.finish()
        XCTAssertEqual(store.lastKeyword, "Second")
        XCTAssertEqual(store.loadingState, .failed(.networkingFailed))
    }

    @MainActor func testPopularRefinesOnDeviceAndOmitsSiteOptions() {
        var state = PopularReducer.State()
        state.galleries = [book]
        let reducer = PopularReducer()
        var filter = Filter()
        filter.options = [.disableTags]
        filter.lower = "100"
        _ = reducer._reduce(into: &state, action: .applyFilter(filter))
        XCTAssertEqual(state.filter, filter.forPopular)
        XCTAssertTrue(state.filteredGalleries.isEmpty)
        filter.lower = "80"
        filter.minimumRating = 4
        _ = reducer._reduce(into: &state, action: .applyFilter(filter))
        XCTAssertEqual(state.filteredGalleries, [book])
        XCTAssertEqual(state.revision, 0)
    }

    @MainActor func testDefaultsInvalidateOnlyTheMatchingShelfAndKeepTemporaryFilters() {
        let reducer = HomeReducer()
        var state = HomeReducer.State()
        state.visibleSections = []
        state.popularGalleries = [book]
        state.frontpageGalleries = [book]
        state.popularState.filterOverride = sample
        let update = DefaultFilterChange(range: .popular, filter: Filter())
        _ = reducer._reduce(into: &state, action: .defaultFilterChanged(update))
        XCTAssertTrue(state.popularGalleries.isEmpty)
        XCTAssertEqual(state.popularState.filterOverride, sample)
        XCTAssertEqual(state.frontpageGalleries, [book])
        let saved = DefaultFilterChange(range: .popular, filter: sample)
        _ = reducer._reduce(into: &state, action: .defaultFilterChanged(saved))
        XCTAssertNil(state.popularState.filterOverride)
        XCTAssertEqual(state.frontpageGalleries, [book])
    }

    @MainActor func testWatchedClearAndStaleResponse() {
        let reducer = WatchedReducer()
        var state = WatchedReducer.State()
        state.filterOverride = sample
        _ = reducer._reduce(into: &state, action: .fetchGalleries("old"))
        let old = state.pagination.revision
        XCTAssertTrue(state.hasCriteria)
        _ = reducer._reduce(into: &state, action: .resetCriteria)
        _ = reducer._reduce(into: &state, action: .fetchGalleries(""))
        XCTAssertFalse(state.hasCriteria)
        _ = reducer._reduce(into: &state, action: .fetchGalleriesDone(.success((.init(), [book])), revision: old))
        XCTAssertTrue(state.galleries.isEmpty)
        let current = state.pagination.revision
        _ = reducer._reduce(into: &state, action: .fetchGalleriesDone(.success((.init(), [])), revision: current))
        XCTAssertEqual(state.loadingState, .failed(.notFound))
        _ = reducer._reduce(into: &state, action: .fetchGalleriesDone(.failure(.networkingFailed), revision: current))
        XCTAssertEqual(state.loadingState, .failed(.networkingFailed))
    }
}
