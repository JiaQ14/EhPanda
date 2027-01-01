//
//  DatabaseClient.swift
//  EhPanda
//

import SwiftUI
import Combine
import CoreData
import ComposableArchitecture

struct GalleryPreviewCache: Equatable {
    let previewURLs: [Int: URL]
    let previewConfig: PreviewConfig
}

private actor PreviewURLUpdateCoordinator {
    private struct PendingUpdate {
        let id: UUID
        let task: Task<Void, Never>
    }

    private var pendingUpdates = [String: PendingUpdate]()

    func update(
        gid: String,
        previewURLs: [Int: URL],
        readStoredData: @MainActor @escaping () -> Data?,
        writeStoredData: @MainActor @escaping (Data) -> Void
    ) async {
        guard !previewURLs.isEmpty else { return }

        let previousTask = pendingUpdates[gid]?.task
        let updateID = UUID()
        let task = Task {
            await previousTask?.value

            let storedData = await readStoredData()
            let storedPreviewURLs: [Int: URL] = storedData?.toObject() ?? [:]
            let mergedPreviewURLs = storedPreviewURLs.merging(
                previewURLs,
                uniquingKeysWith: { _, new in new }
            )
            guard let mergedData = mergedPreviewURLs.toData() else { return }
            await writeStoredData(mergedData)
        }
        pendingUpdates[gid] = .init(id: updateID, task: task)

        await task.value
        if pendingUpdates[gid]?.id == updateID {
            pendingUpdates.removeValue(forKey: gid)
        }
    }
}

private let previewURLUpdateCoordinator = PreviewURLUpdateCoordinator()

struct DatabaseClient {
    let prepareDatabase: () async -> Result<Void, AppError>
    let dropDatabase: () async -> Result<Void, AppError>
    private let saveContext: () -> Void
    private let materializedObjects: (NSManagedObjectContext, NSPredicate) -> [NSManagedObject]
}

extension DatabaseClient {
    static let live: Self = .init(
        prepareDatabase: {
            await withCheckedContinuation { continuation in
                PersistenceController.shared.prepare { result in
                    continuation.resume(returning: result)
                }
            }
        },
        dropDatabase: {
            await withCheckedContinuation { continuation in
                PersistenceController.shared.rebuild { result in
                    continuation.resume(returning: result)
                }
            }
        },
        saveContext: {
            let context = PersistenceController.shared.container.viewContext
            AppUtil.dispatchMainSync {
                guard context.hasChanges else { return }
                do {
                    try context.save()
                } catch {
                    Logger.error(error)
                    fatalError("Unresolved error \(error)")
                }
            }
        },
        materializedObjects: { context, predicate in
            var objects = [NSManagedObject]()
            for object in context.registeredObjects where !object.isFault {
                guard object.entity.attributesByName.keys.contains("gid"),
                      predicate.evaluate(with: object)
                else { continue }
                objects.append(object)
            }
            return objects
        }
    )
}

// MARK: Foundation
extension DatabaseClient {
    private func batchFetch<MO: NSManagedObject>(
        entityType: MO.Type, fetchLimit: Int = 0, predicate: NSPredicate? = nil,
        findBeforeFetch: Bool = true, sortDescriptors: [NSSortDescriptor]? = nil
    ) -> [MO] {
        var results = [MO]()
        let context = PersistenceController.shared.container.viewContext
        AppUtil.dispatchMainSync {
            if findBeforeFetch, let predicate = predicate {
                if let objects = materializedObjects(context, predicate) as? [MO], !objects.isEmpty {
                    results = objects
                    return
                }
            }
            let request = NSFetchRequest<MO>(
                entityName: String(describing: entityType)
            )
            request.predicate = predicate
            request.fetchLimit = fetchLimit
            request.sortDescriptors = sortDescriptors
            results = (try? context.fetch(request)) ?? []
        }
        return results
    }

    private func fetch<MO: NSManagedObject>(
        entityType: MO.Type, predicate: NSPredicate? = nil,
        findBeforeFetch: Bool = true, commitChanges: ((MO?) -> Void)? = nil
    ) -> MO? {
        let managedObject = batchFetch(
            entityType: entityType, fetchLimit: 1,
            predicate: predicate, findBeforeFetch: findBeforeFetch
        ).first
        commitChanges?(managedObject)
        return managedObject
    }

