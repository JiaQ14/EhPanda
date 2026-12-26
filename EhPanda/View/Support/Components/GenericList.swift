//
//  GenericList.swift
//  EhPanda
//

import SwiftUI
import ComposableArchitecture

enum GalleryListRefresh {
    static func perform(_ action: @escaping () async -> Void) async {
        async let refresh: Void = action()
        async let minimumDuration: Void = waitForMinimumDuration()
        _ = await (refresh, minimumDuration)
    }

    private static func waitForMinimumDuration() async {
        try? await Task.sleep(for: .milliseconds(600))
    }
}

extension EnvironmentValues {
    @Entry var galleryHeader: GalleryHeaderMetrics?
    @Entry var galleryContentHeaderHeight: CGFloat = 0
}

@Observable final class GalleryHeaderMetrics {
    var height: CGFloat = 0 {
        didSet { update(offset: lastOffset) }
    }
    @ObservationIgnored private var lastOffset: CGFloat = 0
    private(set) var pullDistance: CGFloat = 0
    private(set) var coversNavigationArea = false

    func update(offset: CGFloat) {
        // The system large title lives inside the scroll view. Extend the header
        // background only when the first row can reach the navigation area.
        lastOffset = offset
        let distance = height > 0 ? max(0, -offset) : 0
        let covers = height > 0 && offset >= height
        if pullDistance != distance { pullDistance = distance }
        if coversNavigationArea != covers { coversNavigationArea = covers }
    }
}

extension View {
    func galleryListHeader<Header: View>(
        reservesContentSpace: Bool = false, @ViewBuilder _ header: () -> Header
    ) -> some View {
        modifier(GalleryListHeader(reservesContentSpace: reservesContentSpace, header: header()))
    }
}

private struct GalleryListHeader<Header: View>: ViewModifier {
    @State private var metrics = GalleryHeaderMetrics()
    let reservesContentSpace: Bool
    let header: Header

    func body(content: Content) -> some View {
        // Keep the vertical list attached to the navigation bar, even when the header scrolls horizontally.
        content
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top
            } action: { _, offset in
                metrics.update(offset: offset)
            }
            .environment(\.galleryHeader, metrics)
            .environment(\.galleryContentHeaderHeight, reservesContentSpace ? metrics.height : 0)
            .safeAreaInset(edge: .top, spacing: 0) {
                if !reservesContentSpace { controls }
            }
            .overlay(alignment: .top) {
                if reservesContentSpace { controls }
            }
    }

    private var controls: some View {
        VStack(spacing: 0) { header }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { metrics.height = $0 }
            .background(
                Color(uiColor: .systemBackground),
                ignoresSafeAreaEdges: metrics.coversNavigationArea ? .top : []
            )
            .offset(y: metrics.pullDistance)
    }
}

// Gallery equality is identity-only. SwiftUI may compare the entire array
// before it reaches the collection view, so carry content equality through
// each list layer without copying the array or changing navigation identity.
struct GalleryListSnapshot: RandomAccessCollection, Equatable {
    struct Entry: Identifiable, Equatable {
        let gallery: Gallery
        var id: String { gallery.id }

        static func == (lhs: Self, rhs: Self) -> Bool {
            let left = lhs.gallery
            let right = rhs.gallery
            return left.id == right.id
                && left.title == right.title
                && left.rating == right.rating
                && left.category == right.category
                && left.uploader == right.uploader
                && left.pageCount == right.pageCount
                && left.postedDate == right.postedDate
                && left.coverURL == right.coverURL
                && left.galleryURL == right.galleryURL
                && left.token == right.token
                && left.lastOpenDate == right.lastOpenDate
                && left.tagSnapshot == right.tagSnapshot
        }
    }

    private let items: [Gallery]
    init(_ items: [Gallery]) { self.items = items }
    var startIndex: Int { items.startIndex }
    var endIndex: Int { items.endIndex }
    subscript(index: Int) -> Entry { .init(gallery: items[index]) }

    static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.count == rhs.count else { return false }
        // A loading-state change commonly carries the very same Swift array.
        // Compare addresses only while both immutable buffers are borrowed.
        let shared = lhs.items.withUnsafeBufferPointer { left in
            rhs.items.withUnsafeBufferPointer { right in left.baseAddress == right.baseAddress }
        }
        return shared || lhs.elementsEqual(rhs)
    }
}

struct GenericList: View {
    private let galleries: GalleryListSnapshot
    private let setting: Setting
    private let translationRevision: TagTranslator.RenderRevision?
    private let datasetIdentity: AnyHashable
    private let presentations: [String: GalleryListPresentation]
    private let actionsProvider: ((String) -> [GalleryListAction])?
    private let pageNumber: PageNumber?
    private let loadingState: LoadingState
    private let footerLoadingState: LoadingState
    private let fetchAction: (() async -> Void)?
    private let fetchMoreAction: (() -> Void)?
    private let navigateAction: ((String) -> Void)?
    private let translateAction: ((String) -> (String, TagTranslation?))?

