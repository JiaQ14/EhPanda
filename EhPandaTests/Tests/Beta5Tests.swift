import XCTest
import ComposableArchitecture
@testable import EhPanda

final class Beta5Tests: XCTestCase {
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
