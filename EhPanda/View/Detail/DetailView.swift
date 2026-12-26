//
//  DetailView.swift
//  EhPanda
//

import SwiftUI
import AppIntents
import Kingfisher
import ComposableArchitecture
import CommonMark

private enum DetailNavigationRoute: Hashable {
    case previews
    case comments(URL)
    case detailSearch(String)
    case galleryInfos(DetailGalleryInfosDestination)
}

private struct DetailGalleryInfosDestination: Hashable {
    let gallery: Gallery
    let galleryDetail: GalleryDetail

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.gallery.id == rhs.gallery.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(gallery.id)
    }
}

struct GalleryDetailContainer: View {
    private let gid: String
    private let user: User
    @Binding private var setting: Setting
    private let blurRadius: Double
    private let tagTranslator: TagTranslator

    @State private var store: StoreOf<DetailReducer>

    init(
        gid: String,
        user: User,
        setting: Binding<Setting>,
        blurRadius: Double,
        tagTranslator: TagTranslator
    ) {
        self.gid = gid
        self.user = user
        _setting = setting
        self.blurRadius = blurRadius
        self.tagTranslator = tagTranslator
        _store = State(
            initialValue: Store(initialState: .init()) { DetailReducer() }
        )
    }

    var body: some View {
        DetailView(
            store: store,
            gid: gid,
            user: user,
            setting: $setting,
            blurRadius: blurRadius,
            tagTranslator: tagTranslator
        )
    }
}

struct DetailView: View {
    @Environment(\.isStandaloneGalleryWindow)
    private var isStandaloneGalleryWindow
    @Bindable private var store: StoreOf<DetailReducer>
    private let gid: String
    private let user: User
    @Binding private var setting: Setting
    private let blurRadius: Double
    private let tagTranslator: TagTranslator
    @State private var showsDeleteCacheConfirmation = false
    @State private var localShelf: LocalShelf?
    @State private var recordingID = BrowsingSession.recordingID

    init(
        store: StoreOf<DetailReducer>, gid: String,
        user: User, setting: Binding<Setting>, blurRadius: Double, tagTranslator: TagTranslator
    ) {
        self.store = store
        self.gid = gid
        self.user = user
        _setting = setting
        self.blurRadius = blurRadius
        self.tagTranslator = tagTranslator
    }

