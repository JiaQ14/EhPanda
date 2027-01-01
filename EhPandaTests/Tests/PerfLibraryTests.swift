import CoreFoundation
import ComposableArchitecture
import SwiftUI
import XCTest
@testable import EhPanda

final class PerfLibraryTests: XCTestCase {
    private func date(_ seconds: Int) -> Date {
        Date(timeIntervalSinceReferenceDate: TimeInterval(seconds))
    }

    private func book(
        _ id: String, added: Int, title: String = "Volume 2", japanese: String? = nil,
        pages: Int = 4, bytes: Int64 = 400, galleryTitle: String? = nil,
        tags: [GalleryTag] = [], language: Language = .japanese
    ) -> GalleryCacheItem {
        let gallery = Gallery(
            gid: id, token: "test", title: galleryTitle ?? title, rating: 0, tags: tags, category: .manga, uploader: nil,
            pageCount: pages, postedDate: .distantPast, coverURL: nil, galleryURL: nil
        )
        let detail = GalleryDetail(
            gid: id, title: title, jpnTitle: japanese, isFavorited: false, visibility: .yes,
            rating: 0, userRating: 0, ratingCount: 0, category: .manga, language: language,
            uploader: "", postedDate: .distantPast, coverURL: nil, favoritedCount: 0,
            pageCount: pages, sizeCount: 1, sizeType: "MB", torrentCount: 0
        )
        return GalleryCacheItem(
            gallery: gallery, detail: detail, folderName: id, pageCount: pages,
            createdDate: date(added), status: .completed, imageQuality: .standard,
            updatedDate: date(added), byteCount: bytes,
            pageFiles: Dictionary(uniqueKeysWithValues: (1...pages).map { ($0, "\($0).jpg") }),
            remoteImageURLs: [:], originalImageURLs: [:]
        )
    }

    func testOrderingUsesNaturalTitlesThenCreationDateAndLexicalID() {
        var missing = book("6", added: 50)
        missing.pageFiles[1] = nil
        let items = [
            book("2", added: 20, japanese: "Volume 10"), missing,
            book("4", added: 10, title: "Volume 10", japanese: "Volume 1", pages: 2, bytes: .max),
            book("3", added: 30, pages: 2, bytes: 100),
            book("10", added: 20, japanese: "Volume 10"),
            book("5", added: 10, title: "Volume 1", japanese: "Volume 2", pages: 6)
        ]
        let records: [String: ReadingRecord] = [
            "2": .init(metadata: .init(lastRead: date(1))),
            "10": .init(metadata: .init(lastRead: date(1))),
            "4": .init(metadata: .init(lastRead: date(80))),
            "3": .init(page: 1)
        ]
        func ids(_ sort: LibrarySort, japanese: Bool = false) -> [String] {
            LibraryFilter().select(items, sortedBy: sort, records: records, displaysJapaneseTitle: japanese).map(\.id)
        }
        XCTAssertEqual(ids(.added), ["3", "10", "2", "4", "5"])
        XCTAssertEqual(ids(.lastRead), ["4", "10", "2", "3", "5"])
        XCTAssertEqual(ids(.size), ["4", "10", "2", "5", "3"])
        XCTAssertEqual(ids(.pages), ["5", "10", "2", "3", "4"])
        XCTAssertEqual(ids(.title), ["5", "3", "10", "2", "4"])
        XCTAssertEqual(ids(.title, japanese: true), ["4", "3", "5", "10", "2"])
    }

