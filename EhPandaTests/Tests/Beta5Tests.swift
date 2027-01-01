import XCTest
import Combine
import SwiftUI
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
            if paging {
                initial.results.replace([book], page: PageNumber(nextGalleryID: "123", isNextButtonEnabled: true))
            }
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
            XCTAssertEqual(first.results, initial.results)
        }
    }

    @MainActor func testSystemVisualResultsReplaceOnlyTheCurrentSearch() async {
        let key = "appIntent.enablesVisualSearch"
        let previous = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(previous, forKey: key) }
        for paging in [false, true] {
            let started = expectation(description: "Text search started")
            let (pending, release) = AsyncStream<Void>.makeStream()
            defer { release.finish() }
            var initial = AppReducer.State()
            initial.searchRootState.route = .search
            initial.searchRootState.keyword = "Draft"
            initial.searchRootState.historyKeywords = ["Keep"]
            initial.searchRootState.searchState.lastKeyword = "Text"
            initial.searchRootState.searchState.route = .detail("123")
            initial.searchRootState.searchState.filterOverride = sample
            initial.searchRootState.searchState.committedFilter = sample
            initial.searchRootState.searchState.results.sort = .pages
            initial.searchRootState.searchState.results.replace(
                [book], page: PageNumber(nextGalleryID: "123", isNextButtonEnabled: true)
            )
            let store = Store(initialState: initial) { AppReducer() } withDependencies: {
                $0.deviceClient = .noop
                $0.gallerySearchClient.fetch = { query, _, cursor in
                    XCTAssertEqual(query, "Text")
                    XCTAssertEqual(cursor, paging ? "123" : nil)
                    started.fulfill()
                    for await _ in pending { break }
                    XCTAssertTrue(Task.isCancelled)
                    return .failure(.parseFailed)
                }
            }
            let request = store.send(.searchRoot(.search(paging ? .fetchMoreGalleries : .fetchGalleries())))
            await fulfillment(of: [started], timeout: 2)
            UserDefaults.standard.set(true, forKey: key)
            let results = VisualSearchResults(ids: [], query: "Recognized", scope: AppIntentPreferences.visualSearchScope)
            UserDefaults.standard.set(false, forKey: key)
            let running = store.searchRootState
            await store.send(.handleIntentRoute(.visual(results))).finish()
            XCTAssertEqual(store.searchRootState, running)
            UserDefaults.standard.set(true, forKey: key)
            await store.send(.handleIntentRoute(.visual(results))).finish()
            release.finish()
            await request.finish()
            XCTAssertEqual(store.searchRootState.route, .visual(results))
            XCTAssertEqual(store.searchRootState.keyword, "Draft")
            XCTAssertEqual(store.searchRootState.historyKeywords, ["Keep"])
            let search = store.searchRootState.searchState
            XCTAssertNil(search.route)
            XCTAssertNil(search.filterOverride)
            XCTAssertEqual(search.results.sort, .site)
            XCTAssertTrue(search.results.galleries.isEmpty)
            XCTAssertEqual(search.footerLoadingState, .idle)
        }
    }

    @MainActor func testReplacingSearchDestinationsDiscardsOnlyTheirSnapshots() async {
        let scope = VisualSearchScope(site: .ehentai, allowedSite: nil, isPrivate: false)
        var results = VisualSearchResults(ids: [], query: "First", scope: scope)
        let word = QuickSearchWord(name: "Keep", content: "Saved")
        for route in [SearchRootReducer.Route.quickSearch(), .history] {
            var initial = SearchRootReducer.State()
            initial.route = route
            initial.isRootVisible = true
            initial.historyGalleries = [book]
            initial.quickSearchWords = [word]
            initial.historyState.galleries = [book]
            initial.quickSearchState.quickSearchWords = [word]
            let store = Store(initialState: initial) { SearchRootReducer() }
            await store.send(.setNavigation(.visual(results))).finish()
            XCTAssertEqual(store.historyGalleries, [book])
            XCTAssertEqual(store.quickSearchWords, [word])
            XCTAssertTrue(store.historyState.galleries.isEmpty)
            XCTAssertTrue(store.quickSearchState.quickSearchWords.isEmpty)
            let cleared = store.historyState.scope
            XCTAssertNotEqual(cleared, initial.historyState.scope)
            XCTAssertNotEqual(store.quickSearchState.cancellationScope, initial.quickSearchState.cancellationScope)
            results = VisualSearchResults(ids: [], query: results.query + " new", scope: scope)
            await store.send(.setNavigation(.visual(results))).finish()
            XCTAssertEqual(store.route, .visual(results))
            XCTAssertEqual(store.historyState.scope, cleared)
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

    @MainActor func testFailedRefreshCanResumeSearchAndDetailSearch() async {
        let first = PageNumber(nextGalleryID: "100", isNextButtonEnabled: true)
        let second = PageNumber(nextGalleryID: "80", isNextButtonEnabled: true)
        var results = GallerySearchResults()
        results.sort = .rating
        results.replace([book], page: first)
        XCTAssertEqual(results.append([], page: second), .skip)
        let filter = sample
        let client = GallerySearchClient { query, sentFilter, cursor in
            XCTAssertEqual(query, "original")
            XCTAssertEqual(sentFilter, filter)
            if let cursor {
                XCTAssertEqual(cursor, "80")
                return .failure(.parseFailed)
            }
            return .failure(.networkingFailed)
        }
        var search = SearchReducer.State()
        search.lastKeyword = "original"
        search.keyword = "draft"
        search.committedFilter = filter
        search.filterOverride = filter
        search.results = results
        let main = Store(initialState: search) { SearchReducer() } withDependencies: {
            $0.gallerySearchClient = client
        }
        await main.send(.fetchGalleries()).finish()
        XCTAssertEqual(main.keyword, "draft")
        XCTAssertEqual(main.loadingState, .idle)
        XCTAssertEqual(main.results, results)
        await main.send(.fetchMoreGalleries).finish()
        XCTAssertEqual(main.footerLoadingState, .failed(.parseFailed))

        var detail = DetailSearchReducer.State()
        detail.lastKeyword = "original"
        detail.keyword = "draft"
        detail.committedFilter = filter
        detail.filterOverride = filter
        detail.results = results
        let nested = Store(initialState: detail) { DetailSearchReducer() } withDependencies: {
            $0.gallerySearchClient = client
        }
        await nested.send(.fetchGalleries()).finish()
        XCTAssertEqual(nested.keyword, "draft")
        XCTAssertEqual(nested.loadingState, .idle)
        XCTAssertEqual(nested.results, results)
        await nested.send(.fetchMoreGalleries).finish()
        XCTAssertEqual(nested.footerLoadingState, .failed(.parseFailed))
    }

    @MainActor func testCursorListsKeepNextPageOnlyForUnchangedFailedRefresh() {
        let first = PageNumber(nextGalleryID: "100", isNextButtonEnabled: true)
        let second = PageNumber(nextGalleryID: "80", isNextButtonEnabled: true)
        for watched in [false, true] {
            var home = FrontpageReducer.State()
            var feed = WatchedReducer.State()
            home.filterOverride = sample
            feed.filterOverride = sample
            let frontpage = FrontpageReducer()
            let follows = WatchedReducer()
            var pagination: GalleryCursorPagination { watched ? feed.pagination : home.pagination }
            var loading: LoadingState { watched ? feed.loadingState : home.loadingState }
            var footer: LoadingState { watched ? feed.footerLoadingState : home.footerLoadingState }
            func refresh() {
                if watched {
                    _ = follows._reduce(into: &feed, action: .fetchGalleries("original"))
                } else {
                    _ = frontpage._reduce(into: &home, action: .fetchGalleries)
                }
            }
            func finish(_ result: Result<(PageNumber, [Gallery]), AppError>, revision: Int? = nil) {
                let revision = revision ?? pagination.revision
                if watched {
                    _ = follows._reduce(into: &feed, action: .fetchGalleriesDone(result, revision: revision))
                } else {
                    _ = frontpage._reduce(into: &home, action: .fetchGalleriesDone(result, revision: revision))
                }
            }
            func more() {
                if watched {
                    _ = follows._reduce(into: &feed, action: .fetchMoreGalleries)
                } else {
                    _ = frontpage._reduce(into: &home, action: .fetchMoreGalleries)
                }
            }
            refresh()
            finish(.success((first, [book])))
            if watched {
                feed.pagination.advance(to: second, fallbackID: nil)
            } else {
                home.pagination.advance(to: second, fallbackID: nil)
            }
            let before = pagination.revision
            refresh()
            XCTAssertGreaterThan(pagination.revision, before)
            finish(.success((.init(), [])), revision: before)
            XCTAssertEqual(loading, .loading)
            more()
            XCTAssertEqual(footer, .idle)
            finish(.failure(.networkingFailed))
            XCTAssertEqual(loading, .idle)
            XCTAssertEqual(pagination.nextID, "80")
            more()
            XCTAssertEqual(footer, .loading)
            refresh()
            finish(.success((first, [book])))
            XCTAssertEqual(pagination.nextID, "100")
            home.filterOverride = Filter()
            feed.filterOverride = Filter()
            refresh()
            finish(.failure(.networkingFailed))
            XCTAssertNil(pagination.nextID)
            XCTAssertEqual(loading, .failed(.networkingFailed))
        }
    }

    @MainActor func testFailedToplistPageJumpRetainsDisplayedPageAndRejectsOverlap() {
        let reducer = ToplistsReducer()
        var state = ToplistsReducer.State()
        let page = PageNumber(current: 3, maximum: 8)
        state.rawGalleries[.yesterday] = [book]
        state.rawPageNumber[.yesterday] = page
        _ = reducer._reduce(into: &state, action: .fetchGalleries(5))
        _ = reducer._reduce(into: &state, action: .fetchMoreGalleries)
        XCTAssertEqual(state.footerLoadingState, .idle)
        let failure = ToplistsReducer.Action.fetchGalleriesDone(.yesterday, .failure(.networkingFailed), revision: 1)
        _ = reducer._reduce(into: &state, action: failure)
        XCTAssertEqual(state.pageNumber, page)
        XCTAssertEqual(state.loadingState, .idle)
        _ = reducer._reduce(into: &state, action: .fetchMoreGalleries)
        XCTAssertEqual(state.footerLoadingState, .loading)
    }

    @MainActor func testLateQuickSearchConfirmationCannotSaveResetList() async {
        let word = QuickSearchWord(name: "A", content: "original")
        let other = QuickSearchWord(name: "B", content: "unrelated")
        var initial = SearchRootReducer.State()
        initial.route = .quickSearch()
        initial.quickSearchState.quickSearchWords = [word, other]
        let reducer = SearchRootReducer()
        let store = Store(initialState: initial) {
            Reduce<SearchRootReducer.State, SearchRootReducer.Action> { state, action in
                switch action {
                case .fetchDatabaseInfos, .fetchHistoryGalleries:
                    return .none
                case .quickSearch(.syncQuickSearchWords):
                    XCTFail("Late confirmation should not write a reset list")
                    return .none
                default:
                    return reducer._reduce(into: &state, action: action)
                }
            }
        }
        await store.send(.setNavigation(nil)).finish()
        XCTAssertTrue(store.quickSearchState.quickSearchWords.isEmpty)
        await store.send(.quickSearch(.deleteWord(word))).finish()
    }

    @MainActor func testFavoritesReleasesQuickSearchSnapshotOnDismiss() {
        let reducer = FavoritesReducer()
        var state = FavoritesReducer.State()
        state.route = .quickSearch()
        state.quickSearchState.quickSearchWords = [.init(name: "A", content: "original")]
        state.quickSearchState.isListEditing = true
        let scope = state.quickSearchState.cancellationScope
        _ = reducer._reduce(into: &state, action: .setNavigation(nil))
        XCTAssertTrue(state.quickSearchState.quickSearchWords.isEmpty)
        XCTAssertFalse(state.quickSearchState.isListEditing)
        _ = reducer._reduce(into: &state, action: .quickSearch(.fetchQuickSearchWords))
        let stale = QuickSearchReducer.Action.fetchQuickSearchWordsDone([.empty], scope: scope)
        _ = reducer._reduce(into: &state, action: .quickSearch(stale))
        XCTAssertTrue(state.quickSearchState.quickSearchWords.isEmpty)
        XCTAssertEqual(state.quickSearchState.loadingState, .loading)
    }

    @MainActor func testQuickSearchConfirmationPersistsOnlyOneRemovalBeforeClose() async {
        let first = QuickSearchWord(name: "A", content: "first")
        let other = QuickSearchWord(name: "B", content: "second")
        var initial = QuickSearchReducer.State()
        initial.quickSearchWords = [first, other]
        initial.route = .deleteWord(first)
        let reducer = QuickSearchReducer()
        var writes = [QuickSearchChange]()
        let store = Store(initialState: initial) {
            Reduce<QuickSearchReducer.State, QuickSearchReducer.Action> { state, action in
                if case .syncQuickSearchWords(let change) = action {
                    writes.append(change)
                    return .none
                }
                return reducer._reduce(into: &state, action: action)
            }
        }
        await store.send(.deleteWord(first)).finish()
        XCTAssertNil(store.route)
        await store.send(.deleteWord(first)).finish()
        await store.send(.setEditingWord(other)).finish()
        await store.send(.editWord).finish()
        await store.send(.moveWord([0], 1)).finish()
        await store.send(.teardown).finish()
        XCTAssertEqual(store.quickSearchWords, [other])
        XCTAssertEqual(writes, [.remove([first.id])])
    }

    @MainActor func testQuickSearchMovesMatchSwiftUIAndIgnoreExpiredOffsets() {
        let words = (0..<5).map { QuickSearchWord(name: "Item", content: String($0)) }
        let reducer = QuickSearchReducer()
        var state = QuickSearchReducer.State()
        for mask in 1..<(1 << words.count) {
            let source = IndexSet(words.indices.filter { mask & (1 << $0) != 0 })
            for destination in 0...words.count {
                var expected = words
                expected.move(fromOffsets: source, toOffset: destination)
                state.quickSearchWords = words
                _ = reducer._reduce(into: &state, action: .moveWord(source, destination))
                XCTAssertEqual(state.quickSearchWords, expected, "mask \(mask), destination \(destination)")
            }
        }
        state.quickSearchWords = words
        _ = reducer._reduce(into: &state, action: .moveWord([5], 1))
        _ = reducer._reduce(into: &state, action: .moveWord([1], 6))
        _ = reducer._reduce(into: &state, action: .deleteWordWithOffsets([1, 5]))
        XCTAssertEqual(state.quickSearchWords, words)
        _ = reducer._reduce(into: &state, action: .deleteWordWithOffsets([1, 3]))
        XCTAssertEqual(state.quickSearchWords, [words[0], words[2], words[4]])
    }

    @MainActor func testHidingHomeShelvesInvalidatesTheirOutstandingRequests() {
        let reducer = HomeReducer()
        var state = HomeReducer.State()
        state.visibleSections = [.popular, .frontpage, .toplists]
        state.popularLoadingState = .loading
        state.frontpageLoadingState = .loading
        state.toplistsLoadingState[15] = .loading
        _ = reducer._reduce(into: &state, action: .loadModules([.downloads]))
        XCTAssertEqual(state.popularLoadingState, .idle)
        XCTAssertEqual(state.frontpageLoadingState, .idle)
        XCTAssertNil(state.toplistsLoadingState[15])
        for range in [FilterRange.popular, .frontpage] {
            let change = DefaultFilterChange(range: range, filter: sample)
            _ = reducer._reduce(into: &state, action: .defaultFilterChanged(change))
        }
        // A reopened shelf may already have a different request running.
        state.visibleSections = [.popular, .frontpage, .toplists]
        state.popularLoadingState = .loading
        state.frontpageLoadingState = .loading
        state.toplistsLoadingState[15] = .loading
        let old = (PageNumber(), [book])
        _ = reducer._reduce(into: &state, action: .fetchPopularGalleriesDone(.success([book]), revision: 0))
        _ = reducer._reduce(into: &state, action: .fetchFrontpageGalleriesDone(.success(old), revision: 0))
        _ = reducer._reduce(into: &state, action: .fetchToplistsGalleriesDone(15, .success(old), revision: 0))
        XCTAssertEqual(state.popularLoadingState, .loading)
        XCTAssertEqual(state.frontpageLoadingState, .loading)
        XCTAssertEqual(state.toplistsLoadingState[15], .loading)
        XCTAssertTrue(state.popularGalleries.isEmpty)
        XCTAssertTrue(state.frontpageGalleries.isEmpty)
        XCTAssertTrue(state.toplistsGalleries.isEmpty)
        let current = state.shelfRevisions[.frontpage, default: 0]
        _ = reducer._reduce(into: &state, action: .fetchFrontpageGalleriesDone(.success(old), revision: current))
        XCTAssertEqual(state.frontpageGalleries, [book])
        XCTAssertEqual(state.frontpageLoadingState, .idle)
        XCTAssertEqual(state.popularLoadingState, .loading)
    }

    @MainActor func testHomeWaitsForPreferencesBeforeRequestingShelves() async {
        var requests = [HomeSectionType]()
        let reducer = HomeReducer()
        let store = Store(initialState: HomeReducer.State()) {
            Reduce<HomeReducer.State, HomeReducer.Action> { state, action in
                switch action {
                case .fetchPopularGalleries: requests.append(.popular)
                case .fetchFrontpageGalleries: requests.append(.frontpage)
                case .fetchToplistsGalleries: requests.append(.toplists)
                default: return reducer._reduce(into: &state, action: action)
                }
                return .none
            }
        }
        let update = DefaultFilterChange(range: .popular, filter: sample)
        await store.send(.defaultFilterChanged(update)).finish()
        await store.send(.fetchAllGalleries).finish()
        XCTAssertTrue(requests.isEmpty)
        await store.send(.loadModules([.downloads, .frontpage])).finish()
        await store.send(.defaultFilterChanged(update)).finish()
        XCTAssertEqual(requests, [.frontpage])
        await store.send(.loadModules([.downloads, .popular])).finish()
        XCTAssertEqual(requests, [.frontpage, .popular])
    }

    @MainActor func testHomeEmptyPagesReplaceCardsButFailuresKeepCachedRows() {
        let reducer = HomeReducer()
        var state = HomeReducer.State()
        state.visibleSections = [.popular, .frontpage, .toplists]
        state.popularGalleries = [book]
        state.frontpageGalleries = [book]
        state.toplistsGalleries = [15: [book], 13: [book]]
        state.popularLoadingState = .loading
        state.frontpageLoadingState = .loading
        state.toplistsLoadingState[15] = .loading
        let failure = Result<(PageNumber, [Gallery]), AppError>.failure(.networkingFailed)
        _ = reducer._reduce(into: &state, action: .fetchPopularGalleriesDone(.failure(.networkingFailed), revision: 0))
        _ = reducer._reduce(into: &state, action: .fetchFrontpageGalleriesDone(failure, revision: 0))
        _ = reducer._reduce(into: &state, action: .fetchToplistsGalleriesDone(15, failure, revision: 0))
        XCTAssertEqual(state.popularGalleries, [book])
        XCTAssertEqual(state.frontpageGalleries, [book])
        XCTAssertEqual(state.toplistsGalleries[15], [book])
        state.popularLoadingState = .loading
        state.frontpageLoadingState = .loading
        state.toplistsLoadingState[15] = .loading
        let empty = (PageNumber(), [Gallery]())
        _ = reducer._reduce(into: &state, action: .fetchPopularGalleriesDone(.success([]), revision: 0))
        _ = reducer._reduce(into: &state, action: .fetchFrontpageGalleriesDone(.success(empty), revision: 0))
        _ = reducer._reduce(into: &state, action: .fetchToplistsGalleriesDone(15, .success(empty), revision: 0))
        XCTAssertTrue(state.popularGalleries.isEmpty)
        XCTAssertTrue(state.frontpageGalleries.isEmpty)
        XCTAssertNil(state.toplistsGalleries[15])
        XCTAssertEqual(state.toplistsGalleries[13], [book])
        XCTAssertEqual(state.popularLoadingState, .failed(.notFound))
        XCTAssertEqual(state.frontpageLoadingState, .failed(.notFound))
        XCTAssertEqual(state.toplistsLoadingState[15], .failed(.notFound))
        var popular = PopularReducer.State()
        popular.galleries = [book]
        _ = PopularReducer()._reduce(into: &popular, action: .fetchGalleriesDone(.success([]), revision: 0))
        XCTAssertEqual(popular.loadingState, .failed(.notFound))
        XCTAssertTrue(popular.galleries.isEmpty)
    }

    @MainActor func testHomeRestoresMissingToplistsOnly() async {
        var initial = HomeReducer.State()
        initial.visibleSections = [.downloads]
        initial.toplistsGalleries = [15: [book], 13: [book]]
        var requests = [Int]()
        let reducer = HomeReducer()
        let store = Store(initialState: initial) {
            Reduce<HomeReducer.State, HomeReducer.Action> { state, action in
                if case .fetchToplistsGalleries(let index, _) = action {
                    requests.append(index)
                    return .none
                }
                return reducer._reduce(into: &state, action: action)
            }
        }
        await store.send(.loadModules([.toplists])).finish()
        XCTAssertEqual(requests.sorted(), [11, 12])
        requests.removeAll()
        await store.send(.fetchAllGalleries).finish()
        XCTAssertEqual(requests.sorted(), [11, 12, 13, 15])
    }

    @MainActor func testHomeToplistsRetainOnlyVisiblePrefixAndKeepRanksIndependent() {
        let reducer = HomeReducer()
        var state = HomeReducer.State()
        state.visibleSections = [.toplists]
        let rows = (0..<100).map { _ in Gallery.empty }
        for type in ToplistsType.allCases {
            let index = type.categoryIndex
            _ = reducer._reduce(into: &state, action: .fetchToplistsGalleries(index))
            let response = HomeReducer.Action.fetchToplistsGalleriesDone(index, .success((.init(), rows)), revision: 0)
            _ = reducer._reduce(into: &state, action: response)
        }
        XCTAssertEqual(state.toplistsGalleries.count, 4)
        for list in state.toplistsGalleries.values {
            XCTAssertEqual(list, Array(rows.prefix(6)))
        }
    }

    @MainActor func testHomePopularDeduplicatesAfterLimitingToTen() {
        var rows = (0..<12).map { _ in Gallery.empty }
        for index in rows.indices {
            rows[index].title = index < 10 ? "Long duplicate | version \(index)" : "Short \(index)"
        }
        var state = HomeReducer.State()
        state.setPopularGalleries(rows)
        XCTAssertEqual(state.popularGalleries, [rows[0]])
        state.setPopularGalleries([])
        XCTAssertTrue(state.popularGalleries.isEmpty)
    }

    @MainActor func testHomePopularSelectionCostAndStableTies() {
        let rows = (0..<100).map { index in
            Gallery(gid: String(index), token: "", title: String(repeating: "読み物", count: 8 + (index * 17) % 10)
                        + String(format: " %03d", index), rating: 4, tags: [], category: .manga, pageCount: 1,
                    postedDate: .distantPast, coverURL: nil, galleryURL: nil)
        }
        let expected = rows.sorted { $0.title.count > $1.title.count }.prefix(6).map(\.id).sorted()
        var state = HomeReducer.State()
        var samples = [Double]()
        for round in 0...5 {
            let start = CFAbsoluteTimeGetCurrent()
            for _ in 0..<100 { state.setPopularGalleries(rows) }
            if round > 0 { samples.append((CFAbsoluteTimeGetCurrent() - start) * 1_000) }
            XCTAssertEqual(state.popularGalleries.map(\.id).sorted(), expected)
        }
        print("HomePopular 100x100 ms \(samples)")
    }
}
