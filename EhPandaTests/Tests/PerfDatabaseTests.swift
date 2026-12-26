import CoreData
import CoreFoundation
import XCTest
@testable import EhPanda

final class PerfDatabaseTests: XCTestCase {
    @MainActor private func withDatabase(
        _ body: (NSManagedObjectContext, NSEntityDescription) throws -> Void
    ) throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }

        let model = try NSManagedObjectModel.managedObjectModel(forResource: CoreDataMigrationVersion.current().rawValue)
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let store = try coordinator.addPersistentStore(
            ofType: NSSQLiteStoreType, configurationName: nil, at: directory.appendingPathComponent("Fixture.sqlite")
        )
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        defer {
            context.reset()
            try? coordinator.remove(store)
        }
        try body(context, XCTUnwrap(model.entitiesByName["GalleryMO"]))
    }

    private func gallery(_ id: String, pages: Int, uploader: String? = nil, opened: Date? = nil) -> Gallery {
        Gallery(
            gid: id, token: "token-\(pages)", title: "Volume \(pages)", rating: 4.5,
            tags: [GalleryTag(rawNamespace: "tag-\(pages)", contents: [])], category: .manga,
            uploader: uploader, pageCount: pages, postedDate: Date(timeIntervalSinceReferenceDate: Double(pages)),
            coverURL: URL(fileURLWithPath: "/fixture/\(pages).jpg"), galleryURL: nil, lastOpenDate: opened
        )
    }

    #if !PERF_BASELINE
    @MainActor func testPendingChangesAndInputOrderSurviveSave() async throws {
        try withDatabase { context, entity in
            func insert(_ id: String) -> GalleryMO {
                let row = GalleryMO(entity: entity, insertInto: context)
                row.gid = id
                return row
            }
            let changed = insert("1")
            let deleted = insert("2")
            let fault = insert("3")
            fault.uploader = "stored"
            try context.save()
            context.refresh(fault, mergeChanges: false)
            let first = Date(timeIntervalSinceReferenceDate: 100)
            let later = Date(timeIntervalSinceReferenceDate: 200)
            changed.lastOpenDate = first
            changed.uploader = "pending"
            context.delete(deleted)
            let inserted = insert("4")
            inserted.lastOpenDate = first
            let state = NSEntityDescription.insertNewObject(forEntityName: "GalleryStateMO", into: context)
            state.setValue("4", forKey: "gid")

            let last = gallery("5", pages: 55, opened: later)
            try DatabaseClient.upsertGalleries([
                gallery("1", pages: 11, opened: later), gallery("2", pages: 22),
                gallery("5", pages: 5, uploader: "initial", opened: first),
                gallery("3", pages: 33), gallery("4", pages: 44),
                gallery("5", pages: 50, uploader: "replacement"), last,
                gallery("", pages: 66), gallery("invalid", pages: 77)
            ], in: context)
            XCTAssertTrue(deleted.isDeleted)
            XCTAssertEqual(changed.pageCount, 11)
            XCTAssertEqual(inserted.pageCount, 44)
            XCTAssertEqual(fault.uploader, "stored")
            try context.save()
            context.reset()

            let rows = try context.fetch(GalleryMO.fetchRequest()).sorted { $0.gid < $1.gid }
            XCTAssertEqual(rows.map(\.gid), ["1", "2", "3", "4", "5"])
            XCTAssertEqual(rows.map(\.pageCount), [11, 22, 33, 44, 55])
            XCTAssertEqual(rows.map(\.lastOpenDate), [first, nil, nil, first, first])
            XCTAssertEqual(rows.map(\.uploader), ["pending", nil, "stored", nil, "replacement"])
            let saved = try XCTUnwrap(rows.last).toEntity()
            XCTAssertEqual(saved.title, last.title)
            XCTAssertEqual(saved.token, last.token)
            XCTAssertEqual(saved.tags, last.tags)
            XCTAssertEqual(saved.coverURL, last.coverURL)
            XCTAssertEqual(saved.postedDate, last.postedDate)
        }
    }

    @MainActor func testMultipleBatchesAndDuplicateStoredIDs() async throws {
        try withDatabase { context, entity in
            for id in ["1", "250", "501", "501"] {
                let row = GalleryMO(entity: entity, insertInto: context)
                row.gid = id
            }
            try context.save()
            context.reset()
            let input = (1...501).map { gallery(String($0), pages: $0) }
            try DatabaseClient.upsertGalleries(input + [gallery("1", pages: 600)], in: context)
            try context.save()
            context.reset()

            let rows = try context.fetch(GalleryMO.fetchRequest())
            XCTAssertEqual(rows.count, 502)
            XCTAssertEqual(Set(rows.map(\.gid)), Set(input.map(\.id)))
            XCTAssertEqual(rows.first { $0.gid == "1" }?.pageCount, 600)
            XCTAssertEqual(rows.first { $0.gid == "250" }?.pageCount, 250)
            XCTAssertEqual(rows.filter { $0.gid == "501" }.map(\.pageCount).sorted(), [0, 501])
        }
    }
    #endif

    #if PERF_BASELINE
    // 6bd2285d hardwires its viewContext. Mirror its lookup and write loop on the fixture only.
    @MainActor private func baselineUpsert(
        _ galleries: [Gallery], in context: NSManagedObjectContext, entity: NSEntityDescription
    ) throws {
        for gallery in galleries.filter({ $0.id.isValidGID }) {
            let predicate = NSPredicate(format: "gid == %@", gallery.gid)
            var matches = [NSManagedObject]()
            for object in context.registeredObjects where !object.isFault {
                guard object.entity.attributesByName.keys.contains("gid"),
                      predicate.evaluate(with: object) else { continue }
                matches.append(object)
            }
            var stored = (matches as? [GalleryMO])?.first
            if stored == nil {
                let request = GalleryMO.fetchRequest()
                request.predicate = predicate
                request.fetchLimit = 1
                stored = try context.fetch(request).first
            }
            // Explicitly use the fixture's entity; GalleryMO(context:) would also see the app model.
            let row = stored ?? GalleryMO(entity: entity, insertInto: context)
            if stored == nil {
                row.gid = gallery.gid
                row.lastOpenDate = gallery.lastOpenDate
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
    #endif

    @MainActor func testBenchmark() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        let batch = (1793...2112).map { gallery(String($0), pages: $0) }
        let input = batch + batch.suffix(16).map { gallery($0.id, pages: $0.pageCount + 1000) }
        var samples = [Double]()
        var checksum: Int64 = 0

        for iteration in 0...7 {
            try autoreleasepool {
                try withDatabase { context, entity in
                    for id in 1...2048 {
                        let row = GalleryMO(entity: entity, insertInto: context)
                        row.gid = String(id)
                    }
                    try context.save()
                    context.reset()

                    let start = CFAbsoluteTimeGetCurrent()
                    #if PERF_BASELINE
                    try baselineUpsert(input, in: context, entity: entity)
                    #else
                    try DatabaseClient.upsertGalleries(input, in: context)
                    #endif
                    try context.save()
                    let milliseconds = (CFAbsoluteTimeGetCurrent() - start) * 1000
                    if iteration > 0 { samples.append(milliseconds) }

                    context.reset()
                    let rows = try context.fetch(GalleryMO.fetchRequest())
                    XCTAssertEqual(rows.count, 2112)
                    XCTAssertEqual(Set(rows.map(\.gid)).count, 2112)
                    checksum = rows.reduce(Int64(0)) { $0 + $1.pageCount }
                    XCTAssertEqual(checksum, 640800)
                }
            }
        }
        let median = samples.sorted()[samples.count / 2]
        print("EH_PERF Database cacheGalleries median_ms=\(median) samples_ms=\(samples) checksum=\(checksum)")
    }
}
