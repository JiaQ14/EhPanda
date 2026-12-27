#if targetEnvironment(simulator)
import CoreData
import XCTest
@testable import EhPanda

final class PerfCleanupTests: XCTestCase {
    // Both versions run the actual startup method. Never attach to an existing app store.
    @MainActor private func withStore(
        _ body: (NSManagedObjectContext) async throws -> Void
    ) async throws {
        let container = PersistenceController.shared.container
        let coordinator = container.persistentStoreCoordinator
        let context = container.viewContext
        guard AppUtil.isTesting, coordinator.persistentStores.isEmpty,
              context.registeredObjects.isEmpty, !context.hasChanges else {
            return XCTFail("Expected an unused XCTest container")
        }
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let store = try coordinator.addPersistentStore(
            ofType: NSSQLiteStoreType, configurationName: nil, at: directory.appendingPathComponent("Test.sqlite")
        )
        defer {
            context.reset()
            XCTAssertNoThrow(try coordinator.remove(store))
        }
        try await body(context)
    }

    private let expired = Date(timeIntervalSinceReferenceDate: 100)
    private let bytes = Data(repeating: 17, count: 1024)
    private let fields = ["previewURLs", "imageURLs", "originalImageURLs", "thumbnailURLs"]

    @MainActor private func insert(
        _ id: Int, opened: Date?, context: NSManagedObjectContext
    ) {
        let row = NSEntityDescription.insertNewObject(forEntityName: "GalleryMO", into: context) as! GalleryMO
        row.gid = String(id)
        row.lastOpenDate = opened
    }

    @MainActor private func state(_ id: Int, in context: NSManagedObjectContext) -> GalleryStateMO {
        let row = NSEntityDescription.insertNewObject(forEntityName: "GalleryStateMO", into: context) as! GalleryStateMO
        row.gid = String(id)
        row.readingProgress = Int64(id)
        return row
    }

    @MainActor func testOnlyExpiredRowsLoseAllFourURLsAndRetainOtherFields() async throws {
        try await withStore { context in
            for index in 1...8 {
                if index != 7 {
                    insert(index, opened: index == 5 ? nil : index == 6 ? .now : expired, context: context)
                }
                let row = state(index, in: context)
                row.setValue(bytes, forKey: fields[index % 4])
                row.comments = bytes
                row.previewConfig = bytes
                row.tags = bytes
            }
            insert(8, opened: expired, context: context)
            insert(9, opened: expired, context: context)
            let duplicate = state(8, in: context)
            for field in fields { duplicate.setValue(bytes, forKey: field) }
            try context.save()
            context.reset()
            for _ in 0..<2 {
                await DatabaseClient.live.removeExpiredImageURLs()
                XCTAssertFalse(context.hasChanges)
                context.reset()
                let states = try context.fetch(GalleryStateMO.fetchRequest())
                XCTAssertEqual(states.count, 9)
                for row in states {
                    let index = try XCTUnwrap(Int(row.gid))
                    XCTAssertEqual(row.readingProgress, Int64(index))
                    if index != 8 {
                        XCTAssertEqual(row.comments, bytes)
                        XCTAssertEqual(row.previewConfig, bytes)
                        XCTAssertEqual(row.tags, bytes)
                    }
                    for field in fields {
                        let kept = (5...7).contains(index) && field == fields[index % 4]
                        XCTAssertEqual(row.value(forKey: field) as? Data, kept ? bytes : nil)
                    }
                }
            }
        }
    }

    #if !PERF_BASELINE
    @MainActor func testSparseHistoryCleansBothSidesOfBatchBoundaries() async throws {
        for count in [1, 249, 250, 251, 500, 1000, 1001] {
            try await withStore { context in
                for id in 1...count {
                    insert(id, opened: expired, context: context)
                    state(id, in: context).thumbnailURLs = bytes
                }
                // Mixed dates for the same ID still match if any history row is old.
                insert(count, opened: .now, context: context)
                state(count, in: context).previewURLs = bytes
                for id in (count + 1)...(count + 256) {
                    insert(id, opened: .now, context: context)
                    state(id, in: context).originalImageURLs = bytes
                }
                try context.save()
                context.reset()
                await DatabaseClient.live.removeExpiredImageURLs()
                XCTAssertFalse(context.hasChanges)
                context.reset()
                let rows = try context.fetch(GalleryStateMO.fetchRequest())
                XCTAssertEqual(rows.count, count + 257)
                for row in rows {
                    let id = try XCTUnwrap(Int(row.gid))
                    XCTAssertEqual(row.readingProgress, Int64(id))
                    XCTAssertNil(row.thumbnailURLs)
                    XCTAssertNil(row.previewURLs)
                    XCTAssertEqual(row.originalImageURLs, id > count ? bytes : nil)
                }
            }
        }
    }

    @MainActor func testExclusiveCutoffAndUncommittedWork() async throws {
        try await withStore { context in
            let boundary = Date(timeIntervalSinceReferenceDate: 500)
            insert(1, opened: expired, context: context)
            insert(2, opened: boundary, context: context)
            let old = state(1, in: context)
            old.previewURLs = bytes
            let current = state(2, in: context)
            current.thumbnailURLs = bytes
            try context.save()
            old.readingProgress = 77
            await DatabaseClient.live.removeExpiredImageURLs(before: boundary)
            XCTAssertTrue(context.hasChanges)
            XCTAssertEqual(old.previewURLs, bytes)
            try context.save()
            await DatabaseClient.live.removeExpiredImageURLs(before: boundary)
            XCTAssertNil(old.previewURLs)
            XCTAssertEqual(old.readingProgress, 77)
            XCTAssertEqual(current.thumbnailURLs, bytes)
        }
    }