    private func fetchOrCreate<MO: NSManagedObject>(
        entityType: MO.Type, predicate: NSPredicate? = nil,
        commitChanges: ((MO?) -> Void)? = nil
    ) -> MO {
        if let storedMO = fetch(
            entityType: entityType, predicate: predicate, commitChanges: commitChanges
        ) {
            return storedMO
        } else {
            let newMO = MO(context: PersistenceController.shared.container.viewContext)
            commitChanges?(newMO)
            saveContext()
            return newMO
        }
    }

    private func batchUpdate<MO: NSManagedObject>(
        entityType: MO.Type, predicate: NSPredicate? = nil, commitChanges: ([MO]) -> Void
    ) {
        commitChanges(batchFetch(
            entityType: entityType,
            predicate: predicate,
            findBeforeFetch: false
        ))
        saveContext()
    }
    private func update<MO: NSManagedObject>(
        entityType: MO.Type, predicate: NSPredicate? = nil,
        createIfNil: Bool = false, commitChanges: (MO) -> Void
    ) {
        AppUtil.dispatchMainSync {
            let storedMO: MO?
            if createIfNil {
                storedMO = fetchOrCreate(entityType: entityType, predicate: predicate)
            } else {
                storedMO = fetch(entityType: entityType, predicate: predicate)
            }
            if let storedMO = storedMO {
                commitChanges(storedMO)
                saveContext()
            }
        }
    }
}

// MARK: GalleryIdentifiable
extension DatabaseClient {
    private func fetch<MO: GalleryIdentifiable>(
        entityType: MO.Type, gid: String,
        findBeforeFetch: Bool = true,
        commitChanges: ((MO?) -> Void)? = nil
    ) -> MO? {
        fetch(
            entityType: entityType, predicate: NSPredicate(format: "gid == %@", gid),
            findBeforeFetch: findBeforeFetch, commitChanges: commitChanges
        )
    }
    private func fetchOrCreate<MO: GalleryIdentifiable>(entityType: MO.Type, gid: String) -> MO {
        fetchOrCreate(
            entityType: entityType,
            predicate: NSPredicate(format: "gid == %@", gid),
            commitChanges: { $0?.gid = gid }
        )
    }
    private func update<MO: GalleryIdentifiable>(
        entityType: MO.Type, gid: String,
        createIfNil: Bool = false,
        commitChanges: @escaping ((MO) -> Void)
    ) {
        AppUtil.dispatchMainSync {
            let storedMO: MO?
            if createIfNil {
                storedMO = fetchOrCreate(entityType: entityType, gid: gid)
            } else {
                storedMO = fetch(entityType: entityType, gid: gid)
            }
            if let storedMO = storedMO {
                commitChanges(storedMO)
                saveContext()
            }
        }
    }
}

// MARK: Fetch
extension DatabaseClient {
    func fetchGallery(gid: String) -> Gallery? {
        guard gid.isValidGID else { return nil }
        var entity: Gallery?
        AppUtil.dispatchMainSync {
            entity = fetch(entityType: GalleryMO.self, gid: gid)?.toEntity()
        }
        return entity
    }
    @MainActor func libraryTags(for ids: Set<String>) -> [String: [GalleryTag]] {
        guard !ids.isEmpty else { return [:] }
        let rows = batchFetch(
            entityType: GalleryStateMO.self, predicate: NSPredicate(format: "gid IN %@", Array(ids)),
            findBeforeFetch: false
        )
        var result = [String: [GalleryTag]]()
        for row in rows {
            if let tags: [GalleryTag] = row.tags?.toObject(), !tags.isEmpty { result[row.gid] = tags }
        }
        return result
    }

    @MainActor func galleries(withIDs ids: [String]) -> [Gallery] {
        Self.galleries(withIDs: ids, in: PersistenceController.shared.container.viewContext)
    }

    @MainActor static func galleries(withIDs ids: [String], in context: NSManagedObjectContext) -> [Gallery] {
        guard !ids.isEmpty else { return [] }
        let request = GalleryMO.fetchRequest()
        request.predicate = NSPredicate(format: "gid IN %@", ids)
        request.returnsObjectsAsFaults = false
        guard let rows = try? context.fetch(request) else { return [] }
        var seen = Set<String>(minimumCapacity: rows.count)
        return rows.compactMap { row in
            guard seen.insert(row.gid).inserted else { return nil }
            return row.toEntity(deferringTags: true)
        }
    }

