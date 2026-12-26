//
//  ReadingView.swift
//  EhPanda
//

import SwiftUI
import AppIntents
import Kingfisher
import ComposableArchitecture

extension EnvironmentValues {
    var returnToLibrary: (() -> Void)? {
        get { self[LibraryReturnKey.self] }
        set { self[LibraryReturnKey.self] = newValue }
    }
}

private struct LibraryReturnKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

struct ReadingView: View {
    let store: StoreOf<ReadingReducer>
    let gid: String
    @Binding var setting: Setting
    let blurRadius: Double
    var initialPage: Int?
    var close: (() -> Void)?
    @State private var replacement: StoreOf<ReadingReducer>?
    @State private var active: ReaderEntry?
    @State private var neighbors = ReaderNeighbors()
    @State private var snapshot: [ReaderEntry]?
    @Environment(\.readerQueue) private var source
    @Environment(\.returnToLibrary) private var returnToLibrary
    @AppStorage("library.sort") private var sort = LibrarySort.added

    var body: some View {
        let current = active ?? ReaderEntry(id: gid, page: initialPage)
        let session = replacement ?? store
        ZStack {
            ReadingBook(store: session, gid: current.id, setting: $setting, blurRadius: blurRadius,
                        neighbors: neighbors, switchBook: { item in
                if let local = item.local { DatabaseClient.live.prepareDownload(local) }
                session.send(.stopLoading)
                neighbors = .init()
                var state = ReadingReducer.State()
                state.requestedPage = item.entry.page
                replacement = Store(initialState: state) { ReadingReducer() }
                active = item.entry
            }, close: { library in
                store.send(.onPerformDismiss)
                close?()
                if library || active != nil { returnToLibrary?() }
            })
            .id(current)
        }
        .accentColor(setting.accentColor)
        .task(id: current) {
            var entry = current
            let offered = source
            let items = await CacheClient.live.items()
            guard !Task.isCancelled else { return }
            if snapshot == nil {
                if offered.contains(where: { $0.id == gid }) {
                    snapshot = offered
                } else if items.contains(where: { $0.id == gid }),
                          let groups = try? await DownloadGroupStore.shared.snapshot() {
                    snapshot = ReaderNeighbors.groupQueue(
                        gid, books: items, groups: groups, sort: sort,
                        records: ReadingLibrary.shared.records, japanese: setting.displaysJapaneseTitle
                    )
                }
            }
            guard let snapshot, !Task.isCancelled else { return }
            let ids = Set(snapshot.filter { $0.page != nil }.map(\.id))
            let saved = ids.isEmpty ? [] : DatabaseClient.live.galleries(withIDs: Array(ids))
            if ids.isEmpty { entry.page = nil }
            neighbors = ReaderNeighbors.resolve(
                entry, queue: snapshot, items: items,
                bookmarks: Dictionary(saved.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            )
        }
        .onDisappear { replacement?.send(.stopLoading) }
    }
}

private struct ReadingBook: View {
    @Bindable var store: StoreOf<ReadingReducer>
    private let gid: String
    @Binding private var global: Setting
    @AppStorage private var overrides: Data?
    @State private var editsBook: Bool
    @StateObject private var preferenceCache = ReaderPreferenceCache()
    private var setting: Setting {
        preferenceCache.decode(overrides)?.applying(to: global) ?? global
    }
    private var bookBinding: Binding<Setting> {
        Binding(get: { setting }, set: { overrides = ReaderOverrides($0, relativeTo: global).data })
    }
    private var controls: Binding<Setting> { editsBook || overrides != nil ? bookBinding : $global }
    private let blurRadius: Double
    private let close: (Bool) -> Void
    private let neighbors: ReaderNeighbors
    private let switchBook: (ReaderDestination) -> Void
    @Environment(\.returnToLibrary) private var returnToLibrary
    @Environment(\.scenePhase) private var scenePhase
    @State private var owner = UUID()
    @State private var recordingID = BrowsingSession.recordingID
    @State private var wide = Set<Int>()
    @State private var collapsed = false
    @State private var showJump = false
    @State private var jumpText = ""
    @State private var completed = false

