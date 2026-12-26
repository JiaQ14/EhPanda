import Kingfisher
import SwiftUI
import UIKit
import VisionKit
import XCTest
@testable import EhPanda

final class PerfReaderPixelsTests: XCTestCase {
    private let phone = CGSize(width: 1206, height: 1723)

    // Synthetic page: white margins, four flat colors, fine ink and deterministic texture.
    private func page(_ width: Int, _ height: Int, transparent: Bool = false) throws -> UIImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        var state: UInt32 = 71
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                let margin = min(x, width - x) < width / 10 || min(y, height - y) < height / 10
                let alpha: UInt8 = transparent && margin ? 0 : 255
                state = state &* 1_664_525 &+ 1_013_904_223
                let grain = UInt8(state >> 27)
                let line = y % 43 < 2 && x % 17 > 1
                bytes[i] = margin ? alpha : line ? 0 : (x < width / 2 ? 40 : 190) + grain
                bytes[i + 1] = margin ? alpha : line ? 0 : (y < height / 2 ? 60 : 170) + grain
                bytes[i + 2] = margin ? alpha : line ? 0 : 110 + grain
                bytes[i + 3] = alpha
            }
        }
        return UIImage(cgImage: try XCTUnwrap(context.makeImage()))
    }

    private func pixels(_ image: UIImage) throws -> [UInt8] {
        let raw = try XCTUnwrap(image.cgImage)
        let context = try XCTUnwrap(CGContext(
            data: nil, width: raw.width, height: raw.height, bitsPerComponent: 8, bytesPerRow: raw.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(raw, in: CGRect(x: 0, y: 0, width: raw.width, height: raw.height))
        return Array(UnsafeBufferPointer(start: try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self),
                                        count: raw.width * raw.height * 4))
    }

    func testCachedPageMatchesDownsamplingGeometryAndContent() throws {
        var maximumMean = 0.0
        for (width, height) in [(320, 510), (437, 741), (801, 563), (769, 769), (721, 1_024), (1_024, 721),
                                (680, 541), (679, 402), (379, 681), (701, 800), (544, 452), (452, 544)] {
            for transparent in [false, true] {
                let source = try page(width, height, transparent: transparent)
                let data = try XCTUnwrap(transparent ? source.pngData() : source.jpegData(compressionQuality: 0.9))
                let input = try XCTUnwrap(UIImage(data: data, scale: 2))
                for edge: CGFloat in [340, 400, 761, 1080] {
                    try autoreleasepool {
                        let target = CGSize(width: edge, height: edge)
                        let options = KingfisherParsedOptionsInfo([.scaleFactor(edge == 400 ? 2 : 1)])
                        let actual = try XCTUnwrap(ReaderImageProcessor(targetPixelSize: target).process(
                            item: .image(input), options: options
                        ))
                        let expected = try XCTUnwrap(DownsamplingImageProcessor(size: target).process(
                            item: .image(input), options: options
                        ))
                        let label = "\(width)x\(height) max=\(edge) alpha=\(transparent)"
                        XCTAssertEqual(actual.size, expected.size, label)
                        XCTAssertEqual(actual.scale, expected.scale)
                        XCTAssertEqual(actual.imageOrientation, expected.imageOrientation)
                        guard actual.size == expected.size else { return }
                        let left = try pixels(actual), right = try pixels(expected)
                        let difference = zip(left, right).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
                        let mean = Double(difference) / Double(left.count)
                        maximumMean = max(maximumMean, mean)
                        XCTAssertLessThan(mean, 2, label)
                    }
                }
            }
        }
        print("EH_PERF ReaderPixels max_mean_error=\(maximumMean)")
    }

    func testRotationCropAndOriginalResolution() throws {
        let raw = try XCTUnwrap(page(740, 960).cgImage)
        for orientation in [UIImage.Orientation.up, .right, .downMirrored, .leftMirrored] {
            let image = UIImage(cgImage: raw, scale: 1, orientation: orientation)
            let options = KingfisherParsedOptionsInfo(nil)
            let full = try XCTUnwrap(ReaderImageProcessor(targetPixelSize: .zero).process(
                item: .image(image), options: options
            ))
            XCTAssertEqual(full.size, image.size)
            XCTAssertEqual(full.imageOrientation, orientation)
            for mode in [ReaderCrop.light, .standard] {
                let target = CGSize(width: 400, height: 640)
                let processor = ReaderImageProcessor(targetPixelSize: target, crop: mode)
                let actual = try XCTUnwrap(processor.process(item: .image(image), options: options))
                let reference = try XCTUnwrap(image.kf.data(format: .unknown))
                let expected = try XCTUnwrap(processor.process(item: .data(reference), options: options))
                XCTAssertEqual(actual.size, expected.size)
                XCTAssertEqual(actual.imageOrientation, expected.imageOrientation)
                XCTAssertLessThan(max(actual.size.width, actual.size.height), 640)
            }
        }
    }

    func testManagerBenchmark() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = try ImageCache(name: "reader", cacheDirectoryURL: folder)
        let manager = KingfisherManager(downloader: .default, cache: cache)
        let processor = ReaderImageProcessor(targetPixelSize: phone)
        let options: KingfisherOptionsInfo = [
            .processor(processor), .backgroundDecode, .cacheOriginalImage,
            .cacheSerializer(ReaderImageCacheSerializer()), .onlyFromCache
        ]
        func retrieve(_ key: String, wait: Bool) async throws -> RetrieveImageResult {
            let source = Source.provider(RawImageDataProvider(data: Data(), cacheKey: key))
            return try await withCheckedThrowingContinuation { continuation in
                manager.retrieveImage(with: source, options: options + (wait ? [.waitForCache] : [])) {
                    continuation.resume(with: $0)
                }
            }
        }
        func peak() -> Int {
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            return usage.ru_maxrss
        }
        for (width, height) in [(1_200, 1_680), (2_400, 3_400)] {
            let data = try autoreleasepool { try XCTUnwrap(page(width, height).jpegData(compressionQuality: 0.9)) }
            for memory in [true, false] {
                for wait in [false, true] {
                    var samples = [Double]()
                    var checksum = 0
                    let before = peak()
                    for pass in 0...5 {
                        let key = UUID().uuidString
                        cache.clearMemoryCache()
                        if memory {
                            cache.store(try XCTUnwrap(UIImage(data: data)), forKey: key, toDisk: false)
                        } else {
                            let result: CacheStoreResult = await withCheckedContinuation { continuation in
                                cache.storeToDisk(data, forKey: key) { continuation.resume(returning: $0) }
                            }
                            try result.diskCacheResult.get()
                        }
                        XCTAssertEqual(cache.imageCachedType(forKey: key), memory ? .memory : .disk)
                        XCTAssertEqual(cache.imageCachedType(forKey: key, processorIdentifier: processor.identifier), .none)
                        let start = CACurrentMediaTime()
                        let value = try await retrieve(key, wait: wait)
                        let elapsed = (CACurrentMediaTime() - start) * 1_000
                        XCTAssertEqual(value.cacheType, .none)
                        let raw = try XCTUnwrap(value.image.cgImage)
                        XCTAssertEqual(raw.height, min(height, Int(phone.height)))
                        if pass > 0 {
                            samples.append(elapsed)
                            checksum += raw.width * 10_000 + raw.height
                        }
                        let hit = try await retrieve(key, wait: false)
                        XCTAssertEqual(hit.cacheType, .memory)
                        XCTAssertEqual(hit.image.size, value.image.size)
                        // Enqueue the read after the writer on the same Kingfisher I/O queue.
                        let disk: UIImage? = try await withCheckedThrowingContinuation { continuation in
                            cache.retrieveImageInDiskCache(forKey: key, options: options) {
                                continuation.resume(with: $0)
                            }
                        }
                        XCTAssertEqual(disk?.size, value.image.size)
                    }
                    print("EH_PERF Manager \(width)x\(height) memory=\(memory) wait=\(wait)"
                          + " median_ms=\(samples.sorted()[2]) samples_ms=\(samples) checksum=\(checksum)"
                          + " process_peak_before=\(before) process_peak_after=\(peak())")
                }
            }
        }
    }

    func testBenchmark() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        for (width, height) in [(1_200, 1_680), (2_400, 3_400)] {
            let data = try autoreleasepool { try XCTUnwrap(page(width, height).jpegData(compressionQuality: 0.9)) }
            let processor = ReaderImageProcessor(targetPixelSize: phone)
            let options = KingfisherParsedOptionsInfo([.processor(processor), .backgroundDecode])
            for path in ["bytes", "prefetched", "disk-original"] {
                var times = [Double]()
                var checksum = 0
                for pass in 0...5 {
                    try autoreleasepool {
                        let item: ImageProcessItem
                        switch path {
                        case "bytes": item = .data(data)
                        case "prefetched": item = .image(try XCTUnwrap(UIImage(data: data)))
                        default: item = .image(try XCTUnwrap(UIImage(data: data)).kf.decoded)
                        }
                        let start = CACurrentMediaTime()
                        let image = try XCTUnwrap(processor.process(item: item, options: options))
                        let raw = try XCTUnwrap(image.cgImage)
                        let target = try XCTUnwrap(CGContext(
                            data: nil, width: raw.width, height: raw.height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                        ))
                        target.draw(raw, in: CGRect(x: 0, y: 0, width: raw.width, height: raw.height))
                        let duration = (CACurrentMediaTime() - start) * 1_000
                        XCTAssertEqual(raw.height, min(height, Int(phone.height)))
                        let bytes = try XCTUnwrap(target.data).assumingMemoryBound(to: UInt8.self)
                        XCTAssertEqual(bytes[0], 255)
                        XCTAssertLessThan(bytes[raw.height / 4 * target.bytesPerRow + raw.width + 1], 230)
                        if pass > 0 {
                            times.append(duration)
                            checksum += raw.width * 10_000 + raw.height
                        }
                    }
                }
                print("EH_PERF ReaderPixels \(path) \(width)x\(height) median_ms=\(times.sorted()[2]) samples_ms=\(times) checksum=\(checksum)")
            }
        }
    }
}