    init(
        galleries: [Gallery], setting: Setting,
        translationRevision: TagTranslator.RenderRevision? = nil,
        datasetIdentity: AnyHashable = AnyHashable(0),
        presentations: [String: GalleryListPresentation] = [:],
        actionsProvider: ((String) -> [GalleryListAction])? = nil,
        pageNumber: PageNumber?,
        loadingState: LoadingState, footerLoadingState: LoadingState,
        fetchAction: (() async -> Void)? = nil,
        fetchMoreAction: (() -> Void)? = nil,
        navigateAction: ((String) -> Void)? = nil,
        translateAction: ((String) -> (String, TagTranslation?))? = nil
    ) {
        self.galleries = GalleryListSnapshot(galleries)
        self.setting = setting
        self.translationRevision = translationRevision
        self.datasetIdentity = datasetIdentity
        self.presentations = presentations
        self.actionsProvider = actionsProvider
        self.pageNumber = pageNumber
        self.loadingState = loadingState
        self.footerLoadingState = footerLoadingState
        self.fetchAction = fetchAction
        self.fetchMoreAction = fetchMoreAction
        self.navigateAction = navigateAction
        self.translateAction = translateAction
    }

    var body: some View {
        Group {
            switch setting.listDisplayMode {
            case .detail:
                let list = DetailList(
                    galleries: galleries, setting: setting, pageNumber: pageNumber,
                    presentations: presentations,
                    actionsProvider: actionsProvider,
                    footerLoadingState: footerLoadingState, fetchMoreAction: fetchMoreAction,
                    navigateAction: navigateAction, translateAction: translateAction
                )
                if let fetchAction {
                    list.refreshable { await GalleryListRefresh.perform(fetchAction) }
                } else {
                    list
                }
            case .waterfall, .covers:
                WaterfallList(
                    galleries: galleries, setting: setting,
                    translationRevision: translationRevision,
                    datasetIdentity: datasetIdentity, pageNumber: pageNumber,
                    presentations: presentations,
                    actionsProvider: actionsProvider,
                    loadingState: loadingState, footerLoadingState: footerLoadingState,
                    fetchAction: fetchAction, fetchMoreAction: fetchMoreAction,
                    navigateAction: navigateAction, translateAction: translateAction
                )
            }
        }
        .opacity(galleries.isEmpty && loadingState != .idle ? 0 : 1)
        .overlay {
            if galleries.isEmpty && loadingState == .loading {
                LoadingView()
            } else if galleries.isEmpty, let error = loadingState.failed {
                if let fetchAction {
                    ErrorView(error: error) {
                        Task { await fetchAction() }
                    }
                } else {
                    ErrorView(error: error)
                }
            }
        }
        .animation(
            .easeInOut(duration: 0.2),
            value: galleries.isEmpty && loadingState != .idle
        )
    }
}

// MARK: DetailList
private struct DetailList: View {
    @Environment(\.galleryContentHeaderHeight) private var contentHeaderHeight
    private let galleries: GalleryListSnapshot
    private let setting: Setting
    private let pageNumber: PageNumber?
    private let presentations: [String: GalleryListPresentation]
    private let actionsProvider: ((String) -> [GalleryListAction])?
    private let footerLoadingState: LoadingState
    private let fetchMoreAction: (() -> Void)?
    private let navigateAction: ((String) -> Void)?
    private let translateAction: ((String) -> (String, TagTranslation?))?

    init(
        galleries: GalleryListSnapshot, setting: Setting, pageNumber: PageNumber?,
        presentations: [String: GalleryListPresentation],
        actionsProvider: ((String) -> [GalleryListAction])?,
        footerLoadingState: LoadingState,
        fetchMoreAction: (() -> Void)?,
        navigateAction: ((String) -> Void)? = nil,
        translateAction: ((String) -> (String, TagTranslation?))? = nil
    ) {
        self.galleries = galleries
        self.setting = setting
        self.pageNumber = pageNumber
        self.presentations = presentations
        self.actionsProvider = actionsProvider
        self.footerLoadingState = footerLoadingState
        self.fetchMoreAction = fetchMoreAction
        self.navigateAction = navigateAction
        self.translateAction = translateAction
    }

