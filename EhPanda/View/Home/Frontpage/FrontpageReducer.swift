//
//  FrontpageReducer.swift
//  EhPanda
//

import ComposableArchitecture

@Reducer
struct FrontpageReducer {
    @CasePathable
    enum Route: Equatable {
        case filters(EquatableVoid = .init())
        case detail(String)
    }

    private enum CancelID: CaseIterable {
        case fetchGalleries, fetchMoreGalleries
    }

    @ObservableState
    struct State: Equatable {
        var route: Route?
        var keyword = ""

        var filteredGalleries: [Gallery] {
            guard !keyword.isEmpty else { return galleries }
            return galleries.filter {
                GalleryLocalSearchMatcher.matches(
                    gallery: $0,
                    query: keyword
                )
            }
        }
        var galleries = [Gallery]()
        var pagination = GalleryCursorPagination()
        var pageNumber: PageNumber { pagination.page }
        var loadingState: LoadingState = .idle
        var footerLoadingState: LoadingState = .idle

        var filtersState = FiltersReducer.State()

        mutating func insertGalleries(_ galleries: [Gallery]) {
            self.galleries.appendUniqueGalleries(galleries)
        }
    }

    enum Action: BindableAction {
        case binding(BindingAction<State>)
        case setNavigation(Route?)
        case clearSubStates

        case teardown
        case fetchGalleries
        case fetchGalleriesDone(Result<(PageNumber, [Gallery]), AppError>, revision: Int)
        case fetchMoreGalleries
        case fetchMoreGalleriesDone(Result<(PageNumber, [Gallery]), AppError>, revision: Int)

        case filters(FiltersReducer.Action)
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
                state.filtersState = .init()
                return .none

            case .teardown:
                state.pagination.reset(filter: state.pagination.filter, keyword: state.pagination.keyword)
                state.loadingState = .idle
                state.footerLoadingState = .idle
                return .merge(CancelID.allCases.map(Effect.cancel(id:)))

            case .fetchGalleries:
                let filter = databaseClient.fetchFilterSynchronously(range: .global)
                state.pagination.reset(filter: filter)
                state.loadingState = .loading
                state.footerLoadingState = .idle
                return .merge(
                    .cancel(id: CancelID.fetchMoreGalleries),
                    .run { [pagination = state.pagination] send in
                        let response = await FrontpageGalleriesRequest(
                            filter: filter
                        ).response()
                        await send(.fetchGalleriesDone(response, revision: pagination.revision))
                    }
                    .cancellable(id: CancelID.fetchGalleries, cancelInFlight: true)
                )

            case .fetchGalleriesDone(let result, let revision):
                guard revision == state.pagination.revision else { return .none }
                state.loadingState = .idle
                switch result {
                case .success(let (pageNumber, galleries)):
                    state.galleries = galleries
                    state.pagination.advance(to: pageNumber, fallbackID: galleries.last?.id)
                    guard !galleries.isEmpty else {
                        if state.pagination.nextID != nil { return .send(.fetchMoreGalleries) }
                        state.loadingState = .failed(.notFound)
                        return .none
                    }
                    return .run { _ in await databaseClient.cacheGalleries(galleries) }
                case .failure(let error):
                    state.loadingState = .failed(error)
                    return .none
                }

            case .fetchMoreGalleries:
                let pagination = state.pagination
                guard let lastID = pagination.nextID, state.footerLoadingState != .loading
                else { return .none }
                state.footerLoadingState = .loading
                return .run { send in
                    let response = await MoreFrontpageGalleriesRequest(
                        filter: pagination.filter, lastID: lastID
                    ).response()
                    await send(.fetchMoreGalleriesDone(response, revision: pagination.revision))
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

            case .filters:
                return .none

            }
        }
        .haptics(
            unwrapping: \.route,
            case: \.filters,
            hapticsClient: hapticsClient
        )

        Scope(state: \.filtersState, action: \.filters, child: FiltersReducer.init)
    }
}
