//
//  CacheView.swift
//  EhPanda
//

import SwiftUI
import Kingfisher
import UniformTypeIdentifiers

struct BookDrag: Codable, Transferable {
    let id: String

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: UTType(exportedAs: "dev.ehpanda.library-book"))
            .visibility(.ownProcess)
    }
}

import ComposableArchitecture

struct CacheView: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Bindable private var store: StoreOf<CacheReducer>
    @State private var isSearchPresented = false
    private let user: User
    @Binding private var setting: Setting
    private let blurRadius: Double
    private let tagTranslator: TagTranslator
    private let embedsInNavigationStack: Bool
    @State private var showsDeleteAllConfirmation = false
    @State private var groupSheet: GroupSheet?
    @State private var filter = LibraryFilter()
    @State private var showTasks = false
    @State private var showBookmarks = false
    @State private var queue = [ReaderEntry]()
    @AppStorage("library.groupsView") private var showGroups = false
    @State private var index = LibraryIndex()
    @State private var indexed = [String: LibraryIndex.Version]()
    @State private var invalidatedTags = Set<String>()
    @State private var tagRevision = 0

    private struct IndexRequest: Equatable {
        let versions: [String: LibraryIndex.Version]
        let revision: Int
    }
    @State private var groupSearch = ""
    @State private var checking = false
    @State private var selectedBook: Gallery?
    @AppStorage("library.sort") private var sort = LibrarySort.added
    @AppStorage("library.directReading") private var directReading = false
    private typealias Strings = L10n.Localizable.Books

    private enum GroupSheet: Hashable, Identifiable {
        case manage
        case move(Set<String>)
        case organize
        case pages(String)

        var id: Self { self }
    }

    init(
        store: StoreOf<CacheReducer>,
        user: User,
        setting: Binding<Setting>,
        blurRadius: Double,
        tagTranslator: TagTranslator,
        embedsInNavigationStack: Bool = true
    ) {
        self.store = store
        self.user = user
        _setting = setting
        self.blurRadius = blurRadius
        self.tagTranslator = tagTranslator
        self.embedsInNavigationStack = embedsInNavigationStack
    }

    private var options: CacheDownloadOptions {
        .init(setting: setting)
    }

    private var tasks: [GalleryCacheItem] {
        store.items.filter { !$0.isLibraryBook }
    }

    private var groupTitle: String {
        if let smart = filter.smart { return smart.name }
        if filter.addedSince != nil { return L10n.Localizable.Beta.recent }
        if let facet = filter.facet { return facet.value }
        return selectedGroupTitle
    }

    private var selectedGroupTitle: String {
        switch store.groupFilter {
        case .all: return L10n.Localizable.CacheView.Title.cache
        case .ungrouped: return L10n.Localizable.DownloadGroups.ungrouped
        case .group(let id):
            return store.groups.groups.first(where: { $0.id == id })?.name
                ?? L10n.Localizable.CacheView.Title.cache
        }
    }

    private var orderedItems: [GalleryCacheItem] {
        filter.select(
            store.groupItems, sortedBy: sort,
            records: filter.status != nil || filter.smart != nil || sort == .lastRead ? ReadingLibrary.shared.records : [:],
            displaysJapaneseTitle: setting.displaysJapaneseTitle, tags: index.tags,
            assignments: store.groups.assignments, searchText: store.searchText
        )
    }

    private func displayGalleries(_ items: [GalleryCacheItem]) -> [Gallery] {
        items.map { item in
            var gallery = item.gallery
            gallery.title = displayTitle(for: item)
            gallery.pageCount = item.pageCount
            return gallery
        }
    }

    private func listPresentations(_ items: [GalleryCacheItem]) -> [String: GalleryListPresentation] {
        let revision = cacheActionRevision
        let assignments = store.groups.assignments
        return Dictionary(uniqueKeysWithValues: items.lazy.map { item in
            (
                item.id,
                GalleryListPresentation(
                    coverURL: item.detail.coverURL ?? item.gallery.coverURL,
                    status: nil,
                    actionRevision: AnyHashable([revision, AnyHashable(assignments[item.id])]),
                    localCover: item.coverFile
                )
            )
        })
    }

    var body: some View {
        navigationContent
            .adaptiveGalleryDetail(
                selection: $store.route.sending(\.setNavigation).detail,
                blurRadius: blurRadius
            ) { gid in
                GalleryDetailContainer(
                    gid: gid,
                    user: user,
                    setting: $setting,
                    blurRadius: blurRadius,
                    tagTranslator: tagTranslator
                )
            }
            .environment(\.readerQueue, queue)
            .embeddedInNavigationStack(embedsInNavigationStack)
            // A new shelf starts at its own scroll edge. Keep the parent stack
            // intact when the library is pushed from All.
            .id(embedsInNavigationStack && showGroups)
            .onAppear {
                store.send(.onAppear(
                    options,
                    resumesAutomatically: setting.cacheResumesAutomatically
                ))
            }
            .fullScreenCover(item: $selectedBook) { gallery in
                ShelfReader(gallery: gallery, setting: $setting, blurRadius: blurRadius)
                    .environment(\.readerQueue, queue)
            }
            .sheet(item: $groupSheet) { sheet in
                Group {
                    switch sheet {
                    case .pages(let gid):
                        retryPages(gid)
                    case .manage:
                        DownloadGroupManagerView(store: store)
                    case .move(let ids):
                        DownloadGroupMoveView(store: store, initialSelection: ids)
                    case .organize:
                        DownloadGroupMoveView(store: store, initialSelection: nil, visibleIDs: orderedItems.map(\.id))
                    }
                }
                .autoBlur(radius: blurRadius)
                .tint(setting.accentColor)
            }
    }

    @ViewBuilder private func shelf(_ items: [GalleryCacheItem]) -> some View {
        if showGroups {
            GroupShelf(items: store.items.filter(\.isLibraryBook), groups: store.groups, tags: index.tags,
                       index: index, query: groupSearch) { group, selection in
                filter = selection
                store.groupFilter = group
                store.searchText = ""
                groupSearch = ""
                isSearchPresented = false
                showGroups = false
            }
        } else if store.items.isEmpty {
            ContentUnavailableView(
                L10n.Localizable.CacheView.Empty.Title.cache, systemImage: "square.and.arrow.down",
                description: Text(L10n.Localizable.CacheView.Empty.Description.cache)
            )
        } else if items.isEmpty {
            ContentUnavailableView(Strings.empty, systemImage: "books.vertical")
        } else {
            cacheList(items)
        }
    }

    private var navigationContent: some View {
        let items = showGroups ? [] : orderedItems
        let request = indexRequest
        // In a compact iPad window the system uses the top safe area to settle
        // the large title. Keep the pinned filters out of that calculation.
        let compactShelf = DeviceUtil.isPad && sizeClass == .compact && embedsInNavigationStack && !items.isEmpty
        return shelf(items)
        .galleryListHeader(reservesContentSpace: compactShelf) { libraryHeader }
        .background(Color(uiColor: .systemBackground))
        .onReceive(NotificationCenter.default.publisher(for: DatabaseClient.galleryTagsChanged)) { note in
            guard let id = note.object as? String, store.completedIDs.contains(id) else { return }
            invalidatedTags.insert(id)
            tagRevision &+= 1
        }
        .task(id: request) {
            if let request { await refreshIndex(request) }
        }
        .navigationDestination(isPresented: $showBookmarks) {
            BookmarkShelf(items: store.items, setting: $setting, blurRadius: blurRadius)
        }
        .navigationDestination(isPresented: $checking) {
            LibraryCheck(items: store.items, options: options)
        }
        .navigationDestination(isPresented: $showTasks) {
            DownloadManager(items: tasks, cellular: $setting.cacheAllowsCellularAccess,
                            title: displayTitle, actions: listActions) { item in
                openBook(item.id, in: tasks, directly: true)
            }
            .appNavigationTitle(Strings.tasks)
            .toolbar { taskActions }
        }
        .gallerySearch(
            text: showGroups ? $groupSearch : $store.searchText,
            isPresented: $isSearchPresented,
            tagTranslator: tagTranslator,
            setting: setting,
            prompt: Text(showGroups ? L10n.Localizable.Beta.local : L10n.Localizable.Beta.library)
        )
        .appNavigationTitle(
            showGroups ? L10n.Localizable.CacheView.Title.cache : groupTitle,
            isRoot: embedsInNavigationStack
        )
        .toolbar {
            if !showGroups { toolbarContent(hasResults: !items.isEmpty) }
            else {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.Localizable.DownloadGroups.manage, systemImage: "folder.badge.gearshape") {
                        groupSheet = .manage
                    }
                }
            }
        }
        .downloadGroupErrorAlert(Binding(
            get: { groupSheet == nil ? store.groupError : nil },
            set: { store.groupError = $0 }
        ))
        .confirmationDialog(
            L10n.Localizable.CacheView.Confirmation.DeleteAll.title,
            isPresented: $showsDeleteAllConfirmation,
            titleVisibility: .visible
        ) {
            Button(
                L10n.Localizable.CacheView.Button.deleteAll,
                role: .destructive
            ) {
                store.send(.deleteAll)
            }
        } message: {
            Text(L10n.Localizable.CacheView.Confirmation.DeleteAll.message)
        }
    }

    private var indexRequest: IndexRequest? {
        guard showGroups || filter.needsTagIndex(searchText: store.searchText) else { return nil }
        // Gallery equality is identity-only. Observe even an otherwise equal library replacement.
        let _ = store.shelfRevision
        return IndexRequest(versions: LibraryIndex.versions(for: store.items), revision: tagRevision)
    }

    private func refreshIndex(_ request: IndexRequest) async {
        let versions = request.versions
        guard !Task.isCancelled, request.revision == tagRevision,
              !invalidatedTags.isEmpty || versions != indexed else { return }
        let invalidated = invalidatedTags
        let previousVersions = indexed
        let changed = Set(versions.keys.filter { invalidated.contains($0) || previousVersions[$0] != versions[$0] })
        let books = store.items
        var fetched = [String: [GalleryTag]]()
        let ids = Array(changed)
        for start in stride(from: 0, to: ids.count, by: 64) {
            await Task.yield()
            guard !Task.isCancelled, request.revision == tagRevision else { return }
            let batch = Set(ids[start..<min(ids.count, start + 64)])
            fetched.merge(DatabaseClient.live.libraryTags(for: batch)) { _, new in new }
        }
        guard !Task.isCancelled, request.revision == tagRevision else { return }
        let previous = index
        let updated = await Task.detached(priority: .utility) {
            var result = previous
            result.update(books, changed: changed, fetched: fetched)
            return result
        }.value
        // A tag notification may arrive before SwiftUI cancels the previous task.
        guard !Task.isCancelled, request.revision == tagRevision, indexRequest == request else { return }
        index = updated
        indexed = versions
        invalidatedTags.removeAll()
    }

    private func openBook(_ gid: String, in items: [GalleryCacheItem], directly: Bool) {
        guard let item = store.items.first(where: { $0.id == gid }) else { return }
        queue = items.map { ReaderEntry(id: $0.id) }
        DatabaseClient.live.prepareDownload(item)
        if directly {
            selectedBook = item.gallery
        } else {
            store.send(.setNavigation(.detail(gid)))
        }
    }

    private func cacheList(_ items: [GalleryCacheItem]) -> some View {
        return GenericList(
            galleries: displayGalleries(items),
            setting: setting,
            translationRevision: tagTranslator.renderRevision,
            datasetIdentity: AnyHashable([AnyHashable(store.groupFilter), AnyHashable(filter), AnyHashable(sort)]),
            presentations: listPresentations(items),
            actionsProvider: listActions,
            pageNumber: nil,
            loadingState: .idle,
            footerLoadingState: .idle,
            navigateAction: { openBook($0, in: items, directly: directReading) },
            translateAction: {
                tagTranslator.lookup(
                    word: $0,
                    returnOriginal: !setting.translatesTags
                )
            }
        )
        .environment(
            \.galleryContextMenuConfiguration,
            .downloadsOnly(
                user: user,
                setting: setting,
                blurRadius: blurRadius,
                tagTranslator: tagTranslator
            )
        )
    }

    private func retryPages(_ gid: String) -> some View {
        NavigationStack {
            Group {
                if let item = store.items.first(where: { $0.id == gid }), !item.isLibraryBook {
                    let missing = item.missingPages()
                    let failed = item.pageFailures ?? [:]
                    let pages = missing.filter { failed[$0] != nil } + missing.filter { failed[$0] == nil }
                    List {
                        Section {
                            Text(displayTitle(for: item)).font(.headline)
                            if let reason = item.errorDescription {
                                Text(reason).foregroundStyle(.red).textSelection(.enabled)
                            }
                            if item.status.isActive {
                                ProgressView(item.status.value)
                            }
                        }
                        Section {
                            ForEach(pages, id: \.self) { page in
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text("#\(page)").monospacedDigit()
                                        if let reason = failed[page] {
                                            Text(reason).font(.caption).foregroundStyle(.red)
                                        }
                                    }
                                    Spacer()
                                    Button(L10n.Localizable.Beta.retryPage, systemImage: "arrow.clockwise") {
                                        store.send(.retryPage(gid, page, options))
                                    }
                                    .disabled(item.status.isActive)
                                }
                            }
                        }
                    }
                } else {
                    ContentUnavailableView(Strings.empty, systemImage: "checkmark.circle")
                }
            }
            .navigationTitle(L10n.Localizable.Beta.failedPages)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(role: .close) { groupSheet = nil } }
            }
        }
    }

    private func displayTitle(for item: GalleryCacheItem) -> String {
        item.displayTitle(preferJapanese: setting.displaysJapaneseTitle)
    }

    private var cacheActionRevision: AnyHashable {
        AnyHashable([
            setting.cacheImageQuality.rawValue,
            setting.cacheConcurrentDownloads,
            setting.cacheAllowsCellularAccess ? 1 : 0,
            setting.bypassesSNIFiltering ? 1 : 0,
            directReading ? 1 : 0,
            store.hasLoadedGroups ? 1 : 0,
            store.isSavingGroups ? 1 : 0
        ])
    }

    private func listActions(for gid: String) -> [GalleryListAction] {
        let isBook = store.completedIDs.contains(gid)
        let status: GalleryCacheStatus
        if isBook {
            status = .completed
        } else if let item = store.items.first(where: { $0.id == gid }) {
            status = item.status
        } else {
            return []
        }

        var actions = [GalleryListAction]()
        if isBook, directReading {
            actions.append(GalleryListAction(
                title: L10n.Localizable.DetailView.ContextMenu.Button.detail,
                systemImage: "info.circle", role: .normal, edge: .leading, tint: .accent,
                action: { openBook(gid, in: orderedItems, directly: false) }
            ))
        }
        if status.isActive {
            actions.append(
                GalleryListAction(
                    title: L10n.Localizable.CacheView.Button.pause,
                    systemImage: "pause.fill",
                    role: .normal,
                    edge: .leading,
                    tint: .orange,
                    action: { store.send(.pause(gid)) }
                )
            )
        } else if !isBook {
            actions.append(GalleryListAction(
                title: L10n.Localizable.Beta.failedPages, systemImage: "doc.badge.arrow.up",
                role: .normal, edge: .trailing, tint: .accent,
                action: { groupSheet = .pages(gid) }
            ))
            actions.append(
                GalleryListAction(
                    title: status == .failed
                        ? L10n.Localizable.CacheView.Button.retry
                        : L10n.Localizable.CacheView.Button.resume,
                    systemImage: status == .failed
                        ? "arrow.clockwise"
                        : "play.fill",
                    role: .normal,
                    edge: .leading,
                    tint: .green,
                    action: { store.send(.resume(gid, options)) }
                )
            )
        }

        if store.hasLoadedGroups && !store.isSavingGroups {
            if isBook, let id = store.groups.assignments[gid] {
                actions.append(GalleryListAction(
                    title: Strings.cover, systemImage: "photo", role: .normal, edge: .leading, tint: .green,
                    action: { store.send(.mutateGroups(.cover(id, gid))) }
                ))
            }
            actions.append(
                GalleryListAction(
                    title: L10n.Localizable.DownloadGroups.move,
                    systemImage: "folder",
                    role: .normal,
                    edge: .leading,
                    tint: .accent,
                    action: { groupSheet = .move([gid]) }
                )
            )
        }

        actions.append(
            GalleryListAction(
                title: L10n.Localizable.CacheView.Button.delete,
                systemImage: "trash",
                role: .destructive,
                edge: .trailing,
                tint: .red,
                action: { store.send(.delete(gid)) }
            )
        )
        return actions
    }

    private var libraryHeader: some View {
        VStack(spacing: 0) {
            if !isSearchPresented {
                HStack(spacing: 6) {
                    Picker(Strings.all, selection: $showGroups) {
                        Text(L10n.Localizable.Beta.comics).tag(false)
                        Text(L10n.Localizable.Beta.groups).tag(true)
                    }.pickerStyle(.segmented).frame(maxWidth: 360)
                    Spacer(minLength: 0)
                    let count = store.items.count - store.completedIDs.count
                    Button { showTasks = true } label: {
                        Label(Strings.tasks, systemImage: "arrow.down.circle")
                            .labelStyle(.iconOnly)
                        if count > 0 { Text(count.formatted()).font(.caption) }
                    }
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(.rect)
                    .fixedSize()
                    Button(Strings.bookmarks, systemImage: "bookmark") { showBookmarks = true }
                        .labelStyle(.iconOnly)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }.padding(.horizontal)
            }
            if !showGroups, !store.items.isEmpty { libraryControls }
        }
        .frame(maxWidth: .infinity)
    }

    private var libraryControls: some View {
        return VStack(spacing: 10) {
            Picker(L10n.Localizable.CacheView.Title.cache, selection: $filter.status) {
                Text(Strings.all).tag(nil as ReadingStatus?)
                ForEach([ReadingStatus.reading, .unread, .finished], id: \.self) { status in
                    Text(status.title).tag(Optional(status))
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            let showGroup = store.groupFilter != .all && (isSearchPresented || store.groups.groups.isEmpty)
            if showGroup || filter.addedSince != nil || filter.facet != nil || filter.smart != nil
                || filter.language != nil || filter.category != nil {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if showGroup {
                            FilterChip(title: selectedGroupTitle) { store.groupFilter = .all }
                        }
                        if let smart = filter.smart {
                            FilterChip(title: smart.name) { filter.smart = nil }
                        }
                        if let facet = filter.facet {
                            FilterChip(title: facet.value) { filter.facet = nil }
                        }
                        if filter.addedSince != nil {
                            FilterChip(title: L10n.Localizable.Beta.recent) { filter.addedSince = nil }
                        }
                        if let language = filter.language {
                            FilterChip(title: language.value) { filter.language = nil }
                        }
                        if let category = filter.category {
                            FilterChip(title: category.value) { filter.category = nil }
                        }
                    }
                    .padding(.horizontal)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            if !isSearchPresented && !store.groups.groups.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 18) {
                        let strip = LibraryGroupStrip(items: store.items, library: store.groups)
                        groupButton(.all, name: L10n.Localizable.DownloadGroups.all, preview: strip.all)
                        ForEach(store.groups.groups) { group in
                            groupButton(.group(group.id), name: group.name, preview: strip.groups[group.id] ?? .init())
                        }
                        groupButton(.ungrouped, name: L10n.Localizable.DownloadGroups.ungrouped,
                                    preview: strip.ungrouped)
                    }
                }
                .contentMargins(.horizontal, GalleryStyle.gutter, for: .scrollContent)
                .frame(minHeight: 46)
                .accessibilityLabel(L10n.Localizable.DownloadGroups.filter)
            }
        }
        .padding(.vertical, 10)
    }

    private func groupButton(
        _ selection: DownloadGroupFilter, name: String, preview: DownloadGroupPreview
    ) -> some View {
        let selected = store.groupFilter == selection
        return Button {
            filter.facet = nil
            filter.smart = nil
            filter.addedSince = nil
            store.groupFilter = selection
        } label: {
            HStack(spacing: 8) {
                if preview.count == 0 {
                    Image(systemName: "folder")
                } else {
                    ZStack {
                        ForEach(Array(preview.covers.enumerated().reversed()),
                                id: \.element.id) { index, item in
                            KFImage(item.coverFileURL ?? item.gallery.coverURL)
                                .placeholder { Color(.tertiarySystemFill) }
                                .downsampling(size: CGSize(width: 90, height: 120))
                                .resizable().scaledToFill()
                                .frame(width: 28, height: 38)
                                .clipShape(.rect(cornerRadius: 4))
                                .offset(x: CGFloat(index * 5), y: CGFloat(index * -3))
                        }
                    }
                    .frame(width: 36, height: 44)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(.subheadline.weight(selected ? .bold : .medium))
                        .foregroundStyle(selected ? Color.accentColor : .primary)
                    Text(preview.count.formatted()).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .frame(maxWidth: 150, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .dropDestination(for: BookDrag.self) { books, _ in
            guard selection != .all, store.hasLoadedGroups, !store.isSavingGroups else { return false }
            let ids = Set(books.map(\.id)).intersection(store.completedIDs)
            guard !ids.isEmpty else { return false }
            let target: UUID? = if case .group(let id) = selection { id } else { nil }
            store.send(.mutateGroups(.assign(ids, target)))
            return true
        }
    }

    @ToolbarContentBuilder
    private var taskActions: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button(L10n.Localizable.CacheView.Button.resumeAll, systemImage: "play.fill") {
                store.send(.resumeAll(options))
            }
            .disabled(!tasks.contains { !$0.status.isActive })
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button(L10n.Localizable.CacheView.Button.pauseAll, systemImage: "pause.fill") {
                store.send(.pauseAll)
            }
            .disabled(!tasks.contains { $0.status.isActive })
        }
    }

    @ToolbarContentBuilder
    private func toolbarContent(hasResults: Bool) -> some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button(L10n.Localizable.Beta.check, systemImage: "checkmark.shield") { checking = true }
                Button(L10n.Localizable.DownloadGroups.organize, systemImage: "folder.badge.plus") {
                    groupSheet = .organize
                }
                .disabled(!store.hasLoadedGroups || !hasResults)

                Divider()
                GalleryDisplayPicker(mode: $setting.listDisplayMode)
                    .pickerStyle(.menu)
                Picker(selection: $sort) {
                    ForEach(LibrarySort.allCases, id: \.self) { option in
                        Label(option.title, systemImage: option.symbol).tag(option)
                    }
                } label: {
                    Label(Strings.sort, systemImage: "arrow.up.arrow.down")
                }
                .pickerStyle(.menu)
                Picker(selection: $filter.language) {
                    Text(Strings.all).tag(nil as Language?)
                    ForEach(Set(store.items.map(\.detail.language)).sorted { $0.value < $1.value }, id: \.self) {
                        Text($0.value).tag(Optional($0))
                    }
                } label: {
                    Label(L10n.Localizable.GalleryInfosView.Title.language, systemImage: "globe")
                }
                .pickerStyle(.menu)
                Picker(selection: $filter.category) {
                    Text(Strings.all).tag(nil as Category?)
                    ForEach(Category.allCases) { category in
                        Text(category.value).tag(Optional(category))
                    }
                } label: {
                    Label(L10n.Localizable.GalleryInfosView.Title.category, systemImage: "square.grid.2x2")
                }
                .pickerStyle(.menu)
                Toggle(Strings.direct, systemImage: "book", isOn: $directReading)
                Divider()

                Button(role: .destructive) {
                    showsDeleteAllConfirmation = true
                } label: {
                    Label(L10n.Localizable.CacheView.Button.deleteAll, systemImage: "trash")
                }
                .disabled(store.items.isEmpty || store.groupFilter != .all || !store.searchText.isEmpty || filter != .init())
            } label: {
                Label(L10n.Localizable.CacheView.Button.more, systemImage:
                        filter.language == nil && filter.category == nil ? "ellipsis" : "line.3.horizontal.decrease")
            }
        }
    }
}

