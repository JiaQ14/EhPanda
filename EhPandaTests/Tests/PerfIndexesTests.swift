import CoreData
import CoreFoundation
import SQLite3
import XCTest

final class PerfIndexesTests: XCTestCase {
    private let entities = ["GalleryMO", "GalleryStateMO", "GalleryDetailMO"]
    private let indexedColumns: Set<String> = [
        "ZGALLERYMO.ZGID", "ZGALLERYSTATEMO.ZGID", "ZGALLERYDETAILMO.ZGID", "ZGALLERYMO.ZLASTOPENDATE"
    ]

    private func model(indexed: Bool) throws -> NSManagedObjectModel {
        // Pin both sides to the historical resource, even if the app moves to a later model.
        let bundle = Bundle.main
        let url = try XCTUnwrap(
            bundle.url(forResource: "Model 7", withExtension: "mom", subdirectory: "Model.momd")
            ?? bundle.url(forResource: "Model 7", withExtension: "omo", subdirectory: "Model.momd")
        )
        let original = try XCTUnwrap(NSManagedObjectModel(contentsOf: url))
        guard indexed else { return original }
        let prototype = try XCTUnwrap(original.copy() as? NSManagedObjectModel)
        for name in entities {
            let entity = try XCTUnwrap(prototype.entitiesByName[name])
            let keys = name == "GalleryMO" ? ["gid", "lastOpenDate"] : ["gid"]
            // Reassigning an already attached index can trigger Core Data's duplicate-name check.
            entity.indexes = try keys.map { key in
                let attribute = try XCTUnwrap(entity.attributesByName[key])
                let element = NSFetchIndexElementDescription(property: attribute, collationType: .binary)
                return NSFetchIndexDescription(name: "\(name)_\(key)", elements: [element])
            }
        }
        return prototype
    }

    private func withFixture<T>(_ body: (URL) throws -> T) throws -> T {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { XCTAssertNoThrow(try files.removeItem(at: directory)) }
        return try body(directory.appendingPathComponent("Fixture.sqlite"))
    }

    private func withStore(
        _ url: URL, model: NSManagedObjectModel, _ body: (NSManagedObjectContext, Double) throws -> Void
    ) throws {
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let options = [NSMigratePersistentStoresAutomaticallyOption: false, NSInferMappingModelAutomaticallyOption: false]
        let start = CFAbsoluteTimeGetCurrent()
        let store = try coordinator.addPersistentStore(
            ofType: NSSQLiteStoreType, configurationName: nil, at: url, options: options
        )
        let openMS = (CFAbsoluteTimeGetCurrent() - start) * 1000
        defer { XCTAssertNoThrow(try coordinator.remove(store)) }
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        try context.performAndWait {
            defer { context.reset() }
            try body(context, openMS)
        }
    }

