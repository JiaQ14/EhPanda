//
//  ReadingReducer.swift
//  EhPanda
//

import SwiftUI
import TTProgressHUD
import ComposableArchitecture

enum ReadingImageRetryRoute: Equatable {
    case fetch
    case refetch

    init(imageURL: URL?) {
        self = imageURL == nil ? .fetch : .refetch
    }
}

// Capture the same URL and revision for a cell and its eventual callbacks.
struct ReaderImageSources {
    let urls: [Int: URL]
    let originals: [Int: URL]
    let states: [Int: LoadingState]
    let pageIDs: [Int: UUID]
    let reloadID: UUID

    func revision(_ index: Int) -> UUID {
        urls[index]?.isFileURL == true ? pageIDs[index] ?? reloadID : reloadID
    }
}

@Reducer
struct ReadingReducer {
    static func prefetchWindow(page: Int, count: Int, limit: Int) -> [Int] {
        guard page > 0, page <= count, limit > 0 else { return [] }
        let size = min(18, limit)
        let behind = size / 3
        let start = max(1, min(page - behind, count - size))
        return (start...min(count, start + size)).filter { $0 != page }
    }

    @CasePathable
    enum Route: Equatable {
        case hud
        case share(IdentifiableBox<ShareItem>)
        case readingSetting
        case pages
    }

    enum ShareItem: Equatable {
        var associatedValue: Any {
            switch self {
            case .data(let data):
                return data
            case .image(let image):
                return image
            }
        }
        case data(Data)
        case image(UIImage)
    }

    enum ImageAction {
        case copy
        case save
        case share
    }

    private enum CancelOperation: CaseIterable {
        case fetchImage
        case fetchDatabaseInfos
        case fetchPreviewURLs
        case fetchThumbnailURLs
        case fetchNormalImageURLs
        case refetchNormalImageURLs
        case fetchMPVKeys
        case fetchMPVImageURL
        case observeCache
        case prefetch
    }

    private typealias CancelID = ReducerCancellationID<CancelOperation>

    @ObservableState
    struct State: Equatable {
        var cancellationScope = UUID()
        var route: Route?
        var gallery: Gallery = .empty
        var galleryDetail: GalleryDetail?

        var readingProgress: Int = .zero
        var requestedPage: Int?
        var forceRefreshID: UUID = .init()
        var hudConfig: TTProgressHUDConfig = .loading

        var webImageLoadSuccessIndices = Set<Int>()
        var imageURLLoadingStates = [Int: LoadingState]()
        var previewLoadingStates = [Int: LoadingState]()
        var databaseLoadingState: LoadingState = .loading
        var previewConfig: PreviewConfig = .normal(rows: 4)

        var previewURLs = [Int: URL]()

        // Only the reducer uses these lookups. Views observe the resolved image and original URLs.
        @ObservationStateIgnored var thumbnailURLs = [Int: URL]()
        @ObservationStateIgnored var networkImageURLs = [Int: URL]()
        var imageURLs = [Int: URL]()
        var originalImageURLs = [Int: URL]()

        var mpvKey: String?
        var mpvKeyRequestIndex: Int?
        var mpvImageKeys = [Int: String]()
        var mpvSkipServerIdentifiers = [Int: String]()
        @ObservationStateIgnored var pendingImageIndices = Set<Int>()
        var cacheDirectoryIdentifier: UUID?
        var cachePageIdentifiers = [Int: UUID]()

        var imageSources: ReaderImageSources {
            ReaderImageSources(
                urls: imageURLs, originals: originalImageURLs, states: imageURLLoadingStates,
                pageIDs: cachePageIdentifiers, reloadID: forceRefreshID
            )
        }

        var prefetchLimitsByIndex = [Int: Int]()

        var showsPanel = false
        var showsSliderPreview = false

