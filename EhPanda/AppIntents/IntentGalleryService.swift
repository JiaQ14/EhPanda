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
        let covers = GalleryCacheItem.CoverFile.snapshots(files)
        return items.map { item in
            var entity = GalleryEntity(gallery: item.gallery)
            if let cover = covers[item.id] {
                entity.coverURL = cover.url
                entity.coverRevision = cover.revision
            }
            return entity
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
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedQuery.isEmpty else { return await recentEntities(limit: limit) }

        let recent = await recentEntities(limit: 0)
        let cached = await cachedEntities()
        return Self.merging(primary: recent, cached: cached)
            .filter { $0.matches(normalizedQuery) }
            .prefix(limit)
            .map { $0 }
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
