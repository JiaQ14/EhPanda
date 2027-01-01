//
//  IntentGalleryService.swift
//  EhPanda
//

import Foundation

final class IntentGalleryService: @unchecked Sendable {
    static let shared = IntentGalleryService()

    private let databaseClient: DatabaseClient
    private let cacheClient: CacheClient

    init(
        databaseClient: DatabaseClient = .live,
        cacheClient: CacheClient = .live
    ) {
        self.databaseClient = databaseClient
        self.cacheClient = cacheClient
    }

    func entity(gid: String) async -> GalleryEntity? {
        let gallery = databaseClient.fetchGallery(gid: gid)
        let cachedItem = await cacheClient.item(gid)
        guard let source = gallery ?? cachedItem?.gallery else { return nil }

        var entity = GalleryEntity(gallery: source)
        if let coverFileURL = cachedItem?.coverFileURL {
            entity.coverURL = coverFileURL
        }
        return entity
    }

    func recentEntities(limit: Int = 10) async -> [GalleryEntity] {
        let galleries = await MainActor.run {
            databaseClient.fetchHistoryGalleries(fetchLimit: limit)
        }
        return galleries.map(GalleryEntity.init)
    }

    func cachedEntities(includesCover: Bool = true) async -> [GalleryEntity] {
        let items = await cacheClient.items()
        var files = [String: GalleryCacheItem.CoverFile]()
        if includesCover {
            for item in items { files[item.id] = item.coverFile }
        }
        var entities = items.map { GalleryEntity(gallery: $0.gallery) }
        Self.attachCovers(files, to: &entities)
        return entities
    }

    private static func attachCovers(
        _ files: [String: GalleryCacheItem.CoverFile], to entities: inout [GalleryEntity]
    ) {
        guard !files.isEmpty else { return }
        let covers = GalleryCacheItem.CoverFile.snapshots(files)
        for index in entities.indices {
            guard let cover = covers[entities[index].id] else { continue }
            entities[index].coverURL = cover.url
            entities[index].coverRevision = cover.revision
        }
    }

    func visualLibrary() async -> [GalleryCacheItem] {
        await cacheClient.items().filter(\.isLibraryBook)
    }

    func systemSearchEntities(recentLimit: Int = 100, includesCover: Bool) async -> [GalleryEntity] {
        let recent = await recentEntities(limit: recentLimit)
        let cached = await cachedEntities(includesCover: includesCover)
        return Self.merging(primary: recent, cached: cached)
    }

    func localEntities(matching query: String, limit: Int = 20) async -> [GalleryEntity] {
        guard limit >= 0, !Task.isCancelled else { return [] }
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedQuery.isEmpty else { return await recentEntities(limit: limit) }
        guard limit > 0 else { return [] }
        let recent = await recentEntities(limit: 0)
        return await localMatches(normalizedQuery, limit: limit, recent: recent)
    }

    func localMatches(_ query: String, limit: Int, recent: [GalleryEntity]) async -> [GalleryEntity] {
        guard limit > 0, !Task.isCancelled else { return [] }
        var seen = Set<String>()
        var matches = [GalleryEntity]()
        // Recent metadata wins even when only the older downloaded title matches.
        for entity in recent {
            guard !Task.isCancelled else { return [] }
            guard seen.insert(entity.id).inserted, entity.matches(query) else { continue }
            matches.append(entity)
            if matches.count == limit { break }
        }
        let recentMatchIDs = Set(matches.map(\.id))
        var files = [String: GalleryCacheItem.CoverFile]()
        for item in await cacheClient.items() {
            guard !Task.isCancelled else { return [] }
            if recentMatchIDs.contains(item.id) {
                files[item.id] = item.coverFile
            } else if matches.count < limit, seen.insert(item.id).inserted {
                let entity = GalleryEntity(gallery: item.gallery)
                guard entity.matches(query) else { continue }
                matches.append(entity)
                files[item.id] = item.coverFile
            }
            if recentMatchIDs.isEmpty && matches.count == limit { break }
        }
        Self.attachCovers(files, to: &matches)
        return matches
    }

    func readingProgress(gid: String) async -> Int? {
        guard let gallery = databaseClient.fetchGallery(gid: gid) else { return nil }
        let page = await databaseClient.fetchGalleryState(gid: gid)?.readingProgress ?? 0
        return ReadingRecord(page: page).startPage(total: gallery.pageCount)
    }

    @MainActor func nextRead() async -> GalleryEntity? {
        // A foreground shortcut can arrive before the persistent store opens.
        for _ in 0..<100 {
            if ReadingLibrary.shared.ready { break }
            guard !Task.isCancelled else { return nil }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return ReadingLibrary.shared.continueReading(limit: 1).first.map(GalleryEntity.init)
    }

    func refreshCacheLibrary() async throws -> Int {
        guard await cacheClient.refresh() else { throw CocoaError(.fileReadUnknown) }
        return await cacheClient.items().count
    }

    static func merging(
        primary: [GalleryEntity],
        cached: [GalleryEntity]
    ) -> [GalleryEntity] {
        var cachedByID = [String: GalleryEntity]()
        cached.forEach { cachedByID[$0.id] = $0 }

        var seen = Set<String>()
        var entities = primary.compactMap { entity -> GalleryEntity? in
            guard seen.insert(entity.id).inserted else { return nil }
            guard let cachedEntity = cachedByID[entity.id],
                  cachedEntity.coverURL?.isFileURL == true
            else { return entity }
            var merged = entity
            merged.coverURL = cachedEntity.coverURL
            merged.coverRevision = cachedEntity.coverRevision
            return merged
        }
        entities.append(contentsOf: cached.filter { seen.insert($0.id).inserted })
        return entities
    }
}
