import XCTest
import SwiftUI
import CoreData
import ComposableArchitecture
@testable import EhPanda

final class ReadingLibraryTests: XCTestCase {
    @MainActor func testProgressUpgradeBookmarksAndHistoryClearSurviveReload() async throws {
        let model = try NSManagedObjectModel.managedObjectModel(forResource: CoreDataMigrationVersion.current().rawValue)
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        try coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil)
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        try await context.perform {
            for id in ["101", "102"] {
                let row = NSEntityDescription.insertNewObject(forEntityName: "GalleryMO", into: context)
                row.setValue(id, forKey: "gid")
                row.setValue(Date.now, forKey: "lastOpenDate")
            }
            for id in ["101", "103"] {
                let row = NSEntityDescription.insertNewObject(forEntityName: "GalleryStateMO", into: context)
                row.setValue(id, forKey: "gid")
                row.setValue(17, forKey: "readingProgress")
            }
            try context.save()
        }
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let library = ReadingLibrary(file: path)
        await library.prepare(context: context)
        XCTAssertTrue(library.ready)
        XCTAssertFalse(library.saveFailed)
        XCTAssertNotNil(library.record("101").metadata.lastRead)
        XCTAssertNil(library.records["102"])
        XCTAssertTrue(library.record("103").metadata.hidden)
        let privacy = BrowsingSession.shared
        let previousMode = privacy.isPrivate
        privacy.isPrivate = true
        library.beginReading(item("101").gallery, requestedPage: 33, owner: UUID())
        XCTAssertEqual(library.record("101").page, 17)
        library.toggleBookmark("101", page: 9, total: 60)
        privacy.isPrivate = previousMode
        library.clearRecents()
        await library.prepare(context: context)
        XCTAssertEqual(library.record("101").page, 17)
        XCTAssertNil(library.record("101").metadata.lastRead)
        XCTAssertTrue(library.record("101").metadata.hidden)
        XCTAssertEqual(library.record("101").metadata.bookmarks, [9])
        XCTAssertTrue(library.continueReading().isEmpty)

