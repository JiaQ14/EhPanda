//
//  DetailReducer.swift
//  EhPanda
//

import SwiftUI
import Foundation
import ComposableArchitecture

@Reducer
struct DetailReducer {
    @CasePathable
    enum Route: Equatable {
        case reading(EquatableVoid = .init())
        case archives(URL, URL)
        case torrents(EquatableVoid = .init())
        case previews
        case comments(URL)
        case share(URL)
        case postComment(EquatableVoid = .init())
        case newDawn(Greeting)
        case detailSearch(String)
        case tagDetail(TagDetail)
        case galleryInfos(Gallery, GalleryDetail)
    }

    private enum CancelOperation: CaseIterable {
        case fetchDatabaseInfos, fetchGalleryDetail, observeCache
        case rateGallery, favorGallery, unfavorGallery, postComment, voteTag
        case postCommentFocus, ratingConfirmation
    }

    private typealias CancelID = ReducerCancellationID<CancelOperation>

    @ObservableState
    struct State: Equatable {
        var cancellationScope = UUID()
        var route: Route?
        var commentContent = ""
        var postCommentFocused = false

        var showsNewDawnGreeting = false
        var showsUserRating = false
        var showsFullTitle = false
        var userRating = 0

        var apiKey = ""
        var loadingState: LoadingState = .idle
        var gallery: Gallery = .empty
        var galleryDetail: GalleryDetail?
        var galleryTags = [GalleryTag]()
        var galleryPreviewURLs = [Int: URL]()
        var galleryComments = [GalleryComment]()
        var cacheItem: GalleryCacheItem?

        var readingState = ReadingReducer.State()
        var archivesState = ArchivesReducer.State()
        var torrentsState = TorrentsReducer.State()
        var previewsState = PreviewsReducer.State()
        var commentsState: Heap<CommentsReducer.State?>
        var galleryInfosState = GalleryInfosReducer.State()
        var detailSearchState: Heap<DetailSearchReducer.State?>

        init() {
            commentsState = .init(nil)
            detailSearchState = .init(nil)
        }

        mutating func updateRating(value: DragGesture.Value) {
            let rating = Int(value.location.x / 31 * 2) + 1
            userRating = min(max(rating, 1), 10)
        }
    }

    indirect enum Action: BindableAction {
        case binding(BindingAction<State>)
        case setNavigation(Route?)
        case clearSubStates
        case resetSubStates
        case onPostCommentAppear
        case onAppear(String, Bool)
        case onPreviewAppear(String)

        case toggleShowFullTitle
        case toggleShowUserRating
        case setCommentContent(String)
        case setPostCommentFocused(Bool)
        case updateRating(DragGesture.Value)
        case confirmRating(DragGesture.Value)
        case confirmRatingDone

        case syncGalleryTags
        case syncGalleryDetail
        case syncGalleryPreviewURLs
        case syncGalleryComments
        case syncGreeting(Greeting)
        case syncPreviewConfig(PreviewConfig)
        case saveGalleryHistory
        case updateReadingProgress(Int)

        case teardown
        case fetchDatabaseInfos(String, recordsHistory: Bool = true)
        case fetchDatabaseInfosDone(GalleryState)
        case fetchGalleryDetail
        case fetchGalleryDetailDone(Result<(GalleryDetail, GalleryState, String, Greeting?), AppError>)
        case observeCache(String)
        case cacheItemUpdated(GalleryCacheItem?)
        case enqueueCache(CacheDownloadOptions)
        case pauseCache
        case resumeCache(CacheDownloadOptions)
        case deleteCache

        case rateGallery
        case favorGallery(Int)
        case unfavorGallery
        case postComment(URL)
        case voteTag(String, Int)
        case anyGalleryOpsDone(Result<Any, AppError>)

        case reading(ReadingReducer.Action)
        case archives(ArchivesReducer.Action)
        case torrents(TorrentsReducer.Action)
        case previews(PreviewsReducer.Action)
        case comments(CommentsReducer.Action)
        case galleryInfos(GalleryInfosReducer.Action)
        case detailSearch(DetailSearchReducer.Action)
    }