    func testLibraryTitleFallbackKeepsSortAndReaderQueueAligned() {
        let emptyJapanese = book("1", added: 2, title: "Volume 9", japanese: "")
        let emptyDetail = book("2", added: 3, title: "", galleryTitle: "Volume 3")
        let ordinary = book("3", added: 4, title: "Volume 2", japanese: "Volume 4")
        let books = [emptyJapanese, emptyDetail, ordinary]
        XCTAssertEqual(emptyJapanese.displayTitle, "Volume 9")
        XCTAssertEqual(emptyDetail.displayTitle, "Volume 3")
        for japanese in [false, true] {
            let expected = japanese ? ["2", "3", "1"] : ["3", "2", "1"]
            let sorted = LibraryFilter().select(books, sortedBy: .title, records: [:], displaysJapaneseTitle: japanese)
            XCTAssertEqual(sorted.map(\.id), expected)
            let queue = ReaderNeighbors.groupQueue("1", books: books, groups: .init(), sort: .title,
                                                   records: [:], japanese: japanese)
            XCTAssertEqual(queue.map(\.id), expected)
        }
    }

    private func tags(_ namespace: String, _ names: [String]) -> GalleryTag {
        .init(rawNamespace: namespace, contents: names.map {
            .init(rawNamespace: namespace, text: $0, isVotedUp: false, isVotedDown: false,
                  textColor: nil, backgroundColor: nil)
        })
    }

    func testLibraryGroupMembershipAgreesWithBucketsForSparseAndDuplicateTags() {
        let books = (1...6).map { book(String($0), added: $0) }
        let details = [
            "1": [tags("artist", ["Studio", "", "Studio"]), tags("language", ["english"])],
            "2": [tags("artist", ["", ""])],
            "3": [tags("other", ["A:B", "Studio"]), tags("artist", ["studio"])],
            "4": [tags("artist", []), tags("artist", ["Studio"])],
            "5": [tags("other", [""])],
        ]
        for kind in LibraryGrouping.allCases {
            let buckets = kind.buckets(books, tags: details)
            for name in Array(buckets.keys) + ["missing"] {
                let filter = LibraryFilter(facet: .init(kind: kind, value: name))
                let actual = filter.select(books, sortedBy: .added, records: [:], displaysJapaneseTitle: false,
                                           tags: details)
                XCTAssertEqual(Set(actual.map(\.id)), Set((buckets[name] ?? []).map(\.id)))
                if kind == .artist {
                    XCTAssertEqual(LocalShelf.artist(name).books(in: books, assignments: [:], tags: details).map(\.id),
                                   (buckets[name] ?? []).map(\.id))
                }
            }
            guard kind == .tag || kind == .artist else { continue }
            for query in ["StuD", "A:B", L10n.Localizable.Beta.unknown, "missing"] {
                let rule = SmartGroup.Rule(field: kind == .tag ? .tag : .artist, value: query)
                for item in books {
                    let expected = kind.values(of: item, tags: details[item.id]).contains {
                        $0.localizedCaseInsensitiveContains(query)
                    }
                    XCTAssertEqual(rule.matches(item, record: .init(), tags: details[item.id], group: nil), expected)
                }
            }
        }
    }

    func testLibraryIndexRebuildsReplacedBooksWithUnchangedDates() {
        let old = book("1", added: 10, tags: [tags("artist", ["First"])])
        let new = book("1", added: 10, tags: [tags("artist", ["Second"])])
        let translated = book("1", added: 10, tags: [tags("artist", ["Second"])], language: .english)
        var moved = translated
        moved.directoryIdentifier = UUID()
        let unchanged = book("2", added: 11)
        var task = book("3", added: 12)
        task.status = .downloading
        var index = LibraryIndex()
        var indexed = LibraryIndex.versions(for: [old, unchanged])
        index.update([old, unchanged], changed: ["1", "2"], fetched: [:])
        for replacement in [new, translated, moved] {
            let books = [replacement, unchanged, task]
            let versions = LibraryIndex.versions(for: books)
            let changed = Set(versions.keys.filter { indexed[$0] != versions[$0] })
            XCTAssertEqual(changed, ["1"])
            index.update(books, changed: changed, fetched: [:])
            for kind in [LibraryGrouping.artist, .language, .tag] {
                XCTAssertEqual(index.members(kind), kind.buckets(books).mapValues { Set($0.map(\.id)) })
            }
            indexed = versions
        }
        task.updatedDate = date(13)
        XCTAssertEqual(indexed, LibraryIndex.versions(for: [task, unchanged, moved]))
        var missing = moved
        missing.pageFiles[1] = nil
        index.update([missing, unchanged, task], changed: [], fetched: [:])
        XCTAssertNil(index.members(.artist)["Second"])
        XCTAssertNil(index.members(.language)[Language.english.value])
    }