    var body: some View {
        List {
            ForEach(galleries) { entry in
                // Isolate the preview's changing identity from List's row enumeration.
                VStack(spacing: 0) {
                    DetailRow(
                        entry: entry, setting: setting, presentation: presentations[entry.id],
                        actionsProvider: actionsProvider, navigateAction: navigateAction, translateAction: translateAction
                    )
                }
                .listRowInsets(.init(
                    top: 12 + (entry.id == galleries.first?.id ? contentHeaderHeight : 0),
                    leading: GalleryStyle.gutter, bottom: 12, trailing: GalleryStyle.gutter
                ))
                .listRowSeparator(.visible, edges: .bottom)
                .listRowBackground(Color.clear)
                .onAppear {
                    if entry.id == galleries.last?.id,
                       pageNumber?.hasNextPage() == true,
                       footerLoadingState == .idle
                    {
                        fetchMoreAction?()
                    }
                }
            }
            if !galleries.isEmpty, pageNumber?.hasNextPage() == true, footerLoadingState != .idle {
                FetchMoreFooter(
                    loadingState: footerLoadingState,
                    retryAction: fetchMoreAction
                )
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .contentMargins(.top, contentHeaderHeight > 0 ? contentHeaderHeight : nil, for: .scrollIndicators)
        .scrollContentBackground(.hidden)
        .background(Color(uiColor: .systemBackground))
        // Preserve the list behind the translucent keyboard, including its dismissal.
        .ignoresSafeArea(.all, edges: .bottom)
    }
}

// SwiftUI can enumerate all List IDs up front. Resolve menus only for mounted rows.
private struct DetailRow: View {
    let entry: GalleryListSnapshot.Entry
    let setting: Setting
    let presentation: GalleryListPresentation?
    let actionsProvider: ((String) -> [GalleryListAction])?
    let navigateAction: ((String) -> Void)?
    let translateAction: ((String) -> (String, TagTranslation?))?

    var body: some View {
        let gallery = entry.gallery
        let actions = actionsProvider?(gallery.id) ?? []

        GalleryDetailCell(
            gallery: gallery,
            setting: setting,
            presentation: presentation,
            actions: actions,
            translateAction: translateAction
        )
        .galleryContextMenu(gallery: gallery, actions: actions)
        .onTapGesture {
            navigateAction?(gallery.id)
        }
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            navigateAction?(gallery.id)
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            swipeButtons(
                actions.filter { $0.edge == .leading }
            )
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            swipeButtons(
                actions.filter { $0.edge == .trailing }
            )
        }
    }

    @ViewBuilder
    private func swipeButtons(_ actions: [GalleryListAction]) -> some View {
        ForEach(actions.indices, id: \.self) { index in
            let item = actions[index]
            Button(role: item.role.buttonRole, action: item.action) {
                Label(item.title, systemImage: item.systemImage)
            }
            .tint(item.tint.color)
        }
    }
}

// MARK: WaterfallList
private struct WaterfallList: View {
    @AppStorage("gallery.columnOffset") private var columnOffset = 0
    @State private var refreshRevision = 0

    private let galleries: GalleryListSnapshot
    private let setting: Setting
    private let translationRevision: TagTranslator.RenderRevision?
    private let datasetIdentity: AnyHashable
    private let pageNumber: PageNumber?
    private let presentations: [String: GalleryListPresentation]
    private let actionsProvider: ((String) -> [GalleryListAction])?
    private let loadingState: LoadingState
    private let footerLoadingState: LoadingState
    private let fetchAction: (() async -> Void)?
    private let fetchMoreAction: (() -> Void)?
    private let navigateAction: ((String) -> Void)?
    private let translateAction: ((String) -> (String, TagTranslation?))?

    init(
        galleries: GalleryListSnapshot, setting: Setting,
        translationRevision: TagTranslator.RenderRevision?,
        datasetIdentity: AnyHashable,
        pageNumber: PageNumber?,
        presentations: [String: GalleryListPresentation],
        actionsProvider: ((String) -> [GalleryListAction])?,
        loadingState: LoadingState, footerLoadingState: LoadingState,
        fetchAction: (() async -> Void)?,
        fetchMoreAction: (() -> Void)?,
        navigateAction: ((String) -> Void)? = nil,
        translateAction: ((String) -> (String, TagTranslation?))? = nil
    ) {
        self.galleries = galleries
        self.setting = setting
        self.translationRevision = translationRevision
        self.datasetIdentity = datasetIdentity
        self.pageNumber = pageNumber
        self.presentations = presentations
        self.actionsProvider = actionsProvider
        self.loadingState = loadingState
        self.footerLoadingState = footerLoadingState
        self.fetchAction = fetchAction
        self.fetchMoreAction = fetchMoreAction
        self.navigateAction = navigateAction
        self.translateAction = translateAction
    }

    var body: some View {
        WaterfallCollectionView(
            columnOffset: $columnOffset,
            galleries: galleries,
            setting: setting,
            translationRevision: translationRevision,
            datasetIdentity: datasetIdentity,
            presentations: presentations,
            actionsProvider: actionsProvider,
            pageNumber: pageNumber,
            loadingState: loadingState,
            footerLoadingState: footerLoadingState,
            refreshRevision: refreshRevision,
            fetchAction: waterfallRefreshAction,
            fetchMoreAction: fetchMoreAction,
            navigateAction: navigateAction,
            translateAction: translateAction
        )
        .ignoresSafeArea(.all, edges: [.top, .bottom])
        .background(Color(uiColor: .systemBackground))
    }

    @MainActor
    private func performRefresh() async {
        guard let fetchAction else { return }
        await GalleryListRefresh.perform(fetchAction)
        refreshRevision &+= 1
    }

    private var waterfallRefreshAction: (() async -> Void)? {
        guard fetchAction != nil else { return nil }
        return { await performRefresh() }
    }
}
