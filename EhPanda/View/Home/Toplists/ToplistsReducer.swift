//
//  ToplistsReducer.swift
//  EhPanda
//

import ComposableArchitecture

@Reducer
struct ToplistsReducer {
    @dynamicMemberLookup @CasePathable
    enum Route: Equatable {
        case detail(String)
    }

    private enum CancelID: Hashable {
        case fetchGalleries(ToplistsType), fetchMoreGalleries(ToplistsType)
    }

    @ObservableState
    struct State: Equatable {
        var route: Route?
        var keyword = ""
        var jumpPageIndex = ""
        var jumpPageAlertPresented = false

        var type: ToplistsType = .yesterday

        var filteredGalleries: [Gallery]? {
            guard !keyword.isEmpty else { return galleries }
            return galleries?.filter {
                GalleryLocalSearchMatcher.matches(
                    gallery: $0,
                    query: keyword
                )
            }
        }

        var rawGalleries = [ToplistsType: [Gallery]]()
        var revisions = [ToplistsType: Int]()
        var rawPageNumber = [ToplistsType: PageNumber]()
        var rawLoadingState = [ToplistsType: LoadingState]()
        var rawFooterLoadingState = [ToplistsType: LoadingState]()

        var galleries: [Gallery]? {
            rawGalleries[type]
        }
        var pageNumber: PageNumber? {
            rawPageNumber[type]
        }
        var loadingState: LoadingState? {
            rawLoadingState[type]
        }
        var footerLoadingState: LoadingState? {
            rawFooterLoadingState[type]
        }
        var isJumpPageIndexValid: Bool {
            guard let index = Int(jumpPageIndex), let pageNumber else { return false }
            return index > 0 && index <= pageNumber.maximum + 1
        }

        mutating func insertGalleries(type: ToplistsType, galleries: [Gallery]) {
            rawGalleries[type]?.appendUniqueGalleries(galleries)
        }
    }

    enum Action: BindableAction {
        case binding(BindingAction<State>)
        case setNavigation(Route?)
        case setToplistsType(ToplistsType)
        case clearSubStates

        case performJumpPage
        case presentJumpPageAlert

        case teardown
        case fetchGalleries(Int? = nil)
        case fetchGalleriesDone(ToplistsType, Result<(PageNumber, [Gallery]), AppError>, revision: Int)
        case fetchMoreGalleries
        case fetchMoreGalleriesDone(ToplistsType, Result<(PageNumber, [Gallery]), AppError>, revision: Int)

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

            case .setToplistsType(let type):
                state.type = type
                guard state.galleries?.isEmpty != false else { return .none }
                return .send(.fetchGalleries())

            case .clearSubStates:
                return .none

            case .performJumpPage:
                guard let index = Int(state.jumpPageIndex),
                      let pageNumber = state.pageNumber,
                      index > 0, index <= pageNumber.maximum + 1 else {
                    return .run(operation: { _ in hapticsClient.generateNotificationFeedback(.error) })
                }
                state.jumpPageAlertPresented = false
                return .send(.fetchGalleries(index - 1))

            case .presentJumpPageAlert:
                state.jumpPageIndex = String((state.pageNumber?.current ?? 0) + 1)
                state.jumpPageAlertPresented = true
                return .run(operation: { _ in hapticsClient.generateFeedback(.light) })

            case .teardown:
                state.revisions.removeAll()
                state.rawLoadingState.removeAll()
                state.rawFooterLoadingState.removeAll()
                return .merge(ToplistsType.allCases.flatMap { type in
                    [Effect<Action>.cancel(id: CancelID.fetchGalleries(type)),
                     Effect<Action>.cancel(id: CancelID.fetchMoreGalleries(type))]
                })

            case .fetchGalleries(let pageNum):
                let type = state.type
                let revision = (state.revisions[type] ?? 0) &+ 1
                state.revisions[type] = revision
                state.rawLoadingState[type] = .loading
                state.rawFooterLoadingState[type] = .idle
                state.rawPageNumber[type] = PageNumber()
                return .merge(
                    .cancel(id: CancelID.fetchMoreGalleries(type)),
                    .run { send in
                        let response = await ToplistsGalleriesRequest(
                            catIndex: type.categoryIndex, pageNum: pageNum
                        ).response()
                        await send(.fetchGalleriesDone(type, response, revision: revision))
                    }
                    .cancellable(id: CancelID.fetchGalleries(type), cancelInFlight: true)
                )

            case .fetchGalleriesDone(let type, let result, let revision):
                guard state.revisions[type] == revision else { return .none }
                state.rawLoadingState[type] = .idle
                switch result {
                case .success(let (pageNumber, galleries)):
                    state.rawPageNumber[type] = pageNumber
                    state.rawGalleries[type] = galleries
                    guard !galleries.isEmpty else {
                        if type == state.type, pageNumber.hasNextPage() { return .send(.fetchMoreGalleries) }
                        state.rawLoadingState[type] = .failed(.notFound)
                        return .none
                    }
                    return .run { _ in await databaseClient.cacheGalleries(galleries) }
                case .failure(let error):
                    state.rawLoadingState[type] = .failed(error)
                    return .none
                }

            case .fetchMoreGalleries:
                let type = state.type
                guard let pageNumber = state.pageNumber, pageNumber.hasNextPage(),
                      let revision = state.revisions[type], state.footerLoadingState != .loading
                else { return .none }
                state.rawFooterLoadingState[type] = .loading
                let pageNum = pageNumber.current + 1
                return .run { send in
                    let response = await MoreToplistsGalleriesRequest(
                        catIndex: type.categoryIndex, pageNum: pageNum
                    ).response()
                    await send(.fetchMoreGalleriesDone(type, response, revision: revision))
                }
                .cancellable(id: CancelID.fetchMoreGalleries(type), cancelInFlight: true)

            case .fetchMoreGalleriesDone(let type, let result, let revision):
                guard state.revisions[type] == revision else { return .none }
                state.rawFooterLoadingState[type] = .idle
                switch result {
                case .success(let (pageNumber, galleries)):
                    guard let previous = state.rawPageNumber[type], pageNumber.current > previous.current else {
                        state.rawFooterLoadingState[type] = .failed(.parseFailed)
                        if state.rawGalleries[type]?.isEmpty != false {
                            state.rawLoadingState[type] = .failed(.parseFailed)
                        }
                        return .none
                    }
                    state.rawPageNumber[type] = pageNumber
                    let previousCount = state.rawGalleries[type]?.count
                    state.insertGalleries(type: type, galleries: galleries)
                    if previousCount == state.rawGalleries[type]?.count {
                        if type == state.type, pageNumber.hasNextPage() { return .send(.fetchMoreGalleries) }
                        if previousCount == 0 { state.rawLoadingState[type] = .failed(.notFound) }
                        return .none
                    }
                    state.rawLoadingState[type] = .idle
                    return .run { _ in await databaseClient.cacheGalleries(galleries) }
                case .failure(let error):
                    if state.rawGalleries[type]?.isEmpty != false { state.rawLoadingState[type] = .failed(error) }
                    state.rawFooterLoadingState[type] = .failed(error)
                    return .none
                }
            }
        }
    }
}
