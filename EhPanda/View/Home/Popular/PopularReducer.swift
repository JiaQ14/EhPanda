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

        var filteredGalleries: [Gallery] {
            guard !keyword.isEmpty else { return galleries }
            let matcher = GalleryLocalSearchMatcher(keyword)
            return galleries.filter { matcher.matches($0) }
        }
        var galleries = [Gallery]()
        var loadingState: LoadingState = .idle

        var filtersState = FiltersReducer.State()
    }

    enum Action: BindableAction {
        case binding(BindingAction<State>)
        case setNavigation(Route?)
        case clearSubStates

        case teardown
        case fetchGalleries
        case fetchGalleriesDone(Result<[Gallery], AppError>)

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
                return .cancel(id: requestID)

            case .fetchGalleries:
                guard state.loadingState != .loading else { return .none }
                state.loadingState = .loading
                let filter = databaseClient.fetchFilterSynchronously(range: .global)
                return .run { send in
                    let response = await PopularGalleriesRequest(filter: filter).response()
                    await send(.fetchGalleriesDone(response))
                }
                .cancellable(id: requestID)

            case .fetchGalleriesDone(let result):
                state.loadingState = .idle
                switch result {
                case .success(let galleries):
                    guard !galleries.isEmpty else {
                        state.loadingState = .failed(.notFound)
                        return .none
                    }
                    state.galleries = galleries
                    return .run(operation: { _ in await databaseClient.cacheGalleries(galleries) })
                case .failure(let error):
                    state.loadingState = .failed(error)
                }
                return .none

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
