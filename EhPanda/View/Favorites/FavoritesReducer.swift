//
//  FavoritesReducer.swift
//  EhPanda
//

import SwiftUI
import IdentifiedCollections
import ComposableArchitecture

private extension PageNumber {
    func favoritesCursor(fallbackID: String?) -> String? {
        guard let id = nextGalleryID ?? fallbackID, let timestamp = lastItemTimestamp else { return nil }
        return id + "-" + timestamp
    }
}

@Reducer
struct FavoritesReducer {
    private enum CancelID: Hashable {
        case request(Int)
    }

    @CasePathable
    enum Route: Equatable {
        case quickSearch(EquatableVoid = .init())
        case detail(String)
    }

    @ObservableState
    struct State: Equatable {
        var route: Route?
        var keyword = ""
        var submittedKeyword = ""
        var requestRevision = 0
        var activeRequests = [Int: Int]()

        var index = -1
        var sortOrder: FavoritesSortOrder?

        var rawGalleries = [Int: [Gallery]]()
        var rawPageNumber = [Int: PageNumber]()
        private var cursors = [Int: GalleryCursorHistory]()
        var rawLoadingState = [Int: LoadingState]()
        var rawFooterLoadingState = [Int: LoadingState]()

        var galleries: [Gallery]? {
            rawGalleries[index]
        }
        var pageNumber: PageNumber? {
            rawPageNumber[index]
        }
        var loadingState: LoadingState? {
            rawLoadingState[index]
        }
        var footerLoadingState: LoadingState? {
            rawFooterLoadingState[index]
        }

        var quickSearchState = QuickSearchReducer.State()

        mutating func insertGalleries(index: Int, galleries: [Gallery]) {
            rawGalleries[index, default: []].appendUniqueGalleries(galleries)
        }

        mutating func beginSearch(keyword: String?, sortOrder: FavoritesSortOrder?) -> Int {
            let query = (keyword ?? self.keyword).trimmingCharacters(in: .whitespacesAndNewlines)
            let order = sortOrder ?? self.sortOrder
            // A pull to refresh keeps the visible page and footer until the replacement succeeds.
            if query != submittedKeyword || order != self.sortOrder {
                rawGalleries.removeAll()
                rawPageNumber.removeAll()
                cursors.removeAll()
                rawLoadingState.removeAll()
                rawFooterLoadingState.removeAll()
                activeRequests.removeAll()
            }
            self.keyword = query
            submittedKeyword = query
            self.sortOrder = order
            rawLoadingState[index] = .loading
            rawFooterLoadingState[index] = .idle
            return beginRequest(index: index)
        }

        mutating func replaceGalleries(index: Int, page: PageNumber, galleries: [Gallery]) {
            cursors[index] = nil
            rawPageNumber[index] = page
            rawGalleries[index] = galleries.removeDuplicates(by: \.id)
        }

        mutating func beginRequest(index: Int) -> Int {
            requestRevision += 1
            activeRequests[index] = requestRevision
            return requestRevision
        }

        mutating func advance(index: Int, page: PageNumber, galleries: [Gallery]) -> Bool {
            let current = rawPageNumber[index]?.favoritesCursor(fallbackID: rawGalleries[index]?.last?.id)
            let next = page.favoritesCursor(fallbackID: galleries.last?.id)
            rawPageNumber[index] = page
            return page.hasNextPage() && cursors[index, default: .init()].advance(from: current, to: next)
        }

        func paginationRequest(index: Int) -> MoreFavoritesGalleriesRequest? {
            guard let pageNumber = rawPageNumber[index], pageNumber.hasNextPage(),
                  rawLoadingState[index] != .loading,
                  rawFooterLoadingState[index] != .loading,
                  let lastID = pageNumber.nextGalleryID ?? rawGalleries[index]?.last?.id,
                  let timestamp = pageNumber.lastItemTimestamp
            else { return nil }
            return MoreFavoritesGalleriesRequest(
                favIndex: index, lastID: lastID, lastTimestamp: timestamp, keyword: submittedKeyword
            )
        }
    }

    enum Action: BindableAction {
        case binding(BindingAction<State>)
        case setNavigation(Route?)
        case setFavoritesIndex(Int)
        case onNotLoginViewButtonTapped

        case fetchGalleries(String? = nil, FavoritesSortOrder? = nil)
        case fetchGalleriesDone(Int, Int, Result<(PageNumber, FavoritesSortOrder?, [Gallery]), AppError>)
        case fetchMoreGalleries(Int? = nil)
        case fetchMoreGalleriesDone(Int, Int, Result<(PageNumber, FavoritesSortOrder?, [Gallery]), AppError>)

        case quickSearch(QuickSearchReducer.Action)
    }

    @Dependency(\.databaseClient) private var databaseClient
    @Dependency(\.hapticsClient) private var hapticsClient

