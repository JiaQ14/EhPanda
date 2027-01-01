//
//  CacheReducer.swift
//  EhPanda
//

import ComposableArchitecture
import Foundation

extension GalleryCacheItem {
    // CacheClient normalizes page keys when loading the index. UI projections
    // don't need to revalidate every page on each progress notification.
    var isLibraryBook: Bool {
        status == .completed && Self.isValidPageCount(pageCount) && pageFiles.count == pageCount
    }
}

enum LibrarySort: String, CaseIterable {
    case added, lastRead, title, size, pages

    var symbol: String {
        switch self {
        case .added: "calendar.badge.plus"
        case .lastRead: "clock"
        case .title: "textformat"
        case .size: "internaldrive"
        case .pages: "doc.on.doc"
        }
    }

    var title: String {
        switch self {
        case .added: L10n.Localizable.Books.added
        case .lastRead: L10n.Localizable.Books.lastRead
        case .title: L10n.Localizable.Books.title
        case .size: L10n.Localizable.GalleryInfosView.Title.fileSize
        case .pages: L10n.Localizable.GalleryInfosView.Title.pageCount
        }
    }
}

enum LibraryGrouping: String, CaseIterable {
    case groups, artist, language, tag

    var symbol: String {
        switch self {
        case .groups: "folder"
        case .artist: "person"
        case .language: "globe"
        case .tag: "tag"
        }
    }

    var label: String {
        switch self {
        case .groups: L10n.Localizable.Books.groups
        case .artist: L10n.Localizable.Enum.TagNamespace.Value.artist
        case .language: L10n.Localizable.GalleryInfosView.Title.language
        case .tag: L10n.Localizable.Books.tags
        }
    }

    func values(of item: GalleryCacheItem, tags: [GalleryTag]? = nil) -> Set<String> {
        var values = Set<String>()
        _ = containsValue(of: item, tags: tags) { value in
            values.insert(value)
            return false
        }
        return values
    }

    // Group tiles need unique values, but filtering a shelf needs only the first match.
    func containsValue(
        of item: GalleryCacheItem, tags: [GalleryTag]?, where matches: (String) -> Bool
    ) -> Bool {
        switch self {
        case .groups: return false
        case .language: return matches(item.detail.language.value)
        case .artist, .tag:
            var hasValue = false
            for tag in tags ?? item.gallery.tags where self == .tag || tag.namespace == .artist {
                for content in tag.contents where !content.text.isEmpty {
                    hasValue = true
                    let value = self == .artist ? content.text : tag.rawNamespace + ":" + content.text
                    if matches(value) { return true }
                }
            }
            return !hasValue && matches(L10n.Localizable.Beta.unknown)
        }
    }

    func buckets(_ items: [GalleryCacheItem], tags: [String: [GalleryTag]] = [:]) -> [String: [GalleryCacheItem]] {
        var result = [String: [GalleryCacheItem]]()
        for item in items where item.isLibraryBook {
            for name in values(of: item, tags: tags[item.id]) { result[name, default: []].append(item) }
        }
        return result
    }
}

struct LibraryFilter: Hashable {
    struct Facet: Hashable {
        let kind: LibraryGrouping
        let value: String
    }

    var facet: Facet?
    var smart: SmartGroup?
    var addedSince: Date?
    var status: ReadingStatus?
    var language: Language?
    var category: Category?

    func needsTagIndex(searchText: String) -> Bool {
        if facet?.kind == .artist || facet?.kind == .tag { return true }
        if smart?.rules.contains(where: { $0.field == .artist || $0.field == .tag }) == true { return true }
        return !searchText.isEmpty && GalleryLocalSearchMatcher(searchText).terms.contains(where: \.isTag)
    }

    // Sort only the keys for this selection, not entire books and their page metadata.
    private struct Match {
        enum Key {
            case added
            case lastRead(Date)
            case title(String)
            case count(Int64)
        }

        let index: Int
        let key: Key
        let createdDate: Date
        let id: String

