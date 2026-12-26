//
//  PerfDownloadsTests.swift
//  EhPandaTests
//

import CoreFoundation
import Foundation
import XCTest
@testable import EhPanda

final class PerfDownloadsTests: XCTestCase {
    func testCompleteManifestStillDetectsDeletionReplacementAndNewPages() throws {
        let folder = try makeFolder()
        try writeFiles(["custom.jpg", "1.png", "2.jpg", "3.gif"], in: folder)
        var item = makeItem(pageCount: 3, files: [1: "custom.jpg", 2: "2.jpg", 3: "3.gif"])
        let manager = GalleryCacheManager.shared
        XCTAssertEqual(manager.reconciledPageFiles(item, in: folder), item.pageFiles)

        try FileManager.default.removeItem(at: folder.appendingPathComponent("2.jpg"))
        let third = folder.appendingPathComponent("3.gif")
        try FileManager.default.removeItem(at: third)
        try FileManager.default.createSymbolicLink(
            at: third, withDestinationURL: folder.appendingPathComponent("custom.jpg")
        )
        item.pageFiles = manager.reconciledPageFiles(item, in: folder)
        XCTAssertEqual(item.pageFiles, [1: "custom.jpg"])
        XCTAssertEqual(item.missingPages(), [2, 3])
        XCTAssertEqual(item.missingPages(only: 3), [3])

        try writeFiles(["002.PNG", "3.webp"], in: folder)
        item.pageFiles = manager.reconciledPageFiles(item, in: folder)
        XCTAssertEqual(item.pageFiles, [1: "custom.jpg", 2: "002.PNG", 3: "3.webp"])
        XCTAssertTrue(item.hasAllPages)
        XCTAssertEqual(item.missingPages(only: 3), [])
    }

    func testNativeDiscoveryReservesManifestNamesBeforeChoosingCandidates() throws {
        let folder = try makeFolder()
        let ranked = ["2.jpg", "02.png", "002.webp"].sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
        try writeFiles(ranked.reversed() + ["0.jpg", "1.jpg", "3.txt", "4.jpg", "\(Int.max).jpg"], in: folder)
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("3.jpg"), withIntermediateDirectories: false
        )
        let item = makeItem(pageCount: 3, files: [3: ranked[0], 1: ranked[0], 2: "../2.jpg"])
        let files = GalleryCacheManager.shared.reconciledPageFiles(item, in: folder)
        XCTAssertEqual(files, [1: ranked[0], 2: ranked[1]])
    }

    func testZeroBasedImportChoosesCandidatesBeforeReservingManifestNames() throws {
        let folder = try makeFolder()
        let metadata = #"{"gallery":{"gid":123456,"token":"test","title":"Local","category":"Manga","pageCount":3}}"#
        try Data(metadata.utf8).write(to: folder.appendingPathComponent("metadata"))
        let ranked = ["1.jpg", "01.png", "001.webp"].sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
        try writeFiles(ranked.reversed() + ["2.AVIF", "3.jpg", "\(Int.max).jpg"], in: folder)
        var item = try XCTUnwrap(JHenTaiCacheImporter.importItem(from: folder, maximumMetadataByteCount: 1024))
        XCTAssertEqual(item.pageFiles, [2: ranked[0], 3: "2.AVIF"])
        XCTAssertEqual(item.coverFileName, ranked[0])
        XCTAssertEqual(item.byteCount, 2)
        XCTAssertEqual(item.status, .paused)

        item.pageFiles = [1: ranked[0]]
        let files = GalleryCacheManager.shared.reconciledPageFiles(item, in: folder)
        XCTAssertEqual(files, [1: ranked[0], 3: "2.AVIF"])
    }

    func testBenchmark() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1", "Set EH_PERF=1")
        let folder = try makeFolder()
        let count = 2_048
        let names = (0...count).map { "\($0).jpg" }
        try writeFiles(names, in: folder)
        let native = Dictionary(uniqueKeysWithValues: (1...count).map { ($0, names[$0]) })
        let imported = Dictionary(uniqueKeysWithValues: (1...count).map { ($0, names[$0 - 1]) })
        let full = makeItem(pageCount: count, files: native)
        let partial = makeItem(pageCount: count, files: native.filter { $0.key.isMultiple(of: 4) })
        let manager = GalleryCacheManager.shared

        benchmark("complete", expected: native) {
            manager.reconciledPageFiles(full, in: folder)
        }
        benchmark("partial", expected: native) {
            manager.reconciledPageFiles(partial, in: folder)
        }
        benchmark("zeroBased", expected: imported) {
            JHenTaiCacheImporter.importedPageFiles(in: folder, pageCount: count)
        }
    }

    private func benchmark(_ name: String, expected: [Int: String], scan: () -> [Int: String]) {
        XCTAssertTrue(scan() == expected, "\(name) warm-up")
        var samples = [Double]()
        var checksum = 0
        for _ in 0..<5 {
            autoreleasepool {
                let start = CFAbsoluteTimeGetCurrent()
                let files = scan()
                samples.append((CFAbsoluteTimeGetCurrent() - start) * 1_000)
                XCTAssertTrue(files == expected, "\(name) page mapping")
                for (index, file) in files {
                    checksum += index * file.utf8.reduce(0) { $0 + Int($1) }
                }
            }
        }
        let median = String(format: "%.3f", samples.sorted()[samples.count / 2])
        print("EH_PERF Downloads scenario=\(name) pages=\(expected.count) samples=\(samples.count) "
              + "median_ms=\(median) checksum=\(checksum)")
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func writeFiles(_ names: [String], in folder: URL) throws {
        for name in names {
            try Data([1]).write(to: folder.appendingPathComponent(name))
        }
    }

    private func makeItem(pageCount: Int, files: [Int: String]) -> GalleryCacheItem {
        let gallery = Gallery(
            gid: "123456", token: "test", title: "Local", rating: 0, tags: [], category: .manga,
            pageCount: pageCount, postedDate: .distantPast, coverURL: nil, galleryURL: nil
        )
        let detail = GalleryDetail(
            gid: gallery.gid, title: gallery.title, isFavorited: false, visibility: .yes, rating: 0,
            userRating: 0, ratingCount: 0, category: gallery.category, language: .japanese, uploader: "",
            postedDate: gallery.postedDate, coverURL: nil, favoritedCount: 0, pageCount: pageCount,
            sizeCount: 0, sizeType: "", torrentCount: 0
        )
        return GalleryCacheItem(
            gallery: gallery, detail: detail, folderName: "Local", pageCount: pageCount, createdDate: .distantPast,
            status: files.count == pageCount ? .completed : .paused, imageQuality: .standard,
            updatedDate: .distantPast, byteCount: Int64(files.count), pageFiles: files,
            remoteImageURLs: [:], originalImageURLs: [:]
        )
    }
}