    // Only inspect detached synthetic stores. Index names vary between Core Data releases.
    private func schema(_ url: URL) throws -> Set<String> {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        func check(_ code: Int32) throws {
            guard code == SQLITE_OK else {
                throw NSError(domain: "SQLite", code: Int(code), userInfo: [
                    NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))
                ])
            }
        }
        try check(sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil))
        let sql = """
            SELECT upper(idx.tbl_name || '.' || col.name)
            FROM sqlite_master AS idx JOIN pragma_index_info(idx.name) AS col
            WHERE idx.type = 'index' AND col.seqno = 0
            """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        try check(sqlite3_prepare_v2(db, sql, -1, &statement, nil))
        var columns = Set<String>()
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            if let value = sqlite3_column_text(statement, 0) { columns.insert(String(cString: value)) }
            result = sqlite3_step(statement)
        }
        if result != SQLITE_DONE { try check(result) }
        return columns.intersection(indexedColumns)
    }

    private func insert(_ gid: String, entity: String, in context: NSManagedObjectContext) -> NSManagedObject {
        let row = NSEntityDescription.insertNewObject(forEntityName: entity, into: context)
        row.setValue(gid, forKey: "gid")
        return row
    }

    private func recent(in context: NSManagedObjectContext) throws -> [String] {
        let request = NSFetchRequest<NSManagedObject>(entityName: "GalleryMO")
        request.predicate = NSPredicate(format: "lastOpenDate != nil")
        request.sortDescriptors = [NSSortDescriptor(key: "lastOpenDate", ascending: false)]
        request.fetchLimit = 10
        return try context.fetch(request).compactMap { $0.value(forKey: "gid") as? String }
    }

    func testNonuniqueGIDsAndHistoryChanges() throws {
        for indexed in [false, true] {
            try withFixture { url in
                try withStore(url, model: model(indexed: indexed)) { context, _ in
                    for entity in entities {
                        for _ in 0..<2 { _ = insert("1", entity: entity, in: context) }
                    }
                    for id in 2...12 {
                        let row = insert(String(id), entity: "GalleryMO", in: context)
                        row.setValue(Date(timeIntervalSinceReferenceDate: Double(id)), forKey: "lastOpenDate")
                    }
                    try context.save()
                    context.reset()
                    for entity in entities {
                        let request = NSFetchRequest<NSManagedObject>(entityName: entity)
                        request.predicate = NSPredicate(format: "gid == %@", "1")
                        XCTAssertEqual(try context.count(for: request), 2)
                    }
                    XCTAssertEqual(try recent(in: context), (3...12).reversed().map(String.init))
                    let request = NSFetchRequest<NSManagedObject>(entityName: "GalleryMO")
                    request.predicate = NSPredicate(format: "gid IN %@", ["11", "12"])
                    for row in try context.fetch(request) {
                        if row.value(forKey: "gid") as? String == "11" {
                            row.setValue(nil, forKey: "lastOpenDate")
                        } else {
                            context.delete(row)
                        }
                    }
                    try context.save()
                    context.reset()
                    XCTAssertEqual(try recent(in: context), (2...10).reversed().map(String.init))
                }
                XCTAssertEqual(try schema(url), indexed ? indexedColumns : [])
            }
        }
    }

    private enum Scenario: String, CaseIterable {
        case original, indexed, oldToIndexed
    }

    private func reopen(
        _ url: URL, source: NSManagedObjectModel, scenario: Scenario,
        _ body: (NSManagedObjectContext, Double) throws -> Void
    ) throws -> String {
        let before = try schema(url)
        XCTAssertEqual(before, scenario == .indexed ? indexedColumns : [])
        let metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(
            ofType: NSSQLiteStoreType, at: url, options: [NSReadOnlyPersistentStoreOption: true]
        )
        let target = try model(indexed: scenario != .original)
        let compatible = target.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata)
        let sameHashes = source.entityVersionHashesByName == target.entityVersionHashesByName
        var status = "compatible=\(compatible) hashes_equal=\(sameHashes) before=\(before.count)"
        if scenario != .oldToIndexed { XCTAssertTrue(compatible) }
        do {
            try withStore(url, model: target, body)
            status += " opened=true"
        } catch let error as NSError where scenario == .oldToIndexed && !compatible
            && error.domain == NSCocoaErrorDomain && error.code == NSPersistentStoreIncompatibleVersionHashError {
            status += " opened=false error=\(error.code)"
        }
        let after = try schema(url)
        if scenario != .oldToIndexed { XCTAssertEqual(after, before) }
        return status + " after=\(after.count) installed_all=\(after == indexedColumns) columns=\(after.sorted())"
    }

    func testExistingStoreWithIndexOnlyModel() throws {
        try withFixture { url in
            let original = try model(indexed: false)
            try withStore(url, model: original) { context, _ in
                let row = insert("42", entity: "GalleryMO", in: context)
                row.setValue(Date(timeIntervalSinceReferenceDate: 42), forKey: "lastOpenDate")
                try context.save()
            }
            let status = try reopen(url, source: original, scenario: .oldToIndexed) { context, _ in
                XCTAssertEqual(try recent(in: context), ["42"])
            }
            print("Indexes oldToIndexed fixture \(status)")
        }
    }

    private struct Sample {
        var milliseconds = [String: Double]()
        var checksum = 0
        var status = ""

        mutating func time<T>(_ key: String, _ work: () throws -> T) rethrows -> T {
            let start = CFAbsoluteTimeGetCurrent()
            let value = try work()
            milliseconds[key] = (CFAbsoluteTimeGetCurrent() - start) * 1000
            return value
        }
    }

    private func seed(_ context: NSManagedObjectContext, sample: inout Sample) throws {
        try sample.time("insert") {
            for batch in 0..<10 {
                try autoreleasepool {
                    for offset in 1...1000 {
                        let id = batch * 1000 + offset
                        let gid = String(id)
                        for entity in entities {
                            let row = insert(gid, entity: entity, in: context)
                            if entity == "GalleryMO", !id.isMultiple(of: 4) {
                                row.setValue(Date(timeIntervalSinceReferenceDate: Double(id)), forKey: "lastOpenDate")
                            }
                        }
                    }
                    try context.save()
                    context.reset()
                }
            }
        }
        let request = NSFetchRequest<NSManagedObject>(entityName: "GalleryMO")
        request.predicate = NSPredicate(format: "gid IN %@", (1...500).map(String.init))
        request.returnsObjectsAsFaults = false
        let rows = try context.fetch(request)
        XCTAssertEqual(rows.count, 500)
        let date = Date(timeIntervalSinceReferenceDate: -1)
        try sample.time("updateDates") {
            for row in rows { row.setValue(date, forKey: "lastOpenDate") }
            try context.save()
        }
    }

    private func read(_ context: NSManagedObjectContext, sample: inout Sample) throws {
        // A deterministic spread of 160 hits and 40 misses per entity.
        let keys = (0..<200).map { String($0.isMultiple(of: 5) ? 10_001 + $0 : ($0 * 7919) % 10_000 + 1) }
        let expected = keys.enumerated().map { $0.offset.isMultiple(of: 5) ? nil : $0.element }
        for entity in entities {
            let results = try sample.time(entity) {
                try keys.map { gid -> String? in
                    let request = NSFetchRequest<NSManagedObject>(entityName: entity)
                    request.predicate = NSPredicate(format: "gid == %@", gid)
                    request.fetchLimit = 1
                    return try context.fetch(request).first?.value(forKey: "gid") as? String
                }
            }
            XCTAssertEqual(results, expected)
            sample.checksum += results.compactMap { $0.flatMap(Int.init) }.reduce(0, +)
            context.reset()
        }
        let pages = try sample.time("recent10") {
            try (0..<100).map { _ in try recent(in: context) }
        }
        let top = (1...10_000).reversed().filter { !$0.isMultiple(of: 4) }.prefix(10).map(String.init)
        XCTAssertEqual(pages, Array(repeating: top, count: 100))
        sample.checksum += pages.joined().compactMap(Int.init).reduce(0, +)
        XCTAssertEqual(sample.checksum, 12_315_780)
        for entity in entities {
            let request = NSFetchRequest<NSManagedObject>(entityName: entity)
            XCTAssertEqual(try context.count(for: request), 10_000)
        }
        let updated = NSFetchRequest<NSManagedObject>(entityName: "GalleryMO")
        updated.predicate = NSPredicate(format: "lastOpenDate == %@", Date(timeIntervalSinceReferenceDate: -1) as NSDate)
        XCTAssertEqual(try context.count(for: updated), 500)
    }

    private func run(_ scenario: Scenario) throws -> Sample {
        try withFixture { url in
            var sample = Sample()
            let source = try model(indexed: scenario == .indexed)
            try withStore(url, model: source) { context, _ in
                try seed(context, sample: &sample)
            }
            if scenario == .oldToIndexed { sample.milliseconds.removeAll() }
            let status = try reopen(url, source: source, scenario: scenario) { context, openMS in
                sample.milliseconds["open"] = openMS
                try read(context, sample: &sample)
            }
            sample.status = status
            return sample
        }
    }

    func testBenchmark() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        var results = [Scenario: [Sample]]()
        let scenarios = Scenario.allCases
        for round in 0...5 {
            for index in scenarios.indices {
                let scenario = scenarios[(round + index) % scenarios.count]
                let sample = try autoreleasepool { try run(scenario) }
                if round > 0 { results[scenario, default: []].append(sample) }
            }
        }
        for scenario in scenarios {
            let samples = try XCTUnwrap(results[scenario])
            let first = try XCTUnwrap(samples.first)
            XCTAssertEqual(samples.count, 5)
            XCTAssertTrue(samples.allSatisfy { $0.status == first.status && $0.checksum == first.checksum })
            let prefix = "EH_PERF Indexes \(scenario.rawValue)"
            print("\(prefix) \(first.status) checksum=\(first.checksum)")
            for key in first.milliseconds.keys.sorted() {
                let times = try samples.map { try XCTUnwrap($0.milliseconds[key]) }
                print("\(prefix) \(key) median_ms=\(times.sorted()[times.count / 2]) samples_ms=\(times)")
            }
        }
    }
}