    var content: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 24) {
                HeaderSection(
                    gallery: store.gallery,
                    galleryDetail: store.galleryDetail ?? .empty,
                    user: user,
                    displaysJapaneseTitle: setting.displaysJapaneseTitle,
                    showFullTitle: store.showsFullTitle,
                    showFullTitleAction: { store.send(.toggleShowFullTitle) },
                    favorAction: { store.send(.favorGallery($0)) },
                    unfavorAction: { store.send(.unfavorGallery) },
                    navigateReadingAction: { store.send(.setNavigation(.reading())) },
                    cacheItem: store.cacheItem,
                    download: {
                        if let item = store.cacheItem {
                            if item.status.isActive { store.send(.pauseCache) }
                            else if !item.isComplete { store.send(.resumeCache(.init(setting: setting))) }
                        } else {
                            store.send(.enqueueCache(.init(setting: setting)))
                        }
                    },
                    showInfos: {
                        if let detail = store.galleryDetail {
                            store.send(.setNavigation(.galleryInfos(store.gallery, detail)))
                        }
                    },
                    rate: { store.send(.toggleShowUserRating) },
                    navigateUploaderAction: {
                        if let uploader = store.galleryDetail?.uploader {
                            let keyword = "uploader:" + "\"\(uploader)\""
                            store.send(.setNavigation(.detailSearch(keyword)))
                        }
                    }
                )
                .padding(.horizontal)
                DetailReadingInfo(gallery: store.gallery, item: store.cacheItem, destination: $localShelf)
                    .padding(.horizontal)
                if store.showsUserRating {
                    RatingView(rating: Float(store.userRating) / 2)
                        .font(.system(size: 24))
                        .foregroundStyle(.yellow)
                        .padding(.vertical, 8)
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { store.send(.updateRating($0)) }
                                .onEnded { store.send(.confirmRating($0)) }
                        )
                }
                if !store.galleryPreviewURLs.isEmpty {
                    PreviewsSection(
                        pageCount: store.galleryDetail?.pageCount ?? 0,
                        previewURLs: store.galleryPreviewURLs,
                        navigatePreviewsAction: { store.send(.setNavigation(.previews)) },
                        navigateReadingAction: { store.send(.readPage($0)) }
                    )
                }
                if !store.galleryTags.isEmpty {
                    TagsSection(
                        tags: store.galleryTags, showsImages: setting.showsImagesInTags,
                        voteTagAction: { store.send(.voteTag($0, $1)) },
                        navigateSearchAction: { store.send(.setNavigation(.detailSearch($0))) },
                        navigateTagDetailAction: { store.send(.setNavigation(.tagDetail($0))) },
                        translateAction: { tagTranslator.lookup(word: $0, returnOriginal: !setting.translatesTags) }
                    )
                }
                Button {
                    if let title = store.galleryDetail?.trimmedTitle {
                        store.send(.setNavigation(.detailSearch(title)))
                    }
                } label: {
                    HStack {
                        Label(L10n.Localizable.DetailView.ActionSection.Button.similarGallery,
                              systemImage: "rectangle.stack")
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption)
                    }
                    .font(.headline)
                    .padding(.horizontal)
                    .frame(minHeight: 44)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                CommentsSection(
                    comments: store.galleryComments,
                    navigateCommentAction: {
                        if let galleryURL = store.gallery.galleryURL {
                            store.send(.setNavigation(.comments(galleryURL)))
                        }
                    },
                    navigatePostCommentAction: { store.send(.setNavigation(.postComment())) }
                )
            }
        }
        .contentMargins(.top, 16, for: .scrollContent)
        .contentMargins(.bottom, 20, for: .scrollContent)
        .frame(maxWidth: 1000)
        .frame(maxWidth: .infinity)
        .opacity(store.galleryDetail == nil ? 0 : 1)
        .overlay {
            if store.galleryDetail == nil {
                if store.loadingState == .loading {
                    LoadingView()
                } else if let error = store.loadingState.failed {
                    ErrorView(
                        error: error,
                        action: error.isRetryable != false
                            ? { store.send(.fetchGalleryDetail) }
                            : nil
                    )
                }
            }
        }
    }

    func modalModifiers<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .fullScreenCover(item: $store.route.sending(\.setNavigation).reading) { _ in
                ReadingView(
                    store: store.scope(state: \.readingState, action: \.reading),
                    gid: gid,
                    setting: $setting,
                    blurRadius: blurRadius
                )
                .autoBlur(radius: blurRadius)
            }
            .sheet(item: $store.route.sending(\.setNavigation).archives, id: \.0.absoluteString) { urls in
                let (galleryURL, archiveURL) = urls
                ArchivesView(
                    store: store.scope(state: \.archivesState, action: \.archives),
                    gid: gid,
                    user: user,
                    galleryURL: galleryURL,
                    archiveURL: archiveURL
                )
                .accentColor(setting.accentColor)
                .autoBlur(radius: blurRadius)
            }
            .sheet(item: $store.route.sending(\.setNavigation).torrents) { _ in
                TorrentsView(
                    store: store.scope(state: \.torrentsState, action: \.torrents),
                    gid: gid,
                    token: store.gallery.token,
                    blurRadius: blurRadius
                )
                .accentColor(setting.accentColor)
                .autoBlur(radius: blurRadius)
            }
            .sheet(item: $store.route.sending(\.setNavigation).share, id: \.absoluteString) { url in
                ActivityView(activityItems: [url])
                    .autoBlur(radius: blurRadius)
            }
            .sheet(item: $store.route.sending(\.setNavigation).postComment) { _ in
                PostCommentView(
                    title: L10n.Localizable.PostCommentView.Title.postComment,
                    content: $store.commentContent,
                    isFocused: $store.postCommentFocused,
                    postAction: {
                        if let galleryURL = store.gallery.galleryURL {
                            store.send(.postComment(galleryURL))
                        }
                        store.send(.setNavigation(nil))
                    },
                    cancelAction: { store.send(.setNavigation(nil)) },
                    onAppearAction: { store.send(.onPostCommentAppear) }
                )
                .accentColor(setting.accentColor)
                .autoBlur(radius: blurRadius)
            }
            .sheet(item: $store.route.sending(\.setNavigation).newDawn) { greeting in
                NewDawnView(greeting: greeting)
                    .autoBlur(radius: blurRadius)
            }
            .sheet(item: $store.route.sending(\.setNavigation).tagDetail, id: \.title) { detail in
                TagDetailView(detail: detail)
                    .autoBlur(radius: blurRadius)
            }
    }

    var body: some View {
        modalModifiers(content: { content })
            .userActivity(
                GallerySceneActivity.activityType,
                element: screenGalleryEntity
            ) { entity, activity in
                activity.title = entity.title
                activity.appEntityIdentifier = EntityIdentifier(for: entity)
                activity.targetContentIdentifier = GallerySceneActivity.targetContentIdentifier
                activity.userInfo = ["gid": entity.id]
                activity.requiredUserInfoKeys = ["gid"]
            }
            .animation(.default, value: store.showsUserRating)
            .animation(.default, value: store.showsFullTitle)
            .animation(.default, value: store.galleryDetail)
            .onAppear {
                DispatchQueue.main.async {
                    store.send(.onAppear(gid, setting.showsNewDawnGreeting, session: recordingID))
                }
            }
            .navigationDestination(item: navigationRoute) { route in
                navigationDestination(for: route)
            }
            .environment(\.artistShelf, $localShelf)
            .navigationDestination(item: $localShelf) { shelf in
                LocalShelfView(shelf: shelf, setting: $setting, blurRadius: blurRadius)
            }
            .toolbar(content: toolbar)
            .confirmationDialog(
                L10n.Localizable.DetailView.Cache.Confirmation.Delete.title,
                isPresented: $showsDeleteCacheConfirmation,
                titleVisibility: .visible
            ) {
                Button(
                    L10n.Localizable.CacheView.Button.delete,
                    role: .destructive
                ) {
                    store.send(.deleteCache)
                }
            } message: {
                Text(L10n.Localizable.DetailView.Cache.Confirmation.Delete.message)
            }
    }

    private var screenGalleryEntity: GalleryEntity? {
        guard !BrowsingSession.shared.isPrivate, BrowsingSession.canRecord(recordingID),
              !store.gallery.id.isEmpty else { return nil }
        return GalleryEntity(gallery: store.gallery)
    }
}