    @StateObject private var autoPlayHandler = AutoPlayHandler()
    @StateObject private var gestureHandler = GestureHandler()
    @StateObject private var pageHandler = PageHandler()
    @State private var currentPage = 1
    @Environment(\.windowSize) private var windowSize
    private var isLandscape: Bool { windowSize.width > windowSize.height }

    // Keep the logical image, not its position in a particular single/dual-page layout.
    private var spreads: ReaderSpreads {
        let preferences = setting
        return pageHandler.spreads(count: store.gallery.pageCount, setting: preferences,
                                   landscape: isLandscape, wide: wide)
    }
    private var pageIndex: Int { spreads.index(currentPage) }
    private var textMode: ReaderTextMode { setting.readerMode }
    private var targetLanguage: String { setting.readerTarget }
    @StateObject private var translator = ReaderTranslator()
    @State private var showOriginal = false
    @Namespace private var imageCoordinates
    private var enablesLiveText: Bool { textMode == .liveText }

    init(
        store: StoreOf<ReadingReducer>,
        gid: String, setting: Binding<Setting>, blurRadius: Double,
        neighbors: ReaderNeighbors, switchBook: @escaping (ReaderDestination) -> Void, close: @escaping (Bool) -> Void
    ) {
        self.store = store
        self.gid = gid
        _global = setting
        let key = "reader.overrides." + gid
        _overrides = AppStorage(key)
        _editsBook = State(initialValue: UserDefaults.standard.data(forKey: key) != nil)
        self.blurRadius = blurRadius
        self.close = close
        self.neighbors = neighbors
        self.switchBook = switchBook
    }

    private func dismissReader() {
        close(false)
    }

    private var backgroundUIColor: UIColor { setting.readerPaper.color }
    private var backgroundColor: Color { Color(uiColor: backgroundUIColor) }

