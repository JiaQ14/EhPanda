//
//  DetailSearchReducer.swift
//  EhPanda
//

import Foundation
import ComposableArchitecture

@Reducer
struct DetailSearchReducer {
    @dynamicMemberLookup @CasePathable
    enum Route: Equatable {
        case filters(EquatableVoid = .unique)
        case quickSearch(EquatableVoid = .unique)
        case detail(String)
    }

    private enum CancelOperation: CaseIterable {
        case fetchGalleries, fetchMoreGalleries
    }

    private typealias CancelID = ReducerCancellationID<CancelOperation>

    @ObservableState
    struct State: Equatable {
        var cancellationScope = UUID()
        var route: Route?
        var keyword = ""
        var lastKeyword = ""
        var committedFilter = Filter()
        var presetFilter: Filter?
        var results = GallerySearchResults()
        var requestRevision = 0

        var loadingState: LoadingState = .idle
        var footerLoadingState: LoadingState = .idle

        var detailState: Heap<DetailReducer.State?>
        var filtersState = FiltersReducer.State()
        var quickDetailSearchState = QuickSearchReducer.State()

        init() {
            detailState = .init(.init())
        }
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

        case detail(DetailReducer.Action)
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
                if case .filters = route { state.filtersState.localSearch = state.presetFilter }
                state.route = route
                return route == nil ? .send(.clearSubStates) : .none

            case .clearSubStates:
                return .concatenate(
                    .merge(
                        .send(.detail(.teardown)),
                        .send(.quickSearch(.teardown))
                    ),
                    .send(.resetSubStates)
                )

            case .resetSubStates:
                state.detailState.wrappedValue = .init()
                state.filtersState = .init()
                state.quickDetailSearchState = .init()
                return .none

            case .teardown:
                var effects = CancelOperation.allCases.map {
                    Effect<Action>.cancel(id: cancelID($0, state: state))
                }
                if state.detailState.wrappedValue != nil {
                    effects.append(.send(.detail(.teardown)))
                }
                effects.append(.send(.quickSearch(.teardown)))
                return .merge(effects)

            case .loadPreset(let preset):
                state.presetFilter = preset.filter
                state.results.sort = preset.sort
                state.route = nil
                return .send(.fetchGalleries(preset.query))

            case .fetchGalleries(let keyword):
                let submittedKeyword = TagSuggestionEngine.submittedText(keyword ?? state.lastKeyword)
                guard !submittedKeyword.isEmpty else { return .none }
                let filter = state.presetFilter ?? databaseClient.fetchFilterSynchronously(range: .search)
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
                state.lastKeyword = submittedKeyword
                state.loadingState = .loading
                state.footerLoadingState = .idle
                state.requestRevision += 1
                state.committedFilter = filter
                return .merge(
                    .run { [change = SearchHistoryChange.insert(submittedKeyword)] _ in
                        if keyword != nil { await databaseClient.changeSearchHistory(change) }
                    },
                    .cancel(id: cancelID(.fetchMoreGalleries, state: state)),
                    .run { [lastKeyword = state.lastKeyword, revision = state.requestRevision] send in
                        let response = await SearchGalleriesRequest(keyword: lastKeyword, filter: filter).response()
                        await send(.fetchGalleriesDone(response, revision: revision))
                    }
                    .cancellable(id: cancelID(.fetchGalleries, state: state), cancelInFlight: true)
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
                    let response = await MoreSearchGalleriesRequest(
                        keyword: lastKeyword, filter: filter, lastID: lastID
                    )
                    .response()
                    await send(.fetchMoreGalleriesDone(response, revision: revision))
                }
                .cancellable(id: cancelID(.fetchMoreGalleries, state: state))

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

            case .detail:
                return .none

            case .filters(.syncFilter(.search)):
                if state.presetFilter != nil { state.presetFilter = state.filtersState.searchFilter }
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
        Scope(state: \.quickDetailSearchState, action: \.quickSearch, child: QuickSearchReducer.init)
    }

    private func cancelID(_ operation: CancelOperation, state: State) -> CancelID {
        CancelID(scope: state.cancellationScope, operation: operation)
    }
}
