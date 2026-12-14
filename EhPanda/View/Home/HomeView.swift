//
//  HomeView.swift
//  EhPanda
//

import SwiftUI
import Kingfisher
import SFSafeSymbols
import ComposableArchitecture

struct HomeView: View {
    @Bindable private var store: StoreOf<HomeReducer>
    private let cache: StoreOf<CacheReducer>?
    @AppStorage("home.modules.v1") private var layoutValue = ""
    @State private var editingHome = false
    @State private var localShelf: LocalShelf?
    private var recent: [Gallery] { ReadingLibrary.shared.recentShelf }
    @State private var selectedBook: Gallery?
    private let user: User
    @Binding private var setting: Setting
    private let blurRadius: Double
    private let tagTranslator: TagTranslator
    private let embedsInNavigationStack: Bool

    init(
        store: StoreOf<HomeReducer>,
        cache: StoreOf<CacheReducer>? = nil,
        user: User, setting: Binding<Setting>, blurRadius: Double, tagTranslator: TagTranslator,
        embedsInNavigationStack: Bool = true
    ) {
        self.store = store
        self.cache = cache
        self.user = user
        _setting = setting
        self.blurRadius = blurRadius
        self.tagTranslator = tagTranslator
        self.embedsInNavigationStack = embedsInNavigationStack
    }

    // MARK: HomeView
    var body: some View {
        content
            .navigationDestination(item: navigationRoute) { route in
                destination(for: route)
            }
            .navigationDestination(item: $localShelf) { shelf in
                LocalShelfView(shelf: shelf, setting: $setting, blurRadius: blurRadius)
            }
            .adaptiveGalleryDetail(
                selection: detailRoute,
                blurRadius: blurRadius
            ) { gid in
                GalleryDetailContainer(
                    gid: gid, user: user, setting: $setting,
                    blurRadius: blurRadius, tagTranslator: tagTranslator
                )
            }
            .embeddedInNavigationStack(embedsInNavigationStack)
            .fullScreenCover(item: $selectedBook) { gallery in
                ShelfReader(gallery: gallery, setting: $setting, blurRadius: blurRadius)
            }
    }

    private var layout: HomeLayout { HomeLayout(layoutValue) }

    private var downloads: [String: GalleryCacheItem] {
        Dictionary(cache?.items.filter(\.isLibraryBook).map { ($0.id, $0) } ?? [],
                   uniquingKeysWith: { _, latest in latest })
    }

    private var pinned: [DownloadGroup] {
        cache?.groups.groups.filter { $0.pinned == true } ?? []
    }

    private var recentDownloads: [Gallery] {
        downloads.values.sorted {
            $0.createdDate == $1.createdDate ? $0.id < $1.id : $0.createdDate > $1.createdDate
        }.map { item in
            var gallery = item.gallery
            gallery.pageCount = item.pageCount
            if setting.displaysJapaneseTitle, let title = item.detail.jpnTitle, !title.isEmpty {
                gallery.title = title
            }
            return gallery
        }
    }

