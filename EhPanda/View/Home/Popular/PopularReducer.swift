//
//  PopularReducer.swift
//  EhPanda
//

import ComposableArchitecture

@Reducer
struct PopularReducer {
    @dynamicMemberLookup @CasePathable
    enum Route: Equatable {
        case filters(EquatableVoid = .unique)
        case detail(String)
    }

    private enum CancelID: Hashable {
        case fetchGalleries(isHomeSection: Bool)
    }

    private let requestID: CancelID

    init() {
        self.init(isHomeSection: false)
    }

    init(isHomeSection: Bool) {
        requestID = .fetchGalleries(isHomeSection: isHomeSection)
    }

    @ObservableState
    struct State: Equatable {
        var route: Route?
        var keyword = ""

        var filter = Filter()
        var revision = 0

        var filteredGalleries: [Gallery] {
            guard !keyword.isEmpty || filter.isActive else { return galleries }
            let matcher = GalleryLocalSearchMatcher(keyword)
            return galleries.filter { filter.includes($0) && matcher.matches($0) }
        }
        var galleries = [Gallery]()
        var loadingState: LoadingState = .idle

        var filterOverride: Filter?
    }

    enum Action: BindableAction {
        case binding(BindingAction<State>)
        case setNavigation(Route?)

        case teardown
        case fetchGalleries
        case fetchGalleriesDone(Result<[Gallery], AppError>, revision: Int)

        case applyFilter(Filter)
    }

    @Dependency(\.databaseClient) private var databaseClient
    @Dependency(\.hapticsClient) private var hapticsClient

    var body: some Reducer<State, Action> {
        BindingReducer()

        Reduce { state, action in
            switch action {
            case .binding:
                return .none

            case .setNavigation(let route):
                state.route = route
                return .none

            case .teardown:
                state.revision &+= 1
                state.loadingState = .idle
                return .cancel(id: requestID)

            case .fetchGalleries:
                let filter = state.filterOverride ?? databaseClient.fetchFilterSynchronously(range: .popular)
                if state.loadingState == .loading, state.filter.included == filter.included {
                    state.filter = filter
                    return .none
                }
                if state.filter.included != filter.included { state.galleries = [] }
                state.filter = filter
                state.loadingState = .loading
                state.revision &+= 1
                return .run { [revision = state.revision] send in
                    let response = await PopularGalleriesRequest(filter: filter).response()
                    await send(.fetchGalleriesDone(response, revision: revision))
                }
                .cancellable(id: requestID, cancelInFlight: true)

            case .fetchGalleriesDone(let result, let revision):
                guard revision == state.revision else { return .none }
                state.loadingState = .idle
                switch result {
                case .success(let galleries):
                    state.galleries = galleries
                    guard !galleries.isEmpty else {
                        state.loadingState = .failed(.notFound)
                        return .none
                    }
                    return .run(operation: { _ in await databaseClient.cacheGalleries(galleries) })
                case .failure(let error):
                    state.loadingState = .failed(error)
                }
                return .none

            case .applyFilter(let draft):
                let filter = draft.forPopular
                guard filter.isValid, filter != state.filter else { return .none }
                state.filterOverride = filter
                if filter.included != state.filter.included { return .send(.fetchGalleries) }
                state.filter = filter
                return .none
            }
        }
        .haptics(
            unwrapping: \.route,
            case: \.filters,
            hapticsClient: hapticsClient
        )
    }
}