    var body: some View {
        changeTriggers(content: { content })
            .userActivity(
                "com.zjq9714.ehpanda.gallery.reading",
                element: screenGalleryEntity
            ) { entity, activity in
                activity.title = entity.title
                activity.appEntityIdentifier = EntityIdentifier(for: entity)
                activity.userInfo = ["gid": entity.id]
            }
            .sheet(item: $store.route.sending(\.setNavigation).share) { shareItemBox in
                ActivityView(activityItems: [shareItemBox.wrappedValue.associatedValue])
                    .accentColor(setting.accentColor)
                    .autoBlur(radius: blurRadius)
            }
            .progressHUD(
                config: store.hudConfig,
                unwrapping: $store.route,
                case: \.hud
            )

            .background { ReaderTranslationHost(translator: translator) }
            .onChange(of: textMode) { _, mode in
                showOriginal = false
                if mode != .translation { translator.stop() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                translator.purge()
            }
            .onReceive(NotificationCenter.default.publisher(for: ReaderTranslationCache.didClear).receive(on: RunLoop.main)) { _ in
                translator.purge()
            }
            .task(id: nextTranslationPages) {
                guard textMode == .translation, !Task.isCancelled else { return }
                translator.prefetch(nextTranslationPages)
            }
            .animation(.default, value: textMode)
            .animation(.default, value: store.showsPanel)
            .statusBar(hidden: !store.showsPanel)
            .task(id: statisticsSample) {
                guard let sample = statisticsSample else { return }
                let statistics = ReadingStatistics.shared
                await statistics.load()
                do { try await Task.sleep(for: .milliseconds(750)) } catch { return }
                guard !Task.isCancelled, sample == statisticsSample,
                      let token = statistics.begin(store.gallery, pages: sample.pages,
                                                   language: store.galleryDetail?.language,
                                                   session: recordingID, at: .now.addingTimeInterval(-0.75)) else { return }
                defer { statistics.end(token) }
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(15)) } catch { return }
                    statistics.tick(token)
                    statistics.persist()
                }
            }
            .task(id: completionPage) {
                guard let page = completionPage else {
                    if spreads.last(currentPage) != store.gallery.pageCount { completed = false }
                    return
                }
                guard !completed else { return }
                do { try await Task.sleep(for: .milliseconds(750)) } catch { return }
                guard completionPage == page, ReadingLibrary.shared.owns(gid, owner: owner) else { return }
                if BrowsingSession.canRecord(recordingID) {
                    ReadingLibrary.shared.visit(gid, page: page, total: page, owner: owner)
                }
                completed = true
                collapsed = false
                setAutoPlayPolocy(.off)
                store.showsPanel = true
            }
            .onChange(of: setting.readerAwake && scenePhase == .active, initial: true) { _, active in
                ReaderWake.set(owner, active: active)
            }
            .onAppear {
                let requestedPage = store.requestedPage
                store.send(.onAppear(gid, setting.enablesLandscape))
                if store.gallery.id == gid {
                    if BrowsingSession.canRecord(recordingID) {
                        ReadingLibrary.shared.beginReading(store.gallery, requestedPage: requestedPage, owner: owner)
                    } else {
                        ReadingLibrary.shared.claim(gid, owner: owner)
                    }
                }
                if !DeviceUtil.isPad && !setting.enablesLandscape {
                    store.send(.setOrientationPortrait(true))
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { ReadingStatistics.shared.flush() }
            }
            .onDisappear {
                ReadingStatistics.shared.flush()
                ReaderWake.set(owner, active: false)
                ReadingLibrary.shared.release(gid, owner: owner)
                setAutoPlayPolocy(.off)
                translator.stop()
            }
            .onKeyPress(.leftArrow) {
                guard !hasOpenPanel else { return .ignored }
                updatePageIndex(
                    pageIndex + (setting.readingDirection == .rightToLeft ? 1 : -1)
                )
                return .handled
            }
            .onKeyPress(.rightArrow) {
                guard !hasOpenPanel else { return .ignored }
                updatePageIndex(
                    pageIndex + (setting.readingDirection == .rightToLeft ? -1 : 1)
                )
                return .handled
            }
            .onKeyPress(.space) {
                guard !hasOpenPanel else { return .ignored }
                updatePageIndex(pageIndex + 1)
                return .handled
            }
            .onKeyPress(.escape) {
                if hasOpenPanel {
                    store.send(.setNavigation(nil))
                } else {
                    dismissReader()
                }
                return .handled
            }
            .modifier(ReaderPanelPresentation(
                isPresented: panelBinding(.pages), blurRadius: blurRadius, maxWidth: 740
            ) {
                ReaderPages(store: store, current: currentPage, close: { closePanel(.pages) }) { page in
                    gestureHandler.reset()
                    setPageIndex(sliderValue: Float(page))
                }
                .tint(setting.accentColor)
            })
            .modifier(ReaderPanelPresentation(
                isPresented: panelBinding(.readingSetting), blurRadius: blurRadius, maxWidth: 580
            ) {
                NavigationStack {
                    ReadingSettingView(setting: editsBook ? bookBinding : $global, scope: $editsBook) {
                        overrides = nil
                        editsBook = false
                    }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(role: .close) { closePanel(.readingSetting) }
                                .keyboardShortcut(.cancelAction)
                        }
                    }
                }
                .tint(setting.accentColor)
            })
    }

    private var screenGalleryEntity: GalleryEntity? {
        guard !BrowsingSession.shared.isPrivate, BrowsingSession.canRecord(recordingID),
              !store.gallery.id.isEmpty else { return nil }
        return GalleryEntity(gallery: store.gallery)
    }

    private var hasOpenPanel: Bool { store.route == .pages || store.route == .readingSetting }

    private func panelBinding(_ route: ReadingReducer.Route) -> Binding<Bool> {
        Binding(get: { store.route == route }, set: { if !$0 { closePanel(route) } })
    }

    private func closePanel(_ route: ReadingReducer.Route) {
        guard store.route == route else { return }
        store.send(.setNavigation(nil))
    }

    var content: some View {
        ZStack {
            backgroundColor.ignoresSafeArea()

            GeometryReader { proxy in
                let layout = spreads
                let pages = layout.starts
                let isVertical = setting.readingDirection == .vertical
                let isDualPage =
                    setting.enablesDualPageMode
                    && !isVertical
                    && isLandscape
                let cacheDirectoryIdentifier = store.cacheDirectoryIdentifier
                let sources = store.imageSources

                ReadingCollectionView(
                    pageIndex: Binding(get: { pageIndex }, set: updatePageIndex),
                    pages: pages,
                    axis: isVertical ? .vertical : .horizontal,
                    isRightToLeft: setting.readingDirection == .rightToLeft,
                    spacing: setting.contentDividerHeight,
                    topInset: isVertical && setting.avoidsStatusBarInVerticalMode
                        ? proxy.safeAreaInsets.top : 0,
                    isDualPage: isDualPage,
                    isDatabaseLoading: store.databaseLoadingState != .idle,
                    isScrollEnabled: gestureHandler.scale == 1,
                    reloadID: store.forceRefreshID,
                    backgroundColor: backgroundUIColor,
                    translator: translator,
                    pageModel: {
                        readingPageModel(index: $0, layout: layout, sources: sources)
                    },
                    fetchAction: { store.send(.fetchImageURLs($0)) },
                    refetchAction: { store.send(.refetchImageURLs($0)) },
                    prefetchAction: {
                        store.send(.prefetchImages($0, setting.prefetchLimit))
                    },
                    retryAction: { store.send(.retryImage($0)) },
                    loadSucceededAction: { index in
                        guard let url = sources.urls[index] else { return }
                        store.send(.onWebImageSucceeded(index, url, sources.revision(index)))
                    },
                    loadFailedAction: {
                        store.send(
                            .onWebImageFailed(
                                $0,
                                $1,
                                cacheDirectoryIdentifier,
                                sources.revision($0)
                            )
                        )
                    },
                    copyImageAction: { store.send(.copyImage($0)) },
                    saveImageAction: { store.send(.saveImage($0)) },
                    shareImageAction: { store.send(.shareImage($0)) },
                    reportWide: { index in
                        if !wide.contains(index) { wide.insert(index) }
                    },
                    preparesLocalPages: !sources.pageIDs.isEmpty && setting.prefetchLimit > 0 && scenePhase == .active
                        && !store.showsSliderPreview && store.route == nil && textMode != .translation
                )
                .coordinateSpace(name: imageCoordinates)
                .scaleEffect(gestureHandler.scale, anchor: gestureHandler.scaleAnchor)
                .offset(gestureHandler.offset)
                .highPriorityGesture(
                    dragGesture.simultaneously(with: tapGesture),
                    isEnabled: gestureHandler.scale > 1 && !enablesLiveText
                )
                .highPriorityGesture(
                    dragGesture,
                    isEnabled: gestureHandler.scale > 1 && enablesLiveText
                )
                .simultaneousGesture(
                    tapGesture,
                    isEnabled: gestureHandler.scale == 1 && !enablesLiveText
                )
                .simultaneousGesture(magnificationGesture)
                .ignoresSafeArea()
            }

            ControlPanel(
                showsPanel: $store.showsPanel,
                showsSliderPreview: $store.showsSliderPreview,
                sliderValue: $pageHandler.sliderValue, setting: controls,
                textMode: controls.readerMode, targetLanguage: controls.readerTarget,
                autoPlayPolicy: .init(get: { autoPlayHandler.policy }, set: { setAutoPlayPolocy($0) }),
                range: 1...Float(max(store.gallery.pageCount, 1)),
                previewURLs: sliderPreviewURLs,
                previewRevision: store.showsSliderPreview ? store.cachePageIdentifiers[sliderPage] : nil,
                showPages: {
                    guard store.databaseLoadingState == .idle, store.gallery.pageCount > 0 else { return }
                    store.send(.setNavigation(.pages))
                },
                bookmarked: ReadingLibrary.shared.record(gid).metadata.bookmarks.contains(currentPage),
                dismissAction: dismissReader,
                navigateSettingAction: { store.send(.setNavigation(.readingSetting)) },
                reloadAllImagesAction: { store.send(.reloadAllWebImages) },
                retryAllFailedImagesAction: { store.send(.retryAllFailedWebImages) },
                fetchPreviewURLsAction: { store.send(.fetchPreviewURLs($0)) }
            )
            .environment(\.readerCommands, ReaderCommands(jump: {
                setAutoPlayPolocy(.off)
                jumpText = ""
                showJump = true
            }, bookmark: {
                ReadingLibrary.shared.toggleBookmark(gid, page: currentPage, total: store.gallery.pageCount)
            }, showOriginal: $showOriginal))
            .alert(L10n.Localizable.Books.jump, isPresented: $showJump) {
                TextField("1...\(store.gallery.pageCount)", text: $jumpText).keyboardType(.numberPad)
                Button(role: .cancel) {}
                Button(L10n.Localizable.Books.jump) {
                    if let page = ReaderPages.destination(jumpText, total: store.gallery.pageCount) {
                        gestureHandler.reset()
                        setPageIndex(sliderValue: Float(page))
                    }
                }.disabled(ReaderPages.destination(jumpText, total: store.gallery.pageCount) == nil)
            }
            .overlay(alignment: .bottom) {
                if store.showsPanel, !store.showsSliderPreview, !hasOpenPanel,
                   store.databaseLoadingState == .idle {
                    bookActions.padding(.bottom, 64)
                }
            }
            .tint(.primary)
        }
    }

    private var sliderPage: Int {
        min(max(store.gallery.pageCount, 1), max(1, Int(pageHandler.sliderValue.rounded())))
    }

    private var sliderPreviewURLs: [Int: URL] {
        guard store.showsSliderPreview else { return [:] }
        let page = sliderPage
        if let local = store.imageURLs[page], local.isFileURL { return [page: local] }
        return store.previewURLs
    }

    private struct StatisticsSample: Equatable {
        let pages: Set<Int>
        let revision: Int
    }

    private var statisticsSample: StatisticsSample? {
        let statistics = ReadingStatistics.shared
        guard statistics.enabled, !BrowsingSession.shared.isPrivate, BrowsingSession.canRecord(recordingID),
              scenePhase == .active, !store.showsSliderPreview, !showJump, store.route == nil,
              store.gallery.id == gid, store.databaseLoadingState == .idle,
              store.readingProgress > 0, store.gallery.pageCount > 0 else { return nil }
        let layout = spreads
        let first = layout.starts[layout.index(currentPage)]
        let pages = Set((first...layout.last(first)).filter { store.webImageLoadSuccessIndices.contains($0) })
        return pages.isEmpty ? nil : StatisticsSample(pages: pages, revision: statistics.revision)
    }

    private var completionPage: Int? {
        guard scenePhase == .active, !store.showsSliderPreview, !showJump, store.route == nil,
              store.gallery.id == gid, store.readingProgress > 0,
              store.databaseLoadingState == .idle else { return nil }
        return spreads.completionPage(at: currentPage, loaded: store.webImageLoadSuccessIndices)
    }

    private func bookButton(_ target: ReaderDestination, forward: Bool) -> some View {
        let title = forward ? L10n.Localizable.Beta.next : L10n.Localizable.Beta.previous
        return Button { switchBook(target) } label: {
            HStack(spacing: 6) {
                Image(systemName: forward ? "forward.end.fill" : "backward.end.fill")
                Text(target.gallery.title).lineLimit(1).frame(maxWidth: 160)
            }
        }
        .accessibilityLabel(title + ": " + target.gallery.title)
    }

    private var finishPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(L10n.Localizable.Beta.end, systemImage: "checkmark.circle")
                Spacer()
                Button(L10n.Localizable.Books.collapse, systemImage: "chevron.down") { collapsed = true }
                    .labelStyle(.iconOnly)
            }
            if let next = neighbors.next {
                let count = next.local?.pageCount ?? next.gallery.pageCount
                let status = ReadingLibrary.shared.record(next.id).status(total: count)
                Button { switchBook(next) } label: {
                    HStack {
                        KFImage(next.local?.coverFileURL ?? next.gallery.coverURL)
                            .resizable().scaledToFit().frame(width: 42, height: 58)
                        VStack(alignment: .leading) {
                            Text(next.gallery.title).lineLimit(2)
                            HStack {
                                Text(L10n.Localizable.Common.Value.pages(String(count)))
                                Text(status == .unread ? L10n.Localizable.Books.unread :
                                     status == .finished ? L10n.Localizable.Books.finished : L10n.Localizable.Books.reading)
                            }.font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "forward.end.fill")
                    }
                }.buttonStyle(.plain).accessibilityHint(L10n.Localizable.Beta.next)
            }
            HStack {
                Button(L10n.Localizable.Books.restart, systemImage: "gobackward") {
                    gestureHandler.reset()
                    setPageIndex(sliderValue: 1)
                    collapsed = true
                }
                if returnToLibrary != nil {
                    Button(L10n.Localizable.Beta.returnLibrary, systemImage: "books.vertical") { close(true) }
                }
            }.buttonStyle(.glass)
        }
        .padding().frame(maxWidth: 420)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        .padding(.horizontal)
    }

    @ViewBuilder private var bookActions: some View {
        if completed && !collapsed {
            finishPanel.font(.subheadline.weight(.semibold))
        } else if neighbors.previous != nil || neighbors.next != nil || completed {
            HStack(spacing: 12) {
                if let previous = neighbors.previous { bookButton(previous, forward: false) }
                if completed {
                    Button(L10n.Localizable.Beta.end, systemImage: "chevron.up") { collapsed = false }
                        .labelStyle(.iconOnly)
                }
                if let next = neighbors.next { bookButton(next, forward: true) }
            }
            .padding(.horizontal)
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.glass)
            .contentShape(.rect)
            .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { value in
                let dx = value.translation.width
                guard setting.readerSwipe, abs(dx) > 65, abs(dx) > abs(value.translation.height) else { return }
                let forward = setting.readingDirection == .rightToLeft ? dx > 0 : dx < 0
                if let item = forward ? neighbors.next : neighbors.previous { switchBook(item) }
            })
        }
    }

    @ViewBuilder
    private func changeTriggers<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
             // Page
            .onChange(of: currentPage) { _, page in
                if !store.showsSliderPreview, Int(pageHandler.sliderValue) != page {
                    pageHandler.sliderValue = Float(page)
                }
                if store.databaseLoadingState == .idle { recordVisit(page) }
            }
            .onChange(of: pageHandler.sliderValue) { _, newValue in
                if !store.showsSliderPreview {
                    setPageIndex(sliderValue: newValue)
                }
            }
            .onChange(of: store.showsSliderPreview) { _, newValue in
                Logger.info("store.showsSliderPreview changed", context: ["isShown": newValue])
                if !newValue { setPageIndex(sliderValue: pageHandler.sliderValue) }
                setAutoPlayPolocy(.off)
            }
            .onChange(of: store.readingProgress, initial: true) { _, progress in
                guard progress > 0 else { return }
                let page = min(progress, max(store.gallery.pageCount, 1))
                currentPage = page
                pageHandler.sliderValue = Float(page)
            }

            // AutoPlay
            .onChange(of: store.route) { _, newValue in
                Logger.info("store.route changed", context: ["route": newValue])
                if ![.hud, .none].contains(newValue) {
                    setAutoPlayPolocy(.off)
                }
            }

            // Orientation
            .onChange(of: setting.enablesLandscape) { _, newValue in
                Logger.info("setting.enablesLandscape changed", context: ["newValue": newValue])
                store.send(.setOrientationPortrait(!newValue))
            }
    }

    private func recordVisit(_ page: Int) {
        guard BrowsingSession.canRecord(recordingID), store.gallery.id == gid,
              !store.showsSliderPreview, scenePhase == .active,
              page < store.gallery.pageCount,
              !completed || spreads.last(page) != store.gallery.pageCount else { return }
        ReadingLibrary.shared.visit(gid, page: page, total: store.gallery.pageCount, owner: owner)
    }

    private func readingPageModel(index: Int, layout: ReaderSpreads, sources: ReaderImageSources) -> ReadingPageModel {
        func image(_ index: Int) -> ReadingImageModel {
            ReadingImageModel(
                index: index, imageURL: sources.urls[index], originalImageURL: sources.originals[index],
                loadingState: sources.states[index] ?? .idle, enablesLiveText: enablesLiveText,
                translation: translationPage(index, sources: sources), crop: setting.readerCrop,
                revision: sources.revision(index)
            )
        }
        let last = layout.last(index)
        let reversed = setting.readingDirection == .rightToLeft
        return ReadingPageModel(
            first: image(reversed ? last : index),
            second: last == index ? nil : image(reversed ? index : last)
        )
    }

    private func translationPage(_ index: Int, sources: ReaderImageSources) -> ReaderTranslationPage? {
        guard textMode == .translation, !showOriginal, let url = sources.urls[index] else { return nil }
        return ReaderTranslationPage(
            url: url, revision: sources.revision(index),
            sourceHint: ReaderTranslationPage.sourceHint(for: store.gallery.language),
            target: targetLanguage.isEmpty ? ReaderTranslationPage.appLanguage : targetLanguage, crop: setting.readerCrop,
            gid: gid, index: index, session: recordingID
        )
    }

    private var nextTranslationPages: [ReaderTranslationPage] {
        guard textMode == .translation, setting.readerCrop == .off else { return [] }
        let last = spreads.last(currentPage)
        let sources = store.imageSources
        return [last + 1, last + 2].compactMap { translationPage($0, sources: sources) }
    }
}