    private var content: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 28) {
                ForEach(layout.visible) { section in
                    module(section)
                }
                if layout.visible.allSatisfy({ $0 == .resume || $0 == .downloads || $0 == .pinned }),
                   (layout.hidden.contains(.pinned) || pinned.isEmpty),
                   (layout.hidden.contains(.resume) || recent.isEmpty),
                   (layout.hidden.contains(.downloads) || downloads.isEmpty) {
                    ContentUnavailableView(layout.visible == [.pinned] ? L10n.Localizable.Session.noGroups
                                           : L10n.Localizable.Books.empty, systemImage: "books.vertical")
                }
            }
            .padding(.vertical, 12)
        }
        .appNavigationTitle(L10n.Localizable.HomeView.Title.home, isRoot: embedsInNavigationStack)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(L10n.Localizable.Books.editHome, systemImage: "slider.horizontal.3") {
                    editingHome = true
                }
            }
        }
        .sheet(isPresented: $editingHome) {
            HomeLayoutEditor(layout: layout) { layoutValue = $0.serialized }
                .autoBlur(radius: blurRadius)
                .tint(setting.accentColor)
                .presentationDetents([.medium, .large])
        }
        .onChange(of: layoutValue, initial: true) {
            store.send(.loadModules(layout.visible))
        }
    }

    @ViewBuilder private func module(_ section: HomeSectionType) -> some View {
        let all = { _ = store.send(.setNavigation(.section(section))) }
        switch section {
        case .resume, .downloads:
            let galleries = section == .resume ? recent : recentDownloads
            if !galleries.isEmpty {
                HomeShelf(section: section, galleries: galleries, downloads: downloads, showAll: all, open: read)
            }
        case .pinned:
            if !pinned.isEmpty {
                let grouped = pinnedBooks
                SubSection(title: section.title, showAll: pinned.count > 4, showAllAction: all) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: GalleryStyle.spacing) {
                            ForEach(pinned) { group in
                                groupLink(group, books: grouped[group.id] ?? [])
                            }
                        }
                    }
                    .contentMargins(.horizontal, GalleryStyle.gutter, for: .scrollContent)
                }
            }
        case .popular:
            if store.popularGalleries.isEmpty {
                placeholder(section, failed: store.popularLoadingState.failed != nil) {
                    store.send(.fetchPopularGalleries)
                }
            } else {
                SubSection(
                    title: section.title, isLoading: store.popularLoadingState == .loading,
                    reloadAction: { store.send(.fetchPopularGalleries) }, showAllAction: all
                ) {
                    CardSlideSection(galleries: store.popularGalleries, navigateAction: navigateTo(gid:))
                        .equatable()
                }
            }
        case .frontpage:
            if store.frontpageGalleries.isEmpty {
                placeholder(section, failed: store.frontpageLoadingState.failed != nil) {
                    store.send(.fetchFrontpageGalleries)
                }
            } else {
                CoverWallSection(
                    galleries: store.frontpageGalleries, isLoading: store.frontpageLoadingState == .loading,
                    navigateAction: navigateTo(gid:), showAllAction: all,
                    reloadAction: { store.send(.fetchFrontpageGalleries) }
                )
            }
        case .toplists:
            let loading = store.toplistsLoadingState.values.contains(.loading)
            if store.toplistsGalleries.isEmpty {
                placeholder(section, failed: !loading && !store.toplistsLoadingState.isEmpty) {
                    store.send(.fetchAllToplistsGalleries)
                }
            } else {
                ToplistsSection(
                    galleries: store.toplistsGalleries, isLoading: loading,
                    navigateAction: navigateTo(gid:), showAllAction: all,
                    reloadAction: { store.send(.fetchAllToplistsGalleries) }
                )
                .equatable()
            }
        }
    }

    private func placeholder(_ section: HomeSectionType, failed: Bool, retry: @escaping () -> Void) -> some View {
        HStack {
            Text(section.title).font(.title3.bold())
            Spacer()
            if failed {
                Button(L10n.Localizable.CacheView.Button.retry, systemImage: "arrow.clockwise", action: retry)
                    .font(.subheadline)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .padding(.horizontal)
    }

    private func read(_ gallery: Gallery) {
        if let item = downloads[gallery.id] { DatabaseClient.live.prepareDownload(item) }
        selectedBook = gallery
    }

    private var navigationRoute: Binding<HomeReducer.Route?> {
        Binding(
            get: {
                guard let route = store.route else { return nil }
                if case .section = route { return route }
                return nil
            },
            set: { route in
                store.send(.setNavigation(route))
            }
        )
    }

    private var detailRoute: Binding<String?> {
        Binding(
            get: {
                guard case .detail(let gid) = store.route else { return nil }
                return gid
            },
            set: { gid in
                store.send(.setNavigation(gid.map(HomeReducer.Route.detail)))
            }
        )
    }

}

// MARK: Navigation
private extension HomeView {
    @ViewBuilder func destination(for route: HomeReducer.Route) -> some View {
        switch route {
        case .detail(let gid):
            GalleryDetailContainer(
                gid: gid, user: user, setting: $setting,
                blurRadius: blurRadius, tagTranslator: tagTranslator
            )
        case .section(let section):
            switch section {
            case .resume, .downloads:
                ShelfGrid(
                    section: section, downloadsList: section == .downloads ? recentDownloads : [],
                    downloads: downloads, open: read
                )
            case .pinned:
                let grouped = pinnedBooks
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 144))], spacing: 20) {
                        ForEach(pinned) { group in groupLink(group, books: grouped[group.id] ?? []) }
                    }.padding()
                }.appNavigationTitle(section.title)
            case .popular:
                PopularView(
                    store: store.scope(state: \.popularSectionState, action: \.popularSection),
                    user: user, setting: $setting, blurRadius: blurRadius, tagTranslator: tagTranslator,
                    embedsInNavigationStack: false
                )
            case .frontpage:
                FrontpageView(
                    store: store.scope(state: \.frontpageState, action: \.frontpage),
                    user: user, setting: $setting, blurRadius: blurRadius, tagTranslator: tagTranslator
                )
            case .toplists:
                ToplistsView(
                    store: store.scope(state: \.toplistsState, action: \.toplists),
                    user: user, setting: $setting, blurRadius: blurRadius, tagTranslator: tagTranslator
                )
            }
        }
    }

    private var pinnedBooks: [UUID: [GalleryCacheItem]] {
        guard let cache else { return [:] }
        let groups = cache.groups.assignments
        let ids = Set(pinned.map(\.id))
        var result = [UUID: [GalleryCacheItem]]()
        for item in cache.items where item.isLibraryBook {
            if let id = groups[item.id], ids.contains(id) { result[id, default: []].append(item) }
        }
        return result
    }

    private func groupLink(_ group: DownloadGroup, books: [GalleryCacheItem]) -> some View {
        Button {
            localShelf = .group(group.id, group.name)
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                GroupCollage(books: books, cover: group.coverID, style: group)
                    .frame(width: 136, height: 104)
                    .clipShape(.rect(cornerRadius: GalleryStyle.coverRadius))
                Text(group.name).lineLimit(1).font(.subheadline.weight(.medium))
                Text(books.count.formatted()).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .frame(width: 136, alignment: .leading)
        }
        .buttonStyle(.plain)
    }

    func navigateTo(gid: String) {
        store.send(.setNavigation(.detail(gid)))
    }
}

