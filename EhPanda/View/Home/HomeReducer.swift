//
//  HomeReducer.swift
//  EhPanda
//

import ComposableArchitecture

@Reducer
struct HomeReducer {
    @CasePathable
    enum Route: Equatable, Hashable {
        case detail(String)
        case section(HomeSectionType)
    }

    @ObservableState
    struct State: Equatable {
        var route: Route?
        var visibleSections = HomeSectionType.allCases

        var popularGalleries = [Gallery]()
        var popularLoadingState: LoadingState = .idle
        var frontpageGalleries = [Gallery]()
        var frontpageLoadingState: LoadingState = .idle
        var toplistsGalleries = [Int: [Gallery]]()
        var toplistsLoadingState = [Int: LoadingState]()

        var frontpageState = FrontpageReducer.State()
        var toplistsState = ToplistsReducer.State()
        var popularSectionState = PopularReducer.State()
        var popularState = PopularReducer.State()
        var watchedState = WatchedReducer.State()
        var historyState = HistoryReducer.State()

        mutating func setPopularGalleries(_ galleries: [Gallery]) {
            let sortedGalleries = galleries.sorted { lhs, rhs in
                lhs.title.count > rhs.title.count
            }
            var trimmedGalleries = Array(sortedGalleries.prefix(min(sortedGalleries.count, 10)))
                .removeDuplicates(by: \.trimmedTitle)
            if trimmedGalleries.count >= 6 {
                trimmedGalleries = Array(trimmedGalleries.prefix(6))
            }
            trimmedGalleries.shuffle()
            popularGalleries = trimmedGalleries
        }

        mutating func setFrontpageGalleries(_ galleries: [Gallery]) {
            frontpageGalleries = Array(galleries.prefix(min(galleries.count, 25)))
                .removeDuplicates(by: \.trimmedTitle)
        }
    }

    enum Action: BindableAction {
        case binding(BindingAction<State>)
        case setNavigation(Route?)
        case clearSubStates

        case loadModules([HomeSectionType])
        case defaultFilterChanged(DefaultFilterChange)
        case fetchAllGalleries
        case fetchAllToplistsGalleries
        case fetchPopularGalleries
        case fetchPopularGalleriesDone(Result<[Gallery], AppError>)
        case fetchFrontpageGalleries
        case fetchFrontpageGalleriesDone(Result<(PageNumber, [Gallery]), AppError>)
        case fetchToplistsGalleries(Int, Int? = nil)
        case fetchToplistsGalleriesDone(Int, Result<(PageNumber, [Gallery]), AppError>)

        case frontpage(FrontpageReducer.Action)
        case toplists(ToplistsReducer.Action)
        case popularSection(PopularReducer.Action)
        case popular(PopularReducer.Action)
        case watched(WatchedReducer.Action)
        case history(HistoryReducer.Action)
    }

    @Dependency(\.databaseClient) private var databaseClient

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
                state.frontpageState = .init()
                state.toplistsState = .init()
                state.popularSectionState = .init()
                return .merge(
                    .send(.frontpage(.teardown)),
                    .send(.toplists(.teardown)),
                    .send(.popularSection(.teardown))
                )

            case .defaultFilterChanged(let change):
                var effects = [Effect<Action>]()
                switch change.range {
                case .popular:
                    if state.popularState.filterOverride == change.filter { state.popularState.filterOverride = nil }
                    if state.popularSectionState.filterOverride == change.filter {
                        state.popularSectionState.filterOverride = nil
                    }
                    if state.popularState.filterOverride == nil, state.popularState.revision > 0,
                       state.popularState.filter != change.filter {
                        effects.append(.send(.popular(.fetchGalleries)))
                    }
                    if state.route == .section(.popular), state.popularSectionState.filterOverride == nil,
                       state.popularSectionState.filter != change.filter {
                        effects.append(.send(.popularSection(.fetchGalleries)))
                    }
                    state.popularGalleries = []
                    state.popularLoadingState = .idle
                    if state.visibleSections.contains(.popular) { effects.append(.send(.fetchPopularGalleries)) }
                case .frontpage:
                    if state.frontpageState.filterOverride == change.filter { state.frontpageState.filterOverride = nil }
                    if state.route == .section(.frontpage), state.frontpageState.filterOverride == nil,
                       state.frontpageState.pagination.filter != change.filter {
                        effects.append(.send(.frontpage(.fetchGalleries)))
                    }
                    state.frontpageGalleries = []
                    state.frontpageLoadingState = .idle
                    if state.visibleSections.contains(.frontpage) { effects.append(.send(.fetchFrontpageGalleries)) }
                case .watched:
                    if state.watchedState.filterOverride == change.filter { state.watchedState.filterOverride = nil }
                    if state.watchedState.filterOverride == nil, state.watchedState.pagination.revision > 0,
                       state.watchedState.pagination.filter != change.filter, CookieUtil.didLogin {
                        effects.append(.send(.watched(.fetchGalleries())))
                    }
                case .search:
                    break
                }
                return .merge(effects)

