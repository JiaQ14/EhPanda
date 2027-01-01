//
//  SearchRootReducer.swift
//  EhPanda
//

import ComposableArchitecture
import Foundation

enum SearchHistoryChange {
    case insert(String, session: Int? = BrowsingSession.recordingID), remove(String), clear
    static let didChange = Notification.Name("search.history.changed")

    func applying(to source: [String]) -> [String] {
        switch self {
        case .clear: return []
        case .remove(let query): return source.filter { !$0.caseInsensitiveEqualsTo(query) }
        case .insert(let text, let session):
            guard BrowsingSession.canRecord(session) else { return source }
            let query = TagSuggestionEngine.submittedText(text)
            guard !query.isEmpty else { return source }
            return Array(source.filter { !$0.caseInsensitiveEqualsTo(query) }.suffix(19)) + [query]
        }
    }
}

@Reducer
struct SearchRootReducer {
    @CasePathable
    enum Route: Equatable {
        case search
        case visual(VisualSearchResults)
        case history
        case filters(EquatableVoid = .init())
        case quickSearch(EquatableVoid = .init())
        case detail(String)
    }

    @ObservableState
    struct State: Equatable {
        var route: Route?
        var isRootVisible = false
        var keyword = ""
        var historyGalleries = [Gallery]()

        var historyKeywords = [String]()
        var quickSearchWords = [QuickSearchWord]()

        var searchState = SearchReducer.State()
        var historyState = HistoryReducer.State()
        var defaultFilter = Filter()
        var quickSearchState = QuickSearchReducer.State()

        // A push hides the root, while a sheet can leave it visible. Refresh
        // only when both the root is visible and the destination has closed.
        var refreshIfVisible: Effect<Action> {
            guard isRootVisible, route == nil else { return .none }
            return .merge(.send(.fetchDatabaseInfos), .send(.fetchHistoryGalleries))
        }
    }

    enum Action: BindableAction {
        case binding(BindingAction<State>)
        case setRootVisible(Bool)
        case setNavigation(Route?)
        case validateVisualScope
        case submitSearch(String)
        case clearSubStates
        case resetSubStates

        case restore(SavedGallerySearch)
        case historyChanged([String])
        case fetchDatabaseInfos
        case fetchDatabaseInfosDone(AppEnv.SearchPreferences)
        case removeHistoryKeyword(String)
        case fetchHistoryGalleries
        case fetchHistoryGalleriesDone([Gallery])

        case search(SearchReducer.Action)
        case history(HistoryReducer.Action)
        case applyFilter(Filter)
        case quickSearch(QuickSearchReducer.Action)
    }

    @Dependency(\.databaseClient) private var databaseClient
    @Dependency(\.hapticsClient) private var hapticsClient

    var body: some Reducer<State, Action> {
        BindingReducer()
            .onChange(of: \.route) { _, newValue in
                Reduce { _, _ in newValue == nil ? .send(.clearSubStates) : .none }
            }

        Reduce { state, action in
            switch action {
            case .binding:
                return .none

            case .setRootVisible(let visible):
                guard state.isRootVisible != visible else { return .none }
                state.isRootVisible = visible
                return state.refreshIfVisible

            case .validateVisualScope:
                guard case .visual(let results) = state.route, !results.scope.isCurrent else { return .none }
                state.route = nil
                return .send(.clearSubStates)

            case .setNavigation(let route):
                let previous = state.route
                guard previous != route else { return .none }
                state.route = route
                // A visual intent can replace the current destination without a pop.
                switch (previous, route) {
                case (nil, _), (.visual, .visual): return .none
                case (_, nil), (_, .visual): return .send(.clearSubStates)
                default: return .none
                }

            case .restore(let saved):
                guard !saved.query.isEmpty || saved.filter.isActive else { return .none }
                state.searchState.filterOverride = saved.filter
                state.searchState.results.sort = saved.sort
                state.keyword = saved.query
                state.route = .search
                return .send(.search(.fetchGalleries(saved.query)))

            case .submitSearch(let keyword):
                let query = TagSuggestionEngine.submittedText(keyword)
                guard !query.isEmpty else { return .none }
                state.keyword = query
                state.searchState.filterOverride = nil
                state.route = .search
                return .send(.search(.fetchGalleries(query)))

            case .clearSubStates:
                return .merge(
                    .cancel(id: state.historyState.scope),
                    .concatenate(
                        .merge(
                            .send(.search(.teardown)),
                            .send(.quickSearch(.teardown))
                        ),
                        .send(.resetSubStates)
                    ),
                    state.refreshIfVisible
                )

            case .resetSubStates:
                state.searchState = .init()
                state.historyState = .init()
                state.quickSearchState = .init()
                return .none

            case .historyChanged(let keywords):
                state.historyKeywords = keywords
                return .none

            case .fetchDatabaseInfos:
                return .run { @MainActor send in
                    send(.fetchDatabaseInfosDone(databaseClient.fetchSearchPreferences()))
                }

            case .fetchDatabaseInfosDone(let appEnv):
                state.defaultFilter = appEnv.searchFilter
                state.historyKeywords = appEnv.historyKeywords
                state.quickSearchWords = appEnv.quickSearchWords
                return .none

            case .removeHistoryKeyword(let keyword):
                let change = SearchHistoryChange.remove(keyword)
                state.historyKeywords = change.applying(to: state.historyKeywords)
                return .run { _ in await databaseClient.changeSearchHistory(change) }

            case .fetchHistoryGalleries:
                return .run { @MainActor send in
                    send(.fetchHistoryGalleriesDone(databaseClient.fetchHistoryGalleries(fetchLimit: 10)))
                }

            case .fetchHistoryGalleriesDone(let galleries):
                state.historyGalleries = galleries
                return .none

            case .search(.fetchGalleries(let keyword)):
                guard let keyword, !TagSuggestionEngine.submittedText(keyword).isEmpty else { return .none }
                let change = SearchHistoryChange.insert(keyword)
                state.historyKeywords = change.applying(to: state.historyKeywords)
                return .run { _ in await databaseClient.changeSearchHistory(change) }

            case .search:
                return .none

            case .history:
                return .none

            case .applyFilter(let filter):
                let query = TagSuggestionEngine.submittedText(state.keyword)
                guard filter.isValid, !query.isEmpty || filter.isActive else { return .none }
                state.searchState.filterOverride = filter
                state.route = .search
                return .send(.search(.fetchGalleries(query)))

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

        Scope(state: \.searchState, action: \.search, child: SearchReducer.init)
        Scope(state: \.historyState, action: \.history, child: HistoryReducer.init)
        Scope(state: \.quickSearchState, action: \.quickSearch, child: QuickSearchReducer.init)
    }
}