    @MainActor func prepareDownload(_ item: GalleryCacheItem) {
        if let gallery = fetchGallery(gid: item.id) {
            if gallery.pageCount != item.pageCount {
                updateGallery(gid: item.id, key: "pageCount", value: Int64(item.pageCount))
            }
        } else {
            var gallery = item.gallery
            gallery.pageCount = item.pageCount
            cacheGalleries([gallery])
        }
        if fetchGalleryDetail(gid: item.id) == nil { cacheGalleryDetail(item.detail) }
    }
    func fetchGalleryDetail(gid: String) -> GalleryDetail? {
        guard gid.isValidGID else { return nil }
        var entity: GalleryDetail?
        AppUtil.dispatchMainSync {
            entity = fetch(entityType: GalleryDetailMO.self, gid: gid)?.toEntity()
        }
        return entity
    }
    @MainActor private static let launchTags = LaunchTagPreparation()

    @MainActor func prepareLaunchTags() {
        let row = fetch(entityType: AppEnvMO.self)
        Self.launchTags.start(row?.tagTranslator)
    }

    @MainActor func fetchAppEnv() async -> AppEnv {
        let prepared = await Self.launchTags.take()
        // Read the current row after the suspension, never before it.
        return fetchOrCreate(entityType: AppEnvMO.self).toEntity(prepared: prepared)
    }
    @MainActor func fetchSearchPreferences() -> AppEnv.SearchPreferences {
        fetchOrCreate(entityType: AppEnvMO.self).searchPreferences()
    }
    @MainActor func fetchSetting() -> Setting {
        fetchOrCreate(entityType: AppEnvMO.self).setting?.toObject() ?? Setting()
    }
    @MainActor func fetchGalleryState(gid: String) async -> GalleryState? {
        guard gid.isValidGID else { return nil }
        return fetchOrCreate(entityType: GalleryStateMO.self, gid: gid).toEntity()
    }
    func historySnapshot(preloadTags: Bool) async -> [Gallery] {
        let context = PersistenceController.shared.container.newBackgroundContext()
        return await context.perform {
            (try? Self.history(in: context, limit: nil, preloadTags: preloadTags)) ?? []
        }
    }

    struct VisualPage: Sendable {
        let gid: String
        let url: URL

        fileprivate static func accepts(_ url: URL) -> Bool {
            (url.scheme == "https" || url.scheme == "http") && url.host?.isEmpty == false
        }
    }
}

// imageURLs is a JSON object keyed by page number. Only materialize the
// nearest useful URLs, without failing the whole book for one damaged entry.
private struct NearbyPageURLs: DecodableWithConfiguration {
    typealias DecodingConfiguration = (progress: Int, cover: URL?)
    private struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { Int(stringValue) }
        init(stringValue: String) { self.stringValue = stringValue }
        init(intValue: Int) { stringValue = String(intValue) }
    }

    let urls: [URL]

    init(from decoder: Decoder, configuration: DecodingConfiguration) throws {
        let pages = try decoder.container(keyedBy: Key.self)
        let progress = max(1, configuration.progress)
        var seen = Set<URL>()
        if let cover = configuration.cover { seen.insert(cover) }
        var selected = [URL]()
        func include(_ page: Int) {
            guard let url = try? pages.decodeIfPresent(URL.self, forKey: Key(intValue: page)),
                  DatabaseClient.VisualPage.accepts(url), seen.insert(url).inserted else { return }
            selected.append(url)
        }

        // Dense books need only 20 lookups. Never walk a large gap in a
        // sparse or stale map; sort just the remaining known keys instead.
        let limit = 20
        let radius = 24
        include(progress)
        for offset in 1...radius {
            if progress > offset { include(progress - offset) }
            if selected.count == limit { break }
            if progress <= Int.max - offset { include(progress + offset) }
            if selected.count == limit { break }
        }
        if selected.count < limit {
            let rest = pages.allKeys.compactMap(\.intValue).filter {
                $0 > 0 && abs($0 - progress) > radius
            }.sorted { (abs($0 - progress), $0) < (abs($1 - progress), $1) }
            for page in rest {
                include(page)
                if selected.count == limit { break }
            }
        }
        urls = selected
    }
}

extension DatabaseClient {
    func recentVisualPages() async -> [VisualPage] {
        let context = PersistenceController.shared.container.newBackgroundContext()
        return await context.perform {
            (try? Self.recentVisualPages(in: context)) ?? []
        }
    }