            case .loadModules(let sections):
                state.visibleSections = sections
                return fetchModules(state, refresh: false)

            case .fetchAllGalleries:
                return fetchModules(state, refresh: true)

            case .fetchAllToplistsGalleries:
                return .merge(
                    ToplistsType.allCases
                        .map { Action.fetchToplistsGalleries($0.categoryIndex) }
                        .map(Effect<Action>.send)
                )

            case .fetchPopularGalleries:
                guard state.popularLoadingState != .loading else { return .none }
                state.popularLoadingState = .loading
                let filter = databaseClient.fetchFilterSynchronously(range: .popular)
                return .run { send in
                    let response = await PopularGalleriesRequest(filter: filter).response()
                    await send(.fetchPopularGalleriesDone(response.map { $0.filter(filter.includes) }))
                }
                .cancellable(id: FilterRange.popular, cancelInFlight: true)

            case .fetchPopularGalleriesDone(let result):
                state.popularLoadingState = .idle
                switch result {
                case .success(let galleries):
                    guard !galleries.isEmpty else {
                        state.popularLoadingState = .failed(.notFound)
                        return .none
                    }
                    state.setPopularGalleries(galleries)
                    return .run(operation: { _ in await databaseClient.cacheGalleries(galleries) })
                case .failure(let error):
                    state.popularLoadingState = .failed(error)
                }
                return .none

            case .fetchFrontpageGalleries:
                guard state.frontpageLoadingState != .loading else { return .none }
                state.frontpageLoadingState = .loading
                let filter = databaseClient.fetchFilterSynchronously(range: .frontpage)
                return .run { send in
                    let response = await FrontpageGalleriesRequest(filter: filter).response()
                    await send(.fetchFrontpageGalleriesDone(response))
                }
                .cancellable(id: FilterRange.frontpage, cancelInFlight: true)

            case .fetchFrontpageGalleriesDone(let result):
                state.frontpageLoadingState = .idle
                switch result {
                case .success(let (_, galleries)):
                    guard !galleries.isEmpty else {
                        state.frontpageLoadingState = .failed(.notFound)
                        return .none
                    }
                    state.setFrontpageGalleries(galleries)
                    return .run(operation: { _ in await databaseClient.cacheGalleries(galleries) })
                case .failure(let error):
                    state.frontpageLoadingState = .failed(error)
                }
                return .none

            case .fetchToplistsGalleries(let index, let pageNum):
                guard state.toplistsLoadingState[index] != .loading else { return .none }
                state.toplistsLoadingState[index] = .loading
                return .run { send in
                    let response = await ToplistsGalleriesRequest(catIndex: index, pageNum: pageNum).response()
                    await send(.fetchToplistsGalleriesDone(index, response))
                }

            case .fetchToplistsGalleriesDone(let index, let result):
                state.toplistsLoadingState[index] = .idle
                switch result {
                case .success(let (_, galleries)):
                    guard !galleries.isEmpty else {
                        state.toplistsLoadingState[index] = .failed(.notFound)
                        return .none
                    }
                    state.toplistsGalleries[index] = galleries
                    return .run(operation: { _ in await databaseClient.cacheGalleries(galleries) })
                case .failure(let error):
                    state.toplistsLoadingState[index] = .failed(error)
                }
                return .none

            case .frontpage:
                return .none

            case .toplists:
                return .none

            case .popular, .popularSection:
                return .none

            case .watched:
                return .none

            case .history:
                return .none

            }
        }

        Scope(state: \.frontpageState, action: \.frontpage, child: FrontpageReducer.init)
        Scope(state: \.toplistsState, action: \.toplists, child: ToplistsReducer.init)
        Scope(state: \.popularSectionState, action: \.popularSection) { PopularReducer(isHomeSection: true) }
        Scope(state: \.popularState, action: \.popular, child: PopularReducer.init)
        Scope(state: \.watchedState, action: \.watched, child: WatchedReducer.init)
        Scope(state: \.historyState, action: \.history, child: HistoryReducer.init)
    }

    private func fetchModules(_ state: State, refresh: Bool) -> Effect<Action> {
        .merge(state.visibleSections.compactMap { section in
            switch section {
            case .popular where refresh || state.popularGalleries.isEmpty: .send(.fetchPopularGalleries)
            case .frontpage where refresh || state.frontpageGalleries.isEmpty: .send(.fetchFrontpageGalleries)
            case .toplists where refresh || state.toplistsGalleries.isEmpty: .send(.fetchAllToplistsGalleries)
            default: nil
            }
        })
    }
}
