import CoreData
import CoreFoundation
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