    func testLibraryLoadsDetailTagsOnlyWhenFilteringNeedsThem() {
        XCTAssertFalse(LibraryFilter().needsTagIndex(searchText: "Volume 12"))
        XCTAssertTrue(LibraryFilter().needsTagIndex(searchText: "Volume -a:artist$"))
        XCTAssertTrue(LibraryFilter().needsTagIndex(searchText: "exact$"))
        for kind in LibraryGrouping.allCases {
            let filter = LibraryFilter(facet: .init(kind: kind, value: "Sample"))
            XCTAssertEqual(filter.needsTagIndex(searchText: ""), kind == .artist || kind == .tag)
            XCTAssertTrue(filter.needsTagIndex(searchText: "l:chinese$"))
        }
        for field in SmartGroup.Field.allCases {
            let smart = SmartGroup(rules: [.init(field: .status), .init(field: field)])
            let filter = LibraryFilter(smart: smart)
            XCTAssertEqual(filter.needsTagIndex(searchText: ""), field == .artist || field == .tag)
            XCTAssertTrue(filter.needsTagIndex(searchText: "-l:english$"))
        }
    }

    func testLibraryVersionProjectionCost() {
        let metadata = tags("artist", ["First", "Second"])
        var books = (1...2048).map { book(String($0), added: $0, tags: [metadata]) }
        books[0].status = .downloading
        let reference = LibraryIndex.versions(for: books)
        XCTAssertEqual(reference.count, 2047)
        var samples = [Double]()
        for pass in 0..<6 {
            let start = CACurrentMediaTime()
            let same = LibraryIndex.versions(for: books) == reference
            let duration = (CACurrentMediaTime() - start) * 1_000
            if pass > 0 { samples.append(duration) }
            XCTAssertTrue(same)
        }
        print("LibraryVersions medianMS=\(samples.sorted()[2]) samples=\(samples)")
    }

    func testLibraryFacetSelectionCost() {
        let books = (1...1024).map { book(String($0), added: $0) }
        let common = tags("other", (0..<32).map { "tag-\($0)" })
        let target = tags("artist", ["Series"])
        let details = Dictionary(uniqueKeysWithValues: books.enumerated().map { number, book in
            (book.id, number.isMultiple(of: 4) ? [target, common] : [common])
        })
        for kind in [LibraryGrouping.tag, .artist] {
            let name = kind == .tag ? "artist:Series" : "Series"
            let filter = LibraryFilter(facet: .init(kind: kind, value: name))
            var samples = [Double]()
            for pass in 0..<6 {
                let start = CACurrentMediaTime()
                let matches = filter.select(books, sortedBy: .added, records: [:],
                                            displaysJapaneseTitle: false, tags: details)
                let duration = (CACurrentMediaTime() - start) * 1_000
                if pass > 0 { samples.append(duration) }
                XCTAssertEqual(matches.count, 256)
                XCTAssertEqual(matches.first?.id, "1021")
                XCTAssertEqual(matches.last?.id, "1")
            }
            print("LibraryFacet \(kind.rawValue) medianMS=\(samples.sorted()[2]) samples=\(samples)")
        }
    }

