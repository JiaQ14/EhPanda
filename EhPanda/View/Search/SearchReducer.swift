//
//  SearchReducer.swift
//  EhPanda
//

import ComposableArchitecture
import Foundation

struct GallerySearchClient: DependencyKey {
    var fetch: @Sendable (String, Filter, String?) async -> Result<(PageNumber, [Gallery]), AppError>

    static let liveValue = Self { keyword, filter, lastID in
        if let lastID {
            return await MoreSearchGalleriesRequest(keyword: keyword, filter: filter, lastID: lastID).response()
        }
        return await SearchGalleriesRequest(keyword: keyword, filter: filter).response()
    }
    static let testValue = Self { _, _, _ in .failure(.unknown) }
    static let previewValue = testValue
}

extension DependencyValues {
    var gallerySearchClient: GallerySearchClient {
        get { self[GallerySearchClient.self] }
        set { self[GallerySearchClient.self] = newValue }
    }
}

enum GallerySearchOrder: String, Codable, CaseIterable {
    case site, rating, pages, title

    var label: String {
        switch self {
        case .site: L10n.Localizable.Beta.original
        case .rating: L10n.Localizable.GalleryInfosView.Title.averageRating
        case .pages: L10n.Localizable.GalleryInfosView.Title.pageCount
        case .title: L10n.Localizable.Books.title
        }
    }

    func apply(_ items: [Gallery]) -> [Gallery] {
        switch self {
        case .site: items
        case .rating: items.sorted { $0.rating > $1.rating }
        case .pages: items.sorted { $0.pageCount > $1.pageCount }
        case .title: items.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
    }
}

struct GallerySearchResults: Equatable {
    var sort = GallerySearchOrder.site {
        didSet {
            guard oldValue != sort else { return }
            sortedPages = sort == .site ? [] : sort.apply(galleries)
        }
    }
    private(set) var galleries = [Gallery]()
    private var sortedPages = [Gallery]()
    var displayed: [Gallery] { sort == .site ? galleries : sortedPages }
    private(set) var pageNumber = PageNumber()
    private var cursors = GalleryCursorHistory()

    mutating func resetPagination() {
        pageNumber.resetPages()
        cursors = .init()
    }

    mutating func replace(_ items: [Gallery], page: PageNumber = .init()) {
        resetPagination()
        pageNumber = page
        galleries = items.removeDuplicates(by: \.id)
        sortedPages = sort == .site ? [] : sort.apply(galleries)
    }

    enum PageResult { case added, skip, end, invalid }