private struct HomePressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .opacity(configuration.isPressed ? 0.78 : 1)
            .animation(.snappy(duration: 0.18), value: configuration.isPressed)
    }
}

// MARK: CardSlideSection
private struct CardSlideSection: View, Equatable {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private let galleries: [Gallery]
    private let navigateAction: (String) -> Void

    init(
        galleries: [Gallery],
        navigateAction: @escaping (String) -> Void
    ) {
        self.galleries = galleries
        self.navigateAction = navigateAction
    }

    private var cardHeight: CGFloat {
        dynamicTypeSize.isAccessibilitySize ? 280 : Defaults.FrameSize.cardCellHeight
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.galleries.count == rhs.galleries.count else { return false }
        return zip(lhs.galleries, rhs.galleries).allSatisfy { lhs, rhs in
            lhs.id == rhs.id
                && lhs.title == rhs.title
                && lhs.rating == rhs.rating
                && lhs.coverURL == rhs.coverURL
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let columns = max(1, floor((proxy.size.width - 20) / 358))
            let horizontalMargin = GalleryStyle.gutter
            let cardWidth = max(1, (proxy.size.width - 2 * horizontalMargin + 12) / columns - 12)

            GlassEffectContainer(spacing: 12) {
                ScrollView(.horizontal) {
                    HStack(spacing: 12) {
                        ForEach(galleries) { gallery in
                            Button {
                                navigateAction(gallery.id)
                            } label: {
                                GalleryCardCell(
                                    gallery: gallery,
                                    width: cardWidth,
                                    height: cardHeight
                                )
                                .tint(.primary)
                                .multilineTextAlignment(.leading)
                            }
                            .buttonStyle(.plain)
                            .galleryContextMenu(gallery: gallery)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollIndicators(.hidden)
                .contentMargins(.horizontal, horizontalMargin, for: .scrollContent)
                .scrollTargetBehavior(
                    .viewAligned(limitBehavior: .alwaysByOne, anchor: .leading)
                )
            }
        }
        .frame(height: cardHeight)
    }
}

// MARK: CoverWallSection
private struct CoverWallSection: View {
    private let galleries: [Gallery]
    private let isLoading: Bool
    private let navigateAction: (String) -> Void
    private let showAllAction: () -> Void
    private let reloadAction: () -> Void

    init(
        galleries: [Gallery], isLoading: Bool,
        navigateAction: @escaping (String) -> Void,
        showAllAction: @escaping () -> Void,
        reloadAction: @escaping () -> Void
    ) {
        self.galleries = galleries
        self.isLoading = isLoading
        self.navigateAction = navigateAction
        self.showAllAction = showAllAction
        self.reloadAction = reloadAction
    }

    private var dataSource: [[Gallery]] {
        stride(from: 0, to: galleries.count, by: 2).map { index in
            Array(galleries[index...].prefix(2))
        }
    }

    var body: some View {
        SubSection(
            title: L10n.Localizable.HomeView.Section.Title.frontpage,
            isLoading: isLoading,
            reloadAction: reloadAction,
            showAllAction: showAllAction
        ) {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: GalleryStyle.spacing) {
                    ForEach(dataSource, id: \.first) {
                        VerticalCoverStack(galleries: $0, navigateAction: navigateAction)
                    }
                }
            }
            .contentMargins(.horizontal, 16, for: .scrollContent)
            .frame(height: Defaults.ImageSize.rowH * 2 + 12)
        }
    }
}

private struct VerticalCoverStack: View {
    private let galleries: [Gallery]
    private let navigateAction: (String) -> Void

