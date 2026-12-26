//
//  ReadingLibrary.swift
//  EhPanda
//

import CoreData
import Observation
import os

enum ReadingStatus: String, CaseIterable {
    case unread, reading, finished
}

struct ReadingRecord: Equatable {
    struct Metadata: Codable, Equatable, Sendable {
        var lastRead: Date?
        var hidden = false
        var bookmarks = Set<Int>()
    }

    var page = 0
    var metadata = Metadata()

    func status(total: Int) -> ReadingStatus {
        guard page > 0 else { return .unread }
        return total > 0 && page >= total ? .finished : .reading
    }

    func startPage(total: Int) -> Int {
        status(total: total) == .reading ? page : 1
    }

    func fraction(total: Int) -> Double {
        guard total > 0 else { return 0 }
        return min(1, Double(max(0, page)) / Double(total))
    }

    mutating func visit(_ requested: Int, total: Int, at date: Date) {
        guard total > 0 else { return }
        page = min(max(1, requested), total)
        metadata.lastRead = date
        metadata.hidden = false
    }

    mutating func mark(finished: Bool, total: Int) {
        page = finished ? max(0, total) : 0
        metadata.hidden = true
    }

    mutating func toggleBookmark(_ index: Int, total: Int) {
        guard index > 0, index <= total else { return }
        if !metadata.bookmarks.insert(index).inserted { metadata.bookmarks.remove(index) }
    }
}

// Keep page numbers in the original Core Data store. Only new, additive data
// lives in the sidecar so switching back to a 2.x build remains safe.
@MainActor @Observable
final class ReadingLibrary {
    static let shared = ReadingLibrary()
    @ObservationIgnored private var storage = [String: ReadingRecord]()
    private var replacementRevision = 0
    var records: [String: ReadingRecord] {
        access(keyPath: \.records)
        return storage
    }
    private(set) var ready = false
    private(set) var downloaded = Set<String>()
    private(set) var recentsVersion = 0
    @ObservationIgnored private var shelfCache: [Gallery]?
    private let loadGalleries: @MainActor ([String]) -> [Gallery]
    private let savePage: @MainActor (String, Int) -> Void
    private let savePages: @MainActor ([String: Int]) -> Void
    private(set) var saveFailed = false
    private let file: URL?
    private let writer = DispatchQueue(label: "dev.ehpanda.reading-metadata", qos: .utility)
    private typealias PendingWrite = OSAllocatedUnfairLock<[String: ReadingRecord]?>
    @ObservationIgnored private var pendingWrite: PendingWrite?
    private var canSave = false
    @ObservationIgnored private var readers = [String: UUID]()

    func claim(_ id: String, owner: UUID) { readers[id] = owner }
    func owns(_ id: String, owner: UUID) -> Bool { readers[id] == owner }
    func release(_ id: String, owner: UUID) {
        if owns(id, owner: owner) { readers[id] = nil }
    }
    private var lastSavedID: String?
    private var lastSavedDate = Date.distantPast

    typealias Metadata = [String: ReadingRecord.Metadata]

    init(
        file: URL? = FileUtil.url(for: .applicationSupportDirectory)?.appendingPathComponent("ReadingMetadata-v1.json"),
        loadGalleries: @escaping @MainActor ([String]) -> [Gallery] = { DatabaseClient.live.galleries(withIDs: $0) },
        savePage: @escaping @MainActor (String, Int) -> Void = {
            DatabaseClient.live.updateReadingProgress(gid: $0, progress: $1)
        },
        savePages: @escaping @MainActor ([String: Int]) -> Void = {
            DatabaseClient.live.updateReadingPositions($0)
        }
    ) {
        self.file = file
        self.loadGalleries = loadGalleries
        self.savePage = savePage
        self.savePages = savePages
    }

    nonisolated static func merge(
        pages: [String: Int], history: [String: Date], metadata: Metadata
    ) -> [String: ReadingRecord] {
        var result = metadata.mapValues { ReadingRecord(metadata: $0) }
        for (id, page) in pages where page > 0 {
            // Only legacy entries with both progress and visible history may
            // appear on Home. Never infer a new read from a detail visit.
            let details = metadata[id] ?? .init(lastRead: history[id], hidden: history[id] == nil)
            result[id] = ReadingRecord(page: page, metadata: details)
        }
        return result
    }

