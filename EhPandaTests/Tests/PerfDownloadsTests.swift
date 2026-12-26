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
    #endif

    #if targetEnvironment(simulator)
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
