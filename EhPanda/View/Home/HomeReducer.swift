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
        var visibleSections = [HomeSectionType]()
        var shelfRevisions = [HomeSectionType: Int]()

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

        // Discard responses already enqueued before cancellation, even if the shelf is shown again.
        mutating func invalidate(_ section: HomeSectionType) -> Effect<Action> {
            shelfRevisions[section, default: 0] &+= 1
            switch section {
            case .popular: popularLoadingState = .idle
            case .frontpage: frontpageLoadingState = .idle
            case .toplists: toplistsLoadingState.removeAll()
            default: break
            }
            return .cancel(id: section)
        }

        mutating func setPopularGalleries(_ galleries: [Gallery]) {
            // Count grapheme clusters once per title and sort indices, not gallery values.
            let ranked = galleries.indices.map { (index: $0, length: galleries[$0].title.count) }
                .sorted { $0.length > $1.length }
            var seen = Set<String>()
            var selected = [Gallery]()
            for entry in ranked.prefix(10) {
                let gallery = galleries[entry.index]
                guard seen.insert(gallery.trimmedTitle).inserted else { continue }
                selected.append(gallery)
                if selected.count == 6 { break }
            }
            selected.shuffle()
            popularGalleries = selected
        }

        mutating func setFrontpageGalleries(_ galleries: [Gallery]) {
            frontpageGalleries = Array(galleries.prefix(25))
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
        case fetchPopularGalleriesDone(Result<[Gallery], AppError>, revision: Int)
        case fetchFrontpageGalleries
        case fetchFrontpageGalleriesDone(Result<(PageNumber, [Gallery]), AppError>, revision: Int)
        case fetchToplistsGalleries(Int, Int? = nil)
        case fetchToplistsGalleriesDone(Int, Result<(PageNumber, [Gallery]), AppError>, revision: Int)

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
                    effects.append(state.invalidate(.popular))
                    if state.visibleSections.contains(.popular) { effects.append(.send(.fetchPopularGalleries)) }
                case .frontpage:
                    if state.frontpageState.filterOverride == change.filter {
                        state.frontpageState.filterOverride = nil
                    }
                    if state.route == .section(.frontpage), state.frontpageState.filterOverride == nil,
                       state.frontpageState.pagination.filter != change.filter {
                        effects.append(.send(.frontpage(.fetchGalleries)))
                    }
                    state.frontpageGalleries = []
                    effects.append(state.invalidate(.frontpage))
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
                var effects = [Effect<Action>]()
                for section in [HomeSectionType.popular, .frontpage, .toplists]
                    where state.visibleSections.contains(section) && !sections.contains(section) {
                    effects.append(state.invalidate(section))
                }
                state.visibleSections = sections
                effects.append(fetchModules(state, refresh: false))
                return .merge(effects)

            case .fetchAllGalleries:
                return fetchModules(state, refresh: true)

            case .fetchAllToplistsGalleries:
                return fetchToplists(state, refresh: true)

            case .fetchPopularGalleries:
                guard state.visibleSections.contains(.popular), state.popularLoadingState != .loading
                else { return .none }
                let revision = state.shelfRevisions[.popular, default: 0]
                state.popularLoadingState = .loading
                let filter = databaseClient.fetchFilterSynchronously(range: .popular)
                return .run { send in
                    let response = await PopularGalleriesRequest(filter: filter).response()
                    let filtered = response.map { $0.filter(filter.includes) }
                    await send(.fetchPopularGalleriesDone(filtered, revision: revision))
                }
                .cancellable(id: HomeSectionType.popular)

            case .fetchPopularGalleriesDone(let result, let revision):
                guard state.popularLoadingState == .loading, revision == state.shelfRevisions[.popular, default: 0]
                else { return .none }
                state.popularLoadingState = .idle
                switch result {
                case .success(let galleries):
                    guard !galleries.isEmpty else {
                        state.popularGalleries = []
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
                guard state.visibleSections.contains(.frontpage), state.frontpageLoadingState != .loading
                else { return .none }
                let revision = state.shelfRevisions[.frontpage, default: 0]
                state.frontpageLoadingState = .loading
                let filter = databaseClient.fetchFilterSynchronously(range: .frontpage)
                return .run { send in
                    let response = await FrontpageGalleriesRequest(filter: filter).response()
                    await send(.fetchFrontpageGalleriesDone(response, revision: revision))
                }
                .cancellable(id: HomeSectionType.frontpage)

            case .fetchFrontpageGalleriesDone(let result, let revision):
                guard state.frontpageLoadingState == .loading, revision == state.shelfRevisions[.frontpage, default: 0]
                else { return .none }
                state.frontpageLoadingState = .idle
                switch result {
                case .success(let (_, galleries)):
                    guard !galleries.isEmpty else {
                        state.frontpageGalleries = []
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
                guard state.visibleSections.contains(.toplists), state.toplistsLoadingState[index] != .loading
                else { return .none }
                let revision = state.shelfRevisions[.toplists, default: 0]
                state.toplistsLoadingState[index] = .loading
                return .run { send in
                    let response = await ToplistsGalleriesRequest(catIndex: index, pageNum: pageNum).response()
                    await send(.fetchToplistsGalleriesDone(index, response, revision: revision))
                }
                .cancellable(id: HomeSectionType.toplists)

            case .fetchToplistsGalleriesDone(let index, let result, let revision):
                guard state.toplistsLoadingState[index] == .loading,
                      revision == state.shelfRevisions[.toplists, default: 0] else { return .none }
                state.toplistsLoadingState[index] = .idle
                switch result {
                case .success(let (_, galleries)):
                    guard !galleries.isEmpty else {
                        state.toplistsGalleries[index] = nil
                        state.toplistsLoadingState[index] = .failed(.notFound)
                        return .none
                    }
                    // The shelf shows three entries on iPhone and at most six on iPad.
                    state.toplistsGalleries[index] = Array(galleries.prefix(6))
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
            case .toplists: fetchToplists(state, refresh: refresh)
            default: nil
            }
        })
    }

    private func fetchToplists(_ state: State, refresh: Bool) -> Effect<Action> {
        guard state.visibleSections.contains(.toplists) else { return .none }
        return .merge(ToplistsType.allCases.compactMap { type in
            let index = type.categoryIndex
            guard state.toplistsLoadingState[index] != .loading,
                  refresh || state.toplistsGalleries[index]?.isEmpty != false else { return nil }
            return .send(.fetchToplistsGalleries(index))
        })
    }
}