// MARK: Navigation
private extension DetailView {
    var navigationRoute: Binding<DetailNavigationRoute?> {
        Binding(
            get: {
                switch store.route {
                case .previews:
                    return .previews
                case .comments(let url):
                    return .comments(url)
                case .detailSearch(let keyword):
                    return .detailSearch(keyword)
                case .galleryInfos(let gallery, let galleryDetail):
                    return .galleryInfos(.init(gallery: gallery, galleryDetail: galleryDetail))
                default:
                    return nil
                }
            },
            set: { route in
                guard let route else {
                    store.send(.setNavigation(nil))
                    return
                }
                switch route {
                case .previews:
                    store.send(.setNavigation(.previews))
                case .comments(let url):
                    store.send(.setNavigation(.comments(url)))
                case .detailSearch(let keyword):
                    store.send(.setNavigation(.detailSearch(keyword)))
                case .galleryInfos(let destination):
                    store.send(.setNavigation(.galleryInfos(
                        destination.gallery,
                        destination.galleryDetail
                    )))
                }
            }
        )
    }

    @ViewBuilder func navigationDestination(for route: DetailNavigationRoute) -> some View {
        switch route {
        case .previews:
            PreviewsView(
                store: store.scope(state: \.previewsState, action: \.previews),
                gid: gid, setting: $setting, blurRadius: blurRadius
            )
        case .comments(let galleryURL):
            if let commentStore = store.scope(state: \.commentsState.wrappedValue, action: \.comments) {
                CommentsView(
                    store: commentStore, gid: gid, token: store.gallery.token, apiKey: store.apiKey,
                    galleryURL: galleryURL, comments: store.galleryComments, user: user,
                    setting: $setting, blurRadius: blurRadius,
                    tagTranslator: tagTranslator
                )
            }
        case .detailSearch(let keyword):
            if let detailSearchStore = store.scope(state: \.detailSearchState.wrappedValue, action: \.detailSearch) {
                DetailSearchView(
                    store: detailSearchStore, keyword: keyword, user: user, setting: $setting,
                    blurRadius: blurRadius, tagTranslator: tagTranslator
                )
            }
        case .galleryInfos(let destination):
            GalleryInfosView(
                store: store.scope(state: \.galleryInfosState, action: \.galleryInfos),
                gallery: destination.gallery,
                galleryDetail: destination.galleryDetail
            )
        }
    }
}

