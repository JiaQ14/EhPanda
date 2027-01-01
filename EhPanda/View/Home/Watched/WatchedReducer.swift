//
//  WatchedReducer.swift
//  EhPanda
//

import ComposableArchitecture

@Reducer
struct WatchedReducer {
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
        var hasCriteria: Bool { !pagination.keyword.isEmpty || pagination.filter.isActive }

        var galleries = [Gallery]()
        var pagination = GalleryCursorPagination()
        var pageNumber: PageNumber { pagination.page }
        var loadingState: LoadingState = .idle
        var footerLoadingState: LoadingState = .idle

        var filterOverride: Filter?
        var quickSearchState = QuickSearchReducer.State()

        mutating func insertGalleries(_ galleries: [Gallery]) {
            self.galleries.appendUniqueGalleries(galleries)
        }
    }

    enum Action: BindableAction {
        case binding(BindingAction<State>)
        case setNavigation(Route?)
        case clearSubStates
        case resetSubStates
        case onNotLoginViewButtonTapped
        case resetCriteria

        case teardown
        case fetchGalleries(String? = nil)
        case fetchGalleriesDone(Result<(PageNumber, [Gallery]), AppError>, revision: Int)
        case fetchMoreGalleries
        case fetchMoreGalleriesDone(Result<(PageNumber, [Gallery]), AppError>, revision: Int)

        case applyFilter(Filter)
        case quickSearch(QuickSearchReducer.Action)
    }

    @Dependency(\.databaseClient) private var databaseClient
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

            case .onNotLoginViewButtonTapped:
                return .none

            case .teardown:
                state.pagination.reset(filter: state.pagination.filter, keyword: state.pagination.keyword)
                state.loadingState = .idle
                state.footerLoadingState = .idle
                return .merge(CancelID.allCases.map(Effect.cancel(id:)))

            case .fetchGalleries(let keyword):
                let filter = state.filterOverride ?? databaseClient.fetchFilterSynchronously(range: .watched)
                let query = keyword.map(TagSuggestionEngine.submittedText) ?? state.pagination.keyword
                if let keyword { state.keyword = keyword }
                let criteriaChanged = state.pagination.beginRefresh(filter: filter, keyword: query)
                if criteriaChanged { state.galleries = [] }
                state.loadingState = .loading
                state.footerLoadingState = .idle
                return .merge(
                    .cancel(id: CancelID.fetchMoreGalleries),
                    .run { [revision = state.pagination.revision] send in
                        let response = await WatchedGalleriesRequest(
                            filter: filter, keyword: query
                        ).response()
                        await send(.fetchGalleriesDone(response, revision: revision))
                    }
                    .cancellable(id: CancelID.fetchGalleries, cancelInFlight: true)
                )

            case .fetchGalleriesDone(let result, let revision):
                guard revision == state.pagination.revision else { return .none }
                state.loadingState = .idle
                switch result {
                case .success(let (pageNumber, galleries)):
                    state.galleries = galleries
                    state.pagination.replace(with: pageNumber, fallbackID: galleries.last?.id)
                    guard !galleries.isEmpty else {
                        if state.pagination.nextID != nil { return .send(.fetchMoreGalleries) }
                        state.loadingState = .failed(.notFound)
                        return .none
                    }
                    return .run { _ in await databaseClient.cacheGalleries(galleries) }
                case .failure(let error):
                    if state.galleries.isEmpty { state.loadingState = .failed(error) }
                    return .none
                }

            case .fetchMoreGalleries:
                let pagination = state.pagination
                guard let lastID = pagination.nextID,
                      state.loadingState != .loading, state.footerLoadingState != .loading
                else { return .none }
                state.footerLoadingState = .loading
                let revision = pagination.revision
                return .run { [filter = pagination.filter, keyword = pagination.keyword] send in
                    let response = await MoreWatchedGalleriesRequest(
                        filter: filter, lastID: lastID, keyword: keyword
                    ).response()
                    await send(.fetchMoreGalleriesDone(response, revision: revision))
                }
                .cancellable(id: CancelID.fetchMoreGalleries, cancelInFlight: true)

            case .fetchMoreGalleriesDone(let result, let revision):
                guard revision == state.pagination.revision else { return .none }
                state.footerLoadingState = .idle
                switch result {
                case .success(let (pageNumber, galleries)):
                    let previousCount = state.galleries.count
                    state.insertGalleries(galleries)
                    state.pagination.advance(to: pageNumber, fallbackID: galleries.last?.id)
                    if previousCount == state.galleries.count {
                        if state.pagination.nextID != nil { return .send(.fetchMoreGalleries) }
                        if state.galleries.isEmpty { state.loadingState = .failed(.notFound) }
                        return .none
                    }
                    state.loadingState = .idle
                    return .run { _ in await databaseClient.cacheGalleries(galleries) }
                case .failure(let error):
                    if state.galleries.isEmpty { state.loadingState = .failed(error) }
                    state.footerLoadingState = .failed(error)
                    return .none
                }

            case .quickSearch:
                return .none

            case .resetCriteria:
                state.filterOverride = Filter()
                return .send(.fetchGalleries(""))

            case .applyFilter(let filter):
                guard filter.isValid, filter != state.pagination.filter else { return .none }
                state.filterOverride = filter
                return .send(.fetchGalleries())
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