    // Only look up URLs from existing history. Never create missing state rows or walk Downloads.
    static func recentVisualPages(in context: NSManagedObjectContext) throws -> [VisualPage] {
        let recent = try history(in: context, limit: 12, preloadTags: false)
        guard !recent.isEmpty else { return [] }
        let request = GalleryStateMO.fetchRequest()
        request.predicate = NSPredicate(format: "gid IN %@ AND imageURLs != nil", recent.map(\.id))
        request.returnsObjectsAsFaults = false
        let states = Dictionary(try context.fetch(request).map { ($0.gid, $0) },
                                uniquingKeysWith: { first, _ in first })
        let decoder = JSONDecoder()
        var seen = Set<String>()
        let groups: [[VisualPage]] = recent.compactMap { gallery in
            guard seen.insert(gallery.id).inserted else { return nil }
            let cover = gallery.coverURL.flatMap { VisualPage.accepts($0) ? $0 : nil }
            var urls = [URL]()
            if let cover { urls.append(cover) }
            if let state = states[gallery.id], let data = state.imageURLs,
               let nearest = try? decoder.decode(
                   NearbyPageURLs.self, from: data, configuration: (Int(state.readingProgress), cover)
               ) {
                urls.append(contentsOf: nearest.urls)
            }
            return urls.map { VisualPage(gid: gallery.id, url: $0) }
        }
        // Give each title a chance before spending the decode budget on older pages.
        return (0..<(groups.map(\.count).max() ?? 0)).flatMap { index in
            groups.compactMap { $0.indices.contains(index) ? $0[index] : nil }
        }
    }

    @MainActor func fetchHistoryGalleries(fetchLimit: Int = 0) -> [Gallery] {
        let context = PersistenceController.shared.container.viewContext
        return (try? Self.history(in: context, limit: fetchLimit, preloadTags: false)) ?? []
    }

    // Run on the owning context's queue. A nil limit is a background history
    // snapshot; zero keeps the unbounded view-context request used by intents.
    static func history(
        in context: NSManagedObjectContext, limit: Int?, preloadTags: Bool
    ) throws -> [Gallery] {
        let request = GalleryMO.fetchRequest()
        request.predicate = NSPredicate(format: "lastOpenDate != nil")
        request.sortDescriptors = [NSSortDescriptor(keyPath: \GalleryMO.lastOpenDate, ascending: false)]
        request.returnsObjectsAsFaults = false
        if let limit { request.fetchLimit = limit } else { request.fetchBatchSize = 250 }
        return try context.fetch(request).map { $0.toEntity(deferringTags: !preloadTags) }
    }
}
// MARK: FetchAccessor
extension DatabaseClient {
    func fetchFilterSynchronously(range: FilterRange) -> Filter {
        if range == .popular, let filter = FilterRange.popularDefault() { return filter }
        var data: Data?
        AppUtil.dispatchMainSync {
            let stored = fetch(entityType: AppEnvMO.self)
            data = switch range {
            case .search: stored?.searchFilter
            case .frontpage, .popular: stored?.globalFilter
            case .watched: stored?.watchedFilter
            }
        }
        let filter: Filter = data?.toObject() ?? Filter()
        return range == .popular ? filter.forPopular : filter
    }
    @MainActor func fetchHistoryKeywords() -> [String] {
        fetchOrCreate(entityType: AppEnvMO.self).historyKeywords?.toObject() ?? []
    }
    @MainActor func fetchQuickSearchWords() -> [QuickSearchWord] {
        fetchOrCreate(entityType: AppEnvMO.self).quickSearchWords?.toObject() ?? []
    }
    @MainActor func fetchGalleryPreviewURLs(gid: String) async -> [Int: URL]? {
        guard gid.isValidGID else { return nil }
        return await fetchGalleryState(gid: gid).map(\.previewURLs)
    }
    @MainActor func fetchGalleryPreviewCache(gid: String) async -> GalleryPreviewCache? {
        guard gid.isValidGID else { return nil }
        let galleryStateMO = fetchOrCreate(entityType: GalleryStateMO.self, gid: gid)
        let previewURLsData = galleryStateMO.previewURLs
        let previewConfigData = galleryStateMO.previewConfig

        return await Task.detached(priority: .userInitiated) {
            let previewURLs: [Int: URL] = previewURLsData?.toObject() ?? [:]
            let previewConfig: PreviewConfig = previewConfigData?.toObject()
                ?? .normal(rows: 4)
            return GalleryPreviewCache(
                previewURLs: previewURLs,
                previewConfig: previewConfig
            )
        }
        .value
    }
}

// MARK: UpdateGallery
extension DatabaseClient {
    @MainActor func updateGallery(gid: String, key: String, value: Any?) {
        guard gid.isValidGID else { return }
        update(
            entityType: GalleryMO.self, gid: gid, createIfNil: true,
            commitChanges: { $0.setValue(value, forKeyPath: key) }
        )
    }
    @MainActor func updateLastOpenDate(gid: String, date: Date = .now, session: Int? = BrowsingSession.recordingID) {
        guard gid.isValidGID, BrowsingSession.canRecord(session) else { return }
        updateGallery(gid: gid, key: "lastOpenDate", value: date)
    }
    static let historyCleared = Notification.Name("EhPanda.historyCleared")