// MARK: ToolBar
private extension DetailView {
    func toolbar() -> some ToolbarContent {
        CustomToolbarItem {
            ToolbarFeaturesMenu {
                if DeviceUtil.isPad && !isStandaloneGalleryWindow {
                    Button {
                        GallerySceneActivity.openWindow(
                            gid: gid,
                            title: store.gallery.title
                        )
                    } label: {
                        Label(
                            L10n.Localizable.openInNewWindow,
                            systemImage: "macwindow.badge.plus"
                        )
                    }
                    Divider()
                }
                GalleryReadingActions(gallery: store.gallery)
                Divider()
                Button {
                    if let galleryURL = store.gallery.galleryURL,
                       let archiveURL = store.galleryDetail?.archiveURL
                    {
                        store.send(.setNavigation(.archives(galleryURL, archiveURL)))
                    }
                } label: {
                    Label(L10n.Localizable.DetailView.ToolbarItem.Button.archives, systemSymbol: .docZipper)
                }
                .disabled(store.galleryDetail?.archiveURL == nil || !CookieUtil.didLogin)
                Button {
                    store.send(.setNavigation(.torrents()))
                } label: {
                    let base = L10n.Localizable.DetailView.ToolbarItem.Button.torrents
                    let torrentCount = store.galleryDetail?.torrentCount ?? 0
                    let baseWithCount = [base, "(\(torrentCount))"].joined(separator: " ")
                    Label(torrentCount > 0 ? baseWithCount : base, systemSymbol: .leaf)
                }
                .disabled((store.galleryDetail?.torrentCount ?? 0 > 0) != true)
                Button {
                    if let galleryURL = store.gallery.galleryURL {
                        store.send(.setNavigation(.share(galleryURL)))
                    }
                } label: {
                    Label(L10n.Localizable.DetailView.ToolbarItem.Button.share, systemSymbol: .squareAndArrowUp)
                }
                if store.cacheItem != nil {
                    Divider()
                    Button(L10n.Localizable.DetailView.Cache.Button.remove, systemImage: "trash", role: .destructive) {
                        showsDeleteCacheConfirmation = true
                    }
                }
            }
            .disabled(store.galleryDetail == nil)
        }
    }
}

private extension EnvironmentValues {
    @Entry var artistShelf: Binding<LocalShelf?> = .constant(nil)
}

private struct DetailReadingInfo: View {
    let gallery: Gallery
    let item: GalleryCacheItem?
    @Binding var destination: LocalShelf?
    @State private var group: LocalShelf?

    var body: some View {
        let lastRead = ReadingLibrary.shared.record(gallery.id).metadata.lastRead
        if lastRead != nil || item != nil {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { labels(lastRead) }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 8) { labels(lastRead) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .font(.footnote.weight(.medium))
            .foregroundStyle(.secondary)
            .task(id: item?.isLibraryBook == true ? item?.id : nil) {
                group = nil
                guard let item, item.isLibraryBook else { return }
                for await result in await DownloadGroupStore.shared.updates() {
                    guard !Task.isCancelled, let library = try? result.get() else { return }
                    let id = library.assignments[item.id]
                    let name = library.groups.first { $0.id == id }?.name ?? L10n.Localizable.DownloadGroups.ungrouped
                    group = .group(id, name)
                }
            }
        }
    }

    @ViewBuilder private func labels(_ lastRead: Date?) -> some View {
        if let lastRead {
            Label {
                Text("\(L10n.Localizable.Books.lastRead) · \(lastRead.formatted(.relative(presentation: .named)))")
            } icon: {
                Image(systemName: "clock")
            }
        }
        if let item {
            if item.isLibraryBook {
                if let group {
                    Button { destination = group } label: {
                        Label(group.title, systemImage: "folder").lineLimit(1)
                    }.foregroundStyle(.tint)
                }
            } else {
                Label("\(item.status.value) · \(item.cachedPageCount) / \(item.pageCount)", systemImage: "arrow.down.circle")
                    .monospacedDigit()
            }
        }
    }
}