    @Dependency(\.databaseClient) private var databaseClient
    @Dependency(\.hapticsClient) private var hapticsClient
    @Dependency(\.cookieClient) private var cookieClient
    @Dependency(\.cacheClient) private var cacheClient

    func coreReducer(self: Reduce<State, Action>) -> some Reducer<State, Action> {
        Reduce { state, action in
            switch action {
            case .binding:
                return .none

            case .setNavigation(let route):
                if case .some(.previews) = route {
                    state.previewsState.gallery = state.gallery
                    state.previewsState.previewURLs.merge(
                        state.galleryPreviewURLs,
                        uniquingKeysWith: { _, new in new }
                    )
                }
                state.route = route
                return route == nil ? .send(.clearSubStates) : .none

            case .clearSubStates:
                var teardownEffects: [Effect<Action>] = [
                    .cancel(id: cancelID(.postCommentFocus, state: state)),
                    .cancel(id: cancelID(.ratingConfirmation, state: state)),
                    .send(.reading(.teardown)),
                    .send(.archives(.teardown)),
                    .send(.torrents(.teardown)),
                    .send(.previews(.teardown))
                ]
                if state.commentsState.wrappedValue != nil {
                    teardownEffects.append(.send(.comments(.teardown)))
                }
                if state.detailSearchState.wrappedValue != nil {
                    teardownEffects.append(.send(.detailSearch(.teardown)))
                }
                return .concatenate(
                    .merge(teardownEffects),
                    .send(.resetSubStates)
                )

            case .resetSubStates:
                state.readingState = .init()
                state.archivesState = .init()
                state.torrentsState = .init()
                state.previewsState = .init()
                state.commentsState.wrappedValue = .init()
                state.commentContent = .init()
                state.postCommentFocused = false
                state.galleryInfosState = .init()
                state.detailSearchState.wrappedValue = .init()
                return .none

            case .onPostCommentAppear:
                return .run { send in
                    try await Task.sleep(for: .milliseconds(750))
                    await send(.setPostCommentFocused(true))
                }
                .cancellable(
                    id: cancelID(.postCommentFocus, state: state),
                    cancelInFlight: true
                )

            case .onAppear(let gid, let showsNewDawnGreeting):
                state.showsNewDawnGreeting = showsNewDawnGreeting
                if state.detailSearchState.wrappedValue == nil {
                    state.detailSearchState.wrappedValue = .init()
                }
                if state.commentsState.wrappedValue == nil {
                    state.commentsState.wrappedValue = .init()
                }
                return .merge(
                    .send(.fetchDatabaseInfos(gid)),
                    .send(.observeCache(gid))
                )

            case .onPreviewAppear(let gid):
                return .merge(
                    .send(.fetchDatabaseInfos(gid, recordsHistory: false)),
                    .send(.observeCache(gid))
                )

            case .toggleShowFullTitle:
                state.showsFullTitle.toggle()
                return .run(operation: { _ in hapticsClient.generateFeedback(.soft) })

            case .toggleShowUserRating:
                state.showsUserRating.toggle()
                return .run(operation: { _ in hapticsClient.generateFeedback(.soft) })

            case .setCommentContent(let content):
                state.commentContent = content
                return .none

            case .setPostCommentFocused(let isFocused):
                state.postCommentFocused = isFocused
                return .none

            case .updateRating(let value):
                state.updateRating(value: value)
                return .none

            case .confirmRating(let value):
                state.updateRating(value: value)
                return .merge(
                    .send(.rateGallery),
                    .run(operation: { _ in hapticsClient.generateFeedback(.soft) }),
                    .run { send in
                        try await Task.sleep(for: .seconds(1))
                        await send(.confirmRatingDone)
                    }
                    .cancellable(
                        id: cancelID(.ratingConfirmation, state: state),
                        cancelInFlight: true
                    )
                )

            case .confirmRatingDone:
                state.showsUserRating = false
                return .none

            case .syncGalleryTags:
                return .run { [state] _ in
                    await databaseClient.updateGalleryTags(gid: state.gallery.id, tags: state.galleryTags)
                }

            case .syncGalleryDetail:
                guard let detail = state.galleryDetail else { return .none }
                return .run(operation: { _ in await databaseClient.cacheGalleryDetail(detail) })

            case .syncGalleryPreviewURLs:
                return .run { [state] _ in
                    await databaseClient
                        .updatePreviewURLs(gid: state.gallery.id, previewURLs: state.galleryPreviewURLs)
                }

            case .syncGalleryComments:
                return .run { [state] _ in
                    await databaseClient.updateComments(gid: state.gallery.id, comments: state.galleryComments)
                }

            case .syncGreeting(let greeting):
                return .run(operation: { _ in await databaseClient.updateGreeting(greeting) })

            case .syncPreviewConfig(let config):
                return .run { [state] _ in
                    await databaseClient.updatePreviewConfig(gid: state.gallery.id, config: config)
                }

            case .saveGalleryHistory:
                return .run { [state] _ in
                    await databaseClient.updateLastOpenDate(gid: state.gallery.id)
                    await SystemSearchIndexService.shared.synchronizeCurrent(using: databaseClient)
                }

            case .updateReadingProgress(let progress):
                return .run { [state] _ in
                    await databaseClient.updateReadingProgress(gid: state.gallery.id, progress: progress)
                }

            case .teardown:
                var effects = CancelOperation.allCases.map {
                    Effect<Action>.cancel(id: cancelID($0, state: state))
                }
                effects.append(contentsOf: [
                    .send(.reading(.teardown)),
                    .send(.archives(.teardown)),
                    .send(.torrents(.teardown)),
                    .send(.previews(.teardown))
                ])
                if state.commentsState.wrappedValue != nil {
                    effects.append(.send(.comments(.teardown)))
                }
                if state.detailSearchState.wrappedValue != nil {
                    effects.append(.send(.detailSearch(.teardown)))
                }
                return .merge(effects)

            case .fetchDatabaseInfos(let gid, let recordsHistory):
                let gallery = databaseClient.fetchGallery(gid: gid)
                    ?? (state.gallery.id == gid ? state.gallery : nil)
                guard let gallery else { return .none }
                state.gallery = gallery
                if let detail = databaseClient.fetchGalleryDetail(gid: gid) {
                    state.galleryDetail = detail
                }
                var effects: [Effect<Action>] = [
                    .run { [galleryID = state.gallery.id] send in
                        guard let dbState = await databaseClient.fetchGalleryState(gid: galleryID) else { return }
                        await send(.fetchDatabaseInfosDone(dbState))
                    }
                    .cancellable(id: cancelID(.fetchDatabaseInfos, state: state))
                ]
                if recordsHistory {
                    effects.append(.send(.saveGalleryHistory))
                }
                return .merge(effects)

            case .fetchDatabaseInfosDone(let galleryState):
                state.galleryTags = galleryState.tags
                state.galleryPreviewURLs = galleryState.previewURLs
                state.galleryComments = galleryState.comments
                return .send(.fetchGalleryDetail)

            case .fetchGalleryDetail:
                guard state.loadingState != .loading,
                      let galleryURL = state.gallery.galleryURL
                else { return .none }
                state.loadingState = .loading
                return .run { [galleryID = state.gallery.id] send in
                    let response = await GalleryDetailRequest(gid: galleryID, galleryURL: galleryURL).response()
                    await send(.fetchGalleryDetailDone(response))
                }
                .cancellable(id: cancelID(.fetchGalleryDetail, state: state))

            case .fetchGalleryDetailDone(let result):
                state.loadingState = .idle
                switch result {
                case .success(let (galleryDetail, galleryState, apiKey, greeting)):
                    var effects: [Effect<Action>] = [
                        .send(.syncGalleryTags),
                        .send(.syncGalleryDetail),
                        .send(.syncGalleryPreviewURLs),
                        .send(.syncGalleryComments)
                    ]
                    state.apiKey = apiKey
                    state.galleryDetail = galleryDetail
                    state.galleryTags = galleryState.tags
                    state.galleryPreviewURLs = galleryState.previewURLs
                    state.galleryComments = galleryState.comments
                    state.userRating = Int(galleryDetail.userRating) * 2
                    if let greeting = greeting {
                        effects.append(.send(.syncGreeting(greeting)))
                        if !greeting.gainedNothing && state.showsNewDawnGreeting {
                            effects.append(.send(.setNavigation(.newDawn(greeting))))
                        }
                    }
                    if let config = galleryState.previewConfig {
                        effects.append(.send(.syncPreviewConfig(config)))
                    }
                    return .merge(effects)
                case .failure(let error):
                    state.loadingState = .failed(error)
                }
                return .none

            case .observeCache(let gid):
                return .run { send in
                    let stream = await cacheClient.updates()
                    for await items in stream {
                        await send(.cacheItemUpdated(items.first(where: { $0.id == gid })))
                    }
                }
                .cancellable(
                    id: cancelID(.observeCache, state: state),
                    cancelInFlight: true
                )

            case .cacheItemUpdated(let item):
                state.cacheItem = item
                return .none

            case .enqueueCache(let options):
                guard let detail = state.galleryDetail else { return .none }
                return .run { [gallery = state.gallery] _ in
                    await cacheClient.enqueue(gallery, detail, options)
                }

            case .pauseCache:
                guard let gid = state.cacheItem?.id else { return .none }
                return .run { _ in await cacheClient.pause(gid) }

            case .resumeCache(let options):
                guard let gid = state.cacheItem?.id else { return .none }
                return .run { _ in await cacheClient.resume(gid, options) }

            case .deleteCache:
                guard let gid = state.cacheItem?.id else { return .none }
                return .run { _ in await cacheClient.delete(gid) }

            case .rateGallery:
                guard let apiuid = Int(cookieClient.apiuid), let gid = Int(state.gallery.id)
                else { return .none }
                return .run { [state] send in
                    let response = await RateGalleryRequest(
                        apiuid: apiuid,
                        apikey: state.apiKey,
                        gid: gid,
                        token: state.gallery.token,
                        rating: state.userRating
                    )
                        .response()
                    await send(.anyGalleryOpsDone(response))
                }.cancellable(id: cancelID(.rateGallery, state: state))

            case .favorGallery(let favIndex):
                return .run { [state] send in
                    let response = await FavorGalleryRequest(
                        gid: state.gallery.id,
                        token: state.gallery.token,
                        favIndex: favIndex
                    )
                        .response()
                    await send(.anyGalleryOpsDone(response))
                }
                .cancellable(id: cancelID(.favorGallery, state: state))

            case .unfavorGallery:
                return .run { [galleryID = state.gallery.id] send in
                    let response = await UnfavorGalleryRequest(gid: galleryID).response()
                    await send(.anyGalleryOpsDone(response))
                }
                .cancellable(id: cancelID(.unfavorGallery, state: state))

            case .postComment(let galleryURL):
                guard !state.commentContent.isEmpty else { return .none }
                return .run { [commentContent = state.commentContent] send in
                    let response = await CommentGalleryRequest(
                        content: commentContent, galleryURL: galleryURL
                    )
                        .response()
                    await send(.anyGalleryOpsDone(response))
                }
                .cancellable(id: cancelID(.postComment, state: state))

            case .voteTag(let tag, let vote):
                guard let apiuid = Int(cookieClient.apiuid), let gid = Int(state.gallery.id)
                else { return .none }
                return .run { [state] send in
                    let response = await VoteGalleryTagRequest(
                        apiuid: apiuid,
                        apikey: state.apiKey,
                        gid: gid,
                        token: state.gallery.token,
                        tag: tag,
                        vote: vote
                    )
                        .response()
                    await send(.anyGalleryOpsDone(response))
                }
                .cancellable(id: cancelID(.voteTag, state: state))

            case .anyGalleryOpsDone(let result):
                if case .success = result {
                    return .merge(
                        .send(.fetchGalleryDetail),
                        .run(operation: { _ in hapticsClient.generateNotificationFeedback(.success) })
                    )
                }
                return .run(operation: { _ in hapticsClient.generateNotificationFeedback(.error) })

            case .reading(.onPerformDismiss):
                return .send(.setNavigation(nil))

            case .reading:
                return .none

            case .archives:
                return .none

            case .torrents:
                return .none

            case .previews:
                return .none

            case .comments(.performCommentActionDone(let result)):
                return .send(.anyGalleryOpsDone(result))

            case .comments(.detail(let recursiveAction)):
                guard state.commentsState.wrappedValue != nil else { return .none }
                return self.reduce(
                    into: &state.commentsState.wrappedValue!.detailState.wrappedValue!, action: recursiveAction
                )
                .map({ Action.comments(.detail($0)) })

            case .comments:
                return .none

            case .galleryInfos:
                return .none

            case .detailSearch(.detail(let recursiveAction)):
                guard state.detailSearchState.wrappedValue != nil else { return .none }
                return self.reduce(
                    into: &state.detailSearchState.wrappedValue!.detailState.wrappedValue!, action: recursiveAction
                )
                .map({ Action.detailSearch(.detail($0)) })

            case .detailSearch:
                return .none
            }
        }
        .ifLet(
            \.commentsState.wrappedValue,
             action: \.comments,
             then: CommentsReducer.init
        )
        .ifLet(
            \.detailSearchState.wrappedValue,
             action: \.detailSearch,
             then: DetailSearchReducer.init
        )
    }