    @MainActor func testReopenAndURLRefreshDuringCleanupProtectLaterBatches() async throws {
        try await checkConcurrentRefresh(count: 800)
        try await checkConcurrentRefresh(count: 1200)
    }

    @MainActor private func checkConcurrentRefresh(count: Int) async throws {
        try await withStore { context in
            for id in 1...count {
                insert(id, opened: expired, context: context)
                state(id, in: context).imageURLs = bytes
            }
            try context.save()
            context.reset()
            // Inject changes into the first save, targeting other rows not yet purged.
            @MainActor final class Changes {
                var protected = Set<String>()
            }
            let changes = Changes()
            let token = NotificationCenter.default.addObserver(
                forName: NSManagedObjectContext.willSaveObjectsNotification, object: context, queue: nil
            ) { _ in
                MainActor.assumeIsolated {
                    guard changes.protected.isEmpty else { return }
                    let candidates = (try? context.fetch(GalleryStateMO.fetchRequest()))?
                        .filter { !$0.hasChanges && $0.imageURLs != nil }
                    guard let candidates, candidates.count >= 2 else { return XCTFail("Expected more batches") }
                    changes.protected = [candidates[0].gid, candidates[1].gid]
                    candidates[0].previewURLs = Data([23])
                    let request = GalleryMO.fetchRequest()
                    request.predicate = NSPredicate(format: "gid == %@", candidates[1].gid)
                    (try? context.fetch(request))?.first?.lastOpenDate = .now
                }
            }
            defer { NotificationCenter.default.removeObserver(token) }
            await DatabaseClient.live.removeExpiredImageURLs()
            context.reset()
            XCTAssertEqual(changes.protected.count, 2)
            let rows = try context.fetch(GalleryStateMO.fetchRequest())
            XCTAssertEqual(rows.filter { $0.previewURLs == Data([23]) }.count, 1)
            XCTAssertEqual(Set(rows.filter { $0.imageURLs != nil }.map(\.gid)), changes.protected)
            await DatabaseClient.live.removeExpiredImageURLs()
            context.reset()
            let remaining = try context.fetch(GalleryStateMO.fetchRequest()).filter { $0.imageURLs != nil }
            XCTAssertEqual(remaining.count, 1)
            XCTAssertNil(remaining.first?.previewURLs)
        }
    }
    #endif

    @MainActor private final class MainGap {
        var last = DispatchTime.now().uptimeNanoseconds
        var longest: UInt64 = 0
        var done = false

        func sample() {
            let now = DispatchTime.now().uptimeNanoseconds
            longest = max(longest, now - last)
            last = now
            if !done {
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(1)) { [weak self] in
                    guard let self, !self.done else { return }
                    self.sample()
                }
            }
        }
    }

    @MainActor func testBenchmark() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        for (label, books, states, links, recent) in [
            ("small", 64, 48, 0, 0),
            ("empty", 16384, 4096, 0, 0),
            ("few", 16384, 4096, 32, 8),
            ("recent", 16384, 4096, 4096, 4096),
            ("activeOnly", 4096, 4096, 4096, 4096),
            ("full", 16384, 4096, 4096, 0),
            ("old1Empty", 16384, 16384, 0, 16383),
            ("old1", 16384, 16384, 16384, 16383),
            ("old32", 16384, 16384, 16384, 16352),
            ("old250", 16384, 16384, 16384, 16134),
            ("old251", 16384, 16384, 16384, 16133),
            ("old1000", 16384, 16384, 16384, 15384)
        ] {
            try await withStore { context in
                for id in 1...books {
                    insert(id, opened: id <= recent ? .now : expired, context: context)
                    if id <= states { _ = state(id, in: context) }
                    if id.isMultiple(of: 512) { try context.save(); context.reset() }
                }
                try context.save()
                context.reset()
                var samples = [Double]()
                var gaps = [Double]()
                var checksum = 0
                for iteration in 0...5 {
                    if links > 0 {
                        for row in try context.fetch(GalleryStateMO.fetchRequest()) {
                            let id = Int(row.gid)!
                            if id <= links { row.setValue(bytes, forKey: fields[id % 4]) }
                        }
                        try context.save()
                    }
                    context.reset()
                    // Drain main-queue work from resetting the entire synthetic store.
                    // Launch cleanup normally runs without a preceding mass edit.
                    await context.perform {}
                    let gap = MainGap()
                    gap.sample()
                    let start = DispatchTime.now().uptimeNanoseconds
                    await DatabaseClient.live.removeExpiredImageURLs()
                    let elapsed = DispatchTime.now().uptimeNanoseconds - start
                    gap.done = true
                    gap.sample()
                    if iteration > 0 {
                        samples.append(Double(elapsed) / 1e6)
                        gaps.append(Double(gap.longest) / 1e6)
                    }
                    XCTAssertFalse(context.hasChanges)
                    context.reset()
                    let rows = try context.fetch(GalleryStateMO.fetchRequest())
                    XCTAssertEqual(rows.count, states)
                    checksum = 0
                    for row in rows {
                        let id = Int(row.gid)!
                        let link = row.value(forKey: fields[id % 4]) as? Data
                        let expected = id <= links && id <= recent
                        guard row.readingProgress == Int64(id), link == (expected ? bytes : nil) else {
                            return XCTFail("Unexpected cleanup result for \(id)")
                        }
                        checksum += id + (link == nil ? 0 : id * 17)
                    }
                    context.reset()
                }
                for (metric, values) in [("total", samples), ("gap", gaps)] {
                    print("EH_PERF Cleanup \(label) \(metric) median_ms=\(values.sorted()[2]) samples_ms=\(values) checksum=\(checksum)")
                }
            }
        }
    }
}
#endif