        // Update
        mutating func updatePreviewURLs(_ previewURLs: [Int: URL]) {
            self.previewURLs.merge(previewURLs) { _, new in new }
        }
        mutating func updateThumbnailURLs(_ thumbnailURLs: [Int: URL]) {
            self.thumbnailURLs.merge(thumbnailURLs) { _, new in new }
        }
        mutating func updateImageURLs(_ imageURLs: [Int: URL], _ originalImageURLs: [Int: URL]) {
            let remote = imageURLs.filter { !$0.value.isFileURL }
            networkImageURLs.merge(remote) { _, new in new }
            self.imageURLs.merge(remote) { stored, new in
                stored.isFileURL ? stored : new
            }
            if !originalImageURLs.isEmpty {
                self.originalImageURLs.merge(originalImageURLs) { _, new in new }
            }
        }
        mutating func markImageURLFailed(_ error: AppError, index: Int) {
            if imageURLs[index]?.isFileURL == true {
                imageURLLoadingStates[index] = .idle
                return
            }
            imageURLLoadingStates[index] = .failed(error)
        }
        func missingIndices(inBatchOf index: Int) -> [Int] {
            previewConfig.batchRange(index: index).filter {
                $0 <= gallery.pageCount && imageURLs[$0] == nil
            }
        }
        mutating func finishImageBatch(_ index: Int, error: AppError? = nil) {
            let batch = previewConfig.batchRange(index: index)
            pendingImageIndices.subtract(batch)
            var loading = imageURLLoadingStates
            for page in batch where loading[page] == .loading && imageURLs[page] == nil {
                loading[page] = error.map { .failed($0) } ?? .idle
            }
            imageURLLoadingStates = loading
        }
        // MPV keys cover the whole gallery; only explicitly requested pages need dispatch or retry.
        @discardableResult
        mutating func finishMPVKeyRequest(error: AppError? = nil) -> [Int] {
            mpvKeyRequestIndex = nil
            let requested = pendingImageIndices
            pendingImageIndices.removeAll()
            let batches = Set(requested.map { previewConfig.batchRange(index: $0) })
            var loading = imageURLLoadingStates
            for batch in batches {
                for page in batch where loading[page] == .loading && imageURLs[page] == nil {
                    loading[page] = .idle
                }
            }
            let missing = requested.filter { imageURLs[$0] == nil }
            if let error {
                for page in missing { loading[page] = .failed(error) }
            }
            imageURLLoadingStates = loading
            return error == nil ? missing.sorted() : []
        }
        mutating func resetRemoteImageLoadingState() {
            previewURLs = .init()
            thumbnailURLs = .init()
            imageURLs = imageURLs.filter(\.value.isFileURL)
            networkImageURLs = .init()
            originalImageURLs = .init()
            imageURLLoadingStates = .init()
            previewLoadingStates = .init()
            webImageLoadSuccessIndices = .init()
            prefetchLimitsByIndex = .init()
            mpvKey = nil
            mpvKeyRequestIndex = nil
            mpvImageKeys = .init()
            mpvSkipServerIdentifiers = .init()
            pendingImageIndices.removeAll()
            forceRefreshID = .init()
        }
    }

    enum Action: BindableAction {
        case binding(BindingAction<State>)
        case setNavigation(Route?)

        case toggleShowsPanel
        case setOrientationPortrait(Bool)
        case onPerformDismiss
        case onAppear(String, Bool)

        case retryImage(Int)
        case onWebImageSucceeded(Int, URL, UUID)
        case onWebImageFailed(Int, URL?, UUID?, UUID?)
        case reloadAllWebImages
        case retryAllFailedWebImages

        case copyImage(URL)
        case saveImage(URL)
        case saveImageDone(Bool)
        case shareImage(URL)
        case fetchImage(ImageAction, URL)
        case fetchImageDone(ImageAction, Result<UIImage, Error>)

        case syncPreviewURLs([Int: URL])
        case syncThumbnailURLs([Int: URL])
        case syncImageURLs([Int: URL], [Int: URL])

        case stopLoading
        case teardown
        case fetchDatabaseInfosDone(GalleryState)
        case observeCache(String)
        case cachedImageURLsUpdated(GalleryCacheImageSnapshot)

        case fetchPreviewURLs(Int)
        case fetchPreviewURLsDone(Int, Result<[Int: URL], AppError>, revision: UUID)

        case fetchImageURLs(Int)
        case refetchImageURLs(Int)
        case prefetchImages(Int, Int)

