import CoreFoundation
import XCTest
@testable import EhPanda

final class PerfLibraryTests: XCTestCase {
    private func date(_ seconds: Int) -> Date {
        Date(timeIntervalSinceReferenceDate: TimeInterval(seconds))
    }

    private func book(
        _ id: String, added: Int, title: String = "Volume 2", japanese: String? = nil,
        pages: Int = 4, bytes: Int64 = 400
    ) -> GalleryCacheItem {
        let gallery = Gallery(
            gid: id, token: "test", title: title, rating: 0, tags: [], category: .manga, uploader: nil,
            pageCount: pages, postedDate: .distantPast, coverURL: nil, galleryURL: nil
        )
        let detail = GalleryDetail(
            gid: id, title: title, jpnTitle: japanese, isFavorited: false, visibility: .yes,
            rating: 0, userRating: 0, ratingCount: 0, category: .manga, language: .japanese,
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