    mutating func append(_ items: [Gallery], page: PageNumber) -> PageResult {
        let current = pageNumber.nextGalleryID ?? galleries.last?.id
        let next = page.nextGalleryID ?? items.last?.id
        let advanced = page.hasNextPage() && cursors.advance(from: current, to: next)
        pageNumber = page
        let start = galleries.count
        galleries.appendUniqueGalleries(items)
        guard galleries.count > start else {
            if advanced { return .skip }
            return page.hasNextPage() ? .invalid : .end
        }
        // Keep earlier pages in place when a later page finishes loading.
        if sort != .site { sortedPages.append(contentsOf: sort.apply(Array(galleries.dropFirst(start)))) }
        if page.hasNextPage(), !advanced { pageNumber.resetPages() }
        return .added
    }
}

struct SavedGallerySearch: Codable, Equatable, Identifiable {
    var id = UUID()
    var query: String
    var filter: Filter
    var sort: GallerySearchOrder
    var name = ""
    var title: String { name.isEmpty ? (query.isEmpty ? filter.summary : query) : name }
    var subtitle: String {
        [!name.isEmpty ? query : "", !name.isEmpty || !query.isEmpty ? filter.summary : "", sort.label]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

struct SearchFavorites: Codable, Equatable {
    var pinned: [String] = []
    var aliases: [String: String]?

    mutating func updatePin(_ original: String, query: String, title: String) {
        let value = TagSuggestionEngine.submittedText(query)
        guard !value.isEmpty, let index = pinned.firstIndex(of: original) else { return }
        pinned[index] = value
        if original != value {
            pinned = pinned.enumerated().compactMap { $0 == index || $1 != value ? $1 : nil }
        }
        var names = aliases ?? [:]
        names[original] = nil
        names[value] = title.isEmpty ? nil : title
        aliases = names.isEmpty ? nil : names
    }

    var searches: [SavedGallerySearch] = []

    mutating func togglePin(_ query: String) {
        if pinned.contains(query) {
            pinned.removeAll { $0 == query }
            aliases?[query] = nil
        }
        else { pinned.insert(query, at: 0) }
    }

    mutating func save(_ saved: SavedGallerySearch) {
        searches.removeAll { $0.query == saved.query && $0.filter == saved.filter && $0.sort == saved.sort }
        searches.insert(saved, at: 0)
    }
}

@Reducer
struct SearchReducer {
    @CasePathable
    enum Route: Equatable {
        case filters(EquatableVoid = .init())
        case quickSearch(EquatableVoid = .init())
        case detail(String)
    }

    private enum CancelID: CaseIterable {
        case fetchGalleries, fetchMoreGalleries
    }

    @ObservableState
    struct State: Equatable {
        var route: Route?
        var keyword = ""
        var lastKeyword = ""
        var results = GallerySearchResults()
        var filterOverride: Filter?
        var committedFilter = Filter()
        var requestRevision = 0

        var loadingState: LoadingState = .idle
        var footerLoadingState: LoadingState = .idle

        var quickSearchState = QuickSearchReducer.State()
    }

    enum Action: BindableAction {
        case binding(BindingAction<State>)
        case setNavigation(Route?)
        case clearSubStates
        case resetSubStates

        case teardown
        case loadPreset(SavedGallerySearch)
        case fetchGalleries(String? = nil)
        case fetchGalleriesDone(Result<(PageNumber, [Gallery]), AppError>, revision: Int = 0)
        case fetchMoreGalleries
        case fetchMoreGalleriesDone(Result<(PageNumber, [Gallery]), AppError>, revision: Int = 0)

        case applyFilter(Filter)
        case quickSearch(QuickSearchReducer.Action)
    }

    @Dependency(\.databaseClient) private var databaseClient
    @Dependency(\.gallerySearchClient) private var gallerySearchClient
    @Dependency(\.hapticsClient) private var hapticsClient

    var body: some Reducer<State, Action> {
        BindingReducer()
            .onChange(of: \.route) { _, newValue in
                Reduce({ _, _ in newValue == nil ? .send(.clearSubStates) : .none })
            }

        Reduce { state, action in
            switch action {
            case .binding:
                return .none

            case .setNavigation(let route):
                state.route = route
                return route == nil ? .send(.clearSubStates) : .none

            case .clearSubStates:
                return .concatenate(
                    .send(.quickSearch(.teardown)),
                    .send(.resetSubStates)
                )

            case .resetSubStates:
                state.quickSearchState = .init()
                return .none

            case .teardown:
                return .merge(CancelID.allCases.map(Effect.cancel(id:)))

            case .loadPreset(let preset):
                state.filterOverride = preset.filter
                state.results.sort = preset.sort
                state.route = nil
                return .send(.fetchGalleries(preset.query))

            case .fetchGalleries(let keyword):
                let submittedKeyword = TagSuggestionEngine.submittedText(keyword ?? state.lastKeyword)
                guard !submittedKeyword.isEmpty || state.filterOverride?.isActive == true ||
                        (keyword == nil && state.requestRevision > 0) else { return .none }
                let filter = state.filterOverride ?? databaseClient.fetchFilterSynchronously(range: .search)
                guard state.loadingState != .loading || submittedKeyword != state.lastKeyword
                    || filter != state.committedFilter else { return .none }
                if let keyword = keyword {
                    state.keyword = TagSuggestionEngine.normalizedText(keyword)
                }
                if submittedKeyword != state.lastKeyword || filter != state.committedFilter {
                    state.results.replace([])
                } else {
                    state.results.resetPagination()
                }
                state.committedFilter = filter
                state.lastKeyword = submittedKeyword
                state.loadingState = .loading
                state.footerLoadingState = .idle
                state.requestRevision += 1
                return .merge(
                    .cancel(id: CancelID.fetchMoreGalleries),
                    .run { [lastKeyword = state.lastKeyword, revision = state.requestRevision] send in
                        let response = await gallerySearchClient.fetch(lastKeyword, filter, nil)
                        await send(.fetchGalleriesDone(response, revision: revision))
                    }
                    .cancellable(id: CancelID.fetchGalleries, cancelInFlight: true)
                )

            case .fetchGalleriesDone(let result, let revision):
                guard revision == state.requestRevision else { return .none }
                state.loadingState = .idle
                switch result {
                case .success(let (pageNumber, galleries)):
                    state.results.replace(galleries, page: pageNumber)
                    guard !galleries.isEmpty else {
                        if pageNumber.hasNextPage(), pageNumber.nextGalleryID != nil {
                            return .send(.fetchMoreGalleries)
                        }
                        state.loadingState = .failed(.notFound)
                        return .none
                    }
                    return .run(operation: { _ in await databaseClient.cacheGalleries(galleries) })
                case .failure(let error):
                    state.loadingState = .failed(error)
                }
                return .none

            case .fetchMoreGalleries:
                let pageNumber = state.results.pageNumber
                guard pageNumber.hasNextPage(),
                      state.loadingState != .loading,
                      state.footerLoadingState != .loading,
                      let lastID = pageNumber.nextGalleryID ?? state.results.galleries.last?.id
                else { return .none }
                state.footerLoadingState = .loading
                let filter = state.committedFilter
                return .run { [lastKeyword = state.lastKeyword, revision = state.requestRevision] send in
                    let response = await gallerySearchClient.fetch(lastKeyword, filter, lastID)
                    await send(.fetchMoreGalleriesDone(response, revision: revision))
                }
                .cancellable(id: CancelID.fetchMoreGalleries)

            case .fetchMoreGalleriesDone(let result, let revision):
                guard revision == state.requestRevision else { return .none }
                state.footerLoadingState = .idle
                switch result {
                case .success(let (pageNumber, galleries)):
                    switch state.results.append(galleries, page: pageNumber) {
                    case .added:
                        state.loadingState = .idle
                        return .run { _ in await databaseClient.cacheGalleries(galleries) }
                    case .skip:
                        return .send(.fetchMoreGalleries)
                    case .end:
                        if state.results.galleries.isEmpty { state.loadingState = .failed(.notFound) }
                    case .invalid:
                        state.footerLoadingState = .failed(.parseFailed)
                        if state.results.galleries.isEmpty { state.loadingState = .failed(.parseFailed) }
                    }
                case .failure(let error):
                    if state.results.galleries.isEmpty { state.loadingState = .failed(error) }
                    state.footerLoadingState = .failed(error)
                }
                return .none

            case .applyFilter(let filter):
                guard filter.isValid, filter != state.committedFilter else { return .none }
                state.filterOverride = filter
                return .send(.fetchGalleries())

            case .quickSearch:
                return .none
            }
        }
        .haptics(
            unwrapping: \.route,
            case: \.quickSearch,
            hapticsClient: hapticsClient
        )
        .haptics(
            unwrapping: \.route,
            case: \.filters,
            hapticsClient: hapticsClient
        )

        Scope(state: \.quickSearchState, action: \.quickSearch, child: QuickSearchReducer.init)
    }
}
