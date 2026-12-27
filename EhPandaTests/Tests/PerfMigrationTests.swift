import ComposableArchitecture
import CoreData
import CoreFoundation
import SQLite3
import SwiftUI
import XCTest
@testable import EhPanda

#if targetEnvironment(simulator)
final class PerfMigrationOverlayTests: XCTestCase {
    private struct Overlay: View {
        let store: StoreOf<MigrationReducer>
        var body: some View {
            GeometryReader { proxy in
                ZStack {
                    Color.black.ignoresSafeArea()
                    MigrationView(store: store)
                        .opacity(store.databaseState != .idle ? 1 : 0)
                        .animation(.linear(duration: 0.5), value: store.databaseState)
                }
                .environment(\.windowSize, proxy.size)
                .navigationViewStyle(.stack)
            }
        }
    }

    // This is deliberately not MigrationReducer. No action in this fixture
    // may start a real database operation, especially the destructive action.
    @MainActor private func makeStore() -> StoreOf<MigrationReducer> {
        Store(initialState: MigrationReducer.State()) {
            BindingReducer<MigrationReducer.State, MigrationReducer.Action, MigrationReducer.Action>()
            Reduce<MigrationReducer.State, MigrationReducer.Action> { state, action in
                switch action {
                case .prepareDatabaseDone(let error), .dropDatabaseDone(let error):
                    state.databaseState = error.map(LoadingState.failed) ?? .idle
                case .setNavigation(let route):
                    state.route = route
                case .dropDatabase:
                    state.route = nil
                    state.databaseState = .loading
                default: break
                }
                return .none
            }
        }
    }

