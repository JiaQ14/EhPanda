//
//  SearchReducer.swift
//  EhPanda
//

import ComposableArchitecture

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
        var requestRevision = 0

        var galleries = [Gallery]()
        var pageNumber = PageNumber()
        var loadingState: LoadingState = .idle
        var footerLoadingState: LoadingState = .idle

        var filtersState = FiltersReducer.State()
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

        case teardown
        case fetchGalleries(String? = nil)
        case fetchGalleriesDone(Result<(PageNumber, [Gallery]), AppError>, revision: Int = 0)
        case fetchMoreGalleries
        case fetchMoreGalleriesDone(Result<(PageNumber, [Gallery]), AppError>, revision: Int = 0)

        case filters(FiltersReducer.Action)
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
                state.filtersState = .init()
                state.quickSearchState = .init()
                return .none

            case .teardown:
                return .merge(CancelID.allCases.map(Effect.cancel(id:)))

            case .fetchGalleries(let keyword):
                let submittedKeyword = TagSuggestionEngine.submittedText(keyword ?? state.lastKeyword)
                guard !submittedKeyword.isEmpty else { return .none }
                guard state.loadingState != .loading || submittedKeyword != state.lastKeyword else { return .none }
                if let keyword = keyword {
                    state.keyword = TagSuggestionEngine.normalizedText(keyword)
                }
                if submittedKeyword != state.lastKeyword { state.galleries = [] }
                state.lastKeyword = submittedKeyword
                state.loadingState = .loading
                state.footerLoadingState = .idle
                state.requestRevision += 1
                state.pageNumber.resetPages()
                let filter = databaseClient.fetchFilterSynchronously(range: .search)
                return .merge(
                    .cancel(id: CancelID.fetchMoreGalleries),
                    .run { [lastKeyword = state.lastKeyword, revision = state.requestRevision] send in
                        let response = await SearchGalleriesRequest(keyword: lastKeyword, filter: filter).response()
                        await send(.fetchGalleriesDone(response, revision: revision))
                    }
                    .cancellable(id: CancelID.fetchGalleries, cancelInFlight: true)
                )

            case .fetchGalleriesDone(let result, let revision):
                guard revision == state.requestRevision else { return .none }
                state.loadingState = .idle
                switch result {
                case .success(let (pageNumber, galleries)):
                    state.pageNumber = pageNumber
                    state.galleries = galleries
                    guard !galleries.isEmpty else {
                        state.loadingState = .failed(.notFound)
                        guard pageNumber.hasNextPage() else { return .none }
                        return .send(.fetchMoreGalleries)
                    }
                    return .run(operation: { _ in await databaseClient.cacheGalleries(galleries) })
                case .failure(let error):
                    state.loadingState = .failed(error)
                }
                return .none

            case .fetchMoreGalleries:
                let pageNumber = state.pageNumber
                guard pageNumber.hasNextPage(),
                      state.loadingState != .loading,
                      state.footerLoadingState != .loading,
                      let lastID = pageNumber.nextGalleryID ?? state.galleries.last?.id
                else { return .none }
                state.footerLoadingState = .loading
                let filter = databaseClient.fetchFilterSynchronously(range: .search)
                return .run { [lastKeyword = state.lastKeyword, revision = state.requestRevision] send in
                    let response = await MoreSearchGalleriesRequest(
                        keyword: lastKeyword, filter: filter, lastID: lastID
                    )
                    .response()
                    await send(.fetchMoreGalleriesDone(response, revision: revision))
                }
                .cancellable(id: CancelID.fetchMoreGalleries)

            case .fetchMoreGalleriesDone(let result, let revision):
                guard revision == state.requestRevision else { return .none }
                state.footerLoadingState = .idle
                switch result {
                case .success(let (pageNumber, galleries)):
                    let previousCursor = state.pageNumber.nextGalleryID
                    state.pageNumber = pageNumber
                    state.insertGalleries(galleries)

                    var effects: [Effect<Action>] = [
                        .run(operation: { _ in await databaseClient.cacheGalleries(galleries) })
                    ]
                    if galleries.isEmpty, pageNumber.hasNextPage() {
                        if pageNumber.nextGalleryID == previousCursor {
                            state.footerLoadingState = .failed(.parseFailed)
                        } else {
                            effects.append(.send(.fetchMoreGalleries))
                        }
                    } else if !galleries.isEmpty {
                        state.loadingState = .idle
                    }
                    return .merge(effects)

                case .failure(let error):
                    state.footerLoadingState = .failed(error)
                }
                return .none

            case .filters:
                return .none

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

        Scope(state: \.filtersState, action: \.filters, child: FiltersReducer.init)
        Scope(state: \.quickSearchState, action: \.quickSearch, child: QuickSearchReducer.init)
    }
}