    init(galleries: [Gallery], navigateAction: @escaping (String) -> Void) {
        self.galleries = galleries
        self.navigateAction = navigateAction
    }

    private func placeholder() -> some View {
        Placeholder(style: .activity(ratio: Defaults.ImageSize.headerAspect))
    }
    private func imageContainer(gallery: Gallery) -> some View {
        Button {
            navigateAction(gallery.id)
        } label: {
            KFImage(gallery.coverURL)
                .placeholder(placeholder)
                .defaultModifier()
                .scaledToFill()
                .frame(width: Defaults.ImageSize.rowW, height: Defaults.ImageSize.rowH)
                .overlay(alignment: .bottomLeading) { GalleryProgressOverlay(gallery: gallery) }
                .clipShape(.rect(cornerRadius: GalleryStyle.coverRadius))
                .overlay {
                    RoundedRectangle(cornerRadius: GalleryStyle.coverRadius)
                        .stroke(Color(uiColor: .separator).opacity(0.3), lineWidth: 0.5)
                }
        }
        .buttonStyle(HomePressableButtonStyle())
        .galleryContextMenu(gallery: gallery)
    }

    var body: some View {
        VStack(spacing: 12) {
            ForEach(galleries, content: imageContainer)
        }
    }
}

// MARK: ToplistsSection
private struct ToplistsSection: View, Equatable {
    private let galleries: [Int: [Gallery]]
    private let isLoading: Bool
    private let navigateAction: (String) -> Void
    private let showAllAction: () -> Void
    private let reloadAction: () -> Void