    func hapticsReducer(
        @ReducerBuilder<State, Action> reducer: () -> some Reducer<State, Action>
    ) -> some Reducer<State, Action> {
        reducer()
            .haptics(
                unwrapping: \.route,
                case: \.detailSearch,
                hapticsClient: hapticsClient,
                style: .soft
            )
            .haptics(
                unwrapping: \.route,
                case: \.postComment,
                hapticsClient: hapticsClient
            )
            .haptics(
                unwrapping: \.route,
                case: \.tagDetail,
                hapticsClient: hapticsClient
            )
            .haptics(
                unwrapping: \.route,
                case: \.torrents,
                hapticsClient: hapticsClient
            )
            .haptics(
                unwrapping: \.route,
                case: \.archives,
                hapticsClient: hapticsClient
            )
            .haptics(
                unwrapping: \.route,
                case: \.reading,
                hapticsClient: hapticsClient
            )
            .haptics(
                unwrapping: \.route,
                case: \.share,
                hapticsClient: hapticsClient
            )
    }

    var body: some Reducer<State, Action> {
        RecurseReducer { (self) in
            BindingReducer()
                .onChange(of: \.route) { _, newValue in
                    Reduce({ _, _ in newValue == nil ? .send(.clearSubStates) : .none })
                }

            coreReducer(self: self)

            Scope(state: \.readingState, action: \.reading, child: ReadingReducer.init)
            Scope(state: \.archivesState, action: \.archives, child: ArchivesReducer.init)
            Scope(state: \.torrentsState, action: \.torrents, child: TorrentsReducer.init)
            Scope(state: \.previewsState, action: \.previews, child: PreviewsReducer.init)
            Scope(state: \.galleryInfosState, action: \.galleryInfos, child: GalleryInfosReducer.init)
        }
    }

    private func cancelID(_ operation: CancelOperation, state: State) -> CancelID {
        CancelID(scope: state.cancellationScope, operation: operation)
    }
}