        case fetchThumbnailURLs(Int)
        case fetchThumbnailURLsDone(Int, Result<[Int: URL], AppError>, revision: UUID)
        case fetchNormalImageURLs(Int, [Int: URL])
        case resolvedPage(GalleryPageDownloader.ResolvedPage, revision: UUID)
        case fetchNormalImageURLsDone(Int, pages: [Int: URL], error: AppError?, revision: UUID)
        case refetchNormalImageURLs(Int)
        case refetchNormalImageURLsDone(Int, Result<([Int: URL], HTTPURLResponse?), AppError>, revision: UUID)

        case fetchMPVKeys(Int, URL)
        case fetchMPVKeysDone(Int, Result<(String, [Int: String]), AppError>, revision: UUID)
        case fetchMPVImageURL(Int, Bool)
        case fetchMPVImageURLDone(Int, Result<(URL, URL?, String), AppError>, revision: UUID)
    }

    @Dependency(\.appDelegateClient) private var appDelegateClient
    @Dependency(\.clipboardClient) private var clipboardClient
    @Dependency(\.databaseClient) private var databaseClient
    @Dependency(\.hapticsClient) private var hapticsClient
    @Dependency(\.cookieClient) private var cookieClient
    @Dependency(\.deviceClient) private var deviceClient
    @Dependency(\.imageClient) private var imageClient
    @Dependency(\.urlClient) private var urlClient
    @Dependency(\.cacheClient) private var cacheClient