// MARK: Reader panels
private struct ReaderPanelPresentation<Panel: View>: ViewModifier {
    @Binding var isPresented: Bool
    let blurRadius: Double
    let maxWidth: CGFloat
    @ViewBuilder let panel: () -> Panel

    @GestureState private var dragOffset: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if DeviceUtil.isPad {
            // The reader already covers a gallery sheet. Keep panels in its
            // view hierarchy instead of presenting a third modal controller.
            content
                .allowsHitTesting(!isPresented)
                .accessibilityHidden(isPresented)
                .overlay {
                    if isPresented {
                        Color.black.opacity(0.32)
                            .ignoresSafeArea()
                            .onTapGesture { isPresented = false }
                            .accessibilityHidden(true)
                        panel()
                            .environment(\.inSheet, true)
                            .frame(maxWidth: maxWidth, maxHeight: 640)
                            .overlay(alignment: .top) { dragHandle }
                            .clipShape(.rect(cornerRadius: 32, style: .continuous))
                            .shadow(color: .black.opacity(0.2), radius: 24, y: 8)
                            .padding(12)
                            .offset(y: dragOffset)
                            .accessibilityAddTraits(.isModal)
                            .accessibilityAction(.escape) { isPresented = false }
                            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(.snappy, value: isPresented)
        } else {
            content.sheet(isPresented: $isPresented) {
                panel().environment(\.inSheet, true).autoBlur(radius: blurRadius)
            }
        }
    }

    private var dragHandle: some View {
        Capsule()
            .fill(.tertiary)
            .frame(width: 36, height: 5)
            .padding(.top, 6)
            .padding(.bottom, 33)
            .padding(.horizontal, 44)
            .contentShape(.rect)
            .gesture(
                DragGesture()
                    .updating($dragOffset) { value, offset, _ in
                        offset = max(0, value.translation.height)
                    }
                    .onEnded { value in
                        if value.translation.height > 80 || value.predictedEndTranslation.height > 180 {
                            isPresented = false
                        }
                    }
            )
            .accessibilityHidden(true)
    }
}

// MARK: Handler methods
extension ReadingBook {
    func setPageIndex(sliderValue: Float) {
        guard !store.showsSliderPreview else { return }
        if Int(sliderValue) != currentPage, scenePhase == .active { ReadingLibrary.shared.claim(gid, owner: owner) }
        currentPage = min(max(Int(sliderValue), 1), max(store.gallery.pageCount, 1))
    }
    func setAutoPlayPolocy(_ policy: AutoPlayPolicy) {
        autoPlayHandler.setPolicy(policy, updatePageAction: {
            guard scenePhase == .active, ReadingLibrary.shared.owns(gid, owner: owner) else {
                autoPlayHandler.setPolicy(.off, updatePageAction: {})
                return
            }
            updatePageIndex(pageIndex + 1)
            Logger.info("Reader.update", context: ["update": "next"])
        })
    }
    func updatePageIndex(_ newValue: Int) {
        let count = store.gallery.pageCount
        guard count > 0 else { return }
        let layout = spreads
        let index = min(max(newValue, 0), layout.starts.count - 1)
        guard index != pageIndex, layout.starts.indices.contains(index) else { return }
        if scenePhase == .active { ReadingLibrary.shared.claim(gid, owner: owner) }
        currentPage = index == layout.starts.count - 1 ? count : layout.starts[index]
    }
}

// MARK: Gesture
extension ReadingBook {
    var tapGesture: some Gesture {
        let singleTap = SpatialTapGesture(count: 1, coordinateSpace: .named(imageCoordinates))
            .onEnded { tap in
                if textMode == .translation, !showOriginal, translator.handleTap?(tap.location) == true { return }
                gestureHandler.onSingleTapGestureEnded(
                    readingDirection: setting.readingDirection,
                    setPageIndexOffsetAction: {
                        let newValue = pageIndex + $0
                        updatePageIndex(newValue)
                        Logger.info("Reader.update", context: ["update": newValue])
                    },
                    toggleShowsPanelAction: { store.send(.toggleShowsPanel) }
                )
            }
        let doubleTap = TapGesture(count: 2)
            .onEnded {
                withAnimation(.easeOut(duration: 0.2)) {
                    gestureHandler.onDoubleTapGestureEnded(
                        scaleMaximum: setting.maximumScaleFactor,
                        doubleTapScale: setting.doubleTapScaleFactor
                    )
                }
            }
        return ExclusiveGesture(doubleTap, singleTap)
    }
    var magnificationGesture: some Gesture {
        MagnificationGesture()
            .onChanged {
                gestureHandler.onMagnificationGestureChanged(
                    value: $0, scaleMaximum: setting.maximumScaleFactor
                )
            }
            .onEnded { value in
                withAnimation(.easeOut(duration: 0.2)) {
                    gestureHandler.onMagnificationGestureEnded(
                        value: value, scaleMaximum: setting.maximumScaleFactor
                    )
                }
            }
    }
    var dragGesture: some Gesture {
        DragGesture(minimumDistance: .zero, coordinateSpace: .local)
            .onChanged(gestureHandler.onDragGestureChanged)
            .onEnded(gestureHandler.onDragGestureEnded)
    }
}

// MARK: Definition
struct ReadingPageModel: Equatable {
    let first: ReadingImageModel?
    let second: ReadingImageModel?

