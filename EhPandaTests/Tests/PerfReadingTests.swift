import CoreData
import CoreFoundation
import Observation
import os
import SwiftUI
import XCTest
@testable import EhPanda

final class PerfReadingTests: XCTestCase {
    private static func gallery(_ id: String, pages: Int = 10) -> Gallery {
        Gallery(
            gid: id, token: "sample", title: "Volume \(id)", rating: 4, tags: [], category: .manga,
            pageCount: pages, postedDate: .distantPast, coverURL: nil, galleryURL: nil
        )
    }

    @MainActor private func makeLibrary(
        _ records: [String: ReadingRecord], load: @escaping @MainActor ([String]) -> [Gallery]
    ) async throws -> (ReadingLibrary, NSManagedObjectContext) {
        let model = try NSManagedObjectModel.managedObjectModel(forResource: CoreDataMigrationVersion.current().rawValue)
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        try coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil)
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        for (id, record) in records where record.page > 0 {
            let row = NSEntityDescription.insertNewObject(forEntityName: "GalleryStateMO", into: context)
            row.setValue(id, forKey: "gid")
            row.setValue(record.page, forKey: "readingProgress")
        }
        try context.save()
        context.reset()

        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try JSONEncoder().encode(records.mapValues(\.metadata)).write(to: file)
        addTeardownBlock { try FileManager.default.removeItem(at: file) }
        let library = ReadingLibrary(file: file, loadGalleries: load, savePage: { _, _ in XCTFail("Unexpected save") })
        await library.prepare(context: context)
        XCTAssertFalse(library.saveFailed)
        XCTAssertEqual(library.records, records)
        return (library, context)
    }

    @MainActor func testTiedDatesRefillInOrderAndInvalidateShelf() async throws {
        let ids = (1...80).map(String.init).sorted()
        let reading = ReadingRecord(page: 1, metadata: .init(lastRead: .distantPast, bookmarks: [1]))
        var records = Dictionary(uniqueKeysWithValues: ids.map { ($0, reading) })
        records["81"] = .init(page: 1, metadata: .init(lastRead: .distantFuture, hidden: true))
        records["82"] = .init(page: 0, metadata: .init(lastRead: .distantFuture))
        records["83"] = .init(page: 1)

        let finished = Set(ids[3..<32])
        var batches = [[String]]()
        let (library, context) = try await makeLibrary(records) { batch in
            batches.append(batch)
            return batch.reversed().flatMap { id -> [Gallery] in
                if id == ids[1] { return [] }
                if id == ids[2] { return [Self.gallery(id, pages: 0)] }
                if finished.contains(id) { return [Self.gallery(id, pages: 1), Self.gallery(id)] }
                return [Self.gallery(id)]
            }
        }
        let expected = [ids[0]] + ids[32..<43]
        XCTAssertEqual(library.recentShelf.map(\.id), expected)
        XCTAssertEqual(library.recentShelf.map(\.id), expected)
        XCTAssertEqual(batches, [Array(ids[..<32]), Array(ids[32..<64])])
        batches.removeAll()
        XCTAssertEqual(library.continueReading(limit: 1).map(\.id), [ids[0]])
        XCTAssertEqual(batches, [Array(ids[..<32])])

        library.hide(ids[0])
        XCTAssertEqual(library.recentShelf.map(\.id), Array(ids[32..<44]))
        library.clearRecents()
        batches.removeAll()
        XCTAssertTrue(library.recentShelf.isEmpty)
        await library.prepare(context: context)
        XCTAssertTrue(library.continueReading().isEmpty)
        XCTAssertTrue(batches.isEmpty)
        XCTAssertEqual(library.record(ids[0]).page, 1)
        XCTAssertEqual(library.record(ids[0]).metadata.bookmarks, [1])
    }

    @MainActor func testExhaustionAndFullListKeepBatchBoundaries() async throws {
        let ids = (1...405).map(String.init)
        var records = [String: ReadingRecord]()
        for (index, id) in ids.enumerated() {
            let date = Date(timeIntervalSinceReferenceDate: -Double(index))
            records[id] = ReadingRecord(page: 1, metadata: .init(lastRead: date))
        }
        var batches = [[String]]()
        var pages = 1
        let (library, _) = try await makeLibrary(records) { batch in
            batches.append(batch)
            return batch.reversed().map { Self.gallery($0, pages: pages) }
        }
        XCTAssertTrue(library.continueReading(limit: 12).isEmpty)
        XCTAssertEqual(batches.flatMap { $0 }, ids)
        XCTAssertEqual(batches.map(\.count), Array(repeating: 32, count: 12) + [21])
        batches.removeAll()
        pages = 10
        XCTAssertEqual(library.continueReading(limit: 33).map(\.id), Array(ids.prefix(33)))
        XCTAssertEqual(batches.map(\.count), [32, 32])
        batches.removeAll()
        XCTAssertEqual(library.continueReading().map(\.id), ids)
        XCTAssertEqual(batches.map(\.count), [400, 5])
    }

    @MainActor func testDateTiesAndRefillBeyondLookahead() async throws {
        for tied in [false, true] {
            let ids = (1...883).map(String.init)
            var records = [String: ReadingRecord]()
            for (index, id) in ids.enumerated() {
                let date = Date(timeIntervalSinceReferenceDate: tied ? 0 : Double(index))
                records[id] = .init(page: index % 13 == 1 ? 0 : 3, metadata: .init(
                    lastRead: index % 17 == 0 ? nil : date, hidden: index % 7 == 2, bookmarks: [2]
                ))
            }
            let order = ids.filter { id in
                guard let record = records[id] else { return false }
                return record.page > 0 && !record.metadata.hidden && record.metadata.lastRead != nil
            }.sorted { tied ? $0 < $1 : (Int($0) ?? 0) > (Int($1) ?? 0) }
            let ranks = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
            var batches = [[String]]()
            let (library, _) = try await makeLibrary(records) { batch in
                batches.append(batch)
                return batch.reversed().flatMap { id -> [Gallery] in
                    guard let index = ranks[id], index >= 132 else { return [] }
                    if index.isMultiple(of: 3) { return [Self.gallery(id, pages: 2), Self.gallery(id)] }
                    return [Self.gallery(id), Self.gallery(id, pages: 2)]
                }
            }
            let valid = order.enumerated().filter { $0.offset >= 132 && !$0.offset.isMultiple(of: 3) }.map(\.element)
            for limit: Int? in [1, 12, 32, 33, 400, 1000, nil] {
                batches.removeAll()
                let expected = Array(valid.prefix(limit ?? valid.count))
                let actual = library.continueReading(limit: limit)
                XCTAssertEqual(actual.map(\.id), expected)
                XCTAssertTrue(actual.allSatisfy { $0.pageCount == 10 })
                let size = limit == nil ? 400 : 32
                let last = try XCTUnwrap(expected.last.flatMap { ranks[$0] })
                let end = expected.count == limit ? ((last / size) + 1) * size : order.count
                let requested = stride(from: 0, to: min(end, order.count), by: size).map {
                    Array(order[$0...].prefix(size))
                }
                XCTAssertEqual(batches, requested)
            }
        }
    }

    @MainActor private static func load(_ ids: [String], in context: NSManagedObjectContext) -> [Gallery] {
        #if PERF_BASELINE
        // 181 couples batchFetch to the live view context. Run the same fetch and conversion on our store.
        let request = GalleryMO.fetchRequest()
        request.predicate = NSPredicate(format: "gid IN %@", ids)
        return ((try? context.fetch(request)) ?? []).map { $0.toEntity() }.removeDuplicates(by: \.id)
        #else
        return DatabaseClient.galleries(withIDs: ids, in: context)
        #endif
    }

    @MainActor func testDeferredTagsAreSnapshotsAndEncodeAsArrays() async throws {
        let model = try NSManagedObjectModel.managedObjectModel(forResource: CoreDataMigrationVersion.current().rawValue)
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        try coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil)
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        let entity = try XCTUnwrap(model.entitiesByName["GalleryMO"])
        let original = [GalleryTag(rawNamespace: "language", contents: [
            .init(rawNamespace: "language", text: "chinese", isVotedUp: true, isVotedDown: false,
                  textColor: nil, backgroundColor: nil)
        ])]
        let bytes = try JSONEncoder().encode(original)
        func insert(_ id: String, tags: Data?) -> GalleryMO {
            let row = GalleryMO(entity: entity, insertInto: context)
            row.gid = id
            row.tags = tags
            row.pageCount = 10
            return row
        }
        let row = insert("101", tags: bytes)
        _ = insert("102", tags: nil)
        _ = insert("103", tags: Data("invalid".utf8))
        let gone = insert("104", tags: bytes)
        try context.save()
        row.title = "not saved"
        context.delete(gone)
        _ = insert("105", tags: bytes)
        let result = Self.load(["101", "102", "103", "104", "105", "101"], in: context)
        let saved = try XCTUnwrap(result.first { $0.id == "101" })
        XCTAssertEqual(saved.title, "not saved")
        XCTAssertEqual(result.map(\.id).sorted(), ["101", "102", "103", "105"])
        XCTAssertTrue(Self.load([], in: context).isEmpty)
        row.tags = nil
        try context.save()
        context.reset()

        var changed = saved
        changed.tags = []
        XCTAssertTrue(changed.tags.isEmpty)
        let shared = await withTaskGroup(of: [GalleryTag].self, returning: [[GalleryTag]].self) { group in
            for _ in 0..<8 { group.addTask { saved.tags } }
            var values = [[GalleryTag]]()
            for await tags in group { values.append(tags) }
            return values
        }
        XCTAssertEqual(shared, Array(repeating: original, count: 8))
        XCTAssertEqual(saved.language?.rawValue, "Chinese")
        changed = saved
        changed.tags.append(GalleryTag(rawNamespace: "other", contents: []))
        XCTAssertEqual(changed.tags.count, 2)
        XCTAssertEqual(saved.tags, original)
        XCTAssertEqual(result.first { $0.id == "102" }?.tags, [])
        XCTAssertEqual(result.first { $0.id == "103" }?.tags, [])
        let encoded = try JSONEncoder().encode(XCTUnwrap(result.first { $0.id == "105" }))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNotNil(json["tags"] as? [[String: Any]])
        XCTAssertNil(json["_tags"])
        XCTAssertEqual(try JSONDecoder().decode(Gallery.self, from: encoded).tags, original)
        XCTAssertEqual(Self.load(["101"], in: context).first?.tags, [])
    }

    @MainActor func testDatabaseReadingBenchmark() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try NSManagedObjectModel.managedObjectModel(forResource: CoreDataMigrationVersion.current().rawValue)
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let store = try coordinator.addPersistentStore(
            ofType: NSSQLiteStoreType, configurationName: nil, at: directory.appendingPathComponent("Books.sqlite")
        )
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        defer {
            context.reset()
            try? coordinator.remove(store)
        }
        let entity = try XCTUnwrap(model.entitiesByName["GalleryMO"])
        let ids = (0..<3072).map { String(7_000_000 + $0) }
        var metadata = ReadingLibrary.Metadata()
        var expected = [String]()
        for (i, id) in ids.enumerated() {
            let date = Date(timeIntervalSinceReferenceDate: -Double(i / 4))
            let hidden = i.isMultiple(of: 8)
            let finished = i.isMultiple(of: 3)
            let state = NSEntityDescription.insertNewObject(forEntityName: "GalleryStateMO", into: context)
            state.setValue(id, forKey: "gid")
            state.setValue(finished ? 10 : 5, forKey: "readingProgress")
            metadata[id] = .init(lastRead: date, hidden: hidden)
            if !hidden && !finished { expected.append(id) }
            let row = GalleryMO(entity: entity, insertInto: context)
            row.gid = id
            row.title = "Volume " + id
            row.category = Category.manga.rawValue
            row.lastOpenDate = date
            row.pageCount = 10
            let contents = (0..<12).map { page in
                GalleryTag.Content(rawNamespace: "artist", text: "Author \(id)-\(page)",
                                   isVotedUp: false, isVotedDown: false, textColor: nil, backgroundColor: nil)
            }
            row.tags = try JSONEncoder().encode([GalleryTag(rawNamespace: "artist", contents: contents)])
        }
        try context.save()
        context.reset()
        let file = directory.appendingPathComponent("metadata.json")
        try JSONEncoder().encode(metadata).write(to: file)
        let library = ReadingLibrary(file: file, loadGalleries: { Self.load($0, in: context) })
        await library.prepare(context: context)
        XCTAssertTrue(library.ready)
        XCTAssertFalse(library.saveFailed)
        for (name, limit) in [("home", 12), ("all", nil)] {
            var loadTimes = [Double]()
            var tagTimes = [Double]()
            let wanted = Array(expected.prefix(limit ?? ids.count))
            var checksum = 0
            for pass in 0...5 {
                autoreleasepool {
                    context.reset()
                    let start = CFAbsoluteTimeGetCurrent()
                    let books = library.continueReading(limit: limit)
                    let loaded = CFAbsoluteTimeGetCurrent()
                    let tags = books.map(\.tags)
                    let tagged = CFAbsoluteTimeGetCurrent()
                    if pass > 0 {
                        loadTimes.append((loaded - start) * 1000)
                        tagTimes.append((tagged - start) * 1000)
                    }
                    XCTAssertEqual(books.map(\.id), wanted)
                    checksum = 0
                    for (index, book) in books.enumerated() {
                        XCTAssertEqual(book.title, "Volume " + book.id)
                        XCTAssertEqual(tags[index].first?.contents.last?.text, "Author \(book.id)-11")
                        checksum += (index + 1) * (Int(book.id) ?? 0)
                    }
                }
            }
            for (step, times) in [("list", loadTimes), ("listAndAllTags", tagTimes)] {
                print("EH_PERF ReadDB \(name) \(step) n=\(ids.count) median_ms=\(times.sorted()[2])"
                      + " samples_ms=\(times) checksum=\(checksum)")
            }
        }
    }

    @MainActor func testMetadataReadBarriersAndReplacement() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("metadata.json")
        let model = try NSManagedObjectModel.managedObjectModel(forResource: CoreDataMigrationVersion.current().rawValue)
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let store = try coordinator.addPersistentStore(
            ofType: NSSQLiteStoreType, configurationName: nil, at: directory.appendingPathComponent("Books.sqlite")
        )
        defer { try? coordinator.remove(store) }
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        try await context.perform {
            for index in 0..<801 {
                let id = String(index + 1000)
                let state = NSEntityDescription.insertNewObject(forEntityName: "GalleryStateMO", into: context)
                state.setValue(id, forKey: "gid")
                state.setValue(index == 0 ? 0 : 17, forKey: "readingProgress")
                if index == 1 { continue }
                let row = NSEntityDescription.insertNewObject(forEntityName: "GalleryMO", into: context)
                row.setValue(id, forKey: "gid")
                if index > 2 {
                    row.setValue(Date(timeIntervalSinceReferenceDate: Double(index)), forKey: "lastOpenDate")
                }
            }
            try context.save()
            context.reset()
        }
        let original: ReadingLibrary.Metadata = [
            "1003": .init(hidden: true, bookmarks: [6]),
            "1004": .init(lastRead: .distantPast, bookmarks: [5]),
            "9000": .init(bookmarks: [19])
        ]
        try JSONEncoder().encode(original).write(to: file)
        let library = ReadingLibrary(file: file)
        await library.prepare(context: context)
        XCTAssertTrue(library.ready)
        XCTAssertFalse(library.saveFailed)
        XCTAssertEqual(library.records.count, 801)
        XCTAssertNil(library.records["1000"])
        for id in ["1001", "1002"] {
            XCTAssertEqual(library.record(id), .init(page: 17, metadata: .init(hidden: true)))
        }
        for (id, value) in original { XCTAssertEqual(library.record(id).metadata, value) }
        for index in 5..<801 {
            XCTAssertEqual(library.record(String(1000 + index)).metadata,
                           .init(lastRead: Date(timeIntervalSinceReferenceDate: Double(index))))
        }

        for page in 1...48 { library.toggleBookmark("1200", page: page, total: 60) }
        library.clearRecents()
        for page in 1...24 { library.toggleBookmark("1200", page: page, total: 60) }
        library.hide(["1003", "1800"])
        let expected = library.records
        await library.prepare(context: context)
        XCTAssertFalse(library.saveFailed)
        XCTAssertEqual(library.records, expected)
        XCTAssertEqual(library.record("1200").metadata.bookmarks, Set(25...48))
        XCTAssertTrue(library.records.values.allSatisfy { $0.metadata.hidden && $0.metadata.lastRead == nil })
        XCTAssertEqual(try JSONDecoder().decode(ReadingLibrary.Metadata.self, from: Data(contentsOf: file)),
                       expected.mapValues(\.metadata))

        library.toggleBookmark("1200", page: 2, total: 60)
        await library.prepare(context: context, reset: true)
        await library.prepare(context: context)
        XCTAssertEqual(library.records.count, 800)
        XCTAssertTrue(library.records.values.allSatisfy { $0.metadata.bookmarks.isEmpty })
        XCTAssertFalse(library.record("1200").metadata.hidden)
        XCTAssertTrue(library.record("1001").metadata.hidden)
        let damaged = Data("invalid".utf8)
        try damaged.write(to: file)
        await library.prepare(context: context)
        XCTAssertTrue(library.saveFailed)
        XCTAssertTrue(library.records.values.allSatisfy { $0.metadata.hidden && $0.metadata.lastRead == nil })
        library.toggleBookmark("1200", page: 9, total: 60)
        await library.prepare(context: context)
        XCTAssertTrue(library.saveFailed)
        XCTAssertEqual(try Data(contentsOf: file), damaged)
    }

    @MainActor func testMixedReadingEditsPreserveBorrowedSnapshotsAndReloads() async throws {
        let seed = ReadingRecord(page: 2, metadata: .init(lastRead: .distantPast, bookmarks: [9]))
        let books = Dictionary(uniqueKeysWithValues: (1000..<1256).map { (String($0), seed) })
        let (library, context) = try await makeLibrary(books) { ids in ids.map { Self.gallery($0) } }
        let owner = UUID()
        let retained = library.records
        var expected = books
        for pass in 0..<4 {
            for index in 0..<256 {
                let id = String(1000 + (index * 17) % 256)
                let page = 1 + pass
                library.toggleBookmark(id, page: page, total: 10)
                expected[id]?.metadata.bookmarks.insert(page)
                if index.isMultiple(of: 19) {
                    library.hide(id)
                    expected[id]?.metadata.hidden = true
                }
                if index.isMultiple(of: 13) {
                    library.claim(id, owner: owner)
                    library.visit(id, page: 2, total: 10, owner: owner, entering: true)
                    library.release(id, owner: owner)
                    expected[id]?.metadata.hidden = false
                    let date = try XCTUnwrap(library.record(id).metadata.lastRead)
                    XCTAssertGreaterThan(date, .distantPast)
                    expected[id]?.metadata.lastRead = date
                }
                if index.isMultiple(of: 47) { await Task.yield() }
            }
            let beforeNewBook = library.records
            let newID = String(1300 + pass)
            library.toggleBookmark(newID, page: 1, total: 10)
            expected[newID] = ReadingRecord(metadata: .init(bookmarks: [1]))
            XCTAssertNil(beforeNewBook[newID])
            XCTAssertEqual(retained, books)
            XCTAssertEqual(library.records, expected)
            await library.prepare(context: context)
            XCTAssertFalse(library.saveFailed)
            XCTAssertEqual(library.records, expected)
        }
    }

    @MainActor func testMetadataBenchmark() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("metadata.json")
        let model = try NSManagedObjectModel.managedObjectModel(forResource: CoreDataMigrationVersion.current().rawValue)
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let store = try coordinator.addPersistentStore(
            ofType: NSSQLiteStoreType, configurationName: nil, at: directory.appendingPathComponent("Books.sqlite")
        )
        defer { try? coordinator.remove(store) }
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        let count = 2048
        let history = 32768
        try await context.perform {
            for index in 0..<history {
                let id = String(8_000_000 + index)
                let row = NSEntityDescription.insertNewObject(forEntityName: "GalleryMO", into: context)
                row.setValue(id, forKey: "gid")
                row.setValue(Date(timeIntervalSinceReferenceDate: Double(index)), forKey: "lastOpenDate")
                if index < count {
                    let state = NSEntityDescription.insertNewObject(forEntityName: "GalleryStateMO", into: context)
                    state.setValue(id, forKey: "gid")
                    state.setValue(1 + index % 67, forKey: "readingProgress")
                }
                if (index + 1).isMultiple(of: 2048) {
                    try context.save()
                    context.reset()
                }
            }
        }
        let toggles = 32
        let modes = [("complete", 0), ("oneMissing", 1), ("manyMissing", 513), ("legacy", count),
                     ("singleWrite", 0), ("burst", 0), ("clear", 0)]
        for (name, missing) in modes {
            var seed = ReadingLibrary.Metadata()
            var expected = [String: ReadingRecord]()
            let edits = name == "burst" ? toggles : (name == "singleWrite" ? 1 : 0)
            for index in 0..<count {
                let id = String(8_000_000 + index)
                let date = Date(timeIntervalSinceReferenceDate: Double(index))
                var detail = ReadingRecord.Metadata(lastRead: date)
                if index >= missing {
                    detail.hidden = index.isMultiple(of: 7)
                    detail.bookmarks = [120, 121]
                    detail.lastRead = date.addingTimeInterval(0.25)
                    seed[id] = detail
                }
                if index < edits { detail.bookmarks.insert(index + 1) }
                if name == "clear" {
                    detail.lastRead = nil
                    detail.hidden = true
                }
                expected[id] = .init(page: 1 + index % 67, metadata: detail)
            }
            let original = try JSONEncoder().encode(seed)
            var first = [Double]()
            var total = [Double]()
            var checksum = 0
            for pass in 0...5 {
                try original.write(to: file, options: .atomic)
                let library = ReadingLibrary(file: file)
                if edits > 0 || name == "clear" { await library.prepare(context: context) }
                let start = CFAbsoluteTimeGetCurrent()
                if name == "clear" {
                    library.clearRecents()
                } else if edits > 0 {
                    for index in 0..<edits {
                        library.toggleBookmark(String(8_000_000 + index), page: index + 1, total: 150)
                    }
                } else {
                    await library.prepare(context: context)
                }
                let ready = CFAbsoluteTimeGetCurrent()
                XCTAssertTrue(library.ready)
                XCTAssertFalse(library.saveFailed)
                // A second prepare is a read barrier behind all previously queued writes.
                await library.prepare(context: context)
                let end = CFAbsoluteTimeGetCurrent()
                if pass > 0 {
                    first.append((ready - start) * 1000)
                    total.append((end - start) * 1000)
                }
                XCTAssertFalse(library.saveFailed)
                XCTAssertTrue(library.records == expected)
                let stored = try JSONDecoder().decode(ReadingLibrary.Metadata.self, from: Data(contentsOf: file))
                XCTAssertTrue(stored == expected.mapValues(\.metadata))
                checksum = library.records.values.reduce(0) {
                    $0 + $1.page + $1.metadata.bookmarks.reduce(0, +) + ($1.metadata.hidden ? 1 : 0)
                }
            }
            for (phase, samples) in [("first", first), ("throughReload", total)] {
                print("EH_PERF Metadata \(name) \(phase) n=\(count) history=\(history)"
                      + " median_ms=\(samples.sorted()[2]) samples_ms=\(samples) checksum=\(checksum)")
            }
        }
    }

    #if !PERF_BASELINE
    @MainActor func testReadingObservationScopesAndFullReplacements() async throws {
        let model = try NSManagedObjectModel.managedObjectModel(forResource: CoreDataMigrationVersion.current().rawValue)
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        try coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil)
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        var saved = [[String: Int]]()
        let library = ReadingLibrary(
            file: file, loadGalleries: { $0.map { Self.gallery($0) } },
            savePage: { _, _ in }, savePages: { saved.append($0) }
        )
        await library.prepare(context: context)
        // Observe once, just as SwiftUI would before the next body evaluation.
        func observed(_ read: () -> Void) -> () -> Bool {
            let changed = OSAllocatedUnfairLock(initialState: false)
            withObservationTracking(read) {
                changed.withLock { $0 = true }
            }
            return { changed.withLock { $0 } }
        }
        func watch(_ id: String) -> () -> Bool { observed { _ = library.record(id) } }
        let owner = UUID()
        let first = watch("101"), second = watch("102"), absent = watch("103")
        let anotherWindow = watch("101")
        let all = observed { _ = library.records }
        library.claim("101", owner: owner)
        library.visit("101", page: 2, total: 10, owner: UUID())
        XCTAssertFalse(first())
        XCTAssertFalse(all())
        library.visit("101", page: 2, total: 10, owner: owner)
        XCTAssertTrue(first() && anotherWindow() && all())
        XCTAssertFalse(second() || absent())
        XCTAssertEqual(library.recentShelf.map(\.id), ["101"])
        let moved = watch("101")
        library.visit("101", page: 3, total: 10, owner: owner)
        XCTAssertTrue(moved())
        let unchanged = watch("101")
        library.toggleBookmark("102", page: 2, total: 10)
        XCTAssertTrue(second())
        XCTAssertFalse(unchanged() || absent())
        let hidden = watch("102")
        library.hide(["102", "103"])
        XCTAssertTrue(hidden())
        XCTAssertFalse(unchanged() || absent())
        let fullList = observed { _ = library.continueReading() }
        let affected = watch("102")
        library.mark([Self.gallery("102"), Self.gallery("103"), Self.gallery("invalid")], finished: true)
        XCTAssertTrue(affected() && absent() && fullList())
        XCTAssertFalse(unchanged())
        XCTAssertEqual(saved, [["102": 10, "103": 10]])
        XCTAssertEqual(library.record("102").metadata.bookmarks, [2])
        let downloaded = observed { _ = library.downloaded }
        library.updateDownloads(["102"])
        XCTAssertTrue(downloaded())
        XCTAssertFalse(unchanged())
        let sameSet = observed { _ = library.downloaded }
        library.updateDownloads(["102"])
        XCTAssertFalse(sameSet())
        library.updateDownloads([])
        XCTAssertTrue(sameSet())
        library.clearRecents()
        XCTAssertTrue(unchanged())
        XCTAssertTrue(library.recentShelf.isEmpty)
        let beforeRead = watch("101"), listRead = observed { _ = library.records }
        await library.prepare(context: context)
        XCTAssertTrue(beforeRead() && listRead())
        XCTAssertEqual(library.record("101").page, 0)
        XCTAssertEqual(library.record("102").metadata.bookmarks, [2])
        let beforeReset = watch("102")
        await library.prepare(context: context, reset: true)
        XCTAssertTrue(beforeReset())
        XCTAssertTrue(library.records.isEmpty)
        await library.prepare(context: context)
    }
    #endif

    @MainActor private final class PaintLog {
        var pages: [String: Int] = [:]
        var evaluations = 0
    }

    private struct ReadingBadge: View {
        let library: ReadingLibrary
        let id: String
        let log: PaintLog

        var body: some View {
            let record = library.record(id)
            let _ = log.evaluations += 1
            let _ = log.pages[id] = record.page
            Text(record.fraction(total: 200).formatted(.percent.precision(.fractionLength(0))))
                .font(.caption2.bold().monospacedDigit())
                .padding(4)
                .background(.black.opacity(0.72), in: Capsule())
                .foregroundStyle(.white)
        }
    }

    @MainActor func testReadingBadgeBenchmark() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        let model = try NSManagedObjectModel.managedObjectModel(forResource: CoreDataMigrationVersion.current().rawValue)
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        try coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil)
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        let library = ReadingLibrary(file: nil, loadGalleries: { _ in [] }, savePage: { _, _ in })
        await library.prepare(context: context)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        let owner = UUID()
        for count in [1, 12, 60] {
            let ids = (0..<count).map { String(5000 + $0) }
            let outside = "9999"
            let first = try XCTUnwrap(ids.first)
            for id in ids + [outside] {
                library.claim(id, owner: owner)
                library.visit(id, page: 1, total: 200, owner: owner)
            }
            let log = PaintLog()
            let host = UIHostingController(rootView: VStack {
                ForEach(0..<((count + 3) / 4), id: \.self) { row in
                    HStack {
                        ForEach(Array(ids.dropFirst(4 * row).prefix(4)), id: \.self) { id in
                            ReadingBadge(library: library, id: id, log: log)
                        }
                    }
                }
            })
            window.rootViewController = host
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(80))
            XCTAssertEqual(log.pages.count, count)
            func display(_ id: String, _ page: Int) {
                library.visit(id, page: page, total: 200, owner: owner)
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
            }
            display(first, 2)
            XCTAssertEqual(log.pages[first], 2)
            for mode in ["visible", "outside", "all"] {
                let steps = mode == "all" ? 8 : 32
                var times = [Double]()
                var calls = [Int]()
                for pass in 0...5 {
                    let before = log.evaluations
                    let start = CACurrentMediaTime()
                    for step in 0..<steps {
                        // Alternate 1% and 2%; adjacent page numbers can round
                        // to the same displayed percentage.
                        let page = step.isMultiple(of: 2) ? 2 : 4
                        if mode == "all" {
                            for id in ids { library.visit(id, page: page, total: 200, owner: owner) }
                            host.view.setNeedsLayout()
                            host.view.layoutIfNeeded()
                        } else {
                            display(mode == "visible" ? first : outside, page)
                        }
                    }
                    let elapsed = CACurrentMediaTime() - start
                    if pass > 0 {
                        calls.append(log.evaluations - before)
                        times.append(elapsed * 1000)
                    }
                    XCTAssertEqual(log.pages[first], 4)
                    for id in ids { XCTAssertEqual(log.pages[id], library.record(id).page) }
                    XCTAssertEqual(library.record(mode == "outside" ? outside : first).page, 4)
                }
                print("EH_PERF ReadingBadge \(mode) n=\(count) steps=\(steps) median_ms=\(times.sorted()[2]) "
                      + "samples_ms=\(times) calls=\(calls) checksum=\(log.pages.values.reduce(0, +))")
            }
            window.rootViewController = nil
        }
    }

    #if targetEnvironment(simulator)
    @MainActor func testDownloadBadgesTrackReplacementAndDuplicateCovers() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let library = ReadingLibrary.shared
        let original = library.downloaded
        defer {
            window.isHidden = true
            window.rootViewController = nil
            library.updateDownloads(original)
            previous?.makeKey()
        }

        let first = Self.gallery("9200101"), second = Self.gallery("9200102")
        library.updateDownloads([])
        let host = UIHostingController(rootView: HStack(spacing: 0) {
            GalleryProgressOverlay(gallery: first).frame(width: 88, height: 50)
            GalleryProgressOverlay(gallery: second).frame(width: 88, height: 50)
            GalleryProgressOverlay(gallery: first).frame(width: 88, height: 50)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.white)
        .ignoresSafeArea())
        window.rootViewController = host
        window.makeKeyAndVisible()
        window.layoutIfNeeded()

        // Sample just the center strip. Each unread cover has no dark pixels
        // unless the real download capsule is visible, even in dark mode.
        let width = 264, height = 64
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
        let cases: [(Set<String>, [Bool])] = [
            ([], [false, false, false]), ([first.id], [true, false, true]),
            ([second.id], [false, true, false]), ([second.id, "9999999"], [false, true, false]),
            ([first.id, second.id], [true, true, true]), ([], [false, false, false])
        ]
        for (ids, expected) in cases {
            library.updateDownloads(ids)
            var actual = [Bool]()
            for _ in 0..<15 {
                try await Task.sleep(for: .milliseconds(30))
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
                let image = renderer.image { context in
                    context.cgContext.translateBy(x: 132 - window.bounds.midX, y: 32 - window.bounds.midY)
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                let pixels = try XCTUnwrap(image.cgImage)
                var bytes = [UInt8](repeating: 0, count: width * height)
                try bytes.withUnsafeMutableBytes { buffer in
                    let context = try XCTUnwrap(CGContext(
                        data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                        bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                        bitmapInfo: CGImageAlphaInfo.none.rawValue
                    ))
                    context.draw(pixels, in: CGRect(x: 0, y: 0, width: width, height: height))
                }
                var ink = [0, 0, 0]
                for index in bytes.indices where bytes[index] < 160 {
                    ink[(index % width) / 88] += 1
                }
                actual = ink.map { $0 > 80 }
                if actual == expected { break }
            }
            XCTAssertEqual(actual, expected, "Downloaded IDs: \(ids)")
        }
    }

    @MainActor func testDownloadSnapshotBenchmark() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        let library = ReadingLibrary(file: nil, loadGalleries: { _ in [] }, savePage: { _, _ in })
        for count in [0, 256, 4_096] {
            let seed = Set((0..<count).map { String(8_000_000 + $0) })
            var added = seed
            added.insert("9000000")
            let replacement = Set((0..<count).map { String(7_000_000 + $0) })
            let duplicate = Set(seed.sorted())
            let cases = [("one", seed, added), ("loadClear", Set<String>(), seed),
                         ("replace", seed, replacement), ("equal", seed, duplicate)]
            for (mode, initial, other) in cases where count > 0 || mode == "one" {
                library.updateDownloads(initial)
                var samples = [Double]()
                var checksum = 0
                for pass in 0...7 {
                    let start = CACurrentMediaTime()
                    for step in 0..<64 {
                        library.updateDownloads(step.isMultiple(of: 2) ? other : initial)
                        checksum += library.downloaded.count
                    }
                    let elapsed = CACurrentMediaTime() - start
                    if pass > 0 { samples.append(elapsed * 1_000) }
                    XCTAssertEqual(library.downloaded, initial)
                }
                XCTAssertEqual(checksum, 256 * (initial.count + other.count))
                print("EH_PERF DownloadSet \(mode) n=\(count) steps=64 median_ms=\(samples.sorted()[3]) "
                      + "samples_ms=\(samples) checksum=\(checksum)")
            }
            // A model-level alternative needs both removals and additions, even
            // when a replacement has the same count as its predecessor.
            for (mode, initial, other) in cases where count > 0 && mode != "equal" {
                let expected = mode == "one" ? 1 : initial.count + other.count
                var samples = [Double]()
                var checksum = 0
                for pass in 0...7 {
                    var previous = initial
                    let start = CACurrentMediaTime()
                    for step in 0..<64 {
                        let next = step.isMultiple(of: 2) ? other : initial
                        checksum += previous.symmetricDifference(next).count
                        previous = next
                    }
                    let elapsed = CACurrentMediaTime() - start
                    if pass > 0 { samples.append(elapsed * 1_000) }
                }
                XCTAssertEqual(checksum, 512 * expected)
                print("EH_PERF DownloadDelta \(mode) n=\(count) steps=64 median_ms=\(samples.sorted()[3]) "
                      + "samples_ms=\(samples) checksum=\(checksum)")
            }
        }
    }

    @MainActor func testDownloadBadgeBenchmark() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let library = ReadingLibrary.shared
        let original = library.downloaded
        defer {
            window.isHidden = true
            window.rootViewController = nil
            library.updateDownloads(original)
            previous?.makeKey()
        }
        let layouts = [(1, 256, true), (12, 256, true), (60, 256, true), (60, 4_096, true),
                       (12, 256, false), (60, 4_096, false)]
        for (count, books, showPages) in layouts {
            let galleries = (0..<count).map { Self.gallery(String(9_200_000 + $0), pages: 120) }
            let ids = Set(galleries.map(\.id))
            let first = try XCTUnwrap(galleries.first?.id)
            let seed = Set((0..<books).map { String(8_000_000 + $0) })
            library.updateDownloads(seed)
            let host = UIHostingController(rootView: VStack(spacing: 0) {
                ForEach(0..<((count + 3) / 4), id: \.self) { row in
                    HStack(spacing: 0) {
                        ForEach(Array(galleries.dropFirst(4 * row).prefix(4)), id: \.id) { book in
                            GalleryProgressOverlay(gallery: book, showPageCount: showPages)
                                .frame(width: 88, height: 38)
                        }
                    }
                }
            })
            window.rootViewController = host
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(80))
            let cases = [("visible", seed.union([first])), ("outside", seed.union(["9999999"])),
                         ("all", seed.union(ids))]
            for (mode, other) in cases {
                var times = [Double]()
                var checksum = 0
                for pass in 0...5 {
                    let start = CACurrentMediaTime()
                    for step in 0..<16 {
                        library.updateDownloads(step.isMultiple(of: 2) ? other : seed)
                        host.view.setNeedsLayout()
                        host.view.layoutIfNeeded()
                        checksum += library.downloaded.count
                    }
                    let elapsed = CACurrentMediaTime() - start
                    if pass > 0 { times.append(elapsed * 1_000) }
                    XCTAssertEqual(library.downloaded, seed)
                }
                XCTAssertEqual(checksum, 48 * (seed.count + other.count))
                let metric = showPages ? "DownloadBadge" : "DownloadMark"
                print("EH_PERF \(metric) \(mode) n=\(count) books=\(books) steps=16 "
                      + "median_ms=\(times.sorted()[2]) samples_ms=\(times) checksum=\(checksum)")
            }
            window.rootViewController = nil
        }
    }
    #endif

    @MainActor func testBenchmark() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        let ids = (0..<16_384).map { String(8_000_000 + $0) }
        var records = [String: ReadingRecord]()
        var books = [String: Gallery]()
        var unfinished = [String]()
        for (index, id) in ids.enumerated() {
            let date = Date(timeIntervalSinceReferenceDate: -Double(index / 4))
            let hidden = index.isMultiple(of: 8)
            let finished = index.isMultiple(of: 3)
            records[id] = .init(page: finished ? 10 : 5, metadata: .init(lastRead: date, hidden: hidden))
            books[id] = Self.gallery(id)
            if !hidden && !finished { unfinished.append(id) }
        }
        var missing = Set<String>()
        let (library, _) = try await makeLibrary(records) { batch in
            batch.reversed().compactMap { missing.contains($0) ? nil : books[$0] }
        }
        let scenarios: [(String, Int?, Int)] = [
            ("home", 12, 0), ("intent", 1, 0), ("refill", 12, 64),
            ("overflow", 12, 192), ("exhausted", 12, ids.count), ("all", nil, 0)
        ]
        for (scenario, limit, missingCount) in scenarios {
            missing = Set(ids.prefix(missingCount))
            let expected = Array(unfinished.filter { !missing.contains($0) }.prefix(limit ?? ids.count))
            var samples = [Double]()
            var checksum = 0
            for pass in 0...7 {
                let start = CFAbsoluteTimeGetCurrent()
                let result = library.continueReading(limit: limit)
                let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1_000
                if pass > 0 { samples.append(elapsed) }
                XCTAssertEqual(result.map(\.id), expected)
                checksum = result.enumerated().reduce(0) { $0 + ($1.offset + 1) * (Int($1.element.id) ?? 0) }
            }
            let median = samples.sorted()[samples.count / 2]
            print("EH_PERF Reading \(scenario) n=\(ids.count) median_ms=\(median) samples_ms=\(samples) checksum=\(checksum)")
        }
    }
}