// MARK: HeaderSection
private struct HeaderSection: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private let gallery: Gallery
    private let galleryDetail: GalleryDetail
    private let user: User
    private let displaysJapaneseTitle: Bool
    private let showFullTitle: Bool
    private let showFullTitleAction: () -> Void
    private let favorAction: (Int) -> Void
    private let unfavorAction: () -> Void
    private let navigateReadingAction: () -> Void
    private let cacheItem: GalleryCacheItem?
    private let download: () -> Void
    private let showInfos: () -> Void
    private let rate: () -> Void
    private let navigateUploaderAction: () -> Void

    init(
        gallery: Gallery, galleryDetail: GalleryDetail,
        user: User, displaysJapaneseTitle: Bool, showFullTitle: Bool,
        showFullTitleAction: @escaping () -> Void,
        favorAction: @escaping (Int) -> Void,
        unfavorAction: @escaping () -> Void,
        navigateReadingAction: @escaping () -> Void,
        cacheItem: GalleryCacheItem?,
        download: @escaping () -> Void,
        showInfos: @escaping () -> Void,
        rate: @escaping () -> Void,
        navigateUploaderAction: @escaping () -> Void
    ) {
        self.gallery = gallery
        self.galleryDetail = galleryDetail
        self.user = user
        self.displaysJapaneseTitle = displaysJapaneseTitle
        self.showFullTitle = showFullTitle
        self.showFullTitleAction = showFullTitleAction
        self.favorAction = favorAction
        self.unfavorAction = unfavorAction
        self.navigateReadingAction = navigateReadingAction
        self.cacheItem = cacheItem
        self.download = download
        self.showInfos = showInfos
        self.rate = rate
        self.navigateUploaderAction = navigateUploaderAction
    }

    private var title: String {
        if displaysJapaneseTitle, let japanese = galleryDetail.jpnTitle, !japanese.isEmpty { return japanese }
        return galleryDetail.title
    }

    private var subtitle: String? {
        guard let japanese = galleryDetail.jpnTitle, !japanese.isEmpty, japanese != galleryDetail.title
        else { return nil }
        return displaysJapaneseTitle ? galleryDetail.title : japanese
    }

    private var progress: ReadingRecord { ReadingLibrary.shared.record(gallery.id) }

    private func cover(height: CGFloat) -> some View {
        KFImage(cacheItem?.coverFileURL ?? gallery.coverURL ?? galleryDetail.coverURL)
            .placeholder { Placeholder(style: .activity(ratio: Defaults.ImageSize.headerAspect)) }
            .defaultModifier()
            .scaledToFit()
            .frame(width: height * Defaults.ImageSize.headerAspect, height: height)
            .clipShape(.rect(cornerRadius: GalleryStyle.coverRadius))
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: showFullTitleAction) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title)
                        .font(.title3.bold())
                        .lineLimit(showFullTitle ? nil : 3)
                    if let subtitle {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(showFullTitle ? nil : 2)
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(.plain)
            if !galleryDetail.uploader.isEmpty {
                Button(galleryDetail.uploader, action: navigateUploaderAction)
                    .font(.callout)
                    .lineLimit(1)
            }
            HStack(spacing: 8) {
                CategoryLabel(gallery: gallery)
                Text(galleryDetail.language.value).lineLimit(1)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            metadata
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var metadata: some View {
        let detail = galleryDetail
        let pages = L10n.Localizable.Common.Value.pages(String(detail.pageCount))
        let size = detail.sizeCount.formatted(.number.precision(.fractionLength(0...1))) + " " + detail.sizeType
        return VStack(alignment: .leading, spacing: 0) {
            Button(action: showInfos) {
                HStack(spacing: 6) {
                    Text([pages, size].joined(separator: " · "))
                    Image(systemName: "info.circle")
                }
                .padding(.vertical, 4)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            Button(action: rate) {
                HStack(spacing: 10) {
                    Label(detail.rating.formatted(.number.precision(.fractionLength(2))), systemImage: "star.fill")
                        .foregroundStyle(.primary, .orange)
                    Label(detail.favoritedCount.formatted(.number.notation(.compactName)), systemImage: "heart")
                }
                .padding(.vertical, 4)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(!CookieUtil.didLogin)
            .accessibilityLabel(L10n.Localizable.DetailView.ActionSection.Button.giveARating)
            .accessibilityValue(L10n.Localizable.DetailView.DescriptionSection.Title.ratings(String(detail.ratingCount)))
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(.secondary)
    }

    private var readTitle: String {
        switch progress.status(total: gallery.pageCount) {
        case .unread: L10n.Localizable.Books.start
        case .reading: L10n.Localizable.Books.atPage(progress.page)
        case .finished: L10n.Localizable.Books.restart
        }
    }

    private var readButton: some View {
        Button(action: navigateReadingAction) {
            Text(readTitle)
                .font(.headline)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
    }

    private var secondaryActions: some View {
        HStack(spacing: 10) {
            Group {
                if galleryDetail.isFavorited {
                    Button(action: unfavorAction) { Image(systemSymbol: .heartFill) }
                        .accessibilityLabel(L10n.Localizable.DetailView.ContextMenu.Button.unfavorite)
                } else {
                    Menu {
                        ForEach(0..<10) { index in
                            Button(user.getFavoriteCategory(index: index)) { favorAction(index) }
                        }
                    } label: {
                        Image(systemSymbol: .heart)
                    }
                    .accessibilityLabel(L10n.Localizable.FavoritesView.Title.favorites)
                }
            }
            .disabled(!CookieUtil.didLogin)
            DetailDownloadButton(item: cacheItem, action: download)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .foregroundStyle(.tint)
    }

    private var actionRow: some View {
        VStack(spacing: 12) {
            if dynamicTypeSize.isAccessibilitySize {
                readButton
                secondaryActions
            } else {
                HStack(spacing: 10) {
                    readButton
                    secondaryActions.fixedSize()
                }
            }
            if progress.status(total: gallery.pageCount) == .reading {
                ProgressView(value: progress.fraction(total: gallery.pageCount))
                    .progressViewStyle(.linear)
            }
        }
    }

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 16) {
                cover(height: 150)
                titleBlock
                actionRow
            }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 20) {
                    cover(height: 228)
                    VStack(alignment: .leading, spacing: 16) {
                        titleBlock
                        actionRow.frame(maxWidth: 440)
                    }
                    .frame(minWidth: 340, maxWidth: .infinity, alignment: .leading)
                }
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .top, spacing: 14) {
                        cover(height: 166)
                        titleBlock
                    }
                    actionRow
                }
            }
        }
    }
}