    @MainActor func clearHistoryGalleries() async {
        ReadingLibrary.shared.clearRecents()
        let predicate = NSPredicate(format: "lastOpenDate != nil")
        batchUpdate(entityType: GalleryMO.self, predicate: predicate) { galleryMOs in
            galleryMOs.forEach { galleryMO in
                galleryMO.lastOpenDate = nil
            }
        }
        NotificationCenter.default.post(name: Self.historyCleared, object: nil)
        await SystemSearchIndexService.shared.synchronize(using: fetchSetting(), requiresRemoval: true)
    }
    @MainActor func cacheGalleries(_ galleries: [Gallery]) {
        do {
            try Self.upsertGalleries(galleries, in: PersistenceController.shared.container.viewContext)
            saveContext()
        } catch {
            Logger.error(error)
        }
    }

    @MainActor static func upsertGalleries(_ galleries: [Gallery], in context: NSManagedObjectContext) throws {
        let valid = galleries.filter { $0.id.isValidGID }
        guard !valid.isEmpty else { return }
        guard let entity = NSEntityDescription.entity(forEntityName: "GalleryMO", in: context) else {
            throw AppError.databaseCorrupted("Missing GalleryMO entity.")
        }

        // Keep the materialized-object fast path, but scan the context only once.
        var missing = Set(valid.lazy.map(\.gid))
        var rows = [String: GalleryMO](minimumCapacity: missing.count)
        for case let row as GalleryMO in context.registeredObjects where !row.isFault && !row.isDeleted {
            if missing.remove(row.gid) != nil {
                rows[row.gid] = row
                if missing.isEmpty { break }
            }
        }

        // Resolve all misses before mutating anything: a failed fetch is not an empty result.
        let ids = Array(missing)
        let batchSize = 250
        let request = NSFetchRequest<GalleryMO>()
        request.entity = entity
        request.returnsObjectsAsFaults = false
        for start in stride(from: 0, to: ids.count, by: batchSize) {
            request.predicate = NSPredicate(format: "gid IN %@", Array(ids[start...].prefix(batchSize)))
            for row in try context.fetch(request) where rows[row.gid] == nil {
                rows[row.gid] = row
            }
        }

        // Replay in input order: only the first insert supplies history, nil uploaders never erase a value.
        for gallery in valid {
            let row: GalleryMO
            if let existing = rows[gallery.gid] {
                row = existing
            } else {
                row = GalleryMO(entity: entity, insertInto: context)
                row.gid = gallery.gid
                row.lastOpenDate = gallery.lastOpenDate
                rows[gallery.gid] = row
            }
            row.category = gallery.category.rawValue
            row.coverURL = gallery.coverURL
            row.galleryURL = gallery.galleryURL
            row.pageCount = Int64(gallery.pageCount)
            row.postedDate = gallery.postedDate
            row.rating = gallery.rating
            row.tags = gallery.tags.toData()
            row.title = gallery.title
            row.token = gallery.token
            if let uploader = gallery.uploader { row.uploader = uploader }
        }
    }
}

// MARK: UpdateGalleryDetail
extension DatabaseClient {
    @MainActor func cacheGalleryDetail(_ detail: GalleryDetail) {
        guard detail.gid.isValidGID else { return }
        let storedMO = fetch(
            entityType: GalleryDetailMO.self, gid: detail.gid
        ) { managedObject in
            managedObject?.archiveURL = detail.archiveURL
            managedObject?.category = detail.category.rawValue
            managedObject?.coverURL = detail.coverURL
            managedObject?.isFavorited = detail.isFavorited
            managedObject?.visibility = detail.visibility.toData()
            managedObject?.jpnTitle = detail.jpnTitle
            managedObject?.language = detail.language.rawValue
            managedObject?.favoritedCount = Int64(detail.favoritedCount)
            managedObject?.pageCount = Int64(detail.pageCount)
            managedObject?.parentURL = detail.parentURL
            managedObject?.postedDate = detail.postedDate
            managedObject?.rating = detail.rating
            managedObject?.userRating = detail.userRating
            managedObject?.ratingCount = Int64(detail.ratingCount)
            managedObject?.sizeCount = detail.sizeCount
            managedObject?.sizeType = detail.sizeType
            managedObject?.title = detail.title
            managedObject?.torrentCount = Int64(detail.torrentCount)
            managedObject?.uploader = detail.uploader
        }
        if storedMO == nil {
            detail.toManagedObject(in: PersistenceController.shared.container.viewContext)
        }
        saveContext()
    }
}