    @MainActor private func sample(
        _ window: UIWindow, dark: Bool = false
    ) throws -> (rect: CGRect, ink: Int, background: Int, label: CGRect) {
        let size = window.bounds.size
        let width = Int(size.width), height = Int(size.height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let pixels = try XCTUnwrap(image.cgImage)
        var bytes = [UInt8](repeating: 0, count: width * height)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ))
            context.draw(pixels, in: CGRect(origin: .zero, size: size))
        }
        var ink = 0
        var rect = CGRect.null
        var label = CGRect.null
        for y in (height / 4)..<(3 * height / 4) {
            for x in 0..<width {
                let value = bytes[y * width + x]
                if dark ? value > 48 : value < 207 {
                    let pixel = CGRect(x: x, y: y, width: 1, height: 1)
                    rect = rect.union(pixel)
                    // Exclude the rotating activity glyph: its dim spokes
                    // cross the threshold at different positions each frame.
                    if abs(x - width / 2) > 18 { label = label.union(pixel) }
                    ink += 1
                }
            }
        }
        return (rect, ink, Int(bytes[(height / 3) * width + 12]), label)
    }

    @MainActor func testOverlayLoadingRecoveryAndFade() async throws {
        let scene = try await performanceWindowScene()
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .light
        let store = makeStore()
        let host = UIHostingController(rootView: Overlay(store: store))
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        window.rootViewController = host
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(400))
        let (loading, amount, background, title) = try sample(window)
        let center = window.safeAreaLayoutGuide.layoutFrame
        print("EH_PERF Overlay safe=\(center) loading=\(loading) label=\(title) ink=\(amount) bg=\(background)")
        XCTAssertGreaterThan(amount, 80)
        XCTAssertGreaterThan(background, 245)
        XCTAssertEqual(loading.midX, center.midX, accuracy: 12)
        XCTAssertEqual(loading.midY, center.midY, accuracy: 12)
        XCTAssertGreaterThan(title.width, 38)
        window.overrideUserInterfaceStyle = .dark
        try await Task.sleep(for: .milliseconds(400))
        let (_, _, black, night) = try sample(window, dark: true)
        XCTAssertLessThan(black, 10)
        XCTAssertEqual(night.midY, title.midY, accuracy: 2)
        window.overrideUserInterfaceStyle = .light
        store.send(.prepareDatabaseDone(.databaseCorrupted("fixture")))
        try await Task.sleep(for: .milliseconds(800))
        let (failed, errorInk, _, _) = try sample(window)
        print("EH_PERF Overlay recovery=\(failed) ink=\(errorInk)")
        XCTAssertGreaterThan(errorInk, amount)
        XCTAssertNil(host.presentedViewController)

        for attempt in 0..<3 {
            store.send(.setNavigation(.dropDialog))
            for _ in 0..<40 where host.presentedViewController == nil {
                try await Task.sleep(for: .milliseconds(50))
            }
            let presented = try XCTUnwrap(host.presentedViewController)
            try await Task.sleep(for: .milliseconds(500))
            print("EH_PERF Overlay dialog=\(type(of: presented)) attempt=\(attempt)")
            let dialog = try XCTUnwrap(presented as? UIAlertController)
            let destructive = dialog.actions.filter { $0.style == .destructive }
            XCTAssertEqual(destructive.count, 1)
            XCTAssertEqual(destructive.first?.title, L10n.Localizable.ConfirmationDialog.Button.dropDatabase)
            XCTAssertEqual(dialog.message, L10n.Localizable.ConfirmationDialog.Title.dropDatabase)
            XCTAssertEqual(store.databaseState, .failed(.databaseCorrupted("fixture")))
            store.send(.setNavigation(nil))
            for _ in 0..<40 where host.presentedViewController != nil {
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertNil(host.presentedViewController)
            if attempt == 0 { continue }
            store.send(.dropDatabase)
            try await Task.sleep(for: .milliseconds(700))
            let retry = try sample(window)
            print("EH_PERF Overlay retry=\(retry.label)")
            XCTAssertEqual(retry.label.midY, title.midY, accuracy: 2)
            XCTAssertEqual(retry.label.width, title.width, accuracy: 2)
            if attempt == 1 {
                store.send(.dropDatabaseDone(.databaseCorrupted("fixture")))
                try await Task.sleep(for: .milliseconds(800))
                let next = try sample(window)
                XCTAssertEqual(next.rect.midY, failed.midY, accuracy: 4)
                XCTAssertEqual(next.rect.width, failed.width, accuracy: 4)
            }
        }
        store.send(.dropDatabaseDone(nil))
        try await Task.sleep(for: .milliseconds(200))
        let fading = try sample(window).background
        try await Task.sleep(for: .milliseconds(600))
        let finished = try sample(window).background
        print("EH_PERF Overlay fading=\(fading) finished=\(finished)")
        XCTAssertLessThan(finished, 10)
        XCTAssertEqual(store.databaseState, .idle)
        XCTAssertNil(host.presentedViewController)
    }
}
#endif

#if !PERF_BASELINE
final class PerfMigrationTests: XCTestCase {
    private typealias Version = CoreDataMigrationVersion
    private let migrator = CoreDataMigrator()
    private let galleries = ["GalleryMO", "GalleryStateMO", "GalleryDetailMO"]
    private let indexes = [
        "ZGALLERYDETAILMO.ZGID", "ZGALLERYMO.ZGID", "ZGALLERYMO.ZLASTOPENDATE", "ZGALLERYSTATEMO.ZGID"
    ]

    private func model(_ version: Version) throws -> NSManagedObjectModel {
        try NSManagedObjectModel.managedObjectModel(forResource: version.rawValue)
    }

    private func withFixture<T>(_ body: (URL) throws -> T) throws -> T {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { XCTAssertNoThrow(try files.removeItem(at: directory)) }
        return try body(directory.appendingPathComponent("Fixture.sqlite"))
    }

    private func withStore<T>(
        _ url: URL, _ model: NSManagedObjectModel, _ body: (NSManagedObjectContext) throws -> T
    ) throws -> T {
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let store = try coordinator.addPersistentStore(at: url, options: [
            NSMigratePersistentStoresAutomaticallyOption: false, NSInferMappingModelAutomaticallyOption: false
        ])
        defer { XCTAssertNoThrow(try coordinator.remove(store)) }
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        return try context.performAndWait {
            defer { context.reset() }
            return try body(context)
        }
    }