#if targetEnvironment(simulator)
final class PerfReaderCollectionTests: XCTestCase {
    @MainActor private final class Session {
        var index = 0
        var loaded = Set<Int>()
        var failed = Set<Int>()
        var modelCalls = 0
        var single = false
        let translator = ReaderTranslator()
        let reload = UUID()
    }

    @MainActor private func findCollection(_ view: UIView) -> UICollectionView? {
        if let collection = view as? UICollectionView { return collection }
        for child in view.subviews {
            if let collection = findCollection(child) { return collection }
        }
        return nil
    }

    @MainActor private func read(
        in window: UIWindow, count: Int, dual: Bool, vertical: Bool, pages: [URL],
        testSwitch: Bool = false, large: Bool = false, warmNext: Bool? = nil,
        trace: [Int]? = nil, dwellMS: Int = 140, stressPass: Int? = nil
    ) async throws -> [String: Double] {
        let session = Session()
        let start = CACurrentMediaTime()
        let layout = ReaderSpreads(count: count, dual: dual, cover: false, back: false, shift: false, wide: [])
        let reversed = dual
        func image(_ page: Int) -> ReadingImageModel {
            ReadingImageModel(index: page, imageURL: pages[page % pages.count],
                              originalImageURL: nil, loadingState: .idle, enablesLiveText: false,
                              revision: session.reload)
        }
        var reader = ReadingCollectionView(
            pageIndex: .init(get: { session.index }, set: { session.index = $0 }),
            pages: layout.starts, axis: vertical ? .vertical : .horizontal, isRightToLeft: reversed,
            spacing: 4, topInset: 0, isDualPage: dual, isDatabaseLoading: false, isScrollEnabled: true,
            reloadID: session.reload, backgroundColor: .black, translator: session.translator,
            pageModel: { page in
                if stressPass != nil { session.modelCalls += 1 }
                let last = session.single ? page : layout.last(page)
                return ReadingPageModel(first: image(reversed ? last : page),
                                        second: last == page ? nil : image(reversed ? page : last))
            },
            fetchAction: { _ in XCTFail("Local fixture must not fetch") }, refetchAction: { _ in },
            prefetchAction: { _ in }, retryAction: { _ in }, loadSucceededAction: { session.loaded.insert($0) },
            loadFailedAction: { page, _ in session.failed.insert(page) },
            copyImageAction: { _ in }, saveImageAction: { _ in }, shareImageAction: { _ in }
        )
        #if !PERF_BASELINE
        reader.preparesLocalPages = warmNext != false
        #endif
        let host = UIHostingController(rootView: reader.frame(width: 322, height: dual ? 210 : 410))
        window.rootViewController = host
        defer { window.rootViewController = nil }
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        let collection = try XCTUnwrap(findCollection(host.view))
        let coordinator = try XCTUnwrap(collection.delegate as? ReadingCollectionView.Coordinator)
        collection.layoutIfNeeded()
        let constructed = CACurrentMediaTime()
        XCTAssertEqual(collection.numberOfItems(inSection: 0), layout.starts.count)
        var result = ["mount": (constructed - start) * 1000]
        var turns = 0.0
        var sync = 0.0
        var layoutTime = 0.0
        var hits = 0
        var steps = 0.0
        var jumps = 0.0
        var previousReady = start
        let targets = trace ?? (Array(0...8) + [layout.starts.count / 2, layout.starts.count - 1])
        func processor(_ page: Int) -> ReaderImageProcessor {
            let width = collection.bounds.width / (dual ? 2 : 1)
            let scale = collection.traitCollection.displayScale
            let target = CGSize(width: (width * scale).rounded(), height: (width / 0.7 * scale).rounded())
            return ReaderImageProcessor(targetPixelSize: target,
                                        sourceKey: pages[page % pages.count].cacheKey + "|" + session.reload.uuidString,
                                        fileRevision: session.reload)
        }
        func key(_ page: Int) -> String {
            let url = pages[page % pages.count]
            #if PERF_BASELINE
            return url.cacheKey
            #else
            return processor(page).cacheKey(for: url)
            #endif
        }
        func cached(_ page: Int) -> UIImage? {
            KingfisherManager.shared.cache.retrieveImageInMemoryCache(
                forKey: key(page),
                options: [.processor(processor(page)), .memoryCacheAccessExtendingExpiration(.none)]
            )
        }
        // UIKit may have loaded this page in a prefetched cell and since reused it.
        // A prior success for the index is not proof that the current cell has pixels.
        func displayed(_ path: IndexPath, slots expected: Int) -> Bool {
            guard collection.indexPathsForVisibleItems.contains(path),
                  let cell = collection.cellForItem(at: path) else { return false }
            let slots = cell.contentView.subviews.compactMap { $0 as? ReadingImageSlotView }
            return slots.filter { slot in
                slot.imageLoadRequestGate.activeRequestID == nil && slot.subviews.contains { view in
                    guard let image = view as? UIImageView else { return false }
                    return !image.isHidden && image.image != nil
                }
            }.count == expected
        }
        for (step, logical) in targets.enumerated() {
            let first = layout.starts[logical]
            let last = layout.last(first)
            let position = reversed ? layout.starts.count - 1 - logical : logical
            let path = IndexPath(item: position, section: 0)
            if warmNext != nil, (1...8).contains(step), (first...last).allSatisfy({ cached($0) != nil }) {
                hits += 1
            }
            let initialCalls = session.modelCalls
            var usage = rusage()
            if stressPass != nil { getrusage(RUSAGE_SELF, &usage) }
            let before = CACurrentMediaTime()
            if step > 0 {
                collection.scrollToItem(at: path, at: vertical ? .top : .centeredHorizontally, animated: false)
                collection.layoutIfNeeded()
                coordinator.scrollViewDidEndDecelerating(collection)
                sync += (CACurrentMediaTime() - before) * 1000
            }
            let initialOffset = collection.contentOffset.y
            let initialFrame = vertical ? collection.layoutAttributesForItem(at: path)?.frame : nil
            let afterScroll = CACurrentMediaTime()
            var longestGap = 0.0
            var polls = 0
            var lastTime = afterScroll
            let deadline = before + 3
            var sampled = false
            while !session.loaded.isSuperset(of: first...last)
                    || !displayed(path, slots: last - first + 1) {
                if !sampled, CACurrentMediaTime() - before > 0.5 {
                    sampled = true
                    var slow = rusage()
                    getrusage(RUSAGE_SELF, &slow)
                    let cpu = slow.ru_utime.tv_sec + slow.ru_stime.tv_sec - usage.ru_utime.tv_sec - usage.ru_stime.tv_sec
                    let micros = Int(slow.ru_utime.tv_usec) + Int(slow.ru_stime.tv_usec)
                        - Int(usage.ru_utime.tv_usec) - Int(usage.ru_stime.tv_usec)
                    let state = collection.visibleCells.map { cell in
                        let views = cell.contentView.subviews.compactMap { $0 as? ReadingImageSlotView }
                        let pending = views.first?.imageLoadRequestGate.activeRequestID?.uuidString ?? "idle"
                        return "\(collection.indexPath(for: cell)?.item ?? -1)@\(cell.frame.minY) \(pending)"
                    }
                    print("EH_PERF ReaderDelay page=\(first) loaded=\(session.loaded) hit=\(cached(first) != nil)"
                          + " elapsed=\(CACurrentMediaTime() - before) visible=\(state)"
                          + " scroll_ms=\((afterScroll - before) * 1000) polls=\(polls) gap_ms=\(longestGap * 1000)"
                          + " cpu_ms=\(stressPass == nil ? -1 : Double(cpu) * 1000 + Double(micros) / 1000)")
                }
                guard session.failed.isEmpty, CACurrentMediaTime() < deadline else {
                    let frame = collection.layoutAttributesForItem(at: path)?.frame
                    let slots = collection.cellForItem(at: path)?.contentView.subviews.compactMap { $0 as? ReadingImageSlotView }
                    let state = slots?.map { [$0.bounds.width, $0.imageLoadRequestGate.activeRequestID == nil ? 0 : 1] }
                    return try XCTUnwrap(nil, "Expected \(first)...\(last), got \(session.loaded), failed \(session.failed), "
                        + "initial y \(initialOffset), current y \(collection.contentOffset.y), "
                        + "frame \(String(describing: frame)), visible \(collection.indexPathsForVisibleItems), "
                        + "slot widths and requests \(String(describing: state)), "
                        + "request \(String(describing: slots?.first?.imageLoadRequestGate.activeRequestID)), "
                        + "hit \(cached(first) != nil), elapsed \(CACurrentMediaTime() - before)")
                }
                try await Task.sleep(for: .microseconds(250))
                if stressPass != nil {
                    let now = CACurrentMediaTime()
                    longestGap = max(longestGap, now - lastTime)
                    lastTime = now
                    polls += 1
                }
            }
            let ready = CACurrentMediaTime()
            if let stressPass {
                var end = rusage()
                getrusage(RUSAGE_SELF, &end)
                let cpu = (end.ru_utime.tv_sec + end.ru_stime.tv_sec - usage.ru_utime.tv_sec - usage.ru_stime.tv_sec)
                let micros = Int(end.ru_utime.tv_usec) + Int(end.ru_stime.tv_usec)
                    - Int(usage.ru_utime.tv_usec) - Int(usage.ru_stime.tv_usec)
                print("EH_PERF VerticalStep pass=\(stressPass) page=\(first) warm=\(warmNext == true)"
                      + " wait_ms=\((ready - before) * 1000) scroll_ms=\((afterScroll - before) * 1000)"
                      + " cpu_ms=\(Double(cpu) * 1000 + Double(micros) / 1000) polls=\(polls)"
                      + " gap_ms=\(longestGap * 1000) calls=\(session.modelCalls - initialCalls)"
                      + " peak_rss=\(end.ru_maxrss) pre_ms=\((before - previousReady) * 1000)")
                previousReady = ready
            }
            if step == 0 { result["first"] = (ready - start) * 1000 }
            else {
                let latency = (ready - before) * 1000
                turns += latency
                if step <= 8 { steps += latency } else { jumps += latency }
            }
            XCTAssertEqual(session.index, logical)
            let cell = try XCTUnwrap(collection.cellForItem(at: path))
            cell.layoutIfNeeded()
            let slots = cell.contentView.subviews.compactMap { $0 as? ReadingImageSlotView }
                .filter { !$0.bounds.isEmpty }.sorted { $0.frame.minX < $1.frame.minX }
            let order = last == first ? [first] : [last, first]
            XCTAssertEqual(slots.count, order.count)
            for (slot, page) in zip(slots, order) {
                let view = try XCTUnwrap(slot.subviews.compactMap { $0 as? UIImageView }.first)
                XCTAssertFalse(view.isHidden)
                let raw = try XCTUnwrap(view.image?.cgImage)
                if large {
                    let ratio = CGFloat(1040 + (page % 16) * 38) / 2272
                    let expected = (322 / CGFloat(order.count) / 0.7 * collection.traitCollection.displayScale).rounded()
                    XCTAssertEqual(CGFloat(raw.height), expected, accuracy: 1)
                    XCTAssertEqual(CGFloat(raw.width), ratio * expected, accuracy: 1)
                    if vertical {
                        let height = collection.bounds.width * CGFloat(raw.height) / CGFloat(raw.width)
                        XCTAssertEqual(cell.frame.height, height, accuracy: 1)
                        XCTAssertEqual(cell.frame.minY - collection.contentOffset.y, 0, accuracy: 1,
                                       "Page \(page), initial y \(initialOffset), initial frame \(String(describing: initialFrame)), "
                                       + "current y \(collection.contentOffset.y), "
                                       + "frame \(cell.frame), visible \(collection.indexPathsForVisibleItems)")
                    }
                } else {
                    XCTAssertEqual(raw.width, 140 + (page % pages.count))
                    XCTAssertEqual(raw.height, 200 + (page % pages.count))
                }
                XCTAssertNil(slot.imageLoadRequestGate.activeRequestID)
            }
            if testSwitch, logical == 0 {
                // Reconfigure the very same cell without prepareForReuse between transitions.
                for single in [true, false, true, false] {
                    session.single = single
                    session.loaded.removeAll()
                    coordinator.update(parent: reader, collectionView: collection)
                    collection.layoutIfNeeded()
                    let expected = single ? [first] : [last, first]
                    for _ in 0..<100 where !session.loaded.isSuperset(of: expected) {
                        try await Task.sleep(for: .milliseconds(5))
                    }
                    XCTAssertTrue(session.loaded.isSuperset(of: expected))
                    XCTAssertTrue(collection.cellForItem(at: path) === cell)
                    let active = slots.filter { !$0.frame.isEmpty }
                    XCTAssertEqual(active.count, expected.count)
                    for (slot, page) in zip(active, expected) {
                        XCTAssertEqual(slot.frame.width, cell.bounds.width / CGFloat(expected.count), accuracy: 0.01)
                        let view = try XCTUnwrap(slot.subviews.compactMap { $0 as? UIImageView }.first)
                        XCTAssertEqual(view.image?.cgImage?.width, 140 + page % pages.count)
                    }
                    if single {
                        XCTAssertNil(slots.last?.imageLoadRequestGate.activeRequestID)
                        XCTAssertNil(slots.last?.subviews.compactMap { $0 as? UIImageView }.first?.image)
                    }
                }
            }
            let refresh = CACurrentMediaTime()
            for _ in 0..<5 {
                coordinator.update(parent: reader, collectionView: collection)
                collection.layoutIfNeeded()
            }
            layoutTime += (CACurrentMediaTime() - refresh) * 1000
            if warmNext != nil, step < targets.count - 1, dwellMS > 0 {
                // Both arms get identical reading time. Only the production coordinator can warm the cache.
                try await Task.sleep(for: .milliseconds(dwellMS))
            }
        }
        XCTAssertTrue(session.failed.isEmpty)
        result["turns10"] = turns
        result["sync10"] = sync
        result["refresh55"] = layoutTime
        if trace != nil {
            let visited = Set(targets.map { layout.starts[$0] % pages.count })
            let cache = KingfisherManager.shared.cache
            var bytes = 0, unused = 0, unusedBytes = 0
            for page in pages.indices {
                guard let raw = cached(page)?.cgImage else { continue }
                let cost = raw.bytesPerRow * raw.height
                bytes += cost
                if !visited.contains(page) {
                    unused += 1
                    unusedBytes += cost
                }
                cache.removeImage(forKey: key(page),
                                  processorIdentifier: processor(page).identifier, fromDisk: false)
            }
            result["hits"] = Double(hits)
            result["unused"] = Double(unused)
            result["bytes"] = Double(bytes)
            result["unusedBytes"] = Double(unusedBytes)
        } else if warmNext != nil {
            result["steps8"] = steps
            result["jumps2"] = jumps
            print("EH_PERF ReaderWarmCounts dual=\(dual) vertical=\(vertical) warm=\(warmNext == true)"
                  + " hits=\(hits)")
        } else if large {
            let begin = CACurrentMediaTime()
            for _ in 0..<24 {
                collection.collectionViewLayout.invalidateLayout()
                collection.layoutIfNeeded()
            }
            result["layout24"] = (CACurrentMediaTime() - begin) * 1000
        }
        return result
    }