// MARK: UpdateGalleryState
extension DatabaseClient {
    @MainActor func updateGalleryState(gid: String, commitChanges: @escaping (GalleryStateMO) -> Void) {
        guard gid.isValidGID else { return }
        update(
            entityType: GalleryStateMO.self, gid: gid, createIfNil: true,
            commitChanges: commitChanges
        )
    }
    @MainActor func updateGalleryState(gid: String, key: String, value: Any?) {
        guard gid.isValidGID else { return }
        updateGalleryState(gid: gid) { stateMO in
            stateMO.setValue(value, forKeyPath: key)
        }
    }
    static let galleryTagsChanged = Notification.Name("EhPanda.galleryTagsChanged")

    @MainActor func updateGalleryTags(gid: String, tags: [GalleryTag]) {
        guard gid.isValidGID else { return }
        updateGalleryState(gid: gid, key: "tags", value: tags.toData())
        NotificationCenter.default.post(name: Self.galleryTagsChanged, object: gid)
    }
    @MainActor func updatePreviewConfig(gid: String, config: PreviewConfig) {
        guard gid.isValidGID else { return }
        updateGalleryState(gid: gid, key: "previewConfig", value: config.toData())
    }
    @MainActor func updateReadingProgress(gid: String, progress: Int) {
        guard gid.isValidGID else { return }
        updateGalleryState(gid: gid, key: "readingProgress", value: Int64(progress))
    }
    @MainActor func updateReadingPositions(_ positions: [String: Int]) {
        guard !positions.isEmpty else { return }
        let rows = batchFetch(
            entityType: GalleryStateMO.self, predicate: NSPredicate(format: "gid IN %@", Array(positions.keys)),
            findBeforeFetch: false
        )
        var missing = positions
        for row in rows {
            guard let page = positions[row.gid] else { continue }
            row.readingProgress = Int64(page)
            missing.removeValue(forKey: row.gid)
        }
        for (id, page) in missing where page > 0 {
            let row = GalleryStateMO(context: PersistenceController.shared.container.viewContext)
            row.gid = id
            row.readingProgress = Int64(page)
        }
        saveContext()
    }
    @MainActor func updateComments(gid: String, comments: [GalleryComment]) {
        guard gid.isValidGID else { return }
        updateGalleryState(gid: gid, key: "comments", value: comments.toData())
    }

    @MainActor func removeImageURLs(gid: String) {
        guard gid.isValidGID else { return }
        updateGalleryState(gid: gid) { galleryStateMO in
            galleryStateMO.imageURLs = nil
            galleryStateMO.previewURLs = nil
            galleryStateMO.thumbnailURLs = nil
            galleryStateMO.originalImageURLs = nil
        }
    }
    @MainActor func removeImageURLs() {
        batchUpdate(entityType: GalleryStateMO.self) { galleryStateMOs in
            galleryStateMOs.forEach { galleryStateMO in
                galleryStateMO.imageURLs = nil
                galleryStateMO.previewURLs = nil
                galleryStateMO.thumbnailURLs = nil
                galleryStateMO.originalImageURLs = nil
            }
        }
    }
    private static var hasImageURLs: NSPredicate {
        NSPredicate(format: "imageURLs != nil OR previewURLs != nil OR thumbnailURLs != nil OR originalImageURLs != nil")
    }

    // Main-context saves can refresh reader links even without a new history date (private mode).
    @MainActor private final class LinkRefreshes {
        private(set) var ids = Set<String>()

        func record(_ notification: Notification) {
            for key in [NSInsertedObjectsKey, NSUpdatedObjectsKey] {
                guard let objects = notification.userInfo?[key] as? Set<NSManagedObject> else { continue }
                for case let state as GalleryStateMO in objects {
                    if state.imageURLs != nil || state.previewURLs != nil
                        || state.thumbnailURLs != nil || state.originalImageURLs != nil {
                        ids.insert(state.gid)
                    }
                }
            }
        }
    }

