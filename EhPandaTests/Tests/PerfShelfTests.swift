import XCTest
import SwiftUI
import ComposableArchitecture
import CoreSpotlight
import os
@testable import EhPanda

// A newly launched XCTest host may run tests before its scene has connected.
// Wait outside the measured interval, and still fail if the host never appears.
@MainActor func performanceWindowScene() async throws -> UIWindowScene {
    func scene() -> UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
    }
    for _ in 0..<200 {
        if let active = scene() { return active }
        try await Task.sleep(for: .milliseconds(20))
    }
    return try XCTUnwrap(scene())
}

final class PerfShelfTests: XCTestCase {
    private func makeBooks(_ count: Int) throws -> [GalleryCacheItem] {
        let root = try XCTUnwrap(FileUtil.prepareGalleryCachesDirectoryURL())
        let prefix = "PerfShelf-" + UUID().uuidString
        let png = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 8, height: 12))
            .image { $0.fill(CGRect(x: 0, y: 0, width: 8, height: 12)) }.pngData())
        let file = "1.png"
        var created = [URL]()
        defer {
            let folders = created
            addTeardownBlock { for folder in folders { try FileManager.default.removeItem(at: folder) } }
        }
        return try (1...count).map { index in
            let name = "\(prefix)-\(index)"
            let folder = root.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            created.append(folder)
            try png.write(to: folder.appendingPathComponent(file))
            let id = String(9100000 + index)
            let date = Date(timeIntervalSince1970: TimeInterval(index))
            let gallery = Gallery(gid: id, token: "sample", title: "Volume \(index)", rating: 4,
                                  tags: [], category: .manga, pageCount: 1, postedDate: date,
                                  coverURL: nil, galleryURL: nil)
            let detail = GalleryDetail(
                gid: id, title: gallery.title, jpnTitle: nil, isFavorited: false, visibility: .yes,
                rating: 4, userRating: 0, ratingCount: 0, category: .manga, language: .japanese,
                uploader: "", postedDate: date, coverURL: nil, favoritedCount: 0, pageCount: 1,
                sizeCount: 1, sizeType: "MB", torrentCount: 0
            )
            return GalleryCacheItem(
                gallery: gallery, detail: detail, folderName: name, pageCount: 1, createdDate: date,
                status: .completed, imageQuality: .standard, updatedDate: date, byteCount: Int64(png.count),
                coverFileName: file, pageFiles: [1: file], remoteImageURLs: [:], originalImageURLs: [:]
            )
        }
    }

    #if !PERF_BASELINE
    @MainActor func testSpotlightRefreshesReplacedCoverOnlyWhenDisplayed() async throws {
        let items = try makeBooks(2)
        var cache = CacheClient.noop
        cache.items = { items }
        let galleries = IntentGalleryService(databaseClient: .noop, cacheClient: cache)
        let recent = GalleryEntity(gallery: items[0].gallery)
        let cover = try XCTUnwrap(items[0].coverFileURL)
        let other = try XCTUnwrap(items[1].coverFileURL)
        let writes = OSAllocatedUnfairLock(initialState: [[URL?]]())
        let service = SystemSearchIndexService(
            entityProvider: { includesCover in
                let cached = await galleries.cachedEntities(includesCover: includesCover)
                if !includesCover {
                    XCTAssertTrue(cached.allSatisfy { $0.coverRevision == nil && $0.coverURL == nil })
                }
                return IntentGalleryService.merging(primary: [recent], cached: cached)
            },
            indexClient: .init(
                isAvailable: { true },
                deleteGalleryItems: {},
                indexItems: { entries in
                    let thumbnails = entries.map { $0.attributeSet.thumbnailURL }
                    writes.withLock { $0.append(thumbnails) }
                }
            )
        )
        var setting = Setting()
        setting.enablesSystemContentSearch = true
        setting.displaysCoversInSystemSearch = true
        await service.synchronize(using: setting)
        await service.synchronize(using: setting)
        XCTAssertEqual(writes.withLock { $0 }, [[cover, other]])
        let manager = FileManager.default
        let oldDate = try XCTUnwrap(manager.attributesOfItem(atPath: cover.path)[.modificationDate] as? Date)
        try Data(contentsOf: cover).write(to: cover, options: .atomic)
        try manager.setAttributes([.modificationDate: oldDate], ofItemAtPath: cover.path)
        await service.synchronize(using: setting)
        await service.synchronize(using: setting)
        XCTAssertEqual(writes.withLock { $0.count }, 2)
        try manager.removeItem(at: other)
        try manager.createSymbolicLink(at: other, withDestinationURL: cover)
        await service.synchronize(using: setting)
        XCTAssertEqual(writes.withLock { $0.last }, [cover, nil])
        setting.displaysCoversInSystemSearch = false
        await service.synchronize(using: setting)
        XCTAssertEqual(writes.withLock { $0.last }, [nil, nil])
        let hiddenCount = writes.withLock { $0.count }
        try Data(contentsOf: cover).write(to: cover, options: .atomic)
        await service.synchronize(using: setting)
        XCTAssertEqual(writes.withLock { $0.count }, hiddenCount)
    }

    @MainActor func testIntentLocalKeywordSearchPreservesOrderAndCovers() async throws {
        let items = try makeBooks(30)
        var cache = CacheClient.noop
        cache.items = { items }
        let service = IntentGalleryService(databaseClient: .noop, cacheClient: cache)
        var changed = items[15].gallery
        changed.title = "Recent only"
        changed.uploader = "Creator"
        let first = GalleryEntity(gallery: changed)
        let recent = [first, GalleryEntity(gallery: items[21].gallery), first]
        try FileManager.default.removeItem(at: XCTUnwrap(items[1].coverFileURL))
        let cached = await service.cachedEntities()
        let all = IntentGalleryService.merging(primary: recent, cached: cached)
        for query in ["volume", "recent", "creator", "91000", "Volume 16", "Volume 30", "absent"] {
            for limit in [0, 1, 20, 40] {
                let expected = Array(all.filter { $0.matches(query) }.prefix(limit))
                let actual = await service.localMatches(query, limit: limit, recent: recent)
                XCTAssertEqual(actual.map(\.id), expected.map(\.id))
                XCTAssertEqual(actual.map(\.title), expected.map(\.title))
                XCTAssertEqual(actual.map(\.coverURL), expected.map(\.coverURL))
                XCTAssertEqual(actual.map(\.coverRevision), expected.map(\.coverRevision))
            }
        }
        let cancelled = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await service.localMatches("volume", limit: 20, recent: recent)
        }.value
        XCTAssertTrue(cancelled.isEmpty)
    }

    @MainActor func testIntentLocalKeywordBenchmark() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        let items = try makeBooks(300)
        var cache = CacheClient.noop
        cache.items = { items }
        let service = IntentGalleryService(databaseClient: .noop, cacheClient: cache)
        for query in ["volume", "Volume 300", "absent"] {
            var samples = [Double]()
            for pass in 0...5 {
                let start = CACurrentMediaTime()
                let result = await service.localMatches(query, limit: 20, recent: [])
                let elapsed = (CACurrentMediaTime() - start) * 1000
                XCTAssertEqual(result.compactMap(\.coverURL).count, query == "volume" ? 20 : query == "absent" ? 0 : 1)
                if pass > 0 { samples.append(elapsed) }
            }
            print("EH_PERF IntentKeywords query=\(query) median_ms=\(samples.sorted()[2]) samples_ms=\(samples)")
        }
    }

    @MainActor func testIntentCachedCoverBenchmark() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        let items = try makeBooks(300)
        var cache = CacheClient.noop
        cache.items = { items }
        let service = IntentGalleryService(databaseClient: .noop, cacheClient: cache)
        for includesCover in [true, false] {
            var samples = [Double]()
            for pass in 0...5 {
                let start = CACurrentMediaTime()
                let result = await service.cachedEntities(includesCover: includesCover)
                let elapsed = (CACurrentMediaTime() - start) * 1000
                XCTAssertEqual(result.count, items.count)
                XCTAssertEqual(result.compactMap(\.coverURL).count, includesCover ? items.count : 0)
                if pass > 0 { samples.append(elapsed) }
            }
            print("EH_PERF IntentCovers enabled=\(includesCover) n=\(items.count) "
                  + "median_ms=\(samples.sorted()[2]) samples_ms=\(samples)")
        }
    }

    @MainActor func testShelfSnapshotBatchIsBoundedAndRechecksChangedPaths() throws {
        let items = try makeBooks(16)
        let books = HomeShelf.visibleBooks([items[0].gallery] + items.map(\.gallery))
        let manager = FileManager.default
        let alias = try XCTUnwrap(items[1].directoryURL).deletingLastPathComponent()
            .appendingPathComponent(UUID().uuidString)
        try manager.createSymbolicLink(at: alias, withDestinationURL: XCTUnwrap(items[1].directoryURL))
        defer { try? manager.removeItem(at: alias) }
        var local = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        func resolve() -> [String: GalleryCacheItem.CoverFile.Snapshot] {
            HomeShelf.coverSnapshots(for: books, downloads: local)
        }
        XCTAssertEqual(books.count, 12)
        XCTAssertTrue(HomeShelf.coverSnapshots(for: [], downloads: local).isEmpty)
        XCTAssertTrue(HomeShelf.coverSnapshots(for: books, downloads: [:]).isEmpty)
        let first = resolve()
        XCTAssertEqual(first.count, 12)
        XCTAssertNil(first[items[12].id])
        for item in items.prefix(12) {
            XCTAssertEqual(first[item.id]?.url, item.coverFileURL)
            XCTAssertEqual(first[item.id], item.coverFile?.snapshot)
        }

        let replaced = try XCTUnwrap(items[0].coverFileURL)
        try Data(contentsOf: replaced).write(to: replaced, options: .atomic)
        local[items[1].id]?.folderName = alias.lastPathComponent
        local[items[2].id]?.coverFileName = "../" + items[1].folderName + "/1.png"
        local[items[3].id]?.coverFileName = nil
        local[items[4].id] = nil
        let linked = try XCTUnwrap(items[5].coverFileURL)
        try manager.removeItem(at: linked)
        try manager.createSymbolicLink(at: linked, withDestinationURL: replaced)
        try manager.removeItem(at: XCTUnwrap(items[6].coverFileURL))
        let second = resolve()
        XCTAssertEqual(second.count, 6)
        XCTAssertEqual(second[items[0].id]?.url, replaced)
        XCTAssertNotEqual(second[items[0].id], first[items[0].id])
        for book in books {
            XCTAssertEqual(second[book.id], local[book.id]?.coverFile?.snapshot)
            let batch = ShelfBook(gallery: book, cover: second[book.id],
                                  memoryOnly: local[book.id]?.coverFileName != nil, progress: true)
            XCTAssertEqual(batch, ShelfBook(gallery: book, local: local[book.id], progress: true))
        }
        for item in items[7..<12] { XCTAssertEqual(second[item.id], first[item.id]) }
        try manager.removeItem(at: linked)
        try manager.copyItem(at: replaced, to: linked)
        local[items[1].id] = items[1]
        let third = resolve()
        XCTAssertEqual(third.count, 8)
        XCTAssertEqual(third[items[5].id]?.url, linked)
        XCTAssertEqual(third[items[1].id], first[items[1].id])
    }

    #if targetEnvironment(simulator)
    @MainActor func testHomeShelfFitsLastTitleAndKeepsScrollExtent() async throws {
        let scene = try await performanceWindowScene()
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        let menu = GalleryContextMenuConfiguration.standard(
            user: .init(), setting: Setting(), blurRadius: 0, tagTranslator: .init()
        )
        var books = try makeBooks(12).map(\.gallery)
        for i in books.indices { books[i].title = "A" }
        books[11].title = String(repeating: "Long title ", count: 12)
        books[11].pageCount = 12_345
        func strip(in view: UIView) -> UIScrollView? {
            if let scroll = view as? UIScrollView, scroll.contentSize.width > 1_300 { return scroll }
            for child in view.subviews {
                if let scroll = strip(in: child) { return scroll }
            }
            return nil
        }
        for section in [HomeSectionType.resume, .downloads] {
            for size in [DynamicTypeSize.large, .accessibility2] {
                func height(of book: Gallery) -> CGFloat {
                    let label = ShelfBook(gallery: book, local: nil, progress: section == .resume)
                        .frame(width: 116)
                        .dynamicTypeSize(size)
                    return UIHostingController(rootView: label)
                        .sizeThatFits(in: CGSize(width: 116, height: 1_000)).height
                }
                let first = height(of: books[0]), last = height(of: books[11])
                XCTAssertGreaterThan(last, first)
                let host = UIHostingController(rootView: ScrollView {
                    LazyVStack {
                        HomeShelf(section: section, galleries: books, downloads: [:], showAll: { }, open: { _ in })
                    }
                }
                .dynamicTypeSize(size)
                .environment(\.galleryContextMenuConfiguration, menu))
                window.rootViewController = host
                window.makeKeyAndVisible()
                window.layoutIfNeeded()
                for _ in 0..<60 where strip(in: host.view) == nil {
                    try await Task.sleep(for: .milliseconds(20))
                }
                let row = try XCTUnwrap(strip(in: host.view))
                let width = row.contentSize.width
                let initial = row.bounds.height
                let start = -row.adjustedContentInset.left
                let end = width - row.bounds.width + row.adjustedContentInset.right
                XCTAssertGreaterThan(end, start)
                for target in [end, start] {
                    row.setContentOffset(CGPoint(x: target, y: 0), animated: false)
                    try await Task.sleep(for: .milliseconds(200))
                    host.view.layoutIfNeeded()
                    XCTAssertEqual(row.contentOffset.x, target, accuracy: 2)
                    XCTAssertEqual(row.contentSize.width, width, accuracy: 2)
                    XCTAssertEqual(row.bounds.height, initial, accuracy: 2)
                    XCTAssertGreaterThanOrEqual(row.bounds.height + 2, last)
                }
                print("EH_PERF ShelfExtent section=\(section) size=\(size) width=\(width) "
                    + "height=\(initial) first=\(first) last=\(last)")
                window.rootViewController = nil
            }
        }
    }

    @MainActor func testHomeReplacesRenderedCoverAtTheSameURL() async throws {
        try await verifyReplacement(showAll: false)
    }

    @MainActor func testAllDownloadsReplacesRenderedCoverAtTheSameURL() async throws {
        try await verifyReplacement(showAll: true)
    }

    @MainActor private func verifyReplacement(showAll: Bool) async throws {
        let scene = try await performanceWindowScene()
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set("downloads,-pinned,-resume,-popular,-frontpage,-toplists", forKey: "home.modules.v1")
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
            defaults.removePersistentDomain(forName: suite)
        }

        let items = try makeBooks(12)
        let file = try XCTUnwrap(items.last?.coverFileURL)
        func write(_ color: UIColor) throws {
            let png = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 120)).pngData { renderer in
                color.setFill()
                renderer.fill(CGRect(x: 0, y: 0, width: 80, height: 120))
            }
            try png.write(to: file, options: .atomic)
        }
        try write(UIColor(red: 1, green: 0, blue: 0, alpha: 1))
        var state = CacheReducer.State()
        state.items = items
        let cache = Store(initialState: state) { CacheReducer() }
        let home = Store(initialState: HomeReducer.State()) {
            Reduce<HomeReducer.State, HomeReducer.Action> { state, action in
                if case .setNavigation(let route) = action { state.route = route }
                return .none
            }
        }
        let menu = GalleryContextMenuConfiguration.standard(
            user: .init(), setting: .init(), blurRadius: 0, tagTranslator: .init()
        )
        let host = UIHostingController(rootView: HomeView(
            store: home, cache: cache, user: .init(), setting: .constant(.init()),
            blurRadius: 0, tagTranslator: .init()
        ).defaultAppStorage(defaults).environment(\.galleryContextMenuConfiguration, menu))
        window.rootViewController = host
        window.makeKeyAndVisible()
        window.layoutIfNeeded()

        func hasStrip(_ view: UIView) -> Bool {
            if let scroll = view as? UIScrollView, scroll.contentSize.width >= 12 * 116 { return true }
            return view.subviews.contains { hasStrip($0) }
        }

        // Downsample the visible window to count solid-color regions without
        // assuming a specific safe area, title height, scale or simulator size.
        func visible(red: Bool) async throws -> Bool {
            let size = 96
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let renderer = UIGraphicsImageRenderer(bounds: window.bounds, format: format)
            var rgba = [UInt8](repeating: 0, count: size * size * 4)
            for attempt in 0..<40 {
                try await Task.sleep(for: .milliseconds(50))
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
                let image = renderer.image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                let pixels = try XCTUnwrap(image.cgImage)
                try rgba.withUnsafeMutableBytes { bytes in
                    let context = try XCTUnwrap(CGContext(
                        data: bytes.baseAddress, width: size, height: size, bitsPerComponent: 8,
                        bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                    ))
                    context.draw(pixels, in: CGRect(x: 0, y: 0, width: size, height: size))
                }
                var reds = 0
                var blues = 0
                for i in stride(from: 0, to: rgba.count, by: 4) {
                    guard rgba[i + 1] < 140 else { continue }
                    if rgba[i] > 205, rgba[i + 2] < 90 { reds += 1 }
                    if rgba[i + 2] > 205, rgba[i] < 90 { blues += 1 }
                }
                if attempt == 39 { print("EH_PERF last pixels red=\(reds) blue=\(blues)") }
                if red ? reds > 60 && blues < 30 : blues > 60 && reds < 30 { return true }
            }
            return false
        }
        let red = try await visible(red: true)
        XCTAssertTrue(red)
        XCTAssertTrue(hasStrip(host.view))
        if showAll {
            home.send(.setNavigation(.section(.downloads)))
            try await Task.sleep(for: .milliseconds(900))
            XCTAssertEqual(home.route, .section(.downloads))
            XCTAssertFalse(hasStrip(host.view))
            let gridRed = try await visible(red: true)
            XCTAssertTrue(gridRed)
        }
        try write(UIColor(red: 0, green: 0, blue: 1, alpha: 1))
        cache.send(.itemsUpdated(items))
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        let blue = try await visible(red: false)
        XCTAssertTrue(blue)
        XCTAssertEqual(hasStrip(host.view), !showAll)

        // A refresh can change another download at the same time.
        try write(UIColor(red: 1, green: 0, blue: 0, alpha: 1))
        var changed = items
        changed[0].byteCount += 1
        cache.send(.itemsUpdated(changed))
        let restored = try await visible(red: true)
        XCTAssertTrue(restored)
    }

    @MainActor func testShelfSnapshotBenchmark() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        let items = try makeBooks(12)
        let books = items.map(\.gallery)
        let repeats = 24
        for count in [1, 6, 12] {
            let local = Dictionary(uniqueKeysWithValues: items.prefix(count).map { ($0.id, $0) })
            func read(batch: Bool) -> [String: GalleryCacheItem.CoverFile.Snapshot] {
                if batch { return HomeShelf.coverSnapshots(for: books, downloads: local) }
                var result = [String: GalleryCacheItem.CoverFile.Snapshot]()
                for book in books { result[book.id] = local[book.id]?.coverFile?.snapshot }
                return result
            }
            let reference = read(batch: false)
            XCTAssertEqual(reference.count, count)
            XCTAssertEqual(read(batch: true), reference)
            var all = [[Double](), [Double]()]
            for pass in 0...8 {
                for slot in pass.isMultiple(of: 2) ? [0, 1] : [1, 0] {
                    let start = CACurrentMediaTime()
                    var matched = 0
                    for _ in 0..<repeats {
                        if read(batch: slot == 1) == reference { matched += 1 }
                    }
                    let elapsed = (CACurrentMediaTime() - start) * 1000
                    XCTAssertEqual(matched, repeats)
                    if pass > 0 { all[slot].append(elapsed) }
                }
            }
            for (index, name) in ["oneByOne", "batch"].enumerated() {
                let times = all[index].sorted()
                print("EH_PERF ShelfFiles \(name) n=\(count) repeats=\(repeats) "
                      + "median_ms=\((times[3] + times[4]) / 2) samples_ms=\(all[index])")
            }
        }
    }
    #endif

    @MainActor func testShelfLabelKeepsLiveContentAndFileIdentity() throws {
        let books = try makeBooks(2)
        let item = books[0]
        let path = try XCTUnwrap(item.coverFileURL)
        let first = ShelfBook(gallery: item.gallery, local: item, progress: true)
        XCTAssertEqual(first.cover?.url, path)
        var changed = item
        changed.byteCount += 1
        changed.remoteImageURLs.removeAll()
        changed.pageFiles.removeAll()
        XCTAssertEqual(first, ShelfBook(gallery: item.gallery, local: changed, progress: true))
        XCTAssertNotEqual(first, ShelfBook(gallery: item.gallery, local: item, progress: false))
        var revised = item.gallery
        revised.title += " revised"
        XCTAssertNotEqual(first, ShelfBook(gallery: revised, local: item, progress: true))
        revised = item.gallery
        revised.pageCount += 1
        XCTAssertNotEqual(first, ShelfBook(gallery: revised, local: item, progress: true))

        try Data(contentsOf: path).write(to: path, options: .atomic)
        let replaced = ShelfBook(gallery: item.gallery, local: item, progress: true)
        XCTAssertEqual(replaced.cover?.url, path)
        XCTAssertNotEqual(first, replaced)
        let manager = FileManager.default
        let folder = path.deletingLastPathComponent()
        let alias = folder.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try manager.createSymbolicLink(at: alias, withDestinationURL: folder)
        defer { try? manager.removeItem(at: alias) }
        changed.folderName = alias.lastPathComponent
        XCTAssertNil(changed.coverFile?.snapshot)
        changed.folderName = "../Downloads/" + item.folderName
        XCTAssertNil(changed.coverFile?.snapshot)
        changed = item
        for invalid in [".", "..", "", "../" + item.folderName + "/1.png", "1.png\0x"] {
            changed.coverFileName = invalid
            XCTAssertNil(changed.coverFile?.snapshot)
        }
        changed.coverFileName = "%2F 书.png"
        let literal = try XCTUnwrap(changed.coverFileName)
        let other = folder.appendingPathComponent(literal)
        try manager.copyItem(at: path, to: other)
        XCTAssertEqual(changed.coverFile?.snapshot?.url, other)
        try manager.removeItem(at: path)
        XCTAssertNil(item.coverFile?.snapshot)
        try manager.createSymbolicLink(at: path, withDestinationURL: XCTUnwrap(books[1].coverFileURL))
        XCTAssertNil(item.coverFile?.snapshot)
        XCTAssertNotEqual(ShelfBook(gallery: item.gallery, local: item, progress: true),
                          ShelfBook(gallery: item.gallery, local: nil, progress: true))
    }

    @MainActor func testShelfLabelRespondsToTitleAndDynamicType() throws {
        let item = try makeBooks(1)[0]
        var gallery = item.gallery
        func label(_ size: DynamicTypeSize) -> some View {
            ShelfBook(gallery: gallery, local: item, progress: true)
                .equatable().frame(width: 116).dynamicTypeSize(size)
        }
        let host = UIHostingController(rootView: label(.large))
        let proposal = CGSize(width: 116, height: 800)
        let original = host.sizeThatFits(in: proposal)
        gallery.title = String(repeating: "New title ", count: 10)
        host.rootView = label(.large)
        let edited = host.sizeThatFits(in: proposal)
        XCTAssertGreaterThan(edited.height, original.height)
        host.rootView = label(.accessibility2)
        XCTAssertGreaterThan(host.sizeThatFits(in: proposal).height, edited.height)
    }

    @MainActor func testCoverRemovalAndLinkAreRevalidated() throws {
        let books = try makeBooks(2)
        let fallback = try XCTUnwrap(URL(string: "https://example.invalid/fallback"))
        let item = books[0]
        let path = try XCTUnwrap(item.coverFileURL)
        let card = GalleryListPresentation(coverURL: fallback, status: nil, localCover: item.coverFile)
        XCTAssertEqual(card.coverURL, path)
        var revised = item
        revised.updatedDate = item.updatedDate.addingTimeInterval(1)
        XCTAssertNotEqual(card, GalleryListPresentation(coverURL: fallback, status: nil, localCover: revised.coverFile))
        try FileManager.default.removeItem(at: path)
        XCTAssertEqual(card.coverURL, fallback)
        try FileManager.default.createSymbolicLink(at: path, withDestinationURL: XCTUnwrap(books[1].coverFileURL))
        XCTAssertEqual(card.coverURL, fallback)
        revised.coverFileName = "../1.png"
        XCTAssertNil(revised.coverFile?.url)
    }

    @MainActor func testPreviewDefersStoreAndReopensWithFreshContent() async throws {
        let scene = try await performanceWindowScene()
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        let configuration = GalleryContextMenuConfiguration.standard(
            user: .init(), setting: .init(), blurRadius: 0, tagTranslator: .init()
        )
        var titles = [String]()
        var opened = [UUID]()
        var closed = [UUID]()
        var gids = [String]()
        func preview(_ gid: String, _ title: String) -> some View {
            let book = Gallery(gid: gid, token: "fixture", title: title, rating: 4, tags: [],
                               category: .manga, pageCount: 1, postedDate: .distantPast, coverURL: nil, galleryURL: nil)
            return GalleryDetailContextPreview(entry: .init(gallery: book), configuration: configuration) { gallery in
                titles.append(gallery.title)
                var initial = DetailReducer.State()
                initial.gallery = gallery
                return Store(initialState: initial) {
                    Reduce<DetailReducer.State, DetailReducer.Action> { state, action in
                        switch action {
                        case .onPreviewAppear(let id):
                            opened.append(state.cancellationScope)
                            gids.append(id)
                        case .teardown:
                            closed.append(state.cancellationScope)
                        default: break
                        }
                        return .none
                    }
                }
            }
        }
        let menu = UIHostingController(rootView: Color.clear.contextMenu {
            Button("Fixture") {}
        } preview: {
            preview("1", "Unused")
        })
        window.rootViewController = menu
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        let first = preview("1", "First")
        XCTAssertTrue(titles.isEmpty)

        // Mount the preview directly without a long press or any live dependencies.
        let host = UIHostingController(rootView: first.id(0))
        window.rootViewController = host
        for _ in 0..<100 where opened.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(titles, ["First"])
        host.rootView = preview("1", "While open").id(0)
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(titles, ["First"])
        host.rootView = preview("1", "Updated").id(1)
        for _ in 0..<100 where opened.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        host.rootView = preview("2", "Other").id(2)
        for _ in 0..<100 where opened.count < 3 { try await Task.sleep(for: .milliseconds(10)) }
        window.rootViewController = nil
        for _ in 0..<100 where closed.count < 3 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(titles, ["First", "Updated", "Other"])
        XCTAssertEqual(gids, ["1", "1", "2"])
        XCTAssertEqual(Set(opened).count, 3)
        XCTAssertEqual(closed, opened)
    }

    @MainActor func testDetailRowsAreLazyAndKeepPagination() async throws {
        let scene = try await performanceWindowScene()
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        func collection(in view: UIView) -> UICollectionView? {
            if let list = view as? UICollectionView, list.bounds.height > 180 { return list }
            for child in view.subviews {
                if let list = collection(in: child) { return list }
            }
            return nil
        }
        var setting = Setting()
        setting.listDisplayMode = .detail
        let galleries = (1...500).map {
            Gallery(gid: String($0), token: "fixture", title: "Item", rating: 4, tags: [],
                    category: .manga, pageCount: 1, postedDate: .distantPast, coverURL: nil, galleryURL: nil)
        }
        let next = PageNumber(maximum: 1)
        let cases: [(Int, PageNumber?, LoadingState, Int, Int)] = [
            (500, nil, .idle, 500, 0), (1, next, .idle, 1, 1), (1, next, .loading, 2, 0),
            (1, next, .failed(.parseFailed), 2, 0), (1, PageNumber(), .loading, 1, 0)
        ]
        for (count, page, footer, expected, calls) in cases {
            var requested = Set<String>()
            var fetches = 0
            let host = UIHostingController(rootView: GenericList(
                galleries: Array(galleries.prefix(count)), setting: setting,
                actionsProvider: { requested.insert($0); return [] },
                pageNumber: page, loadingState: .idle, footerLoadingState: footer,
                fetchMoreAction: { fetches += 1 }
            ))
            window.rootViewController = host
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            for _ in 0..<100 where requested.isEmpty || fetches < calls {
                try await Task.sleep(for: .milliseconds(10))
            }
            let list = try XCTUnwrap(collection(in: host.view))
            XCTAssertEqual((0..<list.numberOfSections).reduce(0) { $0 + list.numberOfItems(inSection: $1) }, expected)
            XCTAssertEqual(fetches, calls)
            XCTAssertTrue(requested.contains("1"))
            if count == 500 { XCTAssertLessThan(requested.count, 100) }
            window.rootViewController = nil
        }
    }
    #endif

    @MainActor func testBenchmark() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        let books = try makeBooks(500)
        let scene = try await performanceWindowScene()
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
        func grid(in view: UIView) -> UICollectionView? {
            if let list = view as? UICollectionView, list.bounds.height > 180, !list.visibleCells.isEmpty {
                return list
            }
            for child in view.subviews {
                if let list = grid(in: child) { return list }
            }
            return nil
        }
        for mode in [ListDisplayMode.covers, .waterfall, .detail] {
            var setting = Setting()
            setting.listDisplayMode = mode
            var samples = [Double]()
            for pass in 0...5 {
                var state = CacheReducer.State()
                state.items = books
                let store = Store(initialState: state) {
                    Reduce<CacheReducer.State, CacheReducer.Action> { _, _ in .none }
                }
                let started = CACurrentMediaTime()
                let host = UIHostingController(rootView: CacheView(
                    store: store, user: .init(), setting: .constant(setting),
                    blurRadius: 0, tagTranslator: .init()
                ).defaultAppStorage(defaults))
                window.rootViewController = host
                window.makeKeyAndVisible()
                window.layoutIfNeeded()
                while grid(in: host.view) == nil && CACurrentMediaTime() - started < 8 {
                    try await Task.sleep(for: .milliseconds(2))
                }
                let elapsed = (CACurrentMediaTime() - started) * 1_000
                let list = try XCTUnwrap(grid(in: host.view))
                let count = (0..<list.numberOfSections).reduce(0) { $0 + list.numberOfItems(inSection: $1) }
                XCTAssertEqual(count, books.count)
                XCTAssertTrue(list.indexPathsForVisibleItems.contains { $0.item == 0 })
                if pass > 0 { samples.append(elapsed) }
                window.rootViewController = nil
                try await Task.sleep(for: .milliseconds(100))
            }
            print("EH_PERF Shelf mode=\(mode) n=\(books.count) median_ms=\(samples.sorted()[2]) samples_ms=\(samples)")
        }
    }
}