    // Only query detached fixtures. Keep duplicates and reject composite, partial or unique substitutes.
    private func physicalIndexes(_ url: URL) throws -> [String] {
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
            SELECT upper(t.name || '.' || c.name)
            FROM sqlite_master t JOIN pragma_index_list(t.name) i JOIN pragma_index_info(i.name) c
            WHERE t.type = 'table' AND upper(t.name) IN ('ZGALLERYMO','ZGALLERYDETAILMO','ZGALLERYSTATEMO')
              AND i."unique" = 0 AND i.partial = 0
            GROUP BY t.name, i.name HAVING count(*) = 1 AND upper(c.name) IN ('ZGID','ZLASTOPENDATE')
            ORDER BY 1
            """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        try check(sqlite3_prepare_v2(db, sql, -1, &statement, nil))
        var columns = [String]()
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            columns.append(String(cString: sqlite3_column_text(statement, 0)))
            status = sqlite3_step(statement)
        }
        if status != SQLITE_DONE { try check(status) }
        return columns
    }

    private func seed(_ url: URL, _ model: NSManagedObjectModel) throws {
        try withStore(url, model) { context in
            for (name, entity) in model.entitiesByName {
                let attributes = entity.attributesByName.values.sorted { $0.name < $1.name }
                for (row, gid) in ["42", "42", "73"].enumerated() {
                    let object = NSEntityDescription.insertNewObject(forEntityName: name, into: context)
                    for (column, attribute) in attributes.enumerated() {
                        let key = attribute.name
                        let token = "\(name)-\(key)-\(row)"
                        let link = "https://fixture.invalid/\(token)"
                        let number = 100 * (row + 1) + column
                        let value: Any
                        switch attribute.attributeType {
                        case .stringAttributeType:
                            value = key == "gid" ? gid : (key.hasSuffix("URL") ? link : token)
                        case .URIAttributeType: value = try XCTUnwrap(URL(string: link))
                        case .dateAttributeType: value = Date(timeIntervalSinceReferenceDate: Double(number) + 0.25)
                        case .integer64AttributeType: value = Int64(number) + 4_294_967_296
                        case .floatAttributeType: value = Float(number) + 0.5
                        case .booleanAttributeType: value = row != 1
                        case .binaryDataAttributeType: value = Data([0, 255, 128]) + Data(token.utf8)
                        default:
                            XCTFail("Unhandled \(key)")
                            continue
                        }
                        object.setValue(row == 1 && attribute.isOptional ? nil : value, forKey: key)
                    }
                }
            }
            try context.save()
        }
    }

    // A multiset per entity: neither object IDs nor fetch order are stable across migrations.
    private typealias Snapshot = [String: [NSDictionary: Int]]

    private func snapshot(_ url: URL, _ model: NSManagedObjectModel, checkSeed: Bool = false) throws -> Snapshot {
        try withStore(url, model) { context in
            var result = Snapshot()
            for (name, entity) in model.entitiesByName {
                let request = NSFetchRequest<NSDictionary>(entityName: name)
                request.resultType = .dictionaryResultType
                request.propertiesToFetch = Array(entity.attributesByName.values)
                let rows = try context.fetch(request)
                XCTAssertEqual(rows.count, 3, name)
                if galleries.contains(name) {
                    XCTAssertEqual(rows.compactMap { $0["gid"] as? String }.sorted(), ["42", "42", "73"], name)
                }
                if checkSeed {
                    for (key, attribute) in entity.attributesByName {
                        let values = rows.compactMap { $0[key] }.filter { !($0 is NSNull) }
                        XCTAssertEqual(values.count, attribute.isOptional ? 2 : 3, "\(name).\(key)")
                    }
                }
                for row in rows { result[name, default: [:]][row, default: 0] += 1 }
            }
            return result
        }
    }

    private func verifyReopens(_ url: URL, expected: Snapshot, from source: Version) throws {
        XCTAssertEqual(try physicalIndexes(url), indexes, source.rawValue)
        for _ in 0..<2 {
            XCTAssertFalse(try migrator.requiresMigration(at: url, toVersion: .version8), source.rawValue)
            XCTAssertEqual(try snapshot(url, model(.version8)), expected, source.rawValue)
        }
        XCTAssertEqual(try physicalIndexes(url), indexes, source.rawValue)
    }

    func testEveryLegacyStoreMatchesVersion7Reference() throws {
        let sources: [Version] = [.version1, .version2, .version3, .version4, .version5, .version6, .version7]
        for source in sources {
            try withFixture { url in
                try seed(url, model(source))
                XCTAssertFalse(try migrator.requiresMigration(at: url, toVersion: source), source.rawValue)
                XCTAssertTrue(try migrator.requiresMigration(at: url, toVersion: .version8), source.rawValue)
                XCTAssertEqual(try physicalIndexes(url), [])

                // Branch the same SQLite store (including WAL) before either migration.
                let reference = url.deletingLastPathComponent().appendingPathComponent("Reference.sqlite")
                try NSPersistentStoreCoordinator.replaceStore(at: reference, withStoreAt: url)
                if source != .version7 { try migrator.migrateStore(at: reference, toVersion: .version7) }
                let expected = try snapshot(reference, model(.version7), checkSeed: source == .version7)
                try migrator.migrateStore(at: url, toVersion: .version8)
                try verifyReopens(url, expected: expected, from: source)
            }
        }
    }

    func testFreshStoreAndCurrentModel() throws {
        XCTAssertEqual(try Version.current(), .version8)
        XCTAssertEqual(Version.version7.nextVersion(), .version8)
        let resource = try XCTUnwrap(Bundle.main.url(forResource: "Model", withExtension: "momd"))
        let current = try XCTUnwrap(NSManagedObjectModel(contentsOf: resource))
        let old = try model(.version7).entityVersionHashesByName
        let new = try model(.version8).entityVersionHashesByName
        XCTAssertEqual(current.entityVersionHashesByName, new)
        XCTAssertEqual(Set(new.keys.filter { new[$0] != old[$0] }), Set(galleries))
        try withFixture { url in
            XCTAssertFalse(try migrator.requiresMigration(at: url, toVersion: .version8))
            try seed(url, current)
            XCTAssertEqual(try physicalIndexes(url), indexes)
            let before = try snapshot(url, current, checkSeed: true)
            XCTAssertNoThrow(try migrator.migrateStore(at: url, toVersion: .version8))
            XCTAssertThrowsError(try migrator.migrateStore(at: url, toVersion: .version7))
            try verifyReopens(url, expected: before, from: .version8)
        }
    }

    func testUnknownVersionPreservesRows() throws {
        try withFixture { url in
            let unknown = try XCTUnwrap(model(.version7).copy() as? NSManagedObjectModel)
            let entity = try XCTUnwrap(unknown.entitiesByName["GalleryMO"])
            entity.versionHashModifier = "unknown-test-version"
            try seed(url, unknown)
            let before = try snapshot(url, unknown)
            XCTAssertTrue(try migrator.requiresMigration(at: url, toVersion: .version8))
            XCTAssertThrowsError(try migrator.migrateStore(at: url, toVersion: .version8))
            XCTAssertEqual(try snapshot(url, unknown), before)
        }
    }

    func testInvalidStorePreservesBytes() throws {
        try withFixture { url in
            let original = Data(repeating: 0xA5, count: 4_096)
            try original.write(to: url)
            XCTAssertThrowsError(try migrator.migrateStore(at: url, toVersion: .version8))
            XCTAssertEqual(try Data(contentsOf: url), original)
        }
    }

    // MARK: - Benchmark

    private func seedLargeStore(_ url: URL) throws {
        try withStore(url, model(.version7)) { context in
            for batch in 0..<10 {
                try autoreleasepool {
                    for offset in 1...1_000 {
                        let id = batch * 1_000 + offset
                        for name in galleries {
                            let row = NSEntityDescription.insertNewObject(forEntityName: name, into: context)
                            row.setValue(String(id), forKey: "gid")
                            if name == "GalleryMO", !id.isMultiple(of: 4) {
                                row.setValue(Date(timeIntervalSinceReferenceDate: Double(id)), forKey: "lastOpenDate")
                            }
                        }
                    }
                    try context.save()
                    context.reset()
                }
            }
        }
    }

    private struct Sample {
        var metrics = [String: Double]()
        var checksum = 0

        mutating func time<T>(_ key: String, _ body: () throws -> T) rethrows -> T {
            let start = CFAbsoluteTimeGetCurrent()
            let value = try body()
            metrics[key] = (CFAbsoluteTimeGetCurrent() - start) * 1_000
            return value
        }
    }

    private func benchmarkRound(_ url: URL) throws -> Sample {
        var sample = Sample()
        try seedLargeStore(url)
        for version in [Version.version7, .version8] {
            let prefix = version == .version7 ? "v7" : "v8"
            if version == .version8 {
                try sample.time("migrate") { try migrator.migrateStore(at: url, toVersion: version) }
            }
            XCTAssertEqual(try physicalIndexes(url), version == .version7 ? [] : indexes)
            XCTAssertEqual(try migrator.requiresMigration(at: url, toVersion: .version8), version == .version7)
            try withStore(url, model(version)) { context in
                var checksum = 0
                // Same hit/miss distribution as PerfIndexesTests, on the real persisted models.
                let keys = (0..<200).map { String($0.isMultiple(of: 5) ? 10_001 + $0 : ($0 * 7919) % 10_000 + 1) }
                for name in galleries {
                    let hits = try sample.time("\(prefix).\(name)") {
                        try keys.map { key -> String? in
                            let request = NSFetchRequest<NSManagedObject>(entityName: name)
                            request.predicate = NSPredicate(format: "gid == %@", key)
                            request.fetchLimit = 1
                            return try context.fetch(request).first?.value(forKey: "gid") as? String
                        }
                    }
                    XCTAssertEqual(hits, keys.enumerated().map { $0.offset.isMultiple(of: 5) ? nil : $0.element })
                    checksum += hits.compactMap { $0.flatMap(Int.init) }.reduce(0, +)
                    XCTAssertEqual(try context.count(for: NSFetchRequest<NSManagedObject>(entityName: name)), 10_000)
                    context.reset()
                }
                let pages = try sample.time("\(prefix).recent10") {
                    try (0..<100).map { _ in
                        let request = NSFetchRequest<NSManagedObject>(entityName: "GalleryMO")
                        request.predicate = NSPredicate(format: "lastOpenDate != nil")
                        request.sortDescriptors = [NSSortDescriptor(key: "lastOpenDate", ascending: false)]
                        request.fetchLimit = 10
                        return try context.fetch(request).compactMap { $0.value(forKey: "gid") as? String }
                    }
                }
                let top = (1...10_000).reversed().filter { !$0.isMultiple(of: 4) }.prefix(10).map(String.init)
                XCTAssertEqual(pages, Array(repeating: top, count: 100))
                checksum += pages.joined().compactMap(Int.init).reduce(0, +)
                XCTAssertEqual(checksum, 12_315_780)
                sample.checksum = checksum
            }
            let files = try FileManager.default.contentsOfDirectory(
                at: url.deletingLastPathComponent(), includingPropertiesForKeys: [.fileSizeKey]
            )
            sample.metrics["\(prefix).disk"] = try files.reduce(0.0) { total, file in
                total + Double(try XCTUnwrap(file.resourceValues(forKeys: [.fileSizeKey]).fileSize))
            }
        }
        return sample
    }

    func testBenchmark() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        let samples = try (0...5).map { _ in try autoreleasepool { try withFixture(benchmarkRound) } }.dropFirst()
        let first = try XCTUnwrap(samples.first)
        XCTAssertEqual(samples.count, 5)
        XCTAssertTrue(samples.allSatisfy { $0.checksum == first.checksum })
        print("EH_PERF Migration rows=3x10000 checksum=\(first.checksum)")
        for key in first.metrics.keys.sorted() {
            let values = try samples.map { try XCTUnwrap($0.metrics[key]) }
            let unit = key.hasSuffix(".disk") ? "bytes" : "ms"
            let median = values.sorted()[values.count / 2]
            print("EH_PERF Migration \(key) median_\(unit)=\(median) samples_\(unit)=\(values)")
        }
    }
}
#endif