        func precedes(_ other: Match) -> Bool {
            switch (key, other.key) {
            case let (.lastRead(left), .lastRead(right)) where left != right: return left > right
            case let (.count(left), .count(right)) where left != right: return left > right
            case let (.title(left), .title(right)):
                let result = left.localizedStandardCompare(right)
                if result != .orderedSame { return result == .orderedAscending }
            default: break
            }
            if createdDate != other.createdDate { return createdDate > other.createdDate }
            return id < other.id
        }
    }

    func select(
        _ items: [GalleryCacheItem], sortedBy sort: LibrarySort,
        records: [String: ReadingRecord], displaysJapaneseTitle: Bool, tags: [String: [GalleryTag]] = [:],
        assignments: [String: UUID] = [:], searchText: String = ""
    ) -> [GalleryCacheItem] {
        let matcher = GalleryLocalSearchMatcher(searchText)
        let needsRecord = status != nil || smart != nil || sort == .lastRead
        var matches = [Match]()
        for (index, item) in items.enumerated() {
            guard item.isLibraryBook, language == nil || language == item.detail.language,
                  category == nil || category == item.gallery.category else { continue }
            if let addedSince, item.createdDate < addedSince { continue }
            let reading = needsRecord ? records[item.id] : nil
            if let status, status != (reading ?? .init()).status(total: item.pageCount) { continue }
            if !matcher.terms.isEmpty {
                var gallery = item.gallery
                if let detailTags = tags[item.id] { gallery.tags = detailTags }
                let metadata = [item.detail.title, item.detail.jpnTitle, item.id].compactMap { $0 }
                guard matcher.matches(gallery, additional: metadata) else { continue }
            }
            if let facet, !facet.kind.containsValue(of: item, tags: tags[item.id], where: { $0 == facet.value }) {
                continue
            }
            if let smart, !smart.matches(item, record: reading ?? .init(), tags: tags[item.id],
                                         group: assignments[item.id]) {
                continue
            }
            let key: Match.Key
            switch sort {
            case .added: key = .added
            case .lastRead: key = .lastRead(reading?.metadata.lastRead ?? .distantPast)
            case .title: key = .title(item.displayTitle(preferJapanese: displaysJapaneseTitle))
            case .size: key = .count(item.byteCount)
            case .pages: key = .count(Int64(item.pageCount))
            }
            matches.append(Match(index: index, key: key, createdDate: item.createdDate, id: item.id))
        }
        matches.sort { $0.precedes($1) }
        return matches.map { items[$0.index] }
    }
}

@Reducer
struct CacheReducer {
    @CasePathable
    enum Route: Equatable {
        case detail(String)
    }

    @ObservableState
    struct State: Equatable {
        var route: Route?
        var items = [GalleryCacheItem]() {
            didSet {
                // An equal manifest can still point to a replaced cover. Only
                // shelf observers need this signal in addition to item equality.
                shelfRevision &+= 1
                let ids = Set(items.lazy.filter(\.isLibraryBook).map(\.id))
                if ids != completedIDs { completedIDs = ids }
            }
        }
        private(set) var shelfRevision = 0
        private(set) var completedIDs = Set<String>()
        var searchText = ""
        var hasStartedObservation = false
        var groups = DownloadGroupLibrary()
        var groupFilter: DownloadGroupFilter = .all
        var hasLoadedGroups = false
        var isSavingGroups = false
        var groupError: DownloadGroupError?

        var groupItems: [GalleryCacheItem] {
            let filter = groupFilter
            if filter == .all { return items }
            let library = groups
            return items.filter { filter.includes($0.id, in: library) }
        }
    }

    enum Action: BindableAction {
        case binding(BindingAction<State>)
        case onAppear(CacheDownloadOptions, resumesAutomatically: Bool)
        case itemsUpdated([GalleryCacheItem])
        case refresh
        case groupsUpdated(Result<DownloadGroupLibrary, DownloadGroupError>)
        case mutateGroups(DownloadGroupMutation)
        case groupMutationFinished(DownloadGroupError?)

        case setNavigation(Route?)