    @MainActor func removeExpiredImageURLs(before cutoff: Date = Date.now.addingTimeInterval(-.oneWeek)) async {
        let container = PersistenceController.shared.container
        let context = container.viewContext
        guard !context.hasChanges else { return }

        let touched = LinkRefreshes()
        let observer = NotificationCenter.default.addObserver(
            forName: NSManagedObjectContext.didSaveObjectsNotification, object: context, queue: nil
        ) { notification in
            MainActor.assumeIsolated { touched.record(notification) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        // Prefer a bounded date-index lookup when most links are recent. With a long
        // history, switch to the remaining linked states rather than enumerating it.
        let batchSize = 250
        let reader = container.newBackgroundContext()
        let ids: [String] = await reader.perform {
            let probe = NSFetchRequest<NSDictionary>(entityName: "GalleryMO")
            probe.resultType = .dictionaryResultType
            probe.propertiesToFetch = ["gid"]
            probe.predicate = NSPredicate(format: "lastOpenDate < %@", cutoff as NSDate)
            probe.sortDescriptors = [NSSortDescriptor(key: "lastOpenDate", ascending: true)]
            probe.fetchLimit = 4 * batchSize + 1
            guard let rows = try? reader.fetch(probe) else { return [] }
            if rows.count < probe.fetchLimit {
                return rows.compactMap { $0["gid"] as? String }
            }
            let request = NSFetchRequest<NSDictionary>(entityName: "GalleryStateMO")
            request.resultType = .dictionaryResultType
            request.propertiesToFetch = ["gid"]
            request.predicate = Self.hasImageURLs
            return (try? reader.fetch(request).compactMap { $0["gid"] as? String }) ?? []
        }
        let history = NSFetchRequest<NSDictionary>(entityName: "GalleryMO")
        history.resultType = .dictionaryResultType
        history.propertiesToFetch = ["gid"]
        let expired = NSPredicate(format: "lastOpenDate < %@", cutoff as NSDate)
        let links = Self.hasImageURLs
        for start in stride(from: 0, to: ids.count, by: batchSize) {
            if start > 0 { await Task.yield() }
            // Never commit another operation's pending edits. The next launch can retry.
            guard !context.hasChanges else { return }
            let batch = ids[start...].prefix(batchSize).filter { !touched.ids.contains($0) }
            guard !batch.isEmpty else { continue }
            history.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                expired, NSPredicate(format: "gid IN %@", batch)
            ])
            guard let rows = try? context.fetch(history), !rows.isEmpty else { continue }
            let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                links, NSPredicate(format: "gid IN %@", rows.compactMap { $0["gid"] as? String })
            ])
            batchUpdate(entityType: GalleryStateMO.self, predicate: predicate) { states in
                for row in states {
                    row.imageURLs = nil
                    row.previewURLs = nil
                    row.thumbnailURLs = nil
                    row.originalImageURLs = nil
                }
            }
        }
    }
    @MainActor func updateThumbnailURLs(gid: String, thumbnailURLs: [Int: URL]) {
        guard gid.isValidGID else { return }
        updateGalleryState(gid: gid) { galleryStateMO in
            update(gid: gid, storedData: &galleryStateMO.thumbnailURLs, new: thumbnailURLs)
        }
    }
    @MainActor func updateImageURLs(gid: String, imageURLs: [Int: URL], originalImageURLs: [Int: URL]) {
        guard gid.isValidGID else { return }
        updateGalleryState(gid: gid) { galleryStateMO in
            update(gid: gid, storedData: &galleryStateMO.imageURLs, new: imageURLs)
            update(gid: gid, storedData: &galleryStateMO.originalImageURLs, new: originalImageURLs)
        }
    }
    func updatePreviewURLs(gid: String, previewURLs: [Int: URL]) async {
        guard gid.isValidGID else { return }
        await previewURLUpdateCoordinator.update(
            gid: gid,
            previewURLs: previewURLs,
            readStoredData: {
                fetchOrCreate(
                    entityType: GalleryStateMO.self,
                    gid: gid
                ).previewURLs
            },
            writeStoredData: { data in
                updateGalleryState(gid: gid) { galleryStateMO in
                    galleryStateMO.previewURLs = data
                }
            }
        )
    }

    private func update<T: Codable>(
        gid: String, storedData: inout Data?, new: [Int: T]
    ) {
        guard !new.isEmpty, gid.isValidGID else { return }

        if let storedDictionary = storedData?.toObject() as [Int: T]? {
            storedData = storedDictionary.merging(
                new, uniquingKeysWith: { _, new in new }
            ).toData()
        } else {
            storedData = new.toData()
        }
    }
}

