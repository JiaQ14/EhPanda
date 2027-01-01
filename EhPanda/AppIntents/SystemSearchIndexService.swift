//
//  SystemSearchIndexService.swift
//  EhPanda
//

import CoreSpotlight
import Foundation

struct SystemSearchIndexClient: @unchecked Sendable {
    let isAvailable: () -> Bool
    let deleteGalleryItems: () async throws -> Void
    let indexItems: ([CSSearchableItem]) async throws -> Void

    static func live(index: CSSearchableIndex) -> Self {
        .init(
            isAvailable: CSSearchableIndex.isIndexingAvailable,
            deleteGalleryItems: {
                try await index.deleteSearchableItems(
                    withDomainIdentifiers: [GalleryEntity.spotlightDomainIdentifier]
                )
            },
            indexItems: { try await index.indexSearchableItems($0) }
        )
    }
}

actor SystemSearchIndexService {
    static let shared = SystemSearchIndexService()

    private struct GallerySnapshot: Equatable {
        let id: String
        let title: String
        let uploader: String
        let pageCount: Int
        let coverURL: URL?
        let coverRevision: String?

        init(entity: GalleryEntity, includesCover: Bool) {
            id = entity.id
            title = entity.title
            uploader = entity.uploader
            pageCount = entity.pageCount
            coverURL = includesCover && entity.coverURL?.isFileURL == true
                ? entity.coverURL
                : nil
            coverRevision = coverURL == nil ? nil : entity.coverRevision
        }
    }

    private enum Snapshot: Equatable {
        case disabled
        case enabled(includesCover: Bool, galleries: [GallerySnapshot])
    }

    private let entityProvider: @Sendable (_ includesCover: Bool) async -> [GalleryEntity]
    private let indexClient: SystemSearchIndexClient

    private var pendingSetting: Setting?
    private var needsRemoval = false
    private var workerTask: Task<Void, Never>?
    private var lastSnapshot: Snapshot?

    init(
        galleryService: IntentGalleryService = .shared,
        index: CSSearchableIndex = .default()
    ) {
        entityProvider = { includesCover in
            await galleryService.systemSearchEntities(includesCover: includesCover)
        }
        indexClient = .live(index: index)
    }

    init(
        entityProvider: @escaping @Sendable (_ includesCover: Bool) async -> [GalleryEntity],
        indexClient: SystemSearchIndexClient
    ) {
        self.entityProvider = entityProvider
        self.indexClient = indexClient
    }

    func synchronizeCurrent(using database: DatabaseClient, requiresRemoval: Bool = false) async {
        let setting = await database.fetchSetting()
        await synchronize(using: setting, requiresRemoval: requiresRemoval)
    }

    func synchronize(using setting: Setting, requiresRemoval: Bool = false) async {
        pendingSetting = setting
        // Coalesce refreshes, but never overwrite a queued withdrawal.
        if requiresRemoval || !setting.enablesSystemContentSearch { needsRemoval = true }

        if let workerTask {
            await workerTask.value
            return
        }

        let task = Task { [weak self] in
            guard let self else { return }
            await self.processPendingSettings()
        }
        workerTask = task
        await task.value
    }

    private func processPendingSettings() async {
        while let setting = pendingSetting {
            pendingSetting = nil
            await synchronizeLatest(using: setting)
        }
        workerTask = nil
    }

    private func synchronizeLatest(using setting: Setting) async {
        if case .enabled(includesCover: true, _) = lastSnapshot, !setting.displaysCoversInSystemSearch {
            needsRemoval = true
        }
        guard indexClient.isAvailable() else {
            Logger.error("Spotlight indexing is unavailable on this device.")
            return
        }

        // Explicit removal must still work in private mode. Never publish new
        // items until recording resumes, even if a normal refresh is queued.
        if needsRemoval {
            needsRemoval = false
            do {
                try await removeIndexedItems()
            } catch {
                // Retry at the next sync, not in a busy loop.
                needsRemoval = true
                Logger.error("Unable to remove Spotlight gallery items: \(error)")
                return
            }
            guard setting.enablesSystemContentSearch, pendingSetting == nil else { return }
        }

        guard let session = BrowsingSession.recordingID else { return }
        let includesCover = setting.displaysCoversInSystemSearch
        let entities = await entityProvider(includesCover)
        guard pendingSetting == nil, BrowsingSession.canRecord(session) else { return }

        var seen = Set<String>()
        let uniqueEntities = entities
            .filter { seen.insert($0.id).inserted }
            .sorted { $0.id < $1.id }
        let snapshot = Snapshot.enabled(
            includesCover: includesCover,
            galleries: uniqueEntities.map {
                GallerySnapshot(entity: $0, includesCover: includesCover)
            }
        )
        guard snapshot != lastSnapshot else { return }

        do {
            try await removeIndexedItems()
            guard pendingSetting == nil, BrowsingSession.canRecord(session) else { return }
            if !uniqueEntities.isEmpty {
                // An interrupted write may already have published some items.
                lastSnapshot = nil
                try await indexClient.indexItems(uniqueEntities.map {
                    $0.searchableItem(includesCover: includesCover)
                })
            }
            lastSnapshot = snapshot
            Logger.info("Spotlight indexed \(uniqueEntities.count) galleries.")
        } catch {
            Logger.error("Unable to synchronize Spotlight index: \(error)")
        }
    }

    private func removeIndexedItems() async throws {
        guard lastSnapshot != .disabled else { return }
        // Do not trust the previous snapshot if deletion partially succeeds.
        lastSnapshot = nil
        try await indexClient.deleteGalleryItems()
        lastSnapshot = .disabled
    }
}