struct DetailDownloadButton: View {
    let item: GalleryCacheItem?
    let action: () -> Void
    private let diameter: CGFloat = 50

    var body: some View {
        if item?.isComplete == true {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .frame(width: diameter, height: diameter)
                .glassEffect(.regular, in: .circle)
                .accessibilityLabel(L10n.Localizable.DetailView.Cache.Status.cached)
        } else {
            Button(action: action) {
                icon
                    .frame(width: diameter, height: diameter)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
        }
    }

    @ViewBuilder private var icon: some View {
        if let item, item.status.isActive {
            let progress = item.progress
            Image(systemName: "pause.fill")
                .font(.system(size: 12, weight: .medium))
                .frame(width: 24, height: 24)
                .overlay {
                    Circle().stroke(.tertiary, lineWidth: 2)
                    Circle().trim(from: 0, to: progress)
                        .stroke(Color.accentColor, lineWidth: 2)
                        .rotationEffect(.degrees(-90))
                }
                .accessibilityLabel(L10n.Localizable.CacheView.Button.pause)
                .accessibilityValue(progress.formatted(.percent))
        } else if let item {
            Image(systemName: item.status == .failed ? "arrow.clockwise" : "play.fill")
                .accessibilityLabel(item.status == .failed
                    ? L10n.Localizable.CacheView.Button.retry : L10n.Localizable.CacheView.Button.resume)
        } else {
            Image(systemName: "arrow.down")
                .accessibilityLabel(L10n.Localizable.DetailView.Cache.Button.cache)
        }
    }
}

// MARK: TagsSection
private struct TagsSection: View {
    @State private var expanded = false
    private let tags: [GalleryTag]
    private let showsImages: Bool
    private let voteTagAction: (String, Int) -> Void
    private let navigateSearchAction: (String) -> Void
    private let navigateTagDetailAction: (TagDetail) -> Void
    private let translateAction: (String) -> (String, TagTranslation?)

    init(
        tags: [GalleryTag], showsImages: Bool,
        voteTagAction: @escaping (String, Int) -> Void,
        navigateSearchAction: @escaping (String) -> Void,
        navigateTagDetailAction: @escaping (TagDetail) -> Void,
        translateAction: @escaping (String) -> (String, TagTranslation?)
    ) {
        self.tags = tags
        self.showsImages = showsImages
        self.voteTagAction = voteTagAction
        self.navigateSearchAction = navigateSearchAction
        self.navigateTagDetailAction = navigateTagDetailAction
        self.translateAction = translateAction
    }