    func testGroupSelectionAndCombinedFilters() {
        let group = UUID()
        var task = book("6", added: 7)
        task.status = .paused
        var state = CacheReducer.State()
        state.items = (1...5).map { book(String($0), added: $0) } + [task]
        state.groups.assignments = ["1": group, "2": group, "3": group, "4": group, "6": group]
        let all = state.groupItems
        XCTAssertEqual(all.map(\.id), ["1", "2", "3", "4", "5", "6"])
        state.groupFilter = .group(group)
        XCTAssertEqual(state.groupItems.map(\.id), ["1", "2", "3", "4", "6"])
        state.groupFilter = .ungrouped
        XCTAssertEqual(state.groupItems.map(\.id), ["5"])

        let artist = GalleryTag(rawNamespace: "artist", contents: [
            .init(rawNamespace: "artist", text: "Studio", isVotedUp: false, isVotedDown: false,
                  textColor: nil, backgroundColor: nil)
        ])
        let tags = Dictionary(uniqueKeysWithValues: ["1", "2", "3", "5", "6"].map { ($0, [artist]) })
        let filter = LibraryFilter(
            facet: .init(kind: .artist, value: "Studio"),
            smart: SmartGroup(rules: [.init(field: .group, value: group.uuidString)]),
            addedSince: date(2), status: .unread
        )
        let selected = filter.select(
            all, sortedBy: .lastRead, records: ["3": .init(page: 1)], displaysJapaneseTitle: false,
            tags: tags, assignments: state.groups.assignments, searchText: "volume artist:Studio$"
        )
        XCTAssertEqual(selected.map(\.id), ["2"])
        XCTAssertEqual(state.groups.assignments["3"], group)
    }

