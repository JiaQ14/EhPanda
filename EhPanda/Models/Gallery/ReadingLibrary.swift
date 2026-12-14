//
//  ReadingLibrary.swift
//  EhPanda
//

import CoreData
import Observation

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
    private(set) var records = [String: ReadingRecord]()
    private(set) var ready = false
    private(set) var downloaded = Set<String>()
    private(set) var recentsVersion = 0
    @ObservationIgnored private var shelfCache: [Gallery]?
    private let loadGalleries: @MainActor ([String]) -> [Gallery]
    private let savePage: @MainActor (String, Int) -> Void
    private(set) var saveFailed = false
    private let file: URL?
    private let writer = DispatchQueue(label: "dev.ehpanda.reading-metadata", qos: .utility)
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
        }
    ) {
        self.file = file
        self.loadGalleries = loadGalleries
        self.savePage = savePage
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
        let metadata = await readMetadata(reset: reset)
        do {
            records = try await context.perform {
                try Self.loadRecords(context: context, metadata: metadata)
            }
            canSave = metadata != nil
            saveFailed = !canSave
            if reset || records.count != metadata?.count { persist() }
        } catch {
            records = [:]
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
            writer.async {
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

    private nonisolated static func loadRecords(
        context: NSManagedObjectContext, metadata: Metadata?
    ) throws -> [String: ReadingRecord] {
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
        var history = [String: Date]()
        if let metadata, positions.keys.contains(where: { metadata[$0] == nil }) {
            let dates = NSFetchRequest<NSDictionary>(entityName: "GalleryMO")
            dates.resultType = .dictionaryResultType
            dates.propertiesToFetch = ["gid", "lastOpenDate"]
            dates.predicate = NSPredicate(format: "lastOpenDate != nil")
            for row in try context.fetch(dates) {
                if let id = row["gid"] as? String { history[id] = row["lastOpenDate"] as? Date }
            }
        }
        return merge(pages: positions, history: history, metadata: metadata ?? [:])
    }

    func record(_ id: String) -> ReadingRecord {
        records[id] ?? .init()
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

    func continueReading(limit: Int? = nil) -> [Gallery] {
        let dates = records.compactMapValues { record -> Date? in
            guard record.page > 0, !record.metadata.hidden else { return nil }
            return record.metadata.lastRead
        }
        guard !dates.isEmpty else { return [] }
        let candidates = dates.sorted {
            $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value
        }.map(\.key)
        var result = [Gallery]()
        // Home and Siri only need the first few unfinished books. Don't decode
        // tags and other metadata for the entire history on every return.
        let batchSize = limit == nil ? 400 : 32
        for start in stride(from: 0, to: candidates.count, by: batchSize) {
            let ids = Array(candidates[start...].prefix(batchSize))
            let byID = Dictionary(loadGalleries(ids).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for id in ids {
                guard let gallery = byID[id], gallery.pageCount > 0,
                      record(id).status(total: gallery.pageCount) == .reading else { continue }
                result.append(gallery)
                if let limit, result.count >= limit { return result }
            }
        }
        return result
    }

    func beginReading(_ gallery: Gallery, requestedPage: Int?, owner: UUID) {
        guard ready, gallery.id.isValidGID, gallery.pageCount > 0 else { return }
        let id = gallery.id
        claim(id, owner: owner)
        guard gallery.pageCount > 1 else { return }
        let saved = record(id)
        let page = requestedPage ?? saved.startPage(total: gallery.pageCount)
        // A jump to the last page isn't a completed read until the image has been visible.
        let position = page >= gallery.pageCount ? saved.startPage(total: gallery.pageCount) : page
        visit(id, page: position, total: gallery.pageCount, owner: owner, entering: true)
    }

    func visit(_ id: String, page: Int, total: Int, owner: UUID, entering: Bool = false) {
        guard BrowsingSession.recordingID != nil, ready, id.isValidGID, total > 0,
              owns(id, owner: owner) else { return }
        let now = Date.now
        var value = record(id)
        let oldStatus = value.status(total: total)
        let wasHidden = value.metadata.hidden
        value.visit(page, total: total, at: now)
        if value.page != records[id]?.page {
            savePage(id, value.page)
        }
        records[id] = value
        let reordered = entering || wasHidden || id != lastSavedID || oldStatus != value.status(total: total)
        if reordered { refreshRecents() }
        if reordered || now.timeIntervalSince(lastSavedDate) > 60 {
            persist()
            lastSavedID = id
            lastSavedDate = now
        }
    }

    func mark(_ galleries: [Gallery], finished: Bool) {
        guard ready else { return }
        var updates = [String: Int]()
        for gallery in galleries where gallery.id.isValidGID && gallery.pageCount > 0 {
            var value = record(gallery.id)
            value.mark(finished: finished, total: gallery.pageCount)
            records[gallery.id] = value
            updates[gallery.id] = value.page
        }
        DatabaseClient.live.updateReadingPositions(updates)
        refreshRecents()
        persist()
    }

    func hide(_ id: String) {
        hide([id])
    }

    func hide(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        for id in ids { records[id]?.metadata.hidden = true }
        refreshRecents()
        persist()
    }

    func clearRecents() {
        for id in Array(records.keys) {
            records[id]?.metadata.lastRead = nil
            records[id]?.metadata.hidden = true
        }
        refreshRecents()
        persist()
    }

    func toggleBookmark(_ id: String, page: Int, total: Int) {
        guard ready, canSave, id.isValidGID else { return }
        records[id, default: .init()].toggleBookmark(page, total: total)
        persist()
    }

    private func persist() {
        guard canSave, let file else { return }
        let snapshot = records
        writer.async {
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