// MARK: UpdateAppEnv
extension DatabaseClient {
    @MainActor func updateAppEnv(key: String, value: Any?) {
        update(
            entityType: AppEnvMO.self, createIfNil: true,
            commitChanges: { $0.setValue(value, forKeyPath: key) }
        )
    }
    @MainActor func updateSetting(from before: Setting, to after: Setting) async {
        let current = fetchSetting()
        let updated = SettingChange(before: before, after: after).applying(to: current)
        guard updated != current, let data = updated.toData() else { return }
        updateAppEnv(key: "setting", value: data)
        let change = SettingChange(before: current, after: updated)
        AppIntentPreferences.update(using: updated)
        NotificationCenter.default.post(name: SettingChange.didSave, object: change)
        if current.visualUploadHost != updated.visualUploadHost {
            await VisualUploadCache.shared.clear()
        }
        if current.enablesVisualSearch != updated.enablesVisualSearch {
            if updated.enablesVisualSearch {
                await GalleryVisualSearchService.shared.refreshIndex()
            } else {
                await VisualCoverIndex.shared.clear()
            }
        }
        if change.affectsSystemSearch {
            // Spotlight can retain covers from a previous launch, before we have a snapshot.
            await SystemSearchIndexService.shared.synchronizeCurrent(
                using: self,
                requiresRemoval: current.displaysCoversInSystemSearch && !updated.displaysCoversInSystemSearch
            )
        }
    }
    @MainActor func updateFilter(_ filter: Filter, range: FilterRange) {
        let previous = fetchFilterSynchronously(range: range)
        guard filter.isValid, filter != previous else { return }
        defer {
            let change = DefaultFilterChange(range: range, filter: filter)
            NotificationCenter.default.post(name: FilterRange.didChange, object: change)
        }
        let key: String
        switch range {
        case .search:
            key = "searchFilter"
        case .frontpage:
            FilterRange.preservePopular(previous)
            key = "globalFilter"
        case .popular:
            FilterRange.savePopular(filter)
            return
        case .watched:
            key = "watchedFilter"
        }
        updateAppEnv(key: key, value: filter.toData())
    }
    @MainActor func updateTagTranslator(_ tagTranslator: TagTranslator) {
        guard let data = tagTranslator.toData() else { return }
        updateAppEnv(key: "tagTranslator", value: data)
        NotificationCenter.default.post(name: TagTranslator.didChange, object: tagTranslator)
    }
    @MainActor func updateUser(_ user: User) {
        updateAppEnv(key: "user", value: user.toData())
    }
    @MainActor func changeSearchHistory(_ change: SearchHistoryChange) {
        let current = fetchHistoryKeywords()
        let updated = change.applying(to: current)
        guard current != updated, let data = updated.toData() else { return }
        updateAppEnv(key: "historyKeywords", value: data)
        NotificationCenter.default.post(name: SearchHistoryChange.didChange, object: updated)
    }
    @MainActor func changeQuickSearchWords(_ change: QuickSearchChange) {
        let row = fetchOrCreate(entityType: AppEnvMO.self)
        guard row.applyQuickSearchChange(change) else { return }
        saveContext()
    }

    // Update User
    @MainActor func updateUserProperty(_ commitChanges: @escaping (inout User) -> Void) {
        var user: User = fetchOrCreate(entityType: AppEnvMO.self).user?.toObject() ?? User()
        commitChanges(&user)
        updateUser(user)
    }
    @MainActor func updateGreeting(_ greeting: Greeting) {
        updateUserProperty { user in
            user.greeting = greeting
        }
    }
    @MainActor func updateGalleryFunds(galleryPoints: String, credits: String) {
        updateUserProperty { user in
            user.credits = credits
            user.galleryPoints = galleryPoints
        }
    }
}

// MARK: API
enum DatabaseClientKey: DependencyKey {
    static let liveValue = DatabaseClient.live
    static let previewValue = DatabaseClient.noop
    static let testValue = DatabaseClient.unimplemented
}

extension DependencyValues {
    var databaseClient: DatabaseClient {
        get { self[DatabaseClientKey.self] }
        set { self[DatabaseClientKey.self] = newValue }
    }
}

// MARK: Test
extension DatabaseClient {
    static let noop: Self = .init(
        prepareDatabase: { .success(()) },
        dropDatabase: { .success(()) },
        saveContext: {},
        materializedObjects: { _, _ in .init() }
    )

    static func placeholder<Result>() -> Result { fatalError() }

    static let unimplemented: Self = .init(
        prepareDatabase: IssueReporting.unimplemented(placeholder: placeholder()),
        dropDatabase: IssueReporting.unimplemented(placeholder: placeholder()),
        saveContext: IssueReporting.unimplemented(placeholder: placeholder()),
        materializedObjects: IssueReporting.unimplemented(placeholder: placeholder())
    )
}