    // Reference projections from HomeView at 6bd2285d. Keep the two dictionary
    // builds separate: recentDownloads and HomeShelf both requested downloads.
    private func originals(_ items: [GalleryCacheItem]) -> [String: GalleryCacheItem] {
        Dictionary(items.filter(\.isLibraryBook).map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
    }

    private func originalGalleries(_ items: [GalleryCacheItem], japanese: Bool) -> [Gallery] {
        originals(items).values.sorted {
            $0.createdDate == $1.createdDate ? $0.id < $1.id : $0.createdDate > $1.createdDate
        }.map { item in
            var gallery = item.gallery
            gallery.pageCount = item.pageCount
            if japanese, let title = item.detail.jpnTitle, !title.isEmpty { gallery.title = title }
            return gallery
        }
    }

    private func homeItems(_ count: Int) -> [GalleryCacheItem] {
        (1...count).map { index in
            var item = book(String(index), added: (index * 149) % 1031, title: "Volume \(index)",
                            japanese: index.isMultiple(of: 3) ? "Japanese \(index)" : nil)
            if index.isMultiple(of: 7) { item.status = .paused }
            return item
        }
    }

    #if !PERF_BASELINE
    func testHomeDownloadsRespectDuplicateOrderMetadataAndLimits() throws {
        var items = homeItems(180)
        items.insert(book("1", added: 90_000, title: "Discarded"), at: 0)
        items.append(book("2", added: 60_000, title: "Fallback", japanese: ""))
        items.append(book("10", added: 60_000, title: "Normal", japanese: "Alternative", pages: 9))
        var missing = book("10", added: 80_000)
        missing.pageFiles[1] = nil
        items.append(missing)
        for input in [items, Array(items.reversed()), [], [missing], Array(items.prefix(9))] {
            for japanese in [false, true] {
                let expected = originalGalleries(input, japanese: japanese)
                let local = originals(input)
                XCTAssertEqual(HomeDownloads.localBooks(in: input), local)
                for preview in [true, false] {
                    let result = HomeDownloads(input, japanese: japanese, preview: preview)
                    let target = Array(expected.prefix(preview ? 12 : expected.count))
                    XCTAssertEqual(result.galleries.map(\.id), target.map(\.id))
                    XCTAssertEqual(result.galleries.map(\.title), target.map(\.title))
                    XCTAssertEqual(result.galleries.map(\.pageCount), target.map(\.pageCount))
                    XCTAssertEqual(result.byID.count, target.count)
                    for gallery in target {
                        XCTAssertEqual(result.byID[gallery.id]?.gallery.title, local[gallery.id]?.gallery.title)
                    }
                }
            }
        }
        let recent = HomeDownloads(items, japanese: true, preview: true)
        XCTAssertEqual(recent.galleries.prefix(2).map(\.id), ["10", "2"])
        XCTAssertEqual(recent.galleries.prefix(2).map(\.title), ["Alternative", "Fallback"])
        XCTAssertEqual(recent.galleries.first?.pageCount, 9)
        let requested = [items[0].gallery, items[0].gallery, missing.gallery, book("5000", added: 42).gallery]
        let local = HomeDownloads.localBooks(in: items, matching: requested)
        XCTAssertEqual(Set(local.keys), ["1", "10"])
        XCTAssertEqual(local["1"]?.gallery.title, "Volume 1")
        XCTAssertEqual(local["10"]?.gallery.title, "Normal")
        XCTAssertTrue(HomeDownloads.localBooks(in: items, matching: []).isEmpty)
        let replacement = book("10", added: 60_000, title: "New", pages: 3)
        let updated = HomeDownloads(items + [replacement], japanese: true, preview: true)
        XCTAssertEqual(updated.galleries.first?.title, "New")
        XCTAssertEqual(updated.galleries.first?.pageCount, 3)
    }

    func testLibraryGroupStripPreservesMembershipOrderAndCoverFallbacks() {
        let first = UUID(), second = UUID(), empty = UUID()
        var items = homeItems(14)
        items[2].pageFiles[1] = nil
        var groups = DownloadGroupLibrary(groups: [
            .init(id: first, name: "First"), .init(id: second, name: "Second"), .init(id: empty, name: "Empty")
        ])
        for id in 1...11 { groups.assignments[String(id)] = id < 9 ? first : second }
        for cover: String? in [nil, "1", "8", "7", "3", "9", "missing"] {
            groups.groups[0].coverID = cover
            let strip = LibraryGroupStrip(items: items, library: groups)
            let books = items.filter(\.isLibraryBook)
            let buckets = Dictionary(grouping: books) { groups.assignments[$0.id] }
            func compare(_ preview: DownloadGroupPreview, _ members: [GalleryCacheItem], _ chosen: String? = nil) {
                let custom = members.first { $0.id == chosen }
                XCTAssertEqual(preview.count, members.count)
                XCTAssertEqual(preview.covers, custom.map { [$0] } ?? Array(members.prefix(2)))
            }
            compare(strip.all, books)
            compare(strip.ungrouped, buckets[nil] ?? [])
            for group in groups.groups {
                compare(strip.groups[group.id] ?? .init(), buckets[group.id] ?? [], group.coverID)
            }
        }
        XCTAssertEqual(LibraryGroupStrip(items: [], library: groups).all.count, 0)
    }

    func testGroupStripBenchmark() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        for count in [256, 4_096] {
            let items = homeItems(count)
            var library = DownloadGroupLibrary(groups: (0..<12).map { .init(id: UUID(), name: "Group \($0)") })
            for (i, item) in items.enumerated() where i % 13 < 12 {
                library.assignments[item.id] = library.groups[i % 13].id
                if i % 2 == 0, item.isLibraryBook { library.groups[i % 13].coverID = item.id }
            }
            func digest(_ count: Int, _ covers: [GalleryCacheItem]) -> Int {
                covers.reduce(count) { $0 &* 31 &+ (Int($1.id) ?? 0) }
            }
            func project(_ optimized: Bool) -> Int {
                if optimized {
                    let strip = LibraryGroupStrip(items: items, library: library)
                    var result = digest(strip.all.count, strip.all.covers)
                    for group in library.groups {
                        let preview = strip.groups[group.id] ?? .init()
                        result &+= digest(preview.count, preview.covers)
                    }
                    return result &+ digest(strip.ungrouped.count, strip.ungrouped.covers)
                }
                let books = items.filter(\.isLibraryBook)
                let groups = Dictionary(grouping: books) { library.assignments[$0.id] }
                var result = digest(books.count, Array(books.prefix(2)))
                for group in library.groups {
                    let members = groups[group.id] ?? []
                    let custom = group.coverID.flatMap { id in members.first { $0.id == id } }
                    result &+= digest(members.count, custom.map { [$0] } ?? Array(members.prefix(2)))
                }
                let others = groups[nil] ?? []
                return result &+ digest(others.count, Array(others.prefix(2)))
            }
            let expected = project(false)
            XCTAssertEqual(project(true), expected)
            let repeats = count == 256 ? 24 : 6
            for pass in 0..<8 {
                for fast in [pass.isMultiple(of: 2), !pass.isMultiple(of: 2)] {
                    var value = 0
                    let start = CACurrentMediaTime()
                    for _ in 0..<repeats { value &+= project(fast) }
                    let elapsed = CACurrentMediaTime() - start
                    XCTAssertEqual(value, repeats &* expected)
                    print("EH_GROUP \(count) \(pass) \(fast) \(elapsed * 1000 / Double(repeats)) \(value)")
                }
            }
        }
    }

