//
//  ReaderImageProcessorTests.swift
//  EhPandaTests
//

import ImageIO
import Kingfisher
import UIKit
import XCTest
@testable import EhPanda

private enum ReaderImageProcessorTestError: Error {
    case fixtureCreationFailed
}

final class ReaderImageProcessorTests: XCTestCase {
    @MainActor
    func testReaderKeepsAnInFlightLoadAcrossRepeatedConfigurations() throws {
        let slot = ReadingImageSlotView(frame: .zero)
        defer { slot.reset() }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        func configure(_ image: URL?, width: CGFloat = 320, liveText: Bool = false) {
            slot.configure(
                model: ReadingImageModel(
                    index: 1, imageURL: image, originalImageURL: nil, loadingState: .idle,
                    enablesLiveText: liveText
                ),
                backgroundColor: liveText ? .white : .black,
                targetPixelSize: CGSize(width: width, height: 500),
                retryAction: { _ in }, loadSucceededAction: { _ in },
                loadFailedAction: { _, _ in }, imageAspectChangedAction: { _, _ in }
            )
        }
        configure(url)
        let first = try XCTUnwrap(slot.imageLoadRequestGate.activeRequestID)
        configure(url)
        configure(url, liveText: true)
        XCTAssertEqual(slot.imageLoadRequestGate.activeRequestID, first)
        configure(url, width: 640)
        let resized = try XCTUnwrap(slot.imageLoadRequestGate.activeRequestID)
        XCTAssertNotEqual(resized, first)
        slot.cancelImageLoading()
        XCTAssertNil(slot.imageLoadRequestGate.activeRequestID)
        configure(url, width: 640)
        let resumed = try XCTUnwrap(slot.imageLoadRequestGate.activeRequestID)
        XCTAssertNotEqual(resumed, resized)
        configure(url.appendingPathExtension("other"), width: 640)
        XCTAssertNotEqual(slot.imageLoadRequestGate.activeRequestID, resumed)
        configure(nil)
        XCTAssertNil(slot.imageLoadRequestGate.activeRequestID)
    }

    func testDetectsAnimatedFormatsFromDataInsteadOfURL() {
        let gifHeader = Data([0x47, 0x49, 0x46, 0x38, 0x39, 0x61])
        let webPHeader = Data([
            0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0,
            0x57, 0x45, 0x42, 0x50
        ])

        XCTAssertEqual(ReaderAnimatedImageFormat(data: gifHeader), .gif)
        XCTAssertEqual(ReaderAnimatedImageFormat(data: webPHeader), .webP)
        XCTAssertNil(
            ReaderAnimatedImageFormat(
                data: Data([0x89, 0x50, 0x4E, 0x47])
            )
        )
    }

    func testAnimatedGIFSurvivesProcessingAndCacheSerialization() throws {
        let data = try makeAnimatedGIF()
        let processor = ReaderImageProcessor(
            targetPixelSize: CGSize(width: 16, height: 16)
        )
        let options = KingfisherParsedOptionsInfo([
            .processor(processor)
        ])
        let image = try XCTUnwrap(
            processor.process(item: .data(data), options: options)
        )

        XCTAssertEqual(image.kf.frameSource?.frameCount, 2)
        XCTAssertEqual(ReaderAnimatedImageData(image: image)?.format, .gif)

        let serializer = ReaderImageCacheSerializer()
        let cachedData = try XCTUnwrap(
            serializer.data(with: image, original: data)
        )
        XCTAssertEqual(cachedData, data)

        let restoredImage = try XCTUnwrap(
            serializer.image(with: cachedData, options: options)
        )
        XCTAssertEqual(restoredImage.kf.frameSource?.frameCount, 2)
    }

    #if targetEnvironment(simulator) && !PERF_BASELINE
    func testLookaheadLeavesAnimatedFilesToDemand() async throws {
        // Synthetic 1x1 black/red lossless WebP frames, 100 ms each.
        let webP = try XCTUnwrap(Data(base64Encoded:
            "UklGRngAAABXRUJQVlA4WAoAAAACAAAAAAAAAAAAQU5JTQYAAAAAAAD/AABBTk1GIgAAAAAAAAAAAAAAAAAAAGQA"
            + "AAJWUDhMCQAAAC8AAAAAiIj+BwBBTk1GIgAAAAAAAAAAAAAAAAAAAGQAAAJWUDhMCgAAAC8AAAAAiP5H/wM="
        ))
        for data in [try makeAnimatedGIF(), webP] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
            try data.write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            let processor = ReaderImageProcessor(targetPixelSize: CGSize(width: 120, height: 230),
                                                 fileRevision: UUID())
            let options = KingfisherParsedOptionsInfo([.processor(processor)])
            let image = try XCTUnwrap(processor.process(item: .data(data), options: options))
            XCTAssertEqual(image.kf.frameSource?.frameCount, 2)
            XCTAssertNotNil(image.kf.frameSource?.frame(at: 1, maxSize: nil))
            await ReaderLocalLookahead.shared.prepare(url, processor: processor)
            XCTAssertNil(KingfisherManager.shared.cache.retrieveImageInMemoryCache(
                forKey: processor.cacheKey(for: url), options: options
            ))
        }
    }
    #endif

    private func makeAnimatedGIF() throws -> Data {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            "com.compuserve.gif" as CFString,
            2,
            nil
        ) else {
            throw ReaderImageProcessorTestError.fixtureCreationFailed
        }
        let frameProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: 0.1
            ]
        ]
        CGImageDestinationAddImage(
            destination,
            try makeImage(red: 0),
            frameProperties as CFDictionary
        )
        CGImageDestinationAddImage(
            destination,
            try makeImage(red: 1),
            frameProperties as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else {
            throw ReaderImageProcessorTestError.fixtureCreationFailed
        }
        return output as Data
    }

    private func makeImage(red: CGFloat) throws -> CGImage {
        guard let context = CGContext(
            data: nil,
            width: 2,
            height: 2,
            bitsPerComponent: 8,
            bytesPerRow: 8,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw ReaderImageProcessorTestError.fixtureCreationFailed
        }
        context.setFillColor(red: red, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        guard let image = context.makeImage() else {
            throw ReaderImageProcessorTestError.fixtureCreationFailed
        }
        return image
    }
}