    var images: [ReadingImageModel] {
        [first, second].compactMap { $0 }
    }
}

struct ReadingImageModel: Equatable {
    let index: Int
    let imageURL: URL?
    let originalImageURL: URL?
    let loadingState: LoadingState
    let enablesLiveText: Bool
    var translation: ReaderTranslationPage?
    var crop: ReaderCrop = .off
    var revision: UUID?
}

enum AutoPlayPolicy: Int, CaseIterable, Identifiable {
    var id: Int { rawValue }

    case off = -1
    case sec1 = 1
    case sec2 = 2
    case sec3 = 3
    case sec4 = 4
    case sec5 = 5
}

extension AutoPlayPolicy {
    var value: String {
        switch self {
        case .off:
            return L10n.Localizable.Enum.AutoPlayPolicy.Value.off
        default:
            return L10n.Localizable.Common.Value.seconds("\(rawValue)")
        }
    }
}

struct ReadingView_Previews: PreviewProvider {
    static var previews: some View {
        NavigationView {
            Text("")
                .fullScreenCover(isPresented: .constant(true)) {
                    ReadingView(
                        store: .init(initialState: .init(gallery: .empty), reducer: ReadingReducer.init),
                        gid: .init(),
                        setting: .constant(.init()),
                        blurRadius: 0
                    )
                }
        }
    }
}