        case pause(String)
        case pauseAll
        case resume(String, CacheDownloadOptions)
        case retryPage(String, Int, CacheDownloadOptions)
        case resumeAll(CacheDownloadOptions)
        case delete(String)
        case deleteSelection(Set<String>)
        case deleteAll

    }

    @Dependency(\.cacheClient) private var cacheClient
    @Dependency(\.downloadGroupsClient) private var downloadGroupsClient

    var body: some Reducer<State, Action> {
        BindingReducer()

        Reduce { state, action in
            switch action {
            case .binding:
                return .none

            case .onAppear(let options, let resumesAutomatically):
                guard !state.hasStartedObservation else { return .none }
                state.hasStartedObservation = true
                return .merge(
                    .run { send in
                        // Registration already yields the latest index. Deliver it before scanning,
                        // then keep draining this same stream while interrupted downloads restart.
                        var updates = await cacheClient.updates().makeAsyncIterator()
                        if let initial = await updates.next() {
                            await send(.itemsUpdated(initial))
                        }
                        guard !Task.isCancelled else { return }
                        async let startup: Void = refreshLibrary(restoring: resumesAutomatically ? options : nil)
                        while let items = await updates.next() {
                            await send(.itemsUpdated(items))
                        }
                        await startup
                    },
                    .run { send in
                        for await result in await downloadGroupsClient.updates() {
                            await send(.groupsUpdated(result))
                        }
                    }
                )

            case .itemsUpdated(let items):
                state.items = items
                return .none

            case .groupsUpdated(.success(let library)):
                state.groups = library
                state.hasLoadedGroups = true
                if case .group(let id) = state.groupFilter,
                   !library.groups.contains(where: { $0.id == id }) {
                    state.groupFilter = .all
                }
                return .none

            case .groupsUpdated(.failure(let error)):
                state.hasLoadedGroups = false
                state.groupError = error
                return .none

            case .mutateGroups(let mutation):
                guard state.hasLoadedGroups, !state.isSavingGroups else { return .none }
                state.isSavingGroups = true
                return .run { send in
                    do {
                        try await downloadGroupsClient.mutate(mutation)
                        await send(.groupMutationFinished(nil))
                    } catch {
                        await send(.groupMutationFinished(error as? DownloadGroupError ?? .storage))
                    }
                }

            case .groupMutationFinished(let error):
                state.isSavingGroups = false
                state.groupError = error
                return .none

            case .refresh:
                return .run { _ in _ = await cacheClient.refresh() }

            case .setNavigation(let route):
                if case .detail(let gid) = route, !state.items.contains(where: { $0.id == gid }) { return .none }
                state.route = route
                return .none

            case .pause(let gid):
                return .run { _ in await cacheClient.pause(gid) }

            case .pauseAll:
                return .run { _ in await cacheClient.pauseAll() }

            case .retryPage(let gid, let page, let options):
                return .run { _ in await cacheClient.retryPage(gid, page, options) }

            case .resume(let gid, let options):
                return .run { _ in await cacheClient.resume(gid, options) }

            case .resumeAll(let options):
                return .run { _ in await cacheClient.resumeAll(options) }

            case .delete(let gid):
                if case .detail(let currentGID) = state.route, currentGID == gid {
                    state.route = nil
                }
                return .run { _ in await cacheClient.delete(gid) }

            case .deleteSelection(let ids):
                if case .detail(let gid) = state.route, ids.contains(gid) { state.route = nil }
                let selected = state.items.map(\.id).filter { ids.contains($0) }
                return .run { _ in
                    for id in selected { await cacheClient.delete(id) }
                }

            case .deleteAll:
                state.route = nil
                return .run { _ in await cacheClient.deleteAll() }

            }
        }
    }

    private func refreshLibrary(restoring options: CacheDownloadOptions?) async {
        guard !Task.isCancelled else { return }
        _ = await cacheClient.refresh()
        if let options, !Task.isCancelled {
            await cacheClient.restoreInterrupted(options)
        }
    }
}
