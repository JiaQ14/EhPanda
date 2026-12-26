import Kingfisher
import UIKit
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