    func prepare(context: NSManagedObjectContext, reset: Bool = false) async {
        ready = false
        canSave = false
        pendingWrite = nil
        async let positions = context.perform { try Self.loadPositions(context: context) }
        let metadata = await readMetadata(reset: reset)
        do {
            let pages = try await positions
            let loaded = try await context.perform {
                try Self.loadRecords(context: context, pages: pages, metadata: metadata)
            }
            replaceRecords(loaded)
            canSave = metadata != nil
            saveFailed = !canSave
            if reset || storage.count != metadata?.count { persist() }
        } catch {
            replaceRecords([:])
            saveFailed = true
            Logger.error(error)
        }
        lastSavedID = nil
        ready = true
        refreshRecents()
    }

    // Serialize reads with pending writes, including when rebuilding the database.
    private func readMetadata(reset: Bool) async -> Metadata? {
        guard let file else { return nil }
        return await withCheckedContinuation { continuation in
            // Preparing the app waits for this read. Keep routine saves at utility QoS.
            writer.async(qos: .userInitiated, flags: .enforceQoS) {
                do {
                    if reset || !FileManager.default.fileExists(atPath: file.path) {
                        continuation.resume(returning: [:])
                    } else {
                        let decoded = try JSONDecoder().decode(Metadata.self, from: Data(contentsOf: file))
                        continuation.resume(returning: decoded)
                    }
                } catch {
                    Logger.error(error)
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private nonisolated static func loadPositions(context: NSManagedObjectContext) throws -> [String: Int] {
        let pages = NSFetchRequest<NSDictionary>(entityName: "GalleryStateMO")
        pages.resultType = .dictionaryResultType
        pages.propertiesToFetch = ["gid", "readingProgress"]
        pages.predicate = NSPredicate(format: "readingProgress > 0")
        var positions = [String: Int]()
        for row in try context.fetch(pages) {
            if let id = row["gid"] as? String, let page = row["readingProgress"] as? Int {
                positions[id] = page
            }
        }
        return positions
    }

    private nonisolated static func loadRecords(
        context: NSManagedObjectContext, pages: [String: Int], metadata: Metadata?
    ) throws -> [String: ReadingRecord] {
        // If the file could not be decoded, don't infer recents from browsing history.
        guard let metadata else { return merge(pages: pages, history: [:], metadata: [:]) }
        let missing = pages.keys.filter { metadata[$0] == nil }
        guard !missing.isEmpty else { return merge(pages: pages, history: [:], metadata: metadata) }

        let dates = NSFetchRequest<NSDictionary>(entityName: "GalleryMO")
        dates.resultType = .dictionaryResultType
        dates.propertiesToFetch = ["gid", "lastOpenDate"]
        dates.predicate = NSPredicate(format: "lastOpenDate != nil")
        var history = [String: Date]()
        func collectDates() throws {
            for row in try context.fetch(dates) {
                if let id = row["gid"] as? String { history[id] = row["lastOpenDate"] as? Date }
            }
        }
        // One old progress entry should not materialize a whole library. Conversely,
        // with a mostly empty history, prefer one small fetch over many IN batches.
        let batch = 256
        if missing.count > batch, try context.count(for: dates) <= missing.count * 2 {
            try collectDates()
        } else {
            for start in stride(from: 0, to: missing.count, by: batch) {
                let ids = Array(missing[start...].prefix(batch))
                dates.predicate = NSPredicate(format: "gid IN %@ AND lastOpenDate != nil", ids)
                try collectDates()
            }
        }
        return merge(pages: pages, history: history, metadata: metadata)
    }

    // Observation keys include the captured subscript argument. Even a book
    // without a record can subscribe, without retaining a per-book model.
    private subscript(id: String) -> ReadingRecord { storage[id] ?? .init() }

    func record(_ id: String) -> ReadingRecord {
        _ = replacementRevision
        access(keyPath: \ReadingLibrary.[id])
        return self[id]
    }

    private func replaceRecords(_ next: [String: ReadingRecord]) {
        withMutation(keyPath: \.records) {
            storage = next
            replacementRevision &+= 1
        }
    }

    private func setRecord(_ id: String, _ value: ReadingRecord, saving: Bool = false) {
        withMutation(keyPath: \.records) {
            withMutation(keyPath: \ReadingLibrary.[id]) {
                if saving {
                    updateAndPersist(id, value)
                } else {
                    storage[id] = value
                }
            }
        }
    }

    func updateDownloads(_ ids: Set<String>) {
        if downloaded != ids { downloaded = ids }
    }

    // All scenes observe the same ordering, independently of when they last displayed Home.
    var recentShelf: [Gallery] {
        _ = recentsVersion
        if let shelfCache { return shelfCache }
        let books = continueReading(limit: 12)
        shelfCache = books
        return books
    }

    private func refreshRecents() {
        shelfCache = nil
        recentsVersion &+= 1
    }

    private struct Recent {
        let id: String
        let date: TimeInterval

        init?(_ id: String, _ record: ReadingRecord) {
            guard record.page > 0, !record.metadata.hidden, let date = record.metadata.lastRead else { return nil }
            self.id = id
            self.date = date.timeIntervalSinceReferenceDate
        }

        func precedes(_ other: Recent) -> Bool {
            date == other.date ? id < other.id : date > other.date
        }
    }

    // Keep a few batches in order. Once full, most records need just one comparison.
    private static func newest(_ records: [String: ReadingRecord], count: Int) -> [Recent] {
        var batch = [Recent]()
        batch.reserveCapacity(count)
        for (id, record) in records {
            guard let item = Recent(id, record) else { continue }
            if batch.count == count {
                guard item.precedes(batch[count - 1]) else { continue }
                batch.removeLast()
            }
            let index = batch.firstIndex { item.precedes($0) } ?? batch.endIndex
            batch.insert(item, at: index)
        }
        return batch
    }

    func continueReading(limit: Int? = nil) -> [Gallery] {
        var result = [Gallery]()
        func appendBatch(_ ids: [String]) -> Bool {
            let books = loadGalleries(ids)
            guard !books.isEmpty else { return false }
            // Restore request order without copying each entire gallery into a dictionary.
            var byID = [String: Int](minimumCapacity: books.count)
            for index in books.indices where byID[books[index].id] == nil {
                byID[books[index].id] = index
            }
            let current = records
            for id in ids {
                guard let index = byID[id] else { continue }
                let gallery = books[index]
                guard gallery.pageCount > 0, current[id]?.status(total: gallery.pageCount) == .reading else { continue }
                result.append(gallery)
                if let limit, result.count >= limit { return true }
            }
            return false
        }

        let snapshot = records
        let batchSize = limit == nil ? 400 : 32
        var cutoff: Recent?
        if let limit, limit <= batchSize, snapshot.count > batchSize {
            // Look ahead in memory only. Keep the original database fetch boundaries.
            let capacity = batchSize * 4
            let newest = Self.newest(snapshot, count: capacity)
            for start in stride(from: 0, to: newest.count, by: batchSize) {
                if appendBatch(newest[start...].prefix(batchSize).map(\.id)) { return result }
            }
            guard newest.count == capacity else { return result }
            cutoff = newest.last
        }

        // Finished or missing galleries can exhaust the lookahead. Sort the remaining
        // candidates once, without rescanning the history for each subsequent batch.
        var candidates = [Recent]()
        candidates.reserveCapacity(snapshot.count)
        for (id, record) in snapshot {
            guard let item = Recent(id, record) else { continue }
            if let cutoff, !cutoff.precedes(item) { continue }
            candidates.append(item)
        }
        candidates.sort { $0.precedes($1) }
        for start in stride(from: 0, to: candidates.count, by: batchSize) {
            if appendBatch(candidates[start...].prefix(batchSize).map(\.id)) { break }
        }
        return result
    }

    func beginReading(_ gallery: Gallery, requestedPage: Int?, owner: UUID) {
        guard ready, gallery.id.isValidGID, gallery.pageCount > 0 else { return }
        let id = gallery.id
        claim(id, owner: owner)
        guard gallery.pageCount > 1 else { return }
        let saved = self[id]
        let page = requestedPage ?? saved.startPage(total: gallery.pageCount)
        // A jump to the last page isn't a completed read until the image has been visible.
        let position = page >= gallery.pageCount ? saved.startPage(total: gallery.pageCount) : page
        visit(id, page: position, total: gallery.pageCount, owner: owner, entering: true)
    }

    func visit(_ id: String, page: Int, total: Int, owner: UUID, entering: Bool = false) {
        guard BrowsingSession.recordingID != nil, ready, id.isValidGID, total > 0,
              owns(id, owner: owner) else { return }
        let now = Date.now
        var value = self[id]
        let oldStatus = value.status(total: total)
        let wasHidden = value.metadata.hidden
        value.visit(page, total: total, at: now)
        if value.page != storage[id]?.page {
            savePage(id, value.page)
        }
        let reordered = entering || wasHidden || id != lastSavedID || oldStatus != value.status(total: total)
        if reordered || now.timeIntervalSince(lastSavedDate) > 60 {
            setRecord(id, value, saving: true)
            lastSavedID = id
            lastSavedDate = now
        } else {
            setRecord(id, value)
        }
        if reordered { refreshRecents() }
    }

    func mark(_ galleries: [Gallery], finished: Bool) {
        guard ready else { return }
        var updates = [String: Int]()
        for gallery in galleries where gallery.id.isValidGID && gallery.pageCount > 0 {
            var value = self[gallery.id]
            value.mark(finished: finished, total: gallery.pageCount)
            setRecord(gallery.id, value)
            updates[gallery.id] = value.page
        }
        savePages(updates)
        refreshRecents()
        persist()
    }

    func hide(_ id: String) {
        hide([id])
    }

    func hide(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        for id in ids {
            guard var value = storage[id], !value.metadata.hidden else { continue }
            value.metadata.hidden = true
            setRecord(id, value)
        }
        refreshRecents()
        persist()
    }

    func clearRecents() {
        replaceRecords(storage.mapValues { record in
            var cleared = record
            cleared.metadata.lastRead = nil
            cleared.metadata.hidden = true
            return cleared
        })
        refreshRecents()
        persist()
    }

    func toggleBookmark(_ id: String, page: Int, total: Int) {
        guard ready, canSave, id.isValidGID else { return }
        var value = self[id]
        value.toggleBookmark(page, total: total)
        setRecord(id, value, saving: true)
    }

    private func updateAndPersist(_ id: String, _ value: ReadingRecord) {
        // Keep observation callbacks outside the lock. Release the pending
        // snapshot's reference before editing the shared dictionary.
        func update(_ records: inout [String: ReadingRecord], _ pending: PendingWrite) -> Bool {
            pending.withLock { slot in
                let queued = slot != nil
                slot = nil
                records[id] = value
                if queued { slot = records }
                return queued
            }
        }
        if let pendingWrite {
            if update(&storage, pendingWrite) { return }
            self.pendingWrite = nil
        } else {
            storage[id] = value
        }
        persist()
    }

    private func persist() {
        guard canSave, let file else { return }
        let snapshot = storage
        // A queued full snapshot subsumes earlier changes. Once claimed by the
        // writer it is immutable, so a concurrent update queues a new write.
        if let pendingWrite, pendingWrite.withLock({ slot in
            guard slot != nil else { return false }
            slot = snapshot
            return true
        }) { return }
        let pending = PendingWrite(initialState: snapshot)
        pendingWrite = pending
        writer.async {
            let snapshot = pending.withLock { slot in
                defer { slot = nil }
                return slot
            }
            guard let snapshot else { return }
            do {
                try FileManager.default.createDirectory(
                    at: file.deletingLastPathComponent(), withIntermediateDirectories: true
                )
                try JSONEncoder().encode(snapshot.mapValues(\.metadata)).write(to: file, options: .atomic)
                Task { @MainActor in self.saveFailed = false }
            } catch {
                Logger.error(error)
                Task { @MainActor in self.saveFailed = true }
            }
        }
    }
}