    func testPinnedPreviewCountsAllAndFindsChosenCoverOutsidePrefix() {
        let items = homeItems(50)
        var pinned = DownloadGroup(id: UUID(), name: "Series", pinned: true)
        let other = UUID()
        let assignments = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.id == "1" ? other : pinned.id) })
        let eligible = items.filter { $0.isLibraryBook && $0.id != "1" }
        for id: String? in [nil, "1", "2", "7", "50", "600"] {
            pinned.coverID = id
            let previews = DownloadGroupPreview.collect(from: items, pinned: [pinned], assignments: assignments)
            XCTAssertNil(previews[other])
            XCTAssertEqual(previews[pinned.id]?.count, eligible.count)
            let expected = eligible.first { $0.id == id }.map { [$0] } ?? Array(eligible.prefix(4))
            XCTAssertEqual(previews[pinned.id]?.covers.map(\.id), expected.map(\.id))
        }
    }
    #endif

    @MainActor func testHomeProjectionBenchmark() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        for count in [256, 4_096] {
            let items = homeItems(count)
            let original = originalGalleries(items, japanese: true)
            let ids = original.map(\.id)
            let resume = Array(original.suffix(11)) + [book("5000", added: 42).gallery]
            let pinned = DownloadGroup(id: UUID(), name: "Series", coverID: String(count), pinned: true)
            let assignments = Dictionary(uniqueKeysWithValues: items.map { ($0.id, pinned.id) })
            for name in ["preview", "all", "resume", "pinned"] {
                var samples = [Double]()
                var checksum = 0
                let repeats = count == 256 ? 24 : 6
                for pass in 0...5 {
                    var value = 0
                    let start = CACurrentMediaTime()
                    for _ in 0..<repeats {
                        switch name {
                        case "preview", "all":
                            let preview = name == "preview"
                            #if PERF_BASELINE
                            let all = originalGalleries(items, japanese: true)
                            let local = originals(items)
                            let galleries = preview ? HomeShelf.visibleBooks(all) : all
                            #else
                            let result = HomeDownloads(items, japanese: true, preview: preview)
                            let local = result.byID
                            let galleries = preview ? HomeShelf.visibleBooks(result.galleries) : result.galleries
                            #endif
                            value += galleries.count
                            for gallery in galleries.prefix(12) {
                                value += gallery.title.utf8.count + (local[gallery.id]?.pageCount ?? 0)
                            }
                        case "resume":
                            #if PERF_BASELINE
                            let local = originals(items)
                            #else
                            let local = HomeDownloads.localBooks(in: items, matching: resume)
                            #endif
                            for gallery in resume { value += local[gallery.id]?.pageCount ?? 0 }
                        default:
                            #if PERF_BASELINE
                            let groupIDs: Set<UUID> = [pinned.id]
                            var grouped = [UUID: [GalleryCacheItem]]()
                            for item in items where item.isLibraryBook {
                                if let id = assignments[item.id], groupIDs.contains(id) {
                                    grouped[id, default: []].append(item)
                                }
                            }
                            let books = grouped[pinned.id] ?? []
                            value += books.count + (books.first { $0.id == pinned.coverID }?.pageCount ?? 0)
                            #else
                            let previews = DownloadGroupPreview.collect(from: items, pinned: [pinned], assignments: assignments)
                            let group = previews[pinned.id]
                            value += (group?.count ?? 0) + (group?.covers.first { $0.id == pinned.coverID }?.pageCount ?? 0)
                            #endif
                        }
                    }
                    let end = CACurrentMediaTime()
                    let expected: Int
                    switch name {
                    case "preview", "all":
                        expected = (name == "preview" ? 12 : ids.count)
                            + original.prefix(12).reduce(0) { $0 + $1.title.utf8.count + $1.pageCount }
                    case "resume": expected = 11 * 4
                    default: expected = ids.count + 4
                    }
                    XCTAssertEqual(value, repeats * expected)
                    if pass > 0 {
                        samples.append((end - start) * 1_000)
                        checksum += value
                    }
                }
                print("EH_PERF Home \(name) n=\(count) repeats=\(repeats) median_ms=\(samples.sorted()[2]) "
                      + "samples_ms=\(samples) checksum=\(checksum)")
            }
        }
    }

    @MainActor func testHomeMountBenchmark() async throws {
        try await measureHome(withLocalCovers: false)
    }

    #if targetEnvironment(simulator)
    @MainActor func testHomeLocalCoverBenchmark() async throws {
        try await measureHome(withLocalCovers: true)
    }
    #endif

    @MainActor private func measureHome(withLocalCovers: Bool) async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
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
        func strip(_ view: UIView) -> UIScrollView? {
            if let scroll = view as? UIScrollView, scroll.bounds.height > 100,
               scroll.contentSize.width >= 12 * 116 { return scroll }
            for child in view.subviews {
                if let shelf = strip(child) { return shelf }
            }
            return nil
        }
        let setting = Setting()
        let menu = GalleryContextMenuConfiguration.standard(
            user: .init(), setting: setting, blurRadius: 0, tagTranslator: .init()
        )
        for count in [256, 4_096] {
            var items = homeItems(count)
            var folders = [URL]()
            defer { for url in folders { try? FileManager.default.removeItem(at: url) } }
            if withLocalCovers {
                let root = try XCTUnwrap(FileUtil.prepareGalleryCachesDirectoryURL())
                let visible = Set(originalGalleries(items, japanese: false).prefix(12).map(\.id))
                let renderer = UIGraphicsImageRenderer(size: CGSize(width: 180, height: 254))
                for index in items.indices where visible.contains(items[index].id) {
                    let name = "PerfHome-" + UUID().uuidString
                    let directory = root.appendingPathComponent(name, isDirectory: true)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                    folders.append(directory)
                    let png = renderer.pngData { context in
                        UIColor(hue: CGFloat(index % 41) / 41, saturation: 0.5, brightness: 0.65, alpha: 1).setFill()
                        context.fill(CGRect(x: 0, y: 0, width: 180, height: 254))
                    }
                    try png.write(to: directory.appendingPathComponent("cover.png"))
                    items[index].folderName = name
                    items[index].coverFileName = "cover.png"
                    XCTAssertNotNil(items[index].coverFileURL)
                }
                XCTAssertEqual(folders.count, 12)
            }
            var changed = items
            changed[6].status = .downloading
            changed[6].pageFiles[1] = nil
            let single = [items[0]]
            let completed = items.filter(\.isLibraryBook).count
            var mount = [Double]()
            var progress = [Double]()
            let repeats = 6
            var checksum = 0
            for pass in 0...5 {
                var state = CacheReducer.State()
                state.items = items
                let cache = Store(initialState: state) { CacheReducer() }
                let home = Store(initialState: HomeReducer.State()) {
                    Reduce<HomeReducer.State, HomeReducer.Action> { _, _ in .none }
                }
                let start = CACurrentMediaTime()
                let host = UIHostingController(rootView: HomeView(
                    store: home, cache: cache, user: .init(), setting: .constant(setting),
                    blurRadius: 0, tagTranslator: .init()
                ).defaultAppStorage(defaults).environment(\.galleryContextMenuConfiguration, menu))
                window.rootViewController = host
                window.makeKeyAndVisible()
                window.layoutIfNeeded()
                while strip(host.view) == nil && CACurrentMediaTime() - start < 5 {
                    try await Task.sleep(for: .milliseconds(2))
                }
                let shown = CACurrentMediaTime()
                let shelf = try XCTUnwrap(strip(host.view))
                let width = shelf.contentSize.width
                XCTAssertLessThan(width, 12 * 160)
                try await Task.sleep(for: .milliseconds(80))
                func update(_ next: [GalleryCacheItem]) {
                    cache.send(.itemsUpdated(next))
                    host.view.setNeedsLayout()
                    host.view.layoutIfNeeded()
                }
                // Control: verify that this exact update path synchronously
                // changes the row geometry, not just the observable state.
                update(single)
                XCTAssertNil(strip(host.view))
                update(items)
                XCTAssertEqual(strip(host.view)?.contentSize.width, width)
                if withLocalCovers { try await Task.sleep(for: .milliseconds(120)) }
                let begin = CACurrentMediaTime()
                for step in 0..<repeats {
                    update(step.isMultiple(of: 2) ? changed : items)
                }
                let end = CACurrentMediaTime()
                XCTAssertEqual(cache.completedIDs.count, completed)
                XCTAssertEqual(cache.items[6].status, .paused)
                XCTAssertEqual(strip(host.view)?.contentSize.width, width)
                if pass > 0 {
                    mount.append((shown - start) * 1000)
                    progress.append((end - begin) * 1000)
                    checksum += cache.completedIDs.count
                }
                window.rootViewController = nil
                try await Task.sleep(for: .milliseconds(80))
            }
            let name = withLocalCovers ? "HomePNG" : "HomeUI"
            for (key, samples) in [("mount", mount), ("progress", progress)] {
                print("EH_PERF \(name) \(key) n=\(count) median_ms=\(samples.sorted()[2]) "
                      + "samples_ms=\(samples) checksum=\(checksum)")
            }
        }
    }

    func testBenchmark() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1", "Set EH_PERF=1")
        let count = 8_192
        var state = CacheReducer.State()
        var records = [String: ReadingRecord]()
        state.items = (1...count).map { number in
            let id = String(number)
            if !number.isMultiple(of: 5) {
                records[id] = .init(page: 1, metadata: .init(lastRead: date(number * 331 % 701)))
            }
            return book(id, added: number * 419 % 997, title: "Observatory volume \(id)")
        }

        let scenarios: [(LibrarySort, Int)] = [(.added, 137_509_523_827), (.lastRead, 137_485_915_283)]
        for (sort, expectedChecksum) in scenarios {
            let inputRecords = sort == .lastRead ? records : [:]
            func run() -> [GalleryCacheItem] {
                LibraryFilter().select(state.groupItems, sortedBy: sort, records: inputRecords,
                                       displaysJapaneseTitle: false)
            }

            let expected = run().map(\.id)
            XCTAssertEqual(expected.count, count)
            let checksum = expected.enumerated().reduce(0) { sum, pair in
                sum + (pair.offset + 1) * Int(pair.element)!
            }
            XCTAssertEqual(checksum, expectedChecksum)
            var samples = [Double]()
            for _ in 0..<7 {
                let start = CFAbsoluteTimeGetCurrent()
                let result = run()
                samples.append((CFAbsoluteTimeGetCurrent() - start) * 1_000)
                XCTAssertEqual(result.map(\.id), expected)
            }
            let median = samples.sorted()[samples.count / 2]
            print("EH_PERF Library sort=\(sort.rawValue) n=\(count) samples=\(samples.count) "
                  + "median_ms=\(median) checksum=\(checksum)")
        }
    }
}
