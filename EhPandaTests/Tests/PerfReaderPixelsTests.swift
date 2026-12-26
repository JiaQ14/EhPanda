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
        in window: UIWindow, count: Int, dual: Bool, vertical: Bool, pages: [URL], testSwitch: Bool = false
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
        let reader = ReadingCollectionView(
            pageIndex: .init(get: { session.index }, set: { session.index = $0 }),
            pages: layout.starts, axis: vertical ? .vertical : .horizontal, isRightToLeft: reversed,
            spacing: 4, topInset: 0, isDualPage: dual, isDatabaseLoading: false, isScrollEnabled: true,
            reloadID: session.reload, backgroundColor: .black, translator: session.translator,
            pageModel: { page in
                let last = session.single ? page : layout.last(page)
                return ReadingPageModel(first: image(reversed ? last : page),
                                        second: last == page ? nil : image(reversed ? page : last))
            },
            fetchAction: { _ in XCTFail("Local fixture must not fetch") }, refetchAction: { _ in },
            prefetchAction: { _ in }, retryAction: { _ in }, loadSucceededAction: { session.loaded.insert($0) },
            loadFailedAction: { page, _ in session.failed.insert(page) },
            copyImageAction: { _ in }, saveImageAction: { _ in }, shareImageAction: { _ in }
        )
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
        let targets = Array(0...8) + [layout.starts.count / 2, layout.starts.count - 1]
        for logical in targets {
            let first = layout.starts[logical]
            let last = layout.last(first)
            let position = reversed ? layout.starts.count - 1 - logical : logical
            let path = IndexPath(item: position, section: 0)
            let before = CACurrentMediaTime()
            if logical > 0 {
                collection.scrollToItem(at: path, at: vertical ? .top : .centeredHorizontally, animated: false)
                collection.layoutIfNeeded()
                coordinator.scrollViewDidEndDecelerating(collection)
                sync += (CACurrentMediaTime() - before) * 1000
            }
            let deadline = before + 3
            while !session.loaded.isSuperset(of: first...last)
                    || !collection.indexPathsForVisibleItems.contains(path) {
                guard session.failed.isEmpty, CACurrentMediaTime() < deadline else {
                    return try XCTUnwrap(nil, "Expected \(first)...\(last), got \(session.loaded), failed \(session.failed)")
                }
                try await Task.sleep(for: .microseconds(250))
            }
            let ready = CACurrentMediaTime()
            if logical == 0 { result["first"] = (ready - start) * 1000 }
            else { turns += (ready - before) * 1000 }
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
                XCTAssertEqual(raw.width, 140 + (page % pages.count))
                XCTAssertEqual(raw.height, 200 + (page % pages.count))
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
        }
        XCTAssertTrue(session.failed.isEmpty)
        result["turns10"] = turns
        result["sync10"] = sync
        result["refresh55"] = layoutTime
        return result
    }

    @MainActor func testPairSinglePairAndOddTail() async throws {
        try await fixture { window, files in
            _ = try await read(in: window, count: 49, dual: true, vertical: false,
                               pages: files, testSwitch: true)
        }
    }

    #if !PERF_BASELINE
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
        try await fixture(benchmark)
    }

    @MainActor private func benchmark(window: UIWindow, files: [URL]) async throws {
        for (label, count, dual, vertical) in [
            ("single300", 300, false, false), ("single2048", 2048, false, false),
            ("dualRTL2048", 2048, true, false), ("vertical2048", 2048, false, true)
        ] {
            var metrics = [String: [Double]]()
            for pass in 0...5 {
                let values = try await read(in: window, count: count, dual: dual, vertical: vertical, pages: files)
                if pass > 0 {
                    for (name, value) in values { metrics[name, default: []].append(value) }
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            for name in metrics.keys.sorted() {
                let times = try XCTUnwrap(metrics[name])
                print("EH_PERF ReaderUI \(label) \(name) median_ms=\(times.sorted()[2]) samples_ms=\(times)")
            }
        }
    }
}
#endif