    @MainActor func testPairSinglePairAndOddTail() async throws {
        try await fixture { window, files in
            _ = try await read(in: window, count: 49, dual: true, vertical: false,
                               pages: files, testSwitch: true)
        }
    }

    #if !PERF_BASELINE
    // iPadOS may instantiate neighbours even with prefetch disabled. Expose only
    // page one to UIKit so a cached second page must come from the coordinator.
    private final class FirstPageLayout: UICollectionViewFlowLayout {
        override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
            super.layoutAttributesForElements(in: rect)?.filter { $0.indexPath.item == 0 }
        }
    }

    @MainActor func testLookaheadStopsOnReuseDisableAndMemoryPressure() async throws {
        try XCTSkipIf(ProcessInfo.processInfo.isLowPowerModeEnabled ||
                      ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue)
        try await fixture { window, files in
            let session = Session()
            let firstBook = UUID()
            let secondBook = UUID()
            @MainActor func reader(_ revision: UUID, enabled: Bool) -> ReadingCollectionView {
                ReadingCollectionView(
                    pageIndex: .constant(0), pages: [1, 2, 3], axis: .horizontal, isRightToLeft: false,
                    spacing: 0, topInset: 0, isDualPage: false, isDatabaseLoading: false, isScrollEnabled: true,
                    reloadID: revision, backgroundColor: .black, translator: session.translator,
                    pageModel: { index in
                        .init(first: .init(index: index, imageURL: files[index], originalImageURL: nil,
                                           loadingState: .idle, enablesLiveText: false, revision: revision), second: nil)
                    },
                    fetchAction: { _ in XCTFail("Unexpected fetch") }, refetchAction: { _ in XCTFail("Unexpected refetch") },
                    prefetchAction: { _ in }, retryAction: { _ in XCTFail("Unexpected retry") },
                    loadSucceededAction: { page in session.loaded.insert(page) },
                    loadFailedAction: { _, _ in XCTFail("Unexpected failure") },
                    copyImageAction: { _ in }, saveImageAction: { _ in }, shareImageAction: { _ in },
                    preparesLocalPages: enabled
                )
            }
            let initial = reader(UUID(), enabled: false)
            let view = UIHostingController(rootView: initial.frame(width: 322, height: 410))
            window.rootViewController = view
            window.makeKeyAndVisible()
            view.view.layoutIfNeeded()
            let shelf = try XCTUnwrap(findCollection(view.view))
            shelf.isPrefetchingEnabled = false
            let layout = FirstPageLayout()
            layout.scrollDirection = .horizontal
            layout.minimumLineSpacing = 0
            shelf.setCollectionViewLayout(layout, animated: false)
            shelf.layoutIfNeeded()
            let coordinator = try XCTUnwrap(shelf.delegate as? ReadingCollectionView.Coordinator)
            for _ in 0..<100 where !session.loaded.contains(1) {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertTrue(session.loaded.contains(1))
            session.loaded.removeAll()
            let scale = shelf.traitCollection.displayScale
            let size = CGSize(width: 322 * scale, height: 460 * scale)
            func hit(_ page: Int, _ id: UUID) -> Bool {
                let processor = ReaderImageProcessor(targetPixelSize: size, fileRevision: id)
                return KingfisherManager.shared.cache.retrieveImageInMemoryCache(
                    forKey: processor.cacheKey(for: files[page]), options: [.processor(processor)]
                ) != nil
            }
            let disabled = UUID()
            coordinator.update(parent: reader(disabled, enabled: true), collectionView: shelf)
            shelf.layoutIfNeeded()
            coordinator.scrollViewDidEndDecelerating(shelf)
            coordinator.update(parent: reader(disabled, enabled: false), collectionView: shelf)
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertFalse(hit(2, disabled))
            coordinator.update(parent: reader(firstBook, enabled: true), collectionView: shelf)
            shelf.layoutIfNeeded()
            coordinator.scrollViewDidEndDecelerating(shelf)
            coordinator.update(parent: reader(secondBook, enabled: true), collectionView: shelf)
            shelf.layoutIfNeeded()
            coordinator.scrollViewDidEndDecelerating(shelf)
            for _ in 0..<100 where !hit(2, secondBook) {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertTrue(hit(2, secondBook))
            XCTAssertFalse(hit(2, firstBook))
            XCTAssertFalse(hit(3, secondBook))
            XCTAssertEqual(session.loaded, [1])
            let thirdBook = UUID()
            coordinator.update(parent: reader(thirdBook, enabled: true), collectionView: shelf)
            shelf.layoutIfNeeded()
            coordinator.scrollViewDidEndDecelerating(shelf)
            NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
            coordinator.scrollViewDidEndDecelerating(shelf)
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertFalse(hit(2, thirdBook))
            XCTAssertEqual(session.loaded, [1])
        }
    }

    @MainActor func testLookaheadInputLengthLimit() async throws {
        try await fixture { _, files in
            let file = files[0]
            let writer = try FileHandle(forWritingTo: file)
            defer { try? writer.close() }
            for extra in [1, 0] {
                try writer.truncate(atOffset: UInt64(12 * 1024 * 1024 + extra))
                let processor = ReaderImageProcessor(targetPixelSize: CGSize(width: 240, height: 320),
                                                     fileRevision: UUID())
                await ReaderLocalLookahead.shared.prepare(file, processor: processor)
                let hit = KingfisherManager.shared.cache.retrieveImageInMemoryCache(
                    forKey: processor.cacheKey(for: file), options: [.processor(processor)]
                )
                XCTAssertEqual(hit?.cgImage?.width, extra == 0 ? 140 : nil)
            }
        }
    }

    @MainActor func testLocalLookaheadUsesOnlyVersionedMemoryPixels() async throws {
        try await fixture { _, files in
            let url = files[0]
            let size = CGSize(width: 340, height: 480)
            var model = ReadingImageModel(index: 1, imageURL: url, originalImageURL: nil,
                                          loadingState: .idle, enablesLiveText: false)
            let cache = KingfisherManager.shared.cache
            func cached(_ processor: ReaderImageProcessor) -> UIImage? {
                cache.retrieveImageInMemoryCache(forKey: processor.cacheKey(for: url), options: [.processor(processor)])
            }
            let unversioned = model.processor(for: url, targetPixelSize: size)
            await ReaderLocalLookahead.shared.prepare(url, processor: unversioned)
            XCTAssertNil(cached(unversioned))
            model.revision = UUID()
            let oversized = model.processor(for: url, targetPixelSize: CGSize(width: 3000, height: 4500))
            await ReaderLocalLookahead.shared.prepare(url, processor: oversized)
            XCTAssertNil(cached(oversized))
            let first = model.processor(for: url, targetPixelSize: size)
            await ReaderLocalLookahead.shared.prepare(url, processor: first)
            XCTAssertEqual(cached(first)?.cgImage?.width, 140)
            XCTAssertEqual(cache.imageCachedType(forKey: first.cacheKey(for: url),
                                                  processorIdentifier: first.identifier), .memory)
            model.crop = .standard
            XCTAssertNil(cached(model.processor(for: url, targetPixelSize: size)))
            model.crop = .off
            model.revision = UUID()
            let replacement = model.processor(for: url, targetPixelSize: size)
            XCTAssertNil(cached(replacement))
            try Data(contentsOf: files[1]).write(to: url, options: .atomic)
            await ReaderLocalLookahead.shared.prepare(url, processor: replacement)
            XCTAssertEqual(cached(replacement)?.cgImage?.width, 141)
            model.revision = UUID()
            let cancelled = model.processor(for: url, targetPixelSize: size)
            let task = Task { @MainActor in
                await ReaderLocalLookahead.shared.prepare(url, processor: cancelled)
            }
            task.cancel()
            await task.value
            XCTAssertNil(cached(cancelled))
            try Data().write(to: url, options: .atomic)
            await ReaderLocalLookahead.shared.prepare(url, processor: cancelled)
            XCTAssertNil(cached(cancelled))
            let link = url.appendingPathExtension("link")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: files[2])
            let linked = model.processor(for: link, targetPixelSize: size)
            await ReaderLocalLookahead.shared.prepare(link, processor: linked)
            XCTAssertNil(cache.retrieveImageInMemoryCache(forKey: linked.cacheKey(for: link), options: [.processor(linked)]))
        }
    }

    @MainActor func testVersionedReaderIgnoresStaleUnversionedOriginal() async throws {
        try await fixture { _, files in
            let slot = ReadingImageSlotView(frame: CGRect(x: 0, y: 0, width: 322, height: 410))
            defer { slot.reset() }
            let url = files[0]
            let cache = KingfisherManager.shared.cache
            let stale = try XCTUnwrap(UIImage(contentsOfFile: files[2].path))
            cache.store(stale, forKey: url.cacheKey, toDisk: false)
            defer { cache.removeImage(forKey: url.cacheKey, fromDisk: false) }
            let view = try XCTUnwrap(slot.subviews.compactMap { $0 as? UIImageView }.first)
            for index in 0...1 {
                if index > 0 {
                    try Data(contentsOf: files[index]).write(to: url, options: .atomic)
                }
                let loaded = expectation(description: "Current file revision")
                slot.configure(
                    model: .init(index: 1, imageURL: url, originalImageURL: nil,
                                 loadingState: .idle, enablesLiveText: false, revision: UUID()),
                    backgroundColor: .black, targetPixelSize: slot.bounds.size,
                    retryAction: { _ in }, loadSucceededAction: { _ in loaded.fulfill() },
                    loadFailedAction: { _, _ in XCTFail("Local replacement failed") },
                    imageAspectChangedAction: { _, _ in }
                )
                await fulfillment(of: [loaded], timeout: 3)
                XCTAssertEqual(view.image?.cgImage?.width, 140 + index)
                XCTAssertEqual(cache.retrieveImageInMemoryCache(forKey: url.cacheKey)?.cgImage?.width, 142)
            }
        }
    }

    @MainActor func testMemoryHitDoesNotFinishWhileConfiguringCell() async throws {
        try await fixture { _, files in
            let slot = ReadingImageSlotView(frame: CGRect(x: 0, y: 0, width: 322, height: 410))
            defer { slot.reset() }
            let url = files[0]
            let revision = UUID()
            let processor = ReaderImageProcessor(
                targetPixelSize: slot.bounds.size, sourceKey: url.cacheKey + "|" + revision.uuidString,
                fileRevision: revision
            )
            for pass in 0...1 {
                if pass == 1 {
                    slot.reset()
                    XCTAssertNotNil(KingfisherManager.shared.cache.retrieveImageInMemoryCache(
                        forKey: processor.cacheKey(for: url), options: [.processor(processor)]
                    ))
                }
                let loaded = expectation(description: "Deferred completion \(pass)")
                var configuring = true
                slot.configure(
                    model: .init(index: 1, imageURL: url, originalImageURL: nil,
                                 loadingState: .idle, enablesLiveText: false, revision: revision),
                    backgroundColor: .black, targetPixelSize: slot.bounds.size,
                    retryAction: { _ in }, loadSucceededAction: { _ in
                        XCTAssertFalse(configuring)
                        loaded.fulfill()
                    },
                    loadFailedAction: { _, _ in XCTFail("Local image failed") },
                    imageAspectChangedAction: { _, _ in XCTAssertFalse(configuring) }
                )
                configuring = false
                await fulfillment(of: [loaded], timeout: 3)
            }
        }
    }

    @MainActor func testLiveTextIsDeferredAndNeverInstalledTwice() async throws {
        try await fixture { _, files in
            let slot = ReadingImageSlotView(frame: CGRect(x: 0, y: 0, width: 322, height: 410))
            defer { slot.reset() }
            let view = try XCTUnwrap(slot.subviews.compactMap { $0 as? UIImageView }.first)
            func interactions() -> [ImageAnalysisInteraction] {
                view.interactions.compactMap { $0 as? ImageAnalysisInteraction }
            }
            let loaded = expectation(description: "One decode across text mode changes")
            loaded.assertForOverFulfill = true
            func configure(_ enabled: Bool) {
                slot.configure(
                    model: .init(index: 1, imageURL: files[0], originalImageURL: nil, loadingState: .idle,
                                 enablesLiveText: enabled),
                    backgroundColor: .black, targetPixelSize: slot.bounds.size,
                    retryAction: { _ in }, loadSucceededAction: { _ in loaded.fulfill() },
                    loadFailedAction: { _, _ in XCTFail("Local image failed") }, imageAspectChangedAction: { _, _ in }
                )
            }
            configure(false)
            await fulfillment(of: [loaded], timeout: 3)
            XCTAssertTrue(interactions().isEmpty)
            for _ in 0..<3 {
                configure(true)
                configure(true)
                XCTAssertEqual(interactions().count, ImageAnalyzer.isSupported ? 1 : 0)
                configure(false)
                XCTAssertNil(interactions().first?.analysis)
                XCTAssertNotNil(view.image)
            }
            slot.reset()
            XCTAssertNil(interactions().first?.analysis)
            XCTAssertNil(view.image)
            print("EH_PERF ReaderUI supportsLiveText=\(ImageAnalyzer.isSupported)")
        }
    }
    #endif

    @MainActor private func fixture(_ body: (UIWindow, [URL]) async throws -> Void) async throws {
        let scene = try await performanceWindowScene()
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let files = try (0..<32).map { index in
            let url = directory.appendingPathComponent("\(index).png")
            let size = CGSize(width: 140 + index, height: 200 + index)
            let bytes = UIGraphicsImageRenderer(size: size, format: format).pngData { context in
                UIColor(hue: CGFloat(index) / 32, saturation: 0.8, brightness: 0.85, alpha: 1).setFill()
                context.fill(CGRect(origin: .zero, size: size))
            }
            try bytes.write(to: url)
            return url
        }
        try await body(window, files)
    }

    @MainActor func testBenchmark() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        try await fixture { window, files in try await benchmark(window: window, files: files, large: false) }
    }

    @MainActor func testLargePageBenchmark() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        try await largePages { window, files in
            try await benchmark(window: window, files: files, large: true)
        }
    }

    @MainActor func testPacedPageBenchmark() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        try await largePages { window, files in
            for (label, dual, vertical) in [("single", false, false), ("dualRTL", true, false),
                                            ("vertical", false, true)] {
                var metrics = [String: [Double]]()
                for pass in 0...5 {
                    #if PERF_BASELINE
                    // 181 has no local lookahead. Use the same dwell without simulating a warm cache.
                    let modes = [false]
                    #else
                    let modes = pass.isMultiple(of: 2) ? [false, true] : [true, false]
                    #endif
                    for warm in modes {
                        let values = try await read(in: window, count: 2048, dual: dual, vertical: vertical,
                                                    pages: files, large: true, warmNext: warm)
                        if pass > 0 {
                            for (key, value) in values {
                                metrics[label + (warm ? "Warm " : "Demand ") + key, default: []].append(value)
                            }
                        }
                        try await Task.sleep(for: .milliseconds(20))
                    }
                }
                for key in metrics.keys.sorted() {
                    let times = try XCTUnwrap(metrics[key])
                    print("EH_PERF ReaderPaced \(key) median_ms=\(times.sorted()[2]) samples_ms=\(times)")
                }
            }
        }
    }

    #if !PERF_BASELINE
    @MainActor func testVerticalPagingStress() async throws {
        try await verticalStress(dwellMS: 140, passes: 24)
    }

    @MainActor func testVerticalPagingAlternateCadence() async throws {
        try await verticalStress(dwellMS: 215, passes: 6)
    }

    @MainActor func testVerticalPagingShiftedTrace() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        try await largePages { window, files in
            for pass in 0..<6 {
                _ = try await read(in: window, count: 2048, dual: false, vertical: true,
                                   pages: files, large: true, warmNext: !pass.isMultiple(of: 2),
                                   trace: [0] + Array(13...20) + [1024, 2047], stressPass: pass)
                print("EH_PERF ReaderAnchor pass=\(pass)")
            }
        }
    }

    @MainActor private func verticalStress(dwellMS: Int, passes: Int) async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        try await largePages { window, files in
            for pass in 0..<passes {
                _ = try await read(in: window, count: 2048, dual: false, vertical: true,
                                   pages: files, large: true, warmNext: !pass.isMultiple(of: 2),
                                   dwellMS: dwellMS, stressPass: pass)
                print("EH_PERF ReaderAnchor pass=\(pass)")
            }
        }
    }

    @MainActor func testLocalLookaheadCost() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EH_PERF"] == "1")
        func usage() -> (Double, Int) {
            var value = rusage()
            getrusage(RUSAGE_SELF, &value)
            let seconds = value.ru_utime.tv_sec + value.ru_stime.tv_sec
            let micros = value.ru_utime.tv_usec + value.ru_stime.tv_usec
            return (Double(seconds) * 1000 + Double(micros) / 1000, value.ru_maxrss)
        }
        try await largePages { window, files in
            let forward = Array(0...10)
            let reverse = [0] + Array((19...28).reversed())
            let jumping = Array(stride(from: 0, through: 30, by: 3))
            let cases = [("instant", forward, 0), ("fast", forward, 50), ("steady", forward, 140),
                         ("reverse", reverse, 140), ("jump", jumping, 140)]
            for (name, trace, delay) in cases {
                for pass in 0...5 {
                    for warm in (pass.isMultiple(of: 2) ? [false, true] : [true, false]) {
                        let start = usage()
                        let begin = CACurrentMediaTime()
                        let results = try await read(in: window, count: 32, dual: false, vertical: false,
                                                     pages: files, large: true, warmNext: warm,
                                                     trace: trace, dwellMS: delay)
                        let elapsed = (CACurrentMediaTime() - begin) * 1000
                        let end = usage()
                        let metrics = results.sorted { $0.key < $1.key }
                            .map { "\($0.key)=\($0.value)" }.joined(separator: " ")
                        print("EH_PERF ReaderCost \(name) pass=\(pass) warm=\(warm) \(metrics)"
                              + " cpu_ms=\(end.0 - start.0) wall_ms=\(elapsed) peak_rss=\(end.1)")
                        try await Task.sleep(for: .milliseconds(50))
                    }
                }
            }
        }
    }
    #endif

    @MainActor private func largePages(_ body: (UIWindow, [URL]) async throws -> Void) async throws {
        try await fixture { window, files in
            let directory = try XCTUnwrap(files.first?.deletingLastPathComponent())
            let originals = try (0..<32).map { index in
                try autoreleasepool {
                    let url = directory.appendingPathComponent("\(index).jpg")
                    let format = UIGraphicsImageRendererFormat()
                    format.scale = 1
                    let size = CGSize(width: 1040 + (index % 16) * 38, height: 2272)
                    let jpeg = UIGraphicsImageRenderer(size: size, format: format)
                        .jpegData(withCompressionQuality: 0.9) { drawing in
                            UIColor.white.setFill()
                            drawing.fill(CGRect(origin: .zero, size: size))
                            for line in 0..<360 {
                                UIColor(hue: CGFloat((line + index) % 97) / 97, saturation: 0.8,
                                        brightness: 0.7, alpha: 1).setFill()
                                drawing.fill(CGRect(x: (line * 7) % 300, y: line * 6, width: 820, height: 4))
                            }
                        }
                    try jpeg.write(to: url)
                    return url
                }
            }
            try await body(window, originals)
        }
    }

    @MainActor private func benchmark(window: UIWindow, files: [URL], large: Bool) async throws {
        for (label, count, dual, vertical) in [
            (large ? "vertical300" : "single300", 300, false, large), ("single2048", 2048, false, false),
            ("dualRTL2048", 2048, true, false), ("vertical2048", 2048, false, true)
        ] {
            var metrics = [String: [Double]]()
            for pass in 0...5 {
                let values = try await read(in: window, count: count, dual: dual, vertical: vertical,
                                            pages: files, large: large)
                if pass > 0 {
                    for (name, value) in values { metrics[name, default: []].append(value) }
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            for name in metrics.keys.sorted() {
                let times = try XCTUnwrap(metrics[name])
                let series = large ? "ReaderLarge" : "ReaderUI"
                print("EH_PERF \(series) \(label) \(name) median_ms=\(times.sorted()[2]) samples_ms=\(times)")
            }
        }
    }
}
#endif