        let invalid = Data("unreadable".utf8)
        try invalid.write(to: path)
        await library.prepare(context: context)
        XCTAssertTrue(library.saveFailed)
        XCTAssertTrue(library.record("101").metadata.hidden)
        library.toggleBookmark("101", page: 10, total: 60)
        XCTAssertEqual(try Data(contentsOf: path), invalid)
    }

    @MainActor func testReaderEntryImmediatelyPublishesOneBookAcrossWindows() async throws {
        let model = try NSManagedObjectModel.managedObjectModel(forResource: CoreDataMigrationVersion.current().rawValue)
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        try coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil)
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        let book = item("101").gallery
        var other = item("102").gallery
        other.title = book.title
        let first = UUID(), second = UUID()
        var writes = [String: Int]()
        let library = ReadingLibrary(
            file: nil,
            loadGalleries: { ids in [book, other, book].filter { ids.contains($0.id) } },
            savePage: { writes[$0] = $1 }
        )
        await library.prepare(context: context)
        XCTAssertTrue(library.recentShelf.isEmpty)
        library.beginReading(book, requestedPage: nil, owner: first)
        library.release(book.id, owner: first)
        XCTAssertEqual(writes[book.id], 1)
        XCTAssertEqual(library.recentShelf.map(\.id), ["101"])

        library.beginReading(other, requestedPage: 16, owner: first)
        XCTAssertEqual(library.recentShelf.map(\.id), ["102", "101"])
        library.beginReading(book, requestedPage: 9, owner: first)
        library.beginReading(book, requestedPage: nil, owner: second)
        library.visit(book.id, page: 3, total: 61, owner: first)
        library.release(book.id, owner: first)
        XCTAssertEqual(library.record(book.id).page, 9)
        XCTAssertEqual(library.recentShelf.map(\.id), ["101", "102"])
        let version = library.recentsVersion
        library.visit(book.id, page: 10, total: 61, owner: second)
        XCTAssertEqual(writes[book.id], 10)
        XCTAssertEqual(library.recentsVersion, version)
        library.hide(book.id)
        XCTAssertEqual(library.recentShelf.map(\.id), ["102"])
        library.beginReading(book, requestedPage: nil, owner: second)
        XCTAssertEqual(library.record(book.id).page, 10)
        XCTAssertEqual(library.recentShelf.map(\.id), ["101", "102"])
        library.visit(book.id, page: 61, total: 61, owner: second)
        XCTAssertEqual(library.recentShelf.map(\.id), ["102"])
        library.beginReading(book, requestedPage: nil, owner: first)
        XCTAssertEqual(writes[book.id], 1)
        XCTAssertEqual(library.recentShelf.map(\.id), ["101", "102"])
        library.beginReading(other, requestedPage: 7, owner: second)
        var single = item("103").gallery
        single.pageCount = 1
        library.beginReading(single, requestedPage: nil, owner: first)
        XCTAssertNil(writes[single.id])
        library.visit(single.id, page: 1, total: 1, owner: first)
        XCTAssertEqual(writes[single.id], 1)
        let beforeHide = library.recentsVersion
        library.hide([book.id, other.id])
        XCTAssertEqual(library.recentsVersion, beforeHide + 1)
        XCTAssertEqual(library.record(other.id).page, 7)
        XCTAssertTrue(library.recentShelf.isEmpty)
        library.clearRecents()
        XCTAssertTrue(library.recentShelf.isEmpty)
    }

    @MainActor func testContinueReadingSelectionRestoresTabBar() async throws {
        let model = try NSManagedObjectModel.managedObjectModel(forResource: CoreDataMigrationVersion.current().rawValue)
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        try coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil)
        context.persistentStoreCoordinator = coordinator
        let book = item("101").gallery
        let library = ReadingLibrary(file: nil, loadGalleries: { _ in [book] }, savePage: { _, _ in })
        await library.prepare(context: context)
        library.beginReading(book, requestedPage: 3, owner: UUID())

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        let host = UIHostingController(rootView: TabView {
            Tab("Home", systemImage: "house") {
                NavigationStack(path: .constant([1])) {
                    Color.clear.navigationDestination(for: Int.self) { _ in
                        ShelfGrid(section: .resume, downloadsList: [], downloads: [:], open: { _ in }, library: library)
                    }
                }
            }
            Tab("Popular", systemImage: "flame") { Color.clear }
            Tab("Favorites", systemImage: "heart") { Color.clear }
            Tab("Search", systemImage: "magnifyingglass") { Color.clear }
            Tab("All", systemImage: "square.grid.2x2") { Color.clear }
        })
        window.rootViewController = host
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(750))
        func find<T: UIViewController>(_ type: T.Type, in root: UIViewController) -> T? {
            if let match = root as? T { return match }
            return root.children.lazy.compactMap { find(type, in: $0) }.first
        }
        let tabs = try XCTUnwrap(find(UITabBarController.self, in: host))
        let selected = try XCTUnwrap(tabs.selectedViewController)
        let nav = try XCTUnwrap(find(UINavigationController.self, in: selected))
        let hiddenBefore = tabs.isTabBarHidden
        if DeviceUtil.isPhone { XCTAssertFalse(hiddenBefore) }

        func toggleSelection() throws {
            let top = try XCTUnwrap(nav.navigationBar.topItem)
            let items = top.trailingItemGroups.flatMap(\.barButtonItems)
            let item = try XCTUnwrap(top.rightBarButtonItems?.first ?? items.first)
            if let action = item.primaryAction {
                UIButton(primaryAction: action).performPrimaryAction()
            } else {
                let action = try XCTUnwrap(item.action)
                XCTAssertTrue(UIApplication.shared.sendAction(action, to: item.target, from: item, for: nil))
            }
        }
        func checkTabBar(_ state: String, editing: Bool) async throws {
            try await Task.sleep(for: .milliseconds(550))
            XCTAssertEqual(tabs.isTabBarHidden, DeviceUtil.isPhone ? editing : hiddenBefore, state)
            let shot = XCTAttachment(image: UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            })
            shot.name = "3.0 ContinueReading-\(state)"
            shot.lifetime = .keepAlways
            add(shot)
        }
        try toggleSelection()
        try await checkTabBar("Editing", editing: true)
        try toggleSelection()
        try await checkTabBar("Cancelled", editing: false)
        try toggleSelection()
        try await checkTabBar("Reopened", editing: true)
        library.hide(book.id)
        try await checkTabBar("Empty", editing: false)
    }

    @MainActor func testHomeShelfDeduplicatesBeforeLimitingAndKeepsOrder() {
        let books = (1...14).map { item(String($0)).gallery }
        let duplicates = books.flatMap { [$0, $0, $0] }
        XCTAssertEqual(HomeShelf.visibleBooks(duplicates), Array(books.prefix(12)))
        XCTAssertEqual(HomeShelf.visibleBooks([books[13]] + duplicates), [books[13]] + books.prefix(11))
    }

    @MainActor func testHomeDismissalKeepsIndependentTabsAndSkipsDisabledRequests() async {
        var initial = HomeReducer.State()
        initial.popularState.keyword = "keep"
        initial.popularSectionState.keyword = "discard"
        initial.historyState.route = .detail("102")
        let store = Store(initialState: initial) { HomeReducer() }
        await store.send(.clearSubStates).finish()
        XCTAssertEqual(store.popularState.keyword, "keep")
        XCTAssertTrue(store.popularSectionState.keyword.isEmpty)
        XCTAssertEqual(store.historyState.route, .detail("102"))
        await store.send(.loadModules([.resume, .downloads])).finish()
        await store.send(.fetchAllGalleries).finish()
        XCTAssertEqual(store.frontpageLoadingState, .idle)
        XCTAssertEqual(store.popularLoadingState, .idle)
        XCTAssertTrue(store.toplistsLoadingState.isEmpty)
    }

    @MainActor func testLegacyProgressNeedsVisibleHistoryAndNeverOverridesMetadata() {
        let now = Date.now
        let yesterday = now.addingTimeInterval(-86400)
        let merged = ReadingLibrary.merge(
            pages: ["1": 7, "2": 0, "3": 9, "4": 8],
            history: ["1": now, "2": now, "4": now, "5": now],
            metadata: ["4": .init(lastRead: yesterday, hidden: true, bookmarks: [3])]
        )
        XCTAssertEqual(merged["1"]?.page, 7)
        XCTAssertEqual(merged["1"]?.metadata.lastRead, now)
        XCTAssertNil(merged["2"])
        XCTAssertNil(merged["5"])
        XCTAssertTrue(merged["3"]?.metadata.hidden == true)
        XCTAssertNil(merged["3"]?.metadata.lastRead)
        XCTAssertEqual(merged["4"]?.metadata.lastRead, yesterday)
        XCTAssertTrue(merged["4"]?.metadata.hidden == true)
        XCTAssertEqual(merged["4"]?.metadata.bookmarks, [3])
    }

    func testResumeFinishRestartAndManualStatusKeepBookmarks() throws {
        var record = ReadingRecord()
        XCTAssertEqual(record.status(total: 10), .unread)
        record.visit(1, total: 10, at: .now)
        XCTAssertEqual(record.status(total: 10), .reading)
        record.toggleBookmark(1, total: 10)
        record.toggleBookmark(11, total: 10)
        record.toggleBookmark(0, total: 10)
        record.visit(7, total: 10, at: .now)
        XCTAssertEqual(record.startPage(total: 10), 7)
        XCTAssertEqual(record.fraction(total: 10), 0.7)
        record.visit(12, total: 10, at: .now)
        XCTAssertEqual(record.page, 10)
        XCTAssertEqual(record.status(total: 10), .finished)
        XCTAssertEqual(record.startPage(total: 10), 1)
        record.mark(finished: false, total: 10)
        XCTAssertTrue(record.metadata.hidden)
        XCTAssertEqual(record.page, 0)
        record.mark(finished: true, total: 10)
        XCTAssertEqual(record.page, 10)
        record.visit(4, total: 10, at: .now)
        XCTAssertFalse(record.metadata.hidden)
        let data = try JSONEncoder().encode(record.metadata)
        XCTAssertEqual(try JSONDecoder().decode(ReadingRecord.Metadata.self, from: data).bookmarks, [1])
        record.toggleBookmark(1, total: 10)
        XCTAssertTrue(record.metadata.bookmarks.isEmpty)
        XCTAssertEqual(record.fraction(total: 0), 0)
    }

    @MainActor func testPageJumpBoundsAndHomePreferences() {
        XCTAssertEqual(ReaderPages.destination(" 300 ", total: 300), 300)
        for value in ["-1", "301", "0", "1.2", ""] {
            XCTAssertNil(ReaderPages.destination(value, total: 300))
        }
        let layout = HomeLayout("-resume,downloads,downloads,unknown,popular")
        XCTAssertEqual(layout.visible.first, .downloads)
        XCTAssertEqual(layout.order.count, HomeSectionType.allCases.count)
        XCTAssertEqual(HomeLayout(layout.serialized), layout)
        XCTAssertFalse(layout.visible.contains(.resume))
        XCTAssertFalse(layout.visible.contains(.pinned))
        XCTAssertTrue(HomeLayout("pinned,-resume").visible.contains(.pinned))
        XCTAssertFalse(HomeLayout("-resume,-downloads,-popular,-frontpage,-toplists").visible.isEmpty)
    }

    private func item(_ id: String, complete: Bool = true, url: URL? = nil) -> GalleryCacheItem {
        let title = "The little observatory · Volume \(id)"
        let gallery = Gallery(
            gid: id, token: "sample", title: title, rating: 4.2, tags: [], category: .manga, uploader: "Sample",
            pageCount: 61, postedDate: .distantPast, coverURL: url, galleryURL: nil
        )
        let detail = GalleryDetail(
            gid: id, title: title, jpnTitle: "小さな天文台と夏の夜空 第\(id)巻",
            isFavorited: true, visibility: .yes, rating: 4.2, userRating: 4, ratingCount: 127,
            category: .manga, language: .japanese, uploader: "Sample", postedDate: .distantPast,
            coverURL: url, favoritedCount: 514, pageCount: 61, sizeCount: 25, sizeType: "MB", torrentCount: 0
        )
        return GalleryCacheItem(
            gallery: gallery, detail: detail, folderName: "Sample", pageCount: 61,
            createdDate: .distantPast, status: complete ? .completed : .paused, imageQuality: .standard,
            updatedDate: .distantPast, byteCount: 1280000,
            pageFiles: Dictionary(uniqueKeysWithValues: (1...(complete ? 61 : 5)).map { ($0, "\($0).jpg") }),
            remoteImageURLs: [:], originalImageURLs: [:]
        )
    }

    @MainActor func testDetailDownloadButtonKeepsItsSizeThroughStatusChanges() {
        let statuses: [GalleryCacheStatus?] = [nil, .queued, .resolving, .downloading, .paused, .failed, .completed]
        func control(_ status: GalleryCacheStatus?) -> some View {
            var download = item("101", complete: status == .completed)
            if let status { download.status = status }
            return DetailDownloadButton(item: status == nil ? nil : download, action: {})
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.large)
                .foregroundStyle(.tint)
        }
        let host = UIHostingController(rootView: control(nil))
        for status in statuses {
            host.rootView = control(status)
            let size = host.sizeThatFits(in: CGSize(width: 320, height: 100))
            XCTAssertEqual(size, CGSize(width: 50, height: 50), status?.rawValue ?? "new")
        }
    }

    func testBookPreferencesAreSparseAndBackwardCompatible() throws {
        let global = try JSONDecoder().decode(Setting.self, from: Data("{}".utf8))
        XCTAssertNil(ReaderOverrides(global, relativeTo: global).data)
        XCTAssertEqual(global.readerCrop, .off)
        var custom = global
        custom.readerCrop = .light
        custom.readerPaper = .ivory
        custom.readerMode = .translation
        custom.readingDirection = .rightToLeft
        custom.readerTarget = "zh-Hans"
        let data = try XCTUnwrap(ReaderOverrides(custom, relativeTo: global).data)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(fields["prefetchLimit"])
        XCTAssertNil(fields["readerAwake"])
        var updated = global
        updated.prefetchLimit = 6
        let decoded = try JSONDecoder().decode(ReaderOverrides.self, from: data)
        let actual = decoded.applying(to: updated)
        XCTAssertEqual(actual.prefetchLimit, 6)
        XCTAssertEqual(actual.readerMode, .translation)
        XCTAssertEqual(actual.readerCrop, .light)
        XCTAssertEqual(actual.readerPaper, .ivory)
        XCTAssertEqual(actual.readingDirection, .rightToLeft)
        XCTAssertEqual(actual.readerTarget, "zh-Hans")
        XCTAssertEqual(try JSONDecoder().decode(Setting.self, from: JSONEncoder().encode(actual)).readerMode, .translation)
    }

    func testCompletionRequiresTheEntireLastSpreadToBeVisibleAndLoaded() {
        let paired = ReaderSpreads(count: 6, dual: true, cover: false, back: false, shift: false, wide: [])
        XCTAssertNil(paired.completionPage(at: 4, loaded: [5, 6]))
        XCTAssertNil(paired.completionPage(at: 5, loaded: [5]))
        XCTAssertNil(paired.completionPage(at: 6, loaded: [6]))
        XCTAssertEqual(paired.completionPage(at: 5, loaded: [5, 6]), 6)
        XCTAssertEqual(paired.completionPage(at: 6, loaded: [5, 6]), 6)
        let separate = ReaderSpreads(count: 6, dual: true, cover: false, back: true, shift: false, wide: [])
        XCTAssertNil(separate.completionPage(at: 5, loaded: [5, 6]))
        XCTAssertEqual(separate.completionPage(at: 6, loaded: [6]), 6)
    }

    func testSpreadsRetainLogicalPageThroughAllPairings() {
        for count in [1, 2, 3, 300, 999, 1000] {
            for flags in 0..<16 {
                let dual = flags & 1 != 0
                let wide: Set<Int> = [3, 4, 9, 140, 299, 500, 991]
                let plan = ReaderSpreads(count: count, dual: dual, cover: flags & 2 != 0, back: flags & 4 != 0,
                                         shift: flags & 8 != 0, wide: wide)
                XCTAssertEqual(plan.starts.flatMap { Array($0...plan.last($0)) }, Array(1...count))
                for page in 1...count {
                    let first = plan.starts[plan.index(page)]
                    XCTAssertTrue((first...plan.last(first)).contains(page))
                    if wide.contains(page) || !dual || (flags & 4 != 0 && page == count) {
                        XCTAssertEqual(first, page)
                        XCTAssertEqual(plan.last(first), page)
                    }
                }
            }
        }
    }

    @MainActor func testCropKeepsThinInkAndDoesNotAlterBlankPages() throws {
        let size = CGSize(width: 448, height: 672)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let frame = CGRect(origin: .zero, size: size)
        let image = try XCTUnwrap(renderer.image { context in
            UIColor.white.setFill()
            context.fill(frame)
            UIColor.black.setFill()
            context.fill(frame.insetBy(dx: 60, dy: 84))
            context.fill(CGRect(x: 8, y: 20, width: 2, height: 6))
        }.cgImage)
        XCTAssertNil(ReaderImageProcessor.contentRect(image, mode: .off))
        let light = try XCTUnwrap(ReaderImageProcessor.contentRect(image, mode: .light))
        let normal = try XCTUnwrap(ReaderImageProcessor.contentRect(image, mode: .standard))
        XCTAssertLessThan(normal.width, light.width)
        XCTAssertLessThanOrEqual(normal.minX, 8)
        XCTAssertLessThanOrEqual(normal.minY, 20)
        XCTAssertEqual(image.width, 448)
        let blank = try XCTUnwrap(renderer.image { UIColor.white.setFill(); $0.fill(frame) }.cgImage)
        XCTAssertNil(ReaderImageProcessor.contentRect(blank, mode: .standard))
        let key = UUID().uuidString
        XCTAssertEqual(ReaderImageProcessor.contentRect(image, mode: .light, sourceKey: key), light)
        XCTAssertEqual(ReaderImageProcessor.contentRect(image, mode: .standard, sourceKey: key), normal)
        XCTAssertNil(ReaderImageProcessor.contentRect(blank, mode: .standard, sourceKey: UUID().uuidString))
        XCTAssertNotEqual(ReaderImageProcessor(targetPixelSize: size, fileRevision: UUID()).identifier,
                          ReaderImageProcessor(targetPixelSize: size, fileRevision: UUID()).identifier)
    }

    @MainActor func testReaderOwnershipAndQueueSurviveTwentySwitches() throws {
        let books = (1...22).map { item(String($0)) }
        let queue = books.map { ReaderEntry(id: $0.id) }
        let records = ReadingLibrary(file: nil)
        let owner = UUID(), newer = UUID()
        records.claim("1", owner: owner)
        records.claim("1", owner: newer)
        records.release("1", owner: owner)
        XCTAssertTrue(records.owns("1", owner: newer))
        XCTAssertFalse(records.owns("1", owner: owner))
        var current = queue[0]
        for index in 1...20 {
            let adjacent = ReaderNeighbors.resolve(current, queue: queue, items: books, bookmarks: [:])
            current = try XCTUnwrap(adjacent.next?.entry)
            XCTAssertEqual(current, queue[index])
        }
        let skipped = ReaderNeighbors.resolve(queue[1], queue: queue, items: books.filter { $0.id != "3" }, bookmarks: [:])
        XCTAssertEqual(skipped.next?.id, "4")
        let pages = [ReaderEntry(id: "1", page: 3), ReaderEntry(id: "1", page: 19), ReaderEntry(id: "4", page: 1)]
        let bookmark = ReaderNeighbors.resolve(pages[1], queue: pages, items: books, bookmarks: [:])
        XCTAssertEqual(bookmark.previous?.entry, pages[0])
        XCTAssertEqual(bookmark.next?.entry, pages[2])
    }

    func testSmartGroupRulesAndManualMembershipAreIndependent() throws {
        let group = UUID()
        let book = item("12")
        var rules = SmartGroup(name: "Test", rules: [
            .init(field: .status, value: "unread"), .init(field: .pages, value: "30"),
            .init(field: .language, value: Language.japanese.rawValue), .init(field: .group, value: group.uuidString),
            .init(field: .size, value: "1"), .init(field: .category, value: Category.manga.rawValue)
        ])
        XCTAssertTrue(rules.matches(book, record: .init(), tags: nil, group: group))
        XCTAssertFalse(rules.matches(book, record: .init(page: 1), tags: nil, group: group))
        XCTAssertFalse(rules.matches(book, record: .init(), tags: nil, group: nil))
        rules.all = false
        XCTAssertTrue(rules.matches(book, record: .init(page: 61), tags: nil, group: nil))
        XCTAssertFalse(rules.matches(item("9", complete: false), record: .init(), tags: nil, group: group))
        let decoded = try JSONDecoder().decode(SmartGroup.self, from: JSONEncoder().encode(rules))
        XCTAssertEqual(decoded, rules)
        var library = DownloadGroupLibrary()
        try library.apply(.create(group, "A"))
        let second = UUID()
        try library.apply(.create(second, "B"))
        try library.apply(.assign(["12"], group))
        try library.apply(.style(second, icon: "star", tint: 2, pinned: true))
        try library.apply(.order([group, second]))
        XCTAssertEqual(library.groups.first?.id, second)
        XCTAssertThrowsError(try library.apply(.order([group, group])))
        XCTAssertEqual(library.assignments["12"], group)
    }

    func testThousandBookIndexAndTenThousandRecordSearch() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = GalleryCacheLibraryIndexStore(fileURL: file, maximumByteCount: 64 * 1024 * 1024)
        let books = (1...1000).map { item(String($0)) }
        let fingerprint = GalleryCacheDirectoryFingerprint(creationDate: nil, modificationDate: nil,
                                                           manifest: nil, jHenTaiMetadata: nil)
        let entries = Dictionary(uniqueKeysWithValues: books.map { book in
            (book.id, GalleryCacheLibraryIndex.DirectoryEntry(fingerprint: fingerprint, item: book))
        })
        try store.save(.init(directories: entries))
        let start = Date.now
        let index = try XCTUnwrap(store.load())
        XCTAssertEqual(index.directories.count, 1000)
        let elapsed = -start.timeIntervalSinceNow
        var facets = LibraryIndex()
        facets.update(books, changed: Set(books.map(\.id)), fetched: [:])
        XCTAssertEqual(facets.members(.language).values.first?.count, 1000)
        facets.update(Array(books.dropFirst()), changed: [], fetched: [:])
        XCTAssertEqual(facets.members(.language).values.first?.count, 999)
        let history = Array(repeating: books.map(\.gallery), count: 10).flatMap { $0 }
        let query = GalleryLocalSearchMatcher("observatory 999")
        let timer = Date.now
        XCTAssertEqual(history.filter { query.matches($0) }.count, 10)
        let measurement = "1000 books: \(elapsed)s; 10000 history items: \(-timer.timeIntervalSinceNow)s"
        let attachment = XCTAttachment(string: measurement)
        attachment.name = "Library timings"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor func testSwitchingBooksCancelsEachCacheSubscription() async {
        for index in 1...20 {
            let (stream, continuation) = AsyncStream<GalleryCacheItem?>.makeStream()
            let subscribed = expectation(description: "observing \(index)")
            let stopped = expectation(description: "released \(index)")
            continuation.onTermination = { _ in stopped.fulfill() }
            let store = TestStore(initialState: ReadingReducer.State()) { ReadingReducer() } withDependencies: {
                $0.cacheClient.itemUpdates = { gid in
                    XCTAssertEqual(gid, String(index))
                    subscribed.fulfill()
                    return stream
                }
            }
            await store.send(.observeCache(String(index)))
            await fulfillment(of: [subscribed], timeout: 1)
            await store.send(.stopLoading)
            await fulfillment(of: [stopped], timeout: 1)
            await store.finish()
        }
    }

    func testReorderWhileDownloadsStartOrFinish() {
        let current = ["2", "3", "4", "5"]
        XCTAssertEqual(GalleryCacheManager.prioritizing(["4", "1", "2", "4"], in: current), ["4", "2", "3", "5"])
        XCTAssertEqual(GalleryCacheManager.prioritizing(["5"], in: current), ["5", "2", "3", "4"])
    }

    func testManualPauseAndNetworkPolicySurviveRestart() throws {
        var task = item("12", complete: false)
        XCTAssertFalse(task.shouldRestore)
        task.resumeOnLaunch = false
        let snapshot = try JSONEncoder().encode(task)
        XCTAssertFalse(try JSONDecoder().decode(GalleryCacheItem.self, from: snapshot).shouldRestore)
        task.resumeOnLaunch = true
        XCTAssertTrue(task.shouldRestore)
        task.status = .failed
        XCTAssertFalse(task.shouldRestore)
        let options = CacheDownloadOptions(imageQuality: .standard, concurrentDownloads: 3, allowsCellularAccess: false)
        XCTAssertFalse(DownloadConnectivity(online: false, cellular: false).permits(options))
        XCTAssertFalse(DownloadConnectivity(online: true, cellular: true).permits(options))
        XCTAssertTrue(DownloadConnectivity(online: true, cellular: true).permits(options.replacingAccess(true)))
        XCTAssertTrue(DownloadConnectivity(online: true, cellular: false).permits(options))
    }

    @MainActor func testInspectionReportsWithoutEditingUserFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = FileManager.default
        try files.createDirectory(at: root.appendingPathComponent("Unknown"), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var book = item("99", complete: false)
        book.pageFiles = [1: "1.jpg", 2: "2.jpg"]
        let data = try encoder.encode(book)
        let good = UIGraphicsImageRenderer(size: .init(width: 50, height: 80)).pngData { _ in }
        for name in ["First", "Second"] {
            let path = root.appendingPathComponent(name)
            try files.createDirectory(at: path, withIntermediateDirectories: true)
            try good.write(to: path.appendingPathComponent("1.jpg"))
            try Data([1, 2, 3]).write(to: path.appendingPathComponent("2.jpg"))
            try data.write(to: path.appendingPathComponent(GalleryCacheItem.manifestFileName))
        }
        let quick = try LibraryReport.inspect(full: false, busy: [], root: root)
        XCTAssertEqual(quick.duplicates.count, 1)
        XCTAssertEqual(quick.unknown, ["Unknown"])
        XCTAssertEqual(quick.missing.count, 2)
        XCTAssertTrue(quick.damaged.isEmpty)
        let full = try LibraryReport.inspect(full: true, busy: [], root: root)
        XCTAssertEqual(full.damaged.count, 2)
        XCTAssertTrue(full.repairs.isEmpty)
        for name in ["First", "Second"] {
            let path = root.appendingPathComponent(name)
            XCTAssertEqual(try Data(contentsOf: path.appendingPathComponent(GalleryCacheItem.manifestFileName)), data)
            XCTAssertEqual(try Data(contentsOf: path.appendingPathComponent("2.jpg")), Data([1, 2, 3]))
        }
    }

    func testSearchOperatorsAliasesAndStablePagination() throws {
        let token = try XCTUnwrap(QueryTag.parse(#"-a:"first last$""#).first)
        XCTAssertEqual(token.adjusted(excluded: false, exact: false), #"a:"first last""#)
        XCTAssertEqual(token.adjusted(exact: true), #"-a:"first last$""#)
        let translated = TagTranslation(namespace: .language, key: "japanese", value: "日语")
        let suggestions = TagSuggestionEngine.suggestions(for: "-日语", translations: ["languagejapanese": translated])
        XCTAssertEqual(TagSuggestionEngine.completing("-日语", with: try XCTUnwrap(suggestions.first)), "-l:japanese$ ")
        var gallery = item("1").gallery
        gallery.tags = [.init(rawNamespace: "language", contents: [
            .init(rawNamespace: "language", text: "japanese", isVotedUp: false, isVotedDown: false,
                  textColor: nil, backgroundColor: nil)
        ])]
        XCTAssertTrue(GalleryLocalSearchMatcher("l:japan -l:chinese$").matches(gallery))
        XCTAssertFalse(GalleryLocalSearchMatcher("-language:japanese$").matches(gallery))
        XCTAssertFalse(GalleryLocalSearchMatcher("l:japan$").matches(gallery))
        var saved = try JSONDecoder().decode(SearchFavorites.self, from: Data(#"{"pinned":["A","B"],"searches":[]}"#.utf8))
        saved.updatePin("B", query: "A", title: "Alias")
        XCTAssertEqual(saved.pinned, ["A"])
        XCTAssertEqual(saved.aliases?["A"], "Alias")
        var state = GallerySearchResults()
        state.sort = .title
        state.replace([item("4").gallery, item("2").gallery])
        XCTAssertEqual(state.append([item("4").gallery, item("1").gallery], page: .init()), .added)
        XCTAssertEqual(state.displayed.map(\.id), ["2", "4", "1"])
        XCTAssertEqual(state.galleries.map(\.id), ["4", "2", "1"])
    }

    func testBookNeighborsRespectGroupOrderAndExcludeTasks() throws {
        var library = DownloadGroupLibrary()
        let group = UUID()
        try library.apply(.create(group, "Series"))
        try library.apply(.assign(["1", "3", "4", "11"], group))
        let books = [item("11"), item("3"), item("1"), item("2"), item("4", complete: false)]
        func adjacent(_ id: String) -> ReaderNeighbors {
            let queue = ReaderNeighbors.groupQueue(id, books: books, groups: library, sort: .title, records: [:], japanese: false)
            return .resolve(.init(id: id), queue: queue, items: books, bookmarks: [:])
        }
        XCTAssertEqual(adjacent("3").previous?.id, "1")
        XCTAssertEqual(adjacent("3").next?.id, "11")
        XCTAssertNil(adjacent("11").next)
        XCTAssertNil(adjacent("1").previous)
        XCTAssertNil(adjacent("2").next)
        XCTAssertNil(adjacent("4").next)
    }

    func testLibraryAggregationAndRecentCutoff() {
        let books = [item("1"), item("2"), item("3", complete: false)]
        let artist = GalleryTag.Content(rawNamespace: "artist", text: "A B", isVotedUp: false, isVotedDown: false,
                                        textColor: nil, backgroundColor: nil)
        let tags = ["1": [GalleryTag(rawNamespace: "artist", contents: [artist, artist])]]
        XCTAssertEqual(LibraryGrouping.artist.buckets(books, tags: tags)["A B"]?.map(\.id), ["1"])
        XCTAssertEqual(LibraryGrouping.tag.buckets(books, tags: tags)["artist:A B"]?.map(\.id), ["1"])
        XCTAssertEqual(LibraryGrouping.language.buckets(books).values.first?.count, 2)
        let group = UUID()
        let shelf = LocalShelf.group(group, "Series")
        XCTAssertEqual(shelf.books(in: books, assignments: ["2": group, "3": group], tags: [:]).map(\.id), ["2"])
        XCTAssertEqual(LocalShelf.artist("A B").books(in: books, assignments: [:], tags: tags).map(\.id), ["1"])
        func search(_ text: String) -> [String] {
            LibraryFilter().select(books, sortedBy: .title, records: [:], displaysJapaneseTitle: false,
                                   tags: tags, searchText: text).map(\.id)
        }
        XCTAssertEqual(search(#"a:"a b$""#), ["1"])
        XCTAssertEqual(search(#"-artist:"A B$""#), ["2"])
        XCTAssertEqual(search(#"observatory a:"a b$""#), ["1"])
        let filter = LibraryFilter(facet: .init(kind: .artist, value: "A B"))
        XCTAssertEqual(filter.select(books, sortedBy: .title, records: [:],
                                    displaysJapaneseTitle: false, tags: tags).map(\.id), ["1"])
        XCTAssertTrue(LibraryFilter(addedSince: .now).select(books, sortedBy: .title, records: [:],
                                                           displaysJapaneseTitle: false).isEmpty)
    }

    func testPrefetchBoundsOnLongAndShortBooks() {
        XCTAssertEqual(ReadingReducer.prefetchWindow(page: 1, count: 3, limit: 18), [2, 3])
        XCTAssertTrue(ReadingReducer.prefetchWindow(page: 0, count: 3, limit: 18).isEmpty)
        for page in [1, 200, 9999, 10000] {
            let indices = ReadingReducer.prefetchWindow(page: page, count: 10000, limit: 50)
            XCTAssertEqual(Set(indices).count, 18)
            XCTAssertFalse(indices.contains(page))
            XCTAssertTrue(indices.allSatisfy { (1...10000).contains($0) })
        }
    }

    func testTagEditsPreserveNamesQuotesAndDuplicateTokens() throws {
        let text = #"note a:"first last$" l:japanese$ l:japanese$ "#
        let tokens = QueryTag.parse(text)
        XCTAssertEqual(tokens.count, 3)
        let second = try XCTUnwrap(tokens.last)
        XCTAssertEqual(second.replacing(in: text, with: "l:chinese$"), #"note a:"first last$" l:japanese$ l:chinese$ "#)
        XCTAssertEqual(second.replacing(in: text, with: ""), #"note a:"first last$" l:japanese$ "#)
        XCTAssertEqual(second.replacing(in: "changed", with: ""), "changed")
    }

    func testSavedSearchAndHistoryRoundTrip() throws {
        var filter = Filter()
        filter.included.remove(.manga)
        filter.minimumRating = 4
        var saved = SearchFavorites()
        let entry = SavedGallerySearch(query: "l:japanese$", filter: filter, sort: .rating, name: "Rated")
        saved.save(entry)
        saved.save(entry)
        saved.togglePin(entry.query)
        XCTAssertEqual(saved.searches.count, 1)
        let data = try JSONEncoder().encode(saved)
        XCTAssertEqual(try JSONDecoder().decode(SearchFavorites.self, from: data), saved)
        let merged = SearchHistoryChange.insert("  Star  ").applying(to: ["star", "Moon"])
        XCTAssertEqual(merged, ["Moon", "Star"])
        XCTAssertEqual(SearchHistoryChange.remove("STAR").applying(to: merged), ["Moon"])
        XCTAssertTrue(SearchHistoryChange.clear.applying(to: merged).isEmpty)
        XCTAssertEqual(SearchHistoryChange.insert("last").applying(to: (0...30).map(String.init)).count, 20)
    }

    func testLibrarySeparatesTasksAndFiltersStatusBeforeSorting() {
        let items = [item("11"), item("2"), item("1", complete: false), item("3")]
        let records: [String: ReadingRecord] = [
            "11": .init(page: 3, metadata: .init(lastRead: .now)), "3": .init(page: 61)
        ]
        func ids(_ filter: LibraryFilter, sort: LibrarySort = .title) -> [String] {
            filter.select(items, sortedBy: sort, records: records, displaysJapaneseTitle: false).map(\.id)
        }
        XCTAssertEqual(ids(.init()), ["2", "3", "11"])
        XCTAssertEqual(ids(.init(), sort: .lastRead).first, "11")
        XCTAssertEqual(ids(.init(status: .reading)), ["11"])
        XCTAssertEqual(ids(.init(status: .finished)), ["3"])
        XCTAssertEqual(ids(.init(status: .unread)), ["2"])
        XCTAssertTrue(ids(.init(language: .english)).isEmpty)
    }

    @MainActor func testDeletingDownloadsClosesOnlyTheMatchingDetail() async {
        var state = CacheReducer.State()
        state.items = [item("100"), item("101")]
        let store = Store(initialState: state) { CacheReducer() } withDependencies: {
            $0.cacheClient = .noop
        }
        await store.send(.setNavigation(.detail("100"))).finish()
        await store.send(.setNavigation(.detail("101"))).finish()
        await store.send(.deleteSelection(["100"])).finish()
        XCTAssertEqual(store.route, .detail("101"))
        await store.send(.deleteSelection(["101"])).finish()
        XCTAssertNil(store.route)
        await store.send(.itemsUpdated([])).finish()
        await store.send(.setNavigation(.detail("101"))).finish()
        XCTAssertNil(store.route)
    }

    @MainActor func testLibraryReconcilesMissingPagesAndCoverOnlyLayout() {
        var state = CacheReducer.State()
        var book = item("100")
        state.items = [book, item("101", complete: false)]
        XCTAssertEqual(state.completedIDs, ["100"])
        book.pageFiles[1] = nil
        state.items = [book]
        XCTAssertTrue(state.completedIDs.isEmpty)
        var setting = Setting()
        setting.listDisplayMode = .covers
        XCTAssertEqual(GalleryThumbnailCell.informationHeight(
            gallery: book.gallery, setting: setting, availableWidth: 135
        ), 0)
        setting.listDisplayMode = .waterfall
        XCTAssertGreaterThan(GalleryThumbnailCell.informationHeight(
            gallery: book.gallery, setting: setting, availableWidth: 135
        ), 0)
    }

    func testLegacyGroupsAndCoverMoves() throws {
        let id = UUID()
        let legacy = #"{"schemaVersion":1,"groups":[{"id":"\#(id)","name":"One"}],"assignments":{"10":"\#(id)"}}"#
        var library = try JSONDecoder().decode(DownloadGroupLibrary.self, from: Data(legacy.utf8))
        XCTAssertNil(library.groups.first?.coverID)
        XCTAssertThrowsError(try library.apply(.cover(id, "11")))
        try library.apply(.cover(id, "10"))
        let encoded = try JSONEncoder().encode(library)
        XCTAssertEqual(try JSONDecoder().decode(DownloadGroupLibrary.self, from: encoded).groups.first?.coverID, "10")
        try library.apply(.assign(["10"], nil))
        XCTAssertNil(library.groups.first?.coverID)
    }

    @Observable final class PreviewState {
        var revision = 0
        var url: URL?
    }

    private struct ShareFixture: View {
        @Bindable var preview: PreviewState

        var body: some View {
            Color.clear.id(preview.revision).modifier(GallerySharePresentation(url: $preview.url))
        }
    }

    @MainActor func testSharePresentsAgainWhenPreviewIsDismissed() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let preview = PreviewState()
        let host = UIHostingController(rootView: ShareFixture(preview: preview))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        try await Task.sleep(for: .milliseconds(100))
        for _ in 0..<2 {
            preview.url = URL(string: "https://example.com/gallery")
            preview.revision += 1
            for _ in 0..<40 where host.presentedViewController == nil {
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertNotNil(host.presentedViewController)
            try await Task.sleep(for: .milliseconds(600))
            preview.url = nil
            for _ in 0..<40 where host.presentedViewController != nil {
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertNil(host.presentedViewController)
        }
    }

    @MainActor private func checkShelfResizing(_ books: [Gallery], window: UIWindow) async throws {
        let menu = GalleryContextMenuConfiguration.standard(
            user: .init(), setting: .init(), blurRadius: 0, tagTranslator: .init()
        )
        func shelf(_ entries: [Gallery]) -> some View {
            HomeShelf(section: .resume, galleries: entries, downloads: [:], showAll: {}, open: { _ in })
                .environment(\.galleryContextMenuConfiguration, menu)
        }
        let host = UIHostingController(rootView: shelf(books))
        let root = UIViewController()
        window.rootViewController = root
        window.makeKeyAndVisible()
        root.addChild(host)
        root.view.addSubview(host.view)
        host.didMove(toParent: root)
        let width = window.bounds.width
        for (name, size, index) in [("Wide", width, 0), ("Narrow", min(width, 345), 6), ("Restored", width, 3)] {
            host.view.frame = CGRect(x: 0, y: 60, width: size, height: 350)
            host.rootView = shelf([books[index]] + books)
            try await Task.sleep(for: .milliseconds(500))
            let image = UIGraphicsImageRenderer(bounds: host.view.bounds).image { _ in
                host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = "3.0 Shelf-\(name)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    @Observable fileprivate final class LibraryTabs { var selected = 0 }

    @MainActor func testLibraryResizingOnIPad() async throws {
        guard DeviceUtil.isPad else { throw XCTSkip("iPad window resizing") }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
            defaults.removePersistentDomain(forName: suite)
        }
        let container = UIViewController()
        window.rootViewController = container
        window.makeKeyAndVisible()
        func find<T: UIView>(_ type: T.Type, in root: UIView, matching: (T) -> Bool) -> T? {
            guard !root.isHidden, root.alpha > 0, root.window === window else { return nil }
            if let view = root as? T, matching(view) { return view }
            for child in root.subviews {
                if let view = find(type, in: child, matching: matching) { return view }
            }
            return nil
        }

        for mode in [ListDisplayMode.waterfall, .covers, .detail] {
            let label = String(describing: mode)
            var state = AppReducer.State()
            state.tabBarState.tabBarItemType = .cache
            state.settingState.setting.listDisplayMode = mode
            state.cacheState.items = (1...45).map { item(String($0)) }
            try state.cacheState.groups.apply(.create(UUID(), "Shelf"))
            let store = Store(initialState: state) {
                Reduce<AppReducer.State, AppReducer.Action> { _, _ in .none }
            }
            let host = UIHostingController(rootView: GeometryReader { proxy in
                TabBarView(store: store).environment(\.windowSize, proxy.size).defaultAppStorage(defaults)
            })
            container.addChild(host)
            host.view.frame = container.view.bounds
            container.view.addSubview(host.view)
            host.didMove(toParent: container)
            defer {
                host.willMove(toParent: nil)
                host.view.removeFromSuperview()
                host.removeFromParent()
            }
            try await Task.sleep(for: .milliseconds(600))
            host.view.frame.size.width = 406
            host.traitOverrides.horizontalSizeClass = .compact
            try await Task.sleep(for: .milliseconds(800))
            let bar = try XCTUnwrap(find(UINavigationBar.self, in: host.view) {
                $0.topItem?.title == AppNavigationItem.cache.title
            }, label)
            let list = try XCTUnwrap(find(UIScrollView.self, in: host.view) {
                $0.bounds.height > 180 && $0.contentSize.height > $0.bounds.height
            }, label)
            let selector = try XCTUnwrap(find(UISegmentedControl.self, in: host.view) { $0.numberOfSegments == 2 })
            func checkNavigationInset() {
                let edge = list.convert(list.bounds, to: window).minY + list.adjustedContentInset.top
                let segment = selector.convert(selector.bounds, to: window)
                XCTAssertLessThanOrEqual(edge, segment.minY + 1, label)
                XCTAssertGreaterThanOrEqual(segment.minY, bar.convert(bar.bounds, to: window).maxY - 1, label)
            }

            // Start at the expanded scroll edge even if the wide window used an inline title.
            list.setContentOffset(CGPoint(x: 0, y: -list.adjustedContentInset.top - 20), animated: false)
            try await Task.sleep(for: .milliseconds(200))
            list.setContentOffset(CGPoint(x: 0, y: -list.adjustedContentInset.top), animated: false)
            try await Task.sleep(for: .milliseconds(650))
            let expanded = bar.bounds.height
            checkNavigationInset()
            let grid = try XCTUnwrap(list as? UICollectionView, label)
            let first = try XCTUnwrap(grid.cellForItem(at: IndexPath(item: 0, section: 0)), label)
            let initialY = first.convert(first.bounds, to: window).minY
            // The title must finish collapsing on a short swipe without shifting the list a second time.
            list.setContentOffset(CGPoint(x: 0, y: 70 - list.adjustedContentInset.top), animated: true)
            try await Task.sleep(for: .milliseconds(600))
            let collapsed = bar.bounds.height
            let rowY = first.convert(first.bounds, to: window).minY
            XCTAssertEqual(rowY, initialY - 70, accuracy: 1, label)
            XCTAssertLessThan(collapsed, expanded, label)
            checkNavigationInset()
            try await Task.sleep(for: .milliseconds(400))
            XCTAssertEqual(bar.bounds.height, collapsed, accuracy: 1, label)
            XCTAssertTrue(first.window === window, label)
            XCTAssertEqual(first.convert(first.bounds, to: window).minY, rowY, accuracy: 1, label)
        }
    }

    @MainActor func testLibraryTitleFollowsScrolling() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
            defaults.removePersistentDomain(forName: suite)
        }
        var downloads = CacheReducer.State()
        defaults.set(1, forKey: "gallery.columnOffset")
        downloads.items = (1...(DeviceUtil.isPhone ? 17 : 45)).map { item(String($0)) }
        // A Max-size phone fits three group columns; provide enough rows for a full swipe.
        for index in 1...(DeviceUtil.isPhone ? 10 : 32) {
            try downloads.groups.apply(.create(UUID(), "Shelf \(index)"))
        }
        func find<T: UIView>(_ type: T.Type, in root: UIView, matching: (T) -> Bool = { _ in true }) -> T? {
            if let match = root as? T, matching(match) { return match }
            for child in root.subviews {
                if let match = find(type, in: child, matching: matching) { return match }
            }
            return nil
        }
        let cases: [(ListDisplayMode, Bool, Bool)] = [
            (.waterfall, false, false), (.covers, false, false), (.detail, false, false),
            (.covers, true, false), (.covers, false, true)
        ]
        for (mode, groups, pushed) in cases {
            // On a cold launch, the book index and group metadata arrive separately.
            let coldStart = mode == .waterfall
            let cache = Store(initialState: coldStart ? CacheReducer.State() : downloads) {
                Reduce<CacheReducer.State, CacheReducer.Action> { state, action in
                    if case .itemsUpdated(let items) = action { state.items = items }
                    if case .groupsUpdated(.success(let groups)) = action { state.groups = groups }
                    return .none
                }
            }
            defaults.set(groups, forKey: "library.groupsView")
            var setting = Setting()
            setting.listDisplayMode = mode
            let library = CacheView(store: cache, user: .init(), setting: .constant(setting),
                                    blurRadius: 0, tagTranslator: .init(), embedsInNavigationStack: !pushed)
            let searchStore = Store(initialState: SearchRootReducer.State()) {
                Reduce<SearchRootReducer.State, SearchRootReducer.Action> { _, _ in .none }
            }
            @Bindable var tabs = LibraryTabs()
            let host = UIHostingController(rootView: TabView(selection: $tabs.selected) {
                Tab("Home", systemImage: "house", value: 0) {
                    NavigationStack { ScrollView { Text("Home") }.navigationTitle("Home") }
                }
                Tab("Favorites", systemImage: "heart", value: 1) { Color.clear }
                Tab("Library", systemImage: "books.vertical", value: 2) {
                    if pushed {
                        NavigationStack(path: .constant([1])) {
                            Text("All").navigationDestination(for: Int.self) { _ in library }
                        }
                    } else {
                        library
                    }
                }
                Tab("Search", systemImage: "magnifyingglass", value: 3) {
                    SearchRootView(store: searchStore, user: .init(), setting: .constant(setting),
                                   blurRadius: 0, tagTranslator: .init())
                }
                Tab("All", systemImage: "square.grid.2x2", value: 4) { Color.clear }
            }.defaultAppStorage(defaults))
            window.rootViewController = host
            window.makeKeyAndVisible()
            try await Task.sleep(for: .milliseconds(250))
            tabs.selected = 2
            if coldStart {
                try await Task.sleep(for: .milliseconds(200))
                cache.send(.itemsUpdated(downloads.items))
                try await Task.sleep(for: .milliseconds(140))
                cache.send(.groupsUpdated(.success(downloads.groups)))
            }
            try await Task.sleep(for: .milliseconds(800))
            let bar = try XCTUnwrap(find(UINavigationBar.self, in: host.view) {
                $0.topItem?.title == L10n.Localizable.CacheView.Title.cache
            })
            let label = pushed ? "pushed" : groups ? "groups" : String(describing: mode)
            let list = try XCTUnwrap(find(UIScrollView.self, in: host.view) {
                $0.bounds.height > 180 && $0.contentSize.height > $0.bounds.height
            }, label)
            let collapses = !pushed && (DeviceUtil.isPhone || host.traitCollection.horizontalSizeClass == .compact)
            func visibleTitle(_ text: String = L10n.Localizable.CacheView.Title.cache) throws -> UILabel {
                try XCTUnwrap(find(UILabel.self, in: host.view) { view in
                    guard view.text == text, view.window === window else { return false }
                    var current: UIView? = view
                    while let ancestor = current {
                        if ancestor.isHidden || ancestor.alpha < 0.5 { return false }
                        current = ancestor.superview
                    }
                    return view.convert(view.bounds, to: window).midY > 0
                }, label)
            }
            let expanded = bar.bounds.height
            let titleSize = try visibleTitle().font.pointSize
            let initialOffset = list.contentOffset
            let selector = try XCTUnwrap(find(UISegmentedControl.self, in: host.view) { $0.numberOfSegments == 2 })
            let selectorTop = selector.convert(selector.bounds, to: window).minY
            func contentTop() -> CGFloat {
                list.convert(list.bounds, to: window).minY + list.adjustedContentInset.top
            }
            let listTop = contentTop()
            let search = try XCTUnwrap(find(UISearchTextField.self, in: host.view))
            func checkHeader() {
                let segment = selector.convert(selector.bounds, to: window)
                XCTAssertGreaterThanOrEqual(contentTop(), segment.maxY - 1, label)
                XCTAssertLessThanOrEqual(search.convert(search.bounds, to: window).maxY, segment.minY + 1, label)
            }
            checkHeader()
            XCTAssertNil(list.refreshControl, label)
            if coldStart {
                tabs.selected = 0
                try await Task.sleep(for: .milliseconds(500))
                tabs.selected = 2
                try await Task.sleep(for: .milliseconds(650))
                XCTAssertEqual(bar.bounds.height, expanded, accuracy: 1, label)
                XCTAssertEqual(contentTop(), listTop, accuracy: 1, label)
                XCTAssertEqual(try visibleTitle().font.pointSize, titleSize, accuracy: 1, label)
            }
            XCTAssertGreaterThanOrEqual(selectorTop, bar.convert(bar.bounds, to: window).maxY - 1, label)
            XCTAssertGreaterThanOrEqual(list.convert(list.bounds, to: window).maxY, window.bounds.maxY - 1, label)
            if !groups, let grid = list as? UICollectionView {
                let first = try XCTUnwrap(grid.cellForItem(at: IndexPath(item: 0, section: 0)))
                let status = try XCTUnwrap(find(UISegmentedControl.self, in: host.view) { $0.numberOfSegments == 4 })
                XCTAssertGreaterThan(first.convert(first.bounds, to: window).minY,
                                     status.convert(status.bounds, to: window).maxY, label)
            }
            if collapses {
                // Check the motion before the title collapses, not just the two resting sizes.
                let title = try visibleTitle()
                let start = title.convert(title.bounds, to: window).minY
                for delta: CGFloat in [10, 20, 10] {
                    list.setContentOffset(CGPoint(x: 0, y: initialOffset.y + delta), animated: false)
                    try await Task.sleep(for: .milliseconds(90))
                    XCTAssertEqual(title.convert(title.bounds, to: window).minY, start - delta, accuracy: 1, label)
                }
            }
            list.setContentOffset(CGPoint(x: 0, y: 330 - list.adjustedContentInset.top), animated: true)
            try await Task.sleep(for: .milliseconds(850))
            checkHeader()
            XCTAssertEqual(bar.topItem?.title, L10n.Localizable.CacheView.Title.cache)
            if collapses {
                XCTAssertLessThan(bar.bounds.height, expanded, label)
                XCTAssertLessThan(try visibleTitle().font.pointSize, titleSize, label)
            } else {
                XCTAssertEqual(try visibleTitle().font.pointSize, titleSize, accuracy: 1, label)
            }
            XCTAssertEqual(selector.convert(selector.bounds, to: window).minY, selectorTop - expanded + bar.bounds.height,
                           accuracy: 1, label)
            if coldStart {
                let position = list.contentOffset.y
                func selectTab(_ index: Int) async throws {
                    tabs.selected = index
                    try await Task.sleep(for: .milliseconds(500))
                }
                let searchTitle = L10n.Localizable.SearchView.Title.search
                try await selectTab(3)
                let fromLibrary = try visibleTitle(searchTitle).font.pointSize
                XCTAssertEqual(fromLibrary, titleSize, accuracy: 1)
                try await selectTab(0)
                try await selectTab(3)
                XCTAssertEqual(try visibleTitle(searchTitle).font.pointSize, fromLibrary, accuracy: 1)
                try await selectTab(2)
                XCTAssertEqual(list.contentOffset.y, position, accuracy: 1)
            }
            list.setContentOffset(initialOffset, animated: true)
            try await Task.sleep(for: .milliseconds(850))
            XCTAssertEqual(bar.bounds.height, expanded, accuracy: 1, label)
            list.setContentOffset(CGPoint(x: 0, y: -list.adjustedContentInset.top - 178), animated: false)
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(try visibleTitle().font.pointSize, titleSize, accuracy: 1, label)
            let pull = max(0, -list.contentOffset.y - list.adjustedContentInset.top)
            if !groups { XCTAssertGreaterThan(pull, 0, label) }
            XCTAssertEqual(selector.convert(selector.bounds, to: window).minY, selectorTop + pull, accuracy: 1, label)

            list.setContentOffset(initialOffset, animated: true)
            try await Task.sleep(for: .milliseconds(450))
            XCTAssertEqual(list.contentOffset.y + list.adjustedContentInset.top, 0, accuracy: 1, label)
            XCTAssertEqual(bar.bounds.height, expanded, accuracy: 1, label)
            XCTAssertEqual(try visibleTitle().font.pointSize, titleSize, accuracy: 1, label)
            if coldStart {
                list.setContentOffset(CGPoint(x: 0, y: 200 - list.adjustedContentInset.top), animated: false)
                try await Task.sleep(for: .milliseconds(350))
                selector.selectedSegmentIndex = 1
                selector.sendActions(for: .valueChanged)
                try await Task.sleep(for: .milliseconds(500))
                XCTAssertTrue(defaults.bool(forKey: "library.groupsView"))
                let groupBar = try XCTUnwrap(find(UINavigationBar.self, in: host.view) {
                    $0.window != nil && $0.topItem?.title == L10n.Localizable.CacheView.Title.cache
                })
                XCTAssertEqual(groupBar.bounds.height, expanded, accuracy: 1, label)
                XCTAssertEqual(try visibleTitle().font.pointSize, titleSize, accuracy: 1, label)
            }
        }
    }
    @MainActor func testLibraryScreensAtDeviceWidth() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
            try? FileManager.default.removeItem(at: directory)
        }
        let items = try (1...24).map { index -> GalleryCacheItem in
            let url = directory.appendingPathComponent("\(index).png")
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: 144, height: 204))
            try renderer.pngData { context in
                UIColor(hue: CGFloat(index % 12) / 12, saturation: 0.35, brightness: 0.65, alpha: 1).setFill()
                context.fill(CGRect(x: 0, y: 0, width: 144, height: 204))
                "\(index)".draw(at: CGPoint(x: 14, y: 36), withAttributes: [
                    .font: UIFont.boldSystemFont(ofSize: 64), .foregroundColor: UIColor.white
                ])
            }.write(to: url)
            return item(String(index), complete: index != 12, url: url)
        }
        var downloads = CacheReducer.State()
        downloads.items = items
        downloads.hasLoadedGroups = true
        let id = UUID()
        try downloads.groups.apply(.create(id, "Summer"))
        try downloads.groups.apply(.assign(["1", "2"], id))
        try downloads.groups.apply(.style(id, icon: "star", tint: 2, pinned: true))
        let suite = UUID().uuidString
        let homeDefaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { homeDefaults.removePersistentDomain(forName: suite) }
        homeDefaults.set("downloads,pinned,resume,popular,frontpage,toplists", forKey: "home.modules.v1")
        let cache = Store(initialState: downloads) { Reduce<CacheReducer.State, CacheReducer.Action> { _, _ in .none } }
        var home = HomeReducer.State()
        home.popularGalleries = items.map(\.gallery)
        home.frontpageGalleries = home.popularGalleries
        home.toplistsGalleries = Dictionary(uniqueKeysWithValues: ToplistsType.allCases.map {
            ($0.categoryIndex, home.popularGalleries)
        })
        let homeStore = Store(initialState: home) { Reduce<HomeReducer.State, HomeReducer.Action> { _, _ in .none } }
        var detail = DetailReducer.State()
        detail.gallery = items[0].gallery
        detail.galleryDetail = items[0].detail
        detail.cacheItem = items[0]
        detail.galleryPreviewURLs = Dictionary(uniqueKeysWithValues: items.enumerated().map {
            ($0.offset + 1, $0.element.gallery.coverURL!)
        })
        let detailStore = Store(initialState: detail) { Reduce<DetailReducer.State, DetailReducer.Action> { _, _ in .none } }
        var reading = ReadingReducer.State()
        reading.gallery = items[0].gallery
        reading.imageURLs = Dictionary(uniqueKeysWithValues: (1...61).map { index in
            (index, items[(index - 1) % items.count].gallery.coverURL!)
        })
        let reader = Store(initialState: reading) { Reduce<ReadingReducer.State, ReadingReducer.Action> { _, _ in .none } }
        try await checkShelfResizing(items.map(\.gallery), window: window)
        var searchState = SearchRootReducer.State()
        searchState.historyKeywords = ["Morning", "Summer"]
        searchState.quickSearchWords = [.init(name: "Seasons", content: "Spring")]
        let search = Store(initialState: searchState) {
            Reduce<SearchRootReducer.State, SearchRootReducer.Action> { _, _ in .none }
        }
        var active = Filter()
        active.toggle(.manga)
        active.minimumRating = 4
        active.lower = "50"
        var results = SearchReducer.State()
        results.committedFilter = active
        results.results.replace(items.map(\.gallery))
        let resultStore = Store(initialState: results) {
            Reduce<SearchReducer.State, SearchReducer.Action> { _, _ in .none }
        }
        var covers = Setting()
        covers.listDisplayMode = .covers
        let library = TabView(selection: .constant(3)) {
            Tab("Home", systemImage: "house", value: 0) { Color.clear }
            Tab("Favorites", systemImage: "heart", value: 1) { Color.clear }
            Tab("Library", systemImage: "books.vertical", value: 3) {
                CacheView(store: cache, user: .init(), setting: .constant(covers),
                          blurRadius: 0, tagTranslator: .init())
            }
            Tab("Search", systemImage: "magnifyingglass", value: 2) { Color.clear }
            Tab("Settings", systemImage: "gear", value: 4) { Color.clear }
        }
        .tabViewStyle(.sidebarAdaptable)
        .defaultAdaptableTabBarPlacement(.tabBar)
        .environment(\.colorScheme, .dark)
        var views: [(String, AnyView)] = [
            ("LibraryTab", AnyView(library)),
            ("Filters", AnyView(FiltersView(active, range: .search) { _ in })),
            ("Filtered", AnyView(NavigationStack {
                SearchView(store: resultStore, user: .init(), setting: .constant(covers),
                           blurRadius: 0, tagTranslator: .init())
            })),
            ("Following", AnyView(NavigationStack {
                WatchedEmptyView(narrowed: false, manage: {}, reset: {}, retry: {})
                    .navigationTitle(L10n.Localizable.WatchedView.Title.watched)
            })),
            ("Search", AnyView(SearchRootView(store: search, user: .init(), setting: .constant(.init()),
                                              blurRadius: 0, tagTranslator: .init()))),
            ("Home", AnyView(HomeView(store: homeStore, cache: cache, user: .init(), setting: .constant(.init()),
                                      blurRadius: 0, tagTranslator: .init()).defaultAppStorage(homeDefaults))),
            ("Detail", AnyView(NavigationStack {
                DetailView(store: detailStore, gid: "1", user: .init(), setting: .constant(.init()),
                           blurRadius: 0, tagTranslator: .init())
            })),
            ("Library", AnyView(CacheView(store: cache, user: .init(), setting: .constant(.init()),
                                         blurRadius: 0, tagTranslator: .init()))),
            ("Groups", AnyView(NavigationStack {
                GroupShelf(items: items, groups: downloads.groups, tags: [:]) { _, _ in }
            })),
            ("BookSettings", AnyView(NavigationStack {
                ReadingSettingView(setting: .constant(.init()), scope: .constant(true), reset: {})
            })),
            ("Smart", AnyView(SmartGroupEditor(draft: SmartGroup(name: "Series"), items: items,
                                               groups: downloads.groups, tags: [:], save: { _ in }, existing: false))),
            ("Tasks", AnyView(NavigationStack {
                DownloadManager(items: [items[11]], cellular: .constant(false), actions: { _ in [] }, open: { _ in })
            })),
            ("About", AnyView(NavigationStack { AboutView() })),
            ("Legacy", AnyView(NavigationStack { LegacyCreditsView() })),
            ("Settings", AnyView(SettingView(store: .init(initialState: .init()) { SettingReducer() }, blurRadius: 0))),
            ("Pages", AnyView(ReaderPages(store: reader, current: 6, close: {}) { _ in }))
        ]
        var samples = items.map(\.gallery)
        for index in samples.indices {
            let language = TagNamespace.language.rawValue
            samples[index].tags = [GalleryTag(rawNamespace: language, contents: [
                .init(rawNamespace: language, text: "japanese", isVotedUp: false, isVotedDown: false,
                      textColor: nil, backgroundColor: nil)
            ])]
            if index.isMultiple(of: 3) {
                samples[index].title += " · Notes on the night sky"
            }
        }
        let history = Store(initialState: HistoryReducer.State(galleries: samples)) {
            Reduce<HistoryReducer.State, HistoryReducer.Action> { _, _ in .none }
        }
        for mode in ListDisplayMode.allCases {
            var setting = Setting()
            setting.listDisplayMode = mode
            let tabs = TabView(selection: .constant(1)) {
                Tab("Home", systemImage: "house", value: 0) { Color.clear }
                Tab("Search", systemImage: "magnifyingglass", value: 1) {
                    NavigationStack(path: .constant([1])) {
                        Text("Search").navigationDestination(for: Int.self) { _ in
                            HistoryView(store: history, user: .init(), setting: .constant(setting),
                                        blurRadius: 0, tagTranslator: .init(), embedsInNavigationStack: false)
                        }
                    }
                }
                Tab("Favorites", systemImage: "heart", value: 2) { Color.clear }
                Tab("Library", systemImage: "books.vertical", value: 3) { Color.clear }
                Tab("Settings", systemImage: "gear", value: 4) { Color.clear }
            }
            .tabViewStyle(.sidebarAdaptable)
            .defaultAdaptableTabBarPlacement(.tabBar)
            views.append(("History-\(mode)", AnyView(tabs)))
        }
        for (name, view) in views {
            var size = window.bounds.size
            if DeviceUtil.isPad && name == "History-waterfall" {
                size = CGSize(width: max(size.width, size.height), height: min(size.width, size.height))
            }
            let host = UIHostingController(rootView: view.environment(\.windowSize, size))
            let root = UIViewController()
            window.rootViewController = root
            window.makeKeyAndVisible()
            root.addChild(host)
            root.view.addSubview(host.view)
            host.view.frame = CGRect(origin: .zero, size: size)
            host.didMove(toParent: root)
            try await Task.sleep(for: .milliseconds(400))
            if DeviceUtil.isPad, name.hasPrefix("History") {
                func hideSidebar(in controller: UIViewController) {
                    if let tabs = controller as? UITabBarController {
                        tabs.sidebar.isHidden = true
                    }
                    controller.children.forEach { hideSidebar(in: $0) }
                }
                hideSidebar(in: host)
            }
            try await Task.sleep(for: .milliseconds(800))
            XCTAssertEqual(host.view.bounds.size, size)
            if !DeviceUtil.isPad && name == "LibraryTab" {
                func grid(_ root: UIView) -> UICollectionView? {
                    if let list = root as? UICollectionView, list.bounds.height > 180 { return list }
                    return root.subviews.lazy.compactMap(grid).first
                }
                let list = try XCTUnwrap(grid(host.view))
                XCTAssertGreaterThanOrEqual(list.convert(list.bounds, to: host.view).maxY, size.height - 1)
                XCTAssertGreaterThan(list.adjustedContentInset.bottom, 0)
                let initialOffset = list.contentOffset
                let count = list.numberOfItems(inSection: 0)
                let last = IndexPath(item: try XCTUnwrap((0..<count).last), section: 0)
                list.scrollToItem(at: last, at: .bottom, animated: false)
                list.layoutIfNeeded()
                let cell = try XCTUnwrap(list.cellForItem(at: last))
                XCTAssertLessThanOrEqual(cell.convert(cell.bounds, to: host.view).maxY,
                                         size.height - list.adjustedContentInset.bottom + 1)
                list.setContentOffset(initialOffset, animated: false)
                list.layoutIfNeeded()
            }
            if name.hasPrefix("History") || name == "Filtered" {
                func find<T: UIView>(_ type: T.Type, in root: UIView) -> T? {
                    if let match = root as? T { return match }
                    return root.subviews.lazy.compactMap { find(type, in: $0) }.first
                }
                let nav = try XCTUnwrap(find(UINavigationBar.self, in: host.view))
                if name.hasPrefix("History") {
                    XCTAssertEqual(nav.topItem?.title, L10n.Localizable.HistoryView.Title.history)
                }
                if let field = find(UISearchTextField.self, in: host.view), field.window != nil,
                   let list = find(UICollectionView.self, in: host.view),
                   let first = list.cellForItem(at: IndexPath(item: 0, section: 0)) {
                    let searchBottom = field.convert(field.bounds, to: host.view).maxY
                    let firstTop = first.convert(first.bounds, to: host.view).minY
                    XCTAssertGreaterThanOrEqual(firstTop, searchBottom + (name == "Filtered" ? 40 : -1), name)
                }
            }
            let image = UIGraphicsImageRenderer(bounds: host.view.bounds).image { _ in
                host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = "3.0 \(name)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
}
