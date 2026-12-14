//
//  HistoryReducer.swift
//  EhPanda
//

import Foundation
import ComposableArchitecture

@Reducer
struct HistoryReducer {
    @CasePathable
    enum Route: Equatable {
        case detail(String)
        case clearHistory
    }

    @ObservableState
    struct State: Equatable {
        var route: Route?
        var keyword = ""

        var matched: [Gallery]?
        var filteredGalleries: [Gallery] { keyword.isEmpty ? galleries : matched ?? galleries }
        var scope = UUID()
        var galleries = [Gallery]()
        var loadingState: LoadingState = .idle

        mutating func clearResults() {
            scope = UUID()
            galleries.removeAll()
            matched = nil
            loadingState = .failed(.notFound)
        }
    }

    enum Action: BindableAction {
        case binding(BindingAction<State>)
        case setNavigation(Route?)
        case clearHistoryGalleries

        case fetchGalleries
        case fetchGalleriesDone([Gallery], scope: UUID)
        case filter
        case filtered(String, [Gallery], scope: UUID)
    }

    @Dependency(\.databaseClient) private var databaseClient

    var body: some Reducer<State, Action> {
        BindingReducer()

        Reduce { state, action in
            switch action {
            case .binding(\.keyword):
                return .send(.filter)

            case .binding:
                return .none

            case .filter:
                let query = state.keyword
                let scope = state.scope
                guard !query.isEmpty else {
                    state.matched = nil
                    return .cancel(id: scope)
                }
                return .run { [galleries = state.galleries] send in
                    try await Task.sleep(for: .milliseconds(120))
                    let matcher = GalleryLocalSearchMatcher(query)
                    var matches = [Gallery]()
                    for (index, gallery) in galleries.enumerated() {
                        if index.isMultiple(of: 128) { try Task.checkCancellation() }
                        if matcher.matches(gallery) { matches.append(gallery) }
                    }
                    await send(.filtered(query, matches, scope: scope))
                }.cancellable(id: scope, cancelInFlight: true)

            case .filtered(let query, let galleries, let scope):
                if state.scope == scope, state.keyword == query { state.matched = galleries }
                return .none

            case .setNavigation(let route):
                state.route = route
                return .none

            case .clearHistoryGalleries:
                return .run { _ in await databaseClient.clearHistoryGalleries() }

            case .fetchGalleries:
                guard state.loadingState != .loading else { return .none }
                state.loadingState = .loading
                return .run { [scope = state.scope] send in
                    let historyGalleries = await databaseClient.historySnapshot()
                    await send(.fetchGalleriesDone(historyGalleries, scope: scope))
                }

            case .fetchGalleriesDone(let galleries, let scope):
                guard state.scope == scope else { return .none }
                state.galleries = galleries
                if galleries.isEmpty {
                    state.loadingState = .failed(.notFound)
                } else {
                    state.loadingState = .idle
                }
                state.matched = nil
                return state.keyword.isEmpty ? .none : .send(.filter)

            }
        }
    }
}
