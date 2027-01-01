import CoreData
import CoreFoundation
import ComposableArchitecture
import SwiftUI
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
    // Use the fixture's entity descriptions, not the app host's managed object model.
    @MainActor private func visualHistory(
        _ id: String, in context: NSManagedObjectContext, opened: Date?, cover: URL? = nil
    ) throws {
        let entity = try XCTUnwrap(NSEntityDescription.entity(forEntityName: "GalleryMO", in: context))
        let gallery = GalleryMO(entity: entity, insertInto: context)
        gallery.gid = id
        gallery.lastOpenDate = opened
        gallery.coverURL = cover
    }

    @MainActor private func visualState(
        _ id: String, in context: NSManagedObjectContext, progress: Int, data: Data?
    ) throws {
        let entity = try XCTUnwrap(NSEntityDescription.entity(forEntityName: "GalleryStateMO", in: context))
        let state = GalleryStateMO(entity: entity, insertInto: context)
        state.gid = id
        state.readingProgress = Int64(progress)
        state.imageURLs = data
    }

    @MainActor func testVisualPageHistoryIsReadOnlyAndBounded() throws {
        try withDatabase { context, _ in
            for number in 1...14 {
                let id = String(number)
                let date = number == 14 ? nil : Date(timeIntervalSince1970: Double(number))
                try visualHistory(id, in: context, opened: date, cover: URL(fileURLWithPath: "/fixture/60.jpg"))
                guard number != 11 else { continue }
                var urls = [Int: URL]()
                for index in 1...60 {
                    urls[index] = URL(string: "https://example.org/\(id)/\(index)")
                }
                urls[30] = URL(fileURLWithPath: "/fixture/30")
                urls[0] = URL(string: "https://example.org/invalid")
                try visualState(id, in: context, progress: 31, data: urls.toData())
            }
            try context.save()
            let pages = try DatabaseClient.recentVisualPages(in: context)
            XCTAssertEqual(pages.prefix(3).map(\.gid), ["13", "12", "10"])
            XCTAssertEqual(pages.first?.url.lastPathComponent, "31")
            XCTAssertEqual(Set(pages.map(\.gid)), Set((2...13).filter { $0 != 11 }.map(String.init)))
            XCTAssertTrue(pages.allSatisfy { $0.url.scheme == "https" && $0.url.lastPathComponent != "invalid" })
            XCTAssertLessThanOrEqual(pages.count, 12 * 20)
            XCTAssertFalse(context.hasChanges)
        }
    }

    @MainActor func testVisualPageHistoryBackfillsInvalidAndDuplicateURLs() throws {
        try withDatabase { context, _ in
            let cover = try XCTUnwrap(URL(string: "https://example.org/cover"))
            try visualHistory("1", in: context, opened: .now, cover: cover)
            var urls = [Int: URL]()
            for page in 1...80 { urls[page] = URL(string: "https://example.org/\(page)") }
            for page in 21...59 { urls[page] = page.isMultiple(of: 2) ? cover : URL(fileURLWithPath: "/fixture") }
            urls[60] = urls[20]
            urls[19] = URL(string: "ftp://example.org/19")
            urls[61] = URL(string: "https:///61")
            urls[18] = URL(string: "http://example.org/18")
            try visualState("1", in: context, progress: 40, data: urls.toData())
            try context.save()
            context.reset()
            let pages = try DatabaseClient.recentVisualPages(in: context)
            let expected = ["cover", "20", "18", "62", "17", "63", "16", "64", "15", "65", "14",
                            "66", "13", "67", "12", "68", "11", "69", "10", "70", "9"]
            XCTAssertEqual(pages.map(\.url.lastPathComponent), expected)
            XCTAssertEqual(Set(pages.map(\.url)).count, 21)
            XCTAssertFalse(context.hasChanges)
        }
    }

    @MainActor func testVisualPageHistoryMalformedEntryDoesNotEraseNearbyPages() throws {
        try withDatabase { context, _ in
            try visualHistory("1", in: context, opened: .now)
            let damaged = #"{"1":"https://example.org/1","2":null,"3":42,"4":"https://example.org/4"}"#
            try visualState("1", in: context, progress: 3, data: Data(damaged.utf8))
            try context.save()
            let pages = try DatabaseClient.recentVisualPages(in: context)
            XCTAssertEqual(pages.map(\.url.lastPathComponent), ["4", "1"])
        }
    }

    @MainActor func testVisualPageHistorySparseKeysAndProgressExtremes() throws {
        try withDatabase { context, _ in
            let indices = [Int.min, 0, 1, 2, 25, 26, 99_000, Int.max - 24, Int.max]
            var urls = [Int: URL]()
            for page in indices { urls[page] = URL(string: "https://example.org/\(page)") }
            let cover = try XCTUnwrap(URL(string: "https://example.org/cover"))
            for id in 1...4 {
                try visualHistory(String(id), in: context, opened: Date(timeIntervalSince1970: Double(id)),
                                  cover: id >= 3 ? cover : nil)
            }
            try visualState("1", in: context, progress: Int.min, data: urls.toData())
            try visualState("2", in: context, progress: Int.max, data: urls.toData())
            try visualState("3", in: context, progress: 1, data: Data("broken".utf8))
            try context.save()
            let pages = try DatabaseClient.recentVisualPages(in: context)
            let expected = indices.filter { $0 > 0 }.map(String.init)
            XCTAssertEqual(pages.filter { $0.gid == "1" }.map(\.url.lastPathComponent), expected)
            XCTAssertEqual(pages.filter { $0.gid == "2" }.map(\.url.lastPathComponent), Array(expected.reversed()))
            XCTAssertEqual(pages.prefix(6).map(\.gid), ["4", "3", "2", "1", "2", "1"])
            XCTAssertEqual(pages.prefix(2).map(\.url), [cover, cover])
        }
    }

    @MainActor func testVisualPageHistoryMatchesReferenceOrderAcrossGaps() throws {
        try withDatabase { context, _ in
            let cover = try XCTUnwrap(URL(string: "https://example.org/cover"))
            var expected = [String: [URL]]()
            for step in 1...12 {
                let id = String(step)
                let progress = step * 31
                try visualHistory(id, in: context, opened: Date(timeIntervalSince1970: Double(step)), cover: cover)
                var urls = [Int: URL]()
                for page in stride(from: 1, through: 420, by: step) {
                    urls[page] = page.isMultiple(of: 7) ? cover : URL(string: "https://example.org/\(page % 83)")
                }
                try visualState(id, in: context, progress: progress, data: urls.toData())
                let ordered = urls.keys.sorted {
                    (abs($0 - progress), $0) < (abs($1 - progress), $1)
                }
                var seen = Set([cover])
                let distinct = ordered.compactMap { urls[$0] }.filter { seen.insert($0).inserted }
                expected[id] = [cover] + distinct.prefix(20)
            }
            try context.save()
            context.reset()
            let pages = try DatabaseClient.recentVisualPages(in: context)
            for (id, urls) in expected {
                XCTAssertEqual(pages.filter { $0.gid == id }.map(\.url), urls, "Key stride: \(id)")
            }
        }
    }

    @MainActor func testVisualPageHistoryCost() throws {
        try withDatabase { context, _ in
            var urls = [Int: URL]()
            for page in 1...1_000 { urls[page] = URL(string: "https://example.org/page/\(page)") }
            for id in 1...12 {
                try visualHistory(String(id), in: context, opened: Date(timeIntervalSince1970: Double(id)),
                                  cover: URL(fileURLWithPath: "/fixture/1000.jpg"))
                try visualState(String(id), in: context, progress: id * 59, data: urls.toData())
            }
            try context.save()
            var samples = [Double]()
            for _ in 0..<6 {
                context.reset()
                let start = CFAbsoluteTimeGetCurrent()
                let pages = try DatabaseClient.recentVisualPages(in: context)
                samples.append((CFAbsoluteTimeGetCurrent() - start) * 1_000)
                XCTAssertEqual(pages.count, 240)
                XCTAssertEqual(pages.prefix(12).map(\.gid), (1...12).reversed().map(String.init))
                for id in 1...12 {
                    let order = [0] + (1...9).flatMap { [-$0, $0] } + [-10]
                    XCTAssertEqual(pages.filter { $0.gid == String(id) }.map(\.url.lastPathComponent),
                                   order.map { String(id * 59 + $0) })
                }
                XCTAssertFalse(context.hasChanges)
            }
            print("VisualPages 12 x 1000 ms (warmup first):", samples)
        }
    }

    func testGalleryListSnapshotSeparatesContentFromIdentity() throws {
        let source = gallery("101", pages: 2)
        let original = GalleryListSnapshot([source])
        let other = gallery("102", pages: 2)
        XCTAssertEqual(original, GalleryListSnapshot([source]))
        XCTAssertNotEqual(original, GalleryListSnapshot([]))
        XCTAssertNotEqual(original, GalleryListSnapshot([other]))
        XCTAssertNotEqual(GalleryListSnapshot([source, other]), GalleryListSnapshot([other, source]))
        var changed = source
        changed.loadTagsOnDemand(from: try JSONEncoder().encode(source.tags))
        XCTAssertEqual(original, GalleryListSnapshot([changed]))
        changed.loadTagsOnDemand(from: try JSONEncoder().encode([GalleryTag(rawNamespace: "language", contents: [])]))
        XCTAssertEqual(changed, source)
        XCTAssertNotEqual(original, GalleryListSnapshot([changed]))
        changed = source
        changed.title = "Updated"
        XCTAssertNotEqual(original, GalleryListSnapshot([changed]))
        XCTAssertEqual(original.first?.id, changed.id)
        changed = source
        changed.pageCount += 1
        XCTAssertNotEqual(original, GalleryListSnapshot([changed]))
        changed = source
        changed.rating += 0.5
        XCTAssertNotEqual(original, GalleryListSnapshot([changed]))
        changed = source
        changed.uploader = "River"
        XCTAssertNotEqual(original, GalleryListSnapshot([changed]))
    }

    @MainActor func testSnapshotDiffAndDeferredSearch() throws {
        var settings = Setting()
        for mode in ListDisplayMode.allCases {
            settings.listDisplayMode = mode
            settings.showsTagsInList = false
            XCTAssertFalse(settings.preloadsHistoryTags)
            settings.showsTagsInList = true
            XCTAssertEqual(settings.preloadsHistoryTags, mode == .waterfall)
        }
        let original = gallery("20", pages: 10, uploader: "River")
        let tag = GalleryTag(rawNamespace: "artist", contents: [
            .init(rawNamespace: "artist", text: "blue lake", isVotedUp: false, isVotedDown: false,
                  textColor: nil, backgroundColor: nil)
        ])
        let bytes = try JSONEncoder().encode([tag])
        var first = original
        first.loadTagsOnDemand(from: bytes)
        var second = original
        second.loadTagsOnDemand(from: bytes)
        XCTAssertTrue(first.tagSnapshot.isDatabaseSnapshot)
        XCTAssertEqual(first.tagSnapshot, first.tagSnapshot)
        XCTAssertEqual(first.tagSnapshot, second.tagSnapshot)
        second.loadTagsOnDemand(from: Data(" \n".utf8) + bytes)
        XCTAssertEqual(first.tagSnapshot, second.tagSnapshot)
        second.loadTagsOnDemand(from: try JSONEncoder().encode(original.tags))
        XCTAssertNotEqual(first.tagSnapshot, second.tagSnapshot)
        XCTAssertEqual(original.tagSnapshot, second.tagSnapshot)
        second.tags = [tag]
        XCTAssertFalse(second.tagSnapshot.isDatabaseSnapshot)
        XCTAssertEqual(first.tagSnapshot, second.tagSnapshot)
        for token in ["artist:\"blue lake$\"", "-artist:blue", "l:english$", "-l:english$"] {
            for text in ["River", "Volume", "Additional", "-Additional", "absent"] {
                for query in ["\(token) \(text)", "\(text) \(token)", "\(token) \(text) -artist:red"] {
                    let matcher = GalleryLocalSearchMatcher(query)
                    var deferred = original
                    deferred.loadTagsOnDemand(from: bytes)
                    XCTAssertEqual(matcher.matches(deferred, additional: ["Additional"]),
                                   matcher.matches(second, additional: ["Additional"]), query)
                }
            }
        }
    }

    @MainActor func testOldHistoryFilterCannotReplaceRefreshedData() async {
        let previous = gallery("100", pages: 12)
        let fresh = gallery("101", pages: 13)
        var state = HistoryReducer.State()
        state.keyword = "Volume"
        state.galleries = [previous]
        let scope = state.scope
        let store = Store(initialState: state) { HistoryReducer() }
        await store.send(.fetchGalleriesDone([fresh], scope: scope)).finish()
        XCTAssertNotEqual(store.withState { $0.scope }, scope)
        XCTAssertEqual(store.matched?.map(\.id), [fresh.id])
        await store.send(.filtered("Volume", [previous], scope: scope)).finish()
        await store.send(.fetchGalleriesDone([previous], scope: scope)).finish()
        XCTAssertEqual(store.filteredGalleries.map(\.id), [fresh.id])
        XCTAssertEqual(store.galleries.map(\.id), [fresh.id])
    }
    #endif

    @MainActor func testHistoryGridReconfiguresSameIDWithNewLanguage() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        func collection(_ view: UIView) -> UICollectionView? {
            if let list = view as? UICollectionView, list.bounds.height > 180 { return list }
            return view.subviews.lazy.compactMap { collection($0) }.first
        }
        func root(_ language: String, mode: ListDisplayMode) throws -> GenericList {
            var settings = Setting()
            settings.listDisplayMode = mode
            settings.showsTagsInList = true
            let tag = GalleryTag(rawNamespace: "language", contents: [
                .init(rawNamespace: "language", text: language, isVotedUp: false, isVotedDown: false,
                      textColor: nil, backgroundColor: nil)
            ])
            var book = Gallery(gid: "101", token: "", title: "Grid", rating: 4, tags: [], category: .manga,
                               pageCount: 10, postedDate: .distantPast, coverURL: nil, galleryURL: nil)
            #if PERF_BASELINE
            book.tags = [tag]
            #else
            book.loadTagsOnDemand(from: try JSONEncoder().encode([tag]))
            #endif
            return GenericList(galleries: [book], setting: settings, pageNumber: nil,
                               loadingState: .idle, footerLoadingState: .idle)
        }
        let host = UIHostingController(rootView: try root("english", mode: .covers))
        window.rootViewController = host
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        for (mode, expected) in [(ListDisplayMode.covers, Language.english), (.covers, .chinese),
                                 (.waterfall, .chinese), (.waterfall, .japanese)] {
            host.rootView = try root(expected.rawValue.lowercased(), mode: mode)
            let start = CACurrentMediaTime()
            var label: String?
            repeat {
                try await Task.sleep(for: .milliseconds(20))
                window.layoutIfNeeded()
                label = collection(host.view)?.visibleCells.first?.accessibilityValue
            } while label?.contains(expected.value) != true && CACurrentMediaTime() - start < 3
            XCTAssertTrue(label?.contains(expected.value) == true, "\(mode): \(label ?? "missing")")
        }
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

    private static func history(
        _ context: NSManagedObjectContext, limit: Int? = nil, preloadTags: Bool = false
    ) throws -> [Gallery] {
        #if PERF_BASELINE
        // Both 181 entry points use fixed containers. Mirror their fetch on this fixture.
        let request = GalleryMO.fetchRequest()
        request.predicate = NSPredicate(format: "lastOpenDate != nil")
        request.sortDescriptors = [NSSortDescriptor(keyPath: \GalleryMO.lastOpenDate, ascending: false)]
        if let limit { request.fetchLimit = limit } else { request.fetchBatchSize = 250 }
        return try context.fetch(request).map { $0.toEntity() }
        #else
        return try DatabaseClient.history(in: context, limit: limit, preloadTags: preloadTags)
        #endif
    }

    @MainActor func testHistoryPendingChangesDuplicatesAndClear() throws {
        try withDatabase { context, entity in
            func insert(_ id: String, _ time: Double?) -> GalleryMO {
                let row = GalleryMO(entity: entity, insertInto: context)
                row.gid = id
                row.title = "Title \(time ?? -1)"
                row.lastOpenDate = time.map(Date.init(timeIntervalSinceReferenceDate:))
                return row
            }
            let changed = insert("1", 1)
            let removed = insert("2", 20)
            _ = insert("3", 10)
            _ = insert("3", 11)
            _ = insert("4", nil)
            try context.save()
            changed.lastOpenDate = Date(timeIntervalSinceReferenceDate: 15)
            context.delete(removed)
            let row = insert("5", 25)
            let tag = GalleryTag(rawNamespace: "language", contents: [
                .init(rawNamespace: "language", text: "chinese", isVotedUp: false, isVotedDown: false,
                      textColor: nil, backgroundColor: nil)
            ])
            row.tags = try JSONEncoder().encode([tag])
            XCTAssertEqual(try Self.history(context, limit: 2).map(\.gid), ["5", "1"])
            try context.save()
            context.reset()
            let recent = try Self.history(context, limit: 0)
            let full = try Self.history(context)
            let eager = try Self.history(context, preloadTags: true)
            for value in [full, recent, eager] {
                XCTAssertEqual(value.map(\.gid), ["5", "1", "3", "3"])
                XCTAssertEqual(value.compactMap { $0.lastOpenDate?.timeIntervalSinceReferenceDate }, [25, 15, 11, 10])
            }
            for book in try context.fetch(GalleryMO.fetchRequest()) {
                book.lastOpenDate = nil
                book.tags = nil
            }
            try context.save()
            context.reset()
            XCTAssertTrue(try Self.history(context).isEmpty)
            XCTAssertTrue(try Self.history(context, limit: 10).isEmpty)
            XCTAssertEqual(full.first?.tags, [tag])
            XCTAssertEqual(recent.first?.tags, [tag])
            XCTAssertEqual(eager.first?.tags, [tag])
            XCTAssertTrue(GalleryLocalSearchMatcher("l:chinese$ Title").matches(try XCTUnwrap(full.first)))
            XCTAssertFalse(GalleryLocalSearchMatcher("-l:chinese$ Title").matches(try XCTUnwrap(full.first)))
        }
    }

    private static func populateHistory(_ context: NSManagedObjectContext, count: Int) throws {
        for index in 0..<count {
            let row = NSEntityDescription.insertNewObject(forEntityName: "GalleryMO", into: context)
            row.setValue(String(6_000_000 + index), forKey: "gid")
            row.setValue("History \(index) \(index.isMultiple(of: 16) ? "Jade" : "Amber")", forKey: "title")
            row.setValue("Publisher \(index % 17)", forKey: "uploader")
            row.setValue(40, forKey: "pageCount")
            row.setValue(Date(timeIntervalSinceReferenceDate: Double(index)), forKey: "lastOpenDate")
            let contents = (0..<12).map { offset in
                GalleryTag.Content(rawNamespace: "artist", text: "author\(index % 8)-\(offset)", isVotedUp: false,
                                   isVotedDown: false, textColor: nil, backgroundColor: nil)
            }
            let tag = GalleryTag(rawNamespace: "artist", contents: contents)
            row.setValue(try JSONEncoder().encode([tag]), forKey: "tags")
        }
        try context.save()
        context.reset()
    }

    @MainActor func testHistoryBenchmark() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        let size = 4096
        try withDatabase { context, _ in
            try Self.populateHistory(context, count: size)
            let all = (0..<size).reversed().map { String(6_000_000 + $0) }
            let filtered = all.filter { (Int($0) ?? 1).isMultiple(of: 16) }
            for (name, limit) in [("recent", 10), ("spotlight", 100), ("all", nil),
                                  ("preloaded", nil), ("tagFirst", nil)] {
                var samples = [[Double]](repeating: [], count: 3)
                let expected = Array(all.prefix(limit ?? size))
                let words = GalleryLocalSearchMatcher(name == "tagFirst" ? "artist:author0-1$ Jade" : "Jade")
                let checksum = expected.enumerated().reduce(0) { $0 + ($1.offset + 1) * (Int($1.element) ?? 0) }
                for pass in 0...5 {
                    try autoreleasepool {
                        context.reset()
                        let start = CACurrentMediaTime()
                        let books = try Self.history(context, limit: limit, preloadTags: name == "preloaded")
                        let loaded = CACurrentMediaTime()
                        let matches = books.filter { words.matches($0) }.map(\.id)
                        let searched = CACurrentMediaTime()
                        let tags = books.map(\.tags)
                        let decoded = CACurrentMediaTime()
                        if pass > 0 {
                            samples[0].append((loaded - start) * 1000)
                            samples[1].append((searched - start) * 1000)
                            samples[2].append((decoded - start) * 1000)
                        }
                        XCTAssertEqual(books.map(\.id), expected)
                        XCTAssertEqual(matches, filtered.filter { (Int($0) ?? 0) >= 6_000_000 + size - expected.count })
                        XCTAssertTrue(tags.enumerated().allSatisfy { i, tag in
                            tag.first?.contents.last?.text == "author\((size - i - 1) % 8)-11"
                        })
                    }
                }
                let stages = limit == nil ? ["load", "search", "allTags"] : ["load"]
                for (i, stage) in stages.enumerated() {
                    print("EH_PERF History \(name) \(stage) n=\(expected.count) median_ms=\(samples[i].sorted()[2])"
                          + " samples_ms=\(samples[i]) checksum=\(checksum)")
                }
            }
        }
    }

    @MainActor func testHistoryMountBenchmark() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let model = try NSManagedObjectModel.managedObjectModel(forResource: CoreDataMigrationVersion.current().rawValue)
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let store = try coordinator.addPersistentStore(
            ofType: NSSQLiteStoreType, configurationName: nil, at: directory.appendingPathComponent("History.sqlite")
        )
        defer { try? coordinator.remove(store) }
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        let count = 384
        try await context.perform { try Self.populateHistory(context, count: count) }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        func collection(_ view: UIView) -> UICollectionView? {
            if let list = view as? UICollectionView, list.bounds.height > 180, !list.visibleCells.isEmpty {
                return list
            }
            for child in view.subviews {
                if let found = collection(child) { return found }
            }
            return nil
        }
        for (mode, tags) in [(ListDisplayMode.covers, false), (.waterfall, false), (.waterfall, true), (.detail, true)] {
            var setting = Setting()
            setting.listDisplayMode = mode
            setting.showsTagsInList = tags
            var samples = [Double]()
            var fetch = [Double]()
            for pass in 0...5 {
                let start = CACurrentMediaTime()
                #if PERF_BASELINE
                let preload = mode == .waterfall && tags
                #else
                let preload = setting.preloadsHistoryTags
                #endif
                let books = try await context.perform {
                    context.reset()
                    return try Self.history(context, preloadTags: preload)
                }
                let loaded = CACurrentMediaTime()
                let host = UIHostingController(rootView: GenericList(
                    galleries: books, setting: setting, pageNumber: nil, loadingState: .idle, footerLoadingState: .idle
                ))
                window.rootViewController = host
                window.makeKeyAndVisible()
                window.layoutIfNeeded()
                while collection(host.view) == nil && CACurrentMediaTime() - start < 10 {
                    try await Task.sleep(for: .milliseconds(2))
                }
                let list = try XCTUnwrap(collection(host.view))
                let ready = CACurrentMediaTime()
                XCTAssertEqual(books.first?.id, "6000383")
                XCTAssertEqual((0..<list.numberOfSections).reduce(0) { $0 + list.numberOfItems(inSection: $1) }, count)
                XCTAssertTrue(list.indexPathsForVisibleItems.contains { $0.item == 0 })
                if pass > 0 {
                    samples.append((ready - start) * 1000)
                    fetch.append((loaded - start) * 1000)
                }
                window.rootViewController = nil
                try await Task.sleep(for: .milliseconds(80))
            }
            for (stage, values) in [("read", fetch), ("mount", samples)] {
                print("EH_PERF HistoryUI \(mode) tags=\(tags) \(stage) n=\(count) median_ms=\(values.sorted()[2])"
                      + " samples_ms=\(values)")
            }
        }
    }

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