    var body: some Reducer<State, Action> {
        BindingReducer()
            .onChange(of: \.showsSliderPreview) { _, _ in
                Reduce({ _, _ in .run(operation: { _ in hapticsClient.generateFeedback(.soft) }) })
            }

        Reduce { state, action in
            switch action {
            case .binding:
                return .none

            case .setNavigation(let route):
                // A late save/copy result must not dismiss a panel the user has just opened.
                if route == .hud, state.route == .pages || state.route == .readingSetting { return .none }
                state.route = route
                return .none

            case .toggleShowsPanel:
                state.showsPanel.toggle()
                return .none

            case .setOrientationPortrait(let isPortrait):
                var effects = [Effect<Action>]()
                if isPortrait {
                    effects.append(.run(operation: { _ in appDelegateClient.setPortraitOrientationMask() }))
                    effects.append(.run(operation: { _ in await appDelegateClient.setPortraitOrientation() }))
                } else {
                    effects.append(.run(operation: { _ in appDelegateClient.setAllOrientationMask() }))
                }
                return .merge(effects)

            case .onPerformDismiss:
                return .run(operation: { _ in hapticsClient.generateFeedback(.light) })

            case .onAppear(let gid, let enablesLandscape):
                guard let gallery = databaseClient.fetchGallery(gid: gid) else { return .none }
                state.gallery = gallery
                state.galleryDetail = databaseClient.fetchGalleryDetail(gid: gid)
                var effects: [Effect<Action>] = [
                    .run { send in
                        guard let dbState = await databaseClient.fetchGalleryState(gid: gid) else { return }
                        await send(.fetchDatabaseInfosDone(dbState))
                    }
                    .cancellable(id: cancelID(.fetchDatabaseInfos, state: state)),
                    .send(.observeCache(gid))
                ]
                if enablesLandscape {
                    effects.append(.send(.setOrientationPortrait(false)))
                }
                return .merge(effects)

            case .retryImage(let index):
                state.webImageLoadSuccessIndices.remove(index)
                switch ReadingImageRetryRoute(imageURL: state.imageURLs[index]) {
                case .fetch:
                    return .send(.fetchImageURLs(index))
                case .refetch:
                    return .send(.refetchImageURLs(index))
                }

            case .onWebImageSucceeded(let index, let url, let revision):
                guard state.imageURLs[index] == url,
                      state.imageSources.revision(index) == revision,
                      state.imageURLLoadingStates[index] != .loading else { return .none }
                state.imageURLLoadingStates[index] = .idle
                state.webImageLoadSuccessIndices.insert(index)
                return .none

            case .onWebImageFailed(
                let index,
                let requestedURL,
                let requestedCacheDirectoryIdentifier,
                let revision
            ):
                guard let requestedURL, state.imageURLs[index] == requestedURL,
                      state.imageURLLoadingStates[index] != .loading else { return .none }
                if requestedURL.isFileURL {
                    guard let requestedCacheDirectoryIdentifier,
                          requestedCacheDirectoryIdentifier == state.cacheDirectoryIdentifier,
                          let revision,
                          revision == state.cachePageIdentifiers[index]
                    else { return .none }
                    state.imageURLs[index] = state.networkImageURLs[index]
                    state.imageURLLoadingStates[index] = .idle
                    state.webImageLoadSuccessIndices.remove(index)
                    return .run { [gid = state.gallery.id] _ in
                        await cacheClient.invalidatePage(
                            gid,
                            index,
                            requestedCacheDirectoryIdentifier,
                            revision
                        )
                    }
                }
                guard revision == state.forceRefreshID else { return .none }
                state.webImageLoadSuccessIndices.remove(index)
                state.imageURLLoadingStates[index] = .failed(.webImageFailed)
                return .none

            case .reloadAllWebImages:
                state.resetRemoteImageLoadingState()
                return .merge(
                    .cancel(id: cancelID(.fetchPreviewURLs, state: state)),
                    .cancel(id: cancelID(.prefetch, state: state)),
                    .cancel(id: cancelID(.fetchThumbnailURLs, state: state)),
                    .cancel(id: cancelID(.fetchNormalImageURLs, state: state)),
                    .cancel(id: cancelID(.refetchNormalImageURLs, state: state)),
                    .cancel(id: cancelID(.fetchMPVKeys, state: state)),
                    .cancel(id: cancelID(.fetchMPVImageURL, state: state)),
                    .run { [gid = state.gallery.id] _ in
                        await databaseClient.removeImageURLs(gid: gid)
                    }
                )

            case .retryAllFailedWebImages:
                let effects: [Effect<Action>] = state.imageURLLoadingStates.compactMap { index, loadingState in
                    guard case .failed = loadingState else { return nil }
                    return .send(.retryImage(index))
                }
                state.previewLoadingStates.forEach { (index, loadingState) in
                    if case .failed = loadingState {
                        state.previewLoadingStates[index] = .idle
                    }
                }
                return .merge(effects)

            case .copyImage(let imageURL):
                return .send(.fetchImage(.copy, imageURL))

            case .saveImage(let imageURL):
                return .send(.fetchImage(.save, imageURL))

            case .saveImageDone(let isSucceeded):
                state.hudConfig = isSucceeded ? .savedToPhotoLibrary : .error
                return .send(.setNavigation(.hud))

            case .shareImage(let imageURL):
                return .send(.fetchImage(.share, imageURL))

            case .fetchImage(let action, let imageURL):
                return .run { send in
                    let result = await imageClient.fetchImage(url: imageURL)
                    await send(.fetchImageDone(action, result))
                }
                .cancellable(id: cancelID(.fetchImage, state: state))

            case .fetchImageDone(let action, let result):
                if case .success(let image) = result {
                    switch action {
                    case .copy:
                        state.hudConfig = .copiedToClipboardSucceeded
                        return .merge(
                            .send(.setNavigation(.hud)),
                            .run(operation: { _ in clipboardClient.saveImage(image) })
                        )
                    case .save:
                        return .run { send in
                            let success = await imageClient
                                .saveImageToPhotoLibrary(image)
                            await send(.saveImageDone(success))
                        }
                    case .share:
                        if let data = ReaderAnimatedImageData(image: image)?.data {
                            return .send(
                                .setNavigation(.share(.init(value: .data(data))))
                            )
                        } else {
                            return .send(
                                .setNavigation(.share(.init(value: .image(image))))
                            )
                        }
                    }
                } else {
                    state.hudConfig = .error
                    return .send(.setNavigation(.hud))
                }

            case .syncPreviewURLs(let previewURLs):
                return .run { [gid = state.gallery.id] _ in
                    await databaseClient.updatePreviewURLs(gid: gid, previewURLs: previewURLs)
                }

            case .syncThumbnailURLs(let thumbnailURLs):
                return .run { [gid = state.gallery.id] _ in
                    await databaseClient.updateThumbnailURLs(gid: gid, thumbnailURLs: thumbnailURLs)
                }

            case .syncImageURLs(let imageURLs, let originalImageURLs):
                return .run { [gid = state.gallery.id] _ in
                    await databaseClient.updateImageURLs(
                        gid: gid,
                        imageURLs: imageURLs,
                        originalImageURLs: originalImageURLs
                    )
                }

            case .stopLoading:
                if state.mpvKeyRequestIndex != nil { state.finishMPVKeyRequest() }
                return .merge(CancelOperation.allCases.map { Effect.cancel(id: cancelID($0, state: state)) })

            case .teardown:
                if state.mpvKeyRequestIndex != nil { state.finishMPVKeyRequest() }
                var effects = CancelOperation.allCases.map { Effect<Action>.cancel(id: cancelID($0, state: state)) }
                if !deviceClient.isPad() {
                    effects.append(.send(.setOrientationPortrait(true)))
                }
                return .merge(effects)

            case .fetchDatabaseInfosDone(let galleryState):
                guard galleryState.gid == state.gallery.id else { return .none }
                if let previewConfig = galleryState.previewConfig {
                    state.previewConfig = previewConfig
                }
                state.previewURLs = galleryState.previewURLs
                state.networkImageURLs = galleryState.imageURLs.filter { !$0.value.isFileURL }
                state.imageURLs = state.networkImageURLs.merging(
                    state.imageURLs.filter(\.value.isFileURL)
                ) { _, local in local }
                state.thumbnailURLs = galleryState.thumbnailURLs
                state.originalImageURLs =  galleryState.originalImageURLs
                let total = max(1, state.gallery.pageCount)
                let saved = ReadingRecord(page: galleryState.readingProgress)
                state.readingProgress = min(max(state.requestedPage ?? saved.startPage(total: total), 1), total)
                state.requestedPage = nil
                state.databaseLoadingState = .idle
                // The cache stream yields its current snapshot on subscription.
                return .none

            case .observeCache(let gid):
                return .run { send in
                    let stream = await cacheClient.itemUpdates(gid)
                    var lastSnapshot: GalleryCacheImageSnapshot?
                    for await _ in stream {
                        let snapshot = await cacheClient.localImageSnapshot(gid)
                        guard snapshot != lastSnapshot else { continue }
                        lastSnapshot = snapshot
                        await send(.cachedImageURLsUpdated(snapshot))
                    }
                }
                .cancellable(
                    id: cancelID(.observeCache, state: state),
                    cancelInFlight: true
                )

            case .cachedImageURLsUpdated(let snapshot):
                let oldVersions = state.cachePageIdentifiers
                let oldURLs = state.imageURLs
                state.cacheDirectoryIdentifier = snapshot.directoryIdentifier
                state.cachePageIdentifiers = snapshot.pageIdentifiers
                // Keep mutations local: observable collection writes retain the old value per write.
                var urls = state.networkImageURLs
                if urls.isEmpty {
                    urls = snapshot.urls
                } else {
                    urls.merge(snapshot.urls) { _, local in local }
                }
                var loaded = state.webImageLoadSuccessIndices
                var loading = state.imageURLLoadingStates
                for (index, url) in snapshot.urls {
                    if oldURLs[index] != url || oldVersions[index] != snapshot.pageIdentifiers[index] {
                        loaded.remove(index)
                    }
                    if loading[index] != .idle { loading[index] = .idle }
                }
                for (index, url) in oldURLs where url.isFileURL && snapshot.urls[index] == nil {
                    loading[index] = .idle
                    loaded.remove(index)
                }
                state.imageURLs = urls
                state.imageURLLoadingStates = loading
                state.webImageLoadSuccessIndices = loaded
                return .none

            case .fetchPreviewURLs(let index):
                guard index > 0, index <= state.gallery.pageCount, state.previewURLs[index] == nil,
                      !state.previewConfig.batchRange(index: index).contains(where: {
                          state.previewLoadingStates[$0] == .loading
                      }),
                      let galleryURL = state.gallery.galleryURL
                else { return .none }
                state.previewLoadingStates[index] = .loading
                let pageNum = state.previewConfig.pageNumber(index: index)
                return .run { [revision = state.forceRefreshID] send in
                    let response = await GalleryPreviewURLsRequest(galleryURL: galleryURL, pageNum: pageNum).response()
                    await send(.fetchPreviewURLsDone(index, response, revision: revision))
                }
                .cancellable(id: cancelID(.fetchPreviewURLs, state: state))

            case .fetchPreviewURLsDone(let index, let result, let revision):
                guard revision == state.forceRefreshID else { return .none }
                switch result {
                case .success(let previewURLs):
                    guard !previewURLs.isEmpty else {
                        state.previewLoadingStates[index] = .failed(.notFound)
                        return .none
                    }
                    state.previewLoadingStates[index] = .idle
                    state.updatePreviewURLs(previewURLs)
                    return .send(.syncPreviewURLs(previewURLs))
                case .failure(let error):
                    state.previewLoadingStates[index] = .failed(error)
                }
                return .none

            case .fetchImageURLs(let index):
                guard index > 0, index <= state.gallery.pageCount,
                      state.imageURLs[index] == nil else { return .none }
                guard state.gallery.galleryURL != nil || state.mpvKey != nil else {
                    state.markImageURLFailed(.notFound, index: index)
                    return .none
                }
                if state.mpvKey != nil {
                    return .send(.fetchMPVImageURL(index, false))
                } else {
                    state.pendingImageIndices.insert(index)
                    guard state.imageURLLoadingStates[index] != .loading else { return .none }
                    if state.mpvKeyRequestIndex != nil {
                        state.imageURLLoadingStates[index] = .loading
                        return .none
                    }
                    return .send(.fetchThumbnailURLs(index))
                }

            case .refetchImageURLs(let index):
                guard state.imageURLs[index]?.isFileURL != true else { return .none }
                state.webImageLoadSuccessIndices.remove(index)
                if state.mpvKey != nil {
                    return .send(.fetchMPVImageURL(index, true))
                } else {
                    return .send(.refetchNormalImageURLs(index))
                }

            case .prefetchImages(let index, let prefetchLimit):
                guard state.prefetchLimitsByIndex[index] != prefetchLimit,
                      index > 0, index <= state.gallery.pageCount else { return .none }
                let window = Self.prefetchWindow(page: index, count: state.gallery.pageCount, limit: prefetchLimit)
                state.prefetchLimitsByIndex = [index: prefetchLimit]
                var effects = [Effect<Action>]()
                var urls = [URL]()
                for page in window {
                    if let url = state.imageURLs[page] {
                        if !url.isFileURL { urls.append(url) }
                    } else if state.imageURLLoadingStates[page] != .loading {
                        effects.append(.send(.fetchImageURLs(page)))
                    } else if state.mpvKey == nil {
                        // A thumbnail batch marks even its not-yet-requested neighbors as loading.
                        state.pendingImageIndices.insert(page)
                    }
                }
                if !urls.isEmpty {
                    effects.append(.run { [urls] _ in
                        try await Task.sleep(for: .milliseconds(100))
                        await imageClient.prefetchImages(urls)
                    }.cancellable(id: cancelID(.prefetch, state: state), cancelInFlight: true))
                } else {
                    effects.append(.cancel(id: cancelID(.prefetch, state: state)))
                }
                return .merge(effects)

            case .fetchThumbnailURLs(let index):
                guard state.mpvKey == nil, state.mpvKeyRequestIndex == nil,
                      state.imageURLLoadingStates[index] != .loading,
                      state.imageURLs[index] == nil,
                      let galleryURL = state.gallery.galleryURL
                else { return .none }
                var loading = state.imageURLLoadingStates
                for page in state.missingIndices(inBatchOf: index) { loading[page] = .loading }
                state.imageURLLoadingStates = loading
                let pageNum = state.previewConfig.pageNumber(index: index)
                return .run { [revision = state.forceRefreshID] send in
                    let response = await ThumbnailURLsRequest(galleryURL: galleryURL, pageNum: pageNum).response()
                    await send(.fetchThumbnailURLsDone(index, response, revision: revision))
                }
                .cancellable(id: cancelID(.fetchThumbnailURLs, state: state))

            case .fetchThumbnailURLsDone(let index, let result, let revision):
                guard revision == state.forceRefreshID, state.mpvKey == nil, state.mpvKeyRequestIndex == nil,
                      state.pendingImageIndices.contains(index) else { return .none }
                switch result {
                case .success(let thumbnailURLs):
                    guard !thumbnailURLs.isEmpty else {
                        state.finishImageBatch(index, error: .notFound)
                        return .none
                    }
                    if let url = thumbnailURLs.values.first(where: { urlClient.checkIfMPVURL($0) }) {
                        state.mpvKeyRequestIndex = index
                        return .merge(
                            .cancel(id: cancelID(.fetchThumbnailURLs, state: state)),
                            .send(.fetchMPVKeys(index, url))
                        )
                    } else {
                        state.updateThumbnailURLs(thumbnailURLs)
                        return .merge(
                            .send(.syncThumbnailURLs(thumbnailURLs)),
                            .send(.fetchNormalImageURLs(index, thumbnailURLs))
                        )
                    }
                case .failure(let error):
                    state.finishImageBatch(index, error: error)
                }
                return .none

            case .fetchNormalImageURLs(let index, let thumbnailURLs):
                let unresolvedThumbnailURLs = thumbnailURLs.filter {
                    state.imageURLs[$0.key] == nil && $0.key > 0 && $0.key <= state.gallery.pageCount
                }
                guard !unresolvedThumbnailURLs.isEmpty else {
                    state.finishImageBatch(index, error: .notFound)
                    return .none
                }
                return .run { [revision = state.forceRefreshID] send in
                    let worker = GalleryPageDownloader(session: .shared, concurrency: 6)
                    var pages = [Int: URL]()
                    var failure: AppError?
                    do {
                        try await worker.resolveReaderPages(unresolvedThumbnailURLs, startingAt: index) { page in
                            pages[page.index] = page.image
                            await send(.resolvedPage(page, revision: revision))
                        }
                    } catch {
                        failure = error as? AppError ?? .networkingFailed
                    }
                    guard !Task.isCancelled else { return }
                    await send(.fetchNormalImageURLsDone(index, pages: pages, error: failure, revision: revision))
                }
                .cancellable(id: cancelID(.fetchNormalImageURLs, state: state))

            case .resolvedPage(let page, let revision):
                guard revision == state.forceRefreshID, state.imageURLs[page.index] == nil,
                      !page.image.isFileURL else { return .none }
                state.imageURLLoadingStates[page.index] = .idle
                state.networkImageURLs[page.index] = page.image
                state.imageURLs[page.index] = page.image
                state.originalImageURLs[page.index] = page.original
                return .none

            case .fetchNormalImageURLsDone(let index, let pages, let error, let revision):
                guard revision == state.forceRefreshID else { return .none }
                state.finishImageBatch(index, error: error ?? .notFound)
                let current = pages.filter { state.networkImageURLs[$0.key] == $0.value }
                guard !current.isEmpty else { return .none }
                let originals = current.keys.reduce(into: [Int: URL]()) { $0[$1] = state.originalImageURLs[$1] }
                return .send(.syncImageURLs(current, originals))

            case .refetchNormalImageURLs(let index):
                guard state.imageURLLoadingStates[index] != .loading,
                      let galleryURL = state.gallery.galleryURL,
                      let imageURL = state.imageURLs[index]
                else { return .none }
                state.imageURLLoadingStates[index] = .loading
                let pageNum = state.previewConfig.pageNumber(index: index)
                return .run { [thumbnailURL = state.thumbnailURLs[index], revision = state.forceRefreshID] send in
                    let response = await GalleryNormalImageURLRefetchRequest(
                        index: index,
                        pageNum: pageNum,
                        galleryURL: galleryURL,
                        thumbnailURL: thumbnailURL,
                        storedImageURL: imageURL
                    )
                    .response()
                    await send(.refetchNormalImageURLsDone(index, response, revision: revision))
                }
                .cancellable(id: cancelID(.refetchNormalImageURLs, state: state))

            case .refetchNormalImageURLsDone(let index, let result, let revision):
                guard revision == state.forceRefreshID else { return .none }
                switch result {
                case .success(let (imageURLs, response)):
                    var effects = [Effect<Action>]()
                    if let response = response {
                        effects.append(.run(operation: { _ in cookieClient.setSkipServer(response: response) }))
                    }
                    guard !imageURLs.isEmpty else {
                        state.markImageURLFailed(.notFound, index: index)
                        return effects.isEmpty ? .none : .merge(effects)
                    }
                    state.imageURLLoadingStates[index] = .idle
                    state.updateImageURLs(imageURLs, [:])
                    effects.append(.send(.syncImageURLs(imageURLs, [:])))
                    return .merge(effects)
                case .failure(let error):
                    state.markImageURLFailed(error, index: index)
                }
                return .none

            case .fetchMPVKeys(let index, let mpvURL):
                guard state.mpvKeyRequestIndex == index else { return .none }
                return .run { [revision = state.forceRefreshID] send in
                    let response = await MPVKeysRequest(mpvURL: mpvURL).response()
                    await send(.fetchMPVKeysDone(index, response, revision: revision))
                }
                .cancellable(id: cancelID(.fetchMPVKeys, state: state))

            case .fetchMPVKeysDone(let index, let result, let revision):
                guard revision == state.forceRefreshID, state.mpvKeyRequestIndex == index else { return .none }
                switch result {
                case .success(let (mpvKey, mpvImageKeys)):
                    let pageCount = state.gallery.pageCount
                    guard !mpvKey.isEmpty, mpvImageKeys.count == pageCount,
                          mpvImageKeys.allSatisfy({ $0.key > 0 && $0.key <= pageCount && !$0.value.isEmpty })
                    else {
                        state.finishMPVKeyRequest(error: .notFound)
                        return .none
                    }
                    state.mpvKey = mpvKey
                    state.mpvImageKeys = mpvImageKeys
                    return .merge(state.finishMPVKeyRequest().map { .send(.fetchMPVImageURL($0, false)) })
                case .failure(let error):
                    state.finishMPVKeyRequest(error: error)
                }
                return .none

            case .fetchMPVImageURL(let index, let isRefresh):
                guard let gidInteger = Int(state.gallery.id), let mpvKey = state.mpvKey,
                      let mpvImageKey = state.mpvImageKeys[index],
                      state.imageURLs[index] == nil || (isRefresh && state.imageURLs[index]?.isFileURL != true),
                      state.imageURLLoadingStates[index] != .loading
                else { return .none }
                state.imageURLLoadingStates[index] = .loading
                let skipServerIdentifier = isRefresh ? state.mpvSkipServerIdentifiers[index] : nil
                return .run { [revision = state.forceRefreshID] send in
                    let response = await GalleryMPVImageURLRequest(
                        gid: gidInteger,
                        index: index,
                        mpvKey: mpvKey,
                        mpvImageKey: mpvImageKey,
                        skipServerIdentifier: skipServerIdentifier
                    )
                    .response()
                    await send(.fetchMPVImageURLDone(index, response, revision: revision))
                }
                .cancellable(id: cancelID(.fetchMPVImageURL, state: state))

            case .fetchMPVImageURLDone(let index, let result, let revision):
                guard revision == state.forceRefreshID else { return .none }
                switch result {
                case .success(let (imageURL, originalImageURL, skipServerIdentifier)):
                    let imageURLs: [Int: URL] = [index: imageURL]
                    var originalImageURLs = [Int: URL]()
                    if let originalImageURL = originalImageURL {
                        originalImageURLs[index] = originalImageURL
                    }
                    state.imageURLLoadingStates[index] = .idle
                    state.mpvSkipServerIdentifiers[index] = skipServerIdentifier
                    state.updateImageURLs(imageURLs, originalImageURLs)
                    return .send(.syncImageURLs(imageURLs, originalImageURLs))
                case .failure(let error):
                    state.markImageURLFailed(error, index: index)
                }
                return .none
            }
        }
        .haptics(
            unwrapping: \.route,
            case: \.readingSetting,
            hapticsClient: hapticsClient
        )
        .haptics(
            unwrapping: \.route,
            case: \.share,
            hapticsClient: hapticsClient
        )
    }

    private func cancelID(_ operation: CancelOperation, state: State) -> CancelID {
        CancelID(scope: state.cancellationScope, operation: operation)
    }
}