struct GroupShelf: View {
    let items: [GalleryCacheItem]
    let groups: DownloadGroupLibrary
    let tags: [String: [GalleryTag]]
    var index: LibraryIndex?
    var query = ""
    @AppStorage("library.smart.v1") private var smartData = Data()
    @State private var draft: SmartGroup?
    let select: (DownloadGroupFilter, LibraryFilter) -> Void

    private var custom: [SmartGroup] {
        (try? JSONDecoder().decode([SmartGroup].self, from: smartData)) ?? []
    }
    @AppStorage("library.groupBy") private var grouping = LibraryGrouping.groups
    private typealias Strings = L10n.Localizable.Beta
    private let columns = [GridItem(.adaptive(minimum: 125, maximum: 200), spacing: 16)]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                if grouping == .groups {
                    let grouped = Dictionary(grouping: items) { groups.assignments[$0.id] }
                    Section {
                        tile(L10n.Localizable.Books.all, items)
                        let records = ReadingLibrary.shared.records
                        forStatus(records)
                        let cutoff = Date.now.addingTimeInterval(-7 * 86400)
                        tile(Strings.recent, items.filter { $0.createdDate >= cutoff },
                             filter: .init(addedSince: cutoff))
                        ForEach(custom) { group in
                            let matching = items.filter {
                                group.matches($0, record: records[$0.id] ?? .init(), tags: tags[$0.id],
                                              group: groups.assignments[$0.id])
                            }
                            tile(group.name, matching, filter: .init(smart: group))
                                .contextMenu {
                                    Button(Strings.editSmart, systemImage: "pencil") { draft = group }
                                }
                        }
                    } header: { header(Strings.smart) }
                    Section {
                        ForEach(groups.groups) { group in
                            tile(group.name, grouped[group.id] ?? [], group: .group(group.id),
                                 cover: group.coverID, style: group)
                        }
                        tile(L10n.Localizable.DownloadGroups.ungrouped, grouped[nil] ?? [], group: .ungrouped)
                    } header: { header(grouping.label) }
                } else {
                    let buckets = index?.members(grouping) ?? grouping.buckets(items, tags: tags).mapValues { Set($0.map(\.id)) }
                    let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
                    let names = buckets.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                    ForEach(names.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }, id: \.self) { name in
                        let books = (buckets[name] ?? []).sorted().compactMap { byID[$0] }
                        tile(name, books, filter: .init(facet: .init(kind: grouping, value: name)))
                    }
                }
            }
            .padding()
        }
        .sheet(item: $draft) { original in
            SmartGroupEditor(draft: original, items: items, groups: groups, tags: tags, save: { value in
                var saved = custom
                if let position = saved.firstIndex(where: { $0.id == original.id }) {
                    if let value { saved[position] = value } else { saved.remove(at: position) }
                } else if let value { saved.append(value) }
                if let data = try? JSONEncoder().encode(saved) { smartData = data }
            }, existing: custom.contains { $0.id == original.id })
        }
        .toolbar {
            Button(Strings.addSmart, systemImage: "plus") {
                grouping = .groups
                draft = SmartGroup()
            }
            Menu(Strings.groupBy, systemImage: "square.grid.2x2") {
                Picker(Strings.groupBy, selection: $grouping) {
                    ForEach(LibraryGrouping.allCases, id: \.self) { kind in
                        Label(kind.label, systemImage: kind.symbol).tag(kind)
                    }
                }.pickerStyle(.inline)
            }
        }
    }

    private func forStatus(_ records: [String: ReadingRecord]) -> some View {
        ForEach([ReadingStatus.unread, .reading, .finished], id: \.self) { status in
            tile(status.title, items.filter { (records[$0.id] ?? .init()).status(total: $0.pageCount) == status },
                 filter: .init(status: status))
        }
    }

    private func header(_ name: String) -> some View {
        Text(name).font(.title3.bold()).frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func tile(
        _ title: String, _ books: [GalleryCacheItem], group: DownloadGroupFilter = .all,
        filter: LibraryFilter = .init(), cover: String? = nil, style: DownloadGroup? = nil
    ) -> some View {
        if query.isEmpty || title.localizedCaseInsensitiveContains(query) {
            Button { select(group, filter) } label: {
                VStack(alignment: .leading, spacing: 6) {
                    GroupCollage(books: books, cover: cover, style: style)
                        .aspectRatio(0.82, contentMode: .fit)
                        .clipShape(.rect(cornerRadius: GalleryStyle.coverRadius))
                    Text(title).font(.subheadline.bold()).lineLimit(2)
                    let size = books.reduce(Int64.zero) { $0 + $1.byteCount }
                    Text(books.count.formatted() + " · " + ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }
}

private struct BookmarkShelf: View {
    let items: [GalleryCacheItem]
    @Binding var setting: Setting
    let blurRadius: Double
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Destination?
    @State private var queue = [ReaderEntry]()
    @State private var galleries = [String: Gallery]()

    private struct Destination: Identifiable {
        let gallery: Gallery
        let page: Int
        var id: String { gallery.id }
    }

    var body: some View {
        let saved = ReadingLibrary.shared.records.filter { !$0.value.metadata.bookmarks.isEmpty }
        let ids = saved.keys.sorted {
            let left = saved[$0]?.metadata.lastRead ?? .distantPast
            let right = saved[$1]?.metadata.lastRead ?? .distantPast
            return left != right ? left > right : $0 < $1
        }
        let downloads = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        List {
            ForEach(ids, id: \.self) { id in
                let local = downloads[id]
                let gallery = local?.gallery ?? galleries[id]
                Section(gallery?.title ?? id) {
                    ForEach((saved[id]?.metadata.bookmarks ?? []).sorted(), id: \.self) { page in
                        HStack {
                            Button {
                                guard let gallery else { return }
                                if let local { DatabaseClient.live.prepareDownload(local) }
                                queue = ids.flatMap { gid in
                                    (saved[gid]?.metadata.bookmarks ?? []).sorted().map { ReaderEntry(id: gid, page: $0) }
                                }
                                selected = Destination(gallery: gallery, page: page)
                            } label: {
                                Label(L10n.Localizable.Books.atPage(page), systemImage: "book")
                                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                            }
                            .disabled(gallery == nil)
                            Button(L10n.Localizable.Books.removeBookmark, systemImage: "bookmark.slash") {
                                ReadingLibrary.shared.toggleBookmark(id, page: page, total: page)
                            }
                            .labelStyle(.iconOnly)
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
        }
        .overlay {
            if ids.isEmpty { ContentUnavailableView(L10n.Localizable.Books.empty, systemImage: "bookmark") }
        }
        .appNavigationTitle(L10n.Localizable.Books.bookmarks)
        .task(id: ids) {
            let books = DatabaseClient.live.galleries(withIDs: ids)
            galleries = Dictionary(uniqueKeysWithValues: books.map { ($0.id, $0) })
        }
        .fullScreenCover(item: $selected) { book in
            ShelfReader(gallery: book.gallery, setting: $setting, blurRadius: blurRadius, page: book.page)
                .environment(\.readerQueue, queue)
                .environment(\.returnToLibrary, { dismiss() })
        }
    }
}

struct DownloadGroupManagerView: View {
    @Bindable var store: StoreOf<CacheReducer>
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""
    @State private var editedGroup: DownloadGroup?
    @State private var editedName = ""
    @State private var deletedGroup: DownloadGroup?

    var body: some View {
        NavigationStack {
            Form {
                Section(L10n.Localizable.DownloadGroups.create) {
                    HStack {
                        TextField(L10n.Localizable.DownloadGroups.name, text: $newName)
                            .onSubmit(createGroup)
                        Button(action: createGroup) {
                            Image(systemName: "plus.circle.fill")
                        }
                        .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityLabel(L10n.Localizable.DownloadGroups.create)
                        .buttonStyle(.borderless)
                    }
                }
                Section {
                    let assignments = store.groups.assignments
                    let grouped = Dictionary(grouping: store.items) { assignments[$0.id] }
                    ForEach(store.groups.groups) { group in
                        let members = grouped[group.id] ?? []
                        HStack {
                            Label(group.name, systemImage: group.icon ?? "folder").foregroundStyle(group.color)
                            Spacer()
                            VStack(alignment: .trailing) {
                                Text(members.count.formatted())
                                Text(ByteCountFormatter.string(
                                    fromByteCount: members.reduce(Int64.zero) { $0 + $1.byteCount },
                                    countStyle: .file
                                )).font(.caption)
                            }
                            .foregroundStyle(.secondary)
                            Menu {
                                Button(group.pinned == true ? L10n.Localizable.Beta.unpin : L10n.Localizable.Beta.pin,
                                       systemImage: "pin") {
                                    store.send(.mutateGroups(.style(group.id, icon: group.icon, tint: group.tint,
                                                                   pinned: group.pinned != true)))
                                }
                                Menu(L10n.Localizable.Beta.icon) {
                                    ForEach(DownloadGroup.symbols, id: \.self) { icon in
                                        Button { style(group, icon: icon) } label: { Image(systemName: icon) }
                                    }
                                }
                                Menu(L10n.Localizable.Beta.tint) {
                                    ForEach(DownloadGroup.colors.indices, id: \.self) { index in
                                        Button { style(group, tint: index) } label: {
                                            Image(systemName: "circle.fill").tint(DownloadGroup.colors[index])
                                        }
                                    }
                                }
                                if group.coverID != nil {
                                    Button(L10n.Localizable.Books.automatic, systemImage: "photo.stack") {
                                        store.send(.mutateGroups(.cover(group.id, nil)))
                                    }
                                }
                                Button {
                                    editedName = group.name
                                    editedGroup = group
                                } label: {
                                    Label(L10n.Localizable.DownloadGroups.rename, systemImage: "pencil")
                                }
                                Button(role: .destructive) {
                                    deletedGroup = group
                                } label: {
                                    Label(L10n.Localizable.DownloadGroups.delete, systemImage: "trash")
                                }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                            }
                            .accessibilityLabel(group.name)
                        }
                    }
                    .onMove { source, destination in
                        var ids = store.groups.groups.map(\.id)
                        ids.move(fromOffsets: source, toOffset: destination)
                        store.send(.mutateGroups(.order(ids)))
                    }
                }
            }
            .disabled(store.isSavingGroups)
            .alert(L10n.Localizable.DownloadGroups.rename, isPresented: Binding(
                get: { editedGroup != nil },
                set: { if !$0 { editedGroup = nil } }
            )) {
                TextField(L10n.Localizable.DownloadGroups.name, text: $editedName)
                Button(L10n.Localizable.DownloadGroups.save) {
                    if let editedGroup { store.send(.mutateGroups(.rename(editedGroup.id, editedName))) }
                }
                Button(L10n.Localizable.NavigationEditor.Button.cancel, role: .cancel) { }
            }
            .confirmationDialog(L10n.Localizable.DownloadGroups.delete, isPresented: Binding(
                get: { deletedGroup != nil },
                set: { if !$0 { deletedGroup = nil } }
            ), titleVisibility: .visible) {
                Button(L10n.Localizable.DownloadGroups.delete, role: .destructive) {
                    if let deletedGroup { store.send(.mutateGroups(.delete(deletedGroup.id))) }
                }
            } message: {
                Text(L10n.Localizable.DownloadGroups.deleteMessage)
            }
            .navigationTitle(L10n.Localizable.DownloadGroups.manage)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.Localizable.EhSettingView.ToolbarItem.Button.done) { dismiss() }
                }
            }
        }
        .downloadGroupErrorAlert($store.groupError)
    }

    private func style(_ group: DownloadGroup, icon: String? = nil, tint: Int? = nil) {
        store.send(.mutateGroups(.style(group.id, icon: icon ?? group.icon, tint: tint ?? group.tint,
                                       pinned: group.pinned == true)))
    }

    private func createGroup() {
        guard !newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !store.isSavingGroups else { return }
        store.send(.mutateGroups(.create(UUID(), newName)))
        newName = ""
    }
}

struct DownloadGroupMoveView: View {
    @Bindable var store: StoreOf<CacheReducer>
    let initialSelection: Set<String>?
    var visibleIDs: [String]?
    @Environment(\.dismiss) private var dismiss
    @State private var selection = Set<String>()
    @State private var confirmsDeletion = false

    private var items: [GalleryCacheItem] {
        guard let visibleIDs else { return store.groupItems.sorted { $0.createdDate > $1.createdDate } }
        let byID = Dictionary(uniqueKeysWithValues: store.items.map { ($0.id, $0) })
        return visibleIDs.compactMap { byID[$0] }
    }

    private func mark(finished: Bool) {
        let books = items.filter { selection.contains($0.id) }.map { item in
            var gallery = item.gallery
            gallery.pageCount = item.pageCount
            return gallery
        }
        ReadingLibrary.shared.mark(books, finished: finished)
        dismiss()
    }

    var body: some View {
        NavigationStack {
            Group {
                if initialSelection != nil {
                    List { destinations }
                } else {
                    List(items, selection: $selection) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.displayTitle).lineLimit(2)
                            if let id = store.groups.assignments[item.id],
                               let group = store.groups.groups.first(where: { $0.id == id }) {
                                Text(group.name).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .tag(item.id)
                    }
                    .environment(\.editMode, .constant(.active))
                    .safeAreaInset(edge: .bottom) { selectionActions }
                }
            }
            .navigationTitle(initialSelection == nil
                ? L10n.Localizable.DownloadGroups.organize : L10n.Localizable.DownloadGroups.move)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.Localizable.NavigationEditor.Button.cancel) { dismiss() }
                }
                if initialSelection == nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(L10n.Localizable.DownloadGroups.selectAll) {
                            selection = Set(items.map(\.id))
                        }
                        .disabled(items.isEmpty || selection.count == items.count)
                    }
                }
            }
        }
        .downloadGroupErrorAlert($store.groupError)
        .onChange(of: store.items.map(\.id)) { _, ids in
            selection.formIntersection(ids)
        }
    }

    private var selectionActions: some View {
        HStack(spacing: 12) {
            Text(selection.count.formatted())
                .font(.subheadline.bold().monospacedDigit())
                .frame(minWidth: 32)
            Divider().frame(height: 22)
            Menu { destinations } label: {
                Label(L10n.Localizable.DownloadGroups.move, systemImage: "folder")
                    .frame(width: 44, height: 44)
            }
            .disabled(store.isSavingGroups)
            Menu {
                Button(L10n.Localizable.Books.markRead, systemImage: "checkmark.circle") { mark(finished: true) }
                Button(L10n.Localizable.Books.markUnread, systemImage: "circle") { mark(finished: false) }
            } label: {
                Label(L10n.Localizable.Books.reading, systemImage: "book")
                    .frame(width: 44, height: 44)
            }
            Button(role: .destructive) { confirmsDeletion = true } label: {
                Label(L10n.Localizable.CacheView.Button.delete, systemImage: "trash")
                    .frame(width: 44, height: 44)
            }
            .confirmationDialog(
                L10n.Localizable.Books.deleteSelection, isPresented: $confirmsDeletion, titleVisibility: .visible
            ) {
                Button(L10n.Localizable.CacheView.Button.delete, role: .destructive) {
                    store.send(.deleteSelection(selection.intersection(items.map(\.id))))
                    dismiss()
                }
            } message: {
                Text(L10n.Localizable.CacheView.Confirmation.DeleteAll.message)
            }
        }
        .labelStyle(.iconOnly)
        .font(.title3)
        .disabled(selection.isEmpty)
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .glassEffect()
        .padding(.bottom, 8)
    }

    @ViewBuilder private var destinations: some View {
        Button(L10n.Localizable.DownloadGroups.ungrouped) { move(to: nil) }
        ForEach(store.groups.groups) { group in
            Button(group.name) { move(to: group.id) }
        }
    }

    private func move(to groupID: UUID?) {
        let ids = (initialSelection ?? selection).intersection(store.items.map(\.id))
        guard !ids.isEmpty, !store.isSavingGroups else { return }
        store.send(.mutateGroups(.assign(ids, groupID)))
        dismiss()
    }
}

private extension View {
    func downloadGroupErrorAlert(_ error: Binding<DownloadGroupError?>) -> some View {
        alert(L10n.Localizable.DownloadGroups.Error.title, isPresented: Binding(
            get: { error.wrappedValue != nil },
            set: { if !$0 { error.wrappedValue = nil } }
        )) {
            Button(L10n.Localizable.EhSettingView.ToolbarItem.Button.done) { error.wrappedValue = nil }
        } message: {
            Text(error.wrappedValue?.message ?? "")
        }
    }
}

struct CacheView_Previews: PreviewProvider {
    static var previews: some View {
        CacheView(
            store: .init(initialState: .init(), reducer: CacheReducer.init),
            user: .init(),
            setting: .constant(.init()),
            blurRadius: 0,
            tagTranslator: .init()
        )
    }
}
