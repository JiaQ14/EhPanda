//
//  PerfDownloadsTests.swift
//  EhPandaTests
//

import CoreFoundation
import ComposableArchitecture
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

    func testBulkValidationPreservesFileNamesAndRejectsEscapes() throws {
        let parent = try makeFolder()
        let folder = parent.appendingPathComponent("volume", isDirectory: true)
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        try writeFiles(["sibling.jpg"], in: parent)
        let names = ["001.jpg", ".local.png", "file with spaces.webp", "猫.jpg", "%2F.png", "page#2.jpg"]
        try writeFiles(names, in: folder)
        try files.createDirectory(at: folder.appendingPathComponent("not.jpg"), withIntermediateDirectories: false)
        try files.createSymbolicLink(at: folder.appendingPathComponent("alias.jpg"),
                                     withDestinationURL: folder.appendingPathComponent("001.jpg"))
        try files.createSymbolicLink(at: folder.appendingPathComponent("outside.jpg"),
                                     withDestinationURL: parent.appendingPathComponent("sibling.jpg"))
        let rejected = ["../sibling.jpg", "not.jpg", "alias.jpg", "outside.jpg", "missing.jpg", ".", "..", "", "/001.jpg"]
        let all = names + rejected
        var item = makeItem(pageCount: all.count,
                            files: Dictionary(uniqueKeysWithValues: all.enumerated().map { ($0.offset + 1, $0.element) }))
        item.pageFiles[0] = names[0]
        item.pageFiles[all.count + 1] = names[0]
        let expected = Dictionary(uniqueKeysWithValues: names.enumerated().map { ($0.offset + 1, $0.element) })
        XCTAssertEqual(item.localImages(in: folder).mapValues(\.lastPathComponent), expected)
        XCTAssertEqual(GalleryCacheManager.shared.reconciledPageFiles(item, in: folder), expected)
        try files.removeItem(at: folder.appendingPathComponent("001.jpg"))
        XCTAssertNil(item.localImages(in: folder)[1])
    }

    #if !PERF_BASELINE
    func testSinglePageLookupAndDirectoryLinkBoundary() throws {
        let parent = try makeFolder()
        let folder = parent.appendingPathComponent("volume", isDirectory: true)
        let link = parent.appendingPathComponent("alias", isDirectory: true)
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        try writeFiles(["001.jpg", "%2F.png"], in: folder)
        try files.createSymbolicLink(at: link, withDestinationURL: folder)
        let item = makeItem(pageCount: 6, files: [
            0: "001.jpg", 1: "001.jpg", 2: "001.jpg\0suffix", 3: "../001.jpg", 4: ".",
            5: "..", 6: "%2F.png", 7: "001.jpg"
        ])
        for index in [0, 2, 3, 4, 5, 7] {
            XCTAssertNil(item.managedPageURL(index, in: folder))
        }
        XCTAssertEqual(item.managedPageURL(6, in: folder)?.lastPathComponent, "%2F.png")
        XCTAssertEqual(item.localImages(in: folder).mapValues(\.lastPathComponent), [1: "001.jpg", 6: "%2F.png"])
        XCTAssertTrue(item.localImages(in: link).isEmpty)
        XCTAssertTrue(GalleryCacheManager.shared.reconciledPageFiles(item, in: link).isEmpty)
    }
    #endif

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

    private func manifestData(_ item: GalleryCacheItem) throws -> Data {
        #if PERF_BASELINE
        // Mirror the private encoder in 6bd2285d; do not modify the archived app.
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(item)
        guard data.count <= 16 * 1024 * 1024 else { throw CocoaError(.fileWriteUnknown) }
        return data
        #else
        return try GalleryCacheManager.manifestData(item)
        #endif
    }

    func testManifestRoundTripAcrossDownloadAndPause() throws {
        let folder = try makeFolder()
        let file = folder.appendingPathComponent(GalleryCacheItem.manifestFileName)
        var item = makeItem(pageCount: 3, files: [1: "文 \"1\".jpg"])
        item.directoryIdentifier = UUID()
        item.pageIdentifiers = [1: UUID()]
        item.remoteImageURLs = [2: try XCTUnwrap(URL(string: "https://example.invalid/a%20b?q=2"))]
        item.originalImageURLs = [2: try XCTUnwrap(URL(string: "https://example.invalid/o/2"))]
        item.pageFailures = [3: "offline\nretry"]
        item.retryPage = 2
        item.resumeOnLaunch = true
        item.updatedDate = Date(timeIntervalSince1970: 1_700_000_000)
        for status: GalleryCacheStatus in [.queued, .resolving, .downloading, .paused, .failed, .downloading, .completed] {
            item.status = status
            if status == .completed {
                for index in 2...3 { finishPage(index, of: &item) }
                item.pageFailures = nil
                item.retryPage = nil
                item.resumeOnLaunch = nil
            }
            let data = try manifestData(item)
            try data.write(to: file, options: .atomic)
            let restored = try XCTUnwrap(GalleryCacheManager.shared.decodedCacheItem(from: folder))
            XCTAssertEqual(restored, item)
            XCTAssertEqual(restored.updatedDate, item.updatedDate)
            if status != .downloading {
                let legacy = JSONEncoder()
                legacy.dateEncodingStrategy = .iso8601
                legacy.outputFormatting = [.prettyPrinted, .sortedKeys]
                XCTAssertEqual(data, try legacy.encode(item))
            }
        }
    }

    func testManifestSizeLimitDuringDownload() throws {
        var item = makeItem(pageCount: 1, files: [:])
        item.status = .downloading
        item.pageFailures = [1: String(repeating: "a", count: 16 * 1024 * 1024)]
        XCTAssertThrowsError(try manifestData(item))
    }

    private func finishPage(_ index: Int, of item: inout GalleryCacheItem) {
        item.pageFiles[index] = "\(index).jpg"
        item.pageIdentifiers?[index] = UUID()
        item.pageFailures?.removeValue(forKey: index)
        item.remoteImageURLs.removeValue(forKey: index)
        item.originalImageURLs.removeValue(forKey: index)
        item.byteCount += 1
        item.updatedDate = Date(timeIntervalSince1970: Double(1_700_000_000 + index))
    }

    #if !PERF_BASELINE
    func testSnapshotRankingAndNetworkOverlay() {
        let statuses: [GalleryCacheStatus] = [
            .completed, .queued, .downloading, .paused, .failed, .resolving, .queued, .completed
        ]
        var stored = [String: GalleryCacheItem]()
        for (index, status) in statuses.enumerated() {
            let gid = String(100 + index)
            var item = makeItem(pageCount: 3, files: [:], gid: gid)
            item.status = status
            item.updatedDate = Date(timeIntervalSince1970: Double(index / 3))
            stored[gid] = item
        }
        let wifi = CacheDownloadOptions(imageQuality: .standard, concurrentDownloads: 2, allowsCellularAccess: false)
        let options = ["101": wifi, "106": wifi.replacingAccess(true)]
        let result = GalleryCacheManager.sortedItems(
            stored, pending: ["106", "101", "106"], options: options,
            connectivity: DownloadConnectivity(online: true, cellular: true)
        )
        let unqueued = stored.values.filter { $0.status.isActive && options[$0.id] == nil }.map(\.id)
        let paused = stored.values.filter { $0.status == .paused || $0.status == .failed }.map(\.id)
        XCTAssertEqual(result.map(\.id), unqueued + ["106", "101"] + paused + ["107", "100"])
        XCTAssertEqual(result[2].waitingForNetwork, false)
        XCTAssertEqual(result[3].waitingForNetwork, true)
        XCTAssertNil(stored["101"]?.waitingForNetwork)
        let unknown = GalleryCacheManager.sortedItems(stored, pending: ["101", "106"], options: options, connectivity: nil)
        XCTAssertEqual(unknown[2].id, "101")
        XCTAssertEqual(unknown[2].waitingForNetwork, false)
        XCTAssertEqual(unknown[3].id, "106")
    }

    @MainActor
    func testLibraryStartupSendsOneSnapshotAndKeepsObservingThroughRestore() async {
        let (stream, updates) = AsyncStream<[GalleryCacheItem]>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let (scan, releaseScan) = AsyncStream<Void>.makeStream()
        let (restore, releaseRestore) = AsyncStream<Void>.makeStream()
        let scanning = expectation(description: "scan started")
        let restoring = expectation(description: "restoring after failed scan")
        let options = CacheDownloadOptions(imageQuality: .standard, concurrentDownloads: 3,
                                           allowsCellularAccess: true)
        let cached = makeItem(pageCount: 2, files: [1: "1.jpg"])
        var replacement = cached
        replacement.directoryIdentifier = UUID()
        replacement.pageFiles = [1: "001.jpg"]
        let imported = makeItem(pageCount: 1, files: [1: "1.jpg"], gid: "987654")
        let store = TestStore(initialState: CacheReducer.State()) { CacheReducer() } withDependencies: {
            $0.downloadGroupsClient.updates = { AsyncStream { $0.finish() } }
            $0.cacheClient.items = { XCTFail("Unexpected second initial read"); return [] }
            $0.cacheClient.updates = {
                updates.yield([cached])
                return stream
            }
            $0.cacheClient.refresh = {
                scanning.fulfill()
                for await _ in scan {}
                return false
            }
            $0.cacheClient.restoreInterrupted = { value in
                XCTAssertEqual(value, options)
                restoring.fulfill()
                for await _ in restore {}
            }
        }
        await store.send(.onAppear(options, resumesAutomatically: true)) { $0.hasStartedObservation = true }
        await store.receive(\.itemsUpdated) { $0.items = [cached] }
        await fulfillment(of: [scanning], timeout: 2)
        await store.send(.onAppear(options, resumesAutomatically: false))
        updates.yield([replacement])
        await store.receive(\.itemsUpdated) { $0.items = [replacement] }
        releaseScan.finish()
        await fulfillment(of: [restoring], timeout: 2)
        updates.yield([replacement, imported])
        await store.receive(\.itemsUpdated) { $0.items = [replacement, imported] }
        XCTAssertEqual(store.state.completedIDs, [imported.id])
        releaseRestore.finish()
        updates.finish()
        await store.finish()
    }

    @MainActor
    func testLibraryStoresObserveIndependentlyAndCancelPendingRestore() async {
        let options = CacheDownloadOptions(imageQuality: .standard, concurrentDownloads: 2,
                                           allowsCellularAccess: false)
        let (scan, gate) = AsyncStream<Void>.makeStream()
        let (one, first) = AsyncStream<[GalleryCacheItem]>.makeStream()
        let (two, second) = AsyncStream<[GalleryCacheItem]>.makeStream()
        defer { gate.finish(); first.finish(); second.finish() }
        let started = expectation(description: "both windows started")
        started.expectedFulfillmentCount = 2
        let ended = expectation(description: "both subscriptions terminated")
        ended.expectedFulfillmentCount = 2
        first.onTermination = { _ in ended.fulfill() }
        second.onTermination = { _ in ended.fulfill() }
        func window(_ stream: AsyncStream<[GalleryCacheItem]>, blockRefresh: Bool) -> StoreOf<CacheReducer> {
            Store(initialState: CacheReducer.State()) { CacheReducer() } withDependencies: {
                $0.cacheClient.updates = { stream }
                $0.cacheClient.refresh = {
                    started.fulfill()
                    if blockRefresh { for await _ in scan {} }
                    return true
                }
                $0.cacheClient.restoreInterrupted = { _ in XCTFail("Cancelled or disabled restore") }
            }
        }
        let a = window(one, blockRefresh: true)
        let b = window(two, blockRefresh: false)
        let observationA = a.send(.onAppear(options, resumesAutomatically: true))
        let observationB = b.send(.onAppear(options, resumesAutomatically: false))
        first.yield([])
        second.yield([])
        await fulfillment(of: [started], timeout: 2)
        observationA.cancel()
        await observationA.finish()
        let book = makeItem(pageCount: 1, files: [1: "1.jpg"])
        second.yield([book])
        second.finish()
        await observationB.finish()
        await fulfillment(of: [ended], timeout: 2)
        XCTAssertTrue(a.items.isEmpty)
        XCTAssertEqual(b.items, [book])
        XCTAssertTrue(b.hasLoadedGroups)
    }

    func testPendingBookSkipsOnlyIdenticalRedactedIndexWrites() throws {
        let date = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let stamp = GalleryCacheDirectoryFingerprint(
            creationDate: date, modificationDate: date,
            manifest: .init(modificationDate: date, byteCount: 64), jHenTaiMetadata: nil
        )
        var book = makeItem(pageCount: 2, files: [1: "1.jpg"])
        book.directoryIdentifier = UUID()
        book.pageIdentifiers = [1: UUID()]
        book.remoteImageURLs[2] = try XCTUnwrap(URL(string: "https://example.invalid/2"))
        book.originalImageURLs[2] = try XCTUnwrap(URL(string: "https://example.invalid/full/2"))
        let live = GalleryCacheLibraryIndex.DirectoryEntry(fingerprint: stamp, item: book)
        let saved = live.persisted
        XCTAssertTrue(live.matchesStoredSummary(saved))
        XCTAssertTrue(saved.item.remoteImageURLs.isEmpty)
        XCTAssertTrue(saved.item.originalImageURLs.isEmpty)
        XCTAssertEqual(live.item.remoteImageURLs.count, 1)
        XCTAssertEqual(live.item.originalImageURLs.count, 1)
        var changed = live
        changed.item.pageIdentifiers?[1] = UUID()
        XCTAssertFalse(changed.matchesStoredSummary(saved))
        changed = live
        changed.item.status = .queued
        XCTAssertEqual(changed.persisted.item.status, .paused)
        XCTAssertFalse(changed.matchesStoredSummary(saved))
        changed = live
        changed.item.resumeOnLaunch = true
        XCTAssertFalse(changed.matchesStoredSummary(saved))
        let edited = GalleryCacheDirectoryFingerprint(
            creationDate: date, modificationDate: date,
            manifest: .init(modificationDate: date, byteCount: 65), jHenTaiMetadata: nil
        )
        XCTAssertFalse(live.matchesStoredSummary(.init(fingerprint: edited, item: saved.item)))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(saved))
            as? [String: Any])
        var item = try XCTUnwrap(json["item"] as? [String: Any])
        var gallery = try XCTUnwrap(item["gallery"] as? [String: Any])
        gallery["title"] = "Different title, same identity"
        item["gallery"] = gallery
        json["item"] = item
        let renamed = try JSONDecoder().decode(GalleryCacheLibraryIndex.DirectoryEntry.self,
                                               from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(renamed, saved)
        XCTAssertFalse(live.matchesStoredSummary(renamed))
    }

    func testIndexRoundTripsAdjacentReferenceTimesWithoutHidingAnEdit() throws {
        let base = 800_000_000.0
        let first = Date(timeIntervalSinceReferenceDate: base)
        let next = Date(timeIntervalSinceReferenceDate: base.nextUp)
        XCTAssertNotEqual(first, next)
        XCTAssertEqual(first.timeIntervalSince1970, next.timeIntervalSince1970)
        let folder = try makeFolder()
        let url = folder.appendingPathComponent("index.json")
        let store = GalleryCacheLibraryIndexStore(fileURL: url, maximumByteCount: 1_000_000)
        var book = makeItem(pageCount: 1, files: [1: "1.jpg"])
        book.updatedDate = next
        func entry(_ stamp: Date) -> GalleryCacheLibraryIndex.DirectoryEntry {
            .init(fingerprint: .init(
                creationDate: next, modificationDate: first,
                manifest: .init(modificationDate: stamp, byteCount: 64),
                jHenTaiMetadata: .init(modificationDate: next, byteCount: 64)
            ), item: book)
        }
        let original = GalleryCacheLibraryIndex(directories: ["A": entry(first), "B": entry(next)])
        try store.save(original)
        let loaded = try XCTUnwrap(store.load())
        XCTAssertEqual(loaded.schemaVersion, 3)
        XCTAssertEqual(loaded, original)
        XCTAssertNotEqual(loaded.directories["A"]?.fingerprint, loaded.directories["B"]?.fingerprint)
        XCTAssertEqual(loaded.directories["A"]?.item.updatedDate, next)
        XCTAssertEqual(loaded.directories["A"]?.item.gallery.postedDate, book.gallery.postedDate)
    }

    func testIndexReadsLegacyDatesAndWritesOnlyCurrentSchema() throws {
        struct Legacy: Encodable {
            let schemaVersion: Int
            let directories: [String: GalleryCacheLibraryIndex.DirectoryEntry]
        }
        let folder = try makeFolder()
        let url = folder.appendingPathComponent("index.json")
        let store = GalleryCacheLibraryIndexStore(fileURL: url, maximumByteCount: 1_000_000)
        let date = Date(timeIntervalSince1970: 1_700_100_100.125)
        var book = makeItem(pageCount: 1, files: [1: "1.jpg"])
        book.updatedDate = date
        let fingerprint = GalleryCacheDirectoryFingerprint(
            creationDate: date, modificationDate: date,
            manifest: .init(modificationDate: date, byteCount: 64), jHenTaiMetadata: nil
        )
        let entry = GalleryCacheLibraryIndex.DirectoryEntry(fingerprint: fingerprint, item: book)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        try encoder.encode(Legacy(schemaVersion: 1, directories: ["Local": entry])).write(to: url)
        let old = try XCTUnwrap(store.load())
        XCTAssertEqual(old.schemaVersion, 1)
        XCTAssertEqual(old.directories["Local"]?.fingerprint, fingerprint)
        XCTAssertEqual(old.directories["Local"]?.item.updatedDate, date)
        XCTAssertEqual(old.directories["Local"]?.item.gallery.postedDate, book.gallery.postedDate)
        try store.save(old)
        XCTAssertEqual(store.load(), GalleryCacheLibraryIndex(directories: ["Local": entry]))
        let reference = JSONEncoder()
        let newer = Date(timeIntervalSinceReferenceDate: 800_000_000.0.nextUp)
        book.updatedDate = newer
        book.pageIdentifiers = [1: UUID()]
        let v2 = GalleryCacheLibraryIndex.DirectoryEntry(fingerprint: fingerprint, item: book)
        try reference.encode(Legacy(schemaVersion: 2, directories: ["Local": v2])).write(to: url, options: .atomic)
        let loaded = try XCTUnwrap(store.load())
        XCTAssertEqual(loaded.schemaVersion, 2)
        XCTAssertEqual(loaded.directories["Local"], v2)
        try store.save(loaded)
        XCTAssertEqual(store.load(), GalleryCacheLibraryIndex(directories: ["Local": v2]))
        try encoder.encode(Legacy(schemaVersion: 999, directories: [:])).write(to: url, options: .atomic)
        XCTAssertNil(store.load())
        try Data(#"{"schemaVersion":2,"directories":[]}"#.utf8).write(to: url, options: .atomic)
        XCTAssertNil(store.load())
    }

    func testIndexPreservesPageOrderArbitraryNamesSparseAndLegacyMappings() throws {
        let url = try makeFolder().appendingPathComponent("index.json")
        let store = GalleryCacheLibraryIndexStore(fileURL: url, maximumByteCount: 8_000_000)
        let stamp = GalleryCacheDirectoryFingerprint(
            creationDate: nil, modificationDate: nil, manifest: nil, jHenTaiMetadata: nil
        )
        let first = try XCTUnwrap(UUID(uuidString: "00010203-0405-0607-0809-0A0B0C0D0E0F"))
        var full = makeItem(pageCount: 3, files: [3: "e\u{301}.png", 1: "猫 #1.jpg", 2: "%2F.webp"])
        full.pageIdentifiers = [2: UUID(), 3: UUID(), 1: first]
        var partial = full
        partial.status = .paused
        partial.pageFiles[2] = nil
        partial.pageIdentifiers?[2] = nil
        var legacy = full
        legacy.pageIdentifiers = nil
        var empty = full
        empty.pageIdentifiers = [:]
        var invalid = full
        invalid.pageIdentifiers?[2] = nil
        invalid.pageIdentifiers?[0] = UUID()
        let count = GalleryCacheItem.maximumPageCount
        var large = makeItem(pageCount: count, files: Dictionary(uniqueKeysWithValues:
            (1...count).map { ($0, "\($0).png") }))
        large.pageIdentifiers = large.pageFiles.mapValues { _ in UUID() }
        let books = ["full": full, "partial": partial, "legacy": legacy, "empty": empty, "invalid": invalid, "max": large]
        let index = GalleryCacheLibraryIndex(directories: books.mapValues { .init(fingerprint: stamp, item: $0) })
        try store.save(index)
        let restored = try XCTUnwrap(store.load())
        XCTAssertEqual(restored, index)
        let name = try XCTUnwrap(restored.directories["full"]?.item.pageFiles[3])
        XCTAssertEqual(Array(name.utf8), Array("e\u{301}.png".utf8))
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let entries = try XCTUnwrap(raw["directories"] as? [String: [String: Any]])
        let dense = try XCTUnwrap(entries["full"]?["dense"] as? [String: Any])
        let encoded = try XCTUnwrap(dense["identifiers"] as? String)
        XCTAssertEqual(try XCTUnwrap(Data(base64Encoded: encoded)).prefix(16), Data(0...15))
        for key in ["partial", "legacy", "empty", "invalid"] { XCTAssertNotNil(entries[key]?["mapped"]) }
    }

    func testIndexRejectsMalformedDenseMappingsBeforeUnpacking() throws {
        let url = try makeFolder().appendingPathComponent("index.json")
        let store = GalleryCacheLibraryIndexStore(fileURL: url, maximumByteCount: 1_000_000)
        let stamp = GalleryCacheDirectoryFingerprint(
            creationDate: nil, modificationDate: nil, manifest: nil, jHenTaiMetadata: nil
        )
        var item = makeItem(pageCount: 1, files: [1: "1.jpg"])
        item.pageIdentifiers = [1: UUID()]
        try store.save(.init(directories: ["A": .init(fingerprint: stamp, item: item)]))
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let entries = try XCTUnwrap(raw["directories"] as? [String: [String: Any]])
        let dense = try XCTUnwrap(entries["A"]?["dense"] as? [String: Any])
        func reject(_ edited: [String: Any]) throws {
            let data = try JSONSerialization.data(withJSONObject: [
                "schemaVersion": 3, "directories": ["A": ["dense": edited]]
            ] as [String: Any])
            try data.write(to: url, options: .atomic)
            XCTAssertNil(store.load())
        }
        var invalid = dense
        for count in [0, 15, 17, 32] {
            invalid["identifiers"] = Data(repeating: 0, count: count).base64EncodedString()
            try reject(invalid)
        }
        invalid["identifiers"] = "!!"
        try reject(invalid)
        invalid = dense
        invalid["files"] = []
        try reject(invalid)
        invalid["files"] = ["one", "two"]
        try reject(invalid)
        var summary = try XCTUnwrap(dense["summary"] as? [String: Any])
        let book = try XCTUnwrap(summary["item"] as? [String: Any])
        invalid = dense
        for edit: [String: Any] in [
            ["pageCount": Int.max], ["pageCount": 0],
            ["pageFiles": ["1": "different.jpg"]], ["pageIdentifiers": ["1": UUID().uuidString]]
        ] {
            summary["item"] = book.merging(edit) { _, new in new }
            invalid["summary"] = summary
            try reject(invalid)
        }
    }

    func testPersistedDirectoryStampMatchesLiveFilesAndRejectsUnsafeIndex() throws {
        let folder = try makeFolder()
        let files = FileManager.default
        let book = makeItem(pageCount: 1, files: [1: "1.jpg"])
        var directories = [String: GalleryCacheLibraryIndex.DirectoryEntry]()
        for number in 0..<32 {
            let child = folder.appendingPathComponent("book-\(number)", isDirectory: true)
            try files.createDirectory(at: child, withIntermediateDirectories: false)
            try writeFiles([GalleryCacheItem.manifestFileName, "1.jpg", "metadata"], in: child)
            let fingerprint = try XCTUnwrap(GalleryCacheDirectoryFingerprint.capture(at: child))
            directories[child.lastPathComponent] = .init(fingerprint: fingerprint, item: book)
        }
        let url = folder.appendingPathComponent("index.json")
        let index = GalleryCacheLibraryIndex(directories: directories)
        let store = GalleryCacheLibraryIndexStore(fileURL: url, maximumByteCount: 1_000_000)
        try store.save(index)
        let loaded = try XCTUnwrap(store.load())
        XCTAssertEqual(loaded, index)
        for (name, entry) in loaded.directories {
            let child = folder.appendingPathComponent(name, isDirectory: true)
            XCTAssertEqual(GalleryCacheDirectoryFingerprint.capture(at: child), entry.fingerprint)
        }
        let limited = GalleryCacheLibraryIndexStore(fileURL: url, maximumByteCount: 32)
        XCTAssertNil(limited.load())
        XCTAssertThrowsError(try limited.save(index))
        XCTAssertEqual(store.load(), index)
        let moved = folder.appendingPathComponent("moved.json")
        try files.moveItem(at: url, to: moved)
        try files.createSymbolicLink(at: url, withDestinationURL: moved)
        XCTAssertNil(store.load())
    }
    #endif

    #if targetEnvironment(simulator)
    func testLibraryIndexBenchmark() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        let directory = try makeFolder()
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let fingerprint = GalleryCacheDirectoryFingerprint(
            creationDate: date, modificationDate: date,
            manifest: .init(modificationDate: date, byteCount: 5_000), jHenTaiMetadata: nil
        )
        for (count, pages) in [(24, 32), (512, 96)] {
            let file = directory.appendingPathComponent("index-\(count).json")
            let store = GalleryCacheLibraryIndexStore(fileURL: file, maximumByteCount: 64 * 1024 * 1024)
            var entries = [String: GalleryCacheLibraryIndex.DirectoryEntry]()
            for id in 1...count {
                let names = Dictionary(uniqueKeysWithValues: (1...pages).map { ($0, "\($0).jpg") })
                var book = makeItem(pageCount: pages, files: names, gid: String(id))
                book.folderName = "Library-\(id)"
                book.updatedDate = date
                book.coverFileName = "1.jpg"
                book.directoryIdentifier = UUID()
                book.pageIdentifiers = names.mapValues { _ in UUID() }
                entries[book.folderName] = .init(fingerprint: fingerprint, item: book)
            }
            let index = GalleryCacheLibraryIndex(directories: entries)
            var samples = [String: [Double]]()
            for pass in 0...7 {
                let start = CFAbsoluteTimeGetCurrent()
                try store.save(index)
                let saved = CFAbsoluteTimeGetCurrent()
                let loaded = store.load()
                let read = CFAbsoluteTimeGetCurrent()
                XCTAssertEqual(try XCTUnwrap(loaded), index)
                if pass > 0 {
                    samples["save", default: []].append((saved - start) * 1_000)
                    samples["load", default: []].append((read - saved) * 1_000)
                }
            }
            let bytes = try Data(contentsOf: file, options: .mappedIfSafe).count
            for key in samples.keys.sorted() {
                let values = try XCTUnwrap(samples[key])
                print("EH_PERF LibraryIndex \(key) books=\(count) pages=\(pages) "
                      + "median_ms=\(values.sorted()[3]) samples_ms=\(values) checksum=\(bytes)")
            }
        }
    }

    @MainActor
    func testLibraryStartupBenchmark() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        let manager = GalleryCacheManager.shared
        let root = try XCTUnwrap(FileUtil.prepareGalleryCachesDirectoryURL())
        let files = FileManager.default
        try XCTSkipUnless(try files.contentsOfDirectory(atPath: root.path).isEmpty,
                          "Requires a dedicated, empty simulator library")
        var folders = [URL]()
        defer { for folder in folders { try? files.removeItem(at: folder) } }
        for (count, pages) in [(16, 4), (128, 8)] {
            let names = Dictionary(uniqueKeysWithValues: (1...pages).map { ($0, "\($0).jpg") })
            for id in 1...(count + 8) {
                let folder = root.appendingPathComponent("Perf-" + UUID().uuidString, isDirectory: true)
                try files.createDirectory(at: folder, withIntermediateDirectories: false)
                folders.append(folder)
                try writeFiles(Array(names.values), in: folder)
                var book = makeItem(pageCount: pages, files: names, gid: String(9_200_000 + id))
                book.folderName = folder.lastPathComponent
                book.updatedDate = Date(timeIntervalSince1970: Double(1_700_000_000 + id))
                book.coverFileName = "1.jpg"
                book.directoryIdentifier = UUID()
                book.pageIdentifiers = names.mapValues { _ in UUID() }
                try manifestData(book).write(to: folder.appendingPathComponent(GalleryCacheItem.manifestFileName))
            }
            let primed = await manager.refresh(manual: true)
            XCTAssertTrue(primed)
            var samples = [String: [Double]]()
            var publications = [Int]()
            for pass in 0...7 {
                // Drain the presenter's 400 ms debounce from the previous change, outside timing.
                try await Task.sleep(for: .milliseconds(650))
                let start = CFAbsoluteTimeGetCurrent()
                let refreshed = await manager.refresh(manual: true)
                let clean = CFAbsoluteTimeGetCurrent() - start
                XCTAssertTrue(refreshed)

                // Move one folder within the same container after the first snapshot. This distinguishes
                // the recheck from duplicate cached values without racing the file presenter at startup.
                let removed = try XCTUnwrap(folders.last)
                let destination = try makeFolder().appendingPathComponent(removed.lastPathComponent)
                let remaining = folders.count - 1
                let done = expectation(description: "Files deletion reached the store")
                var counts = [Int]()
                var times = [Double]()
                let store = Store(initialState: CacheReducer.State()) {
                    CacheReducer()
                    Reduce<CacheReducer.State, CacheReducer.Action> { state, action in
                        if case .itemsUpdated = action {
                            times.append(CFAbsoluteTimeGetCurrent())
                            if counts.isEmpty {
                                do { try files.moveItem(at: removed, to: destination) }
                                catch { XCTFail("Unable to move fixture: \(error)") }
                            }
                            counts.append(state.items.count)
                            if counts.last == remaining, !counts.dropLast().contains(remaining) { done.fulfill() }
                        }
                        return .none
                    }
                } withDependencies: {
                    $0.cacheClient = .live
                    $0.downloadGroupsClient = .testValue
                }
                let options = CacheDownloadOptions(imageQuality: .standard, concurrentDownloads: 1,
                                                   allowsCellularAccess: false)
                let begin = CFAbsoluteTimeGetCurrent()
                let observation = store.send(.onAppear(options, resumesAutomatically: false))
                await fulfillment(of: [done], timeout: 10)
                observation.cancel()
                await observation.finish()
                let checked = try XCTUnwrap(counts.firstIndex(of: remaining))
                folders.removeLast()
                XCTAssertEqual(counts.first, remaining + 1)
                XCTAssertEqual(store.items.map(\.id), (1...remaining).reversed().map { String(9_200_000 + $0) })
                XCTAssertEqual(store.items.reduce(0) { $0 + $1.cachedPageCount }, remaining * pages)
                #if !PERF_BASELINE
                XCTAssertEqual(checked, 1)
                #endif
                if pass > 0 {
                    samples["clean", default: []].append(clean * 1_000)
                    samples["first", default: []].append((times[0] - begin) * 1_000)
                    samples["checked", default: []].append((times[checked] - begin) * 1_000)
                    publications.append(checked + 1)
                }
            }
            for key in samples.keys.sorted() {
                let values = try XCTUnwrap(samples[key])
                print("EH_PERF LibraryStartup \(key) books=\(count) pages=\(pages) "
                      + "median_ms=\(values.sorted()[3]) samples_ms=\(values) checksum=\(count * pages) "
                      + "publications=\(publications)")
            }
            for folder in folders { try files.removeItem(at: folder) }
            folders.removeAll()
            _ = await manager.refresh(manual: true)
        }
    }

    func testInterruptedManifestAndOperationWithoutLibrarySubscriber() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        let manager = GalleryCacheManager.shared
        let root = try XCTUnwrap(FileUtil.prepareGalleryCachesDirectoryURL())
        let files = FileManager.default
        try XCTSkipUnless(try files.contentsOfDirectory(atPath: root.path).isEmpty,
                          "Requires a dedicated, empty simulator library")
        let folder = root.appendingPathComponent("Perf-" + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }
        try writeFiles(["1.jpg", "2.jpg"], in: folder)
        var item = makeItem(pageCount: 3, files: [1: "1.jpg"])
        item.folderName = folder.lastPathComponent
        item.directoryIdentifier = UUID()
        item.pageIdentifiers = [1: UUID()]
        item.status = .downloading
        item.resumeOnLaunch = true
        // The second file moved into place but its next checkpoint never ran.
        let file = folder.appendingPathComponent(GalleryCacheItem.manifestFileName)
        try manifestData(item).write(to: file, options: .atomic)
        let refreshed = await manager.refresh(manual: true)
        XCTAssertTrue(refreshed)
        let recovered = await manager.item(gid: item.id)
        XCTAssertEqual(recovered?.status, .paused)
        XCTAssertEqual(recovered?.shouldRestore, true)
        XCTAssertEqual(recovered?.missingPages(), [3])
        XCTAssertEqual(recovered?.pageIdentifiers?[1], item.pageIdentifiers?[1])
        XCTAssertNotNil(recovered?.pageIdentifiers?[2])
        XCTAssertEqual(recovered?.directoryIdentifier, item.directoryIdentifier)

        // Prepare the operation, never activate it or create a URLSession.
        let wifi = CacheDownloadOptions(imageQuality: .standard, concurrentDownloads: 2, allowsCellularAccess: false)
        let prepared = await manager.resume(gid: item.id, options: wifi)
        let operation = try XCTUnwrap(prepared)
        var stream = await manager.operationUpdates(for: operation).makeAsyncIterator()
        let queued = await stream.next()
        guard case .progress(let initial) = queued else { return XCTFail("Expected queue event") }
        XCTAssertEqual(initial.status, .queued)
        let paused = await manager.pause(gid: item.id)
        XCTAssertEqual(paused, operation.id)
        let progress = await stream.next()
        guard case .progress(let latest) = progress else { return XCTFail("Expected pause event") }
        XCTAssertEqual(latest.status, .paused)
        XCTAssertFalse(latest.shouldRestore)
        let finished = await stream.next()
        guard case .finished(success: false) = finished else { return XCTFail("Expected terminal event") }
        let persisted = try XCTUnwrap(manager.decodedCacheItem(from: folder))
        XCTAssertEqual(persisted.status, .paused)
        XCTAssertEqual(persisted.pageIdentifiers, recovered?.pageIdentifiers)
        XCTAssertFalse(persisted.shouldRestore)
        try files.removeItem(at: folder)
        _ = await manager.refresh(manual: true)
    }

    func testPublicationBenchmark() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        let manager = GalleryCacheManager.shared
        let root = try XCTUnwrap(FileUtil.prepareGalleryCachesDirectoryURL())
        let files = FileManager.default
        try XCTSkipUnless(try files.contentsOfDirectory(atPath: root.path).isEmpty,
                          "Requires a dedicated, empty simulator library")
        let count = 1_024
        var folders = [URL]()
        defer { for folder in folders { try? files.removeItem(at: folder) } }
        for index in 1...count {
            let folder = root.appendingPathComponent("Perf-" + UUID().uuidString, isDirectory: true)
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
            folders.append(folder)
            try writeFiles(["1.jpg"], in: folder)
            let pages = index.isMultiple(of: 4) ? 2 : 1
            var item = makeItem(pageCount: pages, files: [1: "1.jpg"], gid: String(9_100_000 + index))
            item.updatedDate = Date(timeIntervalSince1970: Double(1_700_000_000 + index))
            item.folderName = folder.lastPathComponent
            item.directoryIdentifier = UUID()
            item.coverFileName = "1.jpg"
            item.pageIdentifiers = [1: UUID()]
            try manifestData(item).write(to: folder.appendingPathComponent(GalleryCacheItem.manifestFileName))
        }
        let refreshed = await manager.refresh(manual: true)
        XCTAssertTrue(refreshed)
        let expected = [true, false].flatMap { paused in
            (1...count).reversed().filter { $0.isMultiple(of: 4) == paused }.map { String(9_100_000 + $0) }
        }
        let items = await manager.allItems()
        XCTAssertEqual(items.map(\.id), expected)
        var samples = [String: [Double]]()
        let repetitions = 24
        for pass in 0...5 {
            let start = CFAbsoluteTimeGetCurrent()
            for _ in 0..<repetitions { await manager.reorderWaiting([]) }
            let duration = CFAbsoluteTimeGetCurrent() - start
            if pass > 0 { samples["noSubscriber", default: []].append(duration * 1000) }
        }
        var updates = await manager.updates().makeAsyncIterator()
        let initial = await updates.next()
        XCTAssertEqual(initial?.map(\.id), expected)
        for pass in 0...5 {
            let start = CFAbsoluteTimeGetCurrent()
            for _ in 0..<repetitions { await manager.reorderWaiting([]) }
            let duration = CFAbsoluteTimeGetCurrent() - start
            let next = await updates.next()
            XCTAssertEqual(next?.map(\.id), expected)
            if pass > 0 { samples["subscribed", default: []].append(duration * 1000) }
        }
        for key in samples.keys.sorted() {
            let values = try XCTUnwrap(samples[key])
            print("EH_PERF Publication \(key) items=\(count) repeats=\(repetitions) "
                  + "median_ms=\(values.sorted()[2]) samples_ms=\(values) checksum=\(expected.count)")
        }
        for folder in folders { try files.removeItem(at: folder) }
        folders.removeAll()
        _ = await manager.refresh(manual: true)
        let cleared = await updates.next()
        XCTAssertEqual(cleared, [])
    }

    #if !PERF_BASELINE
    func testDuplicateEnqueueKeepsRunningQualityAndOldPauseCannotStopReplacement() async throws {
        let manager = GalleryCacheManager.shared
        let root = try XCTUnwrap(FileUtil.prepareGalleryCachesDirectoryURL())
        try XCTSkipUnless(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty,
                          "Requires a dedicated, empty simulator library")
        _ = await manager.refresh(manual: true)
        let book = makeItem(pageCount: 3, files: [:], gid: "9800123")
        let standard = CacheDownloadOptions(imageQuality: .standard, concurrentDownloads: 2, allowsCellularAccess: false)
        let original = CacheDownloadOptions(imageQuality: .original, concurrentDownloads: 2, allowsCellularAccess: false)
        // Prepare only. No operation is activated and no URLSession is created.
        let first = await manager.enqueue(gallery: book.gallery, detail: book.detail, options: standard)
        let current = try XCTUnwrap(first)
        let queued = await manager.item(gid: book.id)
        let folder = try XCTUnwrap(queued?.directoryURL)
        defer { try? FileManager.default.removeItem(at: folder) }
        let duplicate = await manager.enqueue(gallery: book.gallery, detail: book.detail, options: original)
        XCTAssertEqual(duplicate?.id, current.id)
        XCTAssertEqual(duplicate?.options.imageQuality, .standard)
        let same = await manager.item(gid: book.id)
        XCTAssertEqual(same?.imageQuality, manager.decodedCacheItem(from: folder)?.imageQuality)
        let paused = await manager.pause(gid: book.id)
        XCTAssertEqual(paused, current.id)
        let next = await manager.enqueue(gallery: book.gallery, detail: book.detail, options: original)
        XCTAssertNotEqual(try XCTUnwrap(next?.id), current.id)
        XCTAssertEqual(next?.options.imageQuality, .original)
        await manager.activate([current, current])
        let expired = await manager.pause(gid: book.id, expectedOperationID: current.id)
        XCTAssertNil(expired)
        let stillQueued = await manager.item(gid: book.id)
        XCTAssertEqual(stillQueued?.status, .queued)
        XCTAssertEqual(manager.decodedCacheItem(from: folder)?.imageQuality, .original)
        _ = await manager.pause(gid: book.id)
        try FileManager.default.removeItem(at: folder)
        _ = await manager.refresh(manual: true)
    }

    func testResumeBatchKeepsManifestFailureVisibleAndQueuesOtherBook() async throws {
        let manager = GalleryCacheManager.shared
        let root = try XCTUnwrap(FileUtil.prepareGalleryCachesDirectoryURL())
        let files = FileManager.default
        try XCTSkipUnless(try files.contentsOfDirectory(atPath: root.path).isEmpty,
                          "Requires a dedicated, empty simulator library")
        var folders = [URL]()
        defer { for folder in folders { try? files.removeItem(at: folder) } }
        for gid in ["9801111", "9802222"] {
            let folder = root.appendingPathComponent("Batch-" + UUID().uuidString, isDirectory: true)
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
            folders.append(folder)
            var book = makeItem(pageCount: 2, files: [:], gid: gid)
            book.folderName = folder.lastPathComponent
            book.directoryIdentifier = UUID()
            try manifestData(book).write(to: folder.appendingPathComponent(GalleryCacheItem.manifestFileName))
        }
        _ = await manager.refresh(manual: true)
        var library = await manager.updates().makeAsyncIterator()
        var single = await manager.itemUpdates(gid: "9801111").makeAsyncIterator()
        // Move the managed directory out of the way after reconciliation, before the checkpoint.
        let moved = try makeFolder().appendingPathComponent("Moved")
        try files.moveItem(at: folders[0], to: moved)
        let options = CacheDownloadOptions(imageQuality: .standard, concurrentDownloads: 2, allowsCellularAccess: false)
        let operations = await manager.resumeAll(options: options)
        XCTAssertEqual(operations.map(\.gid), ["9802222"])
        let snapshot = await library.next()
        XCTAssertEqual(snapshot?.map(\.status), [.queued, .failed])
        let failed = await single.next() ?? nil
        XCTAssertEqual(failed?.status, .failed)
        XCTAssertNotNil(failed?.errorDescription)
        XCTAssertFalse(files.fileExists(atPath: folders[0].path))
        XCTAssertEqual(manager.decodedCacheItem(from: moved)?.status, .paused)
        let paused = await manager.pauseAll()
        XCTAssertEqual(paused, operations.map(\.id))
        try files.removeItem(at: folders[1])
        folders.removeAll()
        _ = await manager.refresh(manual: true)
    }

    func testResumeAllPublishesPreparedBooksAndPreservesQueue() async throws {
        let manager = GalleryCacheManager.shared
        let root = try XCTUnwrap(FileUtil.prepareGalleryCachesDirectoryURL())
        let files = FileManager.default
        try XCTSkipUnless(try files.contentsOfDirectory(atPath: root.path).isEmpty,
                          "Requires a dedicated, empty simulator library")
        var folders = [URL]()
        defer { for folder in folders { try? files.removeItem(at: folder) } }
        let count = 128
        for index in 0..<count {
            let folder = root.appendingPathComponent("Queue-" + UUID().uuidString, isDirectory: true)
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
            folders.append(folder)
            try writeFiles(["1.jpg"], in: folder)
            var book = makeItem(pageCount: index < 96 ? 2 : 1, files: [1: "1.jpg"], gid: String(9801000 + index))
            book.updatedDate = Date(timeIntervalSince1970: 1_700_000_000 + Double(index))
            book.imageQuality = index.isMultiple(of: 2) ? .original : .standard
            book.folderName = folder.lastPathComponent
            book.directoryIdentifier = UUID()
            book.pageIdentifiers = [1: UUID()]
            try manifestData(book).write(to: folder.appendingPathComponent(GalleryCacheItem.manifestFileName))
        }
        _ = await manager.refresh(manual: true)
        let options = CacheDownloadOptions(imageQuality: .standard, concurrentDownloads: 2, allowsCellularAccess: false)
        var library = await manager.updates().makeAsyncIterator()
        var single = await manager.itemUpdates(gid: "9801002").makeAsyncIterator()
        let initial = await library.next()
        XCTAssertEqual(initial?.count, count)
        let first = await manager.resume(gid: "9801000", options: options)
        var times = [Double]()
        for iteration in 0...5 {
            let start = CFAbsoluteTimeGetCurrent()
            let operations = await manager.resumeAll(options: options)
            if iteration > 0 { times.append((CFAbsoluteTimeGetCurrent() - start) * 1000) }
            XCTAssertEqual(operations.count, iteration == 0 ? 95 : 96)
            if iteration == 0 {
                XCTAssertEqual(operations.map(\.gid), (1..<96).map { String(9801000 + $0) })
                XCTAssertFalse(operations.contains { $0.id == first?.id })
            }
            XCTAssertEqual(operations.first { $0.gid == "9801002" }?.options.imageQuality, .original)
            let snapshot = await library.next()
            XCTAssertEqual(snapshot?.filter { $0.status == .queued }.count, 96)
            XCTAssertEqual(snapshot?.filter(\.isComplete).count, 32)
            let queued = await single.next() ?? nil
            XCTAssertEqual(queued?.status, .queued)
            XCTAssertEqual(manager.decodedCacheItem(from: folders[2])?.status, .queued)
            let repeated = await manager.resumeAll(options: options)
            XCTAssertTrue(repeated.isEmpty)
            let paused = await manager.pauseAll()
            XCTAssertEqual(Set(paused).count, 96)
        }
        print("ResumeAll books=\(count) queued=96 medianMS=\(times.sorted()[2]) samples=\(times)")
        let paused = await single.next() ?? nil
        XCTAssertEqual(paused?.resumeOnLaunch, false)
        for folder in folders { try files.removeItem(at: folder) }
        folders.removeAll()
        _ = await manager.refresh(manual: true)
    }

    func testFreshManagerRecoversMissingPageSourcesBeforeResume() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_INDEX_RESTART"] == "1")
        let root = try XCTUnwrap(FileUtil.prepareGalleryCachesDirectoryURL())
        let files = FileManager.default
        try XCTSkipUnless(try files.contentsOfDirectory(atPath: root.path).isEmpty,
                          "Requires a dedicated, empty simulator library and a fresh test host")
        let indexURL = try XCTUnwrap(FileUtil.galleryCacheLibraryIndexURL)
        let store = GalleryCacheLibraryIndexStore(fileURL: indexURL, maximumByteCount: 1_000_000)
        if files.fileExists(atPath: indexURL.path) {
            try XCTSkipUnless(store.load()?.directories.isEmpty == true, "Requires an empty simulator index")
        }
        let folder = root.appendingPathComponent("Perf-" + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }
        try writeFiles(["1.jpg"], in: folder)
        var item = makeItem(pageCount: 2, files: [1: "1.jpg"])
        item.folderName = folder.lastPathComponent
        item.directoryIdentifier = UUID()
        item.pageIdentifiers = [1: UUID()]
        item.coverFileName = "1.jpg"
        item.resumeOnLaunch = false
        item.remoteImageURLs = [2: try XCTUnwrap(URL(string: "https://example.invalid/direct/2"))]
        item.originalImageURLs = [2: try XCTUnwrap(URL(string: "https://example.invalid/original/2"))]
        try manifestData(item).write(to: folder.appendingPathComponent(GalleryCacheItem.manifestFileName))
        let fingerprint = try XCTUnwrap(GalleryCacheDirectoryFingerprint.capture(at: folder))
        var summary = item
        summary.remoteImageURLs.removeAll()
        summary.originalImageURLs.removeAll()
        try store.save(.init(directories: [item.folderName: .init(fingerprint: fingerprint, item: summary)]))
        let inode = try XCTUnwrap(files.attributesOfItem(atPath: indexURL.path)[.systemFileNumber] as? NSNumber)

        // First access must read the actual on-disk index in a new host process.
        let manager = GalleryCacheManager.shared
        let initial = await manager.item(gid: item.id)
        XCTAssertEqual(initial, summary)
        let wifi = CacheDownloadOptions(imageQuality: .standard, concurrentDownloads: 2, allowsCellularAccess: false)
        let operation = await manager.resume(gid: item.id, options: wifi)
        XCTAssertNotNil(operation)
        XCTAssertEqual(try files.attributesOfItem(atPath: indexURL.path)[.systemFileNumber] as? NSNumber, inode)
        let queued = await manager.item(gid: item.id)
        XCTAssertEqual(queued?.remoteImageURLs, item.remoteImageURLs)
        XCTAssertEqual(queued?.originalImageURLs, item.originalImageURLs)
        XCTAssertEqual(queued?.pageIdentifiers, item.pageIdentifiers)
        // Deliberately never activate the operation or make a network request.
        _ = await manager.pause(gid: item.id)
        let paused = try XCTUnwrap(manager.decodedCacheItem(from: folder))
        XCTAssertEqual(paused.remoteImageURLs, item.remoteImageURLs)
        XCTAssertEqual(paused.originalImageURLs, item.originalImageURLs)
        XCTAssertFalse(paused.shouldRestore)
        _ = await manager.refresh(manual: true)
        let saved = try XCTUnwrap(store.load()?.directories[item.folderName])
        XCTAssertTrue(saved.item.remoteImageURLs.isEmpty)
        XCTAssertTrue(saved.item.originalImageURLs.isEmpty)
        try files.removeItem(at: folder)
        _ = await manager.refresh(manual: true)
    }

    func testReconciledReplacementRejectsStaleReaderFailure() async throws {
        try await checkReaderReplacement(refreshFirst: true)
    }

    func testReaderFailureDoesNotDeleteReplacementBeforeRefresh() async throws {
        try await checkReaderReplacement(refreshFirst: false)
    }

    func testReaderFailureAfterInPlaceWriteKeepsNewBytes() async throws {
        try await checkReaderEdit(.overwrite)
    }

    func testReaderFailureAfterQueuedBookEditKeepsNewBytes() async throws {
        try await checkReaderEdit(.queued)
    }

    func testReaderFailureAfterDirectoryTimestampRestoredKeepsNewBytes() async throws {
        try await checkReaderEdit(.restored)
    }

    func testReaderFailureAfterPageBecomesDirectoryKeepsContents() async throws {
        try await checkReaderEdit(.directory)
    }

    private enum ReaderEdit { case overwrite, queued, restored, directory }

    private func checkReaderEdit(_ edit: ReaderEdit) async throws {
        let manager = GalleryCacheManager.shared
        let root = try XCTUnwrap(FileUtil.prepareGalleryCachesDirectoryURL())
        let files = FileManager.default
        try XCTSkipUnless(try files.contentsOfDirectory(atPath: root.path).isEmpty,
                          "Requires a dedicated, empty simulator library")
        let folder = root.appendingPathComponent("Perf-" + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }
        let names = [1: "1.jpg", 2: "2.jpg"]
        try writeFiles(Array(names.values), in: folder)
        var item = makeItem(pageCount: edit == .queued ? 3 : 2, files: names)
        item.folderName = folder.lastPathComponent
        item.directoryIdentifier = UUID()
        item.pageIdentifiers = names.mapValues { _ in UUID() }
        item.coverFileName = "1.jpg"
        try manifestData(item).write(to: folder.appendingPathComponent(GalleryCacheItem.manifestFileName))
        _ = await manager.refresh(manual: true)
        if edit == .queued {
            // Preparing the operation without activating it must never start a download.
            let options = CacheDownloadOptions(imageQuality: .standard, concurrentDownloads: 2, allowsCellularAccess: false)
            let queued = await manager.resume(gid: item.id, options: options)
            XCTAssertNotNil(queued)
        }
        let before = await manager.localImageSnapshot(gid: item.id)
        let directoryID = try XCTUnwrap(before.directoryIdentifier)
        let pageID = try XCTUnwrap(before.pageIdentifiers[2])
        let page = try XCTUnwrap(before.urls[2])
        let stamp = try XCTUnwrap(GalleryCacheDirectoryFingerprint.capture(at: folder))
        let date = try XCTUnwrap(files.attributesOfItem(atPath: page.path)[.modificationDate] as? Date)
        let data = Data([9])
        switch edit {
        case .directory:
            try files.removeItem(at: page)
            try files.createDirectory(at: page, withIntermediateDirectories: false)
            try data.write(to: page.appendingPathComponent("keep"))
        case .overwrite, .queued:
            let handle = try FileHandle(forWritingTo: page)
            try handle.write(contentsOf: data)
            try handle.close()
            try files.setAttributes([.modificationDate: date], ofItemAtPath: page.path)
            XCTAssertEqual(GalleryCacheDirectoryFingerprint.capture(at: folder), stamp)
        case .restored:
            try data.write(to: page, options: .atomic)
            try files.setAttributes([.modificationDate: date], ofItemAtPath: page.path)
            try files.setAttributes([.modificationDate: XCTUnwrap(stamp.modificationDate)], ofItemAtPath: folder.path)
        }
        await manager.invalidatePage(gid: item.id, index: 2, directoryIdentifier: directoryID, pageIdentifier: pageID)
        if edit == .queued { _ = await manager.pause(gid: item.id) }
        let after = await manager.localImageSnapshot(gid: item.id)
        XCTAssertEqual(after.pageIdentifiers[1], before.pageIdentifiers[1])
        if edit == .directory {
            XCTAssertEqual(try Data(contentsOf: page.appendingPathComponent("keep")), data)
            XCTAssertNil(after.urls[2])
        } else {
            XCTAssertEqual(try? Data(contentsOf: page), data)
            XCTAssertEqual(after.urls[2], page)
            XCTAssertNotEqual(after.pageIdentifiers[2], pageID)
            let currentID = try XCTUnwrap(after.pageIdentifiers[2])
            await manager.invalidatePage(gid: item.id, index: 2, directoryIdentifier: directoryID,
                                         pageIdentifier: currentID)
            XCTAssertFalse(files.fileExists(atPath: page.path), "The current failure must still allow repair")
        }
        try files.removeItem(at: folder)
        _ = await manager.refresh(manual: true)
    }

    private func checkReaderReplacement(refreshFirst: Bool) async throws {
        let manager = GalleryCacheManager.shared
        let root = try XCTUnwrap(FileUtil.prepareGalleryCachesDirectoryURL())
        let files = FileManager.default
        try XCTSkipUnless(try files.contentsOfDirectory(atPath: root.path).isEmpty,
                          "Requires a dedicated, empty simulator library")
        let folder = root.appendingPathComponent("Perf-" + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }
        let names = [1: "1.jpg", 2: "2.jpg", 3: "3.jpg"]
        try writeFiles(Array(names.values), in: folder)
        var item = makeItem(pageCount: 3, files: names)
        item.folderName = folder.lastPathComponent
        item.directoryIdentifier = UUID()
        item.pageIdentifiers = names.mapValues { _ in UUID() }
        item.coverFileName = "1.jpg"
        let manifest = folder.appendingPathComponent(GalleryCacheItem.manifestFileName)
        try manifestData(item).write(to: manifest)
        _ = await manager.refresh(manual: true)
        let before = await manager.localImageSnapshot(gid: item.id)
        XCTAssertEqual(before.pageIdentifiers, item.pageIdentifiers)
        let directoryID = try XCTUnwrap(before.directoryIdentifier)
        let oldID = try XCTUnwrap(before.pageIdentifiers[2])
        let page = try XCTUnwrap(before.urls[2])
        let date = try XCTUnwrap(files.attributesOfItem(atPath: page.path)[.modificationDate] as? Date)
        try Data([2]).write(to: page, options: .atomic)
        try files.setAttributes([.modificationDate: date], ofItemAtPath: page.path)
        try files.removeItem(at: try XCTUnwrap(before.urls[3]))
        try writeFiles(["003.png"], in: folder)
        if refreshFirst {
            _ = await manager.refresh(manual: true)
            let changed = await manager.localImageSnapshot(gid: item.id)
            XCTAssertNotEqual(changed.pageIdentifiers[2], oldID)
            XCTAssertNotEqual(changed.pageIdentifiers[3], before.pageIdentifiers[3])
        }
        for index in [2, 3] {
            await manager.invalidatePage(gid: item.id, index: index, directoryIdentifier: directoryID,
                                         pageIdentifier: try XCTUnwrap(before.pageIdentifiers[index]))
        }
        XCTAssertEqual(try? Data(contentsOf: page), Data([2]))
        XCTAssertTrue(files.fileExists(atPath: folder.appendingPathComponent("003.png").path))
        _ = await manager.refresh(manual: true)
        let after = await manager.localImageSnapshot(gid: item.id)
        XCTAssertEqual(after.directoryIdentifier, directoryID)
        XCTAssertEqual(after.pageIdentifiers[1], before.pageIdentifiers[1])
        XCTAssertEqual(after.urls[2], page)
        XCTAssertNotEqual(after.pageIdentifiers[2], oldID)
        XCTAssertEqual(after.urls[3]?.lastPathComponent, "003.png")
        XCTAssertNotEqual(after.pageIdentifiers[3], before.pageIdentifiers[3])
        let saved = try XCTUnwrap(manager.decodedCacheItem(from: folder))
        XCTAssertEqual(saved.pageIdentifiers, after.pageIdentifiers)
        XCTAssertEqual(saved.status, .completed)
        XCTAssertEqual(saved.byteCount, 3)
        _ = await manager.refresh(manual: true)
        let stable = await manager.localImageSnapshot(gid: item.id)
        XCTAssertEqual(stable, after)
        try files.removeItem(at: folder)
        _ = await manager.refresh(manual: true)
    }

    func testReusedIndexPreservesRepairsAndRejectsReplacedDirectoryLink() async throws {
        let manager = GalleryCacheManager.shared
        let root = try XCTUnwrap(FileUtil.prepareGalleryCachesDirectoryURL())
        let files = FileManager.default
        try XCTSkipUnless(try files.contentsOfDirectory(atPath: root.path).isEmpty,
                          "Requires a dedicated, empty simulator library")
        let folder = root.appendingPathComponent("Perf-" + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }
        try writeFiles(["1.jpg"], in: folder)
        let firstID = UUID()
        var dirty = makeItem(pageCount: 3, files: [0: "0.jpg", 1: "1.jpg", 4: "4.jpg"])
        dirty.folderName = "Renamed"
        dirty.status = .downloading
        dirty.pageIdentifiers = [0: UUID(), 1: firstID, 2: UUID(), 4: UUID()]
        let remote = try XCTUnwrap(URL(string: "https://gallery.invalid/2.jpg"))
        dirty.remoteImageURLs = [1: remote, 2: remote, 3: folder, 4: remote]
        dirty.originalImageURLs = [0: remote, 2: folder, 3: remote]
        let manifest = folder.appendingPathComponent(GalleryCacheItem.manifestFileName)
        try manifestData(dirty).write(to: manifest)
        for _ in 0..<2 {
            let refreshed = await manager.refresh(manual: true)
            XCTAssertTrue(refreshed)
            let result = await manager.item(gid: dirty.id)
            let book = try XCTUnwrap(result)
            XCTAssertEqual(book.folderName, folder.lastPathComponent)
            XCTAssertEqual(book.status, .paused)
            XCTAssertEqual(book.resumeOnLaunch, true)
            XCTAssertEqual(book.pageFiles, [1: "1.jpg"])
            XCTAssertEqual(book.pageIdentifiers, [1: firstID])
            XCTAssertEqual(book.remoteImageURLs, [2: remote])
            XCTAssertEqual(book.originalImageURLs, [3: remote])
        }

        let target = try makeFolder().appendingPathComponent("Original", isDirectory: true)
        try files.moveItem(at: folder, to: target)
        try files.createSymbolicLink(at: folder, withDestinationURL: target)
        _ = await manager.refresh(manual: true)
        let removed = await manager.item(gid: dirty.id)
        XCTAssertNil(removed)
        XCTAssertTrue(files.fileExists(atPath: target.appendingPathComponent("1.jpg").path))
        XCTAssertTrue(files.fileExists(atPath: target.appendingPathComponent(GalleryCacheItem.manifestFileName).path))
    }

    func testItemSubscriptionLifecycle() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        let manager = GalleryCacheManager.shared
        let root = try XCTUnwrap(FileUtil.prepareGalleryCachesDirectoryURL())
        let files = FileManager.default
        try XCTSkipUnless(try files.contentsOfDirectory(atPath: root.path).isEmpty,
                          "Requires a dedicated, empty simulator library")
        let folder = root.appendingPathComponent("Perf-" + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }
        _ = await manager.refresh(manual: true)
        var item = makeItem(pageCount: 2, files: [1: "1.jpg"])
        var first = await CacheClient.live.itemUpdates(item.id).makeAsyncIterator()
        guard case .some(.none) = await first.next() else { return XCTFail("Missing initial nil") }
        try writeFiles(["1.jpg"], in: folder)
        let manifest = folder.appendingPathComponent(GalleryCacheItem.manifestFileName)
        item.folderName = folder.lastPathComponent
        item.directoryIdentifier = UUID()
        item.pageIdentifiers = [1: UUID()]
        try manifestData(item).write(to: manifest)
        _ = await manager.refresh(manual: true)
        let imported = await first.next() ?? nil
        XCTAssertEqual(imported?.pageIdentifiers, item.pageIdentifiers)
        var second = await manager.itemUpdates(gid: item.id).makeAsyncIterator()
        let initial = await second.next() ?? nil
        XCTAssertEqual(initial, imported)
        _ = await manager.refresh(manual: true)
        let unchanged = await first.next() ?? nil
        XCTAssertEqual(unchanged, imported)
        let wifi = CacheDownloadOptions(imageQuality: .standard, concurrentDownloads: 2, allowsCellularAccess: false)
        let operation = await manager.resume(gid: item.id, options: wifi)
        XCTAssertNotNil(operation)
        let queued = await first.next() ?? nil
        XCTAssertEqual(queued?.status, .queued)
        let otherWindow = await second.next() ?? nil
        XCTAssertEqual(queued, otherWindow)
        _ = await manager.pause(gid: item.id)
        let paused = await second.next() ?? nil
        XCTAssertEqual(paused?.status, .paused)
        let prior = await manager.localImageSnapshot(gid: item.id)
        try files.removeItem(at: folder)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        try writeFiles(["1.jpg"], in: folder)
        item.directoryIdentifier = UUID()
        item.pageIdentifiers = [1: UUID()]
        try manifestData(item).write(to: manifest)
        _ = await manager.refresh(manual: true)
        let replacement = await first.next() ?? nil
        XCTAssertEqual(replacement?.directoryIdentifier, item.directoryIdentifier)
        let current = await manager.localImageSnapshot(gid: item.id)
        XCTAssertNotEqual(prior.directoryIdentifier, current.directoryIdentifier)
        XCTAssertEqual(current.pageIdentifiers, item.pageIdentifiers)
        await manager.invalidatePage(
            gid: item.id, index: 1, directoryIdentifier: try XCTUnwrap(current.directoryIdentifier),
            pageIdentifier: try XCTUnwrap(current.pageIdentifiers[1])
        )
        let invalidated = await second.next() ?? nil
        XCTAssertEqual(invalidated?.pageFiles, [:])
        _ = await manager.delete(gid: item.id)
        guard case .some(.none) = await first.next(), case .some(.none) = await second.next()
        else { return XCTFail("Removal must reach both windows") }
        _ = await manager.refresh(manual: true)
        guard case .some(.none) = await second.next() else { return XCTFail("Stream ended on removal") }
    }
    #endif

    func testItemObservationBenchmark() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        let manager = GalleryCacheManager.shared
        let root = try XCTUnwrap(FileUtil.prepareGalleryCachesDirectoryURL())
        let files = FileManager.default
        try XCTSkipUnless(try files.contentsOfDirectory(atPath: root.path).isEmpty,
                          "Requires a dedicated, empty simulator library")
        var folders = [URL]()
        defer { for folder in folders { try? files.removeItem(at: folder) } }
        let count = 256
        let gid = "9200001"
        let other = "9200002"
        for index in 1...count {
            let folder = root.appendingPathComponent("Perf-" + UUID().uuidString, isDirectory: true)
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
            folders.append(folder)
            let pages = index == 1 ? 300 : 1
            let names = Dictionary(uniqueKeysWithValues: (1...pages).map { ($0, "\($0).jpg") })
            try writeFiles(Array(names.values), in: folder)
            var item = makeItem(pageCount: pages + (index <= 2 ? 1 : 0), files: names,
                                gid: String(9_200_000 + index))
            item.updatedDate = Date(timeIntervalSince1970: Double(1_700_000_000 + index))
            item.folderName = folder.lastPathComponent
            item.directoryIdentifier = UUID()
            item.coverFileName = "1.jpg"
            item.pageIdentifiers = names.mapValues { _ in UUID() }
            try manifestData(item).write(to: folder.appendingPathComponent(GalleryCacheItem.manifestFileName))
        }
        _ = await manager.refresh(manual: true)
        let expected = await manager.localImageSnapshot(gid: gid)
        XCTAssertEqual(expected.urls.count, 300)
        var library = await manager.updates().makeAsyncIterator()
        let initial = await library.next()
        XCTAssertEqual(initial?.count, count)
        let wifi = CacheDownloadOptions(imageQuality: .standard, concurrentDownloads: 2, allowsCellularAccess: false)
        var samples = [String: [Double]]()
        var wakeups = [Int]()
        let repeats = 12
        for pass in 0...5 {
            let start = CFAbsoluteTimeGetCurrent()
            var checksum = 0
            for _ in 0..<repeats {
                #if PERF_BASELINE
                var detail = await manager.updates().makeAsyncIterator()
                let item = await detail.next()?.first { $0.id == gid }
                #else
                var detail = await manager.itemUpdates(gid: gid).makeAsyncIterator()
                let item = await detail.next() ?? nil
                #endif
                checksum += item?.pageFiles.count ?? 0
            }
            let subscribed = CFAbsoluteTimeGetCurrent()
            XCTAssertEqual(checksum, 300 * repeats)
            // Consume at the actor's actual delivery rate, including bufferingNewest(1).
            // A queued event for the observed book ends the measurement on both builds.
            #if PERF_BASELINE
            let stream = await manager.updates()
            #else
            let stream = await manager.itemUpdates(gid: gid)
            #endif
            let reader = Task {
                var lookups = 0
                for await update in stream {
                    #if PERF_BASELINE
                    let current = update.first { $0.id == gid }
                    #else
                    let current = update
                    #endif
                    let snapshot = await manager.localImageSnapshot(gid: gid)
                    guard snapshot == expected else { return -1 }
                    if current?.status == .queued { return lookups }
                    lookups += 1
                }
                return -1
            }
            defer { reader.cancel() }
            var reported = 0
            let begin = CFAbsoluteTimeGetCurrent()
            for _ in 0..<repeats {
                let operation = await manager.resume(gid: other, options: wifi)
                guard let operation else { return XCTFail("Missing queue event") }
                let active = await library.next()
                XCTAssertEqual(active?.first?.id, other)
                XCTAssertEqual(active?.first?.status, .queued)
                let paused = await manager.pause(gid: other)
                guard paused == operation.id else { return XCTFail("Missing pause event") }
                let stopped = await library.next()
                XCTAssertEqual(stopped?.first?.status, .paused)
                XCTAssertEqual(stopped?.count, count)
                reported += (active?.count ?? 0) + (stopped?.count ?? 0)
            }
            let marker = await manager.resume(gid: gid, options: wifi)
            guard marker != nil else { return XCTFail("Missing end marker") }
            let lookups = await reader.value
            let end = CFAbsoluteTimeGetCurrent()
            XCTAssertEqual(reported, 2 * repeats * count)
            XCTAssertGreaterThanOrEqual(lookups, 0)
            #if !PERF_BASELINE
            // A delayed directory notification may also arrive. There must
            // not be a lookup for every individual change to the other book.
            XCTAssertLessThan(lookups, repeats)
            #endif
            let paused = await manager.pause(gid: gid)
            XCTAssertEqual(paused, marker?.id)
            let stopped = await library.next()
            XCTAssertEqual(stopped?.first?.id, gid)
            if pass > 0 {
                samples["initial", default: []].append((subscribed - start) * 1_000)
                samples["alongside", default: []].append((end - begin) * 1_000)
                wakeups.append(lookups)
            }
        }
        for key in samples.keys.sorted() {
            let values = try XCTUnwrap(samples[key])
            let checksum = key == "initial" ? 300 * repeats : 2 * repeats * count
            print("EH_PERF Observer \(key) items=\(count) repeats=\(repeats) "
                  + "median_ms=\(values.sorted()[2]) samples_ms=\(values) checksum=\(checksum) reader=\(wakeups)")
        }
        for folder in folders { try files.removeItem(at: folder) }
        folders.removeAll()
        _ = await manager.refresh(manual: true)
    }

    func testManifestBenchmark() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        try measureManifest(count: 300, pages: 1...300)
        try measureManifest(count: 2_048, pages: 2_033...2_048)
        try measureManifest(count: 2_048, pages: 1_025...1_040, includeURLs: true)
    }

    private func measureManifest(count: Int, pages: ClosedRange<Int>, includeURLs: Bool = false) throws {
        let folder = try makeFolder()
        let file = folder.appendingPathComponent(GalleryCacheItem.manifestFileName)
        var seed = makeItem(pageCount: count, files: [:])
        seed.status = .downloading
        seed.directoryIdentifier = UUID()
        seed.pageIdentifiers = [:]
        for index in 1..<pages.lowerBound { finishPage(index, of: &seed) }
        if includeURLs {
            for index in pages.lowerBound...count {
                seed.remoteImageURLs[index] = try XCTUnwrap(URL(string: "https://example.invalid/\(index).jpg"))
                seed.originalImageURLs[index] = try XCTUnwrap(URL(string: "https://example.invalid/o/\(index).jpg"))
            }
        }
        var encodeTimes = [Double]()
        var writeTimes = [Double]()
        var totalBytes = 0
        var checksum = 0
        for pass in 0...5 {
            var item = seed
            var bytes = 0
            var encoding = 0.0
            var writing = 0.0
            for index in pages {
                finishPage(index, of: &item)
                let start = CFAbsoluteTimeGetCurrent()
                let data = try manifestData(item)
                let encoded = CFAbsoluteTimeGetCurrent()
                try data.write(to: file, options: .atomic)
                let end = CFAbsoluteTimeGetCurrent()
                encoding += encoded - start
                writing += end - start
                bytes += data.count
            }
            let restored = try XCTUnwrap(GalleryCacheManager.shared.decodedCacheItem(from: folder))
            XCTAssertEqual(restored, item)
            XCTAssertEqual(restored.pageFiles.count, pages.upperBound)
            XCTAssertEqual(restored.pageIdentifiers?.count, pages.upperBound)
            if pass == 0 {
                totalBytes = bytes
            } else {
                XCTAssertEqual(bytes, totalBytes)
                checksum += restored.pageFiles.keys.reduce(0, +) + restored.remoteImageURLs.count
                encodeTimes.append(encoding * 1000)
                writeTimes.append(writing * 1000)
            }
        }
        for (metric, times) in [("encode", encodeTimes), ("encodeWrite", writeTimes)] {
            print("EH_PERF Manifest \(metric) pages=\(count) writes=\(pages) urls=\(includeURLs) "
                  + "median_ms=\(times.sorted()[2]) samples_ms=\(times) checksum=\(checksum) bytes=\(totalBytes)")
        }
    }

    func testReaderSnapshotBenchmark() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        let manager = GalleryCacheManager.shared
        let root = try XCTUnwrap(FileUtil.prepareGalleryCachesDirectoryURL())
        let files = FileManager.default
        try XCTSkipUnless(try files.contentsOfDirectory(atPath: root.path).isEmpty,
                          "Requires a dedicated, empty simulator library")
        for count in [300, 2_048] {
            let folder = root.appendingPathComponent("Perf-" + UUID().uuidString, isDirectory: true)
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? files.removeItem(at: folder) }
            let mapping = Dictionary(uniqueKeysWithValues: (1...count).map { ($0, "\($0).jpg") })
            try writeFiles(Array(mapping.values), in: folder)
            var item = makeItem(pageCount: count, files: mapping)
            item.folderName = folder.lastPathComponent
            item.directoryIdentifier = UUID()
            item.coverFileName = "1.jpg"
            item.pageIdentifiers = mapping.mapValues { _ in UUID() }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let manifest = folder.appendingPathComponent(GalleryCacheItem.manifestFileName)
            try encoder.encode(item).write(to: manifest, options: .atomic)
            var samples = [String: [Double]]()
            for pass in 0...5 {
                try files.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(100 + pass))],
                                        ofItemAtPath: manifest.path)
                let start = CFAbsoluteTimeGetCurrent()
                let refreshed = await manager.refresh(manual: true)
                let refresh = CFAbsoluteTimeGetCurrent()
                let first = await manager.localImageSnapshot(gid: item.id)
                let finish = CFAbsoluteTimeGetCurrent()
                let warmed = await manager.refresh(manual: true)
                let warmRefresh = CFAbsoluteTimeGetCurrent()
                let afterRefresh = await manager.localImageSnapshot(gid: item.id)
                let warmOpen = CFAbsoluteTimeGetCurrent()
                var last = GalleryCacheImageSnapshot.empty
                for _ in 0..<20 { last = await manager.localImageSnapshot(gid: item.id) }
                let end = CFAbsoluteTimeGetCurrent()
                XCTAssertTrue(refreshed && warmed)
                XCTAssertEqual(first.urls.mapValues(\.lastPathComponent), mapping)
                XCTAssertEqual(first.directoryIdentifier, item.directoryIdentifier)
                XCTAssertEqual(first.pageIdentifiers, item.pageIdentifiers)
                XCTAssertEqual(first, afterRefresh)
                XCTAssertEqual(first, last)
                if pass > 0 {
                    samples["changed", default: []].append((refresh - start) * 1000)
                    samples["changedAndOpen", default: []].append((finish - start) * 1000)
                    samples["unchanged", default: []].append((warmRefresh - finish) * 1000)
                    samples["unchangedAndOpen", default: []].append((warmOpen - finish) * 1000)
                    samples["repeat20", default: []].append((end - warmOpen) * 1000)
                }
            }
            for key in samples.keys.sorted() {
                let values = try XCTUnwrap(samples[key])
                print("EH_PERF Snapshot \(key) pages=\(count) median_ms=\(values.sorted()[2]) samples_ms=\(values)")
            }
            #if !PERF_BASELINE
            try await checkSnapshotInvalidation(item, in: folder)
            #endif
            try files.removeItem(at: folder)
            _ = await manager.refresh(manual: true)
            let empty = await manager.localImageSnapshot(gid: item.id)
            XCTAssertEqual(empty, .empty)
        }
    }

    #if !PERF_BASELINE
    private func checkSnapshotInvalidation(_ item: GalleryCacheItem, in folder: URL) async throws {
        let manager = GalleryCacheManager.shared
        let files = FileManager.default
        let index = try XCTUnwrap(FileUtil.galleryCacheLibraryIndexURL)
        let original = try files.attributesOfItem(atPath: index.path)[.systemFileNumber] as? NSNumber
        let before = await manager.item(gid: item.id)
        XCTAssertEqual(before?.byteCount, Int64(item.pageCount))
        _ = await manager.refresh(manual: true)
        XCTAssertNotNil(original)
        XCTAssertEqual(try files.attributesOfItem(atPath: index.path)[.systemFileNumber] as? NSNumber, original)

        // Simulate a purged index, then invalidate a page without warming the new URL map.
        let moved = try makeFolder().appendingPathComponent("index")
        try files.moveItem(at: index, to: moved)
        _ = await manager.refresh(manual: true)
        XCTAssertTrue(files.fileExists(atPath: index.path))
        let directoryID = try XCTUnwrap(item.directoryIdentifier)
        let pageID = try XCTUnwrap(item.pageIdentifiers?[2])
        let file = folder.appendingPathComponent("2.jpg")
        await manager.invalidatePage(gid: item.id, index: 2, directoryIdentifier: directoryID, pageIdentifier: UUID())
        XCTAssertTrue(files.fileExists(atPath: file.path))
        await manager.invalidatePage(gid: item.id, index: 2, directoryIdentifier: directoryID, pageIdentifier: pageID)
        XCTAssertFalse(files.fileExists(atPath: file.path))
        let missing = await manager.localImageSnapshot(gid: item.id)
        XCTAssertEqual(missing.urls.count, item.pageCount - 1)
        XCTAssertNil(missing.urls[2])
        XCTAssertNil(missing.pageIdentifiers[2])
        let paused = await manager.item(gid: item.id)
        XCTAssertEqual(paused?.status, .paused)
        XCTAssertEqual(paused?.byteCount, Int64(item.pageCount - 1))

        try writeFiles(["002.PNG"], in: folder)
        _ = await manager.refresh(manual: true)
        let replaced = await manager.localImageSnapshot(gid: item.id)
        XCTAssertEqual(replaced.urls[2]?.lastPathComponent, "002.PNG")
        XCTAssertNotNil(replaced.pageIdentifiers[2])
        XCTAssertNotEqual(replaced.pageIdentifiers[2], pageID)
        let restored = await manager.item(gid: item.id)
        XCTAssertEqual(restored?.status, .completed)
        XCTAssertEqual(restored?.byteCount, Int64(item.pageCount))

        // A cached directory URL must not lend the old book's identity to a replacement.
        let displaced = try makeFolder().appendingPathComponent("old", isDirectory: true)
        try files.moveItem(at: folder, to: displaced)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        try writeFiles(["1.jpg"], in: folder)
        let stale = await manager.localImageSnapshot(gid: item.id)
        XCTAssertEqual(stale, .empty)
        XCTAssertTrue(files.fileExists(atPath: folder.appendingPathComponent("1.jpg").path))
    }
    #endif
    #endif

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

    private func makeItem(pageCount: Int, files: [Int: String], gid: String = "123456") -> GalleryCacheItem {
        let gallery = Gallery(
            gid: gid, token: "test", title: "Local", rating: 0, tags: [], category: .manga,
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
