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
        switch self {
        case .groups: return []
        case .language: return [item.detail.language.value]
        case .artist, .tag:
            var values = Set<String>()
            for tag in tags ?? item.gallery.tags where self == .tag || tag.namespace == .artist {
                for content in tag.contents where !content.text.isEmpty {
                    values.insert(self == .artist ? content.text : tag.rawNamespace + ":" + content.text)
                }
            }
            return values.isEmpty ? [L10n.Localizable.Beta.unknown] : values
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

    func select(
        _ items: [GalleryCacheItem], sortedBy sort: LibrarySort,
        records: [String: ReadingRecord], displaysJapaneseTitle: Bool, tags: [String: [GalleryTag]] = [:],
        assignments: [String: UUID] = [:], searchText: String = ""
    ) -> [GalleryCacheItem] {
        let matcher = GalleryLocalSearchMatcher(searchText)
        return items.filter { item in
            guard item.isLibraryBook, language == nil || language == item.detail.language,
                  category == nil || category == item.gallery.category else { return false }
            if !matcher.terms.isEmpty {
                var gallery = item.gallery
                if let detailTags = tags[item.id] { gallery.tags = detailTags }
                let metadata = [item.detail.title, item.detail.jpnTitle, item.id].compactMap { $0 }
                guard matcher.matches(gallery, additional: metadata) else { return false }
            }
            if let addedSince, item.createdDate < addedSince { return false }
            if let facet, !facet.kind.values(of: item, tags: tags[item.id]).contains(facet.value) { return false }
            let reading = records[item.id] ?? .init()
            if let smart, !smart.matches(item, record: reading, tags: tags[item.id], group: assignments[item.id]) {
                return false
            }
            return status == nil || status == reading.status(total: item.pageCount)
        }.sorted { lhs, rhs in
            switch sort {
            case .lastRead:
                let left = records[lhs.id]?.metadata.lastRead ?? .distantPast
                let right = records[rhs.id]?.metadata.lastRead ?? .distantPast
                if left != right { return left > right }
            case .title:
                let left = displaysJapaneseTitle ? lhs.displayTitle : lhs.detail.title
                let right = displaysJapaneseTitle ? rhs.displayTitle : rhs.detail.title
                let result = left.localizedStandardCompare(right)
                if result != .orderedSame { return result == .orderedAscending }
            case .size where lhs.byteCount != rhs.byteCount: return lhs.byteCount > rhs.byteCount
            case .pages where lhs.pageCount != rhs.pageCount: return lhs.pageCount > rhs.pageCount
            default: break
            }
            if lhs.createdDate != rhs.createdDate { return lhs.createdDate > rhs.createdDate }
            return lhs.id < rhs.id
        }
    }
}

@Reducer
struct CacheReducer {
    @CasePathable
    enum Route: Equatable {
        case detail(String)
    }

    private enum CancelID {
        case observeUpdates
        case observeGroups
    }

    @ObservableState
    struct State: Equatable {
        var route: Route?
        var items = [GalleryCacheItem]() {
            didSet {
                let ids = Set(items.lazy.filter(\.isLibraryBook).map(\.id))
                if ids != completedIDs { completedIDs = ids }
            }
        }
        private(set) var completedIDs = Set<String>()
        var searchText = ""
        var hasStartedObservation = false
        var hasRefreshedLibrary = false
        var hasRestoredDownloads = false
        var groups = DownloadGroupLibrary()
        var groupFilter: DownloadGroupFilter = .all
        var hasLoadedGroups = false
        var isSavingGroups = false
        var groupError: DownloadGroupError?

        var groupItems: [GalleryCacheItem] {
            items.filter { groupFilter.includes($0.id, in: groups) }
        }
    }

    enum Action: BindableAction {
        case binding(BindingAction<State>)
        case onAppear(CacheDownloadOptions, resumesAutomatically: Bool)
        case observeUpdates
        case itemsUpdated([GalleryCacheItem])
        case refresh
        case observeGroups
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
                var effects = [Effect<Action>]()
                if !state.hasStartedObservation {
                    state.hasStartedObservation = true
                    effects.append(.send(.observeUpdates))
                    effects.append(.send(.observeGroups))
                }
                let shouldRefreshLibrary = !state.hasRefreshedLibrary
                if shouldRefreshLibrary {
                    state.hasRefreshedLibrary = true
                }
                let shouldRestoreDownloads = !state.hasRestoredDownloads && resumesAutomatically
                if !state.hasRestoredDownloads {
                    state.hasRestoredDownloads = true
                }
                if shouldRefreshLibrary || shouldRestoreDownloads {
                    effects.append(.run { send in
                        await send(.itemsUpdated(await cacheClient.items()))
                        if shouldRefreshLibrary {
                            _ = await cacheClient.refresh()
                        }
                        if shouldRestoreDownloads {
                            await cacheClient.restoreInterrupted(options)
                        }
                    })
                }
                return effects.isEmpty ? .none : .merge(effects)

            case .observeUpdates:
                return .run { send in
                    let stream = await cacheClient.updates()
                    for await items in stream {
                        await send(.itemsUpdated(items))
                    }
                }
                .cancellable(id: CancelID.observeUpdates, cancelInFlight: true)

            case .itemsUpdated(let items):
                state.items = items
                return .none

            case .observeGroups:
                return .run { send in
                    for await result in await downloadGroupsClient.updates() {
                        await send(.groupsUpdated(result))
                    }
                }
                .cancellable(id: CancelID.observeGroups, cancelInFlight: true)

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
}