    private var visibleTags: [GalleryTag] {
        guard !expanded else { return tags }
        return tags.prefix(3).map {
            GalleryTag(rawNamespace: $0.rawNamespace, contents: Array($0.contents.prefix(4)))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.Localizable.Books.tags).font(.title3.bold())
                Spacer()
                if tags.count > 3 || tags.contains(where: { $0.contents.count > 4 }) {
                    Button {
                        withAnimation(.snappy) { expanded.toggle() }
                    } label: {
                        HStack(spacing: 4) {
                            Text(expanded ? L10n.Localizable.Books.collapse : L10n.Localizable.SubSection.Button.showAll)
                            Image(systemName: expanded ? "chevron.up" : "chevron.down").imageScale(.small)
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            ForEach(visibleTags) { tag in
                TagRow(
                    tag: tag, showsImages: showsImages,
                    voteTagAction: voteTagAction,
                    navigateSearchAction: navigateSearchAction,
                    navigateTagDetailAction: navigateTagDetailAction,
                    translateAction: translateAction
                )
            }
        }
        .padding(.horizontal)
    }
}

private extension TagsSection {
    struct TagRow: View {
        @Environment(\.artistShelf) private var artistShelf
        private let tag: GalleryTag
        private let showsImages: Bool
        private let voteTagAction: (String, Int) -> Void
        private let navigateSearchAction: (String) -> Void
        private let navigateTagDetailAction: (TagDetail) -> Void
        private let translateAction: (String) -> (String, TagTranslation?)

        init(
            tag: GalleryTag, showsImages: Bool,
            voteTagAction: @escaping (String, Int) -> Void,
            navigateSearchAction: @escaping (String) -> Void,
            navigateTagDetailAction: @escaping (TagDetail) -> Void,
            translateAction: @escaping (String) -> (String, TagTranslation?)
        ) {
            self.tag = tag
            self.showsImages = showsImages
            self.voteTagAction = voteTagAction
            self.navigateSearchAction = navigateSearchAction
            self.navigateTagDetailAction = navigateTagDetailAction
            self.translateAction = translateAction
        }

        private var backgroundColor: Color {
            Color(.tertiarySystemFill)
        }
        private var padding: EdgeInsets {
            .init(top: 5, leading: 14, bottom: 5, trailing: 14)
        }

        var body: some View {
            HStack(alignment: .top) {
                Text(tag.namespace?.value ?? tag.rawNamespace).font(.subheadline.bold())
                    .foregroundStyle(.primary)
                    .padding(padding)
                    .background(
                        Color(.secondarySystemFill),
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                    )
                TagCloudView(data: tag.contents) { content in
                    let (_, translation) = translateAction(content.rawNamespace + content.text)
                    Button {
                        navigateSearchAction(content.searchKeyword(tag: tag))
                    } label: {
                        TagCloudCell(
                            text: translation?.displayValue ?? content.text,
                            imageURL: showsImages ? translation?.valueImageURL : nil,
                            showsImages: showsImages,
                            font: .subheadline, padding: padding, textColor: .primary,
                            backgroundColor: backgroundColor
                        )
                    }
                    .contextMenu {
                        if tag.namespace == .artist {
                            Button(L10n.Localizable.Session.artistLibrary, systemImage: "books.vertical") {
                                artistShelf.wrappedValue = .artist(content.text)
                            }
                        }
                        if let translation = translation,
                            let description = translation.descriptionPlainText,
                            !description.isEmpty
                        {
                            Button {
                                navigateTagDetailAction(.init(
                                    title: translation.displayValue, description: description,
                                    imageURLs: translation.descriptionImageURLs,
                                    links: translation.links
                                ))
                            } label: {
                                Image(systemSymbol: .docRichtext)
                                Text(L10n.Localizable.DetailView.ContextMenu.Button.detail)
                            }
                        }
                        if CookieUtil.didLogin {
                            if content.isVotedUp || content.isVotedDown {
                                Button {
                                    voteTagAction(content.voteKeyword(tag: tag), content.isVotedUp ? -1 : 1)
                                } label: {
                                    Image(systemSymbol: content.isVotedUp ? .handThumbsup : .handThumbsdown)
                                        .symbolVariant(.fill)
                                    Text(L10n.Localizable.DetailView.ContextMenu.Button.withdrawVote)
                                }
                            } else {
                                Button {
                                    voteTagAction(content.voteKeyword(tag: tag), 1)
                                } label: {
                                    Image(systemSymbol: .handThumbsup)
                                    Text(L10n.Localizable.DetailView.ContextMenu.Button.voteUp)
                                }
                                Button {
                                    voteTagAction(content.voteKeyword(tag: tag), -1)
                                } label: {
                                    Image(systemSymbol: .handThumbsdown)
                                    Text(L10n.Localizable.DetailView.ContextMenu.Button.voteDown)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: PreviewSection
private struct PreviewsSection: View {
    @Environment(\.displayScale) private var displayScale

    private let pageCount: Int
    private let previewURLs: [Int: URL]
    private let navigatePreviewsAction: () -> Void
    private let navigateReadingAction: (Int) -> Void

    init(
        pageCount: Int, previewURLs: [Int: URL],
        navigatePreviewsAction: @escaping () -> Void,
        navigateReadingAction: @escaping (Int) -> Void
    ) {
        self.pageCount = pageCount
        self.previewURLs = previewURLs
        self.navigatePreviewsAction = navigatePreviewsAction
        self.navigateReadingAction = navigateReadingAction
    }

    private var width: CGFloat {
        Defaults.ImageSize.previewAvgW
    }
    private var height: CGFloat {
        width / Defaults.ImageSize.previewAspect
    }

    var body: some View {
        SubSection(
            title: L10n.Localizable.DetailView.Section.Title.previews,
            showAll: pageCount > 20, showAllAction: navigatePreviewsAction
        ) {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    ForEach(previewURLs.tuples.sorted(by: { $0.0 < $1.0 }), id: \.0) { index, previewURL in
                        let resource = PreviewResolver.resolve(originalURL: previewURL)
                        Button {
                            navigateReadingAction(index)
                        } label: {
                            KFImage.url(resource.sourceURL)
                                .placeholder { Placeholder(style: .activity(ratio: resource.aspectRatio)) }
                                .setProcessor(resource.processor(targetPixelSize: .init(
                                    width: width * displayScale,
                                    height: height * displayScale
                                )))
                                .cacheOriginalImage()
                                .backgroundDecode()
                                .loadDiskFileSynchronously(false)
                                .cancelOnDisappear(true)
                                .resizable()
                                .scaledToFit()
                                .frame(width: width, height: height)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .id(previewURL.absoluteString)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .contentMargins(.horizontal, 16, for: .scrollContent)
        }
    }
}

// MARK: CommentsSection
private struct CommentsSection: View {
    private let comments: [GalleryComment]
    private let navigateCommentAction: () -> Void
    private let navigatePostCommentAction: () -> Void

    init(
        comments: [GalleryComment],
        navigateCommentAction: @escaping () -> Void,
        navigatePostCommentAction: @escaping () -> Void
    ) {
        self.comments = comments
        self.navigateCommentAction = navigateCommentAction
        self.navigatePostCommentAction = navigatePostCommentAction
    }

    var body: some View {
        SubSection(
            title: L10n.Localizable.DetailView.Section.Title.comments,
            showAll: !comments.isEmpty, showAllAction: navigateCommentAction
        ) {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    ForEach(comments.prefix(min(comments.count, 6))) { comment in
                        CommentCell(comment: comment)
                    }
                }
            }
            .contentMargins(.horizontal, 16, for: .scrollContent)

            CommentButton(action: navigatePostCommentAction)
                .padding(.horizontal)
                .disabled(!CookieUtil.didLogin)
        }
    }
}

private struct CommentCell: View {
    private let comment: GalleryComment

    init(comment: GalleryComment) {
        self.comment = comment
    }

    private var content: String {
        comment.contents
            .filter({ [.plainText, .linkedText].contains($0.type) })
            .compactMap(\.text).joined()
    }

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text(comment.author).font(.subheadline.bold())
                Spacer()
                Group {
                    ZStack {
                        Image(systemSymbol: .handThumbsupFill)
                            .opacity(comment.votedUp ? 1 : 0)
                        Image(systemSymbol: .handThumbsdownFill)
                            .opacity(comment.votedDown ? 1 : 0)
                    }
                    Text(comment.score ?? "")
                    Text(comment.formattedDateString).lineLimit(1)
                }
                .font(.footnote).foregroundStyle(.secondary)
            }
            .minimumScaleFactor(0.75).lineLimit(1)
            Text(content)
                .lineLimit(3)
                .padding(.top, 1)
            Spacer()
        }
        .padding(14)
        .frame(width: 300, alignment: .topLeading)
        .frame(minHeight: 120, alignment: .topLeading)
        .background(
            Color(.secondarySystemFill),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
    }
}

private struct CommentButton: View {
    private let action: () -> Void

    init(action: @escaping () -> Void) {
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Label(L10n.Localizable.DetailView.Button.postComment, systemSymbol: .squareAndPencil)
                .font(.headline)
                .fontWeight(.semibold)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
    }
}

struct DetailView_Previews: PreviewProvider {
    static var previews: some View {
        NavigationStack {
            DetailView(
                store: .init(initialState: .init(), reducer: DetailReducer.init),
                gid: .init(),
                user: .init(),
                setting: .constant(.init()),
                blurRadius: 0,
                tagTranslator: .init()
            )
        }
    }
}