    var body: some Reducer<State, Action> {
        BindingReducer()
            .onChange(of: \.keyword) { oldValue, newValue in
                Reduce { _, _ in
                    guard !oldValue.isEmpty, newValue.isEmpty else { return .none }
                    return .send(.fetchGalleries())
                }
            }

        Reduce { state, action in
            switch action {
            case .binding:
                return .none

            case .setNavigation(let route):
                let previous = state.route
                state.route = route
                if case .quickSearch = previous, route != previous {
                    let scope = state.quickSearchState.cancellationScope
                    state.quickSearchState = .init()
                    return .cancel(id: scope)
                }
                return .none

            case .setFavoritesIndex(let index):
                state.index = index
                guard state.galleries == nil, state.loadingState != .loading else { return .none }
                return .send(.fetchGalleries(state.submittedKeyword))

            case .onNotLoginViewButtonTapped:
                return .none

            case .fetchGalleries(let keyword, let sortOrder):
                let previousRequests = state.activeRequests.keys.map { $0 }
                let revision = state.beginSearch(keyword: keyword, sortOrder: sortOrder)
                let request = FavoritesGalleriesRequest(
                    favIndex: state.index, keyword: state.submittedKeyword, sortOrder: state.sortOrder
                )
                return .merge(
                    previousRequests.filter { state.activeRequests[$0] == nil }
                        .map { .cancel(id: CancelID.request($0)) }
                    + [.run { send in
                        let response = await request.response()
                        await send(.fetchGalleriesDone(request.favIndex, revision, response))
                    }.cancellable(id: CancelID.request(state.index), cancelInFlight: true)]
                )

            case .fetchGalleriesDone(let targetFavIndex, let revision, let result):
                guard state.activeRequests[targetFavIndex] == revision else { return .none }
                state.activeRequests[targetFavIndex] = nil
                state.rawLoadingState[targetFavIndex] = .idle
                switch result {
                case .success(let (pageNumber, sortOrder, galleries)):
                    state.replaceGalleries(index: targetFavIndex, page: pageNumber, galleries: galleries)
                    state.sortOrder = sortOrder ?? state.sortOrder
                    guard !galleries.isEmpty else {
                        state.rawLoadingState[targetFavIndex] = .failed(.notFound)
                        guard pageNumber.hasNextPage(), pageNumber.nextGalleryID != nil else { return .none }
                        return .send(.fetchMoreGalleries(targetFavIndex))
                    }
                    return .run(operation: { _ in await databaseClient.cacheGalleries(galleries) })
                case .failure(let error):
                    if state.rawGalleries[targetFavIndex]?.isEmpty != false {
                        state.rawLoadingState[targetFavIndex] = .failed(error)
                    }
                }
                return .none

            case .fetchMoreGalleries(let targetIndex):
                let index = targetIndex ?? state.index
                guard let request = state.paginationRequest(index: index) else { return .none }
                state.rawFooterLoadingState[index] = .loading
                let revision = state.beginRequest(index: index)
                return .run { send in
                    let response = await request.response()
                    await send(.fetchMoreGalleriesDone(index, revision, response))
                }
                .cancellable(id: CancelID.request(index), cancelInFlight: true)

            case .fetchMoreGalleriesDone(let targetFavIndex, let revision, let result):
                guard state.activeRequests[targetFavIndex] == revision else { return .none }
                state.activeRequests[targetFavIndex] = nil
                state.rawFooterLoadingState[targetFavIndex] = .idle
                switch result {
                case .success(let (pageNumber, sortOrder, galleries)):
                    let previousCount = state.rawGalleries[targetFavIndex]?.count ?? 0
                    let advanced = state.advance(index: targetFavIndex, page: pageNumber, galleries: galleries)
                    state.insertGalleries(index: targetFavIndex, galleries: galleries)
                    state.sortOrder = sortOrder ?? state.sortOrder
                    if pageNumber.hasNextPage(), !advanced {
                        state.rawFooterLoadingState[targetFavIndex] = .failed(.parseFailed)
                    }
                    if state.rawGalleries[targetFavIndex]?.count == previousCount {
                        if advanced { return .send(.fetchMoreGalleries(targetFavIndex)) }
                        if previousCount == 0 {
                            state.rawLoadingState[targetFavIndex] = .failed(
                                pageNumber.hasNextPage() ? .parseFailed : .notFound
                            )
                        }
                        return .none
                    }
                    state.rawLoadingState[targetFavIndex] = .idle
                    return .run { _ in await databaseClient.cacheGalleries(galleries) }

                case .failure(let error):
                    if state.rawGalleries[targetFavIndex]?.isEmpty != false {
                        state.rawLoadingState[targetFavIndex] = .failed(error)
                    }
                    state.rawFooterLoadingState[targetFavIndex] = .failed(error)
                }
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

        Scope(state: \.quickSearchState, action: \.quickSearch, child: QuickSearchReducer.init)
    }
}