    init(
        galleries: [Int: [Gallery]], isLoading: Bool,
        navigateAction: @escaping (String) -> Void,
        showAllAction: @escaping () -> Void,
        reloadAction: @escaping () -> Void
    ) {
        self.galleries = galleries
        self.isLoading = isLoading
        self.navigateAction = navigateAction
        self.showAllAction = showAllAction
        self.reloadAction = reloadAction
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.isLoading == rhs.isLoading else { return false }
        let visibleCount = DeviceUtil.isPad ? 6 : 3
        return ToplistsType.allCases.allSatisfy { type in
            visibleGalleriesEqual(
                lhs.galleries[type.categoryIndex],
                rhs.galleries[type.categoryIndex],
                maximumCount: visibleCount
            )
        }
    }

    private static func visibleGalleriesEqual(
        _ lhs: [Gallery]?,
        _ rhs: [Gallery]?,
        maximumCount: Int
    ) -> Bool {
        let lhs = (lhs ?? []).prefix(maximumCount)
        let rhs = (rhs ?? []).prefix(maximumCount)
        return lhs.elementsEqual(rhs) { lhs, rhs in
            lhs.id == rhs.id
                && lhs.title == rhs.title
                && lhs.uploader == rhs.uploader
                && lhs.coverURL == rhs.coverURL
        }
    }

    private func galleries(type: ToplistsType, range: ClosedRange<Int>) -> [Gallery] {
        Array((galleries[type.categoryIndex] ?? []).dropFirst(range.lowerBound).prefix(range.count))
    }

    var body: some View {
        SubSection(
            title: L10n.Localizable.HomeView.Section.Title.toplists,
            isLoading: isLoading,
            reloadAction: reloadAction,
            showAllAction: showAllAction
        ) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 24) {
                    ForEach(ToplistsType.allCases) { type in
                        if galleries[type.categoryIndex]?.isEmpty == false { verticalStacks(type: type) }
                    }
                }
            }
            .contentMargins(.horizontal, 16, for: .scrollContent)
        }
    }
    private func verticalStacks(type: ToplistsType) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(type.value)
                .font(.headline)
            HStack(alignment: .top, spacing: 20) {
                VerticalToplistsStack(
                    galleries: galleries(type: type, range: 0...2), startRanking: 1,
                    navigateAction: navigateAction
                )
                if DeviceUtil.isPad, (galleries[type.categoryIndex]?.count ?? 0) > 3 {
                    VerticalToplistsStack(
                        galleries: galleries(type: type, range: 3...5), startRanking: 4,
                        navigateAction: navigateAction
                    )
                }
            }
        }
        .padding(.vertical, 4)
    }
}

private struct VerticalToplistsStack: View {
    private let galleries: [Gallery]
    private let startRanking: Int
    private let navigateAction: (String) -> Void

    init(galleries: [Gallery], startRanking: Int, navigateAction: @escaping (String) -> Void) {
        self.galleries = galleries
        self.startRanking = startRanking
        self.navigateAction = navigateAction
    }

    var body: some View {
        VStack(spacing: 10) {
            ForEach(0..<galleries.count, id: \.self) { index in
                VStack(spacing: 10) {
                    Button {
                        navigateAction(galleries[index].id)
                    } label: {
                        GalleryRankingCell(gallery: galleries[index], ranking: startRanking + index)
                            .equatable()
                            .tint(.primary)
                            .multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.plain)
                    .contentShape(Rectangle())
                    .galleryContextMenu(gallery: galleries[index])
                    if index != galleries.count - 1 {
                        Divider()
                    }
                }
            }
        }
        .frame(width: Defaults.FrameSize.rankingCellWidth)
    }
}

struct HomeView_Previews: PreviewProvider {
    static var previews: some View {
        HomeView(
            store: .init(initialState: .init(), reducer: HomeReducer.init),
            user: .init(),
            setting: .constant(.init()),
            blurRadius: 0,
            tagTranslator: .init()
        )
    }
}
